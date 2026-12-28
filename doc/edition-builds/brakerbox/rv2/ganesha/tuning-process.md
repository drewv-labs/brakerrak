<div align="center">

# BrakerBox-RV2:Ganesha — Tuning, Diagnosis & Validation Engineering Log

*Bare-Metal Systems Engineering Record for `Orange Pi RV2` (`SpacemiT K1 / Ky X1`) Pure Userspace NFS-Ganesha 6.5 (`FSAL_VFS`, `4Kn` XFS) Mixed-Pipeline Edge File Server Edition*

</div>

---

## 1. Document Purpose & Experimental Method

This document is the complete bare-metal engineering record behind the compiled **`BrakerBox-RV2:Ganesha`** Race-Car edition ([build.md](./build.md) | [brakerbox-rv2-ganesha.sh](../../../../../src/deeptune/brakerbox-rv2-ganesha.sh)). It documents the clean silicon baseline transition, Phase 1 single-variable storage/filesystem/compression, `nfs-ganesha 6.5-5` vs. `9.14-1~bpo13+1` backports, `x1_emac` / `swiotlb` networking, internal Ganesha `MDCACHE`/`ACL`/`Delegations`/`RPC_Ioq_ThrdMax`/`vm.dirty` ablations, the decisive 3-way over-the-wire backend filesystem shootout (`Btrfs zstd:1 -m dup` vs. `Btrfs zstd:1 -m single` vs. `4Kn` XFS), the 60 s 4-lane simultaneous mixed-pipeline stress soak with `riscv-pmu-sbi` hardware counters, five root-cause postmortems, Phase 2 Race-Car bloat trimming and zero-regression parity verification, and Phase 3 DeepTune compilation, Pass-2 idempotency, real cold-reboot persistence, `9/9 [PASS]` Day-1 ORT, and the `190 MiB` hygiene-audited Golden Image capture.

### Core Experimental Invariants
1. **Strict Three-Phase Discipline:** Phase 1 completed every bare-metal storage, network, Ganesha, and 4-lane mixed-pipeline soak ablation and locked the `4Kn` XFS + `NFS-Ganesha 6.5-5` architecture *before* Phase 2 trimmed a single package. Phase 3 compiled `brakerbox-rv2-ganesha.sh`, verified Pass-2 idempotency, cold-reboot persistence, and Day-1 ORT, and captured the Golden Image only *after* Phase 2 parity passed.
2. **External RISC-V Load Generation:** All LAN `ping`, `iperf3`, single-lane NFSv4.2 (`fio`), `noac` (`lookupcache=none`) metadata, and 60 s 4-lane simultaneous mixed-pipeline stress soaks were driven over switched 1GbE LAN from an external bare-metal **`Milk-V Titan V1.2`** load generator (`UltraRISC UR-DP1000`, 8× 4-Wide OoO harts @ `2.0 GHz`, `64 GiB` DDR4 ECC), ensuring zero client CPU contention on the `Orange Pi RV2` device under test.
3. **Cold-Cache & Contention-Free Discipline:** Every benchmark pass dropped server caches (`sync && echo 3 > /proc/sys/vm/drop_caches`) and guarded the shared 1GbE load generator against concurrent runs, automatically discarding and retrying any overlapping sample.
4. **Honest Measurement Over Cargo-Culting:** Every candidate optimization — including `Btrfs zstd:3/zstd:1/lzo`, `Btrfs notreelog`, `Btrfs -m single`, `nfs-ganesha 9.14-1~bpo13+1` backports, `16 MiB` TCP buffers, `RPS=70`, `Delegations = Read`, `nconnect = 8`, `RPC_Ioq_ThrdMax = 16`, and `vm.dirty` extremes (`32M/128M`, `128M/512M`) — was empirically tested on real `SpacemiT K1` silicon and **reverted whenever it regressed throughput, tail latency, or stability**.

---

## 2. Phase 0 — Silicon Reconnaissance & Clean Pure-Ganesha Baseline

### 2.1 Bare-Metal Platform Provenance (`Orange Pi RV2`)

| Subsystem | Observed Hardware / Kernel Property | Pure-NFS `Ganesha` Implication |
| :--- | :--- | :--- |
| **Board / SoC** | `Orange Pi RV2` (`ky x1 orangepi-rv2 board`, `SpacemiT K1 / Ky X1`) | 8× 2-Wide In-Order `X60` harts @ `1.6 GHz` (`performance`), `Sv39` MMU, `rv64imafdcv_zba_zbb_zbc_zbs_sscofpmf` |
| **Cache Hierarchy** | `32 KiB L1I + 32 KiB L1D` per hart; **dual `512 KiB` shared Cluster L2** (`cpu0–3` L2_0, `cpu4–7` L2_1); **no L3/SLC** | `1 MiB` total L2 makes dual-cluster IRQ isolation (`CPU 0` NVMe vs. `CPU 4` microSD vs. `CPU 7` NIC + `CPUs 5–6` RPS) critical |
| **System Memory** | `8 GB` LPDDR4X (`7,836 MiB` / `8,024,488 kB` usable, `0` swap) | Split map: `2 GiB DMA32` + `6 GiB Normal`; reclaiming `vm.nr_hugepages = 1695 → 0` unlocks **`7,407–7,497 MiB` `MemAvailable`** for Linux VFS page cache & `200k` `MDCACHE` |
| **OS & Kernel** | Debian 13 Trixie (`Orange Pi 1.0.0 Trixie`), `Linux 6.6.63-ky riscv64` | Built-in `xfs`, `cubic`, `sch_fq_codel`, `riscv-pmu-sbi`; omits `CONFIG_TCP_CONG_BBR`; requires `esos.elf` RCPU firmware (`103,196 B`) |
| **Boot Media** | `64 GB` SDR104 microSD (`mmcblk0p1`, `ext4` `/`, `rvdk_sd_root`) | Isolated from payload NVMe; `none / rq_affinity=2 / add_random=0 / ra=512 KiB`, `noatime,nodiratime`, `64M` journald |
| **Tier 0 Payload (`0001:01:00.0`)** | **`1 TB WD_BLACK SN7100`** (`15b7:5045`, FW `7615M0WD`, `nvme0n1`) | PCIe Gen2 ×2 (`5.0 GT/s ×2`), DRAM-less **`64 MiB` HMB**, `MDTS=7` (`512 KiB`), native **`4Kn` (`4096 B` LBA)**, `APST=0/PS0` locked |
| **Secondary M.2 (`0002:01:00.0`)** | Discrete `Hailo-8` M.2 NPU (`1e60:2864`) physically present on devboard | **Strictly masked/ignored:** unbound from `hailo_pci`, blacklisted with `install /bin/false`, HailoRT binaries/libs/firmware purged |
| **Primary NIC (`end0`)** | Onboard 1GbE `x1_emac` (`cac80000.ethernet`, 32-bit DMA, `PLIC IRQ 87`) | `rx-checksumming: off [fixed]`, `tx-checksumming: off`; even with `0` HugePages, `swiotlb/io_tlb_used = 879–946` -> `GRO=off` + Cluster-1 RPS mandatory |

### 2.2 Quiescent `1.6 GHz` Baseline Profiling (`5 s perf stat -a`)
After disabling PostgreSQL 18, reclaiming `vm.nr_hugepages = 1695 → 0`, and locking `1.6 GHz performance` + `APST=0/PS0`, a 5-second quiescent hardware counter capture recorded: `Mem: 7.7 GiB total / 496 MiB used / 7.2 GiB avail`, `cluster0_thermal = 36.0 °C`, `cluster1_thermal = 36.0 °C`, `SN7100 = 24 °C (297 K) / S1 31 °C (304 K)`, `839,378,466` cycles, `255,550,581` instructions (`0.30 IPC`), `61.80M` L1d loads / `1.93M` misses (`3.12%`), `2.18M` dTLB misses, `1,964` context switches, and `20` CPU migrations.

---

## 3. Phase 1 — Controlled Bare-Metal DeepTune Ablations

### 3.1 Phase 1A — Local Storage, Filesystem & Compression Matrix (`4Kn` `WD_BLACK SN7100`)
We benchmarked four Btrfs compression modes (`zstd:3`, `zstd:1`, `lzo`, `no-compress`) against native `4Kn` XFS directly on `vg_braker` (`nvme0n1`):

| Local Backend Profile (`4Kn` `SN7100`, `none / rqa=2 / ra=256K`) | `1M` SeqW (Incomp) | `1M` SeqR (Cold) | `8K 70/30` RandRW (`R / W` · `Wp99`) | `4K fdatasync` (`IOPS` · `p50/p99`) | `Meta create+fsync` | Real NDJSON (`761 MiB`, `9.43×` zlib) |
| :--- | ---: | ---: | :--- | :--- | ---: | :--- |
| `Btrfs zstd:3` (stock RVDK) | `452.7 MiB/s` | `679.7 MiB/s` | `17,898 / 7,706` (`21.1 ms`) | `655 IOPS` (`6.13 / 8.22 ms`) | `374/s` | `146.2 MiB/s` (`47.59 MiB`, `16.0×`) |
| `Btrfs zstd:1` | `460.2 MiB/s` | `653.9 MiB/s` | `16,993 / 7,316` (`15.14 ms`) | `656 IOPS` (`6.19 / 7.90 ms`) | `375/s` | `234.2 MiB/s` (`+60.2%`, `47.58 MiB`, `16.0×`, read `299.7`) |
| `Btrfs lzo` | `479.3 MiB/s` | — | `Wp99 94.90 ms` *(tail spike)* | `657 IOPS` | `388/s` | `361.8 MiB/s` (`166.54 MiB`, `4.57×`) |
| `Btrfs no-compress` | `483.0 MiB/s` | `686.1 MiB/s` | — | `650 IOPS` | `397/s` | `528.9 MiB/s` (`761.04 MiB`, `1.0×`) |
| **`4Kn` XFS (WINNER)** | **`773.1 MiB/s`** (`p99 1.47 ms`) | **`779.6 MiB/s`** (`p99 4.18 ms`) | **`34,925 / 15,019 = 49,944 IOPS` (`2.0×`, `4.15/5.54 ms`)** | **`3,252 IOPS` (`4.96×`, `1.16 / 1.78 ms`)** | **`516/s` (`+38%`, `readdir 575k/s`)** | Raw wire-speed ingest (`> 770 MiB/s`) |

Additional local storage ablations:
* **NVMe `read_ahead_kb` Sweep (`128 / 256 / 512 / 1024 KiB`):** Flat across `670.6–687.7 MiB/s` -> retained **`256 KiB`** for optimal random/sequential balance.
* **Btrfs Mount Options via Ganesha Loopback:** `ssd,discard=async,commit=30` beat `notreelog` (`634` vs. `528` `4K FILE_SYNC4`, **`-16.7%`** regression on `notreelog`) and beat `nodiscard` / `commit=60` on `8K 70/30`.
* **Btrfs `-m dup` vs. `-m single` vs. `4Kn` XFS via Tuned Ganesha `M3` Loopback:**
  * `Btrfs -m dup`: `4K_SYNC4 453 IOPS (p50 8.45 / p99 16.45 ms)`, `8K 70/30 2,310/1,020`, `64K 70/30 157.0 MiB/s`, `MD_4000 mk = 248/s`.
  * `Btrfs -m single`: `4K_SYNC4 751 IOPS (+65.8%, p99 7.77 ms = -52.8%)`, `8K 70/30 2,429/1,074`, `64K 70/30 172.6 MiB/s`, `MD_4000 mk = 323/s (+30.2%)`.
  * **`4Kn` XFS:** **`4K_SYNC4 1,395 IOPS (p50 2.80 / p99 4.11 ms)`**, **`8K 70/30 3,895/1,707`**, **`64K 70/30 236.5 MiB/s`**, **`MD_4000 mk = 355/s`**.

### 3.2 Phase 1A/1D — `NFS-Ganesha 6.5-5` (Trixie Main) vs. `9.14-1~bpo13+1` (Backports) Head-to-Head A/B
Before locking the userspace server version, we conducted a controlled loopback A/B comparing Debian 13 `main` (`nfs-ganesha 6.5-5`, `libntirpc6.3`) against `trixie-backports` (`nfs-ganesha 9.14-1~bpo13+1`) on both Btrfs and XFS:

| Loopback Metric (`X60 @ 1.6 GHz`) | `6.5-5` (Btrfs) | `9.14-bpo` (Btrfs) | `6.5-5` (XFS) | `9.14-bpo` (XFS) | `6.5-5` Advantage |
| :--- | ---: | ---: | ---: | ---: | :--- |
| **`1M` Seq Write / Read** | `282.0 MiB/s` | `279.6 MiB/s` | `547.3 MiB/s` (R) | `533.3 MiB/s` (R) | **`+0.9%` W / `+2.6%` R** |
| **`8K 70/30` (`R / W` IOPS)** | `2,394 / 1,056` | `2,337 / 1,032` | `4,036 / 1,761` | `3,888 / 1,697` | **`+2.4%` (Btrfs) / `+3.8%` (XFS)** |
| **`4K FILE_SYNC4` IOPS** | `563` | `557` | `1,554` | `1,522` | **`+1.1%` / `+2.1%`** |
| **Metadata `create` / `readdir` / `unlink`** | `153` / `14,774` / `415/s` | `147` / `13,757` / `382/s` | `177` / `15,521` / `407/s` | `165` / `14,353` / `368/s` | **`+4.1–7.3%` create · `+7.4–8.1%` readdir · `+8.6–10.6%` unlink!** |

**Decision:** Reverted cleanly to **`nfs-ganesha 6.5-5`** (`trixie main`), which beat `9.14-1~bpo13+1` on **every single metric** on 2-wide in-order `X60`, is `572 kB` smaller, and stays 100% aligned with upstream `rvdk mods/nfs-vault`.

### 3.3 Phase 1B — Clean `x1_emac` Network & `swiotlb` Ablation (`Milk-V Titan` → `RV2`, `0` HugePages)
With `5.2 GiB` warm page cache and `0` HugePages, live `/sys/kernel/debug/swiotlb/io_tlb_used` still registered **`879–946`** active bounce slots because `x1_emac` (`cac80000.ethernet`) is 32-bit DMA limited and bounces Zone Normal (`> 4 GiB`) page-cache skbs. Five network profiles (`N0..N4`) were ablated cleanly:

| Profile (`end0`, `cubic`, `1000Mb/s`, `0` HugePages) | Ping RTT | `1s TX` (in) | `1s RX` (out) | `4s TX` (in) | `4s Bidir` (`IN / OUT / AGG`) | Bidir Retrans (`IN/OUT`) | Verdict |
| :--- | ---: | ---: | ---: | ---: | :--- | ---: | :--- |
| `N0`: RVDK Stock (`GRO=on, IRQ=1, RPS=0e, RFS=0, 8M`) | `0.117 ms` | `713.0` | `898.9` | `647.2` | `47.0 / 684.2 / 731.2 Mbps` | `403 / 0` | Baseline; single-core `do_csum` collapse |
| **`N1`: `GRO=off, IRQ=7, mmc0=4, nvme0q=0, RPS=60 [CPUs 5–6], RFS=32768, 8M, fq_codel 2ms/20ms ecn` (WINNER)** | `0.157 ms` | **`843.4 (+18.3%, 0r)`** | **`939.3 (+4.5%, 99.8% wire, 1r)`** | **`776.3 (+20.0%, 0r)`** | **`75.4 / 794.3 / 869.8 Mbps (+19.0%)`** | **`70 / 0`** *(`5.8×` fewer IN)* | **DECISIVE WINNER** |
| `N2` (`RPS=70, 8M`), `N3` (`RPS=60, 16M`), `N4` (`RPS=70, 16M`) | — | — | `557–588 Mbps` (`-37%` to `-41%`!) | — | Collapsed (`16M` triggered `90` OUT retrans) | `90` OUT (`16M`) | **REJECTED** |

### 3.4 Phase 1C & 1D — Ganesha 6.5 Internal Tuning, `nconnect`, `vm.dirty` & 3-Way Wire Filesystem Shootout
1. **11-Profile Internal Ganesha 6.5 Sweep:**
   * **`Disable_ACL = true`:** Boosted hot `noac` `stat` **`+6.7%`** (`676 → 721 ops/s`) and `4K FILE_SYNC4` **`+2.0%`**.
   * **`Delegations = Read`:** Regressed `noac` `stat` **`-8.1%`** (`739 → 679 ops/s`) and `unlink` **`-4.0%`** -> **reverted to `Delegations = None`**.
   * **`MDCACHE M3` (`NParts=31, Entries_HWMark=200000, Chunks_HWMark=4096, Chunks_LWMark=1024, Dir_Chunk=256, FD 90/70/40`):** Won **#1** across all metrics (`+13.9%` `noac` `stat` over `Disable_ACL = false`).
   * **`NFS_KRB5 { Active_krb5 = false; }`:** Eliminated `gss_principal_init :CRIT` startup error completely.
2. **Protocol & `nconnect` Wire Sweep (`Milk-V Titan` → `RV2`):**
   * Verified `vers=4.2`, `vers=4.1`, and `vers=4.0` all mount and operate cleanly with `0` errors (`Minor_Versions = 0, 1, 2;` guarantees Linux `7.0+` clients can fall back to `vers=4.0`).
   * **`vers=4.2, nconnect=4`** peaked `8K 70/30` (`2,213 R / 977 W`, **`+12.3%`** vs. `nconnect=1`, read p99 `8.09 → 5.54 ms`); `nconnect=8` regressed.
3. **Wire `RPC_Ioq_ThrdMax` (`16 / 32 / 48 / 64`) & `vm.dirty` Sweep:**
   * `RPC_Ioq_ThrdMax = 16` choked `8K 70/30` (`Rp99 25.3 ms`). On higher-IOPS `4Kn` XFS, **`RPC_Ioq_ThrdMax = 64`** won the 60 s 4-lane mixed soak (`35` live threads, zero L2 thrash).
   * **`vm.dirty_background_bytes = 64 MiB (67108864)` / `vm.dirty_bytes = 256 MiB (268435456)`** won **#1** `1 MiB` write (`94.08 MiB/s`, lowest p99 `114.82 ms`), lowest read p99 (`104.33 ms`), and #1 `meta_stat` (`330.4/s`) over `32M/128M` and `128M/512M`.
4. **Decisive 3-Way Over-the-Wire 1GbE Filesystem Shootout (`vers=4.2, nconnect=4`):**
   * `FS1` (`Btrfs zstd:1 -m dup`): `1M W 91.46 / R 100.75 / CompW 81.66`, `8K 70/30 2,135/942 (Wp99 50.6 ms)`, `4K SYNC4 389 (p99 17.69 ms)`, `create+fsync 90.5/s`, `MD4K mk 323.0/s`.
   * `FS2` (`Btrfs zstd:1 -m single`): `1M W 92.05 / R 102.01 / CompW 80.75`, `8K 70/30 2,127/939 (Wp99 52.2 ms)`, `4K SYNC4 394 (p99 17.69 ms)`, `create+fsync 92.9/s`, `MD4K mk 370.6/s`.
   * **`FS3` (`4Kn` XFS — DECISIVE WINNER):** `1M W 107.25 (85%VG agcount=32) / R 101.45 / CompW 90.61 (+12.2%)`, **`8K 70/30 4,704/2,036 = 6,740 IOPS (2.14×, Wp99 15.40 ms = -68.7%!)`**, **`4K SYNC4 1,441 IOPS (3.66×, p50 2.77 / p99 3.59 ms = -79.7%!)`**, **`create+fsync 137.7/s (+48.2%)`**, **`MD4K mk 518.7/s (+40.0%)`**, `stat_hot 1,090.6/s`.

### 3.5 Phase 1E — 60 s 4-Lane Simultaneous Mixed-Pipeline Stress Soak & Extended Workloads
In the 60 s 4-lane soak (`1 MiB` compressible write + `1 MiB` read + `8 KiB 70/30` randrw + live `noac` metadata loop), **`Soak C` (`4Kn` XFS @ `RPC_Ioq_ThrdMax = 64`)** decisively beat both `Soak A` (`Btrfs zstd:1 -m single @ T48`) and `Soak B` (`4Kn` XFS @ `T48`):
* **Aggregate Throughput:** **`112.54 MiB/s` (`944.0 Mbps`, `+4.2%` vs. Btrfs)** with **`+25.7%`** write ingest (`41.88` vs. `33.31 MiB/s`), **`+10.8%`** `8K 70/30` (`156R/69W` vs. `141R/62W`), and **`-25.1%` p50 / `-13.7%` p99** metadata latency (`275.1 / 1,399.7 ms`, `0` errors).
* **Hardware Efficiency (`riscv-pmu-sbi`):** **`-28.0%`** cycles (`390.26B → 281.14B`), **`-47.3%`** instructions (`212.1B → 111.7B`), **`-15.2%`** L1d misses (`575.0M → 487.5M`), **`-18.1%`** dTLB misses (`337.1M → 276.1M`), **`-59.9%`** CPU migrations (`6,378 → 2,560`), **`-43.2%`** NVMe IRQs (`27,687 → 15,725`, `0` leaks), **`-7.0 °C / -5.0 °C`** cooler peak SoC (`44/46 °C` vs. `51/51 °C`), and **`-18.3%`** cgroup RAM peak (`1,396 → 1,140 MiB`, `0` stalls, `7,202 MiB` avail).
* **Extended Full-Volume (`85%VG = 791.78 GiB` `4Kn` XFS, `agcount=32`) Workloads:** `4K` RandRead (`4j × QD=16`) = **`12,227 IOPS`** (`47.8 MiB/s`, `p50 4.62 / p99 14.22 ms`), `64K 70/30` RandRW = **`140.3 MiB/s` AGG** (`97.3 R + 43.0 W`, `p99 22.9 / 28.2 ms`), `1M 50/50` Duplex = **`132.8 MiB/s` AGG** (`79.1 R + 53.7 W`).

*(See [build.md Section 4](./build.md#4-reference-telemetry--benchmarks-2026-12-27-characterization-log) for the complete comparison tables.)*

---

## 4. Phase 2 — Race-Car Bloat & Image Trim + Zero-Regression Parity Verification

Executed strictly after Phase 1 locked `vg_braker/lv_nfsvault` (`85%VG = 791.78 GiB` `4Kn` XFS):
1. Installed `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc` and pinned all core `NFS-Ganesha 6.5` (`nfs-ganesha`, `nfs-ganesha-vfs`, `nfs-common`, `rpcbind`, `dbus`), `XFS`/`LVM2`/`NVMe`, networking, first-boot (`gdisk`, `cloud-guest-utils`, `zerofree`), and RVDK Pass-2 packages (including `jq`).
2. Purged 18 non-Ganesha/bloat packages (+ 8 auto-removed): `postgresql-18`, `postgresql-client-18`, `postgresql-common`, `postgresql-client-common`, `libpq5`, `liburing2`, `btrfs-progs`, `fio`, `iperf3`, `libiperf0`, `librados2`, `librbd1`, `libglusterfs0`, `libgfapi0`, `libgfrpc0`, `libgfxdr0`, `libnfs14`, `libnbd0` (plus `libboost-*`, `libfmt10`, `libibverbs1`, `librdmacm1t64`, `libxslt1.1`, `ssl-cert`, `libjson-perl`), and removed `/etc/postgresql`, `/var/lib/postgresql`, `/var/lib/rvdk/pgdg-riscv64`, `/etc/apt/sources.list.d/pgdg*`, HailoRT, `pigeoncoop`, docs, manpages, non-EN locales, and non-RV2 firmware while **strictly preserving `/usr/lib/firmware/esos.elf` (`103,196 B`)**.
3. Masked 28 legacy NFSv2/v3 and unused units (`rpcbind.socket`, `rpcbind.service`, `nfs-ganesha-lock.service`, `nfs-blkmap.service`, `rpc-statd*`, `nfs-idmapd.service`, `nfs-client.target`, OrangePi/bootsplash/cron/getty@tty1/timers) while preserving `lvm2-monitor`, `fstrim.timer`, `logrotate.timer`, `NetworkManager`, `ssh`, `serial-getty@ttyS0`, `dbus`, and `nfs-ganesha`.

### Footprint & Post-Trim Parity Summary

| Metric | Pre-Trim Phase 1 | Post-Trim Phase 2 (`RV2:Ganesha`) | Post-Cold-Reboot (`Day-1`) |
| :--- | :--- | :--- | :--- |
| **Clean Rootfs Used (`mmcblk0p1`)** | `1,026 MiB` *(stock `1.5 GiB`)* | **`842 MiB` (`-45.2%` vs. stock)** | `862.7 MiB` ext4 (`15,460` files in Golden Image) |
| **Installed Debian Packages** | `373` | **`347`** | **`347`** |
| **Loaded Kernel Modules / Open TCP Ports** | `14+` / `:22, :2049` | `10` / `:22, :2049` | **`7` idle / strictly `:22, :2049` TCP** |
| **Running Services / Cold Boot Time** | `15+` | `10` appliance | **`10` appliance (`0` failed) / `18.534 s` (`multi-user` `5.997 s`)** |
| **`1M` Incomp Write / Cold Read (`nconnect=4`)** | `107.25` / `101.45 MiB/s` | **`111.60 MiB/s (84.41 ms)` / `110.34 MiB/s (102.24 ms)`** | **Full 1GbE wire saturation (`+4.1%` / `+8.8%`)** |
| **`8K 70/30` RandRW / `4K FILE_SYNC4`** | `4,704/2,036` / `1,441 IOPS` | **`4,874/2,110 = 6,984 IOPS (14.61 ms)` / `1,491 IOPS (p50 2.67 / p99 3.49 ms)`** | **Zero regression (`+3.6%` / `+3.5%` gain)** |

---

## 5. Five Root-Cause Postmortems

### Postmortem #1 — Why `4Kn` XFS Decisively Outperforms `Btrfs` on `Orange Pi RV2` (Unlike `VF2:Ganesha`)
* **Discovery:** Even after switching Btrfs from `zstd:3` → `zstd:1` and `-m dup` → `-m single`, Btrfs CoW transaction commits (`btrfs-transacti`) serialized `4K FILE_SYNC4` at `394 IOPS` (`p99 17.69 ms`), capped `8K 70/30` at `3,066 IOPS` (`Wp99 52.2 ms`), burned `390.26 B` CPU cycles and `212.1 B` instructions during 60 s mixed soaks, and drove SoC thermals to `51/51 °C`.
* **Root Cause:** Unlike StarFive VisionFive 2 (where `x1` PCIe caps NVMe throughput and `Btrfs lzo` trades idle CPU for 1.78× compression), `Orange Pi RV2` combines 8× 2-wide in-order `X60` harts with a `PCIe Gen2 ×2` DRAM-less `SN7100`. XFS's 32 parallel allocation groups (`agcount=32`), in-place extent updates, and compact `256 KiB × 8` journal log eliminate CoW write amplification and software compression overhead, delivering `3.83×` `4K FILE_SYNC4`, `2.27×` `8K 70/30`, `-47.3%` instructions, `-43.2%` NVMe IRQs, and `-7.0 °C` cooler peak thermals while allowing `btrfs` (`~14 MiB` kernel RAM) to be blacklisted and purged cleanly.

### Postmortem #2 — `nfs-ganesha 9.14-1~bpo13+1` Backports Regresses Across Every Metric on `SpacemiT X60`
* **Discovery:** Upgrading from Debian 13 `main` `nfs-ganesha 6.5-5` to `trixie-backports` `9.14-1~bpo13+1` regressed every single loopback metric on both Btrfs and XFS (`-2.6%` seq read, `-3.8%` `8K 70/30`, `-7.3%` create, `-8.1%` readdir, `-10.6%` unlink).
* **Root Cause:** Newer Ganesha 9.x abstractions add per-op call/branch overhead and binary bloat (`+572 kB`) that penalize 2-wide in-order `X60` pipelines with `512 KiB` per-cluster L2.
* **Permanent Fix:** Standardized on Debian 13 `main` **`nfs-ganesha 6.5-5`**, preserving 100% alignment with `rvdk mods/nfs-vault`.

### Postmortem #3 — `swiotlb` Persists at `0` HugePages on `x1_emac` (`GRO=off` + `RPS=60` Mandatory)
* **Discovery:** Reclaiming `vm.nr_hugepages = 1695 → 0` unlocked `~7.23 GiB` VFS page cache, but `swiotlb/io_tlb_used` remained active (`879–946` slots) under network load, and `N0` (`GRO=on`) suffered `403` inbound retransmits and `731.2 Mbps` 4s duplex collapse. Raising TCP buffers to `16 MiB` (`N3/N4`) or widening RPS to `0x70` (`N2/N4`) collapsed 1s egress (`-37%` to `-41%`).
* **Permanent Fix:** Locked `GRO=off`, `end0 IRQ 87 → CPU 7`, `mmc0 → CPU 4`, intra-Cluster-1 **`RPS=60` (`CPUs 5–6`) + `RFS=32768`**, `8 MiB` CUBIC TCP, and pure **`fq_codel target 2ms interval 20ms ecn`**, achieving `939.3 Mbps` (`99.8%` wire) 1s RX, `869.8 Mbps` 4s duplex (`+19.0%`, `5.8×` fewer inbound retransmits, `0` outbound retransmits), and `0` IRQ leaks across `1,230,270` post-reboot interrupts.

### Postmortem #4 — Eliminating `gss_principal_init :CRIT` & Preserving RVDK Pass-2 `[SKIP]`
* **Discovery:** Stock Ganesha 6.5 logged `gss_principal_init :CRIT` on every startup when Kerberos keytabs were absent, and modifying `/etc/ganesha/ganesha.conf` or `90-rvdk-qos.conf` directly would trigger Pass-2 rewrites in `rvdk mods/nfs-vault`.
* **Permanent Fix:** Compiled the edition config to a dedicated **`/etc/ganesha/ganesha-rv2-ganesha.conf`** (with `NFS_KRB5 { Active_krb5 = false; }`, dynamically inheriting `EXPORT` paths/CIDRs from `/etc/ganesha/ganesha.conf`), launched via `/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-rv2-ganesha.conf`. Both `rvdk mods/nfs-vault` and standalone `brakerbox-rv2-ganesha.sh apply` achieve **100% `[SKIP]`**.

### Postmortem #5 — Board-Aware Pure-NFS Filesystem Dispatch & `rpcbind` Debian Dependency Hygiene
* **Discovery:** Shared pure-NFS plumbing (`forge.sh` Stage 2 and `brakerbox-init-payload.sh`) originally defaulted to `--fs btrfs` (designed for `VF2:Ganesha`). Passing `--fs btrfs` on `Orange Pi RV2` would re-install `btrfs-progs` on Pass 2 and conflict with `RV2:Ganesha`'s `4Kn` XFS layout. Additionally, `nfs-ganesha` declares a hard Debian `Depends` on `rpcbind` and `dbus`.
* **Permanent Fix:** Made `forge.sh` Stage 2 and `brakerbox-init-payload.sh` board-aware (`spacemit-k1` / `ganesha-rv2-ganesha.conf` → **`--fs xfs`**, preserving `--fs btrfs` on `starfive-jh7110` / `VF2:Ganesha`). Kept `rpcbind` and `dbus` installed/pinned while masking `rpcbind.socket`, `rpcbind.service`, `nfs-ganesha-lock.service`, and `rpc-statd*` so strictly TCP `:22` & `:2049` listen.

---

## 6. Phase 3 — Compilation, Cold-Reboot Verification & Golden Image Capture

1. **Compiled Artifacts:**
   * Edition DeepTune Engine: [src/deeptune/brakerbox-rv2-ganesha.sh](../../../../../src/deeptune/brakerbox-rv2-ganesha.sh) (`bash -n` & `shellcheck -x` clean).
   * Shared Pure-NFS Provisioning & First-Boot Plumbing: [forge.sh](../../../../../forge.sh) (`--fs xfs` on `spacemit-k1`), [src/images/common/brakerbox-init-payload.sh](../../../../../src/images/common/brakerbox-init-payload.sh), and [src/images/common/brakerbox-firstboot.sh](../../../../../src/images/common/brakerbox-firstboot.sh).
   * Appliance Manifest & Flasher Integration: [src/images/brakerbox/rv2-ganesha/media.json](../../../../../src/images/brakerbox/rv2-ganesha/media.json), [src/scripts/flash.sh](../../../../../src/scripts/flash.sh) (`rv2-ganesha` aliases), and [src/tools/build-image.sh](../../../../../src/tools/build-image.sh).
2. **Live Bare-Metal Convergence & Real Cold-Reboot Verification:**
   * Full `sudo brakerrak --role brakerbox --tune ganesha --nvme-dev /dev/nvme0n1` Pass 1 → Pass 2 converged in `35 s` with 100% `[SKIP]` across all RVDK layers (`day0`, `bsp/spacemit/k1`, `mods/nvme-4kn`, `mods/nfs-vault`, `deeptune`); standalone `brakerbox-rv2-ganesha.sh apply` verified **`17/17 [SKIP]`**.
   * Executed real **`sudo systemctl reboot`**: recovered in **`18.534 s`** (`4.472 s` kernel + `14.062 s` userspace; `multi-user.target` `5.997 s`), `systemctl is-system-running = running`, `0` failed units, `esos.elf` loaded (`103,196 B`), Hailo-8 `0002:01:00.0` strictly unbound, `APST=00000000 / PS=00000000`, `nvme0n1` (`none/rqa=2/ar=0/ra=256`), `mmcblk0` (`none/rqa=2/ar=0/ra=512`), `end0` (`gro=off`, `rps=60`, `rfs=32768`, `fq_codel target 2ms interval 20ms ecn`), `HugePages = 0` (`7,407 MiB` `MemAvailable`), `64 MiB / 256 MiB` `vm.dirty`, `vfs_cache_pressure = 25`, `7` idle kmods, strictly `:22` & `:2049` TCP listening, and **`1,230,270` post-reboot wire interrupts with 0 IRQ leaks** (`93,499` `nvme0q` on `CPU 0`, `1,191` `mmc0` on `CPU 4`, `1,135,580` `end0` on `CPU 7`).
   * **Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`):** **`9/9 [PASS]`** (`ORT-01`..`ORT-06 = 0` bus errors, `ORT-D1_NVME_4KN = 4096`, `ORT-D1_NVME_XFS_MOUNT = mounted (xfs)` on `/mnt/nfs_vault`, `ORT-D1_NFS_ACTIVE = active`; quiescent idle `34.0 / 34.4 °C` at locked `1600.0 MHz`).
3. **Golden Image Capture & Hygiene Audit:**
   * Built live on bare metal via `sudo brakerrak build-image --live-root` using fast 4Kn XFS NVMe scratch (`15,460` files, `220,856 / 745,216` 4K blocks = `862.7 MiB` ext4 + `+1536 MiB` headroom + `zerofree` = `2,949 MiB` [`2.88 GiB`] raw image).
   * Passed fail-closed **`[BRAKERRAK:AUDIT:OK]`** with extra lab-string exclusion patterns, compressed (`zstd -19 -T0`) to **`drewvlabs-brakerbox-rv2-ganesha-debian-13-riscv64.img.zst` (`190 MiB`, `6.46%` ratio)**, verified `shasum -a 256 -c` & `zstd -t` cleanly, and pinned SHA-256 `9fb9327759a75ff3f4bb9691b929118c776dca93f8949ea9f81a2b3513d02b3f` in [media.json](../../../../../src/images/brakerbox/rv2-ganesha/media.json).

---

## 7. Diagnostic Quick-Reference

```bash
# 1. Inspect live BrakerBox-RV2:Ganesha convergence status
sudo brakerrak deeptune --role brakerbox --tune ganesha status

# 2. Verify pure-TCP :2049 NFS-Ganesha 6.5 listener, cgroup QoS, HugePages=0 & VM writeback
ss -tulpn
systemctl show nfs-ganesha.service -p ExecStart -p CPUWeight -p IOWeight -p MemoryHigh -p LimitNOFILE
grep -E 'HugePages_|MemAvailable' /proc/meminfo
sudo sysctl vm.dirty_background_bytes vm.dirty_bytes vm.vfs_cache_pressure net.core.rps_sock_flow_entries

# 3. Verify 3-way Dual-Cluster IRQ isolation, SN7100 APST=0/PS0, Hailo inactivity & x1_emac pure fq_codel
grep -E 'nvme0q|mmc0|end0' /proc/interrupts
sudo nvme get-feature /dev/nvme0 -f 0x0c </dev/null && sudo nvme get-feature /dev/nvme0 -f 0x02 </dev/null
sudo ethtool -k end0 | grep generic-receive-offload && cat /sys/class/net/end0/queues/rx-0/rps_cpus && sudo tc -s qdisc show dev end0
lsmod && test ! -L /sys/bus/pci/devices/0002:01:00.0/driver && echo "Hailo-8 strictly unbound"

# 4. Run full Day-1 Operational Readiness Test (9/9 [PASS])
sudo brakerrak ort --stage day1-post-forge
```

---

<div align="center">

𓃰 [DREW-V LABS](https://github.com/drewv-labs) // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
