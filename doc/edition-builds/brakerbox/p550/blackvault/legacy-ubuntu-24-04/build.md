> [!NOTE]
> **Archived Legacy Build (Ubuntu 24.04 LTS, `Linux 6.12.33`, `1.40 GHz`):** This document is preserved for historical benchmarking and data mining. SiFive HiFive Premier P550 Edition builds now default to **RockOS (`1.80 GHz`)** — see the active **[BrakerBox-P550:BlackVault](../../blackvault/build.md)** build guide.

<div align="center">

# BrakerBox-P550:BlackVault (Legacy Ubuntu 24.04)

*Hypertuned SiFive HiFive Premier P550 NVMe + Dual-JBOD 72TB RAID 10 Heavy Edge Data Broker + Storage Hub Build*

<img src="../../../../../assets/brakerbox-p550-ai-styled.jpg" alt="BrakerBox-P550" width="600"/>

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-P550:BlackVault`** as a 1U rackmount, high-capacity RISC-V edge data broker, Continuous Telemetric Documentation (CTD) hub, and multi-tier NFSv4/PostgreSQL vault built around the **[SiFive HiFive Premier P550](https://www.sifive.com/development-platforms/hifive-premier-p550)** (`ESWIN EIC7700X`, 4× 3-Wide Out-of-Order SiFive `P550` harts @ `1.4 GHz`, `32GB LPDDR5-6400`).

Within the `BrakerRak` build taxonomy, the **`BlackVault`** designation identifies a "heavy" single-NVMe + multi-bay external RAID payload `BrakerBox` architected for multi-terabyte tiered storage (contrast with **`BlackDrive`**, which is a streamlined 1–2 NVMe build without external HDD RAID enclosures). `BrakerBox-P550:BlackVault` pairs a PCIe Gen3 ×4 **`2TB WD_BLACK SN850X`** (`4Kn` Tier 0 transactional NVMe) with **`72 TB` raw / `33 TiB` usable** external USB 3.2 Gen 1 Btrfs RAID 10 storage across **two independent `5 Gbps` xHCI root controllers** (`WarmVault` `4×12TB` CMR Warm Vault + `ColdVault` `4×6TB` Cold Archive) inside a `~10–11 W` motherboard power envelope (`INA226` verified).

Every layer from LBA geometry to 4-hart PLIC interrupt routing is empirically tuned and verified across cold reboots:
* **3-Tier Storage & Dual-xHCI Bus Isolation:** Onboard `128GB` eMMC (`mmcblk0`) isolates Ubuntu `24.04.5 LTS` root OS from the PCIe Gen3 ×4 `4Kn` (`4096B` LBA) `2TB WD_BLACK SN850X` (`vg_braker/lv_pgdata`, `85%VG` XFS + `15%VG` CoW/growth reserve) dedicated to PostgreSQL 18.7 `PGDATA` and WAL. External `WarmVault` (`4×12TB` WD Red Plus CMR, `ts_warm_vault`) and `ColdVault` (`4×6TB` WD Blue, `ts_cold_vault`) Btrfs RAID 10 vaults reside on **separate** `dwc3` USB 3.0 controllers (`50490000.dwc3` and `50480000.dwc3`), scaling linearly to **`456 MB/s`** aggregate simultaneous read bandwidth (`98%` scaling) with `compress=zstd:1` cutting Btrfs write CPU by **`4.8×`** vs. `zstd:3`.
* **PostgreSQL 18.7 (`io_uring` + Strict `Sv48` 2MB HugePages):** Native `-O3 -march=rv64gc_zba_zbb` build compiled against `liburing.so.2`, tuned for 4-hart `EIC7700X` execution (`io_combine_limit = 256kB`, `io_max_concurrency = 128`, `max_worker_processes = 12`, `max_parallel_workers = 4`, `max_parallel_workers_per_gather = 3`, `max_connections = 250`, strict `huge_pages = on` backed by `4,283` exact `2MB` `Sv48` HugePages).
* **Userspace NFS-Ganesha 4.3 (`FSAL_VFS` Dual-Export):** Warning-free NFSv4.1/4.2 server exporting both `WarmVault` (`Export_Id = 10`) and `ColdVault` (`Export_Id = 20`) with `1 MiB` `MaxRead`/`MaxWrite`, `RPC_Ioq_ThrdMax = 256`, 17-partition `MDCACHE` (`100,000` entries), and cgroup v2 yield priority (`CPUWeight=30`, `IOWeight=25`), lifting remote `1M` sequential write throughput by **`+67–69%`** while cutting p99 tail latency by **`-24%` to `-34%`**.
* **`PigeonCoop` Unified CTD Hub:** Pure-Go (`CGO_ENABLED=0`, `GORISCV64=rva20u64`) embedded `mochi-mqtt` hub writing into `pigeons_ctd` via least-privilege `ctd_ingestor` RBAC (`pigeoncare_ro` read-only boundary preserved) with tuned `pgx.CopyFrom` batching (`batch_size = 2000`, `flush_interval = 50ms`, `queue_size = 65536`), boosting zero-drop CTD ingestion by **`+50%`** (`8,000` -> **`12,000` events/sec** at `100.00%` delivery under `32.0 MiB` RSS).
* **Dual-1GbE `bond0` (`balance-alb`), 4-Hart PLIC IRQ Isolation & Single-LLC Queue Discipline:** Bonds onboard `end0` + `end1` (`2000 Mb/s` multi-peer fabric), expands rings (`512` -> `1024`), slashes `st_gmac` interrupt coalescing (`rx-usecs 204 -> 32`, `tx-usecs 5000 -> 128`), isolates `end0` (`CPU 2`), `end1` (`CPU 3`), and dual xHCI USB 3.0 controllers (`CPU 1` / `CPU 3`) completely off `CPU 0` (reserved for NVMe PCI-MSI), and keeps **`rq_affinity = 1`** on `nvme0n1`—preventing single-LLC cross-hart SBI IPI storms (`+40.3%` 8K read IOPS and `-62.1%` p99 latency).

---

## 2. Hardware, PCIe / Dual-xHCI Topology & Out-of-Band BMC

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | SiFive HiFive Premier P550 (ESWIN EIC7700X) | Mini-DTX (203mm × 170mm), 1U SilverStone SST-RM100 chassis, dedicated STM32 BMC |
| **CPU Complex** | 4× SiFive Performance P550 Cores @ 1.4 GHz (locked) | 13-stage, 3-Wide Out-of-Order (OoO), single unified 4-hart cluster, Sv48 MMU (Linux 6.12) |
| **ISA Profile** | rv64imafdch_zicsr_zifencei_zca_zcd_zba_zbb_sscofpmf | RVA20+ scalar + bitmanip (Zba/Zbb) + Hypervisor (H) + full hardware PMU overflow (Sscofpmf) |
| **Cache Hierarchy** | 32KB L1I + 32KB L1D / 256KB Private L2 / 4MB Shared L3 (SECDED ECC) | Single unified 4MB L3 across harts 0–3; native L1d/LLC/dTLB perf PMU counters |
| **System Memory** | 32GB LPDDR5-6400 (31.4 GiB usable, soldered on SOM) | 8.63 GiB (4,420–4,427 × 2MB Sv48 HugePages) reserved for PostgreSQL 18.7 |
| **Boot / Root OS** | 128GB Soldered eMMC (mmcblk0, 116.5 GiB usable) | Ubuntu 24.04.5 LTS (Linux 6.12.33-1-premier, headless multi-user.target) |
| **Tier 0 (Hot NVMe)** | 2TB WD_BLACK SN850X (nvme0n1, FW 620381WD) + be quiet! MC1 Pro | PCIe Gen3 ×4 (01:00.0 via StarTech PEX4M2E1 + folded ribbon riser), native **4Kn (4096B LBA, lbaf=1)**, max_hw_sectors_kb=128 |
| **Tier 1 (Warm RAID)** | WarmVault — 4-Bay USB 3.2 Gen 1 JBOD (4× 12TB WD Red Plus CMR) | WDC WD120EFBX (7200 RPM), JMicron JMS567 on **Bus 004 (50490000.dwc3, xhci-hcd:usb3)**, 22 TiB usable Btrfs RAID 10 (zstd:1, /mnt/warm_vault, ts_warm_vault) |
| **Tier 2 (Cold RAID)** | ColdVault — 4-Bay USB 3.2 Gen 1 JBOD (4× 6TB WD Blue) | WDC WD60EZAZ (5400 RPM), JMicron JMS567 on **Bus 002 (50480000.dwc3, xhci-hcd:usb1)**, 11 TiB usable Btrfs RAID 10 (zstd:1, /mnt/cold_vault, ts_cold_vault) |
| **Primary Network** | Dual Onboard 1GbE st_gmac (end0 + end1 -> bond0 balance-alb) | 2000 Mb/s multi-peer adaptive load balancing, 1024/1024 rings, rx-usecs=32 / tx-usecs=128, PLIC IRQs on CPU 2 & CPU 3 |
| **Hardware Telemetry** | Dual pvt (hwmon1/2) + ina226 (hwmon4) + nvme (hwmon3) + eswin_fan_control (hwmon0) | Dual SoC die temps + Vcore mV rails, real-time 12V board power (W/A/V), NVMe temp, CPU PWM fan + rvdk-thermal-guard failsafe |
| **Out-of-Band BMC** | STM32 MCU BMC (BMC Version 2.7, dedicated OOB Ethernet) | HTTP JSON API (:80 power/restart/PVT/INA226), Telnet (:23), in-band es-bmcd over /dev/ttyS2 (PLIC IRQ 14 pinned to cpu1–3) |

### PCIe Gen3 ×4, Dual-xHCI USB 3.0 & 4-Hart Interrupt Topology Notes
* **PCIe Gen3 ×4 & `arm-smmu-v3` Strict Mode (`54000000.pcie` -> `01:00.0`):** The ESWIN PCIe root port (`1fe1:2030`) negotiates `8.0 GT/s ×4` (`MaxPayload 512B`, `MaxReadReq 512B`) and sits in `IOMMU Group 5` behind `arm-smmu-v3` (`42-bit IAS/OAS`, `Translated`, `strict` TLB invalidation) with a block-layer hardware ceiling of **`max_hw_sectors_kb = 128`** (even though the SN850X advertises `MDTS = 7` / `512 KiB`).
  * **Silicon Stability Note (`6.12.33-1-premier`):** While real PostgreSQL 18.7 `io_uring` workloads (including 72 consecutive cold-cache 50M-row passes and `QD=32×2` `fio` random I/O up to `102k IOPS`) are rock-solid, saturating all 4 harts simultaneously with synthetic `O_DIRECT` `4K` random reads (`numjobs=4`, both `libaio` and `io_uring`) or `128K` multi-job `O_DIRECT` reads (`QD=16×2`) can trigger an immediate kernel hard lockup (`SOM OS: Stopped (code=1)` via BMC; zero NVMe SMART/error-log faults) due to `arm-smmu-v3` `strict` TLB-sync contention combined with `CPU 0` NVMe MSI saturation. Keeping `fio` `O_DIRECT` benchmarks at `numjobs=2` (and `128K` at `QD=8×1`) and preserving `CPU 0` exclusively for NVMe MSI completions avoids this boundary completely.
* **Dual Independent USB 3.2 Gen 1 Controllers (`50480000.dwc3` & `50490000.dwc3`):** Live bus and interrupt inspection disproves the single-hub assumption: `ColdVault` (`sda–sdd`) attaches directly to **`xhci-hcd:usb1`** (`50480000.dwc3`, `PLIC IRQ 85`, `5000M`), while `WarmVault` (`sde–sdh`) attaches via the onboard `GL3523` hub to **`xhci-hcd:usb3`** (`50490000.dwc3`, `PLIC IRQ 86`, `5000M`). Simultaneous `1M` `O_DIRECT` reads scale linearly from `240` + `226 MB/s` individually to **`456 MB/s` aggregate (`98%` scaling)**.
* **4-Hart Silicon PLIC IRQ Isolation:** By default, all five NVMe MSI-X queues (`nvme0q0..q4`, IRQs `45–49`), `end1` (`PLIC 70`, IRQ `85`), and both USB controllers funnel onto **`CPU 0`**, causing heavy NIC/NVMe hardirq collisions. Pinning **`end0` -> `CPU 2`**, **`end1` -> `CPU 3`**, and **`xhci-hcd:usb3`/`usb1` -> `CPU 1` / `CPU 3`** (with RPS `0xe` across `CPUs 1–3`) achieves **100.0% isolation**—verified during Triple-Play saturation with `33,593` NVMe IRQs on `CPU 0` and **`0`** NIC/USB IRQs on `CPU 0`.

---

## 3. Storage, Kernel, Network & Service Tuning Stack

### A. 3-Tier Storage Alignment (`4Kn` NVMe + Dual Btrfs RAID 10 Vaults)
`nvme0n1` (`2TB WD_BLACK SN850X`) is formatted native **`4Kn` (`lbaf 1: ms:0 lbads:12 rp:0x1`)** with `4 MiB`-aligned LVM (`vg_braker`, `1.82 TiB`), allocating `85%VG` (`1.55 TiB`) to PostgreSQL XFS and reserving `15%VG` (`279.45 GiB`) for CoW snapshots and online growth. Both external USB3 JBOD enclosures run native kernel **Btrfs RAID 10** (`Data=RAID10`, `Metadata=RAID10`, `System=RAID10`) migrated from `compress=zstd:3` to **`compress=zstd:1`**:

| Tier & Volume | Usable Capacity | Filesystem & Verified Mount Options | Mountpoint & Role |
| :--- | :--- | :--- | :--- |
| **Tier 0: /dev/vg_braker/lv_pgdata** | 1.55 TiB (85%VG + 279 GiB reserve) | **XFS (4Kn)** rw,noatime,nodiratime,attr2,inode64,logbufs=8,logbsize=256k,noquota | /mnt/nvme_pgdata — PostgreSQL 18.7 PGDATA, WAL, pigeons_ctd ledger |
| **Tier 1: WarmVault (WARM_VAULT)** | 22 TiB (4× 12TB CMR RAID 10) | **Btrfs** rw,noatime,nodiratime,compress=zstd:1,space_cache=v2,nofail | /mnt/warm_vault — NFS-Ganesha Export 10 (models, datasets, artifacts, pg_backups, ctd-vault) + PG ts_warm_vault |
| **Tier 2: ColdVault (COLD_VAULT)** | 11 TiB (4× 6TB RAID 10) | **Btrfs** rw,noatime,nodiratime,compress=zstd:1,space_cache=v2,nofail | /mnt/cold_vault — NFS-Ganesha Export 20 (long-term cold archives) + PG ts_cold_vault |

**Single-LLC Block Queue Tuning (`/etc/udev/rules.d/60-brakerbox-p550-storage-tune.rules`):**
* **NVMe (`nvme0n1`):** `scheduler=none`, **`rq_affinity=1`**, `read_ahead_kb=256`, `add_random=0`. *Critical Silicon Finding:* Unlike dual-cluster Milk-V Titan (where `rq_affinity=2` gains `+7.3%`), P550's 4 harts share a **single unified 4MB L3**. Forcing `rq_affinity=2` fires cross-hart RISC-V SBI IPIs from `CPU 0` on every NVMe completion, **regressing throughput by `-21%` to `-53%`**! Keeping `rq_affinity=1` alongside `CPU 0` IRQ isolation instead boosts `8K` random read IOPS by **`+40.3%`** (`69.9k -> 98.1k IOPS`) and cuts p99 latency by **`-62.1%`**.
* **USB3 RAID HDDs (`sd[a-h]`):** `scheduler=mq-deadline`, `read_ahead_kb=1024` (`8×` stock `128k` for sequential RAID streaming), `add_random=0`.

### B. Kernel VM, Dual-NIC `bond0`, PLIC IRQ Isolation & Layer-4 `tc` QoS
* **Bounded Dirty Writeback (`/etc/sysctl.d/96-brakerbox-p550-blackvault.conf`):** Replaces Linux's `20%/10%` ratio defaults (`6.4 GB` dirty ceiling on 32GB RAM) with deterministic byte bounds (`vm.dirty_background_bytes = 67108864` [64 MB], `vm.dirty_bytes = 268435456` [256 MB], `vm.dirty_writeback_centisecs = 100`, `vm.dirty_expire_centisecs = 500`, `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 131072`).
* **Dual-NIC `bond0` (`end0` + `end1`, `balance-alb`) & `st_gmac` Tuning (`brakerbox-p550-net-tune.service`):**
  * Loads `tcp_bbr` + `fq`, expands socket buffers to `16 MB`, disables idle CWND collapse (`tcp_slow_start_after_idle = 0`), and widens `netdev_max_backlog = 16384`.
  * Expands hardware rings on **both** `end0` and `end1` to maximum (`rx=1024`, `tx=1024`), cuts coalescing from the stock **`rx-usecs=204 / tx-usecs=5000` (5 ms!)** down to hardware minimum **`rx-usecs=32 / tx-usecs=128`**, pins `end0` -> `CPU 2`, `end1` -> `CPU 3`, and xHCI controllers -> `CPU 1`/`CPU 3`, and sets `rps_cpus=e` (`CPUs 1–3`) + `32768` RFS flows.
* **Layer-4 Egress QoS (`tc htb + fq_codel + cls_flower` on both `end0` & `end1`):** Shapes each 1GbE slave at `985 Mbit` (preserving full `941 Mbps` TCP line rate with `0` retransmits) with strict priority VIP class `1:10` (`prio 0`, `fq_codel target 2ms`) for PostgreSQL (`:5432`), `PigeonCoop` (`:1884`), local MQTT (`:1883`), and SSH (`:22`), and bulk class `1:20` (`prio 2`, `fq_codel target 5ms`) for NFS-Ganesha (`:2049`).

### C. PostgreSQL 18.7 `io_uring` Drop-In (`99-z-brakerbox-p550-blackvault.conf`)
Layered cleanly after RVDK's `99-rvdk-sifive-p550.conf` (with cgroup v2 VIP QoS `CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`):
* **Async I/O Engine:** `io_method = io_uring`, `io_max_concurrency = 128`, `effective_io_concurrency = 200`, `maintenance_io_concurrency = 64`, **`io_combine_limit = 256kB`**, `io_max_combine_limit = 512kB`, `io_workers = 4` (for `worker`-mode ablations).
* **Memory & Strict `Sv48` 2MB HugePages (32GB LPDDR5):** `shared_buffers = 8GB`, `huge_pages = on`, `huge_page_size = 2MB`, backed by `vm.nr_hugepages = 4420–4427` (`4,283` exact pages via `postgres -C shared_memory_size_in_huge_pages` + 3% headroom = `8.63–8.65 GiB`), `effective_cache_size = 24GB`, `work_mem = 64MB`, `maintenance_work_mem = 2GB`.
* **4-Hart Concurrency:** `max_connections = 250`, **`max_worker_processes = 12`** (remediates the stock `4`-slot starvation when parallel workers, autovacuum, and background workers coexist), `max_parallel_workers = 4`, `max_parallel_workers_per_gather = 3` (1 leader + 3 workers = all 4 harts), `max_parallel_maintenance_workers = 2`, `jit = off`, `track_io_timing = on`.
* **WAL & Background Writer Smoothing:** `wal_compression = zstd`, `wal_buffers = 64MB`, `wal_writer_delay = 20ms`, `wal_writer_flush_after = 1MB`, `min_wal_size = 4GB`, `max_wal_size = 16GB`, `checkpoint_timeout = 15min`, `checkpoint_completion_target = 0.9`, `bgwriter_delay = 50ms`, `bgwriter_lru_maxpages = 400`, `bgwriter_lru_multiplier = 4.0`.

### D. Userspace NFS-Ganesha 4.3 Dual-Vault Tuning (`/etc/ganesha/ganesha.conf`)
* Eliminates all three Ganesha 4.3 startup warnings from RVDK defaults (`Nb_Worker`, `Chunks_LWMark`, missing `Protocols = 4` inside `CLIENT`).
* Sets `RPC_Ioq_ThrdMax = 256`, `RPC_Max_Connections = 256`, `NFSV4 { Graceless = true; Minor_Versions = 1, 2; }`, partitioned `MDCACHE` (`NParts = 17`, `Entries_HWMark = 100000`, `Chunks_HWMark = 1024`, `Dir_Chunk = 128`), and `1 MiB` `MaxRead`/`MaxWrite`/`PrefRead`/`PrefWrite` + `Attr_Expiration_Time = 60` on **both** `WarmVault` (`Export_Id = 10`) and `ColdVault` (`Export_Id = 20`).
* Runs under cgroup v2 yield QoS (`CPUWeight=30`, `IOWeight=25`, `Nice=5`, `IOSchedulingPriority=6`).

### E. `PigeonCoop` Unified CTD Hub (`/etc/pigeons/pigeoncoop.toml`)
* Pure-Go (`CGO_ENABLED=0`, `GORISCV64=rva20u64`) embedded `mochi-mqtt` hub listening on TCP `:1884` (leaving loopback Mosquitto `127.0.0.1:1883` available for `rvdk-thermal-guard` local thermal alerts).
* Enforces least-privilege PostgreSQL RBAC: runs steady-state ingestion strictly as **`ctd_ingestor`** (`COPY/INSERT` only), keeping `pigeoncoop_admin` out of runtime config and preserving `pigeoncare_ro` (`READ ONLY`) and `usr_pigeonmath`.
* Disables unused `gpu`/`npu` observers on headless P550, tunes ingestion batching (`max_conns = 24`, `min_conns = 6`, `queue_size = 65536`, `batch_size = 2000`, `flush_interval = "50ms"`), and bounds runtime memory via `GOMEMLIMIT=512MiB` + cgroup v2 balanced QoS (`CPUWeight=100`, `IOWeight=100`, `MemoryHigh=512M`).

---

## 4. Reference Telemetry & Benchmarks (`2026-12-17` Characterization Log)

> **Testbed & Methodology Note:** All local storage, compilation, and PostgreSQL 18.7 cold-cache ablations were executed directly on bare-metal `SiFive HiFive Premier P550` (`Linux 6.12.33-1-premier riscv64`, `32GB` LPDDR5, `2TB WD_BLACK SN850X` `4Kn` XFS, `WarmVault` `4×12TB` + `ColdVault` `4×6TB` Btrfs RAID 10, `1U SST-RM100` chassis). All remote network, OLTP (`pgbench`), NFSv4.2 (`fio` + metadata), `PigeonCoop` MQTT firehose, and Triple-Play contention tests were driven over a switched LAN from an x86_64 `MuleBox` load generator (`Intel Core i9-9900K` 8C/16T, `32GB` DDR4, `2.5GbE` NIC) into P550's `bond0` (`end0 + end1`).

### A. Zero-Cache PostgreSQL 18.7 Source Compilation (`perf stat` + `INA226` Power)
* **Compiler Flags:** `-O3 -pipe -march=rv64gc_zba_zbb -mabi=lp64d` (`gcc 13.3.0`, linked against `liburing.so.2`, producing `postgresql-18` `18.7-1.pgdg24.04+5`).
* **Hardware PMU (`Sscofpmf`, `3,012.16 s` / `50m 12.2s`):** Retired **`4.70 trillion` instructions** across **`4.48 trillion` cycles** (**`1.05` sustained IPC**), `677.62B` branches with **`95.78%` branch prediction accuracy** (`4.22%` miss rate), `134.67B` `L1-dcache` load misses, and `5.00B` `LLC` load misses.
* **1U Thermal & `INA226` Power Profile (`598` samples @ 0.2 Hz):** `PVT1` `39.62 °C` mean / **`41.53 °C` max** | `PVT2` `39.87 °C` mean / **`41.30 °C` max** | `NVMe` `27.78 °C` mean / **`27.85 °C` max** | Board Power **`9.87 W` mean / `10.75 W` peak** (`12V` min `12.090 V`).

---

### B. 3-Tier Storage Microbenchmarks: Tier 0 `4Kn` XFS NVMe + `rq_affinity` Ablation + Dual-xHCI RAID 10

#### 1. Tier 0 Mounted `4Kn` XFS NVMe (`/mnt/nvme_pgdata`, Pre-Written Extents, `fio` `O_DIRECT`)
| Workload (bs, engine, QD×jobs) | Pre-Tune (rq_affinity=1, un-isolated CPU 0) | Ablation: rq_affinity=2 (Single-LLC IPI Trap) | Final Tuned (rq_affinity=1 + CPU 0 IRQ Isolation) | Key Finding |
| :--- | :--- | :--- | :--- | :--- |
| **1M Seq Pre-Write (io_uring, 16×2)** | 2,829 MB/s (2,698 MiB/s) | 2,457 MB/s (-13.1%) | **3,072 MB/s (2,930 MiB/s)** | Full PCIe Gen3 ×4 wire saturation |
| **4K Rand Read (io_uring, 32×2)** | **303 MB/s (73.9k IOPS, p99 2,409 µs)** | 265 MB/s (64.6k IOPS, p99 1,156 µs) | — | **3.09×** higher IOPS than psync |
| **4K Rand Read (psync, 1×2)** | 97.8 MB/s (23.9k IOPS, p99 108 µs) | — | — | Synchronous blocking ceiling |
| **4K Rand Write (io_uring, 32×2)** | **418 MB/s (102k IOPS, p99 1,450 µs)** | — | — | >100k 4K write IOPS on 4Kn XFS |
| **8K Rand Read (io_uring, 32×2)** | 572 MB/s (69.9k IOPS, p99 2,737 µs) | 455 MB/s (55.5k IOPS, -20.6%) | **804 MB/s (98.1k IOPS, p99 1,037 µs)** | **+40.3% IOPS & -62.1% p99** vs. pre-tune |
| **8K Rand Write (io_uring, 32×2)** | 697 MB/s (85.1k IOPS, p99 2,114 µs) | 330 MB/s (40.3k IOPS, -52.6%) | **714 MB/s (87.2k IOPS, p99 1,172 µs)** | **-44.6% p99 tail** vs. pre-tune; rq_affinity=2 halved write IOPS |
| **8K 70/30 RandRW (io_uring, 32×2)** | **524 / 226 MB/s (91.6k IOPS)** | 283 / 121 MB/s (49.3k IOPS, -46.2%) | — | Proves single-L3 P550 must retain rq_affinity=1 |
| **128K Seq Read (io_uring, 8×1)** | **1,772 MB/s (13.5k IOPS, p99 594 µs)** | 1,028 MB/s (7.8k IOPS, -42.0%) | 1,541 MB/s (11.8k IOPS, p99 635 µs) | Safe single-job Gen3 ×4 read ceiling |
| **128K Seq Write (io_uring, 8×1)** | **1,208 MB/s (9,217 IOPS, p99 1,172 µs)** | 808 MB/s (6,161 IOPS, -33.1%) | — | Safe single-job Gen3 ×4 write ceiling |

#### 2. Tier 1 (`WarmVault`) & Tier 2 (`ColdVault`) Btrfs RAID 10 + Dual-xHCI Scaling + `zstd:3` vs. `zstd:1` CPU Ablation
| Workload & Array (USB 3.2 Gen 1, 5000M) | WarmVault (4×12TB CMR, xhci-hcd:usb3) | ColdVault (4×6TB, xhci-hcd:usb1) | Combined / Finding |
| :--- | :--- | :--- | :--- |
| **1M Seq Read (O_DIRECT QD=16×1)** | **240 MB/s (229 MiB/s)** | **226 MB/s (215 MiB/s)** | **Simultaneous Dual-xHCI Read: 456 MB/s (435 MiB/s — 98% linear scaling!)** |
| **1M Seq Write (O_DIRECT QD=16×1)** | **114 MB/s (109 MiB/s)** | 62.1 MB/s (59.2 MiB/s) | 7200 RPM CMR vs. 5400 RPM archive drives |
| **4K Rand Read (O_DIRECT QD=16×2)** | 248 IOPS (1.03 MB/s) | 452 IOPS (1.87 MB/s) | Spinning-disk seek ceiling (OLTP stays on Tier 0 NVMe at 98.1k IOPS) |
| **1M Buffered Write (50% comp., zstd:3 stock)** | 92.2 MB/s — **54.55% sys CPU** | 55.2 MB/s — **33.06% sys CPU** | Heavy zstd:3 compression tax on 4× 1.4 GHz harts |
| **1M Buffered Write (50% comp., zstd:1 + 256MB dirty cap)** | 73.4 MB/s — **11.28% sys CPU** | 49.8 MB/s — **8.06% sys CPU** | **4.8× (WarmVault) & 4.1× (ColdVault) lower write CPU**; frees ~0.43 cores for PG + NFS |
| **1M Buffered Cold Read (zstd:1, ra=1024k)** | **190 MB/s** (39.5% sys CPU) | **116 MB/s** (24.1% sys CPU) | Easily saturates 1GbE NFS read path |

---

### C. Network, Dual-NIC `bond0` (`end0 + end1`), Coalescing & 4-Hart IRQ Isolation

Measured from the x86_64 `MuleBox` (`2.5GbE`) into `BrakerBox-P550` (`bond0` `balance-alb`, `end0 + end1`):

| Metric | Pre-Tune Stock (rx/tx=512, rx=204µs / tx=5000µs, end1 on CPU 0, cubic) | Post-Tune (rx/tx=1024, rx=32µs / tx=128µs, 4-hart IRQ map, RPS e, bbr+htb 985mbit) | Delta / Finding |
| :--- | :--- | :--- | :--- |
| **1-Stream TCP TX / RX (iperf3)** | 941 Mbps TX / 941 Mbps RX (0 out retrans) | **943 Mbps TX / 941 Mbps RX (0 out retrans)** | Full 1GbE line-rate saturation with tc htb 985mbit active |
| **4-Stream Bidir (iperf3 -P 4 --bidir)** | 935 Mbps RX-C (0 out retrans) | 905–917 Mbps RX-C (4 out retrans at 960mbit; 0 at 985mbit) | Zero host NIC RX drops/FIFO overflows across 12.4M+ pkts (inbound retrs are 2.5G->1G switch tail-drop) |
| **LAN ICMP Ping RTT (30 pkts)** | 0.171 / 0.250 / 0.321 ms (min/avg/max) | **0.133 / 0.227 / 0.309 ms** (0.142/0.232 ms w/ RPS e) | **-22.2% min RTT / -9.2% avg RTT** (tx-usecs cut 39× from 5000µs -> 128µs) |
| **4-Hart IRQ Placement (45s Triple-Play)** | NVMe + end1 (8.31M) + USB1/3 all collide on CPU 0 | **CPU 0: 33.6k NVMe (0 NIC/USB) · CPU 1: 47.3k WarmVault USB3 · CPU 2: 305.2k end0 · CPU 3: 15.1k end1** | **100.0% surgical 4-hart hardirq isolation** verified |

---

### D. PostgreSQL 18.7 50M-Row Seed, `io_combine_limit` Ablation & 3-Way `io_method` Cold-Cache Showdown

#### 1. Canonical 50,000,000-Row Deterministic Seed (`brakerrak bench seed --rows 50000000 --workers 4`)
* **Table Footprint:** `50,000,000` LOGGED rows (`10 GB` heap, `339 MB` B-Tree scatter index, `11 GB` total = `1,351,354` 8KB pages, exceeding `8GB` `shared_buffers`).
* **Parallel Insert (4 workers):** **`403 s`** (**`124,069 rows/sec`** sustained LOGGED write + `md5()` generation).
* **Parallel B-Tree Index Build (3 maintenance workers):** **`149 s`** (**`335,570 keys/sec`**).
* **`VACUUM (FREEZE, ANALYZE)` + `CHECKPOINT`:** **`66 s`** (total end-to-end build: **`10m 34s`** / `634 s`).

#### 2. `io_combine_limit` Cold-Cache Ablation (`io_method = io_uring`, `eic = 64`)
| io_combine_limit | Parallel Seq Scan (50M rows) | Parallel Bitmap Heap Scan | Delta vs. PG 18 Default (128kB) |
| :--- | ---: | ---: | :--- |
| 64kB | 38,478.3 ms | 21,174.4 ms | +1.99% Seq / -0.35% Bitmap |
| 128kB *(PG 18 default & ESWIN max_hw_sectors_kb)* | 37,728.5 ms | 21,249.5 ms | Baseline |
| **256kB *(Selected BlackVault Default)*** | **37,384.8 ms** | **21,180.2 ms** | **-0.91% Seq Scan / -0.33% Bitmap Scan** (fewer SQEs) |
| 512kB *(SN850X MDTS=7 ceiling)* | 37,440.1 ms | 21,093.4 ms | -0.76% Seq Scan / -0.73% Bitmap Scan (plateaus above 256kB) |

#### 3. 3-Way `io_method` + `O_DIRECT` Cold-Cache Showdown (`N = 3` Randomized Iterations, PyArrow CTD + Full Hardware PMU)
Captured via `brakerrak bench showdown --methods sync,worker,io_uring --concurrencies 16,32,64 --sync-zero-baseline --io-workers 4 --gather-workers 3 --work-mem 64MB --iterations 3 --randomize-order --seed 20261217 --require-governor performance` (60 cold passes) plus matching `--with-direct-io` (`eic=32,64`, 12 cold passes) and aggregated with `src/benchmarks/analyze_showdown.py` (`pyarrow`):

| Workload & Metric (P50 across N=3 cold passes) | sync (eic=0) | sync (eic=32) | worker (io_workers=4, eic=32) | io_uring (eic=16) | io_uring + O_DIRECT (eic=32) |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Seq Scan Exec Time (P50, ms)** | 36,080.80 | 37,707.81 | 40,339.30 | 42,697.96 *(eic=32: 42,526)* | **35,828.72** *(σ 56.9 ms)* |
| **Seq Scan NVMe Read (MiB/s)** | 290.7 | 278.2 | 260.2 | 245.9 | **292.7** |
| **Seq Scan IPC / Context Switches** | 0.86 / 33,170 | 0.83 / 34,519 | 0.80 / 190,055 | 0.74 / 97,870 | **0.85 / 29,610** |
| **Seq Scan L1d / LLC / dTLB Misses** | 5.07B / 38.8M / 426.5M | 5.14B / 38.9M / 460.4M | 5.31B / 60.4M / 486.2M | 5.35B / 63.3M / 513.7M | **2.81B / 34.1M / 517.4M** |
| **Bitmap Scan Exec Time (P50, ms)** | 34,577.44 | 41,479.36 | **18,908.63** *(σ 72.9 ms)* | **26,472.30** *(σ 138.3 ms)* | 39,335.10 *(σ 25.6 ms)* |
| **Bitmap Scan Speedup (vs. sync eic=32 / eic=0)** | 1.20× / 1.00× | 1.00× / 0.83× | **2.19× / 1.83×** | **1.57× / 1.31×** | 1.05× / 0.88× |
| **Bitmap Scan NVMe Read (MiB/s)** | 300.1 | 187.4 | **415.1** *(PG I/O 1,425 MiB/s)* | 363.5 *(PG I/O 815 MiB/s)* | 195.6 *(PG I/O 521 MiB/s)* |
| **Bitmap Scan IPC / Context Switches** | 0.68 / 50,787 | 0.72 / 36,384 | 0.69 / 537,894 | 0.64 / 496,602 | 0.58 / **34,259** |
| **Bitmap Scan L1d / LLC / dTLB Misses** | 4.07B / 36.8M / 94.8M | 4.47B / 53.1M / 144.2M | 4.59B / 65.1M / 158.4M | 4.67B / 53.1M / 133.0M | **2.72B** / 52.7M / 137.8M |

* **Key Microarchitectural Findings (`Sscofpmf` Hardware PMU Proof):**
  1. **Massive Leap Over Prior PG 18.6 Baseline:** Fixing `max_worker_processes` (`4 -> 12`), upgrading to PG 18.7, and isolating `CPU 0` NVMe MSI IRQs accelerated `worker` Bitmap Scan by **`1.51×`** (`28.53 s -> 18.91 s`), buffered `io_uring` Bitmap Scan by **`1.32×`** (`35.01 s -> 26.47 s`), and `io_uring + O_DIRECT` Bitmap Scan by **`1.59×`** (`62.48 s -> 39.34 s`).
  2. **Why `worker` Edges Buffered `io_uring` on 4-Hart Cold Bitmap Scans:** On Linux `6.12`, buffered `io_uring` cold misses dispatch through kernel `io-wq` threads (`496k–555k` ctx sw), and raising `eic` from `16` -> `64` oversubscribes 4 harts (`26.47 s -> 29.39 s`). PostgreSQL's `4` persistent `worker` processes achieve **`18.91 s`** (`415.1 MiB/s`, `2.19×` faster than `sync eic=32`) with tight repeatability (`σ = 72.9 ms`).
  3. **Hardware Cache-Miss Proof for `O_DIRECT` (`debug_io_direct = 'data'`):** Eliminating Linux page-cache double-buffering slashes **`L1-dcache` misses by `-47.4%` on Seq Scan (`5.34B -> 2.81B`, eliminating 2.53 billion cache misses!)** and **`-43.1%` on Bitmap Scan (`4.78B -> 2.72B`)**, cuts context switches by **`-93.8%`** (`555k -> 34.3k`), and makes `io_uring + O_DIRECT` the **fastest Seq Scan mode overall (`35.83 s`, `0.85` IPC)**. Buffered `io_uring` remains the production default so the remaining ~22 GiB of LPDDR5 serves warm page-cache hits transparently.

---

### E. Remote PostgreSQL 18.7 OLTP Sweeps (`pgbench`) & Tier 0 NVMe vs. Tier 1 RAID Tablespace

Executed remotely from the x86_64 `MuleBox` load generator (`pgbench -M prepared`, `TCP :5432`, `scram-sha-256`):

#### 1. Scale 100 (`10M` rows, `~1.5 GB` — fits inside `8GB` `shared_buffers`; initialized in `58.19 s`)
| Clients (-c) | Threads (-j) | TPC-B Read-Write TPS (25s) | RW Avg Latency | Select-Only (-S) TPS (20s) | RO Avg Latency |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1 | 423.9 TPS | 2.359 ms | 3,437.5 TPS | **0.291 ms** |
| 4 | 4 | 1,559.3 TPS | 2.565 ms | 12,869.5 TPS | 0.311 ms |
| 8 | 8 | 2,054.8 TPS | 3.893 ms | **16,777.8 TPS *(Peak RO)*** | **0.477 ms** |
| **16 *(Peak RW)*** | 16 | **2,133.6 TPS** | **7.499 ms** | 16,648.9 TPS | 0.961 ms |
| 32 | 16 | 1,971.9 TPS | 16.228 ms | 15,024.6 TPS | 2.130 ms |
| 64 | 16 | 1,796.8 TPS | 35.618 ms | 13,382.0 TPS | 4.783 ms |

#### 2. Scale 1000 (`100M` rows, `15 GB` — ~2× `shared_buffers`, NVMe `io_uring`-bound)
| Clients (-c) | Threads (-j) | TPC-B Read-Write TPS (35s) | RW Avg Latency | Select-Only (-S) TPS (25s) | RO Avg Latency |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 8 | 8 | 1,451.7 TPS | 5.511 ms | 8,702.6 TPS | 0.919 ms |
| **16 *(Peak RW & RO)*** | 16 | **1,550.6 TPS** | **10.319 ms** | **10,067.2 TPS** | **1.589 ms** |
| 32 | 16 | 1,529.1 TPS | 20.928 ms | 9,816.4 TPS | 3.260 ms |
| 64 | 16 | 1,488.8 TPS | 42.987 ms | 9,330.6 TPS | 6.859 ms |

* At `Scale 1000` (`15 GB`), `BrakerBox-P550:BlackVault` retains **`72.7%`** of its in-memory `Scale 100` write peak (`1,551` vs. `2,134 TPS`) and exceeds **`10,067 TPS`** remote point-selects at `1.59 ms` average latency. Single-client remote `SELECT` latency is **`0.291 ms`** (`64 µs` above tuned wire RTT).

#### 3. `BlackVault` PostgreSQL Tablespace Tiering Proof (`5,000,000` Rows, `1,056 MB` / `135,136` Pages)
| PostgreSQL Tablespace | Storage Backing | LOGGED Insert + CHECKPOINT | Cold-Cache Parallel Seq Scan | Tiering Role |
| :--- | :--- | ---: | ---: | :--- |
| **pg_default (Tier 0)** | 4Kn XFS 2TB WD_BLACK SN850X (PCIe Gen3 ×4) | **86.38 s** (57,885 rows/s) | **3,424.4 ms** (308.4 MB/s) | Active OLTP, CTD ledger, hot indexes |
| **ts_warm_vault (Tier 1)** | WarmVault 4×12TB CMR Btrfs RAID 10 (zstd:1, USB3) | **98.14 s** (50,948 rows/s, -13.6%) | **13,123.6 ms** (80.5 MB/s, 3.83× slower) | Warm historical partitions & inventory schemas (lab) |

---

### F. Remote NFS-Ganesha 4.3 Dual-Vault Performance (`WarmVault` + `ColdVault`)

Driven from the x86_64 `MuleBox` (`15s` steady-state + `3s` ramp; tuned mounts use `vers=4.2,proto=tcp,rsize=1048576,wsize=1048576,nconnect=4,noatime,hard`):

| Export & Workload (fio libaio / Python metadata) | Pre-Tune Stock (zstd:3, Nb_Worker=16, vers=4.1, nconnect=1) | Tuned BlackVault Ganesha 4.3 (zstd:1, RPC_Ioq_ThrdMax=256, NParts=17, vers=4.2, nconnect=4) | Improvement |
| :--- | :--- | :--- | :--- |
| **WarmVault — 1M Seq Write (QD=16×1)** | 30.2 MB/s (p99 = 684 ms) | **51.1 MB/s (p99 = 518 ms)** | **+69.2% throughput / -24.3% p99 latency** |
| **WarmVault — 1M Seq Read (QD=16×1)** | 118 MB/s (p99 = 146 ms) | **118 MB/s (112 MiB/s, p99 = 255 ms)** | Full 1GbE line-rate saturation (0 tc drops) |
| **WarmVault — 4K Rand Read (QD=32×4, warm cache)** | 45.6 MB/s (11.1k IOPS) | **54.8 MB/s (13.4k IOPS)** | **+20.7% random read IOPS** |
| **WarmVault — 4K Rand Write (QD=32×4)**\* | — | 3.35 MB/s (807 IOPS, p99 = 222 ms) | \*Synchronous FILE_SYNC4 HDD RAID + Btrfs CoW ceiling |
| **WarmVault — 8K 70/30 RandRW (QD=16×4)** | 13.6 R / 5.97 W MB/s (2,385 IOPS) | 12.2 R / 5.36 W MB/s (2,133 IOPS) | Sync HDD write-bound (use Tier 0 NVMe for mixed RW) |
| **WarmVault — Metadata (1,000 × 4KB files)** | 189.8 create/s · 2,815.1 stat/s · 1,070.5 unlink/s | **182.8 create/s · 3,059.1 stat/s · 1,199.9 unlink/s** | **+8.7% stat / +12.1% unlink**; zero config warnings |
| **ColdVault — 1M Seq Write (QD=16×1)** | 24.8 MB/s (p99 = 844 ms) | **41.4 MB/s (p99 = 558 ms)** | **+66.9% throughput / -33.9% p99 latency** |
| **ColdVault — 1M Seq Read (QD=16×1)** | **118 MB/s (112 MiB/s)** | 93.4 MB/s (post-write background flush) | Full 1GbE read line rate when quiescent |
| **ColdVault — Metadata (500 × 4KB files)** | 162.8 create/s · 2,906.7 stat/s · 1,148.2 unlink/s | **151.9 create/s · 3,048.7 stat/s · 1,202.3 unlink/s** | **+4.9% stat / +4.7% unlink** |

---

### G. Remote `PigeonCoop` High-Velocity MQTT -> PostgreSQL 18.7 `COPY` CTD Firehose

Driven remotely from the x86_64 `MuleBox` across `16` concurrent authenticated `pigeoneer-<node_id>` edge publishers sending authentic `~300 B` JSON `core.CTDPayload` wide events over TCP `:1884` for `15s` per tier:

| Config Profile & Target Rate | Published Events | Committed in telemetric_ledger | Sustained COPY Commit Rate | Delivery % | pigeoncoop RSS |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Baseline (batch=250, flush=100ms, q=16k) — 2,000 ev/s** | 29,984 | 29,984 | 2,000.0 rows/s | **100.00%** | 19.4 MiB |
| **Baseline (batch=250, flush=100ms, q=16k) — 4,000 ev/s** | 59,968 | 59,968 | 4,000.0 rows/s | **100.00%** | 20.6 MiB |
| **Baseline (batch=250, flush=100ms, q=16k) — 8,000 ev/s** | 119,952 | 119,952 | 7,999.5 rows/s | **100.00%** | 21.6 MiB |
| **Baseline (batch=250, flush=100ms, q=16k) — 12,000 ev/s *(Saturated)*** | 179,889 | 144,102 | 9,611.9 rows/s | 80.11% | 23.9 MiB |
| **Tuned (batch=2000, flush=50ms, q=65k, ctd_ingestor) — 4,000 ev/s** | 59,968 | 59,968 | 4,000.0 rows/s | **100.00%** | 22.7 MiB |
| **Tuned (batch=2000, flush=50ms, q=65k, ctd_ingestor) — 8,000 ev/s** | 119,936 | 119,936 | 7,999.5 rows/s | **100.00%** | 27.2 MiB |
| **Tuned (batch=2000, flush=50ms, q=65k, ctd_ingestor) — 12,000 ev/s *(Zero-Drop Ceiling)*** | 179,888 | **179,888** | **11,999.7 rows/s** | **100.00%** | **32.0 MiB** |
| **Tuned — 16,000 ev/s *(Oversubscribed)*** | 239,837 | 191,141 | **12,751.2 rows/s** | 79.70% | 36.2 MiB |
| **Tuned — 20,000 ev/s *(Oversubscribed)*** | 299,824 | 182,723 | 12,188.0 rows/s | 60.94% | 30.3 MiB |

* **Tuning Delta:** Raising batch size (`250 -> 2000`), halving flush interval (`100ms -> 50ms`), and expanding queue/pool headroom (`16k -> 65k`, `16 -> 24` conns) raised the zero-drop CTD ingestion ceiling by **`+50.0%`** (`8k -> 12k ev/s`, `~720,000 rows/minute`) and lifted peak PostgreSQL 18.7 binary `COPY` commit rate by **`+32.7%`** (`9,612 -> 12,751 rows/s`) while holding RSS under **`37 MiB`** (`30.3 MiB` steady-state idle).

---

### H. Combined "BlackVault Triple-Play" Contention, 1 Hz Thermal/Wattage & 4-Hart IRQ Characterization

Simultaneously ran **PostgreSQL 18.7 OLTP (`Scale 1000`, `15 GB`, `c=16`, TPC-B RW)** + **NFS-Ganesha 4.3 Bulk `1M` Streaming on `WarmVault`** + **`PigeonCoop` `4,000 ev/s` CTD Firehose** from the x86_64 `MuleBox`:

| Scenario | PG18 Scale 1000 OLTP (c=16) | NFS-Ganesha WarmVault (1M) | PigeonCoop Firehose (4k ev/s) | Bottleneck & Architectural Insight |
| :--- | :--- | :--- | :--- | :--- |
| **Standalone Baselines** | 1,550.6 TPS (10.32 ms) | 118 MB/s R / 51.1 MB/s W | 4,000.0 ev/s (100.0%) | Individual subsystem ceilings |
| **Duplex Triple-Play — Unshaped (45s)** | 495.1 TPS (32.32 ms) | 29.9 MB/s R + 31.2 MB/s W | **4,000.3 ev/s (100.00%, 179,984/179,984)** | 4-hart CPU saturation (Load1m = 26.6); HDD RAID uses ~25% of 1GbE |
| **Duplex Triple-Play — tc htb + fq_codel (45s)** | 473.1 TPS (33.82 ms) | 29.6 MB/s R + 30.7 MB/s W | **4,000.0 ev/s (100.00%, 179,968/179,968)** | **0 VIP drops** across 183,736 pkts (1:10); 100% 4-hart IRQ isolation verified |
| **Egress Triple-Play — Unshaped (30s, NFS Read)** | **508.2 TPS (31.48 ms)** | **113 MB/s Read (108 MiB/s)** | **4,000.3 ev/s (100.00%, 119,968/119,968)** | 4 cores at 100% CPU while WarmVault saturates 96% of 1GbE egress |
| **Egress Triple-Play — tc htb + fq_codel (30s, NFS Read)** | 461.2 TPS (34.69 ms) | **112 MB/s Read (107 MiB/s)** | **4,000.0 ev/s (100.00%, 119,968/119,968)** | **0 VIP drops** across 147,714 pkts while 1:20 absorbs 30,586 overlimits; ~9% software-tc CPU tax on 4× 1.4 GHz harts |

* **1 Hz Hardware Thermal, `INA226` Wattage & Voltage Telemetry (`49` Samples @ 1 Hz, 45s Duplex Triple-Play Soak):**
  * **SoC Die Temperatures (`PVT1` / `PVT2`):** `PVT1` `40.61` -> `41.19` mean -> **`42.23 °C` peak** | `PVT2` `41.07` -> `41.82` mean -> **`42.69 °C` peak** (`>45 °C` below critical watchdog).
  * **Tier 0 NVMe Composite (`be quiet! MC1 Pro`):** `26.85` -> `27.09` mean -> **`28.85 °C` peak** (`+2.0 °C` delta under sustained contention).
  * **Motherboard Power (`INA226`, excludes external JBOD & 1U chassis fans):** `10.88` -> `10.76 W` mean -> **`11.12 W` peak** (`12V` rail `12.086–12.105 V`, `PVT1 Vcore 789–793 mV`, `PVT2 Vcore 782–790 mV`).
  * **CPU Fan (`eswin_fan_control`, glitch-filtered):** `3,008–3,288 RPM` (`3,179 RPM` mean; 1 raw tach glitch filtered).
  * **4-Hart Architectural Insight vs. Milk-V Titan:** Whereas 8-hart `UR-DP1000` is 1GbE-bottlenecked during Triple-Play (`load 5.98/8`), 4-hart `EIC7700X` becomes **CPU-bound (`Load1m = 26.6`)** before saturating NVMe or `bond0`—yet still maintains **`100.00%` zero-drop `PigeonCoop` telemetry (`4,000 ev/s`)**, **`112 MB/s` wire-rate `WarmVault` NFS reads**, and **`461–508 TPS` `Scale 1000` OLTP** simultaneously inside an **`11.12 W`** motherboard envelope.

---

### I. Cold-Reboot Persistence & Day-1 ORT Verification
* **Pass-2 Idempotency (`sudo brakerrak verify --noprogbar`):** Converged cleanly with **`59 [SKIP]` markers**, unchanged XFS UUID, unchanged PostgreSQL `system_identifier`, and zero Btrfs errors on `WarmVault` & `ColdVault`. *(Note: after running `brakerrak verify`, re-apply custom `/etc/fstab` `zstd:1` mount options and tuned `/etc/ganesha/ganesha.conf`, as RVDK's default `btrfs-raid` and `nfs-vault` templates currently emit `zstd:3` and stock Ganesha defaults.)*
* **Cold-Reboot Cycle (`sudo systemctl reboot` + OOB STM32 BMC `Version 2.7` Verification):** Verified **`90 s`** boot-to-SSH-ready time with **`9/9` services active** (`postgresql@18-main`, `nfs-ganesha`, `pigeoncoop`, `mosquitto`, `es-bmcd`, `fancontrol`, `rvdk-thermal-guard`, `brakerbox-p550-net-tune`, `ssh`), zero Ganesha config warnings, `zstd:1` active on both RAIDs, `rq_affinity=1` / `ra=1024` persisted, `1024/1024` rings + `32/128 µs` coalescing + `htb + fq_codel` active on `end0` & `end1`, and OOB BMC reporting `SOM OS: Running`, **`9.62 W`**, `38.75 °C`, `2,796 RPM`.
* **Post-Reboot Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`):** **`20/20 [PASS]`** (`ORT-01`..`ORT-09` + `ORT-D1_NVME_4KN=4096` + `ORT-D1_NVME_XFS_MOUNT` + `ORT-D1_POSTGRES_ACTIVE` + `ORT-D1_POSTGRES_IO_URING` + `ORT-D1_VM_HUGEPAGES=4420/on` + `ORT-D1_WARM_VAULT_BTRFS_MOUNT/STATS=0` + `ORT-D1_COLD_VAULT_BTRFS_MOUNT/STATS=0` + `ORT-D1_MQTT_ACTIVE` + `ORT-D1_NFS_ACTIVE`; quiescent idle `38.45 °C` mean die, `26.85 °C` NVMe, `1400.0 MHz` locked).

---

## 5. Installation & Reproducibility

*See [BrakerRak README](https://github.com/drewv-labs/brakerrak) for full installation instructions and [CarrierPigeons README](https://github.com/drewv-labs/carrierpigeons) for `PigeonCoop` deployment details.*

### Quickstart Bootstrap
```bash
# 1. Provision BrakerBox-P550:BlackVault Pass 1 (generates /etc/brakerrak/node.env)
curl -fsSL https://brakerrak.dev/forge.sh | sudo bash -s -- \
  --role brakerbox --nvme-dev /dev/nvme0n1 --nfs-ganesha

# 2. Populate /etc/brakerrak/node.env with LAB_SUBNET and WITH_RAID="true" + RAID_ARRAYS_JSON (below),
#    then validate Pass-2 idempotency and 20/20 Day-1 ORT assertions
sudo brakerrak verify --noprogbar

# 3. Apply the BlackVault tuned drop-ins below (99-z PG18.7, warning-free Ganesha 4.3, zstd:1 fstab,
#    96-sysctl, 60-udev, brakerbox-p550-net-tune.service, and PigeonCoop ctd_ingestor config)

# 4. Reproduce the 50M-row PostgreSQL 18.7 io_uring cold-cache showdown
sudo brakerrak bench seed --rows 50000000 --workers 4
sudo brakerrak bench showdown --iterations 3 --concurrencies 16,32,64 \
  --sync-zero-baseline --io-workers 4 --gather-workers 3 --work-mem 64MB \
  --require-governor performance --nvme-dev /dev/nvme0n1 --randomize-order --analyze
```

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-P550:BlackVault Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-p550"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="nvme"
ADMIN_USER="ubuntu"
LAB_SUBNET=""
RVDK_TUNE_PROFILE="data"
PIGEON_ROLE="pigeoncoop+pigeoneer"

# Tier 0 Dedicated PCIe Gen3 x4 4Kn Payload NVMe (85%VG XFS PGDATA / 15%VG LVM Reserve)
NVME_DEV="/dev/nvme0n1"
MOUNT_POINT="/mnt/nvme_pgdata"
NFS_MOUNT_POINT="/mnt/nfs_vault"
VG_NAME="vg_braker"
LV_NAME="lv_pgdata"
FS_LABEL="PGDATA_NVME"

# BlackVault Dual-xHCI USB 3.2 Gen 1 Btrfs RAID 10 Arrays (WarmVault 48TB Raw / ColdVault 24TB Raw)
WITH_RAID="true"
RAID_ARRAYS_JSON='[
  {
    "name": "WarmVault",
    "id": "warm_vault",
    "type": "warm",
    "label": "WARM_VAULT",
    "mount": "/mnt/warm_vault",
    "md_dev": "/dev/md/warm_vault",
    "disks": 4,
    "min_bytes": 11000000000000,
    "max_bytes": 13000000000000,
    "tablespace": "ts_warm_vault",
    "nfs_fsid": 10,
    "nfs_dirs": ["models/hailo8", "models/hailo8l", "datasets", "artifacts", "pg_backups", "ctd-vault"]
  },
  {
    "name": "ColdVault",
    "id": "cold_vault",
    "type": "cold",
    "label": "COLD_VAULT",
    "mount": "/mnt/cold_vault",
    "md_dev": "/dev/md/cold_vault",
    "disks": 4,
    "min_bytes": 5500000000000,
    "max_bytes": 6500000000000,
    "tablespace": "ts_cold_vault",
    "nfs_fsid": 20,
    "nfs_dirs": ["archives"]
  }
]'

# Services (Local loopback Mosquitto on 127.0.0.1:1883 for rvdk-thermal-guard; PigeonCoop embedded MQTT on :1884)
ENABLE_POSTGRES="true"
ENABLE_MQTT_BROKER="true"
MQTT_PORT="1883"
ENABLE_NFS_SERVER="true"
NFS_BACKEND="ganesha"
SHARE_ORT_SNAPSHOT="false"
```

#### 2. `/etc/postgresql/18/main/conf.d/99-z-brakerbox-p550-blackvault.conf`
```ini
# DREW-V Labs // BrakerBox-P550:BlackVault PostgreSQL 18.7 io_uring Tuning
# Target: SiFive HiFive Premier P550 (ESWIN EIC7700X, 4x P550 3-Wide OoO @ 1.4GHz, 32GB LPDDR5, 4Kn SN850X + Dual RAID 10)
max_connections = 250
max_worker_processes = 12
max_parallel_workers = 4
max_parallel_workers_per_gather = 3
max_parallel_maintenance_workers = 2

shared_buffers = 8GB
huge_pages = on
huge_page_size = 2MB
effective_cache_size = 24GB
work_mem = 64MB
maintenance_work_mem = 2GB

io_method = io_uring
io_workers = 4
io_max_concurrency = 128
effective_io_concurrency = 200
maintenance_io_concurrency = 64
io_max_combine_limit = 512kB
io_combine_limit = 256kB

jit = off
random_page_cost = 1.1
seq_page_cost = 1.0
track_io_timing = on

wal_compression = zstd
wal_buffers = 64MB
wal_writer_delay = 20ms
wal_writer_flush_after = 1MB
min_wal_size = 4GB
max_wal_size = 16GB
checkpoint_timeout = 15min
checkpoint_completion_target = 0.9
bgwriter_delay = 50ms
bgwriter_lru_maxpages = 400
bgwriter_lru_multiplier = 4.0
```
*(Reserve exact `Sv48` 2MB HugePages via `vm.nr_hugepages = 4427` and `vm.hugetlb_shm_group = <postgres_gid>` in `/etc/sysctl.d/90-rvdk-pg18-hugepages.conf`, computed from `postgres -C shared_memory_size_in_huge_pages` [= `4,283`] + 3% headroom.)*

#### 3. `/etc/ganesha/ganesha.conf`
```conf
# DREW-V Labs // BrakerBox-P550:BlackVault Tuned NFS-Ganesha 4.3 (FSAL_VFS)
# Dual-xHCI USB 3.2 Gen 1 Btrfs RAID 10 Vaults (WarmVault Warm + ColdVault Cold)
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    RPC_Ioq_ThrdMax = 256;
    RPC_Max_Connections = 256;
    Mount_Path_Pseudo = true;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 1, 2;
}

MDCACHE {
    NParts = 17;
    Entries_HWMark = 100000;
    Chunks_HWMark = 1024;
    Dir_Chunk = 128;
}

EXPORT {
    Export_Id = 10;
    Path = "/mnt/warm_vault";
    Pseudo = "/mnt/warm_vault";
    Protocols = 4;
    Transports = TCP;
    Access_Type = None;
    Squash = Root_Squash;
    SecType = sys;
    Attr_Expiration_Time = 60;
    MaxRead = 1048576;
    MaxWrite = 1048576;
    PrefRead = 1048576;
    PrefWrite = 1048576;
    FSAL {
        Name = VFS;
    }
    CLIENT {
        Clients = 192.0.2.0/24, 127.0.0.1; # Replace with your LAN CIDR
        Protocols = 4;
        Access_Type = RW;
        Squash = Root_Squash;
    }
}

EXPORT {
    Export_Id = 20;
    Path = "/mnt/cold_vault";
    Pseudo = "/mnt/cold_vault";
    Protocols = 4;
    Transports = TCP;
    Access_Type = None;
    Squash = Root_Squash;
    SecType = sys;
    Attr_Expiration_Time = 60;
    MaxRead = 1048576;
    MaxWrite = 1048576;
    PrefRead = 1048576;
    PrefWrite = 1048576;
    FSAL {
        Name = VFS;
    }
    CLIENT {
        Clients = 192.0.2.0/24, 127.0.0.1; # Replace with your LAN CIDR
        Protocols = 4;
        Access_Type = RW;
        Squash = Root_Squash;
    }
}
```

#### 4. `/etc/pigeons/pigeoncoop.toml`
```toml
# DREW-V Labs // BrakerBox-P550:BlackVault PigeonCoop Unified CTD Hub
node_id        = "brakerbox-p550"
tags           = ["coop", "databroker", "brakerbox", "blackvault", "riscv64", "p550", "hub"]
self_observe   = true
poll_interval  = "5s"
spool_capacity = 10000

[mqtt]
mode          = "embedded"
listen        = "0.0.0.0:1884"
username      = "coop_admin"
password      = "<generate-strong-admin-secret>"
edge_username = "pigeoneer_edge"
edge_password = "<generate-strong-edge-secret>"

[database]
url       = "postgres://ctd_ingestor:<generate-strong-ingest-secret>@127.0.0.1:5432/pigeons_ctd?sslmode=disable"
max_conns = 24
min_conns = 6

[ingest]
queue_size     = 65536
batch_size     = 2000
flush_interval = "50ms"

[observers]
os  = true
net = true
gpu = false
npu = false

[runners]
enabled              = true
allow_ephemeral      = false
allowed_interpreters = ["sh", "bash", "python3"]
max_timeout_sec      = 300
```
*(Pair with systemd drop-in `/etc/systemd/system/pigeoncoop.service.d/90-blackvault-qos.conf`: `Environment="GOMEMLIMIT=512MiB"`, `CPUWeight=100`, `IOWeight=100`, `MemoryHigh=512M`.)*

#### 5. Dual-1GbE `bond0` Netplan, Btrfs `zstd:1` Mounts, Kernel VM, Single-LLC Storage Queues & Layer-4 `tc` QoS Persistence
```yaml
# /etc/netplan/01-p550-bond0.yaml (Dual-1GbE balance-alb for unmanaged 2.5GbE lab switch)
network:
  version: 2
  renderer: networkd
  ethernets:
    end0:
      dhcp4: false
      dhcp6: false
    end1:
      dhcp4: false
      dhcp6: false
  bonds:
    bond0:
      interfaces:
        - end0
        - end1
      dhcp4: true
      optional: true
      parameters:
        mode: balance-alb
        mii-monitor-interval: 100
```

```fstab
# /etc/fstab (Tier 0 4Kn XFS + Tier 1/2 Btrfs RAID 10 with zstd:1)
LABEL=PGDATA_NVME   /mnt/nvme_pgdata   xfs    rw,noatime,nodiratime,attr2,inode64,logbsize=256k,noquota,nofail,x-systemd.device-timeout=15s  0  2
LABEL=WARM_VAULT  /mnt/warm_vault  btrfs  rw,noatime,nodiratime,compress=zstd:1,space_cache=v2,nofail,x-systemd.device-timeout=30s       0  2
LABEL=COLD_VAULT   /mnt/cold_vault  btrfs  rw,noatime,nodiratime,compress=zstd:1,space_cache=v2,nofail,x-systemd.device-timeout=30s       0  2
```

```ini
# /etc/sysctl.d/96-brakerbox-p550-blackvault.conf (pair with tcp_bbr in /etc/modules-load.d/)
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.core.rmem_default = 1048576
net.core.wmem_default = 1048576
net.ipv4.tcp_rmem = 4096 262144 16777216
net.ipv4.tcp_wmem = 4096 262144 16777216
net.core.netdev_max_backlog = 16384
net.core.netdev_budget = 600
net.core.somaxconn = 8192
net.ipv4.tcp_max_syn_backlog = 8192
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
net.core.rps_sock_flow_entries = 32768

vm.dirty_background_bytes = 67108864
vm.dirty_bytes = 268435456
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 131072
```

```udev
# /etc/udev/rules.d/60-brakerbox-p550-storage-tune.rules
# Single-LLC SiFive P550: keep nvme rq_affinity=1 to prevent cross-hart SBI IPI storms (-42% to -53% regression at rq_affinity=2)
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/read_ahead_kb}="256", ATTR{queue/add_random}="0"
ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", ATTR{queue/scheduler}="mq-deadline", ATTR{queue/read_ahead_kb}="1024", ATTR{queue/add_random}="0"
```

```bash
#!/usr/bin/env bash
# /usr/local/sbin/brakerbox-p550-net-tune.sh (invoked by brakerbox-p550-net-tune.service)
set -euo pipefail

NICS=()
for cand in end0 end1; do
    [[ -d "/sys/class/net/${cand}" ]] && NICS+=("$cand")
done
if [[ ${#NICS[@]} -eq 0 ]]; then
    DEF_NIC="$(ip -o -4 route show to default 2>/dev/null | awk '{print $5; exit}' || true)"
    [[ -n "$DEF_NIC" && -d "/sys/class/net/${DEF_NIC}" ]] && NICS+=("$DEF_NIC")
fi
[[ ${#NICS[@]} -gt 0 ]] || exit 1

for nic in "${NICS[@]}"; do
    for _ in $(seq 1 15); do
        [[ "$(cat "/sys/class/net/${nic}/operstate" 2>/dev/null || true)" == "up" ]] && break
        sleep 1
    done
done

# 4-Hart Silicon PLIC IRQ Isolation (CPU 0 reserved exclusively for NVMe PCI-MSI)
pin_irq() {
    local name="$1" cpu="$2" irq
    irq="$(awk -v n="$name" '$NF == n { sub(/:$/, "", $1); print $1; exit }' /proc/interrupts || true)"
    [[ -n "$irq" && -w "/proc/irq/${irq}/smp_affinity_list" ]] && echo "$cpu" > "/proc/irq/${irq}/smp_affinity_list" 2>/dev/null || true
}
pin_irq "xhci-hcd:usb1" "1"
pin_irq "xhci-hcd:usb3" "1"
pin_irq "end0" "2"
pin_irq "end1" "3"

modprobe sch_htb sch_fq_codel cls_flower 2>/dev/null || true

for nic in "${NICS[@]}"; do
    ethtool -G "$nic" rx 1024 tx 1024 2>/dev/null || true
    ethtool -C "$nic" rx-usecs 32 tx-usecs 128 2>/dev/null || true

    for q in /sys/class/net/"$nic"/queues/rx-*; do
        [[ -w "${q}/rps_cpus" ]] && echo "e" > "${q}/rps_cpus" 2>/dev/null || true
        [[ -w "${q}/rps_flow_cnt" ]] && echo "32768" > "${q}/rps_flow_cnt" 2>/dev/null || true
    done

    tc qdisc del dev "$nic" root 2>/dev/null || true
    tc qdisc add dev "$nic" root handle 1: htb default 30 r2q 2500
    tc class add dev "$nic" parent 1: classid 1:1 htb rate 985mbit ceil 985mbit burst 128k cburst 128k
    tc class add dev "$nic" parent 1:1 classid 1:10 htb rate 450mbit ceil 985mbit prio 0 burst 128k cburst 128k
    tc qdisc add dev "$nic" parent 1:10 handle 10: fq_codel target 2ms interval 20ms quantum 1514 ecn
    tc class add dev "$nic" parent 1:1 classid 1:20 htb rate 450mbit ceil 985mbit prio 2 burst 128k cburst 128k
    tc qdisc add dev "$nic" parent 1:20 handle 20: fq_codel target 5ms interval 50ms quantum 1514 ecn
    tc class add dev "$nic" parent 1:1 classid 1:30 htb rate 60mbit ceil 985mbit prio 1 burst 64k cburst 64k
    tc qdisc add dev "$nic" parent 1:30 handle 30: fq_codel target 5ms interval 50ms ecn

    tc filter add dev "$nic" protocol ip   parent 1: prio 10 flower ip_proto tcp src_port 5432 flowid 1:10
    tc filter add dev "$nic" protocol ip   parent 1: prio 11 flower ip_proto tcp src_port 1884 flowid 1:10
    tc filter add dev "$nic" protocol ip   parent 1: prio 12 flower ip_proto tcp src_port 1883 flowid 1:10
    tc filter add dev "$nic" protocol ip   parent 1: prio 13 flower ip_proto tcp src_port 22   flowid 1:10
    tc filter add dev "$nic" protocol ip   parent 1: prio 20 flower ip_proto tcp src_port 2049 flowid 1:20

    tc filter add dev "$nic" protocol ipv6 parent 1: prio 30 flower ip_proto tcp src_port 5432 flowid 1:10
    tc filter add dev "$nic" protocol ipv6 parent 1: prio 31 flower ip_proto tcp src_port 1884 flowid 1:10
    tc filter add dev "$nic" protocol ipv6 parent 1: prio 32 flower ip_proto tcp src_port 1883 flowid 1:10
    tc filter add dev "$nic" protocol ipv6 parent 1: prio 33 flower ip_proto tcp src_port 22   flowid 1:10
    tc filter add dev "$nic" protocol ipv6 parent 1: prio 40 flower ip_proto tcp src_port 2049 flowid 1:20
done
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
