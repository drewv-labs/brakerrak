<div align="center">

# BrakerBox-RV2:Slonik18

*Hyper-Tuned Pure PostgreSQL 18.7 `io_uring` Race-Car Edge Database Build for Orange Pi RV2 (`SpacemiT K1 / Ky X1`) + 1TB WD_BLACK SN7100 (`4Kn` Single-LV XFS)*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-RV2:Slonik18`** as a bare-metal, pure-PostgreSQL 18.7 `io_uring` Race-Car edge database appliance built around the **[Orange Pi RV2](http://www.orangepi.org/html/hardWare/computerAndMicrocontrollers/details/Orange-Pi-RV2.html)** (`SpacemiT K1 / Ky X1`, 8× 2-Wide In-Order `X60` harts @ `1.6 GHz`, `8 GB` LPDDR4X) running Debian 13 Trixie off microSD (`mmcblk0`) paired with a dedicated M.2 **`1 TB WD_BLACK SN7100`** payload SSD formatted as a native **`4Kn` (`4096`-byte) Single-LV XFS** volume (`vg_braker/lv_pgdata`, `85%VG = 791.78 GiB` + `15%VG = 139.73 GiB` elastic reserve). Any secondary M.2 `Hailo-8 / 8L` NPU installed on the board is kept **strictly masked and unbound**.

Within the `BrakerRak` Build Editions taxonomy, **`Slonik18`** (invoked via `sudo brakerrak --role brakerbox --tune slonik18`) strips out NFS-Ganesha, `rpcbind`, Mosquitto, `PigeonCoop`, `Btrfs`, IMG GPU (`pvrsrvkm`), HailoRT, wireless/BT/audio/camera stacks, and build toolchains — dedicating **100% of CPU harts, `Sv39` HugePages, Dual-Cluster L2 caches, 3-way IRQ lanes, `x1_emac` 1GbE budget, and `4Kn` NVMe `io_uring` bandwidth exclusively to PostgreSQL 18.7 mixed OLTP + streaming `COPY` ETL + parallel OLAP pipelines**.

Every hardware, kernel, storage, network, database, and Race-Car trim layer is compiled and converged idempotently (`17/17 [SKIP]` standalone; zero Pass-2 drift) in [brakerbox-rv2-slonik18.sh](../../../../../src/deeptune/brakerbox-rv2-slonik18.sh):
* **Unlocked Pure-PG `3 GB` `shared_buffers` in `Sv39` `2 MB` HugePages (`1,695 × 2 MB` = `3.31 GiB`):** Stripping NFS-Ganesha (`2 GiB`) and `PigeonCoop` frees LPDDR4X to step `shared_buffers` up from `2 GB` → **`3 GB`** (empirical optimum before `3584 MB / 4 GB` regresses), winning **#1 Cold RW** and lifting warm `Scale 250` RO **`+31.0%`** (`4,943.6 → 6,475.3 TPS`, `2.47 ms`) while preserving `~4.0 GiB` free OS memory.
* **SN7100 `MDTS=7` (`512 KiB`) `io_combine_limit` + `gather = 6` + `lz4` WAL (`64 MB` `wal_buffers`):** Matching `io_combine_limit = 512kB` to the SN7100's `MDTS=7` hardware ceiling won **#1 on both `50M`-row Seq Scan (`-5.0%`) and Bitmap Scan**, raising `max_parallel_workers_per_gather = 6` cut cold Seq Scan another **`-16.6%`** while leaving `CPU 7` clear for `end0` (beating `RV2:BlackDrive` by **`-18.2%` buffered / `-26.8%` `O_DIRECT`** and cutting `50M`-row B-Tree index builds **`-44.4%`**), and `wal_compression = lz4` + `wal_buffers = 64MB` lifted post-checkpoint OLTP **`+18.6%` vs. `zstd`** with **`3.72×`** WAL reduction.
* **Mixed-Pipeline `bgwriter` Breakthrough (`25ms / 600 / 4.0`) + Pipeline Autovacuum:** Tuning background writer cadence (`25ms / 600 / 4.0`) and pipeline autovacuum (`4` workers, `30s`, `cost_limit = 1000`) slashed `pg_stat_io` dirty eviction writes **`-98.2%`** for background workers (`98,160 → 1,757`, write stall `-97.8%`) and **`-97.9%`** for client backends (`24,466 → 520`), boosting concurrent `50M`-row OLAP throughput **`+50.0%`** during 60 s 3-lane mixed soaks.
* **SN7100 `APST=0/PS0` + Dual-Media `none` Queues:** Disabling factory SN7100 APST (`PS3/PS4` `3–12 ms` wake spikes) boosted continuous `4K psync` IOPS **`+4.1%`** (`-5.4%` p99), while switching SDR104 microSD to `none / rq_affinity=2 / ra=512K` lifted mixed `4K 70/30` IOPS **`+21.9%`** and slashed tail latency **`-63.7%` R / `-68.8%` W**.
* **Pure `fq_codel` + `GRO=off` + 3-Way Dual-Cluster IRQ Isolation:** Removing `tc htb` (which caused `575` outbound retransmits on pure-PG) in favor of pure **`fq_codel target 2ms interval 20ms ecn`**, `GRO=off`, `8 MiB` CUBIC TCP, `CPU 0` (`NVMe`), `CPU 4` (`mmc0`), `CPU 7` (`end0`), and intra-Cluster-1 **`RPS=60` (`CPUs 5–6`) + `RFS=32768`** delivered **`0.137 ms` LAN RTT**, **`935.0 Mbps` 1s RX**, **`1,268.7 Mbps` 4s duplex (`+37.2%` vs. stock)**, and **100.0% IRQ isolation across `1.20M` soak interrupts**.
* **Race-Car Footprint & `216 MiB` Golden Image:** Trims rootfs **`-45.2%`** (`1.5 GiB → 822 MiB` clean; `94 MiB` smaller than `RV2:BlackDrive`), `347` packages, **`7` idle loaded kernel modules**, **`10` appliance services**, strictly **`:22` & `:5432`** open, **`16.34 s` cold boot**, **`11/11 [PASS]` Day-1 ORT (`0` bus errors)**, and compresses to a hygiene-audited **`216 MiB`** `zstd -19` microSD Golden Image.

*For the complete experimental methodology, all Phase 1 ablations, `pg_stat_io` analysis, and five root-cause postmortems, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe Topology & 3-Way Dual-Cluster IRQ Map

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | Orange Pi RV2 (`ky x1 orangepi-rv2 board`) — SpacemiT K1 / Ky X1 | 89×56 mm SBC, U-Boot + OpenSBI on 16 MiB QSPI NOR (`mtdblock*` filtered from LVM), Debian 13 Trixie (`Linux 6.6.63-ky riscv64`) |
| **CPU Complex** | 8× SpacemiT `X60` @ `1,600 MHz` (locked `performance`) | 2-Wide In-Order, dual 4-hart clusters (`cpu0–3` Cluster 0 / `512 KiB L2_0`; `cpu4–7` Cluster 1 / `512 KiB L2_1`; no L3/SLC), `Sv39` MMU |
| **ISA / PMU** | `rv64imafdcv_zba_zbb_zbc_zbs_zfh_zkt_sscofpmf_sstc_svinval_svnapot_svpbmt` | RVA22 + 256-bit RVV 1.0 + hardware `riscv-pmu-sbi` (`cycles`, `instructions`, `L1d`, `dTLB` active) |
| **System Memory** | `8 GB` LPDDR4X (`7,836 MiB` / `8,024,488 kB` usable, `0` swap) | `2 GiB DMA32` + `6 GiB Normal`; **`3,390 MiB` (`1,695 × 2 MB` `Sv39` HugePages)** locked to PG 18.7; **`4,012 MiB` available** |
| **OS Boot Media** | `64 GB` SDR104 microSD (`mmcblk0p1`, `ext4`, `rvdk_sd_root`) | `noatime,nodiratime` (RVDK `data=ordered,commit=5`), `none / rq_affinity=2 / add_random=0 / ra=512 KiB`, `64M` journald; `822 MiB` clean rootfs |
| **Tier 0 Payload (`0001:01:00.0`)** | **`1 TB WD_BLACK SN7100`** (`15b7:5045`, FW `7615M0WD`, `nvme0n1`) | PCIe Gen2 ×2 (`5.0 GT/s ×2`), `64 MiB` HMB, `MDTS=7` (`512 KiB`), native **`4Kn` (`4096 B` LBA)**, `APST=0 / PS=0`, `none / rq_affinity=2 / add_random=0 / ra=256 KiB` |
| **Single-LV Storage** | `vg_braker` (`931.51 GiB`) → **`lv_pgdata` (`791.78 GiB = 85%VG` `4Kn` XFS)** | `/mnt/nvme_pgdata` (`noatime,nodiratime,attr2,inode64,logbufs=8,logbsize=256k,sunit=64,swidth=512,noquota`) + `139.73 GiB` (`15%VG`) elastic reserve |
| **Secondary M.2 (`0002:01:00.0`)** | Optional `Hailo-8 / 8L` M.2 NPU (`1e60:2864`) | **Strictly inactive:** unbound, `hailo_pci`/`hailo1x_pci` blacklisted with `/bin/false`, HailoRT purged |
| **PostgreSQL 18.7** | `PostgreSQL 18.7 (Debian 18.7-1.pgdg+5)` | Linked to `liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`; `pg_test_timing = 78.59 ns/loop` (`99.998% < 2 µs`) |
| **Primary NIC (`end0`)** | Onboard 1GbE `x1_emac` (`cac80000.ethernet`, 32-bit DMA) | `1000Mb/s` Full, `cubic` + **`fq_codel target 2ms interval 20ms ecn`**, `GRO=off`, `8 MiB` TCP, `IRQ 87 → CPU 7`, `RPS=60 (CPUs 5–6)`, `RFS=32768` |
| **Hardware Telemetry** | `cluster0_thermal`, `cluster1_thermal`, `nvme smart-log` | Quiescent `33.8 / 34.4 °C` SoC, `23 °C` NVMe; 60 s mixed-pipeline soak `50.8 / 51.5 °C` mean (`52 / 53 °C` peak), `SN7100 26 °C` composite / `33 °C` S1 |

### 3-Way Dual-Cluster IRQ & Core Isolation Map (Verified Across `1,195,740` Soak Interrupts)

| SpacemiT X60 Cluster & Hart | Dedicated Role | Live 60 s Mixed-Soak / Post-Boot IRQ Verification |
| :--- | :--- | :--- |
| **Cluster 0 — `CPU 0`** | **NVMe PCI-MSI (`nvme0q0..q8`)** + PG Compute | **`982,200` `nvme0q` IRQs on `CPU 0`** (`0` on CPUs 1–7); `160,235` post-reboot (`0` leaks) |
| **Cluster 0 — `CPUs 1–3`** | **Zero-IRQ Pure PostgreSQL 18.7 Compute Harts** | **`0` storage or NIC IRQs**; shares `512 KiB L2_0` with NVMe completions |
| **Cluster 1 — `CPU 4`** | **SDR104 microSD (`mmc0`, `IRQ 102`) + `xhci-hcd`** + PG Compute | **`3,524` `mmc0` IRQs on `CPU 4`** (`8,012` post-reboot); strictly separated from `end0` & RPS |
| **Cluster 1 — `CPUs 5–6`** | **Intra-Cluster-1 `x1_emac` RPS (`0x60`)** + PG Parallel Workers | Shares `512 KiB L2_1` with `CPU 7` for zero cross-cluster `do_csum` / `swiotlb` bounce |
| **Cluster 1 — `CPU 7`** | **1GbE `end0` Hardirq (`PLIC IRQ 87`) + NAPI Softirq** | **`210,016` `end0` IRQs on `CPU 7`** (`210,889` post-reboot; left free by `gather = 6`) |

---

## 3. Five-Layer `BrakerBox-RV2:Slonik18` Tuning Stack

All five layers are compiled and converged idempotently by [brakerbox-rv2-slonik18.sh](../../../../../src/deeptune/brakerbox-rv2-slonik18.sh):

1. **Cross-Edition Hygiene, Race-Car Blacklist & VM / TCP Sysctls (`95-brakerbox-rv2-slonik18-blacklist.conf`, `96-brakerbox-rv2-slonik18.conf`):** Strips stale BlaiseBox/BlackDrive units and files; blacklists and enforces `/bin/false` on `hailo_pci`, `hailo1x_pci`, and `pvrsrvkm` (plus blacklists `btrfs`, WiFi/BT, ALSA, camera) and unbinds `0x1e60` PCI functions live; applies `cubic`, `fq_codel`, `8 MiB` TCP buffers, `rps_sock_flow_entries = 32768`, and byte-bounded VM writeback (`32 MiB / 128 MiB`, `vfs_cache_pressure = 50`, `min_free_kbytes = 65536`, `swappiness = 1`).
2. **Dual-Media Storage Udev Rule, SN7100 `APST=0/PS0`, microSD Endurance & QSPI Guard (`60-brakerbox-rv2-slonik18-storage.rules`):** Sets `none / rq_affinity=2 / add_random=0` strictly before `read_ahead_kb=256` (`nvme*`) and `512` (`mmcblk*`) for Linux `6.12+` forward safety; disables SN7100 APST & locks `PS0` (`-d /dev/zero </dev/null`); enforces microSD `noatime,nodiratime` (preserving RVDK `data=ordered,commit=5`); filters `/dev/mtdblock*` in `/etc/lvm/lvm.conf`; caps `systemd-journald` at `64M`.
3. **Pure-PG 18.7 `io_uring` Drop-In (`99-z-brakerbox-rv2-slonik18.conf`), `Sv39` HugePages & VIP QoS:** Converges `shared_buffers = 3GB`, `huge_pages = on` backed by exact `1,695 × 2 MB` HugePages (`exact + ceil(3%) + 8`, aligned with RVDK with automatic compaction fallback), `effective_cache_size = 6GB`, `work_mem = 32MB`, `hash_mem_multiplier = 2.0`, `maintenance_work_mem = 512MB`, `io_method = io_uring`, `io_workers = 6`, `io_max_concurrency = 64`, `effective_io_concurrency = 64`, `io_combine_limit = 512kB`, `max_parallel_workers_per_gather = 6`, `wal_compression = lz4`, `wal_buffers = 64MB`, `bgwriter_delay = 25ms`, `bgwriter_lru_maxpages = 600`, `bgwriter_lru_multiplier = 4.0`, pipeline autovacuum (`4` workers, `30s`, `cost_limit = 1000`, `0.05 / 0.02`), `jit = off`, and VIP cgroup QoS (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`).
4. **Race-Car Appliance Trim (`822 MiB` Rootfs, `347` Packages):** Purges HailoRT, `pigeoncoop`, NFS-Ganesha, `rpcbind`, Mosquitto, `btrfs-progs`, `fio`, `iperf3`, Ceph/Gluster libs, `binutils*`, build toolchain, docs, manpages, non-EN locales, factory media, stale SD PG cluster, and non-RV2 firmware (strictly preserving `/usr/lib/firmware/esos.elf`); enforces `01-brakerbox-nodoc`; masks 21 unused units/timers while ensuring `lvm2-monitor`, `fstrim.timer`, and `logrotate.timer` remain active.
5. **Boot-Persistent 3-Way Dual-Cluster Tune (`brakerbox-rv2-slonik18-tune.service`):** Ordered strictly `After=network-online.target multi-user.target spacemit-k1-irq-affinity.service` to lock `1.6 GHz performance`, unbind Hailo `0x1e60`, apply SN7100 `APST=0/PS0` + block queues, pin `nvme0q → CPU 0`, `mmc0/xhci-hcd → CPU 4`, and `end0 → CPU 7`, disable `GRO`, set intra-Cluster-1 `rps_cpus=60` (`CPUs 5–6`) + `RFS=32768`, and install pure `fq_codel target 2ms interval 20ms ecn`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-27` Characterization Log)

> **Testbed & Methodology Note:** Local storage and `50M`-row (`11 GB`) cold-cache showdowns ran directly on bare-metal `Orange Pi RV2` (`Linux 6.6.63-ky riscv64`, `8 GB` LPDDR4X, microSD + `1 TB WD_BLACK SN7100` native `4Kn` Single-LV XFS). All remote LAN, OLTP (`pgbench -M prepared`), `COPY` ETL, and 60 s mixed-pipeline loads were driven over switched 1GbE from an external bare-metal RISC-V **`Milk-V Titan V1.2`** (`UltraRISC UR-DP1000`, 8× OoO @ `2.0 GHz`, `64 GiB` DDR4 ECC). All 54 cold-cache showdown passes (`seed = 20261227`) were aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`).

### A. Subsystem Ceilings: Stock / `BlackDrive` Reference vs. `BrakerBox-RV2:Slonik18`

| Subsystem & Workload | Baseline / `RV2:BlackDrive` Reference | **`BrakerBox-RV2:Slonik18` Verified** | Net Gain |
| :--- | :--- | :--- | :--- |
| **1GbE LAN Ping RTT (`min / avg / max / mdev`)** | `0.152 ms` (`N0` stock) / `0.166 ms` (`N1` HTB) | **`0.076 / 0.137 / 0.244 / 0.036 ms`** | **`-17.5%` vs. HTB (`-9.9%` vs. stock)** |
| **1GbE `iperf3` (`1s RX` · `4s Bidir AGG`)** | `816.3 Mbps` · `924.8 Mbps` (`N0` stock) | **`935.0 Mbps` · `1,268.7 Mbps` (`6/1` retrans)** | **`+14.5%` 1s RX · `+37.2%` 4s Bidir** |
| **SN7100 `4K psync` 2j (`APST=1` vs. `APST=0/PS0`)** | `18,921–19,417 IOPS` (`p99 115–124 µs`, `2.65 ms` spike) | **`19,938–19,987 IOPS` (`p99 111–113 µs`)** | **`+4.1%` IOPS · `-5.4%` p99 (0 wake spikes)** |
| **SDR104 microSD `4K 70/30` (`mq-deadline` vs. `none`)** | `981 R / 416 W IOPS` (`44.3 / 53.2 ms` p99) | **`1,196 R / 506 W IOPS` (`16.06 / 16.58 ms` p99)** | **`+21.9%` IOPS · `-63.7% R / -68.8% W` p99** |
| **`50M`-Row Seed (`11 GB` `LOGGED`, 8w) / B-Tree Index** | `12m 21s` total / `234 s` index (`BlackDrive`) | **`10m 27s` total (`-15.4%`) / `130 s` index (`384.6k/s`)** | **`1.80×` (`-44.4%`) faster B-Tree index build!** |
| **`50M`-Row Cold Seq Scan (Buffered `io_uring` / `O_DIRECT`)** | `26,578 ms` / `26,706 ms` (`BlackDrive`) | **`21,751.7 ms` (`468.8 MiB/s`) / `19,538.4 ms` (`520.0 MiB/s`)** | **`-18.2%` buffered / `-26.8%` `O_DIRECT`!** |
| **Warm `S250` (`3.8 GB`) `c=16` RO (`2 GB` vs. `3 GB` HP)** | `4,943.6 TPS (3.24 ms)` (`2 GB`) | **`6,475.3 TPS (2.47 ms)` (`3 GB` `Sv39` HP)** | **`+31.0%` RO TPS** |
| **Post-CKPT `S250 c=32` RW (`zstd` vs. `lz4 + 64MB`)** | `914.9 TPS (34.98 ms)` (`zstd`) | **`1,166.6 TPS (27.43 ms)` (`lz4`, `64MB` wal_buf)** | **`+27.5%` cumulative (`+18.6%` `lz4` + `+2.9%` `64MB`)** |
| **Remote `COPY` ETL (`8s` Indexed / `4s` Staging / `STDOUT`)** | — | **`174,427 rows/s` (`5.62×`) / `215,348 rows/s` / `105,484 rows/s`** | Sustained multi-stream ETL over 1GbE |
| **60 s Mixed-Pipeline Soak (`pg_stat_io` Eviction Writes)** | `98,160` worker / `24,466` client · `2` OLAP (`33.8 s`) | **`1,757` (`-98.2%`) / `520` (`-97.9%`) · `3` OLAP (`22.5 s`)** | **`+50.0%` OLAP throughput, `-97.8%` write stall!** |

### B. Canonical 54-Pass `50M`-Row (`11 GB`) Cold-Cache `io_method` + `O_DIRECT` Showdown (PyArrow P50)
*(Executed against `brakerrak.brakerrak_io_torture` [`1,351,355` heap blocks, `seed = 20261227`, `shared_buffers = 3GB`, `work_mem = 64MB`, `io_combine_limit = 512kB`, `gather_workers = 6`, `0/54` errors, `lossy_heap_blocks = 0`].)*

| Workload (`50M` Rows, Cold Cache) | `io_method` & Mode | EIC | `N` | P50 Exec (ms) | Stddev (ms) | NVMe Read (MiB/s) | I/O Wait (ms) | HW IPC | Ctx Switches | L1d Misses | dTLB Misses | Peak °C | Speedup vs. `sync(0)` |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Parallel Seq Scan (`1,351,355` blks)** | `sync` (kernel readahead) | `0` | `3` | `22,798.04` | `86.6` | `448.2` | `29,267.5` | `0.40` | `18,473` | `355.9M` | `2,021.7M` | `48.0` | `1.00×` |
| **Parallel Seq Scan** | `sync` (`posix_fadvise`) | `32` | `3` | `22,999.40` | `286.5` | `443.6` | `28,023.5` | `0.40` | `18,460` | `368.8M` | `2,237.8M` | `48.0` | `0.99×` |
| **Parallel Seq Scan** | `sync` (`posix_fadvise`) | `64` | `3` | `23,283.35` | `287.5` | `437.9` | `28,024.6` | `0.40` | `18,618` | `378.6M` | `2,248.1M` | `48.0` | `0.98×` |
| **Parallel Seq Scan** | `worker` (`io_workers=6`) | `32` | `3` | `23,476.32` | `465.0` | `435.7` | `764.0` | `0.41` | `76,559` | `400.2M` | `2,295.9M` | `48.0` | `0.97×` |
| **Parallel Seq Scan** | `worker` (`io_workers=6`) | `64` | `3` | `23,133.58` | `134.7` | `441.8` | `753.1` | `0.41` | `75,931` | `394.3M` | `2,278.3M` | `48.0` | `0.99×` |
| **Parallel Seq Scan** | `io_uring` (buffered) | `32` | `3` | `21,953.31` | `354.7` | `463.2` | `7,504.9` | `0.40` | `52,802` | `384.0M` | `2,280.1M` | `48.0` | `1.04×` |
| **Parallel Seq Scan** | **`io_uring` (buffered, #1 Buf)** | **`64`** | **`3`** | **`21,751.73`** | `146.3` | **`468.8`** | `7,474.4` | `0.40` | `53,780` | `364.5M` | `2,383.6M` | `49.0` | **`1.05×`** *(beats `worker` `-6.0%`)* |
| **Parallel Seq Scan** | **`io_uring + O_DIRECT` (#1 ALL)** | **`32`** | **`3`** | **`19,538.35`** | **`92.5`** | **`520.0`** | `6,553.1` | **`0.46`** | **`10,004`** | **`348.2M`** | `2,278.1M` | `48.0` | **`1.17×`** *(`-81.4%` ctx-sw, `+15%` IPC)* |
| **Parallel Seq Scan** | `io_uring + O_DIRECT` | `64` | `3` | `19,830.81` *(min `19,355`)* | `707.6` | `513.0` *(peak `524.8`)* | `6,727.0` | `0.46` | **`9,824`** | `351.8M` | `2,359.3M` | `48.0` | `1.15×` |
| **Bitmap Heap Scan (`990,863` blks)** | `sync` (strict blocking) | `0` | `3` | `49,685.07` | `420.1` | `190.9` | `30,950.5` | `0.27` | `200,236` | `244.7M` | `251.7M` | `39.0` | `1.00×` |
| **Bitmap Heap Scan** | `sync` (`posix_fadvise`) | `32` | `3` | `54,610.07` | `144.3` | `139.7` | `14,645.3` | `0.29` | `26,275` | `308.5M` | `319.6M` | `39.0` | `0.91×` |
| **Bitmap Heap Scan** | `sync` (`posix_fadvise`) | `64` | `3` | `54,658.34` | `633.5` | `139.7` | `14,783.9` | `0.29` | `26,602` | `309.6M` | `323.5M` | `38.0` | `0.91×` |
| **Bitmap Heap Scan** | `worker` (`io_workers=6`) | `32` | `3` | `24,167.80` | `2,938.7` | `310.6` | `2,119.2` | `0.25` | `710,129` | `377.3M` | `368.6M` | `44.0` | `2.06×` |
| **Bitmap Heap Scan** | **`worker` (`io_workers=6`, #1 BM)** | **`64`** | **`3`** | **`23,827.61`** | `222.1` | **`314.3`** | **`1,900.0`** | `0.24` | `682,422` | `373.3M` | `360.9M` | `43.0` | **`2.09×`** *(`2.29×` vs `sync 64`)* |
| **Bitmap Heap Scan** | `io_uring` (buffered) | `32` | `3` | `32,019.93` | **`56.5`** | `256.8` | `5,887.0` | `0.26` | `760,638` | `356.0M` | `349.1M` | `41.0` | `1.55×` |
| **Bitmap Heap Scan** | **`io_uring` (buffered, Default)** | **`64`** | **`3`** | **`30,908.97`** | `280.2` | **`259.9`** | `5,393.5` | `0.27` | `816,927` | `371.8M` | `360.0M` | `42.0` | **`1.61×`** *(`1.77×` vs `sync 64`)* |
| **Bitmap Heap Scan** | `io_uring + O_DIRECT` | `32` | `3` | `40,756.61` | `339.8` | `186.5` | `5,669.9` | `0.27` | `22,046` | **`234.5M`** | `286.8M` | `39.0` | `1.22×` |
| **Bitmap Heap Scan** | `io_uring + O_DIRECT` | `64` | `3` | `39,733.43` | `314.9` | `191.1` | `5,470.3` | **`0.28`** | **`21,682`** | `239.9M` | **`282.8M`** | **`39.0`** | `1.25×` *(`-97.3%` ctx, `-35.5%` L1d)* |

### C. Remote OLTP Concurrency Sweeps (`pgbench -M prepared`, `Milk-V Titan` → `RV2:Slonik18`)

| Clients (`-c`) | `Scale 100` (`1.5 GB`, in-RAM) `RW / RO` | `Scale 250` (`3.8 GB`, ~1.25× SB) `RW / RO` | `Scale 500` (`7.5 GB`, 2.5× SB) `RW / RO` |
| ---: | :--- | :--- | :--- |
| **1** | `169.2 / 968.3 TPS` | — | — |
| **8** | `1,028.9 / 7,387.9 TPS` | `1,000.8 / 5,239.0 TPS` | `932.3 / 5,093.5 TPS` |
| **16** | `1,188.2` *(post-reboot **`1,205.2`**)* / **`9,277.8 TPS` (`1.725 ms`)** | `1,129.4 / 5,777.4 TPS` | `1,074.1 / 6,030.1 TPS` |
| **32** | `1,210.7 / 9,117.8 TPS` | `1,157.6 / 5,928.0 TPS` | **`1,113.6 RW (28.74 ms, 91.6% ret.) / 6,311.3 RO (5.07 ms)`** |
| **64** | **`1,215.6 RW (52.65 ms)` / `9,046.1 RO`** | **`1,173.9 RW / 6,160.6 RO`** | `1,110.2 / 6,026.9 TPS` |

### D. Cold-Reboot Persistence, Day-1 ORT & Golden Image Summary
* **Cold Reboot (`sudo systemctl reboot`):** **`16.340 s`** (`4.651 s` kernel + `11.689 s` userspace; `multi-user.target` `9.167 s`), `running` (`0` failed units), `esos.elf` loaded, Hailo-8 strictly unbound, `7` idle loaded kernel modules (`9` active), strictly `:22` & `:5432` open, `822 MiB` clean rootfs (`347` packages), all 22 PG 18.7 GUCs + `1,695` `Sv39` HugePages + 3-way IRQ + `APST=0/PS0` persisted.
* **Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`):** **`11/11 [PASS]`** (`ORT-06_KERNEL_BUS_HEALTH = 0`, `ORT-D1_NVME_4KN = 4096`, `ORT-D1_NVME_XFS_MOUNT = xfs`, `ORT-D1_POSTGRES_IO_URING = io_uring`, `ORT-D1_VM_HUGEPAGES = 1695/on`; quiescent idle `33.8 / 34.4 °C` at locked `1600.0 MHz`).
* **Golden Appliance Image:** `drewvlabs-brakerbox-rv2-slonik18-debian-13-riscv64.img.zst` — **`216 MiB`** (`zstd -19 -T0`, `2,867 MiB` raw [`16,499` files, `232,147` 4K blocks + `+1536 MiB` headroom + `zerofree`], `7.54%` ratio, `[BRAKERRAK:AUDIT:OK]`, SHA-256 `02912d32c6a068b595fd1cd59d6483937b3df107b7b9b1dfc220ff58c0c64f11`).

---

## 5. Installation & Deployment

### Option A — Flash the Pre-Built Race-Car Golden Image (microSD)
```bash
# 1. Flash the verified 216 MiB microSD Golden Image
brakerrak flash rv2-slonik18 sd <disk> --from-staging --ssh-key auto

# 2. Insert the microSD card into Orange Pi RV2 alongside a dedicated M.2 NVMe
#    (any secondary Hailo-8/8L M.2 NPU stays strictly inactive), connect 1GbE (end0),
#    and power on. Default user: braker (password: raktime! -> change immediately with passwd).

# 3. Activate the dedicated M.2 NVMe (4Kn Single-LV vg_braker/lv_pgdata 85%VG XFS +
#    fresh PostgreSQL 18.7 io_uring cluster with 3GB Sv39 HugePages & LAN pg_hba):
sudo brakerrak init-payload

# 4. Validate live edition status and Day-1 Operational Readiness Test (11/11 [PASS]):
sudo brakerrak deeptune --role brakerbox --tune slonik18 status
sudo brakerrak ort --stage day1-post-forge
```

### Option B — Converge an Existing Orange Pi RV2 Debian Node from Scratch
```bash
# 1. Provision & converge the complete BrakerBox-RV2:Slonik18 Race-Car build
sudo brakerrak --role brakerbox --tune slonik18 --nvme-dev /dev/nvme0n1

# 2. Verify Pass-2 idempotency, reboot persistence & Day-1 ORT (11/11 [PASS])
sudo brakerrak --role brakerbox --tune slonik18 --no-apt-update
sudo systemctl reboot
sudo brakerrak deeptune --role brakerbox --tune slonik18 status
sudo brakerrak ort --stage day1-post-forge
```

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-RV2:Slonik18 Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-rv2"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="nvme"
NVME_DEV="/dev/nvme0n1"
ADMIN_USER="braker"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="data"
BRAKERRAK_EDITION="slonik18"

# Pure PostgreSQL 18.7 Single-LV Edge Database Profile (NFS/MQTT/PigeonCoop disabled)
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="true"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="false"
```

#### 2. `/etc/sysctl.d/96-brakerbox-rv2-slonik18.conf`
```ini
# DREW-V Labs // BrakerBox-RV2:Slonik18 Pure-PG18 Kernel VM & Network Tuning
net.core.default_qdisc = fq_codel
net.ipv4.tcp_congestion_control = cubic
net.core.rmem_max = 8388608
net.core.wmem_max = 8388608
net.core.rmem_default = 524288
net.core.wmem_default = 524288
net.ipv4.tcp_rmem = 4096 262144 8388608
net.ipv4.tcp_wmem = 4096 262144 8388608
net.core.netdev_max_backlog = 8192
net.core.netdev_budget = 600
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
net.ipv4.tcp_slow_start_after_idle = 0
net.core.rps_sock_flow_entries = 32768
vm.dirty_background_bytes = 33554432
vm.dirty_bytes = 134217728
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1
```

#### 3. `/etc/postgresql/18/main/conf.d/99-z-brakerbox-rv2-slonik18.conf`
```ini
# DREW-V Labs // BrakerBox-RV2:Slonik18 Pure-PostgreSQL 18.7 io_uring Mixed-Pipeline Tuning
max_connections = 200
max_worker_processes = 16
max_parallel_workers = 8
max_parallel_workers_per_gather = 6
max_parallel_maintenance_workers = 4

shared_buffers = 3GB
huge_pages = on
huge_page_size = 2MB
effective_cache_size = 6GB
work_mem = 32MB
hash_mem_multiplier = 2.0
maintenance_work_mem = 512MB

io_method = io_uring
io_workers = 6
io_max_concurrency = 64
effective_io_concurrency = 64
maintenance_io_concurrency = 32
io_combine_limit = 512kB
io_max_combine_limit = 512kB
track_io_timing = on

wal_compression = lz4
wal_buffers = 64MB
wal_writer_delay = 20ms
wal_writer_flush_after = 1MB
min_wal_size = 2GB
max_wal_size = 8GB
checkpoint_timeout = 15min
checkpoint_completion_target = 0.9

bgwriter_delay = 25ms
bgwriter_lru_maxpages = 600
bgwriter_lru_multiplier = 4.0

autovacuum_max_workers = 4
autovacuum_naptime = 30s
autovacuum_vacuum_cost_limit = 1000
autovacuum_vacuum_cost_delay = 2ms
autovacuum_vacuum_scale_factor = 0.05
autovacuum_analyze_scale_factor = 0.02

random_page_cost = 1.1
seq_page_cost = 1.0
default_statistics_target = 200
jit = off
```

#### 4. `/etc/udev/rules.d/60-brakerbox-rv2-slonik18-storage.rules`
```udev
# DREW-V Labs // BrakerBox-RV2:Slonik18 Dual-Media Storage Queue Tuning
# Order matters on Linux 6.12+: add_random precedes read_ahead_kb.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
```

---

<div align="center">

𓃰 [DREW-V LABS](https://github.com/drewv-labs) // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
