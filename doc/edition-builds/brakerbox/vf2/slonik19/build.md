<div align="center">

# BrakerBox-VF2:Slonik19

*Hyper-Tuned Pure PostgreSQL 19.0 `io_uring` Race-Car Edge Database Build for StarFive VisionFive 2 (JH7110) + 1TB WD_BLACK SN770 (`4Kn` Single-LV NVMe)*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-VF2:Slonik19`** as the flagship bare-metal, pure-PostgreSQL 19.0 `io_uring` Race-Car edge database appliance built around the **[StarFive VisionFive 2 v1.3B](https://www.starfivetech.com/en/site/boards)** (`StarFive JH7110`, 4× 2-Wide In-Order `SiFive U74-MC` harts @ `1.5 GHz`, `8 GiB` LPDDR4) booting off microSD and paired with a dedicated underside M.2 **`1 TB WD_BLACK SN770`** NVMe payload formatted as a native **`4Kn` (`4096`-byte) Single-LV** (`vg_braker/lv_pgdata`, `85%VG = 791.78 GiB` `ext4` + `15%VG = 139.73 GiB` elastic reserve — selected automatically because `Linux 6.12.5-starfive` omits `CONFIG_XFS_FS`).

Within the `BrakerRak` Build Editions taxonomy, **`Slonik19`** (invoked via `sudo brakerrak --role brakerbox --tune slonik` or `--tune slonik19`) strips out NFS-Ganesha, `rpcbind`, Mosquitto, `PigeonCoop`, `Btrfs`, legacy PostgreSQL 18, GPU/VPU/ISP/WiFi/BT stacks, containers, and GCC-14/GCC-16 build toolchains — dedicating **100% of CPU harts, `Sv39` HugePages, IRQ lanes, `starfive-dwmac` NIC budget, and `4Kn` NVMe `io_uring` bandwidth exclusively to PostgreSQL 19.0 mixed OLTP + streaming `COPY` ETL + parallel HTAP/OLAP pipelines**.

Every hardware, kernel, network, storage, database, and Race-Car trim layer is compiled and converged idempotently (`62 [SKIP]` on Pass-2 forge; `14/14 [SKIP]` standalone) in [brakerbox-vf2-slonik19.sh](../../../../../src/deeptune/brakerbox-vf2-slonik19.sh):
* **PostgreSQL 19.0 Native Async I/O (`io_uring` + `io_min_workers`/`io_max_workers`) Outperforms `Slonik18` Across Every Cold-Cache Workload:** PostgreSQL 19.0 replaces PG 18's static `io_workers` with auto-scaling `io_min_workers` / `io_max_workers` (`2..4` tuned). Even with auto-scaling workers, `io_method = worker` still triggers JH7110 PLDA PCIe1 lost-MSI storms (`273.99 s` at `worker=3`, `113.84 s` with `19` NVMe timeouts at `worker=2..4`). Switching to **`io_method = io_uring`** with **`io_combine_limit = 256kB`** (`io_max_combine_limit = 512kB`) and **`effective_io_concurrency = 16`** eliminates PLDA MSI timeouts (`0`) and beats `Slonik18` (`PG 18.7`) across the entire 32-pass PyArrow-verified `50M`-row (`11 GB`) cold-cache showdown: buffered `io_uring` Bitmap Heap Scan drops **`-4.8%`** (`46,889 → 44,627 ms`, **`174.0 MiB/s`**, `2.02×` vs. `sync eic=0`, **`6.14×` vs. `worker`**), `io_uring + O_DIRECT (eic=16)` Bitmap hits **`37,722 ms` (`200.0 MiB/s`, `-2.3%` vs. `Slonik18`, `-98.4%` context switches, `-56.0%` LLC misses, `-99.0%` dTLB misses)**, and `io_uring + O_DIRECT (eic=32)` Parallel Seq Scan hits a new VF2 Gen2 ×1 record of **`44,737 ms` (`230.8 MiB/s`, peak `232.8 MiB/s`, `-4.5%` vs. `Slonik18`)**.
* **PostgreSQL 19.0 HTAP & Maintenance Wins (`enable_eager_aggregate`, Parallel Autovacuum, `work_mem = 64MB`):** Preserving PG 19.0's new **`enable_eager_aggregate = on`** accelerates 10M-row analytical join-aggregations **`1.88×`** (`10,752.4 → 5,706.1 ms`, `-46.9%`) on 2-wide in-order `SiFive U74` harts by pushing partial aggregation below the Hash Join. Raising `work_mem = 64MB` eliminates `479.4 MiB` (`61,368` temp blocks) of NVMe sort/hash spill (`47.24 → 31.81 s`, **`1.49×`** faster), while enabling PG 19.0's **`autovacuum_max_parallel_workers = 2`** + **`vacuum_buffer_usage_limit = 16MB`** + `autovacuum_vacuum_cost_limit = 600` accelerates multi-index VACUUM storms **`-5.6%`** (`11,484 → 10,838 ms`).
* **Recalibrated `Sv39` `2 MB` HugePages (`2,192 × 2 MB` for PG 19.0 `4 GB` `shared_buffers`):** Empirically querying `SHOW shared_memory_size_in_huge_pages` revealed PG 19.0 `io_uring` + `64MB` `wal_buffers` + `150` connections + `16` autovacuum worker slots reserves **`2,163`** `2 MB` pages (`+12` pages / `+24 MB` over PG 18.7's `2,151`). Raising `vm.nr_hugepages` to **`2,192`** (`4,384 MiB`) preserves `29` spare HugePages and `>= 3,044 MiB` free OS memory while delivering **`+3.4%` to `+7.2%`** OLTP gains directly from `huge_pages = on` vs. `off` and **`+45.4%`** warm `S300 c=8 RO` / **`+24.2%`** `S300 c=8 RW` over `2 GB`. Includes `_ensure_hugepages()` live `drop_caches + compact_memory` guard.
* **Empirically Re-Verified `wal_compression = lz4`, `32 MiB / 128 MiB` HMB Writeback & 3-Way PLIC IRQ + Pure-SQL NIC (`32/128/8`):** `wal_compression = lz4` beats `zstd` by **`+24.7%` on `S300 c=16 RW`** (`1,137.6 → 1,418.8 TPS`) and **`+20.1%` on `S100 c=16 RW`** (`1,440.7 → 1,730.2 TPS`) while writing **`4.0–5.4×` less WAL** than `off`. SN770 HMB-matched **`32 MiB / 128 MiB`** writeback lifts post-checkpoint `S300 c=16 RW` **`+13.4%`** over stock while keeping `COPY w=4` p99 **`-15.1%`** tighter than `64M/256M`. 3-way PLIC IRQ isolation (`CPU 0` = NVMe MSI-X exclusive, `CPU 1` = zero-IRQ PG19 compute, `CPU 2` = `dw-mci` + `power-controller` + `ttyS0`, `CPU 3` = `eth0`) + `1024/1024` rings + **`32 (hw 31) / 128 / 8`** coalescing + A-B-A verified **`2 MiB` L2-aware TCP** (`busy_poll = 0`) cuts LAN ping RTT **`-56.5%`** (`0.368 → 0.160 ms`), lifts `S100 c=1` **`+75.7%` RO (`2,996.8 TPS`, `0.334 ms`) / `+59.7%` RW (`389.7 TPS`)**, peaks at **`16,910.9 RO / 1,854.6 RW TPS`** (`c=8`), and sustains **`0` GMAC RX overflows** and **`0` NVMe timeouts** across 60 s 3-lane mixed soaks (`36.95–38.64 °C` SoC, `25–26 °C` NVMe).
* **Race-Car Footprint & `234 MiB` Golden Image:** Trims rootfs **`-75.0%`** (`2,761 → 691 MiB` clean), reduces packages **`-32.1%`** (`570 → 387`), leaves strictly **`1` loaded kernel module (`dm_mod`)**, **`10` running headless services**, **`2` open TCP ports (`:22`, `:5432`)**, **`-66.1%`** quiescent CPU cycles vs. `VF2:BlackDrive`, **`11/11 [PASS]` Day-1 ORT**, and compresses to a fail-closed hygiene-audited **`234 MiB`** `zstd -19` microSD Golden Image.

*For the complete experimental methodology, all six controlled ablations, five root-cause postmortems, and raw telemetry logs, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe Gen2 ×1 & 3-Way PLIC IRQ Topology

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | StarFive VisionFive 2 v1.3B (`StarFive JH7110`) | SPI flash OpenSBI + U-Boot, headless Debian `forky/sid` (`Linux 6.12.5-starfive #70SF SMP riscv64`), `multi-user.target` |
| **CPU Complex** | 4× `SiFive U74-MC` @ `1,500 MHz` (locked `performance`) | 2-Wide In-Order, `Sv39` MMU, `rv64imafdc_zba_zbb_zca_zcd_zicntr_zicsr_zifencei_zihpm` |
| **Cache Hierarchy** | `32 KiB L1I + 32 KiB L1D` per hart / **`2 MiB` Shared L2 (`CCACHE`)** | Single unified LLC across all 4 harts; SBI PMU (`cycles`, `instructions`, `LLC-load-misses`, `dTLB-load-misses`, `context-switches`) |
| **System Memory** | `8 GiB` LPDDR4 (`7,890 MiB` usable, `1,536 MiB` CMA; `4 GiB` profile supported) | `4,384 MiB` pinned in **`2,192 × 2 MB`** `Sv39` HugePages (`2,163` PG 19.0 reserved + `29` spare); **`>= 3,044 MiB` free OS memory** (`0` swap) |
| **OS Boot Media** | `128 GB` microSD (`mmcblk1`, GPT `p1` BBL / `p2` FSBL / `p3` `/boot` / `p4` `/`) | `ext4` (`noatime,nodiratime,commit=60`, `sched=none`, `rq_affinity=2`, `add_random=0`, `ra=512 KiB`); **`691 MiB`** clean rootfs (`29 MiB` `/boot`) |
| **Tier 0 Payload (PCIe1)** | **`1 TB WD_BLACK SN770`** (`15b7:5017`, FW `731100WD`, `nvme0n1`) | Underside M.2 2280 behind PLDA XpressRich-AXI (`0001:00:00.0`), Gen2 ×1 (`5.0 GT/s`, `MaxPayload 128 B`, `MRRS 512 B`), `MDTS=8` (`1024 KiB`), `32 MiB` HMB, native **`4Kn` (`4096 B`)**, `APST=0 / PS=0`, `io_timeout=3000 ms`, `rq_affinity=1`, `ra=256 KiB` |
| **Single-LV Storage Layout** | `vg_braker` (`931.51 GiB` on `nvme0n1`) | **`lv_pgdata` (`791.78 GiB = 85%VG`, `4Kn ext4` [`rw,noatime,nodiratime,data=ordered`], `/mnt/nvme_pgdata`)** + `139.73 GiB` (`15%VG`) elastic snapshot/expansion reserve (no `lv_nfsvault`, `btrfs` blacklisted via `install /bin/false`) |
| **PostgreSQL 19.0 Build** | `PostgreSQL 19.0 (Debian 19.0-2.pgdg+1)` | `GCC 16.2.0-9 -O3 -pipe -march=rv64gc_zba_zbb -mabi=lp64d -mcpu=sifive-u74 -mtune=sifive-u74`, `liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`, `libnuma.so.1`, `libicui18n.so.78`; `pg_test_timing = 330.04 ns/loop` (`99.9944% < 2 µs`) |
| **Primary Network (`eth0`)** | `starfive-dwmac` (`stmmac` + `Motorcomm YT8531` GbE PHY) | `1000Mb/s` Full (`cubic` + `pfifo_fast`), `1024/1024` rings, **`rx-usecs=31 (32)` / `tx-usecs=128` / `tx-frames=8`**, `RPS=0 / XPS=0`, `busy_poll=0`, `2 MiB` TCP, `PLIC IRQ 15–17 → CPU 3` |
| **Hardware Telemetry** | `sfctemp` (`hwmon0`) + NVMe SMART (`nvme0n1`) | Quiescent `33.65 °C` SoC / `24 °C` NVMe; 60 s 3-lane soak `38.28 °C` mean (`36.95–38.64 °C`) SoC / `25–26 °C` NVMe |

### 4-Hart Core Partitioning & 3-Way PLIC IRQ Map (Verified Under Live 60 s 3-Lane Mixed-Pipeline Soak)

| SiFive U74 Hart | Dedicated Subsystem Role | Live 60 s Mixed-Soak IRQ Delta Verification |
| :--- | :--- | :--- |
| **`CPU 0`** | **NVMe PCIe1 MSI-X Completions (`nvme0q0..q4`) — Exclusive** | **`79,047` NVMe IRQs** (`62 + 21,224 + 18,456 + 21,292 + 18,013`; `0` NIC, `0` SD, `0` power-controller collisions) |
| **`CPU 1`** | **Zero-IRQ Pure PostgreSQL 19.0 Compute Hart** | **`0` peripheral IRQs** (100% unpreempted query execution, eager aggregation & LZ4 WAL compression) |
| **`CPU 2`** | **microSD (`dw-mci`) + Power Controller + Serial UART + PG Compute** | **`10,872` `dw-mci` + `368` `17030000.power-controller`** + `ttyS0` pinned via `/proc/irq/*/smp_affinity_list = 2` (`mmcblk1` `rq_affinity = 2`) |
| **`CPU 3`** | **1GbE `eth0` Hardirq + NAPI Softirq** | **`261,904` `eth0` IRQs** (`100%` on `CPU 3`, **`0` GMAC overflows**; `RPS = 0 / XPS = 0` for `2 MiB` L2 locality) |

---

## 3. Six-Layer `BrakerBox-VF2:Slonik19` Tuning Stack

All six layers below are compiled and converged idempotently (`62 [SKIP]` on Pass-2 forge; `14/14 [SKIP]` standalone) by [brakerbox-vf2-slonik19.sh](../../../../../src/deeptune/brakerbox-vf2-slonik19.sh):

### A. Clean Transition Guard, Race-Car Module Blacklist, VM (`32M/128M`), `Sv39` HugePages (`2,192`) & L2-Aware TCP
* Automatically strips legacy `BlackDrive`, `Ganesha`, `Slonik`, and `Slonik18` drop-ins/units + `90-rvdk-pg18-hugepages.conf` when transitioning an existing VF2 node to `Slonik19`.
* Blacklists unused silicon modules in `/etc/modprobe.d/95-brakerbox-vf2-slonik19-blacklist.conf` (`venc`, `vdec`, `jpu`, `pvrsrvkm`, `btrfs` + `install btrfs /bin/false`, `aic8800_*`, `bluetooth`, `btusb`) and unloads them live so strictly `dm_mod` remains loaded.
* Converges `/etc/sysctl.d/96-brakerbox-vf2-slonik19.conf`:
  * **SN770 HMB-Matched Writeback:** `vm.dirty_background_bytes = 33554432` (`32 MiB`), `vm.dirty_bytes = 134217728` (`128 MiB`), `vm.dirty_writeback_centisecs = 100`, `vm.dirty_expire_centisecs = 500`, `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 65536`, `vm.swappiness = 1`.
  * **Recalibrated `Sv39` `2 MB` HugePages + Compaction Guard:** `vm.nr_hugepages = 2192` (`4,384 MiB` on `8 GiB` VF2, providing `29` spare pages above PG 19.0's `2,163`-page reservation; auto-scales to `1184` on `4 GiB` VF2). Includes `_ensure_hugepages()` (`sync && drop_caches=3 && compact_memory=1`) so `huge_pages = on` never fails under page-cache fragmentation.
  * **L2-Aware `2 MiB` CUBIC TCP:** `rmem_max / wmem_max = 2097152`, `tcp_rmem = 4096 131072 2097152`, `tcp_wmem = 4096 65536 2097152`, `tcp_limit_output_bytes = 1048576`, `tcp_slow_start_after_idle = 0`, `busy_read = 0`, `busy_poll = 0`, `netdev_budget = 600`, `netdev_max_backlog = 4096`, `somaxconn = 4096`, `tcp_max_syn_backlog = 4096`.

### B. Pure PostgreSQL 19.0 `io_uring` Mixed-Pipeline Drop-In & VIP Cgroup QoS
* **`/etc/postgresql/19/main/conf.d/99-z-brakerbox-vf2-slonik19.conf` (8 GiB Profile; 4 GiB auto-scales to `2GB/3GB/32MB/256MB`):**
  * **Memory:** `shared_buffers = 4GB`, `huge_pages = on`, `huge_page_size = 2MB`, `effective_cache_size = 6GB`, `work_mem = 64MB`, `hash_mem_multiplier = 2.0`, `maintenance_work_mem = 512MB`.
  * **PG 19.0 Async I/O (`io_uring` + Auto-Scaling Worker Bounds):** `io_method = io_uring`, **`io_min_workers = 2`**, **`io_max_workers = 4`** *(replacing removed PG 18 `io_workers`)*, `io_max_concurrency = 64`, `effective_io_concurrency = 16`, `maintenance_io_concurrency = 16`, `io_combine_limit = 256kB`, `io_max_combine_limit = 512kB`, `track_io_timing = on`.
  * **WAL, Checkpoints & Bgwriter:** `wal_compression = lz4`, `wal_buffers = 64MB`, `wal_writer_delay = 20ms`, `wal_writer_flush_after = 1MB`, `min_wal_size = 2GB`, `max_wal_size = 16GB`, `checkpoint_timeout = 15min`, `checkpoint_completion_target = 0.9`, `bgwriter_delay = 50ms`, `bgwriter_lru_maxpages = 400`, `bgwriter_lru_multiplier = 4.0`, `backend_flush_after = 0`, `commit_delay = 0`.
  * **PG 19.0 Parallel Autovacuum & HTAP Concurrency:** `max_connections = 150`, `max_worker_processes = 12`, `max_parallel_workers = 4`, `max_parallel_workers_per_gather = 3`, `max_parallel_maintenance_workers = 2`, `autovacuum_worker_slots = 16`, `autovacuum_max_workers = 3`, **`autovacuum_max_parallel_workers = 2`**, `autovacuum_naptime = 30s`, `autovacuum_vacuum_cost_limit = 600`, `autovacuum_vacuum_scale_factor = 0.05`, `autovacuum_analyze_scale_factor = 0.02`, **`vacuum_buffer_usage_limit = 16MB`**, `random_page_cost = 1.1`, `seq_page_cost = 1.0`, `default_statistics_target = 200`, `default_toast_compression = lz4`, **`enable_eager_aggregate = on`**, `jit = off`.
* **VIP QoS Drop-In (`/etc/systemd/system/postgresql@19-main.service.d/95-brakerbox-vf2-slonik19.conf`) & Memlock Limits:** `CPUWeight = 200`, `IOWeight = 500`, `Nice = -5`, `LimitMEMLOCK = infinity`, `LimitNOFILE = 1048576`, plus `/etc/security/limits.d/95-brakerbox-vf2-slonik19-postgres.conf`.

### C. Dual-Media Storage Udev Rule, SN770 `APST=0/PS=0`, SD Endurance & `32M` `journald`
* **`/etc/udev/rules.d/61-brakerbox-vf2-slonik19-storage.rules`:** Configures `nvme[0-9]*n[0-9]*` (`none`, `rq_affinity=1`, `io_timeout=3000`, `add_random=0`, **`read_ahead_kb=256` LAST**) and `mmcblk[0-9]*` (`none`, `rq_affinity=2`, `add_random=0`, **`read_ahead_kb=512` LAST**) — honoring Linux `6.12` `queue_limits_commit_update()` ordering.
* Disables SN770 APST (`nvme set-feature ... -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null`) and locks Power State 0 (`-f 0x02 -v 0`) while preserving stock `MRRS = 512 B`.
* Remounts microSD `/` with `noatime,nodiratime,commit=60` and caps `systemd-journald` at `32M` (`SyncIntervalSec=30s`).

### D. Pure-PostgreSQL 19.0 Service Enforcement
* Masks `nfs-ganesha.service`, `nfs-ganesha-lock.service`, `nfs-kernel-server.service`, `rpcbind.socket`, `rpcbind.service`, `mosquitto.service`, `pigeoncoop.service`, and legacy `postgresql@18-main.service`; cleanly disables `pigeoneer.service` without masking; removes `/etc/ganesha`, `/etc/pigeoncoop`, and `/usr/local/bin/pigeoncoop`.

### E. Race-Car Bloat & Image Trim (`691 MiB` Clean Rootfs, `387` Packages)
* Installs `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc` and pins all core PostgreSQL 19.0 runtime libraries (`postgresql-19`, `postgresql-client-19`, `liburing2`, `liblz4-1`, `libzstd1`, `libicu78`, `libnuma1`, `libxml2-16`, `libxslt1.1`), LVM2, NVMe, networking, first-boot (`gdisk`, `cloud-guest-utils`, `zerofree`), and RVDK Pass-2 packages (retaining `xfsprogs` so `rvdk mods/nvme-4kn` stays `[SKIP]`).
* Purges legacy `postgresql-18`, NFS-Ganesha, Mosquitto, Btrfs, StarFive GPU/VPU/ISP/WiFi/BT/Audio, Docker/containerd, Mesa/LLVM/Clang, GCC-14 & GCC-16 & `debhelper`/`docbook`/`bison`/`flex`/`gdb`/`*-dev` build toolchains, `man-db`/`groff`, `iperf3`/`fio`/`sysstat`/`apparmor`/`cron`/`rocm-smi`, and `exim4` **alongside `bsd-mailx` & `gpg-wks-server`** (preventing Debian APT from pulling in `courier-mta`).
* Strips docs, manpages, non-EN locales, `/opt/ISP`, `/var/lib/rvdk/bundles`, `/var/lib/rvdk/pgdg-riscv64`, and duplicate SD `/var/lib/postgresql/19/main` & `/var/lib/postgresql/18`; masks 24 unused units/timers; writes `/var/lib/brakerrak/racecar-trimmed.stamp` (`EDITION=brakerbox-vf2-slonik19`).

### F. Boot-Persistent 3-Way PLIC IRQ, Pure-SQL NIC, NVMe & Governor Unit (`brakerbox-vf2-slonik19-tune.service`)
* Runs `/usr/local/sbin/brakerbox-vf2-slonik19-tune.sh` (`After=local-fs.target network-online.target systemd-udevd.service`) to lock `performance` @ `1,500 MHz`, disable NVMe `APST/PS0`, enforce block queues (`add_random=0` before `read_ahead_kb`), pin `dw-mci` + `power-controller` + `ttyS0` → `CPU 2` and `eth0` → `CPU 3`, apply `starfive-dwmac` `1024/1024` rings + `rx-usecs 32 / tx-usecs 128 / tx-frames 8` + `RPS=0 / XPS=0`, and re-apply `96-brakerbox-vf2-slonik19.conf`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-28` Characterization Log)

> **Testbed & Methodology Note:** All local NVMe, HTAP analytical, VACUUM storm, and cold-cache `50,000,000`-row (`11 GB`) PostgreSQL 19.0 `io_uring` showdowns ran directly on a bare-metal `StarFive VisionFive 2 v1.3B` (`Linux 6.12.5-starfive riscv64`, `8 GiB` LPDDR4, `128 GB` microSD + `1 TB WD_BLACK SN770` native `4Kn` Single-LV). All remote `ping`, `iperf3`, `pgbench -M prepared` (`S100` `1,503 MB` & `S300` `4,494 MB`), persistent-connection streaming `COPY` ETL (`batch = 2000`), and 3-lane mixed-pipeline soak runs were driven over switched 1GbE LAN from an external bare-metal RISC-V **`Milk-V Titan`** load generator (`UltraRISC UR-DP1000`, 8× OoO harts @ `2.0 GHz`, `64 GiB` DDR4 ECC, PostgreSQL `19.0` client binaries). All 32 cold-cache showdown passes (`seed = 20261228`) were aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`).

### A. Full-Stack Subsystem Ceilings: Stock PG 19.0 Base vs. Tuned `VF2:Slonik19` vs. Post-Trim Parity

| Subsystem & Workload (`Milk-V Titan` → `VF2:Slonik19` over 1GbE) | Stock PG 19.0 Base (`128MB` SB, `worker`) | Phase 1 Tuned `VF2:Slonik19` | Phase 2 Post-Trim Parity | Verified Net Gain (vs. Stock) |
| :--- | :--- | :--- | :--- | :--- |
| **1GbE LAN Ping RTT (`min / avg / max / mdev`)** | `0.323 / 0.368 / 0.447 / 0.020 ms` | `0.135 / 0.174 / 0.270 / 0.027 ms` | **`0.118 / 0.160 / 0.219 / 0.023 ms`** | **`-56.5%` avg RTT** |
| **1GbE `iperf3` (1-Stream `IN / OUT` · 4-Stream Bidir)** | `940 (0r) / 941 (0r)` · `1,859 Mbps` (`+666` ov) | **`941 (0r) / 941 (0r)` · `1,856 Mbps`** | — *(iperf3 purged in trim)* | **Full GbE line rate (`0` 1-stream retrans, `0` 60 s soak GMAC ov)** |
| **Warm `S100` (`1.5 GB`) `c=1` (`RO / RW`)** | `1,705.9 (0.586 ms)` / `244.0 (4.098 ms)` | **`2,996.8 (0.334 ms)` / `389.7 (2.566 ms)`** | `2,809.8 (0.356 ms)` / `378.2 (2.644 ms)` | **`+75.7%` RO / `+59.7%` RW** *(beats Slonik18 `2,935.3` RO!)* |
| **Warm `S100` `c=4` (`RO / RW`)** | `6,274.2 (0.638 ms)` / `911.6 (4.388 ms)` | **`10,852.6 (0.369 ms)` / `1,330.1 (3.007 ms)`** | — | **`+73.0%` RO / `+45.9%` RW** *(beats Slonik18 `10,639.0` RO!)* |
| **Warm `S100` `c=8` (`RO / RW`)** | `10,218.3 (0.783 ms)` / `1,421.2 (5.629 ms)` | **`16,910.9 (0.473 ms)` / `1,854.6 (4.314 ms)`** | `16,093.5 (0.497 ms)` / **`1,853.7 (4.316 ms)`** | **`+65.5%` RO / `+30.5%` RW** *(beats Slonik18 Ph1 `16,850.5` RO!)* |
| **Warm `S100` `c=16` (`RO / RW`)** | `9,616.9 (1.664 ms)` / `1,514.2 (10.567 ms)` | **`15,565.9 (1.028 ms)` / `1,798.4 (8.897 ms)`** | `15,519.1 (1.031 ms)` / `1,795.9 (8.909 ms)` | **`+61.9%` RO / `+18.8%` RW** *(post-CKPT `lz4`: **`+20.1%`** vs `zstd`)* |
| **Warm `S100` `c=32` (`RO / RW`)** | `8,066.9 (3.967 ms)` / `1,287.6 (24.852 ms)` | **`12,475.1 (2.565 ms)` / `1,554.3 (20.589 ms)`** | — | **`+54.6%` RO / `+20.7%` RW** |
| **Warm `S300` (`4.5 GB`) `c=1` (`RO / RW`)** | `1,403.5 (0.713 ms)` / `225.4 (4.436 ms)` | **`1,582.8 (0.632 ms)` / `349.3 (2.863 ms)`** | — | **`+12.8%` RO / `+55.0%` RW** |
| **Warm `S300` `c=8` (`RO / RW`)** | `8,100.2` / `1,258.3 (6.358 ms)` | `7,483.1` / **`1,635.1 (4.893 ms)`** | — | **`+29.9%` RW** *(beats Slonik18 `1,622.7` RW!)* |
| **Warm `S300` `c=16` (`RO / RW`)** | `7,312.7` / `1,412.3 (11.329 ms)` | **`8,074.1 (1.982 ms)` / `1,540.1 (10.389 ms)`** | `1,412.3 RW` | **`+10.4%` RO / `+9.1%` RW** *(post-CKPT `lz4`: **`+24.7%`** vs `zstd`)* |
| **Streaming `COPY` ETL `w=2` (`batch=2000`)** | `47,122.6 rows/s` (`p99 119.39 ms`) | **`49,861.2 rows/s` (`p99 92.11 ms`)** | `48,665.0 rows/s` (`p99 100.71 ms`) | **`+5.8%` throughput, `-22.8%` p99 tail** (`0` errors) |
| **Streaming `COPY` ETL `w=4` (`batch=2000`)** | `75,461.4 rows/s` (`p99 151.90 ms`) | `77,629.1 rows/s` (`p99 185.90 ms`) | **`78,353.5 rows/s` (`p99 149.02 ms`)** | **`+3.8%` throughput, `-1.9%` p99** (`0` errors) |
| **HTAP PG 19.0 Eager-Agg Join (`10M` rows)** | `10,752.4 ms` (`enable_eager_aggregate=off`) | **`5,706.1 ms` (`enable_eager_aggregate=on, g=3`)** | — | **`1.88×` faster (`-46.9%` exec time — PG 19.0 native win!)** |
| **HTAP Large HashAgg (`10M` rows, `250k` groups)** | `47,244.0 ms` (`61,368` temp blks @ `4MB`) | **`31,810.2 ms` (`0` temp blks @ `64MB`)** | — | **`1.49×` faster (`-32.7%`, `479.4 MiB` disk spill eliminated)** |
| **Multi-Index VACUUM Storm (`500k` dead tuples)** | `11,484 ms` (`parallel=0, limit=200, buf=2MB`) | **`10,838 ms` (`parallel=2, limit=600, buf=16MB`)** | — | **`-5.6%` VACUUM wall time (PG 19.0 parallel vacuum)** |
| **60 s Full-Table 3-Lane Mixed-Pipeline Soak** *(S300 `c=8` RW + `2× COPY` + full `11 GB` 50M-row scan)* | `476.03 TPS` · `14,827/s` COPY · `73.3 s` OLAP *(45 s)* | **`487.54 TPS` · `830k` COPY rows (`0` errs) · `0` GMAC ov · `0` NVMe timeouts** | `478.95 TPS` · `71.8 s` OLAP *(45 s)* · `0` NVMe timeouts | **`sfctemp 36.95–38.64 °C` (`38.28 °C` mean), NVMe `25–26 °C`, `MemAvail >= 3,044 MiB`** |

### B. Canonical 32-Pass `50M`-Row (`11 GB`) Cold-Cache `io_method` + `O_DIRECT` Showdown (PyArrow P50 vs. `Slonik18`)
*(Executed against `brakerrak.brakerrak_io_torture` [`1,351,353` heap blocks, `seed = 20261228`, `shared_buffers = 4GB`, `work_mem = 64MB`, `io_combine_limit = 256kB`, `gather_workers = 3`] with full 5-step cold-cache flush between every pass.)*

| Workload (`50M` Rows, Cold Cache) | `io_method` & Mode | EIC | `N` | **Slonik19 P50 (ms)** | Stddev (ms) | NVMe Read (MiB/s) | HW IPC | Context Switches | LLC Load Misses | dTLB Misses | vs. `sync (0)` | **Delta vs. `Slonik18` (`PG 18.7`)** |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| **Bitmap Heap Scan (`991,253` blks)** | `sync` (strict blocking) | `0` | `3` | `90,105.81` | `1,614.79` | `85.2` | `0.53` | `553,606` | `1.43B` | `98,140` | `1.00×` | **`-2.5%`** (`92,395.85 ms`) |
| **Bitmap Heap Scan (`991,253` blks)** | `worker` (`io_min/max=3`) | `16` | `1` | `273,994.56` | — | `28.2` | `0.47` | `764,334` | `1.69B` | `128,670` | `0.33×` | PLDA MSI storm (`262,377.04 ms`) |
| **Bitmap Heap Scan (`991,253` blks)** | `sync` (`posix_fadvise`) | `16` | `3` | `49,184.10` | `166.74` | `154.2` | `0.52` | `16,966` | `1.31B` | `71,175` | `1.83×` | **`-2.4%`** (`50,402.98 ms`) |
| **Bitmap Heap Scan (`991,253` blks)** | **`io_uring` (buffered, default)** | **`16`** | **`3`** | **`44,627.43`** *(min `43.50 s`)* | `1,680.38` | **`174.0`** *(peak `179.9`)* | `0.42` | `1,034,457` | `1.58B` | `289,916` | **`2.02×`** *(**`6.14×`** vs. `worker`)* | **`-4.8%` faster, `+7.5%` MiB/s!** (`46,889.27 ms`) |
| **Bitmap Heap Scan (`991,253` blks)** | **`io_uring + O_DIRECT`** | **`16`** | **`3`** | **`37,722.20`** *(min `37.29 s`)* | **`321.83`** | **`200.0`** *(peak `202.1`)* | **`0.52`** | **`16,559`** | **`695.1M`** | **`2,909`** | **`2.39×`** *(**`-98.4%` cs, `-56.0%` LLC, `-99.0%` dTLB!**)* | **`-2.3%` faster!** (`38,615.43 ms`) |
| **Bitmap Heap Scan (`991,253` blks)** | `io_uring + O_DIRECT` | `32` | `3` | `41,271.83` | `298.48` | `183.2` | `0.48` | `16,809` | `687.0M` | `2,195` | `2.18×` *(proves `eic=16` > `32` by `+9.4%`)* | **`-2.7%`** (`42,435.87 ms`) |
| **Parallel Seq Scan (`1,351,353` blks)** | `sync` (kernel readahead) | `0` | `3` | `50,664.34` | `1,023.66` | `204.2` | `0.59` | `27,610` | `1.39B` | `291,409` | `1.00×` | **`-12.6%` faster!** (`57,969.46 ms`) |
| **Parallel Seq Scan (`1,351,353` blks)** | `sync` (`posix_fadvise`) | `16` | `3` | `51,939.48` | `694.03` | `199.3` | `0.58` | `27,937` | `1.37B` | `204,047` | `0.98×` | **`-12.5%` faster!** (`59,391.22 ms`) |
| **Parallel Seq Scan (`1,351,353` blks)** | `worker` (`io_min/max=3`) | `16` | `1` | `50,778.16` | — | `203.7` | `0.56` | `92,558` | `1.09B` | `445.0M` | `1.00×` | **`-3.7%`** (`52,712.30 ms`) |
| **Parallel Seq Scan (`1,351,353` blks)** | `io_uring` (buffered) | `16` | `3` | `55,325.61` *(min `55.02 s`)* | `249.22` | `187.3` *(peak `188.3`)* | `0.52` | `119,048` | `1.44B` | `163,259` | `0.92×` | **`-2.4%`** (`56,686.23 ms`) |
| **Parallel Seq Scan (`1,351,353` blks)** | **`io_uring + O_DIRECT`** | **`16`** | **`3`** | **`45,855.86`** *(min `45.64 s`)* | **`192.04`** | **`225.2`** *(peak `226.2`)* | **`0.55`** | **`15,637`** | **`661.9M`** | **`1,571`** | **`1.10×`** *(**`-86.9%` cs, `-54.0%` LLC, `-99.0%` dTLB!**)* | **`-1.4%`** (`46,488.55 ms`) |
| **Parallel Seq Scan (`1,351,353` blks)** | **`io_uring + O_DIRECT` (#1)** | **`32`** | **`3`** | **`44,736.72`** *(min `44.36 s`)* | `433.26` | **`230.8`** *(peak **`232.8`**)* | **`0.57`** | **`15,209`** | **`627.2M`** | **`1,992`** | **`1.13×`** *(new VF2 Gen2 ×1 record!)* | **`-4.5%` faster!** (`46,857.74 ms`) |

### C. Race-Car Footprint, Quiescent Efficiency, Pass-2 Idempotency & Golden Image Summary
* **Race-Car Footprint:** `2,761 MiB → 691 MiB` clean rootfs (**`-75.0%`**, `5 MiB` smaller than `Slonik18`), `570 → 387` installed packages (**`-32.1%`**), **`1` loaded kernel module (`dm_mod`)**, **`10` running headless services**, strictly **`:22` & `:5432`** open.
* **Quiescent Hardware Efficiency (10 s `perf stat -a`):** **`991,990,605` cycles (`-66.1%` vs. `VF2:BlackDrive`'s `2.93B`)**, `519,744,897` instructions (`0.52 IPC`), `10,737,240` LLC-load-misses, `2,801` context-switches, **`88` CPU migrations**, `sfctemp = 33.65 °C`, NVMe `24 °C`.
* **Convergence & Day-1 ORT:** **`62 [SKIP]`** on full Pass-2 `sudo brakerrak --role brakerbox --tune slonik --no-apt-update` (`14/14 [SKIP]` standalone), zero service restarts, zero config diffs, and **`11/11 [PASS]` Day-1 ORT** (`ORT-01`..`ORT-06` + `ORT-D1_NVME_4KN=4096`, `ORT-D1_NVME_XFS_MOUNT=ext4`, `ORT-D1_POSTGRES_ACTIVE=active`, `ORT-D1_POSTGRES_IO_URING=io_uring`, `ORT-D1_VM_HUGEPAGES=2192/on`; `0` kernel bus errors).
* **Golden Appliance Image:** `drewvlabs-brakerbox-vf2-slonik19-debian-13-riscv64.img.zst` — **`234 MiB`** (`zstd -19 -T0`, `2,595 MiB` raw [`20,605` files, `173,752` 4K blocks = `678.7 MiB` ext4 + `+1536 MiB` headroom, `zerofree`], `9.05%` ratio, `[BRAKERRAK:AUDIT:OK]`, SHA-256 `bcb0b2ccb391804189f07d218f2f1ea376fb13cb20504410c59906a7d05e9b6f`).

---

## 5. Installation & Deployment

*See the [BrakerRak README](../../../../../README.md) for CLI installation and RVDK PostgreSQL 19.0 catalog details.*

### Option A — Flash the Pre-Built Race-Car Golden Image (microSD)
```bash
# 1. Flash the verified 234 MiB microSD Golden Image (GPT auto-expands on first boot)
brakerrak flash vf2-slonik19 sd <disk> --from-staging --ssh-key auto

# 2. Insert the microSD card into VisionFive 2 v1.3B alongside a dedicated M.2 NVMe,
#    connect 1GbE (eth0), and power on (full cold boot).
#    Default account: braker (password: raktime! -> change immediately with passwd).

# 3. Activate the dedicated M.2 NVMe (4Kn Single-LV vg_braker/lv_pgdata 85%VG +
#    fresh PostgreSQL 19.0 io_uring cluster with 4GB Sv39 HugePages & LAN pg_hba):
sudo brakerrak init-payload

# 4. Validate live edition status and Day-1 Operational Readiness Test (11/11 [PASS]):
sudo brakerrak deeptune --role brakerbox --tune slonik status
sudo brakerrak ort --stage day1-post-forge
```

### Option B — Converge an Existing VisionFive 2 Debian Node from Scratch
```bash
# 1. Provision & converge the complete BrakerBox-VF2:Slonik19 Race-Car build
#    (RVDK Day-0 JH7110 BSP + Single-LV 4Kn NVMe + PG 19.0 io_uring + Slonik19 DeepTune & Race-Car Trim)
sudo brakerrak --role brakerbox --tune slonik --hostname brakerbox-vf2 --subnet 192.0.2.0/24

# 2. Verify Pass-2 idempotency (62 [SKIP]) and inspect live telemetry
sudo brakerrak --role brakerbox --tune slonik --hostname brakerbox-vf2 --subnet 192.0.2.0/24 --no-apt-update
sudo brakerrak deeptune --role brakerbox --tune slonik status

# 3. Capture Day-1 Operational Readiness Test (11/11 [PASS])
sudo brakerrak ort --stage day1-post-forge
```
> **Hardware Reboot Note:** StarFive VisionFive 2 v1.3B boards with an active M.2 PCIe payload can stall in OpenSBI/PCIe reset during a software warm `systemctl reboot`. Perform a full power cycle when rebooting bare-metal nodes.

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-VF2:Slonik19 Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-vf2"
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

#### 2. `/etc/sysctl.d/96-brakerbox-vf2-slonik19.conf`
```ini
# DREW-V Labs // BrakerBox-VF2:Slonik19 Kernel VM, Sv39 HugePages & Pure-SQL Network Tuning
vm.dirty_background_bytes = 33554432
vm.dirty_bytes = 134217728
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1

# Exact Sv39 2MB HugePages reservation for dedicated pure-PG19 shared_buffers (4GB on 8GB VF2)
vm.nr_hugepages = 2192

# L2-cache-aware 1GbE TCP buffers for CUBIC + pfifo_fast (Linux 6.12.5-starfive)
net.core.rmem_max = 2097152
net.core.wmem_max = 2097152
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 131072 2097152
net.ipv4.tcp_wmem = 4096 65536 2097152
net.ipv4.tcp_limit_output_bytes = 1048576
net.ipv4.tcp_slow_start_after_idle = 0
net.core.busy_read = 0
net.core.busy_poll = 0
net.core.netdev_budget = 600
net.core.netdev_max_backlog = 4096
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
```

#### 3. `/etc/postgresql/19/main/conf.d/99-z-brakerbox-vf2-slonik19.conf`
```ini
# DREW-V Labs // BrakerBox-VF2:Slonik19 Pure PostgreSQL 19.0 io_uring Tuning (8 GiB Profile)
max_connections = 150
max_worker_processes = 12
max_parallel_workers = 4
max_parallel_workers_per_gather = 3
max_parallel_maintenance_workers = 2

shared_buffers = 4GB
huge_pages = on
huge_page_size = 2MB
effective_cache_size = 6GB
work_mem = 64MB
hash_mem_multiplier = 2.0
maintenance_work_mem = 512MB

io_method = io_uring
io_min_workers = 2
io_max_workers = 4
io_max_concurrency = 64
effective_io_concurrency = 16
maintenance_io_concurrency = 16
io_combine_limit = 256kB
io_max_combine_limit = 512kB
track_io_timing = on

wal_compression = lz4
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
backend_flush_after = 0
commit_delay = 0

autovacuum_worker_slots = 16
autovacuum_max_workers = 3
autovacuum_max_parallel_workers = 2
autovacuum_naptime = 30s
autovacuum_vacuum_cost_limit = 600
autovacuum_vacuum_scale_factor = 0.05
autovacuum_analyze_scale_factor = 0.02
vacuum_buffer_usage_limit = 16MB

random_page_cost = 1.1
seq_page_cost = 1.0
default_statistics_target = 200
default_toast_compression = lz4
enable_eager_aggregate = on
jit = off
```

#### 4. `/etc/udev/rules.d/61-brakerbox-vf2-slonik19-storage.rules`
```udev
# DREW-V Labs // BrakerBox-VF2:Slonik19 Dual-Media Storage Queue Tuning
# Order matters on Linux 6.12+: add_random resets read_ahead_kb via queue_limits_commit_update, so read_ahead_kb is strictly LAST.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/io_timeout}="3000", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
```

#### 5. `/etc/modprobe.d/95-brakerbox-vf2-slonik19-blacklist.conf`
```ini
# DREW-V Labs // BrakerBox-VF2:Slonik19 Race-Car Kernel Module Blacklist (Pure PostgreSQL 19)
blacklist venc
blacklist vdec
blacklist jpu
blacklist pvrsrvkm
blacklist btrfs
install btrfs /bin/false
blacklist aic8800_bsp
blacklist aic8800_fdrv
blacklist aic8800_btlpm
blacklist bluetooth
blacklist btusb
```

---

<div align="center">

𓃰 [DREW-V LABS](https://github.com/drewv-labs) // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
