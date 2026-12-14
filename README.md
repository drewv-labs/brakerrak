<div align="center">

  <img src="./.github/images/brakerrak-banner.png" alt="BrakerRak Banner" width="80%"/>

  Unshackle *the world's most advanced open source database* for *the future of compute*...

</div>

---

As a R&D platform, BrakerRak's core objectives are to streamline tuning and benchmark data systems & hardware accelerators across current [RISC-V](https://en.wikipedia.org/wiki/RISC-V) hardware offerings with scientific rigor.

BrakerRak is designed around **Tech Stack Focus Anchors** and a **Dual-Axis Architecture** to help manage sterile test environments and organize, deploy, & capture experiments in high resolution.

---

## Tech Stack Focus Anchors

### Data System Focus Anchors

> Current **Data System Focus Anchors** represent the default choices used by BrakerRak. These focus anchors are not an exhaustive list of various data systems software supported and used by BrakerRak as the aim is to grow into a rich RISC-V Data Systems & AI/ML ecosystem.

**[PostgreSQL](https://www.postgresql.org/)**<br>
Named in tribute to database pioneer [Michael Stonebraker](https://en.wikipedia.org/wiki/Michael_Stonebraker), BrakerRak's primary core objective is accelerating latest versions of **PostgreSQL** on RISC-V bare-metal silicon. At the edge or in a server rack, BrakerRak is dedicated to rigorous, deep **PSQL** systems benchmarking & analysis toward studying how **PSQL** performs across various RISC-V profiles & ratifications, compiling optimized [riscv64 builds of the latest PSQL versions & features](https://github.com/drewv-labs/riscv-data-kit/releases), and setting up RISC-V nodes as [PSQL Buildfarms](https://wiki.postgresql.org/wiki/PostgreSQL_Buildfarm_Howto). 

**[NFS-Ganesha](https://github.com/nfs-ganesha/nfs-ganesha)**<br>
Operating as a versatile userspace NFS system, **NFS-Ganesha** is the BrakerRak NFS standard. **Ganesha's** major super power for an R&D system is that it's shielded from crusty vendor BSP kernel modules across the variety of RISC-V boards out in the wild. Also... more elephants! NFSv4 kernel system is supported by BrakerRak via optional flags and config.

### Hardware Accelerator Focus Anchors

> Current **Hardware Accelerator Focus Anchors** represent phase 1 development anchors while project matures to ensure performance observations are captured accurately across silicon in a controlled manner with ongoing hardware accelerator support expansion to come.

**[Hailo AI Accelerators](https://hailo.ai/products/ai-accelerators/)**<br>
The **Hailo-8** (26 TOPS) and **Hailo-8L** (13 TOPS) M.2 NVMe NPU modules provide astounding power per watt making them world-class accelerators for int8 or int4 operations. The *Hailo-10H* is rated at 40 TOPS int4 (20 TOPS int8) with 8gb onboard memory. As such, the *Hailo* *8* and *10* series modules are the NPU Accelerator Focus Anchor.   

**[Tenstorrent Blackhole p150 Accelerators](https://tenstorrent.com/hardware/cards)**<br>
Powered by 120 Tensix RISC-V compute tiles (600 RV32 baby harts driving 120 AI coprocessors) plus 16 coherent SiFive X280 RV64 harts & 32GB GDDR6 onboard memory, **Tenstorrent's Blackhole p150** card will serve as the PCIe GPU Accelerator Focus Anchor. Note: *p150a* (active cooled) units used in development.

---

## Dual-Axis Architecture: Roles x Tunes x Targets

### 1. Canonical Role Personas (`src/roles/` & `/etc/brakerrak/node.env`)

Flip any supported RISC-V node statelessly between production data brokering, discrete GPU/Blackhole AI compute, Edge NPU inference, ESP32-P4 edge sensor telemetry, or hot-swappable development & isolated benchmarking via `brakerrak --role <persona> [--tune <profile>]`:

| Role (`--role`) | Default `--tune` | PostgreSQL 18.7 (`io_uring`) | Mosquitto MQTT (`:1883`) | NFSv4 Vault Server (`ganesha` / `kernel`) | CarrierPigeons Role | Purpose |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **brakerbox** | `data` | Active + Warm/Cold RAID Tablespaces | Enabled (Persisted on 4Kn NVMe) | Exports RAID Vaults (or Dedicated `lv_nfsvault` Btrfs LV when `WITH_RAID=false`) | `pigeoncoop+pigeoneer` | Prod Data Broker & CTD Vault |
| **babbagebox** | `ai` *(or `ai:<accel>`)* | Disabled by Default (`--with-pg` opt-in; frees RAM/HugePages for Blackhole/GPU) | Disabled | Disabled | `pigcan+pigeoneer` | Prod Heavy AI / Discrete Accelerator Workhorse + PigeonCannon |
| **billybox** | `ai` *(or `ai:<accel>`)* | Disabled by Default (`--with-pg` opt-in; full Edge NPU memory headroom) | Disabled | Disabled | `pigeoneer` | Prod Edge AI / NPU Inference Node |
| **thingbox** | `iot` | Disabled (`riscv32`/`sd` target) | Disabled | Disabled | `pigeoneer` | Prod Per-Unit Edge IoT/Sensor Kit |
| **devbox** | `base` *(hot-swappable across all 8 tunes)* | Disabled on `base`/`ai*`/`iot`; **Auto-Enabled under `--tune data`** on `riscv64` (`--with-pg` opt-in elsewhere) | Disabled by Default (`--with-mqtt` opt-in) | Disabled by Default (`--with-nfs` opt-in) | `pigeoneer` | Unified Hot-Swappable RISC-V Dev, RVDK Release-Build & Isolated Benchmark Node |
| **mulebox** | `base` *(hot-swappable across all 8 tunes)* | Disabled on `base`/`ai*`/`iot`; **Auto-Enabled under `--tune data`** (`--with-pg` opt-in elsewhere) | Disabled by Default (`--with-mqtt` opt-in) | Disabled by Default (`--with-nfs` opt-in) | `pigeoneer` | Non-RISC-V (`amd64` / `arm64`) Supplemental & Support `DevBox` (Ecosystem Gaps e.g. `.hef` Compilation & Contextual Cross-ISA Baseline Parity Studies) |

> **Brownfield Alias Compatibility:** Retired `*bench` role names (`brakerbench`, `babbagebench`, `billybench`, `thingbench`, `devbench`) continue to work transparently as deprecated aliases that map to `--role devbox` paired with their corresponding `--tune` profile (`data`, `ai`, `iot`, or `base`) and atomically upgrade `/etc/brakerrak/node.env` on Pass 2.

### 2. Hierarchical `--tune` Profiles (`RVDK_TUNE_PROFILE`)

Workload-specific tuning (`rvdk deeptune`) runs automatically for all non-`base` profiles (pass `--no-deeptune` to suppress during forge). Qualified `ai:<accel>` profiles enforce a strict **pre-flight fail-fast hardware gate** before mutating `/etc/brakerrak/node.env`:

| `--tune` Profile | `rvdk deeptune` Base | Accelerator Sub-Target | Role Compatibility | Behavior |
| :--- | :--- | :--- | :--- | :--- |
| **`base`** | *(skipped — agnostic OS)* | *(none)* | `devbox`, `mulebox` | Clean, workload-agnostic OS baseline (`devbox` / `mulebox` default). Skips DeepTune, accelerator runtimes, and optional NVMe gating when PG/NFS are off. |
| **`data`** | `--tune data` | *(none)* | `brakerbox`, `devbox` *(riscv64)*, `mulebox` | PostgreSQL 18.7 `io_uring` + 4Kn storage-focused DeepTune. Auto-enables PostgreSQL on `devbox` (`riscv64`) and `mulebox`; ignores AI accelerators. |
| **`iot`** | `--tune iot` | *(none)* | `thingbox`, `devbox`, `mulebox` | Flash/sensor-friendly tickless DeepTune; ignores AI accelerators. |
| **`ai`** | `--tune ai` | *(lazy auto-detect)* | `babbagebox`, `billybox`, `devbox`, `mulebox` | AI OS DeepTune + lazy accelerator detection (`blackhole` -> `hailo` -> `gpu` -> `native`). Warns without aborting forge if no accelerator is seated. |
| **`ai:blackhole`** | `--tune ai` | `blackhole` | `babbagebox`, `billybox`, `devbox` *(riscv64)*, `mulebox` | Explicit Tenstorrent Blackhole (`0x1e52`) tuning + ORT (`ORT-D1_TENSTORRENT_RUNTIME`). **Fails fast** pre-flight if Blackhole PCIe silicon is absent. |
| **`ai:hailo`** | `--tune ai` | `hailo` | `babbagebox`, `billybox`, `devbox` *(riscv64)*, `mulebox` | Explicit Hailo-8/8L/10H (`0x1e60`) tuning (`rvdk mods/hailo`) + ORT (`ORT-D1_HAILO_RUNTIME`). **Fails fast** pre-flight if Hailo PCIe NPU is absent. |
| **`ai:gpu`** | `--tune ai` | `gpu` | `babbagebox`, `billybox`, `devbox` *(riscv64)*, `mulebox` | Explicit discrete PCIe GPU (`0x1002` / `0x10de` / `0x8086` display/3D class) tuning + ORT (`ORT-D1_GPU_RUNTIME`). **Fails fast** pre-flight if no discrete GPU is seated. |
| **`ai:native`** | `--tune ai` | `native` | `babbagebox`, `billybox`, `devbox`, `mulebox` | Explicit onboard/SoC-integrated NPU or vector engine tuning + ORT (`ORT-03_NATIVE_NPU`, `ORT-D1_NATIVE_NPU_RUNTIME`). **Fails fast** pre-flight on SoCs without native AI acceleration. |

### 3. Silicon Targets (`src/soc-drawer/`)

| SoC / Board | Core Complex & Pipeline | ISA Profile & Compiler Flags | Status |
| :--- | :--- | :--- | :--- |
| ESWIN EIC7700X (HiFive Premier P550 / Milk-V Megrez) | 4x SiFive P550 (3-Wide OoO @ 1.4–1.8GHz + 19.95 TOPS NPU) | RVA20 (-O3 -march=rv64gc_zba_zbb -mcpu=sifive-p550) | **Active / Verified** ([BrakerBox-P550](./doc/builds/brakerbox-p550/brakerbox-p550.md)) |
| StarFive JH7110 / JH7110S (VF2 / VF2 Lite / Mars / OPi RV) | 4x SiFive U74 (2-Wide InO @ 1.25–1.5GHz) | RVA20 (-O3 -march=rv64gc_zba_zbb -mcpu=sifive-u74) | **Active / Verified** ([BrakerBox-VF2](./doc/builds/brakerbox-vf2/brakerbox-vf2.md)) |
| SpacemiT K1/M1 (OPi RV2 / OPi R2S / Jupiter / BPI-F3 / CM6) | 8x SpacemiT X60 (2-Wide InO @ 1.6–1.8GHz + 2.0 TOPS) | RVA22 + 256-bit RVV 1.0 | **Active / Bring-Up** |
| UltraRISC UR-DP1000 (Milk-V Titan) | 8x UR-CP100 (4-Wide OoO @ 2.0GHz + PCIe Gen4 x16) | RVA22 + H-Ext 1.0 | **Active / Bring-Up** |
| Tenstorrent Blackhole (p150a PCIe AI Accelerator) | 120x Tensix Tiles (600x RV32) + 16x SiFive X280 (@ 1.35GHz, 32GB GDDR6, PCIe Gen5 x16) | RV64GCV (512-bit RVV 1.0) + Tensix RV32 | **Active / Bring-Up** |
| Espressif ESP32-P4 (Waveshare ESP32-P4-WIFI6-DEV-KIT) | 2x HP RV32 Harts @ 360–400MHz + LP Hart (nommu, SDMMC + ESP32-C6 Wi-Fi 6) | RV32IMAFC + Zicsr/Zifencei + PIE SIMD (-mabi=ilp32f) | **Active / Bring-Up** ([ThingBox-P4](./doc/builds/thingbox-p4/thingbox-p4.md)) |
| SpacemiT K3 (Milk-V Jupiter 2 / Firefly AIBOX-K3) | 8x SpacemiT X100 (4-Wide OoO @ 2.4GHz + 60 TOPS) | RVA23 + 1024-bit RVV 1.0 | EnRoute |
| SiFive Freedom U740 (HiFive Unmatched Rev B) | 4x SiFive U74 (2-Wide InO @ 1.2GHz + PCIe Gen3 x8) | RVA20 (RV64GC) | Planned |
| Tenstorrent Atlantis | 8x Tenstorrent Ascalon-X (Wide OoO + PCIe Gen5) | RVA23 + 256-bit RVV 1.0 | Planned |

---

<div align="center">

<img src="./doc/assets/sifive-hifive-premier-p550-sn850x-server-layout.png" alt="BrakerBox-P550" width="500"/>

*HiFive Premier P550 1U [BrakerBox-P550](https://github.com/drewv-labs/brakerrak/blob/main/doc/builds/brakerbox-p550/brakerbox-p550.md) build*

</div>

---

## Ecosystem Layering

[RVDK (riscv-data-kit)](https://github.com/drewv-labs/riscv-data-kit) 

Provides the foundational RISC-V idempotent day-0 media flashers, bare-metal bootstrappers, multi-layer kernel tuners, & prebuilt package catalog. BrakerRak leverages **RVDK** to deterministically provide controlled test environments, hot-swappable system tuning (data brokering vs ML use cases), and exposes performance metric interfaces, e.g., `perf` counters, for CarrierPigeons to tap into.   

[CarrierPigeons](https://github.com/drewv-labs/carrierpigeons)

Provides a configurable Go-driven **Continuous Telemetric Documentation (CTD)** mesh, distributed systems orchestration plane, **Runner** dispatch, analytics layer, AI powered diagnostics & support, and an MCP service that can be plugged into modern agent harnesses. 

> The lightweight high-throughput **CTD** mesh provides passive hardware-bound wide event observability that captures deep system measurements without interfering with latency sensitive experiments and delivers document blobs to the unified *PSQL-powered* **CTD Ledger** over *MQTT network*. Collects and streams bare-metal metric readings from each node with minimal observer effects creating clean, reliable systems information that's immediately ready for insight mining or deep systems analysis. 

> **CarrierPigeons** also provides a distributed systems orchestration platform to reduce friction of managing a R&D cluster so we can spend more time on the science & engineering. 

> Tap into **CarrierPigeon's** **Runner** system to deploy prebuilt Go or ephemeral shell/Python executable functions to a single node or batch tagged groups or chained combinations, a real cheatcode for tasks like cluster maintenance or organizing selective multi-node benchmarks.  

> Collecting data is one piece of the puzzle, **PigeonMath** provides the analytics layer, interface, and toolkit to expand **CTD Ledger** analysis to your specific use case. Use **PigeonMath** to develop certified views to feed custom analytic pipelines or to enrich AI Agent support & diagnostic context. **PigeonMath** also constructs live system DAGs to model your cluster and provide layered lenses to explore your system and data.

> Having a context-aware AI buddy to help diagnose issues, provide insights around abnormal node metrics, or to run an ad-hoc ephemeral Runner on your behalf can help keep focus on the science and engineering or to provide support when sh!t hits the fan. **PigeonCare** is here for us all!

> Lastly, **CarrierPigeons** gives us a *MCP service* allowing devs & researchers to plug their favorite harnesses and tools directly to the mesh. Work in the environment you're most comfortable with and empowered by. 

---

## Ask your doctor if BrakerRak is right for you!

While BrakerRak provides the complete package, devs may only be interested in specific aspects to integrate into their workflows and applications.

* **Use [RVDK](https://github.com/drewv-labs/riscv-data-kit) standalone** if you want unopinionated building blocks—plugging Day-0 OS de-bloating, safe vendor DTB/U-Boot upgrades, `deeptune` kernel tuning, `4Kn` NVMe formatting, or prebuilt `io_uring` PostgreSQL 18.7 directly into your own scripts, Ansible playbooks, or CI pipelines without adopting an external stack.

* **Use [CarrierPigeons](https://github.com/drewv-labs/carrierpigeons) standalone** if you want a lightweight-but-mighty Go-powered distributed telemetry, orchestration, execution, and analytics suite with baked in AI Agent + MCP power. Note: **CarrierPigeons** is designed to run on and support heterogeneous architectures, **CarrierPigeons is not RISC-V exclusive** like **RVDK** and **BrakerRak** are designed to be.

* **Use [`BrakerRak`](https://github.com/drewv-labs/brakerrak) (`brakerrak`)** if you want the full turnkey bare-metal RISC-V data systems, telemetry, & edge AI R&D engine combining the might of **RVDK** & **CarrierPigeons**. Note: **BrakerRak**, while designed to be a R&D platform, can easily be used to converge production ready machines deterministically & idempotently making it a great tool for provisioning reliable & performant RISC-V data brokers & AI systems into production.

<div align="center">

<img src="./doc/assets/brakerrak-term-psql-install.png" alt="BrakerBox-P550" width="600"/>

</div>

---

<div align="center">

## BrakerRak Quickstart (`curl | sudo bash` & `brakerrak` CLI)

</div>

### 1. Remote One-Liner Convergence

**BrakerRak's** root `forge.sh` reads `/etc/rvdk/kit.env` (or probes `/proc/device-tree/model`), installs/updates the shared engine at `/usr/local/share/brakerrak/engine`, links `/usr/local/bin/brakerrak` and `/usr/local/bin/rvdk`, validates explicit `--tune ai:<accel>` silicon pre-flight, generates `/etc/brakerrak/node.env` on Pass 1, and orchestrates the full **RVDK** convergence pipeline (formatting secondary NVMe to `4Kn` with `vg_braker` LVM, converging role/tune-gated PostgreSQL 18.7 / MQTT / NFSv4 services, and automatically applying workload-matched `rvdk deeptune` on non-`base` profiles):

```bash
# Install the brakerrak CLI & engine without running the convergence forge
curl -fsSL https://brakerrak.dev/install-cli.sh | sudo bash

# Converge node as a BrakerBox prod data broker (default Pass 1 role: brakerbox, --tune data)
curl -fsSL https://brakerrak.dev/forge.sh | sudo bash -s -- --role brakerbox

# Converge a clean, workload-agnostic DevBox baseline (--tune base) or isolated PG18 benchmark node (--tune data)
curl -fsSL https://brakerrak.dev/forge.sh | sudo bash -s -- --role devbox
curl -fsSL https://brakerrak.dev/forge.sh | sudo bash -s -- --role devbox --tune data

# Converge BabbageBox / BillyBox / DevBox AI targets (lazy auto-detect or fail-fast explicit accelerator)
curl -fsSL https://brakerrak.dev/forge.sh | sudo bash -s -- --role babbagebox --tune ai:blackhole
curl -fsSL https://brakerrak.dev/forge.sh | sudo bash -s -- --role billybox --tune ai:native
curl -fsSL https://brakerrak.dev/forge.sh | sudo bash -s -- --role devbox --tune ai:hailo

# Converge a non-RISC-V MuleBox support/parity baseline node (e.g. amd64 .hef builder or Blackhole/GPU parity baseline)
curl -fsSL https://brakerrak.dev/forge.sh | sudo bash -s -- --role mulebox --target amd64
curl -fsSL https://brakerrak.dev/forge.sh | sudo bash -s -- --role mulebox --target amd64 --tune ai:blackhole
```

### 2. Local `/usr/local/bin/brakerrak` Lifecycle & Stateless Persona/Tune Flipping

Once bootstrapped, use `brakerrak` CLI to flip node personas or `devbox` tune profiles statelessly (for example, validating a `DevBox` across `--tune base` -> `--tune data` -> `--tune ai:blackhole` before promoting to `BabbageBox`), manage live Dual-LVM storage elasticity, inspect **RVDK DeepTune** state, capture signed ORT/CTD hardware snapshots, verify idempotency, run showdowns, or roll back to factory Day-0 state:

```bash
# Re-converge node from /etc/brakerrak/node.env (Pass 2) or flip DevBox tunes & production personas on the fly
sudo brakerrak
sudo brakerrak --role devbox
sudo brakerrak --role devbox --tune data
sudo brakerrak --role devbox --tune ai
sudo brakerrak --role devbox --tune ai:hailo
sudo brakerrak --role devbox --tune ai:blackhole
sudo brakerrak --role devbox --tune ai:gpu
sudo brakerrak --role devbox --tune ai:native
sudo brakerrak --role babbagebox --tune ai:blackhole
sudo brakerrak --role billybox --tune ai:native
sudo brakerrak --role mulebox --target amd64
sudo brakerrak --role mulebox --target amd64 --tune ai:blackhole
sudo brakerrak --role brakerbox --with-tailscale --ts-ssh

# Stage ESP32-P4 (riscv32 / SD) convergence & DeepTune onto mounted FAT32 SD media (RVDK_P4_SD)
brakerrak --role thingbox --target p4 --stage-dir /Volumes/RVDK_P4_SD
brakerrak --role devbox --target p4 --tune iot --stage-dir /Volumes/RVDK_P4_SD
brakerrak --role devbox --target p4 --tune ai:native --stage-dir /Volumes/RVDK_P4_SD

# Apply or inspect role/tune-aware RVDK DeepTune (skips cleanly on `--tune base`)
sudo brakerrak deeptune
brakerrak deeptune status

# Inspect or rebalance live vg_braker Dual-LVM extents online (`lv_pgdata` XFS + `lv_nfsvault` Btrfs)
brakerrak storage status
brakerrak storage grow-psql --gb 100
brakerrak storage grow-nfs --mb 500
brakerrak storage autotune

# Toggle CPU frequency governor via RVDK (`eco`=powersave, `perf`=performance, `status`)
sudo brakerrak cpugov eco
sudo brakerrak cpugov perf
brakerrak cpugov status

# Capture a read-only Operational Readiness Test (ORT) & SHA-256 CTD snapshot in ~/.brakerrak/snapshots/
brakerrak ort --stage day1-post-forge
brakerrak ort --target espressif-esp32p4 --serial-port /dev/ttyACM0 --stage day1-post-forge
brakerrak ort --target p4 --telemetry-json /Volumes/RVDK_P4_SD/telemetry/ort.json --stage day0-pre-forge

# Execute the full 5-stage Day-0 -> Day-1 convergence & idempotency verification harness
sudo brakerrak verify --use-pkg-cache

# Seed the 50M-row torture table, run the cold-cache PG 18.7 sync vs worker vs io_uring showdown, & aggregate PyArrow CTD outputs
# (Wraps /usr/local/share/brakerrak/engine/src/benchmarks/seed-io-torture.sh, run-iouring-showdown.sh, & analyze_showdown.py)
brakerrak bench seed
brakerrak bench showdown
brakerrak bench analyze ~/.brakerrak/snapshots/benchmarks/<run_id>

# Roll back NVMe to factory 512e (512B) LBA sectors and scrub PG18/service state (preserving .deb cache)
sudo brakerrak reset --confirm-destroy --keep-pg-cache

# Print short git commit hash of the active BrakerRak engine
brakerrak branch

# Pull latest RVDK + BrakerRak engines from GitHub
sudo brakerrak update
```

---

<div align="center">

## Declarative Node Configuration (`/etc/brakerrak/node.env`)

</div>

On **Pass 1**, `forge.sh` converges the core OS, `4Kn` NVMe (`vg_braker/lv_pgdata` + `vg_braker/lv_nfsvault` on single-NVMe NFS builds), and role/tune-selected services using safe single-NVMe defaults (`WITH_RAID="false"`) and writes `/etc/brakerrak/node.env` (transparently migrating any legacy `~/.brakerrak/node.env`; override with `BRAKERRAK_NODE_ENV`).

To attach external USB/SATA Btrfs RAID 10 vaults or customize network exports for **Pass 2**, populate `RAID_ARRAYS_JSON` in `/etc/brakerrak/node.env` and re-run `sudo brakerrak`:

```bash
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-p550"
ADMIN_USER="adminusr"
LAB_SUBNET=""
RVDK_TUNE_PROFILE="data"

NVME_DEV="/dev/nvme0n1"
MOUNT_POINT="/mnt/nvme_pgdata"
NFS_MOUNT_POINT="/mnt/nfs_vault"

WITH_RAID="true"
RAID_ARRAYS_JSON='[
  {
    "name": "WarmVault",
    "id": "warmvault",
    "type": "warm",
    "label": "WARM_VAULT",
    "mount": "/mnt/warm_vault",
    "disks": 4,
    "min_bytes": 11000000000000,
    "max_bytes": 13000000000000,
    "tablespace": "ts_warm_vault",
    "nfs_fsid": 10,
    "nfs_dirs": ["models", "datasets", "benchmarks", "pg_backups", "ctd-vault"]
  }
]'

ENABLE_POSTGRES="true"
ENABLE_MQTT_BROKER="true"
MQTT_PORT="1883"
ENABLE_NFS_SERVER="true"
NFS_BACKEND="ganesha"
```

When `WITH_RAID="true"`, `BrakerRak` passes `RAID_ARRAYS_JSON` into `rvdk mods/btrfs-raid` and `rvdk mods/nfs-vault` to:

1. Match unmounted rotational candidate disks by byte-capacity bounds and assemble native kernel Btrfs RAID 10 volumes (`compress=zstd:3,nofail`).  

2. Register each array's PostgreSQL tablespace (`ts_warm_vault`, etc.) and scaffold shared `nfs_dirs`.  

3. Export vaults over NFSv4 via userspace `nfs-ganesha` (`FSAL_VFS`, safe even on vendor kernels lacking `CONFIG_NFSD`) or kernel `nfsd` (`--nfs-kernel`), falling back to the dedicated `lv_nfsvault` Btrfs LV (`${NFS_MOUNT_POINT}`) when `WITH_RAID="false"`.

4. Assert disk enumeration and mount health inside `ort-snapshot.py` while redacting physical drive serial numbers to `"REDACTED"` in companion `.public.json` manifests.

---

<div align="center">

## Deterministic 5-Stage Lifecycle State Machine (`brakerrak verify`)

</div>

1. **Stage 0 — Clean-Room ORT Baseline (`brakerrak ort --stage day0-pre-forge`):** 

Captures a zero-mutation JSON snapshot of factory PCIe link speeds, `512e` NVMe LBA formatting, rotational JBOD enumeration, and quiescent thermal/clock baselines.
<br>

2. **Stage 1 — Cold Convergence Forge (`brakerrak forge`):**

Dispatches 
* `rvdk day0`
* `rvdk mods/nvme-4kn` (`vg_braker` Dual-LVM or `85%VG`; optional on `devbox`/`mulebox` when NVMe is absent and PG/NFS are disabled)
* role/tune-gated `rvdk postgresql` (prebuilt `.tar.zst` or `--force-rebuild-pg` cold compile under `perf stat`), 
* optional `rvdk mods`:
  * `mosquitto`
  * `nfs-vault`
  * `btrfs-raid`
  * `rvdk deeptune` (auto-applied on non-`base` tunes; skipped on `base` or `--no-deeptune`)
  * `hailo` / `tenstorrent` / `gpu` / `native-npu` accelerator runtime hooks (under `ai` / `ai:<accel>`)
<br>

3. **Stage 2 — Idempotency Verification Pass (`brakerrak forge`):** 

Re-executes the full pipeline against the live node, asserting `100% [SKIP]` across converged stages with zero destructive storage mutations or unnecessary `apt-get update` passes.
<br>

4. **Stage 3 — Post-Forge CTD Provenance (`brakerrak ort --stage day1-post-forge`):** 

Emits a SHA-256 signed JSON manifest (`.json` + redacted `.public.json`) to `~/.brakerrak/snapshots/` verifying `4Kn` block alignment, active `io_uring` backend configuration, `Sv39` HugePage consumption, accelerator runtime readiness, and tablespace/NFSv4 routing.
<br>

5. **Option A Rollback (`brakerrak reset --confirm-destroy`):** 

Tears down services and LVM volumes, hardware-reformats the NVMe back to factory `512e` (`512B`) LBA sectors, and scrubs Day-1 state for repeatable clean-room testing.

---

<div align="center">

𓃰 [DREW-V LABS](https://github.com/drewv-labs) // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
