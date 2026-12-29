# BrakerRak Editions Build Guides  

Build Guides serve to document bare-metal production *Edition* nodes curated by DREW-V Labs using BrakerRak. The guides include real benchmark data produced by the featured node along with the specific BrakerRak configuration and tuning manifest that drove the benchmarked figures. These documents are meant to act as published artifacts to support the BrakerRak project in addition to providing complete, optimized RISC-V edge data brokering & AI devices that are ready to tackle the most demanding of projects.

Where BrakerRak provides the engine, these build guides provide the instruction manual on how to leverage BrakerRak to get the most out of each specific node and to provide reliable data so you can get an idea of what to expect from each board and help choosing which RISC-V system is right for your project. Each build will have a flashable image under BrakerRak releases, providing the fastest avenue from silicon delivery to deployment via `brakerrak flash` utility. 

Initial builds will be tuned via Google Gemini 4 Neon Extra model to give starting points that will be continusously updated as better tunes are achieved through continuous R&D. Gemini tuning is achieved by giving the agent access to a bare-metal test node to run rigorous build tuning operations leveraging BrakerRak kit for tune provenance and CarrierPigeons as test harness + performance metric collection. The Agent is tuning real silicon then documenting the process and providing data. Each tuned build & tuning process is closely reviewed and tested by human dev to ensure quality and spec alignment.

Lastly, DREW-V Labs actively deploys and leverages these builds in the lab running CarrierPigeons mesh full time to capture system information. This data is then used to compare with synthetic data testing as a kind of backtesting exercise which helps to improve the tuning process and produce leaner, meaner machines.

<div align="center">


<img src="./assets/brakerrak-frontal.jpg" alt="BrakerBox-P550" width="600"/>

</div>

---

## Build Editions

Every curated BrakerRak reference build follows a canonical three-part grammar: **`<Role>-<Board>:<Edition>`** (for example, `BrakerBox-Titan:BiDrive`, `BrakerBox-P550:BlackVault`, or `BabbageBox-Titan:Blackhole`).

- **`<Role>`** defines the node's operational persona and software contract (`BrakerBox` data broker, `BlaiseBox` edge AI node, `BabbageBox` heavy AI/ML workhorse, `ThingBox` 32-bit IoT sensor node).
- **`<Board>`** identifies the physical RISC-V platform, SoC, and Board Support Package (BSP).
- **`<Edition>`** defines the **hardware payload architecture and optimization profile**—standardizing storage tiering, networking fabric, compute accelerator payloads, and platform-specific OS/BSP unlocks so performance expectations and tuning profiles remain directly comparable across boards.

> **Platform OS Default (SiFive HiFive Premier P550):** Going forward, all `P550` (`ESWIN EIC7700X`) Edition builds default to **RockOS** (`Debian trixie/sid`, `Linux 6.6.88-win2030`, unlocked `1.80 GHz`) unless otherwise noted. Earlier Ubuntu 24.04 (`1.40 GHz`) P550 builds are archived under [`brakerbox/p550/legacy-ubuntu-24-04/`](brakerbox/p550/legacy-ubuntu-24-04/) for historical comparison and data mining.

### Data & Storage Editions (`BrakerBox`)

| Edition | Reference Hardware Payload | Operational Profile & Optimization Intent |
| :--- | :--- | :--- |
| **BlackDrive** | Single WD_BLACK NVMe SSD (SN7100/SN750 on SBC-class boards; SN850X/SN8x series on heavier boards: Premier P550, Milk-V Titan, and Milk-V Jupiter 2) | Canonical base BrakerBox edition. Lightweight, minimalistic single-drive edge data broker tuned for maximum I/O efficiency, low tail latency, and clean bare-metal determinism with minimal hardware overhead. |
| **BiDrive** | Dual WD_BLACK NVMe SSDs (dedicated OS boot NVMe + dedicated native 4Kn Dual-LVM payload NVMe on an independent PCIe root complex) | Effectively BlackDrive+. Physically isolates OS boot/journal traffic from PostgreSQL 18 io_uring WAL/PGDATA and NFSv4 vaults, unlocking native 4Kn LBA geometry and a stronger I/O optimization profile. |
| **BlackVault** | BlackDrive NVMe foundation + multi-bay external USB 3.2 or PCIe SATA HDD Btrfs RAID 10 storage | High-capacity, multi-tier big-storage hub node pairing Tier 0 transactional NVMe with multi-terabyte warm/cold PostgreSQL tablespaces and NFS-Ganesha vaults. |
| **DecaNIC** | BlackDrive NVMe foundation + discrete PCIe 10GbE NIC | High-speed LAN data server removing the 1GbE wire-speed bottleneck so concurrent PostgreSQL OLTP, NFSv4 streaming, and high-velocity telemetry replication can tap PCIe Gen4 NVMe bandwidth. |
| **InferBase** | BlackDrive NVMe foundation + onboard or discrete AI accelerator | Hybrid intelligent edge data broker uniting full transactional brokering (PostgreSQL 18 + NFSv4 + PigeonCoop) with local edge inference and lightweight LLM / embedding support. |
| **Slonik18** | BlackDrive or BiDrive 4Kn WD_BLACK NVMe foundation dedicated exclusively to PostgreSQL 18.7 PGDATA & WAL | Pure PostgreSQL 18.7 `io_uring` server build with NFS-Ganesha, MQTT, and auxiliary brokering services stripped out—dedicating 100% of CPU harts, RAM/HugePages, IRQ lanes, and 4Kn NVMe `io_uring` bandwidth to PostgreSQL 18.7 OLTP/OLAP throughput and deterministic tail latency. |
| **Slonik19** *(alias: `Slonik`)* | BlackDrive or BiDrive 4Kn WD_BLACK NVMe foundation dedicated exclusively to PostgreSQL 19.0 PGDATA & WAL | Pure PostgreSQL 19.0 server build with NFS-Ganesha, MQTT, and auxiliary brokering services stripped out—dedicating 100% of CPU harts, RAM/HugePages, IRQ lanes, and 4Kn NVMe bandwidth to PostgreSQL 19.0 mixed data pipelines and deterministic tail latency. |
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
| **Blackhole** | Tenstorrent Blackhole p150a PCIe Gen4/Gen5 ASIC AI Processor | Flagship pure RISC-V ML engineering workhorse (including large-BAR PCIe iATU bypass tuning on UR-DP1000) built for PyTorch training, ONNX quantization, compilation, and heavy inference. |
| **HailoHive** | 1–4× Hailo-10H multi-NPU cluster via PCIe bifurcation/switching | Scaled multi-NPU inference hive delivering parallel multi-stream vision, batch inference, and concurrent edge LLM throughput inside a single chassis. |

---


## Current (and Ongoing) Build Guides:

<div align="center">

<img src="./assets/brakerrak-stack-model.jpg" alt="BrakerBox-P550" width="600"/>

</div>

### BrakerBox:

- **[BrakerBox-P550:BlackVault](brakerbox/p550/blackvault/build.md):** Unlocked `1.80 GHz` RockOS (`Linux 6.6.88-win2030`, `Debian trixie/sid`) SiFive HiFive Premier P550 (`ESWIN EIC7700X`, 4× 3-Wide OoO P550, `32 GiB` LPDDR5) heavy Race-Car edge data broker & 3-tier storage hub pairing soldered `128 GB` HS400 eMMC (`1,030 MiB` rootfs / `243 MiB` Golden Image) with a native `4Kn` `2TB WD_BLACK SN850X` (`vg_braker/lv_pgdata`) + dual-xHCI `72 TB` raw / `33 TiB` usable USB 3.2 Btrfs RAID 10 vaults (`WarmVault` + `ColdVault`, `97.8%` linear scaling, `zstd:1` `4.4×` lower write CPU), dual-1GbE `bond0` (`balance-alb`, `1,856.9 Mbps` bidir `0` retrs, permanent `end0` MAC in `/run`, `BBR` + `RPS=0xe`), PostgreSQL 18.7 `io_uring` (`6GB` `shared_buffers`, `wal_compression=lz4`, `3,008.8` S100 / `2,699.2` S1000 RW TPS), warning-free NFS-Ganesha 5.9 (`Minor_Versions=0,1` `READ_PLUS` fix, `RPC_Ioq_ThrdMax=64`, `+45–50%` 4K warm IOPS), `16,000 ev/s` zero-drop `PigeonCoop`, and `20/20 [PASS]` Day-1 ORT ([Tuning Engineering Log](brakerbox/p550/blackvault/tuning-process.md) · [Legacy Ubuntu 24.04 Archive](brakerbox/p550/legacy-ubuntu-24-04/blackvault/build.md)).

- **[BrakerBox-P550:BlackDrive](brakerbox/p550/blackdrive/build.md):** Unlocked `1.80 GHz` RockOS (`Linux 6.6.88-win2030`, `Debian trixie/sid`) SiFive HiFive Premier P550 (`ESWIN EIC7700X`, 4× 3-Wide OoO P550, `32 GiB` LPDDR5) single-NVMe Race-Car edge data broker pairing soldered `128 GB` HS400 eMMC (`none/rqa=1/ra=128`, `936 MiB` rootfs / `205 MiB` Golden Image) with a native `4Kn` Dual-LVM `1TB WD_BLACK SN850X`, dual-1GbE `bond0` (`end0`+`end1` `balance-alb`, `1,868 Mbps` dual-peer egress, permanent `end0` MAC in `/run`, `BBR` + `RPS=0xc`), PostgreSQL 18.7 `io_uring` (`6GB` `shared_buffers`, `wal_compression=lz4`, `io_combine_limit=256kB`, `17.92 s` 50M-row Bitmap = `-33.6%` vs `1.4 GHz`), warning-free NFS-Ganesha 5.9 (`Minor_Versions=0,1` `READ_PLUS` fix, `RPC_Ioq_ThrdMax=16` `+45.1%` 1M Write), and `16,000 ev/s` zero-drop `PigeonCoop` ([Tuning Engineering Log](brakerbox/p550/blackdrive/tuning-process.md) · [Legacy Ubuntu 24.04 Archive](brakerbox/p550/legacy-ubuntu-24-04/blackdrive/build.md)).

- **[BrakerBox-P550:Slonik19](brakerbox/p550/slonik19/build.md):** Pure PostgreSQL 19.0 `io_uring` Race-Car edge database edition (`--tune slonik` / `slonik19`) on unlocked `1.80 GHz` RockOS (`Linux 6.6.88-win2030`, `Debian trixie/sid`) SiFive HiFive Premier P550 (`ESWIN EIC7700X`, 4× 3-Wide OoO P550, `32 GiB` LPDDR5, soldered `128 GB` HS400 eMMC) + native `4Kn` Single-LV `85%VG` XFS `1TB WD_BLACK SN850X` (`791.78 GiB` `vg_braker/lv_pgdata`, `APST=0/PS0`) featuring PG 19.0 dynamic AIO (`io_min_workers=2` / `io_max_workers=8`), `io_max_concurrency=256` (`18.02 s` `50M`-row Bitmap `-2.0%` & `-17.5%` L3 misses / `37.26 s` Seq `-4.9%` & `-99.0%` I/O wait vs. `Slonik18`; `eic=32` avoiding the `arm-smmu-v3` cliff), `autovacuum_max_parallel_workers=2` (`+22.6%` multi-index VACUUM) + `64MB` `vacuum_buffer_usage_limit`, `enable_eager_aggregate=on` (`1.81×` warm 10M HTAP join), `8GB` `shared_buffers` (`17,781` S1000 RO TPS `+4.3%`), `wal_compression=lz4` (`5.62×` WAL cut), `gather=2` HTAP isolation (`1,316` TPS 3-stream soak `+27.1%` vs. `Slonik18`), remote `3,140` RW / `23,956` RO `S100 c=16` & `250,760 rows/s` 4-stream `LOGGED COPY` (`+15.7%`), and an `815 MiB` clean rootfs (`-65.8%`, `321` packages, `25.11 s` cold boot, `11/11 [PASS]` Day-1 ORT, `202 MiB` Golden Image) ([Tuning Engineering Log](brakerbox/p550/slonik19/tuning-process.md)).

- **[BrakerBox-P550:Slonik18](brakerbox/p550/slonik18/build.md):** Pure PostgreSQL 18.7 `io_uring` Race-Car edge database edition on unlocked `1.80 GHz` RockOS (`Linux 6.6.88-win2030`, `Debian trixie/sid`) SiFive HiFive Premier P550 (`ESWIN EIC7700X`, 4× 3-Wide OoO P550, `32 GiB` LPDDR5, soldered `128 GB` HS400 eMMC) + native `4Kn` Single-LV `85%VG` XFS `1TB WD_BLACK SN850X` (`791.78 GiB` `vg_braker/lv_pgdata`, `APST=0/PS0`) stripping NFS-Ganesha, Mosquitto, PigeonCoop, `rpcbind`, and `btrfs` (`install btrfs /bin/false`, `10` loaded kernel modules) to unlock `8GB` `shared_buffers` (`+6.7%` vs `6GB` / `+22.4%` vs `14GB` on `S1000` `~15 GB`, `17,056` RO / `2,653` RW TPS), `effective_io_concurrency=32` (`18.39 s` `50M`-row Bitmap = `3.03×` vs `sync(0)`, eliminating the `+19.1%` `eic=64` / `+25.1%` `eic=200` `arm-smmu-v3` cliff), asymmetric `st_gmac` pure-SQL `bond0` (`rx=25µs/tx=1000µs/32f`, `RPS=0`, `RFS=0`, `0.093 ms` RTT, `3,703` `c=1` RO TPS, `216,655 rows/s` 4-stream `LOGGED COPY`), `128M/512M` pure-XFS writeback + `64MB` `vacuum_buffer_usage_limit` (`2.18×` VACUUM speed), `gather=2` HTAP isolation (`+17.6%` OLTP, `-14.6%` jitter, `+8.6%` ETL), and an `804 MiB` clean rootfs (`-66.3%`, `317` packages, `24.87 s` cold boot, `11/11 [PASS]` Day-1 ORT, `194 MiB` Golden Image) ([Tuning Engineering Log](brakerbox/p550/slonik18/tuning-process.md)).

- **[BrakerBox-P550:Ganesha](brakerbox/p550/ganesha/build.md):** Pure userspace NFS-Ganesha 5.9 (`TCP :2049`, `NFSv4.1`) Race-Car edge file server edition on unlocked `1.80 GHz` RockOS (`Linux 6.6.88-win2030`, `Debian trixie/sid`) SiFive HiFive Premier P550 (`ESWIN EIC7700X`, 4× 3-Wide OoO P550, `32 GiB` LPDDR5, soldered `128 GB` HS400 eMMC) + native `4Kn` Single-LV `85%VG` `Btrfs compress=lzo,noatime` `1TB WD_BLACK SN850X` (`791.78 GiB` `vg_braker/lv_nfsvault`, `APST=0/PS0`) stripping PostgreSQL 18, Mosquitto, PigeonCoop, `rpcbind`/`rpc-statd`, and `xfs` (`13` loaded kmods, `589 MiB` idle RAM / `24.80 GiB` free VFS page cache) with warning-free VIP Ganesha 5.9 (`Minor_Versions=0,1` `READ_PLUS` `EIO` fix, `Enable_UDP=false`, `Enable_NFS_Stats=false`, `Only_Numeric_Owners=true`, `RPC_Ioq_ThrdMax=64` `+13.3%` 8K mixed, `MDCACHE NParts=31 / 524,288` entries, `MemoryHigh=18G`), SMMU-matched `read_ahead_kb=128 KiB` (`+20.8%` wire cold 4K RR `18,343 IOPS` `-21.6%` p99), `Btrfs compress=lzo` (`+75.9%` local / `+8.4%` wire CSV W @ `3.56×`, `+32.3%` local cold R, `-11.0%` soak L1d misses) + `512M/2048M` VM writeback (`-7.7%` 4-lane soak SeqW p99, lowest `12.83 W`), L3-matched `4 MiB` `BBR` TCP + `1 MiB` TSQ + asymmetric `st_gmac` `bond0` (`rx=25µs/tx=1000µs/32f`, `RPS=0`, `RFS=0`, `0.103 ms` RTT, `1,853.4 Mbps` 4-stream bidir `0/0` retrs, `22,089` 4K RR @ `nconnect=4`), and a `775 MiB` clean rootfs (`-67.5%`, `317` packages, `26.16 s` cold boot, `9/9 [PASS]` Day-1 ORT, `182 MiB` Golden Image) ([Tuning Engineering Log](brakerbox/p550/ganesha/tuning-process.md)).

---

- **[BrakerBox-Titan:BiDrive](brakerbox/titan/bidrive/build.md):** High-velocity dual-NVMe Milk-V Titan (UltraRISC UR-DP1000, 8× 4-Wide OoO UR-CP100 @ 2.0 GHz, 32GB RAM) edge data broker pairing an onboard M.2 PCIe Gen4 ×4 OS SSD with a dedicated PCIe-adapted 4Kn Dual-LVM payload SSD (XFS + Btrfs zstd:1).

---

- **[BrakerBox-RV2:BlackDrive](brakerbox/rv2/blackdrive/build.md):** Compact single-NVMe Orange Pi RV2 (SpacemiT K1 / Ky X1, 8× 2-Wide In-Order X60 @ 1.6 GHz, 8GB LPDDR4X) edge data broker pairing microSD root OS with a native 4Kn Dual-LVM 1TB WD_BLACK SN7100 payload NVMe, `x1_emac` `GRO=off` + Cluster-1 IRQ/RPS isolation (`84×` fewer retransmits), PostgreSQL 18.7 `io_uring` + `wal_compression=lz4`, warning-free NFS-Ganesha 6.5 over `Btrfs zstd:1`, and strict Hailo-8L inactivity ([Tuning Engineering Log](brakerbox/rv2/blackdrive/tuning-process.md)).

- **[BrakerBox-RV2:Slonik19](brakerbox/rv2/slonik19/build.md):** Pure PostgreSQL 19.0 `io_uring` Race-Car edge database edition (`--tune slonik` / `slonik19`) on Orange Pi RV2 (SpacemiT K1 / Ky X1, 8× 2-Wide In-Order X60 @ 1.6 GHz, 8GB LPDDR4X, microSD) + native `4Kn` Single-LV `85%VG` XFS `1TB WD_BLACK SN7100` (`APST=0/PS0`, Hailo-8/8L strictly unbound) upgrading to `io_combine_limit=1MB` (`18.45 s` `548.6–556.1 MiB/s` `O_DIRECT` `-5.6%` / `20.57 s` buffered Seq / `29.01 s` Bitmap `-6.2%` vs. `Slonik18`), PG 19.0 dynamic `io_min_workers=2` / `io_max_workers=4`, `autovacuum_max_parallel_workers=2` (`-15.8%` autovacuum storm), balanced `bgwriter` (`-55.7%` bg writes, `+25.6%` soak `COPY` / `+18.5%` soak OLTP vs. `Slonik18`), `3GB` `Sv39` HugePages (`1,696 × 2 MB`, `+10.6%` S250 RO), `work_mem=32MB` (zero HTAP spill), `wal_compression=lz4` + `64MB wal_buffers`, remote `1,265` RW (`+5.0%`) / `9,819` RO (`+5.8%`) `S100 c=16`, `108 s` 50M B-Tree (`-16.9%`), 3-way Dual-Cluster IRQ + `GRO=off` + pure `fq_codel` (`0.128 ms` RTT, `1,537 Mbps` bidir), and an `812 MiB` clean rootfs (`-63.3%`, `342` packages, `18.33 s` cold boot, `11/11 [PASS]` Day-1 ORT, `217 MiB` Golden Image) ([Tuning Engineering Log](brakerbox/rv2/slonik19/tuning-process.md)).

- **[BrakerBox-RV2:Slonik18](brakerbox/rv2/slonik18/build.md):** Pure PostgreSQL 18.7 `io_uring` Race-Car edge database edition on Orange Pi RV2 (SpacemiT K1 / Ky X1, 8× 2-Wide In-Order X60 @ 1.6 GHz, 8GB LPDDR4X, microSD) + native `4Kn` Single-LV `85%VG` XFS `1TB WD_BLACK SN7100` (`APST=0/PS0`, Hailo-8/8L strictly unbound) stripping NFS-Ganesha, MQTT, PigeonCoop, and Btrfs to unlock `3GB` `shared_buffers` (`1,695 × 2 MB` `Sv39` HugePages, `+31.0%` S250 RO), `io_combine_limit=512kB` (`MDTS=7`) + `gather=6` (`19.54 s` `O_DIRECT` / `21.75 s` buffered 50M-row Seq Scan, `-44.4%` B-Tree index), `wal_compression=lz4` + `64MB wal_buffers`, aggressive `bgwriter` (`-98.2%` worker & `-97.9%` client eviction writes, `+50.0%` mixed-pipeline OLAP), 3-way Dual-Cluster IRQ + `GRO=off` + pure `fq_codel` (`0.137 ms` LAN RTT, `1,269 Mbps` bidir), and an `822 MiB` clean rootfs (`-45.2%`, `347` packages, `216 MiB` Golden Image, `11/11 [PASS]` Day-1 ORT) ([Tuning Engineering Log](brakerbox/rv2/slonik18/tuning-process.md)).

- **[BrakerBox-RV2:Ganesha](brakerbox/rv2/ganesha/build.md):** Pure userspace NFS-Ganesha 6.5 (NFSv4.2, pure TCP `:2049`) Race-Car edge file server edition on Orange Pi RV2 (SpacemiT K1 / Ky X1, 8× 2-Wide In-Order X60 @ 1.6 GHz, 8GB LPDDR4X, microSD) + native `4Kn` Single-LV `85%VG` XFS `1TB WD_BLACK SN7100` (`agcount=32`, `APST=0/PS0`, Hailo-8/8L strictly unbound) stripping PostgreSQL 18, Mosquitto, PigeonCoop, `Btrfs` (`install btrfs /bin/false`, `7` idle kmods), and legacy `rpcbind`/`rpc-statd` to reclaim `7.23 GiB` LPDDR4X (`HugePages=0`) + `200k`-entry `MDCACHE M3`, empirically proving native `4Kn` XFS crushes `Btrfs zstd:1` (`3.83×` `4K FILE_SYNC4` `1,491 IOPS` `-80.3%` p99, `2.27×` `8K 70/30` `6,984 IOPS` `-71.1%` W p99, `+57.7%` durable `create+fsync`, `112.54 MiB/s` 60 s 4-lane mixed soak with `-28.0%` cycles, `-47.3%` insns & `-7.0 °C` cooler peak), native Debian `6.5-5` beating `9.14-bpo` (`+2.1–10.6%`), `Disable_ACL=true`, `RPC_Ioq_ThrdMax=64`, `64M/256M` VM writeback + `vfs_cache_pressure=25`, 3-way Dual-Cluster IRQ + `GRO=off` + `RPS=60` + pure `fq_codel` (`939.3 Mbps` RX, `1,230,270` post-reboot IRQs `0` leaks), `111.6 MiB/s` W / `110.3 MiB/s` R post-trim wire parity, and an `842 MiB` clean rootfs (`-45.2%`, `347` packages, `18.53 s` cold boot, `9/9 [PASS]` Day-1 ORT, `190 MiB` Golden Image) ([Tuning Engineering Log](brakerbox/rv2/ganesha/tuning-process.md)).

---

- **[BrakerBox-VF2:BlackDrive](brakerbox/vf2/blackdrive/build.md):** Canonical 4-hart 2-Wide In-Order StarFive VisionFive 2 v1.3B (JH7110, 4× SiFive U74 @ 1.5 GHz, 8GB LPDDR4, microSD) + native `4Kn` Dual-LVM `1TB WD_BLACK SN770` (`PCIe Gen2 ×1`) edge data broker featuring PostgreSQL 18.7 `io_uring` (`eic=16`, `io_combine_limit=256kB`, `Sv39` HugePages), SN770 `APST=0` / `io_timeout=3000ms` PLDA MSI-X hardening, 3-way PLIC IRQ isolation (`-48.2%` LAN RTT, `+80.4%` `c=1` SQL RO), warning-free NFS-Ganesha V15.13 (`MemoryHigh=2560M`, `+68.3%` `stat`), and `8,001 rows/s` zero-drop `PigeonCoop` ingestion ([Tuning Engineering Log](brakerbox/vf2/blackdrive/tuning-process.md)).

- **[BrakerBox-VF2:Slonik19](brakerbox/vf2/slonik19/build.md):** Pure PostgreSQL 19.0 `io_uring` Race-Car edge database edition (`--tune slonik` / `slonik19`) on StarFive VisionFive 2 v1.3B (JH7110, 4× 2-Wide In-Order SiFive U74 @ 1.5 GHz, 8GB LPDDR4, microSD) + native `4Kn` Single-LV `85%VG` `1TB WD_BLACK SN770` (`PCIe Gen2 ×1`) featuring `4GB` `shared_buffers` recalibrated to `2,192 × 2 MB` `Sv39` HugePages (`+3.4–7.2%` vs. `off`), PG 19.0 dynamic `io_min_workers=2` / `io_max_workers=4` + `io_uring (eic=16, 256kB)` (`44.63 s` buffered Bitmap `-4.8%` vs. `Slonik18` / `6.14×` vs. `worker`; `37.72 s` `O_DIRECT` Bitmap `-2.3%`; `44.74 s` `230.8 MiB/s` `O_DIRECT` Seq `-4.5%` VF2 Gen2 ×1 record), `enable_eager_aggregate=on` (`1.88×` 10M HTAP join), `autovacuum_max_parallel_workers=2` + `16MB` `vacuum_buffer_usage_limit` (`-5.6%` VACUUM), `work_mem=64MB` (`1.49×` zero-spill HashAgg), `wal_compression=lz4` (`+24.7%` S300 RW vs. `zstd`), `32M/128M` VM + 3-way PLIC IRQ + `32/128/8` (`0.160 ms` RTT, `16,911` RO / `1,855` RW `S100 c=8`, `78,354 rows/s` `COPY w=4`), and a `691 MiB` clean rootfs (`-75.0%`, `387` packages, `1` loaded kmod, `11/11 [PASS]` Day-1 ORT, `234 MiB` Golden Image) ([Tuning Engineering Log](brakerbox/vf2/slonik19/tuning-process.md)).

- **[BrakerBox-VF2:Slonik18](brakerbox/vf2/slonik18/build.md):** Pure PostgreSQL 18.7 `io_uring` Race-Car edge database edition on StarFive VisionFive 2 v1.3B (JH7110, 4× 2-Wide In-Order SiFive U74 @ 1.5 GHz, 8GB LPDDR4, microSD) + native `4Kn` Single-LV `85%VG` `1TB WD_BLACK SN770` (`PCIe Gen2 ×1`) stripping NFS-Ganesha, MQTT, PigeonCoop, and Btrfs to unlock `4GB` `shared_buffers` (`2,176 × 2 MB` `Sv39` HugePages, `+51.6%` RW / `+53.2%` RO on S300), `wal_compression=lz4` (`+29.7%` S300 RW vs. `zstd`), pure-SQL `starfive-dwmac` coalescing (`32/128/8`, `0.133 ms` LAN RTT `-64.8%`, `17,278` RO TPS), `32M/128M` HMB-matched writeback (`-56.7%` COPY p99), `3-lane` mixed-pipeline concurrency (`+35.8%` OLTP + `-12.4%` OLAP), and a `696 MiB` clean rootfs (`-75.3%`, `385` packages, `195 MiB` Golden Image) ([Tuning Engineering Log](brakerbox/vf2/slonik18/tuning-process.md)).

- **[BrakerBox-VF2:Ganesha](brakerbox/vf2/ganesha/build.md):** Pure userspace NFS-Ganesha 6.5 (NFSv4.2, pure TCP `:2049`) Race-Car edge file server edition on StarFive VisionFive 2 v1.3B (JH7110, 4× 2-Wide In-Order SiFive U74 @ 1.5 GHz, 8GB LPDDR4, microSD) + native `4Kn` Single-LV `85%VG` `Btrfs` `1TB WD_BLACK SN770` (`PCIe Gen2 ×1`) stripping PostgreSQL 18, Mosquitto, PigeonCoop, and legacy `rpcbind`/`rpc-statd` to reclaim `7.5 GiB` Linux VFS page cache + unlocked `MDCACHE` (`131,072` entries), replacing stock `zstd:3` with **`Btrfs compress=lzo`** (`+107.4%` compressible 1 MiB write `54.5 → 112.9 MiB/s` at `1.78×` on-disk ratio, `-72%` p99), warning-free `Enable_UDP=false` + `Enable_NFS_Stats=false` (`+16.3%` `stat` / `+15.3%` `unlink`) + `RPC_Ioq_ThrdMax=64` + `Delegations=None`, 3-way PLIC IRQ isolation + Pareto `starfive-dwmac` `50[49]/250/16` + `netdev_budget=1200` + `tcp_limit_output_bytes=256K` (`-93.2%` single-lane GMAC overflows, `0.148 ms` RTT `-55%`), `128M/384M` VM writeback, `165.81 MiB/s` 4-lane mixed-pipeline duplex soak (`+49.4%` vs. `zstd:3`, `+174.8%` concurrent write), `nconnect=4` (`+41.0%` 4K randread), and a `666 MiB` clean rootfs (`-76.3%`, `387` packages, `9/9 [PASS]` Day-1 ORT, `196 MiB` Golden Image) ([Tuning Engineering Log](brakerbox/vf2/ganesha/tuning-process.md)).

### BabbageBox:

- **[BabbageBox-Titan:Blackhole](babbagebox/titan/blackhole/build.md):** Flagship RISC-V ML engineering workstation built on Milk-V Titan V1.2 (UltraRISC UR-DP1000, 8× 4-Wide OoO UR-CP100 @ 2.0 GHz, 64GB DDR4 ECC, 1TB WD_BLACK SN850X) + Tenstorrent Blackhole `p150a` (`1e52:b140`, PCIe Gen4 ×16, `120` Tensix, `32 GB` GDDR6) with `4 × 1 GiB` coherent DMA HugePages, native `riscv64` `tt-smi` / PyTorch 2.15 / ONNX Runtime 1.31 (`GOMP_SPINCOUNT=0`, opt-in `jemalloc`), `4 GiB` `/dev/shm` QEMU `x86_64` `.hef` Docker compilation, and 4-Zone Zero-Convoy contention isolation ([Tuning Engineering Log](babbagebox/titan/blackhole/tuning-process.md)).

### BlaiseBox:

- **[BlaiseBox-P550:Eswin20T](blaisebox/p550/eswin20t/build.md):** Hyper-tuned SiFive HiFive Premier P550 (`ESWIN EIC7700X`, 4× 3-Wide OoO P550 @ `1.80 GHz`, `32 GiB` LPDDR5, `128 GB` HS400 eMMC, RockOS `6.6.88-win2030`) integrated `20 TOPS` NPU (`1.50 GHz`) + 4× AI DSP (`1.04 GHz`) edge AI inference appliance featuring active `pwm1=80%` cooling (`0` thermal throttling across 60 s `31.4 W` soaks), 4-hart PLIC IRQ isolation, `st_gmac` `BBR + pfifo_fast` 1GbE (`+144 Mbps` bidir over `cubic`), HS400 eMMC `none/rqa=1` (`-70.8%` mixed write p99), non-OS PCIe NVMe masking, `972 MiB` Race-Car rootfs, and a pure-RISC-V `BabbageBox-Titan` training/quantization/compilation toolchain ([Tuning Engineering Log](blaisebox/p550/eswin20t/tuning-process.md)).

- **[BlaiseBox-VF2:Hailo8](blaisebox/vf2/hailo8/build.md):** Hyper-tuned StarFive VisionFive 2 v1.3B (JH7110, 4× 2-Wide In-Order SiFive U74 @ 1.5 GHz, 8GB LPDDR4, microSD) + Hailo-8 M.2 NPU (26 TOPS INT8, PCIe Gen2 ×1) edge AI inference node with 3-way PLIC IRQ isolation, `MRRS=4096 B` / `D0` persistence, and `2.18×–5.39×` mixed-pipeline throughput scaling ([Tuning Engineering Log](blaisebox/vf2/hailo8/tuning-process.md)).


---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
