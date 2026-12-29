<div align="center">

# BrakerBox-VF2:Slonik18

*Hyper-Tuned Pure PostgreSQL 18.7 `io_uring` Race-Car Edge Database Build for StarFive VisionFive 2 (JH7110) + 1TB WD_BLACK SN770 (`4Kn` Single-LV NVMe)*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-VF2:Slonik18`** as a bare-metal, pure-PostgreSQL 18.7 `io_uring` Race-Car edge database appliance built around the **[StarFive VisionFive 2 v1.3B](https://www.starfivetech.com/en/site/boards)** (`StarFive JH7110`, 4× 2-Wide In-Order `SiFive U74-MC` harts @ `1.5 GHz`, `8 GiB` LPDDR4) running off microSD and paired with a dedicated underside M.2 **`1 TB WD_BLACK SN770`** NVMe payload formatted as a native **`4Kn` (`4096`-byte) Single-LV** (`vg_braker/lv_pgdata`, `85%VG = 791.78 GiB` `ext4` + `15%VG = 139.73 GiB` elastic reserve).

Within the `BrakerRak` Build Editions taxonomy, **`Slonik18`** (invoked via `sudo brakerrak --role brakerbox --tune slonik18`) strips out NFS-Ganesha, `rpcbind`, Mosquitto, `PigeonCoop`, `Btrfs`, GPU/VPU/ISP/WiFi/BT stacks, containers, and build toolchains — dedicating **100% of CPU harts, `Sv39` HugePages, IRQ lanes, `starfive-dwmac` NIC budget, and `4Kn` NVMe `io_uring` bandwidth exclusively to PostgreSQL 18.7 mixed OLTP + streaming `COPY` ETL + parallel OLAP pipelines**.

Every hardware, kernel, network, storage, database, and Race-Car trim layer is compiled and converged idempotently (`62 [SKIP]` on Pass 2) in [brakerbox-vf2-slonik18.sh](../../../../../src/deeptune/brakerbox-vf2-slonik18.sh):
* **Unlocked Pure-PG `4 GB` `shared_buffers` in `Sv39` `2 MB` HugePages (`2,176 × 2 MB`):** Stripping NFS-Ganesha (`2.5 GiB` cgroup budget) and `PigeonCoop` (`384 MiB`) frees enough LPDDR4 to double `shared_buffers` from `2 GB` → **`4 GB`** (`50%` of system RAM, exact empirical peak before `4.5 GB` degrades) while preserving `~3.1 GiB` free OS memory. On warm `Scale 300` (`4.5 GB`) OLTP, unlocking `4 GB` lifts `c=16` throughput **`+51.6%` RW (`882.8 → 1,338.1 TPS`) / `+53.2%` RO (`6,519.4 → 9,990.5 TPS`)** and doubles warm `Scale 100` `c=8` RW (**`+100.3%`**). Includes an automatic live `drop_caches + compact_memory` HugePages allocation guard so `huge_pages = on` never fails under page-cache fragmentation.
* **Empirically Proven `wal_compression = lz4` on 2-Wide In-Order `SiFive U74`:** Replacing `zstd` with `lz4` accelerates post-checkpoint full-page-image OLTP by **`+29.7%` on `Scale 300` (`1,146.5 → 1,487.5 TPS`)** and **`+17.4%` on `Scale 100` (`1,464.8 → 1,719.2 TPS`)** while still compressing WAL **`4.35×`** smaller than `off` (which crashed streaming `COPY w=4` by `-18.5%` and inflated p99 `2.5×` to `618.9 ms`).
* **SN770 `32 MiB` HMB-Matched Writeback & PLDA PCIe1 Hardening:** Byte-bounded VM writeback **`32 MiB / 128 MiB`** matches the SN770's `32 MiB` Host Memory Buffer, slashing streaming `COPY w=2` p99 latency **`-56.7%`** (`476.2 → 206.3 ms`) and lifting throughput **`+24.7%`** (`16,566 → 20,650 rows/s`) while outperforming `64 MiB / 256 MiB` by **`+10.7%`** on post-checkpoint `Scale 300` OLTP. Pairs native `4Kn` `io_method = io_uring`, `effective_io_concurrency = 16`, `io_combine_limit = 256kB`, `APST = 0 / PS = 0`, `io_timeout = 3000 ms`, `rq_affinity = 1`, stock `MRRS = 512 B`, and Linux `6.12` `add_random`-before-`read_ahead_kb` ordering (`nvme=256 KiB`, `mmcblk=512 KiB`).
* **3-Way PLIC IRQ Isolation & Pure-SQL `starfive-dwmac` Coalescing (`32/128/8`):** Isolates NVMe MSI-X exclusively on **`CPU 0`**, leaves **`CPU 1`** 100% interrupt-free for PostgreSQL compute, parks `dw-mci` + `17030000.power-controller` + `ttyS0` on **`CPU 2`**, and pins `eth0` exclusively to **`CPU 3`**. Without NFS bulk-transfer pressure, lowering `starfive-dwmac` coalescing to **`rx-usecs = 32` (hw `31 µs`) / `tx-usecs = 128` / `tx-frames = 8`** with `1024/1024` rings, `RPS = 0 / XPS = 0`, `busy_poll = 0`, and `2 MiB` L2-aware CUBIC TCP slashes LAN ping RTT **`-64.8%`** (`0.378 → 0.133 ms`, `mdev 0.017 ms`), drives single-client SQL RO **`+139.9%`** (`1,223.6 → 2,935.3 TPS`, **`0.341 ms`** latency) and RW **`+103.9%`** (`193.7 → 394.8 TPS`), peaks at **`17,278` RO / `1,932` RW TPS**, and sustains **`0` GMAC RX overflows** across 45 s mixed-pipeline soaks.
* **Mixed-Pipeline Concurrency (`OLTP + COPY + 50M-Row OLAP`) & Honest Reversions:** Raising `max_parallel_workers_per_gather = 3` doubles concurrent 50M-row OLAP throughput (`2.0×`, `-51.2%` mean latency) with zero OLTP/COPY penalty; post-trim 3-lane soak lifts OLTP **`+35.8%`** (`784.0 → 1,064.3 TPS`) while cutting OLAP latency **`-12.4%`** at `35.8–38.7 °C` SoC / `26–28 °C` NVMe. Deliberately rejects `backend_flush_after=256kB` (`-32.9%` c=1 RW), `commit_delay=100` (`-6.8%`), `shared_preload_libraries='pg_stat_statements'` (`-20.5%` c=1 RO), `busy_poll=50` (`-25.8%` c=16 RO), and `4 MiB` TCP (`-11.4%` bidir).
* **Race-Car Footprint & `195 MiB` Golden Image:** Trims rootfs **`-75.3%`** (`2,813 → 696 MiB` clean), reduces packages **`-32.5%`** (`570 → 385`), leaves strictly **1 loaded module (`dm_mod`)**, **10 running services** (`9` headless), **2 open ports (`:22`, `:5432`)**, **`-70.0%`** quiescent CPU cycles vs. `VF2:BlackDrive`, **`11/11 [PASS]` Day-1 ORT**, and compresses to a hygiene-audited **`195 MiB`** `zstd -19` microSD Golden Image.

*For the complete experimental methodology, all five controlled ablations, five root-cause postmortems, and raw telemetry logs, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe Gen2 ×1 & 3-Way PLIC IRQ Topology

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | StarFive VisionFive 2 v1.3B (`StarFive JH7110`) | SPI flash OpenSBI + U-Boot, headless Debian `forky/sid` (`Linux 6.12.5-starfive #70SF SMP riscv64`), `multi-user.target` |
| **CPU Complex** | 4× `SiFive U74-MC` @ `1,500 MHz` (locked `performance`) | 2-Wide In-Order, `Sv39` MMU, `rv64imafdc_zba_zbb_zca_zcd_zicntr_zicsr_zifencei_zihpm` |
| **Cache Hierarchy** | `32 KiB L1I + 32 KiB L1D` per hart / **`2 MiB` Shared L2 (`CCACHE`)** | Single unified LLC across all 4 harts; SBI PMU (`cycles`, `instructions`, `LLC-load-misses`, `context-switches`) |
| **System Memory** | `8 GiB` LPDDR4 (`7,890 MiB` usable, `1,536 MiB` CMA; `4 GiB` profile supported) | `4,352 MiB` pinned in `2,176 × 2 MB` `Sv39` HugePages (`2,151` PG used + `25` spare); **`~3,165 MiB` free OS memory** (`0` swap) |
| **OS Boot Media** | `128 GB` microSD (`mmcblk1`, GPT `p1` BBL / `p2` FSBL / `p3` `/boot` / `p4` `/`) | `ext4` (`noatime,nodiratime,commit=60`, `sched=none`, `rq_affinity=2`, `add_random=0`, `ra=512 KiB`); `696 MiB` clean rootfs |
| **Tier 0 Payload (PCIe1)** | **`1 TB WD_BLACK SN770`** (`15b7:5017`, FW `731100WD`, `nvme0n1`) | Underside M.2 2280 behind PLDA XpressRich-AXI (`0001:00:00.0`), Gen2 ×1 (`5.0 GT/s`, `MaxPayload 128 B`, `MRRS 512 B`), `MDTS=8` (`1024 KiB`), `32 MiB` HMB, native **`4Kn` (`4096 B`)**, `APST=0 / PS=0`, `io_timeout=3000 ms`, `rq_affinity=1`, `ra=256 KiB` |
| **Single-LV Storage Layout** | `vg_braker` (`931.51 GiB` on `nvme0n1`) | **`lv_pgdata` (`791.78 GiB = 85%VG`, `4Kn ext4` [`dioread_nolock,delalloc,journal_checksum,barrier,data=ordered`], `/mnt/nvme_pgdata`)** + `139.73 GiB` (`15%VG`) elastic snapshot/expansion reserve (no `lv_nfsvault`, `btrfs` blacklisted) |
| **PostgreSQL 18.7 Build** | `PostgreSQL 18.7 (Debian 18.7-1.pgdg+5)` | `GCC 16.2.0-8 -O3 -pipe -march=rv64gc_zba_zbb -mcpu=sifive-u74 -mtune=sifive-u74`, `liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`; `pg_test_timing = 339.65 ns/loop` (`99.996% < 2 µs`) |
| **Primary Network (`eth0`)** | `starfive-dwmac` (`stmmac` + `Motorcomm YT8531` GbE PHY) | `1000Mb/s` Full (`cubic` + `pfifo_fast`), `1024/1024` rings, **`rx-usecs=31 (32)` / `tx-usecs=128` / `tx-frames=8`**, `RPS=0 / XPS=0`, `busy_poll=0`, `2 MiB` TCP, `PLIC IRQ 15–17 → CPU 3` |
| **Hardware Telemetry** | `sfctemp` (`hwmon0`) + NVMe SMART (`nvme0n1`) | Quiescent `36.3 °C` SoC / `27 °C` NVMe; 60 s 3-lane soak `36.5 °C` mean (`38.7 °C` max) SoC / `26–28 °C` NVMe |

### 4-Hart Core Partitioning & 3-Way PLIC IRQ Map (Verified Under 45 s Mixed-Pipeline Soak)

| SiFive U74 Hart | Dedicated Subsystem Role | Live 45 s Mixed-Soak IRQ Verification |
| :--- | :--- | :--- |
| **`CPU 0`** | **NVMe PCIe1 MSI-X Completions (`nvme0q0..q4`) — Exclusive** | **`188,273` NVMe IRQs** (`0` NIC, `0` SD, `0` power-controller collisions) |
| **`CPU 1`** | **Zero-IRQ Pure PostgreSQL 18.7 Compute Hart** | **`0` peripheral IRQs** (100% unpreempted query execution & WAL compression) |
| **`CPU 2`** | **microSD (`dw-mci`) + Power Controller + Serial UART + PG Compute** | `878` `dw-mci` + `200` `17030000.power-controller` + `ttyS0` pinned via `/proc/irq/*/smp_affinity_list = 2` (`mmcblk1` `rq_affinity = 2`) |
| **`CPU 3`** | **1GbE `eth0` Hardirq + NAPI Softirq** | **`359,747` `eth0` IRQs** (`100%` on `CPU 3`, `0` GMAC overflows; `RPS = 0 / XPS = 0` for `2 MiB` L2 locality) |

---

## 3. Six-Layer `BrakerBox-VF2:Slonik18` Tuning Stack

All six layers below are compiled and converged idempotently (`62 [SKIP]` on Pass 2) by [brakerbox-vf2-slonik18.sh](../../../../../src/deeptune/brakerbox-vf2-slonik18.sh):

### A. Clean Transition Guard, Race-Car Module Blacklist, VM (`32M/128M`), `Sv39` HugePages & L2-Aware TCP
* Automatically strips legacy `BrakerBox-VF2:BlackDrive` drop-ins if upgrading an existing VF2 broker to `Slonik18`.
* Blacklists unused silicon modules in `/etc/modprobe.d/95-brakerbox-vf2-slonik18-blacklist.conf` (`venc`, `vdec`, `jpu`, `pvrsrvkm`, `btrfs` + `install btrfs /bin/false`, `aic8800_*`, `bluetooth`, `btusb`) and unloads them live so only `dm_mod` remains loaded.
* Converges `/etc/sysctl.d/96-brakerbox-vf2-slonik18.conf` (lexicographically after `90-rvdk-pg18-hugepages.conf` for RVDK Pass-2 `[SKIP]` harmony):
  * **SN770 HMB-Matched Writeback:** `vm.dirty_background_bytes = 33554432` (`32 MiB`), `vm.dirty_bytes = 134217728` (`128 MiB`), `vm.dirty_writeback_centisecs = 100`, `vm.dirty_expire_centisecs = 500`, `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 65536`, `vm.swappiness = 1`.
  * **Unlocked `Sv39` `2 MB` HugePages + Compaction Guard:** `vm.nr_hugepages = 2176` (`4.25 GiB` on `8 GiB` VF2; auto-scales to `1155` on `4 GiB` VF2). Includes `_ensure_hugepages()` (`sync && drop_caches=3 && compact_memory=1`) to guarantee contiguous `2 MB` frame reservation even on long-running hosts.
  * **L2-Aware `2 MiB` CUBIC TCP:** `rmem_max / wmem_max = 2097152`, `tcp_rmem = 4096 131072 2097152`, `tcp_wmem = 4096 65536 2097152`, `tcp_limit_output_bytes = 1048576`, `tcp_slow_start_after_idle = 0`, `busy_read = 0`, `busy_poll = 0`, `netdev_budget = 600`, `netdev_max_backlog = 4096`, `somaxconn = 4096`.

### B. Pure PostgreSQL 18.7 `io_uring` Mixed-Pipeline Drop-In & VIP Cgroup QoS
* **`/etc/postgresql/18/main/conf.d/99-z-brakerbox-vf2-slonik18.conf` (8 GiB Profile; 4 GiB auto-scales to `2GB/3GB/32MB/256MB`):**
  * **Memory:** `shared_buffers = 4GB`, `huge_pages = on`, `huge_page_size = 2MB`, `effective_cache_size = 6GB`, `work_mem = 64MB`, `hash_mem_multiplier = 2.0`, `maintenance_work_mem = 512MB`.
  * **Async I/O (`io_uring`):** `io_method = io_uring`, `io_workers = 3`, `io_max_concurrency = 64`, `effective_io_concurrency = 16`, `maintenance_io_concurrency = 16`, `io_combine_limit = 256kB`, `io_max_combine_limit = 512kB`, `track_io_timing = on`, `jit = off`.
  * **WAL & Mixed-Pipeline Concurrency:** **`wal_compression = lz4`**, `wal_buffers = 64MB`, `wal_writer_delay = 20ms`, `wal_writer_flush_after = 1MB`, `min_wal_size = 2GB`, `max_wal_size = 16GB`, `checkpoint_timeout = 15min`, `checkpoint_completion_target = 0.9`, `bgwriter_delay = 50ms`, `bgwriter_lru_maxpages = 400`, `bgwriter_lru_multiplier = 4.0`, **`backend_flush_after = 0`**, **`commit_delay = 0`**, `max_connections = 150`, `max_worker_processes = 12`, `max_parallel_workers = 4`, **`max_parallel_workers_per_gather = 3`**, `max_parallel_maintenance_workers = 2`, `autovacuum_max_workers = 3`, `autovacuum_naptime = 30s`, `autovacuum_vacuum_cost_limit = 600`, `autovacuum_vacuum_scale_factor = 0.05`, `autovacuum_analyze_scale_factor = 0.02`, `random_page_cost = 1.1`, `seq_page_cost = 1.0`, `default_statistics_target = 200`.
* **VIP QoS Drop-In (`95-brakerbox-vf2-slonik18.conf`) & Memlock Limits:** `CPUWeight = 200`, `IOWeight = 500`, `Nice = -5`, `LimitMEMLOCK = infinity`, `LimitNOFILE = 1048576`, plus `/etc/security/limits.d/95-brakerbox-vf2-slonik18-postgres.conf`.

### C. Dual-Media Storage Udev Rule, SN770 `APST=0/PS=0`, SD Endurance & `32M` `journald`
* **`/etc/udev/rules.d/61-brakerbox-vf2-slonik18-storage.rules`:** Configures `nvme[0-9]*n[0-9]*` (`none`, `rq_affinity=1`, `io_timeout=3000`, `add_random=0`, **`read_ahead_kb=256` LAST**) and `mmcblk[0-9]*` (`none`, `rq_affinity=2`, `add_random=0`, **`read_ahead_kb=512` LAST**) — honoring Linux `6.12` `queue_limits_commit_update()` ordering.
* Disables SN770 APST (`nvme set-feature ... -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null`) and locks Power State 0 (`-f 0x02 -v 0`) while preserving stock `MRRS = 512 B`.
* Remounts microSD `/` with `noatime,nodiratime,commit=60` and caps `systemd-journald` at `32M` (`SyncIntervalSec=30s`).

### D. Pure-PostgreSQL Service Enforcement
* Masks `nfs-ganesha.service`, `nfs-ganesha-lock.service`, `rpcbind.socket`, `rpcbind.service`, `mosquitto.service`, and `pigeoncoop.service`; cleanly disables `pigeoneer.service` without masking (preserving optional CarrierPigeons opt-in); removes `/etc/ganesha`, `/etc/pigeoncoop`, and `/usr/local/bin/pigeoncoop`.

### E. Race-Car Bloat & Image Trim (`696 MiB` Clean Rootfs, `385` Packages)
* Installs `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc` (doc/man/non-EN locale filter) and pins 46 core PostgreSQL 18.7, LVM2, NVMe, networking, first-boot (`gdisk`, `cloud-guest-utils`, `zerofree`), and RVDK Pass-2 packages (retaining `xfsprogs` so `rvdk mods/nvme-4kn` stays `[SKIP]`).
* Purges NFS-Ganesha, Mosquitto, Btrfs, StarFive GPU/VPU/ISP/WiFi/BT/Audio, Docker/containerd, Mesa/LLVM/Clang, GCC-16/headers/`*-dev` toolchains, `man-db`/`groff`, `iperf3`/`fio`/`sysstat`/`apparmor`/`cron`/`rocm-smi`, and `exim4` **alongside `bsd-mailx` & `gpg-wks-server`** (preventing Debian APT from pulling in `courier-mta` as a replacement MTA).
* Strips docs, manpages, non-EN locales, `/opt/ISP`, `/var/lib/rvdk/bundles`, and duplicate SD `/var/lib/postgresql/18/main`; masks 24 unused units/timers; writes `/var/lib/brakerrak/racecar-trimmed.stamp` for zero-mutation RVDK Pass-2 compatibility.

### F. Boot-Persistent 3-Way PLIC IRQ, Pure-SQL NIC, NVMe & Governor Unit (`brakerbox-vf2-slonik18-tune.service`)
* Runs `/usr/local/sbin/brakerbox-vf2-slonik18-tune.sh` (`After=local-fs.target network-online.target systemd-udevd.service`) to lock `performance` @ `1,500 MHz`, disable NVMe `APST/PS0`, enforce block queues, pin `dw-mci` + `power-controller` + `ttyS0` → `CPU 2` and `eth0` → `CPU 3`, apply `starfive-dwmac` `1024/1024` rings + `rx-usecs 32 / tx-usecs 128 / tx-frames 8` + `RPS=0 / XPS=0`, and re-apply `96-brakerbox-vf2-slonik18.conf`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-27` Characterization Log)

> **Testbed & Methodology Note:** All local NVMe and cold-cache `50,000,000`-row (`11 GB`) PostgreSQL 18.7 `io_uring` showdowns ran directly on a bare-metal `StarFive VisionFive 2 v1.3B` (`Linux 6.12.5-starfive riscv64`, `8 GiB` LPDDR4, `128 GB` microSD + `1 TB WD_BLACK SN770` native `4Kn` Single-LV). All remote `ping`, `iperf3`, `pgbench -M prepared` (`S100` `1,503 MB` & `S300` `4,494 MB`), streaming `COPY` ETL, and 3-lane mixed-pipeline soak runs were driven over switched 1GbE LAN from an external bare-metal RISC-V **`Milk-V Titan V1.2`** load generator (`UltraRISC UR-DP1000`, 8× OoO harts @ `2.0 GHz`, `64 GiB` DDR4 ECC). All 32 cold-cache showdown passes (`seed = 20261227`) were aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`).

### A. Full-Stack Subsystem Ceilings: Stock Pure-PG vs. Tuned `BrakerBox-VF2:Slonik18` vs. Post-Trim Parity

| Subsystem & Workload (`Milk-V Titan` → `VF2:Slonik18` over 1GbE) | Stock RVDK Pure-PG Baseline | Phase 1 Tuned `VF2:Slonik18` | Phase 2 Post-Trim Parity | Verified Net Gain |
| :--- | :--- | :--- | :--- | :--- |
| **1GbE LAN Ping RTT (`min / avg / max / mdev`)** | `0.191 / 0.378 / 0.466 / 0.041 ms` | `0.121 / 0.159 / 0.250 ms` | **`0.107 / 0.133 / 0.181 / 0.017 ms`** | **`-64.8%` avg RTT, `-58.5%` jitter** |
| **1GbE `iperf3` (1-Stream `IN / OUT` · 4-Stream Bidir)** | `893.5 (292r) / 807.0 (286r)` · `1,788.9 Mbps` (`+828` GMAC ov) | **`931.6 (0r) / 941.1 Mbps` · `1,802.8 Mbps`** | — *(iperf3 purged in trim)* | **`+16.6%` 1-stream OUT, `0` retrans, `0` SQL soak GMAC ov** |
| **Warm `S100` (`1.5 GB`) `c=1` (`RW / RO`)** | `193.65 (5.16 ms)` / `1,223.59 (0.817 ms)` | **`394.81 (2.533 ms)` / `2,935.27 (0.341 ms)`** | `391.25 (2.556 ms)` / `2,851.73 (0.351 ms)` | **`+103.9%` RW / `+139.9%` RO (`-58.3%` RO lat)** |
| **Warm `S100` `c=4` (`RW / RO`)** | `601.81` / `6,157.23` | **`1,369.54 (2.921 ms)` / `10,639.00 (0.376 ms)`** | — | **`+127.6%` RW / `+72.8%` RO** |
| **Warm `S100` `c=8` (`RW / RO`)** | `1,250.66` / `12,441.87` | **`1,907.81 (4.193 ms)` / `16,850.51 (0.475 ms)`** | **`1,899.44` / `17,003.07`** *(peak `17,277.8`)* | **`+52.5%` RW / `+36.7%` RO** |
| **Warm `S100` `c=16` (`RW / RO`)** | `1,433.15` / `16,976.44` | **`1,931.70 (8.283 ms)` / `16,457.32`** | `1,781.50` / `16,870.97` | **`+34.8%` Peak RW TPS** |
| **Warm `S100` `c=32` (`RW / RO`)** | `1,411.75` / `13,546.63` | **`1,611.15` / `12,702.63`** | — | **`+14.1%` RW** |
| **Warm `S300` (`4.5 GB`) `c=1` (`RW / RO`)** | `230.12` / `1,150.38` | **`353.55` / `1,799.54`** | — | **`+53.6%` RW / `+56.4%` RO** |
| **Warm `S300` `c=8` (`RW / RO`)** | `1,338.82` / `9,317.13` | **`1,622.73 (4.930 ms)` / `8,764.24`** | — | **`+21.2%` RW** *(unlocked `4 GB` HugePages)* |
| **Warm `S300` `c=16` (`RW / RO`)** | `1,543.78` / `8,414.76` | **`1,616.18 (9.900 ms)` / `9,190.45`** | `1,605.91 RW` | **`+4.7%` RW / `+9.2%` RO** *(post-CKPT `lz4`: **`+29.7%`** vs `zstd`)* |
| **Streaming `COPY` ETL `w=2` (`batch=2000`)** | `16,566.3 rows/s` (`p99 476.21 ms`) | `20,182.4 rows/s` (`p99 232.24 ms`) | **`20,650.4 rows/s` (`p99 206.26 ms`)** | **`+24.7%` throughput, `-56.7%` p99 tail** |
| **Streaming `COPY` ETL `w=4` (`batch=2000`)** | `38,368.0 rows/s` (`p99 254.52 ms`) | `38,800.2 rows/s` (`p99 247.36 ms`) | **`39,467.2 rows/s` (`p99 228.94 ms`)** | **`+2.9%` throughput, `-10.1%` p99** (`0` errors) |
| **45 s 3-Lane Mixed-Pipeline Soak** *(S300 `c=8` RW + `2× COPY` + `50M`-row OLAP)* | `784.01 TPS (10.20 ms)` · `12,571/s` COPY · `5` OLAP (`9,322 ms`) · `1` MSI timeout | `1,040.20 TPS (7.69 ms)` · `12,280/s` COPY · `5` OLAP (`9,087 ms`) · `0` GMAC ov / `0` MSI | **`1,064.33 TPS (7.52 ms)` · `11,474/s` COPY · `6` OLAP (`8,162 ms`)** | **`+35.8%` OLTP, `-12.4%` OLAP lat, `0` MSI / GMAC faults** |
| **60 s 3-Lane Mixed Soak (1 Hz Telemetry)** | — | **`1,015.27 TPS` · `726k` COPY rows (`0` errs) · `12` OLAP (`5,048.7 ms` mean, `-45.8%`)** | — | **`sfctemp 35.85–38.69 °C` (`36.53 °C` mean), NVMe `26–28 °C`, `MemAvail >= 3,089 MiB`** |

### B. Canonical 32-Pass `50M`-Row (`11 GB`) Cold-Cache `io_method` + `O_DIRECT` Showdown (PyArrow P50)
*(Executed against `brakerrak.brakerrak_io_torture` [`1,351,354` heap blocks, `seed = 20261227`, `shared_buffers = 4GB`, `work_mem = 64MB`, `io_combine_limit = 256kB`, `gather_workers = 3`] with full cold-cache flush between every pass.)*

| Workload (`50M` Rows, Cold Cache) | `io_method` & Mode | EIC | `N` | P50 Exec (ms) | Stddev (ms) | NVMe Read (MiB/s) | I/O Wait (ms) | HW IPC | Context Switches | LLC Load Misses | Speedup vs. `sync (0)` |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Bitmap Heap Scan (`991,093` blks)** | `sync` (strict blocking) | `0` | `3` | `92,395.85` | `1,476.21` | `83.1` | `79,474.0` | `0.57` | `567,801` | `1.50B` | `1.00×` |
| **Bitmap Heap Scan (`991,093` blks)** | `worker` (`io_workers=3`) | `16` | `1` | `262,377.04` | — | `29.4` | `246,612.0` | `0.56` | `785,058` | `1.81B` | `0.35×` *(PLDA MSI storm)* |
| **Bitmap Heap Scan (`991,093` blks)** | `sync` (`posix_fadvise`) | `16` | `3` | `50,402.98` | `454.89` | `150.9` | `24,917.9` | `0.54` | `24,865` | `1.35B` | `1.83×` |
| **Bitmap Heap Scan (`991,093` blks)** | **`io_uring` (buffered, default)** | **`16`** | **`3`** | **`46,889.27`** *(min `42.62 s`)* | `4,289.95` | **`161.8`** *(peak `177.6`)* | `24,327.1` | `0.44` | `988,255` | `1.61B` | **`1.97×`** *(**`5.60×`** vs. `worker`)* |
| **Bitmap Heap Scan (`991,093` blks)** | **`io_uring + O_DIRECT`** | **`16`** | **`3`** | **`38,615.43`** *(min `38.53 s`)* | **`522.88`** | **`195.8`** *(peak `196.0`)* | **`13,437.5`** | **`0.55`** | **`22,333`** | **`712.6M`** | **`2.39×`** *(**`-97.7%` ctx-sw, `-55.9%` LLC!**)* |
| **Bitmap Heap Scan (`991,093` blks)** | `io_uring + O_DIRECT` | `32` | `3` | `42,435.87` | `65.00` | `178.7` | `17,081.5` | `0.50` | `22,950` | `715.0M` | `2.18×` *(proves `eic=16` > `32` by `+9.9%`)* |
| **Parallel Seq Scan (`1,351,354` blks)** | `sync` (kernel readahead) | `0` | `3` | `57,969.46` | `219.93` | `179.3` | `87,011.7` | `0.60` | `74,372` | `1.52B` | `1.00×` |
| **Parallel Seq Scan (`1,351,354` blks)** | `sync` (`posix_fadvise`) | `16` | `3` | `59,391.22` | `766.53` | `175.1` | `88,898.8` | `0.59` | `73,383` | `1.59B` | `0.98×` |
| **Parallel Seq Scan (`1,351,354` blks)** | `worker` (`io_workers=3`) | `16` | `1` | `52,712.30` | — | `196.6` | `726.2` | `0.57` | `110,271` | `1.56B` | `1.10×` |
| **Parallel Seq Scan (`1,351,354` blks)** | `io_uring` (buffered) | `16` | `3` | `56,686.23` *(min `56.13 s`)* | `1,393.61` | `183.3` *(peak `185.1`)* | `41,045.8` | `0.53` | `137,311` | `1.61B` | `1.02×` |
| **Parallel Seq Scan (`1,351,354` blks)** | **`io_uring + O_DIRECT` (#1)** | **`16`** | **`3`** | **`46,488.55`** *(min `46.27 s`)* | **`222.63`** | **`222.8`** *(peak `223.8`)* | **`36,298.3`** | **`0.57`** | **`22,224`** | **`774.9M`** | **`1.25×`** *(**`-83.8%` ctx-sw, `-52.0%` LLC!**)* |
| **Parallel Seq Scan (`1,351,354` blks)** | `io_uring + O_DIRECT` | `32` | `3` | `46,857.74` | `102.24` | `221.0` | `36,064.5` | `0.57` | `22,401` | `812.8M` | `1.24×` |

### C. Race-Car Footprint, Quiescent Efficiency, Pass-2 Idempotency & Golden Image Summary
* **Race-Car Footprint:** `2,813 MiB → 696 MiB` clean rootfs (**`-75.3%`**), `570 → 385` installed packages (**`-32.5%`**), **`1` loaded kernel module (`dm_mod`)**, **`10` running services** (`9` headless), strictly **`:22` & `:5432`** open.
* **Quiescent Hardware Efficiency (10 s `perf stat -a`):** **`882,483,939` cycles (`-70.0%` vs. `VF2:BlackDrive`'s `2.93B`)**, `468,695,646` instructions (`0.53 IPC`), `9,585,148` LLC-load-misses, `2,440` context-switches, `103` CPU migrations, `sfctemp = 36.32 °C`, NVMe `27 °C`.
* **Convergence & Day-1 ORT:** **`62 [SKIP]`** on full Pass-2 `sudo brakerrak --role brakerbox --tune slonik18 --no-apt-update` (zero restarts, zero rewrites), and **`11/11 [PASS]` Day-1 ORT** (`ORT-01`..`ORT-06` + `ORT-D1_NVME_4KN=4096`, `ORT-D1_NVME_XFS_MOUNT=ext4`, `ORT-D1_POSTGRES_ACTIVE=active`, `ORT-D1_POSTGRES_IO_URING=io_uring`, `ORT-D1_VM_HUGEPAGES=2176/on`; `0` kernel bus errors).
* **Golden Appliance Image:** `drewvlabs-brakerbox-vf2-slonik18-debian-13-riscv64.img.zst` — **`195 MiB`** (`zstd -19 -T0`, `2,610 MiB` raw [`20,536` files, `692.7 MiB` ext4 + `+1536 MiB` headroom, `zerofree` + `/boot` zeroed], `7.48%` ratio, `[BRAKERRAK:AUDIT:OK]`, SHA-256 `6b38d112ef9c1d5422b6ab5191c72059db2ce38fc1b79c10b159b91bf9c9b5e8`).

---

## 5. Installation & Deployment

*See the [BrakerRak README](../../../../../README.md) for CLI installation and RVDK PostgreSQL 18.7 catalog details.*

### Option A — Flash the Pre-Built Race-Car Golden Image (microSD)
```bash
# 1. Flash the verified 195 MiB microSD Golden Image (GPT auto-expands on first boot)
brakerrak flash vf2-slonik18 sd <disk> --from-staging --ssh-key auto

# 2. Insert the microSD card into VisionFive 2 v1.3B alongside a dedicated M.2 NVMe,
#    connect 1GbE (eth0), and power on (full cold boot).
#    Default account: braker (password: raktime! -> change immediately with passwd).

# 3. Activate the dedicated M.2 NVMe (4Kn Single-LV vg_braker/lv_pgdata 85%VG +
#    fresh PostgreSQL 18.7 io_uring cluster with 4GB Sv39 HugePages & LAN pg_hba):
sudo brakerrak init-payload

# 4. Validate live edition status and Day-1 Operational Readiness Test (11/11 [PASS]):
sudo brakerrak deeptune --role brakerbox --tune slonik18 status
sudo brakerrak ort --stage day1-post-forge
```

### Option B — Converge an Existing VisionFive 2 Debian Node from Scratch
```bash
# 1. Provision & converge the complete BrakerBox-VF2:Slonik18 Race-Car build
#    (RVDK Day-0 JH7110 BSP + Single-LV 4Kn NVMe + PG 18.7 io_uring + Slonik18 DeepTune & Race-Car Trim)
sudo brakerrak --role brakerbox --tune slonik18 --hostname brakerbox-vf2 --subnet 192.0.2.0/24

# 2. Verify Pass-2 idempotency (62 [SKIP]) and inspect live telemetry
sudo brakerrak --role brakerbox --tune slonik18 --hostname brakerbox-vf2 --subnet 192.0.2.0/24 --no-apt-update
sudo brakerrak deeptune --role brakerbox --tune slonik18 status

# 3. Capture Day-1 Operational Readiness Test (11/11 [PASS])
sudo brakerrak ort --stage day1-post-forge
```
> **Hardware Reboot Note:** StarFive VisionFive 2 v1.3B boards with an active M.2 PCIe payload can stall in OpenSBI/PCIe reset during a software warm `systemctl reboot`. Perform a full power cycle when rebooting bare-metal nodes.

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-VF2:Slonik18 Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-vf2"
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

#### 2. `/etc/sysctl.d/96-brakerbox-vf2-slonik18.conf`
```ini
# DREW-V Labs // BrakerBox-VF2:Slonik18 Kernel VM, Sv39 HugePages & Pure-SQL Network Tuning
vm.dirty_background_bytes = 33554432
vm.dirty_bytes = 134217728
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1

# Exact Sv39 2MB HugePages reservation for dedicated pure-PG shared_buffers (4GB on 8GB VF2)
vm.nr_hugepages = 2176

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

#### 3. `/etc/postgresql/18/main/conf.d/99-z-brakerbox-vf2-slonik18.conf`
```ini
# DREW-V Labs // BrakerBox-VF2:Slonik18 Pure PostgreSQL 18.7 io_uring Tuning (8 GiB Profile)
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
io_workers = 3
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

autovacuum_max_workers = 3
autovacuum_naptime = 30s
autovacuum_vacuum_cost_limit = 600
autovacuum_vacuum_scale_factor = 0.05
autovacuum_analyze_scale_factor = 0.02

random_page_cost = 1.1
seq_page_cost = 1.0
default_statistics_target = 200
jit = off
```

#### 4. `/etc/udev/rules.d/61-brakerbox-vf2-slonik18-storage.rules`
```udev
# DREW-V Labs // BrakerBox-VF2:Slonik18 Dual-Media Storage Queue Tuning
# Order matters on Linux 6.12+: add_random resets read_ahead_kb via queue_limits_commit_update, so read_ahead_kb is strictly LAST.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/io_timeout}="3000", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
```

#### 5. `/etc/modprobe.d/95-brakerbox-vf2-slonik18-blacklist.conf`
```ini
# DREW-V Labs // BrakerBox-VF2:Slonik18 Race-Car Kernel Module Blacklist (Pure PostgreSQL)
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
