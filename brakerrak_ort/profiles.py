"""Declarative RISC-V SoC profiles, role taxonomy, and PCIe accelerator tables."""

from __future__ import annotations

from dataclasses import dataclass

CANONICAL_TUNES: tuple[str, ...] = (
    "base",
    "data",
    "iot",
    "ai",
    "ai:blackhole",
    "ai:hailo",
    "ai:gpu",
    "ai:native",
)


@dataclass(frozen=True)
class SocProfile:
    """Declarative hardware validation thresholds for a target RISC-V SoC."""

    slug: str
    expected_harts: int | None
    cpu_desc: str
    ram_check_id: str
    ram_floor_kb: int
    ram_variants_gb: tuple[int, ...]
    ram_desc: str
    pcie_desc: str
    min_gt_s: float
    min_width: int
    thermal_ceiling_c: float
    usb_desc: str = "Rear USB 3.0 Ports Negotiated at 5000M SuperSpeed"
    arch: str = "riscv64"
    has_mmu: bool = True
    has_pcie: bool = True
    storage_bus: str = "nvme"
    supported_tunes: tuple[str, ...] = (
        "base",
        "data",
        "ai",
        "ai:blackhole",
        "ai:hailo",
        "ai:gpu",
        "ai:native",
        "iot",
    )
    accel_max_gt_s: float | None = None
    accel_max_width: int | None = None
    has_native_npu: bool = False
    native_npu_desc: str | None = None


@dataclass(frozen=True)
class RoleDefaults:
    """Default service enablement flags and DeepTune profile for each BrakerRak node persona."""

    stem: str
    enable_postgres: bool
    enable_mqtt_broker: bool
    enable_nfs_server: bool
    default_tune: str = "base"


@dataclass(frozen=True)
class EditionSpec:
    """Metadata for a BrakerRak Build Edition tune (maps cleanly onto generic RVDK base tunes)."""

    slug: str
    owner_role: str
    rvdk_tune: str
    enable_postgres: bool | None = None
    enable_mqtt_broker: bool | None = None
    enable_nfs_server: bool | None = None
    nfs_backend: str | None = None


EDITION_SPECS: dict[str, EditionSpec] = {
    "blackdrive": EditionSpec(slug="blackdrive", owner_role="brakerbox", rvdk_tune="data"),
    "bidrive": EditionSpec(slug="bidrive", owner_role="brakerbox", rvdk_tune="data"),
    "blackvault": EditionSpec(slug="blackvault", owner_role="brakerbox", rvdk_tune="data"),
    "decanic": EditionSpec(slug="decanic", owner_role="brakerbox", rvdk_tune="data"),
    "inferbase": EditionSpec(slug="inferbase", owner_role="brakerbox", rvdk_tune="data"),
    "slonik18": EditionSpec(
        slug="slonik18",
        owner_role="brakerbox",
        rvdk_tune="data",
        enable_postgres=True,
        enable_mqtt_broker=False,
        enable_nfs_server=False,
    ),
    "slonik19": EditionSpec(
        slug="slonik19",
        owner_role="brakerbox",
        rvdk_tune="data",
        enable_postgres=True,
        enable_mqtt_broker=False,
        enable_nfs_server=False,
    ),
    "ganesha": EditionSpec(
        slug="ganesha",
        owner_role="brakerbox",
        rvdk_tune="data",
        enable_postgres=False,
        enable_mqtt_broker=False,
        enable_nfs_server=True,
        nfs_backend="ganesha",
    ),
    "blackhole": EditionSpec(slug="blackhole", owner_role="babbagebox", rvdk_tune="ai:blackhole"),
    "hailohive": EditionSpec(slug="hailohive", owner_role="babbagebox", rvdk_tune="ai:hailo"),
    "hailo8l": EditionSpec(slug="hailo8l", owner_role="blaisebox", rvdk_tune="ai:hailo"),
    "hailo8": EditionSpec(slug="hailo8", owner_role="blaisebox", rvdk_tune="ai:hailo"),
    "hailo10h": EditionSpec(slug="hailo10h", owner_role="blaisebox", rvdk_tune="ai:hailo"),
    "a100": EditionSpec(slug="a100", owner_role="blaisebox", rvdk_tune="ai:native"),
    "kyx1": EditionSpec(slug="kyx1", owner_role="blaisebox", rvdk_tune="ai:native"),
    "rockai": EditionSpec(slug="rockai", owner_role="blaisebox", rvdk_tune="ai:native"),
    "eswin20t": EditionSpec(slug="eswin20t", owner_role="blaisebox", rvdk_tune="ai:native"),
}

EDITION_ALIASES: dict[str, str] = {
    "blackdrive": "blackdrive",
    "singledrive": "blackdrive",
    "bidrive": "bidrive",
    "blackdrive+": "bidrive",
    "blackvault": "blackvault",
    "decanic": "decanic",
    "10gbe": "decanic",
    "inferbase": "inferbase",
    "slonik18": "slonik18",
    "slonik-18": "slonik18",
    "slonik": "slonik19",
    "slonik19": "slonik19",
    "slonik-19": "slonik19",
    "ganesha": "ganesha",
    "nfs-ganesha": "ganesha",
    "blackhole": "blackhole",
    "p150a": "blackhole",
    "hailohive": "hailohive",
    "hailo8l": "hailo8l",
    "hailo-8l": "hailo8l",
    "hailo8": "hailo8",
    "hailo-8": "hailo8",
    "hailo10h": "hailo10h",
    "hailo-10h": "hailo10h",
    "hailo10": "hailo10h",
    "a100": "a100",
    "kyx1": "kyx1",
    "ky-x1": "kyx1",
    "rockai": "rockai",
    "eswin20t": "eswin20t",
    "eswin-20t": "eswin20t",
    "eic7700-npu": "eswin20t",
}


@dataclass(frozen=True)
class AcceleratorLinkSpec:
    """Expected PCIe link speed (GT/s) and minimum lane width for an accelerator vendor."""

    min_gt_s: float
    min_width: int


ACCELERATOR_PERSONAS: frozenset[str] = frozenset({"blaisebox", "babbagebox"})

ACCELERATOR_IGNORED_PERSONAS: frozenset[str] = frozenset({"brakerbox", "thingbox"})

TUNE_ALIASES: dict[str, str] = {
    "base": "base",
    "neutral": "base",
    "none": "base",
    "stock": "base",
    "clean": "base",
    "agnostic": "base",
    "data": "data",
    "datatuned": "data",
    "iot": "iot",
    "iottuned": "iot",
    "edge-iot": "iot",
    "sensor": "iot",
    "mcu": "iot",
    "ai": "ai",
    "aituned": "ai",
    "ml": "ai",
    "edge-ai": "ai",
    "edge-ml": "ai",
    "ai:auto": "ai",
    "ai:blackhole": "ai:blackhole",
    "ai:tenstorrent": "ai:blackhole",
    "ai:tt": "ai:blackhole",
    "ai:p150": "ai:blackhole",
    "ai:p150a": "ai:blackhole",
    "ai:hailo": "ai:hailo",
    "ai:hailo8": "ai:hailo",
    "ai:hailo10": "ai:hailo",
    "ai:hailo10h": "ai:hailo",
    "ai:gpu": "ai:gpu",
    "ai:amd": "ai:gpu",
    "ai:nvidia": "ai:gpu",
    "ai:dgpu": "ai:gpu",
    "ai:native": "ai:native",
    "native": "ai:native",
    "ai:onboard": "ai:native",
    "ai:soc": "ai:native",
    "ai:npu": "ai:native",
}


SOC_PROFILES: dict[str, SocProfile] = {
    "eswin-eic7700x": SocProfile(
        slug="eswin-eic7700x",
        expected_harts=4,
        cpu_desc="4x SiFive P550 Harts Online (rv64imafdc_zba_zbb)",
        ram_check_id="ORT-02_LPDDR5_CAPACITY",
        ram_floor_kb=14_000_000,
        ram_variants_gb=(16, 32),
        ram_desc="16GB/32GB LPDDR5 System Memory Detected (>= 14 GiB usable)",
        pcie_desc="Primary NVMe Seated at PCIe Gen3 x4 (>= 8.0 GT/s, Width x4)",
        min_gt_s=8.0,
        min_width=4,
        thermal_ceiling_c=55.0,
        usb_desc="Rear Teal USB 3.2 Gen1 Ports Negotiated at 5000M SuperSpeed",
        has_native_npu=True,
        native_npu_desc="ESWIN EIC7700X Integrated NPU (19.95 TOPS)",
    ),
    "starfive-jh7110": SocProfile(
        slug="starfive-jh7110",
        expected_harts=4,
        cpu_desc="4x SiFive U74 Harts Online (rv64imafdc_zba_zbb)",
        ram_check_id="ORT-02_LPDDR4_CAPACITY",
        ram_floor_kb=3_500_000,
        ram_variants_gb=(4, 8),
        ram_desc="4GB/8GB LPDDR4 System Memory Detected (>= 3.5 GiB usable)",
        pcie_desc="Primary NVMe Seated at PCIe Gen2 x1 (>= 5.0 GT/s, Width x1)",
        min_gt_s=5.0,
        min_width=1,
        thermal_ceiling_c=55.0,
    ),
    "spacemit-k1": SocProfile(
        slug="spacemit-k1",
        expected_harts=8,
        cpu_desc="8x SpacemiT X60 Harts Online (RVA22 + 256-bit RVV 1.0)",
        ram_check_id="ORT-02_MEMORY_CAPACITY",
        ram_floor_kb=3_500_000,
        ram_variants_gb=(4, 8, 16),
        ram_desc="LPDDR4X System Memory Detected (>= 3.5 GiB usable)",
        pcie_desc="Primary NVMe Seated at PCIe Gen2+ (>= 5.0 GT/s)",
        min_gt_s=5.0,
        min_width=1,
        thermal_ceiling_c=60.0,
        has_native_npu=True,
        native_npu_desc="SpacemiT K1/M1 Integrated AI IME + 256-bit RVV 1.0",
    ),
    "spacemit-k3": SocProfile(
        slug="spacemit-k3",
        expected_harts=16,
        cpu_desc="16x SpacemiT K3 Harts Online (8x X100 + 8x A100, RVA23 + 1024-bit RVV 1.0)",
        ram_check_id="ORT-02_MEMORY_CAPACITY",
        ram_floor_kb=14_000_000,
        ram_variants_gb=(16, 32),
        ram_desc="LPDDR5 System Memory Detected (>= 14 GiB usable)",
        pcie_desc="Primary NVMe Seated at PCIe Gen3 x2/x4 (>= 8.0 GT/s, Width >= x2)",
        min_gt_s=8.0,
        min_width=2,
        thermal_ceiling_c=60.0,
        has_native_npu=True,
        native_npu_desc="SpacemiT K3 Integrated NPU (60 TOPS) + 1024-bit RVV 1.0",
    ),
    "ultrarisc-dp1000": SocProfile(
        slug="ultrarisc-dp1000",
        expected_harts=8,
        cpu_desc="8x UltraRISC UR-CP100 Harts Online (RVA22 + H-Ext 1.0)",
        ram_check_id="ORT-02_MEMORY_CAPACITY",
        ram_floor_kb=14_000_000,
        ram_variants_gb=(16, 32, 64),
        ram_desc="DDR4 System Memory Detected (>= 14 GiB usable)",
        pcie_desc="Primary NVMe Seated at PCIe Gen3/Gen4 (>= 8.0 GT/s, Width x4)",
        min_gt_s=8.0,
        min_width=4,
        thermal_ceiling_c=60.0,
        accel_max_gt_s=16.0,
        accel_max_width=16,
    ),
    "sifive-fu740": SocProfile(
        slug="sifive-fu740",
        expected_harts=4,
        cpu_desc="4x SiFive U74 Application Harts Online (RV64GC)",
        ram_check_id="ORT-02_MEMORY_CAPACITY",
        ram_floor_kb=14_000_000,
        ram_variants_gb=(16,),
        ram_desc="16GB DDR4 System Memory Detected (>= 14 GiB usable)",
        pcie_desc="Primary NVMe Seated at PCIe Gen3 (>= 8.0 GT/s, Width x4)",
        min_gt_s=8.0,
        min_width=4,
        thermal_ceiling_c=60.0,
    ),
    "tenstorrent-atlantis": SocProfile(
        slug="tenstorrent-atlantis",
        expected_harts=8,
        cpu_desc="8x Tenstorrent Ascalon-X Harts Online (RVA23 + 256-bit RVV 1.0)",
        ram_check_id="ORT-02_MEMORY_CAPACITY",
        ram_floor_kb=30_000_000,
        ram_variants_gb=(32, 64, 128),
        ram_desc="High-Bandwidth System Memory Detected (>= 30 GiB usable)",
        pcie_desc="Primary NVMe Seated at PCIe Gen4/Gen5 (>= 8.0 GT/s, Width x4)",
        min_gt_s=8.0,
        min_width=4,
        thermal_ceiling_c=60.0,
        accel_max_gt_s=32.0,
        accel_max_width=16,
    ),
    "espressif-esp32p4": SocProfile(
        slug="espressif-esp32p4",
        expected_harts=2,
        cpu_desc=(
            "2x Espressif ESP32-P4 HP Harts Online "
            "(rv32imafc_zicsr_zifencei + PIE AI SIMD @ 400MHz)"
        ),
        ram_check_id="ORT-02_PSRAM_CAPACITY",
        ram_floor_kb=28_000,
        ram_variants_gb=(),
        ram_desc="32MB On-Package PSRAM Detected (>= 28,000 kB usable)",
        pcie_desc="Primary MicroSD Media Present on 4-Bit SDMMC Bus (No PCIe/NVMe on ESP32-P4)",
        min_gt_s=0.0,
        min_width=0,
        thermal_ceiling_c=65.0,
        usb_desc="USB 2.0 OTG / USB-Serial-JTAG Debug Bridge Active",
        arch="riscv32",
        has_mmu=False,
        has_pcie=False,
        storage_bus="sdmmc",
        supported_tunes=("base", "ai", "ai:native", "iot"),
        has_native_npu=True,
        native_npu_desc="Espressif ESP32-P4 PIE AI SIMD Engine",
    ),
    "generic-riscv64": SocProfile(
        slug="generic-riscv64",
        expected_harts=None,
        cpu_desc="RISC-V Application Harts Online",
        ram_check_id="ORT-02_MEMORY_CAPACITY",
        ram_floor_kb=3_500_000,
        ram_variants_gb=(4, 8, 16, 32, 64),
        ram_desc="System Memory Detected (>= 3.5 GiB usable)",
        pcie_desc="Primary NVMe Seated over PCIe (>= 5.0 GT/s)",
        min_gt_s=5.0,
        min_width=1,
        thermal_ceiling_c=60.0,
    ),
    "generic-amd64": SocProfile(
        slug="generic-amd64",
        expected_harts=None,
        cpu_desc="x86_64/amd64 Host CPU Threads Online",
        ram_check_id="ORT-02_MEMORY_CAPACITY",
        ram_floor_kb=3_500_000,
        ram_variants_gb=(8, 16, 32, 64, 128),
        ram_desc="System Memory Detected (>= 3.5 GiB usable)",
        pcie_desc="Primary NVMe Seated over PCIe (>= 5.0 GT/s)",
        min_gt_s=5.0,
        min_width=1,
        thermal_ceiling_c=65.0,
        arch="amd64",
        accel_max_gt_s=16.0,
        accel_max_width=16,
    ),
    "generic-arm64": SocProfile(
        slug="generic-arm64",
        expected_harts=None,
        cpu_desc="ARM64/aarch64 Host CPU Cores Online",
        ram_check_id="ORT-02_MEMORY_CAPACITY",
        ram_floor_kb=3_500_000,
        ram_variants_gb=(4, 8, 16, 32, 64),
        ram_desc="System Memory Detected (>= 3.5 GiB usable)",
        pcie_desc="Primary NVMe Seated over PCIe (>= 5.0 GT/s)",
        min_gt_s=5.0,
        min_width=1,
        thermal_ceiling_c=60.0,
        arch="arm64",
        accel_max_gt_s=16.0,
        accel_max_width=16,
    ),
}

SOC_ALIASES: dict[str, str] = {
    # eswin-eic7700x
    "eswin-eic7700x": "eswin-eic7700x",
    "eswin/eic7700x": "eswin-eic7700x",
    "sifive-p550": "eswin-eic7700x",
    "sifive/p550": "eswin-eic7700x",
    "p550": "eswin-eic7700x",
    "premier-p550": "eswin-eic7700x",
    "milkv-megrez": "eswin-eic7700x",
    "milkv/megrez": "eswin-eic7700x",
    "megrez": "eswin-eic7700x",
    "pine64-starpro64": "eswin-eic7700x",
    "pine64/starpro64": "eswin-eic7700x",
    "starpro64": "eswin-eic7700x",
    # sifive-fu740
    "sifive-fu740": "sifive-fu740",
    "sifive/fu740": "sifive-fu740",
    "sifive-unmatched": "sifive-fu740",
    "sifive/unmatched": "sifive-fu740",
    "unmatched": "sifive-fu740",
    "fu740": "sifive-fu740",
    # starfive-jh7110
    "starfive-vf2-lite": "starfive-jh7110",
    "starfive/vf2-lite": "starfive-jh7110",
    "vf2-lite": "starfive-jh7110",
    "vf2lite": "starfive-jh7110",
    "milkv-mars": "starfive-jh7110",
    "milkv/mars": "starfive-jh7110",
    "mars": "starfive-jh7110",
    "pine64-star64": "starfive-jh7110",
    "pine64/star64": "starfive-jh7110",
    "star64": "starfive-jh7110",
    "orangepi-rv": "starfive-jh7110",
    "orangepi/rv": "starfive-jh7110",
    "opirv": "starfive-jh7110",
    "starfive-jh7110": "starfive-jh7110",
    "starfive/jh7110": "starfive-jh7110",
    "starfive-vf2": "starfive-jh7110",
    "starfive/vf2": "starfive-jh7110",
    "vf2": "starfive-jh7110",
    "visionfive2": "starfive-jh7110",
    # spacemit-k1
    "orangepi-rv2": "spacemit-k1",
    "orangepi/rv2": "spacemit-k1",
    "rv2": "spacemit-k1",
    "orangepi-r2s": "spacemit-k1",
    "orangepi/r2s": "spacemit-k1",
    "r2s": "spacemit-k1",
    "bananapi-f3": "spacemit-k1",
    "bananapi/f3": "spacemit-k1",
    "bpi-f3": "spacemit-k1",
    "bpif3": "spacemit-k1",
    "bananapi-cm6": "spacemit-k1",
    "bananapi/cm6": "spacemit-k1",
    "bpi-cm6": "spacemit-k1",
    "bpicm6": "spacemit-k1",
    "spacemit-k1": "spacemit-k1",
    "spacemit/k1": "spacemit-k1",
    "milkv-jupiter": "spacemit-k1",
    "milkv/jupiter": "spacemit-k1",
    "jupiter": "spacemit-k1",
    "jptr1": "spacemit-k1",
    "muse-pi": "spacemit-k1",
    "musepi": "spacemit-k1",
    # spacemit-k3
    "firefly-aibox-k3": "spacemit-k3",
    "firefly/aibox-k3": "spacemit-k3",
    "aibox-k3": "spacemit-k3",
    "aiboxk3": "spacemit-k3",
    "spacemit-k3": "spacemit-k3",
    "spacemit/k3": "spacemit-k3",
    "spacemit-k3-pico-itx": "spacemit-k3",
    "k3-pico-itx": "spacemit-k3",
    "milkv-jupiter2": "spacemit-k3",
    "milkv-jupiter-2": "spacemit-k3",
    "milkv/jupiter2": "spacemit-k3",
    "milk-v/jupiter2": "spacemit-k3",
    "milk-v/jupiter-2": "spacemit-k3",
    "jupiter2": "spacemit-k3",
    "jupiter-2": "spacemit-k3",
    # ultrarisc-dp1000
    "ultrarisc-dp1000": "ultrarisc-dp1000",
    "ultrarisc/dp1000": "ultrarisc-dp1000",
    "milkv-titan": "ultrarisc-dp1000",
    "milkv/titan": "ultrarisc-dp1000",
    "titan": "ultrarisc-dp1000",
    "dp1000": "ultrarisc-dp1000",
    # tenstorrent-atlantis
    "tenstorrent-atlantis": "tenstorrent-atlantis",
    "tenstorrent/atlantis": "tenstorrent-atlantis",
    "atlantis": "tenstorrent-atlantis",
    "ascalon": "tenstorrent-atlantis",
    # espressif-esp32p4
    "espressif-esp32p4": "espressif-esp32p4",
    "espressif/esp32p4": "espressif-esp32p4",
    "waveshare-esp32-p4-wifi6": "espressif-esp32p4",
    "waveshare/esp32-p4-wifi6": "espressif-esp32p4",
    "waveshare-esp32-p4": "espressif-esp32p4",
    "waveshare/esp32-p4": "espressif-esp32p4",
    "waveshare-p4": "espressif-esp32p4",
    "waveshare/p4": "espressif-esp32p4",
    "esp32-p4-wifi6": "espressif-esp32p4",
    "esp32-p4-wifi6-dev-kit": "espressif-esp32p4",
    "esp32-p4": "espressif-esp32p4",
    "esp32p4": "espressif-esp32p4",
    "p4": "espressif-esp32p4",
    # generic-riscv64
    "generic-riscv64": "generic-riscv64",
    "generic": "generic-riscv64",
    "riscv64": "generic-riscv64",
    # generic-amd64 (non-RISC-V MuleBox x86_64 support/baseline target)
    "generic-amd64": "generic-amd64",
    "generic-x86_64": "generic-amd64",
    "amd64": "generic-amd64",
    "x86_64": "generic-amd64",
    "x86-64": "generic-amd64",
    "x64": "generic-amd64",
    # generic-arm64 (non-RISC-V MuleBox ARM64 support/baseline target)
    "generic-arm64": "generic-arm64",
    "generic-aarch64": "generic-arm64",
    "arm64": "generic-arm64",
    "aarch64": "generic-arm64",
}

ROLE_DEFAULTS: dict[str, RoleDefaults] = {
    "brakerbox": RoleDefaults(
        stem="brakerbox",
        enable_postgres=True,
        enable_mqtt_broker=True,
        enable_nfs_server=True,
        default_tune="data",
    ),
    "babbagebox": RoleDefaults(
        stem="babbagebox",
        enable_postgres=False,
        enable_mqtt_broker=False,
        enable_nfs_server=False,
        default_tune="ai",
    ),
    "blaisebox": RoleDefaults(
        stem="blaisebox",
        enable_postgres=False,
        enable_mqtt_broker=False,
        enable_nfs_server=False,
        default_tune="ai",
    ),
    "thingbox": RoleDefaults(
        stem="thingbox",
        enable_postgres=False,
        enable_mqtt_broker=False,
        enable_nfs_server=False,
        default_tune="iot",
    ),
    "devbox": RoleDefaults(
        stem="devbox",
        enable_postgres=False,
        enable_mqtt_broker=False,
        enable_nfs_server=False,
        default_tune="base",
    ),
    "mulebox": RoleDefaults(
        stem="mulebox",
        enable_postgres=False,
        enable_mqtt_broker=False,
        enable_nfs_server=False,
        default_tune="base",
    ),
}

ROLE_STEM_MAP: dict[str, str] = {role: defaults.stem for role, defaults in ROLE_DEFAULTS.items()}

ROLE_ALIASES: dict[str, str] = {
    "prod": "brakerbox",
    "broker": "brakerbox",
    "databroker": "brakerbox",
    "brakerbox": "brakerbox",
    "brakbox": "brakerbox",
    "brx": "brakerbox",
    "babbagebox": "babbagebox",
    "babbox": "babbagebox",
    "bab": "babbagebox",
    "gpuprod": "babbagebox",
    "blaisebox": "blaisebox",
    "blabox": "blaisebox",
    "bla": "blaisebox",
    "npuprod": "blaisebox",
    "thingbox": "thingbox",
    "thgbox": "thingbox",
    "tbx": "thingbox",
    "tbox": "thingbox",
    "iotprod": "thingbox",
    "devbox": "devbox",
    "dev": "devbox",
    "mulebox": "mulebox",
    "mulbox": "mulebox",
    "mul": "mulebox",
    "mule": "mulebox",
    # Deprecated legacy *bench aliases -> devbox (brownfield upgrade safety)
    "devbench": "devbox",
    "devbnch": "devbox",
    "bench": "devbox",
    "databench": "devbox",
    "brakerbench": "devbox",
    "brakbnch": "devbox",
    "brh": "devbox",
    "babbagebench": "devbox",
    "babbnch": "devbox",
    "bah": "devbox",
    "gpubench": "devbox",
    "npubench": "devbox",
    "mlbench": "devbox",
    "thingbench": "devbox",
    "thgbnch": "devbox",
    "tbh": "devbox",
    "tbench": "devbox",
    "iotbench": "devbox",
}

LEGACY_ROLE_DEFAULT_TUNES: dict[str, str] = {
    "bench": "data",
    "databench": "data",
    "brakerbench": "data",
    "brakbnch": "data",
    "brh": "data",
    "babbagebench": "ai",
    "babbnch": "ai",
    "bah": "ai",
    "gpubench": "ai",
    "npubench": "ai",
    "mlbench": "ai",
    "thingbench": "iot",
    "thgbnch": "iot",
    "tbh": "iot",
    "tbench": "iot",
    "iotbench": "iot",
    "devbench": "base",
    "devbnch": "base",
}

# Dedicated AI/NPU PCI vendor IDs always treated as PCIe accelerators.
DEDICATED_ACCELERATOR_VENDORS: dict[str, str] = {
    "1e60": "Hailo NPU",
    "1e52": "Tenstorrent AI Accelerator",
    "1ac1": "Coral Edge TPU",
}

# Discrete GPU vendor IDs treated as accelerators when exposed with GPU/compute class codes.
GPU_ACCELERATOR_VENDORS: dict[str, str] = {
    "1002": "AMD GPU",
    "10de": "NVIDIA GPU",
    "8086": "Intel GPU",
}

ACCELERATOR_PCI_CLASSES: frozenset[str] = frozenset({"0300", "0302", "0380", "0b40", "1200"})

# Expected native PCIe link floors per accelerator vendor (capped by board bus capability).
ACCELERATOR_LINK_SPECS: dict[str, AcceleratorLinkSpec] = {
    "1e60": AcceleratorLinkSpec(min_gt_s=8.0, min_width=4),
    "1e52": AcceleratorLinkSpec(min_gt_s=16.0, min_width=8),
    "1ac1": AcceleratorLinkSpec(min_gt_s=5.0, min_width=1),
    "1002": AcceleratorLinkSpec(min_gt_s=8.0, min_width=4),
    "10de": AcceleratorLinkSpec(min_gt_s=8.0, min_width=4),
    "8086": AcceleratorLinkSpec(min_gt_s=8.0, min_width=4),
}


def get_accelerator_link_floor(vendor_id: str, profile: SocProfile) -> tuple[float, int]:
    """Return expected (min_gt_s, min_width) for an accelerator capped by board bus capability."""
    if not profile.has_pcie:
        return (0.0, 0)
    spec = ACCELERATOR_LINK_SPECS.get(vendor_id.strip().lower())
    if spec is None:
        return (profile.min_gt_s, profile.min_width)
    cap_gt_s = (
        profile.accel_max_gt_s if profile.accel_max_gt_s is not None else profile.min_gt_s
    )
    cap_width = (
        profile.accel_max_width if profile.accel_max_width is not None else profile.min_width
    )
    return (
        min(spec.min_gt_s, cap_gt_s),
        min(spec.min_width, cap_width),
    )


def normalize_soc_slug(raw_slug: str | None) -> str:
    """Normalize a SoC or board alias to one of the 11 canonical target slugs."""
    if not raw_slug:
        return "generic-riscv64"
    cleaned = raw_slug.strip().lower()
    if cleaned in SOC_ALIASES:
        return SOC_ALIASES[cleaned]
    if cleaned in SOC_PROFILES:
        return cleaned
    return "generic-riscv64"


def detect_soc_from_dt_model(dt_model: str | None) -> str | None:
    """Infer canonical SoC slug from /proc/device-tree/model using vendor-qualified patterns."""
    if not dt_model:
        return None
    model = dt_model.strip()
    lower = model.lower()

    if any(tok in lower for tok in ("premier p550", "megrez", "starpro64", "eic7700")):
        return "eswin-eic7700x"
    if any(tok in lower for tok in ("unmatched", "fu740")):
        return "sifive-fu740"
    if any(
        tok in lower
        for tok in (
            "orangepi-rv2",
            "orangepi rv2",
            "orange pi rv2",
            "orangepi-r2s",
            "orangepi r2s",
            "orange pi r2s",
            "bpi-f3",
            "banana pi f3",
            "bananapi-f3",
            "bpi-cm6",
            "banana pi cm6",
            "bananapi-cm6",
        )
    ):
        return "spacemit-k1"
    if any(
        tok in lower
        for tok in (
            "visionfive 2",
            "vf2",
            "jh7110",
            "jh-7110",
            "milk-v mars",
            "milkv-mars",
            "milkv mars",
            "star64",
            "orangepi-rv",
            "orangepi rv",
            "orange pi rv",
        )
    ):
        return "starfive-jh7110"
    if any(
        tok in lower
        for tok in (
            "aibox-k3",
            "firefly-k3",
            "firefly k3",
            "jupiter 2",
            "jupiter2",
            "jupiter-2",
            "k3-pico",
            "k3 pico",
            "spacemit k3",
            "spacemit-k3",
        )
    ):
        return "spacemit-k3"
    if any(
        tok in lower
        for tok in (
            "milk-v jupiter",
            "milkv-jupiter",
            "milkv jupiter",
            "spacemit k1",
            "spacemit-k1",
            "spacemit m1",
            "spacemit-m1",
            "spacemit x60",
            "ky x1",
            "ky-x1",
            "muse pi",
            "muse book",
        )
    ):
        return "spacemit-k1"
    if any(
        tok in lower
        for tok in ("milk-v titan", "milkv-titan", "milkv titan", "ultrarisc", "dp1000")
    ):
        return "ultrarisc-dp1000"
    if any(tok in lower for tok in ("atlantis", "ascalon")):
        return "tenstorrent-atlantis"
    if any(tok in lower for tok in ("esp32-p4-wifi6", "waveshare esp32-p4", "esp32-p4", "esp32p4")):
        return "espressif-esp32p4"
    return None


def resolve_profile(identifier: str | None = None, *, dt_model: str | None = None) -> SocProfile:
    """Resolve CLI alias/slug first, then fall back to DT model detection, then generic-riscv64."""
    if identifier:
        cleaned = identifier.strip().lower()
        if cleaned in SOC_ALIASES:
            return SOC_PROFILES[SOC_ALIASES[cleaned]]
        if cleaned in SOC_PROFILES:
            return SOC_PROFILES[cleaned]

    detected = detect_soc_from_dt_model(dt_model or identifier)
    if detected and detected in SOC_PROFILES:
        return SOC_PROFILES[detected]
    return SOC_PROFILES["generic-riscv64"]


def get_soc_profile(soc_slug: str) -> SocProfile:
    """Return the declarative SocProfile for a canonical or aliased SoC slug."""
    return SOC_PROFILES[normalize_soc_slug(soc_slug)]


def normalize_role(raw_role: str | None) -> str | None:
    """Normalize a BrakerRak role or alias to a canonical 6-role slug, or None if unrecognized."""
    if not raw_role:
        return None
    cleaned = raw_role.strip().lower()
    if cleaned in ROLE_ALIASES:
        return ROLE_ALIASES[cleaned]
    if cleaned in ROLE_DEFAULTS:
        return cleaned
    return None


def legacy_role_default_tune(raw_role: str | None) -> str | None:
    """Return implied default tune ONLY for retired legacy *bench aliases, else None."""
    if not raw_role:
        return None
    cleaned = raw_role.strip().lower()
    return LEGACY_ROLE_DEFAULT_TUNES.get(cleaned)


def default_tune_for_role(raw_role: str | None) -> str:
    """Map canonical or legacy role to default tune (1:1 with brak_role_to_rvdk_tune)."""
    if not raw_role or not raw_role.strip():
        return "data"
    legacy_hint = legacy_role_default_tune(raw_role)
    if legacy_hint is not None:
        return legacy_hint
    canon = normalize_role(raw_role)
    if canon is not None and canon in ROLE_DEFAULTS:
        return ROLE_DEFAULTS[canon].default_tune
    return "data"


def normalize_tune(raw_tune: str | None) -> str | None:
    """Normalize a hierarchical tune profile or alias to one of the 8 canonical tunes, or None."""
    if not raw_tune:
        return None
    cleaned = raw_tune.strip().lower()
    return TUNE_ALIASES.get(cleaned)


def normalize_edition_tune(raw_tune: str | None) -> str | None:
    """Normalize a BrakerRak Edition tune token/alias to its canonical edition slug, or None."""
    if not raw_tune:
        return None
    cleaned = raw_tune.strip().lower()
    return EDITION_ALIASES.get(cleaned)


def edition_to_rvdk_tune(raw_edition: str | None) -> str | None:
    """Map a BrakerRak Edition slug to its underlying canonical RVDK tune profile, or None."""
    canon = normalize_edition_tune(raw_edition)
    if canon is None:
        return None
    return EDITION_SPECS[canon].rvdk_tune


def split_tune_profile(raw_tune: str | None) -> tuple[str | None, str | None]:
    """Split a tune token into (base_tune, accel_subtarget), normalizing aliases first."""
    canon = normalize_tune(raw_tune)
    if canon is None:
        return (None, None)
    if ":" in canon:
        base, sub = canon.split(":", 1)
        return (base, sub)
    return (canon, None)


def get_role_defaults(node_role: str) -> RoleDefaults:
    """Return service enablement, stem, and default tune for a canonical or aliased node role."""
    cleaned = normalize_role(node_role) or node_role.strip().lower()
    if cleaned in ROLE_DEFAULTS:
        return ROLE_DEFAULTS[cleaned]
    return RoleDefaults(
        stem="brakerrak",
        enable_postgres=False,
        enable_mqtt_broker=False,
        enable_nfs_server=False,
        default_tune="base",
    )


def should_ignore_accelerators(node_role: str, tune_profile: str | None = None) -> bool:
    """Return True when ORT must ignore AI accelerators for this role/tune combination.

    Accelerators are always ignored on pure data/IoT personas (brakerbox, thingbox)
    and whenever the effective base tune profile is not ``ai``.
    """
    normalized_role = normalize_role(node_role) or node_role.strip().lower()
    if normalized_role in ACCELERATOR_IGNORED_PERSONAS:
        return True
    effective_tune = (
        normalize_tune(tune_profile)
        if tune_profile is not None and tune_profile.strip()
        else None
    )
    if effective_tune is None:
        effective_tune = default_tune_for_role(node_role)
    base_tune, _ = split_tune_profile(effective_tune)
    return base_tune != "ai"
