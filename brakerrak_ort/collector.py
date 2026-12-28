"""Core Operational Readiness Test (ORT) evaluation, snapshot assembly, and atomic output."""

from __future__ import annotations

import datetime
import grp
import hashlib
import json
import os
import pwd
import re
import tempfile
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

from brakerrak_ort.env import (
    SYSTEM_DEEPTUNE_ENV_PATH,
    SYSTEM_KIT_ENV_PATH,
    get_raid_arrays_config,
    load_kv_file,
    load_node_env,
    parse_kv_content,
    resolve_feature_flag,
    resolve_real_user,
    resolve_tune_profile,
)
from brakerrak_ort.probes import (
    NON_BLACKHOLE_TT_DEVICES,
    HostProxiedTelemetryProbe,
    LocalSystemProbe,
    _hart_has_rvv,
    detect_pcie_accelerators,
    detect_primary_nic,
    inspect_accelerator_runtime,
    inspect_btrfs_device_stats,
    inspect_databroker_services,
    inspect_mount_fstype,
    inspect_native_npu,
    inspect_postgres_state,
    parse_cpuinfo_harts,
    parse_gt_per_sec,
    parse_pcie_width,
    read_sysctl_baseline,
    resolve_soc_peak_temp,
    sample_quiescent_metrics,
)
from brakerrak_ort.profiles import (
    ACCELERATOR_PERSONAS,
    GPU_ACCELERATOR_VENDORS,
    ROLE_STEM_MAP,
    SocProfile,
    default_tune_for_role,
    get_accelerator_link_floor,
    normalize_role,
    resolve_profile,
    should_ignore_accelerators,
    split_tune_profile,
)
from brakerrak_ort.redact import build_public_snapshot, sign_snapshot
from brakerrak_ort.types import (
    AcceleratorInfo,
    AcceleratorRuntimeInfo,
    AssertionResult,
    AssertionStatus,
    BtrfsDeviceStatsInfo,
    MountInfo,
    NativeNpuInfo,
    PrimaryNicStatus,
    SdStorageInfo,
    SnapshotOutputs,
    SystemProbe,
    UserIdentity,
    WirelessCoprocessorInfo,
)

C_CYAN = "\033[1;36m"
C_GREEN = "\033[1;32m"
C_YELLOW = "\033[1;33m"
C_RED = "\033[1;31m"
C_RESET = "\033[0m"

_BUS_ERROR_RE = re.compile(
    r"(pcieport.*error|AER:.*error|AER:.*Corrected|AER:.*Uncorrected|"
    r"nvme.*error|sdmmc.*error|mmcblk.*error|sdio.*error|I/O error|usb.*reset|under-voltage)",
    re.IGNORECASE,
)
_MIN_SDMMC_BYTES = 4 * 1024 * 1024 * 1024  # 4 GiB
_ALLOWED_SD_FSTYPES: frozenset[str] = frozenset({"vfat", "fat32", "ext4", "littlefs"})
_WIRELESS_IFACE_PREFIXES: tuple[str, ...] = ("wlan", "esp", "wlp")


def _is_wireless_iface(name: str) -> bool:
    return name.strip().lower().startswith(_WIRELESS_IFACE_PREFIXES)


def _is_explicit_flag(
    key: str,
    node_env: Mapping[str, str],
    active_env: Mapping[str, str],
) -> bool | None:
    raw = active_env.get(key)
    if raw is None or raw.strip() == "":
        raw = node_env.get(key)
    if raw is None or raw.strip() == "":
        return None
    return raw.strip().lower() in ("1", "true", "yes", "on")


def _extract_sd_info_from_blocks(
    block_devices: Sequence[Mapping[str, Any]],
) -> SdStorageInfo | None:
    for bd in block_devices:
        name = str(bd.get("name") or "").strip()
        path = str(bd.get("path") or "").strip()
        tran = str(bd.get("tran") or "").strip().lower()
        is_sd = (
            name.startswith("mmcblk")
            or path.startswith("/dev/mmcblk")
            or tran in ("sd", "sdmmc", "mmc")
        )
        if not is_sd:
            continue

        device = path or (f"/dev/{name}" if name else None)
        bus = tran if tran and tran not in ("sd", "mmc") else "sdmmc"
        raw_size = bd.get("size")
        size_bytes = int(raw_size) if isinstance(raw_size, int) else (
            int(raw_size) if isinstance(raw_size, str) and raw_size.isdigit() else 0
        )

        mountpoint = str(bd["mountpoint"]).strip() if bd.get("mountpoint") else None
        fstype = str(bd["fstype"]).strip() if bd.get("fstype") else None
        label = str(bd["label"]).strip() if bd.get("label") else None

        children = bd.get("children")
        if isinstance(children, list):
            for child in children:
                if not isinstance(child, Mapping):
                    continue
                ch_mp = str(child["mountpoint"]).strip() if child.get("mountpoint") else None
                ch_fs = str(child["fstype"]).strip() if child.get("fstype") else None
                ch_lbl = str(child["label"]).strip() if child.get("label") else None
                if not mountpoint and ch_mp:
                    mountpoint = ch_mp
                    fstype = ch_fs or fstype
                    label = ch_lbl or label
                    break
                if not fstype and ch_fs:
                    fstype = ch_fs
                if not label and ch_lbl:
                    label = ch_lbl

        return SdStorageInfo(
            device=device,
            bus=bus,
            mountpoint=mountpoint,
            fstype=fstype,
            size_bytes=size_bytes,
            mounted=bool(mountpoint),
            label=label,
        )
    return None


def _collect_sd_storage(
    block_devices: Sequence[Mapping[str, Any]],
    probe: SystemProbe,
) -> SdStorageInfo:
    info = _extract_sd_info_from_blocks(block_devices)
    device = info["device"] if info else None
    bus = info["bus"] if info else "sdmmc"
    mountpoint = info["mountpoint"] if info else None
    fstype = info["fstype"] if info else None
    size_bytes = info["size_bytes"] if info else 0
    mounted = info["mounted"] if info else False
    label = info["label"] if info else None

    if device is None:
        mmc_sysfs = probe.glob_paths("/sys/block/mmcblk*")
        if mmc_sysfs:
            short_name = os.path.basename(mmc_sysfs[0])
            device = f"/dev/{short_name}"

    if device and size_bytes == 0:
        short_name = os.path.basename(device)
        raw_sectors = probe.read_text(f"/sys/block/{short_name}/size")
        if raw_sectors and raw_sectors.isdigit():
            size_bytes = int(raw_sectors) * 512

    if device and not mountpoint:
        mounts_raw = probe.read_text("/proc/mounts") or ""
        for line in mounts_raw.splitlines():
            parts = line.split()
            if len(parts) >= 3 and parts[0].startswith(device):
                mountpoint = parts[1]
                fstype = fstype or parts[2]
                mounted = True
                break

    if mountpoint and not mounted:
        minfo = inspect_mount_fstype(mountpoint, probe)
        mounted = minfo["mounted"]
        fstype = fstype or minfo["fstype"]

    return SdStorageInfo(
        device=device,
        bus=bus,
        mountpoint=mountpoint,
        fstype=fstype,
        size_bytes=size_bytes,
        mounted=mounted,
        label=label,
    )


def _load_c6_sdio_env(
    probe: SystemProbe,
    active_env: Mapping[str, str],
    config_path: str | None = None,
) -> dict[str, str]:
    """Load C6 SDIO quirk env from /etc/rvdk/c6-sdio.env and optional sibling config_dir file."""
    merged: dict[str, str] = {}
    etc_raw = probe.read_text("/etc/rvdk/c6-sdio.env")
    if etc_raw:
        merged.update(parse_kv_content(etc_raw))

    eff_cfg = config_path or (active_env.get("BRAKERRAK_NODE_ENV") or "").strip() or None
    if eff_cfg:
        sibling_path = str(Path(eff_cfg).parent / "c6-sdio.env")
        sib_raw = probe.read_text(sibling_path)
        if sib_raw:
            merged.update(parse_kv_content(sib_raw))
        else:
            merged.update(load_kv_file(sibling_path))
    return merged


def _collect_wireless_coprocessor(
    net_ifaces: Sequence[Mapping[str, Any]],
    probe: SystemProbe,
    node_env: Mapping[str, str],
    active_env: Mapping[str, str],
    config_path: str | None = None,
) -> tuple[WirelessCoprocessorInfo, bool]:
    c6_env = _load_c6_sdio_env(probe, active_env, config_path=config_path)

    disabled_override = (
        _is_explicit_flag("RVDK_C6_SDIO_DISABLED", node_env, active_env) is True
        or _is_explicit_flag("C6_SDIO_DISABLED", node_env, active_env) is True
    )
    enabled_override = _is_explicit_flag("RVDK_C6_SDIO_ENABLED", node_env, active_env)
    if enabled_override is None:
        enabled_override = _is_explicit_flag("C6_SDIO_ENABLED", node_env, active_env)

    c6_file_enabled = (
        c6_env.get("RVDK_C6_SDIO_ENABLED")
        or c6_env.get("C6_SDIO_ENABLED")
        or c6_env.get("ENABLE_C6_SDIO")
        or ""
    ).strip().lower()
    c6_file_disabled = (
        c6_env.get("RVDK_C6_SDIO_DISABLED")
        or c6_env.get("C6_SDIO_DISABLED")
        or ""
    ).strip().lower()
    c6_disabled = (
        disabled_override
        or enabled_override is False
        or c6_file_disabled in ("1", "true", "yes", "on")
        or c6_file_enabled in ("0", "false", "no", "off", "disabled")
    )

    raw_slave = (
        c6_env.get("RVDK_C6_SDIO_SLAVE_TARGET")
        or c6_env.get("C6_CHIP")
        or ""
    ).strip()
    if raw_slave.lower() == "esp32c6":
        chip = "esp32-c6"
    elif raw_slave and raw_slave.lower() != "none":
        chip = raw_slave
    else:
        chip = "esp32-c6"

    transport = (
        c6_env.get("RVDK_C6_SDIO_TRANSPORT")
        or c6_env.get("C6_TRANSPORT")
        or ("disabled" if c6_disabled else "sdio")
    ).strip()

    wireless_iface: Mapping[str, Any] | None = None
    for iface in net_ifaces:
        ifname = str(iface.get("ifname") or "").strip()
        if not ifname:
            continue
        if _is_wireless_iface(ifname) or probe.path_exists(f"/sys/class/net/{ifname}/wireless"):
            wireless_iface = iface
            break

    sdio_devs = probe.glob_paths("/sys/bus/sdio/devices/*")

    if not c6_disabled and wireless_iface is not None:
        w_name = str(wireless_iface.get("ifname") or "")
        w_state = str(wireless_iface.get("operstate") or "DOWN").upper()
        return (
            WirelessCoprocessorInfo(
                chip=chip,
                transport=transport,
                interface=w_name,
                operstate=w_state,
                present=True,
            ),
            False,
        )

    if not c6_disabled and sdio_devs:
        return (
            WirelessCoprocessorInfo(
                chip=chip,
                transport=transport,
                interface=None,
                operstate="UNKNOWN",
                present=True,
            ),
            False,
        )

    return (
        WirelessCoprocessorInfo(
            chip=chip,
            transport=transport,
            interface=None,
            operstate="DISABLED" if c6_disabled else "ABSENT",
            present=False,
        ),
        c6_disabled,
    )


def is_day1_stage(stage: str) -> bool:
    """Return True when the lifecycle stage requires Day-1 / converged service assertions."""
    lower = stage.strip().lower()
    return lower.startswith("day1") or lower.startswith("converged")


def compute_overall_status(assertions: Sequence[AssertionResult]) -> AssertionStatus:
    """Aggregate assertion statuses into overall PASS / WARN / FAIL."""
    if any(chk["status"] == "FAIL" for chk in assertions):
        return "FAIL"
    if any(chk["status"] == "WARN" for chk in assertions):
        return "WARN"
    return "PASS"


_PROTECTED_OS_MOUNTS: frozenset[str] = frozenset(
    {"/", "/boot", "/boot/efi", "/boot/firmware", "[SWAP]"}
)


def _is_rotational_disk(bd: Mapping[str, Any]) -> bool:
    """Return True when lsblk reports a rotational (ROTA == 1 / true) disk."""
    rota = bd.get("rota")
    if isinstance(rota, bool):
        return rota
    if isinstance(rota, int):
        return rota == 1
    if isinstance(rota, str):
        return rota.strip().lower() in ("1", "true")
    return False


def _is_protected_os_disk(bd: Mapping[str, Any]) -> bool:
    """Return True if a disk or any of its children hosts root, boot, or active swap."""
    mp = str(bd.get("mountpoint") or "").strip()
    if mp in _PROTECTED_OS_MOUNTS:
        return True
    raw_mps = bd.get("mountpoints")
    if isinstance(raw_mps, list):
        for entry in raw_mps:
            if entry is not None and str(entry).strip() in _PROTECTED_OS_MOUNTS:
                return True
    fstype = str(bd.get("fstype") or "").strip().lower()
    if fstype == "swap":
        return True
    children = bd.get("children")
    if isinstance(children, list):
        for child in children:
            if isinstance(child, Mapping) and _is_protected_os_disk(child):
                return True
    return False


def _nvme_device_backs_os(
    nvme_dev: str | None,
    block_devices: Sequence[Mapping[str, Any]],
) -> bool:
    """Return True when the target NVMe disk hosts /, /boot*, or active swap."""
    if not nvme_dev:
        return False
    target_path = nvme_dev.strip()
    target_name = os.path.basename(target_path)
    if not target_name:
        return False
    for bd in block_devices:
        bd_path = str(bd.get("path") or "").strip()
        bd_name = str(bd.get("name") or "").strip()
        if (bd_path == target_path or bd_name == target_name) and _is_protected_os_disk(bd):
            return True
    return False


def _build_accelerator_link_assertion(
    assertion_id: str,
    pcie_accelerators: Sequence[AcceleratorInfo],
    profile: SocProfile,
    *,
    expected_override: str | None = None,
    missing_status: AssertionStatus = "FAIL",
    missing_actual: str | None = None,
) -> AssertionResult:
    """Build an independent PCIe accelerator link assertion for ORT-03 or ORT-03B."""
    if not pcie_accelerators:
        return {
            "id": assertion_id,
            "description": (
                "PCIe Accelerator Seated (NPU/GPU occupying M.2/PCIe slot; NVMe optional)"
            ),
            "expected": expected_override or "PCIe accelerator present (e.g., 1e60:* / 1e52:*)",
            "actual": missing_actual or "missing (no PCIe accelerator detected)",
            "status": missing_status,
        }

    parts: list[str] = []
    floor_labels: list[str] = []
    overall: AssertionStatus = "PASS"
    for acc in pcie_accelerators:
        acc_speed = (acc.get("pcie_link_speed") or "").strip()
        acc_width = (acc.get("pcie_link_width") or "").strip()
        eff_min_gt_s, eff_min_width = get_accelerator_link_floor(acc["vendor_id"], profile)
        floor_labels.append(f">= {eff_min_gt_s:.1f} GT/s PCIe | >= x{eff_min_width}")

        acc_gt_s = parse_gt_per_sec(acc_speed or None)
        acc_width_val = parse_pcie_width(acc_width or None)
        if (
            not acc_speed
            or not acc_width
            or acc_gt_s <= 0.0
            or acc_width_val <= 0
            or acc_gt_s < eff_min_gt_s
            or acc_width_val < eff_min_width
        ):
            overall = "WARN"

        speed_disp = acc_speed if acc_speed else "unknown speed"
        width_disp = (
            f"x{acc_width_val}"
            if acc_width_val > 0
            else (f"x{acc_width}" if acc_width.isdigit() else "x?")
        )
        parts.append(
            f"{acc['vendor_name']} [{acc['vendor_id']}:{acc['device_id']}] "
            f"({speed_disp} | {width_disp})"
        )

    return {
        "id": assertion_id,
        "description": (
            "PCIe Accelerator Seated (NPU/GPU occupying M.2/PCIe slot; NVMe optional)"
        ),
        "expected": "; ".join(dict.fromkeys(floor_labels)),
        "actual": "; ".join(parts),
        "status": overall,
    }


def _resolve_effective_native_npu(
    native_npu: NativeNpuInfo | Mapping[str, Any] | None,
    profile: SocProfile,
    harts: Sequence[Mapping[str, str]],
) -> NativeNpuInfo:
    if native_npu is not None:
        return NativeNpuInfo(
            soc_slug=str(native_npu.get("soc_slug") or profile.slug),
            name=str(native_npu.get("name") or profile.native_npu_desc or "none"),
            present=bool(native_npu.get("present")),
            mechanism=str(native_npu.get("mechanism") or "none"),
            device_nodes=[str(p) for p in (native_npu.get("device_nodes") or [])],
            sysfs_nodes=[str(p) for p in (native_npu.get("sysfs_nodes") or [])],
            kmod_name=(
                str(native_npu["kmod_name"])
                if native_npu.get("kmod_name") is not None
                else None
            ),
            kmod_loaded=bool(native_npu.get("kmod_loaded")),
            runtime_ok=bool(native_npu.get("runtime_ok")),
        )

    if profile.slug == "espressif-esp32p4":
        return NativeNpuInfo(
            soc_slug=profile.slug,
            name=profile.native_npu_desc or "Espressif ESP32-P4 PIE AI SIMD Engine",
            present=True,
            mechanism="isa_vector",
            device_nodes=[],
            sysfs_nodes=[],
            kmod_name=None,
            kmod_loaded=False,
            runtime_ok=True,
        )

    if profile.slug in ("spacemit-k1", "spacemit-k3"):
        has_rvv = _hart_has_rvv(harts)
        return NativeNpuInfo(
            soc_slug=profile.slug,
            name=profile.native_npu_desc or f"{profile.slug} Integrated AI Engine",
            present=True,
            mechanism="isa_vector" if has_rvv else "soc_profile",
            device_nodes=[],
            sysfs_nodes=[],
            kmod_name=None,
            kmod_loaded=False,
            runtime_ok=has_rvv,
        )

    if profile.has_native_npu:
        return NativeNpuInfo(
            soc_slug=profile.slug,
            name=profile.native_npu_desc or f"{profile.slug} Integrated NPU",
            present=True,
            mechanism="soc_profile",
            device_nodes=[],
            sysfs_nodes=[],
            kmod_name="eswin_npu" if profile.slug == "eswin-eic7700x" else None,
            kmod_loaded=False,
            runtime_ok=False,
        )

    return NativeNpuInfo(
        soc_slug=profile.slug,
        name="none",
        present=False,
        mechanism="none",
        device_nodes=[],
        sysfs_nodes=[],
        kmod_name=None,
        kmod_loaded=False,
        runtime_ok=False,
    )


def _build_native_npu_assertion(
    assertion_id: str,
    native_npu: NativeNpuInfo,
    profile: SocProfile,
) -> AssertionResult:
    npu_present = native_npu["present"]
    npu_name = native_npu["name"]
    mech = native_npu["mechanism"]
    devs = native_npu["device_nodes"]
    if npu_present:
        detail = ",".join(devs) if devs else mech
        actual = f"{npu_name} ({detail})"
        status: AssertionStatus = "PASS"
    else:
        actual = f"missing (no onboard NPU on {profile.slug})"
        status = "FAIL"
    return {
        "id": assertion_id,
        "description": "Onboard SoC Native NPU / AI SIMD Engine Present",
        "expected": profile.native_npu_desc or "Onboard SoC NPU / AI SIMD engine present",
        "actual": actual,
        "status": status,
    }


def _build_sdmmc_storage_assertion(
    eff_sd: SdStorageInfo,
    description: str,
) -> AssertionResult:
    sd_dev = eff_sd["device"]
    sd_size = eff_sd["size_bytes"]
    sd_ok = bool(sd_dev) and sd_size >= _MIN_SDMMC_BYTES
    sd_actual = (
        f"{sd_dev} ({sd_size / (1024**3):.2f} GiB)"
        if sd_dev and sd_size > 0
        else (f"{sd_dev} (0 B)" if sd_dev else "missing")
    )
    return {
        "id": "ORT-03_SDMMC_STORAGE",
        "description": description,
        "expected": "SDMMC media >= 4 GiB (mmcblk*)",
        "actual": sd_actual,
        "status": "PASS" if sd_ok else "FAIL",
    }


def _build_hailo_runtime_assertion(
    rt_map: Mapping[str, AcceleratorRuntimeInfo],
    *,
    hw_present: bool = True,
) -> AssertionResult:
    hailo_rt = rt_map.get("hailo")
    devs = list(hailo_rt.get("device_nodes", [])) if hailo_rt else []
    kmod = bool(hailo_rt.get("kmod_loaded")) if hailo_rt else False
    kmod_label = (
        str(hailo_rt.get("kmod_name") or "hailo_pci/hailo1x_pci")
        if hailo_rt
        else "hailo_pci/hailo1x_pci"
    )
    cli_ok = bool(hailo_rt.get("cli_ok")) if hailo_rt else False
    hailo_ok = hw_present and bool(devs) and kmod and cli_ok
    return {
        "id": "ORT-D1_HAILO_RUNTIME",
        "description": (
            "Hailo NPU Runtime (/dev/hailo*|/dev/h1x-*, "
            "hailo_pci|hailo1x_pci kmod, hailortcli) Operational"
        ),
        "expected": "/dev/hailo*|/dev/h1x-* + hailo_pci|hailo1x_pci + hailortcli ok",
        "actual": (
            f"devs={','.join(devs) if devs else 'none'} | "
            f"kmod={f'{kmod_label} (loaded)' if kmod else 'missing'} | "
            f"hailortcli={'ok' if cli_ok else 'failed'}"
        ),
        "status": "PASS" if hailo_ok else "FAIL",
    }


def _build_tenstorrent_runtime_assertion(
    rt_map: Mapping[str, AcceleratorRuntimeInfo],
    *,
    hw_present: bool = True,
) -> AssertionResult:
    tt_rt = rt_map.get("tenstorrent")
    devs = list(tt_rt.get("device_nodes", [])) if tt_rt else []
    kmod = bool(tt_rt.get("kmod_loaded")) if tt_rt else False
    cli_ok = bool(tt_rt.get("cli_ok")) if tt_rt else False
    tt_ok = hw_present and bool(devs) and kmod and cli_ok
    return {
        "id": "ORT-D1_TENSTORRENT_RUNTIME",
        "description": (
            "Tenstorrent AI Runtime (/dev/tenstorrent*, tenstorrent kmod, tt-smi) Operational"
        ),
        "expected": "/dev/tenstorrent* + tenstorrent + tt-smi ok",
        "actual": (
            f"devs={','.join(devs) if devs else 'none'} | "
            f"kmod={'loaded' if kmod else 'missing'} | "
            f"tt-smi={'ok' if cli_ok else 'failed'}"
        ),
        "status": "PASS" if tt_ok else "FAIL",
    }


def _build_gpu_runtime_assertion(
    rt_map: Mapping[str, AcceleratorRuntimeInfo],
    *,
    hw_present: bool = True,
) -> AssertionResult:
    gpu_rt = rt_map.get("gpu")
    devs = list(gpu_rt.get("device_nodes", [])) if gpu_rt else []
    kmod = bool(gpu_rt.get("kmod_loaded")) if gpu_rt else False
    kmod_label = (
        str(gpu_rt.get("kmod_name") or "amdgpu/nvidia/nouveau/xe/i915")
        if gpu_rt
        else "amdgpu/nvidia/nouveau/xe/i915"
    )
    gpu_ok = hw_present and bool(devs) and kmod
    return {
        "id": "ORT-D1_GPU_RUNTIME",
        "description": (
            "Discrete PCIe GPU DRM Render Runtime (/dev/dri/renderD*, GPU kmod) Operational"
        ),
        "expected": "/dev/dri/renderD* + GPU kernel module loaded",
        "actual": (
            f"devs={','.join(devs) if devs else 'none'} | "
            f"kmod={f'{kmod_label} (loaded)' if kmod else 'missing'}"
        ),
        "status": "PASS" if gpu_ok else "FAIL",
    }


def _build_native_npu_runtime_assertion(
    native_npu: NativeNpuInfo,
    profile: SocProfile,
) -> AssertionResult:
    npu_present = native_npu["present"]
    rt_ok = native_npu["runtime_ok"]
    passed = npu_present and rt_ok
    if not npu_present:
        actual = f"missing (no onboard NPU on {profile.slug})"
    else:
        devs = native_npu["device_nodes"]
        kmod_loaded = native_npu["kmod_loaded"]
        kmod_name = native_npu["kmod_name"]
        kmod_disp = (
            f"{kmod_name} (loaded)"
            if (kmod_loaded and kmod_name)
            else ("loaded" if kmod_loaded else "n/a")
        )
        actual = (
            f"{native_npu['name']} | mechanism={native_npu['mechanism']} | "
            f"devs={','.join(devs) if devs else 'none'} | kmod={kmod_disp} | "
            f"runtime={'ok' if rt_ok else 'missing_driver_or_device'}"
        )
    return {
        "id": "ORT-D1_NATIVE_NPU_RUNTIME",
        "description": "Onboard SoC Native NPU / AI SIMD Runtime Operational",
        "expected": "native_npu present + kernel driver / device node or RVV/SIMD active",
        "actual": actual,
        "status": "PASS" if passed else "FAIL",
    }


def evaluate_assertions(
    *,
    profile: SocProfile,
    stage: str,
    node_role: str,
    node_env: Mapping[str, str],
    harts: Sequence[Mapping[str, str]],
    total_ram_kb: int,
    nvme_present: bool,
    nvme_info: Mapping[str, Any],
    pcie_accelerators: Sequence[AcceleratorInfo],
    raid_ort_checks: Sequence[AssertionResult],
    primary_nic: PrimaryNicStatus,
    soc_peak_c: float | None,
    bus_errors: Sequence[str],
    postgres_state: Mapping[str, Any],
    broker_services_state: Mapping[str, Any],
    sysctl_baseline: Mapping[str, str],
    env: Mapping[str, str] | None = None,
    accelerator_runtime: Mapping[str, AcceleratorRuntimeInfo] | None = None,
    nvme_mount_info: MountInfo | None = None,
    raid_mount_checks: Sequence[tuple[str, str, MountInfo, BtrfsDeviceStatsInfo]] = (),
    with_raid: bool = False,
    mount_point: str = "/mnt/nvme_pgdata",
    sd_storage: SdStorageInfo | Mapping[str, Any] | None = None,
    wireless_coprocessor: WirelessCoprocessorInfo | Mapping[str, Any] | None = None,
    block_devices: Sequence[Mapping[str, Any]] = (),
    c6_sdio_disabled: bool = False,
    xfs_supported: bool = True,
    tune_profile: str | None = None,
    native_npu: NativeNpuInfo | Mapping[str, Any] | None = None,
) -> list[AssertionResult]:
    """Evaluate hardware, bus, network, thermal, and stage-aware Day-1 ORT assertions."""
    active_env = os.environ if env is None else env
    role_lower = node_role.strip().lower()
    normalized_role = normalize_role(role_lower) or role_lower
    is_accel_persona = normalized_role in ACCELERATOR_PERSONAS
    effective_tune = resolve_tune_profile(
        role_lower,
        node_env,
        env=active_env,
        tune_override=tune_profile,
    )
    base_tune, accel_target = split_tune_profile(effective_tune)
    ignore_accelerators = should_ignore_accelerators(normalized_role, effective_tune)
    eff_native_npu = _resolve_effective_native_npu(native_npu, profile, harts)

    pg_explicit = _is_explicit_flag("ENABLE_POSTGRES", node_env, active_env)
    mqtt_explicit = _is_explicit_flag("ENABLE_MQTT_BROKER", node_env, active_env)
    nfs_explicit = _is_explicit_flag("ENABLE_NFS_SERVER", node_env, active_env)

    if profile.has_mmu:
        enable_pg = resolve_feature_flag(
            "ENABLE_POSTGRES",
            node_env,
            normalized_role,
            active_env,
            effective_tune=effective_tune,
        )
        enable_mqtt = resolve_feature_flag(
            "ENABLE_MQTT_BROKER",
            node_env,
            normalized_role,
            active_env,
            effective_tune=effective_tune,
        )
        enable_nfs = resolve_feature_flag(
            "ENABLE_NFS_SERVER",
            node_env,
            normalized_role,
            active_env,
            effective_tune=effective_tune,
        )
    else:
        enable_pg = (pg_explicit is True) or (
            pg_explicit is None
            and (
                normalized_role == "brakerbox"
                or (normalized_role in ("devbox", "mulebox") and base_tune == "data")
            )
        )
        enable_mqtt = mqtt_explicit is True
        enable_nfs = nfs_explicit is True

    # ORT-01: CPU Harts
    hart_count = len(harts)
    if profile.expected_harts is not None:
        harts_expected: str | int = profile.expected_harts
        harts_status: AssertionStatus = "PASS" if hart_count == profile.expected_harts else "FAIL"
    else:
        harts_expected = ">= 1"
        harts_status = "PASS" if hart_count > 0 else "FAIL"

    # ORT-02: System Memory
    ram_status: AssertionStatus = "PASS" if total_ram_kb >= profile.ram_floor_kb else "FAIL"

    # Resolve SDMMC inventory if needed
    eff_sd: SdStorageInfo
    block_sd = _extract_sd_info_from_blocks(block_devices)
    if sd_storage is not None:
        eff_sd = SdStorageInfo(
            device=sd_storage.get("device") or (block_sd["device"] if block_sd else None),
            bus=str(sd_storage.get("bus") or (block_sd["bus"] if block_sd else "sdmmc")),
            mountpoint=(
                sd_storage.get("mountpoint")
                or (block_sd["mountpoint"] if block_sd else None)
            ),
            fstype=sd_storage.get("fstype") or (block_sd["fstype"] if block_sd else None),
            size_bytes=int(
                sd_storage.get("size_bytes") or (block_sd["size_bytes"] if block_sd else 0)
            ),
            mounted=bool(sd_storage.get("mounted")) or bool(block_sd and block_sd["mounted"]),
            label=sd_storage.get("label") or (block_sd["label"] if block_sd else None),
        )
    elif block_sd is not None:
        eff_sd = block_sd
    else:
        eff_sd = SdStorageInfo(
            device=None,
            bus="sdmmc",
            mountpoint=None,
            fstype=None,
            size_bytes=0,
            mounted=False,
            label=None,
        )

    matched_blackhole = [
        acc
        for acc in pcie_accelerators
        if acc["vendor_id"].lower() == "1e52"
        and acc["device_id"].lower() not in NON_BLACKHOLE_TT_DEVICES
    ]
    matched_hailo = [acc for acc in pcie_accelerators if acc["vendor_id"].lower() == "1e60"]
    matched_gpu = [
        acc for acc in pcie_accelerators if acc["vendor_id"].lower() in GPU_ACCELERATOR_VENDORS
    ]

    def _build_ai_hw_assertion(pcie_slot_id: str) -> AssertionResult:
        native_slot_id = (
            "ORT-03_NATIVE_NPU" if pcie_slot_id.startswith("ORT-03_") else "ORT-03B_NATIVE_NPU"
        )
        if accel_target == "blackhole":
            return _build_accelerator_link_assertion(
                pcie_slot_id,
                matched_blackhole,
                profile,
                expected_override="Tenstorrent Blackhole PCIe accelerator (1e52:*)",
            )
        if accel_target == "hailo":
            return _build_accelerator_link_assertion(
                pcie_slot_id,
                matched_hailo,
                profile,
                expected_override="Hailo PCIe NPU (1e60:*)",
            )
        if accel_target == "gpu":
            return _build_accelerator_link_assertion(
                pcie_slot_id,
                matched_gpu,
                profile,
                expected_override="Discrete PCIe GPU (1002:* / 10de:* / 8086:*)",
            )
        if accel_target == "native":
            return _build_native_npu_assertion(native_slot_id, eff_native_npu, profile)

        # accel_target is None (lazy --tune ai)
        if pcie_accelerators:
            return _build_accelerator_link_assertion(pcie_slot_id, pcie_accelerators, profile)
        if eff_native_npu["present"]:
            return _build_native_npu_assertion(native_slot_id, eff_native_npu, profile)
        if is_accel_persona:
            return _build_accelerator_link_assertion(
                pcie_slot_id,
                (),
                profile,
                missing_status="FAIL",
            )
        return _build_accelerator_link_assertion(
            pcie_slot_id,
            (),
            profile,
            missing_status="WARN",
            missing_actual="none detected (lazy --tune ai; no PCIe or onboard accelerator)",
        )

    # ORT-03 & ORT-03B: Primary Storage (PCIe NVMe/Accel vs SDMMC/Wireless Coprocessor)
    ort_03_checks: list[AssertionResult] = []
    if not profile.has_pcie:
        ort_03_checks.append(_build_sdmmc_storage_assertion(eff_sd, profile.pcie_desc))

        if profile.slug == "espressif-esp32p4":
            c6_disabled_eff = (
                c6_sdio_disabled
                or bool(
                    wireless_coprocessor
                    and wireless_coprocessor.get("disabled_by_quirk")
                )
                or (_is_explicit_flag("RVDK_C6_SDIO_DISABLED", node_env, active_env) is True)
                or (_is_explicit_flag("C6_SDIO_DISABLED", node_env, active_env) is True)
                or (_is_explicit_flag("RVDK_C6_SDIO_ENABLED", node_env, active_env) is False)
                or (_is_explicit_flag("C6_SDIO_ENABLED", node_env, active_env) is False)
            )
            c6_present = (
                bool(wireless_coprocessor and wireless_coprocessor.get("present"))
                and not c6_disabled_eff
            )
            wired_nic = not _is_wireless_iface(primary_nic.name)
            wired_up = wired_nic and primary_nic.operstate == "UP"
            wired_healthy = wired_nic and primary_nic.healthy

            if c6_disabled_eff:
                c6_status: AssertionStatus = "WARN" if wired_up else "FAIL"
                c6_actual = (
                    f"C6 SDIO disabled by quirk; RMII {primary_nic.name} UP"
                    if wired_up
                    else "C6 SDIO disabled by quirk and RMII Ethernet DOWN"
                )
            elif c6_present:
                assert wireless_coprocessor is not None
                c6_chip = str(wireless_coprocessor.get("chip") or "esp32-c6")
                c6_trans = str(wireless_coprocessor.get("transport") or "sdio")
                c6_iface = str(wireless_coprocessor.get("interface") or "sdio")
                c6_state = str(wireless_coprocessor.get("operstate") or "UP")
                c6_status = "PASS"
                c6_actual = f"{c6_chip} via {c6_trans} ({c6_iface}, {c6_state})"
            elif wired_healthy:
                c6_status = "PASS"
                c6_actual = f"RMII Ethernet {primary_nic.name} healthy (no C6 SDIO detected)"
            else:
                c6_status = "FAIL"
                c6_actual = "missing (no ESP32-C6 SDIO co-processor or healthy RMII NIC)"

            ort_03_checks.append(
                {
                    "id": "ORT-03B_ESP32_C6_SDIO",
                    "description": (
                        "Onboard ESP32-C6 Wi-Fi 6 SDIO Co-Processor or RMII Ethernet Readiness"
                    ),
                    "expected": "ESP32-C6 SDIO present or RMII wired NIC healthy",
                    "actual": c6_actual,
                    "status": c6_status,
                }
            )
        if not ignore_accelerators:
            ort_03_checks.append(_build_ai_hw_assertion("ORT-03B_PCIE_ACCELERATOR_LINK"))
    elif nvme_present:
        link_speed_raw = nvme_info.get("pcie_link_speed")
        link_width_raw = nvme_info.get("pcie_link_width")
        actual_gt_s = parse_gt_per_sec(
            str(link_speed_raw) if link_speed_raw is not None else None
        )
        actual_width = parse_pcie_width(
            str(link_width_raw) if link_width_raw is not None else None
        )
        is_generic = profile.slug.startswith("generic-")
        if link_speed_raw is None:
            pcie_status: AssertionStatus = "PASS" if is_generic else "WARN"
        elif link_width_raw is None and not is_generic:
            pcie_status = "WARN"
        elif actual_gt_s >= profile.min_gt_s and (
            actual_width >= profile.min_width or (is_generic and actual_width == 0)
        ):
            pcie_status = "PASS"
        else:
            pcie_status = "WARN"
        ort_03_checks.append(
            {
                "id": "ORT-03_PCIE_NVME_LINK",
                "description": profile.pcie_desc,
                "expected": f">= {profile.min_gt_s:.1f} GT/s PCIe | >= x{profile.min_width}",
                "actual": (
                    f"{link_speed_raw if link_speed_raw is not None else 'unknown'} | "
                    f"x{link_width_raw if link_width_raw is not None else '?'}"
                ),
                "status": pcie_status,
            }
        )
        if not ignore_accelerators:
            ort_03_checks.append(_build_ai_hw_assertion("ORT-03B_PCIE_ACCELERATOR_LINK"))
    elif not enable_pg and not enable_nfs and normalized_role in ("devbox", "mulebox"):
        role_title = "MuleBox" if normalized_role == "mulebox" else "DevBox"
        if eff_sd["device"]:
            ort_03_checks.append(
                _build_sdmmc_storage_assertion(
                    eff_sd,
                    f"Primary SDMMC Boot/Root Media Present (NVMe optional for {normalized_role})",
                )
            )
            if not ignore_accelerators:
                ort_03_checks.append(_build_ai_hw_assertion("ORT-03B_PCIE_ACCELERATOR_LINK"))
        elif not ignore_accelerators:
            ort_03_checks.append(_build_ai_hw_assertion("ORT-03_PCIE_ACCELERATOR_LINK"))
        elif base_tune == "base":
            ort_03_checks.append(
                {
                    "id": "ORT-03_STORAGE_OPTIONAL",
                    "description": f"Primary NVMe Optional for {role_title} Base Tune",
                    "expected": f"optional (NVMe not required for {normalized_role} base tune)",
                    "actual": f"NVMe optional for {normalized_role} base tune",
                    "status": "PASS",
                }
            )
        else:
            ort_03_checks.append(
                {
                    "id": "ORT-03_PCIE_NVME_LINK",
                    "description": profile.pcie_desc,
                    "expected": f">= {profile.min_gt_s:.1f} GT/s PCIe | >= x{profile.min_width}",
                    "actual": "missing",
                    "status": "FAIL",
                }
            )
    elif is_accel_persona and not ignore_accelerators and not enable_pg and not enable_nfs:
        ort_03_checks.append(_build_ai_hw_assertion("ORT-03_PCIE_ACCELERATOR_LINK"))
    else:
        ort_03_checks.append(
            {
                "id": "ORT-03_PCIE_NVME_LINK",
                "description": profile.pcie_desc,
                "expected": f">= {profile.min_gt_s:.1f} GT/s PCIe | >= x{profile.min_width}",
                "actual": "missing",
                "status": "FAIL",
            }
        )
        if not ignore_accelerators:
            ort_03_checks.append(_build_ai_hw_assertion("ORT-03B_PCIE_ACCELERATOR_LINK"))

    next_idx = 4 + len(raid_ort_checks)
    nic_tag = re.sub(r"[^A-Z0-9]", "_", primary_nic.name.upper())
    if primary_nic.healthy:
        nic_actual = "UP (global IPv4)"
    elif primary_nic.operstate == "UP":
        nic_actual = "UP (no global IPv4)"
    else:
        nic_actual = "DOWN"

    bus_health_desc = (
        "Zero PCIe AER, NVMe I/O, or USB Bus Reset Errors in dmesg"
        if profile.has_pcie
        else "Zero SDMMC I/O, SDIO, or USB Bus Reset Errors in dmesg"
    )

    checks: list[AssertionResult] = [
        {
            "id": "ORT-01_CPU_HARTS",
            "description": profile.cpu_desc,
            "expected": harts_expected,
            "actual": hart_count,
            "status": harts_status,
        },
        {
            "id": profile.ram_check_id,
            "description": profile.ram_desc,
            "expected": f">= {profile.ram_floor_kb} kB",
            "actual": f"{total_ram_kb} kB",
            "status": ram_status,
        },
        *ort_03_checks,
        *raid_ort_checks,
        {
            "id": f"ORT-{next_idx:02d}_PRIMARY_NIC_{nic_tag}",
            "description": (
                f"Primary SoC NIC ({primary_nic.name}) Carrier UP with Global IPv4 Lease"
            ),
            "expected": "UP with global IPv4",
            "actual": nic_actual,
            "status": "PASS" if primary_nic.healthy else "FAIL",
        },
        {
            "id": f"ORT-{next_idx + 1:02d}_THERMAL_IDLE_FLOOR",
            "description": f"Quiescent SoC Thermal Ceiling Below {profile.thermal_ceiling_c:.1f} C",
            "expected": f"< {profile.thermal_ceiling_c:.1f} C",
            "actual": f"{soc_peak_c} C" if soc_peak_c is not None else "no sensor",
            "status": (
                "PASS"
                if (soc_peak_c is not None and soc_peak_c < profile.thermal_ceiling_c)
                else "WARN"
            ),
        },
        {
            "id": f"ORT-{next_idx + 2:02d}_KERNEL_BUS_HEALTH",
            "description": bus_health_desc,
            "expected": 0,
            "actual": len(bus_errors),
            "status": "PASS" if len(bus_errors) == 0 else "WARN",
        },
    ]

    # Stage-Aware Day-1 / Converged Assertions
    if is_day1_stage(stage):
        if profile.has_pcie:
            nvme_dev_raw = nvme_info.get("device")
            nvme_dev_str = str(nvme_dev_raw).strip() if nvme_dev_raw else None
            nvme_backs_os = bool(nvme_info.get("backs_os_rootfs")) or _nvme_device_backs_os(
                nvme_dev_str, block_devices
            )
            if nvme_present and not nvme_backs_os:
                logical_bs = str(nvme_info.get("logical_block_size_bytes") or "unknown")
                checks.append(
                    {
                        "id": "ORT-D1_NVME_4KN",
                        "description": "Primary NVMe Formatted to 4Kn Logical Sector Alignment",
                        "expected": "4096",
                        "actual": logical_bs,
                        "status": "PASS" if logical_bs == "4096" else "FAIL",
                    }
                )

            skip_optional_nvme_mount = (
                (is_accel_persona or normalized_role in ("devbox", "mulebox"))
                and not nvme_present
                and not enable_pg
                and not enable_nfs
            )
            skip_os_nvme_mount = nvme_backs_os and not (
                nvme_mount_info is not None and bool(nvme_mount_info.get("mounted"))
            )
            if (
                (nvme_present or enable_pg or enable_nfs)
                and not skip_optional_nvme_mount
                and not skip_os_nvme_mount
                and nvme_mount_info is not None
            ):
                pure_nfs_nvme = not enable_pg and enable_nfs and not with_raid
                allow_ext4 = profile.slug == "starfive-jh7110" or not xfs_supported
                if pure_nfs_nvme:
                    allowed_fstypes: tuple[str, ...] = ("btrfs", "xfs", "ext4")
                    desc_fs = "Btrfs/XFS/ext4"
                else:
                    allowed_fstypes = ("xfs", "ext4") if allow_ext4 else ("xfs",)
                    desc_fs = "XFS/ext4" if allow_ext4 else "XFS"
                xfs_mounted = bool(nvme_mount_info.get("mounted"))
                raw_fstype = nvme_mount_info.get("fstype")
                xfs_fstype = (
                    raw_fstype.strip().lower()
                    if isinstance(raw_fstype, str) and raw_fstype.strip()
                    else None
                )
                xfs_ok = xfs_mounted and xfs_fstype in allowed_fstypes
                checks.append(
                    {
                        "id": "ORT-D1_NVME_XFS_MOUNT",
                        "description": (
                            f"Primary NVMe Data Volume ({mount_point}) Mounted as {desc_fs}"
                        ),
                        "expected": f"mounted ({' | '.join(allowed_fstypes)})",
                        "actual": (
                            f"mounted ({xfs_fstype or 'unknown'})"
                            if xfs_mounted
                            else "unmounted"
                        ),
                        "status": "PASS" if xfs_ok else "FAIL",
                    }
                )
        elif profile.storage_bus == "sdmmc":
            sd_mounted = bool(eff_sd["mounted"])
            sd_fstype_raw = eff_sd["fstype"]
            sd_fstype = sd_fstype_raw.strip().lower() if sd_fstype_raw else None
            sd_mount_ok = sd_mounted and sd_fstype in _ALLOWED_SD_FSTYPES
            sd_mp = eff_sd["mountpoint"] or "/sdcard"
            checks.append(
                {
                    "id": "ORT-D1_SD_MOUNT",
                    "description": (
                        f"Primary SDMMC Volume ({sd_mp}) Mounted (vfat/fat32/ext4/littlefs)"
                    ),
                    "expected": "mounted (vfat | fat32 | ext4 | littlefs)",
                    "actual": (
                        f"mounted ({sd_fstype or 'unknown'})" if sd_mounted else "unmounted"
                    ),
                    "status": "PASS" if sd_mount_ok else "FAIL",
                }
            )

        if not profile.has_mmu:
            if enable_pg:
                checks.append(
                    {
                        "id": "ORT-D1_POSTGRES_ACTIVE",
                        "description": "PostgreSQL 18 Systemd Service Active",
                        "expected": "disabled (unsupported on nommu riscv32)",
                        "actual": "ENABLE_POSTGRES=true (unsupported on nommu riscv32)",
                        "status": "FAIL",
                    }
                )
        elif enable_pg:
            pg_active = bool(postgres_state.get("systemd_service_active"))
            checks.append(
                {
                    "id": "ORT-D1_POSTGRES_ACTIVE",
                    "description": "PostgreSQL 18 Systemd Service Active",
                    "expected": "active",
                    "actual": "active" if pg_active else "inactive",
                    "status": "PASS" if pg_active else "FAIL",
                }
            )

            raw_params = postgres_state.get("active_runtime_parameters")
            pg_params = raw_params if isinstance(raw_params, Mapping) else {}
            io_method = str(pg_params.get("io_method") or "unavailable")
            checks.append(
                {
                    "id": "ORT-D1_POSTGRES_IO_URING",
                    "description": "PostgreSQL 18 Asynchronous I/O Method Set to io_uring",
                    "expected": "io_uring",
                    "actual": io_method,
                    "status": "PASS" if io_method == "io_uring" else "FAIL",
                }
            )

            hp_key_present = "vm.nr_hugepages" in sysctl_baseline
            hp_raw = str(sysctl_baseline.get("vm.nr_hugepages") or "").strip()
            hp_pg_status = str(pg_params.get("huge_pages_status") or "unavailable").strip().lower()
            if hp_key_present and hp_raw == "":
                # Kernel compiled without CONFIG_HUGETLBFS (e.g., RockOS 6.6.88-win2030)
                hp_ok = hp_pg_status in ("off", "on")
                hp_expected = (
                    "vm.nr_hugepages > 0 and huge_pages_status = on "
                    "(or kernel lacks CONFIG_HUGETLBFS)"
                )
                hp_actual = f"kernel lacks CONFIG_HUGETLBFS (huge_pages_status={hp_pg_status})"
            else:
                hp_val = int(hp_raw) if hp_raw.isdigit() else 0
                hp_ok = hp_val > 0 and hp_pg_status == "on"
                hp_expected = "vm.nr_hugepages > 0 and huge_pages_status = on"
                hp_actual = f"vm.nr_hugepages={hp_val}, huge_pages_status={hp_pg_status}"
            checks.append(
                {
                    "id": "ORT-D1_VM_HUGEPAGES",
                    "description": (
                        "Static Linux Kernel HugePages Allocated and Active in PostgreSQL"
                    ),
                    "expected": hp_expected,
                    "actual": hp_actual,
                    "status": "PASS" if hp_ok else "FAIL",
                }
            )

        if with_raid:
            if raid_mount_checks:
                for arr_name, arr_mount, m_info, btrfs_stats in raid_mount_checks:
                    arr_tag = re.sub(r"[^A-Z0-9]", "_", arr_name.upper())
                    b_mounted = bool(m_info.get("mounted"))
                    b_fstype = m_info.get("fstype")
                    b_mount_ok = b_mounted and b_fstype == "btrfs"
                    checks.append(
                        {
                            "id": f"ORT-D1_{arr_tag}_BTRFS_MOUNT",
                            "description": (
                                f"{arr_name} Btrfs RAID Volume ({arr_mount}) Mounted as btrfs"
                            ),
                            "expected": "mounted (btrfs)",
                            "actual": (
                                f"mounted ({b_fstype or 'unknown'})" if b_mounted else "unmounted"
                            ),
                            "status": "PASS" if b_mount_ok else "FAIL",
                        }
                    )

                    stats_ok = bool(btrfs_stats.get("stats_available"))
                    total_errs = int(btrfs_stats.get("total_errors") or 0)
                    nonzero = btrfs_stats.get("nonzero_errors") or []
                    if stats_ok and total_errs == 0:
                        stats_actual = "0 errors"
                        stats_status: AssertionStatus = "PASS"
                    elif stats_ok:
                        stats_actual = f"{total_errs} errors ({', '.join(nonzero)})"
                        stats_status = "FAIL"
                    else:
                        stats_actual = str(btrfs_stats.get("error") or "unavailable")
                        stats_status = "FAIL"
                    checks.append(
                        {
                            "id": f"ORT-D1_{arr_tag}_BTRFS_STATS",
                            "description": (
                                f"{arr_name} Btrfs Device Error Counters Zero ({arr_mount})"
                            ),
                            "expected": "0 errors",
                            "actual": stats_actual,
                            "status": stats_status,
                        }
                    )
            else:
                checks.append(
                    {
                        "id": "ORT-D1_RAID_BTRFS_MOUNT",
                        "description": "Configured Btrfs RAID Vault Mounted",
                        "expected": "mounted (btrfs)",
                        "actual": "WITH_RAID=true but RAID_ARRAYS_JSON is empty",
                        "status": "FAIL",
                    }
                )

        if enable_mqtt:
            mqtt_required = _is_explicit_flag("REQUIRE_MQTT_BROKER", node_env, active_env) is True

            raw_mqtt = broker_services_state.get("mosquitto_mqtt")
            mqtt_map = raw_mqtt if isinstance(raw_mqtt, Mapping) else {}
            mqtt_active = bool(mqtt_map.get("systemd_service_active"))
            mqtt_fail_status: AssertionStatus = "FAIL" if mqtt_required else "WARN"
            checks.append(
                {
                    "id": "ORT-D1_MQTT_ACTIVE",
                    "description": "Mosquitto MQTT Broker Systemd Service Active",
                    "expected": "active" if mqtt_required else "active (optional/supplemental)",
                    "actual": "active" if mqtt_active else "inactive",
                    "status": "PASS" if mqtt_active else mqtt_fail_status,
                }
            )

        if enable_nfs:
            raw_nfs = broker_services_state.get("nfs_v4_server")
            nfs_map = raw_nfs if isinstance(raw_nfs, Mapping) else {}
            nfs_active = bool(nfs_map.get("systemd_service_active"))
            checks.append(
                {
                    "id": "ORT-D1_NFS_ACTIVE",
                    "description": "NFSv4 Vault Exporter Systemd Service Active",
                    "expected": "active",
                    "actual": "active" if nfs_active else "inactive",
                    "status": "PASS" if nfs_active else "FAIL",
                }
            )

        if not ignore_accelerators:
            rt_map = accelerator_runtime or {}
            if accel_target == "blackhole":
                checks.append(
                    _build_tenstorrent_runtime_assertion(
                        rt_map,
                        hw_present=bool(matched_blackhole),
                    )
                )
            elif accel_target == "hailo":
                checks.append(
                    _build_hailo_runtime_assertion(
                        rt_map,
                        hw_present=bool(matched_hailo),
                    )
                )
            elif accel_target == "gpu":
                checks.append(
                    _build_gpu_runtime_assertion(
                        rt_map,
                        hw_present=bool(matched_gpu),
                    )
                )
            elif accel_target == "native":
                checks.append(_build_native_npu_runtime_assertion(eff_native_npu, profile))
            else:
                detected_vendors = {acc["vendor_id"].lower() for acc in pcie_accelerators}
                if pcie_accelerators:
                    if "1e60" in detected_vendors:
                        checks.append(_build_hailo_runtime_assertion(rt_map))
                    if "1e52" in detected_vendors:
                        checks.append(_build_tenstorrent_runtime_assertion(rt_map))
                    if any(v in GPU_ACCELERATOR_VENDORS for v in detected_vendors):
                        checks.append(_build_gpu_runtime_assertion(rt_map))
                elif eff_native_npu["present"]:
                    checks.append(_build_native_npu_runtime_assertion(eff_native_npu, profile))

    return checks


def _collect_local_users() -> tuple[list[dict[str, Any]], int, int]:
    human_users: list[dict[str, Any]] = []
    system_users_count = 0
    all_groups = grp.getgrall()
    for user in pwd.getpwall():
        if user.pw_uid == 0 or (1000 <= user.pw_uid < 65534):
            user_groups = [g.gr_name for g in all_groups if user.pw_name in g.gr_mem]
            try:
                primary_grp = grp.getgrgid(user.pw_gid).gr_name
            except KeyError:
                primary_grp = str(user.pw_gid)
            human_users.append(
                {
                    "username": user.pw_name,
                    "uid": user.pw_uid,
                    "gid": user.pw_gid,
                    "primary_group": primary_grp,
                    "supplementary_groups": user_groups,
                    "home": user.pw_dir,
                    "shell": user.pw_shell,
                }
            )
        else:
            system_users_count += 1
    return human_users, system_users_count, len(all_groups)


def collect_snapshot(
    probe: SystemProbe,
    *,
    soc: str | None = None,
    stage: str = "day0-pre-forge",
    node_env: Mapping[str, str] | None = None,
    kit_env: Mapping[str, str] | None = None,
    window_sec: float = 5.0,
    interval_sec: float = 0.5,
    now_utc: datetime.datetime | None = None,
    env: Mapping[str, str] | None = None,
    role_override: str | None = None,
    tune_override: str | None = None,
    config_path: str | None = None,
) -> tuple[dict[str, Any], PrimaryNicStatus, str, str]:
    """Collect a full, signed CTD hardware baseline snapshot using the supplied SystemProbe."""
    active_env = os.environ if env is None else env
    is_proxied = isinstance(probe, HostProxiedTelemetryProbe)
    resolved_kit = (
        dict(kit_env)
        if kit_env is not None
        else ({} if is_proxied else load_kv_file(SYSTEM_KIT_ENV_PATH))
    )
    resolved_node_env = dict(node_env) if node_env is not None else {}

    dt_model = (probe.read_text("/proc/device-tree/model") or "").rstrip("\x00")
    requested_soc = (
        soc
        or active_env.get("BRAKERRAK_TARGET")
        or resolved_kit.get("RVDK_SOC_SLUG")
    )
    profile = resolve_profile(requested_soc, dt_model=dt_model)
    soc_slug = profile.slug

    proxied_role = probe.node_role if isinstance(probe, HostProxiedTelemetryProbe) else None
    raw_role = (
        role_override
        or active_env.get("NODE_ROLE")
        or resolved_node_env.get("NODE_ROLE")
        or proxied_role
        or "devbox"
    )
    node_role = normalize_role(raw_role) or raw_role.strip().lower()
    deeptune_raw = None if is_proxied else probe.read_text(SYSTEM_DEEPTUNE_ENV_PATH)
    deeptune_env = parse_kv_content(deeptune_raw) if deeptune_raw else {}
    effective_tune = resolve_tune_profile(
        raw_role,
        resolved_node_env,
        env=active_env,
        deeptune_env=deeptune_env,
        tune_override=tune_override,
    )
    ignore_accelerators = should_ignore_accelerators(node_role, effective_tune)
    with_raid = (
        (active_env.get("WITH_RAID") or resolved_node_env.get("WITH_RAID") or "false")
        .strip()
        .lower()
        == "true"
    )
    mount_point = (
        active_env.get("MOUNT_POINT")
        or resolved_node_env.get("MOUNT_POINT")
        or "/mnt/nvme_pgdata"
    ).strip() or "/mnt/nvme_pgdata"
    nfs_mount_point = (
        active_env.get("NFS_MOUNT_POINT")
        or resolved_node_env.get("NFS_MOUNT_POINT")
        or "/mnt/nfs_vault"
    ).strip() or "/mnt/nfs_vault"
    raid_arrays_cfg = get_raid_arrays_config(resolved_node_env, active_env)

    ts = now_utc or datetime.datetime.now(datetime.UTC)
    epoch_sec = int(ts.timestamp())
    iso_full = ts.strftime("%Y-%m-%dT%H:%M:%SZ")

    quiescent = sample_quiescent_metrics(probe, window_sec, interval_sec)
    harts = parse_cpuinfo_harts(probe.read_text("/proc/cpuinfo") or "")
    native_npu_info = inspect_native_npu(profile, probe, harts)

    caches: list[dict[str, Any]] = []
    for cdir in probe.glob_paths("/sys/devices/system/cpu/cpu0/cache/index*"):
        caches.append(
            {
                "index": os.path.basename(cdir),
                "level": probe.read_text(f"{cdir}/level"),
                "type": probe.read_text(f"{cdir}/type"),
                "size": probe.read_text(f"{cdir}/size"),
                "ways_of_associativity": probe.read_text(f"{cdir}/ways_of_associativity"),
                "coherency_line_size": probe.read_text(f"{cdir}/coherency_line_size"),
                "shared_cpu_list": probe.read_text(f"{cdir}/shared_cpu_list"),
            }
        )

    nvme_dev = (
        active_env.get("NVME_DEV") or resolved_node_env.get("NVME_DEV") or "/dev/nvme0n1"
    ).strip() or "/dev/nvme0n1"
    nvme_short = os.path.basename(nvme_dev)
    nvme_ctrl = re.sub(r"n[0-9]+$", "", nvme_short)
    nvme_present = profile.has_pcie and probe.path_exists(f"/sys/block/{nvme_short}")
    raw_size_sectors = probe.read_text(f"/sys/block/{nvme_short}/size") if nvme_present else None
    size_bytes = (
        int(raw_size_sectors) * 512
        if (nvme_present and raw_size_sectors and raw_size_sectors.isdigit())
        else 0
    )
    nvme_info: dict[str, Any] = {
        "device": nvme_dev if nvme_present else None,
        "model": probe.read_text(f"/sys/block/{nvme_short}/device/model") if nvme_present else None,
        "serial": (
            probe.read_text(f"/sys/block/{nvme_short}/device/serial") if nvme_present else None
        ),
        "firmware_rev": (
            probe.read_text(f"/sys/block/{nvme_short}/device/firmware_rev")
            if nvme_present
            else None
        ),
        "pcie_link_speed": (
            probe.read_text(f"/sys/class/nvme/{nvme_ctrl}/device/current_link_speed")
            if nvme_present
            else None
        ),
        "pcie_link_width": (
            probe.read_text(f"/sys/class/nvme/{nvme_ctrl}/device/current_link_width")
            if nvme_present
            else None
        ),
        "max_link_speed": (
            probe.read_text(f"/sys/class/nvme/{nvme_ctrl}/device/max_link_speed")
            if nvme_present
            else None
        ),
        "max_link_width": (
            probe.read_text(f"/sys/class/nvme/{nvme_ctrl}/device/max_link_width")
            if nvme_present
            else None
        ),
        "logical_block_size_bytes": (
            probe.read_text(f"/sys/block/{nvme_short}/queue/logical_block_size")
            if nvme_present
            else None
        ),
        "physical_block_size_bytes": (
            probe.read_text(f"/sys/block/{nvme_short}/queue/physical_block_size")
            if nvme_present
            else None
        ),
        "size_bytes": size_bytes,
    }

    lsblk_res = probe.run_cmd(
        [
            "lsblk",
            "-J",
            "-b",
            "-o",
            (
                "NAME,PATH,SIZE,TYPE,TRAN,ROTA,VENDOR,MODEL,SERIAL,REV,"
                "LOG-SEC,PHY-SEC,FSTYPE,LABEL,PARTLABEL,UUID,PARTUUID,MOUNTPOINT"
            ),
        ]
    )
    block_devices: list[dict[str, Any]] = []
    if lsblk_res.ok and lsblk_res.stdout:
        try:
            parsed_lsblk: Any = json.loads(lsblk_res.stdout)
            if isinstance(parsed_lsblk, dict) and isinstance(
                parsed_lsblk.get("blockdevices"), list
            ):
                block_devices = [
                    d for d in parsed_lsblk["blockdevices"] if isinstance(d, dict)
                ]
        except json.JSONDecodeError:
            block_devices = []

    nvme_info["backs_os_rootfs"] = bool(
        nvme_present and _nvme_device_backs_os(nvme_dev, block_devices)
    )

    usb_raid_arrays: dict[str, dict[str, Any]] = {}
    raid_ort_checks: list[AssertionResult] = []
    raid_mount_checks: list[tuple[str, str, MountInfo, BtrfsDeviceStatsInfo]] = []
    day1_mode = is_day1_stage(stage)

    for idx, arr_cfg in enumerate(raid_arrays_cfg, start=4):
        arr_name = str(arr_cfg.get("name", f"Array{idx}"))
        arr_id = str(arr_cfg.get("id") or arr_name.lower())
        arr_type = str(arr_cfg.get("type", "vault"))
        arr_label = str(arr_cfg.get("label", ""))
        arr_mount = str(arr_cfg.get("mount", "")).strip()
        expected_disks = int(arr_cfg.get("disks", 4))
        min_b = int(arr_cfg.get("min_bytes", 0))
        max_b = int(arr_cfg.get("max_bytes", 0))

        explicit_raw = arr_cfg.get("devices")
        explicit_devices: set[str] = set()
        if isinstance(explicit_raw, list):
            explicit_devices = {str(dev).strip() for dev in explicit_raw if str(dev).strip()}
        has_explicit_devices = bool(explicit_devices)

        matched_disks: list[dict[str, Any]] = []
        for bd in block_devices:
            if bd.get("type") != "disk":
                continue
            if _is_protected_os_disk(bd):
                continue
            sz = int(bd.get("size") or 0)
            if has_explicit_devices:
                bd_path = str(bd.get("path") or "").strip()
                bd_name = str(bd.get("name") or "").strip()
                if bd_path not in explicit_devices and bd_name not in explicit_devices:
                    continue
            else:
                if not _is_rotational_disk(bd):
                    continue
                if not (min_b <= sz <= max_b):
                    continue
            matched_disks.append(
                {
                    "path": bd.get("path"),
                    "size_bytes": sz,
                    "model": bd.get("model"),
                    "serial": bd.get("serial"),
                    "tran": bd.get("tran"),
                    "rota": bd.get("rota"),
                }
            )

        arr_mount_info = (
            inspect_mount_fstype(arr_mount, probe)
            if arr_mount
            else MountInfo(mountpoint="", mounted=False, fstype=None)
        )
        if day1_mode and arr_mount_info["mounted"] and arr_mount_info["fstype"] == "btrfs":
            btrfs_stats = inspect_btrfs_device_stats(arr_mount, probe)
        else:
            btrfs_stats = BtrfsDeviceStatsInfo(
                mountpoint=arr_mount,
                stats_available=False,
                total_errors=0,
                nonzero_errors=[],
                error="not mounted as btrfs" if arr_mount else "missing mount path",
            )

        arr_entry: dict[str, Any] = {
            "name": arr_name,
            "type": arr_type,
            "label": arr_label,
            "mount": arr_mount,
            "expected_disks": expected_disks,
            "detected_disks_count": len(matched_disks),
            "mounted": arr_mount_info["mounted"],
            "fstype": arr_mount_info["fstype"],
            "detected_disks": matched_disks,
        }
        if day1_mode:
            arr_entry["btrfs_device_stats"] = btrfs_stats
        usb_raid_arrays[arr_id] = arr_entry

        if with_raid:
            raid_mount_checks.append((arr_name, arr_mount, arr_mount_info, btrfs_stats))

        chk_id = f"ORT-{idx:02d}_{re.sub(r'[^A-Z0-9]', '_', arr_name.upper())}_ARRAY_JBOD"
        raid_ort_checks.append(
            {
                "id": chk_id,
                "description": (
                    f"{arr_name} ({arr_type}): {expected_disks}x Rotational Disks "
                    f"Enumerated ({arr_label})"
                ),
                "expected": expected_disks,
                "actual": len(matched_disks),
                "status": "PASS" if len(matched_disks) == expected_disks else "WARN",
            }
        )

    lsusb_tree = probe.run_cmd(["lsusb", "-t"]).stdout
    usb_superspeed_5000m = "5000M" in lsusb_tree
    if raid_arrays_cfg:
        usb_ort_idx = 4 + len(raid_ort_checks)
        raid_ort_checks.append(
            {
                "id": f"ORT-{usb_ort_idx:02d}_USB3_SUPERSPEED",
                "description": profile.usb_desc,
                "expected": "5000M SuperSpeed present",
                "actual": "5000M detected" if usb_superspeed_5000m else "No 5000M devices detected",
                "status": "PASS" if usb_superspeed_5000m else "WARN",
            }
        )

    pci_raw = probe.run_cmd(["lspci", "-nn"]).stdout
    pci_lines = [line for line in pci_raw.splitlines() if line.strip()]
    pcie_accelerators = detect_pcie_accelerators(pci_lines, probe)

    ip_addr_res = probe.run_cmd(["ip", "-j", "addr", "show"])
    ip_route_res = probe.run_cmd(["ip", "-j", "route", "show"])
    net_ifaces: list[dict[str, Any]] = []
    net_routes: list[dict[str, Any]] = []
    if ip_addr_res.ok and ip_addr_res.stdout:
        try:
            parsed_ifaces: Any = json.loads(ip_addr_res.stdout)
            if isinstance(parsed_ifaces, list):
                net_ifaces = [i for i in parsed_ifaces if isinstance(i, dict)]
        except json.JSONDecodeError:
            pass
    if ip_route_res.ok and ip_route_res.stdout:
        try:
            parsed_routes: Any = json.loads(ip_route_res.stdout)
            if isinstance(parsed_routes, list):
                net_routes = [r for r in parsed_routes if isinstance(r, dict)]
        except json.JSONDecodeError:
            pass

    primary_nic = detect_primary_nic(net_ifaces, net_routes, resolved_kit)

    dmesg_res = probe.run_cmd(["dmesg"], use_sudo=True)
    bus_errors: list[str] = []
    if dmesg_res.ok and dmesg_res.stdout:
        for line in dmesg_res.stdout.splitlines():
            if _BUS_ERROR_RE.search(line):
                bus_errors.append(line)

    human_users: list[dict[str, Any]]
    if is_proxied:
        human_users, system_users_count, total_groups_count = [], 0, 0
    else:
        human_users, system_users_count, total_groups_count = _collect_local_users()

    ps_res = probe.run_cmd(
        ["ps", "-eo", "pid,ppid,user,stat,pcpu,pmem,rss,comm,args", "--sort=-rss"]
    )
    ps_lines = ps_res.stdout.splitlines() if ps_res.ok and ps_res.stdout else []
    top_processes: list[dict[str, Any]] = []
    for line in ps_lines[1:36]:
        parts = line.split(None, 8)
        if len(parts) >= 9:
            try:
                top_processes.append(
                    {
                        "pid": int(parts[0]),
                        "ppid": int(parts[1]),
                        "user": parts[2],
                        "stat": parts[3],
                        "cpu_pct": float(parts[4]),
                        "mem_pct": float(parts[5]),
                        "rss_kb": int(parts[6]),
                        "comm": parts[7],
                        "args": parts[8],
                    }
                )
            except ValueError:
                continue

    dpkg_res = probe.run_cmd(
        ["dpkg-query", "-W", "-f=${Package}\t${Version}\t${Architecture}\t${Status}\n"]
    )
    dpkg_raw = dpkg_res.stdout if dpkg_res.ok else ""
    packages: list[dict[str, str]] = []
    for line in dpkg_raw.splitlines():
        cols = line.split("\t")
        if len(cols) >= 4 and "install ok installed" in cols[3]:
            packages.append({"name": cols[0], "version": cols[1], "arch": cols[2]})
    pkg_hash = hashlib.sha256(dpkg_raw.encode("utf-8")).hexdigest()

    postgres_state = inspect_postgres_state(probe)
    broker_services_state = inspect_databroker_services(resolved_node_env, probe)
    sysctl_baseline = read_sysctl_baseline(probe)

    def _first_line(cmd: Sequence[str], default: str = "not_installed") -> str:
        res = probe.run_cmd(cmd)
        if not res.ok or not res.stdout:
            return default
        lines = res.stdout.splitlines()
        return lines[0] if lines else default

    toolchains = {
        "linux_kernel": probe.get_kernel_release(),
        "glibc_ldd": _first_line(["ldd", "--version"], ""),
        "systemd": _first_line(["systemctl", "--version"], ""),
        "python3": _first_line(["python3", "--version"]),
        "gcc": _first_line(["gcc", "--version"]),
        "git": _first_line(["git", "--version"]),
        "go": _first_line(["go", "version"]),
        "openssl": _first_line(["openssl", "version"]),
        "postgres_psql": postgres_state["psql_client_version"],
        "nvme_cli": _first_line(["nvme", "--version"]),
        "mdadm": _first_line(["mdadm", "--version"]),
    }

    accelerator_runtime = (
        inspect_accelerator_runtime(pcie_accelerators, probe)
        if (day1_mode and profile.has_pcie and not ignore_accelerators)
        else {}
    )
    nvme_mount_info = (
        inspect_mount_fstype(mount_point, probe) if (day1_mode and profile.has_pcie) else None
    )
    effective_mount_point = mount_point
    if day1_mode and profile.has_pcie and not with_raid:
        eff_enable_pg = resolve_feature_flag(
            "ENABLE_POSTGRES",
            resolved_node_env,
            node_role,
            active_env,
            effective_tune=effective_tune,
        )
        eff_enable_nfs = resolve_feature_flag(
            "ENABLE_NFS_SERVER",
            resolved_node_env,
            node_role,
            active_env,
            effective_tune=effective_tune,
        )
        if not eff_enable_pg and eff_enable_nfs and (
            nvme_mount_info is None or not nvme_mount_info["mounted"]
        ):
            nfs_info = inspect_mount_fstype(nfs_mount_point, probe)
            if nfs_info["mounted"] or mount_point == "/mnt/nvme_pgdata":
                nvme_mount_info = nfs_info
                effective_mount_point = nfs_mount_point
    sd_storage_info: SdStorageInfo | None = None
    wireless_coprocessor_info: WirelessCoprocessorInfo | None = None
    c6_disabled = False
    if profile.storage_bus == "sdmmc" or not profile.has_pcie:
        sd_storage_info = _collect_sd_storage(block_devices, probe)
        wireless_coprocessor_info, c6_disabled = _collect_wireless_coprocessor(
            net_ifaces,
            probe,
            resolved_node_env,
            active_env,
            config_path=config_path,
        )
    elif node_role in ("devbox", "mulebox") and not nvme_present:
        sd_storage_info = _collect_sd_storage(block_devices, probe)

    total_ram_kb = probe.get_total_ram_kb()
    soc_peak_c = resolve_soc_peak_temp(quiescent["thermal_zones_celsius"])
    proc_filesystems = probe.read_text("/proc/filesystems")
    xfs_supported = (
        True
        if not proc_filesystems
        else any(
            line.split()[-1] == "xfs"
            for line in proc_filesystems.splitlines()
            if line.strip()
        )
    )
    ort_checks = evaluate_assertions(
        profile=profile,
        stage=stage,
        node_role=raw_role,
        node_env=resolved_node_env,
        harts=harts,
        total_ram_kb=total_ram_kb,
        nvme_present=nvme_present,
        nvme_info=nvme_info,
        pcie_accelerators=pcie_accelerators,
        raid_ort_checks=raid_ort_checks,
        primary_nic=primary_nic,
        soc_peak_c=soc_peak_c,
        bus_errors=bus_errors,
        postgres_state=postgres_state,
        broker_services_state=broker_services_state,
        sysctl_baseline=sysctl_baseline,
        env=active_env,
        accelerator_runtime=accelerator_runtime,
        nvme_mount_info=nvme_mount_info,
        raid_mount_checks=raid_mount_checks,
        with_raid=with_raid,
        mount_point=effective_mount_point,
        sd_storage=sd_storage_info,
        wireless_coprocessor=wireless_coprocessor_info,
        block_devices=block_devices,
        c6_sdio_disabled=c6_disabled,
        xfs_supported=xfs_supported,
        tune_profile=effective_tune,
        native_npu=native_npu_info,
    )
    overall_status = compute_overall_status(ort_checks)

    uptime_raw = probe.read_text("/proc/uptime") or "0 0"
    uptime_token = (uptime_raw.split() or ["0"])[0]
    try:
        uptime_seconds = float(uptime_token)
    except ValueError:
        uptime_seconds = 0.0

    storage_mounts: dict[str, Any] = {}
    if nvme_mount_info is not None:
        storage_mounts[effective_mount_point] = nvme_mount_info
    if day1_mode and sd_storage_info is not None and sd_storage_info["mountpoint"]:
        sd_mp = sd_storage_info["mountpoint"]
        storage_mounts[sd_mp] = MountInfo(
            mountpoint=sd_mp,
            mounted=sd_storage_info["mounted"],
            fstype=sd_storage_info["fstype"],
        )

    raw_arch = probe.get_architecture()
    architecture = (
        profile.arch
        if (profile.arch == "riscv32" and (not raw_arch or raw_arch == "riscv64"))
        else (raw_arch or profile.arch)
    )
    raw_mmu = harts[0].get("mmu") if harts else None
    mmu_type = raw_mmu if raw_mmu is not None else ("none" if not profile.has_mmu else None)

    hardware_inventory: dict[str, Any] = {
        "device_tree_model": dt_model,
        "architecture": architecture,
        "cpu_harts_count": len(harts),
        "isa_string": harts[0].get("isa") if harts else None,
        "mmu_type": mmu_type,
        "cpu_harts": harts,
        "cache_hierarchy": caches,
        "nvme_primary": nvme_info,
        "pcie_accelerators": pcie_accelerators,
        "accelerator_runtime": accelerator_runtime,
        "native_npu": native_npu_info,
        "usb_raid_arrays": usb_raid_arrays,
        "storage_mounts": storage_mounts,
        "usb_topology_tree": lsusb_tree.splitlines(),
        "pci_devices": pci_lines,
        "block_devices": block_devices,
    }
    if profile.storage_bus == "sdmmc" and sd_storage_info is not None:
        hardware_inventory["sd_storage"] = sd_storage_info
        if wireless_coprocessor_info is not None:
            hardware_inventory["wireless_coprocessor"] = wireless_coprocessor_info

    hostname = probe.get_hostname()
    snapshot_payload: dict[str, Any] = {
        "schema_version": "drewv-ctd-manifest/v1.1",
        "artifact": {
            "id": hostname,
            "node_group": "brakerrak-nodes",
            "target_designation": f"{soc_slug} ({node_role})",
            "tune_profile": effective_tune,
            "kind": "hardware_node_baseline_snapshot",
            "stage": stage,
            "captured_at_utc": iso_full,
            "captured_at_epoch": epoch_sec,
        },
        "operational_readiness_test": {
            "overall_status": overall_status,
            "assertions": ort_checks,
        },
        "quiescent_profile": quiescent,
        "hardware_inventory": hardware_inventory,
        "os_and_kernel_state": {
            "uname": probe.get_uname(),
            "os_release": probe.read_text("/etc/os-release"),
            "proc_cmdline": probe.read_text("/proc/cmdline"),
            "uptime_seconds": uptime_seconds,
            "systemd_default_target": probe.run_cmd(["systemctl", "get-default"]).stdout,
            "cpufreq_governors": {
                os.path.basename(os.path.dirname(os.path.dirname(p))): probe.read_text(p)
                for p in probe.glob_paths(
                    "/sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor"
                )
            },
            "sysctl_baseline": sysctl_baseline,
            "dmesg_bus_events": bus_errors[-25:],
        },
        "postgresql_broker_state": postgres_state,
        "databroker_services_state": broker_services_state,
        "network_topology": {
            "hostname": hostname,
            "fqdn": probe.get_fqdn(),
            "primary_nic": primary_nic.name,
            "primary_nic_operstate": primary_nic.operstate,
            "primary_nic_has_ipv4": primary_nic.has_global_ipv4,
            "interfaces": net_ifaces,
            "routes": net_routes,
            "resolv_conf": probe.read_text("/etc/resolv.conf"),
        },
        "security_and_users": {
            "human_and_root_users": human_users,
            "system_users_count": system_users_count,
            "total_groups_count": total_groups_count,
            "sudoers_dropins": [
                os.path.basename(p) for p in probe.glob_paths("/etc/sudoers.d/*")
            ],
        },
        "runtime_processes": {
            "total_process_count": max(0, len(ps_lines) - 1),
            "top_35_by_rss_memory": top_processes,
        },
        "software_provenance": {
            "toolchains": toolchains,
            "installed_apt_packages_count": len(packages),
            "installed_apt_packages_sha256": pkg_hash,
            "installed_apt_packages": packages,
        },
    }

    sign_snapshot(snapshot_payload, redacted=False)
    return snapshot_payload, primary_nic, soc_slug, node_role


def write_json_atomic(
    path: Path,
    payload: Mapping[str, Any],
    *,
    mode: int,
    owner: UserIdentity | None = None,
) -> None:
    """Write a JSON document atomically with strict file permissions and optional root chown."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    tmp_path = Path(tmp_name)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(payload, fh, indent=2)
            fh.write("\n")
            fh.flush()
            os.fsync(fh.fileno())
        if (
            owner is not None
            and owner.uid is not None
            and owner.gid is not None
            and os.geteuid() == 0
        ):
            try:
                os.chown(tmp_path, owner.uid, owner.gid)
            except OSError:
                pass
        os.replace(tmp_path, path)
    except BaseException:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def build_snapshot_stem(node_role: str, stage: str, now_utc: datetime.datetime) -> str:
    """Construct persona-aligned snapshot filename stem across all SoCs."""
    normalized_role = normalize_role(node_role) or node_role.strip().lower()
    stem_prefix = ROLE_STEM_MAP.get(normalized_role, "brakerrak")
    safe_stage = re.sub(r"[^a-zA-Z0-9_-]", "-", stage)
    epoch_sec = int(now_utc.timestamp())
    iso_compact = now_utc.strftime("%Y%m%dT%H%M%SZ")
    return f"{stem_prefix}-snapshot-{safe_stage}-{iso_compact}-{epoch_sec}"


def write_snapshot_pair(
    raw_payload: Mapping[str, Any],
    *,
    out_dir: str | Path,
    base_stem: str,
    primary_nic: PrimaryNicStatus,
    write_public: bool = True,
    owner: UserIdentity | None = None,
) -> SnapshotOutputs:
    """Persist private (0600) and optional public redacted (0644) snapshots atomically."""
    out_root = Path(out_dir)
    out_root.mkdir(parents=True, exist_ok=True)
    if (
        owner is not None
        and owner.uid is not None
        and owner.gid is not None
        and os.geteuid() == 0
    ):
        try:
            os.chown(out_root, owner.uid, owner.gid)
        except OSError:
            pass

    sig = raw_payload.get("provenance_signature")
    raw_sha256 = (
        str(sig["canonical_payload_sha256"])
        if isinstance(sig, Mapping) and "canonical_payload_sha256" in sig
        else ""
    )

    private_path = out_root / f"{base_stem}.json"
    write_json_atomic(private_path, raw_payload, mode=0o600, owner=owner)

    public_path: Path | None = None
    public_payload: dict[str, Any] | None = None
    public_sha256: str | None = None
    if write_public:
        extra_users = (owner.username,) if owner is not None else ()
        public_payload = build_public_snapshot(
            raw_payload,
            raw_sha256,
            primary_nic.name,
            primary_nic.operstate == "UP",
            nic_has_ipv4=primary_nic.has_global_ipv4,
            extra_usernames=extra_users,
        )
        pub_sig = public_payload.get("provenance_signature")
        if isinstance(pub_sig, Mapping) and "canonical_payload_sha256" in pub_sig:
            public_sha256 = str(pub_sig["canonical_payload_sha256"])
        public_path = out_root / f"{base_stem}.public.json"
        write_json_atomic(public_path, public_payload, mode=0o644, owner=owner)

    ort_block = raw_payload.get("operational_readiness_test")
    raw_status = ort_block.get("overall_status") if isinstance(ort_block, Mapping) else "FAIL"
    overall_status: AssertionStatus
    if raw_status == "PASS":
        overall_status = "PASS"
    elif raw_status == "WARN":
        overall_status = "WARN"
    else:
        overall_status = "FAIL"

    return SnapshotOutputs(
        private_path=private_path,
        public_path=public_path,
        private_sha256=raw_sha256,
        public_sha256=public_sha256,
        overall_status=overall_status,
        private_payload=dict(raw_payload),
        public_payload=public_payload,
    )


def print_summary(
    outputs: SnapshotOutputs,
    *,
    soc_slug: str,
    node_role: str,
    stage: str,
    window_sec: float,
) -> None:
    """Render concise human-readable ORT summary and provenance SHA-256 digests to stdout."""
    payload = outputs.private_payload
    artifact = payload.get("artifact", {})
    ort = payload.get("operational_readiness_test", {})
    quiescent = payload.get("quiescent_profile", {})
    hw = payload.get("hardware_inventory", {})
    effective_tune = str(artifact.get("tune_profile") or default_tune_for_role(node_role))

    print(f"{C_CYAN}======================================================================{C_RESET}")
    print(f"{C_CYAN} DREW-V Labs // Operational Readiness Test (ORT) & CTD Snapshot{C_RESET}")
    print(f" Silicon   : {soc_slug} (Role: {node_role} | Tune: {effective_tune})")
    print(f" Stage     : {stage}")
    print(
        f" Timestamp : {artifact.get('captured_at_utc')} "
        f"(Epoch: {artifact.get('captured_at_epoch')})"
    )
    print(f" Target    : {artifact.get('id')} ({hw.get('architecture')})")
    print(f"{C_CYAN}======================================================================{C_RESET}")

    print(f"\n{C_CYAN}--- Operational Readiness Test (ORT) Assertions ---{C_RESET}")
    for chk in ort.get("assertions", []):
        st = chk["status"]
        color = C_GREEN if st == "PASS" else (C_YELLOW if st == "WARN" else C_RED)
        print(
            f"  [{color}{st:4s}{C_RESET}] {chk['id']:28s} : "
            f"{chk['actual']} (Expected: {chk['expected']})"
        )

    print(f"\n{C_CYAN}--- {window_sec:.0f}-Second Quiescent Hardware Baseline Summary ---{C_RESET}")
    for tz_name, stats in quiescent.get("thermal_zones_celsius", {}).items():
        print(
            f"  Thermal ({tz_name:12s}) : "
            f"min={stats['min']}C | mean={stats['mean']}C | max={stats['max']}C"
        )
    for cpu_id, stats in quiescent.get("cpu_frequency_mhz", {}).items():
        print(
            f"  Clock   ({cpu_id:12s}) : "
            f"min={stats['min']}MHz | mean={stats['mean']}MHz | max={stats['max']}MHz"
        )
    fan_stats = quiescent.get("som_fan_rpm", {})
    if fan_stats.get("samples", 0) > 0:
        print(
            "  Cooler  (SOM Fan     ) : "
            f"min={fan_stats['min']} RPM | mean={fan_stats['mean']} RPM "
            f"| max={fan_stats['max']} RPM"
        )

    priv_kb = outputs.private_path.stat().st_size // 1024
    print(f"\n{C_GREEN}[OK] Wrote Unredacted CTD Snapshot ({priv_kb} KB, mode 0600):{C_RESET}")
    print(f"     Path   : {outputs.private_path}")
    print(f"     SHA256 : {outputs.private_sha256}")
    if outputs.public_path is not None and outputs.public_sha256 is not None:
        pub_kb = outputs.public_path.stat().st_size // 1024
        print(f"{C_GREEN}[OK] Wrote Redacted Public Snapshot ({pub_kb} KB, mode 0644):{C_RESET}")
        print(f"     Path   : {outputs.public_path}")
        print(f"     SHA256 : {outputs.public_sha256}")
    print(f"{C_CYAN}======================================================================{C_RESET}")


def run_ort_collection(
    *,
    soc: str | None = None,
    stage: str = "day0-pre-forge",
    out_dir: str | Path | None = None,
    config_path: str | Path | None = None,
    window_sec: float = 5.0,
    interval_sec: float = 0.5,
    write_public: bool = True,
    quiet: bool = False,
    probe: SystemProbe | None = None,
    now_utc: datetime.datetime | None = None,
    env: Mapping[str, str] | None = None,
    role_override: str | None = None,
    tune_override: str | None = None,
) -> SnapshotOutputs:
    """Execute ORT collection, redaction, signing, and atomic snapshot persistence."""
    active_env = os.environ if env is None else env
    owner = resolve_real_user(active_env)
    resolved_out_dir = (
        Path(out_dir) if out_dir is not None else Path(owner.home) / ".brakerrak" / "snapshots"
    )
    active_probe: SystemProbe = LocalSystemProbe() if probe is None else probe
    is_proxied = isinstance(active_probe, HostProxiedTelemetryProbe)
    eff_config_path = (
        str(config_path)
        if config_path is not None
        else ((active_env.get("BRAKERRAK_NODE_ENV") or "").strip() or None)
    )
    has_explicit_node_env = eff_config_path is not None
    node_env = (
        load_node_env(eff_config_path, real_home=owner.home, env=active_env)
        if (not is_proxied or has_explicit_node_env)
        else {}
    )
    kit_env = {} if is_proxied else load_kv_file(SYSTEM_KIT_ENV_PATH)
    ts = now_utc or datetime.datetime.now(datetime.UTC)

    payload, primary_nic, soc_slug, node_role = collect_snapshot(
        active_probe,
        soc=soc,
        stage=stage,
        node_env=node_env,
        kit_env=kit_env,
        window_sec=window_sec,
        interval_sec=interval_sec,
        now_utc=ts,
        env=active_env,
        role_override=role_override,
        tune_override=tune_override,
        config_path=eff_config_path,
    )
    base_stem = build_snapshot_stem(node_role, stage, ts)
    outputs = write_snapshot_pair(
        payload,
        out_dir=resolved_out_dir,
        base_stem=base_stem,
        primary_nic=primary_nic,
        write_public=write_public,
        owner=owner,
    )
    if not quiet:
        print_summary(
            outputs,
            soc_slug=soc_slug,
            node_role=node_role,
            stage=stage,
            window_sec=window_sec,
        )
    return outputs
