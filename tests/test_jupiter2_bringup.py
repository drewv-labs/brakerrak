"""Unit tests for Milk-V Jupiter 2 (SpacemiT K3) bring-up in BrakerRak."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

from brakerrak_ort import (
    CommandResult,
    collect_snapshot,
    detect_soc_from_dt_model,
    resolve_profile,
)
from brakerrak_ort.profiles import SOC_ALIASES, get_soc_profile
from tests.test_ort_snapshot import FakeSystemProbe

REPO_ROOT = Path(__file__).resolve().parent.parent


def _make_k3_cpuinfo(hart_count: int = 16) -> str:
    stanzas = [
        "\n".join(
            [
                f"processor\t: {idx}",
                f"hart\t\t: {idx}",
                "isa\t\t: rv64imafdcvh_zicbom_zicbop_zicboz_zba_zbb_zbc_zbs",
                "mmu\t\t: sv39",
                f"uarch\t\t: {'spacemit,x100' if idx < 8 else 'spacemit,a100'}",
            ]
        )
        for idx in range(hart_count)
    ]
    return "\n\n".join(stanzas) + "\n"


def _make_jupiter2_probe(
    *,
    dt_model: str = "SpacemiT K3 Pico-ITX",
    harts: int = 16,
    total_ram_kb: int = 32_856_000,
    nvme_width: str = "4",
) -> FakeSystemProbe:
    files = {
        "/proc/device-tree/model": dt_model,
        "/proc/cpuinfo": _make_k3_cpuinfo(harts),
        "/proc/sys/kernel/perf_event_paranoid": "-1",
        "/proc/sys/kernel/kptr_restrict": "1",
        "/proc/sys/kernel/io_uring_disabled": "0",
        "/proc/sys/vm/nr_hugepages": "0",
        "/proc/sys/vm/swappiness": "10",
        "/proc/sys/vm/dirty_background_bytes": "67108864",
        "/proc/sys/vm/dirty_bytes": "268435456",
        "/sys/class/thermal/thermal_zone0/type": "soc-thermal",
        "/sys/class/thermal/thermal_zone0/temp": "42000",
        "/sys/block/nvme0n1/size": "1953525168",
        "/sys/block/nvme0n1/device/model": "WD_BLACK SN850X 1000GB",
        "/sys/block/nvme0n1/queue/logical_block_size": "4096",
        "/sys/block/nvme0n1/queue/physical_block_size": "4096",
        "/sys/class/nvme/nvme0/device/current_link_speed": "8.0 GT/s PCIe",
        "/sys/class/nvme/nvme0/device/current_link_width": nvme_width,
        "/sys/class/nvme/nvme0/device/max_link_speed": "8.0 GT/s PCIe",
        "/sys/class/nvme/nvme0/device/max_link_width": nvme_width,
        "/etc/rvdk/kit.env": (
            'RVDK_SOC="spacemit/k3"\n'
            'RVDK_SOC_SLUG="spacemit-k3"\n'
            'RVDK_BOARD="milkv/jupiter2"\n'
            'RVDK_BOARD_TAG="jupiter2"\n'
            'RVDK_OS_ID="ubuntu"\n'
            'RVDK_OS_VERSION_ID="26.04"\n'
            'RVDK_PRIMARY_NIC="end0"\n'
        ),
    }
    commands = {
        ("lspci", "-nn"): CommandResult(
            stdout=(
                "0000:01:00.0 Non-Volatile memory controller [0108]: "
                "Sandisk Corp WD Black SN850X NVMe SSD [15b7:5030]"
            ),
            stderr="",
            returncode=0,
        ),
        ("ip", "-j", "addr", "show"): CommandResult(
            stdout=(
                '[{"ifname":"end0","operstate":"UP","addr_info":'
                '[{"family":"inet","local":"192.0.2.42","scope":"global"}]}]'
            ),
            stderr="",
            returncode=0,
        ),
        ("ip", "-j", "route", "show", "default"): CommandResult(
            stdout='[{"dst":"default","dev":"end0","gateway":"192.0.2.1"}]',
            stderr="",
            returncode=0,
        ),
        (
            "lsblk",
            "-J",
            "-b",
            "-o",
            "NAME,PATH,SIZE,TYPE,FSTYPE,MOUNTPOINT,MODEL,ROTA,TRAN,LOG-SEC,PHY-SEC",
        ): CommandResult(
            stdout=(
                '{"blockdevices":['
                '{"name":"sda","path":"/dev/sda","size":128000000000,"type":"disk","tran":"ufs","rota":false,"log-sec":4096,"phy-sec":4096,'
                '"children":[{"name":"sda9","path":"/dev/sda9","size":120000000000,"type":"part","fstype":"ext4","mountpoint":"/"}]},'
                '{"name":"nvme0n1","path":"/dev/nvme0n1","size":1000000000000,"type":"disk","tran":"nvme","rota":false,"log-sec":4096,"phy-sec":4096}'
                "]}"
            ),
            stderr="",
            returncode=0,
        ),
        ("dmesg", "-T", "--level=err,crit,alert,emerg"): CommandResult(
            stdout="",
            stderr="",
            returncode=0,
        ),
    }
    return FakeSystemProbe(
        files=files,
        existing_paths={"/sys/block/nvme0n1", "/sys/class/thermal/thermal_zone0"},
        commands=commands,
        total_ram_kb=total_ram_kb,
        hostname="devbox-jupiter2",
        fqdn="devbox-jupiter2.local",
        architecture="riscv64",
        kernel_release="6.18.3-7-spacemit-generic",
    )


class TestJupiter2SocProfiles:
    @pytest.mark.parametrize(
        "dt_model",
        [
            "Milk-V Jupiter2",
            "Milk-V Jupiter 2",
            "Milk-V Jupiter-2",
            "SpacemiT K3 Pico-ITX",
            "spacemit k3-pico-itx",
        ],
    )
    def test_dt_model_detects_spacemit_k3(self, dt_model: str) -> None:
        assert detect_soc_from_dt_model(dt_model) == "spacemit-k3"

    def test_jupiter1_remains_spacemit_k1(self) -> None:
        assert detect_soc_from_dt_model("Milk-V Jupiter") == "spacemit-k1"

    @pytest.mark.parametrize(
        "alias",
        [
            "jupiter2",
            "jupiter-2",
            "milkv-jupiter2",
            "milkv-jupiter-2",
            "milkv/jupiter2",
            "milk-v/jupiter2",
            "milk-v/jupiter-2",
            "spacemit-k3",
            "spacemit/k3",
            "k3-pico-itx",
            "spacemit-k3-pico-itx",
        ],
    )
    def test_aliases_resolve_to_spacemit_k3(self, alias: str) -> None:
        assert SOC_ALIASES[alias] == "spacemit-k3"
        prof = resolve_profile(alias)
        assert prof.slug == "spacemit-k3"
        assert prof.expected_harts == 16
        assert prof.has_native_npu is True

    def test_k3_profile_accepts_gen3_x2_and_x4(self) -> None:
        prof = get_soc_profile("spacemit-k3")
        assert prof.min_gt_s == 8.0
        assert prof.min_width == 2


class TestJupiter2OrtCollection:
    def test_day0_blaisebox_native_ai_passes_with_rvv10(self) -> None:
        probe = _make_jupiter2_probe()
        snap, _, soc_slug, role_stem = collect_snapshot(
            probe,
            soc="jupiter2",
            role_override="blaisebox",
            tune_override="ai:native",
            stage="day0-pre-forge",
            window_sec=0.0,
            env={},
            kit_env={
                "RVDK_SOC": "spacemit/k3",
                "RVDK_SOC_SLUG": "spacemit-k3",
                "RVDK_BOARD": "milkv/jupiter2",
                "RVDK_BOARD_TAG": "jupiter2",
                "RVDK_PRIMARY_NIC": "end0",
            },
        )
        assert soc_slug == "spacemit-k3"
        assert role_stem == "blaisebox"
        ort = snap["operational_readiness_test"]
        assert ort["overall_status"] == "PASS"
        by_id = {chk["id"]: chk for chk in ort["assertions"]}
        assert by_id["ORT-01_CPU_HARTS"]["status"] == "PASS"
        assert by_id["ORT-02_MEMORY_CAPACITY"]["status"] == "PASS"
        assert by_id["ORT-03_PCIE_NVME_LINK"]["status"] == "PASS"
        assert by_id["ORT-03B_NATIVE_NPU"]["status"] == "PASS"
        assert by_id["ORT-04_PRIMARY_NIC_END0"]["status"] == "PASS"

    def test_day0_brakerbox_data_passes_pcie_nvme_gen3_x4(self) -> None:
        probe = _make_jupiter2_probe()
        snap, _, soc_slug, role_stem = collect_snapshot(
            probe,
            soc="jupiter2",
            role_override="brakerbox",
            tune_override="data",
            stage="day0-pre-forge",
            window_sec=0.0,
            env={},
            kit_env={
                "RVDK_SOC": "spacemit/k3",
                "RVDK_SOC_SLUG": "spacemit-k3",
                "RVDK_BOARD": "milkv/jupiter2",
                "RVDK_BOARD_TAG": "jupiter2",
                "RVDK_PRIMARY_NIC": "end0",
            },
        )
        assert soc_slug == "spacemit-k3"
        assert role_stem == "brakerbox"
        ort = snap["operational_readiness_test"]
        assert ort["overall_status"] in ("PASS", "WARN")
        by_id = {chk["id"]: chk for chk in ort["assertions"]}
        assert by_id["ORT-01_CPU_HARTS"]["status"] == "PASS"
        assert by_id["ORT-02_MEMORY_CAPACITY"]["status"] == "PASS"
        assert by_id["ORT-03_PCIE_NVME_LINK"]["status"] == "PASS"
        assert by_id["ORT-04_PRIMARY_NIC_END0"]["status"] == "PASS"

    def test_soc_drawer_shim_exists_and_compiles(self) -> None:
        shim = REPO_ROOT / "src" / "soc-drawer" / "spacemit-k3" / "ort-snapshot.py"
        assert shim.is_file()
        proc = subprocess.run(
            ["python3", "-m", "py_compile", str(shim)],
            capture_output=True,
            text=True,
            check=False,
        )
        assert proc.returncode == 0, proc.stderr


class TestJupiter2ShellResolver:
    @pytest.mark.parametrize(
        ("arg", "expected_board", "expected_tag"),
        [
            ("jupiter2", "spacemit-k3", "jupiter2"),
            ("jupiter-2", "spacemit-k3", "jupiter2"),
            ("milkv/jupiter2", "spacemit-k3", "jupiter2"),
            ("milk-v/jupiter-2", "spacemit-k3", "jupiter2"),
            ("k3-pico-itx", "spacemit-k3", "jupiter2"),
        ],
    )
    def test_brak_resolve_silicon_aliases(
        self, arg: str, expected_board: str, expected_tag: str
    ) -> None:
        lib = REPO_ROOT / "src" / "scripts" / "lib-common.sh"
        proc = subprocess.run(
            [
                "bash",
                "-c",
                f'source "{lib}" && brak_resolve_silicon "{arg}" && '
                'printf "%s|%s|%s\\n" "$TARGET_BOARD" "$TARGET_TAG" "$(brak_board_short_tag "$1")"',
                "--",
                arg,
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        assert proc.returncode == 0, proc.stderr
        assert proc.stdout.strip() == f"{expected_board}|{expected_tag}|jupiter2"

    @pytest.mark.parametrize("dt_model", ["Milk-V Jupiter2", "SpacemiT K3 Pico-ITX"])
    def test_brak_resolve_silicon_dt_models(self, dt_model: str) -> None:
        lib = REPO_ROOT / "src" / "scripts" / "lib-common.sh"
        proc = subprocess.run(
            [
                "bash",
                "-c",
                f'source "{lib}" && brak_resolve_silicon "" "{dt_model}" && '
                'printf "%s|%s\\n" "$TARGET_BOARD" "$TARGET_TAG"',
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        assert proc.returncode == 0, proc.stderr
        assert proc.stdout.strip() == "spacemit-k3|jupiter2"
