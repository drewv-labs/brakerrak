<div align="center">

# BrakerBox-RV2:BlackDrive — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Systems Methodology, Ablation Proofs & Root-Cause Postmortems on Orange Pi RV2 (SpacemiT K1 / Ky X1)*

> The initial BrakerBox-RV2:BlackDrive build was tuned & tested by Google Gemini 4 Neon ExtraHigh agent via Antigravity CLI. Agent had full access to the bare-metal Orange Pi RV2 test node & external x86_64 MuleBox load generator to execute synthetic loads and cold-reboot verification.

</div>

---

## 1. Document Purpose & Experimental Method

This engineering log accompanies [build.md](./build.md) as a complete, reproducible record of **how** and **why** `BrakerBox-RV2:BlackDrive` was provisioned, profiled, broken, diagnosed, tuned, and validated on bare-metal `riscv64` silicon (`Orange Pi RV2`, `SpacemiT K1 / Ky X1`, `Linux 6.6.63-ky`, `8GB` LPDDR4X, microSD OS + `1TB WD_BLACK SN7100` PCIe Gen2 ×2 NVMe, with secondary Hailo-8L M.2 strictly inactive).

Every optimization compiled into [`src/deeptune/brakerbox-rv2-blackdrive.sh`](../../../../../src/deeptune/brakerbox-rv2-blackdrive.sh) followed the **Bare-Metal SRE Tuning Loop**:

```mermaid
flowchart LR
    A["1. Quiescent Baseline & Silicon Discovery"] --> B["2. Isolate Single Subsystem"]
    B --> C["3. Hypothesize Bottleneck from Counters"]
    C --> D["4. Apply Targeted Tuning & Persist"]
    D --> E["5. Re-Measure Under Identical Protocol"]
    E -->|Improved| F["6. Lock Config & Cold-Reboot Verify"]
    E -->|Regressed / Neutral| G["Revert & Re-Diagnose Root Cause"]
    G --> C
```

### Core Experimental Invariants
1. **Before/After Parity:** Every major subsystem—raw NVMe `512e` vs. `4Kn` vs. `XFS`, `x1_emac` `GRO` & Cluster-1 IRQ/RPS (`G1–G4`), PostgreSQL `io_combine_limit`, 72-pass `io_method`, and `wal_compression` (`zstd` vs. `lz4` vs. `off`), NFS-Ganesha `6.5` V1 vs. V2 + Btrfs `zstd:3` vs. `zstd:1`, `PigeonCoop` batching, and Layer-4 `tc htb + fq_codel` QoS—was benchmarked under matching parameters.
2. **Cold-Cache Determinism:** Every PostgreSQL 18.7 `io_method` pass executed a full `systemctl stop postgresql` → `sync && echo 3 > /proc/sys/vm/drop_caches` → `systemctl start postgresql` → `pg_stat_reset()` + `pg_stat_reset_shared('io')` barrier across `N = 3` randomized iterations (`seed = 20261219`), aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`).
3. **External Load Generation:** All network (`iperf3`), OLTP (`pgbench`), NFSv4 (`fio` + metadata), `PigeonCoop` MQTT firehose, and simultaneous Triple-Play contention tests were driven from a physically separate x86_64 `MuleBox` load generator (`Intel Core i9-9900K`, 8C/16T, `32GB` DDR4, `2.5GbE` NIC) over a switched LAN so client generation never stole cycles or cache from the RV2.
4. **Cold-Reboot & Idempotency Proof:** No tune was accepted until `sudo brakerrak --role brakerbox --tune blackdrive` passed Pass-1 + Pass-2 convergence, standalone `15/15 [SKIP]` idempotency, and a full `39 s` cold reboot (`sudo systemctl reboot`) with post-reboot Day-1 ORT verification.

---

## 2. Phase 0 — Silicon Reconnaissance & Hardware Provenance

Before modifying any parameter, we audited `/proc/device-tree/model`, `/proc/cpuinfo`, `/sys/devices/system/cpu/cpu*/cache`, `lspci -nnvv`, `nvme id-ctrl / id-ns`, `/proc/iomem`, `/proc/interrupts`, `/boot/config-*`, and `perf stat` hardware PMU support.

### 2.1 Microarchitecture, Cache & Physical Memory Map (`SpacemiT K1 / Ky X1`)
Inspecting the live topology revealed four hardware constraints that drive every tuning decision on RV2 (and explain why copying `Milk-V Titan` defaults blindly causes regressions):

| Topology Attribute | Verified Hardware Value | Systems Tuning Implication |
| :--- | :--- | :--- |
| **CPU Harts & Clusters** | 8× SpacemiT `X60` (2-wide In-Order @ `1.6 GHz` max, single `cpufreq` `policy0`), Cluster 0 = `cpu0–3`, Cluster 1 = `cpu4–7` | Lock `performance` governor; size PG parallel gather workers to `4` (1 cluster); separate NVMe MSI (`CPU 0`) and NIC IRQ/RPS (`CPU 7` + `CPUs 4–6`) across clusters |
| **Cache Hierarchy** | `32 KB` L1I + `32 KB` L1D per hart; `512 KB` 16-way L2 per 4-hart cluster (`1 MB` total L2); **NO L3 / SLC** | `28×` smaller shared cache than `Milk-V Titan` (`28 MB`): over-spawning threads (e.g. Ganesha `RPC_Ioq_ThrdMax=256`) or cross-cluster RPS (`0x7e`) thrashes `512 KB` L2 immediately |
| **Physical RAM Split** | `7.65 GiB` usable (`8,024,488 kB`): `2 GiB DMA32` (`0x0000_0000–0x7FFF_FFFF`) + 2 GiB MMIO hole + `6 GiB Normal` (`0x1_0000_0000–0x2_7FFF_FFFF`) | Any 32-bit DMA peripheral (`x1_emac`) referencing `Zone Normal > 4 GiB` triggers `swiotlb` bounce-buffer `memcpy` (`swiotlb=65536` on kernel cmdline) |
| **MMU & PMU (`Sscofpmf`)** | `Sv39` (`64kB / 2MB / 1GB` HugePages); `linux-perf 6.12.122` via `riscv-pmu-sbi` | Native hardware `cycles`, `instructions`, `L1-dcache-loads/misses`, `dTLB-load-misses`, `branches/misses` ALL count cleanly (`LLC-*` reports `<not counted>` since no L3 exists). Use `perf record -e cpu-clock` for flamegraph/symbol sampling (`cycles` overflow sampling records 0 events on `6.6.63-ky`) |
| **Networking Kernel Caps** | `6.6.63-ky`: `# CONFIG_TCP_CONG_BBR is not set` (`cubic`/`reno` only); `sch_htb`, `sch_fq_codel`, `cls_flower` available as modules; `x1_emac` has `rx/tx-checksumming: off [fixed]` and no `ethtool -g/-c` | Do not configure `tcp_bbr` or depend on `ethtool -G/-C`; use `cubic` + `fq_codel`, `ethtool -K end0 gro off`, and `tc htb + fq_codel + cls_flower` |
| **Secondary M.2 Slot** | `pcie@ca800000` (`0002:00:00.0`, Hailo-8L slot): `Phy link never came up` (`DLActive-`); stale `/etc/modules-load.d/rvdk-hailo.conf` & `51-hailo-udev.rules` present from earlier lab runs | Edition script must purge stale Hailo autoload/udev files, enforce `blacklist` + `install /bin/false`, and unbind any `0x1e60` PCI function |

### 2.2 PCIe Bus & NVMe Controller Capabilities (`WD_BLACK SN7100 1TB`)
* **`0001:00:00.0` (`pcie@ca400000`, `LnkSta 5.0 GT/s ×2`):** Houses `/dev/nvme0n1` (`WD_BLACK SN7100 1TB`, `15b7:5045`, FW `7615M0WD`), DRAM-less with **`64 MiB` Host Memory Buffer (HMB)** active in LPDDR4X.
* **Controller Parameters:** `MDTS = 7` (`512 KiB` max single NVMe transfer, anchoring `io_max_combine_limit = 512kB`), PCIe `MaxPayload 128B` / `MaxReadReq 512B`, practical Gen2 ×2 payload cap **`~834 MB/s`**.
* **Namespace LBA Formats (`nvme id-ns /dev/nvme0n1`):**
  * `lbaf 0`: `ms:0  lbads:9  rp:0x2` (`512B` emulated, *Good*)
  * `lbaf 1`: `ms:0  lbads:12 rp:0x1` (**`4096B` native `4Kn`**, *Better*)

### 2.3 Day-0 ORT Baseline (`5/6 PASS`, `1 WARN`)
Pre-tuning Day-0 ORT passed `ORT-01` (8 harts), `ORT-02` (`8,024,488 kB`), `ORT-03` (`5.0 GT/s ×2`), `ORT-04` (`end0` UP), and `ORT-05` (`37.0 °C` floor; `35.0/35.1 °C` mean @ `1600 MHz`), while flagging **`ORT-06_KERNEL_BUS_HEALTH = 21`** from `x1_qspi_supports_op: addr.val:16711680 greater than the map size` during `mtdblock5` scans—diagnosed and mitigated in Phase 7.

---

## 3. Phase 1 — Storage Layer: `512e` vs. `4Kn`, Queue Ablation & XFS Unwritten-Extent Postmortem

### 3.1 Raw `512e` vs. Raw `4Kn` vs. Mounted `4Kn` XFS (`fio`, `O_DIRECT`)
After pre-conditioning `/dev/nvme0n1` (`32 GiB` writes), we ran an identical 8-workload `fio` suite (`size=32G`, `direct=1`, `numjobs=4`, `15s` + `3s` ramp) in factory `512e`, formatted native `4Kn` (`nvme format /dev/nvme0n1 --lbaf=1 --force`), re-ran the identical suite, and then ablated mounted `4Kn` XFS queue parameters (`rq_affinity=1, ra=512K` stock vs. `rq_affinity=2, ra=256K, add_random=0, scheduler=none` tuned):

| Workload (`bs`, engine, `QD×jobs`) | Raw `512e` | Raw `4Kn` | Mounted `4Kn` XFS (Stock Queue) | Mounted `4Kn` XFS (Tuned `rq_affinity=2, ra=256K`) | Key Finding |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **4K Rand Read (`io_uring`, `64×4`)** | 823.5 MB/s (201,041 IOPS, p99 3.23 ms) | **823.7 MB/s (201,072 IOPS, p99 3.19 ms)** | — | — | **4.39×** over `psync` (`45.8k IOPS`) |
| **4K Rand Write (`io_uring`, `64×4`)** | 770.1 MB/s (187,997 IOPS, p99 2.11 ms) | **775.2 MB/s (189,238 IOPS, p99 2.11 ms)** | — | — | Gen2 ×2 + HMB SLC saturation |
| **8K Rand Read (`io_uring`, `64×4`)** | 728.4 MB/s (88,899 IOPS, p99 5.28 ms) | 723.2 MB/s (88,265 IOPS, p99 5.21 ms) | 832.2 MB/s (101,572 IOPS, p99 8.36 ms) | **829.2 MB/s (101,208 IOPS, p99 8.98 ms)** | Saturates PCIe Gen2 ×2 at 8KB |
| **8K Rand Write (`io_uring`, `64×4`)** | 808.0 MB/s (98,610 IOPS, p99 3.95 ms) | **807.5 MB/s (98,558 IOPS, p99 3.36 ms)** | 746.9 MB/s (91,152 IOPS, p99 4.29 ms) | **751.8 MB/s (91,755 IOPS, p99 4.05 ms)** | **`-14.9%` raw p99 in `4Kn`**; **`-5.7%` XFS p99** via `rq_affinity=2` (`93.1%` of raw!) |
| **8K 70/30 RandRW (`io_uring`, `64×4`)** | 416.8/179.2 MB/s (72,742 IOPS) | 415.6/178.8 MB/s (72,543 IOPS) | 368.5/158.2 MB/s (64,271 IOPS, p99 13.04/6.72 ms) | **363.7/156.2 MB/s (63,441 IOPS, p99 12.26/7.57 ms)** | **`-6.0%` read p99** via `rq_affinity=2` |
| **128K Seq Read (`io_uring`, `32×4`)** | 834.0 MB/s (6,355 IOPS, p99 23.20 ms) | 834.0 MB/s (6,355 IOPS, p99 23.46 ms) | 833.6 MB/s (p99 23.20 ms) | **833.7 MB/s (p99 23.20 ms)** | **`99.96%`** of raw wire ceiling |
| **128K Seq Write (`io_uring`, `32×4`)** | 822.2 MB/s (6,265 IOPS, p99 20.32 ms) | 821.8 MB/s (6,261 IOPS, p99 20.32 ms) | 819.1 MB/s (p99 22.94 ms) | **819.9 MB/s (p99 22.15 ms)** | **`99.8%`** of raw, **`-3.4%` p99** |

### 3.2 Root-Cause Postmortem #1 — The XFS Unwritten-Extent Trap (`18.7×` IOPS Collapse)
* **Symptom:** Running `fio` `8K randwrite` (`numjobs=4`, `iodepth=64`) on `4 × 1 GiB` files allocated with `--fallocate=posix` collapsed from **`98,558 IOPS` (`807.5 MB/s`)** on raw `4Kn` NVMe down to **`4,917 IOPS` (`40.4 MB/s`, `p99 = 105.38 ms`)** on mounted `4Kn` XFS!
* **Root Cause:** `fallocate(2)` creates unwritten XFS extents (`XFS_EXT_UNWRITTEN`). Each random 8KB `O_DIRECT` write triggers `xfs_iomap_write_unwritten()`, splitting the single extent in the inode B-tree and committing a synchronous XFS journal log transaction.
* **Verification:** Pre-writing the `4 × 1 GiB` files sequentially (`bs=1M`) to convert extents to written state—mirroring real PostgreSQL heap segments and recycled 16 MiB WAL files—immediately restored `8K randwrite` to **`91,755 IOPS` (`751.8 MB/s`, `p99 = 4.05 ms`) — an `18.7×` recovery (`93.1%` of raw NVMe)**.

---

## 4. Phase 2 — Network (`x1_emac`): Root-Cause Postmortem #2 (`SWIOTLB` + `GRO` `do_csum`)

### 4.1 The Anomaly: Why Did `1GbE` Drop From `940 Mbps` to `652 Mbps` After Starting PostgreSQL?
Before provisioning PostgreSQL 18.7, `iperf3` into `end0` (`1GbE`) hit **`940 Mbps` TX / `941 Mbps` RX** (`0.198 ms` ping RTT). Immediately after forging PostgreSQL 18.7 (which locked `2.28 GiB` of `Sv39` HugePages, shifting subsequent network `sk_buff` allocations into `Zone Normal > 4 GiB`), inbound 1-stream TCP throughput collapsed to **`652–728 Mbps`**, and 4-stream bidirectional inbound RX cratered to **`157–194 Mbps`**!

### 4.2 Kernel-Level Diagnosis (`perf record -e cpu-clock` + `/sys/kernel/debug/swiotlb`)
Instead of guessing, we profiled `end0` live under `iperf3` load using `perf record -e cpu-clock -a` resolved against `/proc/kallsyms`, alongside `/sys/kernel/debug/swiotlb`:
1. **`swiotlb` Bounce Tax (33.9% of NAPI CPU):** `/sys/kernel/debug/swiotlb` showed **`io_tlb_used = 804–896` (`hiwater = 1,996`)**. Because `SpacemiT K1` splits RAM into `2 GiB DMA32 + 6 GiB Normal` and `x1_emac` has a 32-bit DMA mask, every packet allocated above `4 GiB` traverses `emac_alloc_rx_desc_buffers -> dma_map_page_attrs -> swiotlb_tbl_map_single -> memcpy` (`33.9%` CPU + `8.2%` `_raw_spin_unlock_irqrestore`).
2. **`GRO=on` Software Checksum NAPI Bottleneck (`100.0% %soft` on 1 Core):** `x1_emac` lacks hardware checksum offload (`rx-checksumming: off [fixed]`, `tx-checksumming: off [fixed]`). With Linux's default `GRO=on`, `napi_gro_receive -> tcp4_gro_receive -> __skb_gro_checksum_complete -> do_csum` executes **inside the single NAPI polling core BEFORE RPS can hash packets out to sibling cores**! Combining `swiotlb` `memcpy` + `do_csum` pegged the single NAPI hart at `100.0% %soft` at only `652–728 Mbps`.

### 4.3 Controlled 4-Way `GRO=off` & Dual-Cluster Locality Ablation (`G1`–`G4`)
Disabling `GRO` (`ethtool -K end0 gro off`) lets NAPI hand raw frames straight to RPS so `do_csum` runs in parallel across sibling cores. We then ablated four cluster-placement matrices:

| Profile | 1-Stream TX | 1-Stream RX | 4-Stream TX | 4-Stream Bidir (In / Out / Agg.) | Retrans (Bidir In) | Locality Verdict |
| :--- | ---: | ---: | ---: | :--- | ---: | :--- |
| `GRO=on, IRQ=7, RPS=00` | 663 Mbps | 941 Mbps | 647 Mbps | 157 / 724 (881 Mbps) | — | Single NAPI core pegged by `do_csum + swiotlb` |
| `GRO=on, IRQ=1, RPS=0e` *(RVDK stock)* | 728 Mbps | 941 Mbps | 709 Mbps | 194 / 719 (913 Mbps) | — | `GRO` blocks RPS fanout; Cluster 0 collides with NVMe |
| `G1`: `GRO=off, IRQ=7, RPS=70, RFS=0` | **872 Mbps** | **941 Mbps** | 807 Mbps | 303 / 821 (1,124 Mbps) | — | `+31.5%` 1-stream TX; `0.162 ms` mean ping RTT |
| **`G2`: `GRO=off, IRQ=7, RPS=70, RFS=32768`** | **836–872 Mbps** | **941 Mbps** | **820 Mbps** | **316 / 833 (1,149 Mbps)** | **91** | **Winner:** `+101%` bidir RX vs. `GRO=on`, `84×` fewer retransmits than `G3`! |
| `G3`: `GRO=off, IRQ=7, RPS=7e, RFS=32768` | 828 Mbps | 941 Mbps | 831 Mbps | 328 / 827 (1,155 Mbps) | 7,637 | Cross-cluster `L2_1 ↔ L2_0` bounce explodes retransmits (`34,705` on 1-stream TX) |
| `G4`: `GRO=off, IRQ=1, RPS=0c, RFS=0` | 790 Mbps | 941 Mbps | 793 Mbps | 306 / 818 (1,124 Mbps) | — | Shares `512 KB L2_0` with `CPU 0` NVMe MSI |

**Architectural Proof:** Restricting RPS to **`0x70` (`CPUs 4,5,6`)** alongside `end0` IRQ on **`CPU 7`** keeps every `sk_buff` inside Cluster 1's shared `512 KB L2_1`, cutting bidirectional TCP retransmits **`84×` (`7,637 → 91`)** compared to cross-cluster `0x7e` while leaving Cluster 0 (`512 KB L2_0`) completely untouched for `CPU 0` NVMe MSI completions.

---

## 5. Phase 3 — PostgreSQL 18.7 `io_uring`, Hardware PMU Decode & `wal_compression` Postmortem

### 5.1 Native Build, `Sv39` HugePages & `io_combine_limit` Ablation
`BrakerRak` compiled verified PGDG **PostgreSQL `18.7-1.pgdg+5`** natively on `devbox-rv2` (`GCC 14.2.0`, `-O3 -pipe -march=rv64gcv_zba_zbb_zbc_zbs -mabi=lp64d`, linked against `liburing.so.2`, `libzstd.so.1`, `liblz4.so.1`; `113m 15s` initial build, cached in `/var/lib/rvdk/pgdg-riscv64/debs/`).
* **Exact `Sv39` HugePages:** Querying `postgres -C shared_memory_size_in_huge_pages` yielded **`1,117`** × 2MB pages; reserving **`vm.nr_hugepages = 1167`** (`+50` pages = `2.28 GiB`, preserving `vm.hugetlb_shm_group`) locked `huge_pages = on` (`huge_pages_status = on`).
* **`io_combine_limit` Ablation (`50M` rows, cold cache, `io_uring`, `eic=64`):**
  * `128kB` (PG 18 default): Seq `26,562.72 ms` | Bitmap `30,463.83 ms`
  * **`256kB` (Selected):** Seq **`25,823.18 ms` (`-2.8%`)** | Bitmap **`30,153.46 ms` (`-1.0%`, fastest bitmap)**
  * `512kB` (`SN7100 MDTS=7` cap): Seq **`25,358.29 ms` (`-4.5%`)** | Bitmap `30,548.91 ms` (mild random over-fetch)

### 5.2 72-Pass Cold-Cache Showdown (`N = 3`, `seed = 20261219`) & Hardware PMU Decode
After seeding `50,000,000` LOGGED rows (`11 GB`, `1,351,354` pages) in `12m 21s` (`132.3k rows/s` insert, `213.7k keys/s` B-Tree build), we paused `pigeoncoop` for strict isolation and ran 60 buffered passes + 12 `debug_io_direct = 'data'` passes:

| Workload | `io_method` & Mode | EIC | P50 Exec (ms) | Stddev | NVMe MiB/s | I/O Wait (ms) | IPC | Ctx Sw | L1d Misses | dTLB Misses | Speedup |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Bitmap (`991k` blks) | `sync` (blocking) | 0 | 53,060.78 | 146.8 | 173.6 | 34,548.2 | 0.28 | 260,721 | 269.7M | 270.0M | 1.00× |
| Bitmap (`991k` blks) | `sync` (`fadvise`) | 64 | 53,635.82 | 545.3 | 142.5 | 14,415.2 | 0.29 | 28,465 | 313.2M | 326.3M | 0.99× |
| Bitmap (`991k` blks) | **`worker (6)`** | 64 | **24,015.96** | 131.9 | **313.5** | **1,532.5** | 0.24 | 724,407 | 383.3M | 354.2M | **2.21×** |
| Bitmap (`991k` blks) | **`io_uring` (buf)** | 64 | **30,468.48** | **51.8** | 270.5 | 5,329.9 | 0.27 | 777,989 | 364.6M | 353.7M | **1.74×** |
| Bitmap (`991k` blks) | `io_uring + O_DIRECT` | 64 | 40,081.23 | 530.8 | 189.9 | 5,462.7 | 0.28 | **24,988** | **250.5M** | **291.6M** | 1.32× |
| Seq (`1.35M` blks) | `sync` | 0 | 29,223.86 | 565.2 | 352.9 | 25,476.0 | 0.43 | 23,136 | 361.9M | 2.44B | 1.00× |
| Seq (`1.35M` blks) | **`worker (6)`** | 32 | **25,418.82** | 610.1 | **404.3** | **541.8** | 0.40 | 115,165 | — | — | **1.15×** |
| Seq (`1.35M` blks) | **`io_uring` (buf)** | 32 | **26,058.84** | 324.0 | 394.5 | 6,505.5 | 0.43 | 93,885 | — | — | **1.12×** |
| Seq (`1.35M` blks) | `io_uring` (buf) | 64 | 26,578.28 | 297.3 | 387.1 | 6,314.3 | 0.42 | 96,294 | — | — | 1.10× |
| Seq (`1.35M` blks) | `io_uring + O_DIRECT` | 64 | 26,705.92 | **103.7** | 385.4 | 6,249.2 | **0.47** | **15,293** | — | — | 1.09× |

**Why RV2 (`X60` + `SN7100`) Outpaces `BrakerBox-P550` on Cold Bitmap Scans:** On `sync (eic=64)`, `posix_fadvise()` yields **`0.99×`** (zero speedup!) on RV2 because `X60` lacks OoO speculation to hide blocking page-cache faults; true asynchronous dispatch (`io_uring` `1.74×` at `σ=51.8 ms`, `worker` `2.21×`) unlocks `SN7100` queue depth and beats `BrakerBox-P550` (`30.47 s` vs. `35.01 s` in `io_uring`; `24.02 s` vs. `28.53 s` in `worker`). Hardware PMU counters confirm `O_DIRECT` cuts bitmap context switches **`-96.8%`**, L1d misses **`-31.3%`**, and dTLB misses **`-17.5%`**, and lifts Seq Scan IPC **`+11.9%`** (`0.42 → 0.47`).

### 5.3 Root-Cause Postmortem #3 — `wal_compression = zstd` vs. `lz4` on In-Order `X60`
On `4-wide OoO` `Milk-V Titan`, `wal_compression = zstd` incurs negligible CPU cost. On `2-wide in-order` `SpacemiT X60`, compressing 8KB Full-Page Images (FPIs) immediately after a checkpoint with `zstd` burned measurable CPU cycles per commit. Ablating `pgbench` Scale 100 RW (`c=32`, 30s, immediately post-`CHECKPOINT`):
* `wal_compression = zstd`: `1,087.5 TPS` (`29.425 ms`)
* **`wal_compression = lz4` [Selected]: `1,224.3 TPS` (`26.137 ms`) — `+12.6%` TPS & `-11.2%` latency** while retaining WAL compression for DRAM-less NAND endurance.
* `wal_compression = off`: `1,259.0 TPS` (`25.417 ms`) — only `+2.8%` above `lz4` at the cost of full uncompressed FPI write amplification.

Remote `pgbench -M prepared` scaling with `wal_compression = lz4` then confirmed **`94.3%` write retention** when jumping from in-memory `Scale 100` (`~1.5 GB`, peak `1,287.8 TPS` RW / `9,465.4 TPS` RO) to **`3.75×` `shared_buffers` `Scale 500` (`~7.5 GB`, peak `1,214.0 TPS` RW / `6,360.4 TPS` RO)**.

---

## 6. Phase 4 — NFS-Ganesha `6.5` Tuning, V1→V2 Ablation & Linux `7.0` Protocol Postmortem

### 6.1 Root-Cause Postmortem #4A — Linux `7.0` `OP_GET_DIR_DELEGATION` ↔ Ganesha `6.5` `NFS4ERR_OP_ILLEGAL`
During initial NFSv4.2 benchmarking from the x86_64 `MuleBox` (running Ubuntu HWE **`Linux 7.0.0-44-generic`**), `fio --directory` and `ls` intermittently failed with **`Remote I/O error` (`-EREMOTEIO`)**—even after dropping from `nconnect=4` to `nconnect=1` (`19/20` ok, `1/20` fail).
* **Diagnosis:** Enabling `NFS_V4 = DEBUG` in Ganesha `6.5` captured the exact smoking gun on the wire:
  ```text
  complete_op :NFS4 :DEBUG :Status of OP_GET_DIR_DELEGATION in position 2 = NFS4ERR_OP_ILLEGAL
  complete_nfs4_compound :NFS4 :DEBUG :End status = NFS4ERR_OP_ILLEGAL lastindex = 3
  ```
  Linux `7.0` defaults `/sys/module/nfsv4/parameters/directory_delegations = Y` and emits RFC 8881 `OP_GET_DIR_DELEGATION` on `vers=4.1/4.2` mounts. Debian Trixie's `NFS-Ganesha 6.5` does not implement `OP_GET_DIR_DELEGATION`, and instead of returning `NFS4ERR_NOTSUPP`, it returns `NFS4ERR_OP_ILLEGAL`, which Linux translates straight into `-EREMOTEIO`!
* **Fix:** Explicitly configured **`NFSV4 { Graceless = true; Minor_Versions = 0, 1, 2; }`** (unlike `Titan:BiDrive`'s `1, 2` which would block `4.0`). Mounting with `vers=4.0,rsize=1048576,wsize=1048576,nconnect=4` produced **`100/100` zero errors** at full `112.2 MiB/s` wire speed, while Linux `<= 6.17` clients continue negotiating `vers=4.2` seamlessly.

### 6.2 Root-Cause Postmortem #4B — Ganesha `6.5` `Chunks_LWMark` Abort & V1 (`MemoryHigh=1G` / `256` Threads) vs. V2 Recovery
1. **Ganesha `6.5` vs. `4.3` Breaking Change:** Unlike Ganesha `4.3` (which removed `Chunks_LWMark`), Ganesha `6.5` enforces `Chunks_LWMark` with default **`1000`**! Setting `Chunks_HWMark = 512` without lowering `Chunks_LWMark` triggered `mdcache_param_commit :CONFIG :CRIT :Chunks_LWMark (1000) is larger than Chunks_HWMark (512)` and a fatal startup abort. Setting `Chunks_HWMark = 1024; Chunks_LWMark = 256;` plus removing deprecated `Nb_Worker` and adding `Protocols = 4;` inside `CLIENT` yielded **zero config warnings**.
2. **Baseline (`zstd:3`, unbounded RAM) → V1 (`zstd:1`, `RPC_Ioq=256`, `MemoryHigh=1G`) → V2 (`zstd:1`, `RPC_Ioq=64`, `MemoryHigh=2G`):**
   * **Stock `zstd:3` Trap:** While incompressible 1M writes bypassed Btrfs compression at `111.4 MiB/s`, **50%-compressible 1M writes (`seq_write_1m_comp50`) collapsed `5.7×` to `19.6 MiB/s` (`p99 = 935.3 ms`)** on in-order `X60`—and unbounded Ganesha ballooned to **`2.4 GiB` RAM** on an 8GB board!
   * **V1 Catch:** Switching to `zstd:1` immediately catapulted compressible writes **`2.92×` (`19.6 → 57.2 MiB/s`)**, **BUT** `MemoryHigh=1G` hit cgroup `memory.high` write throttling during 1 GiB incompressible streams (`111.4 → 77.4 MiB/s`, `p99 438 → 1,653 ms`), and `RPC_Ioq_ThrdMax = 256` spawned **161 threads** that thrashed `X60`'s `512 KB` L2 caches (`4K rand read` dropped `13,148 → 11,278 IOPS`).
   * **V2 Convergence (`RPC_Ioq_ThrdMax = 64` [74 tasks], `MemoryHigh=2G`, `zstd:1`):** Preserved the **`2.85×` compressible speedup (`55.9 MiB/s`, `-42.8%` p99)**, recovered incompressible 1M writes **`+34.1%`** (`103.8 MiB/s`, `-70%` p99 vs. V1), recovered 4K rand read **`+16.2%`** (`13,102 IOPS`, `p99 15.79 ms`), improved mixed 8K 70/30 write p99 **`-29.2%` (`194.0 → 137.4 ms`)**, and bounded Ganesha cleanly at `2G` peak (`216 MiB` steady-state).

---

## 7. Phase 5 — `PigeonCoop` CTD Hub Deployment & Saturation Proof

Cross-compiled `pigeoncoop` and `pigeons` (`CGO_ENABLED=0 GOOS=linux GOARCH=riscv64 GORISCV64=rva22u64`, `12 MiB` static binary) from `CarrierPigeons` (`1211dab`):
* **Fail-Closed Auth Verified on the Wire:** Connecting with `edge_pigeon` and non-`pigeoneer-` `client_id = sim-edge-01` returned raw MQTT **`CONNACK 20020005` (`return_code = 0x05 Not Authorized`)**. Authenticated `pigeoneer-sim-edge-01..16` clients published cleanly into `pigeons_ctd.telemetric_ledger` as least-privilege `ctd_ingestor`.
* **Tuning Impact (`batch=2000, flush=100ms, q=65k` → `batch=4000, flush=50ms, q=131k, min_conns=4, GOMEMLIMIT=256MiB`):**
  * Idle footprint with `self_observe=true` (`host-os`, `net`, `coop-ingest`): **`7.9 MiB` RSS** (`8.8 MiB` peak).
  * Sustained real-time `pgx.CopyFrom` ceiling on `X60`: **`~7,500 rows/s`** (`450k rows/min`); 15s burst zero-drop ceiling: **`10,000 ev/s`** (`149,984/149,984` committed, `100.00%`, `53.5 MiB` RSS).
  * Under oversubscription (`12,000 ev/s`), tuned batching raised sustained commit throughput **`+5.7%` (`7,059.8 → 7,459.8 rows/s`)**, and under an unthrottled **`43,923 ev/s`** QoS-0 flood (`701,120` events in `15.96 s`), `PigeonCoop` shed excess frames cleanly at **`63.2 MiB` peak cgroup memory** (zero OOM).

---

## 8. Phase 6 — Combined "Triple-Play" Contention: Dual-Regime Physics & Layer-4 QoS Proof

### 8.1 Root-Cause Postmortem #5 — Separating CPU Saturation From 1GbE Egress Bufferbloat on In-Order Silicon
Running all three services simultaneously revealed a critical architectural distinction between `Milk-V Titan` (`4-wide OoO`, `load1m = 5.98`) and `Orange Pi RV2` (`2-wide In-Order`):
1. **Extreme Saturation Regime (`c=32` PG18 S500 + `4k ev/s` Coop + Duplex `1M` NFS, 60s):** Pushed RV2 to **`load1m = 34.46–37.67`** (`4.7×` oversubscribed across 8 in-order cores, with `x1_emac` `swiotlb + do_csum` consuming ~2–3 harts). Even with `tc htb + fq_codel` delivering **`0` VIP drops** across `349,396` VIP packets (`ldelay 5 µs`) vs. `44,522` Bulk overlimits, PG18 remained CPU-bound around `405.9–426.7 TPS` (`75–79 ms`).
2. **Realistic Edge Production Regime (`c=16` PG18 S500 + `2k ev/s` Coop + `1M` NFS Read, 30s):** Dropping extreme CPU oversubscription exposed pure 1GbE egress queueing—and proved Layer-4 `tc htb + fq_codel + cls_flower` immediately:
   * **Unshaped (`fq_codel` only):** PG18 OLTP **`329.1 TPS` (`48.61 ms`)** | NFS Read `111.5 MiB/s` | `PigeonCoop` `60,000/60,000` (`100.0%`).
   * **Shaped (`tc htb + fq_codel + cls_flower`):** PG18 OLTP **`437.1 TPS` (`36.61 ms`) — `+32.8%` higher TPS & `-24.7%` lower latency**, while NFS Read held **`108.9 MiB/s` (`97.1%` wire rate)** and `PigeonCoop` held **`60,000/60,000` (`100.0%`)**!

### 8.2 1 Hz Thermal & Dual-Cluster IRQ Verification (60s Full Duplex Soak)

| Telemetry Channel | Start (Idle) | Mean / Range | Peak (60s Soak) | Assessment |
| :--- | :--- | :--- | :--- | :--- |
| `cluster0_thermal` (`tz0`) | 39.0 °C | 49.1 °C mean | 52.0 °C (56.0 °C unshaped) | ~28–33 °C margin below throttling |
| `cluster1_thermal` (`tz1`) | 39.0 °C | 50.1 °C mean | 54.0 °C (57.0 °C unshaped) | Uniform dual-cluster thermal spread |
| `WD_BLACK SN7100` SMART Composite / Sensor 1 | 25 °C / 31 °C | 25–26 °C / 31–32 °C | 26 °C / 32 °C | `+1 °C` delta under sustained PG18 + NFS I/O |
| `end0` PLIC IRQ 87 (`CPU 0` vs. `CPU 7`) | — | **0 on `CPU 0`** | **499,751 on `CPU 7`** | **100.0% Cluster-1 isolation verified** |
| `nvme0q0..q8` PCIe MSI (`CPU 0` vs. `CPU 7`) | — | **0 on `CPU 7`** | **102,972 on `CPU 0`** | **100.0% Cluster-0 isolation verified** |

> [!WARNING]
> **CPU Cooling Engineering Note:** Even with passive/stock heatsinking holding `34–38 °C` at idle, the `Orange Pi RV2` (`SpacemiT K1 / Ky X1`) likes to run on the warmer side under sustained all-core saturation (`56–57 °C` in 60s Triple-Play, rising higher during multi-minute native builds or `zstd -19` image compression—noticeably hotter than `Milk-V Titan`'s `42.5 °C` soak ceiling). Before enclosing an RV2 into a 24/7 production rack or field housing, evaluate a better CPU cooling solution (higher-mass finned heatsink + active 5V fan airflow across the Ky X1 die and M.2 slot).

---

## 9. Phase 7 — Edition Compilation, Cold-Reboot Verification & Final Postmortems

### 9.1 Root-Cause Postmortem #6 — Systemd Ordering Race, Edition Plumbing & QSPI `mtdblock5` Errors
1. **BrakerRak CLI Edition Plumbing Fix:** Initial `sudo brakerrak --role brakerbox --tune blackdrive` rejected `blackdrive` in `forge.sh`, `verify-convergence.sh`, and `ort-snapshot.sh` because pre-validation called `brak_normalize_tune` exclusively, and `lib-common.sh` omitted `BRAKERRAK_EDITION` from `BRAKERRAK_NODE_ENV_KEYS` (silently dropping the persisted edition on Pass 2). Fixed across all four scripts (`140/140` unit tests passing).
2. **Preventing Boot-Time IRQ Clobber:** Inspecting RVDK's `spacemit-k1-irq-affinity.service` revealed `After=network-online.target multi-user.target`—meaning RVDK's generic `IRQ=1 / RPS=0e` script could run *after* a normal `multi-user.target` service and silently overwrite our Cluster-1 `G2` layout! Ordering `brakerbox-rv2-net-tune.service` strictly **`After=network-online.target multi-user.target spacemit-k1-irq-affinity.service`** guaranteed `GRO=off`, `IRQ=7`, `RPS=70`, `RFS=32768`, and `tc htb + fq_codel` survived cold boot on the very first attempt.
3. **LVM QSPI `mtdblock5` Map-Size Guard:** Decoding `dmesg` proved `ORT-06_KERNEL_BUS_HEALTH = 21` came from LVM probing sector `31360` of `mtdblock5` (`offset 0xA0000 + 0xF50000 = 16,711,680`, the final 64 KiB block past `x1_qspi`'s memory-mapped limit). Adding `global_filter = [ "r|^/dev/mtdblock.*|", "a|.*|" ]` to `/etc/lvm/lvm.conf` slashed post-reboot `ORT-06` errors **`-85.7%` (`21 → 3`)** and eliminated all runtime LVM QSPI I/O errors.
4. **Race-Car Appliance Trim & Golden Image Capture Proof:**
   * Audited every installed package, running unit, firmware blob, and microSD directory on `devbox-rv2`, discovering `63 MiB` of unrelated wireless/BT/VPU/x86/Hailo firmware (`esos.elf` `103 KB` RCPU firmware verified via `dmesg` and strictly preserved!), `201 MiB` of non-English locales/docs/manpages, `40 MiB` stale unused `/var/lib/postgresql/18/main` cluster, `10.5 MiB` leftover HailoRT runtime binaries/libs, `21 MiB` factory media/debs (`/usr/local/test.mp4`, `/opt/*.deb`), and `~85 MiB` of non-RV2 packages (`v4l-utils`, `hostapd`, `dnsmasq`, `wireless-tools`, `isc-dhcp-client`, `python3-pip`, `man-db`, `groff-base`, `console-setup*`, `keyboard-configuration`, `xkb-data`, `lm-sensors`, `fio` + Ceph/Gluster libs, `binutils*`).
   * Masking `rpcbind` + `nfs-ganesha-lock` (NFSv4-only), `orangepi-hardware-optimize/monitor/firstrun`, `bootsplash-*`, `getty@tty1`, and `cron` cut cold-boot time from **`39 s` → `34 s`**, shrunk rootfs usage **`-40.4%` (`1.5 GiB` → `916 MiB`)**, reduced listening TCP ports to **4** (`:22`, `:5432`, `:2049`, `:1883`), and passed **`18/18 [SKIP]`** idempotency with **`0` failed systemd units** and **`11/12 [PASS]`** Day-1 ORT (`34.5/34.8 °C` idle floor at `1600.0 MHz`).
   * Enhanced `src/tools/build-image.sh` with DOS/MBR (`sfdisk`) support, `--live-root` capture (copying raw U-Boot/OpenSBI sectors `0..61439` + fresh `mkfs.ext4` + `rsync -aHAXx`), and `/etc/hosts` (`::1`) + non-symlink `/etc/resolv.conf` scrubbing caught live by the fail-closed hygiene audit, plus guarded `sgdisk -e` in `brakerbox-firstboot.sh` to GPT-only disks so MBR microSD cards auto-expand cleanly via `growpart`.

---

## 10. Diagnostic Quick-Reference & Transferable Study Principles

| Diagnostic Question | Authoritative Live Probe Command | What to Look For |
| :--- | :--- | :--- |
| Is `x1_emac` pegging one core on software checksums (`GRO`)? | `sudo ethtool -k end0 \| grep -E "gro\|checksumming"` | `rx-checksumming: off [fixed]` + `generic-receive-offload: on` caps 1GbE RX/TX at `~650–728 Mbps`; disable GRO (`ethtool -K end0 gro off`) |
| Is 32-bit DMA triggering `swiotlb` bounce copies on K1/X1? | `cat /sys/kernel/debug/swiotlb/io_tlb_used` | Non-zero `io_tlb_used` (`~800+`) confirms `Zone Normal > 4 GiB` DMA bouncing; pair `GRO=off` with intra-Cluster-1 RPS (`0x70`) |
| Are NVMe MSI and `end0` NIC IRQs sharing `512 KB` L2? | `grep -E "nvme\|end0" /proc/interrupts` | `nvme0q*` on `CPU 0` (Cluster 0) and `end0` on `CPU 7` (Cluster 1) with `rps_cpus=70` eliminates cross-cluster bounce (`84×` fewer retransmits) |
| Is `wal_compression = zstd` throttling in-order OLTP? | Post-checkpoint `pgbench` A/B (`zstd` vs. `lz4`) | On 2-wide in-order cores (`X60`), `wal_compression = lz4` gains `+12.6%` OLTP TPS while preserving FPI compression |
| Is Btrfs `zstd:3` starving compressible NFS writes? | `fio --buffer_compress_percentage=50 --bs=1M` | `zstd:3` caps X60 at `~20 MiB/s`; `compress=zstd:1` lifts compressible writes `2.85×` (`56 MiB/s`) |
| Is a Linux `7.0+` client hitting `-EREMOTEIO` on Ganesha `6.5`? | `cat /sys/module/nfsv4/parameters/directory_delegations` | Ganesha `6.5` returns `NFS4ERR_OP_ILLEGAL` on `OP_GET_DIR_DELEGATION`; keep `Minor_Versions = 0, 1, 2;` and mount `vers=4.0` or set `directory_delegations=0` |
| Is Ganesha `MemoryHigh` throttling 1 MiB streaming writes? | `systemctl status nfs-ganesha` (`peak` vs. `high`) | If `peak == high` during 1 GiB streams, raise `MemoryHigh=2G` and cap `RPC_Ioq_ThrdMax=64` on 8GB/1MB-L2 SBCs |
| Is LVM probing `mtdblock5` past QSPI 16 MiB map size? | `sudo dmesg \| grep x1_qspi_supports_op` | Add `global_filter = [ "r\|^/dev/mtdblock.*\|", "a\|.*\|" ]` in `/etc/lvm/lvm.conf` |
| Is the secondary Hailo-8L M.2 strictly inactive? | `lsmod \| grep hailo; ls /dev/hailo* 2>/dev/null` | Both must return empty; verify `/etc/modprobe.d/95-brakerbox-rv2-hailo-disable.conf` and absence of `rvdk-hailo.conf` |

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
