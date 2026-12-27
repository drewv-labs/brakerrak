<div align="center">

# BrakerBox-Titan:BlackDrive — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Systems Methodology, Build Specifications, Ablation Proofs & Root-Cause Postmortems on Single-NVMe Milk-V Titan (UltraRISC UR-DP1000)*

> The initial BrakerBox-Titan:BlackDrive build was tuned & tested by Google Gemini 4 Neon agent via Antigravity CLI. Agent had full access to the bare-metal Milk-V Titan test node & external x86_64 MuleBox load generator to execute synthetic loads, ablation sweeps, and cold-reboot verification.

</div>

---

## 1. Document Purpose, Build Specification & Experimental Method

This engineering log serves as the complete, reproducible build specification, design record, and empirical validation report for **`BrakerBox-Titan:BlackDrive`**—compiled directly into [`src/deeptune/brakerbox-titan-blackdrive.sh`](../../../../../src/deeptune/brakerbox-titan-blackdrive.sh) and applied via:

```bash
sudo brakerrak --role brakerbox --tune blackdrive
```

Within the `BrakerRak` Build Editions taxonomy, **`BrakerBox-Titan:BlackDrive`** is the canonical **single-NVMe** Milk-V Titan edge data broker. Unlike [`BrakerBox-Titan:BiDrive`](../bidrive/tuning-process.md) (which adds a second PCIe-adapted `4Kn` Dual-LVM NVMe for XFS + Btrfs isolation), **`BlackDrive`** runs exclusively off the Titan's single onboard M.2 M-Key PCIe Gen4 ×4 `1TB WD_BLACK SN850X` (`512e` LBA required for EDK2 UEFI boot), consolidating Ubuntu 24.04 LTS rootfs (`ext4`), PostgreSQL 18.7 `io_uring` (`PGDATA` + WAL), userspace NFS-Ganesha 4.3 (`/srv/nfs_vault`), and the `PigeonCoop` unified CTD hub onto one zero-riser SSD with minimal hardware footprint.

### 1.1 Reference Hardware & Software Build Specification

| Subsystem | Verified Specification | Architectural / Tuning Role |
| :--- | :--- | :--- |
| **Board / SoC** | Milk-V Titan V1.2 (`UltraRISC UR-DP1000`) | Micro-ATX (`ULRV Titan`), EDK2 UEFI firmware, dedicated ArtInChip RISC-V BMC |
| **CPU Complex** | 8× `UR-CP100` @ `2.0 GHz` (fixed clock) | 4-Wide Out-of-Order (OoO), dual 4-hart L3 clusters (`cpu0–3`, `cpu4–7`), `Sv48` MMU |
| **ISA Profile** | `rv64imafdch_zicbom_zicboz_ziccrse_zicntr_zicsr_zifencei_zihpm_zaamo_zalrsc_zca_zcd_zba_zbb_zbc_zbs_zkt_svade_svvptc` | RVA22-class scalar + bitmanip (`Zba/Zbb/Zbc/Zbs`), `GORISCV64=rva22u64`, `liburing` |
| **Cache Hierarchy** | `64 KB` L1I + `64 KB` L1D (4-way) / `512 KB` L2 (8-way) / `2 × 4 MB` Cluster L3 (16-way) / `16 MB` Shared L4 SLC (16-way) | `28 MB` total L2+L3+L4 cache (`24 MB` shared L3+L4); informs `rq_affinity=2` & gather worker sizing |
| **System Memory** | `32 GB` DDR4 (`32,701,820 kB` usable) | `8.65 GiB` (`4,428 × 2 MB` `Sv48` HugePages) pinned for PostgreSQL 18.7 `shared_buffers = 8GB` |
| **Single Storage Payload** | `1TB WD_BLACK SN850X` (`nvme0n1`, FW `620361WD`, `15b7:5030`) | Onboard M.2 M-Key (`0001:01:00.0`, PCIe Gen4 ×4 `16.0 GT/s`, `MDTS=7` [`512 KiB`]), `512e` LBA, `ext4` (`rw,noatime,nodiratime,commit=60`), `APST=0` / `PS0` locked |
| **Operating System** | Ubuntu 24.04 LTS (`Linux 6.6.137 riscv64`) | Headless `multi-user.target`, THP `never`, `fstrim.timer` active, `64M` journald cap |
| **Database Engine** | PostgreSQL `18.7-1.pgdg24.04+5` (`liburing` enabled) | `io_method=io_uring`, `wal_compression=lz4`, `io_combine_limit=256kB`, `huge_pages=on`, VIP cgroup QoS |
| **File Vault Server** | Userspace NFS-Ganesha `4.3` (`FSAL_VFS`, `/srv/nfs_vault`) | Warning-free `/etc/ganesha/ganesha-blackdrive.conf`, `Minor_Versions = 0, 1, 2;`, `RPC_Ioq_ThrdMax=256`, `NParts=17`, `1 MiB` I/O, yield cgroup QoS (`MemoryHigh=4G`) |
| **CTD Telemetry Hub** | `PigeonCoop` (`CGO_ENABLED=0`, `GORISCV64=rva22u64`) | Embedded pure-Go `mochi-mqtt` (`:1883`, `--no-mqtt`), `batch_size=4000`, `flush_interval="50ms"`, `queue_size=131072`, `GOMEMLIMIT=512MiB`, least-privilege RBAC |
| **Primary Network** | Onboard `1GbE` `st_gmac` (`eth0`, `SiFive PLIC IRQ 44`) | `1024/1024` rings, `rx-usecs=31 / tx-usecs=128`, PLIC IRQ on `CPU 7`, `RPS=fe` (`32768` flows), `BBR+fq`, Layer-4 `tc htb + fq_codel + cls_flower` |
| **Listening Attack Surface** | 4 External TCP Ports Only (`:22`, `:5432`, `:2049`, `:1883`) | Legacy `rpcbind` (`:111`), `nfs-ganesha-lock` (`rpc.statd`), and `cron` masked |

### 1.2 Bare-Metal SRE Tuning Loop & Experimental Invariants

```mermaid
flowchart LR
    A["1. Quiescent Baseline & Silicon Discovery"] --> B["2. Isolate Single Subsystem"]
    B --> C["3. Hypothesize Bottleneck from Counters"]
    C --> D["4. Apply Targeted Tuning & Persist"]
    D --> E["5. Re-Measure Under Identical Protocol"]
    E -->|Improved| F["6. Compile to Edition Script & Cold-Reboot Verify"]
    E -->|Regressed / Neutral| G["Revert & Re-Diagnose Root Cause"]
    G --> C
```

1. **Before/After Parity:** Every tuning layer—single-NVMe `ext4` mount/APST/PS0, `st_gmac` rings/coalescing/IRQ/RPS (`N0–N3`), PostgreSQL `io_combine_limit`, `wal_compression` (`zstd` vs. `lz4`), 72-pass `io_method` showdown, NFS-Ganesha 4.3, `PigeonCoop` batching, and Layer-4 `tc htb + fq_codel` QoS—was measured before and after on the identical host.
2. **Cold-Cache Determinism:** Every PostgreSQL 18.7 `io_method` pass enforced `systemctl stop postgresql@18-main` → `sync && echo 3 > /proc/sys/vm/drop_caches` → `systemctl start postgresql@18-main` → `pg_stat_reset()` + `pg_stat_reset_shared('io')` across `N = 3` randomized iterations (`seed = 20261223`), aggregated exclusively via PyArrow (`src/benchmarks/analyze_showdown.py`).
3. **External Load Generation:** All network (`iperf3`), OLTP (`pgbench`), NFSv4 (`fio` + metadata), `PigeonCoop` MQTT firehose, and simultaneous Triple-Play contention benchmarks were driven from a physically separate x86_64 `MuleBox` load generator (`Intel Core i9-9900K`, 8C/16T, `32 GB` DDR4, `2.5GbE` NIC, Ubuntu 24.04 HWE `Linux 7.0.0-44-generic`) over a switched LAN.
4. **Cold-Reboot & Idempotency Gate:** No tuning was accepted until `sudo brakerrak --role brakerbox --tune blackdrive` passed strict Pass-2 `[SKIP]` convergence (`61 [SKIP]` markers, `13/13 [SKIP]` in Stage 5F) and survived a full `69 s` cold reboot with `0` failed systemd units and `10/10 [PASS]` Day-1 ORT.

---

## 2. Phase 0 — Silicon Reconnaissance & Day-0 Baseline

### 2.1 Single-Drive Topology & Hardware Provenance
Inspecting `/proc/cpuinfo`, `/sys/devices/system/cpu/cpu{0,4}/cache/index*`, `lspci -nnvv`, `dumpe2fs -h /dev/nvme0n1p3`, `nvme id-ctrl`, and `nvme get-feature` established the exact single-NVMe operating constraints:
* **Single-NVMe UEFI Constraint (`512e` `ext4`):** `/dev/nvme0n1` (`WD_BLACK SN850X 1000GB`, FW `620361WD`) sits on onboard M.2 slot `0001:01:00.0` (`LnkCap 16GT/s ×4` → `LnkSta 16GT/s ×4`, `MaxPayload 128B`, `MaxReadReq 512B`, `MDTS=7` = `512 KiB`) with `nvme0n1p1` (`100M` vfat `/boot/efi`), `nvme0n1p2` (`4M` vfat), and `nvme0n1p3` (`931.4G` `ext4` `/` with `4096B` block size, `dir_index`, `extent`, `flex_bg`, `metadata_csum`, `journal_checksum_v3`). Because `nvme0n1` backs active `/` and `/boot/efi`, `forge.sh` (`_brak_should_skip_os_backed_nvme`) safely skips destructive `4Kn` LVM reformatting and provisions PostgreSQL 18.7 (`/var/lib/postgresql/18/main`) and NFS-Ganesha (`/srv/nfs_vault`) directly on the NVMe `ext4` filesystem.
* **Hidden NVMe Power-State Trap Discovered:** Querying `nvme id-ctrl /dev/nvme0` and `nvme get-feature /dev/nvme0 -f 0x0c / 0x02` revealed Linux's default `default_ps_max_latency_us = 100000` (`100 ms`) had enabled **Autonomous Power State Transition (`APST = 0x01`)** and dropped the idle SN850X into **non-operational `PS3`** (`enlat = 5,000 µs`, **`exlat = 10,000 µs` [10 ms wake penalty]**) while also permitting `PS4` (`exlat = 45,700 µs` [45.7 ms wake penalty])!
* **Hardware PMU Enablement (`perf 6.8.1`):** Installed `linux-riscv-tools-6.8.0-31` and symlinked `/usr/local/bin/perf`, unlocking hardware `cycles`, `instructions` (real IPC), `context-switches`, and `cpu-migrations` on kernel `6.6.137` (`L1-dcache-load-misses`, `LLC-load-misses`, and `dTLB-load-misses` report `<not counted>` on the `6.6.137` SBI PMU driver).
* **Day-0 ORT Baseline (`6/6 PASS`):** `ORT-01` (8 harts), `ORT-02` (`32,701,820 kB`), `ORT-03` (`16.0 GT/s PCIe | x4`), `ORT-04` (`eth0` UP), `ORT-05` (`37.16 °C` idle die floor; `30.85 °C` NVMe composite), `ORT-06` (`0` bus errors).

---

## 3. Phase 1 — Single-NVMe `ext4` Storage, Queue & SN850X `APST=0 / PS0` Tuning

### 3.1 Root-Cause Postmortem #1 — SN850X `APST` Power-State Wake-Up Latency (`-66.1%` Reduction)
Because edge databases and NFS metadata queries arrive in intermittent bursts, allowing a single shared NVMe to drop into `PS3`/`PS4` between transactions adds deterministic wake-up jitter. Measuring 15 consecutive 4KB `O_DIRECT` reads separated by `150 ms` idle windows before and after locking `APST=0` + `PS0` (`nvme set-feature /dev/nvme0 -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null` + `-f 0x02 -v 0` + `default_ps_max_latency_us=0`):

| NVMe Power Policy | Min Latency | Median Latency | p95 / Max Latency | Quiescent Idle NVMe Temp |
| :--- | ---: | ---: | ---: | ---: |
| Stock `APST=1` (`default_ps_max_latency_us=100000`, `PS3`) | 221.1 µs | 226.5 µs | 285.6 µs | 30.85 °C |
| **Tuned `APST=0` / `PS0` Locked (`default_ps_max_latency_us=0`)** | **69.1 µs** | **76.8 µs (`-66.1%`)** | **122.1 µs (`-57.2%`)** | **29.85–30.85 °C** |

Locking `PS0` cut idle-to-burst 4KB `O_DIRECT` read latency **`2.95×` (`226.5 µs → 76.8 µs`)** with virtually zero idle thermal penalty (`29.85–30.85 °C` post-reboot; peaking at only `43 °C` under 2 minutes of `6.1 GB/s` + `549k IOPS` sustained `fio` load).

### 3.2 Single-NVMe `ext4` Microbenchmarks (`fio`, `O_DIRECT`, `numjobs=4`)
Comparing stock rootfs (`rw,relatime`, `APST=1`) against tuned single-NVMe `ext4` (`rw,noatime,nodiratime,commit=60`, `APST=0 / PS0`, `scheduler=none`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=256`):

| Workload (`bs`, engine, `QD×jobs`) | Stock `ext4` (`relatime`, `APST=1`) | Tuned `ext4` (`noatime,commit=60`, `APST=0/PS0`) | Delta & Architectural Finding |
| :--- | :--- | :--- | :--- |
| **8K Rand Write (`fallocate=posix`, `64×4`)** | 2,659.2 MB/s (324,585 IOPS, p99 2,769 µs) | — | **No XFS 23× unwritten-extent collapse on `ext4`** (only 14% below pre-written!) |
| **4K Rand Read (`io_uring`, `64×4`)** | 2,128.1 MB/s (519,526 IOPS, p99 831.5 µs) | **2,249.1 MB/s (549,079 IOPS, p99 577.5 µs)** | **`+5.7%` IOPS, `-30.5%` p99**; **8.40×** faster than `psync` |
| **4K Rand Read (`psync`, `1×4`)** | 267.0 MB/s (65,192 IOPS, p99 91.6 µs) | 267.8 MB/s (65,391 IOPS, p99 91.6 µs) | Synchronous syscall floor |
| **4K Rand Write (`io_uring`, `64×4`)** | 1,907.5 MB/s (465,675 IOPS, p99 897.0 µs) | 1,843.2 MB/s (449,968 IOPS, p99 921.6 µs) | Sustained SLC write rate |
| **8K Rand Read (`io_uring`, `64×4`)** | 3,287.7 MB/s (401,312 IOPS, p99 1,204 µs) | **3,279.0 MB/s (400,253 IOPS, p99 1,253 µs)** | **`+11.4%` higher 8K IOPS** than `BiDrive` XFS (`359.3k`) |
| **8K Rand Write (`io_uring`, `64×4`)** | 3,098.2 MB/s (378,173 IOPS, p99 1,466 µs) | **3,031.9 MB/s (370,084 IOPS, p99 1,647 µs)** | **`+13.0%` higher 8K write IOPS** than `BiDrive` XFS (`327.5k`) |
| **8K 70/30 RandRW (`io_uring`, `64×4`)** | 2,136 / 916 MB/s (372,570 IOPS, p99 1.16/1.30 ms) | **2,205 / 945 MB/s (384,500 IOPS, p99 1.16/1.25 ms)** | **`+3.2%` aggregate mixed OLTP IOPS** (`269.1k` R + `115.4k` W) |
| **128K Seq Read (`io_uring`, `32×4`)** | 4,097.2 MB/s (31,249 IOPS, p99 4.69 ms) | **4,233.2 MB/s (32,286 IOPS, p99 4.36 ms)** | **`+3.3%` throughput, `-7.0%` p99** |
| **128K Seq Write (`io_uring`, `32×4`)** | 6,119.4 MB/s (46,677 IOPS, p99 3.85 ms) | **6,122.9 MB/s (46,703 IOPS, p99 3.82 ms)** | Full PCIe Gen4 ×4 sequential ceiling |

> [!TIP]
> **Bounded VM Dirty Writeback & Linux 6.12+ Udev Ordering:** On `32 GB` RAM, default Linux dirty ratios (`10%` / `20%`) allow `3.2–6.4 GiB` of dirty pages before flush throttling. `/etc/sysctl.d/96-brakerbox-titan-blackdrive.conf` replaces ratios with byte-bounded ceilings (`vm.dirty_background_bytes = 67108864` [64 MB], `vm.dirty_bytes = 268435456` [256 MB], `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 131072`). In `/etc/udev/rules.d/61-brakerbox-titan-blackdrive-nvme.rules`, `ATTR{queue/add_random}="0"` is placed strictly **before** `ATTR{queue/read_ahead_kb}="256"` for forward compatibility with Linux 6.12+ `queue_limits_commit_update()`.

---

## 4. Phase 2 — Network (`st_gmac`), IRQ Isolation & RPS Locality Ablation (`N0`–`N3`)

We ablated four network configurations from the external `2.5GbE` x86_64 load generator into Titan's `1GbE` `eth0` (`SiFive PLIC IRQ 44`), specifically testing whether `UR-DP1000`'s `16 MB` shared L4 SLC favors 7-core RPS (`0xfe`, `CPUs 1–7`) or intra-Cluster-1 RPS (`0x70`, `CPUs 4–6`):

| Profile | ICMP Ping RTT (25 pkts, min/avg/max) | 1-Stream TX (mean TCP RTT) | 1-Stream RX | 4-Stream Bidir (In / Out) | `eth0` IRQ 44 Placement & Host Drops |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`N0`: Stock** (`rings 512, rx-usecs=163, IRQ=0, cubic`) | 0.196 / 0.310 / 0.355 ms | 941.4 Mbps (`2.010 ms`) | 941.2 Mbps | 939.3 / 926.0 Mbps (0 out retr) | 100% on `CPU 0` (collides with `nvme0q0..q8` MSI); 0 RX drops |
| **`N1`: RVDK** (`rings 1024, rx-usecs=31, IRQ=7, RPS=fe, cubic`) | 0.096 / 0.176 / 0.224 ms | 941.4 Mbps (`1.754 ms`) | 941.2 Mbps | 939.3 / 921.3 Mbps (0 out retr) | 100% on `CPU 7` (`0` on `CPU 0`); `-43.2%` ping RTT |
| **`N2`: BlackDrive [Winner]** (`BBR+fq, 16 MiB TCP, IRQ=7, RPS=fe`) | **0.104 / 0.163 / 0.213 ms** | **941.4 Mbps (`1.664 ms`)** | **941.2 Mbps** | **938.4 / 925.3 Mbps** | **100% on `CPU 7`; `-47.4%` ping RTT, `-17.2%` TCP RTT; 0 host RX drops across 8.6M pkts** |
| **`N3`: Cluster-1 RPS** (`BBR+fq, 16 MiB TCP, IRQ=7, RPS=70`) | 0.099 / 0.163 / 0.223 ms | 941.3 Mbps (`1.841 ms`) | 941.3 Mbps | 938.3 / 925.2 Mbps (0 out retr) | Slight `-7.6%` inbound switch retr, but `+10.6%` higher 1-stream TCP RTT vs. `RPS=fe` |

**Architectural Verdict:** Unlike `SpacemiT K1` (which lacks L3/L4 and requires Cluster-1 `0x70`), `UR-DP1000`'s `16 MB` shared L4 SLC absorbs cross-cluster `sk_buff` handoffs cleanly, allowing **`RPS = fe` (`CPUs 1–7`)** with **`IRQ 44 -> CPU 7`** to deliver the lowest `1.664 ms` TCP RTT and widest 7-core softirq fanout while keeping `CPU 0` strictly dedicated to Synopsys DWC PCI-MSI NVMe completions.

---

## 5. Phase 3 — PostgreSQL 18.7 `io_uring`, `wal_compression=lz4` & 72-Pass Cold-Cache Showdown

### 5.1 Exact `Sv48` 2MB HugePages & Pass-2 Idempotency Fix
Stopping PostgreSQL and querying `postgres -C shared_memory_size_in_huge_pages` with our tuned `max_connections = 250`, `max_worker_processes = 16`, `io_max_concurrency = 128`, and `shared_buffers = 8GB` yielded exactly **`4,283` × 2MB pages** (`4,428` pages reserved = `8.65 GiB`, locking `huge_pages = on` / `huge_pages_status = on`).
* **Idempotency Catch (Postmortem #2):** Initially writing `vm.nr_hugepages = 4428` directly to `/etc/sysctl.d/90-rvdk-pg18-hugepages.conf` caused Pass-2 `brakerrak` runs to flip-flop (`rvdk postgresql` reset `90-*` to `4382`, then Stage 5F reset it back to `4428`). Placing `vm.nr_hugepages = 4428` in **`/etc/sysctl.d/96-brakerbox-titan-blackdrive.conf`** (sorting strictly after `90-rvdk-pg18-hugepages.conf` while preserving its `vm.hugetlb_shm_group`) achieved **100% `[SKIP]` Pass-2 idempotency (`61 [SKIP]` markers)**.

### 5.2 Canonical 50M-Row Seed & `io_combine_limit` Ablation (`ext4`)
Seeding `50,000,000` LOGGED rows (`10 GB` heap, `339 MB` B-Tree scatter index, `11 GB` total = `1,351,355` 8KB pages) across 8 workers completed in **`3m 27s`** (`122 s` insert = `409,836 rows/s`, `53 s` parallel B-Tree build = `943,396 keys/s`, `31 s` `VACUUM FREEZE + CHECKPOINT`).

| `io_combine_limit` (`io_uring`, `eic=64`) | Parallel Seq Scan (50M rows) | Scattered Bitmap Heap Scan | Verdict |
| :--- | ---: | ---: | :--- |
| `128kB` *(PG 18 default)* | 5,860.17 ms | 9,166.47 ms | Baseline |
| **`256kB` *(Selected BlackDrive Default)*** | **5,703.23 ms (`-2.7%`)** | 9,253.55 ms | Fastest sequential scan; minimal random over-fetch |
| `512kB` *(SN850X `MDTS=7` ceiling)* | 5,804.37 ms (`-1.0%`) | 9,270.48 ms | Exposed via `io_max_combine_limit = 512kB` for session opt-in |

### 5.3 Root-Cause Postmortem #3 — `wal_compression = lz4` Yields `+15.0%` Post-Checkpoint OLTP TPS on `UR-CP100`
While `BrakerBox-Titan:BiDrive` retained RVDK's default `wal_compression = zstd`, ablating `pgbench` `Scale 100` TPC-B RW (`c=32`, 30s) immediately after an explicit `CHECKPOINT` (when PostgreSQL writes 8KB Full-Page Images into WAL on first touch of every page) proved a major CPU bottleneck even on 4-wide OoO `UR-CP100` cores:
* `wal_compression = zstd`: **`6,612.8 TPS`** (`4.839 ms` avg latency)
* **`wal_compression = lz4` [Selected]: `7,601.5 TPS` (`4.210 ms` avg latency) — `+15.0%` higher OLTP TPS & `-13.0%` lower latency!**

Because the single PCIe Gen4 ×4 `SN850X` sustains `6.1 GB/s` sequential writes, WAL bandwidth is never saturated—CPU compression cycles on FPI commits are the true limiter. `lz4` recovers `+15.0%` post-checkpoint throughput while still reducing WAL write amplification on the shared NVMe.

### 5.4 Canonical 72-Pass Cold-Cache `io_method` + `O_DIRECT` Showdown (`N = 3`, PyArrow Quantiles)
Executed via `brakerrak bench showdown --iterations 3 --concurrencies 16,32,64 --sync-zero-baseline --io-workers 6 --work-mem 64MB --nvme-dev /dev/nvme0n1 --randomize-order --seed 20261223` (60 buffered passes + 12 `--with-direct-io` passes) and aggregated with PyArrow (`src/benchmarks/analyze_showdown.py`):

| Workload | `io_method` & Mode | EIC | P50 Exec (ms) | Stddev (ms) | NVMe Read (MiB/s) | Backend I/O Wait (ms) | Hardware IPC | Context Switches | Speedup vs. `sync (eic=0)` |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Bitmap (`991k` blks) | `sync` (strict blocking) | 0 | 33,325.85 | 135.16 | 232.1 | 29,437.5 | 0.95 | 541,400 | 1.00× |
| Bitmap (`991k` blks) | `sync` (`posix_fadvise`) | 32 | 15,592.16 | 198.29 | 493.1 | 5,874.8 | 1.07 | 7,063 | 2.14× |
| Bitmap (`991k` blks) | `sync` (`posix_fadvise`) | 64 | 15,925.12 | 135.64 | 482.9 | 6,005.7 | 1.04 | 7,435 | 2.09× |
| Bitmap (`991k` blks) | **`worker (io_workers=6)`** | 32 | **7,375.04** | **17.46** | **1,033.5** | **1,782.2** | 0.79 | 565,646 | **4.52×** |
| Bitmap (`991k` blks) | **`io_uring` (buffered)** | 64 | **9,115.78** | **41.34** | 838.3 | 3,019.7 | 0.75 | 777,143 | **3.66×** |
| Bitmap (`991k` blks) | `io_uring + O_DIRECT` | 64 | 10,317.57 | 351.04 | 742.1 | 2,896.7 | **1.21** | **7,919** | 3.23× |
| Seq (`1.35M` blks) | `sync` (kernel readahead) | 0 | 5,172.22 | 67.50 | 1,994.6 | 14,460.0 | 1.73 | 9,369 | 1.00× |
| Seq (`1.35M` blks) | `sync` (`posix_fadvise`) | 64 | 6,470.73 | 48.95 | 1,602.1 | 21,303.5 | 1.39 | 10,404 | 0.80× |
| Seq (`1.35M` blks) | `worker (io_workers=6)` | 64 | 6,483.81 | 23.00 | 1,598.6 | **337.9** | 1.41 | 62,151 | 0.80× |
| Seq (`1.35M` blks) | `io_uring` (buffered) | 64 | 6,796.19 | 14.06 | 1,525.5 | 5,713.9 | 1.34 | 73,009 | 0.76× |
| Seq (`1.35M` blks) | **`io_uring + O_DIRECT`** | 32 | 4,539.17 | **19.25** | **2,267.0** | 4,681.6 | **1.77** | 3,458 | **1.14×** |
| Seq (`1.35M` blks) | **`io_uring + O_DIRECT`** | 64 | **4,538.66** | 73.27 | 2,265.7 | 4,530.0 | **1.77** | **3,031** | **1.14×** |

**Key Microarchitectural Findings (`BlackDrive` `512e` `ext4` vs. `BiDrive` `4Kn` `XFS`):**
1. **Bigger Async I/O Gain on Single-NVMe `ext4`:** Strict blocking `sync (eic=0)` bitmap scans take `33.33 s` on `512e` `ext4` vs. `25.78 s` on `4Kn` XFS, making PG 18 async dispatch an even larger leap: **`3.66×`** faster with buffered `io_uring` (`9.12 s`, matching `BiDrive`'s `9.14 s`) and **`4.52×`** faster with `worker` (`7.38 s`, matching `BiDrive`'s `7.36 s` at `σ = 17.5 ms`).
2. **`O_DIRECT` Collapses the `ext4` vs. `XFS` Sequential Gap to `< 0.7%`:** On buffered sequential scans, `ext4` trails `4Kn` XFS by `~12.7%` (`6,796 ms` vs. `6,029 ms`) due to Linux page-cache folio/extent overhead. Enabling `debug_io_direct = 'data'` cuts `io_uring` sequential scan wall time by **`-33.2%` (`6,796 → 4,539 ms`, `min 4,476 ms`, `2,297 MiB/s` peak, `-95.8%` ctx sw, `1.77–1.80` IPC)**—within `0.7%` of `BiDrive`'s `4,506 ms`—and slashes bitmap context switches **`-99.0%` (`777,143 → 7,919`)** while lifting bitmap IPC **`+61.3%` (`0.75 → 1.21`)**.

### 5.5 Remote OLTP Concurrency Scaling (`pgbench -M prepared` over 1GbE LAN)

#### Scale 100 (`10M` rows, `~1.5 GB` — fits inside `8GB` `shared_buffers`; initialized over LAN in `27.07 s`)
| Clients (`-c`) | Threads (`-j`) | TPC-B Read-Write TPS (30s) | RW Avg Latency | Select-Only (`-S`) TPS (20s) | RO Avg Latency |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1 | 609.6 TPS | 1.640 ms | 4,361.7 TPS | **0.229 ms** |
| 8 | 8 | 4,495.8 TPS | 1.779 ms | 37,315.8 TPS | 0.214 ms |
| 16 | 16 | 6,719.7 TPS | 2.381 ms | 56,072.1 TPS | 0.285 ms |
| **32 *(Peak)*** | 16 | **7,875.2 TPS** | **4.063 ms** | **58,197.7 TPS** | **0.550 ms** |
| 64 | 16 | 7,517.9 TPS | 8.513 ms | 55,590.2 TPS | 1.151 ms |
| 128 | 16 | 6,648.4 TPS | 19.253 ms | 49,035.3 TPS | 2.610 ms |

#### Scale 1000 (`100M` rows, `~15 GB` — ~2× `shared_buffers`, NVMe `io_uring`-bound; initialized over LAN in `269.66 s`)
| Clients (`-c`) | Threads (`-j`) | TPC-B Read-Write TPS (45s) | RW Avg Latency | Select-Only (`-S`) TPS (30s) | RO Avg Latency |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 8 | 8 | 4,233.7 TPS | 1.890 ms | 32,584.5 TPS | 0.246 ms |
| **32 *(Peak)*** | 16 | **7,043.6 TPS** | **4.543 ms** | **48,373.1 TPS** | **0.662 ms** |
| 64 | 16 | 6,765.1 TPS | 9.460 ms | 46,436.5 TPS | 1.378 ms |

At `Scale 1000` (`15 GB`, nearly double `shared_buffers`), single-NVMe `BlackDrive` retains **`89.4%`** of its in-memory `Scale 100` write peak (`7,043.6` vs. `7,875.2 TPS`) and achieves **`48,373.1 TPS` RO (`0.662 ms`)** at `c=32`.

---

## 6. Phase 4 — NFS-Ganesha 4.3 Tuning, Linux 7.0 Protocol Postmortem & `ext4` Vault Win

### 6.1 Root-Cause Postmortem #4 — Linux `7.0` `OP_GET_DIR_DELEGATION` ↔ Ganesha `4.3` `-EREMOTEIO`
Probing the freshly provisioned Ganesha `4.3` export from the Ubuntu HWE **`Linux 7.0.0-44-generic`** load generator (which defaults `/sys/module/nfsv4/parameters/directory_delegations = Y`) immediately reproduced **`20/20` failures** on `mkdir/ls/touch/rm -rf` under `vers=4.2` (`rm: cannot remove ...: Remote I/O error` / `-EREMOTEIO`) because Ganesha `4.3` returns `NFS4ERR_OP_ILLEGAL` on RFC 8881 `OP_GET_DIR_DELEGATION`.
* **Fix Compiled into `brakerbox-titan-blackdrive.sh`:** Unlike `BiDrive`'s `Minor_Versions = 1, 2;` (which blocks `vers=4.0`), `BlackDrive`'s `/etc/ganesha/ganesha-blackdrive.conf` explicitly sets **`NFSV4 { Graceless = true; Minor_Versions = 0, 1, 2; }`** so `Linux 7.0+` clients can mount cleanly with `vers=4.0` (or disable `directory_delegations=0` on `vers=4.2`), while `Linux <= 6.17` clients negotiate `vers=4.2` seamlessly.
* **Zero Config Warnings & RVDK Pass-2 Cleanliness:** Writing `/etc/ganesha/ganesha-blackdrive.conf` (dynamically inheriting every `EXPORT` block from `/etc/ganesha/ganesha.conf`, stripping deprecated `Nb_Worker` and unknown `Chunks_LWMark`, and adding explicit `CLIENT { Protocols = 4; }`) and pointing `ExecStart=` via a systemd drop-in eliminated all 3 Ganesha 4.3 config warnings while leaving RVDK's `/etc/ganesha/ganesha.conf` strictly `[SKIP]` on Pass 2.

### 6.2 Baseline vs. Tuned NFS-Ganesha 4.3 Benchmarks (`ext4` `/srv/nfs_vault`)
Mounted from the external x86_64 load generator (`vers=4.0,proto=tcp,rsize=1048576,wsize=1048576,nconnect=4,noatime,hard`, `15s` steady-state + `3s` ramp):

| Workload (`fio libaio` / Python metadata) | Baseline RVDK Ganesha 4.3 (3 warnings) | Tuned `BlackDrive` Ganesha 4.3 (`0` warnings, `RPC_Ioq=256`, `NParts=17`, `1 MiB`, `MemoryHigh=4G`) | Key Finding vs. Baseline & vs. `BiDrive` Btrfs |
| :--- | :--- | :--- | :--- |
| **1M Seq Write (`QD=16×1`)** | 117.4 MB/s (p99 = 316.7 ms) | **117.0 MB/s (p99 = 333.5 ms)** | Full `1GbE` wire speed |
| **1M Seq Read (`QD=16×1`)** | 117.8 MB/s (p99 = 208.7 ms) | **117.7 MB/s (p99 = 160.4 ms)** | **`-23.1%` p99 tail latency** at full wire rate |
| **4K Rand Read (`QD=32×4`)** | 115.1 MB/s (28,097 IOPS, p99 = 5.80 ms) | **115.2 MB/s (28,110 IOPS, p99 = 5.67 ms)** | Saturates `1GbE` at 4K (`-2.2%` p99) |
| **4K Rand Write (`QD=32×4`)** | 109.9 MB/s (26,832 IOPS, p99 = 8.45 ms) | **110.2 MB/s (26,893 IOPS, p99 = 8.72 ms)** | **`11.2×` faster than `BiDrive` Btrfs CoW (`2,409 IOPS`)!** |
| **8K 70/30 RandRW (`QD=32×4`)** | 115.1 / 49.2 MB/s (20,046 IOPS, 164.3 MB/s agg.) | **115.0 / 49.2 MB/s (20,040 IOPS, 164.2 MB/s agg.)** | **`+38.0%` higher duplex throughput** than `BiDrive` Btrfs (`119 MB/s`) |
| **Metadata (`1,000 × 4KB`)** | 592.5 create/s · 4,627.4 stat/s · 1,846.4 unlink/s | **581.3 create/s · 4,683.9 stat/s · 1,836.8 unlink/s** | **`+10.2%` faster `stat`** than `BiDrive` (`4,250.5/s`); 0 config warnings |

**Architectural Trade-off Proven:** Hosting `/srv/nfs_vault` on single-NVMe `ext4` gives up Btrfs `zstd:1` transparent compression and LVM snapshots, and in return eliminates Btrfs CoW tree-log `fsync` serialization—unlocking **`11.2×` higher 4K synchronous NFS write IOPS (`26.9k` vs. `2.4k`)** and **`+38.0%` higher mixed 8K 70/30 NFS throughput (`164.2` vs. `119 MB/s`)**.

---

## 7. Phase 5 — `PigeonCoop` CTD Hub Saturation & Fail-Closed Auth Proof

Cross-compiled `pigeoncoop` and `pigeons` (`CGO_ENABLED=0 GOOS=linux GOARCH=riscv64 GORISCV64=rva22u64`, `12 MiB` static binary) from `CarrierPigeons` (`6c03857`) and provisioned `pigeons_ctd` with least-privilege RBAC (`ctd_ingestor`, `pigeoncare_ro`, `usr_pigeonmath`):
* **Fail-Closed Auth Verified on the Wire:** Probing TCP `:1883` with shared `edge_pigeon` credentials and an unprefixed `client_id = sim-edge-01` returned MQTT **`CONNACK rc=0x05 (Not Authorized)`**. Authenticated `pigeoneer-sim-edge-01..16` publishers committed cleanly as `ctd_ingestor`.
* **Idle Self-Observation Footprint:** **`8.1 MiB` RSS** (`8.7 MiB` peak) with `self_observe=true` (`host-os`, `net`, `coop-ingest`, `coop-statviz`).

| Config Profile & Target Rate (16 Remote Publishers, 15s) | Published Events | Committed in `telemetric_ledger` | Delivery % | `pigeoncoop` RSS |
| :--- | ---: | ---: | ---: | ---: |
| Baseline (`batch=2000, flush=100ms, q=65k, conns=24/2`) — 4,000 ev/s | 60,016 | 60,016 | **100.00%** | 24.9 MiB |
| Baseline (`batch=2000, flush=100ms, q=65k, conns=24/2`) — 8,000 ev/s | 120,016 | 120,016 | **100.00%** | 26.4 MiB |
| Baseline (`batch=2000, flush=100ms, q=65k, conns=24/2`) — 16,000 ev/s | 240,016 | 240,016 | **100.00%** | 27.0 MiB |
| Tuned (`batch=4000, flush=50ms, q=131k, conns=32/8`) — 8,000 ev/s | 120,016 | 120,016 | **100.00%** | 26.3 MiB |
| Tuned (`batch=4000, flush=50ms, q=131k, conns=32/8`) — 16,000 ev/s | 240,023 | 240,023 | **100.00%** | 28.8 MiB |
| **Tuned — 24,000 ev/s *(Zero-Drop Ceiling)*** | **360,016** | **360,016** | **100.00%** | **46.4 MiB** |
| Tuned — 32,000 ev/s *(Oversubscribed 1.33×)* | 480,016 | 410,461 | 85.51% | 132.5 MiB |
| Tuned — 40,000 ev/s *(Oversubscribed 1.67×)* | 600,012 | 424,247 | 70.71% | 131.0 MiB |
| Tuned — Unthrottled QoS-0 Flood (`189,639 ev/s`) | 2,892,297 | 134,489 | Backpressured | **39.5 MiB** |

Single-NVMe `BlackDrive` sustains **`24,000 CTD rows/sec` (`1.44 million rows/min`)** with **`100.00%`** zero-drop delivery under `46.4 MiB` RSS and safely sheds `189.6k ev/s` bursts at `39.5 MiB` RSS (`GOMEMLIMIT=512MiB`, `MemoryHigh=512M`).

---

## 8. Phase 6 — Combined "Triple-Play" Contention, Layer-4 QoS & 1 Hz Thermal/Voltage Soak

Simultaneously executed all three production workloads from the external x86_64 load generator against the single shared NVMe and `1GbE` `eth0`:
1. **VIP PostgreSQL 18.7 (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`):** `pgbench` `Scale 1000` (`~15 GB`, `c=32`, TPC-B RW).
2. **Bulk NFS-Ganesha 4.3 (`CPUWeight=30`, `IOWeight=25`, `Nice=5`, `MemoryHigh=4G`):** `fio` `1M` streaming (`QD=16`).
3. **Balanced `PigeonCoop` (`CPUWeight=100`, `IOWeight=100`, `GOMEMLIMIT=512MiB`):** `8,000 ev/s` continuous MQTT → PG18 `COPY`.

### 8.1 Two-Stage Layer-4 `tc htb + fq_codel + cls_flower` Proof

| Contention Scenario | PG18 `Scale 1000` OLTP (`c=32`) | NFS-Ganesha `1M` Stream | `PigeonCoop` (`8k ev/s`) | Proof & Physical Bottleneck |
| :--- | :--- | :--- | :--- | :--- |
| Standalone Baselines | 7,043.6 TPS (4.54 ms) | 117.7 MB/s R / 117.0 MB/s W | 8,000.8 ev/s (100.0%) | Uncontended per-service ceilings |
| **A: Duplex Triple-Play — Unshaped (`fq` only, 60s)** | 335.5 TPS (95.37 ms) | Full duplex `1GbE` saturation | 479,960 / 479,960 (100.0%, 7,785 ev/s) | 1 MiB NFS bursts induce ~90 ms bufferbloat on 80B SQL packets |
| **B: Duplex Triple-Play — `tc htb + fq_codel` (60s)** | **559.9 TPS (57.15 ms)** | **98.7 MB/s R + 99.1 MB/s W (197.8 MB/s duplex)** | **480,016 / 480,016 (100.0%, 8,000.1 ev/s)** | **`+66.9%` OLTP TPS, `-40.1%` lat**, `0` VIP drops (`299,165` VIP pkts vs. `62,170` Bulk overlimits); remaining queue sits in upstream `2.5G→1G` switch |
| **C: Egress-Only Triple-Play — `tc htb + fq_codel` (30s, NFS Read)** | **3,824.1 TPS (8.37 ms)** | **111.5 MB/s Read (`95%` line rate)** | **240,016 / 240,016 (100.0%, 8,000.2 ev/s)** | **`11.4×` OLTP TPS recovery!** Beats `BiDrive` (`3,246 TPS / 9.86 ms`) by **`+17.8%`** via `wal_compression=lz4`; `0` VIP drops across `1,132,373` pkts |

### 8.2 1 Hz Thermal, Voltage & Dual-Cluster IRQ Verification (60s Full-Duplex Soak)

| Hardware Telemetry Channel (`64` Samples @ 1 Hz) | Start (Idle) | Mean / Min | Peak (60s Soak) | Assessment |
| :--- | :--- | :--- | :--- | :--- |
| `corepvt_ultrarisc` Peak Die (max of 11 sensors) | 40.69 °C | 41.10 °C mean | **42.90 °C** | `+2.21 °C` rise; `~37 °C` thermal margin |
| `corepvt_ultrarisc` 11-Sensor Mean | — | — | **41.30 °C** | Uniform dual-cluster thermal spread |
| Single `WD_BLACK SN850X` (`nvme0n1`, `PS0` locked) | 30.85 °C | 30.85 °C min | **31.85 °C** | `+1.00 °C` rise sharing OS + PG18 + 198 MB/s NFS + Coop |
| Cluster 0 / Cluster 1 Core Voltage | — | 832 / 830 mV min | 854 / 857 mV max | Tight `~25 mV` load-line regulation (`max load1m = 4.56`) |
| `eth0` PLIC IRQ 44 Delta (`CPU 0` vs. `CPU 7`) | — | **`0` on `CPU 0`** | **`1,737,378` on `CPU 7`** | **100.0% Cluster-1 isolation verified** |

---

## 9. Phase 7 — Edition Compilation, Appliance Hygiene & Cold-Reboot Proof

All empirically proven optimizations were compiled into [`src/deeptune/brakerbox-titan-blackdrive.sh`](../../../../../src/deeptune/brakerbox-titan-blackdrive.sh) and validated end-to-end:
1. **NFSv4-Only Attack Surface Trim:** Auditing `ss -tln` caught `rpcbind` (`:111`) and `nfs-ganesha-lock` (`rpc.statd` ephemeral ports) open alongside NFSv4-only Ganesha. Masking `rpcbind.{socket,service}`, `nfs-ganesha-lock.service`, `rpc-statd-notify.service`, `cron.service`, `lm-sensors.service`, `blk-availability.service`, and `dpkg-db-backup.timer` (strictly preserving Milk-V Titan hardware units `core_temp_rpt.timer`, `serial_buad_set.service`, `stmmac_led.service`, and `fstrim.timer`) reduced external listening TCP ports to exactly **4** (`:22`, `:5432`, `:2049`, `:1883`).
2. **Pass-1 & Pass-2 Strict Idempotency:** Running `sudo brakerrak --role brakerbox --tune blackdrive --subnet <LAN_SUBNET> --no-mqtt --nfs-ganesha` converged cleanly on Pass 1 and achieved **`61 [SKIP]` markers** on Pass 2 (**`13/13 [SKIP]`** inside Stage 5F with zero mutations).
3. **Cold-Reboot Persistence (`69 s`):** Executing `sudo systemctl reboot` returned SSH-ready in **`69 s`** with:
   * **`0` failed systemd units** and **`7/7` core units `active`** (`postgresql@18-main`, `nfs-ganesha`, `pigeoncoop`, `brakerbox-titan-blackdrive-tune`, `rvdk-thp-tune`, `rvdk-titan-net-tune`, `ssh`).
   * `ext4` root mounted `rw,noatime,nodiratime,commit=60`; SN850X `APST=00000000`, `PS0=00000000`, `default_ps_max_latency_us=0`, `sched=[none]`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=256`.
   * `HugePages_Total=4428` (`HugePages_Rsvd=4142`), `huge_pages=on`, `huge_pages_status=on`, `io_method=io_uring`, `wal_compression=lz4`, `io_combine_limit=256kB`.
   * `eth0` rings `1024/1024`, `rx-usecs=31 / tx-usecs=128`, `IRQ 44 eff=7`, `rps=fe`, `bbr+fq`, `tc htb` VIP `1:10` & Bulk `1:20` active.
   * `NFS-Ganesha 4.3` running `/etc/ganesha/ganesha-blackdrive.conf` with **zero config warnings**; `PigeonCoop` actively committing self-observation rows (`214` rows post-reboot).
   * **Post-Reboot Day-1 ORT (`brakerrak ort --stage day1-post-forge`):** **`10/10 [PASS]`** (`37.16 °C` idle die floor, `29.85–30.85 °C` NVMe composite).

---

## 10. Quickstart & Reference Configuration Artifacts

### Quickstart Deployment
```bash
# 1. Provision & tune BrakerBox-Titan:BlackDrive (single-NVMe PG 18.7 io_uring + Ganesha 4.3;
#    --no-mqtt reserves TCP :1883 cleanly for PigeonCoop's embedded pure-Go MQTT broker)
sudo brakerrak --role brakerbox --tune blackdrive --subnet 192.0.2.0/24 --no-mqtt --nfs-ganesha

# 2. Verify live edition status & post-reboot Day-1 ORT
sudo brakerrak deeptune --role brakerbox --tune blackdrive status
sudo brakerrak ort --stage day1-post-forge --role brakerbox --tune data
```

### Key Compiled Artifacts (`src/deeptune/brakerbox-titan-blackdrive.sh`)
* **`/etc/sysctl.d/96-brakerbox-titan-blackdrive.conf`:** `bbr` + `fq`, `16 MiB` TCP buffers, `tcp_slow_start_after_idle = 0`, byte-bounded writeback (`64M` / `256M`), `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 131072`, and `vm.nr_hugepages = 4428`.
* **`/etc/udev/rules.d/61-brakerbox-titan-blackdrive-nvme.rules`:** `scheduler=none`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=256` (strictly last for Linux 6.12+).
* **`/etc/postgresql/18/main/conf.d/99-z-brakerbox-titan-blackdrive.conf`:** `io_method = io_uring`, `wal_compression = lz4`, `io_combine_limit = 256kB`, `io_max_combine_limit = 512kB`, `io_max_concurrency = 128`, `effective_io_concurrency = 200`, `shared_buffers = 8GB`, `huge_pages = on`, `max_connections = 250`, `max_worker_processes = 16`, `track_io_timing = on`, `jit = off`, paired with VIP cgroup QoS (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`).
* **`/etc/ganesha/ganesha-blackdrive.conf` + `95-brakerbox-titan-blackdrive.conf`:** Warning-free Ganesha 4.3 (`RPC_Ioq_ThrdMax=256`, `Minor_Versions = 0, 1, 2;`, `MDCACHE NParts=17 / 100000`, `1 MiB` MaxRead/MaxWrite, yield `CPUWeight=30`, `IOWeight=25`, `MemoryHigh=4G`).
* **`/etc/systemd/system/brakerbox-titan-blackdrive-tune.service`:** Boot-persistent SN850X `APST=0 / PS0`, `ext4` `noatime,nodiratime,commit=60`, `st_gmac` `1024` rings / `rx-usecs=31` / `IRQ 7` / `RPS=fe`, and Layer-4 `tc htb + fq_codel + cls_flower` egress QoS.

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
