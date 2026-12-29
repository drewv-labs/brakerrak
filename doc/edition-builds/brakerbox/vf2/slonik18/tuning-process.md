<div align="center">

# BrakerBox-VF2:Slonik18 — Tuning, Diagnosis & Validation Engineering Log

*Bare-Metal Systems Engineering Record for `StarFive VisionFive 2 v1.3B` (`JH7110`) Pure PostgreSQL 18.7 `io_uring` Mixed-Pipeline Edge Database Edition*

</div>

---

## 1. Document Purpose & Experimental Method

This document is the complete bare-metal engineering record behind the compiled **`BrakerBox-VF2:Slonik18`** Race-Car edition ([build.md](./build.md) | [brakerbox-vf2-slonik18.sh](../../../../../src/deeptune/brakerbox-vf2-slonik18.sh)). Rather than publishing only final parameters, it records the exact clean pure-PostgreSQL baseline, all five single-variable Phase 1 ablations, the 32-pass cold-cache PyArrow `io_method` + `O_DIRECT` showdown, the Phase 2 Race-Car trim and zero-regression parity audit, five root-cause postmortems (including eight honest reversions where `SiFive U74` silicon physics contradicted common server heuristics), and Phase 3 convergence (`62 [SKIP]`, `11/11 [PASS]` Day-1 ORT, and the `195 MiB` Golden Image capture).

### Core Experimental Invariants
1. **Strict Three-Phase Discipline:** Phase 1 completed all bare-metal synthetic mixed-pipeline ablations and verified the converged database stack *before* Phase 2 touched a single package. Phase 3 compiled `brakerbox-vf2-slonik18.sh`, verified Pass-2 idempotency and Day-1 ORT, and captured the Golden Image only *after* Phase 2 parity passed.
2. **External RISC-V Load Generation:** All LAN `ping`, `iperf3`, `pgbench -M prepared` (`Scale 100` `1,503 MB` & `Scale 300` `4,494 MB`), concurrent streaming `COPY` ETL (`batch = 2000`), and 3-lane simultaneous mixed-pipeline soaks (`OLTP + 2× COPY + 50M-row OLAP`) were driven over switched 1GbE from an external bare-metal **`Milk-V Titan V1.2`** load generator (`UltraRISC UR-DP1000`, 8× 4-Wide OoO harts @ `2.0 GHz`, `64 GiB` DDR4 ECC), ensuring zero client CPU contamination on the `VisionFive 2` device under test.
3. **Cold-Cache & PyArrow Statistical Rigor:** All `50,000,000`-row (`11 GB`, `brakerrak.brakerrak_io_torture`) `io_method` + `O_DIRECT` showdown passes stopped PostgreSQL, ran `sync && echo 3 > /proc/sys/vm/drop_caches`, restarted PostgreSQL, reset `pg_stat_*`, captured `EXPLAIN (ANALYZE, BUFFERS, TIMING, WAL, FORMAT JSON)` alongside SBI hardware PMU counters (`cycles`, `instructions`, `LLC-load-misses`, `context-switches`), and aggregated `N = 3` randomized passes (`seed = 20261227`) via PyArrow (`src/benchmarks/analyze_showdown.py`).
4. **Honest Measurement Over Cargo-Culting:** Every candidate optimization — including `shared_buffers = 4.5GB`, `wal_compression = off`, `vm.dirty_bytes = 64M/256M`, `4 MiB` TCP buffers, `net.core.busy_poll = 50`, `backend_flush_after = 256kB`, `commit_delay = 100`, `shared_preload_libraries = 'pg_stat_statements'`, and PCIe `MRRS = 4096 B` — was empirically tested on real `JH7110` silicon and **reverted whenever it regressed throughput, tail latency, or stability**.

---

## 2. Phase 0 — Silicon Reconnaissance & Clean Pure-PG Stock Baseline

### 2.1 Bare-Metal Platform Provenance (`StarFive VisionFive 2 v1.3B`)

| Subsystem | Observed Hardware / Kernel Property | Pure-PG `Slonik18` Implication |
| :--- | :--- | :--- |
| **Board / SoC** | `StarFive VisionFive 2 v1.3B` (`StarFive JH7110`) | 4× `SiFive U74-MC` (2-Wide In-Order) @ `1,500 MHz` (`performance` governor) |
| **ISA / MMU** | `rv64imafdc zba zbb zca zcd zicntr zicsr zifencei zihpm`, `Sv39` | Scalar In-Order cores; `2 MB` HugePages active (`CONFIG_HUGETLBFS=y`); `jit = off` mandatory |
| **Cache Hierarchy** | `32 KiB L1I + 32 KiB L1D` per hart; **single unified `2 MiB` shared L2 (`CCACHE`)** | Small shared LLC penalizes cross-core IPIs (`RPS`, `rq_affinity=2` on NVMe) and oversized `4 MiB` socket buffers |
| **System Memory** | `7,890 MiB` (`8,079,824 kB`) usable LPDDR4 (`1,536 MiB` CMA), `0` swap | Without NFS-Ganesha (`2.5 GiB`) or `PigeonCoop` (`384 MiB`), PG can unlock **`4 GB`** `shared_buffers` (`2,176` HugePages) with `3.1 GiB` free |
| **OS & Kernel** | Debian `forky/sid`, `Linux 6.12.5-starfive #70SF SMP riscv64` | Built-in `CONFIG_IO_URING=y`, `CONFIG_EXT4_FS=y`, `CONFIG_TCP_CONG_CUBIC=y`, `CONFIG_NET_SCH_FIFO=y`; omits `xfs`, `THP`, `tcp_bbr`, `sch_fq_codel`, `sch_htb` |
| **Boot Media** | `128 GB` microSD (`mmcblk1`, GPT `p1..p4`, `ext4` `/`) | `DW MMC` `PLIC IRQ 71, 79`; isolated onto `CPU 2` with `noatime,nodiratime,commit=60` and `32M` journald |
| **Payload NVMe (PCIe1)** | **`1 TB WD_BLACK SN770`** (`15b7:5017`, FW `731100WD`, `nvme0n1`) | PLDA XpressRich-AXI Gen2 ×1 (`5.0 GT/s`, `MaxPayload 128 B`, `MRRS 512 B`), `MDTS=8` (`1024 KiB`), DRAM-less **`32 MiB` HMB**, native **`4Kn` (`4096 B`)** |
| **Single-LV Storage** | `vg_braker` (`931.51 GiB`) → `lv_pgdata` (`791.78 GiB = 85%VG`) + `139.73 GiB` (`15%VG`) reserve | `4Kn ext4` (`dioread_nolock,delalloc,journal_checksum,barrier,data=ordered`); `lv_nfsvault` removed and `btrfs` unloaded/blacklisted |
| **PostgreSQL 18.7** | `18.7-1.pgdg+5` (`GCC 16.2.0-8 -O3 -march=rv64gc_zba_zbb -mcpu=sifive-u74`) | Linked with `liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`, `libicu78`, `libnuma1`; `pg_test_timing -d 3` = **`339.65 ns/loop`** (`99.996% < 2 µs`) |
| **Primary NIC (`eth0`)** | `starfive-dwmac` (`stmmac` + `YT8531` PHY), `PLIC IRQ 15–17` | Stock `512/512` rings (max `1024/1024`), stock `rx-usecs=206 / tx-usecs=5000 / tx-frames=25`, `IRQ → CPU 0` |

### 2.2 Clean Pure-PG Stock RVDK Baseline (Before Phase 1 DeepTune)
After stripping prior `BlackDrive` broker artifacts (`lv_nfsvault` removed, `nfs-ganesha`/`rpcbind`/`pigeoncoop`/`pigeoneer` disabled, `btrfs`/`venc`/`vdec`/`jpu` unloaded, only `dm_mod` loaded and `:22`/`:5432` listening), we captured the Stock RVDK pure-PostgreSQL baseline (`2 GB` `shared_buffers`, `wal_compression = zstd`, stock `10%/20%` VM dirty ratios, stock `eth0` `512/512` `206/5000/25` on `CPU 0`):
* **Network:** Ping `0.191 / 0.378 / 0.466 / 0.041 ms`; 1-stream `IN 893.54 Mbps` (`292` retrans) / `OUT 806.95 Mbps` (`286` retrans); 4-stream bidir `889.16 / 899.74 / 1,788.90 Mbps` (`+828` `rx_gmac_overflow`).
* **Warm `S100` (`1,503 MB`) OLTP (`RW / RO`):** `c=1` `193.65 / 1,223.59` | `c=4` `601.81 / 6,157.23` | `c=8` `1,250.66 / 12,441.87` | `c=16` `1,433.15 / 16,976.44` | `c=32` `1,411.75 / 13,546.63`.
* **Warm `S300` (`4,494 MB`) OLTP (`RW / RO`):** `c=1` `230.12 / 1,150.38` | `c=8` `1,338.82 / 9,317.13` | `c=16` `1,543.78 / 8,414.76`.
* **Streaming `COPY` (`batch=2000`):** `w=2` `16,566.3 rows/s` (`p99 476.21 ms`); `w=4` `38,368.0 rows/s` (`p99 254.52 ms`).
* **45 s 3-Lane Mixed-Pipeline Soak (`S300 c=8 RW + 2× COPY + 50M-row OLAP`):** `784.01 TPS` (`10.204 ms`) | `12,571 rows/s` COPY | `5` OLAP queries (`9,322 ms` mean) | **`1` PLDA NVMe lost-MSI timeout**.

---

## 3. Phase 1 — Five Controlled Bare-Metal DeepTune Ablations

### 3.1 Ablation 1 — Storage Queues, `ext4` Integrity & HMB-Matched VM Writeback (`32M/128M` vs. `64M/256M`)
After verifying `4Kn ext4` mount flags (`dioread_nolock,delalloc,journal_checksum,barrier,data=ordered`) and converging dual-media queues (`nvme0n1`: `none / rq_affinity=1 / io_timeout=3000 / add_random=0 / read_ahead_kb=256`, `APST=0 / PS=0`, stock `MRRS=512 B`; `mmcblk1`: `none / rq_affinity=2 / add_random=0 / read_ahead_kb=512`, `/` `noatime,nodiratime,commit=60`), we ablated VM dirty writeback bounds directly against streaming `COPY` and post-checkpoint `Scale 300` OLTP:

| VM Dirty Writeback Policy | `COPY w=2` (`batch=2000`) | `COPY w=2` p99 | `COPY w=4` (`batch=2000`) | `COPY w=4` p99 | Post-CKPT `S300 c=16` RW | Verdict |
| :--- | ---: | ---: | ---: | ---: | ---: | :--- |
| Stock (`dirty_background_ratio=10% / dirty_ratio=20%`) | `16,566.3 rows/s` | `476.21 ms` | `38,368.0 rows/s` | `254.52 ms` | — | Unbounded burst writeback spikes |
| `64 MiB / 256 MiB` (`67108864 / 268435456`) | `16,640.6 rows/s` | `409.08 ms` | `35,274.4 rows/s` | `344.63 ms` | `989.60 TPS (16.168 ms)` | Overflows SN770 `32 MiB` HMB before flush |
| **`32 MiB / 128 MiB` (`33554432 / 134217728` — WINNER)** | **`20,182.4 rows/s` (`+21.8%`)** | **`232.24 ms` (`-51.2%`!)** | **`38,157.2 rows/s`** *(post-trim `39,467.2`)* | **`246.37 ms`** *(post-trim `228.94 ms`)* | **`1,095.97 TPS` (`+10.7%` vs. `64M/256M`)** | **Exact match to SN770 `32 MiB` HMB** |

**Mechanism:** Starting background writeback at `32 MiB` (`vm.dirty_background_bytes = 33554432`) aligns Linux flusher cadence directly with the `WD_BLACK SN770`'s `32 MiB` Host Memory Buffer, preventing `64–256 MiB` dirty page waves from stalling synchronous `COPY` commits and `Scale 300` checkpoints behind SLC-cache drain.

### 3.2 Ablation 2 — Unlocked Pure-PG `shared_buffers` & `Sv39` `2 MB` HugePages Sweep (`2 GB → 4.5 GB`)
Unlike `VF2:BlackDrive` (which caps `shared_buffers` at `2 GB` to leave room for NFS-Ganesha's `2.5 GiB` page cache and `PigeonCoop`), `VF2:Slonik18` runs PostgreSQL exclusively. We swept `shared_buffers` and `vm.nr_hugepages` across four operating points on `8 GiB` LPDDR4 (`7,890 MiB` usable):

| `shared_buffers` (`Sv39` `2 MB` HugePages) | Cold `S300 c=16` (`RW / RO`) | Warm `S300 c=8` (`RW / RO`) | Warm `S300 c=16` (`RW / RO`) | Warm `S100 c=8` (`RW / RO`) | Buffer Hit % | `MemAvail` | Verdict |
| :--- | :--- | :--- | :--- | :--- | ---: | ---: | :--- |
| `2 GB` (`1,155` HP) | `994.0 / 5,293.8` | `825.7 / 5,949.2` | `882.8 / 6,519.4` | `551.1 / 6,783.3` | `88.64%` | `5,161 MiB` | Under-utilizes LPDDR4 on pure-PG node |
| `3 GB` (`1,664` HP) | `1,124.8 / 6,155.6` | `1,001.7 / 5,900.5` | `983.5 / 6,931.8` | `793.8 / 5,766.4` | `89.98%` | `4,182 MiB` | Mid-curve; still double-buffering `S300` |
| **`4 GB` (`2,176` HP — EXACT PEAK)** | **`1,024.4 / 6,386.4 (+20.6%)`** | **`1,212.1 (+46.8%) / 8,153.9 (+37.1%)`** | **`1,338.1 (+51.6%) / 9,990.5 (+53.2%)`** | **`1,103.7 (+100.3%) / 7,879.4`** | **`90.70%`** | **`3,165 MiB`** | **WINNER: `2,151` used + `25` spare HP; `3.1 GiB` free** |
| `4.5 GB` (`2,432` HP — REJECTED) | — | `1,214.8 / 6,919.4 (-15.1%!)` | `1,275.1 (-4.7%) / 9,725.3 (-2.7%)` | — | — | `2,652 MiB` | Past knee: starves OS cache & PG `work_mem` |

**Takeaway:** `4 GB` (`2,176 × 2 MB` `Sv39` HugePages) is the sharp global optimum on an `8 GiB` VisionFive 2: it holds `100%` of `Scale 100` (`1.5 GB`) plus `~89%` of `Scale 300` (`4.5 GB`) directly in zero-TLB-thrash `2 MB` HugePages while retaining `3.1 GiB` for kernel dentry/inode caches, `io_uring` rings, and parallel `64 MB` `work_mem` workers.

### 3.3 Ablation 3 — 3-Way PLIC IRQ Isolation & Pure-SQL `starfive-dwmac` Coalescing / `busy_poll` / TCP Sweep
In addition to steering `eth0` (`IRQ 15–17`) → `CPU 3` and `dw-mci` (`IRQ 71, 79`) + `ttyS0` → `CPU 2`, live `/proc/interrupts` inspection caught `17030000.power-controller` (`IRQ 12`) firing periodically on `CPU 0`; pinning it to `CPU 2` made `CPU 0` **100% exclusive to NVMe PCIe1 MSI-X**.

Next, because `Slonik18` serves small low-latency PostgreSQL wire-protocol frames rather than `1 MiB` NFS bulk transfers, we swept six `starfive-dwmac` profiles (with `1024/1024` rings and `RPS=0 / XPS=0`), followed by a hot 3-way tie-breaker across the top candidates:

| Pure-SQL NIC Profile (`eth0`, `1024/1024`, 3-Way PLIC IRQ) | Ping RTT (`avg`) | `S100 c=1` (`RO / RW`) | `S100 c=8` (`RO / RW`) | `S100 c=16` (`RO / RW`) | 1-Stream / 4-Stream Bidir | Verdict |
| :--- | ---: | :--- | :--- | :--- | :--- | :--- |
| Stock (`512/512`, `206/5000/25`, `IRQ→CPU0`, `212K`) | `0.378 ms` | `1,223.6 / 193.7` | `12,441.9 / 1,250.7` | `16,976.4 / 1,433.2` | `894/807` · `1,788.9` (`+828` ov) | Baseline |
| `49/250/16` (`2 MiB` TCP, `bp=0` — `BlackDrive` tune) | `0.166 ms` | `2,734.0 / 350.7` | `17,157.4 / 1,695.2` | `16,634.4 / 1,686.8` | `940 / 941` | Strong general broker knee |
| `49/128/8` (`2 MiB` TCP, `bp=0`) | `0.163 ms` | `2,791.5 / 339.1` | `14,220.9 / 1,551.4` | `15,445.0 / 1,545.4` | — | Worse batching at `c=8..16` |
| **`32 (hw 31)/128/8` (`2 MiB` TCP, `bp=0` — PURE-SQL WINNER)** | **`0.159 ms`** *(post-trim **`0.133 ms`**)* | **`2,922.9 (0.342 ms) / 372.8 (2.683 ms)`** | **`17,277.8 (0.463 ms) / 1,663.2`** | **`16,677.0` RO** | **`931.6 (0r) / 941.1` · `1,802.8`** | **Best pure-SQL latency + `0` GMAC ov on mixed soak** |
| `32/128/8` + `busy_poll=50` *(REJECTED)* | — | — | — | **`12,491 RO (-25.8%!)`** | **`1,252 Mbps (-30.6%!)`** (`+1,980` ov) | Spin-polling starves 2-wide U74 harts |
| `32/128/8` + `4 MiB` TCP buffers *(REJECTED)* | — | — | `-4.0%` RO | — | **`-11.4%` bidir** | Exceeds `2 MiB` shared L2 cache |
| `rx-usecs=20` *(HW FLOOR)* | — | — | — | — | — | `starfive-dwmac` hardware floor clamps to `31 µs` |

### 3.4 Ablation 4 — `wal_compression` (`zstd` vs. `lz4` vs. `off`) on 2-Wide In-Order `SiFive U74`
On scalar in-order `SiFive U74` cores without vector crypto/compression instructions, `zstd` full-page-image (FPI) compression after checkpoints consumes disproportionate CPU cycles, while `off` saturates PCIe Gen2 ×1 WAL writes. A strict post-checkpoint three-way ablation settled the optimum decisively:

| `wal_compression` | Post-CKPT `S100 c=16` RW (Latency / WAL) | Post-CKPT `S300 c=16` RW (Latency / WAL) | Streaming `COPY w=4` (`p99`) | Verdict |
| :--- | :--- | :--- | :--- | :--- |
| `zstd` (RVDK / `BlackDrive` default) | `1,464.77 TPS` (`10.923 ms`, `40.90 MiB`) | `1,146.53 TPS` (`13.955 ms`, `59.72 MiB`) | `39,139.4 rows/s` (`248.45 ms`) | CPU-bound on 2-wide in-order U74 |
| **`lz4` (DECISIVE WINNER)** | **`1,719.19 TPS` (`+17.4%`, `9.307 ms`, `94.73 MiB` = `4.09×` < `off`)** | **`1,487.48 TPS` (`+29.7%!`, `10.756 ms`, `120.65 MiB` = `4.35×` < `off`)** | **`38,800.2 rows/s` (`247.36 ms`)** | **Optimal compute-vs-I/O balance on U74** |
| `off` *(REJECTED)* | `1,788.80 TPS` (`387.00 MiB` WAL) | `1,485.77 TPS` *(slower than `lz4`! `524.89 MiB`)* | **`31,640.5 rows/s (-18.5%!)`, `p99 618.94 ms` (`2.5×` worse!)** | Saturates Gen2 ×1 write path during `COPY` |

### 3.5 Ablation 5 — Mixed-Pipeline Parallelism, `backend_flush_after`, `commit_delay` & `pg_stat_statements`
We ablated the final four PostgreSQL 18.7 mixed-pipeline knobs individually and kept only verified winners:

| Parameter Ablated | Baseline Value | Candidate Value | Measured Impact | Decision |
| :--- | :--- | :--- | :--- | :--- |
| **`max_parallel_workers_per_gather`** *(45 s 3-lane mixed soak)* | `2` | **`3`** | OLTP `1,009.0 → 1,021.5 TPS` (`+1.2%`), COPY `12,023 → 12,533/s` (`+4.2%`), **OLAP `5 → 10` queries (`2.0×`), mean `9,347.8 → 4,547.4 ms` (`-51.2%`!)** | **KEEP `3`** |
| **`backend_flush_after`** | **`0`** | `256kB` | `S100 c=1` RW crashed **`-32.9%`** (`378.2 → 253.8 TPS`); `COPY w=2` crashed **`-27.1%`** (`20,468 → 14,921 rows/s`) | **REVERT → `0`** |
| **`commit_delay`** | **`0`** | `100` (`100 µs`) | `S100 c=1` RW `-6.8%` (`378.2 → 352.3`), `c=8` `-3.2%` (`1,848.0 → 1,789.3`), `c=16` `-2.7%` (`1,825.8 → 1,776.5`) | **REVERT → `0`** |
| **`shared_preload_libraries`** | **`''` (empty)** | `'pg_stat_statements'` | `S100 c=1` RO crashed **`-20.5%`** (`2,420.4 → 1,924.3`), `c=8` RO **`-11.4%`** (`13,480.1 → 11,948.0`), `c=16` RW **`-10.3%`** (`1,921.9 → 1,723.9`) | **REVERT → `''`** *(opt-in only)* |

---

## 4. Canonical 32-Pass `50M`-Row Cold-Cache `io_method` + `O_DIRECT` Showdown (PyArrow Verified)

To verify `io_uring` scaling under `Slonik18`'s unlocked `4 GB` `shared_buffers` + `work_mem = 64MB` + `io_combine_limit = 256kB` profile, we ran **32 cold-cache passes** (`seed = 20261227`) against `brakerrak.brakerrak_io_torture` (`50,000,000` rows, `11 GB`, `1,351,354` heap blocks) and aggregated all JSON plans + SBI PMU counters with `src/benchmarks/analyze_showdown.py`:

* **Buffered `io_uring` (`eic = 16`, Production Default):** Beats strict blocking `sync (eic=0)` by **`1.97×`** on Bitmap Heap Scan (`46,889.27 ms` P50, `42,615.38 ms` min vs. `92,395.85 ms`) and beats `io_method = worker` (`262,377.04 ms` under JH7110 PLDA MSI-X contention) by **`5.60×`**.
* **`io_uring + O_DIRECT` (`debug_io_direct = 'data'`, `eic = 16`):** Achieves #1 performance on both workloads — **`38,615.43 ms` (`195.8 MiB/s`, `2.39×` vs. `sync eic=0`, `6.79×` vs. `worker`)** on Bitmap Heap Scan and **`46,488.55 ms` (`222.8 MiB/s`, `1.25×`)** on Parallel Seq Scan — while eliminating double-buffering across JH7110's `2 MiB` L2 to cut **LLC-load-misses by `-55.9%` (`1.61B → 712.6M`) / `-52.0%` (`1.61B → 774.9M`)** and **context switches by `-97.7%` (`988k → 22.3k`) / `-83.8%` (`137k → 22.2k`)**, lifting Bitmap IPC **`+25.0%`** (`0.44 → 0.55`).
* **DRAM-Less `32 MiB` HMB Proof (`eic = 16` vs. `32`):** Raising `effective_io_concurrency` from `16 → 32` under `O_DIRECT` slowed Bitmap Heap Scan by **`+9.9%`** (`38,615.4 → 42,435.9 ms`, `195.8 → 178.7 MiB/s`, IPC `0.55 → 0.50`) and Seq Scan by `+0.8%` — confirming **`effective_io_concurrency = 16`** as the exact SN770 `32 MiB` HMB knee.
* **Why Buffered `io_uring` Remains Production Default:** `debug_io_direct` is a PostgreSQL developer GUC that disables OS page cache for working sets slightly exceeding `shared_buffers` (like `Scale 300` `4.5 GB`). Buffered `io_uring` (`eic=16, io_combine_limit=256kB`) is therefore the safe production default, with `debug_io_direct = 'data'` documented for dedicated cold-scan analytical runs.

*(See [build.md Section 4.B](./build.md#b-canonical-32-pass-50m-row-11-gb-cold-cache-io_method--o_direct-showdown-pyarrow-p50) for the full 12-row PyArrow P50 table.)*

---

## 5. Phase 2 — Race-Car Bloat & Image Trim + Post-Trim Zero-Regression Parity

Only after all Phase 1 ablations and the 32-pass showdown were complete did we execute the Race-Car strip:
1. **Installed `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`** and lightweight appliance utilities (`gdisk`, `cloud-guest-utils`, `zerofree`).
2. **Pinned 46 Core Runtime & RVDK Pass-2 Packages:** `postgresql-18`, `postgresql-client-18`, `liburing2`, `liblz4-1`, `libzstd1`, `libicu78`, `libnuma1`, `lvm2`, `xfsprogs` *(kept for `rvdk mods/nvme-4kn` Pass-2 `[SKIP]`)*, `e2fsprogs`, `parted`, `nvme-cli`, `network-manager`, `ethtool`, `pciutils`, `nftables`, `git`, `gnupg`, `python3`, `zstd`, `rsync`, `linux-perf`, `btop`, `jq`, `bc`, `openssl`, `lz4`.
3. **Surgical Bloat Purge (`570 → 385` packages, `-32.5%`):** Purged NFS-Ganesha, `rpcbind`, Mosquitto, `btrfs-progs`, StarFive GPU/VPU/ISP/WiFi/BT/Audio stacks, Docker/containerd, Mesa/LLVM-19/22/Clang, GCC-16/headers/`*-dev` toolchains, `man-db`/`groff`, `iperf3`/`fio`/`sysstat`/`apparmor`/`cron`/`rocm-smi`, and `exim4` + `bsd-mailx` + `gpg-wks-server` (preventing `courier-mta` replacement).
4. **Filesystem & Service Hygiene:** Stripped docs, manpages, non-EN locales, `/opt/ISP`, `/var/lib/rvdk/bundles` (`31 MiB`), stale SD `/var/lib/postgresql/18/main` (`40 MiB`), `/etc/ganesha`, `/etc/pigeoncoop`, and `/usr/local/bin/pigeoncoop` (`13 MiB`); blacklisted `venc/vdec/jpu/pvrsrvkm/btrfs/WiFi/BT`; masked 24 unused units/sockets/timers.

### Footprint Reduction & Post-Trim Parity Proof
| Metric | Pre-Trim Phase 1 | Post-Trim Phase 2 (`VF2:Slonik18`) | Delta |
| :--- | :--- | :--- | :--- |
| **Clean Rootfs Used (`mmcblk1p4`)** | `2,813 MiB` | **`696 MiB`** | **`-75.3%` (`-2,117 MiB`)** |
| **Installed Debian Packages** | `570` | **`385`** | **`-32.5%` (`-185` pkgs)** |
| **Loaded Kernel Modules / Open Ports** | `11+` / `:22, :5432` | **`1` (`dm_mod`) / `:22, :5432`** | Strictly pure-PG kernel surface |
| **Running Services / 10 s Idle Cycles** | `20` / `2.93B` (`BlackDrive`) | **`10` (`9` headless) / `882.5M`** | **`-70.0%` quiescent CPU cycles** |
| **LAN Ping RTT (`avg / mdev`)** | `0.159 ms` | **`0.133 ms / 0.017 ms`** | **`-16.4%` faster post-trim (`-64.8%` vs. stock)** |
| **Warm `S100 c=8` (`RW / RO`)** | `1,907.8 / 16,850.5` | **`1,899.4 / 17,003.1`** | Zero regression (`+0.9%` RO) |
| **Streaming `COPY` (`w=2` / `w=4`)** | `20,182/s (232 ms)` / `38,800/s (247 ms)` | **`20,650/s (206 ms)` / `39,467/s (229 ms)`** | **New records on both `w=2` & `w=4`!** |
| **45 s 3-Lane Mixed-Pipeline Soak** | `1,040.2 TPS` / `5` OLAP (`9,087 ms`) | **`1,064.3 TPS` / `6` OLAP (`8,162 ms`)** | **New record (`+35.8%` OLTP vs. stock, `-12.4%` OLAP lat)** |

---

## 6. Five Root-Cause Postmortems

### Postmortem #1 — Live `Sv39` `2 MB` HugePages Fragmentation Trap
* **Symptom:** Raising `vm.nr_hugepages` live from `1,155` → `2,176` (`4.25 GiB`) on a running host with active page cache silently stalled at `1,190` pages (`2.32 GiB`), which causes `huge_pages = on` PostgreSQL startup to fail immediately.
* **Root Cause:** Linux's buddy allocator cannot assemble `2,176` contiguous `2 MB` (`order-9`) `Sv39` frames while unmovable/reclaimable page cache fragments physical LPDDR4.
* **Permanent Fix:** Implemented `_ensure_hugepages()` inside [brakerbox-vf2-slonik18.sh](../../../../../src/deeptune/brakerbox-vf2-slonik18.sh): whenever `HugePages_Total < target`, it executes `sync && echo 3 > /proc/sys/vm/drop_caches && echo 1 > /proc/sys/vm/compact_memory` before retrying `sysctl -w vm.nr_hugepages=${target}` (and stops `postgresql@18-main` prior to compacting during config restarts), guaranteeing `2,176 / 2,176` allocation every time.

### Postmortem #2 — Debian `mail-transport-agent` Replacement Trap (`exim4` → `courier-mta`)
* **Symptom:** Purging `exim4-daemon-light` during Race-Car trim caused APT to auto-install 15 unexpected `courier-mta`, `courier-authdaemon`, `tcl8.6`, and `libperl5.40` packages and open TCP ports `:25`, `:465`, and `:587`!
* **Root Cause:** Installed `bsd-mailx` and `gpg-wks-server` both declare `Depends: default-mta | mail-transport-agent`. Removing `exim4` without removing those two dependents forced Debian's solver to satisfy the virtual dependency with `courier-mta`.
* **Permanent Fix:** Compiled `bsd-mailx`, `gpg-wks-server`, `cron`, `rocm-smi`, `librocm-smi64-1`, and `courier-*` directly into the `exim4` purge transaction in `brakerbox-vf2-slonik18.sh` (preserving `gnupg` intact), enforced by a static pytest guard in [test_edition_deeptune.py](../../../../../tests/test_edition_deeptune.py).

### Postmortem #3 — Pass-2 RVDK Harmony After Race-Car Trim (`racecar-trimmed.stamp`, `xfsprogs` & `btrfs` Mask)
* **Symptom:** Re-running `sudo brakerrak --role brakerbox --tune slonik18` after purging `build-essential` failed inside RVDK Stage 1 (`bootstrap-debian.sh`) attempting to reinstall deleted toolchain packages, while `rvdk mods/nvme-4kn` attempted to check `xfsprogs` and probe `btrfs`.
* **Permanent Fix:** Three coordinated guards ensure **`62 [SKIP]`** on Pass 2:
  1. Write `/var/lib/brakerrak/racecar-trimmed.stamp` so `forge.sh` automatically passes `--skip-upgrade` to RVDK Stage 1.
  2. Pin `xfsprogs` as manual so `mods/nvme-4kn` satisfies its storage tool precondition with `[SKIP]`.
  3. Add `install btrfs /bin/false` to `95-brakerbox-vf2-slonik18-blacklist.conf` so `modprobe btrfs` during Pass 2 never reloads `btrfs` into the kernel.

### Postmortem #4 — Eight Honest Reversions Against `SiFive U74` Silicon Physics
Every tuning myth that degraded real `JH7110` measurements was explicitly reverted and documented:
1. **`shared_buffers = 4.5GB`:** Regressed warm `S300 c=8 RO` `-15.1%` and `c=16 RW` `-4.7%` (starves OS cache + `work_mem`). Kept `4GB`.
2. **`wal_compression = off`:** Crashed `COPY w=4` `-18.5%` and inflated p99 `2.5×` (`618.9 ms`) while writing `4.35×` more WAL (`525 MiB`). Kept `lz4`.
3. **`backend_flush_after = 256kB`:** Crashed `S100 c=1 RW` `-32.9%` and `COPY w=2` `-27.1%` due to extra synchronous `sync_file_range()` stalls on Gen2 ×1. Kept `0`.
4. **`commit_delay = 100`:** Regressed `S100` across `c=1/8/16` (`-6.8% / -3.2% / -2.7%`). Kept `0`.
5. **`shared_preload_libraries = 'pg_stat_statements'`:** Query-fingerprinting spinlock/hash overhead regressed `S100 c=1 RO` `-20.5%`, `c=8 RO` `-11.4%`, and `c=16 RW` `-10.3%` on 2-wide in-order harts. Kept empty by default (extension available opt-in for diagnostics).
6. **`net.core.busy_poll = 50`:** Crashed `S100 c=16 RO` `-25.8%` and 4-stream bidir `-30.6%` (`+1,980` GMAC overflows) by burning scarce in-order CPU cycles spin-polling. Kept `0`.
7. **`4 MiB` TCP Buffers:** Overflowed JH7110's `2 MiB` shared L2, regressing `S100 c=8 RO` `-4.0%` and 4-stream bidir `-11.4%`. Kept `2 MiB`.
8. **PCIe `MRRS = 4096 B`:** Regressed `4K psync` IOPS `-17.5%` on SN770 behind PLDA's `MaxPayload = 128 B` link. Preserved stock `MRRS = 512 B`.

### Postmortem #5 — JH7110 PLDA PCIe1 Lost-MSI & Linux `6.12` `blk-sysfs` `add_random` Reset
* **PLDA Lost-MSI Hardening:** Observed `1` lost-MSI timeout during the untuned stock 45 s mixed soak and `262.4 s` collapse on `io_method = worker` (`0.35×`). Locking `io_method = io_uring`, disabling SN770 `APST = 0 / PS = 0` (strictly with `-d /dev/zero </dev/null` so `nvme-cli` never steals stdin), setting `/sys/block/nvme0n1/queue/io_timeout = 3000 ms`, and isolating `17030000.power-controller` + `dw-mci` + `ttyS0` → `CPU 2` eliminated lost-MSI timeouts (`0` across tuned 45 s and 60 s mixed soaks and all `O_DIRECT` passes).
* **Linux `6.12` `add_random` Ordering Guard:** Writing `queue/add_random = 0` calls `queue_limits_commit_update()`, silently resetting `queue/read_ahead_kb` back to `128 KiB`. Both `61-brakerbox-vf2-slonik18-storage.rules` and `brakerbox-vf2-slonik18-tune.sh` write `add_random=0` **strictly before** `read_ahead_kb=256` (`nvme`) and `512` (`mmcblk`), verified live via `udevadm trigger --subsystem-match=block --action=change` and guarded by pytest.

---

## 7. Phase 3 — Compilation, Convergence Verification & Golden Image Capture

1. **Compiled Artifacts:**
   * Edition DeepTune Engine: [src/deeptune/brakerbox-vf2-slonik18.sh](../../../../../src/deeptune/brakerbox-vf2-slonik18.sh) (`shellcheck -x -S warning` clean).
   * Pure-PG Payload Initializer & First-Boot MOTD: [src/images/common/brakerbox-init-payload.sh](../../../../../src/images/common/brakerbox-init-payload.sh) (Single-LV `85%VG` `mods/nvme-4kn`, skips NFS/PigeonCoop) and [src/images/common/brakerbox-firstboot.sh](../../../../../src/images/common/brakerbox-firstboot.sh).
   * Appliance Manifest & Flasher Integration: [src/images/brakerbox/vf2-slonik18/media.json](../../../../../src/images/brakerbox/vf2-slonik18/media.json) and [src/scripts/flash.sh](../../../../../src/scripts/flash.sh) (`vf2-slonik18` aliases).
2. **Live Bare-Metal Verification:**
   * Standalone `brakerbox-vf2-slonik18.sh apply`: `100% [SKIP]` after convergence.
   * Full Pass-2 `sudo brakerrak --role brakerbox --tune slonik18 --no-apt-update`: **`62 [SKIP]`**, zero service restarts, zero config diffs, zero module reloads.
   * Live `udevadm trigger` + `systemctl restart brakerbox-vf2-slonik18-tune.service`: confirmed `nvme0n1` (`none`, `rqa=1`, `io_timeout=3000`, `add_random=0`, `ra=256`), `mmcblk1` (`none`, `rqa=2`, `add_random=0`, `ra=512`), `eth0` (`1024/1024`, `31/128/8`), `HugePages_Total=2176`, PG `4GB / on / io_uring / lz4 / 16 / 256kB / 64MB`.
   * Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`): **`11/11 [PASS]`** (`sfctemp = 36.7–37.1 °C`, `1500.0 MHz` all 4 harts, `0` kernel bus errors).
3. **Golden Image Capture & Hygiene Audit:**
   * Built live on bare metal via `sudo brakerrak build-image --live-root` (`20,536` files, `177,334` 4K blocks = `692.7 MiB` ext4 compacted + `+1536 MiB` headroom + `zerofree` + `/boot` zeroed = `2,610 MiB` raw).
   * Compressed (`zstd -19 -T0`) to **`drewvlabs-brakerbox-vf2-slonik18-debian-13-riscv64.img.zst` (`195 MiB`, `7.48%` ratio)**, passed fail-closed **`[BRAKERRAK:AUDIT:OK]`**, and pinned SHA-256 `6b38d112ef9c1d5422b6ab5191c72059db2ce38fc1b79c10b159b91bf9c9b5e8` in `media.json`.

---

## 8. Diagnostic Quick-Reference

```bash
# 1. Inspect live BrakerBox-VF2:Slonik18 convergence status
sudo brakerrak deeptune --role brakerbox --tune slonik18 status

# 2. Verify PostgreSQL 18.7 GUCs, Sv39 HugePages & io_uring state
sudo -u postgres psql -c "SELECT name, setting, unit FROM pg_settings WHERE name IN ('shared_buffers','huge_pages','huge_pages_status','io_method','effective_io_concurrency','io_combine_limit','wal_compression','work_mem','max_parallel_workers_per_gather','backend_flush_after','commit_delay') ORDER BY name;"
grep -E 'HugePages_|MemAvailable' /proc/meminfo

# 3. Verify 3-way PLIC IRQ isolation, starfive-dwmac coalescing & dual-media block queues
grep -E 'nvme|dw-mci|power-controller|ttyS0|eth0' /proc/interrupts
ethtool -g eth0 && ethtool -c eth0
for d in nvme0n1 mmcblk1; do printf '%s: ' "$d"; for k in scheduler rq_affinity io_timeout add_random read_ahead_kb; do [[ -r /sys/block/$d/queue/$k ]] && printf '%s=%s ' "$k" "$(cat /sys/block/$d/queue/$k)"; done; echo; done

# 4. Run full Day-1 Operational Readiness Test (11/11 [PASS])
sudo brakerrak ort --stage day1-post-forge
```

---

<div align="center">

𓃰 [DREW-V LABS](https://github.com/drewv-labs) // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
