<div align="center">

# BrakerBox-VF2:BlackDrive — Tuning, Diagnosis & Validation Engineering Log

*Bare-Metal Systems Engineering Record for `StarFive VisionFive 2 v1.3B` (`JH7110`) + `1TB WD_BLACK SN770` (`4Kn` PCIe Gen2 ×1)*

</div>

---

## 1. Document Purpose & Experimental Method

This document is the complete bare-metal systems engineering log behind the compiled **`BrakerBox-VF2:BlackDrive`** edition ([build.md](./build.md) | [brakerbox-vf2-blackdrive.sh](../../../../../src/deeptune/brakerbox-vf2-blackdrive.sh)). Rather than publishing only final configuration files, it records every baseline measurement, microarchitectural ablation, honest reversion, and root-cause postmortem observed while tuning a **4-hart 2-Wide In-Order `SiFive U74-MC`** data broker running **PostgreSQL 18.7 `io_uring`**, **NFS-Ganesha V15.13**, and **`PigeonCoop`** over microSD root OS + a dedicated `1TB WD_BLACK SN770` M.2 NVMe payload.

### Core Experimental Invariants
1. **Strict Single-Variable Isolation:** Every storage, PCIe, IRQ, NIC coalescing, NFS-Ganesha, `PigeonCoop`, and PostgreSQL parameter was measured before and after with zero overlapping background benchmarks.
2. **Real Hardware-Driven Load Generation:** All LAN `iperf3`, remote `pgbench -M prepared`, NFSv4.2 `fio` (`nconnect=4`, `rsize/wsize=1 MiB`), `PigeonCoop` MQTT firehose, and combined Triple-Play contention tests were driven over switched 1GbE from an external x86_64 `MuleBox` load generator (`Intel Core i9-9900K`, 8C/16T, `32 GB` DDR4, `2.5GbE` NIC).
3. **Cold-Cache & Multi-Iteration Statistical Rigor:** All `50,000,000`-row (`11 GB`, `LOGGED`) PostgreSQL 18.7 `io_method` ablations paused `pigeoncoop` and `nfs-ganesha`, restarted PostgreSQL, flushed OS page cache (`sync && drop_caches=3`), verified exact query plans (`EXPLAIN (ANALYZE, BUFFERS, TIMING, FORMAT JSON)`), captured SBI hardware PMU counters (`cycles`, `instructions`, `LLC-load-misses`, `context-switches`), and aggregated `N = 3` randomized iterations via PyArrow (`analyze_showdown.py`).
4. **Honest Measurement Over Cargo-Culting:** Tunes that worked on 8-hart OoO `UR-DP1000` (`BrakerBox-Titan:BiDrive`) or `BlaiseBox-VF2:Hailo8` (`MRRS=4096 B`, `RPS=fe`, `effective_io_concurrency=64`, `io_method=worker`, `tc htb + BBR`) were independently tested on `JH7110 + SN770` — and **reverted whenever silicon physics proved them neutral or harmful**.

---

## 2. Phase 0 — Silicon Reconnaissance & Hardware Provenance

### 2.1 Microarchitecture, Cache Topology & Kernel Capabilities (`StarFive JH7110`)
Full Day-0 hardware inspection on the bare-metal `DevBox-VF2` testbed (`StarFive VisionFive 2 v1.3B`) established exact silicon boundaries:

| Subsystem | Observed Hardware / Kernel Property | Engineering Implication |
| :--- | :--- | :--- |
| **Board / SoC** | `StarFive VisionFive 2 v1.3B` (`StarFive JH7110`) | 4× `SiFive U74-MC` (2-Wide In-Order) @ `1500 MHz` (`performance` governor) |
| **ISA / MMU** | `rv64imafdc zba zbb zca zcd zicntr zicsr zifencei zihpm`, `Sv39` | Scalar In-Order execution; `2 MB` HugePages supported; `jit = off` mandatory |
| **Cache Hierarchy** | `32 KiB L1I` (8-way) + `32 KiB L1D` (8-way) per hart; **single unified `2 MiB` (16-way) shared L2 (`CCACHE`)** | Cross-core IPIs (`RPS`, `XPS`, `rq_affinity=2` on NVMe) thrash the small 2 MiB shared L2 |
| **System Memory** | `7,890 MiB` (`8,079,824 kB`) usable LPDDR4 (`1,536 MiB` CMA), `0` swap | `2 GB` `shared_buffers` (`1,155 × 2 MB` HugePages) leaves `~5.1 GiB` for OS page cache + Ganesha + `PigeonCoop` |
| **OS & Kernel** | Debian `forky/sid`, `Linux 6.12.5-starfive #70SF SMP riscv64` | Built-in `nvme` / `nvme_core` / `pcie-plda-host` / `ext4` / `btrfs` / `nf_tables` |
| **Missing Kernel Features** | **`xfs` absent**, **`tcp_bbr` absent** (`reno cubic` only), **`sch_htb`, `sch_fq`, `sch_fq_codel`, `cls_flower`, `cls_u32` all absent** (`pfifo_fast` only) | Tier 0 uses `4Kn ext4`; network latency control must rely on L2-aware `2 MiB` CUBIC buffers, `tcp_limit_output_bytes=1 MiB`, 3-way PLIC IRQ isolation, `starfive-dwmac` coalescing & cgroup v2 weights |
| **Hardware PMU (`perf`)** | `cycles`, `instructions`, `branches`, `branch-misses`, `LLC-load-misses`, `context-switches`, `cpu-migrations` active in HW | `L1-dcache-loads` / `L1-dcache-load-misses` report `<not counted>` on `6.12.5-starfive` |
| **PCIe1 (M.2 Payload)** | `0001:00:00.0` PLDA XpressRich-AXI (`MaxPayload 128 B`) → `0001:01:00.0` **`WD_BLACK SN770 1TB`** (`15b7:5017`, FW `731100WD`) | Link: `5.0 GT/s ×1` (Gen2 ×1 = `4.0 Gb/s`, ~`363 MiB/s` usable); `MDTS=8` (`1024 KiB`); DRAM-less **`32 MiB` HMB** (`hmpre=51200`); native **`4Kn` (`lbaf 1`, `4096 B`)**; `0` media errors |
| **PCIe0 (USB 3.0)** | `0000:01:00.0` VIA `VL805` xHCI (`5.0 GT/s ×1`) | Physically independent root complex from M.2 NVMe payload |
| **Boot / Root Media** | `mmcblk1` `119.2 GiB` microSD (`mmcblk1p4` `ext4` `/`), `DW MMC` `PLIC IRQ 71, 79` | Separate physical I/O bus from NVMe; needs flash-wear protection (`noatime,commit=60`, `32M` journald) |
| **Primary NIC (`eth0`)** | `starfive-dwmac` (`stmmac` + `YT8531` GbE PHY), `PLIC IRQ 15, 16, 17` | Stock `512/512` rings (max `1024/1024`), stock `rx-usecs=206 / tx-usecs=5000 / tx-frames=25` |
| **Thermal Telemetry** | `/sys/class/hwmon/hwmon0` (`sfctemp`) + NVMe SMART (`nvme0n1`) | Idle `34.9–39.5 °C` SoC, `25–28 °C` NVMe composite (`41 °C` Sensor 1) |

### 2.2 Quiescent Stock Baseline vs. Post-Tune Footprint
* **Stock Post-Forge Baseline (before stripping & edition tune):** `2,676 MiB` used (`2,272 MiB` HugePages + `404 MiB` OS), `5,214 MiB` available, **`20` running services** (`isp-ctrl`, `exim4`, `docker`, `containerd`, `docker-registry`, and a leaking `pigeoneer.service` alongside `pigeoncoop`), `222` threads, `sfctemp = 39.10 °C`, NVMe `28 °C`.
* **Post-Convergence Quiescent Footprint (`BrakerBox-VF2:BlackDrive`):** `2,772 MiB` used (`2,310 MiB` pinned in `1,155 × 2 MB` `Sv39` HugePages + `462 MiB` OS/Ganesha/`PigeonCoop`), `5,117 MiB` available, **`16` running services** (listening solely on `:22`, `:5432`, `:1883`, `:2049` + `rpcbind`/`statd`), `sfctemp = 34.92 °C`, NVMe `25 °C`, 10s `perf stat -a` idle `2.93B` cycles / `2.10B` insns (`0.72 IPC`), `63` CPU migrations.

---

## 3. Phase 1 — Storage Layer: `4Kn` Dual-LVM, SN770 `MRRS` Reversion & Linux `6.12` Guard

### 3.1 `WD_BLACK SN770 1TB` (`4Kn ext4`, `/mnt/nvme_pgdata`) Raw Ceilings & Ablation
Because `apt-get install fio` hit a mixed `trixie`/`forky` `libnl-route-3-200` dependency conflict, we compiled `fio-3.39` with native `liburing` support locally in `/tmp` (zero `dpkg` mutation) and benchmarked pre-written `4 × 256 MiB` files (`O_DIRECT`) on `4Kn ext4` (`/dev/mapper/vg_braker-lv_pgdata`, `791.78 GiB` alongside `111.78 GiB` `4Kn Btrfs` `/mnt/nfs_vault` and `27.95 GiB` VG free reserve):

| `fio-3.39` Workload (`O_DIRECT`, pre-written `4Kn ext4`) | Stock (`MRRS=512 B`, `rqa=1`, `ra=128K`) | `MRRS=4096 B` Ablation | `rq_affinity=2` Ablation | Verdict |
| :--- | :--- | :--- | :--- | :--- |
| **`4K` RandRead (`io_uring`, `QD=32×4`)** | **`362.5 MiB/s` (`92,800 IOPS`, `p99 4.15 ms`, `sys 38.3%`)** | `355.5 MiB/s` (`91,000 IOPS`) | `358.7 MiB/s` (`91,827 IOPS`) | Stock `MRRS=512 B` & `rqa=1` win |
| **`4K` RandRead (`psync`, `QD=1×4`)** | **`142.9 MiB/s` (`36,573 IOPS`, `p99 156.7 µs`)** | **`117.9 MiB/s` (`30,173 IOPS`, `-17.5%`!)** | `141.6 MiB/s` (`36,250 IOPS`) | **`io_uring` = `2.54×` IOPS; REVERT `MRRS=4096 B`!** |
| **`8K` RandRead (`io_uring`, `QD=32×4`)** | **`362.7 MiB/s` (`46,408 IOPS`, `p99 11.60 ms`, `sys 33.0%`)** | `362.7 MiB/s` (neutral) | `361.4 MiB/s` (`p99 11.8 ms`) | PCIe Gen2 ×1 line-rate ceiling (`363 MiB/s`) |
| **`8K` RandWrite (`io_uring`, `QD=32×4`)** | **`346.7 MiB/s` (`44,371 IOPS`, `p99 4.88 ms`, `sys 20.5%`)** | `347.2 MiB/s` (neutral) | `345.9 MiB/s` (`p99 5.08 ms`) | `rq_affinity=1` beats `2` on p99 tail |
| **`8K` 70/30 Mix (`io_uring`, `QD=32×4`)** | **`298.4 R / 128.1 W` (`426.5 MiB/s` duplex, `54,592 IOPS`)** | — | — | Full-duplex PCIe Gen2 ×1 saturation |
| **`128K` SeqRead (`io_uring`, `QD=16×4`)** | `284.6 MiB/s` (`p99 38.01 ms`) | `284.0 MiB/s` (neutral) | `283.9 MiB/s` (`p99 40.1 ms`) | 4-file `QD=64` thrashes `32 MiB` HMB prefetch |
| **`128K` SeqRead (`O_DIRECT`, `QD=8×1`)** | **`360.3 MiB/s` (`p99 4.75 ms`)** | — | — | Single-stream `QD=8` hits full Gen2 ×1 ceiling! |
| **`128K` SeqWrite (`io_uring`, `QD=16×4`)** | **`318.3 MiB/s` (`2,540 IOPS`, `p99 35.39 ms`)** | `318.3 MiB/s` (neutral) | `317.8 MiB/s` | Consistent Gen2 ×1 sequential write |
| **Buffered SeqRead (`read_ahead_kb` sweep)** | `128K`: `268.9 MiB/s` · **`256K`: `274.1 MiB/s` (`+1.9%`)** · `512K`: `278.9 MiB/s` (`+3.7%`) | — | — | Selected **`read_ahead_kb=256`** (balanced OLTP + seq) |

### 3.2 Root-Cause Postmortem #1 — Honest Reversion of `MRRS=4096 B` & Single-LLC `rq_affinity=1`
* **Why `MRRS=4096 B` Helped `BlaiseBox-VF2:Hailo8` (`+2.3%`) Yet Regressed `SN770` (`-17.5%` on 4K `psync`):** The Hailo-8 NPU pulls large contiguous `.hef` model weights (`3–30 MB`) across `PCIe1`, so 4096 B read requests amortize request headers. By contrast, `WD_BLACK SN770` over PLDA's `MaxPayload=128 B` link sees zero throughput gain on 8K/128K transfers at `MRRS=4096 B`, while small synchronous 4K `psync` I/O regressed `-17.5%` (`36.6k → 30.2k IOPS`) due to split-completion arbitration across PLDA's small read-completion buffer. **Verdict: Keep stock `MRRS=512 B` untouched.**
* **Single-LLC `rq_affinity=1` Proof:** Because JH7110 has only a single unified `2 MiB` L2 cache shared by all 4 U74 harts (no dual-cluster L3 NUMA split), `rq_affinity=2` forces extra cross-core completion IPIs back to the submitting hart with zero cache locality benefit, degrading `4K` IOPS and inflating `8K`/`128K` p99 latency. **Verdict: `nvme0n1` `rq_affinity=1`; `mmcblk1` `rq_affinity=2` (pinned to `CPU 2` `dw-mci`).**

### 3.3 Root-Cause Postmortem #2 — Linux `6.12` `blk-sysfs` `add_random` Clobbers `read_ahead_kb`
In Linux `6.12`, writing `0` to `/sys/block/<dev>/queue/add_random` invokes `queue_limits_commit_update()`, which silently resets `queue/read_ahead_kb` back to `128 KiB`! Both `/etc/udev/rules.d/61-brakerbox-vf2-blackdrive-storage.rules` and `/usr/local/sbin/brakerbox-vf2-blackdrive-tune.sh` therefore write `ATTR{queue/add_random}="0"` **strictly BEFORE** `ATTR{queue/read_ahead_kb}="256"` (`nvme`) and `ATTR{queue/read_ahead_kb}="512"` (`mmcblk`) — verified live via `udevadm trigger --subsystem-match=block --action=change` and enforced by a dedicated pytest regression guard in [test_edition_deeptune.py](../../../../../tests/test_edition_deeptune.py).

---

## 4. Phase 2 — 3-Way PLIC IRQ Isolation, `starfive-dwmac` NIC & Kernel VM Tuning

### 4.1 Baseline Anomaly: CPU 0 Interrupt Pileup & `+930` GMAC RX Overflows
Pre-tuning `iperf3` and `pgbench -S -c 1` from the `2.5GbE` x86_64 `MuleBox` into VF2's `1GbE` `eth0` revealed:
1. **3-Way `CPU 0` IRQ Collision:** `nvme0q0..q4` (`PLDA PCIe MSI`), `dw-mci` (`PLIC IRQ 71, 79`), and `eth0` (`PLIC IRQ 15–17`) **all landed 100% on `CPU 0`** (`151,487` NIC IRQs on `CPU 0`, `0` on `CPUs 1–3`).
2. **High `starfive-dwmac` Coalescing Floor:** Stock `rx-usecs=206 / tx-usecs=5000 / tx-frames=25` inflated LAN ping RTT to `0.390 ms` (`mdev 0.055 ms`) and capped single-client `pgbench -S` at `1,422.0 TPS` (`0.703 ms`).
3. **RX FIFO Overflows:** Stock `512/512` rings suffered **`+930` `rx_gmac_overflow`** drops during 4-stream bidirectional `iperf3`.

### 4.2 Measured Network, Coalescing & `RPS` Ablation (`MuleBox 2.5GbE → VF2 1GbE`)

| Configuration (`eth0` on `6.12.5-starfive`, `cubic` + `pfifo_fast`) | LAN Ping RTT (min/avg/max) | `pgbench -S c=1` | 1-Stream In/Out | 4-Stream Bidir In/Out | `rx_gmac_overflow` Δ | `eth0` IRQs (`CPU0` / `CPU3`) |
| :--- | :--- | :--- | :--- | :--- | ---: | :--- |
| **Stock (`512/512`, `206/5000/25`, `IRQ 0`)** | `0.182 / 0.390 / 0.476 ms` | `1,422.0 TPS (0.703 ms)` | `941 / 941 Mbps` | `936 / 809 Mbps` | `+930` | `151,487` / `0` |
| **3-Way IRQ + `1024/1024` + `99/500/25`, `RPS=0`** | `0.176 / 0.252 / 0.409 ms` | `1,775.2 TPS (0.563 ms)` | `941 / 941 Mbps` | `916 / 652 Mbps` | `+252` | `0` / `100% CPU3` |
| **3-Way IRQ + `1024/1024` + `99/500/25`, `RPS=6`** | — | `1,672.9 TPS (0.598 ms)` *(regressed!)* | — | `939 / 651 Mbps` | — | Proves **`RPS=0` mandatory on 2 MiB L2** |
| **3-Way IRQ + `1024/1024` + `31/128/16`, `RPS=0`** | `0.141 / 0.193 / 0.283 ms` | `1,888.1 TPS (0.530 ms)` | `916 Mbps` *(regressed!)* | `936 / 747 Mbps` | `+215` | `191,564` IRQs overloaded U74 |
| **PARETO WINNER: 3-Way IRQ + `1024/1024` + `49(50)/250/16`, `RPS=0`** | **`0.122 / 0.202 / 0.323 ms` (`-48.2%` avg!)** | **`1,801.6 TPS (0.555 ms)` (`+26.7%`, later `2,565.9` full-stack!)** | **`940 / 941 Mbps`** | **`936 / 749 Mbps` (`+97 Mbps` out vs `99 µs`)** | **`+228` (`-75.5%`)** | **`0` / `142,823` (`100% CPU3`)** |

* **Why `rx-usecs=50` (hw `49`) / `tx-usecs=250` / `tx-frames=16` Won Over Both `31 µs` and `99 µs`:** At `31 µs`, `191k` hardirqs/10s saturated a single 2-wide in-order U74 hart and regressed 1-stream inbound TCP to `916 Mbps`. At `99 µs`, 4-stream outbound fell `-97 Mbps` (`652` vs `749 Mbps`) and Duplex Triple-Play PG18 fell `-6.0%` (`317.6` vs `336.6 TPS`). `49 / 250 / 16` sits on the exact Pareto knee: `-48.2%` ping RTT, full `940+ Mbps` wire rate, `-75.5%` fewer GMAC overflows, and higher OLTP TPS under both isolated and Triple-Play load.
* **Kernel VM Writeback (`96-brakerbox-vf2-blackdrive.conf`):** Replaced percentage dirty ratios with deterministic byte caps (`vm.dirty_background_bytes = 33554432` [`32 MiB`], `vm.dirty_bytes = 134217728` [`128 MiB`], `vm.dirty_writeback_centisecs = 100`, `vm.dirty_expire_centisecs = 500`, `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 65536`, `vm.swappiness = 1`) paired with L2-aware `2 MiB` TCP buffers (`tcp_limit_output_bytes = 1048576`, `tcp_slow_start_after_idle = 0`).

---

## 5. Phase 3 — PostgreSQL 18.7 `io_uring`, PLDA MSI-X Postmortem & PyArrow Showdown

### 5.1 Identifying Stock RVDK Gaps & Deterministic 50M-Row Seed
Stock RVDK provisioned `postgresql-18 18.7-1.pgdg+5` (`GCC 16.2.0-8 -O3 -pipe -march=rv64gc_zba_zbb -mcpu=sifive-u74 -mtune=sifive-u74`, `io_method = io_uring`) with `max_worker_processes = 4` (starving parallel queries whenever autovacuum runs), `max_connections = 100`, `huge_pages = try`, and `io_combine_limit = 128kB`. We raised `max_connections = 150`, `max_worker_processes = 12`, `max_parallel_workers = 4`, `max_parallel_workers_per_gather = 3`, `max_parallel_maintenance_workers = 2`, locked `shared_buffers = 2GB` into exact `Sv39` 2MB HugePages (`vm.nr_hugepages = 1155`, `huge_pages = on`, `huge_pages_status = on`), enabled `track_io_timing = on` (`pg_test_timing = 343.91 ns/loop`), and smoothed WAL/bgwriter checkpoints.

We seeded the canonical `50,000,000`-row (`11 GB`, `LOGGED`, `4` workers) `brakerrak_io_torture` table with `pigeoncoop` and `nfs-ganesha` paused:
* **4-Worker Parallel Insert (`50M` rows):** `626 s` (`79,872 rows/s`)
* **B-Tree Index (`idx_brakerrak_io_torture_scatter`, 3 maint workers):** `280 s` (`178,571 keys/s`)
* **`VACUUM (FREEZE, ANALYZE) + CHECKPOINT`:** `171 s`
* **Total Seed Time & Footprint:** `18m 00s` (`10 GB` heap + `339 MB` index = `11 GB`, `1,351,354` heap pages)

### 5.2 Root-Cause Postmortem #3 — JH7110 PLDA PCIe1 Lost-MSI Storm & SN770 APST (`PS 4`) Stall
During the initial cold-cache showdown run, **`io_method = worker` (`io_workers = 3`, `eic = 16`) Bitmap Heap Scan collapsed to `2,285.91 seconds` (`38m 06s`!)** — **`36.6×` slower than `io_uring` (`62.40 s`)** — while `io_uring + O_DIRECT` (`18/18` passes) completed in `36.4–47.8 s` with **zero stalls**!

Live `dmesg`, `nvme get-feature`, and `lspci -vv` diagnosis uncovered a **two-factor hardware/kernel trap**:
1. **121 `nvme nvme0: I/O tag ... QID 1..4 timeout, completion polled` events in `dmesg`:** `75` of them occurred during the single `38m 06s` `worker` pass (`75 × 30 s = 2,250 s` wasted!). `completion polled` proves the `WD_BLACK SN770` **already completed the I/O and wrote the CQE to RAM**, but StarFive JH7110's `PLDA XpressRich-AXI` MSI-X controller (`pcie-plda-host.c`, 4 edge-triggered vectors `QID 1..4` multiplexed onto `CPU 0`) **missed the MSI-X edge** whenever 3 separate `io worker` processes hammered multiple submission queues concurrently across `CPUs 0–3`. Linux then froze for the full `nvme_core.io_timeout = 30,000 ms` before polling the already-completed CQE!
2. **SN770 Aggressive APST (`APSTE: Enabled`, `ITPT = 100 ms → PS 3`, sitting in `PS 4`) + Uncoalesced MSI-X (`TIME=0, THR=1`, feature `0x08` ignored by SN770):**
   * **Fix (Applied Live & Boot-Persisted):** Disabled NVMe APST (`nvme set-feature /dev/nvme0 -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null` — note `-d /dev/zero </dev/null` is mandatory so `nvme-cli` never consumes script stdin!), locked Power State 0 (`-f 0x02 -v 0`), set `nvme_core.default_ps_max_latency_us = 0`, and lowered the active namespace queue timeout `/sys/block/nvme0n1/queue/io_timeout` from `30000` → **`3000` ms** (`10×` faster non-destructive `nvme_poll_cq()` recovery, still `~80×` above SN770's `38 ms` `p99` latency; also note writing `/sys/module/nvme_core/parameters/io_timeout` alone does NOT update an already-probed namespace — you MUST write `/sys/block/nvme0n1/queue/io_timeout`!).
   * **Measured Cure:** Cut lost-MSI frequency dramatically and slashed `worker` Bitmap Scan wall time **`7.2×`** (`2,285.9 s → 318.1 s` P50) — while simultaneously proving that **`io_method = io_uring` is architecturally mandatory on JH7110** (`46.9 s` buffered, `36.4 s` `O_DIRECT`, **`6.78×–8.73×` faster than `worker`**!).

### 5.3 Empirical Proof 1 — Plan-Verified `io_combine_limit` Ablation (`50M` Rows, Cold Cache, `io_uring`, `eic=16`)
*(With `APST=0`, `PS=0`, `io_timeout=3000 ms`, and explicit `enable_seqscan=off; enable_indexscan=off; enable_indexonlyscan=off` guaranteeing exact `989,577`-block `Bitmap Heap Scan` plans):*

| `io_combine_limit` | Parallel Seq Scan (`1.35M` blks) | Bitmap Heap Scan (`991,093` blks) | `msi_poll` Δ | Delta vs. PG 18 Default (`128kB`) |
| :--- | ---: | ---: | ---: | :--- |
| `64kB` | `60,242.2 ms` | `52,107.9 ms` | `2` | `+2.0%` Seq / `+10.1%` Bitmap |
| `128kB` (PG 18 default) | `59,065.9 ms` | `47,334.4 ms` | `2` | Baseline |
| **`256kB` (Selected BlackDrive Default)** | **`58,157.7 ms`** | **`44,227.5 ms`** | **`1`** | **`-1.5%` Seq / `-6.6%` Bitmap / `-50%` MSI polls** |
| `512kB` (`io_max_combine_limit` opt-in) | `57,852.0 ms` | `43,781.9 ms` | `1` | `-2.1%` Seq / `-7.5%` Bitmap |

`256kB` captures `88%` of the `512kB` Bitmap speedup and halves NVMe MSI-X interrupt volume without over-fetching on sparse OLTP queries, while `io_max_combine_limit = 512kB` allows analytical sessions to opt in dynamically.

### 5.4 Empirical Proof 2 — Canonical `N = 3` 5-Mode `io_method` + `O_DIRECT` Showdown (PyArrow Verified)
Aggregated via `src/benchmarks/analyze_showdown.py` across **42 cold-cache passes** (`showdown-vf2-blackdrive-3way` [24 passes] + `showdown-vf2-blackdrive-odirect` [18 passes], `seed = 20261219`, `work_mem = 64MB`, `io_workers = 3`, `gather_workers = 3`, `io_combine_limit = 256kB` on 3-way, `128kB` on `O_DIRECT`):

| Workload (`50M` Rows, Cold Cache, `N=3`) | `io_method` & Mode | EIC | P50 Exec (ms) | Stddev (ms) | NVMe Read (MiB/s) | Backend I/O Wait (ms) | HW IPC | Context Switches | Speedup vs. `sync (eic=0)` |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Bitmap Heap Scan (`991k` blks)** | `sync` (strict blocking) | `0` | `88,378.45` | `1,645.54` | `86.7` | `75,158.4` | `0.57` | `566,092` | `1.00×` |
| **Bitmap Heap Scan (`991k` blks)** | `worker` (`io_workers=3`, PLDA storm) | `16` | `318,139.43` | `52,385.48` | `24.3` | `302,254.8` | `0.58` | `803,353` | **`0.28×`** *(3.6× slower!)* |
| **Bitmap Heap Scan (`991k` blks)** | `sync` (`posix_fadvise`) | `16` | `47,746.24` | `419.23` | `158.8` | `22,342.3` | `0.55` | `22,541` | `1.85×` |
| **Bitmap Heap Scan (`991k` blks)** | **`io_uring` (buffered, prod default)** | **`16`** | **`46,919.02`** *(min `40.51 s`)* | `3,728.91` | **`161.3`** *(peak `186.2`)* | `24,528.7` | `0.46` | `997,050` | **`1.88×`** *(**`6.78×`** vs. `worker`)* |
| **Bitmap Heap Scan (`991k` blks)** | **`io_uring + O_DIRECT`** | **`16`** | **`36,444.80`** | **`356.82`** | **`206.7`** | **`13,201.2`** | **`0.57`** | **`21,524`** | **`2.42×`** *(**`-97.8%`** ctx-sw, **`8.73×`** vs. `worker`!)* |
| **Bitmap Heap Scan (`991k` blks)** | `io_uring + O_DIRECT` | `32` | `40,344.30` | `313.95` | `187.3` | `16,919.8` | `0.52` | `21,994` | `2.19×` *(HMB thrash begins)* |
| **Bitmap Heap Scan (`991k` blks)** | `io_uring + O_DIRECT` | `64` | `46,545.32` | `393.55` | `162.7` | `21,818.9` | `0.47` | `23,828` | `1.90×` *(HMB thrash worsens)* |
| **Parallel Seq Scan (`1.35M` blks)** | `sync` (kernel readahead) | `0` | `57,516.35` | `389.23` | `180.2` | `87,361.5` | `0.60` | `72,273` | `1.00×` |
| **Parallel Seq Scan (`1.35M` blks)** | `sync` (`posix_fadvise`) | `16` | `58,952.30` | `210.20` | `176.0` | `89,751.6` | `0.59` | `73,548` | `0.98×` |
| **Parallel Seq Scan (`1.35M` blks)** | `worker` (`io_workers=3`) | `16` | `52,328.91` | `878.07` | `198.0` | `769.9` | `0.57` | `104,414` | `1.10×` |
| **Parallel Seq Scan (`1.35M` blks)** | `io_uring` (buffered) | `16` | `56,718.40` | `279.76` | `182.8` | `41,616.9` | `0.53` | `139,295` | `1.01×` |
| **Parallel Seq Scan (`1.35M` blks)** | **`io_uring + O_DIRECT`** | **`16`** | **`47,241.15`** | **`245.37`** | **`218.9`** | **`36,860.8`** | **`0.57`** | **`23,226`** | **`1.22×`** *(**`-83.3%`** ctx-sw vs. buffered)* |

### 5.5 Root-Cause Postmortem #4 — Why `JH7110 + SN770` Inverts `BrakerBox-Titan:BiDrive`
1. **`io_method = io_uring` vs. `worker` Inversion:** On 8-hart OoO `UR-DP1000` (`BrakerBox-Titan:BiDrive`), `worker` edged out buffered `io_uring` (`7.36 s` vs. `9.14 s`). On `JH7110`, `worker` triggers PLDA's multi-queue MSI-X lost-edge storm across 3 separate processes (`318.1 s` even after `APST=0 + io_timeout=3s`), whereas `io_uring` beats both `sync` and `worker` cleanly (`46.92 s` buffered, `36.44 s` `O_DIRECT` with **0 lost MSIs across all 18 `O_DIRECT` passes**!).
2. **`effective_io_concurrency = 16` DRAM-Less HMB Law:** Every doubling of `eic` (`16 → 32 → 64`) on `WD_BLACK SN770` (`32 MiB` HMB, PCIe Gen2 ×1) monotonically degraded NVMe throughput (`206.7 → 187.3 → 162.7 MiB/s`) and `U74` IPC (`0.57 → 0.52 → 0.47`). **`effective_io_concurrency = 16`** is the exact HMB + Gen2 ×1 sweet spot.
3. **Why Buffered `io_uring` Remains the Safe Default:** `debug_io_direct` remains a PostgreSQL developer GUC and disables OS page-cache assistance for warm relations larger than `2 GB` `shared_buffers` (such as Scale 300 `4.5 GB` OLTP). Buffered `io_uring` (`eic=16, io_combine_limit=256kB`) is therefore the safe production default (`1.88×` Bitmap speedup), while `debug_io_direct = 'data'` is documented for cold-scan analytical runs (`2.42×`, `-97.8%` ctx-sw, `+24%` IPC).

### 5.6 Remote OLTP Concurrency Scaling (`pgbench -M prepared` over 1GbE LAN)

| Working Set & Clients | Stock RW TPS (Latency) | Tuned RW TPS (Latency) | RW Delta | Stock RO TPS (Latency) | Tuned RO TPS (Latency) | RO Delta |
| :--- | :--- | :--- | ---: | :--- | :--- | ---: |
| **Scale 100 (`~1.5 GB`) `c=1`** | `220.8 (4.53 ms)` | **`364.3 (2.745 ms)`** | **`+65.0%`** | `1,422.0 (0.703 ms)` | **`2,565.9 (0.390 ms)`** | **`+80.4%`** |
| **Scale 100 `c=4`** | `944.8 (4.23 ms)` | **`1,353.7 (2.955 ms)`** | **`+43.3%`** | `7,138.2 (0.560 ms)` | **`10,575.1 (0.378 ms)`** | **`+48.1%`** |
| **Scale 100 `c=8` (Peak!)** | `1,511.5 (5.29 ms)` | **`1,933.8 (4.137 ms)`** | **`+27.9%`** | `13,453.0 (0.595 ms)` | **`15,936.8 (0.502 ms)`** | **`+18.5%`** |
| **Scale 100 `c=16`** | `1,622.6 (9.86 ms)` | **`1,817.3 (8.804 ms)`** | **`+12.0%`** | `15,406.5 (1.038 ms)` | `15,445.3 (1.036 ms)` | `+0.3%` |
| **Scale 100 `c=32`** | `1,471.0 (21.75 ms)` | **`1,593.4 (20.083 ms)`** | **`+8.3%`** | `12,364.5 (2.588 ms)` | `12,342.6 (2.593 ms)` | `-0.2%` |
| **Scale 300 (`~4.5 GB`) `c=16` (Warm)** | `1,144.0 (13.99 ms)` | **`1,168.4 (13.69 ms)`** | **`+2.1%`** | `10,181.1 (1.57 ms)` | **`11,513.7 (1.390 ms)`** | **`+13.1%`** |

Peak TPC-B RW throughput climbed **`+19.2%`** (`1,622.6` @ `c=16` → **`1,933.8 TPS`** @ `c=8`, `2` clients per U74 hart) at **`-58.0%` lower latency** (`9.86 ms → 4.137 ms`), while single-client `SELECT` dropped to **`0.390 ms`** (only `188 µs` above the `0.202 ms` wire RTT!).

---

## 6. Phase 4 — NFS-Ganesha V15.13 Tuning & Cgroup v2 `MemoryHigh` Postmortem

### 6.1 Root-Cause Postmortem #5 — Ganesha V15.13 `Nb_Worker` Removal & The `MemoryHigh=1G` Trap
Inspecting `/var/log/ganesha/ganesha.log` on stock RVDK revealed Ganesha **Release V15.13** emitted two config errors: `Unknown parameter (Nb_Worker)` (removed completely in V15.x; the active thread knob is `RPC_Ioq_ThrdMax`) and a missing `Protocols = 4` inside `CLIENT`.

Iterating through V1 → V2 → V3 (`MuleBox` NFSv4.2 `nconnect=4, rsize/wsize=1 MiB` over `/mnt/nfs_vault` `4Kn Btrfs`) caught a severe cgroup v2 trap on 8 GB RAM:
* **V1 Regression (`MemoryHigh=1G`, `RPC_Ioq_ThrdMax=256`):** Linux cgroup v2 charges `/mnt/nfs_vault` file page cache (`~1.5 GiB`) to `nfs-ganesha.service`. Capping `MemoryHigh=1G` triggered **`7,844` synchronous kernel reclaim stalls (`memory.events high=7844`)**, collapsing `4K randread` **`-27%`** (`14,770 → 10,778 IOPS`, p99 `17.69 → 31.06 ms`) and dragging `1M seq write` down to `103.2 MiB/s`!
* **V3 Winner (`MemoryHigh=2560M`, `RPC_Ioq_ThrdMax=256`, `RPC_Max_Connections=256`, `MDCACHE { NParts=17; Entries_HWMark=65536; Chunks_HWMark=1024; Dir_Chunk=128; }`, `EXPORT { MaxRead/Write/PrefRead/Write=1048576; Attr_Expiration_Time=60; }`, `CLIENT { Protocols=4; }`, `Btrfs compress=zstd:1`):** Zero config warnings, **`memory.events high=0`**, and major tail-latency + metadata wins:

| NFSv4.2 Workload (`nconnect=4, 1 MiB`) | Stock V15.13 (`zstd:3`) | V1 (`MemHigh=1G`, Trap!) | V2 (`MemHigh=2560M, thr=64`) | **V3 Winner (`MemHigh=2560M, thr=256, zstd:1`)** | Verified Delta vs. Stock |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`1M` Seq Write** | `111.8 MiB/s` (`p99 455.1 ms`) | `103.2 MiB/s` *(stalled)* | `109.7 MiB/s` (`p99 375.4 ms`) | **`110.0 MiB/s` (`p99 333.5 ms`)** | **`-26.7%` p99 tail latency** at line rate |
| **`1M` Seq Read** | `112.2 MiB/s` (`p99 150.0 ms`) | — | — | **`112.2 MiB/s` (`p99 156.2 ms`)** | Sustained 1GbE wire rate (`99%`) |
| **`4K` RandRead** | `57.7 MiB/s` (`14,770 IOPS`, `p99 17.69 ms`) | `10,778 IOPS` (`p99 31.06 ms`, `-27%`) | `14,281 IOPS` (`p99 19.01 ms`) | `54.3 MiB/s` (`13,881 IOPS`, `p99 18.48 ms`) | Zero cgroup stalls (`high=0`) |
| **`4K` RandWrite (`FILE_SYNC4`)** | `5.2 MiB/s` (`1,313 IOPS`, `p99 177.2 ms`) | — | — | `5.1 MiB/s` (`1,286 IOPS`, **`p99 164.6 ms`**) | **`-7.1%` p99** (Btrfs CoW sync bound) |
| **Metadata (`create / stat / unlink /s`)** | `153.2 / 1,737.1 / 253.8` | — | `167.2 / 2,657.9 / 290.7` | **`168.0 / 2,924.1 / 277.7`** | **`+9.7%` create / `+68.3%` stat / `+9.4%` unlink!** |
| **`memory.events high` stalls** | `0` (unbounded) | **`7,844`** *(cgroup thrash!)* | **`0`** | **`0`** | OOM-bounded without reclaim stalls |

*(Note on `zstd:1` vs. `zstd:3`: Local 512 MiB 50%-compressible writes measured `138.8 MiB/s` [`zstd:1`] vs. `135.7 MiB/s` [`zstd:3`], while single-stream remote NFSv4.2 was wire-bound at `102.6–103.9 MiB/s` — `zstd:1` lowers Btrfs worker CPU during concurrent Triple-Play contention.)*

---

## 7. Phase 5 — `PigeonCoop` CTD Saturation & Bloat Daemon Stripping

### 7.1 Root-Cause Postmortem #6 — `pigeoneer.service` `rocm-smi` Leak & `isp-ctrl` Zombie Loop
1. **Default `pigeoneer.service` Burned 16% of a U74 Core Idle:** With `gpu = true` enabled by default, `pigeoneer` spawned `python3 /usr/bin/rocm-smi` every 5 seconds on a GPU-less RISC-V SBC, accumulating 22.5 CPU-minutes. Because `pigeoncoop` runs `self_observe = true` (`gpu = false`, `npu = false`) natively on a `BrakerBox`, `brakerbox-vf2-blackdrive.sh` disables redundant `pigeoneer.service` whenever `pigeoncoop.service` is active.
2. **StarFive `isp-ctrl.service` Zombie Loop:** Standard `systemctl disable --now` leaves StarFive's SysV while-loop shell alive; the edition script issues `systemctl kill --signal=SIGKILL isp-ctrl.service`, clears `/etc/rc*.d/S*isp-ctrl`, and masks `isp-ctrl`, `exim4`, `docker`, `docker.socket`, `containerd`, and `docker-registry`.

### 7.2 `PigeonCoop` (`1211dab`) Batcher Saturation Proof (`16` Remote MQTT Clients, `15 s` / Tier)
Cross-compiled static pure-Go `pigeoncoop` (`CGO_ENABLED=0 GOOS=linux GOARCH=riscv64 GORISCV64=rva20u64`, `12 MiB`) running as least-privilege `ctd_ingestor` against PostgreSQL 18.7 (`pigeons_ctd`):

| Profile | Target Rate | Published (15s) | Committed in PG 18.7 | Sustained Commit Rate | Delivery | RSS (Peak) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| Baseline (`batch=250, flush=100ms, q=16k, conns=16`) | `4,000 ev/s` | `60,016` | `60,016` | `4,001 rows/s` | `100.00%` | `23.0 MiB` |
| Baseline (Zero-Drop Ceiling) | `6,000 ev/s` | `90,016` | `90,016` | `6,001 rows/s` | `100.00%` | `23.0 MiB` |
| Baseline (Oversubscribed) | `8,000 ev/s` | `120,016` | `98,079` | `6,538.6 rows/s` | `81.72%` | `28.1 MiB` |
| **Tuned (`batch=2000, flush=50ms, q=65k, conns=24, GOMEMLIMIT=256MiB`)** | `6,000 ev/s` | `90,016` | `90,016` | `6,001 rows/s` | `100.00%` | `33.3 MiB` |
| **Tuned (Zero-Drop Ceiling: `+33.3%`!)** | **`8,000 ev/s`** | **`120,016`** | **`120,016`** | **`8,001.1 rows/s`** | **`100.00%`** | **`33.3 MiB`** |
| **Tuned (Oversubscribed `1.25×`)** | `10,000 ev/s` | `150,016` | `127,161` | `8,477.4 rows/s` | `84.76%` | `~55 MiB` |
| **Tuned (Peak Commit Rate: `+38.5%`!)** | **`12,000 ev/s`** | **`180,016`** | **`135,862`** | **`9,057.5 rows/s`** | `75.47%` | **`67.7 MiB`** |
| Tuned (Oversubscribed `1.75×`) | `14,000 ev/s` | `210,016` | `126,574` | `8,438.3 rows/s` | `60.27%` | `67.7 MiB` |

---

## 8. Phase 6 — Combined "Triple-Play" Contention & 1 Hz Hardware Telemetry

Simultaneously launched all three production workloads from the x86_64 `MuleBox`:
1. **VIP PostgreSQL 18.7 (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`):** `pgbench -M prepared` Scale 300 (`~4.5 GB`, `c=16`, TPC-B RW).
2. **Bulk NFS-Ganesha V15.13 (`CPUWeight=30`, `IOWeight=25`, `Nice=5`, `MemoryHigh=2560M`):** `fio` `1 MiB` `iodepth=8` (Duplex 50/50 RW for `45 s`, and Egress 100% Read for `30 s`).
3. **Balanced `PigeonCoop` (`CPUWeight=100`, `IOWeight=100`, `MemoryHigh=384M`, `GOMEMLIMIT=256MiB`):** `2,000 ev/s` (`16` remote MQTT clients).

| Contention Experiment | PG18 Scale 300 OLTP (`c=16`) | NFS-Ganesha `1M` Stream | `PigeonCoop` (`2k ev/s`) | Verified Hardware Telemetry (`1 Hz`) |
| :--- | :--- | :--- | :--- | :--- |
| **Untuned Duplex (`45 s`)** | `300.1 TPS (53.32 ms)` | `R=36.8 / W=38.1 MiB/s` (`p99 W 379.6 ms`) | `86,185/90,016` (`95.74%`, `1,915/s`) | `sfctemp 42.17 °C`, `load1m 19.27`, `gmac_ov +757`, **100% IRQs on CPU 0** (`eth0 197.7k`, `nvme 36.8k`, `sd 4.3k`) |
| **Tuned Duplex (`45 s`, clean)** | **`336.6 TPS (47.54 ms)` (`+12.2%`)** | **`R=38.6 / W=39.8 MiB/s` (`+4.7%`, `p99 W 367.0 ms`)** | **`90,016/90,016` (`100.00%`, `2,000.3/s`)** | **`0` `memory.events high`**; **0% CTD drops!** |
| **Tuned Duplex (`45 s`, w/ 1 Hz probe)** | `310.2 TPS (51.57 ms)` | `R=36.1 / W=37.4 MiB/s` (`p99 R 183.5 ms`) | **`90,016/90,016` (`100.00%`)** | `sfctemp 38.23→42.00 °C`, NVMe `28→29 °C`, `load1m 16.65`, **`eth0 [0,0,0,339874]`**, **`nvme [29932,0,0,0]`**, **`sd [0,0,12462,0]`** |
| **Untuned Egress (`30 s`, NFS Read)** | `254.9 TPS (62.78 ms)` | `R=109.0 MiB/s` (`p99 143.7 ms`) | `50,467/60,016` (**`84.09%`**, `1,682/s`) | `sfctemp 41.94 °C`, `load1m 16.86`, `gmac_ov +4`, **100% IRQs on CPU 0** |
| **Tuned Egress (`30 s`, clean)** | **`286.9 TPS (55.77 ms)` (`+12.6%`)** | **`R=109.1 MiB/s` (`97%` line rate)** | **`60,016/60,016` (`100.00%`, `2,000.5/s`)** | **`gmac_ov = 0`**, **`0` `memory.events high`**, **`eth0 [0,0,0,252095]`**, **`nvme [13663,0,0,0]`**, **`sd [0,0,4601,0]`** |

**Key Architectural Observation (Missing `tc` QoS on `6.12.5-starfive`):** Combining 3-way PLIC IRQ isolation, cgroup v2 weighting, `batch=2000`, and `rx-usecs=49/tx-usecs=250` eliminated **100% of `PigeonCoop` drops** (`84.1% → 100.0%` Egress, `95.7% → 100.0%` Duplex), cut `peak_load1m` (`19.27 → 16.65`), held NVMe at `28–29 °C` and JH7110 die `≤ 42.1 °C`, and boosted PG18 OLTP `+12.2%–12.6%` during full wire saturation. Unlike `BrakerBox-Titan:BiDrive` (`7.25×` Egress OLTP recovery via `tc htb + fq_codel + cls_flower`), `Linux 6.12.5-starfive` omits all `CONFIG_NET_SCH_*` / `CONFIG_NET_CLS_*` modules (`pfifo_fast` only), so unshaped 1 MiB NFSv4 egress bursts still share the single FIFO queue with `:5432` SQL packets. Should a future JH7110 kernel enable `sch_htb + sch_fq_codel + cls_flower`, Layer-4 egress QoS can be layered cleanly on top of `brakerbox-vf2-blackdrive-tune.sh`.

---

## 9. Phase 7 — Edition Compilation, Pass-2 Idempotency & Hardware Quirks

### 9.1 Root-Cause Postmortem #7 — Pass-2 RVDK/Edition Harmony & JH7110 Warm-Reboot Quirk
Validating `sudo brakerrak --role brakerbox --tune blackdrive` end-to-end surfaced three critical lifecycle invariants that we engineered out cleanly:
1. **Zero Pass-2 Oscillation with Upstream RVDK:** Upstream RVDK manages `/etc/ganesha/ganesha.conf`, `/etc/sysctl.d/90-rvdk-pg18-hugepages.conf`, and `/etc/fstab` (`compress=zstd:3`). If an edition script edits those three files directly, Pass 2 oscillates (`[OK]` → `[OK]`). Instead, [brakerbox-vf2-blackdrive.sh](../../../../../src/deeptune/brakerbox-vf2-blackdrive.sh):
   * Leaves `/etc/ganesha/ganesha.conf` untouched, dynamically parses its `EXPORT` blocks into `/etc/ganesha/ganesha-blackdrive.conf`, and overrides `ExecStart=` via `95-brakerbox-vf2-blackdrive.conf`;
   * Places `vm.nr_hugepages = 1155` in `/etc/sysctl.d/96-brakerbox-vf2-blackdrive.conf` (lexicographically after `90-rvdk-pg18-hugepages.conf`);
   * Leaves `/etc/fstab` untouched and remounts `/mnt/nfs_vault` with `compress=zstd:1` live and on every boot via `brakerbox-vf2-blackdrive-tune.service` (`After=local-fs.target`).
2. **Verified `63 [SKIP]` Pass-2 Convergence & `12/12 [PASS]` Day-1 ORT:** Running Pass 2 of `sudo brakerrak --role brakerbox --tune blackdrive --no-apt-update` produced **`63 [SKIP]`**, zero config rewrites, zero service restarts, persisted every `nvme0n1` (`ra=256`, `io_timeout=3000`, `rqa=1`, `APST=0`, `PS=0`) and `mmcblk1` (`ra=512`, `rqa=2`) sysfs parameter across `udevadm trigger --subsystem-match=block --action=change`, passed **`12/12 [PASS]`** on `sudo brakerrak ort --stage day1-post-forge`, and logged zero config warnings in `/var/log/ganesha/ganesha.log`.
3. **StarFive JH7110 Warm-Reboot PCIe Quirk:** As also documented in `BlaiseBox-VF2:Hailo8`, StarFive VisionFive 2 boards with an active M.2 PCIe payload can stall in OpenSBI/PCIe reset during software warm `systemctl reboot`. Persistence was therefore verified via live `udevadm trigger`, `systemctl restart brakerbox-vf2-blackdrive-tune.service`, `systemctl restart nfs-ganesha.service`, Pass-2 idempotency, and Day-1 ORT; perform a full power cycle when rebooting bare-metal nodes.

---

## 10. Diagnostic Quick-Reference & Transferable Study Principles

| Diagnostic Question | Authoritative Live Probe Command | What to Look For |
| :--- | :--- | :--- |
| Are PLDA PCIe1 NVMe MSIs timing out? | `sudo dmesg -T \| grep "completion polled"` | Any `timeout, completion polled` → verify `nvme get-feature -f 0x0c /dev/nvme0` (`APSTE: Disabled`), `PS: 0`, `io_timeout = 3000 ms`, and `io_method = io_uring` (never `worker` on JH7110) |
| Did Linux `6.12` clobber `read_ahead_kb`? | `cat /sys/block/{nvme0n1,mmcblk1}/queue/{add_random,read_ahead_kb}` | Must read `0` + `256` (`nvme0n1`) and `0` + `512` (`mmcblk1`) even after `udevadm trigger` |
| Are 3-way PLIC IRQs isolated off `CPU 0`? | `grep -E "eth0\|nvme\|dw-mci" /proc/interrupts` | `nvme0q*` on `CPU 0`, `dw-mci` on `CPU 2`, `eth0` on `CPU 3`; `RPS=0 / XPS=0` on 2 MiB shared L2 |
| Is NFS-Ganesha hitting cgroup reclaim stalls? | `cat /sys/fs/cgroup/system.slice/nfs-ganesha.service/memory.events` | `high` MUST remain `0` (`MemoryHigh=2560M` on 8 GB VF2; `1G` causes thousands of stalls) |
| Is Ganesha V15.13 running warning-free? | `grep -iE "Unknown\|Deprecated" /var/log/ganesha/ganesha.log` | Must return empty (`RPC_Ioq_ThrdMax=256`, `CLIENT { Protocols=4; }`, no `Nb_Worker`/`Chunks_LWMark`) |
| Are PostgreSQL `Sv39` HugePages locked? | `psql -c "SHOW huge_pages_status;" && grep Huge /proc/meminfo` | `huge_pages_status = on`, `HugePages_Total = 1155` (8 GB), `io_method = io_uring`, `eic = 16`, `io_combine_limit = 256kB` |
| Is `pigeoneer` burning idle CPU via `rocm-smi`? | `systemctl is-active pigeoncoop pigeoneer` | On `BrakerBox`, `pigeoncoop` (`self_observe=true`) should be `active` and redundant `pigeoneer` `inactive/disabled` |

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
