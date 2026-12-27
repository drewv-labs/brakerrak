<div align="center">

# BrakerBox-VF2:BlackDrive

*Hyper-Tuned StarFive VisionFive 2 (JH7110) + 1TB WD_BLACK SN770 (`4Kn` NVMe) Edge Data Broker Build*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-VF2:BlackDrive`** as a compact, deterministic 1U RISC-V edge data broker and relational benchmark node built around the **[StarFive VisionFive 2 v1.3B](https://www.starfivetech.com/en/site/boards)** (`StarFive JH7110`, 4× 2-Wide In-Order `SiFive U74-MC` harts @ `1.5 GHz`, `8GB` LPDDR4) running off microSD and paired with a dedicated underside M.2 **`1TB WD_BLACK SN770`** NVMe payload formatted in native **`4Kn` (`4096`-byte)** sectors.

Running **PostgreSQL 18.7 `io_uring`**, userspace **NFS-Ganesha V15.13**, and **`PigeonCoop`** (embedded pure-Go MQTT v3.1.1 → PostgreSQL CTD ingestor), `BrakerBox-VF2:BlackDrive` serves as the canonical **4-Hart 2-Wide In-Order (`InO`)** reference broker against the 8-Hart 4-Wide Out-of-Order **`BrakerBox-Titan:BiDrive`** and 8-Hart In-Order **`BrakerBox-RV2:BlackDrive`**.

Every layer of `BrakerBox-VF2:BlackDrive` is tuned directly against JH7110's silicon constraints (`2 MiB` shared L2, PCIe Gen2 ×1 `4.0 Gb/s` link, PLDA MSI-X controller, DRAM-less `32 MiB` HMB SSD, and `Linux 6.12.5-starfive` `cubic` + `pfifo_fast`):
* **PostgreSQL 18.7 `io_uring` + SN770 HMB Unlock:** Pairs native `4Kn` Dual-LVM (`ext4` `/mnt/nvme_pgdata` + `Btrfs zstd:1` `/mnt/nfs_vault`), exact `Sv39` `2 MB` HugePages (`vm.nr_hugepages = 1155`, `huge_pages = on`), `effective_io_concurrency = 16` (DRAM-less `32 MiB` HMB sweet spot), and `io_combine_limit = 256kB` (`io_max_combine_limit = 512kB`). Delivers **`1.88×`** cold-cache Bitmap Heap Scan speedup buffered (`46.92 s` vs. `88.38 s` `sync eic=0`) and **`2.42×`** with `O_DIRECT` (`36.44 s`, **`-97.8%` context switches**), while lifting remote LAN `pgbench` Scale 100 peak RW **`+19.2%`** (`1,933.8 TPS` @ `4.14 ms`, `-58.0%` latency) and `c=1` Select-Only **`+80.4%`** (`2,565.9 TPS` @ `0.390 ms`).
* **JH7110 PLDA PCIe1 NVMe MSI-X & APST Hardening:** Disables SN770 APST (`-f 0x0c -v 0`), locks active Power State 0 (`-f 0x02 -v 0`), sets `/sys/block/nvme0n1/queue/io_timeout = 3000 ms`, retains `rq_affinity = 1` (single `2 MiB` L2) and stock `MRRS = 512 B` (reverting `4096 B` after measuring `-17.5%` 4K `psync` regression), and enforces Linux `6.12` `add_random`-before-`read_ahead_kb` ordering (`nvme=256 KiB`, `mmcblk=512 KiB`).
* **3-Way SiFive PLIC IRQ Isolation & `U74`-Optimal `starfive-dwmac` NIC:** Steers `eth0` (`PLIC IRQ 15–17`) → **`CPU 3`** and `dw-mci` microSD (`PLIC IRQ 71, 79`) → **`CPU 2`**, leaving **`CPU 0`** solely for NVMe PCIe1 MSI and **`CPU 1`** uncontended for PostgreSQL / `PigeonCoop`. Combines `1024/1024` rings, `rx-usecs = 50` (hw `49`) / `tx-usecs = 250` / `tx-frames = 16`, `RPS = 0 / XPS = 0`, and L2-aware `2 MiB` CUBIC buffers — cutting LAN ping RTT **`-48.2%`** (`0.390 → 0.202 ms`) and GMAC RX overflows **`-75.5%`**.
* **Warning-Free NFS-Ganesha V15.13 & Page-Cache-Safe Cgroup QoS:** Eliminates Ganesha V15.13 `Nb_Worker` / `Chunks_LWMark` / `CLIENT Protocols` warnings via `/etc/ganesha/ganesha-blackdrive.conf` (`RPC_Ioq_ThrdMax = 256`, `1 MiB` `MaxRead/Write`, `MDCACHE NParts = 17 / 65536`) paired with `Btrfs compress=zstd:1` and `MemoryHigh = 2560M` (`high = 0`, avoiding the `7,844`-stall `1G` reclaim trap) — cutting `1M` write p99 **`-26.7%`** (`455.1 → 333.5 ms`) and boosting metadata `stat` **`+68.3%`** (`2,924 /s`).
* **Zero-Drop `PigeonCoop` CTD Hub & Bloat Stripping:** Batcher tuning (`batch = 2000`, `flush = 50 ms`, `queue = 65536`, `GOMEMLIMIT = 256MiB`, `MemoryHigh = 384M`) lifts zero-drop MQTT→PG18 ingestion **`+33.3%`** (`6,000 → 8,001 rows/s`, peak **`9,057.5 rows/s`**, `33–68 MiB` RSS), achieves **`100.00%` zero-drop delivery** under simultaneous Triple-Play contention (up from `84.09%` Egress / `95.74%` Duplex), and strips `isp-ctrl`, `exim4`, `docker/containerd/registry`, and redundant `pigeoneer.service` (`16%` U74 core `rocm-smi` leak).

*For the full bare-metal experimental methodology, ablation matrices, PyArrow showdown, and seven root-cause postmortems, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe Gen2 ×1 & 3-Way PLIC IRQ Topology

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | StarFive VisionFive 2 v1.3B (`StarFive JH7110`) | OpenSBI + U-Boot SPI flash boot, headless Debian `forky/sid` (`Linux 6.12.5-starfive riscv64`), `multi-user.target` |
| **CPU Complex** | 4× `SiFive U74-MC` @ `1.5 GHz` (locked `performance`) | 2-Wide In-Order, `Sv39` MMU, `rv64imafdc_zba_zbb_zca_zcd_zicntr_zicsr_zifencei_zihpm` |
| **Cache Hierarchy** | `32 KiB L1I + 32 KiB L1D` per hart / **`2 MiB` Shared L2 (`CCACHE`)** | Unified single-LLC across all 4 harts; SBI PMU (`cycles`, `instructions`, `LLC-load-misses`, `context-switches`) |
| **System Memory** | `8 GB` LPDDR4 (`7,890 MiB` usable, `1.5 GiB` CMA; `4 GB` profile supported) | `2,772 MiB` quiescent footprint (`2,310 MiB` pinned in `1,155 × 2 MB` `Sv39` HugePages, `5,117 MiB` available, `0` swap) |
| **OS Boot Media** | `128 GB` microSD (`mmcblk1`, `DW MMC` 50 MHz HS 4-bit) | `mmcblk1p4` `ext4` (`noatime,nodiratime,commit=60`, `sched=none`, `rq_affinity=2`, `ra=512 KiB`) |
| **Tier 0 Payload (PCIe1)** | **`1TB WD_BLACK SN770`** (`15b7:5017`, FW `731100WD`, `nvme0n1`) | Underside M.2 2280 behind PLDA XpressRich-AXI (`0001:00:00.0`), Gen2 ×1 (`5.0 GT/s`, `MaxPayload 128 B`, `MRRS 512 B`), `MDTS=8` (`1024 KiB`), `32 MiB` HMB, native **`4Kn` (`4096 B`)**, `APST=0 / PS=0`, `io_timeout=3000 ms`, `rq_affinity=1`, `ra=256 KiB` |
| **Dual-LVM Storage Layout** | `vg_braker` (`931.51 GiB` on `nvme0n1`) | `lv_pgdata` (`791.78 GiB`, `4Kn ext4`, `/mnt/nvme_pgdata`) + `lv_nfsvault` (`111.78 GiB`, `4Kn Btrfs compress=zstd:1`, `/mnt/nfs_vault`) + `27.95 GiB` VG snapshot/elastic reserve |
| **USB 3.0 Controller (PCIe0)** | VIA `VL805` xHCI (`0000:01:00.0`, Gen2 ×1) | Independent root complex from M.2 NVMe; available for optional external USB JBOD RAID tiers |
| **Primary Network (`eth0`)** | `starfive-dwmac` (`stmmac` + `Motorcomm YT8531` GbE PHY) | `1000Mb/s` Full (`cubic` + `pfifo_fast`), `1024/1024` rings, `rx-usecs=49` / `tx-usecs=250` / `tx-frames=16`, `RPS=0`, `PLIC IRQ 15–17 → CPU 3` |
| **Hardware Telemetry** | `sfctemp` (`hwmon0`) + NVMe SMART (`nvme0n1`) | Idle `34.9 °C` SoC / `25 °C` NVMe; Triple-Play peak `42.1 °C` SoC / `29 °C` NVMe |

### 4-Hart Core Partitioning & 3-Way PLIC IRQ Map

| SiFive U74 Hart | Dedicated Subsystem Role | Pinned IRQ / Affinity Mechanism |
| :--- | :--- | :--- |
| **`CPU 0`** | **NVMe PCIe1 MSI-X Completions (`nvme0q0..q4`)** | PLDA `9c0000000.pcie` PCI-MSI parent funnel (isolated from NIC & microSD IRQs) |
| **`CPU 1`** | **Uncontended PostgreSQL 18.7 & `PigeonCoop` Compute** | Zero peripheral hardirq preemption (`0` NIC / SD / NVMe IRQs) |
| **`CPU 2`** | **microSD (`dw-mci`) Interrupts + Secondary Compute** | `/proc/irq/{71,79}/smp_affinity_list = 2` (`mmcblk1` `rq_affinity = 2`) |
| **`CPU 3`** | **1GbE `eth0` Hardirq + NAPI Softirq** | `/proc/irq/{15,16,17}/smp_affinity_list = 3` (`RPS = 0`, `XPS = 0` for `2 MiB` L2 locality) |

---

## 3. Six-Layer `BrakerBox-VF2:BlackDrive` Tuning Stack

All six layers below are compiled and converged idempotently (`63 [SKIP]` on Pass 2) by [brakerbox-vf2-blackdrive.sh](../../../../../src/deeptune/brakerbox-vf2-blackdrive.sh):

### A. Kernel VM Bounded Writeback, `Sv39` HugePages & L2-Aware TCP (`/etc/sysctl.d/96-brakerbox-vf2-blackdrive.conf`)
* Replaces percentage writeback ratios with deterministic byte bounds (`vm.dirty_background_bytes = 33554432` [`32 MiB`], `vm.dirty_bytes = 134217728` [`128 MiB`], `vm.dirty_writeback_centisecs = 100`, `vm.dirty_expire_centisecs = 500`, `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 65536`, `vm.swappiness = 1`).
* Reserves exact `Sv39` `2 MB` HugePages (`vm.nr_hugepages = 1155` for `8 GB` boards; `600` for `4 GB` boards) lexicographically after `90-rvdk-pg18-hugepages.conf` so RVDK stays `[SKIP]` on Pass 2.
* Caps TCP buffers to `2 MiB` (`tcp_rmem` / `tcp_wmem` max `2097152`, `tcp_limit_output_bytes = 1048576`, `tcp_slow_start_after_idle = 0`) tuned specifically for `Linux 6.12.5-starfive` (`cubic` + `pfifo_fast`) and JH7110's `2 MiB` shared L2 cache.

### B. PostgreSQL 18.7 `io_uring` & VIP Cgroup QoS (`/etc/postgresql/18/main/conf.d/99-z-brakerbox-vf2-blackdrive.conf`)
* **8 GB Profile (`>= 6 GiB` RAM):** `shared_buffers = 2GB`, `huge_pages = on`, `huge_page_size = 2MB`, `effective_cache_size = 5GB`, `work_mem = 32MB`, `maintenance_work_mem = 512MB`. *(4 GB Profile automatically scales to `1GB` / `2GB` / `16MB` / `256MB` with `600` HugePages.)*
* **Async I/O & SN770 HMB Tuning:** `io_method = io_uring` (mandatory on JH7110 — `worker` triggers PLDA multi-queue MSI-X stalls), `io_workers = 3`, `io_max_concurrency = 64`, **`effective_io_concurrency = 16`**, **`maintenance_io_concurrency = 16`**, **`io_combine_limit = 256kB`**, `io_max_combine_limit = 512kB`, `track_io_timing = on`, `jit = off`.
* **Parallelism & WAL:** `max_connections = 150`, `max_worker_processes = 12`, `max_parallel_workers = 4`, `max_parallel_workers_per_gather = 3`, `max_parallel_maintenance_workers = 2`, `wal_compression = zstd`, `wal_buffers = 64MB`, `min_wal_size = 2GB`, `max_wal_size = 16GB`, `bgwriter_delay = 50ms`, `bgwriter_lru_maxpages = 400`, `bgwriter_lru_multiplier = 4.0`.
* **VIP QoS Drop-In (`95-brakerbox-vf2-blackdrive.conf`):** `CPUWeight = 200`, `IOWeight = 500`, `Nice = -5`, `LimitMEMLOCK = infinity`, `LimitNOFILE = 1048576`.

### C. Dual-Media Storage Udev Rule, SN770 APST/Timeout Hardening & `32M` `journald`
* **`/etc/udev/rules.d/61-brakerbox-vf2-blackdrive-storage.rules`:** Configures `nvme[0-9]*n[0-9]*` (`scheduler=none`, `rq_affinity=1`, `io_timeout=3000`, `add_random=0`, **`read_ahead_kb=256` LAST**) and `mmcblk[0-9]*` (`scheduler=none`, `rq_affinity=2`, `add_random=0`, **`read_ahead_kb=512` LAST**) — strictly honoring Linux `6.12` `blk-sysfs` `queue_limits_commit_update()` ordering.
* **SN770 APST=0 & PS=0:** Disables NVMe APST (`-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null`) and locks Power State 0 (`-f 0x02 -v 0`) both live and on boot, while preserving stock PCIe `MRRS = 512 B`.
* **Mounts & Journal:** Remounts microSD `/` with `noatime,nodiratime,commit=60`, remounts `/mnt/nfs_vault` Btrfs with `compress=zstd:1` (boot-persisted without clobbering RVDK's `/etc/fstab`), and caps `systemd-journald` at `32M` (`SyncIntervalSec=30s`).

### D. Warning-Free NFS-Ganesha V15.13 & Page-Cache-Safe Yield QoS
* Leaves `/etc/ganesha/ganesha.conf` intact for RVDK Pass-2 `[SKIP]` harmony, dynamically renders all configured `EXPORT` blocks into `/etc/ganesha/ganesha-blackdrive.conf` (`RPC_Ioq_ThrdMax = 256`, `RPC_Max_Connections = 256`, `MDCACHE NParts = 17 / Entries_HWMark = 65536 / Chunks_HWMark = 1024 / Dir_Chunk = 128`, `1 MiB` `MaxRead/Write/PrefRead/Write`, `Attr_Expiration_Time = 60`, `CLIENT { Protocols = 4; }`), and overrides `nfs-ganesha.service` via `95-brakerbox-vf2-blackdrive.conf` (`CPUWeight = 30`, `IOWeight = 25`, `Nice = 5`, **`MemoryHigh = 2560M`** on 8 GB / `1024M` on 4 GB).

### E. `PigeonCoop` QoS Drop-In & Non-Broker Bloat Daemon Stripping
* Configures `/etc/systemd/system/pigeoncoop.service.d/90-brakerbox-vf2-blackdrive.conf` (`GOMEMLIMIT = 256MiB`, `CPUWeight = 100`, `IOWeight = 100`, `MemoryHigh = 384M`).
* Disables/masks `isp-ctrl.service` (w/ `SIGKILL` reap + `rc*.d` cleanup), `exim4.service`, `docker.service`, `docker.socket`, `containerd.service`, `docker-registry.service`, and disables redundant `pigeoneer.service` when `pigeoncoop.service` (`self_observe = true`) is active.

### F. Boot-Persistent IRQ, NIC, NVMe & Governor Unit (`brakerbox-vf2-blackdrive-tune.service`)
* Runs `/usr/local/sbin/brakerbox-vf2-blackdrive-tune.sh` after `local-fs.target network-online.target systemd-udevd.service` to lock `performance` @ `1.5 GHz`, enforce NVMe `APST=0 / PS=0 / io_timeout=3000 ms`, apply dual-media mounts & sysfs queue order, pin `dw-mci → CPU 2` and `eth0 → CPU 3`, and converge `starfive-dwmac` `1024/1024` rings, `50/250/16` coalescing, `txqueuelen 1000`, and `RPS=0 / XPS=0`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-19` Characterization Log)

> **Testbed & Methodology Note:** All local NVMe `fio-3.39` and cold-cache `50,000,000`-row (`11 GB`) PostgreSQL 18.7 `io_uring` showdowns ran directly on bare-metal `StarFive VisionFive 2 v1.3B` (`Linux 6.12.5-starfive riscv64`, `8 GB` LPDDR4, `128 GB` microSD + `1TB WD_BLACK SN770` `4Kn`). All remote `iperf3`, `pgbench -M prepared`, NFSv4.2 `fio` (`nconnect=4`), `PigeonCoop` MQTT firehose, and Triple-Play contention runs were driven over switched 1GbE from an x86_64 `MuleBox` (`Intel Core i9-9900K`, `32 GB` DDR4, `2.5GbE`).

### A. PostgreSQL 18.7 `50M`-Row (`11 GB`) Cold-Cache `io_method` Showdown (`N = 3`, PyArrow Verified)
*(Seeded `50,000,000` `LOGGED` rows in `18m 00s`: `626 s` 4-worker insert = `79.9k rows/s`, `280 s` B-Tree build = `178.6k keys/s`, `171 s` `VACUUM FREEZE + CHECKPOINT`.)*

| Workload (`50M` Rows, Cold Cache, `N=3`) | `io_method` & Mode | EIC | P50 Exec (ms) | Stddev (ms) | NVMe Read (MiB/s) | HW IPC | Context Switches | Speedup vs. `sync (eic=0)` |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Bitmap Heap Scan (`991k` blks)** | `sync` (strict blocking) | `0` | `88,378.45` | `1,645.54` | `86.7` | `0.57` | `566,092` | `1.00×` |
| **Bitmap Heap Scan (`991k` blks)** | `worker` (`io_workers=3`) | `16` | `318,139.43` | `52,385.48` | `24.3` | `0.58` | `803,353` | `0.28×` *(PLDA MSI-X storm)* |
| **Bitmap Heap Scan (`991k` blks)** | `sync` (`posix_fadvise`) | `16` | `47,746.24` | `419.23` | `158.8` | `0.55` | `22,541` | `1.85×` |
| **Bitmap Heap Scan (`991k` blks)** | **`io_uring` (buffered, default)** | **`16`** | **`46,919.02`** *(min `40.51 s`)* | `3,728.91` | **`161.3`** *(peak `186.2`)* | `0.46` | `997,050` | **`1.88×`** *(**`6.78×`** vs. `worker`)* |
| **Bitmap Heap Scan (`991k` blks)** | **`io_uring + O_DIRECT`** | **`16`** | **`36,444.80`** | **`356.82`** | **`206.7`** | **`0.57`** | **`21,524`** | **`2.42×`** *(**`-97.8%`** ctx-sw!)* |
| **Parallel Seq Scan (`1.35M` blks)** | `sync` (kernel readahead) | `0` | `57,516.35` | `389.23` | `180.2` | `0.60` | `72,273` | `1.00×` |
| **Parallel Seq Scan (`1.35M` blks)** | `worker` (`io_workers=3`) | `16` | `52,328.91` | `878.07` | `198.0` | `0.57` | `104,414` | `1.10×` |
| **Parallel Seq Scan (`1.35M` blks)** | `io_uring` (buffered) | `16` | `56,718.40` | `279.76` | `182.8` | `0.53` | `139,295` | `1.01×` |
| **Parallel Seq Scan (`1.35M` blks)** | **`io_uring + O_DIRECT`** | **`16`** | **`47,241.15`** | **`245.37`** | **`218.9`** | **`0.57`** | **`23,226`** | **`1.22×`** *(**`-83.3%`** ctx-sw)* |

### B. Full-Stack Subsystem Ceilings (Untuned Stock vs. `BrakerBox-VF2:BlackDrive`)

| Subsystem & Workload | Stock Baseline | Tuned `BrakerBox-VF2:BlackDrive` | Verified Gain |
| :--- | :--- | :--- | :--- |
| **NVMe `4Kn ext4` (`fio` `io_uring` vs. `psync`)** | `4K psync`: `36,573 IOPS` (`142.9 MiB/s`) | **`4K io_uring`: `92,800 IOPS` (`362.5 MiB/s`)** · `8K Mix`: `426.5 MiB/s` duplex | **`2.54×` IOPS** (`100%` PCIe Gen2 ×1 saturation) |
| **1GbE `eth0` LAN Ping & GMAC Overflows** | `0.390 ms` avg · `+930` `rx_gmac_overflow` | **`0.202 ms` avg** · `+228` `iperf3` / **`0` Egress Triple-Play** | **`-48.2%` RTT**, **`-75.5%`** overflows, `100% CPU 3` IRQs |
| **Remote `pgbench` Scale 100 `c=1` (RW / RO)** | `220.8 TPS (4.53 ms)` / `1,422.0 TPS (0.703 ms)` | **`364.3 TPS (2.745 ms)` / `2,565.9 TPS (0.390 ms)`** | **`+65.0%` RW / `+80.4%` RO** (`-44.5%` lat) |
| **Remote `pgbench` Scale 100 Peak (`c=8`)** | `1,622.6 RW` (@ `c=16`, `9.86 ms`) / `13,453 RO` (@ `c=8`) | **`1,933.8 RW (4.137 ms)` / `15,936.8 RO (0.502 ms)`** | **`+19.2%` peak RW (`-58.0%` lat) / `+18.5%` RO** |
| **Remote `pgbench` Scale 300 (`~4.5 GB`) `c=16` Warm** | `1,144.0 RW (13.99 ms)` / `10,181.1 RO (1.57 ms)` | **`1,168.4 RW (13.69 ms)` / `11,513.7 RO (1.390 ms)`** | **`+2.1%` RW / `+13.1%` RO** |
| **NFS-Ganesha V15.13 (`1M` W / `1M` R / `stat`)** | `111.8 MiB/s (p99 455.1 ms)` / `112.2 MiB/s` / `1,737 /s` | **`110.0 MiB/s (p99 333.5 ms)` / `112.2 MiB/s` / `2,924 /s`** | **`-26.7%` write p99 / `+68.3%` `stat` / `0` warnings** |
| **`PigeonCoop` Zero-Drop & Peak Commit Ceiling** | `6,001 rows/s` zero-drop · `6,538.6 rows/s` peak | **`8,001.1 rows/s` zero-drop (`100%`) · `9,057.5 rows/s` peak** | **`+33.3%` zero-drop / `+38.5%` peak** (`33–68 MiB` RSS) |
| **Triple-Play Duplex (`45 s`, PG S300 + NFS + Coop)** | `300.1 TPS`, `95.74%` Coop, `100% CPU0` IRQs | **`336.6 TPS (+12.2%)`, `100.00%` Coop, `3-way` IRQs** | **Zero CTD drops**, `sfctemp ≤ 42.0 °C`, NVMe `29 °C` |
| **Triple-Play Egress (`30 s`, PG S300 + NFS R + Coop)** | `254.9 TPS`, `84.09%` Coop, `100% CPU0` IRQs | **`286.9 TPS (+12.6%)`, `100.00%` Coop, `0` GMAC ov** | **`+15.9 pt` CTD recovery (zero drops)** @ `109.1 MiB/s` NFS |
| **Pass-2 Idempotency & Day-1 ORT** | Untuned (`20` services, `pigeoneer` CPU leak) | **`63 [SKIP]` Pass 2**, **`12/12 [PASS]` Day-1 ORT**, `16` services | `34.9 °C` idle SoC, `25 °C` NVMe, `100%` converged |

---

## 5. Installation & Reproducibility

*See the [BrakerRak README](../../../../../README.md) for CLI installation and RVDK PostgreSQL 18.7 catalog details.*

### Quickstart Bootstrap
```bash
# 1. Provision & converge the full BrakerBox-VF2:BlackDrive build
#    (RVDK Day-0 JH7110 BSP + Dual-LVM 4Kn NVMe + PG 18.7 io_uring + NFS-Ganesha + BlackDrive DeepTune)
sudo brakerrak --role brakerbox --tune blackdrive --hostname brakerbox-vf2 --subnet 192.0.2.0/24 --no-mqtt --nfs-ganesha

# 2. Verify Pass-2 idempotency (100% [SKIP] across all layers) and inspect live edition status
sudo brakerrak --role brakerbox --tune blackdrive --hostname brakerbox-vf2 --subnet 192.0.2.0/24 --no-mqtt --nfs-ganesha --no-apt-update
sudo brakerrak deeptune --role brakerbox --tune blackdrive --status

# 3. Capture Day-1 Operational Readiness Test (ORT) & CTD provenance snapshot (12/12 [PASS])
sudo brakerrak ort --stage day1-post-forge

# 4. (Optional) Reproduce the canonical 50M-row cold-cache io_uring showdown
sudo brakerrak bench seed --db brakerrak --rows 50000000 --workers 4
sudo brakerrak bench showdown --db brakerrak --methods sync,worker,io_uring --concurrencies 16 --sync-zero-baseline --iterations 3 --io-workers 3 --work-mem 64MB --require-governor performance --randomize-order --analyze
```
> **Hardware Reboot Note:** StarFive VisionFive 2 v1.3B boards with an active M.2 PCIe payload can stall in OpenSBI/PCIe reset during a software warm `systemctl reboot`. Perform a full power cycle when rebooting bare-metal nodes.

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-VF2:BlackDrive Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-vf2"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="nvme"
NVME_DEV="/dev/nvme0n1"
ADMIN_USER="user"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="data"
BRAKERRAK_EDITION="blackdrive"
PIGEON_ROLE="pigeoncoop"

# Single-NVMe Dual-LVM Data Broker Profile (PostgreSQL 18.7 + NFS-Ganesha + PigeonCoop)
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="true"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="true"
NFS_BACKEND="ganesha"
```

#### 2. `/etc/sysctl.d/96-brakerbox-vf2-blackdrive.conf`
```ini
# DREW-V Labs // BrakerBox-VF2:BlackDrive Kernel VM, HugePages & Network Tuning
vm.dirty_background_bytes = 33554432
vm.dirty_bytes = 134217728
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1

# Exact Sv39 2MB HugePages reservation for PostgreSQL 18.7 shared_buffers (2GB on 8GB VF2)
vm.nr_hugepages = 1155

# L2-cache-aware 1GbE TCP buffers for CUBIC + pfifo_fast (Linux 6.12.5-starfive)
net.core.rmem_max = 2097152
net.core.wmem_max = 2097152
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 131072 2097152
net.ipv4.tcp_wmem = 4096 65536 2097152
net.ipv4.tcp_limit_output_bytes = 1048576
net.ipv4.tcp_slow_start_after_idle = 0
net.core.netdev_budget = 600
net.core.netdev_max_backlog = 4096
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
```

#### 3. `/etc/postgresql/18/main/conf.d/99-z-brakerbox-vf2-blackdrive.conf`
```ini
# DREW-V Labs // BrakerBox-VF2:BlackDrive PostgreSQL 18.7 io_uring Tuning (8 GB Profile)
max_connections = 150
max_worker_processes = 12
max_parallel_workers = 4
max_parallel_workers_per_gather = 3
max_parallel_maintenance_workers = 2

shared_buffers = 2GB
huge_pages = on
huge_page_size = 2MB
effective_cache_size = 5GB
work_mem = 32MB
maintenance_work_mem = 512MB

io_method = io_uring
io_workers = 3
io_max_concurrency = 64
effective_io_concurrency = 16
maintenance_io_concurrency = 16
io_combine_limit = 256kB
io_max_combine_limit = 512kB
track_io_timing = on

wal_compression = zstd
wal_buffers = 64MB
wal_writer_delay = 20ms
wal_writer_flush_after = 1MB
min_wal_size = 2GB
max_wal_size = 16GB
checkpoint_timeout = 15min
checkpoint_completion_target = 0.9
bgwriter_delay = 50ms
bgwriter_lru_maxpages = 400
bgwriter_lru_multiplier = 4.0

random_page_cost = 1.1
seq_page_cost = 1.0
default_statistics_target = 200
jit = off
```

#### 4. `/etc/udev/rules.d/61-brakerbox-vf2-blackdrive-storage.rules`
```udev
# DREW-V Labs // BrakerBox-VF2:BlackDrive Dual-Media Storage Queue Tuning
# Order matters on Linux 6.12+: add_random resets read_ahead_kb via queue_limits_commit_update, so read_ahead_kb is strictly LAST.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/io_timeout}="3000", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
```

#### 5. `/etc/ganesha/ganesha-blackdrive.conf` *(managed dynamically from `/etc/ganesha/ganesha.conf`)*
```conf
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    RPC_Ioq_ThrdMax = 256;
    RPC_Max_Connections = 256;
}

NFSV4 {
    Graceless = true;
}

MDCACHE {
    NParts = 17;
    Entries_HWMark = 65536;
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
    MaxRead = 1048576;
    MaxWrite = 1048576;
    PrefRead = 1048576;
    PrefWrite = 1048576;
    Attr_Expiration_Time = 60;
    FSAL { Name = VFS; }
    CLIENT {
        Protocols = 4;
        Clients = 192.0.2.0/24, 127.0.0.1;
        Access_Type = RW;
        Squash = Root_Squash;
    }
}
```

#### 6. Recommended `/etc/pigeons/pigeoncoop.toml` Ingest & Observer Section
```toml
self_observe   = true
poll_interval  = "5s"
spool_capacity = 10000

[database]
max_conns = 24
min_conns = 4

[ingest]
queue_size     = 65536
batch_size     = 2000
flush_interval = "50ms"

[observers]
os  = true
net = true
gpu = false
npu = false
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
