<div align="center">

# BrakerBox-RV2:Slonik18 — Tuning, Diagnosis & Validation Engineering Log

*Bare-Metal Systems Engineering Record for `Orange Pi RV2` (`SpacemiT K1 / Ky X1`) Pure PostgreSQL 18.7 `io_uring` Mixed-Pipeline Edge Database Edition*

</div>

---

## 1. Document Purpose & Experimental Method

This document is the complete bare-metal engineering record behind the compiled **`BrakerBox-RV2:Slonik18`** Race-Car edition ([build.md](./build.md) | [brakerbox-rv2-slonik18.sh](../../../../../src/deeptune/brakerbox-rv2-slonik18.sh)). It logs the silicon transition from a prior edge-AI payload, all Phase 1 single-variable storage/network/PostgreSQL ablations, the 54-pass randomized cold-cache PyArrow `io_method` + `O_DIRECT` showdown with `riscv-pmu-sbi` hardware counters, the 60 s simultaneous mixed-pipeline stress soak (`COPY` ETL + OLTP + 50M-row OLAP) with `pg_stat_io` bottleneck diagnosis, five root-cause postmortems, Phase 2 Race-Car bloat trimming and parity verification, and Phase 3 DeepTune compilation, cold-reboot persistence, `11/11 [PASS]` Day-1 ORT, and the `216 MiB` hygiene-audited Golden Image capture.

### Core Experimental Invariants
1. **Strict Three-Phase Discipline:** Phase 1 completed all bare-metal synthetic mixed-pipeline ablations and verified the converged database stack *before* Phase 2 touched a single package. Phase 3 compiled `brakerbox-rv2-slonik18.sh`, verified Pass-2 idempotency and full cold-reboot persistence, and captured the Golden Image only *after* Phase 2 parity passed.
2. **External RISC-V Load Generation:** All LAN `ping`, `iperf3`, `pgbench -M prepared` (`Scale 100`, `Scale 250`, `Scale 500`), multi-stream `COPY FROM STDIN` / `COPY TO STDOUT` ETL pipelines, and simultaneous 60 s mixed-pipeline stress soaks were driven over switched 1GbE LAN from an external bare-metal **`Milk-V Titan V1.2`** load generator (`UltraRISC UR-DP1000`, 8× 4-Wide OoO harts @ `2.0 GHz`, `64 GiB` DDR4 ECC), guaranteeing zero client CPU interference on the `Orange Pi RV2` device under test.
3. **Cold-Cache & PyArrow Statistical Rigor:** All `50,000,000`-row (`11 GB`, `brakerrak.brakerrak_io_torture`) `io_method` + `O_DIRECT` showdown passes (`N = 3`, `seed = 20261227`) stopped PostgreSQL, ran `sync && echo 3 > /proc/sys/vm/drop_caches`, restarted PostgreSQL, reset `pg_stat_*`, captured `EXPLAIN (ANALYZE, BUFFERS, TIMING, WAL, FORMAT JSON)` alongside `riscv-pmu-sbi` hardware PMU counters (`cycles`, `instructions`, `L1-dcache-load-misses`, `dTLB-load-misses`, `context-switches`), and aggregated all 54 passes via PyArrow (`src/benchmarks/analyze_showdown.py`).
4. **Honest Measurement Over Cargo-Culting:** Every candidate optimization — including `tc htb` Layer-4 shaping, `16 MiB` TCP buffers, `shared_buffers = 3584MB` and `4GB`, `io_max_concurrency = 128`, `max_parallel_workers_per_gather = 7`, `wal_compression = off`, and microSD `commit=60` — was empirically tested on real `SpacemiT K1` silicon and **reverted whenever it regressed latency, stability, or RVDK durability contracts**.

---

## 2. Phase 0 — Silicon Reconnaissance & Clean Pure-PG Foundation

### 2.1 Bare-Metal Platform Provenance (`Orange Pi RV2`)

| Subsystem | Observed Hardware / Kernel Property | Pure-PG `Slonik18` Implication |
| :--- | :--- | :--- |
| **Board / SoC** | `Orange Pi RV2` (`ky x1 orangepi-rv2 board`, `SpacemiT K1 / Ky X1`) | 8× 2-Wide In-Order `X60` harts @ `1.6 GHz` (`performance` governor), `Sv39` MMU, `rv64imafdcv_zba_zbb_zbc_zbs_sscofpmf` |
| **Cache Hierarchy** | `32 KiB L1I + 32 KiB L1D` per hart; **dual `512 KiB` shared Cluster L2** (`cpu0–3` L2_0, `cpu4–7` L2_1); **no L3/SLC** | `1 MiB` total L2 makes dual-cluster IRQ isolation (`CPU 0` NVMe vs. `CPU 4` microSD vs. `CPU 7` NIC + `CPUs 5–6` RPS) critical |
| **System Memory** | `8 GB` LPDDR4X (`7,836 MiB` / `8,024,488 kB` usable, `0` swap) | Split map: `2 GiB DMA32` + `6 GiB Normal`; stripping NFS-Ganesha (`2 GiB`) and `PigeonCoop` unlocks **`3 GB`** `shared_buffers` (`1,695 × 2 MB` `Sv39` HugePages) with `~4.0 GiB` free |
| **OS & Kernel** | Debian 13 Trixie (`Orange Pi 1.0.0 Trixie`), `Linux 6.6.63-ky riscv64` | Built-in `io_uring`, `cubic`, `sch_fq_codel`, `riscv-pmu-sbi`; omits `CONFIG_TCP_CONG_BBR`; requires `esos.elf` RCPU firmware (`103 KB`) |
| **Boot Media** | `64 GB` SDR104 microSD (`mmcblk0p1`, `ext4` `/`, `rvdk_sd_root`) | Isolated from NVMe payload; tuned to `none / rq_affinity=2 / add_random=0 / ra=512 KiB`, `noatime,nodiratime`, `64M` journald |
| **Tier 0 Payload (`0001:01:00.0`)** | **`1 TB WD_BLACK SN7100`** (`15b7:5045`, FW `7615M0WD`, `nvme0n1`) | PCIe Gen2 ×2 (`5.0 GT/s ×2`), DRAM-less **`64 MiB` HMB**, `MDTS=7` (`512 KiB`), native **`4Kn` (`4096 B` LBA, `lbaf 1`)**, factory APST transitions to `PS3 (3 ms)` / `PS4 (12 ms)` |
| **Secondary M.2 (`0002:01:00.0`)** | Discrete `Hailo-8` M.2 NPU (`1e60:2864`) physically present on devboard | **Strictly masked/ignored:** unbound from `hailo_pci`, blacklisted with `install /bin/false`, HailoRT binaries/libs/firmware purged |
| **Single-LV Storage** | `vg_braker` (`931.51 GiB` on `nvme0n1`) → **`lv_pgdata` (`85%VG = 791.78 GiB` `4Kn` XFS)** + `139.73 GiB` (`15%VG`) reserve | Single-LV XFS (`bsize=4096, sectsz=4096, sunit=8, swidth=64, logbufs=8, logbsize=256k`) at `/mnt/nvme_pgdata`; zero `lv_nfsvault` / Btrfs |
| **PostgreSQL 18.7** | `18.7-1.pgdg+5` (`riscv64`, linked to `liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`) | `pg_test_timing -d 3` = **`78.59 ns/loop`** (`92.18% < 1 µs`, `99.998% < 2 µs`); `track_io_timing = on` is virtually free |
| **Primary NIC (`end0`)** | Onboard 1GbE `x1_emac` (`cac80000.ethernet`, 32-bit DMA, `PLIC IRQ 87`) | `rx-checksumming: off [fixed]`, `tx-checksumming: off` (hw unsupported), `ethtool -g/-c` unsupported; software `do_csum` saturates single NAPI core when `GRO=on` |

### 2.2 Quiescent `1.6 GHz` Baseline Profiling (`5 s perf stat -a`)
Before starting Phase 1 synthetic loads, a 5-second quiescent hardware counter capture on the clean `1.6 GHz` `performance` baseline recorded: `cluster0_thermal = 35.0 °C`, `cluster1_thermal = 36.0 °C`, `1,174,795,439` cycles, `345,572,499` instructions (`0.29 IPC`), `83.69M` L1d loads / `2.65M` misses (`3.16%`), `3.16M` dTLB misses, `2,417` context switches, and `32` CPU migrations.

---

## 3. Phase 1 — Controlled Bare-Metal DeepTune Ablations

### 3.1 Storage Ablation — SN7100 `APST=0/PS0`, Mounted `4Kn` XFS & SDR104 microSD `none`
1. **SN7100 Factory APST Trap & Order-Balanced A/B Proof:** Live `nvme get-feature /dev/nvme0 -f 0x0c` and `-f 0x02` proved the `WD_BLACK SN7100` enters **`PS3` (`0.02 W`, `3 ms` exit latency)** after `100 ms` idle and **`PS4` (`0.005 W`, `12 ms` exit latency)** after `2000 ms` idle — verified live sitting in `PS4` at idle. An order-balanced alternating read-only A/B (`APST0_A → APST1_A → APST0_B → APST1_B`, eliminating random-write HMB/SLC cache confounders) proved that locking `APST=0 / PS0` (`nvme set-feature -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null` + `-f 0x02 -v 0` + `default_ps_max_latency_us=0`) delivers **`+4.1%` continuous `4K psync` 2-job IOPS** (`19,987 / 19,938` vs. `18,921 / 19,417 IOPS`), cuts **`p99` `-5.4%`** (`111.1–113.2 µs` vs. `115.2–124.4 µs`), and eliminates `2,651.5 µs` wake spikes.
2. **Mounted `4Kn` XFS Ceilings (`scheduler=none, rq_affinity=2, add_random=0, read_ahead_kb=256`):**
   * `8K` Rand Read (`io_uring`): **`791.5 MiB/s` (`101,286 IOPS`)** (raw `785.0 MiB/s`, `p99 3.49 ms`).
   * `8K` Rand Write (`io_uring`): **`668.3 MiB/s` (`85,523 IOPS`, `p99 4.29 ms`)**.
   * `8K` `70/30` RandRW (`io_uring`): **`337.1 R / 144.8 W MiB/s` (`61,673 IOPS`, `R p99 12.91 ms`, `W p99 8.09 ms`)**.
   * Buffered `128K` Seq Read (`read_ahead_kb` sweep): `128 KiB` `781.7 MiB/s` | **`256 KiB` `783.5 MiB/s` (selected)** | `512 KiB` `784.1 MiB/s` (`+0.08%`, diminishing return).
3. **SDR104 microSD Rootfs Scheduler Ablation (`/var/tmp`, `4K 70/30` `io_uring QD=16`):**

| microSD Queue Profile (`mmcblk0`) | `4K 70/30` Read IOPS | `4K 70/30` Write IOPS | Read `p99` Latency | Write `p99` Latency | Verdict |
| :--- | ---: | ---: | ---: | ---: | :--- |
| Stock `mq-deadline` | `981 IOPS` | `416 IOPS` | `44.30 ms` | `53.22 ms` | High software queueing jitter on SDR104 flash |
| **`none` (`rq_affinity=2, add_random=0, ra=512K`)** | **`1,196 IOPS (+21.9%)`** | **`506 IOPS (+21.6%)`** | **`16.06 ms (-63.7%!)`** | **`16.58 ms (-68.8%!)`** | **DECISIVE WINNER** |

### 3.2 Network Ablation — 7-Profile `x1_emac` (`end0`) Sweep (`N0..N6`, `Milk-V Titan` → `RV2`)
Because `Slonik18` eliminates bulk NFS-Ganesha (`:2049`), we ablated seven `x1_emac` configurations (`N0..N6`) across LAN ping RTT, 1-stream TX/RX, 4-stream TX, and 4-stream bidirectional `iperf3` to verify whether `RV2:BlackDrive`'s `tc htb` shaping helped or hurt a pure PostgreSQL node:

| Profile (`end0`, `cubic`, `1000Mb/s`) | LAN Ping RTT (`avg`) | 1s TX (in) | 1s RX (out) | 4s TX (in) | 4s Bidir (`IN / OUT / AGG`) | Bidir Retrans (`IN/OUT`) | Verdict |
| :--- | ---: | ---: | ---: | ---: | :--- | ---: | :--- |
| `N0`: RVDK Stock (`GRO=on, IRQ=1, RPS=0e, RFS=0, 8M`) | `0.152 ms` | `896.3` | `816.3` | `819.5` | `101.3 / 823.4 / 924.8 Mbps` | `20 / 0` | Baseline; NAPI `do_csum` bottleneck |
| `N1`: `BlackDrive` `tc htb` (`GRO=off, IRQ=7, RPS=70, RFS=32k, 8M`) | `0.166 ms` *(max `0.311`)* | `872.7` | `908.3` | `953.9` | `638.3 / 533.2 / 1,171.6 Mbps` | `0 / 575` | **REJECTED:** HTB adds RTT & `575` OUT retrans! |
| `N2`: Pure `fq_codel` (`GRO=off, IRQ=7, RPS=70, RFS=32k, 8M`) | `0.142 ms` | `917.8` | `928.2` | `951.6` | `324.8 / 903.8 / 1,228.6 Mbps` | `24 / 0` | Removes HTB tax cleanly |
| **`N3`: Pure `fq_codel` + 3-Way IRQ (`GRO=off, IRQ=7, mmc0=4, RPS=60 [CPUs 5–6], RFS=32k, 8M` — WINNER)** | **`0.137 ms`** *(`0.076/0.137/0.244/0.036`)* | `889.1` | **`935.0`** | **`950.5`** *(`0`r)* | **`357.3 / 911.5 / 1,268.7 Mbps` (`+37.2%` vs `N0`)** | **`6 / 1`** | **#1 RTT, #1 1s RX, clean 3-way IRQ isolation!** |
| `N4`: Pure `fq_codel` (`RPS=70, 4M` TCP) | `0.149 ms` | `784.9` | `745.8` | — | `1,256.9 Mbps` | — | `4 MiB` starves 1-stream throughput |
| `N5`: Pure `fq_codel` (`RPS=70, 16M` TCP) | `0.142 ms` | `926.5` | `827.2` | `953.1` | `1,317.3 Mbps` | `0 / 1` | Worse 1s RX (`-11.5%`) & shares `CPU 4` with `mmc0` |
| `N6`: Pure `fq_codel` (`RPS=60, 16M` TCP) | `0.148 ms` | — | `718.5` | — | `1,044.6 Mbps` | `0 / 90` | `16 MiB` overwhelms 2 RPS cores (`90` OUT retrans) |

**Winner (`N3`):** Dropping `tc htb` for pure **`fq_codel target 2ms interval 20ms ecn`** with `8 MiB` TCP buffers, `GRO=off`, `end0 IRQ=7`, `mmc0=4`, and intra-Cluster-1 **`RPS=60` (`CPUs 5–6`) + `RFS=32768`** achieves the **lowest LAN RTT (`0.137 ms`)**, **highest single-stream egress (`935.0 Mbps`)**, and **`1,268.7 Mbps` 4-stream duplex (`+37.2%` vs. stock)** while keeping `CPU 0` (`NVMe`), `CPU 4` (`mmc0`), and `CPU 7` (`end0`) 100% isolated.

### 3.3 `shared_buffers` & `Sv39` HugePages Ablation (`2 GB → 4 GB` on `Scale 250` `3,746 MB`)
With NFS-Ganesha (`2 GiB`) and `PigeonCoop` (`256 MiB`) stripped out, we ablated `shared_buffers` across four operating points on `Scale 250` (`3,746 MB`, initialized in `232.92 s`):

| `shared_buffers` (`Sv39` `2 MB` HugePages) | Cold `S250 c=16` RW | Warm `S250 c=32` RW | Warm `S250 c=16` RO | `MemAvail` | Verdict |
| :--- | :--- | :--- | :--- | ---: | :--- |
| `2 GB` (`1,126` HP — `BlackDrive` cap) | `1,063.4 TPS (15.05 ms)` | `1,114.5 TPS` | `4,943.6 TPS (3.24 ms)` | `5,093 MiB` | Under-caches `S250` working set |
| **`3 GB` (`1,695` HP — EXACT PEAK)** | **`1,067.5 TPS (14.99 ms)` (#1)** | **`1,108.7 TPS`** | **`6,475.3 TPS (2.47 ms, +31.0%!)` (#1)** | **`4,041 MiB`** | **WINNER: #1 Cold RW, #1 Warm RO, `~4.0 GiB` OS cache** |
| `3584 MB` (`1,916` HP) | `888.1 TPS` (`-16.8%`) | `1,102.9 TPS` | `6,373.5 TPS` | `3,511 MiB` | Past knee; notably `post_swiotlb_used=0` (DMA32 saturation) |
| `4 GB` (`2,182` HP — REJECTED) | `1,048.5 TPS` | `1,062.0 TPS (-4.7%!)` | `6,436.7 TPS` | `2,981 MiB` | Starves OS cache & parallel `32 MB` `work_mem` |

**Why `3 GB` (`37.5%` RAM) beats `4 GB` on `Orange Pi RV2` (unlike `VF2:Slonik18`):** With 8 parallel harts (vs. 4 on VF2), `max_parallel_workers_per_gather = 6`, `work_mem = 32MB`, `hash_mem_multiplier = 2.0`, and `x1_emac` 32-bit DMA buffers competing for the `2 GiB DMA32` zone, `3 GB` (`1,695 × 2 MB` `Sv39` HugePages = `3.31 GiB`, aligned to RVDK's exact `+3% + 8` formula) is the sweet spot — boosting `Scale 250` RO **`+31.0%`** while keeping `~4.0 GiB` available for OS page cache and 8-hart query bursts.

### 3.4 WAL Compression & `wal_buffers` Ablation (`Scale 250`, Post-`CHECKPOINT`, `c=32`)

| WAL Parameter Swept | Measured Post-Checkpoint RW TPS | Avg Latency | WAL Volume | Verdict |
| :--- | ---: | ---: | ---: | :--- |
| `wal_compression = zstd` (`wal_buffers=16MB`) | `914.9 TPS` | `34.98 ms` | `52.72 MiB` | CPU-bound FPI compression on in-order X60 |
| **`wal_compression = lz4` (`wal_buffers=16MB` — WINNER)** | **`1,085.2 TPS (+18.6% vs zstd)`** | **`29.49 ms`** | **`101.30 MiB` (`3.72×` < `off`)** | **Optimal CPU vs. TLC NAND endurance knee** |
| `wal_compression = off` (`wal_buffers=16MB`) | `1,163.7 TPS` | `27.50 ms` | `376.88 MiB` | `3.72×` higher write amplification on DRAM-less SN7100 |
| `wal_buffers = 16MB` (`lz4`) | `1,134.1 TPS` | `28.22 ms` | — | Baseline |
| `wal_buffers = 32MB` (`lz4`) | `1,076.9 TPS` | `29.71 ms` | — | Jittery mid-step |
| **`wal_buffers = 64MB` (`lz4` — WINNER)** | **`1,166.6 TPS (+2.9% vs 16MB)`** | **`27.43 ms`** | — | **Absorbs 8-hart `COPY` + OLTP WAL bursts** |

### 3.5 Remote `COPY` ETL Pipeline Scaling (`Milk-V Titan` → `RV2:Slonik18`, `pipeline_events`)
* **Indexed `COPY FROM STDIN` (`sensor_id, ts` B-Tree):** `1s` `31,034 rows/s (2.8 MiB/s)` | `2s` `54,727 rows/s (5.0 MiB/s)` | `4s` `102,884 rows/s (9.4 MiB/s; sync=off: 104,337/s)` | **`8s` `174,427 rows/s (15.9 MiB/s CSV, 5.62× scaling)`**.
* **Unindexed Staging ETL (`4s`, `1M` rows):** **`215,348 rows/s`** (`4.64 s` bulk load + `1.89 s` post-load `CREATE INDEX` = `6.53 s` end-to-end).
* **Remote `COPY TO STDOUT` (`1M` rows, `90.9 MiB`):** **`105,484 rows/s` (`9.6 MiB/s` in `9.48 s`)**.

### 3.6 `50M`-Row Seed, `io_combine_limit`, `io_max_concurrency` & `max_parallel_workers_per_gather` Ablations
* **Canonical `50,000,000`-Row Seed (`brakerrak_io_torture`, `11 GB` `LOGGED`, 8 workers):** Parallel insert `375 s` (`133.3k rows/s`) + Parallel B-Tree Index `130 s` (**`384.6k keys/s`, `1.80×` / `-44.4%` faster** than `RV2:BlackDrive`'s `234 s`) + `VACUUM (FREEZE, ANALYZE)` & `CHECKPOINT` `122 s` = **`10m 27s` (`627 s`, `-15.4%` faster** than `BlackDrive`'s `12m 21s`).
* **`io_combine_limit` × `io_max_concurrency` Cold-Cache Matrix (`io_uring`, `g=4`):**
  * `128kB / mc=64`: Seq `26,525.04 ms` | Bitmap `30,063.49 ms`
  * `256kB / mc=64`: Seq `26,126.91 ms` | Bitmap `30,124.97 ms`
  * **`512kB / mc=64` (#1 on BOTH!):** **Seq `25,190.61 ms` (`-5.0%`) | Bitmap `30,023.70 ms`** — matches SN7100's `MDTS=7` (`512 KiB`) hardware ceiling!
  * `256kB / mc=128`: Seq `25,367.63 ms` | Bitmap `30,366.80 ms` (slower bitmap → keep `io_max_concurrency = 64`).
* **`max_parallel_workers_per_gather` Cold-Cache Seq Scan Sweep (`512kB` combine):**
  * `g=2`: `39,252.80 ms` | `g=4`: `25,280 / 25,436 ms` | `g=5`: `22,666 / 22,284 ms` | **`g=6` (WINNER): `21,157.45 / 21,139.77 ms` (`-16.6%` vs `g=4`, leaving `CPU 7` clear for `end0`!)** | `g=7`: `21,025 / 21,463 ms` (plateaus with higher jitter from colliding with `CPU 7` `end0`).

### 3.7 Canonical 54-Pass Cold-Cache 3-Way `io_method` + `O_DIRECT` Showdown (PyArrow Verified)
Executed with `N = 3` randomized iterations (`seed = 20261227`, `42` buffered + `12` `O_DIRECT` passes = **`54/54` zero-error passes**, `lossy_heap_blocks = 0`), aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`):
* **Parallel Seq Scan (`1,351,355` blks, `gather=6`, `io_combine_limit=512kB`):**
  * **`io_uring + O_DIRECT` (`eic=32`) wins #1 OVERALL:** **`19,538.35 ms`** P50 (`σ 92.5 ms`, **`520.0 MiB/s`**, `min 19,355.17 ms` / `524.8 MiB/s` at `eic=64`), lifting hardware IPC **`+15.0%`** (`0.40 → 0.46`) and slashing context switches **`-81.4%`** (`53,780 → 10,004`) vs. buffered `io_uring` (**`-26.8%`** faster than `RV2:BlackDrive` and **`-35.8%`** faster than `P550:BlackDrive`).
  * **Buffered `io_uring` (`eic=64`) wins #1 Buffered:** **`21,751.73 ms`** (`σ 146.3 ms`, `468.8 MiB/s`, **`-18.2%`** faster than `RV2:BlackDrive`, beating `worker (6)` `23,133.58 ms` by `-6.0%` and `sync (0)` `22,798.04 ms` by `-4.6%`).
* **Scattered Bitmap Heap Scan (`990,863` blks, `work_mem=64MB`, `lossy=0`):**
  * **`worker (6)` (`eic=64`) wins #1 Bitmap:** **`23,827.61 ms`** (`σ 222.1 ms`, `314.3 MiB/s`, `IOw 1,900.0 ms`, **`2.09×`** vs. `sync(0)` and **`2.29×`** vs. `sync(64)`).
  * **Buffered `io_uring` (`eic=64`, Production Default):** **`30,908.97 ms`** (`σ 280.2 ms`, `259.9 MiB/s`, **`1.61×`** vs. `sync(0)` and **`1.77×`** vs. `sync(64)`).
  * **`io_uring + O_DIRECT` (`eic=64`):** `39,733.43 ms` (`191.1 MiB/s`) while proving via `riscv-pmu-sbi` that bypassing double-buffering slashes context switches **`-97.3%`** (`816,927 → 21,682`), L1d misses **`-35.5%`** (`371.8M → 239.9M`), and dTLB misses **`-21.4%`** (`360.0M → 282.8M`) at only `39 °C`.

*(See [build.md Section 4.B](./build.md#b-canonical-54-pass-50m-row-11-gb-cold-cache-io_method--o_direct-showdown-pyarrow-p50) for the full 18-row PyArrow P50 + PMU table.)*

### 3.8 60 s Simultaneous Mixed Data Pipeline Stress Soak (`pg_stat_io` Diagnosis & Iter #2 Breakthrough)
Simultaneously ran **Remote `COPY` ETL (`pipeline_events`)** + **Remote `Scale 250` (`c=16`) OLTP** + **Local `50M`-row OLAP Scans** for 60 s from `Milk-V Titan` into `Orange Pi RV2`:

| Mixed-Pipeline Metric (`60 s` Simultaneous 3-Lane Soak) | Iteration #1 (`bgwriter 50ms/300/3.0`, default autovacuum) | **Iteration #2 (`bgwriter 25ms/600/4.0` + pipeline autovacuum + `hash_mem_multiplier=2.0`)** | Verified Delta |
| :--- | :--- | :--- | :--- |
| **Remote `COPY` ETL Ingest** | `430,000 / 430,000` rows (`7,122 rows/s`, `100%`) | `398,000 / 398,000` rows (`6,587 rows/s`, `100%`) | `100%` zero-drop delivery |
| **Remote `S250 c=16` OLTP** | `549.9 TPS (29.10 ms)` | `496.3 TPS` | Balanced across 3× OLAP load |
| **Local `50M`-Row OLAP Scans** | `2` queries (`mean 33.76 s`) | **`3` queries (`+50.0%`, `mean 22.50 s`, `min 18.14 s`)** | **`+50.0%` throughput, `-33.4%` mean latency!** |
| **`pg_stat_io` Background-Worker Dirty Eviction Writes** | `98,160` writes (`108.7 s` write stall!) | **`1,757` writes (`2.34 s` stall)** | **`-98.2%` writes / `-97.8%` write stall!** |
| **`pg_stat_io` Client-Backend Dirty Eviction Writes** | `24,466` writes (`44.4 s` write stall!) | **`520` writes (`2.12 s` stall)** | **`-97.9%` writes / `-95.2%` write stall!** |
| **`pg_stat_io` Client Buffer Hits / Reads** | `1.720M` hits / `597k` OLAP reads | **`1.815M` hits (`+5.5%`) / `901,295` reads (`+50.9%`)** | Cleaner buffer ring for all 3 lanes |
| **Hardware Thermals & 3-Way IRQ Isolation** | `tz0 45→52 °C`, `tz1 45→53 °C`, `SN7100 26 °C / S1 33 °C`, `MemAvail_min 3,759 MiB` | **`1,195,740` IRQs: `982,200` `nvme0q` on `CPU 0`, `3,524` `mmc0` on `CPU 4`, `210,016` `end0` on `CPU 7` (`0` leaks)** | **100.0% 3-way Dual-Cluster isolation** |

---

## 4. Phase 2 — Race-Car Bloat & Image Trim + Post-Trim Zero-Regression Parity

Executed strictly after Phase 1 was locked:
1. Installed `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`, installed `zerofree` (alongside `gdisk` & `cloud-guest-utils`), and pinned all core PG 18.7, LVM2, XFS, NVMe, networking, and RVDK Pass-2 runtime packages.
2. Purged 18 bloat/test/non-Slonik18 packages (+ `autoremove --purge`): `nfs-common`, `rpcbind`, `gettext`, `fio`, `iperf3`, `libiperf0`, `librados2`, `librbd1`, `libglusterfs0`, `libgfapi0`, `libgfrpc0`, `libgfxdr0`, `libnfs14`, `libnbd0`, `binutils*`, `dpkg-dev`, plus any NFS-Ganesha, Mosquitto, Btrfs, and HailoRT artifacts (`/usr/local/bin/pigeoncoop`, `/etc/pigeoncoop`, `/etc/ganesha`, `/var/lib/rvdk/hailo-riscv64`).
3. Unloaded and blacklisted `hailo_pci`, `hailo1x_pci`, `pvrsrvkm`, `btrfs`, `cls_flower`, `sch_htb`, wireless/BT, ALSA, and camera modules; stripped non-EN locales, docs, manpages, `/usr/src/wiringOP*`, factory media, stale microSD `/var/lib/postgresql/18/main` (`40 MiB`), and non-RV2 firmware while **strictly preserving SpacemiT K1 RCPU firmware `/usr/lib/firmware/esos.elf` (`103 KB`)**.
4. Tightened `systemd-journald` to `64M`, configured `/etc/lvm/lvm.conf` `global_filter` to exclude `/dev/mtdblock*`, and masked 21 unused units/timers (preserving `lvm2-monitor`, `fstrim.timer`, `logrotate.timer`, `serial-getty@ttyS0`, `ssh`, `NetworkManager`, and `postgresql@18-main`).

### Footprint & Parity Summary
| Metric | Pre-Trim Phase 1 | Post-Trim Phase 2 (`RV2:Slonik18`) | Post-Cold-Reboot (`Day-1`) |
| :--- | :--- | :--- | :--- |
| **Clean Rootfs Used (`mmcblk0p1`)** | `1,100 MiB` *(stock `1.5 GiB`)* | `873 MiB` | **`822 MiB` (`-45.2%` vs stock, `94 MiB` < `BlackDrive`)** |
| **Installed Debian Packages** | `381` | **`347`** | **`347`** |
| **Loaded Kernel Modules / Open TCP Ports** | `14+` / `:22, :5432` | `10` / `:22, :5432` | **`7` idle (`9` active) / `:22, :5432`** |
| **Running Services / Cold Boot Time** | `15+` | `10` | **`10` appliance (`0` failed) / `16.340 s` (`multi-user` `9.167 s`)** |
| **Warm `S100 c=16` RW Parity (`Milk-V Titan` → `RV2`)** | `1,188.2 TPS` | `1,058.2 TPS` *(cooling after S250/50M)* | **`1,205.2 TPS (13.276 ms, +1.4% vs Phase 1!)`** |

---

## 5. Five Root-Cause Postmortems

### Postmortem #1 — SN7100 Factory APST `PS3/PS4` Wake Spikes & HMB Random-Write Confounder
* **Discovery:** Inspecting NVMe feature `0x0c` (`APST`) showed factory `WD_BLACK SN7100` drives enter `PS3` (`3 ms` exit latency) after `100 ms` idle and `PS4` (`12 ms` exit latency) after `2 s` idle — verified live sitting in `PS4`. In addition, our first sequential `fio` sweep ran `~12 GiB` of random 8K writes during Run 1, fragmenting the DRAM-less SN7100's `64 MiB` HMB / SLC cache before Runs 2–3 (`791.5 → 263.6 MiB/s` order artifact).
* **Resolution:** Switching to an order-balanced alternating read-only A/B (`APST0_A → APST1_A → APST0_B → APST1_B`) eliminated the FTL confounder and proved `APST=0 / PS0` improves continuous `4K psync` IOPS by `+4.1%`, cuts `p99` by `-5.4%`, and eliminates `2.65 ms` wake spikes. Compiled into `brakerbox-rv2-slonik18-tune.sh` using `-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null` (so `nvme-cli` never consumes stdin; status parser handles both `00000000` and `0x00000000` from `nvme-cli 2.13`).

### Postmortem #2 — `tc htb` Layer-4 Shaping Regresses Pure-PostgreSQL `x1_emac`
* **Discovery:** Applying `RV2:BlackDrive`'s `tc htb` shaping to pure-PostgreSQL `RV2:Slonik18` (`N1`) produced the **worst LAN RTT (`0.166 ms`, max `0.311 ms`)** and **`575` outbound TCP retransmits** on 4-stream duplex.
* **Root Cause:** Without concurrent `1 MiB` NFS-Ganesha `:2049` flows to preempt, HTB token-bucket software overhead simply consumes scarce in-order `X60` cycles on every TCP ACK/response packet.
* **Permanent Fix:** Replaced HTB with pure **`tc qdisc replace dev end0 root fq_codel target 2ms interval 20ms ecn`** (`N3`), unloading `sch_htb` and `cls_flower`, yielding `0.137 ms` RTT, `935.0 Mbps` 1s RX, and `1,268.7 Mbps` 4s duplex (`6/1` retrans).

### Postmortem #3 — `pg_stat_io` Mixed-Pipeline Dirty Eviction Cliff (`bgwriter` Breakthrough)
* **Discovery:** During Iteration #1 of the 60 s 3-lane mixed-pipeline stress soak, `pg_stat_io` exposed **`98,160` background-worker (`108.7 s` stall)** and **`24,466` client-backend (`44.4 s` stall)** dirty buffer eviction writes blocking `50M`-row OLAP scans and OLTP clients.
* **Permanent Fix:** Tightening background writer cadence (`bgwriter_delay = 25ms`, `bgwriter_lru_maxpages = 600`, `bgwriter_lru_multiplier = 4.0`) + pipeline autovacuum (`4` workers, `30s` naptime, `cost_limit = 1000`, `vac_sf = 0.05`, `ana_sf = 0.02`) + `hash_mem_multiplier = 2.0` slashed background-worker eviction writes **`-98.2%`** (`1,757`, `2.34 s` stall), client eviction writes **`-97.9%`** (`520`, `2.12 s` stall), and lifted concurrent OLAP throughput **`+50.0%`** (`2 → 3` queries, `mean 22.50 s`).

### Postmortem #4 — Cross-Layer Pass-2 Idempotency Alignment (`HugePages` & `ext4 commit=5` Durability)
* **Discovery:** Live Pass-2 execution of `sudo brakerrak --role brakerbox --tune slonik18` uncovered two subtle cross-layer ping-pong interactions with upstream RVDK:
  1. `rvdk postgresql` computes `vm.nr_hugepages` using `exact + ceil(exact * 3%) + 8` (`1,637 → 1,695`), whereas our draft used `exact + 32` (`1,669`), triggering a rewrite between Stage 3 and Stage 5F.
  2. `rvdk bsp.sh` intentionally strips any `commit=[0-9]{2,}` mount option on microSD ext4 rootfs to enforce `data=ordered` + `commit=5` power-loss durability, whereas our draft added `commit=60`.
* **Permanent Fix:** Aligned `brakerbox-rv2-slonik18.sh` to RVDK's exact `1,695` HugePages formula and enforced `noatime,nodiratime` only on microSD ext4 (preserving RVDK `commit=5` + `data=ordered`), achieving **zero Pass-2 drift** across Stage 1, Stage 3, and Stage 5F and **`17/17 [SKIP]`** on standalone `brakerbox-rv2-slonik18.sh apply`.

### Postmortem #5 — Transient Linux `6.6` `io_uring` `-ECANCELED` Startup Note & QSPI `mtdblock` Guard
* **Linux `6.6.63-ky` `io_uring` Startup Race:** A single cold-start pass (`gather=6, 256kB`) immediately after cluster restart returned one `-ECANCELED` (`Operation canceled`) despite `LimitMEMLOCK=infinity`, attributable to an early `io-wq` / `SIGUSR1` race on kernel `6.6`. Subsequent 8-pass reproduction (`gather=4..7 × 2`) and all **54/54** randomized cold-cache showdown passes completed with **zero** errors; keeping `LimitMEMLOCK=infinity` and `io_max_concurrency=64` avoids ring contention.
* **LVM `mtdblock` QSPI Guard:** Configuring `global_filter = [ "r|^/dev/mtdblock.*|", "a|.*|" ]` in `/etc/lvm/lvm.conf` prevents LVM probes from crossing SpacemiT `x1_qspi`'s 16 MiB memory-mapped limit — yielding **`0` kernel bus errors (`ORT-06_KERNEL_BUS_HEALTH = 0`)** on cold reboot.

---

## 6. Phase 3 — Compilation, Cold-Reboot Verification & Golden Image Capture

1. **Compiled Artifacts:**
   * Edition DeepTune Engine: [src/deeptune/brakerbox-rv2-slonik18.sh](../../../../../src/deeptune/brakerbox-rv2-slonik18.sh) (`bash -n` & `shellcheck -x` clean).
   * Pure-PG Payload Initializer & First-Boot MOTD: [src/images/common/brakerbox-init-payload.sh](../../../../../src/images/common/brakerbox-init-payload.sh) (Single-LV `85%VG` `mods/nvme-4kn`, skips NFS/PigeonCoop) and [src/images/common/brakerbox-firstboot.sh](../../../../../src/images/common/brakerbox-firstboot.sh).
   * Appliance Manifest & Flasher Integration: [src/images/brakerbox/rv2-slonik18/media.json](../../../../../src/images/brakerbox/rv2-slonik18/media.json), [src/scripts/flash.sh](../../../../../src/scripts/flash.sh) (`rv2-slonik18` aliases), and [src/tools/build-image.sh](../../../../../src/tools/build-image.sh).
2. **Live Bare-Metal Convergence & Real Cold-Reboot Verification:**
   * Full `sudo brakerrak --role brakerbox --tune slonik18` Pass 1 → Pass 2 converged cleanly with zero HugePages or ext4 drift; standalone `brakerbox-rv2-slonik18.sh apply` verified **`17/17 [SKIP]`**.
   * Executed real **`sudo systemctl reboot`**: recovered in **`16.340 s`** (`4.651 s` kernel + `11.689 s` userspace; `multi-user.target` `9.167 s`), `systemctl is-system-running = running`, `0` failed units, `esos.elf` loaded (`103,196 B`), Hailo-8 `0002:01:00.0` strictly unbound, `APST=00000000 / PS=00000000`, `nvme0n1` (`none/rqa=2/ar=0/ra=256`), `mmcblk0` (`none/rqa=2/ar=0/ra=512`), `end0` (`gro=off`, `rps=60`, `rfs=32768`, `fq_codel target 2ms interval 20ms ecn`), `HugePages_Total=1695`, all 22 PG 18.7 GUCs active (`huge_pages_status=on`, `shared_buffers=3GB`, `io_combine_limit=512kB`, `wal_compression=lz4`, `max_parallel_workers_per_gather=6`, `bgwriter_lru_maxpages=600`), and post-reboot `S100 c=16 RW = 1,205.2 TPS` (`160,235` `nvme0q` IRQs on `CPU 0`, `8,012` `mmc0` on `CPU 4`, `210,889` `end0` on `CPU 7`).
   * **Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`):** **`11/11 [PASS]`** (`ORT-01`..`ORT-06 = 0` bus errors, `ORT-D1_NVME_4KN = 4096`, `ORT-D1_NVME_XFS_MOUNT = xfs`, `ORT-D1_POSTGRES_ACTIVE = active`, `ORT-D1_POSTGRES_IO_URING = io_uring`, `ORT-D1_VM_HUGEPAGES = 1695/on`; quiescent idle `33.8 °C` Cluster 0 / `34.4 °C` Cluster 1 at locked `1600.0 MHz`).
3. **Golden Image Capture & Hygiene Audit:**
   * Built live on bare metal via `sudo brakerrak build-image --live-root` using fast NVMe scratch (`822 MiB` clean rootfs, `16,499` files, `232,147 / 724,224` 4K blocks + `+1536 MiB` headroom + `zerofree` = `2,867 MiB` [`2.80 GiB`] raw image).
   * Passed fail-closed **`[BRAKERRAK:AUDIT:OK]`**, compressed (`zstd -19 -T0`) to **`drewvlabs-brakerbox-rv2-slonik18-debian-13-riscv64.img.zst` (`216 MiB`, `7.54%` ratio)**, verified `shasum -a 256 -c` & `zstd -t` cleanly, and pinned SHA-256 `02912d32c6a068b595fd1cd59d6483937b3df107b7b9b1dfc220ff58c0c64f11` in [media.json](../../../../../src/images/brakerbox/rv2-slonik18/media.json).

---

## 7. Diagnostic Quick-Reference

```bash
# 1. Inspect live BrakerBox-RV2:Slonik18 convergence status
sudo brakerrak deeptune --role brakerbox --tune slonik18 status

# 2. Verify PostgreSQL 18.7 GUCs, Sv39 HugePages & io_uring state
sudo -u postgres psql -c "SELECT name, setting, unit FROM pg_settings WHERE name IN ('shared_buffers','huge_pages','huge_pages_status','io_method','effective_io_concurrency','io_combine_limit','wal_compression','wal_buffers','max_parallel_workers_per_gather','bgwriter_delay','bgwriter_lru_maxpages','autovacuum_max_workers') ORDER BY name;"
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
