<div align="center">

# BrakerBox-Titan:BlackDrive

*Optimized Dual-NVMe Milk-V Titan (UltraRISC UR-DP1000) Edge Data Broker Build*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-Titan:BlackDrive`** as a high-velocity, 1–2 NVMe edge data broker and Continuous Telemetric Documentation (CTD) hub built around the **[Milk-V Titan](https://milkv.io/titan)** (`UltraRISC UR-DP1000`, 8× 4-Wide Out-of-Order `UR-CP100` harts @ `2.0 GHz`) paired with dual **PCIe Gen4 ×4** `WD_BLACK SN850X 1000GB` NVMe SSDs.

Within the `BrakerRak` build taxonomy, the **`BlackDrive`** designation identifies a streamlined 1–2 NVMe payload `BrakerBox` without external HDD RAID enclosures—maximizing I/O determinism, thermal headroom, and turnkey reproducibility on a compact storage footprint. On the Milk-V Titan, this configuration serves as the production single-chassis NVMe data-broker reference (and pre-accelerator baseline prior to populating the PCIe Gen4 ×16 slot with a discrete Tenstorrent Blackhole `p150a` for `BabbageBox-Titan:Blackhole` workloads).

The software stack aligns every layer from NVMe LBA geometry to Linux Layer-4 queueing:
* **Dual-NVMe Fault & Bus Isolation:** Dedicated onboard M.2 M-Key PCIe Gen4 ×4 OS boot drive (`nvme1n1`, `512e` for EDK2 UEFI boot) physically separated from the PCIe Gen4 ×16-adapted `4Kn` (`4096B` LBA) data payload drive (`nvme0n1`) provisioned into a `vg_braker` Dual-LVM elastic pool (`XFS` for PostgreSQL + `Btrfs zstd:1` for NFSv4 + 25% online growth/CoW snapshot reserve).
* **PostgreSQL 18.7 (`io_uring` + `Sv48` 2MB HugePages):** Native `rv64gc_zba_zbb_zbs` build linked against `liburing`, tuned for 8-hart dual-cluster execution (`io_combine_limit = 256kB`, `io_max_concurrency = 128`, `max_worker_processes = 16`, `max_connections = 250`, strict `huge_pages = on`).
* **Userspace NFS-Ganesha 4.3 (`FSAL_VFS`):** Warning-free NFSv4.1/4.2 exporter with 1 MiB `MaxRead`/`MaxWrite`, 17-partition `MDCACHE` (`100,000` entries), and cgroup v2 yield priority (`CPUWeight=30`, `IOWeight=25`) over `Btrfs compress=zstd:1`.
* **`PigeonCoop` Unified CTD Hub:** Pure-Go (`CGO_ENABLED=0`) embedded `mochi-mqtt` broker (`:1883`, eliminating external Mosquitto double-hop overhead) paired with least-privilege RBAC (`ctd_ingestor`, `pigeoncare_ro`, `usr_pigeonmath`) and batched `pgx.CopyFrom` binary `COPY` ingestion sustaining **`24,000` CTD events/sec** with zero drops under `40 MiB` RSS.
* **Silicon-Aware IRQ Isolation & Layer-4 QoS:** Steers `eth0` SiFive PLIC interrupts off `CPU 0` (which handles Synopsys DWC PCI-MSI NVMe completions) onto `CPU 7` (Cluster 1), cuts `st_gmac` interrupt coalescing (`-48%` LAN RTT), and enforces `tc htb + fq_codel` egress QoS so bulk NFS streaming yields immediately to PostgreSQL OLTP and MQTT control traffic.

---

## 2. Hardware, PCIe Topology & Out-of-Band BMC

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | Milk-V Titan V1.2 (UltraRISC UR-DP1000) | Micro-ATX (ULRV Titan DMI), EDK2 UEFI firmware, dedicated RISC-V BMC |
| **CPU Complex** | 8× UR-CP100 Cores @ 2.0 GHz (fixed clock) | 4-Wide Out-of-Order (OoO), dual 4-hart clusters (harts 0–3, 16–19), Sv48 MMU |
| **ISA Profile** | rv64imafdch_zicbom_zicboz_ziccrse_zicntr_zicsr_zifencei_zihpm_zaamo_zalrsc_zca_zcd_zba_zbb_zbc_zbs_zkt_svade_svvptc | RVA22-class scalar + bitmanip (Zba/Zbb/Zbc/Zbs) + Hypervisor (H) + Zicbom/Zicboz |
| **Cache Hierarchy** | 64KB L1I + 64KB L1D (4-way) / 512KB Private L2 (8-way) / 2×4MB Cluster L3 (16-way) / 16MB Shared L4 SLC (16-way) | 64B cache lines; 28MB total L2+L3+L4 (24MB shared L3+L4 across dual clusters) |
| **System Memory** | 32GB DDR4 (31 GiB usable; supports 64GB ECC UDIMM) | 8.65 GiB (4,428 × 2MB Sv48 HugePages) reserved for PostgreSQL 18.7 |
| **Boot / Root OS** | 1TB WD_BLACK SN850X (nvme1n1, FW 620361WD) | Onboard M.2 M-Key (0001:01:00.0, PCIe Gen4 ×4 16.0 GT/s), 512e LBA, Ubuntu 24.04.4 LTS (6.6.137, headless multi-user.target) |
| **Tier 0 (Hot Payload)** | 1TB WD_BLACK SN850X (nvme0n1, FW 620361WD) | PCIe Gen4 ×16-adapted (0000:01:00.0, PCIe Gen4 ×4 16.0 GT/s), formatted native **4Kn (4096B LBA, lbaf=1)**, MDTS=7 (512 KiB) |
| **Primary Network** | Onboard 1GbE st_gmac (eth0, 38000000.ethernet1) | 1000Mb/s Full Duplex, 1024/1024 RX/TX rings, rx-usecs=31 / tx-usecs=128, PLIC IRQ steered to CPU 7 |
| **USB 3.0 Controller** | VIA VL805/806 xHCI (0002:01:00.0) | PCIe Gen2 ×1 (5.0 GT/s), available for supplemental USB 2.5/5GbE NIC or external JBOD expansion |
| **Hardware Telemetry** | corepvt_ultrarisc (hwmon2) + nvme (hwmon0/hwmon1) | 11 on-die PVT thermal sensors (Core temp0–10), Cluster0/Cluster1 voltage rails (mV), dual NVMe composite temps |
| **Out-of-Band BMC** | ArtInChip mv110 RISC-V BMC (Luban Linux 5.10.44, 128 MB RAM) | Dual UART links (/dev/ttyS0 host debug console, /dev/ttyS2 MCU power control via power_cli.py), Web UI :8000, 33.8–35.0 °C idle |

### PCIe Gen4 Bus & Interrupt Affinity Topology Note
The UltraRISC `UR-DP1000` exposes three independent Synopsys DesignWare (`16c3:abcd`) PCIe root complexes (`MaxPayload 128B`, `MaxReadReq 512B`):
* **`21000000.pcie` (`0000:01:00.0`, `LnkCap 16GT/s ×16` -> `LnkSta 16GT/s ×4`):** Houses the PCIe-adapted `WD_BLACK SN850X` (`nvme0n1`) dedicated exclusively to `vg_braker` (`PGDATA`, WAL, and NFSv4 vault).
* **`23000000.pcie` (`0001:01:00.0`, `LnkCap 16GT/s ×4` -> `LnkSta 16GT/s ×4`):** Houses the onboard M.2 M-Key `WD_BLACK SN850X` (`nvme1n1`) dedicated to EDK2 UEFI boot and root OS, ensuring OS updates and journal writes never contend with database NVMe queues.
* **`0002:01:00.0` (`LnkSta 5GT/s ×1`):** Dedicated to the onboard VIA `VL805/806` USB 3.0 controller.
* **Silicon IRQ Quirk & Mitigation:** Although Linux's `nvme` driver requests per-CPU affinity across `nvme0q1..q8` (`CPUs 0–7`), the Synopsys DWC PCI-MSI interrupt controller on kernel `6.6.137` delivers all NVMe MSI completions onto **`CPU 0`**. By default, `eth0` (`SiFive PLIC IRQ 53`) also defaults to `CPU 0`, causing network and NVMe hardirqs to collide under heavy load. Steering `eth0`'s PLIC IRQ to **`CPU 7` (Cluster 1)** and fanning RX softirqs across `CPUs 1–7` (`rps_cpus=fe`) completely isolates NIC interrupts from `CPU 0` NVMe MSI traffic (verified: `1,680,760` network IRQs on `CPU 7` and `0` on `CPU 0` during a 60s saturation soak).

---

## 3. Storage, Kernel, Network & Service Tuning Stack

### A. Native `4Kn` (`4096`-Byte) NVMe Alignment & Dual-LVM Elastic Pool
Factory `WD_BLACK SN850X` namespaces ship in emulated `512e` (`lbaf 0: lbads:9 rp:0x2`) mode. On the dedicated data payload drive (`nvme0n1`), `rvdk mods/nvme-4kn --with-nfs-lv` switches the namespace to native **`4Kn` (`lbaf 1: ms:0 lbads:12 rp:0x1`, Better relative performance)**, aligns the LVM Physical Volume on a `4 MiB` boundary (`--dataalignment 4m`), and provisions **`vg_braker` (`931.51 GiB`)** into an ENOSPC-isolated Dual-LVM layout:

| Logical Volume | Allocation | Filesystem & Verified Mount Options | Mountpoint & Role |
| :--- | :--- | :--- | :--- |
| **/dev/vg_braker/lv_pgdata** | 45%VG (~419 GiB) | **XFS (4Kn)** rw,noatime,nodiratime,attr2,inode64,logbufs=8,logbsize=256k,noquota | /mnt/nvme_pgdata — PostgreSQL 18.7 PGDATA, WAL, and pigeons_ctd ledger |
| **/dev/vg_braker/lv_nfsvault** | 30%VG (~279 GiB) | **Btrfs** rw,noatime,nodiratime,compress=zstd:1,ssd,discard=async,space_cache=v2 | /mnt/nfs_vault — NFS-Ganesha 4.3 exported vault (zstd:1 cuts RISC-V compression CPU ~3× vs zstd:3) |
| **Unallocated VG Reserve** | 25%VG (232.88 GiB) | Raw LVM extents | Zero-downtime brakerrak storage [grow-psql\|grow-nfs\|autotune] & CoW benchmark snapshots |

**NVMe Block Queue Tuning (`/etc/udev/rules.d/60-brakerbox-nvme-tune.rules`):** Sets `scheduler=none`, `rq_affinity=2` (forces I/O completions onto the submitting hart's L3 cluster), `read_ahead_kb=256`, and `add_random=0`.

### B. Kernel VM, NIC, PLIC IRQ Isolation & Layer-4 `tc` QoS
* **Bounded Dirty Writeback (`/etc/sysctl.d/96-brakerbox-titan-blackdrive.conf`):** Stock Linux defaults (`vm.dirty_ratio=20` / `vm.dirty_background_ratio=10`) allow up to `6.4 GB` of dirty pages on 32GB RAM before throttling, triggering severe checkpoint/NFS writeback stalls. Switching to byte-bounded flush ceilings (`vm.dirty_background_bytes = 67108864` [64 MB], `vm.dirty_bytes = 268435456` [256 MB], `vm.dirty_writeback_centisecs = 100`, `vm.dirty_expire_centisecs = 500`, `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 131072`) keeps writeback smooth and preserves VFS inode caches for NFS-Ganesha. Transparent HugePages remain strictly `never` (`rvdk-thp-tune.service`).
* **TCP & `st_gmac` NIC Tuning (`brakerbox-titan-net-tune.service`):**
  * Loads `tcp_bbr` + `fq` qdisc, expands socket buffers to `16 MB` (`rmem_max`/`wmem_max`), sets `tcp_slow_start_after_idle = 0` (prevents CWND collapse on persistent PostgreSQL/NFS/MQTT sockets), and widens `netdev_max_backlog = 16384`.
  * Expands `st_gmac` hardware descriptors to maximum (`rx=1024`, `tx=1024`), cuts interrupt coalescing from `rx-usecs=163 / tx-usecs=1000` down to **`rx-usecs=31 / tx-usecs=128`** (**-48% LAN RTT**), steers `eth0` PLIC IRQ to `CPU 7`, and enables RPS/RFS (`rps_cpus=fe`, `32768` flows).
* **Layer-4 Egress QoS (`tc htb + fq_codel + cls_flower`):** Shapes `eth0` egress at `960 Mbit` with strict priority class `1:10` (`prio 0`, `fq_codel target 2ms`) for PostgreSQL (`:5432`), `PigeonCoop` MQTT (`:1883`), and SSH (`:22`), and bulk class `1:20` (`prio 2`, `fq_codel target 5ms`) for NFS-Ganesha (`:2049`). When idle, NFS-Ganesha borrows full 1GbE wire speed; under contention, VIP OLTP packets bypass bulk NFS queues with zero drops.

### C. PostgreSQL 18.7 `io_uring` Drop-In (`99-z-brakerbox-titan-blackdrive.conf`)
Layered cleanly after RVDK's baseline `99-rvdk-ultrarisc-dp1000.conf` (and protected by `CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`):
* **Async I/O Engine:** `io_method = io_uring`, `io_max_concurrency = 128`, `effective_io_concurrency = 200`, `maintenance_io_concurrency = 64`, **`io_combine_limit = 256kB`**, `io_max_combine_limit = 512kB` (aligned to the SN850X's `MDTS=7` `512 KiB` hardware transfer ceiling), `io_workers = 6` (for `worker`-mode ablations).
* **Memory & Strict `Sv48` HugePages (32GB RAM):** `shared_buffers = 8GB`, `huge_pages = on`, `huge_page_size = 2MB`, backed by `vm.nr_hugepages = 4428` (`4,283` exact pages computed via `postgres -C shared_memory_size_in_huge_pages` + 3% headroom = `8.65 GiB`), `effective_cache_size = 24GB`, `work_mem = 64MB`, `maintenance_work_mem = 2GB`.
* **8-Hart Dual-Cluster Concurrency:** `max_connections = 250`, **`max_worker_processes = 16`** (fixes worker-slot starvation when 8 parallel workers coexist with autovacuum and background workers), `max_parallel_workers = 8`, `max_parallel_workers_per_gather = 4` (1 full 4-hart L3 cluster per query), `max_parallel_maintenance_workers = 4`, `jit = off`, `track_io_timing = on`.
* **WAL & Background Writer Smoothing:** `wal_compression = zstd`, `wal_buffers = 64MB`, `wal_writer_delay = 20ms`, `wal_writer_flush_after = 1MB`, `min_wal_size = 4GB`, `max_wal_size = 16GB`, `checkpoint_timeout = 15min`, `checkpoint_completion_target = 0.9`, `bgwriter_delay = 50ms`, `bgwriter_lru_maxpages = 400`, `bgwriter_lru_multiplier = 4.0`.

### D. Userspace NFS-Ganesha 4.3 Tuning (`/etc/ganesha/ganesha.conf`)
* Removes Ganesha 4.3 deprecated/invalid keys (`Nb_Worker`, `Chunks_LWMark`) for zero configuration warnings.
* Configures `RPC_Ioq_ThrdMax = 256`, `RPC_Max_Connections = 256`, `NFSV4 { Graceless = true; Minor_Versions = 1, 2; }`, partitioned `MDCACHE` (`NParts = 17`, `Entries_HWMark = 100000`, `Chunks_HWMark = 1024`, `Dir_Chunk = 128`), and `EXPORT`-scoped 1 MiB I/O transfers (`MaxRead`/`MaxWrite`/`PrefRead`/`PrefWrite = 1048576`, `Attr_Expiration_Time = 60`).
* Runs under cgroup v2 yield QoS (`CPUWeight=30`, `IOWeight=25`, `Nice=5`, `IOSchedulingPriority=6`).

### E. `PigeonCoop` Unified CTD Hub (`/etc/pigeoncoop/pigeoncoop.toml`)
* Provisioned with `--no-mqtt` in `BrakerRak` so `PigeonCoop`'s pure-Go embedded `mochi-mqtt` broker binds TCP `:1883` directly with zero external Mosquitto hop, enforcing separate `coop_admin` and `edge_pigeon` (`pigeoneer-<node_id>` client-ID scoped) credentials.
* Writes into `pigeons_ctd` via least-privilege `ctd_ingestor` role (`pigeoncare_ro` strict read-only and `usr_pigeonmath` analytical roles provisioned alongside).
* Tuned ingestion batcher for 8-hart `UR-DP1000`: `max_conns = 32`, `min_conns = 8`, `queue_size = 131072`, `batch_size = 4000`, `flush_interval = "50ms"`, `GOMEMLIMIT=512MiB`, cgroup v2 balanced tier (`CPUWeight=100`, `IOWeight=100`, `MemoryHigh=512M`).

---

## 4. Reference Telemetry & Benchmarks (`2026-12-17` Characterization Log)

> **Testbed & Methodology Note:** All local I/O and PostgreSQL 18.7 cold-cache ablations were executed directly on bare-metal `Milk-V Titan V1.2` (`Linux 6.6.137 riscv64`, 32GB RAM, dual 1TB `WD_BLACK SN850X`, `4Kn` XFS). All remote network, OLTP (`pgbench`), NFSv4.2 (`fio`), `PigeonCoop` firehose, and Triple-Play contention tests were driven over a switched LAN from an x86_64 `MuleBox` load generator (`Intel Core i9-9900K` 8C/16T, 32GB DDR4, 2.5GbE NIC) into the Titan's onboard 1GbE `eth0`.

### A. NVMe Storage Microbenchmarks: Raw `512e` vs. Raw `4Kn` vs. Mounted `4Kn` XFS (`fio`, `O_DIRECT`)

Evaluated on the PCIe Gen4 ×16-adapted `WD_BLACK SN850X 1000GB` (`nvme0n1`, `numjobs=4`, `15s` steady-state + `3s` ramp):

| Workload (bs, engine, QD×jobs) | Raw 512e (nvme0n1) | Raw 4Kn (nvme0n1) | Mounted 4Kn XFS (/mnt/nvme_pgdata) | Notes |
| :--- | :--- | :--- | :--- | :--- |
| **4K Rand Read (io_uring, 64×4)** | 1,777 MB/s (454,897 IOPS, p99 758 µs) | **1,802 MB/s (461,376 IOPS, p99 750 µs)** | — | **3.61×** higher IOPS than psync |
| **4K Rand Read (psync, 1×4)** | 535 MB/s (136,962 IOPS, p99 185 µs) | 499 MB/s (127,641 IOPS, p99 276 µs) | — | Synchronous blocking baseline |
| **4K Rand Write (io_uring, 64×4)** | 2,311 MB/s (591,532 IOPS, p99 1,565 µs) | 2,309 MB/s (591,074 IOPS, p99 1,565 µs) | — | SLC cache + Gen4 ×4 saturation |
| **8K Rand Read (io_uring, 64×4)** | 2,621 MB/s (335,474 IOPS, p99 1,057 µs) | 2,617 MB/s (334,931 IOPS, p99 1,044 µs) | **2,807 MB/s (359,315 IOPS, p99 815 µs)** | PostgreSQL 8KB page size (rq_affinity=2 win) |
| **8K Rand Write (io_uring, 64×4)** | 2,801 MB/s (358,486 IOPS, p99 3,129 µs) | 2,799 MB/s (358,258 IOPS, p99 3,129 µs) | **2,558 MB/s (327,465 IOPS, p99 1,958 µs)**\* | \*Pre-written extents (mirrors PG segments; fallocate unwritten extents hit 14,183 IOPS due to xfs_iomap_write_unwritten B-tree splits) |
| **8K 70/30 RandRW (io_uring, 64×4)** | 2,092 / 896 MB/s (382,419 IOPS) | 2,071 / 888 MB/s (378,713 IOPS) | **1,810 / 776 MB/s (331,077 IOPS, p99 1.19 / 1.58 ms)** | 231.7k read + 99.4k write IOPS |
| **128K Seq Read (io_uring, 32×4)** | 3,762 MB/s (30,091 IOPS) | 3,776 MB/s (30,202 IOPS) | **6,009 MB/s (48,065 IOPS, p99 3.72 ms)** | Full PCIe Gen4 ×4 bandwidth on 4Kn XFS |
| **128K Seq Write (io_uring, 32×4)** | 5,768 MB/s (46,134 IOPS) | 5,774 MB/s (46,182 IOPS) | **5,769 MB/s (46,142 IOPS, p99 3.85 ms)** | Near-zero LVM2 + XFS overhead |

---

### B. Network, IRQ Steering & Coalescing Ablation (`eth0` 1GbE `st_gmac`)

Measured from the x86_64 `MuleBox` load generator (`2.5GbE`) into `DevBox-Titan` (`1GbE`):

| Metric | Pre-Tune Stock (rx/tx=512, rx-usecs=163, IRQ on CPU 0, cubic) | Post-Tune (rx/tx=1024, rx-usecs=31, IRQ on CPU 7, RPS fe, bbr+fq) | Delta / Finding |
| :--- | :--- | :--- | :--- |
| **1-Stream TCP TX / RX (iperf3)** | 941 Mbps / 941 Mbps (0 retrans) | **941 Mbps / 941 Mbps** (1.95 ms TCP RTT) | Full 1GbE line-rate saturation |
| **4-Stream Bidir (iperf3 -P 4 --bidir)** | 939 Mbps in / 926 Mbps out (1 out retrans) | **939 Mbps in / 928 Mbps out (0 out retrans)** | Inbound retransmits (~119k) verified as switch 2.5GbE→1GbE egress tail-drop (0 RX errors/drops/overflows on Titan eth0 across 3.4M packets) |
| **LAN ICMP Ping RTT (25 pkts)** | 0.233 / 0.306 / 0.364 ms (min/avg/max) | **0.116 / 0.172 / 0.239 ms** (mdev 0.027 ms) | **-48% mean RTT** (ethtool -C rx-usecs 32 tx-usecs 128) |
| **eth0 Interrupt Placement (60s Load)** | 100% on CPU 0 (collides with NVMe MSI) | **1,680,760 IRQs on CPU 7, 0 on CPU 0** | Clean Cluster 1 isolation from Cluster 0 NVMe MSI |

---

### C. PostgreSQL 18.7 50M-Row Seed, `io_combine_limit` Ablation & 3-Way `io_method` Cold-Cache Showdown

#### 1. Canonical 50,000,000-Row Deterministic Seed (`brakerrak bench seed --rows 50000000 --workers 8`)
* **Table Footprint:** `50,000,000` LOGGED rows (`10 GB` heap, `339 MB` B-Tree scatter index, `11 GB` total = `1,351,355` 8KB pages, exceeding `8GB` `shared_buffers`).
* **Parallel Insert (8 workers):** **`104 s`** (**`480,769 rows/sec`** sustained LOGGED write + `md5()` generation).
* **Parallel B-Tree Index Build (7 maintenance workers):** **`51 s`** (**`980,392 keys/sec`**).
* **`VACUUM (FREEZE, ANALYZE)` + `CHECKPOINT`:** **`26 s`** (total end-to-end build: **`3m 6s`**).

#### 2. `io_combine_limit` Cold-Cache Ablation (`io_method = io_uring`, `eic = 64`)
| io_combine_limit | Parallel Seq Scan (50M rows) | Scattered Bitmap Heap Scan | Delta vs. PG 18 Default (128kB) |
| :--- | ---: | ---: | :--- |
| 128kB *(PG 18 default)* | 5,254.3 ms | 15,636.1 ms | Baseline |
| **256kB *(BlackDrive Default)*** | **5,007.4 ms** | **15,033.2 ms** | **-4.7% Seq Scan / -3.9% Bitmap Scan** |
| 512kB *(Hardware MDTS=7 ceiling)* | 5,108.7 ms | 14,844.0 ms | -2.8% Seq Scan / **-5.1% Bitmap Scan** |

#### 3. 3-Way `io_method` Cold-Cache Showdown (`N = 3` Randomized Iterations, PyArrow CTD Quantiles)
Captured via `brakerrak bench showdown --iterations 3 --concurrencies 16,32,64 --sync-zero-baseline --io-workers 6 --work-mem 64MB --randomize-order --seed 20261217` (plus matching `--with-direct-io` 3-iteration pass) and aggregated with `src/benchmarks/analyze_showdown.py` (`pyarrow`):

| Workload & Metric (P50 across N=3 cold passes) | sync (eic=0) | sync (eic=64) | worker (io_workers=6, eic=32) | io_uring (eic=64) | io_uring + O_DIRECT (eic=64) |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Seq Scan Exec Time (P50, ms)** | 4,483.13 | 5,831.98 | 6,029.75 | 6,028.92 *(σ 13.45)* | **4,505.65** *(min 4,465.75)* |
| **Seq Scan NVMe Read (MiB/s)** | 2,291.9 | 1,773.0 | 1,715.3 | 1,715.0 | **2,282.9** *(peak 2,301.3)* |
| **Seq Scan Backend I/O Wait (ms)** | 9,606.4 | 16,282.6 | **282.8** | 5,548.9 | 4,524.3 |
| **Seq Scan IPC / Context Switches** | 1.86 / 9,188 | 1.42 / 10,339 | 1.45 / 74,396 | 1.40 / 79,008 | **1.79 / 3,287** *(min 3,088)* |
| **Bitmap Scan Exec Time (P50, ms)** | 25,776.54 | 16,722.28 | **7,358.94** | **9,141.46** *(σ 39.74)* | 10,842.17 |
| **Bitmap Scan Speedup vs. sync (eic=0)** | 1.00× | 1.54× | **3.50×** | **2.82×** | 2.38× |
| **Bitmap Scan NVMe Read (MiB/s)** | 308.1 | 459.6 | **1,034.1** | 836.0 | 706.0 |
| **Bitmap Scan Backend I/O Wait (ms)** | 21,919.1 | 6,268.4 | 2,745.1 | 3,010.1 | 2,890.3 |
| **Bitmap Scan IPC / Context Switches** | 0.98 / 496,319 | 1.04 / 7,610 | 0.79 / 602,479 | 0.75 / 783,543 | **1.16 / 7,855** |

* **Key Microarchitectural Findings:**
  1. **Cross-Board Leap vs. `BrakerBox-P550`:** On the identical 50M-row (`11 GB`) dataset, `BrakerBox-Titan:BlackDrive` runs buffered `io_uring` bitmap scans **`3.83×` faster** (`9.14 s` vs. `35.01 s`), `worker` bitmap scans **`3.88×` faster** (`7.36 s` vs. `28.53 s`), and `io_uring + O_DIRECT` bitmap scans **`5.76×` faster** (`10.84 s` vs. `62.48 s`), while parallel sequential scans complete in **`4.47–6.03 s`** vs. `12.78–15.02 s` (`2.2–2.9×` faster).
  2. **Buffered `io_uring` vs. `worker` vs. `O_DIRECT`:** On Linux `6.6.137`, buffered `io_uring` cache-miss reads dispatch through kernel `io-wq` worker threads (`~783k` ctx sw), allowing `worker` (`io_workers=6`) to edge out buffered `io_uring` on pure cold scattered bitmap scans (`7.36 s` vs. `9.14 s`) while `io_uring` delivers tighter variance (`σ = 39.7 ms` vs. `202.6 ms`). Enabling **`O_DIRECT` (`debug_io_direct = 'data'`)** eliminates `io-wq` fallback and Linux page-cache double-buffering altogether—slashing bitmap context switches by **`99.0%` (`783,543` -> `7,855`)**, lifting bitmap IPC by **`+53%` (`0.75` -> `1.16`)**, and cutting the 10.3 GiB sequential scan to **`4.50 s` (`2,301 MiB/s`, `1.80` IPC, `3,088` ctx sw)**.
  3. **Hardware PMU Note (`6.6.137` SBI PMU):** `perf stat` natively counts `cycles`, `instructions`, `IPC`, `context-switches`, and `cpu-migrations` on `UR-CP100`, while cache-miss PMU aliases (`L1-dcache-load-misses`, `LLC-load-misses`, `dTLB-load-misses`) currently report `<not counted>` on the vendor `6.6.137` kernel.

---

### D. Remote PostgreSQL 18.7 OLTP Concurrency Sweeps (`pgbench` over 1GbE LAN)

Executed remotely from the x86_64 `MuleBox` load generator (`pgbench -M prepared`, `TCP :5432`, `scram-sha-256`):

#### 1. Scale 100 (`10M` rows, `~1.5 GB` — fits inside `8GB` `shared_buffers`; initialized in `26.07 s`)
| Clients (-c) | Threads (-j) | TPC-B Read-Write TPS (30s) | RW Avg Latency | Select-Only (-S) TPS (20s) | RO Avg Latency |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1 | 601.6 TPS | 1.662 ms | 4,860.4 TPS | **0.206 ms** |
| 8 | 8 | 4,372.1 TPS | 1.830 ms | 36,224.7 TPS | 0.221 ms |
| 16 | 16 | 6,562.3 TPS | 2.438 ms | 39,694.6 TPS | 0.403 ms |
| **32 *(Peak)*** | 16 | **7,870.1 TPS** | **4.066 ms** | **57,997.8 TPS** | **0.552 ms** |
| 64 | 16 | 7,549.2 TPS | 8.478 ms | 56,586.7 TPS | 1.131 ms |
| 128 | 16 | 6,654.1 TPS | 19.236 ms | 47,555.7 TPS | 2.692 ms |

#### 2. Scale 1000 (`100M` rows, `~15 GB` — ~2× `shared_buffers`, NVMe `io_uring`-bound; initialized over LAN in `263.04 s`)
| Clients (-c) | Threads (-j) | TPC-B Read-Write TPS (45s) | RW Avg Latency | Select-Only (-S) TPS (30s) | RO Avg Latency |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 8 | 8 | 4,127.4 TPS | 1.938 ms | 30,419.3 TPS | 0.263 ms |
| **32** | 16 | **7,190.8 TPS** | **4.450 ms** | 38,503.5 TPS | 0.831 ms |
| **64** | 16 | 6,212.3 TPS | 10.302 ms | **46,298.5 TPS** | **1.382 ms** |

* At `Scale 1000` (`15 GB`, nearly double `shared_buffers`), `BrakerBox-Titan:BlackDrive` retains **`91.4%`** of its in-memory `Scale 100` write peak (`7,191` vs. `7,870 TPS`) at `4.45 ms` average latency. Single-client remote `SELECT` latency sits at **`0.206 ms`**—only `34 µs` above the tuned `0.172 ms` wire RTT.

---

### E. Remote NFS-Ganesha 4.3 Vault Performance (NFSv4.2 `nconnect=4`, `rsize/wsize=1MiB`)

Mounted on the x86_64 `MuleBox` load generator (`vers=4.2,proto=tcp,rsize=1048576,wsize=1048576,nconnect=4,noatime,hard`), `20s` steady-state + `3s` ramp per workload:

| Workload (fio libaio / Python metadata) | Default RVDK Ganesha (zstd:3) | Tuned BlackDrive Ganesha 4.3 (zstd:1, RPC_Ioq_ThrdMax=256, NParts=17, 1MiB) | Improvement |
| :--- | :--- | :--- | :--- |
| **1M Seq Write (QD=16×1)** | 111 MB/s (p99 = 583.0 ms) | **111 MB/s (p99 = 341.8 ms)** | **-41.4% p99 tail latency** (full 1GbE wire speed) |
| **1M Seq Read (QD=16×1)** | 112 MB/s (p99 = 240.1 ms) | **112 MB/s (p99 = 221.3 ms)** | **-7.9% p99 tail latency** (full 1GbE wire speed) |
| **4K Rand Read (QD=32×4)** | 107 MB/s (27,351 IOPS, p99 = 8.29 ms) | **108 MB/s (27,520 IOPS, p99 = 5.93 ms)** | **-28.5% p99 tail latency** (saturates 1GbE at 4K!) |
| **4K Rand Write (QD=32×4)**\* | 18 MB/s (4,717 IOPS, p99 = 51.6 ms) | 9 MB/s (2,409 IOPS, p99 = 81.3 ms) | \*Synchronous FILE_SYNC4 CoW Btrfs tree-log ceiling (OLTP writes belong on 4Kn XFS at 327k IOPS) |
| **8K 70/30 RandRW (QD=32×4)** | 78 / 33 MB/s (14,267 IOPS, 111 MB/s agg.) | **83 / 36 MB/s (15,160 IOPS, 119 MB/s agg.)** | **+7.2% aggregate duplex throughput** |
| **Metadata (1,000 × 4KB files)** | 531.0 create/s · 4,164.5 stat/s · 1,711.9 unlink/s | **516.6 create/s · 4,250.5 stat/s · 1,725.1 unlink/s** | +2.1% stat throughput; zero Ganesha config warnings |

---

### F. Remote `PigeonCoop` High-Velocity MQTT → PostgreSQL 18.7 `COPY` CTD Firehose

Driven remotely from the x86_64 `MuleBox` across `16` concurrent authenticated `pigeoneer-<node_id>` edge publishers sending authentic JSON `core.CTDPayload` wide events (`~300 B` each) over TCP `:1883` for `15s` per tier:

| Config Profile & Target Rate | Published Events | Committed in telemetric_ledger | Sustained COPY Commit Rate | Delivery % | pigeoncoop RSS |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Baseline (batch=2000, flush=100ms) — 4,000 ev/s** | 60,000 | 60,000 | 4,000.3 rows/s | **100.00%** | 24.2 MiB |
| **Baseline (batch=2000, flush=100ms) — 8,000 ev/s** | 119,999 | 119,999 | 7,999.4 rows/s | **100.00%** | 25.6 MiB |
| **Baseline (batch=2000, flush=100ms) — 16,000 ev/s** | 239,991 | 239,991 | 15,998.3 rows/s | **100.00%** | 26.4 MiB |
| **Tuned (batch=4000, flush=50ms, q=131k) — 8,000 ev/s** | 119,998 | 119,998 | 7,999.9 rows/s | **100.00%** | 24.2 MiB |
| **Tuned (batch=4000, flush=50ms, q=131k) — 16,000 ev/s** | 239,997 | 239,997 | 15,999.8 rows/s | **100.00%** | 27.1 MiB |
| **Tuned (batch=4000, flush=50ms, q=131k) — 24,000 ev/s *(Zero-Drop Ceiling)*** | 359,974 | **359,974** | **23,915.4 rows/s** | **100.00%** | **37.3 MiB** |
| **Tuned — 32,000 ev/s *(Oversubscribed)*** | 480,000 | 472,846 | 23,524.7 rows/s | 98.51% | 89.8 MiB |
| **Tuned — 40,000 ev/s *(Oversubscribed)*** | 599,943 | 467,867 | 23,048.8 rows/s | 77.99% | 95.9 MiB |

* **Steady-State Self-Observation Footprint:** Idle `pigeoncoop` (`self_observe=true` polling `corepvt_ultrarisc`, `net-eth0`, and `coop-ingest` every `5s`) consumes **`7.4 MiB` RSS** (`8.2 MiB` peak). Under sustained **`~1.44 million rows/minute`** (`24k ev/s`) firehose ingestion, RSS remains **`37.3 MiB`** with zero dropped batches, and gracefully enforces bounded backpressure (`< 96 MiB` RSS) even under `187k ev/s` unthrottled bursts.

---

### G. Combined "Triple-Play" Contention, Layer-4 QoS Proof & 1 Hz Thermal/Voltage Characterization

Simultaneously ran **PostgreSQL 18.7 OLTP (`Scale 1000`, `15 GB`, `c=32`, TPC-B RW)** + **NFS-Ganesha 4.3 Bulk `1M` Streaming** + **`PigeonCoop` `8,000 ev/s` CTD Firehose** from the x86_64 `MuleBox`:

| Scenario | PG18 Scale 1000 OLTP (c=32) | NFS-Ganesha Bulk (1M) | PigeonCoop Firehose (8k ev/s) | Bottleneck & Architectural Insight |
| :--- | :--- | :--- | :--- | :--- |
| **Standalone Baselines** | 7,190.8 TPS (4.45 ms) | 112 MB/s R / 111 MB/s W | 8,000 ev/s (100.0%) | Individual subsystem ceilings |
| **Duplex Triple-Play — Unshaped (60s)** | 447.9 TPS (71.44 ms) | 93 MB/s R + 94 MB/s W (187 MB/s duplex) | 7,606 ev/s | Full 1GbE duplex saturation queues 80B SQL packets behind 1 MiB NFS bursts |
| **Duplex Triple-Play — tc htb + fq_codel (60s)** | **544.0 TPS (58.82 ms)** | 93 MB/s R + 94 MB/s W (187 MB/s duplex) | **8,000.0 ev/s (99.85%)** | **+21.5% OLTP TPS, -17.7% latency**, 0 VIP drops (513k pkts); remaining queue sits upstream in the 2.5GbE→1GbE switch ingress buffer |
| **Egress Triple-Play — tc htb + fq_codel (30s, NFS Read)** | **3,246.0 TPS (9.86 ms)** | **107 MB/s Read** | **7,999.9 ev/s (100.00%, 239,999/239,999)** | **Proves Titan egress QoS:** 7.25× higher OLTP TPS & 7.25× lower latency while NFS holds 96% 1GbE line rate |

* **1 Hz Hardware Thermal & Voltage Telemetry (`60s` Full Duplex Triple-Play Soak):**
  * **SoC Die Temperature (`corepvt_ultrarisc`, 11 sensors):** `39.37 °C` start -> `40.94 °C` mean -> **`42.46 °C` peak** (`41.10 °C` 11-sensor mean peak, `~38 °C` thermal margin below throttling).
  * **Dual NVMe Composite Temperatures:** Both `WD_BLACK SN850X` drives stayed at **`29.85–30.85 °C`** (`+1.0 °C` delta under sustained contention).
  * **Dual-Cluster Core Voltage Rails:** `Cluster0 = 831–854 mV` | `Cluster1 = 833–855 mV` (`~22 mV` load-line stability across peak load `5.98`).
  * **Upgrade Path Note:** NVMe utilization during Triple-Play was `< 5%` of `nvme0n1`'s `6.0 GB/s` capacity and CPU load averaged `~75%`—proving the single onboard `1GbE` NIC is the sole bottleneck under heavy simultaneous duplex NFS + OLTP workloads. Adding a `10GbE` PCIe NIC (`BrakerBox-Titan:DecaNIC`) or `2.5/5GbE` USB adapter directly unlocks the remaining `~5.8 GB/s` of PCIe Gen4 ×4 storage headroom.

---

### H. Cold-Reboot Persistence & Day-1 ORT Verification
* **Pass-2 Idempotency (`brakerrak verify`):** Converged with **`50 [SKIP]` markers**, unchanged XFS UUID, and unchanged PostgreSQL `system_identifier`.
* **Cold-Reboot Cycle:** Verified **`64 s`** UEFI -> Linux -> full service ready time with all 6 core units active (`postgresql@18-main`, `nfs-ganesha`, `pigeoncoop`, `brakerbox-titan-net-tune`, `rvdk-thp-tune`, `ssh`).
* **Post-Reboot Day-1 ORT (`brakerrak ort --stage day1-post-forge`):** **`12/12 [PASS]`** (`ORT-01`..`ORT-06` + `ORT-D1_NVME_4KN=4096` + `ORT-D1_NVME_XFS_MOUNT` + `ORT-D1_POSTGRES_ACTIVE` + `ORT-D1_POSTGRES_IO_URING` + `ORT-D1_VM_HUGEPAGES=4428/on` + `ORT-D1_NFS_ACTIVE`; quiescent idle die `37.16 °C`, NVMe `29.45 °C`).

---

## 5. Installation & Reproducibility

*See [BrakerRak README](https://github.com/drewv-labs/brakerrak) for full installation instructions and [CarrierPigeons README](https://github.com/drewv-labs/carrierpigeons) for `PigeonCoop` deployment details.*

### Quickstart Bootstrap
```bash
# 1. Provision & verify full BrakerBox-Titan:BlackDrive stack (Dual-LVM 4Kn + PG 18.7 io_uring + NFS-Ganesha;
#    --no-mqtt reserves TCP :1883 cleanly for PigeonCoop's embedded pure-Go MQTT broker)
curl -fsSL https://brakerrak.dev/forge.sh | sudo bash -s -- \
  --role brakerbox --nvme-dev /dev/nvme0n1 --no-mqtt --nfs-ganesha

# 2. Configure /etc/brakerrak/node.env (e.g. LAB_SUBNET) and validate Pass-2 idempotency + Day-1 ORT
sudo brakerrak verify --role brakerbox --nvme-dev /dev/nvme0n1 --no-mqtt --nfs-ganesha

# 3. Reproduce the 50M-row PostgreSQL 18.7 io_uring cold-cache showdown
sudo brakerrak bench seed --rows 50000000 --workers 8
sudo brakerrak bench showdown --iterations 3 --concurrencies 16,32,64 \
  --sync-zero-baseline --io-workers 6 --work-mem 64MB --nvme-dev /dev/nvme0n1 --randomize-order --analyze
```

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-Titan:BlackDrive Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-titan"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="nvme"
ADMIN_USER="ubuntu"
LAB_SUBNET=""
RVDK_TUNE_PROFILE="data"
PIGEON_ROLE="pigeoncoop+pigeoneer"

# Tier 0 Dedicated PCIe Gen4 x4 4Kn Payload NVMe (Dual-LVM: 45% PG XFS / 30% NFS Btrfs / 25% Reserve)
NVME_DEV="/dev/nvme0n1"
MOUNT_POINT="/mnt/nvme_pgdata"
NFS_MOUNT_POINT="/mnt/nfs_vault"
VG_NAME="vg_braker"
LV_NAME="lv_pgdata"
FS_LABEL="PGDATA_NVME"
NFS_LV_NAME="lv_nfsvault"
NFS_FS_LABEL="NFS_VAULT"

# BlackDrive 1-2 NVMe Edge Profile (No External USB/SATA RAID Arrays)
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'

# Services (ENABLE_MQTT_BROKER=false lets PigeonCoop embedded pure-Go MQTT own :1883 directly)
ENABLE_POSTGRES="true"
ENABLE_MQTT_BROKER="false"
MQTT_PORT="1883"
ENABLE_NFS_SERVER="true"
NFS_BACKEND="ganesha"
```

#### 2. `/etc/postgresql/18/main/conf.d/99-z-brakerbox-titan-blackdrive.conf`
```ini
# DREW-V Labs // BrakerBox-Titan:BlackDrive PostgreSQL 18.7 io_uring Tuning
# Target: Milk-V Titan (8x UR-CP100 4-Wide OoO @ 2.0GHz, 32GB RAM, 4Kn SN850X)
max_connections = 250
max_worker_processes = 16
max_parallel_workers = 8
max_parallel_workers_per_gather = 4
max_parallel_maintenance_workers = 4

shared_buffers = 8GB
huge_pages = on
huge_page_size = 2MB
effective_cache_size = 24GB
work_mem = 64MB
maintenance_work_mem = 2GB

io_method = io_uring
io_workers = 6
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
*(Reserve exact `Sv48` 2MB HugePages via `vm.nr_hugepages = 4428` and `vm.hugetlb_shm_group = <postgres_gid>` in `/etc/sysctl.d/90-rvdk-pg18-hugepages.conf`.)*

#### 3. `/etc/ganesha/ganesha.conf`
```conf
# DREW-V Labs // BrakerBox-Titan:BlackDrive Tuned NFS-Ganesha 4.3 (FSAL_VFS)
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
    Path = "/mnt/nfs_vault";
    Pseudo = "/mnt/nfs_vault";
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

#### 4. `/etc/pigeoncoop/pigeoncoop.toml`
```toml
# DREW-V Labs // BrakerBox-Titan:BlackDrive PigeonCoop Unified CTD Hub
mesh_name      = "titan-blackdrive"
node_id        = "brakerbox-titan"
tags           = ["coop", "databroker", "brakerbox", "blackdrive", "riscv64", "ultrarisc-dp1000"]
self_observe   = true
poll_interval  = "5s"
spool_capacity = 10000

[mqtt]
mode          = "embedded"
listen        = "0.0.0.0:1883"
url           = "tcp://127.0.0.1:1883"
username      = "coop_admin"
password      = "<generate-strong-admin-secret>"
edge_username = "edge_pigeon"
edge_password = "<generate-strong-edge-secret>"

[database]
url       = "postgres://ctd_ingestor:<generate-strong-ingest-secret>@127.0.0.1:5432/pigeons_ctd"
max_conns = 32
min_conns = 8

[ingest]
queue_size     = 131072
batch_size     = 4000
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

#### 5. Kernel, NVMe Queue & Layer-4 `tc` Network QoS Persistence
```ini
# /etc/sysctl.d/96-brakerbox-titan-blackdrive.conf (pair with tcp_bbr in /etc/modules-load.d/)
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
# /etc/udev/rules.d/60-brakerbox-nvme-tune.rules
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/read_ahead_kb}="256", ATTR{queue/add_random}="0"
```

```bash
#!/usr/bin/env bash
# /usr/local/sbin/brakerbox-titan-net-tune.sh (invoked by brakerbox-titan-net-tune.service)
set -euo pipefail

NIC="$(ip -o -4 route show to default 2>/dev/null | awk '{print $5; exit}' || true)"
if [[ -z "$NIC" ]]; then
    for cand in eth0 end0 enp1s0; do
        [[ -d "/sys/class/net/${cand}" ]] && { NIC="$cand"; break; }
    done
fi
[[ -n "$NIC" && -d "/sys/class/net/${NIC}" ]] || exit 1

for _ in $(seq 1 15); do
    [[ "$(cat "/sys/class/net/${NIC}/operstate" 2>/dev/null || true)" == "up" ]] && break
    sleep 1
done

ethtool -G "$NIC" rx 1024 tx 1024 2>/dev/null || true
ethtool -C "$NIC" rx-usecs 32 tx-usecs 128 2>/dev/null || true

NIC_IRQ="$(awk -v nic="$NIC" '$NF == nic { sub(/:$/, "", $1); print $1; exit }' /proc/interrupts || true)"
[[ -n "$NIC_IRQ" && -w "/proc/irq/${NIC_IRQ}/smp_affinity_list" ]] && echo "7" > "/proc/irq/${NIC_IRQ}/smp_affinity_list" 2>/dev/null || true

for q in /sys/class/net/"$NIC"/queues/rx-*; do
    [[ -w "${q}/rps_cpus" ]] && echo "fe" > "${q}/rps_cpus" 2>/dev/null || true
    [[ -w "${q}/rps_flow_cnt" ]] && echo "32768" > "${q}/rps_flow_cnt" 2>/dev/null || true
done

modprobe sch_htb sch_fq_codel cls_flower 2>/dev/null || true
tc qdisc del dev "$NIC" root 2>/dev/null || true
tc qdisc add dev "$NIC" root handle 1: htb default 30 r2q 2500
tc class add dev "$NIC" parent 1: classid 1:1 htb rate 960mbit ceil 960mbit burst 128k cburst 128k
tc class add dev "$NIC" parent 1:1 classid 1:10 htb rate 450mbit ceil 960mbit prio 0 burst 128k cburst 128k
tc qdisc add dev "$NIC" parent 1:10 handle 10: fq_codel target 2ms interval 20ms quantum 1514 ecn
tc class add dev "$NIC" parent 1:1 classid 1:20 htb rate 450mbit ceil 960mbit prio 2 burst 128k cburst 128k
tc qdisc add dev "$NIC" parent 1:20 handle 20: fq_codel target 5ms interval 50ms quantum 1514 ecn
tc class add dev "$NIC" parent 1:1 classid 1:30 htb rate 60mbit ceil 960mbit prio 1 burst 64k cburst 64k
tc qdisc add dev "$NIC" parent 1:30 handle 30: fq_codel target 5ms interval 50ms ecn

tc filter add dev "$NIC" protocol ip   parent 1: prio 10 flower ip_proto tcp src_port 5432 flowid 1:10
tc filter add dev "$NIC" protocol ip   parent 1: prio 11 flower ip_proto tcp src_port 1883 flowid 1:10
tc filter add dev "$NIC" protocol ip   parent 1: prio 12 flower ip_proto tcp src_port 22   flowid 1:10
tc filter add dev "$NIC" protocol ip   parent 1: prio 20 flower ip_proto tcp src_port 2049 flowid 1:20
tc filter add dev "$NIC" protocol ipv6 parent 1: prio 30 flower ip_proto tcp src_port 5432 flowid 1:10
tc filter add dev "$NIC" protocol ipv6 parent 1: prio 31 flower ip_proto tcp src_port 1883 flowid 1:10
tc filter add dev "$NIC" protocol ipv6 parent 1: prio 32 flower ip_proto tcp src_port 22   flowid 1:10
tc filter add dev "$NIC" protocol ipv6 parent 1: prio 40 flower ip_proto tcp src_port 2049 flowid 1:20
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
