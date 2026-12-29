<div align="center">

# BrakerBox-VF2:Slonik19 — Tuning, Diagnosis & Validation Engineering Log

*Bare-Metal Systems Engineering Record for `StarFive VisionFive 2 v1.3B` (`JH7110`) Pure PostgreSQL 19.0 `io_uring` Mixed-Pipeline Edge Database Edition*

</div>

---

## 1. Document Purpose & Experimental Method

This document is the complete bare-metal engineering record behind the compiled **`BrakerBox-VF2:Slonik19`** Race-Car edition ([build.md](./build.md) | [brakerbox-vf2-slonik19.sh](../../../../../src/deeptune/brakerbox-vf2-slonik19.sh)). Rather than porting PostgreSQL 18.7 (`Slonik18`) heuristics blindly, every PostgreSQL 19.0 subsystem — including PG 19.0's newly introduced auto-scaling I/O workers (`io_min_workers`/`io_max_workers` replacing removed `io_workers`), `io_combine_limit`, `enable_eager_aggregate`, `autovacuum_max_parallel_workers`, `vacuum_buffer_usage_limit`, `file_extend_method`, recalibrated `Sv39` HugePages demand (`2,163 → 2,192` pages), `wal_compression`, `commit_delay` A-B-A, and `2 MiB` vs. `4 MiB` prewarmed TCP A-B-A — was empirically ablated on real `StarFive JH7110` silicon against both a clean Stock PG 19.0 Base baseline and the prior `BrakerBox-VF2:Slonik18` (`PG 18.7`) record.

### Core Experimental Invariants
1. **Strict Three-Phase Discipline:** Phase 1 completed all six bare-metal mixed-pipeline ablations, the 32-pass PyArrow cold-cache showdown, and the 60 s 1 Hz 3-lane soak *before* Phase 2 executed Race-Car package/service trimming. Phase 3 verified post-trim parity, Pass-2 `62 [SKIP]` idempotency, live persistence (`udevadm trigger` + `systemctl restart brakerbox-vf2-slonik19-tune.service` without software warm reboot), `11/11 [PASS]` Day-1 ORT, and fail-closed `[BRAKERRAK:AUDIT:OK]` Golden Image capture.
2. **External RISC-V Load Generation:** All LAN `ping`, `iperf3`, `pgbench -M prepared` (`Scale 100` `1,503 MB` & `Scale 300` `4,494 MB`), persistent-connection streaming `COPY` ETL (`batch = 2000`), and 3-lane mixed-pipeline soaks (`S300 c=8 RW + 2× COPY + full 50M-row 11 GB OLAP`) were driven over switched 1GbE from an external bare-metal **`Milk-V Titan`** load generator (`UltraRISC UR-DP1000`, 8× OoO harts @ `2.0 GHz`, `64 GiB` DDR4 ECC, PostgreSQL `19.0` client tools) with serialized LAN locking so zero client CPU or cross-board NIC contention tainted VF2 measurements.
3. **Cold-Cache & PyArrow Statistical Rigor:** All 32 passes (`seed = 20261228`) against `brakerrak.brakerrak_io_torture` (`50,000,000` rows, `11 GB`, `1,351,353` heap blocks) ran the 5-step cold-cache isolation protocol (`systemctl stop`, `sync && echo 3 > /proc/sys/vm/drop_caches`, `systemctl start`, `pending_restart = f` check, `pg_stat_reset()` + `pg_stat_reset_shared('io')`), captured `EXPLAIN (ANALYZE, BUFFERS, TIMING, WAL, FORMAT JSON)` alongside SBI PMU counters (`cycles`, `instructions`, `LLC-load-misses`, `dTLB-load-misses`, `context-switches`), and aggregated Parquet/Arrow outputs via `src/benchmarks/analyze_showdown.py` (**PyArrow**).
4. **Honest Measurement Over Cargo-Culting:** Every candidate optimization — including `mq-deadline`, `64M/256M` VM dirty bytes, `shared_buffers = 4.5GB`, `4 MiB` TCP buffers (prewarmed A-B-A), `net.core.busy_poll = 50`, `io_method = worker` (`2..8` & `2..4`), `wal_compression = zstd` & `off`, `commit_delay = 50/100` (A-B-A), `shared_preload_libraries = 'pg_stat_statements'`, and `file_extend_method = write_zeros` — was empirically tested on `JH7110` silicon and reverted whenever it regressed throughput, tail latency, or NVMe stability.

---

## 2. Phase 0 — Silicon Reconnaissance, Ganesha → Pure-PG19 Transition & Stock Baseline

### 2.1 Bare-Metal Platform Provenance (`StarFive VisionFive 2 v1.3B`)

| Subsystem | Observed Hardware / Kernel Property | Pure-PG19 `Slonik19` Implication |
| :--- | :--- | :--- |
| **Board / SoC** | `StarFive VisionFive 2 v1.3B` (`StarFive JH7110`) | 4× `SiFive U74-MC` (2-Wide In-Order) @ `1,500 MHz` (`performance` governor) |
| **ISA / MMU** | `rv64imafdc zba zbb zca zcd zicntr zicsr zifencei zihpm`, `Sv39` | Scalar in-order harts; `CONFIG_HUGETLBFS=y` (`2 MB` HugePages); `jit = off` mandatory |
| **Cache Hierarchy** | `32 KiB L1I + 32 KiB L1D` per hart; **unified `2 MiB` shared L2 (`CCACHE`)** | Small shared LLC penalizes `busy_poll=50`, `4 MiB` TCP buffers, and cross-hart IPIs (`RPS`) |
| **System Memory** | `7,890 MiB` (`8,079,824 kB`) usable LPDDR4 (`1,536 MiB` CMA), `0` swap | Unlocks `4 GB` `shared_buffers` in **`2,192 × 2 MB`** `Sv39` HugePages (`2,163` PG 19.0 reserved + `29` spare) with `>= 3,044 MiB` free |
| **OS & Kernel** | Debian `forky/sid`, `Linux 6.12.5-starfive #70SF SMP riscv64` | Built-in `CONFIG_IO_URING=y`, `CONFIG_EXT4_FS=y`, `CONFIG_TCP_CONG_CUBIC=y`, `CONFIG_NET_SCH_FIFO=y`; **`# CONFIG_XFS_FS is not set`** (so RVDK `mods/nvme-4kn` selects native `4Kn ext4`) |
| **Boot Media** | `128 GB` microSD (`mmcblk1`, GPT `p1..p4`, `ext4` `/`) | `DW MMC` `PLIC IRQ 71, 79` isolated onto `CPU 2` (`noatime,nodiratime,commit=60`, `32M` journald) |
| **Payload NVMe (PCIe1)** | **`1 TB WD_BLACK SN770`** (`15b7:5017`, FW `731100WD`, `nvme0n1`) | PLDA XpressRich-AXI Gen2 ×1 (`5.0 GT/s`, `MaxPayload 128 B`, `MRRS 512 B`), `MDTS=8`, `32 MiB` HMB, native **`4Kn` (`4096 B`)** |
| **Single-LV Storage** | `vg_braker` (`931.51 GiB`) → `lv_pgdata` (`791.78 GiB = 85%VG`) + `139.73 GiB` reserve | Cleanly transitioned from prior `lv_nfsvault` (Btrfs) to `4Kn ext4` (`rw,noatime,nodiratime,data=ordered`); `btrfs` unloaded & blacklisted via `install /bin/false` |
| **PostgreSQL 19.0** | `19.0-2.pgdg+1` (`GCC 16.2.0-9 -O3 -march=rv64gc_zba_zbb -mcpu=sifive-u74`) | Linked with `liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`, `libicu78`, `libnuma1`, `libxml2-16`; `pg_test_timing -d 3` = **`330.04 ns/loop`** (`99.9944% < 2 µs`); `420` GUCs (`io_workers` removed → `io_min_workers`/`io_max_workers`) |
| **Primary NIC (`eth0`)** | `starfive-dwmac` (`stmmac` + `YT8531` PHY), `PLIC IRQ 15–17` | Stock `512/512` rings (max `1024/1024`), stock `rx-usecs=205 / tx-usecs=5000 / tx-frames=25`, `IRQ → CPU 0` |

### 2.2 Clean Stock Pure-PG 19.0 Base Baseline (Before Phase 1 DeepTune)
After removing prior `Ganesha` artifacts (`lv_nfsvault` removed, `nfs-ganesha`/`rpcbind` masked, `btrfs` unloaded, `vg_braker/lv_pgdata` provisioned as `85%VG 4Kn ext4`, and `rvdk postgresql/19-0-base` converged onto `/mnt/nvme_pgdata/postgresql/19/main`), we captured the clean **Stock PG 19.0 Base Baseline** (`shared_buffers=128MB`, `io_method=worker` `2..8`, `wal_compression=off`, `work_mem=4MB`, `io_combine_limit=128kB`, stock VM `10%/20%`, stock `eth0` `512/512` `205/5000/25` `IRQ→CPU0`, `nr_hugepages=0`, `nvme ra=128`):
* **Network:** Ping `0.323 / 0.368 / 0.447 / 0.020 ms`; 1-stream `IN 940 Mbps` (`0r`) / `OUT 941 Mbps` (`0r`); 4-stream bidir `928 + 931 = 1,859 Mbps` (`+666` GMAC RX overflows, `702/591` retrans).
* **Local `S100` (`RO / RW`):** `c=1` `4,102.6 / 621.5` | `c=8` `14,136.2 / 1,901.1` | `c=16` `11,882.3 / 1,788.4`.
* **Remote Warm `S100` (`1,503 MB`) (`RO / RW`):** `c=1` `1,705.9 / 244.0` | `c=4` `6,274.2 / 911.6` | `c=8` `10,218.3 / 1,421.2` | `c=16` `9,616.9 / 1,514.2` | `c=32` `8,066.9 / 1,287.6`.
* **Remote Warm `S300` (`4,494 MB`) (`RO / RW`):** `c=1` `1,403.5 / 225.4` | `c=8` `8,100.2 / 1,258.3` | `c=16` `7,312.7 / 1,412.3`.
* **Streaming `COPY` (`batch=2000`, persistent `psql`):** `w=2` `47,122.6 rows/s` (`p99 119.39 ms`); `w=4` `75,461.4 rows/s` (`p99 151.90 ms`).
* **45 s Full-Table 3-Lane Mixed Soak (`S300 c=8 RW + 2× COPY + 50M-row 11 GB OLAP`):** `476.03 TPS` (`16.806 ms`) | `14,826.9 rows/s` COPY (`p99 443.36 ms`) | `1` full `11 GB` OLAP query (`73,332.5 ms`).

---

## 3. Phase 1 — Six Controlled Bare-Metal PG 19.0 DeepTune Ablations

### 3.1 Ablation 1 — NVMe Block Queues (`none` vs. `mq-deadline`, `read_ahead_kb`), VM Dirty Writeback & `file_extend_method`
With SN770 `APST = 0 / PS = 0`, `io_timeout = 3000 ms`, and `rq_affinity = 1` locked:
* **NVMe Scheduler (`none` vs. `mq-deadline`):** `none` delivered **`337 MB/s`** direct 2 GiB sequential read (**`+4.3%`** over `mq-deadline`'s `323 MB/s`) with zero scheduler CPU overhead and statistical parity on local `S300 c=16 RW` (`1,606.6` vs. `1,621.2 TPS`). **Winner: `none`.**
* **NVMe `read_ahead_kb` (`128 / 256 / 512`):** `245 / 247 / 248 MB/s` buffered 2 GiB read. Verified Linux `6.12` `blk-sysfs` ordering bug live: writing `add_random=0` *after* `read_ahead_kb=256` immediately reset `read_ahead_kb` back to **`128`**. Setting `add_random=0` strictly *before* **`read_ahead_kb=256`** matches PG's `io_combine_limit = 256kB` cleanly.
* **PG 19.0 `file_extend_method` (`posix_fallocate` vs. `write_zeros`):** Identical on `4Kn ext4` (`72,173 rows/s`, `p99 183.77 ms` vs. `72,202 rows/s`, `p99 186.42 ms`). Preserved PG 19.0 default `posix_fallocate`.

| VM Dirty Writeback Policy | `COPY w=2` (`p99`) | `COPY w=4` (`p99`) | Post-CKPT `S300 c=16` RW | Verdict |
| :--- | :--- | :--- | :--- | :--- |
| Stock (`10% / 20%`, `500/3000 cs`) | `48,147.9/s` (`99.57 ms`) | `76,738.2/s` (`134.84 ms`) | `1,141.27 TPS` (`14.019 ms`) | Slowest post-checkpoint OLTP recovery |
| **`32 MiB / 128 MiB` (`100/500 cs` — WINNER)** | `47,727.0/s` (`102.44 ms`) | `73,709.5/s` (**`176.96 ms`**) | **`1,294.74 TPS` (`+13.4%`, `12.358 ms`)** | **Matches SN770 `32 MiB` HMB; `-15.1%` lower `w=4` p99 vs. `64M/256M`** |
| `64 MiB / 256 MiB` (`100/500 cs`) | `47,871.3/s` (`101.91 ms`) | `74,394.2/s` (`208.33 ms`, **`+17.7%` worse p99!**) | `1,306.45 TPS` (`12.247 ms`) | Overflows `32 MiB` HMB, spiking `COPY w=4` tail |

### 3.2 Ablation 2 — PG 19.0 `shared_buffers` & `Sv39` `2 MB` HugePages Sweep (`2 GB → 4.5 GB` + `off` vs. `on`)

| `shared_buffers` (`Sv39` `2 MB` HugePages) | Cold `S300 c=16` RW | Warm `S300 c=8` (`RO / RW`) | Warm `S300 c=16` (`RO / RW`) | Warm `S100 c=8` RO | `S300` Hit % | `MemAvail` | Verdict |
| :--- | ---: | :--- | :--- | ---: | ---: | ---: | :--- |
| `2 GB` (`1,155` HP, `on`) | `1,422.5` | `3,796.7 / 1,137.0` | `7,184.9 / 1,504.1` | `7,464.4` | `83.57%` | `5,233 MiB` | Under-utilizes `8 GiB` LPDDR4 |
| `3 GB` (`1,664` HP, `on`) | `1,440.5` | `5,530.2 / 1,382.5` | `7,404.4 / 1,520.5` | `7,868.4` | `84.86%` | `4,183 MiB` | Mid-curve |
| `4 GB` (`0` HP, **`huge_pages=off`**) | `1,389.5` | `5,593.6 / 1,364.9` | `6,937.8 / 1,444.6` | `7,772.2` | `85.64%` | `7,408 MiB` | `Sv39` 4 KiB TLB walk penalty (`-3.4%` to `-7.2%`!) |
| **`4 GB` (`huge_pages=on` — WINNER)** | **`1,456.7` (`+4.8%` vs. off)** | **`5,519.2 (+45.4% vs 2G) / 1,411.6 (+24.2%)`** | **`7,436.2 (+7.2% vs off) / 1,507.1 (+4.3%)`** | **`8,088.7 (+4.1% vs off)`** | **`86.22%`** | **`3,132 MiB`** | **Global optimum: `2,163` PG19 `io_uring` HP → allocate `2,192` (`+29` spare)** |
| `4.5 GB` (`2,460` HP, `on` — REJECTED) | `1,453.9` | `5,668.2 / 1,426.4` | `7,411.9 (-0.3%) / 1,523.4` | `8,325.4` | `86.64%` | `2,630 MiB` | Sacrifices `502 MiB` OS/work_mem headroom for flat `S300 c=16 RO` |

**PG 19.0 Exact HugePages Discovery:** Querying `SHOW shared_memory_size_in_huge_pages` on PG 19.0 with `shared_buffers = 4GB`, `wal_buffers = 64MB`, `max_connections = 150`, `autovacuum_worker_slots = 16`, and `io_max_concurrency = 64` returned **`2,155`** under `io_method = worker` and **`2,163`** under `io_method = io_uring` (`+12` pages / `+24 MB` over PG 18.7's `2,151`). Allocating **`vm.nr_hugepages = 2192`** (`4,384 MiB`) ensures `29` spare HugePages on `8 GiB` VF2 (`1,184` on `4 GiB` VF2).

### 3.3 Ablation 3 — 3-Way PLIC IRQ Isolation, Pure-SQL `starfive-dwmac` Coalescing, `busy_poll` & Prewarmed A-B-A TCP
Pinning `dw-mci` + `17030000.power-controller` + `ttyS0` → `CPU 2` and `eth0` → `CPU 3` (leaving `CPU 0` exclusive to NVMe MSI-X and `CPU 1` 100% IRQ-free) with `1024/1024` rings and `RPS=0 / XPS=0`:

| Pure-SQL NIC Profile (`eth0`, `1024/1024`, 3-Way PLIC IRQ) | Ping RTT (`avg`) | `S100 c=1` (`RO / RW`) | `S100 c=8` (`RO / RW`) | `S100 c=16` (`RO / RW`) | `iperf3` (`IN/OUT` · Bidir) | Verdict |
| :--- | ---: | :--- | :--- | :--- | :--- | :--- |
| Stock (`512/512`, `205/5000/25`, `IRQ→CPU0`, `212K`) | `0.368 ms` | `1,705.9 / 244.0` | `10,218.3 / 1,421.2` | `9,616.9 / 1,514.2` | `940/941` · `1,859` (`+666` ov) | Baseline |
| `49/250/16` (`2 MiB` TCP, `bp=0`) | `0.185 ms` | `2,139.3 / 339.4` | `14,628.4 / 1,757.0` | `15,816.2 / 1,726.0` | `941/941` · `1,857` (`+541` ov) | High `c=1` SQL latency (`0.467 ms`) |
| **`32 (hw 31)/128/8` (`2 MiB` TCP, `bp=0` — WINNER)** | **`0.175 ms`** *(post-trim **`0.160 ms`**)* | **`2,912.4 (0.343 ms) / 369.9`** *(Ph1 peak **`2,996.8 / 389.7`**)* | **`16,045.8` A-B-A mean** *(peak **`16,910.9`**)* | **`15,870.1` A-B-A mean** | **`941/941` · `1,856`** (`0` SQL soak ov) | **`+36.1%` `c=1` RO over `49/250/16`; best L2 locality** |
| `32/128/8` + `busy_poll=50` *(REJECTED)* | `0.184 ms` | `2,897.8 / 372.4` | `14,440.0 (-5.9%) / 1,654.9` | **`13,480.5 (-13.4%!) / 1,508.5 (-9.5%!)`** | `941/941` · `1,858` | Spin-polling starves 2-wide in-order U74 |
| `32/128/8` + `4 MiB` TCP *(REJECTED via A-B-A)* | `0.178 ms` | `2,885.2 / 378.5` | `15,794.9` A-B-A mean (`-1.6%` vs `2M`) | `15,798.1` A-B-A mean (`-0.5%` vs `2M`) | `941/941` · `1,858` | Prewarmed A-B-A proved `2 MiB` wins (`16,046` vs `15,795`) |

*Methodological Note on `2 MiB` vs. `4 MiB` A-B-A:* Because `4 MiB` ran last in the initial sweep (with warmer buffers), it initially looked higher (`16,376` vs. `15,343`). Running a strict `pg_prewarm`-controlled A-B-A tie-breaker (`2M_1 → 4M_1 → 2M_2 → 4M_2`) exposed the warmup artifact and proved **`2 MiB` beat `4 MiB`** on both `c=8 RO` (`16,045.8` vs. `15,794.9 TPS`, **`+1.6%`**) and `c=16 RO` (`15,870.1` vs. `15,798.1 TPS`, `+0.5%`).

### 3.4 Ablation 4 — PG 19.0 `io_combine_limit` (`128/256/512kB`) & Auto-Scaling `worker` vs. `io_uring`
Single-pass cold-cache screening on `brakerrak_io_torture` (`50M` rows, `11 GB`) before the 32-pass PyArrow showdown:

| PG 19.0 Async I/O Profile | Cold Bitmap Heap Scan (`991k` blks) | Cold Parallel Seq Scan (`1.35M` blks) | NVMe Lost-MSI Timeouts | Verdict |
| :--- | ---: | ---: | ---: | :--- |
| `io_uring`, `io_combine_limit = 128kB` | `46,829.1 ms` | `56,795.4 ms` | `1` | Smaller read combining increases PLDA submission rate |
| **`io_uring`, `io_combine_limit = 256kB` (WINNER)** | **`40,907.2 ms` (`-12.6%` vs. `128kB`)** | `58,372.8 ms` | **`0`** | **Fastest buffered Bitmap, `0` MSI timeouts, matches `nvme ra=256`** |
| `io_uring`, `io_combine_limit = 512kB` | `41,120.6 ms` | `56,842.4 ms` | `0` | Tied with `256kB`; kept `io_max_combine_limit = 512kB` for session opt-in |
| `worker` (`io_min=2, io_max=8`, PG 19 default) | `41,491.5 ms` | `53,333.0 ms` | **`1`** | Still triggers PLDA MSI timeout on scattered Bitmap reads |
| `worker` (`io_min=2, io_max=4` — REJECTED) | **`113,835.9 ms` (`2.78×` slower!)** | `53,290.4 ms` | **`19`!!** | **Smoking-gun proof: concurrent `preadv` workers trigger JH7110 PLDA MSI storms** |

### 3.5 Ablation 5 — `wal_compression`, `backend_flush_after`, `commit_delay` A-B-A & `pg_stat_statements`

| Parameter Ablated | Candidate Values | Measured Result (`Milk-V Titan` → `VF2:Slonik19`) | Decision |
| :--- | :--- | :--- | :--- |
| **`wal_compression`** *(post-CKPT `S100`/`S300 c=16 RW` + `COPY w=4`)* | `zstd` vs. **`lz4`** vs. `off` | `zstd`: `1,440.7` (`26.3 MiB`) / `1,137.6` (`37.7 MiB`) · **`lz4`**: **`1,730.2 (+20.1%, 48.2 MiB)` / `1,418.8 (+24.7%, 75.0 MiB)`** · `off`: `1,733.8` (`260.9 MiB`, **`5.41×` WAL!**) / `1,482.4` (`297.5 MiB`, **`3.97×` WAL!**) | **KEEP `lz4`** *(near-`off` TPS at `4.0–5.4×` less flash WAL)* |
| **`backend_flush_after`** | **`0`** vs. `256kB` | `0`: `S100 c=1 RW 381.4` / `COPY w=2 49,991/s` · `256kB`: `385.3` / `49,339/s` (`-1.3%` COPY) | **KEEP `0`** *(avoids extra sync stalls on Gen2 ×1)* |
| **`commit_delay`** *(A-B-A `0 → 50 → 100 → 0`)* | **`0`** vs. `50` vs. `100` | `0` (Run 1/2): `S100 c=16 1,760.7 / 1,810.8`, `S300 c=16 1,401.8 / 1,442.2`, `COPY w=4 78,705/s (p99 138.0 ms)` · `100`: `S100 c=16 1,808.0`, `S300 c=16 1,440.4`, **`COPY w=4 p99 inflated to 232.7 ms (+68.6%!)`** | **REVERT → `0`** *(A-B-A disproved apparent `c=16` gain; avoids COPY tail penalty)* |
| **`shared_preload_libraries`** | **`''`** vs. `'pg_stat_statements'` | `pg_stat_statements` regressed `S100 c=16 RW` **`-4.5%`** (`1,807.2 → 1,725.8 TPS`) | **KEEP `''`** *(opt-in only for diagnostics)* |

### 3.6 Ablation 6 — PG 19.0 Mixed-Pipeline Parallelism, Parallel VACUUM Storm & HTAP Analytical Features
* **PG 19.0 `enable_eager_aggregate` (`on` vs. `off`):** On a prewarmed `10M`-row analytical join (`pgbench_accounts JOIN pgbench_branches GROUP BY b.bid, b.bbalance`), PG 19.0's new eager aggregation cut execution time from **`10,752.4 ms` (`off`) → `5,717.7 ms` (`on`)** (`5,706.1 ms` at `gather=3`) — a **`1.88×` (`-46.9%`) speedup** on scalar in-order `SiFive U74` harts. Explicitly locked `enable_eager_aggregate = on`.
* **`work_mem` (`4MB` vs. `64MB`):** On `10M`-row `250k`-group HashAgg (`aid % 250000`), `4MB` spilled **`61,368` temp blocks (`479.4 MiB`)** to NVMe in `47,244.0 ms`; **`64MB`** eliminated 100% of temp spill (`0` temp blocks) and finished in **`31,810.2 ms` (`1.49×` faster, `-32.7%`)**.
* **`max_parallel_workers_per_gather` (`2` vs. `3`):** On warm 10M-row HTAP eager-join, `gather = 3` beat `gather = 2` by **`-24.1%`** (`7,518.1 → 5,706.1 ms`, **`1.32×`**) and cut full `11 GB` 50M-row OLAP scan latency in the 45 s 3-lane soak from `76,238.8 → 71,764.1 ms` (`-5.9%`). Kept **`3`**.
* **PG 19.0 Parallel VACUUM & Ring Buffer:** On a multi-index `pgbench_accounts` table (`2` indexes, `500,000` dead tuples), raising `PARALLEL 0 → 2`, `vacuum_cost_limit 200 → 600`, and `vacuum_buffer_usage_limit 2MB → 16MB` cut VACUUM wall time **`-5.6%`** (`11,484 → 10,838 ms`). Enabled **`autovacuum_max_parallel_workers = 2`** and **`vacuum_buffer_usage_limit = 16MB`**.
* **`jit` (`off` vs. `on`):** `5,947.4 ms` (`off`) vs. `5,981.4 ms` (`on`; `llvmjit` absent from Race-Car PG 19.0 build). Kept **`jit = off`**.

---

## 4. Canonical 32-Pass `50M`-Row Cold-Cache `io_method` + `O_DIRECT` Showdown (PyArrow Verified)

Running the PG 19.0-patched `run-iouring-showdown.sh` (`seed = 20261228`, `shared_buffers = 4GB`, `work_mem = 64MB`, `io_combine_limit = 256kB`, `gather_workers = 3`) across **32 isolated cold-cache passes** and aggregating with PyArrow (`analyze_showdown.py`) proved **PostgreSQL 19.0 outperforms PostgreSQL 18.7 (`Slonik18`) on every single cold-cache workload**:

* **Buffered `io_uring` (`eic = 16`, Production Default):** Hits **`44,627.43 ms` P50 (`174.0 MiB/s`, min `43.50 s`, peak `179.9 MiB/s`)** on Bitmap Heap Scan — **`-4.8%` faster (`+7.5%` NVMe MiB/s) than `Slonik18` (`46,889.27 ms`)**, **`2.02×` faster than `sync (eic=0)`**, and **`6.14×` faster than `worker` (`273,994.56 ms`)**!
* **`io_uring + O_DIRECT` (`debug_io_direct = 'data'`, `eic = 16`):** Hits **`37,722.20 ms` P50 (`200.0 MiB/s`, min `37.29 s`, `-2.3%` vs. `Slonik18`)** on Bitmap Heap Scan (`2.39×` vs. `sync eic=0`, **`7.26×` vs. `worker`**) while cutting **context switches `-98.4%` (`1.03M → 16.6k`)**, **LLC-load-misses `-56.0%` (`1.58B → 695.1M`)**, and **dTLB-load-misses `-99.0%` (`289.9k → 2,909`)**, lifting hardware IPC **`+23.8%`** (`0.42 → 0.52`).
* **New VF2 Gen2 ×1 Sequential Record (`io_uring + O_DIRECT`, `eic = 32`):** Hits **`44,736.72 ms` P50 (`230.8 MiB/s`, min `44.36 s`, peak `232.8 MiB/s`, `-4.5%` vs. `Slonik18`'s `46,857.74 ms`)** with `-87.2%` context switches and `-56.4%` LLC misses. Meanwhile on Bitmap Heap Scan, `eic = 32` regressed **`+9.4%`** vs. `eic = 16` (`37,722 → 41,272 ms`), re-confirming **`effective_io_concurrency = 16`** as the SN770 `32 MiB` HMB knee.
* **PG 19.0 Read-Stream `sync` Gains:** Even `sync (eic=0)` Parallel Seq Scan improved **`-12.6%`** over PG 18.7 (`57,969 → 50,664 ms`, `204.2 MiB/s`) thanks to PG 19.0's sequential scan read-stream improvements.
* **Production Default Choice:** Buffered `io_uring` (`eic = 16`, `io_combine_limit = 256kB`) remains the safe production default because `debug_io_direct` is a developer GUC that bypasses OS page cache for working sets slightly larger than `shared_buffers` (e.g., `S300` `4.5 GB`).

*(See [build.md Section 4.B](./build.md#b-canonical-32-pass-50m-row-11-gb-cold-cache-io_method--o_direct-showdown-pyarrow-p50-vs-slonik18) for the full 12-row PyArrow P50 + PMU table.)*

---

## 5. Phase 2 — Race-Car Bloat & Image Trim + Post-Trim Zero-Regression Parity

Only after Phase 1 ablations, the 32-pass PyArrow showdown, and the 60 s 1 Hz soak completed did we execute Phase 2 Race-Car trimming via `brakerbox-vf2-slonik19.sh`:
1. **Installed `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`** and ensured first-boot utilities (`ethtool`, `pciutils`, `gdisk`, `cloud-guest-utils`, `zerofree`).
2. **Pinned Core PG 19.0 & RVDK Pass-2 Runtime Packages:** `postgresql-19`, `postgresql-client-19`, `postgresql-common`, `postgresql-client-common`, `libpq5`, `liburing2`, `liblz4-1`, `libzstd1`, `libicu78`, `libnuma1`, `libxml2-16`, `libxslt1.1`, `lvm2`, `xfsprogs` *(kept for `rvdk mods/nvme-4kn` Pass-2 `[SKIP]`)*, `e2fsprogs`, `nvme-cli`, `network-manager`, `openssh-server`, `python3`, `zstd`, `rsync`, `linux-perf`, `git`, `gnupg`, `openssl`, `jq`, `bc`, `btop`, `lz4`.
3. **Surgical Bloat Purge (`570 → 387` packages, `-32.1%`):** RVDK OS DeepTune (`33` packages) + `brakerbox-vf2-slonik19.sh` (`50` packages + orphans) purged NFS-Ganesha, `rpcbind`, Btrfs, legacy PG 18, GPU/VPU/ISP/WiFi/BT/Audio, Docker/containerd, Mesa/LLVM, GCC-14 + GCC-16 + `debhelper`/`docbook`/`bison`/`flex`/`gdb`/`*-dev` build dependencies, `iperf3`, `sysstat`, `man-db`/`groff`, and `exim4` + `bsd-mailx` + `gpg-wks-server` (zero `courier-mta` replacement).
4. **Filesystem & Service Hygiene:** Stripped docs, manpages, non-EN locales, `/opt/ISP`, `/var/lib/rvdk/pgdg-riscv64` (`16 MiB`), stale SD `/var/lib/postgresql/19/main` (`40 MiB`), and `/etc/ganesha`; blacklisted `venc/vdec/jpu/pvrsrvkm/btrfs` (`install btrfs /bin/false`); masked 24 unused units/timers; recorded `EDITION=brakerbox-vf2-slonik19` in `/var/lib/brakerrak/racecar-trimmed.stamp`.

### Footprint Reduction & Post-Trim Parity Proof
| Metric | Pre-Trim Phase 1 | Post-Trim Phase 2 (`VF2:Slonik19`) | Delta |
| :--- | :--- | :--- | :--- |
| **Clean Rootfs Used (`mmcblk1p4`)** | `2,761 MiB` | **`691 MiB`** *(`29 MiB` `/boot`)* | **`-75.0%` (`-2,070 MiB`; `5 MiB` smaller than `Slonik18`!)** |
| **Installed Debian Packages** | `570` | **`387`** | **`-32.1%` (`-183` pkgs, `0` bloat/MTA)** |
| **Loaded Kernel Modules / Open Ports** | `1` / `:22, :5432` | **`1` (`dm_mod`) / `:22, :5432`** | Strictly pure-PG19 kernel surface |
| **Running Services / 10 s Idle Cycles** | `10` / `2.93B` (`BlackDrive`) | **`10` headless / `992.0M`** | **`-66.1%` quiescent CPU cycles (`33.65 °C` SoC, `24 °C` NVMe)** |
| **LAN Ping RTT (`avg / mdev`)** | `0.174 ms / 0.027 ms` | **`0.160 ms / 0.023 ms`** | **`-8.0%` faster post-trim (`-56.5%` vs. stock)** |
| **Warm `S100 c=8` RW / `c=16` (`RO / RW`)** | `1,854.6` / `15,565.9 / 1,798.4` | **`1,853.7` / `15,519.1 / 1,795.9`** | Zero regression (`99.9%` parity) |
| **Streaming `COPY w=4` (`batch=2000`)** | `77,629.1/s` (`p99 185.90 ms`) | **`78,353.5/s` (`p99 149.02 ms`)** | **New record (`+0.9%` rows/s, `-19.8%` p99 tail!)** |
| **45 s Full-Table 3-Lane Mixed Soak** | `487.5 TPS` *(60 s)* · `0` NVMe tmo | **`479.0 TPS` · `12,992/s` COPY · `71.8 s` OLAP · `0` NVMe tmo** | Zero regression, `0` NVMe timeouts |

---

## 6. Five Root-Cause Postmortems

### Postmortem #1 — PostgreSQL 19.0 Removal of `io_workers` & Shared-Harness Compatibility
* **Symptom:** Querying `SHOW io_workers;` or porting PG 18.7's `io_workers = 3` drop-in onto PostgreSQL 19.0 failed immediately with `ERROR: unrecognized configuration parameter "io_workers"`.
* **Root Cause:** PostgreSQL 19.0 replaced PG 18's static `io_workers` with dynamic auto-scaling worker GUCs (`io_min_workers`, `io_max_workers`, `io_worker_idle_timeout`, `io_worker_launch_interval`).
* **Permanent Fix:** Compiled `io_min_workers = 2` and `io_max_workers = 4` into `99-z-brakerbox-vf2-slonik19.conf` (zero stale `io_workers` references) and escalated shared-file compatibility (`run-iouring-showdown.sh` + `brakerrak_ort/probes.py`) cleanly so both the 32-pass showdown and Day-1 ORT run natively on PG 19.0.

### Postmortem #2 — PG 19.0 `Sv39` `2 MB` HugePages Growth (`2,151 → 2,163`) & Live Fragmentation Guard
* **Symptom:** PG 19.0 with `shared_buffers = 4GB`, `io_method = io_uring`, `wal_buffers = 64MB`, `max_connections = 150`, and `autovacuum_worker_slots = 16` requires **`2,163`** `2 MB` HugePages (`+12` pages / `+24 MB` over PG 18.7's `2,151`), tightening Slonik18's `2,176` margin. Furthermore, allocating >4 GiB of contiguous `order-9` frames live fails under page-cache fragmentation.
* **Permanent Fix:** Raised `vm.nr_hugepages` to **`2,192`** (`+29` spare HugePages, `1,184` on `4 GiB` VF2) and retained `_ensure_hugepages()` (`sync && drop_caches=3 && compact_memory=1`) inside `brakerbox-vf2-slonik19.sh`.

### Postmortem #3 — JH7110 PLDA PCIe1 Lost-MSI Collapse Persists Under PG 19.0 Auto-Scaling `worker`
* **Symptom:** Despite PG 19.0's new auto-scaling `io_method = worker`, cold Bitmap Heap Scan still triggered **`1` NVMe timeout at `worker=2..8`**, **`19` NVMe timeouts (`113.84 s`) at `worker=2..4`**, and **`273.99 s` (`0.33×`)** at `worker=3`!
* **Root Cause:** Multiple worker processes issuing unbatched concurrent `preadv` requests across harts collide with JH7110's PLDA XpressRich-AXI Gen2 ×1 MSI-X controller.
* **Permanent Fix:** Locked `io_method = io_uring` + `io_combine_limit = 256kB`, SN770 `APST = 0 / PS = 0` (`-d /dev/zero </dev/null`), `io_timeout = 3000 ms`, and 3-way PLIC IRQ isolation (`CPU 0` NVMe-exclusive), achieving **`0` NVMe timeouts** across all tuned `io_uring` passes and mixed soaks.

### Postmortem #4 — Linux `6.12` `blk-sysfs` `add_random` Reset & `CONFIG_XFS_FS=n` Single-LV Behavior
* **Observation:** Verified live on `6.12.5-starfive` that writing `queue/add_random = 0` *after* `queue/read_ahead_kb = 256` immediately resets `read_ahead_kb` to **`128`** via `queue_limits_commit_update()`. Also confirmed `# CONFIG_XFS_FS is not set` in the StarFive `6.12.5` kernel config, so RVDK `mods/nvme-4kn --fs auto` cleanly formats `vg_braker/lv_pgdata` as `4Kn ext4` while keeping `xfsprogs` pinned for Pass-2 `[SKIP]` harmony.
* **Permanent Fix:** Both `61-brakerbox-vf2-slonik19-storage.rules` and `brakerbox-vf2-slonik19-tune.sh` write `add_random=0` **strictly before** `read_ahead_kb=256` (`nvme`) and `512` (`mmcblk`), verified live via `udevadm trigger --subsystem-match=block --action=change`.

### Postmortem #5 — Honest Reversions Against `SiFive U74` Silicon Physics (Including A-B-A Corrections)
Eight candidate settings were empirically disproven on `JH7110` + PG 19.0 and explicitly rejected:
1. **`4 MiB` TCP Buffers:** Initial non-prewarmed sweep appeared higher due to buffer-cache warmth; prewarmed A-B-A proved **`2 MiB` beats `4 MiB`** (`16,045.8` vs. `15,794.9 TPS`, `+1.6%`) inside JH7110's `2 MiB` shared L2.
2. **`commit_delay = 50/100`:** Initial sweep looked promising at `c=16`, but A-B-A (`0 → 50 → 100 → 0`) proved `0` matched `100` on warmed `S100/S300 c=16` (`1,810.8` vs. `1,808.0`) while `100` inflated `COPY w=4` p99 `+68.6%` (`138.0 → 232.7 ms`). Reverted to `0`.
3. **`net.core.busy_poll = 50`:** Crashed `S100 c=16 RO` `-13.4%` and `RW` `-9.5%`. Kept `0`.
4. **`wal_compression = zstd` / `off`:** `zstd` trailed `lz4` by `-19.8%` on `S300 c=16 RW`; `off` wrote `4.0–5.4×` more WAL (`297.5 MiB` vs. `75.0 MiB`). Kept `lz4`.
5. **`shared_buffers = 4.5GB`:** Starved `502 MiB` of OS/`work_mem` headroom while flattening `S300 c=16 RO`. Kept `4GB`.
6. **`vm.dirty_bytes = 64M/256M`:** Inflated `COPY w=4` p99 `+17.7%` (`176.96 → 208.33 ms`) past SN770's `32 MiB` HMB. Kept `32M/128M`.
7. **`shared_preload_libraries = 'pg_stat_statements'`:** Regressed `S100 c=16 RW` `-4.5%`. Kept empty by default.
8. **`mq-deadline` NVMe Scheduler:** Slowed direct 2 GiB sequential NVMe read `-4.2%` (`337 → 323 MB/s`). Kept `none`.

---

## 7. Phase 3 — Compilation, Convergence Verification & Golden Image Capture

1. **Compiled & Verified Artifacts:**
   * Edition DeepTune Engine: [src/deeptune/brakerbox-vf2-slonik19.sh](../../../../../src/deeptune/brakerbox-vf2-slonik19.sh) (`bash -n` + `shellcheck -x -S warning` clean on both outer script and embedded `WANT_TUNE_SH`; `59/59` `test_edition_deeptune.py` passed).
   * Appliance Manifest: [src/images/brakerbox/vf2-slonik19/media.json](../../../../../src/images/brakerbox/vf2-slonik19/media.json) (`board: "brakerbox/vf2-slonik19"`, `tag: "vf2-slonik19"`, `variant: "slonik19"`, `gpt_fixup: true`).
2. **Live Bare-Metal Convergence (Zero Software Warm Reboot):**
   * Synced via `ssh-install.sh` to target `/usr/local/share/brakerrak/engine/` (byte-identical SHA-256 verified).
   * Standalone `brakerbox-vf2-slonik19.sh apply`: **`14/14 [SKIP]`** on Pass 2.
   * Full Pass-2 `sudo brakerrak --role brakerbox --tune slonik --no-apt-update`: **`62 [SKIP]`**, zero service restarts, zero config diffs, `lsmod` strictly `dm_mod`.
   * Live `udevadm trigger --subsystem-match=block --action=change` + `systemctl restart brakerbox-vf2-slonik19-tune.service`: confirmed `nvme0n1` (`none`, `rqa=1`, `io_timeout=3000`, `add_random=0`, `ra=256`), `mmcblk1` (`none`, `rqa=2`, `add_random=0`, `ra=512`), `eth0` (`1024/1024`, `31/128/8`), `HugePages_Total=2192` (`2100` free / `2071` rsvd), and all 19 key PG 19.0 GUCs active.
   * Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`): **`11/11 [PASS]`** (`sfctemp = 34.11–34.58 °C`, `1500.0 MHz` all 4 harts, `ORT-06_KERNEL_BUS_HEALTH = 0`, `ORT-D1_POSTGRES_IO_URING = io_uring`, `ORT-D1_VM_HUGEPAGES = 2192/on`).
3. **Golden Image Capture & Hygiene Audit:**
   * Captured live via `sudo brakerrak build-image --live-root --headroom-mib 1536 --zstd-level 19` (`20,605` files, `173,752` 4K blocks = `678.7 MiB` ext4 compacted + `+1536 MiB` headroom + `zerofree` = `2,595 MiB` raw).
   * Passed fail-closed **`[BRAKERRAK:AUDIT:OK]`** (including custom lab-leak `--extra-forbidden` checks), compressed via `zstd -19 -T0` to **`drewvlabs-brakerbox-vf2-slonik19-debian-13-riscv64.img.zst` (`234 MiB`, `9.05%` ratio)**, verified `zstd -t` + `shasum -a 256 -c`, and pinned SHA-256 `bcb0b2ccb391804189f07d218f2f1ea376fb13cb20504410c59906a7d05e9b6f` in `media.json`.

---

## 8. Diagnostic Quick-Reference

```bash
# 1. Inspect live BrakerBox-VF2:Slonik19 convergence status
sudo brakerrak deeptune --role brakerbox --tune slonik status

# 2. Verify PostgreSQL 19.0 GUCs, Sv39 HugePages & io_uring state
sudo -u postgres psql -c "SELECT name, setting, unit FROM pg_settings WHERE name IN ('shared_buffers','huge_pages','huge_pages_status','shared_memory_size_in_huge_pages','io_method','io_min_workers','io_max_workers','effective_io_concurrency','io_combine_limit','io_max_combine_limit','wal_compression','work_mem','max_parallel_workers_per_gather','autovacuum_max_parallel_workers','vacuum_buffer_usage_limit','enable_eager_aggregate','backend_flush_after','commit_delay') ORDER BY name;"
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
