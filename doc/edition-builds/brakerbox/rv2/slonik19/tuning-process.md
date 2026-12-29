<div align="center">

# BrakerBox-RV2:Slonik19 — Tuning, Diagnosis & Validation Engineering Log

*Bare-Metal Systems Engineering Record for `Orange Pi RV2` (`SpacemiT K1 / Ky X1`) Pure PostgreSQL 19.0 `io_uring` Mixed-Pipeline Edge Database Edition*

</div>

---

## 1. Document Purpose & Experimental Method

This document is the complete bare-metal engineering record behind the compiled **`BrakerBox-RV2:Slonik19`** Race-Car edition ([build.md](./build.md) | [brakerbox-rv2-slonik19.sh](../../../../../src/deeptune/brakerbox-rv2-slonik19.sh)). Rather than copying `Slonik18` (PostgreSQL 18.7) parameters verbatim, every subsystem and PostgreSQL 19.0 engine change was empirically re-characterized on bare-metal `Orange Pi RV2` silicon (`SpacemiT K1 / Ky X1`, `Linux 6.6.63-ky riscv64`) against an external bare-metal RISC-V **`Milk-V Titan V1.2`** load generator:
* Clean transition from an existing `RV2:Ganesha` NFSv4.2 XFS volume (`lv_nfsvault`) to a pure-PG19 native `4Kn` Single-LV XFS volume (`vg_braker/lv_pgdata`, `85%VG = 791.78 GiB`).
* Phase 1 single-variable storage (`none` vs. `mq-deadline`, `read_ahead_kb`), 1GbE `x1_emac` (`GRO=on` vs. `GRO=off`), `shared_buffers` × `Sv39` `2 MB` HugePages (`dTLB` PMU proof), `wal_compression` × `wal_buffers`, `io_combine_limit` / `io_max_combine_limit` (`128kB → 1MB`), `io_max_concurrency`, `max_parallel_workers_per_gather`, PG 19.0 dynamic AIO worker pool (`io_min_workers` / `io_max_workers`), HTAP `work_mem` temp-spill elimination, full OLTP `S100/S250/S500` concurrency sweeps, remote bulk `COPY` ETL scaling, PG 19.0 parallel autovacuum storms (`autovacuum_max_parallel_workers`), and 60 s full-buffer 3-lane mixed-pipeline `pg_stat_io` soaks.
* Canonical 54-pass randomized cold-cache `50M`-row (`11 GB`) 3-way `io_method` + `O_DIRECT` showdown (`seed = 20261228`) with `riscv-pmu-sbi` hardware counters aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`).
* Phase 2 Race-Car trim (`2,215 MiB → 812 MiB`, `510 → 342` packages) + post-trim zero-regression parity.
* Phase 3 DeepTune compilation (`17/17 [SKIP]` standalone idempotency), real cold-reboot persistence, `11/11 [PASS]` Day-1 ORT (`0` bus errors), and hygiene-audited **`217 MiB`** Golden Image capture.

### Core Experimental Invariants
1. **Strict Three-Phase Discipline:** Phase 1 completed all bare-metal PG 19.0 synthetic mixed-pipeline ablations and locked every GUC before Phase 2 purged a single package. Phase 3 compiled `brakerbox-rv2-slonik19.sh`, verified Pass-2 idempotency and real cold-reboot persistence, and captured the Golden Image only after Phase 2 parity passed.
2. **External RISC-V Load Generation:** All LAN `ping`, `iperf3`, `pgbench -M prepared` (`Scale 100`, `Scale 250`, `Scale 500`), multi-stream `COPY FROM STDIN` / `COPY TO STDOUT`, and 60 s 3-lane mixed-pipeline stress soaks were driven over switched 1GbE LAN from a bare-metal **`Milk-V Titan V1.2`** (`UltraRISC UR-DP1000`, 8× OoO @ `2.0 GHz`, `64 GiB` DDR4 ECC), guaranteeing zero client CPU interference on the `Orange Pi RV2` device under test.
3. **Cold-Cache & PyArrow Statistical Rigor:** All 54 `50,000,000`-row (`11 GB`, `brakerrak.brakerrak_io_torture`) cold-cache showdown passes (`N = 3`, `seed = 20261228`) stopped `postgresql@19-main`, ran `sync && echo 3 > /proc/sys/vm/drop_caches`, restarted PostgreSQL, reset `pg_stat_*`, captured `EXPLAIN (ANALYZE, BUFFERS, TIMING, WAL, FORMAT JSON)` alongside `riscv-pmu-sbi` hardware counters, and aggregated all passes via PyArrow (`src/benchmarks/analyze_showdown.py`).
4. **Honest Measurement Over Cargo-Culting:** Multiple `Slonik18` assumptions were empirically overturned on PG 19.0 — specifically stepping `io_combine_limit` from `512kB` → **`1MB`** (`-3.1%` 50M Seq Scan), relaxing `bgwriter` from `25ms / 600 / 4.0` → **`100ms / 250 / 2.5`** (`-55.7%` background write traffic, `+8.7%` soak `COPY`, `+4.1%` soak OLTP with `0` foreground evictions), replacing PG 18's removed `io_workers = 6` with PG 19.0's **`io_min_workers = 2` / `io_max_workers = 4`**, and enabling PG 19.0's **`autovacuum_max_parallel_workers = 2`** + **`vacuum_buffer_usage_limit = 8MB`**.

---

## 2. Phase 0 — Silicon Reconnaissance & Clean Pure-PG19 Foundation

### 2.1 Bare-Metal Platform Provenance (`Orange Pi RV2` + PostgreSQL 19.0)

| Subsystem | Observed Hardware / Kernel Property | Pure-PG19 `Slonik19` Implication |
| :--- | :--- | :--- |
| **Board / SoC** | `Orange Pi RV2` (`ky x1 orangepi-rv2 board`, `SpacemiT K1 / Ky X1`) | 8× 2-Wide In-Order `X60` harts @ `1.6 GHz` (`performance`), dual `512 KiB` Cluster L2 (no L3/SLC), `Sv39` MMU, RVA22 + 256-bit RVV 1.0 |
| **System Memory** | `8 GB` LPDDR4X (`7,836 MiB` / `8,024,488 kB` usable, `0` swap) | `2 GiB DMA32` + `6 GiB Normal`; pure-PG19 allocates `1,638` exact → **`1,696 × 2 MB` `Sv39` HugePages** (`3.31 GiB`, `+1` page vs. PG 18.7) leaving `4,007 MiB` available |
| **OS & Kernel** | Debian 13 Trixie (`Orange Pi 1.0.0 Trixie`), `Linux 6.6.63-ky riscv64` | Built-in `io_uring`, `cubic`, `sch_fq_codel`, `riscv-pmu-sbi`; requires `esos.elf` RCPU firmware (`103,196 B`) |
| **Tier 0 Payload (`0001:01:00.0`)** | **`1 TB WD_BLACK SN7100`** (`15b7:5045`, FW `7615M0WD`, `nvme0n1`) | PCIe Gen2 ×2 (`5.0 GT/s ×2`), `64 MiB` HMB, `MDTS=7` (`512 KiB`), native `4Kn` (`4096 B` LBA), `APST=0 / PS=0`; transitioned cleanly from `lv_nfsvault` → Single-LV `vg_braker/lv_pgdata` (`85%VG = 791.78 GiB` XFS `sunit=8, swidth=64, logbufs=8, logbsize=256k`) |
| **Secondary M.2 (`0002:01:00.0`)** | Discrete `Hailo-8` M.2 NPU (`1e60:2864`) physically present on devboard | **Strictly inactive:** unbound, blacklisted with `/bin/false`, HailoRT absent |
| **PostgreSQL 19.0** | `19.0 (Debian 19.0-2.pgdg+1)` built with **`-O3 -march=rv64gcv_zba_zbb_zbc_zbs`** | Linked to `liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`, `libnuma`; no LLVM JIT (`jit = off`); **`data_checksums = on`** by default; `pg_test_timing -d 3` = **`75.24 ns/loop`** (`99.9949% <= 127 ns`, `99.9977% < 2 µs`) |
| **Primary NIC (`end0`)** | Onboard 1GbE `x1_emac` (`cac80000.ethernet`, 32-bit DMA, `PLIC IRQ 87`) | Software `do_csum` requires `GRO=off` + intra-Cluster-1 `RPS=60` (`CPUs 5–6`) + `RFS=32768` + pure `fq_codel` |

### 2.2 Quiescent `1.6 GHz` Baseline Profiling (`5 s perf stat -a`)
Before starting Phase 1 synthetic loads, a 5-second quiescent hardware counter capture on clean `1.6 GHz` `performance` recorded: `cluster0_thermal = 34.0 °C`, `cluster1_thermal = 33.0 °C`, `1,287,927,463` cycles, `419,976,371` instructions (`0.33 IPC`), `94.22M` L1d loads / `2.85M` misses (`3.02%`), `3.45M` dTLB misses, `2,190` context switches, and `19` CPU migrations.

---

## 3. Phase 1 — Controlled Bare-Metal PG 19.0 DeepTune Ablations

### 3.1 Storage Ablation — Mounted `4Kn` XFS Scheduler (`none` vs. `mq-deadline`) & `read_ahead_kb`
Executed on `/mnt/nvme_pgdata` (`vg_braker/lv_pgdata`, `1 GiB` pre-allocated file, `io_uring`, `bs=8k`, `iodepth=32`, `numjobs=2`, read-only passes run before writes to avoid DRAM-less HMB pollution):

| NVMe Queue Profile (`nvme0n1`, `APST=0/PS0`) | `8K` RandRead (`io_uring`) | `8K` `70/30` RandRW (`io_uring`) | `8K` RandWrite (`io_uring`) | Verdict |
| :--- | :--- | :--- | :--- | :--- |
| **`none` (`rq_affinity=2, add_random=0` — WINNER)** | **`331.0 MiB/s` (`42,373 IOPS`, `1.60 ms` p99)** | **`175.2 R / 75.1 W MiB/s` (`32,035 IOPS`, `2.51 / 4.01 ms` p99)** | **`212.4 MiB/s` (`27,183 IOPS`, `3.00 ms` p99)** | **`+38.3%` RandRead IOPS, `-34.4%` p99!** |
| `mq-deadline` | `239.4 MiB/s` (`30,647 IOPS`, `2.44 ms` p99) | `158.0 R / 67.7 W MiB/s` (`28,886 IOPS`, `2.74 / 4.05 ms` p99) | `189.6 MiB/s` (`24,268 IOPS`, `3.26 ms` p99) | High single-lock queueing tax on X60 |

* **Buffered `128K` Sequential Read `read_ahead_kb` Sweep (`none`):** `128 KiB`: `761.4 MiB/s` (`6,091 IOPS`, `831.5 µs` p99) | **`256 KiB` (PEAK): `766.0 MiB/s` (`6,128 IOPS`, `839.7 µs` p99)** | `512 KiB`: `763.6 MiB/s` (`6,109 IOPS`, `839.7 µs` p99). `256 KiB` confirmed as optimal NVMe readahead.

### 3.2 Network Ablation — `x1_emac` (`end0`) `GRO=on` vs. `GRO=off` Verification (`Milk-V Titan` → `RV2`)
With `cubic`, `8 MiB` TCP buffers, pure `fq_codel target 2ms interval 20ms ecn`, 3-way Dual-Cluster IRQ (`nvme0q → CPU 0`, `mmc0 → CPU 4`, `end0 → CPU 7`), and intra-Cluster-1 `RPS=60` (`CPUs 5–6`) + `RFS=32768`:

| `end0` Offload Profile | LAN Ping RTT (`min / avg / max / mdev`) | 1s TX (in) | 1s RX (out) | 4s Bidir (`IN / OUT / AGG`) | Retrans (`IN/OUT`) | Verdict |
| :--- | :--- | ---: | ---: | :--- | ---: | :--- |
| `GRO=on` | `0.100 / 0.130 / 0.254 / 0.036 ms` | `795.3 Mbps` | `684.5 Mbps` | `395.7 / 918.4 / 1,314.1 Mbps` | `0 / 0` | Single-hart NAPI `do_csum` bottleneck |
| **`GRO=off` (WINNER)** | **`0.103 / 0.128 / 0.239 / 0.027 ms`** | **`869.4 Mbps (+9.3%)`** | **`888.4 Mbps (+29.8%!)`** | **`606.3 / 930.8 / 1,537.2 Mbps (+17.0%!)`** | **`0 / 0`** | **Decisive win across every metric (`0/0` retrans!)** |

### 3.3 Stock PG 19.0 vs. `shared_buffers` & `Sv39` HugePages Ablation (`Scale 250`, `3,800 MB`)
`pgbench -i -s 250` on stock untuned PG 19.0 completed in **`188.01 s`** (PK build `38.68 s`), **`-19.3%`** faster than `Slonik18`'s `232.92 s`. We then ablated stock `128MB` vs. `2GB` / `3GB (HP off)` / `3GB (HP on)` / `3584MB` / `4GB` with `perf stat` hardware `dTLB-load-misses` capture on `3GB` `off` vs. `on`:

| Configuration (`Sv39` `2 MB` HugePages) | Cold `S250 c=16` RW | Warm `S250 c=32` RW | Warm `S250 c=16` RO | `dTLB` Misses (`18 s` RO) | `MemAvail` | Verdict |
| :--- | :--- | :--- | :--- | ---: | ---: | :--- |
| Stock PG 19.0 (`128MB`, `HP=off`, `worker 2..8`) | `986.5 TPS (16.22 ms)` | `976.5 TPS (32.77 ms)` | `5,410.4 TPS (2.96 ms)` | — | `7,322 MiB` | Baseline |
| `2 GB` (`1,112` exact → `1,154` HP) | `1,057.3 TPS (15.13 ms)` | `1,090.7 TPS (29.34 ms)` | `6,489.5 TPS (2.47 ms)` | — | `5,033 MiB` | Leaves extra OS cache for `S250` RO, lower Cold RW |
| `3 GB` (`huge_pages = off`, `0` HP) | `1,008.1 TPS (15.87 ms)` | `1,003.3 TPS (31.89 ms)` | `5,761.2 TPS (2.78 ms)` | `276.43M` (`403.9M` L1d) | `7,210 MiB` | Severe 4 KiB `Sv39` TLB thrashing |
| **`3 GB` (`1,638` exact → `1,696` HP — WINNER)** | **`1,075.2 TPS (+6.7% vs off)`** | **`1,094.3 TPS (+9.1% vs off)`** | **`6,369.6 TPS (+10.6% vs off)`** | **`250.69M (-18.0%/txn!)`** | **`3,952 MiB`** | **Sweet spot: `+17.7%` vs stock, `~4.0 GiB` OS RAM** |
| `3584 MB` (`1,902` exact → `1,968` HP) | `1,067.1 TPS (14.99 ms)` | `1,093.7 TPS (29.26 ms)` | `6,242.2 TPS (-2.0%)` | — | `3,403 MiB` | Regresses Cold RW & Warm RO |
| `4 GB` (`2,167` exact → `2,241` HP) | `1,077.6 TPS (14.85 ms)` | `1,094.7 TPS (29.23 ms)` | `6,257.9 TPS (-1.8%)` | — | `2,846 MiB` | Starves OS cache & `DMA32` headroom for zero RW gain |

### 3.4 WAL Compression & `wal_buffers` Ablation (`Scale 250`, Post-`CHECKPOINT`, `c=32`, `25 s`)

| WAL Parameter Swept | Measured Post-Checkpoint RW TPS | Avg Latency | WAL Volume (`pg_wal_lsn_diff`) | Verdict |
| :--- | ---: | ---: | ---: | :--- |
| `wal_compression = zstd` (`wal_buffers = 16MB`) | `937.3 TPS` | `34.140 ms` | `45.54 MiB` | CPU-bound FPI compression on in-order X60 |
| `wal_compression = lz4` (`wal_buffers = 16MB`) | `1,082.5 TPS (+15.5% vs zstd)` | `29.561 ms` | `86.53 MiB` (`3.50×` < `off`) | Strong CPU vs. NAND endurance balance |
| `wal_compression = off` (`wal_buffers = 16MB`) | `1,103.0 TPS` | `29.012 ms` | `302.94 MiB` | `+1.9%` TPS at massive `3.50×` TLC write amplification |
| `wal_compression = lz4` (`wal_buffers = 32MB`) | `1,085.2 TPS` | `29.487 ms` | `80.37 MiB` | Monotonic step |
| **`wal_compression = lz4` (`wal_buffers = 64MB` — WINNER)** | **`1,091.5 TPS (+16.4% vs zstd)`** | **`29.318 ms`** | **`77.54 MiB` (`3.91×` < `off`)** | **Monotonic peak & lowest `lz4` WAL volume** |

### 3.5 `50M`-Row Seed, `io_combine_limit = 1MB`, `gather = 6` & PG 19.0 Dynamic AIO Pool Ablations
* **Canonical `50,000,000`-Row Seed (`brakerrak.brakerrak_io_torture`, `11 GB` `LOGGED`, 8 workers):** Parallel insert `372 s` (`134.4k rows/s`) + Parallel B-Tree Index **`108 s` (`463.0k keys/s`, `-16.9%` faster than `Slonik18`'s `130 s` and `2.17×` faster than `BlackDrive`'s `234 s`!)** + `VACUUM (FREEZE, ANALYZE)` & `CHECKPOINT` `149 s` (`data_checksums = on`) = **`629 s` (`10m 29s`)**.
* **`io_combine_limit` / `io_max_combine_limit` × `io_max_concurrency` Cold-Cache Ablation (`io_uring`, `eic=64`, `gather=6`):**
  * `128kB / mc=64`: Seq `22,436.2 ms` | Bitmap `28,864.3 ms`
  * `256kB / mc=64`: Seq `21,716.8 ms` | Bitmap `28,591.5 ms`
  * `512kB / mc=64` (N=3 tie-breaker): Seq `20,635.9 / 20,822.5 / 20,816.0 ms` (P50 `20,816.0 ms`) | Bitmap `28,942.8 / 31,593.1 / 28,591.7 ms` (P50 `28,942.8 ms`)
  * **`1MB / mc=64` (UNANIMOUS #1 PG 19.0 WINNER, N=3):** **Seq `20,010.5 / 20,181.4 / 20,194.0 ms` (P50 `20,181.4 ms`, `-3.1%` vs. `512kB`!) | Bitmap `28,722.9 / 28,602.8 / 28,612.0 ms` (P50 `28,612.0 ms`, `-1.1%` vs. `512kB`, zero jitter spikes!)**
  * `512kB / mc=32`: Seq `20,364.6 ms` | Bitmap `29,836.9 ms` (`+3.1%` slower bitmap)
  * `1MB / mc=128` (N=2): Seq `20,321.6 / 20,422.9 ms` (`+0.9%` slower) | Bitmap `28,688.9 / 28,659.3 ms` (`+0.2%` slower) → keep **`io_max_concurrency = 64`**.
* **`max_parallel_workers_per_gather` Cold-Cache Seq Scan Sweep (`io_uring`, `512kB`):**
  * `g=2`: `36,899.1 ms` | `g=4`: `24,937.9 ms` | `g=5`: `21,855.5 ms` | **`g=6` (CLEAR #1): `20,458.4 ms` (`-18.0%` vs `g=4`, `-4.0%` vs `g=7`, leaving `CPU 7` clear for `end0`)** | `g=7`: `21,293.9 ms` (`+4.1%` regression from `CPU 0/7` IRQ collision).
* **PG 19.0 Dynamic Auto-Scaling AIO Worker Pool (`io_method = worker`, `io_min_workers / io_max_workers`):**
  * **`min=2 / max=4` (WINNER):** **Seq `21,817.8 ms` | Bitmap `25,144.7 ms`**
  * `min=2 / max=8` (PG 19 default): Seq `22,136.8 ms` | Bitmap `26,099.3 ms`
  * `min=4 / max=6`: Seq `22,241.9 ms` | Bitmap `28,629.6 ms`
  * `min=6 / max=8`: Seq `21,871.4 ms` | Bitmap `26,563.2 ms`
  * Capping `io_max_workers = 4` eliminates worker-vs-parallel-backend scheduler thrashing across the dual `512 KiB` L2 clusters when operating in `worker` mode, while **`io_uring` (`1MB`) beats best `worker` on Parallel Seq Scan by `-8.3%`** (`20,010.5` vs. `21,817.8 ms`) and satisfies `ORT-D1_POSTGRES_IO_URING`.

### 3.6 Canonical 54-Pass Cold-Cache 3-Way `io_method` + `O_DIRECT` Showdown (PyArrow Verified)
Executed with `N = 3` randomized iterations (`seed = 20261228`, `42` buffered + `12` `O_DIRECT` passes = **`54/54` zero-error passes**, `lossy_heap_blocks = 0`, `plan_shape_valid = True`), aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`):
* **Parallel Seq Scan (`1,351,353` blks, `gather = 6`, `io_combine_limit = 1MB`):**
  * **`io_uring + O_DIRECT` (`eic=32`) wins #1 OVERALL:** **`18,446.75 ms` P50** (`min 18,233.28 ms`, **`548.6 MiB/s` P50 / `556.1 MiB/s` peak**), lifting IPC **`+17.5%`** (`0.40 → 0.47`, peak `0.48`), slashing context switches **`-81.1%`** (`51,426 → 9,737`), and cutting I/O wait **`-93.0%` vs. `Slonik18`** (`6,553.1 → 457.2 ms`), beating `Slonik18` by **`-5.6%`** and `RV2:BlackDrive` by **`-30.9%`**.
  * **Buffered `io_uring` (`eic=32 / 64`) wins #1 Buffered:** **`20,572.12 ms` (`494.7 MiB/s`, `1.11×` vs. `sync 0`)** at `eic=32` and **`21,014.99 ms` (`484.7 MiB/s`)** at `eic=64`, beating `worker (2:4)` (`21,232.8 ms`), `sync (0)` (`22,763.4 ms`), and `Slonik18` (`21,751.7 ms`).
* **Scattered Bitmap Heap Scan (`991,799` blks, `work_mem = 64MB`, `lossy = 0`):**
  * **`worker (2:4, eic=64)` wins #1 Bitmap:** **`25,525.72 ms`** (`295.0 MiB/s`, **`1.97×`** vs. `sync 0`, **`2.05×`** vs. `sync 64`).
  * **Buffered `io_uring` (`eic=64`, Production Default):** **`29,005.59 ms`** (`274.0 MiB/s`, `I/O Wait 749.1 ms`, **`1.73×`** vs. `sync 0`, **`-6.2%` faster than `Slonik18`'s `30,909.0 ms`**).
  * **`io_uring + O_DIRECT` (`eic=64`):** **`38,569.32 ms`** (`-2.9%` vs. `Slonik18`), slashing context switches **`-97.3%`** (`818,340 → 22,476`), L1d misses **`-37.9%`** (`369.6M → 229.6M`), and dTLB misses **`-20.0%`** (`344.9M → 276.1M`) at `35 °C`.

*(See [build.md Section 4.B](./build.md#b-canonical-54-pass-50m-row-11-gb-cold-cache-io_method--o_direct-showdown-pyarrow-p50) for the full 18-row PyArrow P50 + PMU table.)*

### 3.7 HTAP `work_mem`, Remote `COPY` ETL, PG 19.0 Parallel Autovacuum & 60 s 3-Lane Mixed Soak
1. **HTAP `work_mem` Spill Ablation (`50M` rows, `gather = 6`, `hash_mem_multiplier = 2.0`):**
   * `16MB`: `Q1` (`250k`-group HashAgg) **`25,260.9 ms`** (**`113,077 / 167,858` temp blocks = `1.31 GiB` NVMe spill**, `sort=Disk`) | `Q2` (`2.5M`-row `percentile_disc(0.95)`) `17,949.6 ms` (`23,868 / 23,889` temp blocks, `sort=Disk`).
   * **`32MB` (ZERO-SPILL KNEE):** `Q1` **`23,779.2 ms` (`-5.9%`, `0 / 0` temp blocks, `sort=Memory`)** | `Q2` **`17,727.5 ms` (`0 / 0` temp blocks, `sort=Memory`)**.
   * `64MB`: `Q1` `23,596.7 ms` (`-0.77%` marginal gain at `2×` RAM exposure on 8 GB SBC) → **`work_mem = 32MB`** locked.
2. **Remote Bulk `COPY` ETL Pipeline Scaling (`Milk-V Titan` → `RV2:Slonik19`):**
   * Indexed `COPY FROM STDIN` (`sensor_id, ts` B-Tree): `1s` `32,764 rows/s (+5.6% vs Slonik18)` | `2s` `56,168 rows/s (+2.6%)` | `4s` **`110,048 rows/s (+7.0%)`** | **`8s` `173,260 rows/s` (`2M` rows in `11.54 s`, `14.8 MiB/s` CSV)**.
   * Unindexed Staging (`4s`, `1M` rows): **`195,133 rows/s`** (`5.12 s` load + `2.16 s` post-load `CREATE INDEX` = `7.28 s`).
   * Remote `COPY TO STDOUT` (`1M` rows, `86.4 MiB`): **`117,663 rows/s` (`10.2 MiB/s` in `8.50 s`, `+11.5%` vs. `Slonik18`)**.
3. **PG 19.0 Parallel Autovacuum Storm Ablation (`2M` rows, `40%` bulk `DELETE` = `800k` dead tuples, `3` B-Tree indexes, `autovacuum_vacuum_cost_limit = 1000`):**
   * `autovacuum_max_parallel_workers = 0`, `vbuf = 2MB`: `15.09 s` (`0` parallel workers)
   * `autovacuum_max_parallel_workers = 2`, `vbuf = 2MB`: `13.39 s` (`-11.3%`; PG 19 log confirmed `parallel workers: index vacuum: 2 planned, 2 launched in total`)
   * **`autovacuum_max_parallel_workers = 2`, `vbuf = 16MB`**: **`12.71 s` (`-15.8%`)**
   * `autovacuum_max_parallel_workers = 4`, `vbuf = 2MB`: **`11.71 s` (`-22.4%`)** (`12.26 s` at `16MB`)
   * **Selection:** **`autovacuum_max_parallel_workers = 2` + `vacuum_buffer_usage_limit = 8MB`** captures the parallel index vacuum speedup while bounding autovacuum CPU consumption to 2 of 8 harts during live mixed pipelines.
4. **60 s Full-Buffer 3-Lane Mixed-Pipeline Stress Soak (`pg_stat_io` `bgwriter` Discovery):**

| Mixed-Pipeline Metric (`60 s` Simultaneous Full-Buffer 3-Lane Soak) | `Slonik18` Aggressive BGW (`25ms / 600 / 4.0`) | Stock BGW (`200ms / 100 / 2.0`) | **Balanced PG 19.0 BGW (`100ms / 250 / 2.5` + `par=2, vbuf=8MB` — WINNER)** |
| :--- | :--- | :--- | :--- |
| **Remote `COPY` ETL Ingest (`100%` verified)** | `460,000` rows (`23` batches) | `480,000` rows (`24` batches) | **`500,000` rows (`25` batches, `+8.7%` vs `25ms`, `+25.6%` vs `Slonik18`!)** |
| **Remote `S250 c=16` OLTP** | `564.9 TPS (28.32 ms)` | `595.3 TPS (26.88 ms)` | **`587.9 TPS (27.22 ms)` (`+4.1%` vs `25ms`, `+18.5%` vs `Slonik18`!)** |
| **Local `50M`-Row OLAP Scans** | `2` (`47.71 / 26.36 s`, mean `37.04 s`) | `2` (`47.73 / 26.43 s`, mean `37.08 s`) | **`2` (`46.69 / 26.18 s`, fastest mean `36.44 s`)** |
| **`pg_stat_io` Foreground Dirty Eviction Writes** | `0` client / `0` worker / `0` av | `0` client / `0` worker / `0` av | **`0` client / `0` worker / `0` autovacuum (`0.0 ms` write stall!)** |
| **`pg_stat_io` `background writer` Writes** | `69,509` pages (`15.68 s` write) | `31,800` pages (`4.47 s` write) | **`30,776` pages (`-55.7%` fewer writes than `25ms/600/4.0`!)** |
| **`pg_stat_io` Client Hits / Read Wait** | `1,977,348` hits / `68,981 ms` | `2,062,685` hits / `61,170 ms` | **`2,121,643` hits (`+7.3%`) / `59,702 ms` (`-13.5%` read wait!)** |
| **3-Way IRQ Isolation & Thermals** | `158,123` `nvme0q` CPU0, `685` `mmc0` CPU4, `204,225` `end0` CPU7 (`0` leaks); `51/52 °C` SoC, `24/31 °C` SN7100, `MemAvail_min 3,843 MiB` | Clean | **100.0% 3-way Dual-Cluster IRQ isolation** |

---

## 4. Phase 2 — Race-Car Bloat & Image Trim + Post-Trim Zero-Regression Parity

Executed strictly after Phase 1 was locked:
1. Installed `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc` and pinned all core PG 19.0, LVM2, XFS, NVMe, networking, and appliance runtime packages via `apt-mark manual`.
2. Purged **95** non-Slonik19 brokers, benchmark tools, and PG 19.0 source-build toolchain/`*-dev` packages (`nfs-ganesha*`, `fio`, `iperf3`, `librados2`, `librbd1`, `libglusterfs0`, `libgfapi0`, `libgfrpc0`, `libgfxdr0`, `libnfs14`, `libnbd0`, `gcc-14*`, `g++-14*`, `cpp-14*`, `binutils*`, `gdb`, `docbook-xsl`, `postgresql-common-dev`, `libpython3.13-dev`, `libicu-dev`, `libssl-dev`, etc.) + `apt-get autoremove --purge` + `dpkg --purge` residual configs + `apt-get clean`.
3. Stripped non-EN locales, docs, manpages, factory junk, stale microSD PG cluster, and non-RV2 firmware while **strictly preserving SpacemiT K1 RCPU firmware `/usr/lib/firmware/esos.elf` (`103,196 B`) and the `16 MiB` local offline PG 19.0 APT repo `/var/lib/rvdk/pgdg-riscv64/19/debs`**.
4. Configured `/etc/lvm/lvm.conf` `global_filter` to exclude `/dev/mtdblock*` and tightened `systemd-journald` to `64M`.

### Footprint & Parity Summary
| Metric | Pre-Trim Phase 1 | Post-Trim Phase 2 (`RV2:Slonik19`) | Post-Cold-Reboot (`Day-1`) |
| :--- | :--- | :--- | :--- |
| **Clean Rootfs Used (`mmcblk0p1`)** | `2,215 MiB` *(PG19 build deps)* | `823 MiB` (`-62.8%`) | **`812 MiB` (`-63.3%`, `10 MiB` < `Slonik18`!)** |
| **Installed Debian Packages** | `510` | **`342`** (`5` < `Slonik18`) | **`342`** |
| **Loaded Kernel Modules / Open TCP Ports** | `12` / `:22, :5432` | `12` / `:22, :5432` | **`7` idle / `:22, :5432`** |
| **Cold Boot Time / Failed Units** | — | — | **`18.328 s` (`multi-user` `9.079 s`) / `0` failed** |
| **Warm `S100 c=16` RW / RO Parity (`Titan` → `RV2`)** | `1,268.0 / 9,754.0 TPS` | `1,223.6 / 9,372.5 TPS` | **`1,265.2 RW (12.65 ms) / 9,818.5 RO (1.630 ms)`** |
| **Cold `50M`-Row Seq Scan (`io_uring`, `1MB`, `g=6`)** | `21,015.0 ms` (P50) | **`21,117.6 ms` (`+0.49%`, zero regression)** | Verified |

---

## 5. Five PG 19.0 Root-Cause Findings & Postmortems

### Postmortem #1 — PostgreSQL 19.0 Removal of `io_workers` → Dynamic `io_min_workers` / `io_max_workers`
* **Discovery:** Inspecting `pg_settings` on PostgreSQL `19.0-2.pgdg+1` revealed that PG 18's static `io_workers` GUC was removed and replaced by auto-scaling `io_min_workers` (default `2`), `io_max_workers` (default `8`), `io_worker_idle_timeout` (`60000 ms`), and `io_worker_launch_interval` (`100 ms`). Carrying over `io_workers = 6` from `Slonik18` would have prevented `postgresql@19-main` from starting and broke `run-iouring-showdown.sh` (which was promptly patched upstream to auto-detect PG 18 vs. PG 19).
* **Resolution:** Empirically swept `io_min_workers / io_max_workers` (`2/4`, `2/8`, `4/6`, `6/8`) on `50M`-row cold Seq + Bitmap scans and compiled **`io_min_workers = 2` / `io_max_workers = 4`** alongside `io_method = io_uring` in `99-z-brakerbox-rv2-slonik19.conf`.

### Postmortem #2 — `io_combine_limit = 1MB` Surpasses SN7100 `MDTS=7` (`512 KiB`) Ceiling on PG 19.0
* **Discovery:** Whereas `Slonik18` peaked at `512kB`, PG 19.0's `1MB` (`128 × 8kB`) `io_combine_limit` / `io_max_combine_limit` monotonically beat `128kB`, `256kB`, and `512kB` across 3 independent iterations (`20,181.4 ms` vs. `20,816.0 ms` Seq Scan, `-3.1%`; `28,612.0 ms` vs. `28,942.8 ms` Bitmap Scan with zero jitter spikes) and unlocked **`18,446.75 ms` (`548.6–556.1 MiB/s`)** on `io_uring + O_DIRECT`.
* **Root Cause:** On 2-wide in-order SpacemiT `X60` harts, halving userspace SQE/CQE ring submissions and XFS extent-lock transitions saves more CPU cycles than kernel bio-splitting costs when the NVMe driver splits each `1 MiB` bio into two back-to-back `512 KiB` PCIe DMA transfers in kernel space.

### Postmortem #3 — `bgwriter` Over-Flushing vs. Balanced Cadence (`100ms / 250 / 2.5`) on PG 19.0
* **Discovery:** First running 60 s mixed-pipeline soaks immediately after restarting PostgreSQL masked dirty evictions because `3 GB` `shared_buffers` had not yet filled (`evictions = 0`). Switching to a true warm-full-buffer 60 s soak (`evictions = 55k+`) revealed that `Slonik18`'s aggressive `25ms / 600 / 4.0` caused `background writer` to flush `69,509` pages (`15.68 s`), competing with SN7100 read bandwidth.
* **Permanent Fix:** Stepping to balanced **`bgwriter_delay = 100ms` / `bgwriter_lru_maxpages = 250` / `bgwriter_lru_multiplier = 2.5`** cut background writes **`-55.7%`** (`30,776` pages), kept foreground dirty eviction writes strictly at **`0`**, lifted concurrent `COPY` ETL **`+8.7%`** (`500k` rows), lifted OLTP **`+4.1%`** (`587.9 TPS`), and cut client read wait **`-13.5%`**.

### Postmortem #4 — PG 19.0 `Sv39` HugePages (+1 Page Shift) & `data_checksums = on` Overhead Analysis
* **Discovery:** `postgres -C shared_memory_size_in_huge_pages` at `shared_buffers = 3GB` returned **`1,638`** on PG 19.0 vs. `1,637` on PG 18.7 (`+1` 2 MB page for PG 19.0's new shared-memory descriptors such as `autovacuum_worker_slots`), raising RVDK's `+3% + 8` reservation to **`1,696` pages**. Meanwhile PG 19.0 enabled `data_checksums = on` by default; `pg_test_timing` (`75.24 ns/loop`) and `-O3 -march=rv64gcv_zba_zbb_zbc_zbs` compilation more than offset checksum CPU cost on every OLTP, `COPY`, and `io_uring` benchmark (only `VACUUM FREEZE` during 50M-row initial seed added `+27 s` to checksum all 1.35M freshly frozen pages).

### Postmortem #5 — Preserving `/var/lib/rvdk/pgdg-riscv64/19/debs` & `esos.elf` During Race-Car Trim
* **Discovery:** During Phase 2 rootfs analysis, `/etc/apt/sources.list.d/rvdk-local-pgdg-19.list` was observed referencing `file:///var/lib/rvdk/pgdg-riscv64/19/debs ./` (`16 MiB`). Deleting that directory would break `apt-get update` on flashed appliances.
* **Permanent Fix:** `brakerbox-rv2-slonik19.sh` purges all 95 source-build `*-dev` / toolchain / bloat packages (`2,215 → 812 MiB`, `510 → 342` packages) while explicitly preserving `/var/lib/rvdk/pgdg-riscv64/19/debs` and `/usr/lib/firmware/esos.elf`, plus enforces `/etc/lvm/lvm.conf` `global_filter` (`r|^/dev/mtdblock.*|`) so cold-reboot `ORT-06_KERNEL_BUS_HEALTH = 0`.

---

## 6. Phase 3 — Compilation, Cold-Reboot Verification & Golden Image Capture

1. **Compiled Artifacts:**
   * Edition DeepTune Engine: [src/deeptune/brakerbox-rv2-slonik19.sh](../../../../../src/deeptune/brakerbox-rv2-slonik19.sh) (`bash -n` & `shellcheck -x` zero warnings/errors).
   * Appliance Manifest: [src/images/brakerbox/rv2-slonik19/media.json](../../../../../src/images/brakerbox/rv2-slonik19/media.json).
2. **Live Bare-Metal Convergence & Real Cold-Reboot Verification:**
   * Synced via `ssh-install.sh`, verified `sudo brakerrak deeptune --role brakerbox --tune slonik` Pass 1 → Pass 2 and standalone `brakerbox-rv2-slonik19.sh apply` **`17/17 [SKIP]`**.
   * Executed real **`sudo systemctl reboot`**: recovered in **`18.328 s`** (`4.467 s` kernel + `13.860 s` userspace; `multi-user.target` `9.079 s`), `running` (`0` failed units), `esos.elf` loaded (`103,196 B`), Hailo-8 `0002:01:00.0` strictly unbound, `APST=00000000 / PS=00000000`, `nvme0n1` (`none/rqa=2/ar=0/ra=256`), `mmcblk0` (`none/rqa=2/ar=0/ra=512`), `end0` (`gro=off`, `rps=60`, `rfs=32768`, `fq_codel target 2ms interval 20ms ecn`), `HugePages_Total=1696`, `MemAvailable=4,007 MiB`, all 22 PG 19.0 GUCs active, and post-reboot `S100 c=16` = **`1,265.2 RW / 9,818.5 RO TPS`** (`62,020` `nvme0q` IRQs on `CPU 0`, `4,039` `mmc0` on `CPU 4`, `189,648` `end0` on `CPU 7`).
   * **Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`):** **`11/11 [PASS]`** (`ORT-06_KERNEL_BUS_HEALTH = 0`, `ORT-D1_NVME_4KN = 4096`, `ORT-D1_NVME_XFS_MOUNT = mounted (xfs)`, `ORT-D1_POSTGRES_ACTIVE = active`, `ORT-D1_POSTGRES_IO_URING = io_uring`, `ORT-D1_VM_HUGEPAGES = vm.nr_hugepages=1696, huge_pages_status=on`; quiescent idle `31.7 / 32.1 °C` at `1600.0 MHz`).
3. **Golden Image Capture & Hygiene Audit:**
   * Built live on bare metal via `sudo brakerrak build-image --live-root` using fast NVMe scratch (`812 MiB` clean rootfs, `16,722` files, `232,378 / 724,480` 4K blocks + `+1536 MiB` headroom + `zerofree` = `2,868 MiB` [`2.80 GiB`] raw image).
   * Passed fail-closed **`[BRAKERRAK:AUDIT:OK]`** (including `--extra-forbidden` LAN/alias checks), compressed (`zstd -19 -T0`) to **`drewvlabs-brakerbox-rv2-slonik19-debian-13-riscv64.img.zst` (`217 MiB`, `7.59%` ratio)**, verified `shasum -a 256 -c` & `zstd -t` cleanly, and pinned SHA-256 `766aafe48316914116ca5acfcf6a9e63dee0e3e1ddb83369ec8c974fd9750aa2` in [media.json](../../../../../src/images/brakerbox/rv2-slonik19/media.json).

---

## 7. Diagnostic Quick-Reference

```bash
# 1. Inspect live BrakerBox-RV2:Slonik19 convergence status
sudo brakerrak deeptune --role brakerbox --tune slonik status

# 2. Verify PostgreSQL 19.0 GUCs, Sv39 HugePages, io_uring & parallel autovacuum state
sudo -u postgres psql -c "SELECT name, setting, unit FROM pg_settings WHERE name IN ('shared_buffers','huge_pages','huge_pages_status','io_method','io_min_workers','io_max_workers','effective_io_concurrency','io_combine_limit','io_max_combine_limit','wal_compression','wal_buffers','max_parallel_workers_per_gather','bgwriter_delay','bgwriter_lru_maxpages','bgwriter_lru_multiplier','autovacuum_max_workers','autovacuum_max_parallel_workers','vacuum_buffer_usage_limit') ORDER BY name;"
grep -E 'HugePages_|MemAvailable' /proc/meminfo

# 3. Verify 3-way Dual-Cluster IRQ isolation, SN7100 APST=0/PS0, Hailo inactivity & x1_emac pure fq_codel
grep -E 'nvme0q|mmc0|end0' /proc/interrupts
sudo nvme get-feature /dev/nvme0 -f 0x0c </dev/null && sudo nvme get-feature /dev/nvme0 -f 0x02 </dev/null
ethtool -k end0 | grep generic-receive-offload && cat /sys/class/net/end0/queues/rx-0/rps_cpus && tc -s qdisc show dev end0
lsmod && test ! -L /sys/bus/pci/devices/0002:01:00.0/driver && echo "Hailo-8 strictly unbound"

# 4. Run full Day-1 Operational Readiness Test (11/11 [PASS])
sudo brakerrak ort --stage day1-post-forge
```

---

<div align="center">

𓃰 [DREW-V LABS](https://github.com/drewv-labs) // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
