> [!NOTE]
> **Archived Legacy Build (Ubuntu 24.04 LTS, `Linux 6.12.33`, `1.40 GHz`):** Preserved for historical benchmarking and data mining alongside the archived DeepTune script ([brakerbox-p550-blackdrive.sh](./brakerbox-p550-blackdrive.sh)) and image manifest ([media.json](./media.json)). See the active RockOS `1.80 GHz` build in [../../blackdrive/tuning-process.md](../../blackdrive/tuning-process.md).

<div align="center">

# BrakerBox-P550:BlackDrive (Legacy Ubuntu 24.04) — Tuning, Diagnosis & Validation Engineering Log

*Bare-Metal Systems Engineering Record for `SiFive HiFive Premier P550` (`ESWIN EIC7700X`) + Soldered `128GB` HS400 eMMC + `1TB WD_BLACK SN850X` (`4Kn` PCIe Gen3 ×4 Dual-LVM)*

</div>

---

## 1. Document Purpose & Experimental Method

This engineering log accompanies [build.md](./build.md) and documents the complete bare-metal characterization, microarchitectural ablations, honest reversions, root-cause postmortems, and cold-reboot verification compiled into the archived Ubuntu 24.04 script [`brakerbox-p550-blackdrive.sh`](./brakerbox-p550-blackdrive.sh) (`sudo brakerrak --role brakerbox --tune blackdrive`).

Within the `BrakerRak` taxonomy, **`BrakerBox-P550:BlackDrive`** is the streamlined **single-NVMe Dual-LVM** data broker edition (`WITH_RAID = "false"`, eMMC root OS + single PCIe Gen3 ×4 `WD_BLACK SN850X` partitioned into `45%VG` `4Kn` XFS `/mnt/nvme_pgdata` + `30%VG` `4Kn` Btrfs `/mnt/nfs_vault` + `25%VG` elastic LVM reserve), hosting **PostgreSQL 18.7 `io_uring`**, **NFS-Ganesha 4.3 (`FSAL_VFS`)**, and **`PigeonCoop` (`6c03857`)** on the `SiFive HiFive Premier P550`. Because PostgreSQL and NFS-Ganesha contend over the **same NVMe device and single 1GbE link** (unlike multi-JBOD `BlackVault`), several optimal tunings diverge sharply from both `BlackVault` and 8-hart `Milk-V Titan`.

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
1. **Before/After Parity & Honest Reversion:** Every subsystem (FUSB303B IRQ suppression, `4Kn` XFS NVMe queue & `APST`, HS400 eMMC scheduler/readahead, `st_gmac` coalescing & `RPS`/`RFS`, `wal_compression`, `io_combine_limit`, 54-pass `io_method` + `O_DIRECT`, NFS-Ganesha 4.3 `RPC_Ioq_ThrdMax`, `PigeonCoop` batching, and Layer-4 `tc htb + fq_codel` QoS) was ablated cleanly before and after. Regressions (`nvme rq_affinity=2`, `eMMC none+ra=512`, `Ganesha RPC_Ioq_ThrdMax >= 64`) were immediately reverted, root-caused, and documented.
2. **External Load Generation:** All LAN `iperf3`, remote `pgbench -M prepared`, NFSv4.2 `fio` (`nconnect=4`, `1 MiB` `rsize`/`wsize`) + metadata, `PigeonCoop` authenticated MQTT firehose (`16` clients), and simultaneous Triple-Play contention tests were driven over switched 1GbE from an external x86_64 `MuleBox` load generator (`Intel Core i9-9900K`, 8C/16T, `32 GB` DDR4, `2.5GbE` NIC).
3. **Cold-Cache Determinism & Full `Sscofpmf` Hardware PMU:** All `50,000,000`-row (`11 GB`, `LOGGED`) PostgreSQL 18.7 `io_method` passes stopped `nfs-ganesha` and `mosquitto`, executed `systemctl stop postgresql@18-main` → `sync && echo 3 > /proc/sys/vm/drop_caches` → `systemctl start postgresql@18-main` → `pg_stat_reset()` + `pg_stat_reset_shared('io')` across `N = 3` randomized iterations (`seed = 20261223`, `54` total cold passes), aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`) with full hardware PMU capture (`cycles`, `instructions`, `IPC`, `L1-dcache-load-misses`, `LLC-load-misses`, `dTLB-load-misses`, `context-switches`).
4. **Cold-Reboot & Zero-Oscillation Proof:** No tuning was accepted until `sudo brakerrak --role brakerbox --tune blackdrive` passed Pass-1 + Pass-2 convergence (`71 [SKIP]`, `15/15 [SKIP]` inside Stage 5F), `udevadm trigger`, and full cold reboot (`U-Boot` → `Linux 6.12.33` → `systemd`) with `9/9` active services and `13/13 [PASS]` Day-1 ORT.

---

## 2. Phase 0 — Silicon Reconnaissance & Root-Cause Postmortem #1 (`fusb303b` & `es-bmcd`)

### 2.1 Verified Hardware, Cache, IOMMU & Storage Topology (`DevBox-P550`)

| Subsystem | Observed Hardware / Kernel Property | Systems Tuning Implication |
| :--- | :--- | :--- |
| **Board / SoC** | `SiFive HiFive Premier P550` (`ESWIN EIC7700X`, HF106C carrier) | 4× `SiFive P550` (13-stage, 3-Wide OoO) @ `1400 MHz` (`performance` governor locked) |
| **ISA / MMU / PMU** | `rv64imafdch_zicsr_zifencei_zca_zcd_zba_zbb_sscofpmf`, `Sv48` | Native `2 MB` HugePages + full `Sscofpmf` hardware PMU (`cycles`, `L1d`, `LLC`, `dTLB`); `jit = off` |
| **Cache Hierarchy** | `32 KiB L1I` + `32 KiB L1D` / `256 KiB` Private L2 / **`4 MiB` Single Shared L3 (ECC)** | Single unified L3 across `cpu0–3`: NVMe MUST stay `rq_affinity = 1`; Ganesha IOQ pool sized to `16` (`4/hart`) |
| **System Memory** | `32,967,232 kB` (`31.4 GiB` usable) LPDDR5-6400, `0` swap | `8 GB` `shared_buffers` pinned in `4,427 × 2 MB` `Sv48` HugePages (`8.65 GiB`), leaving `~22.7 GiB` for OS/Ganesha/Coop |
| **OS & Kernel** | Ubuntu `24.04.5 LTS`, `Linux 6.12.33-1-premier #6 SMP PREEMPT_DYNAMIC riscv64` | `tcp_bbr`, `sch_fq`, `sch_htb`, `sch_fq_codel`, `cls_flower`, `xfs`, `btrfs` all available as loadable modules/built-ins |
| **IOMMU / SMMU** | `arm-smmu-v3` (`50c00000.iommu`): `42-bit IAS/OAS`, `Translated`, **`strict` TLB invalidation** | PCIe NVMe (`Group 5`) sits behind strict SMMU with `max_hw_sectors_kb = 128`: cap synthetic `O_DIRECT` `fio` at `numjobs <= 2` (`QD <= 32×2` random, `QD <= 8×1` `128K` seq) |
| **Boot / Root Media** | `mmcblk0` `116.5 GiB` soldered HS400 eMMC (`DUTB42`, `sdhci-eswin`, `PLIC IRQ 79`) | Keep `mq-deadline` + `read_ahead_kb = 128` (`+18.7%` over `none+512`); add `noatime,nodiratime,commit=60` & `64M` journald cap |
| **Payload NVMe** | `nvme0n1` `1TB WD_BLACK SN850X` (`15b7:5030`, FW `620361WD`, PCIe Gen3 ×4 `8.0 GT/s`, `MDTS=7`, `0` media errors) | Native `4Kn` (`4096 B` LBA); ships with `APST = Enabled` sitting in **`PS 4`** -> disable APST & lock `PS 0` |
| **Dual-LVM Layout** | `vg_braker` (`931.51 GiB`): `lv_pgdata` (`419.18 GiB` `45%VG` XFS) + `lv_nfsvault` (`279.45 GiB` `30%VG` Btrfs) + `232.88 GiB` (`25%VG`) free reserve | Enforces strict `ENOSPC` isolation between PG18 and NFSv4 while preserving online `lvextend` & CoW snapshot headroom |
| **Primary NIC** | `end0` (`50400000.ethernet`, `st_gmac`, `1000Mb/s Full`, `PLIC 61`) + secondary `end1` (`PLIC 70`) | Stock `512/512` rings (max `1024/1024`), stock `rx-usecs = 204 / tx-usecs = 5000` (`5 ms!` TX delay) |
| **Hardware Sensors** | `hwmon0` (`eswin_fan_control`), `hwmon1/2` (dual `pvt`), `hwmon3` (`nvme`), `hwmon4` (`ina226` 12V W/A/V) | Verified live power: `10.13 W` Day-0 storm -> **`9.75 W`** tuned idle (with 4 broker daemons!) -> `11.16–12.31 W` Triple-Play peak |

### 2.2 Root-Cause Postmortem #1 — Initramfs-Baked `fusb303b` IRQ Storm (`862 IRQs/s`) & Vendor `es-bmcd.sh` `bc` Defect

Day-0 `/proc/interrupts` reconnaissance immediately uncovered two silent CPU 0 interrupt leaks on a clean stock node:
1. **`irq/84-fusb303b_interrupt_int_n` Firing `861.7 IRQs/s` (`73,485,278` Cumulative Interrupts!) Despite RVDK Blacklist:**
   * Even though `/etc/modprobe.d/90-rvdk-p550-fusb303b.conf` contained `blacklist fusb303b`, two underlying defects let it fire across every cold reboot:
     1. `lsinitramfs /boot/initrd.img-6.12.33-1-premier | grep fusb` proved `fusb303b.ko.zst` is **baked inside the initramfs**, loading *before* rootfs `/etc/modprobe.d/` is read.
     2. On Linux `6.12.33-1-premier`, the I2C sysfs driver path is `/sys/bus/i2c/drivers/typec_fusb303b` (not `fusb303b`), so live unbind scripts checking only `fusb303b` missed `3-0021`.
   * **Measured Cure (`10 s` Quiescent `perf stat -a` Before vs. After Unbinding `3-0021` + `modprobe -r fusb303b`):**

| 10-Second Quiescent System-Wide Metric | Day-0 Baseline (`fusb303b` Active) | After Unbind + `modprobe -r fusb303b` | Post-Reboot Tuned Broker (PG18 + Ganesha + Coop + Mosquitto Active!) | Net Delta vs. Day-0 |
| :--- | ---: | ---: | ---: | ---: |
| **`fusb303b` IRQ 84 Deltas (10s)** | `8,617` (`861.7/s`) | **`0`** | **`0`** (`fusb303b` unloaded on cold boot) | **`-100.0%`** |
| **Idle CPU Cycles (10s)** | `2,425,725,041` | **`1,122,091,644` (`-53.7%`)** | **`1,290,511,542`** | **`-46.8%`** |
| **Idle Instructions (10s)** | `2,109,790,923` | **`903,315,107` (`-57.2%`)** | **`984,912,982`** | **`-53.3%`** |
| **Idle Context Switches (10s)** | `55,575` (`5,558/s`) | **`4,973` (`-91.1%`, `11.2×` fewer!)** | **`8,180`** | **`-85.3%`** |
| **Idle L1d / dTLB Misses (10s)** | `54.29M` / `2.23M` | **`41.23M` (`-24.1%`) / `1.51M` (`-32.4%`)** | `44.58M` / `1.92M` | `-17.9%` / `-13.6%` |
| **`INA226` 12V Board Power** | `10.125 W` | `10.063 W` | **`9.750 W`** *(after `pvrsrvkm` unload too!)* | **`-375 mW` (`-3.7%`)** |

2. **Vendor `/usr/bin/es-bmcd.sh` Fails to Move `ttyS2` IRQ 14 Off CPU 0 (`bc: not found`):**
   * `systemctl status es-bmcd` logged `/usr/bin/es-bmcd.sh: 18: bc: not found`, causing its retry loop to abort and leave `ttyS2` (`PLIC 102`, `30.6 IRQs/s`, `2.82M` cumulative interrupts) pinned on `CPU 0` directly colliding with `nvme0q0..q4`.
   * **Fix:** `brakerbox-p550-blackdrive-tune.sh` explicitly pins `ttyS2` to `CPUs 1–3` and `mmc0` to `CPU 1` on every boot, keeping `CPU 0` 100% dedicated to NVMe PCI-MSI completions.

---

## 3. Phase 1 — Dual-Media Storage Tuning & Root-Cause Postmortem #2 (`rq_affinity=2` & HS400 eMMC Reversion)

### 3.1 Tier 0 `4Kn` XFS `1TB WD_BLACK SN850X` (`O_DIRECT`, `numjobs <= 2` SMMU-Safe Envelope)
After pre-writing `2 × 1 GiB` sequential written extents (avoiding the XFS unwritten-extent split penalty) and respecting ESWIN `arm-smmu-v3` strict-mode safety bounds (`numjobs <= 2`), we ablated stock queue settings (`APST=1/PS4`, `rqa=1`, `ra=128K`) against `rq_affinity = 2` and final tuned (`APST=0/PS0`, `rqa=1`, `ra=256K`):

| `fio` Workload (`4Kn` XFS, `O_DIRECT`, Pre-Written) | Stock (`APST=1`, `rqa=1`, `ra=128K`) | Ablation: `rq_affinity=2` (Single-L3 SBI IPI Trap) | Final Tuned (`APST=0/PS0`, `rqa=1`, `ra=256K`) | Key Finding |
| :--- | :--- | :--- | :--- | :--- |
| **`1M` Seq Pre-Write (`io_uring`, `16×2`)** | **`2,963.8 MiB/s`** (`3,108 MB/s`) | — | **`2,963.8 MiB/s`** | Full PCIe Gen3 ×4 line saturation |
| **`4K` RandRead (`psync`, `1×2`)** | `92.5 MiB/s` (`23,676 IOPS`, `p99 106.0 µs`) | — | `92.4 MiB/s` (`23,663 IOPS`, `p99 106.0 µs`) | Blocking synchronous floor |
| **`4K` RandRead (`io_uring`, `32×2`)** | **`330.1 MiB/s` (`84,508 IOPS`, `p99 2,310 µs`)** | — | — | **`3.57×`** higher IOPS than `psync` |
| **`4K` RandWrite (`io_uring`, `32×2`)** | **`377.1 MiB/s` (`96,524 IOPS`, `p99 1,614 µs`)** | — | — | Near-100k `4K` write IOPS on `4Kn` XFS |
| **`8K` RandRead (`io_uring`, `32×2`)** | **`754.0 MiB/s` (`96,502 IOPS`, `p99 1,057 µs`)** | `461.3 MiB/s` (`59,046 IOPS`, `-38.8%`) | `rqa=1` retained | Single-LLC `rqa=1` avoids SBI IPIs |
| **`8K` RandWrite (`io_uring`, `32×2`)** | `617.8 MiB/s` (`79,074 IOPS`, `p99 1,876 µs`) | **`311.5 MiB/s` (`39,871 IOPS`, `-49.6%`!)** | **`625.4 MiB/s` (`80,050 IOPS`, `p99 1,515.5 µs`)** | **`-19.2%` p99 tail** vs. stock; `rqa=2` halves write IOPS! |
| **`8K` 70/30 RandRW (`io_uring`, `32×2`)** | `491.4 / 211.7 MiB/s` (`90.0k IOPS`, `p99 1,581 / 2,703 µs`) | — | **`498.1 / 214.4 MiB/s` (`91.2k IOPS`, `p99 897 / 2,277 µs`)** | **`-43.3%` read p99 / `-15.8%` write p99** with `APST=0/PS0` |
| **`128K` SeqRead (`io_uring`, `8×1`)** | **`1,463.0 MiB/s` (`11,703 IOPS`, `p99 651 µs`)** | `1,110.4 MiB/s` (`-24.1%`, `p99 848 µs`) | Safe single-job Gen3 ×4 read ceiling | Consistent with `arm-smmu-v3` strict boundary |
| **`128K` SeqWrite (`io_uring`, `8×1`)** | **`989.0 MiB/s` (`7,911 IOPS`, `p99 1,663 µs`)** | — | — | `128K` single-job sequential write |
| **Buffered SeqRead (`ra` sweep)** | `128K`: `548.2 MiB/s` | — | **`256K`: `551.4 MiB/s`** (`512K`: `552.0 MiB/s`) | Selected `read_ahead_kb = 256` (OLTP/seq knee) |

### 3.2 Root-Cause Postmortem #2 — Honest Reversion of HS400 eMMC `none + ra=512` (`-15.8%` Regression)
Unlike VisionFive 2's microSD card (where `none` + `read_ahead_kb = 512` outperformed `mq-deadline`), benchmarking P550's soldered `128GB` **HS400 eMMC (`mmcblk0`, `sdhci-eswin`, `max_hw_sectors_kb = 512`)** proved the exact opposite:
* **Stock (`mq-deadline`, `rq_affinity = 1`, `read_ahead_kb = 128`):** Direct Write **`174.4 MiB/s`** | Buffered Read **`305.5 MiB/s`**.
* **Ablation (`none`, `rq_affinity = 1`, `read_ahead_kb = 512`):** Direct Write `168.1 MiB/s` (**`-3.6%`**) | Buffered Read `257.3 MiB/s` (**`-15.8%` regression!**).
* **Verdict:** Reverted and locked `mmcblk0` in `/etc/udev/rules.d/61-brakerbox-p550-blackdrive-storage.rules` to **`mq-deadline`, `rq_affinity = 1`, `add_random = 0`, `read_ahead_kb = 128`** (keeping `add_random` strictly before `read_ahead_kb` for Linux 6.12+ forward compatibility), while remounting `/` with `noatime,nodiratime,commit=60` and capping journald at `64M` for eMMC flash endurance.

---

## 4. Phase 2 — `st_gmac` 1GbE Tuning, `RPS`/`RFS` Ablation & 4-Hart PLIC IRQ Isolation

Driving `ping` (`50` packets) and `iperf3` (`1-stream` and `4-stream bidirectional`) from the `2.5GbE` x86_64 `MuleBox` into `end0` (`st_gmac`, `1GbE`) proved why stock `512/512` rings and `rx-usecs = 204 / tx-usecs = 5000` (`5 ms!`) crippled latency and full-duplex scaling:

| `end0` Configuration (`Linux 6.12.33`) | Ping RTT (min / avg / max / mdev) | `1s` IN (Mbps / retr) | `1s` OUT (Mbps / retr) | `4s` Bidir IN / OUT (Aggregate) | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Stock (`512/512`, `204/5000/25`, `cubic`, `RPS=0`)** | `0.120 / 0.198 / 0.409 / 0.046 ms` | `941.3 / 0` | `940.9 / 0` | `656.1 / 935.6` (`1,591.7 Mbps`) | Inbound collapses `-30%` under full duplex |
| **Config A (`1024/1024`, `32/128/16`, `BBR+fq`, `RPS=0`)** | **`0.085 / 0.137 / 0.191 / 0.023 ms`** | **`941.4 / 0`** | **`940.9 / 0`** | `757.2 / 746.3` (`1,503.5 Mbps`, `0` retr) | **`-30.8%` RTT, `-50%` jitter**; single CPU2 caps bidir |
| **Config B2 (`1024/1024`, `32/128/16`, `BBR+fq`, `RPS=e, RFS=0`)** | `0.090 / 0.146 / 0.235 / 0.029 ms` | `909.8 / 2,039` | `941.0 / 1` | `862.9 / 880.1` (`1,743.0 Mbps`, `0` retr) | `+240 Mbps` full-duplex over `RPS=0` |
| **WINNER — Config B (`1024/1024`, `32/128/16`, `BBR+fq`, `RPS=e, RFS=32768`)** | **`0.082 / 0.139 / 0.272 / 0.030 ms`** | `869.4 / 2,282` | **`940.9 / 0`** | **`927.5 / 929.2` (`1,856.7 Mbps`!)** | **`+41.4%` bidir RX (`98.6%` 1GbE full-duplex line rate!)**, `0` GMAC overflows |

* **Why Config B (`RPS=e`, `RFS=32768`) Wins for `BrakerBox`:** Every real `BrakerBox` workload is multi-connection (`pgbench c=16`, `NFSv4.2 nconnect=4`, `PigeonCoop 16 clients`). Spreading `end0` softirqs across `CPUs 1–3` (`0xe`, strictly off `CPU 0`) unlocked **`1,856.7 Mbps` full duplex (`+41.4%` RX over stock)** while holding `0.139 ms` avg RTT (`-29.8%` vs. stock) and **`0` host `rx_gmac_overflow` / `rx_missed_cntr`**.
* **4-Hart PLIC IRQ Isolation:** `CPU 0` = `nvme0q0..q4` PCI-MSI (`100%` isolated) | `CPU 1` = `mmc0` eMMC + `xhci-hcd:usb3` | `CPUs 1–3` = `ttyS2` (`es-bmcd`) | `CPU 2` = `end0` | `CPU 3` = `end1` + `xhci-hcd:usb1`.

---

## 5. Phase 3 — PostgreSQL 18.7 `io_uring`, `wal_compression=lz4` Proof & 54-Pass `Sscofpmf` Showdown

### 5.1 Prebuilt `rvdk-v2` PG 18.7, `Sv48` HugePages, `rdtime` & `wal_compression` Ablation
* **Binary & Timing Provenance:** Provisioned verified `rvdk-v2` `postgresql-18` (`18.7-1.pgdg24.04+5`, GCC `13.3.0`, linked against `liburing.so.2`). `pg_test_timing -d 3` measured **`359.71 ns/loop`** (`99.99% < 2 µs` via RISC-V `rdtime`), confirming negligible overhead for `track_io_timing = on`.
* **Exact `Sv48` 2MB HugePages:** Querying `postgres -C shared_memory_size_in_huge_pages` with tuned `shared_buffers = 8GB`, `max_connections = 250`, `max_worker_processes = 12`, and `io_max_concurrency = 128` returned **`4,283`** exact pages; reserving `vm.nr_hugepages = 4427` (`+3% + 16` headroom) locked **`huge_pages = on` (`huge_pages_status = on`)**.
* **Root-Cause Postmortem #3 — Scalar `1.4 GHz` P550 `wal_compression = zstd` CPU Tax (`Scale 100`, `c=16`, `30s` Immediately Post-`CHECKPOINT`):**

| `wal_compression` | Post-Checkpoint OLTP TPS | Avg Latency | WAL Generated (`30s`) | Compression vs. `off` | Delta vs. Stock `zstd` |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **`zstd`** *(Stock RVDK default)* | `1,959.7 TPS` | `8.164 ms` | `83.7 MiB` | `6.57×` | Baseline (CPU-bound FPI compression) |
| **`lz4`** *(Selected BlackDrive Winner!)* | **`2,267.6 TPS`** | **`7.056 ms`** | **`136.9 MiB`** | **`4.02×` (`-75.1%` writes)** | **`+15.7%` TPS / `-13.6%` latency (`97.6%` of `off`!)** |
| `off` *(Uncompressed)* | `2,323.3 TPS` | `6.887 ms` | `549.8 MiB` | `1.00×` | `4.02×` heavier NVMe WAL wear for only `+2.5%` TPS |

### 5.2 Remote OLTP Scaling (`pgbench -M prepared` from External `MuleBox` over 1GbE)

| Working Set & Clients | Stock PG 18.7 RW TPS (Latency) | Tuned BlackDrive (`lz4`, `huge_pages=on`, VIP QoS) RW TPS (Latency) | RW Delta | Stock RO TPS | Tuned RO TPS (w/ `track_io_timing=on`) |
| :--- | :--- | :--- | ---: | :--- | :--- |
| **Scale 100 (`~1.5 GB`) `c=1`** | `399.2 (2.505 ms)` | **`470.2 (2.127 ms)`** | **`+17.8%`** | `3,817.8 (0.262 ms)` | `3,387.1 (0.295 ms)` |
| **Scale 100 `c=4`** | `1,519.6 (2.632 ms)` | **`1,691.4 (2.365 ms)`** | **`+11.3%`** | `14,112.0 (0.283 ms)` | `13,058.2 (0.306 ms)` |
| **Scale 100 `c=8`** | `2,043.6 (3.915 ms)` | **`2,261.4 (3.538 ms)`** | **`+10.7%`** | `18,960.4 (0.422 ms)` | `18,271.0 (0.438 ms)` |
| **Scale 100 `c=16` *(Peak!)*** | `2,206.0 (7.253 ms)` | **`2,460.9 (6.502 ms)`** | **`+11.6%`** | **`19,368.9 (0.826 ms)`** | `18,959.8 (0.844 ms)` |
| **Scale 100 `c=32`** | `2,064.3 (15.501 ms)` | **`2,254.2 (14.196 ms)`** | **`+9.2%`** | `17,979.4 (1.780 ms)` | `17,620.3 (1.816 ms)` |
| **Scale 1000 (`~15 GB`) `c=8`** | — | **`2,029.4 (3.942 ms)`** | `82.5%` of S100 | — | `13,343.8 (0.600 ms)` |
| **Scale 1000 `c=16` *(Peak!)*** | — | **`2,234.5 (7.160 ms)`** | **`90.8%` of S100!** | — | **`14,254.5 (1.122 ms)`** |
| **Scale 1000 `c=32`** | — | **`2,098.9 (15.246 ms)`** | `85.3%` of S100 | — | `13,614.3 (2.350 ms)` |

### 5.3 Canonical 50M-Row (`11 GB`) Seed, `io_combine_limit` Ablation & 54-Pass `Sscofpmf` Showdown
* **Deterministic 50M-Row Seed (`brakerrak bench seed --rows 50000000 --workers 4`):** `400 s` parallel insert (`125.0k rows/s`) + **`93 s` B-Tree build** (`537.6k keys/s` — **`-37.6%` faster than `BlackVault`'s `149 s`** with `zstd`!) + `141 s` `VACUUM (FREEZE, ANALYZE) + CHECKPOINT` = `10m 46s` (`10 GB` heap + `339 MB` index = `11 GB`).
* **Cold-Cache `io_combine_limit` Ablation (`io_uring`, `eic=32`, ESWIN `max_hw_sectors_kb=128`):**
  * `64kB`: Seq `44,443.2 ms` | Bitmap `26,303.4 ms`
  * `128kB` *(PG 18 default)*: Seq `43,619.7 ms` | Bitmap `26,850.5 ms`
  * **`256kB` *(BlackDrive Default)*:** Seq `43,838.1 ms` | Bitmap **`26,744.7 ms`** (`-0.4%` vs `128kB`, halves SQE syscalls while avoiding `512kB` sparse over-fetch)
  * `512kB` *(available via `io_max_combine_limit = 512kB`)*: Seq `43,398.6 ms` | Bitmap `27,310.3 ms` (`+1.7%` Bitmap regression)
* **Complete 54-Pass `N = 3` Cold-Cache Matrix (`seed = 20261223`, PyArrow + `Sscofpmf` Hardware PMU):**

| Workload (`50M` Rows, Cold Cache, `N=3`) | `io_method` & Mode | EIC | P50 Exec (ms) | Stddev (ms) | NVMe Read (MiB/s) | I/O Read Wait (ms) | HW IPC | Context Switches | L1d Misses | LLC Misses | dTLB Misses |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Bitmap Heap Scan (`991.8k` blks)** | `sync` (strict blocking) | `0` | `33,100.49` | `198.14` | `314.1` | `23,743.0` | `0.67` | `34,974` | `4.04B` | `32.6M` | `86.4M` |
| **Bitmap Heap Scan (`991.8k` blks)** | `sync` (`posix_fadvise`) | `16` | `40,263.93` | `2,159.76` | `193.1` | `19,654.2` | `0.72` | `25,820` | `4.41B` | `46.5M` | `129.9M` |
| **Bitmap Heap Scan (`991.8k` blks)** | `sync` (`posix_fadvise`) | `32` | `41,123.12` | `976.41` | `189.1` | `20,184.8` | `0.71` | `25,477` | `4.43B` | `46.1M` | `138.4M` |
| **Bitmap Heap Scan (`991.8k` blks)** | **`worker` (`io_workers=4`)** | `16` | `19,278.82` | `75.44` | `407.3` | `6,427.1` | `0.69` | `568,754` | `4.66B` | `58.9M` | `152.8M` |
| **Bitmap Heap Scan (`991.8k` blks)** | **`worker` (`io_workers=4`)** | **`32`** | **`18,852.35`** | **`62.18`** | **`416.2`** | **`5,540.8`** | `0.68` | `533,857` | `4.63B` | `56.7M` | `155.6M` |
| **Bitmap Heap Scan (`991.8k` blks)** | **`io_uring` (buffered)** | **`16`** | **`26,442.14`** | `398.94` | **`357.5`** | `9,618.2` | `0.63` | `495,040` | `4.73B` | `43.1M` | `133.8M` |
| **Bitmap Heap Scan (`991.8k` blks)** | `io_uring` (buffered) | `32` | `26,981.45` | `242.16` | `328.2` | `11,716.6` | `0.61` | `565,480` | `4.88B` | `48.6M` | `152.6M` |
| **Bitmap Heap Scan (`991.8k` blks)** | `io_uring + O_DIRECT` | `16` | `44,039.67` | `2,557.53` | `175.0` | `15,489.1` | `0.57` | `25,615` | `2.84B` | `43.3M` | `129.2M` |
| **Bitmap Heap Scan (`991.8k` blks)** | **`io_uring + O_DIRECT`** | **`32`** | `39,720.01` | **`56.88`** | `193.9` | `15,131.7` | `0.56` | **`26,125`** | **`2.70B`** | `43.9M` | `133.6M` |
| **Parallel Seq Scan (`1.35M` blks)** | `sync` (kernel readahead) | `0` | `36,737.01` | `493.24` | `285.5` | `33,527.7` | `0.84` | `23,709` | `5.42B` | `56.3M` | `416.7M` |
| **Parallel Seq Scan (`1.35M` blks)** | `sync` (`posix_fadvise`) | `32` | `37,701.39` | `696.03` | `278.2` | `35,757.6` | `0.82` | `25,038` | `5.34B` | `47.6M` | `540.7M` |
| **Parallel Seq Scan (`1.35M` blks)** | `worker` (`io_workers=4`) | `32` | `40,914.47` | `574.02` | `256.5` | `357.0` | `0.78` | `183,571` | `5.40B` | `69.6M` | `562.0M` |
| **Parallel Seq Scan (`1.35M` blks)** | `io_uring` (buffered) | `32` | `43,186.77` | `489.06` | `243.1` | `22,946.7` | `0.72` | `101,516` | `5.22B` | `36.0M` | `540.5M` |
| **Parallel Seq Scan (`1.35M` blks)** | **`io_uring + O_DIRECT`** | **`32`** | **`36,337.12`** | **`30.94`** | **`288.6`** | `21,327.3` | **`0.83`** | **`19,977`** | **`2.87B`** | **`39.1M`** | `537.5M` |

* **Hardware PMU Physics:** `io_uring + O_DIRECT (eic=32)` won **Parallel Seq Scan overall (`36.34 s`, `σ = 30.9 ms`)** while eliminating **`2.35 billion` L1d cache misses (`-45.0%`)** and **`-80.3%` context switches** vs. buffered `io_uring` (and **`-44.7%` L1d misses / `-95.4%` context switches** on Bitmap Scan). On cold scattered Bitmap Scans, `worker (io_workers=4, eic=32)` achieved **`18.85 s` (`2.18×` vs. `sync eic=32`)**, while buffered `io_uring (eic=16)` delivered **`26.44 s` (`1.56×` vs. `sync eic=32`)** and remains the canonical production default (`io_method = io_uring`) for zero-IPC-overhead mixed OLTP/streaming workloads.

---

## 6. Phase 4 — NFS-Ganesha 4.3 `RPC_Ioq_ThrdMax` Cliff Postmortem & `PigeonCoop` Saturation

### 6.1 Root-Cause Postmortem #4 — The `RPC_Ioq_ThrdMax >= 64` `FILE_SYNC4` Cliff on 4-Hart P550 + NVMe Btrfs
Stock RVDK `/etc/ganesha/ganesha.conf` emitted 3 startup config warnings (`Deprecated parameter Nb_Worker`, `Unknown parameter Chunks_LWMark`, missing `CLIENT { Protocols = 4; }`) and left legacy NFSv2/v3 `rpcbind` (`:111`) and `nfs-ganesha-lock` running.

Applying `BlackVault`'s `RPC_Ioq_ThrdMax = 256` directly to NVMe-backed Btrfs `/mnt/nfs_vault` immediately triggered an unexpected **`-50.9%` collapse** on `4K FILE_SYNC4` random writes (`2,517 → 1,235 IOPS`, `p99 22.68 → 44.30 ms`) and `-6.0%` slower `1M` sequential reads (`107.0 → 100.6 MiB/s`). A controlled single-variable sweep on a single pre-conditioned `512 MiB` file (`NFSv4.2 nconnect=4`, `1 MiB` `rsize`/`wsize`, `Btrfs compress=zstd:1`, `MemoryHigh = 6G`) exposed a sharp step-function cliff between `32` and `64` threads:

| `RPC_Ioq_ThrdMax` (Warning-Free Ganesha 4.3, `NParts=17`, `MemHigh=6G`) | `4K` RandRead (`QD=32×2`) | `4K` RandWrite (`FILE_SYNC4`, `QD=16×2`) | `1M` Seq Write / Read | `memory.events high` | Verdict |
| :--- | :--- | :--- | :--- | ---: | :--- |
| Stock RVDK (`Nb_Worker=16` ignored, `zstd:3`, 3 warnings) | `60.3 MiB/s` (`15,431 IOPS`, `p99 8.22 ms`) | `9.8 MiB/s` (`2,517 IOPS`, `p99 22.68 ms`) | `106.0` / `107.0 MiB/s` | `0` (unbounded) | Legacy `:111` open + 3 warnings |
| **`16` *(4 threads/hart — PARETO WINNER!)*** | **`71.2 MiB/s` (`18,224 IOPS`, `p99 7.77 ms`, `+18.1%`!)** | **`9.8 MiB/s` (`2,504 IOPS`, `p99 22.41 ms`, `2.06×` vs `256`!)** | **`106.2` / `106.3 MiB/s` (`p99 1.55 / 80.2 ms`)** | **`0`** | **Fits in 4 MiB L3; zero Btrfs sync cliff!** |
| `32` *(8 threads/hart)* | `62.0 MiB/s` (`15,859 IOPS`, `p99 8.36 ms`) | `10.0 MiB/s` (`2,569 IOPS`, `p99 22.15 ms`) | `104.2` / `99.4 MiB/s` | `0` | `-13%` slower `4K` read vs. `16` |
| `64` *(16 threads/hart — CLIFF!)* | `60.9 MiB/s` (`15,572 IOPS`, `p99 8.59 ms`) | **`4.8 MiB/s` (`1,221 IOPS`, `p99 49.02 ms`, `-52.5%`!)** | — | `0` | `btrfs_sync_file()` mutex convoy |
| `256` *(64 threads/hart — `BlackVault` value)* | `61.5 MiB/s` (`15,730 IOPS`, `p99 8.36 ms`) | **`4.8 MiB/s` (`1,215 IOPS`, `p99 45.35 ms`, `-52.7%`!)** | `104.1` / `100.6 MiB/s` | `0` | Severe 4-hart L3 + Btrfs lock thrash |

* **Zero Pass-2 Oscillation Architecture:** `brakerbox-p550-blackdrive.sh` leaves RVDK's `/etc/ganesha/ganesha.conf` untouched, dynamically renders its `EXPORT` blocks into `/etc/ganesha/ganesha-blackdrive.conf` (`RPC_Ioq_ThrdMax = 16`), overrides `ExecStart=` with `-C` (`Type=forking` compatible!) + `MemoryHigh=6G` (`3G` on 16GB), masks `rpcbind` & `nfs-ganesha-lock`, and logs **`0` config warnings**.

### 6.2 `PigeonCoop` (`6c03857`) Least-Privilege RBAC & MQTT Firehose Saturation Proof
Deployed static pure-Go `pigeoncoop` (`CGO_ENABLED=0 GOOS=linux GOARCH=riscv64 GORISCV64=rva20u64`, `12 MiB`) on TCP `:1884` (authenticated `edge_username`/`edge_password` enforcing `pigeoneer-<node_id>` client isolation, preserving loopback `127.0.0.1:1883` Mosquitto) running steady-state strictly as least-privilege `ctd_ingestor` (`16` remote publishers, `15 s` per tier):

| `PigeonCoop` Profile | Target Rate | Published (`15s`) | Committed in PG 18.7 | Sustained Commit Rate | Delivery | Peak RSS |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| Baseline (`batch=250, flush=100ms, q=16k, conns=16/2`) | `4,000 ev/s` | `60,016` | `60,016` | `4,001.1 rows/s` | `100.00%` | `21.1 MiB` |
| Baseline *(Zero-Drop Ceiling)* | `8,000 ev/s` | `120,010` | `120,010` | `8,000.7 rows/s` | `100.00%` | `22.0 MiB` |
| Baseline *(Oversubscribed — Peak)* | `12,000 ev/s` | `180,000` | `157,578` | `10,505.2 rows/s` | `87.54%` | `23.6 MiB` |
| Baseline *(Queue Thrash)* | `16,000 ev/s` | `239,992` | `144,824` | `9,654.9 rows/s` | `60.35%` | `25.1 MiB` |
| **Tuned (`batch=4000, flush=50ms, q=131072, conns=24/6, gpu/npu=false, GOMEMLIMIT=512MiB`)** | `8,000 ev/s` | `120,000` | `120,000` | `8,000.0 rows/s` | `100.00%` | `25.5 MiB` |
| **Tuned *(Zero-Drop Ceiling: `+50.0%`!)*** | **`12,000 ev/s`** | **`179,990`** | **`179,990`** | **`11,999.3 rows/s`** | **`100.00%`** | **`32.0 MiB`** |
| **Tuned *(1.33× Oversubscribed)*** | `16,000 ev/s` | `239,987` | `219,656` | `14,643.7 rows/s` | `91.53%` | `43.6 MiB` |
| **Tuned *(Peak Commit Rate: `+40.4%` vs. Baseline!)*** | **`20,000 ev/s`** | **`299,972`** | **`221,275`** | **`14,751.7 rows/s`** | `73.77%` | **`52.8 MiB`** |

---

## 7. Phase 5 — Combined "BlackDrive Triple-Play" Contention, `tc` QoS Ablation & 1 Hz Thermal/Power Soak

Launching all three production workloads simultaneously from the external `MuleBox` — **PG 18.7 `Scale 1000` (`~15 GB`, `c=16`, TPC-B RW)** + **NFS-Ganesha 4.3 `/mnt/nfs_vault` `1M` Streaming (same `SN850X` NVMe!)** + **`PigeonCoop` `4,000 ev/s` CTD Firehose** — revealed a major architectural win for Layer-4 `tc htb + fq_codel + cls_flower` on NVMe-backed `BlackDrive`:

| Contention Experiment (`PG18 S1000 c=16` + `NFS 1M` + `Coop 4k ev/s`) | PG 18.7 OLTP (`c=16`) | NFS-Ganesha 4.3 (`1M`) | `PigeonCoop` (`4k ev/s`) | Verified 1 Hz Telemetry & QoS Proof |
| :--- | :--- | :--- | :--- | :--- |
| **Standalone Baselines** | `2,234.5 TPS (7.16 ms)` | `106.2 W / 106.3 R MiB/s` | `12,000 ev/s (100.0%)` | Uncontended subsystem ceilings |
| **Duplex Triple-Play — Unshaped (`BBR+fq`, `30s`)** | `117.4 TPS (136.3 ms)` *(45s: `136.1`)* | `R=122.8 / W=125.8 MiB/s` | **`117,912` (`3,587.7/s`, stalled `+2.87s`!)** | Unshaped duplex NFS burst starves MQTT TCP ACKs; `11.21 W` avg / `12.31 W` peak |
| **Duplex Triple-Play — `tc htb 985mbit` (`30s`)** | `115.1 TPS (139.1 ms)` | `R=97.9 / W=100.1 MiB/s` (`198 MiB/s` duplex) | **`120,016/120,016` (`4,000.1/s`, `100.00%`, `0` stall!)** | **`0` VIP drops (`109,517` pkts)**, `11.36 W` avg / `12.12 W` peak, `PVT2 <= 38.75 °C` |
| **Egress Triple-Play — Unshaped (`BBR+fq`, `30s`)** | `696.0 TPS (22.99 ms)` *(Run 1: `671.0`)* | `R=76.7 MiB/s (p99 143.7 ms)` | `120,015/120,015` (`100.00%`) | `11.20 W` avg / `11.56 W` peak, `Load1m=12.16` |
| **Egress Triple-Play — `tc htb 985mbit` (`30s`)** | **`718.6 TPS (22.26 ms)` (`+3.2%`!)** *(Run 1: `686.0`, `+2.2%`)* | **`R=76.8 MiB/s` (zero NFS loss!)** | **`120,016/120,016` (`4,000.1/s`, `100.00%`)** | **`0` VIP drops (`309,822` pkts)**, `37,764` Bulk overlimits, `11.16 W` avg / `11.50 W` peak |

* **Why Layer-4 `tc` Improved `BlackDrive` (Unlike `BlackVault`):** Because `BlackDrive` runs `RPC_Ioq_ThrdMax = 16`, `wal_compression = lz4`, single-NIC `end0` (no `bond0` tax), and `fusb303b = off`, peak load stayed at `Load1m = 12.1–13.3` (less than half `BlackVault`'s `26.6`), giving P550 sufficient CPU headroom for `cls_flower + htb + fq_codel` (`r2q 1000`, warning-free quanta `60k/40k/20k`) to **eliminate Duplex MQTT ACK stalls (`3,588 → 4,000.1 ev/s`) AND boost Egress PG 18.7 OLTP (`+2.2%` to `+3.2%`) with `0` VIP packet drops**!
* **100.0% 4-Hart IRQ Isolation Verified Live During 45s Triple-Play:** `nvme0q0..q4` `[48,936..59,991, 0, 0, 0]` (`100%` CPU 0) | `mmc0` `[0, 515..1,006, 0, 0]` (`100%` CPU 1) | `ttyS2` `[0, 1,122..2,040, 0, 0]` (`100%` CPU 1) | `end0` `[0, 0, 359,132..819,315, 0]` (`100%` CPU 2) | `memory.events high = 0` | `rx_gmac_overflow = 0` | `NVMe = 26.85–27.85 °C` | `PVT1/2 = 35.45–38.98 °C`.

---

## 8. Phase 6 — Edition Compilation, Root-Cause Postmortem #5 (Cold-Reboot Cycle) & Day-1 ORT

### 8.1 Root-Cause Postmortem #5 — Two Real Cold-Boot Bugs Caught & Cured on Bare Metal
Compiling all 6 layers into `brakerbox-p550-blackdrive.sh` achieved **`71 [SKIP]`** (`15/15 [SKIP]` in Stage 5F) on Pass 2 immediately — **yet Cold Reboot #1 (`56 s`) exposed two subtle systemd defects that live runtime testing alone could never have caught:**
1. **`NetworkManager-wait-online.service` Stalled Boot for `>91 s` on Unconfigured Secondary `end1`:** With `end0` online via DHCP and secondary `end1` physically linked without a DHCP lease, Ubuntu's default `nm-online -s -q` waited endlessly for `end1` (`connecting (getting IP configuration)`), blocking `network-online.target`, `multi-user.target`, `pigeoncoop.service`, `eic7700x-irq-affinity.service`, and `brakerbox-p550-blackdrive-tune.service`.
   * **Fix:** Added `/etc/systemd/system/NetworkManager-wait-online.service.d/95-brakerbox-p550-blackdrive.conf` overriding `ExecStart=/usr/bin/nm-online -q -t 15` (returns `< 1 s` as soon as `end0` is online!).
2. **Transitive Systemd Ordering Cycle Through `eic7700x-irq-affinity.service`:** On Cold Reboot #2 (`55 s`), `pigeoncoop` and `eic7700x-irq-affinity` started immediately, but `brakerbox-p550-blackdrive-tune.service` was still dropped because upstream RVDK's `eic7700x-irq-affinity.service` declares `After=multi-user.target` — creating a transitive cycle (`multi-user.target → brakerbox-p550-blackdrive-tune → eic7700x-irq-affinity → multi-user.target`).
   * **Fix:** Ordered `brakerbox-p550-blackdrive-tune.service` cleanly as `After=network-online.target local-fs.target` (compatible with RVDK's identical `end0 → CPU 2` pin).

### 8.2 Cold Reboot #3 & Day-1 ORT Proof (`60 s` Boot-to-SSH)
* **System State:** `running` (`9/9` services `active`: `postgresql@18-main`, `nfs-ganesha`, `pigeoncoop`, `mosquitto`, `es-bmcd`, `fancontrol`, `eic7700x-irq-affinity`, `brakerbox-p550-blackdrive-tune`, `ssh`).
* **Hardware & Kernel State:** `fusb303b_loaded = NO` | `nvme0` `APST = 0x00000000`, `PS = 0x00000000`, `4Kn`, `[none]`, `rqa = 1`, `ra = 256 KiB` | `mmcblk0` `[mq-deadline]`, `rqa = 1`, `ra = 128 KiB`, `/` `noatime,nodiratime,commit=60` | `/mnt/nfs_vault` `compress=zstd:1,noatime,nodiratime` | `end0` `1024/1024` rings, `rx=32 / tx=128 µs / 16 frames`, `rps=e`, `rfs=32768`, `bbr`, `htb 1:` (`2ms` VIP / `5ms` Bulk) | IRQs `mmc0=1`, `ttyS2=1-3`, `end0=2`, `end1=3`.
* **Services:** PG `18.7` (`io_uring`, `lz4`, `256kB`, `huge_pages_status=on`, `4427` HugePages, `max_worker_processes=12`, `max_connections=250`), Ganesha `4.3` (`RPC_Ioq_ThrdMax=16`, **`0` config warnings**, `:111` closed), `PigeonCoop` (`:1884` active).
* **Quiescent Power & Day-1 ORT:** **`9.75 W`** (`INA226`), `34.51 / 34.98 °C` (`PVT1/2`), `26.85 °C` (`NVMe`), `2,363 RPM` Fan, **`13/13 [PASS]`** on `sudo brakerrak ort --stage day1-post-forge`.

---

## 9. Diagnostic Quick-Reference & Transferable Study Principles

| Diagnostic Question | Authoritative Live Probe Command | What to Look For |
| :--- | :--- | :--- |
| Did initramfs reload `fusb303b` after reboot? | `lsmod \| grep fusb303b; grep fusb303b /proc/interrupts` | Must return empty (`install fusb303b /bin/false` + runtime `typec_fusb303b` unbind) |
| Are all 4 harts strictly isolated off `CPU 0`? | `grep -E "nvme0q\|mmc0\|ttyS2\|end0\|end1" /proc/interrupts` | `nvme0q*` on `CPU 0`; `mmc0` on `CPU 1`; `ttyS2` on `CPU 1–3`; `end0` on `CPU 2`; `end1` on `CPU 3` |
| Is `nvme0n1` staying on `rq_affinity=1` & `PS 0`? | `cat /sys/block/nvme0n1/queue/{rq_affinity,read_ahead_kb} && sudo nvme get-feature /dev/nvme0 -f 0x0c -f 0x02` | `rq_affinity = 1`, `read_ahead_kb = 256`, `APST = 0x00000000`, `PS = 0x00000000` (never `rq_affinity=2` on single-L3 P550) |
| Is HS400 eMMC staying on `mq-deadline` + `128K`? | `cat /sys/block/mmcblk0/queue/{scheduler,read_ahead_kb}` | `[mq-deadline]` and `128` (`none + 512K` regresses HS400 buffered reads `-15.8%`) |
| Is PostgreSQL 18.7 using `lz4` & locked `Sv48` HugePages? | `sudo -u postgres psql -c "SHOW io_method; SHOW wal_compression; SHOW huge_pages_status; SHOW max_worker_processes;"` | `io_uring`, `lz4`, `on` (`4,427` pages on 32GB), `12` workers |
| Is Ganesha 4.3 warning-free & below the `FILE_SYNC4` cliff? | `grep -E "RPC_Ioq_ThrdMax" /etc/ganesha/ganesha-blackdrive.conf && grep -iE "Unknown\|Deprecated" /var/log/ganesha/ganesha.log` | `RPC_Ioq_ThrdMax = 16` (`>= 64` halves NVMe Btrfs sync writes!), zero log warnings, `memory.events high = 0` |
| Is secondary `end1` stalling `network-online.target`? | `systemctl is-system-running && systemctl is-active brakerbox-p550-blackdrive-tune pigeoncoop` | `running` within ~60s of cold boot; `95-brakerbox-p550-blackdrive.conf` sets `nm-online -q -t 15` |

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
