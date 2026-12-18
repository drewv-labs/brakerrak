<div align="center">

# BrakerBox-Titan:BlackDrive — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Systems Methodology, Ablation Proofs & Root-Cause Postmortems on Milk-V Titan (UltraRISC UR-DP1000)*

> The initial BrakerBox-Titan:BlackDrive build was tuned & tested by Google Gemini 4 Neon ExtraHigh agent via Zed + AGY ACP. Agent had full access to the Titan test node & x86 MuleBox to create synthetic loads.

</div>

---

## 1. Document Purpose & Experimental Method

This engineering log accompanies [build.md](./build.md) as a complete, reproducible record of **how** and **why** `BrakerBox-Titan:BlackDrive` was built, profiled, broken, diagnosed, tuned, and validated on bare-metal `riscv64` silicon (`Milk-V Titan V1.2`, `UltraRISC UR-DP1000`, `Linux 6.6.137`, `32GB` DDR4, dual `1TB WD_BLACK SN850X` NVMe SSDs).

Every optimization kept in the final build followed a strict **Bare-Metal SRE Tuning Loop**:

```mermaid
flowchart LR
    A["1. Quiescent Baseline & Hardware Discovery"] --> B["2. Isolate Single Subsystem"]
    B --> C["3. Hypothesize Bottleneck from Counters"]
    C --> D["4. Apply Targeted Tuning & Persist"]
    D --> E["5. Re-Measure Under Identical Protocol"]
    E -->|Improved| F["6. Lock Config & Cold-Reboot Verify"]
    E -->|Regressed / Neutral| G["Revert & Re-Diagnose Root Cause"]
    G --> C
```

### Core Experimental Invariants
1. **Before/After Parity:** Every major subsystem (raw NVMe `512e` vs. `4Kn` vs. `XFS`, NIC `eth0` rings/IRQ/coalescing/QoS, PostgreSQL `io_combine_limit` and `io_method`, NFS-Ganesha 4.3 + Btrfs `zstd`, `PigeonCoop` batching) was benchmarked before and after tuning under matching parameters.
2. **Cold-Cache Determinism:** Every PostgreSQL 18.7 `io_method` pass executed a full `systemctl stop postgresql` → `sync && echo 3 > /proc/sys/vm/drop_caches` → `systemctl start postgresql` → `pg_stat_reset()` + `pg_stat_reset_shared('io')` isolation barrier across `N = 3` randomized iterations (`seed = 20261217`), aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`).
3. **External Load Generation:** All network, OLTP (`pgbench`), NFSv4.2 (`fio` + metadata), `PigeonCoop` MQTT firehose, and simultaneous Triple-Play contention tests were driven from a physically separate x86_64 `MuleBox` load generator (`Intel Core i9-9900K`, 8C/16T, `32GB` DDR4, `2.5GbE` NIC) over a switched LAN so client load generation never stole cycles or cache from the Titan.
4. **Cold-Reboot Proof:** No tuning was declared production-ready until it survived a full host reboot (`UEFI` → `Linux` → `systemd`) with out-of-band BMC verification and `12/12` Day-1 ORT assertions passing.

---

## 2. Phase 0 — Silicon Reconnaissance & Hardware Provenance

Before changing a single setting, we inspected the live device tree, DMI/SMBIOS tables, sysfs cache hierarchy, PCIe link negotiation, interrupt routing, kernel config, and out-of-band BMC to eliminate assumptions.

### 2.1 Microarchitecture & Cache Topology (`UR-DP1000`)
Inspecting `/proc/cpuinfo` and `/sys/devices/system/cpu/cpu{0,4}/cache/index*` revealed a **dual-cluster 8-hart** design—crucial for understanding worker sizing, cache locality (`rq_affinity`), and interrupt isolation:

| Topology Attribute | Verified Hardware Value | Systems Tuning Implication |
| :--- | :--- | :--- |
| CPU Harts & Clusters | 8 harts: Cluster 0 = harts 0–3 (Linux cpu0–3), Cluster 1 = harts 16–19 (Linux cpu4–7) | Pin gather workers (4) to fit within a single 4-hart L3 cluster; isolate NIC IRQs to Cluster 1 (cpu7) away from Cluster 0 NVMe MSI (cpu0) |
| Clock & Governor | Fixed 2000 MHz (no cpufreq sysfs) | Zero DVFS frequency-ramp jitter during benchmarks; benchmark harnesses require no governor override |
| L1I / L1D Cache (per hart) | 64 KB L1I (4-way) + 64 KB L1D (4-way), 64B line | Double the L1 size of SiFive P550 (32K/32K), reducing instruction/tuple-fetch pressure |
| L2 Cache (per hart) | 512 KB Unified (8-way), 4 MB aggregate | Keeps hot PostgreSQL executor state and Go runtime metadata core-local |
| L3 Cache (per 4-hart cluster) | 4 MB Unified (16-way) × 2 clusters = 8 MB | Cross-cluster bounce traffic pays L3→L4 coherency latency; rq_affinity=2 keeps NVMe completions local |
| L4 System-Level Cache (SLC) | 16 MB Unified (16-way), shared across cpu0–7 | 28 MB total L2+L3+L4 cache absorbs index upper levels and network sk_buff rings |
| MMU & ISA | Sv48; rv64imafdch + Zba/Zbb/Zbc/Zbs + Zicbom/Zicboz + Zkt | Sv48 supports 2MB HugePages natively; bitmanip extensions accelerate PG 18.7 (-march=rv64gc_zba_zbb_zbs) |
| Thermal & Voltage Telemetry | corepvt_ultrarisc (hwmon2): 11 core die temps (temp1–11) + Cluster0/Cluster1 mV; nvme (hwmon0/1) | No /sys/class/thermal/thermal_zone* entries; observability daemons (PigeonCoop, ORT) read hwmon directly |
| Out-of-Band BMC | ArtInChip mv110 (Linux 5.10.44 riscv64, 128 MB RAM), Web UI :8000, dual UART (/dev/ttyS0 debug, /dev/ttyS2 power_cli.py) | Independent SSH/UART power control and recovery across host kernel/boot changes (33.8–35.0 °C idle) |

### 2.2 PCIe Bus Mapping & NVMe Hardware Capabilities
Using `lspci -nnvv`, `readlink -f /sys/block/nvme*/device`, and `nvme id-ctrl / id-ns`:
* **`0001:01:00.0` (`23000000.pcie`, `LnkCap 16GT/s ×4` → `LnkSta 16GT/s ×4`):** Onboard M.2 M-Key slot holding **`nvme1n1`** (`WD_BLACK SN850X 1000GB`, firmware `620361WD`, `512e` LBA) — OS boot (`/boot/efi` + `/` ext4). Left strictly in `512e` mode because EDK2 UEFI boot relies on 512B GPT boot partitions.
* **`0000:01:00.0` (`21000000.pcie`, `LnkCap 16GT/s ×16` → `LnkSta 16GT/s ×4`):** PCIe Gen4 ×16 slot holding the PCIe-adapted **`nvme0n1`** (`WD_BLACK SN850X 1000GB`, firmware `620361WD`, brand-new `power_on_hours: 0`).
* **Controller Parameters:** `MDTS = 7` → maximum single NVMe data transfer size is $2^7 \times 4\text{ KiB} = 512\text{ KiB}$ (which later anchors PostgreSQL's `io_max_combine_limit = 512kB`). Both PCIe root ports negotiate `MaxPayload 128B` / `MaxReadReq 512B` (Synopsys DWC hardware constraint).
* **Namespace LBA Formats (`nvme id-ns /dev/nvme0n1`):**
  * `lbaf 0`: `ms:0  lbads:9  rp:0x2` (`512B` emulated, *Good*) — factory default
  * `lbaf 1`: `ms:0  lbads:12 rp:0x1` (**`4096B` native `4Kn`**, *Better*) — target for data payload

### 2.3 Enabling Hardware PMU (`perf`) on Kernel `6.6.137`
The vendor kernel `6.6.137` did not ship a matching `linux-tools-6.6.137` package, so `perf` was absent initially. Installing Ubuntu Noble's `linux-riscv-tools-6.8.0-31` and symlinking `/usr/lib/linux-riscv-tools-6.8.0-31/perf` → `/usr/local/bin/perf` works cleanly because Linux's `perf_event_open(2)` syscall ABI is strictly backward-compatible.
* **Verified Working Hardware/Software Counters:** `cycles`, `instructions` (giving real hardware **IPC**, e.g. `1.75–1.86` on sequential memory/scan workloads), `context-switches`, and `cpu-migrations`.
* **SBI PMU Limitation Documented:** Cache-miss symbolic events (`L1-dcache-load-misses`, `LLC-load-misses`, `dTLB-load-misses`) return `<not counted>` (`0.0%` running) on the `6.6.137` SBI PMU driver. Recognizing this early prevented misinterpreting null cache-miss columns as zero misses.

---

## 3. Phase 1 — Storage Layer: `512e` vs. `4Kn`, Dual-LVM & The XFS Unwritten-Extent Trap

### 3.1 Raw `512e` vs. Raw `4Kn` (`fio`, `O_DIRECT`)
Before partitioning `/dev/nvme0n1`, we ran an identical 8-workload `fio` suite (`size=32G`, `direct=1`, `numjobs=4`, `15s` runtime + `3s` ramp) on raw `/dev/nvme0n1` in factory `512e` mode, executed `nvme format /dev/nvme0n1 --lbaf=1 --force`, and immediately re-ran the identical suite in native `4Kn` mode:

| Workload (bs, engine, QD×jobs) | Raw 512e Throughput / IOPS (p99) | Raw 4Kn Throughput / IOPS (p99) | Mounted 4Kn XFS Throughput / IOPS (p99) | Key Takeaway |
| :--- | :--- | :--- | :--- | :--- |
| 4K Rand Read (io_uring, 64×4) | 1,777 MB/s / 454,897 IOPS (758 µs) | 1,802 MB/s / 461,376 IOPS (750 µs) | — | +1.4% IOPS, -8 µs p99; 3.61× faster than psync |
| 4K Rand Read (psync, 1×4) | 535 MB/s / 136,962 IOPS (185 µs) | 499 MB/s / 127,641 IOPS (276 µs) | — | Sync syscall ceiling per thread |
| 4K Rand Write (io_uring, 64×4) | 2,311 MB/s / 591,532 IOPS (1,565 µs) | 2,309 MB/s / 591,074 IOPS (1,565 µs) | — | Controller SLC cache saturates Gen4 ×4 |
| 8K Rand Read (io_uring, 64×4) | 2,621 MB/s / 335,474 IOPS (1,057 µs) | 2,617 MB/s / 334,931 IOPS (1,044 µs) | 2,807 MB/s / 359,315 IOPS (815 µs) | +7.3% IOPS & -22% p99 on XFS after rq_affinity=2 |
| 8K Rand Write (io_uring, 64×4) | 2,801 MB/s / 358,486 IOPS (3,129 µs) | 2,799 MB/s / 358,258 IOPS (3,129 µs) | 2,558 MB/s / 327,465 IOPS (1,958 µs) | Pre-written 4-file extents (91% of raw NVMe!) |
| 8K 70/30 RandRW (io_uring, 64×4) | 2,092/896 MB/s (382,419 IOPS) | 2,071/888 MB/s (378,713 IOPS) | 1,810/776 MB/s (331,077 IOPS, 1.19/1.58 ms) | High mixed OLTP headroom on 4Kn XFS |
| 128K Seq Read (io_uring, 32×4) | 3,762 MB/s / 30,091 IOPS (4,620 µs) | 3,776 MB/s / 30,202 IOPS (4,555 µs) | 6,009 MB/s / 48,065 IOPS (3,719 µs) | Full Gen4 ×4 ceiling on written XFS extents |
| 128K Seq Write (io_uring, 32×4) | 5,768 MB/s / 46,134 IOPS (3,883 µs) | 5,774 MB/s / 46,182 IOPS (3,817 µs) | 5,769 MB/s / 46,142 IOPS (3,850 µs) | Zero LVM2/XFS sequential write tax |

> [!TIP]
> **Why `4Kn` Matters Beyond Raw Microbenchmarks:** On raw sequential/aligned `fio`, modern SN850X controllers mask `512e` translation penalties in SRAM cache. Under real filesystems and PostgreSQL 8KB page flushes, native `4Kn` (`4096B` atomic sector + `mkfs.xfs -s size=4096 -b size=4096` + `pvcreate --dataalignment 4m`) guarantees 1:2 integer alignment between SSD NAND LBA blocks and PostgreSQL 8KB pages, eliminating Read-Modify-Write (RMW) amplification and half-sector torn-write risk.

### 3.2 Root-Cause Postmortem #1 — The XFS Unwritten-Extent Trap (`14k` vs. `327k` IOPS)
During our initial mounted XFS verification on `/mnt/nvme_pgdata`, a striking anomaly appeared:
* Raw `4Kn` NVMe `8K randwrite` hit **`358,258 IOPS` (`2,799 MB/s`)**.
* Yet `fio` `8K randwrite` on mounted XFS dropped **`96%`** to **`11,521 IOPS` (`90 MB/s`, `p99 = 55.3 ms`)** on a shared file, and still only **`14,183 IOPS` (`111 MB/s`, `p99 = 42.7 ms`)** across 4 separate files created with `--fallocate=posix`!

**Diagnosis:**
1. First hypothesis (shared-inode `i_rwsem` / `XFS_IOLOCK_EXCL` contention across 4 threads writing one file) was only a small factor — splitting into 4 independent files only raised throughput from `90` to `111 MB/s`.
2. **True Root Cause:** `fallocate(2)` on XFS marks space as **unwritten extents (`XFS_EXT_UNWRITTEN`)** without zeroing NAND blocks. When `fio` issues random 8KB `O_DIRECT` writes into an unwritten 1 GiB extent, **every single 8KB write triggers `xfs_iomap_write_unwritten()`**: XFS must split the extent in the inode B-tree (turning 1 extent into up to 131,072 fragmented extents), acquire exclusive metadata locks, and commit a synchronous journal log transaction on completion.
3. **Verification Experiment:** Pre-writing the `4 × 1 GiB` test files sequentially (`bs=1m`) to convert all extents to written state—which mirrors how PostgreSQL actually extends `1 GiB` heap segments and pre-allocates/recycles `16 MiB` WAL files—immediately catapulted XFS `8K randwrite` from **`14,183 IOPS` → `327,465 IOPS` (`2,558 MB/s`, `p99 = 1.96 ms`) — a `23.1×` recovery!**

**Study Takeaway:** Whenever benchmarking XFS (or ext4) with `fio` to model database random writes, always pre-populate test files with actual written blocks rather than `fallocate`, or you will benchmark filesystem B-tree extent-splitting instead of storage I/O.

### 3.3 Dual-LVM Provisioning & `brakerrak verify` Convergence
Running `sudo brakerrak verify --role brakerbox --hostname devbox-titan --nvme-dev /dev/nvme0n1 --subnet <LAN_SUBNET> --no-mqtt --nfs-ganesha`:
* Caught and fixed a pre-existing `/etc/brakerrak/node.env` subnet mismatch (`10.0.0.0/24` vs. actual LAN CIDR) so `pg_hba.conf` and `ganesha.conf` authorized remote load testing cleanly.
* Disabled external Mosquitto (`--no-mqtt`) so `PigeonCoop`'s embedded pure-Go `mochi-mqtt` owns `:1883` directly with zero extra IPC hop.
* Validated Pass-2 idempotency with **`50 [SKIP]` markers**, unchanged XFS UUID, unchanged PostgreSQL `system_identifier`, and `12/12` Day-1 ORT assertions passing in 60 seconds.

---

## 4. Phase 2 — Network, Interrupt Topology & Kernel VM Tuning

### 4.1 Baseline Anomaly: 118,994 Retransmits & CPU 0 Interrupt Collision
Running pre-tuning `iperf3` from the `2.5GbE` x86_64 load generator into Titan's `1GbE` `st_gmac` (`eth0`) immediately exposed two hidden bottlenecks:
1. **`/proc/interrupts` Collision:** Linux's `nvme` driver set `smp_affinity_list` to `0..7` across `nvme0q1..q8` and `nvme1q1..q8`, yet `effective_affinity_list` was empty and **100% of NVMe PCI-MSI completions fired on `CPU 0`** (Synopsys DWC MSI parent-IRQ funnel). Simultaneously, `eth0` (`SiFive PLIC IRQ 53`, `smp_affinity_list=0-7`) defaulted to `effective_affinity_list=0` (`CPU 0`), stacking network and dual-NVMe hardirqs on a single hart while `CPU 1–7` saw zero interrupts.
2. **4-Stream Bidirectional Retransmits (`118,994` in 10s):** Inbound 4-stream `iperf3` (`2.5GbE` client → unmanaged `2.5GbE` switch → `1GbE` Titan) registered `118,994` TCP retransmits while maintaining `939 Mbps`.
3. **High Base RTT (`0.306–0.333 ms`):** Inspecting `ethtool -c eth0` revealed conservative `st_gmac` defaults: `rx-usecs = 163 µs` and `tx-usecs = 1000 µs` (`tx-frames = 25`), adding `~150–200 µs` of coalescing wait to every small SQL or NFS RPC packet!

### 4.2 Root-Cause Diagnosis & Layer-by-Layer Tuning
1. **Separating NIC Drops from Switch Egress Tail-Drop:** Checking `ip -s link show eth0` and `ethtool -S eth0` on Titan after the 118k-retransmit burst showed:
   * `RX errors: 0`, `dropped: 0`, `missed: 0`, `mmc_rx_fifo_overflow: 0`, `overflow_error: 0` across **3,405,143 packets**.
   * **Proof:** Titan's `st_gmac` dropped zero packets; the retransmits occurred inside the unmanaged switch's shallow egress buffer during the `2.5GbE → 1GbE` line-rate step-down under 4 concurrent CUBIC senders.
2. **PLIC IRQ Steering + RPS/RFS (`brakerbox-titan-net-tune.service`):**
   * Writing `7` to `/proc/irq/53/smp_affinity_list` immediately moved `eth0` `effective_affinity_list` to **`CPU 7` (Cluster 1)** — confirmed during the 60s Triple-Play soak where **`1,680,760` network IRQs landed on `CPU 7` and `0` on `CPU 0`**.
   * Set `rps_cpus = fe` (`CPUs 1–7`, strictly excluding `CPU 0`) and `rps_flow_cnt = 32768` (`net.core.rps_sock_flow_entries = 32768`) to distribute TCP/NFS/PostgreSQL receive softirqs across 7 harts.
3. **Ring Expansion + Coalescing Reduction + BBR:**
   * Expanded `st_gmac` rings to hardware max (`ethtool -G eth0 rx 1024 tx 1024`).
   * Reduced interrupt coalescing via `ethtool -C eth0 rx-usecs 32 tx-usecs 128` (hardware snapped RX to `31 µs`).
   * Enabled `tcp_bbr` + `fq`, `16 MB` socket buffers (`rmem_max`/`wmem_max`), `tcp_slow_start_after_idle = 0`, and `netdev_max_backlog = 16384`.
4. **Bounded VM Dirty Writeback (`96-brakerbox-titan-blackdrive.conf`):**
   * Replaced percentage ratios (`20%` = `6.4 GB`, `10%` = `3.2 GB`) with deterministic byte bounds (`vm.dirty_background_bytes = 67108864` [64 MB], `vm.dirty_bytes = 268435456` [256 MB], `vm.dirty_writeback_centisecs = 100`, `vm.dirty_expire_centisecs = 500`, `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 131072`).

### 4.3 Measured Network Tuning Delta

| Metric | Stock Defaults | Tuned (Rings 1024, IRQ 7, RPS fe, BBR, rx-usecs=31) | Verified Impact |
| :--- | :--- | :--- | :--- |
| 1-Stream TCP TX / RX (iperf3) | 941 Mbps / 941 Mbps | 941 Mbps / 941 Mbps (TCP RTT 1.95 ms) | Sustained 1GbE wire rate |
| 4-Stream Bidir Outbound (Titan→Client) | 926 Mbps (1 retrans) | 928 Mbps (0 retrans) | Zero outbound packet loss under full duplex |
| LAN ICMP Ping RTT (25 pkts) | 0.233 / 0.306 / 0.364 ms (0.333 ms post-RPS) | 0.116 / 0.172 / 0.239 ms (mdev 0.027 ms) | -48% mean RTT (halved wire-to-kernel latency!) |
| eth0 IRQ Distribution (60s Load) | 100% on CPU 0 (collides with NVMe MSI) | 1,680,760 on CPU 7 / 0 on CPU 0 | Complete hardirq isolation across dual clusters |

---

## 5. Phase 3 — PostgreSQL 18.7 `io_uring` Deep Tuning & Microarchitectural Ablation

### 5.1 Identifying Gaps in Stock RVDK Defaults
Auditing `pg_settings` after initial `rvdk postgresql` provisioning revealed five concrete tuning opportunities specific to an 8-hart `UR-DP1000` + PCIe Gen4 ×4 `SN850X`:
1. **`max_worker_processes = 8` vs. `max_parallel_workers = 8`:** Background workers (`autovacuum` default `3`, logical replication, `io_workers` in worker mode) consume `max_worker_processes` slots, starving parallel queries whenever autovacuum runs. **Fix:** Raise `max_worker_processes = 16`, keep `max_parallel_workers = 8`, `max_parallel_workers_per_gather = 4` (1 full L3 cluster), and double `max_parallel_maintenance_workers` (`2 → 4`).
2. **`max_connections = 100`:** Tight once `PigeonCoop` (`32` pool connections) + concurrent OLTP clients (`64–128`) connect. **Fix:** Raise to `250`.
3. **PG 18 Async Read-Combining (`io_combine_limit = 128kB` default) & Queue Depth (`io_max_concurrency = 64`):** The SN850X natively transfers `512 KiB` per NVMe command (`MDTS=7`). **Fix:** Raise `io_max_concurrency = 128`, `io_max_combine_limit = 512kB`, `maintenance_io_concurrency = 64` (4× default `16`), and ablate `io_combine_limit` across `128kB / 256kB / 512kB`.
4. **Strict `Sv48` 2MB HugePages (`huge_pages = on`):** Raising `max_connections` and `io_max_concurrency` grew PostgreSQL's shared-memory footprint to **`4,283` × 2MB pages** (queried cleanly with PG stopped via `postgres -C shared_memory_size_in_huge_pages` so `postmaster.pid` lock contention cannot fail). Updating `vm.nr_hugepages = 4428` (`+3%` + 16-page buffer = `8.65 GiB`) allowed setting `huge_pages = on` with `huge_pages_status = on`.
5. **Background Writer & Observability:** Enabled `track_io_timing = on` (RISC-V `rdtime` CSR reads cost nanoseconds), smoothed write bursts with `bgwriter_delay = 50ms`, `bgwriter_lru_maxpages = 400`, `bgwriter_lru_multiplier = 4.0`, `wal_writer_delay = 20ms`, `wal_writer_flush_after = 1MB`, `min_wal_size = 4GB`, `checkpoint_timeout = 15min`.

### 5.2 Empirical Proof 1 — `io_combine_limit` Ablation (`50M` Rows, Cold Cache, `io_uring`, `eic=64`)

| io_combine_limit | Parallel Seq Scan (50M rows) | Scattered Bitmap Heap Scan | Delta vs. PG 18 Default (128kB) |
| :--- | ---: | ---: | :--- |
| 128kB (PG 18 default) | 5,254.3 ms | 15,636.1 ms | Baseline |
| 256kB (Selected BlackDrive Default) | 5,007.4 ms | 15,033.2 ms | -4.7% Seq Scan / -3.9% Bitmap Scan |
| 512kB (SN850X MDTS=7 ceiling) | 5,108.7 ms | 14,844.0 ms | -2.8% Seq Scan / -5.1% Bitmap Scan |

`256kB` delivered the lowest sequential scan wall time while capturing most of the bitmap scan reduction without over-fetching on narrower random ranges, while `io_max_combine_limit = 512kB` allows analytical sessions to opt into `512kB` dynamically.

### 5.3 Empirical Proof 2 — Canonical 3-Way `io_method` + `O_DIRECT` Showdown (`N = 3` Cold Passes)
After seeding the canonical `50,000,000`-row (`11 GB`, `1,351,355` heap pages) `brakerrak_io_torture` table in `3m 6s` (`104s` 8-worker insert = `480.8k rows/s`, `51s` B-Tree build = `980.4k keys/s`, `26s` `VACUUM FREEZE + CHECKPOINT`), we paused `pigeoncoop` for strict zero-jitter isolation and executed:
* **Run 1 (60 cold passes):** `sync (eic=0,16,32,64)` vs. `worker (io_workers=6, eic=16,32,64)` vs. `io_uring (eic=16,32,64)` × 3 randomized iterations (`seed=20261217`).
* **Run 2 (12 cold passes):** `io_uring + debug_io_direct = 'data'` (`eic=32,64`) × 3 iterations.

| Workload | io_method & Mode | EIC | P50 Exec (ms) | Stddev (ms) | NVMe Read (MiB/s) | Backend I/O Wait (ms) | Hardware IPC | Context Switches | Speedup vs. sync (eic=0) |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Bitmap Heap Scan (991k blks) | sync (strict blocking) | 0 | 25,776.54 | 134.34 | 308.1 | 21,919.1 | 0.98 | 496,319 | 1.00× |
| Bitmap Heap Scan (991k blks) | sync (posix_fadvise) | 16 | 16,307.84 | 82.43 | 471.3 | 6,186.5 | 1.07 | 7,077 | 1.58× |
| Bitmap Heap Scan (991k blks) | sync (posix_fadvise) | 64 | 16,722.28 | 125.91 | 459.6 | 6,268.4 | 1.04 | 7,610 | 1.54× |
| Bitmap Heap Scan (991k blks) | worker (io_workers=6) | 32 | 7,358.94 | 202.55 | 1,034.1 | 2,745.1 | 0.79 | 602,479 | 3.50× |
| Bitmap Heap Scan (991k blks) | worker (io_workers=6) | 64 | 7,656.59 | 165.11 | 995.1 | 785.6 | 0.78 | 599,423 | 3.37× |
| Bitmap Heap Scan (991k blks) | io_uring (buffered) | 32 | 9,148.25 | 56.77 | 835.4 | 3,185.6 | 0.77 | 826,068 | 2.82× |
| Bitmap Heap Scan (991k blks) | io_uring (buffered) | 64 | 9,141.46 | 39.74 | 836.0 | 3,010.1 | 0.75 | 783,543 | 2.82× |
| Bitmap Heap Scan (991k blks) | io_uring + O_DIRECT | 64 | 10,842.17 | 147.75 | 706.0 | 2,890.3 | 1.16 | 7,855 | 2.38× |
| Parallel Seq Scan (1.35M blks) | sync (kernel readahead) | 0 | 4,483.13 | 17.28 | 2,291.9 | 9,606.4 | 1.86 | 9,188 | 1.00× |
| Parallel Seq Scan (1.35M blks) | sync (posix_fadvise) | 64 | 5,831.98 | 106.59 | 1,773.0 | 16,282.6 | 1.42 | 10,339 | 0.77× |
| Parallel Seq Scan (1.35M blks) | worker (io_workers=6) | 64 | 6,098.19 | 78.66 | 1,697.2 | 260.5 | 1.44 | 77,090 | 0.74× |
| Parallel Seq Scan (1.35M blks) | io_uring (buffered) | 64 | 6,028.92 | 13.45 | 1,715.0 | 5,548.9 | 1.40 | 79,008 | 0.74× |
| Parallel Seq Scan (1.35M blks) | io_uring + O_DIRECT | 32 | 4,493.04 | 16.10 | 2,287.7 | 4,539.1 | 1.78 | 3,495 | 1.00× |
| Parallel Seq Scan (1.35M blks) | io_uring + O_DIRECT | 64 | 4,505.65 | 28.81 | 2,282.9 | 4,524.3 | 1.79 | 3,287 | 1.00× |

### 5.4 Deep-Dive Study Lesson — Decoding the `io_method` Physics on Linux `6.6`
Why do these four modes behave so differently on the exact same `4Kn` NVMe?
1. **Buffered `io_uring` vs. `worker` on Scattered Cold Reads:** In Linux `6.6`, buffered page-cache misses submitted via `io_uring` cannot complete asynchronously in the submission context because the kernel must allocate page-cache folios, insert them into the XArray, and wait on block reads — so the kernel hands them off to **`io-wq` kernel worker threads** (`~783k–860k` context switches, IPC `0.75`). In `worker` mode, PostgreSQL's `6` persistent `io worker` processes perform `pread()` directly across the 8 OoO harts with slightly lower kernel queue overhead (`~600k` context switches, `7.36 s` vs. `9.14 s`), though with `5×` higher run-to-run jitter (`σ = 202.6 ms` vs. `39.7 ms`).
2. **Why `io_uring + O_DIRECT` (`debug_io_direct = 'data'`) Transforms CPU Efficiency:** Bypassing the OS page cache eliminates both the `io-wq` thread fallback and the kernel-to-user `memcpy` double-buffering path. Look at the hardware PMU proof:
   * **Bitmap Scan:** Context switches plunge **`-99.0%` (`783,543 → 7,855`)** and `UR-CP100` IPC jumps **`+53%` (`0.75 → 1.16`)**!
   * **Parallel Seq Scan:** Wall time drops **`-25.3%` (`6,029 ms → 4,506 ms`, `2,301 MiB/s` peak)**, IPC surges **`1.40 → 1.79–1.80`**, and context switches drop **`-95.8%` (`79,008 → 3,287`)**!
3. **Why Buffered `io_uring` Remains the Production Default:** PostgreSQL still classifies `debug_io_direct` as a developer/experimental GUC (notably, `O_DIRECT` removes OS page-cache assistance for relations larger than `shared_buffers` when working sets are warm in the remaining 22 GiB of RAM). Keeping buffered `io_uring` as the safe production default gives **`2.82×`** bitmap speedup with `39.7 ms` repeatability, while `O_DIRECT` is documented for dedicated memory-sized analytical profiles.

### 5.5 Remote OLTP Concurrency Scaling (`pgbench -M prepared` over 1GbE LAN)
* **Scale 100 (`~1.5 GB`, fits inside `8GB` `shared_buffers`):** Scales smoothly from `601.6 TPS` (`c=1`) to peak **`7,870.1 TPS` TPC-B RW (`4.07 ms`)** and **`57,997.8 TPS` Select-Only (`0.55 ms`)** at **`c=32`** (`4` clients per hart — ideal sweet spot before lock/scheduler contention gradually rolls over at `c=64` and `c=128`). Notably, single-client `SELECT` latency is **`0.206 ms`**—only `34 µs` above our tuned `0.172 ms` wire RTT!
* **Scale 1000 (`~15 GB` / `100M` rows, ~2× `shared_buffers`, NVMe `io_uring`-bound):** Retains **`91.4%`** of in-memory write peak (**`7,190.8 TPS` RW at `4.45 ms`** at `c=32`) and hits **`46,298.5 TPS` Select-Only (`1.38 ms`)** at `c=64`, proving that `4Kn` XFS + `io_uring` + `bgwriter_lru_maxpages=400` keeps disk eviction nearly invisible under OLTP concurrency.

---

## 6. Phase 4 — NFS-Ganesha 4.3 Tuning & Log-Driven Iteration

### 6.1 Root-Cause Postmortem #2 — Silent Ganesha 4.3 Config Deprecations & Worker Throttling
Inspecting `/var/log/ganesha/ganesha.log` immediately after provisioning RVDK's default Ganesha config caught three real Ganesha `4.3` warnings that would otherwise go unnoticed:
1. `Deprecated parameter (Nb_Worker) - This parameter has been replaced with _9P { Nb_Worker}` — Ganesha 4.3 ignores `NFS_CORE_PARAM { Nb_Worker }` for NFSv4 RPC dispatching; the real knob is **`RPC_Ioq_ThrdMax`**.
2. `Unknown parameter (Chunks_LWMark)` — removed in Ganesha 4.3 `MDCACHE`.
3. `A protocol is specified for a CLIENT block that is not enabled in NFS_CORE_PARAM, fixing up` — fixed by declaring `Protocols = 4;` explicitly inside `CLIENT`.

**Iterative Ablation (V1 vs. V2) — Why You Always Measure Every Change:**
* **Attempt V1 (`RPC_Ioq_ThrdMax = 64` + `MaxRead/MaxWrite` mistakenly placed inside `EXPORT_DEFAULTS`):** Ganesha logged `Unknown parameter (MaxRead/MaxWrite/Attr_Expiration_Time)` in `EXPORT_DEFAULTS`, and capping `RPC_Ioq_ThrdMax = 64` (below Ganesha 4.3's 256 default) caused mixed `randrw70_8k` throughput to **regress** from `111 MB/s` (`78R / 33W`) down to `56 MB/s` (`39R / 17W`)!
* **Fix V2 (`RPC_Ioq_ThrdMax = 256`, moving `MaxRead`/`MaxWrite`/`PrefRead`/`PrefWrite = 1048576` & `Attr_Expiration_Time = 60` inside `EXPORT`, `MDCACHE { NParts = 17; Entries_HWMark = 100000; Chunks_HWMark = 1024; Dir_Chunk = 128; }`, plus `Btrfs compress=zstd:1`):**
  * **Zero config-file warnings** on startup.
  * **1M Seq Write p99:** `583.0 ms → 341.8 ms` (**`-41.4%`** at full `111 MB/s` wire speed).
  * **4K Rand Read p99:** `8.29 ms → 5.93 ms` (**`-28.5%`** at `108 MB/s` / `27,520 IOPS`).
  * **8K 70/30 RandRW:** jumped from `111 MB/s` (default) and `56 MB/s` (V1 regression) to **`119 MB/s` aggregate (`83 MB/s` R + `36 MB/s` W, `15,160 IOPS`, `+7.2%` vs. default)**!
  * **Honest CoW Trade-off:** Pure 4K synchronous random writes (`FILE_SYNC4`) over Btrfs CoW top out at `2.4–4.7k IOPS` due to Btrfs tree-log `fsync` serialization. That is why Dual-LVM isolates compressed bulk/archive shares on Btrfs while keeping transactional random writes strictly on `4Kn` XFS (`327k IOPS`).

---

## 7. Phase 5 — `PigeonCoop` CTD Hub Deployment & Ingestion Saturation Proof

### 7.1 Zero-Dependency Architecture & Security Verification
Cross-compiled `pigeoncoop` and `pigeons` (`CGO_ENABLED=0 GOOS=linux GOARCH=riscv64`, `12 MiB` static binary) from `CarrierPigeons` (`49ce1dd`):
* **Fail-Closed Auth Verification (Live Catch):** Our custom Go MQTT v3.1.1 firehose generator initially connected with `client_id = sim-edge-01` using `edge_pigeon` credentials — `PigeonCoop` immediately rejected all 16 clients with MQTT `CONNACK 0x05 (Not Authorized)`! Inspecting `internal/pigeoncoop/broker/embedded_auth_test.go` confirmed the security invariant: shared `edge_username` clients MUST authenticate with `client_id = pigeoneer-<node_id>`, restricting writes strictly to `pigeons/ctd/.../<node_id>/...` and `pigeons/registry/<node_id>/{status,hello}`. Updating client IDs to `pigeoneer-sim-edge-01..16` succeeded immediately.
* **PostgreSQL RBAC Boundary:** Provisioned `pigeons_ctd` via `pigeoncoop_admin`, then ran steady-state `pigeoncoop.service` strictly as least-privilege `ctd_ingestor` (`COPY/INSERT` only), alongside `pigeoncare_ro` (`READ ONLY`) and `usr_pigeonmath`.

### 7.2 Batcher Tuning & Zero-Drop Ingestion Ceiling
Sweeping 16 concurrent remote MQTT publishers from `4,000 ev/s` to unthrottled `187,000 ev/s` quantified both the tuning impact and exact system ceiling:

| Profile | Target Rate | Published (15s) | Committed in PG 18.7 | Sustained Commit Rate | Delivery | RSS |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| Baseline (batch=2000, flush=100ms, q=65k) | 4,000 ev/s | 60,000 | 60,000 | 4,000.3 rows/s | 100.00% | 24.2 MiB |
| Baseline (batch=2000, flush=100ms, q=65k) | 8,000 ev/s | 119,999 | 119,999 | 7,999.4 rows/s | 100.00% | 25.6 MiB |
| Baseline (batch=2000, flush=100ms, q=65k) | 16,000 ev/s | 239,991 | 239,991 | 15,998.3 rows/s | 100.00% | 26.4 MiB |
| Tuned (batch=4000, flush=50ms, q=131k, conns=32) | 16,000 ev/s | 239,997 | 239,997 | 15,999.8 rows/s | 100.00% | 27.1 MiB |
| Tuned (Zero-Drop Ceiling) | 24,000 ev/s | 359,974 | 359,974 | 23,915.4 rows/s | 100.00% | 37.3 MiB |
| Tuned (Oversubscribed 1.33×) | 32,000 ev/s | 480,000 | 472,846 | 23,524.7 rows/s | 98.51% | 89.8 MiB |
| Tuned (Oversubscribed 1.67×) | 40,000 ev/s | 599,943 | 467,867 | 23,048.8 rows/s | 77.99% | 95.9 MiB |
| Tuned (Unthrottled QoS-0 Flood) | 182,905 ev/s | 2,783,872 | 110,031 | 6,667.7 rows/s | Backpressured | 39.8 MiB |

**Key Engineering Finding:** On `UR-DP1000`, `PigeonCoop`'s single dual-trigger `pgx.CopyFrom` batcher sustains **`~24,000 CTD rows/sec` (`~1.44 million rows/minute`)** into `telemetric_ledger` with **zero drops** and only **`37.3 MiB` RSS**. Above `24k ev/s`, PostgreSQL binary `COPY` + JSONB/index maintenance becomes the commit ceiling (`~23.0–23.9k rows/s`), while `mochi-mqtt`'s bounded per-client buffers shed excess QoS-0 frames cleanly without ever exceeding `96 MiB` RSS or triggering OOM.

---

## 8. Phase 6 — Combined "Triple-Play" Contention & Layer-4 QoS Proof

### 8.1 Root-Cause Postmortem #3 — Why cgroup v2 CPU/IO QoS Didn't Stop 1GbE Bufferbloat
We launched all three production workloads simultaneously from the x86_64 `MuleBox` for `60s`:
1. **VIP PostgreSQL 18.7 OLTP (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`):** `pgbench` Scale 1000 (`~15 GB`, `c=32`, TPC-B RW).
2. **Bulk NFS-Ganesha 4.3 (`CPUWeight=30`, `IOWeight=25`, `Nice=5`):** `fio` `1M` `50/50` RW (`iodepth=16`).
3. **Balanced `PigeonCoop` (`CPUWeight=100`, `IOWeight=100`):** `8,000 ev/s` continuous MQTT → PostgreSQL `COPY`.

**Initial Result (Unshaped Network):**
* NFS-Ganesha blasted **`93 MB/s` Read + `94 MB/s` Write (`187 MB/s` full duplex 1GbE saturation!)**.
* `PigeonCoop` held `7,606 ev/s`.
* **Yet PostgreSQL OLTP collapsed from `7,191 TPS` (`4.45 ms`) down to `447.9 TPS` (`71.44 ms`)!**
* Meanwhile, 1 Hz telemetry proved CPU had headroom (`max load1m = 5.98` on 8 harts), NVMe was `< 5%` busy (`187 MB/s` vs. `6,000 MB/s` capacity), and die temperature barely moved (`39.37 → 42.46 °C`).

**Diagnosis:** Linux cgroup v2 `CPUWeight` and `IOWeight` govern CPU scheduling and block-device queues—they **do not shape TCP egress queueing on `eth0`**! Hundreds of `1 MiB` NFSv4 TCP segments completely filled both the `eth0` TX ring and the upstream `2.5GbE → 1GbE` switch port buffer, stalling tiny `80-byte` PostgreSQL SQL request/response packets behind `~60–70 ms` of standing queue (classic bufferbloat).

### 8.2 Designing & Proving Layer-4 `tc htb + fq_codel + cls_flower` QoS
We added a hierarchical token bucket (`960 Mbit` root with `r2q 2500` so class quantums stay within `htb` limits) with `fq_codel` leaf queues on `eth0`, classifying server traffic by TCP source port using `cls_flower` (using distinct `prio` indices `10–20` for IPv4 and `30–40` for IPv6 — another real `tc` rule caught during bring-up!):
* **Class `1:10` (VIP, `prio 0`, `fq_codel target 2ms`):** PostgreSQL `:5432`, `PigeonCoop` `:1883`, SSH `:22`.
* **Class `1:20` (Bulk, `prio 2`, `fq_codel target 5ms`):** NFS-Ganesha `:2049` (borrows full `960 Mbit` when idle, yields instantly to `1:10` under contention).

### 8.3 Controlled Two-Stage Proof (Decoupling Titan Egress vs. Upstream Switch Ingress)

| Contention Experiment | PG18 Scale 1000 OLTP (c=32) | NFS-Ganesha 1M Stream | PigeonCoop (8k ev/s) | Proof & Physical Bottleneck |
| :--- | :--- | :--- | :--- | :--- |
| Standalone Baselines | 7,190.8 TPS (4.45 ms) | 112 MB/s R / 111 MB/s W | 8,000.0 ev/s (100.0%) | Uncontended per-service ceilings |
| Duplex Triple-Play — Unshaped (60s) | 447.9 TPS (71.44 ms) | 93 MB/s R + 94 MB/s W | 7,606 ev/s | Both egress (Titan) and ingress (switch 2.5G→1G) congested |
| Duplex Triple-Play — HTB + fq_codel (60s) | 544.0 TPS (58.82 ms) | 93 MB/s R + 94 MB/s W | 8,000.0 ev/s (99.85%) | +21.5% TPS, -17.7% lat, 0 drops on 513k VIP pkts; remaining queue is upstream switch ingress |
| Egress-Only Triple-Play — HTB + fq_codel (30s, NFS Read) | 3,246.0 TPS (9.86 ms) | 107 MB/s Read (96% line rate) | 7,999.9 ev/s (100.0%, 239,999/239,999) | 7.25× OLTP TPS recovery! Proves Titan egress QoS works and isolates 1GbE ingress as sole upgrade limit |

### 8.4 1 Hz Thermal, Voltage & IRQ Stability Under Full 60s Contention

| Hardware Telemetry Channel (68 Samples @ 1 Hz) | Start (Idle) | Mean / Min | Peak (60s Soak) | Assessment |
| :--- | :--- | :--- | :--- | :--- |
| corepvt_ultrarisc Peak Die (max of 11 sensors) | 39.37 °C | 40.94 °C mean | 42.46 °C | +3.09 °C rise; ~38 °C headroom |
| corepvt_ultrarisc 11-Sensor Mean | 38.04 °C | — | 41.10 °C | Uniform dual-cluster thermal spread |
| nvme0n1 & nvme1n1 Composite Temps (hwmon0/1) | 29.85 °C | — | 30.85 °C | +1.00 °C rise under concurrent I/O |
| Cluster 0 / Cluster 1 Core Voltage | 850 / 851 mV | 831 / 833 mV min | 854 / 855 mV max | Tight ~22 mV load-line regulation |
| eth0 PLIC IRQ 53 Delta (CPU 0 vs. CPU 7) | — | 0 on CPU 0 | 1,680,760 on CPU 7 | 100.0% Cluster 1 isolation verified |

---

## 9. Phase 7 — Cold-Reboot Validation & Boot-Race Postmortem

### Root-Cause Postmortem #4 — The Empty-`awk` Systemd Boot Race
Executing an actual cold reboot (`sudo systemctl reboot`) proved its worth immediately:
* **Reboot #1 (`77 s`):** `postgresql@18-main`, `nfs-ganesha`, `pigeoncoop`, `rvdk-thp-tune`, and `ssh` all started cleanly with `4Kn` Dual-LVM mounted and `4,428` HugePages active — **but `brakerbox-titan-net-tune.service` failed with `RTNETLINK answers: No such device`!**
* **Diagnosis:** Line 4 of `brakerbox-titan-net-tune.sh` ran:
  ```bash
  NIC="$(ip -o -4 route show to default 2>/dev/null | awk '{print $5; exit}' || echo eth0)"
  ```
  At `network-online.target` during cold boot, DHCP had not yet installed the default IPv4 route. Because `awk` succeeded with exit code `0` on empty input, `|| echo eth0` **never executed**, leaving `NIC=""`. Worse, `[ -d "/sys/class/net/${NIC}" ]` evaluated `/sys/class/net/` (which exists!), letting execution fall through to `tc ... dev ""`.
* **Fix:** Replaced the fallback with an explicit empty-string check probing `eth0 end0 enp1s0`, a strict non-empty guard (`[[ -n "$NIC" && -d "/sys/class/net/${NIC}" ]]`), and a 15-second link-carrier wait loop (`operstate == up`).
* **Reboot #2 (`64 s`):** All `6/6` services (`postgresql@18-main`, `nfs-ganesha`, `pigeoncoop`, `brakerbox-titan-net-tune`, `rvdk-thp-tune`, `ssh`) converged `active`, `eth0` rings (`1024/1024`), coalescing (`31/128 µs`), PLIC IRQ `53` (`eff=7`), RPS (`fe`), and `htb + fq_codel` persisted cleanly, and post-reboot `brakerrak ort --stage day1-post-forge` passed **`12/12` assertions** (`37.16 °C` idle die floor).

---

## 10. Diagnostic Quick-Reference & Transferable Study Principles

Use this table as an operational checklist when tuning future `BrakerBox` or `BabbageBox` RISC-V builds:

| Diagnostic Question | Authoritative Live Probe Command | What to Look For |
| :--- | :--- | :--- |
| Are NVMe and NIC interrupts colliding on CPU 0? | grep -E "nvme\|eth0\|end0" /proc/interrupts | Non-zero IRQ deltas on CPU 0 for both NVMe and NIC → steer NIC PLIC IRQ to highest core & set RPS mask excluding CPU 0 |
| Are TCP retransmits caused by the host NIC or the switch? | ip -s link show eth0 && ethtool -S eth0 | 0 RX drops/FIFO overflows on host + high client retransmits = upstream switch speed-mismatch buffer tail-drop |
| Is interrupt coalescing inflating RPC/SQL RTT? | ethtool -c eth0 && ping -c 20 \<target\> | rx-usecs > 100 µs adds ~0.1–0.2 ms floor to every small SQL/NFS round-trip; tune to ~32 µs on 1GbE |
| Are PostgreSQL 2MB HugePages actually locked? | psql -c "SHOW huge_pages_status;" && grep Huge /proc/meminfo | huge_pages_status = on and HugePages_Rsvd > 0; recompute vm.nr_hugepages whenever max_connections or io_max_concurrency grows |
| Is XFS random write benchmarking hitting unwritten extents? | fio pre-write vs. fallocate comparison | >10× IOPS collapse + high latency on freshly fallocated files = xfs_iomap_write_unwritten B-tree splitting |
| Is NFS-Ganesha silently ignoring deprecated config keys? | grep -i "CONFIG :" /var/log/ganesha/ganesha.log | Any Deprecated or Unknown parameter means Ganesha fell back to defaults (verify RPC_Ioq_ThrdMax and EXPORT scoping) |
| Is bulk NFS traffic starving OLTP on a shared NIC? | tc -s class show dev eth0 | VIP class (1:10) should show 0 drops & 0 overlimits while Bulk class (1:20) absorbs overlimits under contention |
| Do all tunings truly survive power loss / cold boot? | sudo systemctl reboot && sudo brakerrak ort --stage day1-post-forge | Never trust runtime-only sysctl/ethtool/tc state; verify systemd boot ordering after cold boot |

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
