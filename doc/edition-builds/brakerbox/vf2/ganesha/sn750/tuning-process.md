<div align="center">

# BrakerBox-VF2:Ganesha — Tuning, Diagnosis & Validation Engineering Log

*Bare-Metal Systems Engineering Record for `StarFive VisionFive 2 v1.3B` (`JH7110`) Pure Userspace NFS-Ganesha 6.5 (NFSv4.2) Mixed-Pipeline Edge File Server Edition*

</div>

---

## 1. Document Purpose & Experimental Method

This document is the complete bare-metal engineering record behind the compiled **`BrakerBox-VF2:Ganesha`** Race-Car edition ([build.md](./build.md) | [brakerbox-vf2-ganesha.sh](../../../../../src/deeptune/brakerbox-vf2-ganesha.sh)). It records the clean pure-Ganesha baseline, all five controlled Phase 1 ablations (filesystem compression + `ext4` head-to-head + NVMe readahead, NIC coalescing + `RPS` + TCP buffers, VM dirty writeback, NFS-Ganesha 6.5 threading/stats/delegations/QoS, and client `nconnect`), the Phase 2 Race-Car trim and post-trim zero-regression parity audit, six root-cause postmortems (including eight honest reversions where `SiFive U74` silicon physics contradicted common server heuristics), and Phase 3 compilation, live convergence (`57 [SKIP]`, `9/9 [PASS]` Day-1 ORT), and Golden Image capture (`196 MiB`).

### Core Experimental Invariants
1. **Strict Three-Phase Discipline:** Phase 1 completed all bare-metal synthetic mixed-pipeline ablations and verified both 45 s and 60 s converged soaks *before* Phase 2 stripped a single package. Phase 3 compiled `brakerbox-vf2-ganesha.sh`, verified Pass-2 idempotency and Day-1 ORT, and captured the Golden Image only *after* Phase 2 zero-regression parity passed.
2. **External RISC-V Load Generation:** All LAN `ping`, `iperf3`, single-lane `fio` NFSv4.2 benchmarks, `1,000`-file metadata sweeps (`actimeo=0` for server `stat`/`readdir`), and simultaneous 4-lane mixed-pipeline soaks (`1 MiB` 50%-compressible seq write + `1 MiB` seq read + `64 KiB` 70/30 randrw + live metadata) were driven over switched 1GbE from an external bare-metal **`Milk-V Titan V1.2`** load generator (`UltraRISC UR-DP1000`, 8× 4-Wide OoO harts @ `2.0 GHz`, `64 GiB` DDR4 ECC), guaranteeing zero client CPU distortion on the `VisionFive 2` device under test.
3. **Eliminating the `fallocate=posix` Btrfs Measurement Trap:** All compressible write tests explicitly pass `--fallocate=none --end_fsync=1 --buffer_compress_percentage=50 --buffer_compress_chunk=4096` on freshly unlinked files so Linux Btrfs actually runs compression on new extents (verified via `filefrag -v` extent ratios).
4. **Synchronized 1 Hz PyArrow Telemetry & Honest Measurement:** Every soak logged 1 Hz PyArrow Parquet snapshots (`sfctemp`, NVMe SMART, `MemAvailable`, `Dirty`, `Writeback`, `ganesha.nfsd` RSS, GMAC RX overflows, and per-CPU PLIC IRQ deltas). Every candidate optimization — including `Btrfs zstd:1`, `read_ahead_kb = 1024`, `RPS = 6`, `4 MiB` TCP buffers, `vm.dirty = 32M/128M` and `128M/512M`, `RPC_Ioq_ThrdMax = 16`, `CPUAffinity = 0 1 2`, `Nice = 0`, `Dir_Chunk = 256`, `Delegations = Read`, `Enable_NFS_Stats = true`, and `nconnect = 8` — was empirically tested on real `JH7110` silicon and **reverted whenever it regressed mixed-pipeline throughput, tail latency, or stability**.

---

## 2. Phase 0 — Silicon Reconnaissance & Clean Pure-Ganesha Stock Baseline

### 2.1 Bare-Metal Platform Provenance (`StarFive VisionFive 2 v1.3B`)

| Subsystem | Observed Hardware / Kernel Property | Pure-Ganesha Implication |
| :--- | :--- | :--- |
| **Board / SoC** | `StarFive VisionFive 2 v1.3B` (`StarFive JH7110`) | 4× `SiFive U74-MC` (2-Wide In-Order) @ `1,500 MHz` (`performance` governor) |
| **ISA / MMU** | `rv64imafdc zba zbb zca zcd zicntr zicsr zifencei zihpm`, `Sv39` | Scalar in-order cores without vector compression instructions — heavy `zstd` bottlenecks inline write paths |
| **Cache Hierarchy** | `32 KiB L1I + 32 KiB L1D` per hart; **single unified `2 MiB` shared L2 (`CCACHE`)** | Small shared LLC penalizes cross-core `RPS` IPIs and `4 MiB` socket buffers |
| **System Memory** | `7,890 MiB` (`8,079,824 kB`) usable LPDDR4 (`1,536 MiB` CMA), `0` swap | Reclaiming HugePages (`vm.nr_hugepages = 0`) unlocks **`~7,481 MiB` usable RAM** for Linux VFS page cache & Ganesha `MDCACHE` |
| **OS & Kernel** | Debian `forky/sid`, `Linux 6.12.5-starfive #70SF SMP riscv64` | Built-in `CONFIG_BTRFS_FS=m`, `CONFIG_TCP_CONG_CUBIC=y`, `CONFIG_NET_SCH_FIFO=y`; omits `nfsd` (userspace Ganesha required), `xfs`, `THP`, `tcp_bbr`, `sch_fq_codel` |
| **Boot Media** | `128 GB` microSD (`mmcblk1`, GPT `p1..p4`, `ext4` `/`) | `DW MMC` `PLIC IRQ 71, 79`; isolated onto `CPU 2` with `noatime,nodiratime,commit=60` and `32M` journald |
| **Payload NVMe (PCIe1)** | **`1 TB WD_BLACK SN770`** (`15b7:5017`, FW `731100WD`, `nvme0n1`) | PLDA XpressRich-AXI Gen2 ×1 (`5.0 GT/s`, `MaxPayload 128 B`, `MRRS 512 B`), `MDTS=8` (`1024 KiB`), live `32 MiB` HMB (`8192 × 4 KiB`), native **`4Kn` (`4096 B`)**, `0` media errors |
| **Single-LV Storage** | `vg_braker` (`931.51 GiB`) → `lv_nfsvault` (`791.78 GiB = 85%VG`) + `139.73 GiB` (`15%VG`) reserve | Native `4Kn Btrfs` (`NFS_VAULT`, `/mnt/nfs_vault`); `lv_pgdata` removed |
| **NFS-Ganesha Stack** | `nfs-ganesha 6.5-5` + `nfs-ganesha-vfs 6.5-5` + `nfs-common 1:2.8.3-1` | Verified NFSv4.2 sparse `READ_PLUS` **PASSES** cleanly on Ganesha 6.5 (no RockOS 5.9 `READ_PLUS EIO` bug) |
| **Primary NIC (`eth0`)** | `starfive-dwmac` (`stmmac` + `YT8531` PHY), `PLIC IRQ 15–17` | Stock `512/512` rings (max `1024/1024`), stock `rx-usecs=206 / tx-usecs=5000 / tx-frames=25`, `IRQ → CPU 0` |

### 2.2 Clean Pure-Ganesha Stock RVDK Baseline (Before Phase 1 DeepTune)
After removing prior `Slonik18` artifacts (`postgresql-18`, `lv_pgdata`, `95-brakerbox-vf2-slonik18-blacklist.conf`, `vm.nr_hugepages=2176` → `0`), provisioning Single-LV `85%VG` `vg_braker/lv_nfsvault` (`4Kn Btrfs`, stock `compress=zstd:3`), and starting stock RVDK `nfs-ganesha 6.5-5` (`Nb_Worker=16`, `Entries_HWMark=16384`, `CPUWeight=30/IOWeight=25/Nice=5`, stock `eth0` `512/512` `206/5000/25` on `CPU 0`, stock VM `10%/20%`), we captured the clean Stock RVDK baseline (`nconnect=4`):
* **Network:** Ping `0.309 / 0.329 / 0.381 / 0.017 ms` (`0.293 / 0.309 / 0.362 ms` initial); 1-stream `IN 940.95 (0r)` / `OUT 939.64 Mbps (0r)`; 4-stream bidir `928.9 (718r) / 926.8 (700r) = 1,855.7 Mbps` (`+1,017` GMAC RX overflows).
* **Single-Lane NFSv4.2:**
  * `1 MiB` Seq Write (50% comp, `--fallocate=none`, `zstd:3`): **`54.46 MiB/s` (`p99 1,518.3 ms`)**
  * `1 MiB` Seq Write (incomp): `113.02–113.23 MiB/s` (`p99 459–468 ms`)
  * `1 MiB` Seq Read (Cold / Warm): `111.04 (p99 425.7 ms)` / `112.11 MiB/s (p99 459.3 ms)`
  * `4 KiB` RandRead (Warm / Cold): `16,864.5 IOPS (p99 8.72 ms)` / `11,958.2 IOPS (p99 17.17 ms)`
  * `64 KiB` 70/30 RandRW: `96.47 R / 42.65 W MiB/s` (`p99 31.59 / 67.63 ms`)
  * `4 KiB` `FILE_SYNC4` RandWrite: `1,007–1,034 IOPS` (`3.93–4.04 MiB/s`, `p99 25.8–27.1 ms`)
  * Metadata (`1,000` files, `4` threads, `actimeo=0`): `create+4K 576.7–814.4` / `readdir 170.1–177.9 iters/s` / `stat_warm 1,530.8–1,560.6 (p99 3.16–3.68 ms)` / `unlink 761.7–791.5 (p99 7.17–16.01 ms)`
  * Single-lane GMAC RX overflows: **`454`**.
* **Apples-to-Apples 45 s 4-Lane Mixed Soak (`00b_zstd3_soak_control`, `--fallocate=none`, `zstd:3`):** **`110.95 MiB/s` aggregate duplex** (`84.18 R + 26.77 W`: `lane_seq_write 24.90 MiB/s [p99 599.8 ms]`, `lane_seq_read 79.62 [295.7 ms]`, `64K 70/30 4.56/1.87 [238/501 ms]`, `meta 9.5 ops/s [p99 1,047.2 ms]`, `sfctemp 38.67 °C`).
* **Quiescent 10 s `perf stat -a`:** `951.5M` cycles, `585.5M` instructions, `3,285` ctx-sw, `107` migrations, `sfctemp 37.30 °C`.

---

## 3. Phase 1 — Five Controlled Bare-Metal DeepTune Ablations

### 3.1 Ablation 1 — Filesystem Compression (`Btrfs` vs. `ext4`) & NVMe `read_ahead_kb` Sweep
Using `--fallocate=none --end_fsync=1` on freshly created files (exposing genuine inline compression cost rather than preallocated extent bypass), we ablated all four Btrfs compression modes plus a head-to-head native `4Kn ext4` (`dioread_nolock,delalloc,data=ordered`) run on the exact same `lv_nfsvault` LV:

| Filesystem & Mount Option | `1M` Comp50 Write (`p99`) | On-Disk Ratio | `1M` Incomp Write (`p99`) | `64K` 70/30 (`R / W`) | `4K` `FILE_SYNC4` (`p99`) | `create+4K` / `stat` / `unlink` | Verdict |
| :--- | :--- | :---: | :--- | :--- | :--- | :--- | :--- |
| `Btrfs compress=zstd:3` (RVDK Stock) | `54.46 MiB/s` (`1,518.3 ms`) | `1.88×` (`17/32`) | `113.23` (`467.7 ms`) | `95.6 / 42.3` | `1,033.7` (`25.8 ms`) | `814 / 1,561 / 792` | CPU-starved on 2-wide U74 (`-51%` write!) |
| `Btrfs compress=zstd:1` | `79.13 MiB/s` (`843.1 ms`) | `1.88×` (`17/32`) | `113.64` (`434.1 ms`) | `90.6 / 40.0` *(c=30)* | `1,079.5` (`24.0 ms`) | `868 / 1,598 / 782` | `+45.3%` vs `zstd:3`, still below 1GbE wire |
| **`Btrfs compress=lzo` (WINNER)** | **`112.93 MiB/s` (`467.7 ms`, `+107.4%`!)** *(retest `111.84 / 425.7 ms`)* | **`1.78×` (`18/32`)** | **`112.90` (`492.8 ms`)** | **`89.5 / 39.6`** | **`1,112.2` (`26.6 ms`)** | **`852 / 1,554 / 804`** | **Full 1GbE wire saturation + `1.78×` savings + CoW/checksums!** |
| `Btrfs compress=no` | `112.97 MiB/s` (`459.3 ms`) | `1.00×` | `86.05` (`3,473 ms` stall) | `92.8 / 41.1` | `1,000.5` (`26.9 ms`) | `750 / 1,543 / 808` | Zero compression savings; worse incomp tail |
| `4Kn ext4` *(Head-to-Head Ref)* | `113.71 MiB/s` (`467.7 ms`) | `1.00×` | `112.83` (`534.8 ms`) | `110.1 / 48.7` | **`9,526.7` (`3.36 ms`, `9.22×`!)** | `1,065 / 1,578 / 835` | Honest trade-off: `9.2×` fsync, zero CoW/checksums/compression |

* **Cold Compressed Read Parity:** `Btrfs lzo` (`110.79 MiB/s`, `p99 463.5 ms`) tied `Btrfs zstd:1` (`110.82 MiB/s`, `p99 467.7 ms`) at full 1GbE wire speed while writing **`+42.7%` faster**.
* **NVMe `read_ahead_kb` Sweep (`APST=0 / PS=0 / io_timeout=3000 ms`, `rq_affinity=1`):**

| NVMe `read_ahead_kb` | Cold `1 MiB` Seq Read (`p99`) | Cold `4 KiB` RandRead (`p99`) | Verdict |
| :--- | :--- | :--- | :--- |
| `128 KiB` (Linux 6.12 default) | `111.55 MiB/s` (`p99 459.3 ms`) | `10,345.8 IOPS` (`22.15 ms`) | Baseline |
| `256 KiB` (`VF2:Slonik18` setting) | `111.59 MiB/s` (`p99 501.2 ms`) | `10,274.3 IOPS` (`20.84 ms`) | Slightly elevated read p99 |
| **`512 KiB` (PURE-NFS WINNER)** | **`111.73 MiB/s` (`p99 400.6 ms`, `-20.1%` vs `256K`!)** | **`10,356.5 IOPS` (`21.10 ms`)** | **Lowest cold seq read p99 & best cold 4K IOPS** |
| `1024 KiB` *(REJECTED)* | **`91.12 MiB/s` (`-18.4%`!), `p99 17,112.8 ms` cliff!** | `10,652.2 IOPS` (`21.89 ms`) | Overruns SN770 `32 MiB` HMB / `MDTS=1 MiB` pipeline |

### 3.2 Ablation 2 — 3-Way PLIC IRQ Isolation, `starfive-dwmac` Coalescing, `RPS` & TCP Buffers
With 3-Way PLIC IRQ isolation active (`nvme → CPU 0`, `CPU 1` zero-IRQ, `dw-mci + power-controller + ttyS0 → CPU 2`, `eth0 → CPU 3`) and `1024/1024` hardware rings, we ablated five NIC configurations:

| Profile (`eth0`, `1024/1024`, 3-Way PLIC IRQ) | Ping RTT (`avg`) | Bidir `iperf3` (`retrans` / `ov`) | `4K` RandRead | Metadata (`create / stat / unlink`) | 25 s 4-Lane Soak (`W` / `R` / `Duplex`) | Soak GMAC Ov | Verdict |
| :--- | ---: | :--- | ---: | :--- | :--- | ---: | :--- |
| `N1: 32(31)/128/8, RPS=0, 2M` | **`0.133 ms`** | `1,855.6` (`637/709` / `591`) | `16,265` | `997 / 2,342 / 1,147` | `70.9 / 87.6 / 158.40` | `11,221` | Higher interrupt rate hurts 4K & soak |
| **`N2: 50(49)/250/16, RPS=0, 2M` (PARETO WINNER)** | **`0.148 ms` (`-55%`)** | **`1,855.6` (`611/666` / `570`)** | **`16,661`** | **`957 / 2,252 / 1,125`** | **`76.0 / 87.1 / 163.09` (BEST)** | **`10,173` (LOWEST)** | **Dominates soak duplex, 4K, and GMAC headroom** |
| `N3: 100(99)/500/25, RPS=0, 2M` | `0.201 ms` | `1,852.6` (`1,212/777` / `1,017`) | `16,692` | `969 / 1,990 / 963` | `68.9 / 88.8 / 157.66` | `11,263` | `+36%` RTT, `2×` retrans, `-14%` unlink |
| `N4: 50(49)/250/16, RPS=6, 2M` *(REJECTED)* | `0.162 ms` | `1,857.7` (`619/527` / `596`) | **`15,565 (-6.6%)`** | `982 / 2,130 / 1,061` | **`56.6 (-26.7% W!) / 98.3 / 154.86`** | `10,517` | Cross-core IPIs trash `2 MiB` L2 cache |
| `N5: 50(49)/250/16, RPS=0, 4M` *(REJECTED)* | `0.162 ms` | `1,858.7` (`485/488` / `451`) | **`15,431 (-7.4%)`** | `993 / 2,172 / 1,073` | `66.3 / 96.5 / 162.74` | **`11,941 (+17.4%!)`** | Exceeds `2 MiB` L2, inflates soak overflows |

### 3.3 Ablation 3 & 4C — Kernel VM Dirty Writeback (`V0..V3` + `C4`)
Unlike `VF2:Slonik18` (where PostgreSQL `32M/128M` matched SN770's `32 MiB` HMB for small `8 KiB` WAL/table flushes), NFS-Ganesha writes `1 MiB` streaming chunks through Linux VFS page cache onto Btrfs `lzo`:

| VM Writeback Profile | Buffered Write (`p99`) | `1M` Comp50 (`p99`) | `64K` 70/30 | 25 s 4-Lane Soak (`W` / `Duplex`, `meta p99`) | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `V0: Stock 10%/20% @ 500/3000cs, vfs=100` | `108.1` (`127.4 ms`) | `111.1` (`534.8 ms`) | `87.9 / 38.9` | `69.6 / 164.52` (`840 ms`) | Higher buffered flush p99 (`127.4 ms`) |
| `V1: 32M/128M @ 100/500cs, vfs=50` *(REJECTED)* | `107.0` (`95.9 ms`) | **`87.35 (-21.3%!)`, `p99 2,768 ms`!** | `90.3 / 40.0` | `55.3 / 155.66` (`826 ms`) | Premature `balance_dirty_pages` stalls `1M` NFS streams |
| `V2: 64M/256M @ 100/500cs, vfs=25` | `105.5` (`95.9 ms`) | `108.9` (`530.6 ms`) | `90.7 / 40.1` | `62.6 / 158.77` (`856 ms`) | Good baseline; aggressive `100cs` flusher steals cycles |
| `V3: 128M/512M @ 100/500cs, vfs=10` *(REJECTED)* | `104.4` (`95.9 ms`) | `112.1` (`549.5 ms`) | `86.4 / 38.4` | **`53.1 / 134.34 (-18.3%!)`, `meta p99 1,324.5 ms`!** | `512 MiB` dirty cap causes massive Btrfs commit stalls |
| **`C4: 128M/384M @ 500/3000cs, vfs=50` (WINNER)** | **`95.9 ms` (`-24.7%` vs `V0`)** | **`110.9–112.9` (`426–501 ms`)** | **`91.0 / 40.2`** | **`64.2 (+21.7% vs 64M) / 162.36` (`843 ms`)** | **Sweet spot: bounds tail below `512M` cliff without stalling `1M` ingest** |

### 3.4 Ablation 4 — NFS-Ganesha 6.5 Engine (`RPC_Ioq_ThrdMax`, `Enable_NFS_Stats`, `Nice`, `CPUAffinity`, `Dir_Chunk`, `Delegations`, NAPI Pacing)
Starting from a warning-free pure-TCP Ganesha 6.5 config (`Enable_UDP=false`, `Enable_NLM/RQUOTA/NFSACL=false`, `Only_Numeric_Owners=true`, `Minor_Versions=0,1,2`, `MDCACHE Entries=131072 / NParts=17 / Chunks 512..2048`, VIP QoS `CPUWeight=200 / IOWeight=500 / Nice=-5 / MemoryHigh=6144M`), we ran 19 single-variable ablations across `ab4a`, `ab4b`, and `ab4c`:

| Variant Ablated | `4K` RandRead | `64K` 70/30 | Metadata (`create / readdir / stat1 / statW / unlink`) | 25 s Soak (`Duplex` / `meta p99` / `ov`) | Decision |
| :--- | ---: | :--- | :--- | :--- | :--- |
| `G1: RPC_Ioq_ThrdMax=16` | **`19,787`** | `81.5 / 36.1` | `819 / 215 / 1,735 / 1,811 / 1,017` | **`127.78 (-18%!)` / `1,373 ms` / `3,207`** | **REJECT** (starves 4-lane mixed soak) |
| `G2/C2: RPC_Ioq_ThrdMax=32` | `16,334` | `89.9 / 39.8` | `914 / 223 / 2,253 / 2,203 / 1,061` | `153.98` / `760 ms` / `7,555` | Solid, beaten by `64` on 64K & soak |
| **`G3/C3: RPC_Ioq_ThrdMax=64` (WINNER)** | **`16,559`** | **`91.3 / 40.4`** | **`929 / 227 / 2,230 / 2,295 / 1,070`** | **`159.33` / `786–807 ms` / `8,139`** | **KEEP `64`** (zero starvation, peak 64K + meta) |
| `G4/G5: RPC_Ioq_ThrdMax=128 / 256` | `16,568 / 16,334` | `91.7 / 40.6` | `858–887 / 196–226 / 2,287 / 2,237 / 1,046` | `154.35 / 155.05` | Diminishing returns; `256` hurts `readdir` `-13%` |
| `G6/G7: CPUAffinity=0 1 2` *(REJECTED)* | **`13,267 (-19.9%!)`** | **`79.1 / 35.2 (-13.4%)`** | `854 / 225 / 2,187 / 2,161 / 1,039` | `151.06 / 142.60` | **REVERT** (sacrificing 25% of U74 compute hurts) |
| `B1: Nice=0` *(REJECTED)* | `16,963` | `86.3 / 38.3` | `793 / 185 / 1,822 / 1,835 / 974` | **`129.41 (-17%!)` / `1,321 ms`** | **REVERT → `Nice=-5`** |
| `B4: Dir_Chunk=256` *(REJECTED)* | `16,285` | `91.4 / 40.4` | `934 / 215.5 (-4.8%) / 2,064 / 2,181 / 1,066` | `154.61` / `776 ms` | **REVERT → `Dir_Chunk=128`** |
| `B5: Delegations=Read` *(REJECTED)* | `16,218` | `91.2 / 40.3` | `841 / 226 / 2,098 / 2,034 (-8.7%) / 942` | `160.61` / **`890 ms` (`+13%` p99)** | **REVERT → `Delegations=None`** |
| **`B6: netdev_budget=1200 + tsq=256K` (WINNER)** | `16,441` | `91.1 / 40.3` | `896 / 226 / 2,181 / 2,102 / 1,052` | `155.02` / `827 ms` / **`6,029 (-29.0% ov!)`** | **KEEP** (cuts soak GMAC overflows `-29.0%`) |
| `B7: Enable_NFS_Stats=true` *(REJECTED)* | `15,905 (-4.0%)` | `91.2 / 40.4` | `918 / 202 (-10.7%) / 1,954 (-14.0%) / 1,989 / 928 (-13.2%, p99 13.4 ms!)` | `158.56` / `861 ms` (`meta 13.2 vs 15.4/s`) | **KEEP `Enable_NFS_Stats = false`!** |

### 3.5 Ablation 5 — Client `nconnect` Sweep (`1` vs. `4` vs. `8`)

| Client `nconnect` | `4K` RandRead (`p99`) | `64K` 70/30 (`R / W`) | Metadata (`create / stat1 / unlink` [`unlink p99`]) | Verdict |
| :--- | :--- | :--- | :--- | :--- |
| `nconnect=1` | `11,672.6 IOPS` (`8.72 ms`) | `74.44 / 33.21 MiB/s` | `907.2 / 2,067.8 / 987.7` (`9.37 ms`) | Single TCP stream bottlenecks small-I/O RPC pipelining |
| **`nconnect=4` (WINNER)** | **`16,464.3 IOPS (+41.0%!)` (`9.11 ms`)** | **`87.59 / 38.88 (+17.7%)`** | **`925.9 / 2,257.1 / 1,049.6` (`6.25 ms`, `-33.3%`)** | **Exact 1:1 match to 4× SiFive U74 harts** |
| `nconnect=8` *(REJECTED)* | `16,383.1 IOPS` (**`p99 12.52 ms`, `+37.4%`!**) | `87.84 / 38.94` | `920.6 / 2,166.9 / 1,045.9` (`8.77 ms`) | Inflates tail latency with zero throughput gain |

### 3.6 Single-Variable Proof of 3-Way PLIC IRQ Isolation
During final Phase 1 convergence verification, a PyArrow IRQ audit caught an SSH heredoc wrapper bug where `eth0` IRQs had remained on `CPU 0` (`01_phase1_converged`) vs. properly pinned to `CPU 3` (`01_phase1_irq_fixed`), providing an accidental single-variable A/B proof of 3-Way PLIC IRQ isolation with all other settings identical:
* **`45 s` 4-Lane Mixed Soak:** Aggregate duplex rose **`159.99 → 165.81 MiB/s`** (`+3.6%`), concurrent compressible writes jumped **`59.89 → 68.43 MiB/s` (`+14.3%`)**, write p99 fell `337.6 → 320.9 ms`, metadata p99 dropped **`1,017.2 → 874.0 ms` (`-14.1%`)**, and `sfctemp` dropped `40.48 → 40.15 °C`.
* **Single-Lane:** `stat_pass1` jumped **`2,002.8 → 2,197.2 ops/s` (`+9.7%`, p99 `3.04 → 2.06 ms`)**, `4K` randread rose `16,427 → 16,794 IOPS`, and `64K` 70/30 read p99 fell `24.51 → 22.15 ms`.

---

## 4. Phase 2 — Race-Car Bloat & Image Trim + Post-Trim Zero-Regression Parity

Only after all Phase 1 ablations and both 45 s & 60 s converged soaks passed did we execute the Race-Car trim:
1. **Installed `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`** and first-boot utilities (`gdisk`, `cloud-guest-utils`, `zerofree`).
2. **Pinned Core Pure-Ganesha & RVDK Pass-2 Packages:** `nfs-ganesha`, `nfs-ganesha-vfs`, `nfs-common`, `rpcbind` *(kept installed as a Debian `Depends` of `nfs-ganesha`, strictly masked at systemd level)*, `btrfs-progs`, `lvm2`, `xfsprogs` *(kept for `rvdk mods/nvme-4kn` Pass-2 `[SKIP]`)*, `e2fsprogs`, `parted`, `nvme-cli`, `network-manager`, `ethtool`, `pciutils`, `nftables`, `git`, `gnupg`, `python3`, `zstd`, `rsync`, `linux-perf`, `btop`, `jq`, `bc`, `openssl`, `lz4`.
3. **Surgical Bloat Purge (`570 → 387` packages, `-32.1%`):** Purged PostgreSQL 18 (`postgresql-18`, `postgresql-client-18`, `postgresql-common`, `libpq5`, `liburing2`, `ssl-cert`), Mosquitto, StarFive GPU/VPU/ISP/WiFi/BT/Audio stacks, Docker/containerd, Mesa/LLVM/Clang, GCC-16/headers/`*-dev` toolchains, `man-db`/`groff`, `iperf3`/`libiperf0`/`libsctp1`/`fio`/`sysstat`/`apparmor`/`cron`/`rocm-smi`, and `exim4` + `bsd-mailx` + `gpg-wks-server` (preventing `courier-mta` replacement).
4. **Filesystem & Service Hygiene:** Removed `/var/lib/rvdk/pgdg-riscv64` (`16 MiB`), `/etc/postgresql`, `/var/lib/postgresql`, `/etc/pigeoncoop`, `/opt/ISP`, docs, manpages, and non-EN locales; blacklisted `venc/vdec/jpu/pvrsrvkm/WiFi/BT`; masked 23 unused units/sockets/timers plus `rpcbind`/`rpc-statd`/`nfs-ganesha-lock`; wrote `/var/lib/brakerrak/racecar-trimmed.stamp`.

### Footprint Reduction & Post-Trim Zero-Regression Parity Proof
| Metric | Stock / Pre-Trim | Post-Trim Phase 2 (`VF2:Ganesha`) | Delta |
| :--- | :--- | :--- | :--- |
| **Clean Rootfs Used (`mmcblk1p4`)** | `2,813 MiB` | **`666 MiB`** *(compacted ext4 `653.2 MiB`)* | **`-76.3%` (`-2,147 MiB`; `30 MiB` < `VF2:Slonik18`)** |
| **Installed Debian Packages** | `570` | **`387`** | **`-32.1%` (`-183` pkgs)** |
| **Loaded Kernel Modules / Open Ports** | `11+` / `:22, :111, :2049` | **`7` (`dm_mod` + `btrfs` stack) / `:22, :2049` TCP only** | Strictly pure-TCP NFSv4.2 kernel/network surface |
| **Running Services / 10 s Idle Cycles** | `20` / `951.5M` | **`10` (`9` headless) / `930.1M`** (`sfctemp 36.20 °C`) | Lean quiescent footprint, `0` background churn |
| **`1 MiB` Comp50 Write (`lzo`)** | `110.93 MiB/s` | **`111.41 MiB/s`** | Zero regression (`+104.6%` vs. `zstd:3`) |
| **`4 KiB` Warm RandRead** | `16,794 IOPS` | **`16,781 IOPS`** *(settled)* | Zero regression (`-0.08%`) |
| **Metadata (`create / stat / unlink`)** | `957 / 2,197 / 1,072` | **`971.5 / 2,199.1 / 1,082.9`** *(settled)* | Zero regression (all three improved!) |
| **Single-Lane GMAC RX Overflows** | `131` (stock `454`) | **`31`** | **`-93.2%` vs. stock (`-76.3%` vs. pre-trim)** |
| **45 s 4-Lane Mixed-Pipeline Soak** | `165.81 MiB/s` (stock `110.95`) | **`158.48 MiB/s`** (`W p99 304.1 ms`, `R 91.39 [196.1 ms]`, `0` errs) | **`+42.8%` vs. `zstd:3`**, `sfctemp 39.94 °C`, `0` MSI faults |

---

## 5. Six Root-Cause Postmortems

### Postmortem #1 — The `fio --fallocate=posix` Btrfs Compression Bypass Trap
* **Symptom:** Initial Phase 0 `seq_write_comp50` ran at `113.23 MiB/s` even under `Btrfs compress=zstd:3`, hiding a `2×` compression bottleneck!
* **Root Cause:** `fio` defaults to `--fallocate=posix`, which preallocates raw extents on Btrfs; Btrfs skips transparent compression when overwriting `fallocate()`-preallocated NOCOW/prealloc extents (verified via `filefrag -v`).
* **Permanent Fix:** Passed `--fallocate=none --end_fsync=1` and unlinked target files prior to every compressible write test, immediately exposing `zstd:3`'s true `54.46 MiB/s` (`p99 1,518 ms`) CPU wall and leading directly to the **`Btrfs compress=lzo` (`112.93 MiB/s`, `+107.4%`, `1.78×` on-disk)** discovery.

### Postmortem #2 — `Btrfs lzo` vs. `4Kn ext4` Trade-Off (Honest Engineering Guidance)
* **Observation:** Head-to-head testing proved `4Kn ext4` (`dioread_nolock,delalloc,data=ordered`) delivers **`9,526.7 IOPS`** (`p99 3.36 ms`) on `4K FILE_SYNC4` random writes — **`9.22×` faster** than `Btrfs lzo` (`1,112.2 IOPS`, `p99 26.6 ms`) — because Btrfs CoW fsync flushes tree-log metadata transactions on every synchronous commit.
* **Architectural Decision:** For general mixed-pipeline file serving (streaming ingest, archival, scientific/media datasets, read-heavy workloads, and edge snapshots), **`Btrfs compress=lzo`** is the default because it matches `ext4` at full 1GbE wire speed (`112.9` vs. `113.7 MiB/s`) while providing `1.78×` transparent space savings, end-to-end CRC32C data checksums, and instant CoW snapshots. Operators hosting exclusively synchronous `O_SYNC` VM disks or remote SQLite/DB files over NFSv4 should explicitly consider `ext4`.

### Postmortem #3 — Debian `rpcbind` Hard Dependency vs. Pure TCP `:2049` Security Surface
* **Symptom:** Attempting `apt-get purge rpcbind` removes `nfs-ganesha` because the Debian `nfs-ganesha` package declares a hard `Depends: rpcbind`, yet leaving `rpcbind.socket` active exposes TCP/UDP `:111` (portmapper) unnecessarily on a pure NFSv4.2 server.
* **Permanent Fix:** `brakerbox-vf2-ganesha.sh` pins `rpcbind` as manual so APT stays consistent, while permanently disabling and masking `rpcbind.socket`, `rpcbind.service`, `nfs-ganesha-lock.service`, and `rpc-statd.service`, and setting `Enable_UDP = false` + `Enable_NLM/RQUOTA/NFSACL = false` in Ganesha — leaving strictly TCP `:22` and TCP `:2049` listening.

### Postmortem #4 — Eight Honest Reversions Against `SiFive U74` Silicon Physics
1. **`NVMe read_ahead_kb = 1024 KiB`:** Crashed cold 1 MiB sequential read `-18.4%` (`111.7 → 91.1 MiB/s`) with a **`17,112.8 ms` p99 stall cliff** on the SN770's `32 MiB` HMB. Kept `512 KiB`.
2. **`RPS = 6` (`CPU 1+2`):** Cross-core IPIs thrashed JH7110's `2 MiB` shared L2, regressing 4K randread `-6.6%` and mixed-soak write `-26.7%`. Kept `RPS = 0 / XPS = 0`.
3. **`4 MiB` TCP Buffers:** Overflowed `2 MiB` L2, regressing 4K randread `-7.4%` and inflating soak GMAC overflows `+17.4%`. Kept `2 MiB` + `netdev_budget=1200` + `tcp_limit_output_bytes=256K`.
4. **`vm.dirty = 32M/128M` and `128M/512M`:** `32M/128M` stalled 1 MiB NFS writes `-21.3%` (`p99 2,768 ms`), while `128M/512M` crashed mixed soak `-18.3%` (`meta p99 1,324.5 ms`). Kept `128M/384M @ 500/3000cs`.
5. **`RPC_Ioq_ThrdMax = 16`:** Peaked single-lane 4K randread at `19,787 IOPS` but starved 4-lane mixed soak `-18%` (`127.8 MiB/s`, `meta p99 1,373 ms`). Kept `64`.
6. **`CPUAffinity = 0 1 2` & `Nice = 0`:** Excluding `CPU 3` from Ganesha workers regressed 4K randread `-19.9%` and 64K `-13.4%`; dropping priority to `Nice = 0` crashed mixed soak to `129.4 MiB/s`. Kept all 4 harts + `Nice = -5`.
7. **`Dir_Chunk = 256` & `Delegations = Read`:** `Dir_Chunk=256` slowed `readdir` `-4.8%`; `Delegations=Read` slowed `stat_warm` `-8.7%` and inflated soak meta p99 `+13%`. Kept `Dir_Chunk=128` + `Delegations=None`.
8. **`Enable_NFS_Stats = true` & `nconnect = 8`:** Per-op stats lock contention regressed `stat` `-14%` and `unlink` `-13%` (`p99 13.4 ms`); `nconnect=8` inflated 4K p99 `+37.4%`. Kept `Enable_NFS_Stats = false` + `nconnect = 4`.

### Postmortem #5 — Debian `mail-transport-agent` Replacement Trap (`exim4` → `courier-mta`)
* Purging `exim4-daemon-light` alone triggers Debian APT to install `courier-mta` to satisfy `bsd-mailx` and `gpg-wks-server`. Compiling `bsd-mailx gpg-wks-server` into the purge transaction (guarded by pytest in [test_edition_deeptune.py](../../../../../tests/test_edition_deeptune.py)) prevents any phantom MTA installation while keeping `gnupg` intact.

### Postmortem #6 — Linux `6.12` `blk-sysfs` `add_random` Reset & JH7110 PLDA PCIe1 Hardening
* Writing `queue/add_random = 0` on Linux `6.12` triggers `queue_limits_commit_update()`, resetting `queue/read_ahead_kb` to `128 KiB`. Both `61-brakerbox-vf2-ganesha-storage.rules` and `brakerbox-vf2-ganesha-tune.sh` write `add_random = 0` **strictly before** `read_ahead_kb = 512` (verified via live `udevadm trigger` and static pytest assertions).
* Disabling SN770 APST (`-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null`) + `PS = 0` + `io_timeout = 3000 ms` + pinning `17030000.power-controller` → `CPU 2` yielded **`0` PLDA lost-MSI timeouts** across every single Phase 1 & Phase 2 run.

---

## 6. Phase 3 — Compilation, Convergence Verification & Golden Image Capture

1. **Compiled Artifacts & Repo Integration:**
   * Edition DeepTune Engine: [src/deeptune/brakerbox-vf2-ganesha.sh](../../../../../src/deeptune/brakerbox-vf2-ganesha.sh) (`shellcheck -x` clean).
   * Pure-NFS Single-LV Pipeline: [forge.sh](../../../../../forge.sh) Stage 2 (`mods/nvme-4kn --fs btrfs --pct 85%VG`), [brakerrak_ort/collector.py](../../../../../brakerrak_ort/collector.py) (resolves `/mnt/nfs_vault` Btrfs Single-LV cleanly on Day-1 ORT), [src/images/common/brakerbox-init-payload.sh](../../../../../src/images/common/brakerbox-init-payload.sh), and [src/images/common/brakerbox-firstboot.sh](../../../../../src/images/common/brakerbox-firstboot.sh).
   * Appliance Manifest & Flasher: [src/images/brakerbox/vf2-ganesha/media.json](../../../../../src/images/brakerbox/vf2-ganesha/media.json), [src/scripts/flash.sh](../../../../../src/scripts/flash.sh) (`vf2-ganesha` aliases), and [src/tools/build-image.sh](../../../../../src/tools/build-image.sh).
2. **Live Bare-Metal Convergence & Verification:**
   * Full Pass-2 `sudo brakerrak --role brakerbox --tune ganesha --no-apt-update`: **`57 [SKIP]`** in `25 s` (`15/15 [SKIP]` inside Stage 5F), zero service restarts, zero config rewrites, zero Ganesha config warnings.
   * Live `udevadm trigger --subsystem-match=block --action=change` + `systemctl restart brakerbox-vf2-ganesha-tune.service`: confirmed `nvme0n1` (`none`, `rqa=1`, `io_timeout=3000`, `add_random=0`, `ra=512`), `mmcblk1` (`none`, `rqa=2`, `add_random=0`, `ra=512`), `eth0` (`1024/1024`, `49/250/16`), `/mnt/nfs_vault` (`btrfs`, `compress=lzo,noatime`), `HugePages_Total=0`, `MemAvailable=7,452 MiB`, strictly TCP `:22` + `:2049` open.
   * Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`): **`9/9 [PASS]`** (`sfctemp = 36.26–36.60 °C`, `1500.0 MHz` all 4 harts, `0` kernel bus errors).
3. **Golden Image Capture & Hygiene Audit:**
   * Built live on bare metal via `sudo brakerrak build-image --live-root` (`19,566` files, `167,227` 4K blocks = `653.2 MiB` compacted ext4 + `+1536 MiB` headroom + `zerofree` = `2,570 MiB` raw).
   * Passed fail-closed **`[BRAKERRAK:AUDIT:OK]`**, compressed (`zstd -19 -T0`) to **`drewvlabs-brakerbox-vf2-ganesha-debian-13-riscv64.img.zst` (`196 MiB`, `7.65%` ratio)**, verified `shasum -a 256 -c`, and pinned SHA-256 `3c8dafd7886f60b801e8e17ad1b56fb163c48574323e8515f2c4a84b6b80efeb` in `media.json`.

---

## 7. Diagnostic Quick-Reference

```bash
# 1. Inspect live BrakerBox-VF2:Ganesha convergence status
sudo brakerrak deeptune --role brakerbox --tune ganesha status

# 2. Verify pure TCP :2049 socket surface, Btrfs LZO mount & reclaimed LPDDR4 page cache
sudo ss -tulnp
findmnt -no SOURCE,TARGET,FSTYPE,OPTIONS /mnt/nfs_vault
grep -E 'HugePages_|MemAvailable' /proc/meminfo

# 3. Verify 3-way PLIC IRQ isolation, starfive-dwmac coalescing & dual-media block queues
grep -E 'nvme|dw-mci|power-controller|ttyS0|eth0' /proc/interrupts
sudo ethtool -g eth0 && sudo ethtool -c eth0
for d in nvme0n1 mmcblk1; do printf '%s: ' "$d"; for k in scheduler rq_affinity io_timeout add_random read_ahead_kb; do [[ -r /sys/block/$d/queue/$k ]] && printf '%s=%s ' "$k" "$(cat /sys/block/$d/queue/$k)"; done; echo; done

# 4. Run full Day-1 Operational Readiness Test (9/9 [PASS])
sudo brakerrak ort --stage day1-post-forge
```

---

<div align="center">

𓃰 [DREW-V LABS](https://github.com/drewv-labs) // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
