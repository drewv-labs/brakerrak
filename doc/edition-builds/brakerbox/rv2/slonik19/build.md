<div align="center">

# BrakerBox-RV2:Slonik19

*Hyper-Tuned Pure PostgreSQL 19.0 `io_uring` Race-Car Edge Database Build for Orange Pi RV2 (`SpacemiT K1 / Ky X1`) + 1TB WD_BLACK SN7100 (`4Kn` Single-LV XFS)*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-RV2:Slonik19`** as a bare-metal, pure-PostgreSQL 19.0 (`19.0-2.pgdg+1`, compiled with `-O3 -march=rv64gcv_zba_zbb_zbc_zbs`, `--with-liburing --with-lz4 --with-zstd --with-libnuma`) Race-Car edge database appliance built around the **[Orange Pi RV2](http://www.orangepi.org/html/hardWare/computerAndMicrocontrollers/details/Orange-Pi-RV2.html)** (`SpacemiT K1 / Ky X1`, 8× 2-Wide In-Order `X60` harts @ `1.6 GHz`, `8 GB` LPDDR4X) running Debian 13 Trixie off microSD (`mmcblk0`) paired with a dedicated M.2 **`1 TB WD_BLACK SN7100`** payload SSD formatted as a native **`4Kn` (`4096`-byte) Single-LV XFS** volume (`vg_braker/lv_pgdata`, `85%VG = 791.78 GiB` + `15%VG = 139.73 GiB` elastic reserve). Any secondary M.2 `Hailo-8 / 8L` NPU installed on the board is kept **strictly masked and unbound**.

Within the `BrakerRak` Build Editions taxonomy, **`Slonik19`** (invoked via `sudo brakerrak --role brakerbox --tune slonik` or `--tune slonik19`) strips out NFS-Ganesha, `rpcbind`, Mosquitto, `PigeonCoop`, `Btrfs`, IMG GPU (`pvrsrvkm`), HailoRT, wireless/BT/audio/camera stacks, PG 18 leftovers, and build toolchains — dedicating **100% of CPU harts, `Sv39` HugePages, Dual-Cluster L2 caches, 3-way IRQ lanes, `x1_emac` 1GbE budget, and `4Kn` NVMe `io_uring` bandwidth exclusively to PostgreSQL 19.0 mixed OLTP + streaming `COPY` ETL + parallel HTAP/OLAP pipelines**.

Every hardware, kernel, storage, network, database, and Race-Car trim layer is compiled and converged idempotently (`17/17 [SKIP]` standalone; zero Pass-2 drift) in [brakerbox-rv2-slonik19.sh](../../../../../src/deeptune/brakerbox-rv2-slonik19.sh):
* **PG 19.0 `io_combine_limit = 1MB` (`io_max_combine_limit = 1MB`) Breakthrough:** Stepping `io_combine_limit` from Slonik18's `512kB` ceiling up to PG 19.0's `1MB` (`128 × 8kB`) halved userspace `io_uring` SQE/CQE submissions and XFS extent-lock transitions on the in-order `X60` cores, cutting `50M`-row cold Seq Scan **`-3.1%` vs. `512kB`** and driving **`io_uring + O_DIRECT` (`eic=32`) to an all-time RV2 record `18,446.75 ms` P50 (`min 18,233.3 ms`, `548.6–556.1 MiB/s`, `0.47–0.48 IPC`, `-5.6%` faster than `Slonik18` and `-30.9%` faster than `RV2:BlackDrive`)** even with PG 19.0 `data_checksums = on`!
* **Direct `Sv39` `2 MB` HugePages Proof (`1,638` exact → `1,696 × 2 MB` = `3.31 GiB`) + `3 GB` `shared_buffers`:** Backing `shared_buffers = 3GB` with exact `Sv39` `2 MB` HugePages boosted remote `Scale 250` Cold RW **`+6.7%`**, Warm `c=32` RW **`+9.1%`**, and Warm `c=16` RO **`+10.6%`** while cutting **`dTLB-load-misses` `-18.0%` per transaction** (`276.4M → 250.7M` at `+10.6%` higher TPS) and keeping **`~4.0 GiB` free OS RAM**.
* **PG 19.0 Dynamic AIO Pool & Parallel Autovacuum:** Replaced PG 18's removed `io_workers` GUC with PG 19.0's auto-scaling **`io_min_workers = 2` / `io_max_workers = 4`** (empirically beating `2/8`, `4/6`, and `6/8` on 8-hart in-order `X60` when toggling to `worker` mode) and enabled PG 19.0's new **`autovacuum_max_parallel_workers = 2`** + **`vacuum_buffer_usage_limit = 8MB`**, slashing multi-index autovacuum storms **`-11.3%` to `-15.8%`** (`15.09 s → 12.71 s`) without starving foreground OLTP.
* **Balanced PG 19.0 `bgwriter` (`100ms / 250 / 2.5`) + Zero-Spill HTAP `work_mem = 32MB` + `lz4` `64MB` WAL:** Ablating `bgwriter` under warm full-buffer 3-lane saturation proved `100ms / 250 / 2.5` cuts background write traffic **`-55.7%`** vs. Slonik18's `25ms / 600 / 4.0` (`69,509 → 30,776` pages) while keeping **zero (`0`) foreground dirty eviction writes**, lifting concurrent `COPY` ETL **`+8.7%`** (`500k` rows, `+25.6%` vs. `Slonik18`) and OLTP **`+4.1%`** (`587.9 TPS`, `+18.5%` vs. `Slonik18`). Meanwhile `work_mem = 32MB` + `hash_mem_multiplier = 2.0` eliminated **`1.31 GiB`** of HTAP HashAgg temp spills (`-100%`), and `wal_compression = lz4` + `wal_buffers = 64MB` beat `zstd` by **`+16.4%`** post-checkpoint TPS with **`3.91×`** WAL reduction vs. `off`.
* **Massive OLTP & Compiler Gains (`-O3 -march=rv64gcv_zba_zbb_zbc_zbs`):** Beat `Slonik18` across every single `Scale 100 / 250 / 500` OLTP concurrency tier (`c=1` RO **`+55.5%`**, `S100 c=8` RW **`+15.0%`**, post-reboot `S100 c=16` **`1,265.2 RW / 9,818.5 RO TPS` [`1.630 ms`]**, `S250 c=64` RO **`7,778.0 TPS` [`+26.3%`]**, `50M`-row B-Tree index **`108 s` [`463.0k keys/s`, `-16.9%` vs. `Slonik18`]**).
* **Pure `fq_codel` + `GRO=off` + 3-Way Dual-Cluster IRQ Isolation + `812 MiB` Race-Car Footprint:** `GRO=off` + `fq_codel` + `IRQ 7` + intra-Cluster-1 `RPS=60` (`CPUs 5–6`) + `RFS=32768` delivered **`0.128 ms` LAN RTT**, **`888.4 Mbps` 1s RX (`+29.8%` vs. `GRO=on`)**, **`1,537.2 Mbps` 4s duplex (`0/0` retrans, `+17.0%` vs. `GRO=on`)**, and **100.0% 3-way IRQ isolation across `363k+` soak interrupts**. Race-Car trim shrank rootfs **`-63.3%`** (`2,215 MiB → 812 MiB`, `342` packages, `7` idle loaded kernel modules, strictly `:22` & `:5432` open, `18.33 s` cold boot, `11/11 [PASS]` Day-1 ORT) and compressed to a hygiene-audited **`217 MiB`** `zstd -19` microSD Golden Image.

*For the complete experimental methodology, all Phase 1 ablations, `pg_stat_io` analysis, and five PG 19.0 root-cause postmortems, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe Topology & 3-Way Dual-Cluster IRQ Map

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | Orange Pi RV2 (`ky x1 orangepi-rv2 board`) — SpacemiT K1 / Ky X1 | 89×56 mm SBC, U-Boot + OpenSBI on 16 MiB QSPI NOR (`mtdblock*` filtered from LVM), Debian 13 Trixie (`Linux 6.6.63-ky riscv64`) |
| **CPU Complex** | 8× SpacemiT `X60` @ `1,600 MHz` (locked `performance`) | 2-Wide In-Order, dual 4-hart clusters (`cpu0–3` Cluster 0 / `512 KiB L2_0`; `cpu4–7` Cluster 1 / `512 KiB L2_1`; no L3/SLC), `Sv39` MMU |
| **ISA / PMU** | `rv64imafdcv_zba_zbb_zbc_zbs_zfh_zkt_sscofpmf_sstc_svinval_svnapot_svpbmt` | RVA22 + 256-bit RVV 1.0 + hardware `riscv-pmu-sbi` (`cycles`, `instructions`, `L1d`, `dTLB` active) |
| **System Memory** | `8 GB` LPDDR4X (`7,836 MiB` / `8,024,488 kB` usable, `0` swap) | `2 GiB DMA32` + `6 GiB Normal`; **`3,392 MiB` (`1,696 × 2 MB` `Sv39` HugePages)** locked to PG 19.0; **`4,007 MiB` available** |
| **OS Boot Media** | `64 GB` SDR104 microSD (`mmcblk0p1`, `ext4`, `rvdk_sd_root`) | `noatime,nodiratime` (RVDK `data=ordered,commit=5`), `none / rq_affinity=2 / add_random=0 / ra=512 KiB`, `64M` journald; **`812 MiB` clean rootfs** |
| **Tier 0 Payload (`0001:01:00.0`)** | **`1 TB WD_BLACK SN7100`** (`15b7:5045`, FW `7615M0WD`, `nvme0n1`) | PCIe Gen2 ×2 (`5.0 GT/s ×2`), `64 MiB` HMB, `MDTS=7` (`512 KiB`), native **`4Kn` (`4096 B` LBA)**, `APST=0 / PS=0`, `none` (`+38.3%` 8K randread IOPS vs `mq-deadline`) `/ rq_affinity=2 / add_random=0 / ra=256 KiB` |
| **Single-LV Storage** | `vg_braker` (`931.51 GiB`) → **`lv_pgdata` (`791.78 GiB = 85%VG` `4Kn` XFS)** | `/mnt/nvme_pgdata` (`noatime,nodiratime,attr2,inode64,logbufs=8,logbsize=256k,sunit=64,swidth=512,noquota`) + `139.73 GiB` (`15%VG`) elastic reserve |
| **Secondary M.2 (`0002:01:00.0`)** | Optional `Hailo-8 / 8L` M.2 NPU (`1e60:2864`) | **Strictly inactive:** unbound, `hailo_pci`/`hailo1x_pci` blacklisted with `/bin/false`, HailoRT purged |
| **PostgreSQL 19.0** | `PostgreSQL 19.0 (Debian 19.0-2.pgdg+1)` | Compiled with `-O3 -march=rv64gcv_zba_zbb_zbc_zbs`, linked to `liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`, `libnuma`; `data_checksums = on`; `pg_test_timing = 75.24 ns/loop` (`99.9949% <= 127 ns`) |
| **Primary NIC (`end0`)** | Onboard 1GbE `x1_emac` (`cac80000.ethernet`, 32-bit DMA) | `1000Mb/s` Full, `cubic` + **`fq_codel target 2ms interval 20ms ecn`**, `GRO=off`, `8 MiB` TCP, `IRQ 87 → CPU 7`, `RPS=60 (CPUs 5–6)`, `RFS=32768` |
| **Hardware Telemetry** | `cluster0_thermal`, `cluster1_thermal`, `nvme smart-log` | Quiescent `31.7 / 32.1 °C` SoC, `23 °C` NVMe; 60 s 3-lane soak `51.0 / 52.0 °C` peak SoC, `SN7100 24 °C` composite / `31 °C` S1 |

### 3-Way Dual-Cluster IRQ & Core Isolation Map (Verified Across `363,033` Soak Interrupts & Cold Reboot)

| SpacemiT X60 Cluster & Hart | Dedicated Role | Live 60 s Mixed-Soak / Post-Reboot IRQ Verification |
| :--- | :--- | :--- |
| **Cluster 0 — `CPU 0`** | **NVMe PCI-MSI (`nvme0q0..q8`)** + PG Compute | **`158,123` `nvme0q` IRQs on `CPU 0`** (`0` on CPUs 1–7); `62,020` post-reboot (`0` leaks) |
| **Cluster 0 — `CPUs 1–3`** | **Zero-IRQ Pure PostgreSQL 19.0 Compute Harts** | **`0` storage or NIC IRQs**; shares `512 KiB L2_0` with NVMe completions |
| **Cluster 1 — `CPU 4`** | **SDR104 microSD (`mmc0`, `IRQ 102`) + `xhci-hcd`** + PG Compute | **`685` `mmc0` IRQs on `CPU 4`** (`4,039` post-reboot); strictly separated from `end0` & RPS |
| **Cluster 1 — `CPUs 5–6`** | **Intra-Cluster-1 `x1_emac` RPS (`0x60`)** + PG Parallel Workers | Shares `512 KiB L2_1` with `CPU 7` for zero cross-cluster `do_csum` / `swiotlb` bounce |
| **Cluster 1 — `CPU 7`** | **1GbE `end0` Hardirq (`PLIC IRQ 87`) + NAPI Softirq** | **`204,225` `end0` IRQs on `CPU 7`** (`189,648` post-reboot; left free by `gather = 6`) |

---

## 3. Five-Layer `BrakerBox-RV2:Slonik19` Tuning Stack

All five layers are compiled and converged idempotently by [brakerbox-rv2-slonik19.sh](../../../../../src/deeptune/brakerbox-rv2-slonik19.sh):

1. **Cross-Edition Hygiene, Race-Car Blacklist & VM / TCP Sysctls (`95-brakerbox-rv2-slonik19-blacklist.conf`, `96-brakerbox-rv2-slonik19.conf`):** Strips stale BlaiseBox, BlackDrive, Ganesha, Slonik18, and PG 18 units/configs; blacklists and enforces `/bin/false` on `hailo_pci`, `hailo1x_pci`, and `pvrsrvkm` (plus blacklists `btrfs`, WiFi/BT, ALSA, camera) and unbinds `0x1e60` PCI functions live; applies `cubic`, `fq_codel`, `8 MiB` TCP buffers, `rps_sock_flow_entries = 32768`, and byte-bounded VM writeback (`32 MiB / 128 MiB`, `vfs_cache_pressure = 50`, `min_free_kbytes = 65536`, `swappiness = 1`).
2. **Dual-Media Storage Udev Rule, SN7100 `APST=0/PS0`, microSD Endurance & QSPI Guard (`60-brakerbox-rv2-slonik19-storage.rules`):** Sets `none / rq_affinity=2 / add_random=0` strictly before `read_ahead_kb=256` (`nvme*`) and `512` (`mmcblk*`) for Linux `6.12+` forward safety; disables SN7100 APST & locks `PS0` (`-d /dev/zero </dev/null`); enforces microSD `noatime,nodiratime` (preserving RVDK `data=ordered,commit=5`); filters `/dev/mtdblock*` in `/etc/lvm/lvm.conf`; caps `systemd-journald` at `64M`.
3. **Pure-PG 19.0 `io_uring` Drop-In (`99-z-brakerbox-rv2-slonik19.conf`), `Sv39` HugePages & VIP QoS:** Converges `shared_buffers = 3GB`, `huge_pages = on` backed by exact `1,696 × 2 MB` HugePages (`1,638` exact `+ ceil(3%) + 8` in `90-rvdk-pg19-hugepages.conf`, with automatic compaction fallback), `effective_cache_size = 6GB`, `work_mem = 32MB`, `hash_mem_multiplier = 2.0`, `maintenance_work_mem = 512MB`, `io_method = io_uring`, `io_min_workers = 2`, `io_max_workers = 4`, `io_max_concurrency = 64`, `effective_io_concurrency = 64`, `maintenance_io_concurrency = 32`, `io_combine_limit = 1MB`, `io_max_combine_limit = 1MB`, `max_parallel_workers_per_gather = 6`, `wal_compression = lz4`, `wal_buffers = 64MB`, `bgwriter_delay = 100ms`, `bgwriter_lru_maxpages = 250`, `bgwriter_lru_multiplier = 2.5`, PG 19.0 parallel pipeline autovacuum (`autovacuum_max_workers = 4`, `autovacuum_max_parallel_workers = 2`, `30s`, `cost_limit = 1000`, `0.05 / 0.02`, `vacuum_buffer_usage_limit = 8MB`), `jit = off`, and VIP cgroup QoS (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`, `LimitNOFILE=1048576`).
4. **Race-Car Appliance Trim (`812 MiB` Rootfs, `342` Packages):** Purges HailoRT, `pigeoncoop`, NFS-Ganesha, `rpcbind`, Mosquitto, PG 18, `btrfs-progs`, `fio`, `iperf3`, Ceph/Gluster libs, `binutils*`, build toolchain, and all PG 19 source-build `*-dev` headers; strips docs, manpages, non-EN locales, factory media, stale SD PG cluster, and non-RV2 firmware (strictly preserving `/usr/lib/firmware/esos.elf` and `/var/lib/rvdk/pgdg-riscv64/19/debs`); enforces `01-brakerbox-nodoc`; masks 21 unused units/timers while ensuring `lvm2-monitor`, `fstrim.timer`, and `logrotate.timer` remain active.
5. **Boot-Persistent 3-Way Dual-Cluster Tune (`brakerbox-rv2-slonik19-tune.service`):** Ordered strictly `After=network-online.target multi-user.target spacemit-k1-irq-affinity.service` to lock `1.6 GHz performance`, unbind Hailo `0x1e60`, apply SN7100 `APST=0/PS0` + block queues, pin `nvme0q → CPU 0`, `mmc0/xhci-hcd → CPU 4`, and `end0 → CPU 7`, disable `GRO`, set intra-Cluster-1 `rps_cpus=60` (`CPUs 5–6`) + `RFS=32768`, and install pure `fq_codel target 2ms interval 20ms ecn`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-28` Characterization Log)

> **Testbed & Methodology Note:** Local storage and `50M`-row (`11 GB`) cold-cache showdowns ran directly on bare-metal `Orange Pi RV2` (`Linux 6.6.63-ky riscv64`, `8 GB` LPDDR4X, microSD + `1 TB WD_BLACK SN7100` native `4Kn` Single-LV XFS). All remote LAN, OLTP (`pgbench -M prepared`), `COPY` ETL, and 60 s 3-lane mixed-pipeline loads were driven over switched 1GbE from an external bare-metal RISC-V **`Milk-V Titan V1.2`** (`UltraRISC UR-DP1000`, 8× OoO @ `2.0 GHz`, `64 GiB` DDR4 ECC). All 54 cold-cache showdown passes (`seed = 20261228`) were aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`).

### A. Subsystem Ceilings & Quantitative Delta vs. `Slonik18` (PG 18.7) & Stock PG 19.0

| Subsystem & Workload | Stock PG 19.0 / `Slonik18` Reference | **`BrakerBox-RV2:Slonik19` Verified** | Net Gain |
| :--- | :--- | :--- | :--- |
| **1GbE LAN Ping RTT (`min / avg / max / mdev`)** | `0.130 ms` (`GRO=on`) / `0.137 ms` (`Slonik18`) | **`0.103 / 0.128 / 0.239 / 0.027 ms`** | **`-6.6%` vs. `Slonik18` (`-25%` jitter)** |
| **1GbE `iperf3` (`1s RX` · `4s Bidir AGG`)** | `684.5` · `1,314.1 Mbps` (`GRO=on`) | **`888.4 Mbps` · `1,537.2 Mbps` (`0/0` retrans)** | **`+29.8%` 1s RX · `+17.0%` 4s Bidir** |
| **SN7100 `8K` RandRead (`mq-deadline` vs. `none`)** | `239.4 MiB/s` (`30,647 IOPS`, `2.44 ms` p99) | **`331.0 MiB/s` (`42,373 IOPS`, `1.60 ms` p99)** | **`+38.3%` IOPS · `-34.4%` p99** |
| **`pgbench -i -s 250` (`3.8 GB`) Init Time** | `232.92 s` (`Slonik18`) | **`188.01 s`** (PK build `38.68 s`) | **`-19.3%` faster DB init** |
| **`50M`-Row Seed (`11 GB` `LOGGED`) / B-Tree Index** | `627 s` total / `130 s` index (`Slonik18`) | **`629 s` total / `108 s` index (`463.0k/s`)** | **`-16.9%` faster index (`2.17×` vs `BlackDrive`)** |
| **`50M`-Row Cold Seq Scan (Buf `io_uring` / `O_DIRECT`)** | `21,751.7 ms` / `19,538.4 ms` (`Slonik18`) | **`20,572.1 ms` (`494.7 MiB/s`) / `18,446.8 ms` (`548.6 MiB/s`)** | **`-5.4%` buf / `-5.6%` `O_DIRECT` (`-30.9%` vs `BlackDrive`)** |
| **`50M`-Row Cold Bitmap Scan (`io_uring`, `eic=64`)** | `30,909.0 ms` (`Slonik18`) | **`29,005.6 ms` (`274.0 MiB/s`, `1.73×` vs `sync 0`)** | **`-6.2%` faster scattered bitmap** |
| **`Sv39` HugePages Proof (`S250 c=16` RO `off` vs. `on`)** | `5,761.2 TPS` (`276.4M` dTLB misses, `off`) | **`6,369.6 TPS` (`250.7M` dTLB misses, `1,696` HP)** | **`+10.6%` RO TPS · `-18.0%` dTLB/txn** |
| **Post-CKPT `S250 c=32` RW (`zstd` vs. `lz4 + 64MB`)** | `937.3 TPS (34.14 ms)` (`zstd`) | **`1,091.5 TPS (29.32 ms)` (`lz4`, `64MB`, `3.91×` WAL cut)** | **`+16.4%` TPS vs. `zstd`** |
| **Remote `S100 c=16` Post-Reboot OLTP (`RW / RO`)** | `1,205.2 / 9,277.8 TPS` (`Slonik18`) | **`1,265.2 RW (12.65 ms) / 9,818.5 RO (1.630 ms)`** | **`+5.0%` RW · `+5.8%` RO** |
| **Remote `COPY` ETL (`4s` Indexed / `COPY TO STDOUT`)** | `102,884 / 105,484 rows/s` (`Slonik18`) | **`110,048 rows/s` (`+7.0%`) / `117,663 rows/s` (`+11.5%`)** | Faster ETL ingest & export over 1GbE |
| **PG 19.0 Parallel Autovacuum Storm (`par=0` vs. `2/4`)** | `15.09 s` (`autovacuum_max_parallel_workers=0`) | **`12.71 s` (`par=2, 16MB`) / `11.71 s` (`par=4`)** | **`-15.8%` to `-22.4%` faster index vacuum** |
| **60 s 3-Lane Mixed Soak (`COPY` / `OLTP` / Evictions)** | `398k` rows / `496.3 TPS` (`Slonik18`) | **`500k` rows (`+25.6%`) / `587.9 TPS` (`+18.5%`) / `0` fg evict** | **Zero foreground dirty-eviction stalls** |

### B. Canonical 54-Pass `50M`-Row (`11 GB`) Cold-Cache `io_method` + `O_DIRECT` Showdown (PyArrow P50)
*(Executed against `brakerrak.brakerrak_io_torture` [`1,351,353` heap blocks, `seed = 20261228`, `shared_buffers = 3GB`, `work_mem = 64MB`, `io_combine_limit = 1MB`, `gather_workers = 6`, `io_min/max_workers = 2:4`, `0/54` errors, `lossy_heap_blocks = 0`].)*

| Workload (`50M` Rows, Cold Cache) | `io_method` & Mode | EIC | `N` | P50 Exec (ms) | Stddev (ms) | NVMe Read (MiB/s) | I/O Wait (ms) | HW IPC | Ctx Switches | L1d Misses | dTLB Misses | Peak °C | Speedup vs. `sync(0)` |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| **Parallel Seq Scan (`1,351,353` blks)** | `sync` (kernel readahead) | `0` | `3` | `22,763.44` | `269.2` | `448.8` | `29,998.0` | `0.40` | `18,832` | `365.6M` | `2,168.7M` | `43.0` | `1.00×` |
| **Parallel Seq Scan** | `sync` (`posix_fadvise`) | `32` | `3` | `22,200.87` | `246.3` | `460.0` | `30,964.5` | `0.41` | `35,331` | `331.6M` | `2,203.6M` | `43.0` | `1.03×` |
| **Parallel Seq Scan** | `sync` (`posix_fadvise`) | `64` | `3` | `22,127.92` | `535.1` | `461.5` | `31,206.9` | `0.42` | `35,052` | `340.9M` | `2,001.7M` | `43.0` | `1.03×` |
| **Parallel Seq Scan** | `worker` (`min=2, max=4`) | `32` | `3` | `21,232.84` | `170.3` | `480.3` | `668.8` | `0.40` | `49,013` | `344.9M` | `2,110.4M` | `43.0` | `1.07×` |
| **Parallel Seq Scan** | `worker` (`min=2, max=4`) | `64` | `3` | `21,271.81` | `292.1` | `479.3` | `678.3` | `0.40` | `49,287` | `340.0M` | `2,028.4M` | `44.0` | `1.07×` |
| **Parallel Seq Scan** | **`io_uring` (buffered, #1 Buf)** | **`32`** | **`3`** | **`20,572.12`** | `348.2` | **`494.7`** | **`606.3`** | `0.40` | `50,197` | `336.9M` | `2,091.4M` | `44.0` | **`1.11×`** *(beats `worker` `-3.1%`)* |
| **Parallel Seq Scan** | `io_uring` (buffered, Default) | `64` | `3` | `21,014.99` | `282.4` | `484.7` | `620.9` | `0.40` | `51,426` | `347.4M` | `1,953.8M` | `45.0` | `1.08×` *(`-3.4%` vs `Slonik18`)* |
| **Parallel Seq Scan** | **`io_uring + O_DIRECT` (#1 ALL)** | **`32`** | **`3`** | **`18,446.75`** *(min `18,233`)* | `256.0` | **`548.6`** *(peak `556.1`)* | **`457.2`** | **`0.47`** | **`9,737`** | **`315.0M`** | `1,979.3M` | `45.0` | **`1.23×`** *(`-81.1%` ctx-sw, `+17.5%` IPC)* |
| **Parallel Seq Scan** | `io_uring + O_DIRECT` | `64` | `3` | `18,596.64` | **`114.6`** | `543.7` | `474.4` | **`0.47`** | **`9,364`** | **`315.0M`** | `1,973.1M` | `44.0` | `1.22×` |
| **Bitmap Heap Scan (`991,799` blks)** | `sync` (strict blocking) | `0` | `3` | `50,188.10` | `451.0` | `187.5` | `32,027.1` | `0.27` | `216,336` | `248.9M` | `240.7M` | `34.0` | `1.00×` |
| **Bitmap Heap Scan** | `sync` (`posix_fadvise`) | `32` | `3` | `52,375.42` | **`122.7`** | `145.8` | `14,549.1` | `0.29` | `25,391` | `305.3M` | `299.2M` | `35.0` | `0.96×` |
| **Bitmap Heap Scan** | `sync` (`posix_fadvise`) | `64` | `3` | `52,368.63` | `609.9` | `145.9` | `14,517.7` | `0.29` | `26,211` | `302.6M` | `284.6M` | `34.0` | `0.96×` |
| **Bitmap Heap Scan** | `worker` (`min=2, max=4`) | `32` | `3` | `26,070.85` | `185.9` | `289.0` | `4,830.1` | `0.25` | `597,651` | `353.9M` | `322.8M` | `39.0` | `1.93×` |
| **Bitmap Heap Scan** | **`worker` (`min=2, max=4`, #1 BM)** | **`64`** | **`3`** | **`25,525.72`** | `255.4` | **`295.0`** | `5,386.8` | `0.25` | `579,687` | `346.6M` | `323.5M` | `38.0` | **`1.97×`** *(`2.05×` vs `sync 64`)* |
| **Bitmap Heap Scan** | `io_uring` (buffered) | `32` | `3` | `29,699.05` | `212.8` | `271.3` | `785.8` | `0.26` | `795,096` | `356.9M` | `334.9M` | `38.0` | `1.69×` |
| **Bitmap Heap Scan** | **`io_uring` (buffered, Default)** | **`64`** | **`3`** | **`29,005.59`** | `1,993.0` | **`274.0`** | **`749.1`** | `0.27` | `818,340` | `369.6M` | `344.9M` | `39.0` | **`1.73×`** *(`-6.2%` vs `Slonik18`)* |
| **Bitmap Heap Scan** | `io_uring + O_DIRECT` | `32` | `3` | `39,644.03` | `210.7` | `191.8` | `1,103.4` | `0.27` | `23,110` | `231.9M` | `272.6M` | `35.0` | `1.27×` |
| **Bitmap Heap Scan** | `io_uring + O_DIRECT` | `64` | `3` | `38,569.32` | `266.7` | `197.1` | `1,048.3` | **`0.28`** | **`22,476`** | **`229.6M`** | **`276.1M`** | **`35.0`** | `1.30×` *(`-97.3%` ctx, `-37.9%` L1d)* |

### C. Remote & Local OLTP Concurrency Sweeps (`pgbench -M prepared`, `Milk-V Titan` → `RV2:Slonik19`)

| Clients (`-c`) | `Scale 100` (`1.5 GB`, in-RAM) `RW / RO` | `Scale 250` (`3.8 GB`, ~1.25× SB) `RW / RO` | `Scale 500` (`7.5 GB`, 2.5× SB) `RW / RO` |
| ---: | :--- | :--- | :--- |
| **1** | **`194.2 / 1,505.6 TPS`** *(`+14.8% / +55.5%` vs `Slonik18`)* | — | — |
| **8** | **`1,183.0 / 7,829.3 TPS`** *(`+15.0% / +6.0%`)* | **`1,095.9 / 6,749.3 TPS`** *(`+9.5% / +28.8%`)* | **`989.8 / 5,133.1 TPS`** |
| **16** | **`1,268.0`** *(post-reboot `1,265.2`)* / **`9,754.0`** *(post-reboot **`9,818.5`**, `1.630 ms`)* | **`1,204.8 / 6,998.5 TPS`** *(`+6.7% / +21.1%`)* | **`1,151.0 / 6,195.1 TPS`** *(`+7.2%` RW)* |
| **32** | **`1,275.8 RW (25.08 ms) / 9,192.7 RO`** | **`1,215.3 RW (26.33 ms) / 7,535.1 RO`** *(`+27.1%` RO)* | **`1,166.0 RW (27.45 ms, 91.4% ret.) / 6,207.0 RO`** |
| **64** | `1,251.2 RW / 9,221.8 RO` | `1,189.3 RW` / **`7,778.0 RO (+26.3%)`** | **`1,168.1 RW / 6,196.0 RO`** |
| **16 (Local)** | **`1,403.7 RW (11.40 ms) / 10,142.6 RO (1.577 ms)`** *(Simple-Update `-N`: `2,232.1` local / `1,848.6` LAN)* | — | — |

### D. Cold-Reboot Persistence, Day-1 ORT & Golden Image Summary
* **Cold Reboot (`sudo systemctl reboot`):** **`18.328 s`** (`4.467 s` kernel + `13.860 s` userspace; `multi-user.target` `9.079 s`), `running` (`0` failed units), `esos.elf` loaded (`103,196 B`), Hailo-8 strictly unbound, `7` idle loaded kernel modules, strictly `:22` & `:5432` open, **`812 MiB` clean rootfs (`342` packages)**, all 22 PG 19.0 GUCs + `1,696` `Sv39` HugePages + 3-way IRQ + `APST=0/PS0` persisted, standalone `brakerbox-rv2-slonik19.sh apply` verified **`17/17 [SKIP]`**.
* **Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`):** **`11/11 [PASS]`** (`ORT-06_KERNEL_BUS_HEALTH = 0`, `ORT-D1_NVME_4KN = 4096`, `ORT-D1_NVME_XFS_MOUNT = mounted (xfs)`, `ORT-D1_POSTGRES_ACTIVE = active`, `ORT-D1_POSTGRES_IO_URING = io_uring`, `ORT-D1_VM_HUGEPAGES = vm.nr_hugepages=1696, huge_pages_status=on`; quiescent idle `31.7 / 32.1 °C` at locked `1600.0 MHz`).
* **Golden Appliance Image:** `drewvlabs-brakerbox-rv2-slonik19-debian-13-riscv64.img.zst` — **`217 MiB`** (`zstd -19 -T0`, `2,868 MiB` raw [`16,722` files, `232,378 / 724,480` 4K blocks + `+1536 MiB` headroom + `zerofree`], `7.59%` ratio, `[BRAKERRAK:AUDIT:OK]`, SHA-256 `766aafe48316914116ca5acfcf6a9e63dee0e3e1ddb83369ec8c974fd9750aa2`).

---

## 5. Installation & Deployment

### Option A — Flash the Pre-Built Race-Car Golden Image (microSD)
```bash
# 1. Flash the verified 217 MiB microSD Golden Image
brakerrak flash rv2-slonik19 sd <disk> --from-staging --ssh-key auto

# 2. Insert the microSD card into Orange Pi RV2 alongside a dedicated M.2 NVMe
#    (any secondary Hailo-8/8L M.2 NPU stays strictly inactive), connect 1GbE (end0),
#    and power on. Default user: braker (password: raktime! -> change immediately with passwd).

# 3. Activate the dedicated M.2 NVMe (4Kn Single-LV vg_braker/lv_pgdata 85%VG XFS +
#    fresh PostgreSQL 19.0 io_uring cluster with 3GB Sv39 HugePages & LAN pg_hba):
sudo brakerrak init-payload

# 4. Validate live edition status and Day-1 Operational Readiness Test (11/11 [PASS]):
sudo brakerrak deeptune --role brakerbox --tune slonik status
sudo brakerrak ort --stage day1-post-forge
```

### Option B — Converge an Existing Orange Pi RV2 Debian Node from Scratch
```bash
# 1. Provision & converge the complete BrakerBox-RV2:Slonik19 Race-Car build
sudo brakerrak --role brakerbox --tune slonik --nvme-dev /dev/nvme0n1

# 2. Verify Pass-2 idempotency, reboot persistence & Day-1 ORT (11/11 [PASS])
sudo brakerrak --role brakerbox --tune slonik --no-apt-update
sudo systemctl reboot
sudo brakerrak deeptune --role brakerbox --tune slonik status
sudo brakerrak ort --stage day1-post-forge
```

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-RV2:Slonik19 Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-rv2"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="nvme"
NVME_DEV="/dev/nvme0n1"
ADMIN_USER="braker"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="data"
BRAKERRAK_EDITION="slonik19"

# Pure PostgreSQL 19.0 Single-LV Edge Database Profile (NFS/MQTT/PigeonCoop disabled)
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="true"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="false"
```

#### 2. `/etc/sysctl.d/96-brakerbox-rv2-slonik19.conf`
```ini
# DREW-V Labs // BrakerBox-RV2:Slonik19 Pure-PG19 Kernel VM & Network Tuning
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

#### 3. `/etc/postgresql/19/main/conf.d/99-z-brakerbox-rv2-slonik19.conf`
```ini
# DREW-V Labs // BrakerBox-RV2:Slonik19 Pure-PostgreSQL 19.0 io_uring Mixed-Pipeline Tuning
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
io_min_workers = 2
io_max_workers = 4
io_max_concurrency = 64
effective_io_concurrency = 64
maintenance_io_concurrency = 32
io_combine_limit = 1MB
io_max_combine_limit = 1MB
track_io_timing = on

wal_compression = lz4
wal_buffers = 64MB
wal_writer_delay = 20ms
wal_writer_flush_after = 1MB
min_wal_size = 2GB
max_wal_size = 8GB
checkpoint_timeout = 15min
checkpoint_completion_target = 0.9

bgwriter_delay = 100ms
bgwriter_lru_maxpages = 250
bgwriter_lru_multiplier = 2.5

autovacuum_max_workers = 4
autovacuum_max_parallel_workers = 2
autovacuum_naptime = 30s
autovacuum_vacuum_cost_limit = 1000
autovacuum_vacuum_cost_delay = 2ms
autovacuum_vacuum_scale_factor = 0.05
autovacuum_analyze_scale_factor = 0.02
vacuum_buffer_usage_limit = 8MB

random_page_cost = 1.1
seq_page_cost = 1.0
default_statistics_target = 200
jit = off
```

#### 4. `/etc/udev/rules.d/60-brakerbox-rv2-slonik19-storage.rules`
```udev
# DREW-V Labs // BrakerBox-RV2:Slonik19 Dual-Media Storage Queue Tuning
# Order matters on Linux 6.12+: add_random precedes read_ahead_kb.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
```

---

<div align="center">

𓃰 [DREW-V LABS](https://github.com/drewv-labs) // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
