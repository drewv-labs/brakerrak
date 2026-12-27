# BrakerRak Build Guides  


Build Guides serve to document bare-metal production nodes curated by DREW-V Labs using BrakerRak. The guides include real benchmark data produced by the featured node along with the specific BrakerRak configuration and tuning manifest that drove the benchmarked figures. These documents are meant to act as published artifacts to support the BrakerRak project in addition to providing complete, optimized RISC-V edge data brokering & AI devices that are ready to tackle the most demanding of projects.

Where BrakerRak provides the engine, these build guides provide the instruction manual on how to leverage BrakerRak to get the most out of each specific node and to provide reliable data so you can get an idea of what to expect from each board and help choosing which RISC-V system is right for your project. Each build will have a flashable image under BrakerRak releases, providing the fastest avenue from silicon delivery to deployment via `brakerrak flash` utility. 

Initial builds will be tuned via Google Gemini 4 Neon Extra model to give starting points that will be continusously updated as better tunes are achieved through continuous R&D. Gemini tuning is achieved by giving the agent access to a bare-metal test node to run rigorous build tuning operations leveraging BrakerRak kit for tune provenance and CarrierPigeons as test harness + performance metric collection. The Agent is tuning real silicon then documenting the process and providing data. Each tuned build & tuning process is closely reviewed and tested by human dev to ensure quality and spec alignment.

Lastly, DREW-V Labs actively deploys and leverages these builds in the lab running CarrierPigeons mesh full time to capture system information. This data is then used to compare with synthetic data testing as a kind of backtesting exercise which helps to improve the tuning process and produce leaner, meaner machines.

---

## Build Editions

Every curated BrakerRak reference build follows a canonical three-part grammar: **`<Role>-<Board>:<Edition>`** (for example, `BrakerBox-Titan:BiDrive`, `BrakerBox-P550:BlackVault`, or `BabbageBox-Titan:Blackhole`).

- **`<Role>`** defines the node's operational persona and software contract (`BrakerBox` data broker, `BlaiseBox` edge AI node, `BabbageBox` heavy AI/ML workhorse, `ThingBox` 32-bit IoT sensor node).
- **`<Board>`** identifies the physical RISC-V platform, SoC, and Board Support Package (BSP).
- **`<Edition>`** defines the **hardware payload architecture and optimization profile**—standardizing storage tiering, networking fabric, compute accelerator payloads, and platform-specific OS/BSP unlocks so performance expectations and tuning profiles remain directly comparable across boards.

### Data & Storage Editions (`BrakerBox`)

| Edition | Reference Hardware Payload | Operational Profile & Optimization Intent |
| :--- | :--- | :--- |
| **BlackDrive** | Single WD_BLACK NVMe SSD (SN7100/SN750 on SBC-class boards; SN850X/SN8x series on heavier boards: Premier P550, Milk-V Titan, and Milk-V Jupiter 2) | Canonical base BrakerBox edition. Lightweight, minimalistic single-drive edge data broker tuned for maximum I/O efficiency, low tail latency, and clean bare-metal determinism with minimal hardware overhead. |
| **BiDrive** | Dual WD_BLACK NVMe SSDs (dedicated OS boot NVMe + dedicated native 4Kn Dual-LVM payload NVMe on an independent PCIe root complex) | Effectively BlackDrive+. Physically isolates OS boot/journal traffic from PostgreSQL 18 io_uring WAL/PGDATA and NFSv4 vaults, unlocking native 4Kn LBA geometry and a stronger I/O optimization profile. |
| **BlackVault** | BlackDrive NVMe foundation + multi-bay external USB 3.2 or PCIe SATA HDD Btrfs RAID 10 storage | High-capacity, multi-tier big-storage hub node pairing Tier 0 transactional NVMe with multi-terabyte warm/cold PostgreSQL tablespaces and NFS-Ganesha vaults. |
| **DecaNIC** | BlackDrive NVMe foundation + discrete PCIe 10GbE NIC | High-speed LAN data server removing the 1GbE wire-speed bottleneck so concurrent PostgreSQL OLTP, NFSv4 streaming, and high-velocity telemetry replication can tap PCIe Gen4 NVMe bandwidth. |
| **InferBase** | BlackDrive NVMe foundation + onboard or discrete AI accelerator | Hybrid intelligent edge data broker uniting full transactional brokering (PostgreSQL 18 + NFSv4 + PigeonCoop) with local edge inference and lightweight LLM / embedding support. |
| **Slonik** | BlackDrive or BiDrive 4Kn WD_BLACK NVMe foundation dedicated exclusively to PostgreSQL PGDATA & WAL | Pure PostgreSQL server build with NFS-Ganesha, MQTT, and auxiliary brokering services stripped out—dedicating 100% of CPU harts, RAM/HugePages, IRQ lanes, and 4Kn NVMe io_uring bandwidth to PostgreSQL 18 OLTP/OLAP throughput and deterministic tail latency. |
| **Ganesha** | BlackDrive NVMe or BlackVault multi-tier NVMe + Btrfs RAID 10 storage foundation | Pure NFS-Ganesha file server build with PostgreSQL, MQTT, and auxiliary brokering services stripped out—dedicating 100% of CPU harts, memory/cache headroom, NIC queues, and Btrfs zstd:1 storage I/O to userspace NFSv4 throughput and low-latency metadata operations. |

### Edge AI Editions (`BlaiseBox`)

Edge AI editions are named directly after their active inference accelerator:

| Edition | Accelerator Payload | Operational Profile & Optimization Intent |
| :--- | :--- | :--- |
| **Hailo8L / Hailo8 / Hailo10H** | Discrete M.2 / PCIe Hailo NPU modules (Hailo-8L 13 TOPS, Hailo-8 26 TOPS, Hailo-10H 20 TOPS with 8GB LPDDR4X) | Per-module HailoX editions providing PCIe, DMA/IRQ, thermal, and runtime tunes tailored to each specific Hailo silicon generation. |
| **A100** | Milk-V Jupiter 2 integrated 8-core A100 AI processor (30 TOPS INT8) | Self-contained native RISC-V edge inference node tuned around Jupiter 2's onboard NPU with zero discrete PCIe accelerator overhead. |
| **Eswin20T** | SiFive HiFive Premier P550 integrated ESWIN EIC7700X 20 TOPS NPU + 4× AI DSP (RockOS) | Self-contained 4-hart OoO edge AI appliance locking 1.50 GHz NPU + 1.04 GHz DSPs, active `pwm1=80%` cooling, 4-hart PLIC isolation, `BBR` 1GbE, HS400 eMMC `none/rqa=1`, and non-OS NVMe masking. |
| **KyX1** | SpacemiT K1/M1 integrated Ky X1 vector/AI engine (2 TOPS INT8) | Ultra-compact SBC edge inference edition for low-power vision and sensor-pipeline workloads (e.g. OrangePi RV2). |

### Heavy AI Editions (`BabbageBox`)

Heavy AI/ML workstation and accelerator-cluster editions are named after their discrete PCIe compute payload:

| Edition | Accelerator Payload | Operational Profile & Optimization Intent |
| :--- | :--- | :--- |
| **Blackhole** | Tenstorrent Blackhole p150a PCIe Gen4/Gen5 APU | Flagship pure RISC-V ML engineering workhorse (including large-BAR PCIe iATU bypass tuning on UR-DP1000) built for PyTorch training, ONNX quantization, compilation, and heavy inference. |
| **HailoHive** | 1–4× Hailo-10H multi-NPU cluster via PCIe bifurcation/switching | Scaled multi-NPU inference hive delivering parallel multi-stream vision, batch inference, and concurrent edge LLM throughput inside a single chassis. |

### Special Editions (Platform / BSP-Specific)

Platform-exclusive editions built on alternate BSPs or vendor OS stacks that unlock additional silicon capabilities:

| Edition | Target Platform & OS Stack | Operational Profile & Optimization Intent |
| :--- | :--- | :--- |
| **RockDrive** | SiFive HiFive Premier P550 on RockOS | RockOS-driven BlackDrive edition unlocking higher ESWIN EIC7700X clock frequencies on single-NVMe data brokering. |
| **RockVault** | SiFive HiFive Premier P550 on RockOS | RockOS-driven BlackVault edition combining unlocked SoC clocks with Tier 0 4Kn NVMe and multi-bay RAID vault storage. |
| **RockAI** | SiFive HiFive Premier P550 on RockOS | RockOS-driven BlaiseBox AI edition activating and tuning the EIC7700X's native ~20 TOPS onboard NPU. |

> **Taxonomy Note (`BrakerBox-P550:InferBase`):** On the SiFive HiFive Premier P550, enabling the onboard `~20 TOPS` NPU alongside `BlackDrive` data brokering requires RockOS under the hood. Rather than introducing a separate `RockInfer` label, this build intentionally keeps the canonical **`InferBase`** edition name to preserve clean taxonomy parity across all `InferBase` builds (`Jupiter2`, `RV2`, and `P550`).

---

## Current (and Ongoing) Build Guides:

### BrakerBox:

- **[BrakerBox-P550:RockDrive](brakerbox/p550/rockdrive/build.md):** Unlocked `1.80 GHz` RockOS (`Linux 6.6.88-win2030`, `Debian trixie/sid`) SiFive HiFive Premier P550 (`ESWIN EIC7700X`, 4× 3-Wide OoO P550, `32 GiB` LPDDR5) single-NVMe Race-Car edge data broker pairing soldered `128 GB` HS400 eMMC (`none/rqa=1/ra=128`, `936 MiB` rootfs / `205 MiB` Golden Image) with a native `4Kn` Dual-LVM `1TB WD_BLACK SN850X`, dual-1GbE `bond0` (`end0`+`end1` `balance-alb`, `1,868 Mbps` dual-peer egress, permanent `end0` MAC in `/run`, `BBR` + `RPS=0xc`), PostgreSQL 18.7 `io_uring` (`6GB` `shared_buffers`, `wal_compression=lz4`, `io_combine_limit=256kB`, `17.92 s` 50M-row Bitmap = `-33.6%` vs `1.4 GHz`), warning-free NFS-Ganesha 5.9 (`Minor_Versions=0,1` `READ_PLUS` fix, `RPC_Ioq_ThrdMax=16` `+45.1%` 1M Write), and `16,000 ev/s` zero-drop `PigeonCoop` ([Tuning Engineering Log](brakerbox/p550/rockdrive/tuning-process.md)).

- **[BrakerBox-P550:BlackVault](brakerbox/p550/blackvault/build.md):** Heavy 1U SiFive HiFive Premier P550 (ESWIN EIC7700X, 4× 3-Wide OoO P550 @ 1.4 GHz, 32GB LPDDR5) edge data broker and multi-tier storage server.

- **[BrakerBox-Titan:BiDrive](brakerbox/titan/bidrive/build.md):** High-velocity dual-NVMe Milk-V Titan (UltraRISC UR-DP1000, 8× 4-Wide OoO UR-CP100 @ 2.0 GHz, 32GB RAM) edge data broker pairing an onboard M.2 PCIe Gen4 ×4 OS SSD with a dedicated PCIe-adapted 4Kn Dual-LVM payload SSD (XFS + Btrfs zstd:1).

- **[BrakerBox-RV2:BlackDrive](brakerbox/rv2/blackdrive/build.md):** Compact single-NVMe Orange Pi RV2 (SpacemiT K1 / Ky X1, 8× 2-Wide In-Order X60 @ 1.6 GHz, 8GB LPDDR4X) edge data broker pairing microSD root OS with a native 4Kn Dual-LVM 1TB WD_BLACK SN7100 payload NVMe, `x1_emac` `GRO=off` + Cluster-1 IRQ/RPS isolation (`84×` fewer retransmits), PostgreSQL 18.7 `io_uring` + `wal_compression=lz4`, warning-free NFS-Ganesha 6.5 over `Btrfs zstd:1`, and strict Hailo-8L inactivity ([Tuning Engineering Log](brakerbox/rv2/blackdrive/tuning-process.md)).

- **[BrakerBox-VF2:BlackDrive](brakerbox/vf2/blackdrive/build.md):** Canonical 4-hart 2-Wide In-Order StarFive VisionFive 2 v1.3B (JH7110, 4× SiFive U74 @ 1.5 GHz, 8GB LPDDR4, microSD) + native `4Kn` Dual-LVM `1TB WD_BLACK SN770` (`PCIe Gen2 ×1`) edge data broker featuring PostgreSQL 18.7 `io_uring` (`eic=16`, `io_combine_limit=256kB`, `Sv39` HugePages), SN770 `APST=0` / `io_timeout=3000ms` PLDA MSI-X hardening, 3-way PLIC IRQ isolation (`-48.2%` LAN RTT, `+80.4%` `c=1` SQL RO), warning-free NFS-Ganesha V15.13 (`MemoryHigh=2560M`, `+68.3%` `stat`), and `8,001 rows/s` zero-drop `PigeonCoop` ingestion ([Tuning Engineering Log](brakerbox/vf2/blackdrive/tuning-process.md)).

### BlaiseBox:

- **[BlaiseBox-P550:Eswin20T](blaisebox/p550/eswin20t/build.md):** Hyper-tuned SiFive HiFive Premier P550 (`ESWIN EIC7700X`, 4× 3-Wide OoO P550 @ `1.80 GHz`, `32 GiB` LPDDR5, `128 GB` HS400 eMMC, RockOS `6.6.88-win2030`) integrated `20 TOPS` NPU (`1.50 GHz`) + 4× AI DSP (`1.04 GHz`) edge AI inference appliance featuring active `pwm1=80%` cooling (`0` thermal throttling across 60 s `31.4 W` soaks), 4-hart PLIC IRQ isolation, `st_gmac` `BBR + pfifo_fast` 1GbE (`+144 Mbps` bidir over `cubic`), HS400 eMMC `none/rqa=1` (`-70.8%` mixed write p99), non-OS PCIe NVMe masking, `972 MiB` Race-Car rootfs, and a pure-RISC-V `BabbageBox-Titan` training/quantization/compilation toolchain ([Tuning Engineering Log](blaisebox/p550/eswin20t/tuning-process.md)).

- **[BlaiseBox-VF2:Hailo8](blaisebox/vf2/hailo8/build.md):** Hyper-tuned StarFive VisionFive 2 v1.3B (JH7110, 4× 2-Wide In-Order SiFive U74 @ 1.5 GHz, 8GB LPDDR4, microSD) + Hailo-8 M.2 NPU (26 TOPS INT8, PCIe Gen2 ×1) edge AI inference node with 3-way PLIC IRQ isolation, `MRRS=4096 B` / `D0` persistence, and `2.18×–5.39×` mixed-pipeline throughput scaling ([Tuning Engineering Log](blaisebox/vf2/hailo8/tuning-process.md)).

### BabbageBox:

- **[BabbageBox-Titan:Blackhole](babbagebox/titan/blackhole/build.md):** Flagship RISC-V ML engineering workstation built on Milk-V Titan V1.2 (UltraRISC UR-DP1000, 8× 4-Wide OoO UR-CP100 @ 2.0 GHz, 64GB DDR4 ECC, 1TB WD_BLACK SN850X) + Tenstorrent Blackhole `p150a` (`1e52:b140`, PCIe Gen4 ×16, `120` Tensix, `32 GB` GDDR6) with `4 × 1 GiB` coherent DMA HugePages, native `riscv64` `tt-smi` / PyTorch 2.15 / ONNX Runtime 1.31 (`GOMP_SPINCOUNT=0`, opt-in `jemalloc`), `4 GiB` `/dev/shm` QEMU `x86_64` `.hef` Docker compilation, and 4-Zone Zero-Convoy contention isolation ([Tuning Engineering Log](babbagebox/titan/blackhole/tuning-process.md)).


---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
