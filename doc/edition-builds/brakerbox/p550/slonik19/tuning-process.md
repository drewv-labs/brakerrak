<div align="center">

# BrakerBox-P550:Slonik19 — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Pure-PostgreSQL 19.0 `io_uring` Methodology, Factorial `st_gmac` Coalescing & Interleaved TX Ablations, `shared_buffers` & Clean-Start Pure-XFS Writeback Sweeps, PG 19.0 Parallel Autovacuum & Dynamic `io_min/io_max_workers` Characterization, 78-Pass Cold-Cache Showdown (`arm-smmu-v3` `eic=32` & L3 Cache Locality Proof), 3-Stream HTAP Soak, PG 19 Eager Aggregation, Race-Car Trim & Cold-Reboot Golden Image Proof on SiFive HiFive Premier P550 (ESWIN EIC7700X @ 1.80 GHz RockOS)*

> The `BrakerBox-P550:Slonik19` build was tuned & validated via Antigravity CLI with live access to a bare-metal SiFive HiFive Premier P550 test node and an external RISC-V `Milk-V Titan` synthetic load generator.

</div>

---

## 1. Document Purpose & Experimental Method

This engineering log accompanies [build.md](./build.md) as a complete, reproducible record of **how** and **why** `BrakerBox-P550:Slonik19` was transitioned cleanly from a prior Btrfs NFS-Ganesha configuration to a native `4Kn` Single-LV XFS PostgreSQL 19.0 foundation, empirically ablated across every network, VM writeback, PostgreSQL 19.0 `io_uring` vs. dynamic `worker`, parallel autovacuum, eager-aggregation planner, and 3-stream HTAP contention dimension, compared quantitatively against [Slonik18](../slonik18/tuning-process.md), trimmed into an `815 MiB` / `202 MiB`-compressed pure-PG19 "Race Car" appliance, compiled into [brakerbox-p550-slonik19.sh](../../../../../src/deeptune/brakerbox-p550-slonik19.sh), cold-reboot verified (`25.112 s`, `running`, `11/11 [PASS]` Day-1 ORT), and captured as a fail-closed audited Golden Image.

Every retained optimization passed the **Bare-Metal SRE Tuning Loop**:

```mermaid
flowchart LR
    A["1. Clean Single-LV & Quiescent Baseline"] --> B["2. Isolate Single Subsystem"]
    B --> C["3. Hypothesize Bottleneck from Counters"]
    C --> D["4. Apply Targeted Tune & Persist"]
    D --> E["5. Re-Measure Under Identical Protocol"]
    E -->|Improved| F["6. Compile DeepTune, Trim & Cold-Reboot Verify"]
    E -->|Regressed / Neutral| G["Revert & Root-Cause Postmortem"]
    G --> C
```

### Core Experimental Invariants
1. **Strict 3-Phase Sequencing:** Phase 1 (clean Single-LV PG 19.0 baseline, factorial NIC/TCP ablations, WAL compression/buffers, `shared_buffers` sweep, interleaved clean-start writeback storm, PG 19.0 vacuum buffer & parallel vacuum, storage/AIO/dynamic-worker sweeps, 78-pass `N = 3` cold-cache showdown, 3-stream HTAP soak, PG 19.0 eager aggregation, and full remote concurrency sweeps) completed 100% before Phase 2 ("Race Car" pure-PG19 package/module/doc/firmware trim + parity), which completed 100% before Phase 3 (DeepTune compilation, Pass-1/Pass-2 forge + `18/18 [SKIP]` standalone idempotency, real cold reboot, `11/11 [PASS]` Day-1 ORT, Golden Image capture, and documentation).
2. **External Load Generation:** All `pgbench`, single/4-stream `LOGGED COPY` ETL, LAN ping/coalescing, and simultaneous 3-stream HTAP contention tests were driven over switched 1GbE from an external bare-metal RISC-V `Milk-V Titan` (`UltraRISC UR-DP1000`, 8× OoO @ `2.0 GHz`, `64 GiB` DDR4 ECC, PostgreSQL 19.0 client binaries) to prevent client-process CPU/cache interference on the 4-hart P550 target.
3. **Cold-Cache Determinism & PyArrow Aggregation:** Every PostgreSQL 19.0 `io_method` showdown pass executed `systemctl stop postgresql@19-main` → `sync && echo 3 > /proc/sys/vm/drop_caches` → `systemctl start postgresql@19-main` → `pg_stat_reset()` + `pg_stat_reset_shared('io')` across `N = 3` randomized iterations (`78` total cold passes: `60` buffered + `18` `O_DIRECT`, `seed = 20261228`), aggregated exclusively via `pyarrow` (`src/benchmarks/analyze_showdown.py`).
4. **Zero-Trust Cold-Reboot Proof:** No tune was accepted until `sudo brakerrak --role brakerbox --tune slonik` converged cleanly across Pass 1 + Pass 2, standalone `brakerbox-p550-slonik19.sh apply` reported `18/18 [SKIP]`, a real cold reboot verified `25.112 s` boot, `systemctl is-system-running = running`, `10` kernel modules (`btrfs` & `fusb303b` hard-blocked via `/bin/false`), permanent `end0` MAC on `bond0`, all `43/43` PG 19.0 GUCs, local + remote parity, and `11/11 [PASS]` Day-1 ORT.

---

## 2. Phase 0 — Clean Transition, Single-LV Foundation & Quiescent Baseline

Starting from an unlocked `1.80 GHz` RockOS (`Debian trixie/sid`, `Linux 6.6.88-win2030`) P550 node previously configured for `Ganesha` (`vg_braker/lv_nfsvault` Btrfs `/mnt/nfs_vault`) with `PostgreSQL 19.0 (Debian 19.0-2.pgdg+1)` pre-staged at `/var/lib/rvdk/pgdg-riscv64/19/debs/` (`22` `.deb`s):
1. **Clean Transition & Pure-PG19 Storage Re-Provisioning:** Disabled `nfs-ganesha.service` and `brakerbox-p550-ganesha-tune.service`, scrubbed all `ganesha` drop-ins, **unmasked `postgresql.service` and `postgresql@19-main.service`** (which `ganesha` had masked — see Postmortem #1), unmounted `/mnt/nfs_vault`, unloaded `btrfs`/`raid6_pq`/`xor`/`blake2b_generic`, and re-provisioned `/dev/nvme0n1` (`1 TB WD_BLACK SN850X`, native `4Kn` `4096 B` LBA) via `rvdk mods/nvme-4kn --pct 85%VG --force-wipe --yes` into Single-LV **`vg_braker/lv_pgdata = 791.78 GiB`** (`4Kn` XFS, `agcount=4`, `bsize=4096`, `sectsz=4096`, `logbsize=256k`, `/mnt/nvme_pgdata`) + **`139.73 GiB` (`15%VG`)** elastic reserve, then converged `rvdk postgresql/19-0-base --data-mount /mnt/nvme_pgdata`.
2. **PG 19.0 Binary & Kernel Feature Inspection:**
   * Linked libraries: `liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`, `libicu72`, `libnuma1` (`-O3 -march=rv64gc_zba_zbb -mabi=lp64d`).
   * `SELECT pg_jit_available();` → `f` (no `llvmjit.so` built; `jit = off` upstream default).
   * Kernel flags verified: `CONFIG_IO_URING=y`, `CONFIG_ARM_SMMU_V3=y`, `# CONFIG_HUGETLBFS is not set`, `# CONFIG_TRANSPARENT_HUGEPAGE is not set`; `sch_fq` and `sch_fq_codel` qdiscs are NOT compiled into RockOS `6.6.88-win2030` (`mq` + `pfifo_fast` on `end0`/`end1`, `noqueue` on `bond0`).
   * **Quiescent Thermals & Power (`pwm1 = 60%`, `4,181 RPM`):** `PVT0 = 36.64 °C`, `PVT1 = 36.87 °C`, `INA226 = 11.875 W`, `PAC1934 SoM = 4.58 W / SoC = 2.63 W / CPU = 0.62 W`.
   * **5 s `perf stat` Quiescent Floor:** `452.2M` cycles, `335.3M` instructions (`0.74 IPC`), `1,676` ctx-sw, `73` migrations, `10,096` page-faults, `16.40M` L1d misses, `377.6k` LLC misses.
   * **Timer Precision (`pg_test_timing -d 3`):** **`309.49 ns/loop`** (`99.9918% <= 1023 ns`).
3. **Exp 1.0 — Stock RVDK PG 19.0 Base Baseline (`128MB` SB, `io_method = worker`, stock `cubic` / `512` rings / `rx=203` NIC, over LAN):**
   * Ping RTT: `0.110 / 0.144 / 0.399 / 0.028 ms`
   * `S100` (`1.5 GB`): `RO c=1 = 2,913.05 TPS (0.343 ms)` | `RO c=16 = 18,527.55 TPS (0.864 ms)` | `RW c=16 (prepared) = 2,600.93 TPS (6.152 ms)` | `RW c=16 (simple) = 1,974.89 TPS (8.102 ms)` | `1M LOGGED COPY = 85,827 rows/s (15.28 MiB/s)`.

---

## 3. Phase 1 — Controlled Subsystem Ablations

### 3.1 Dual-1GbE `bond0` (`st_gmac`) Coalescing, `RPS`, `GRO` & `busy_poll` Factorial + Interleaved A/B
After confirming `sch_fq` and `sch_fq_codel` are unavailable in RockOS `6.6.88-win2030` (`pfifo_fast` active), we held PostgreSQL 19.0 constant (`shared_buffers = 8GB`, warm `S100`) and ran a 6-profile NIC ablation from `Milk-V Titan` → `bond0`:

| Profile (`Milk-V Titan` → `bond0`) | Config (`cc`, rings, `rx/tx/frames`, `RPS`, `GRO`, `busy_poll`) | Ping RTT (`min / avg / max / mdev`) | `S100 RO c=1` (`TPS / ms`) | `S100 RO c=16` (`TPS / ms`) | `S100 RW c=16` (`TPS / ms`) | `COPY 1M` (`rows/s`) | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- | ---: | :--- |
| `N0_stock` | `cubic`, `512`, `203(202)/1000/25`, `RPS=0`, `GRO=on`, `0` | `0.133 / 0.142 / 0.218 / 0.012` | `3,074.90 / 0.325` | `22,926.67 / 0.698` | `2,789.50 / 5.736` | `77,712` | Stock NIC baseline |
| `N1_blackdrive` | `bbr`, `1024`, `32/128/16`, `RPS=0xc`, `RFS=32768`, `GRO=on`, `0` | `0.094 / 0.103 / 0.308 / 0.021` | `3,654.33 / 0.274` | `22,157.33 / 0.722` | `2,368.99 / 6.754` (**`-15.1%`**) | `75,930` | **REJECT:** `RPS=0xc` IPI tax |
| **`N2_slonik` (Winner)** | **`bbr`, `1024`, `25(24)/1000/32`, `RPS=0`, `RFS=0`, `GRO=on`, `0`** | **`0.090 / 0.102 / 0.449 / 0.036`** | **`3,730.85 / 0.268`** | **`23,855.00 / 0.671`** | **`2,860.12 / 5.594`** | **`88,113` (#1)** | **Selected (confirmed in A/B)** |
| `N3_rx25_tx128` | `bbr`, `1024`, `25(24)/128/16`, `RPS=0`, `RFS=0`, `GRO=on`, `0` | `0.062 / 0.100 / 0.179 / 0.014` | `3,785.13 / 0.264` | `23,370.44 / 0.685` | `2,969.88 / 5.387` | `87,069` | Tested in interleaved A/B |
| `N4_gro_off` | `bbr`, `1024`, `25(24)/1000/32`, `RPS=0`, `RFS=0`, `GRO=off`, `0` | `0.088 / 0.098 / 0.162 / 0.011` | `3,732.58 / 0.268` | `23,993.21 / 0.667` | `2,779.90 / 5.756` (`-2.8%`) | `88,068` | **REJECT:** `GRO=on` wins RW |
| `N5_busypoll50` | `bbr`, `1024`, `25(24)/1000/32`, `RPS=0`, `RFS=0`, `GRO=on`, `50` | `0.079 / 0.098 / 0.251 / 0.017` | `3,898.59 / 0.257` | `16,774.41` (**`-29.7%`**) | `2,451.30` (**`-14.3%`**) | `78,476` (`-10.9%`) | **REJECT:** burns OoO harts |

* **Interleaved A/B (`N2` `tx=1000/32` vs. `N3` `tx=128/16`, `A1 → B1 → A2 → B2`):** Because `N3` appeared faster on a single pass, we interleaved two full passes of each:
  * **`tx = 1000 / 32` (`A1/A2`):** `RO c=16 = 23,837.4 / 23,805.8` (mean **`23,821.6 TPS`**, **`+3.1%`** vs. `tx=128/16`) · `RW c=16 = 3,085.3 / 3,110.5` (mean **`3,097.9 TPS`**, **`+1.7%`** vs. `tx=128/16`) · Ping `0.096 / 0.098 ms`.
  * `tx = 128 / 16` (`B1/B2`): `RO c=16 = 22,992.9 / 23,213.9` (mean `23,103.4`) · `RW c=16 = 3,032.4 / 3,062.2` (mean `3,047.3`) · slightly faster `RO c=1` (`3,727.1 / 3,818.4` vs. `3,658.7 / 3,771.0`), but higher TX IRQ rate costs concurrency throughput. **Locked `rx-usecs 25 tx-usecs 1000 tx-frames 32`.**

### 3.2 `wal_compression` & `wal_buffers` Ablation (Post-Checkpoint `Scale 100 c=16 30s` + `1M COPY`)
| `wal_compression` | Post-CKPT `S100 c=16` TPS | Avg Latency | WAL Generated | WAL Ratio | `1M LOGGED COPY` (`rows/s` / WAL) | Verdict |
| :--- | ---: | ---: | ---: | ---: | :--- | :--- |
| `zstd` | `2,646.64` | `6.045 ms` | `74.28 MiB` | `10.11×` | `88,171` / `185.30 MiB` | CPU-bound on 4 scalar harts |
| **`lz4` (Winner)** | **`2,897.59` (`+9.5%` vs `zstd`, `+1.7%` vs `off`)** | **`5.522 ms`** | **`133.66 MiB`** | **`5.62×`** | `78,158` / `185.30 MiB` | **Fastest OLTP + `5.62×` WAL cut!** |
| `off` | `2,848.21` | `5.618 ms` | `750.68 MiB` | `1.00×` | `86,482` / `185.36 MiB` | `5.62×` NVMe write amplification slows OLTP |

* **`wal_buffers` (`lz4`, `25 s` `S100 c=16`):** `16MB` = `2,941.90 TPS (5.439 ms)` vs. **`64MB` = `2,943.94 TPS (5.435 ms)`** — retained `64MB` for 4-stream parallel `COPY` burst absorption.

### 3.3 Full-Buffer `shared_buffers` Sweep (`Scale 1000` `15 GB`, `25.4 GiB` RockOS RAM, `huge_pages = off`)
Local `Scale 1000` (`100M` rows, `15 GB`) initialized in **`395.01 s`** (`286.12 s` generate + `1.00 s` vacuum + `107.87 s` PK build). Each `shared_buffers` point executed a full cold drop + `pg_prewarm` before timed `c=16` RW (`25 s`) & RO (`20 s`) runs over LAN:

| `shared_buffers` | Warm `S1000 c=16` RW (`TPS / ms`) | Warm `S1000 c=16` RO (`TPS / ms`) | `buff/cache` | Post-Prewarm `PageTables` | Verdict |
| :--- | :--- | :--- | ---: | ---: | :--- |
| `4GB` | `2,536.10 / 6.309` | `17,383.25 / 0.920` | `19,283 MiB` | `11.2 MiB` | Under-allocates `shared_buffers` |
| `6GB` | `2,563.20 / 6.242` | `17,395.72 / 0.920` | `21,375 MiB` | `15.4 MiB` | Leaves `~4.0 GiB` unused RAM |
| **`8GB` (#1 Peak)** | **`2,575.46 / 6.212` (#1)** | **`17,780.63 / 0.900` (#1: `+2.2%` vs `6GB`, `+16.0%` vs `10GB`)** | **`23,472 MiB`** | `19.6 MiB` | **Global optimum: `8G SB + 15G OS < 25.4G`!** |
| `10GB` | `2,546.16 / 6.284` (`-1.1%`) | `15,327.04 / 1.044` (**`-13.8%`**) | `25,111 MiB` | `23.7 MiB` | Crosses `25.4 GiB` double-buffering cliff |
| `12GB` | `2,464.67 / 6.492` (`-4.3%`) | `14,808.80 / 1.080` (**`-16.7%`**) | `25,109 MiB` | `27.9 MiB` | Severe `Sv48` 4K TLB & reclaim stall |

### 3.4 Pure-XFS Writeback (`vm.dirty_*`), `flush_after` & `bgwriter` Under Live Forced Checkpoints
An initial sequential sweep (`W1 → W5`) exhibited a monotonic checkpoint-wall drop (`29.76 s → 17.58 s`) caused by initial prewarm/dirty-set decay (Postmortem #2). Re-running with strict **pre-pass `CHECKPOINT;` + 10 s dirtying warm-up + interleaved A/B order** on `Scale 1000 c=16` (`35 s` with live `CHECKPOINT` at `t = 8 s`) isolated the true optimum:

| Interleaved Pass (`dirty_bg/dirty`, `bfa`, `cfa/bgfa=1MB`, `bgw=20ms/800/6.0`) | Live-CKPT `S1000 c=16` RW TPS | Avg Latency | Live `CHECKPOINT` Wall | Verdict |
| :--- | ---: | ---: | ---: | :--- |
| `W5a` (`128M/512M`, `bfa = 512kB`) | `2,546.80` | `6.282 ms` | `9.651 s` | First interleaved pass |
| `W4a` (`256M/1024M`, `bfa = 0`) | `2,553.47` | `6.266 ms` | `11.109 s` | **Slowest fsync wall (`+16.6%`)** |
| `W3a` (`128M/512M`, `bfa = 0`) | `2,535.20` | `6.311 ms` | **`9.252 s`** (#1 wall) | Fastest checkpoint completion |
| `W2a` (`64M/256M`, `bfa = 0`) | `2,575.82` | `6.212 ms` | `10.343 s` | Tighter window slows checkpoint |
| `W5b` (`128M/512M`, `bfa = 512kB`) | `2,592.00` | `6.173 ms` | `10.263 s` | `sync_file_range` adds backend overhead |
| **`W3b` Winner (`128M/512M`, `bfa = 0`)** | **`2,611.06` (#1 peak)** | **`6.128 ms`** | **`9.817 s` (mean `9.53 s`)** | **Selected: fastest wall + highest peak TPS!** |

### 3.5 PG 19.0 Vacuum Buffer & Brand-New Parallel Autovacuum (`autovacuum_max_parallel_workers`)
PostgreSQL 19.0 raised default `vacuum_buffer_usage_limit` `8×` (`256kB → 2MB`) and added **`autovacuum_max_parallel_workers`** (default `0`). Tested cold-cache on a `5M`-row (`1,247 MB`), 3-index table (`PK + idx_k1 + idx_k2`) after deterministic 20–25% updates (comparing identical dirty-page fraction passes):
* **`vacuum_buffer_usage_limit` (`83.33%` dirty pages = `131,580` pages, `1M` dead tuples, `PARALLEL 0`):**
  * `2MB` (PG 19.0 default): `102.46 MB/s` read / `102.40 MB/s` write, `26.33 s` elapsed.
  * **`64MB` (Winner):** **`112.54 MB/s` read / `112.47 MB/s` write, `23.97 s` elapsed (`+9.8%` rate, `-9.0%` wall time vs. PG 19's `2MB` default)**. (`16MB` vs. `128MB` on the `16.67%` pass: `106.48 → 110.18 MB/s`, confirming `64MB` hits the knee.)
* **PG 19.0 Parallel Index Vacuum (`80.00%` dirty pages = `131,581` pages, `1.25M` dead tuples, `3` indexes, `buffer_usage_limit = 64MB`):**
  * `PARALLEL 0`: `107.48 MB/s` read / `107.42 MB/s` write, `25.58 s` elapsed.
  * **`PARALLEL 2` (`2` workers launched + leader = `3` indexes in parallel):** **`131.73 MB/s` read / `131.65 MB/s` write, `20.87 s` elapsed — `+22.6%` faster throughput & `-18.4%` wall time while reserving 1 OoO hart!** Retained **`autovacuum_max_parallel_workers = 2`**.

### 3.6 `50M`-Row Seed, Storage Queue, PG 19 AIO Parameters & 78-Pass Showdown
* **Canonical `50M`-Row (`11 GB`, `LOGGED`) Seed:** `343 s` insert (`-2.8%` vs. `Slonik18`) + **`59 s` B-Tree (`847.5k keys/s`, `-7.8%` vs. `Slonik18`, `-36.6%` vs. `BlackDrive`)** + `78 s` `VACUUM FREEZE + CHECKPOINT` = **`480 s` (`8m 00s`, `-4.0%` faster than `Slonik18`)**.
* **Single-Parameter & Interleaved Cold Sweeps (`50M` rows, `11 GB`):**
  * **Block Scheduler & `io_max_concurrency` (Interleaved `N = 2`):** `none + imc=256` hit **`17,539.50 / 17,548.37 ms`** (`±4.4 ms` variance, mean `17,543.9 ms`, **`-3.4%`** faster than `none + imc=128` mean `18,060.2 ms` and `-1.4%` faster than `mq-deadline + imc=256` `17,905.1 ms`). Upgraded **`io_max_concurrency = 256`** (from `128` in `Slonik18` / `64` in PG 19 default) with `sched = none`.
  * **`read_ahead_kb`:** `128K` (`37,547.5 / 18,192.7 ms`) vs. **`256K` (`37,582.9 / 17,442.4 ms`, `-4.1%` Bitmap)** vs. `512K` (`37,777.5 / 18,144.2 ms`).
  * **`io_combine_limit / io_max_combine_limit`:** `128kB/128kB` (PG 19 default: `37,708.0 / 18,463.8 ms`) vs. **`256kB/512kB` (`37,394.3 / 17,817.9 ms`, `-3.5%` Bitmap)** vs. `512kB/512kB` (`37,178.5 / 17,937.5 ms`) vs. `1MB/1MB` (`37,223.8 / 18,410.8 ms`).
  * **PG 19 Dynamic `worker` Pool (`io_min_workers / io_max_workers`, `eic = 32`):** `2/4` (`35,311.6 / 18,508.2 ms`), `4/4` (`35,385.5 / 18,598.6 ms`), `2/8` (`35,994.1 / 17,108.0 ms`), **`4/8` (`35,148.7 / 17,033.5 ms`)** — proving `io_max_workers = 8` unlocks PG 19's `worker` pool vs. PG 18's `io_workers = 4` ceiling!
  * **`arm-smmu-v3` High-EIC Cliff Check (`io_uring` Bitmap):** `eic = 16` (`18,283.4 ms`) → **`eic = 32` (`17,849.8 ms`)** → `eic = 64` (**`21,321.9 ms`, `+19.5%`**) → `eic = 128` (**`23,800.7 ms`, `+33.3%`**) → `eic = 200` (**`23,707.3 ms`, `+32.8%`**).
  * **`max_parallel_workers_per_gather` (Cold Seq Scan):** **`gather = 2` (`37,171.3 ms`, #1 fastest!)** vs. `gather = 3` (`37,813.4 ms`, `+1.7%`) vs. `gather = 4` (`37,938.5 ms`, `+2.1%`).
* **78-Pass `N = 3` Cold-Cache Showdown (`seed = 20261228`, PyArrow) — The L3 Cache Locality Discovery:**
  * On standalone cold scans, PG 19 `worker(8)` beat `io_uring eic=32` by `-6.3%` on Bitmap (`16,893.6` vs. `18,023.6 ms`) and `-5.9%` on Seq Scan (`35,065.6` vs. `37,257.2 ms`), **BUT hardware PMU counters exposed why `worker(8)` is hazardous for mixed pipelines:** `worker(8)` triggered **`144.3M` LLC misses vs. `59.5M` for `io_uring eic=32` (`2.43×` L3 cache pollution!)** across P550's single shared `4 MiB` L3.
  * Meanwhile, `io_uring eic=32` beat `Slonik18` (`PG 18.7`) across BOTH workloads (**`-2.0%` Bitmap** with **`-17.5%` fewer LLC misses**; **`-4.9%` Seq Scan** with **`-99.0%` I/O wait** [`21,501 → 208.4 ms`]).

### 3.7 60 s 3-Stream Simultaneous HTAP Soak & PG 19.0 Eager Aggregation Proof
Driving `Scale 1000` OLTP (`c=12`) + continuous `50M`-row parallel OLAP + continuous indexed `LOGGED COPY` ETL (`250k`-row chunks) simultaneously for `60 s` from `Milk-V Titan` directly tested our L3 cache locality hypothesis:

| HTAP Profile (`60 s`, 3 Simultaneous Streams) | OLTP `S1000 c=12` (`TPS / avg`) | OLAP `50M`-Row (`runs`) | Indexed `LOGGED COPY` ETL | Peak Thermal (`PVT0/1`) & Power (`INA226`) | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `H0` Stock PG 19.0 (`128M`, `worker 2/8`, `g=2`) | `1,224.99 TPS` (`9.796 ms`) | `1` (`63.76 s`) | — | `39.22 / 39.68 °C` · `13.61 / 14.12 W` | Stock PG 19.0 baseline |
| `H1` Slonik19 (`io_uring`, `gather = 3`) | `1,135.43 TPS` (`10.569 ms`, **`-7.3%`**) | `1` (`63.09 s`) | — | `38.98 / 39.91 °C` · `13.02 / 13.88 W` | **REJECT:** starves OLTP/IRQ harts |
| `H3` Slonik19 (`worker 2/8`, `gather = 2`) | `1,236.16–1,259.70 TPS` (`9.526 ms`) | `1` (`61.49–61.96 s`) | `1,000,000` rows (`15,783 rows/s`) | `38.98 / 39.91 °C` · `12.15 / 13.81 W` | `2.43×` L3 misses penalize OLTP |
| **`H2` Slonik19 (`io_uring`, `gather = 2`, Winner)** | **`1,272.01–1,315.74 TPS` (`9.120 ms`, `+4.4%` vs `H3`, `+12.0%` vs `H1`, `+27.1%` vs `Slonik18`!)** | `1` (`65.49–66.11 s`) | **`1,000,000` rows (`15,920 rows/s`, `+4.2%` vs `Slonik18`)** | **`39.22 / 39.68 °C` · `13.09 / 13.75 W`** (`1,800 MHz` flat, `0` drops) | **Selected: #1 OLTP + #1 ETL + `-58.8%` LLC!** |

* **PG 19.0 `enable_eager_aggregate` Warm-vs-Warm A/B (`10M`-row `pgbench_accounts ⋈ dim_branch`, 100% `shared hit = 166,837–166,843`):**
  * `enable_eager_aggregate = off` (PG 18 plan — `Hash Join` on `10M` rows before `Partial HashAggregate`): `9,420.61 ms`.
  * **`enable_eager_aggregate = on` (PG 19.0 default — pushes `Partial HashAggregate` below `Merge Join`, shrinking join input from `10M → 300` rows):** **`5,202.24 ms` (`1.81×` faster, `-44.8%` execution time!)**.

---

## 4. Root-Cause Postmortems Discovered & Fixed

### Postmortem #1 — PostgreSQL 19.0 Removal of `io_workers` & Prior `Ganesha` Unit Masking
* **Symptom:** Initial preflight revealed two PG 19.0 / transition incompatibilities: (1) PostgreSQL 19.0 removed PG 18's static `io_workers` GUC in favor of `io_min_workers`, `io_max_workers`, `io_worker_idle_timeout`, and `io_worker_launch_interval`, breaking PG 18 showdown/probe scripts that execute `SHOW io_workers;`; (2) a prior `Ganesha` edition had masked `postgresql.service`, leaving `systemctl is-active postgresql` reporting `inactive` even while `postgresql@19-main.service` was active.
* **Fix:** Escalated shared-file PG 19.0 fixes to the swarm coordinator (`brakerrak_ort/probes.py` & `src/benchmarks/run-iouring-showdown.sh`), authored `brakerbox-p550-slonik19.sh` strictly against PG 19.0 GUCs (`io_min_workers = 2`, `io_max_workers = 8`, `autovacuum_max_parallel_workers = 2`, zero `io_workers`), and added explicit `systemctl unmask postgresql.service postgresql@19-main.service` + full stale sibling edition scrubbing in Layer 1.

### Postmortem #2 — Prewarm/Dirty-Set Order Effect During Initial Writeback Ablation
* **Symptom:** Sequential live-checkpoint runs (`W1 → W5`) showed a suspiciously monotonic drop in live `CHECKPOINT` wall time (`29.76 s → 17.58 s`).
* **Root Cause:** Residual dirty buffers from prior runs decayed monotonically across consecutive passes without a pre-pass `CHECKPOINT;` and fixed dirtying window.
* **Fix:** Re-ran Exp 1.4b with strict pre-pass `CHECKPOINT;` + fixed `10 s` dirtying warm-up + interleaved pass order (`W5a → W4a → W3a → W2a → W5b → W3b`), eliminating the order bias and proving `128M/512M` + `bfa = 0` achieves both the fastest checkpoint wall (`9.53 s` mean) and peak OLTP TPS (`2,611.06 TPS`).

### Postmortem #3 — `apt-get update` List Growth During Pass-1 Forge & Zeroing Unformatted `mmcblk0p2`
* **Symptom:** After Phase 2 trimmed `/` to `854 MiB`, running Pass-1 `sudo brakerrak --role brakerbox --tune slonik` grew `/var/lib/apt/lists` by `71 MiB` (since `to_purge` was already `0`).
* **Fix:** Verified `build-image.sh` sysprep strips `/var/lib/apt/lists/*` and `/var/cache/apt/*` cleanly, cleared local lists (`815 MiB` clean rootfs), and zeroed `/boot` free blocks plus unformatted `4 GiB` `/dev/mmcblk0p2` prior to capture so `zstd -19 -T0` compressed the `9,119 MiB` (`8.91 GiB`) raw image down to **`202 MiB` (`2.22%`)**.

---

## 5. Phase 2 — "Race Car" Pure-PG19 Bloat Trim

Executed strictly after Phase 1 completed:
1. **Explicit Runtime Pinning (`apt-mark manual`, `45` packages):** Pinned `postgresql-19`, `postgresql-client-19`, `postgresql-common`, `postgresql-client-common`, `libpq5`, `liburing2`, `liblz4-1`, `libzstd1`, `libicu72`, **`libnuma1`** (new PG 19.0 dependency), `lvm2`, `dmeventd`, `xfsprogs`, `nvme-cli`, `openssh-server`, `network-manager`, `ethtool`, `pciutils`, `iproute2`, `nftables`, `git`, `gnupg`, `curl`, `python3`, `zstd`, `rsync`, `gdisk`, `cloud-guest-utils`, `zerofree`, `linux-perf`, `locales`, `btop`, etc. Strictly preserved all `22` local PG 19.0 `.deb` packages in `/var/lib/rvdk/pgdg-riscv64/19/debs/` (`16 MiB`) for offline `init-payload`.
2. **Pure-PG19 Surgical Purge (`165` packages removed from `486 → 321`; `-203` vs. `524` stock RockOS):** Purged `nfs-ganesha`, `nfs-ganesha-vfs`, `nfs-common`, `rpcbind`, `keyutils`, `btrfs-progs`, `gcc-14`/`g++-14`/`binutils`/`*-dev`, `docbook-*`, `man-db`/`manpages`, `sysstat`, `postgresql-common-dev`, plus all NPU/DSP/GPU/audio/BT/WiFi bloat and auxiliary broker dirs.

| Metric | Stock RockOS | `P550:Slonik18` (`PG 18.7`) | **`P550:Slonik19` (`PG 19.0`) Post-Trim & Post-Reboot** | Delta vs. Stock |
| :--- | ---: | ---: | ---: | :--- |
| **Installed Packages (`dpkg`)** | `524` | `317` | **`321`** (`+4` for PG 19 `libnuma1` + libs) | **`-38.7%`** |
| **Clean Root Filesystem (`/`)** | `2,386 MiB` | `804 MiB` | **`815 MiB`** (`821 MiB` at image capture) | **`-65.8%`** |
| **Post-Reboot Quiescent RAM Used** | `~1,100 MiB` | `887 MiB` | **`854 MiB`** (`25,127 MiB` available) | **`-33 MiB` vs. `Slonik18`** |
| **Loaded Kernel Modules (`lsmod`)** | `24+` | `10` | **`10`** (`btrfs`/`npu`/`dsp`/`gpu`/`fusb` absent) | Pure-PG minimal |
| **Open Listening TCP Ports** | Multi-service | `:22`, `:5432` | **Strictly `:22` & `:5432`** | Zero auxiliary attack surface |
| **Cold Boot Time (`systemd-analyze`)** | `~35 s` | `24.866 s` | **`25.112 s`** (`10.542 s` kernel + `14.569 s` user) | `running` (`0` failed units) |
| **Golden Image Size (`zstd -19`)** | — | `194 MiB` | **`202 MiB`** (`2.22%` of `8.91 GiB` raw) | **`[BRAKERRAK:AUDIT:OK]`** |

---

## 6. Phase 3 — Compilation, Pass-2 Idempotency, Cold Reboot & Golden Image Proof

1. **Compiled DeepTune ([brakerbox-p550-slonik19.sh](../../../../../src/deeptune/brakerbox-p550-slonik19.sh)):** Passed `bash -n` and `shellcheck -x` with `0` warnings/errors on both the outer script and both embedded scripts (`WANT_BOND0_MAC_SH`, `WANT_TUNE_SH`). Synced via `src/scripts/ssh-install.sh` (verified byte-identical SHA-256 `0e1ba2c3c6b4bb8d87db50549a71a212146e711442e0fc4b8a2f985569885c1f` in `/usr/local/share/brakerrak/engine/`). Converged live via `sudo brakerrak --role brakerbox --tune slonik --nvme-dev /dev/nvme0n1 --subnet 192.0.2.0/24 --no-apt-update` across Pass 1 + Pass 2 (`321` packages preserved, `BRAKERRAK_EDITION="slonik19"`, `ENABLE_POSTGRES="true"`, `ENABLE_MQTT_BROKER="false"`, `ENABLE_NFS_SERVER="false"`). Standalone `brakerbox-p550-slonik19.sh apply` reported **`18/18 [SKIP]`**.
2. **Cold Reboot & `11/11 [PASS]` Day-1 ORT (`2026-12-29T00:40:51Z`):**
   * Booted in **`25.112 s`** (`multi-user.target` `14.489 s`), `systemctl is-system-running = running`, `0` failed units, `brakerbox-p550-slonik19-tune.service = active (exited)` (`503 ms` wall / `185 ms` CPU).
   * Verified permanent `end0` MAC inherited on `bond0`, `ethtool -c end0` (`rx=24 µs`, `tx=1000 µs / 32f`), `1024/1024` rings, `GRO=on`, `RPS=0`, `RFS=0`, `busy_poll=0`, `bbr`, `128M/512M` dirty bytes, `APST=0/PS0`, `10` kernel modules, all **`43/43` live PostgreSQL 19.0 GUCs**, and 4-hart PLIC IRQ isolation (`nvme0q1=0`, `mmc0/fan/pvt=1`, `end0=2`, `end1=3`).
   * **`sudo brakerrak ort --stage day1-post-forge`:** **`11/11 [PASS]`** (`ORT-01..06`, `ORT-D1_NVME_4KN = 4096`, `ORT-D1_NVME_XFS_MOUNT = xfs`, `ORT-D1_POSTGRES_ACTIVE = active`, `ORT-D1_POSTGRES_IO_URING = io_uring`, `ORT-D1_VM_HUGEPAGES = kernel lacks CONFIG_HUGETLBFS`, `ORT-06_KERNEL_BUS_HEALTH = 0`; quiescent `36.16 °C` SoC / `36.68 °C` DDR mean, `1,800.0 MHz` flat, `4,190.0 RPM`).
   * **Post-Reboot Warm `S100` Parity:** Local Unix socket `c=1` RO **`9,907.18 TPS (0.101 ms)`**, `c=16` RO **`30,269.70 TPS (0.529 ms)`**, `c=16` RW **`3,892.20 TPS (4.111 ms, +4.3% vs. Slonik18)`**; Remote `Milk-V Titan` LAN `c=1` RO **`3,698.31 TPS (0.270 ms)`**, `c=16` RO **`23,956.19 TPS (0.668 ms, +5.7% vs. Slonik18)`**, `c=16` RW **`3,107.70 TPS (5.149 ms, +6.1% vs. Slonik18)`**.
3. **Golden Image Capture (`[BRAKERRAK:AUDIT:OK]`):**
   * Dropped all temporary benchmark databases (`pgbench`, `pgbench_s1000`, `brakerrak`) and `bench` role, zeroed `/boot` free blocks and unformatted `4 GiB` `/dev/mmcblk0p2`, and ran `sudo brakerrak build-image --live-root --image-name drewvlabs-brakerbox-p550-slonik19-rockos-trixie-riscv64.img --hostname brakerbox-p550` inside RAM `tmpfs` (`821 MiB` rootfs → `9,119 MiB` / `8.91 GiB` audited raw image, `19,574` files, `235,045` 4K blocks + `+1536 MiB` headroom + `zerofree` + `[BRAKERRAK:AUDIT:OK]`).
   * Compressed with `zstd -19 -T0` to **`202 MiB`** (`2.22%` ratio), SHA-256 **`63b1d94614776a62ebd723540d41b4fe93ad4d237a7f4a830e75b76e1cf59846`**, pinned in [media.json](../../../../../src/images/brakerbox/p550-slonik19/media.json), and verified locally via `shasum -a 256 -c` and `zstd -t`.

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
