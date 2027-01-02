<div align="center">

# BrakerBox-Jupiter2:BlackDrive — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Systems Methodology, Burst vs. 340 GiB Post-SLC Exhaustion Trace, Cluster-0 L2-Matched 1GbE & Dual-Media Storage Ablations, 54-Pass PostgreSQL 18.7 `io_uring` Showdown, Root-Cause Postmortems, Portability Caveats, Race-Car Ubuntu 26.04 Trim & Audited Golden Image Proof on Milk-V Jupiter 2 (SpacemiT K3 16-Hart)*

> This `BrakerBox-Jupiter2:BlackDrive` run (`20270101-blackdrive-sn750-gemini-4-neon-extra`) was executed, empirically ablated, trimmed, and verified end-to-end by `gemini-4-neon-extra` via Antigravity CLI against a live bare-metal **Milk-V Jupiter 2** (`DevBox-Jupiter2`, `SpacemiT K3 Pico-ITX`) paired with an external RISC-V **Milk-V Titan** (`UltraRISC UR-DP1000`, 8× OoO @ `2.0 GHz`, `64 GiB` DDR4 ECC) synthetic load generator over switched 1GbE.

</div>

---

## 1. Provenance, Hardware Tags & Strict Phase-Gate Discipline

This engineering log accompanies [build.md](./build.md) and records exact software/hardware provenance, controlled Phase 1 burst and sustained/preconditioned ablations, Phase 2 Race-Car bloat stripping and zero-regression parity, Phase 3 idempotent DeepTune compilation ([brakerbox-jupiter2-blackdrive.sh](../../../../../../src/deeptune/brakerbox-jupiter2-blackdrive.sh)), rejected experiments, root-cause postmortems, and portability boundaries.

### Exact Provenance Matrix
| Provenance Dimension | Observed Bare-Metal Value |
| :--- | :--- |
| **Run ID / Generator** | `20270101-blackdrive-sn750-gemini-4-neon-extra` / `gemini-4-neon-extra` |
| **Board / DT Model / SoC** | Milk-V Jupiter 2 / `SpacemiT K3 Pico-ITX` / `spacemit/k3` (`riscv64`) |
| **CPU Complex** | `16` total harts (`nproc --all=16`; `nproc=8` due to default `Cpus_allowed_list=0-7`): `8× SpacemiT X100 @ 2.15 GHz` (`2× 4 MiB` L2, `rva23u64` + RVV 1.0) + `8× SpacemiT A100 @ 1.80 GHz` (`2× 1 MiB` L2, `3 MiB` TCM) |
| **Memory & DMA Coherence** | `32,856,000 kB` (`31.3 GiB`) LPDDR5; `0` DT `dma-coherent` nodes, `CONFIG_IOMMU_DEFAULT_DMA_STRICT=y`, `SWIOTLB=32 MiB`, `CMA=512 MiB` |
| **OS / Kernel / BSP** | Ubuntu 26.04.1 LTS (`Resolute Raccoon`), `Linux 6.18.3-9-spacemit-generic #0 SMP PREEMPT_DYNAMIC Sat Sep 19 16:18:15 UTC 2026 riscv64` (`voluntary`, `HZ=250`) |
| **Boot Media (`boot_media`)** | `ufs-4kn` — Onboard `128 GB` `4Kn` UFS (`/dev/sda`, `YMUS8B5TH1A1C1`, UEFI GPT: `sda1` ESP + `sda3` `ext4` `/`) |
| **NVMe Subgroup & Actual Drive** | `drive_subgroup="sn750"` (run slot) / **`drive_model="sn770"`** (`WD_BLACK SN770 1TB`, PCI `15b7:5017`, FW `731100WD`, SN `24464X803897`, native `4Kn`, `MDTS=8` [`1,024 KiB`]) |
| **PCIe Link & HMB State** | `pcie_gen_width="Gen3 x4 (8.0 GT/s)"` (downgraded from SN770's `16.0 GT/s` Gen4 cap); `hmb_state="32 MiB across 8x 4 MiB segments"` (`hmpre=200 MiB`, `hmmaxd=8`, capped by Linux `MAX_PAGE_ORDER`) |
| **Storage Layout (`broker_mode`)** | `nvme-direct` single-NVMe Dual-LVM `vg_braker` (`45%VG` `419.18 GiB` `4Kn` XFS `/mnt/nvme_pgdata` + `30%VG` `279.45 GiB` `4Kn` Btrfs `zstd:1` `/mnt/nfs_vault` + `25%VG` `232.88 GiB` reserve) |
| **Broker Stack Commits / Versions** | PostgreSQL `18.7-1.pgdg26.04+5` (`liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`), NFS-Ganesha `V6.5` (`6.5-8`), Mosquitto `2.0.22-5build1` (`127.0.0.1:1883`), **`CarrierPigeons` commit `eb7e1d0`** (`go1.27.5`, `CGO_ENABLED=0 GOOS=linux GOARCH=riscv64 GORISCV64=rva23u64`), `riscv-data-kit` `79df392`, `brakerrak` `a66446f` |
| **Phase Checkpoints** | [state/phase-0-baseline.json](./state/phase-0-baseline.json), [state/phase-1.json](./state/phase-1.json), [state/phase-2.json](./state/phase-2.json), [state/phase-3.json](./state/phase-3.json) |

### Phase-Gate Execution Flow
```mermaid
flowchart LR
    P0["Phase 0: Quiescent Baseline & SMART Recon"] --> P1["Phase 1: Burst + Sustained/Post-SLC DeepTune"]
    P1 --> G1{"Gate 1: state/phase-1.json"}
    G1 -->|PASS| P2["Phase 2: Race-Car Trim & Zero-Regression Parity"]
    P2 --> G2{"Gate 2: state/phase-2.json"}
    G2 -->|PASS| P3["Phase 3: DeepTune Script, Cold-Reboot, Golden Image & CI"]
    P3 --> G3{"Gate 3: state/phase-3.json"}
```

---

## 2. Phase 0 — Quiescent Baseline & Kernel Capability Recon

Before modifying any filesystem or configuration on `DevBox-Jupiter2`, we captured the untouched baseline in [state/phase-0-baseline.json](./state/phase-0-baseline.json):
* **Kernel Configuration (`/boot/config-6.18.3-9-spacemit-generic`):** `CONFIG_HUGETLBFS=y`, `CONFIG_TRANSPARENT_HUGEPAGE=y` (`madvise` default; prior `blaisebox:a100` GRUB drop-in had forced `always`), `CONFIG_IO_URING=y`, `CONFIG_IO_URING_ZCRX=y`, `CONFIG_TCP_CONG_BBR=m`, `CONFIG_NET_SCH_FQ=m`, `CONFIG_XFS_FS=m`, `CONFIG_BTRFS_FS=m`, `CONFIG_BLK_DEV_DM=y`, `CONFIG_IOMMU_DEFAULT_DMA_STRICT=y`, `# CONFIG_NVME_HWMON is not set` (requiring `nvme smart-log` for drive thermals).
* **NVMe SMART & Power Baseline (`WD_BLACK SN770 1TB`):** `critical_warning=0`, `temperature=27 °C` (Sensor 1 controller `40 °C`, Sensor 2 NAND `27 °C`, `WCTEMP=84 °C`, `CCTEMP=88 °C`), `available_spare=100%`, `percentage_used=0%`, `media_errors=0`, `0` T1/T2 thermal transitions, `APST=1` idling aggressively in `PS4` (`6.0 ms` exit latency after `2,000 ms` idle).
* **Quiescent Idle PMU (10 s `perf stat`):** Prior `blaisebox:a100` + PG18 + PG19 + `pigeoneer` baseline burned `1,525,403,286` cycles (`1,053,869,502` insns, `0.691` IPC), `5,148` ctx-sw, `41,323` page faults, and `4,805,782` L1d load misses (`29.0 °C` top SoC, `1,724 RPM` fan). After full Phase 1–3 convergence and cold reboot, 10 s quiescent idle dropped **`-79.4%`** to **`313.7M` cycles**, `162.5M` insns (`-84.6%`), `851` page faults (`-97.9%`), and `1.08M` L1d load misses (`-77.6%`).

---

## 3. Phase 1 — Burst vs. Sustained DeepTune Ablations

### 3.1 1GbE `end0` (`dwmac-spacemit-ethqos`) — L2-Matched `4 MiB` Buffer Proof
`enP2p1s0` (Realtek RTL8127 10GbE PCIe Gen3 ×2) had `NO-CARRIER`; primary lab ingress/egress ran over `end0` (`1000Mb/s` Full, `2×2` queues). We ran a 6-profile primary matrix (`N0`–`N5`) plus a 4-profile Cluster-0 tie-breaker (`N2a`–`N2d`) from `Milk-V Titan` (`MTU 1500`):

| Profile | Parameters (`cc/qdisc`, rings, `rx-usecs`, `EEE`, `RPS`, `rmem`) | Ping RTT (`min / avg / max / mdev`) | 1-Stream `IN / OUT` | 4-Stream Bidir (`IN / OUT / AGG`) | Retr (`IN/OUT`) |
| :--- | :--- | :--- | :--- | :--- | :---: |
| `N0_STOCK` | `cubic / pfifo_fast`, `512`, `132`, `on`, `0000`, `4M` | `0.214 / 0.222 / 0.522 / 0.030 ms` | `943.84 / 941.31` | `935.88 / 932.37 / 1,868.25 Mbps` | `0 / 0` |
| `N1_RVDK` | `bbr / mq+fq`, `1024`, `31`, `on`, `000e`, `8M` | `0.119 / 0.127 / 0.327 / 0.020 ms` | `943.61 / 940.97` | `937.09 / 922.45 / 1,859.54 Mbps` | `0 / 0` |
| `N2_C0_8M` | `bbr / mq+fq`, `1024`, `15`, `off`, `0005`, `8M` | `0.103 / 0.116 / 0.287 / 0.024 ms` | `943.09 / 941.36` | `936.49 / 924.90 / 1,861.39 Mbps` | `0 / 0` |
| **`N2a_4M_RX16`** | **`bbr / mq+fq`, `1024`, `15 (16)`, `off`, `0005`, `4M`** | **`0.104 / 0.116 / 0.196 / 0.018 ms`** | **`943.09 / 941.36`** | **`937.61 / 924.66 / 1,862.28 Mbps`** | **`0 / 0`** |
| `N2b_8M_RX16` | `bbr / mq+fq`, `1024`, `15`, `off`, `0005`, `8M` | `0.103 / 0.124 / 0.204 / 0.027 ms` | — | `904.98 / 924.85 / 1,829.83 Mbps` | `0 / 0` |
| `N2c_8M_RX32` | `bbr / mq+fq`, `1024`, `32`, `off`, `0005`, `8M` | `0.121 / 0.420 / 1.626 / 0.394 ms` | — | `619.52 / 927.46 / 1,546.98 Mbps` | `0 / 0` |
| `N2d_8M_C0ALL` | `bbr / mq+fq`, `1024`, `15`, `off`, `000d`, `8M` | `0.104 / 0.347 / 1.275 / 0.339 ms` | — | `934.07 / 924.88 / 1,858.95 Mbps` | `0 / 0` |
| `N3_C0_16M` | `bbr / mq+fq`, `1024`, `15`, `off`, `0005`, `16M` | `0.102 / 0.111 / 0.193 / 0.012 ms` | `943.13 / 941.37` | `598.35 / 927.56 / 1,525.91 Mbps` | `0 / 751` |
| `N4_NORPS16M` | `bbr / mq+fq`, `1024`, `15`, `off`, `0000`, `16M` | `0.583 / 1.076 / 2.446 / 0.269 ms` | `307.43 / 941.37` | `937.93 / 924.95 / 1,862.88 Mbps` | `0 / 0` |
| `N5_FQCODEL` | `bbr / fq_codel`, `1024`, `15`, `off`, `0005`, `16M` | `0.102 / 0.111 / 0.187 / 0.012 ms` | `943.76 / 941.37` | `702.78 / 927.98 / 1,630.76 Mbps` | `0 / 0` |

**Key Insight:** Matching `rmem_max / wmem_max = 4 MiB` directly to K3's `4 MiB` Cluster-0 L2 (`CPUs 0–3`) prevented SKB descriptor eviction under bidirectional saturation. Expanding to `16 MiB` (`N3`) collapsed 4-stream ingress **`-36.2%`** (`937.6 → 598.4 Mbps`) with `751` TX retransmits, and steering RPS onto `CPU 3` (`N2d`, `000d`, where `ufshcd` sits) spiked max RTT **`6.5×`** (`0.196 → 1.275 ms`).

### 3.2 Dual-Media Storage: NVMe Burst, 340 GiB Post-SLC Exhaustion & `4Kn` UFS
1. **NVMe `APST=1 (PS4)` vs. `APST=0 (PS0)` Idle-Wake (`2.5 s` idle before `4K O_DIRECT` read):**
   * `APST=1 / PS4`: `min=795.7 µs / avg=829.2 µs / max=868.1 µs`
   * **`APST=0 / PS0`**: **`min=177.2 µs / avg=196.8 µs / max=224.2 µs` (`-76.3%`, `4.21×` faster)**
2. **NVMe `rq_affinity=1` vs. `rq_affinity=2` (K3 Dual-Cluster 8-Queue PCIe MSI-X):**
   * Unlike single-L3 boards (`P550`, `VF2`) where `rqa=2` hurts via cross-hart IPIs, K3 maps `nvme0q1..q8` 1:1 across `CPUs 0..7` spanning two independent `4 MiB` L2 clusters.
   * `4K RandRead (QD=32×4)`: `rqa=1` `167,531 IOPS` (`654.4 MiB/s`, `p99 1,019.9 µs`) → **`rqa=2` `332,142 IOPS` (`1,297.4 MiB/s`, `+98.3%`, `p99 518.1 µs` [`-49.2%`])**!
   * `8K RandWrite (QD=32×2)`: `rqa=1` `926.8 MiB/s` (`118,637 IOPS`) → **`rqa=2` `957.7 MiB/s` (`122,584 IOPS`, `+3.3%`)**.
3. **Burst Ceilings vs. Sustained 340 GiB Post-SLC Exhaustion (`WD_BLACK SN770 1TB`, `32 MiB` HMB):**
   | Workload (`4Kn` XFS `/mnt/nvme_pgdata`) | Burst / Empty-SLC Regime | Sustained Post-SLC TLC Regime (`> 340 GiB` written) | Delta / Tail Impact |
   | :--- | :--- | :--- | :--- |
   | **`1M` Seq Write (`io_uring 16×2` / `16×1`)** | `3,117.1 MiB/s` burst · **`2,746.8 MiB/s`** across `340 GiB` (`p99 6.13 ms`, `p999 6.46 ms`) | **`666.8 MiB/s`** (`30 s` post-SLC, `p50 11.34 ms`, **`p99 96.99 ms`**, **`p999 233.83 ms`**) | **`-75.7%` bandwidth, `15.8×` `p99`, `36.2×` `p999`** |
   | **WAL `8K fdatasync=8` (`psync`)** | `133.8 MiB/s` (`17,129 IOPS`, `p99 17.3 µs`) | **`78.7 MiB/s`** (`10,069 IOPS`, `p99 18.0 µs`) | **`-41.2%` sync commit rate** |
   | **WAL `8K fdatasync=1` (`psync`)** | `17.9 MiB/s` (`2,294 IOPS`, `p99 20.4 µs`) | **`16.6 MiB/s`** (`2,119 IOPS`, `p99 21.4 µs`) | `-7.3%` single-sync commit |
   | **`8K` 70/30 Mixed (`io_uring 32×2`)** | `381.4 R / 164.1 W MiB/s` (W `p99 577.5 µs`) | `408.0 R / 175.4 W MiB/s` (**W `p99 7,438.3 µs`**) | **`12.9×` write `p99` spike** under TLC folding |
   | **NVMe Thermals & Throttling (`390 GB` total)** | `27 °C` comp / `40 °C` S1 / `27 °C` S2 | Peak `37 °C` comp / `48 °C` S1 / `33 °C` S2 | **`0` T1 / `0` T2 thermal throttles** (`> 36 °C` headroom) |
4. **Buffered Read-Ahead (`128 / 256 / 512 KiB`):** `2,019.7` (`p999 544.8 µs`) → `2,043.9` (`452.6 µs`) → **`2,064.5 MiB/s` (`p999 350.2 µs`, `-35.7%`)** → selected **`512 KiB`** aligning with `io_combine_limit = 512kB`.
5. **Onboard `4Kn` UFS (`/dev/sda3`, isolated tie-breaker on `/var/tmp`):**
   | UFS Config (`sched:rqa:ra:power`) | Seq Read (`MiB/s`) | Mixed `4K 70/30` Read (`IOPS` / `p99`) | Mixed `4K 70/30` Write (`IOPS` / `p99`) |
   | :--- | ---: | :--- | :--- |
   | `none:2:512:on` | `702.3` | `4,933 IOPS` / `4,293 µs` | `2,112 IOPS` / `4,080 µs` |
   | `none:2:1024:on` | `819.2` | `4,949 IOPS` / `4,293 µs` | `2,119 IOPS` / `4,145 µs` |
   | `mq-deadline:2:512:on` | `696.6` | `8,797 IOPS` / `2,834 µs` | `3,747 IOPS` / `3,424 µs` |
   | **`mq-deadline:2:1024:on` (Winner)** | **`811.4` (`+15.5%`)** | **`8,802 IOPS` (`+78.4%`) / `2,802 µs` (`-34.7%`)** | **`3,749 IOPS` (`+77.5%`) / `3,555 µs` (`-12.9%`)** |
6. **Btrfs `/mnt/nfs_vault` (`1 GiB` 50%-comp + `end_fsync=1`):** **`zstd:1` `498.2 MiB/s`** beat `zstd:3` (`496.6 MiB/s`) and `lzo` (`490.8 MiB/s`).

### 3.3 PostgreSQL 18.7 (`18.7-1.pgdg26.04+5`, `liburing.so.2`)
1. **`wal_compression` (`Scale 100`, `c=16`, `30 s`):** `zstd` `4,308.01 TPS` (`161.61 MiB` WAL) | `off` `4,930.12 TPS` (`932.27 MiB`) | **`lz4` Winner: `4,874.12 TPS` (`+13.1%` vs `zstd`, `3.283 ms`, `246.56 MiB` WAL = `3.78×` less wear on DRAM-less TLC)**.
2. **`shared_buffers × Sv39 HugePages` (`Scale 1000` `~15 GB`, `c=16`):**
   * `8GB HP=off`: `2,842.36 RW / 14,730.40 RO` (`1.086 ms` — severe 4K dTLB miss penalty!)
   * `6GB HP=on (3,350)`: `4,334.30 RW / 19,257.79 RO` (`0.831 ms`)
   * `8GB HP=on (4,382)`: `2,431.00 RW / 27,264.95 RO` (`0.587 ms`, `+85.1%` RO)
   * **`10GB HP=on (5,420)` Winner:** **`4,368.42 RW (3.663 ms) / 28,280.36 RO (0.566 ms, +92.0% over 4K)`**.
3. **Sustained Multi-Checkpoint 180 s OLTP Soak (`Scale 1000`, `c=16`, `checkpoint_timeout=60s`):**
   * Processed `864,873` prepared TPC-B transactions (`0` failed) at **`4,809.77 TPS`** across `3` timed checkpoints (`1,129,201` buffers written in `288,750 ms` spread write time and only **`50 ms` total fsync time**).
   * PyArrow latency distribution (`43,262` sampled txns): `mean=3.323 ms`, **`p50=3.226 ms`**, **`p95=4.370 ms`**, **`p99=4.986 ms`**, **`p999=6.019 ms`**, `max=10.818 ms`. Zero checkpoint TPS cliff (`4,795–4,869 TPS` across all twelve 15 s windows).
4. **54-Pass `N = 3` Cold-Cache `io_method` + `O_DIRECT` Showdown (`50M` rows `11 GB`, `seed = 20270101`):**
   * Seed wall time: `141 s` insert (`354.6k/s`) + `36 s` B-Tree (`1.389M/s`) + `38 s` `VACUUM FREEZE` = **`215 s`**.
   * `io_combine_limit` 4-point check confirmed **`512kB`** is Pareto-optimal (`Seq 10,708.3 ms / 985.9 MiB/s`, `Bitmap 9,744.3 ms / 794.9 MiB/s`) with zero Bitmap cliff because K3's PCIe controller exposes `MDTS=8` (`1,024 KiB`), unlike P550's `128 KiB` SMMU ceiling.
   * **Bitmap Heap Scan (`991,433` blks):** `worker eic=32` achieved #1 wall time **`9,444.13 ms` (`805.3 MiB/s`, `σ=10.5 ms`, `2.61×` vs. `sync eic=0` `24,629 ms`)**; buffered **`io_uring eic=32`** hit **`10,334.34 ms` (`736.7 MiB/s`, `2.38×`)**; **`io_uring + O_DIRECT eic=32`** slashed context switches **`-98.1%`** (`870.6k → 16.4k`) and L1d misses **`-53.3%`** (`0.30B → 0.14B`).
   * **Parallel Seq Scan (`1,351,354` blks):** `sync eic=0` `10,105.21 ms` (`1,026.8 MiB/s`, `1.02` IPC); `io_uring + O_DIRECT eic=16` hit `10,673.44 ms` (`973.0 MiB/s`) while slashing context switches **`-93.3%`** vs. `worker` (`149.9k → 10.0k`). We retain `io_method = io_uring` as the canonical PG18 async default for unified kernel-ring efficiency and zero worker-pool thrashing under concurrent OLTP + CTD ingestion.

### 3.4 NFS-Ganesha `V6.5`, `PigeonCoop` (`eb7e1d0`) & Triple-Play Contention
* **NFS-Ganesha `V6.5` (`6.5-8`, `Milk-V Titan`, `NFSv4.2 nconnect=4`):**
  | Config (`Btrfs` / `RPC_Ioq_ThrdMax`) | `1M` W (`MiB/s` / `p99`) | `1M` R (`MiB/s` / `p99`) | `4K` RR (`IOPS` / `p99`) | `4K` SyncW (`IOPS` / `p99`) | Meta (`create / stat / unlink`) |
  | :--- | :--- | :--- | :--- | :--- | :--- |
  | Stock RVDK (`zstd:3`, 7 warns) | `111.6 / 92.80 ms` | `111.5 / 125.30 ms` | `16,984 / 11.47 ms` | `1,243 / 5.93 ms` | `272.6 / 1,807.4 / 521.9 /s` |
  | `zstd:1 / thr=16` | `48.0 / 219.15 ms` | `97.3 / 295.70 ms` | `14,706 / 12.91 ms` | `1,269 / 5.87 ms` | `272.7 / 1,758.6 / 519.5 /s` |
  | `zstd:1 / thr=32` | `49.5 / 193.99 ms` | `104.6 / 168.82 ms` | `22,980 / 6.52 ms` | `1,648 / 3.69 ms` | `438.3 / 2,876.2 / 1,027.1 /s` |
  | `zstd:1 / thr=64` | `110.1 / 85.46 ms` | `112.1 / 74.97 ms` | `22,444 / 6.65 ms` | `1,643 / 3.49 ms` | `455.6 / 3,354.8 / 1,023.1 /s` |
  | **`zstd:1 / thr=128` (Winner, `0` warns)** | **`112.0 / 84.41 ms`** | **`112.1 / 73.92 ms (-41.0%)`** | **`23,167 (+36.4%) / 6.26 ms`** | **`1,617 (+30.1%) / 3.56 ms`** | **`461.3 / 3,380.7 / 1,069.0 /s`** |
* **`PigeonCoop` (`eb7e1d0`, `rva23u64`, `16` clients, `chrony` skew `0.10 ms`):**
  * Stock (`16/2, q=16384, b=250, 100ms`): `16k` `100.00%` (`p99 229.65 ms`), collapsed at `20k` (`82.49%`, `16,497/s`, `106` drop logs), peak `16,821.8 ev/s`.
  * **`B4000` Winner (`32/6, q=131072, b=4000, 50ms, GOMEMLIMIT=512MiB`):** `16k` `100.00%` (**`p99 36.56 ms` [`-84.1%`]**, `29.7 MiB` RSS); `20k` `100.00%` (`p99 189.36 ms`, `35.9 MiB`); **`24k` `100.00%` (`359,996/359,996`, `54.0 MiB` RSS — `+50.0%` zero-drop ceiling)**; peak **`28,248.6 ev/s` (`+67.9%`)**.
  * **120 s Sustained `20,000 ev/s`:** `2,400,013 / 2,400,013` (`100.00%`, `19,999.8 ev/s`, `p50=169.8 ms / p99=386.5 ms / p999=401.2 ms`, **`45.4 MiB` peak RSS**).
  * **5 s 32-Client Unthrottled Storm (`211k ev/s`):** `1,055,232` events blasted; bounded queue backpressure capped RSS at **`53.6 MiB`** with zero OOM/crash and instant recovery on the next run.
* **Triple-Play Contention (`Scale 1000` PG `c=16` + `NFSv4.2 nconnect=4` + `8,000 ev/s` `PigeonCoop`):**
  * **60 s Duplex:** `777.27 TPS` PG (`p99 29.11 ms`) + `108.7 R / 92.3 W MiB/s` NFS + `480,000/480,000` (`100.00%`) Coop (`36.3 MiB` RSS), `0` NIC drops, `0` Ganesha `high`, `34.0 °C` SoC / `27 °C` NVMe / `0` throttles.
  * **45 s Egress:** `1,142.70 TPS` PG (`p99 21.02 ms`) + `110.5 MiB/s` NFS Read + `360,000/360,000` (`100.00%`) Coop (`30.3 MiB` RSS), `0` drops, `34.0 °C` SoC / `27 °C` NVMe / `0` throttles.

---

## 4. Rejected Experiments (Do Not Repeat)

| Rejected Experiment | Measured Regression / Failure Mode | Retained Alternative |
| :--- | :--- | :--- |
| **`16 MiB` TCP buffers (`N3`/`N5`)** | Exceeded K3 `4 MiB` Cluster-0 L2; collapsed 4-stream BIDIR ingress **`-36.2%`** (`937.6 → 598.4 Mbps`) with `751` TX retransmits | **`4 MiB` `BBR + mq+fq`** (`1,862.3 Mbps`, `0` retr) |
| **`RPS = 0000` on `end0` (`N4`)** | Ping RTT exploded **`9.3×`** (`0.116 → 1.076 ms`) and 1-stream ingress collapsed to `307.4 Mbps` | **`RPS = 0005`** (`CPUs 0,2`; `IRQ 43` on `CPU 1`) |
| **`rx-usecs = 32` on `end0` (`N2c`)** | Ping RTT jumped **`3.6×`** (`0.116 → 0.420 ms`) and BIDIR ingress dropped to `619.5 Mbps` | **`rx-usecs = 16`** (hw `15 µs`) |
| **`RPS = 000d` adding `CPU 3` (`N2d`)** | Collided with `ufshcd` (`IRQ 22`) on `CPU 3`; max RTT spiked **`6.5×`** (`0.196 → 1.275 ms`) | **`RPS = 0005`** (`CPU 3` dedicated to UFS) |
| **NVMe `rq_affinity = 1`** | Halved 4-job `4K` random read (`167.5k` vs. `332.1k IOPS`, `-49.6%`) and doubled `p99` (`1,020` vs. `518 µs`) | **`rq_affinity = 2`** (matches K3 8-queue dual-L2 MSI-X) |
| **UFS `scheduler = none` + `ra = 512K`** | Lost **`-44.0%`** mixed `4K 70/30` IOPS (`4,933/2,112` vs. `8,802/3,749`) and `-13.5%` seq read (`702` vs. `811 MiB/s`) | **`mq-deadline` + `rqa=2` + `ra=1024K` + `power=on`** |
| **PG18 `wal_compression = zstd`** | Regressed post-checkpoint OLTP TPS **`-11.6%`** vs. `lz4` (`4,308` vs. `4,874 TPS`) | **`wal_compression = lz4`** (`3.78×` WAL savings) |
| **PG18 `huge_pages = off` (`4K` pages)** | Collapsed `Scale 1000` RO TPS **`-46.0%`** (`14,730` vs. `27,265` at `8GB`, `28,280` at `10GB`) | **`huge_pages = on`** (`5,420×2MB` `Sv39`, `THP=never`) |
| **NFS-Ganesha `6.5` `thr = 16 / 32`** | Starved `1M QD8` writes (`48.0–49.5 MiB/s` vs. `112.0 MiB/s` at `thr=128`) under `V6.5` multi-conn `nconnect=4` | **`RPC_Ioq_ThrdMax = 128`** + `ExecStart=` override |
| **`PigeonCoop` `batch=2000` & `batch=8000`** | `batch=2000` pushed `24k` `p99` to `2,105 ms` & capped peak at `25.9k`; `batch=8000` worsened `16k` `p99` **`2.37×`** (`86.8` vs. `36.6 ms`) with `2×` RSS | **`batch_size = 4000`, `flush = 50ms`, `queue = 131072`** |

---

## 5. Root-Cause Postmortems Discovered & Fixed

1. **Ubuntu 26.04 `nfs-ganesha` `/etc/default/nfs-ganesha` `OPTIONS=` Precedence Trap:** Stock `/lib/systemd/system/nfs-ganesha.service` sources `EnvironmentFile=-/etc/default/nfs-ganesha`, which hardcodes `OPTIONS="-L /var/log/ganesha/ganesha.log -f /etc/ganesha/ganesha.conf -N NIV_EVENT"` and silently overrides drop-in `Environment=CONFFILE=` variables. **Fix:** Override `ExecStart=` directly in `95-brakerbox-jupiter2-blackdrive.conf` (`ExecStart=\nExecStart=/usr/bin/ganesha.nfsd -C -L /var/log/ganesha/ganesha.log -f /etc/ganesha/ganesha-blackdrive.conf -N NIV_EVENT`) and move `MaxRead/MaxWrite/PrefRead/PrefWrite` into `EXPORT` + `DIRECTORY_SERVICES` → **`0` config warnings** while keeping stock `/etc/ganesha/ganesha.conf` untouched for RVDK Pass-2 `[SKIP]`.
2. **Linux `6.18` `blk-sysfs` `add_random` Resetting `read_ahead_kb`:** Writing `0` to `queue/add_random` invokes `queue_limits_commit_update()`, silently resetting `read_ahead_kb` back to `optimal_io_size / 512`. **Fix:** Both `61-brakerbox-jupiter2-blackdrive-storage.rules` and `brakerbox-jupiter2-blackdrive-tune.sh` strictly write `add_random=0` BEFORE `read_ahead_kb`.
3. **SpacemiT K3 `nproc` (`8`) vs. `nproc --all` (`16`) Topology Trap:** The K3 BSP boots userspace with `Cpus_allowed_list=0-7` (isolating `X100` cluster from `A100` AI cluster), causing `nproc` to return `8` instead of `16`. **Fix:** `brakerbox-jupiter2-blackdrive.sh` checks `nproc --all` (`>= 8`) and pins DataBroker workloads onto the 8 `X100` harts while keeping `A100` harts quiet.
4. **`dwmac-spacemit-ethqos` `4×4` Channel / `GRO=off` Guardrail:** Attempting `ethtool -L end0 combined 4` or disabling `GRO` can wedge the `stmmac` TX ring on K3 `6.18`. **Fix:** `brakerbox-jupiter2-blackdrive-tune.sh` strictly retains stock `2×2` channels and `GRO=on`, touching only rings (`1024/1024`), `rx-usecs=16`, `EEE=off`, `mq+fq`, and `RPS=0005`.
5. **`CarrierPigeons` `eb7e1d0` `perNodeAuthHook` Edge Client-ID Prefix:** The embedded `mochi-mqtt` broker enforces `edgePrefix = "pigeoneer-"` on edge telemetry publishers (`pigeoneer-<node_id>`). Documented for all `mqttfirehose` / `Pigeoneer` load harnesses.
6. **Upstream RVDK `spacemit-k3-irq-affinity.service <-> rvdk-jupiter2-net-tune.service` Ordering Cycle:** On Ubuntu 26.04 (`systemd 259.9`), upstream RVDK's `spacemit-k3-irq-affinity.service` declares `After=multi-user.target` while `rvdk-jupiter2-net-tune.service` declares `After=spacemit-k3-irq-affinity.service` (`WantedBy=multi-user.target`), forming a cycle in upstream RVDK (`NFailedUnits=0`, though systemd 259 flags `degraded` until `systemctl reset-failed`). Because systemd drop-ins cannot clear base-unit `[Unit] After=` directives without mutating upstream RVDK files (which would break Pass-2 `[SKIP]`), our `brakerbox-jupiter2-blackdrive-tune.service` sets `DefaultDependencies=no` and `After=local-fs.target network-online.target multi-user.target spacemit-k3-irq-affinity.service rvdk-jupiter2-net-tune.service rvdk-thp-tune.service` — guaranteeing **zero ordering cycles on our unit** and deterministic final convergence of `RPS=0005` and `rx-usecs=16` on every cold boot.

---

## 6. Board-to-`BrakerBox-Jupiter2:BlackDrive` Portability Caveats

Future operators porting or comparing `BrakerBox-Jupiter2:BlackDrive` across drives, boot media, or sibling RISC-V boards MUST account for five physical boundaries:
1. **PCIe Gen3 ×4 (`8.0 GT/s`) vs. Gen4 ×4 (`16.0 GT/s`):** Milk-V Jupiter 2's M.2 slot negotiates **PCIe Gen3 ×4** (`~3.14 GiB/s` measured practical ceiling). Installing a PCIe Gen4 drive (`SN770`, `SN7100`, `SN850X`) down-trains cleanly to Gen3 ×4 — sequential bursts cap near `~3.1 GiB/s` instead of `5.1–7.3 GiB/s`, while `4K` random IOPS (`332k`) remain Hart/MSI-X-bound rather than link-bound.
2. **DRAM-Less HMB (`SN770` / `SN7100`) vs. DRAM-Backed (`SN750` / `SN850X`) Subgroup Upsets:**
   * On **`SN770` (this run)** and **`SN7100`**, Linux `MAX_PAGE_ORDER` (`4 MiB`/segment × `8` descriptors) caps active HMB at `32–64 MiB` even when the controller advertises `hmpre=200 MiB`. Once continuous writes exhaust the dynamic pSLC pool (`~340 GiB` on an empty 1TB drive; proportionally smaller as drive occupancy rises!), sustained throughput drops **`-75.7%` (`2,747 → 667 MiB/s`)** and write `p99` spikes **`15.8×` (`6.13 → 96.99 ms`)**. Therefore, **`wal_compression = lz4`** (`3.78×` WAL write reduction), **`64M / 256M` byte-bounded dirty limits**, and **leaving `>= 25%` VG unallocated (`232.88 GiB` reserve)** are non-negotiable on DRAM-less drives.
   * On DRAM-backed **`SN750`** (Gen3 ×4, `1 GiB` DDR4 FTL) or **`SN850X`** (Gen4 ×4, `1 GiB` LPDDR4 FTL), HMB is unused (`feature 0x0d` unsupported), random-write FTL tail latency stays tighter past `> 50%` fill, and sustained post-SLC TLC folding holds higher (`~1,400–1,600 MiB/s` on `SN850X` vs. `~667 MiB/s` on `SN770`). Do not extrapolate `SN770` TLC-folding write `p99` onto `SN850X`, nor extrapolate `SN850X` random-write consistency onto a `> 75%`-full `SN770`/`SN7100`.
3. **Boot Media (`ufs-4kn` vs. `emmc` / `sd` / `nvme`):** Onboard `4Kn` UFS (`/dev/sda`, `QD=32`) gained **`+77.8%` mixed `4K` IOPS** under **`mq-deadline + ra=1024K`**, whereas HS400 eMMC (`P550`) and microSD (`VF2`) prefer `scheduler=none` (`-69.6%` write `p99`). The udev rule scopes `mq-deadline` strictly to non-rotational `sd[a-z]` (UFS) and `none` to `nvme*n*`.
4. **Single-NVMe `BlackDrive` (`nvme-direct`) vs. `BlackVault` Multi-RAID Boundaries:** `BlackDrive` deliberately targets a **single M.2 NVMe** (`WITH_RAID=false`, zero `mdadm` overhead, single-drive failure domain) over 1GbE (`end0`). Multi-drive warm/cold RAID tiers, `10GbE` (`enP2p1s0` RTL8127) saturation tuning (`rmem=16M`, `RPS=fe`), and cross-array erasure/mirroring belong strictly to `BlackVault` hub builds — never expand `BlackDrive` into RAID topologies.
5. **Memory SKU Scaling (`32 GiB` vs. `16 GiB` Jupiter 2):** `brakerbox-jupiter2-blackdrive.sh` automatically detects RAM and scales `32 GiB` (`10GB` `shared_buffers`, `5,420` HugePages, `4G` Ganesha `MemoryHigh`, `512MiB` `GOMEMLIMIT`) down to `16 GiB` (`4GB` `shared_buffers`, `2,200` HugePages, `2G` Ganesha `MemoryHigh`, `384MiB` `GOMEMLIMIT`).

---

## 7. Phase 2 — Race-Car Bloat Trim & Zero-Regression Parity

Locked strictly behind Gate 1 ([state/phase-1.json](./state/phase-1.json)):
1. **Package & Filesystem Trim ([state/phase-2.json](./state/phase-2.json)):** Installed `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`, pinned all K3 boot/firmware + DataBroker packages, purged **`73` non-broker packages** (`583 → 510`: GCC/G++/Binutils 15 + `*-dev` + sanitizers, legacy `postgresql-19`, stale `/var/lib/postgresql/{18/main,19}` on UFS, prior `blaisebox` A100 runtime, `fio`/`iperf3`/Ceph/Gluster, `man-db`, non-EN locales, `/usr/share/doc` bloat), and masked `19` idle services/timers/sockets while preserving all LVM2 units. Rootfs dropped **`1,901 → 1,031 MiB` (`-870 MiB`, `-45.8%`)**.
2. **Post-Trim Verification (Zero Regression):**
   * **Broker Restart & Replay Smoke:** Restarted all 4 broker services cleanly; verified `5,000/5,000` pre-restart rows (`ids 9234450..9239452`) + `5,000/5,000` post-restart rows (`ids 9239456..9244458`) — zero drops, strictly monotonic IDs.
   * **Burst Sanity:** PG18 `S100 c=16` `4,742.1 RW / 41,330.7 RO TPS`; NFSv4.2 `1M` `112.0 W (p99 82.3 ms) / 112.1 R (p99 73.9 ms) MiB/s`; `PigeonCoop 24k` `359,995/359,995 (100.00%)`.
   * **Sustained Triple-Play Parity:** 60 s Duplex `750.37 TPS` PG + `108.7 R / 93.6 W MiB/s` NFS + `100.00%` Coop (`p99 164.33 ms`, `0` drops, `0` `high`, `34.0 °C` SoC / `29 °C` NVMe); 45 s Egress `1,142.94 TPS` PG + `110.6 MiB/s` NFS + `100.00%` Coop (`p99 84.36 ms`, `0` drops, `0` throttles).

---

## 8. Phase 3 — Idempotent Script, Cold Reboot, Day-1 ORT & Golden Image

1. **Idempotent Convergence & Verification:** [brakerbox-jupiter2-blackdrive.sh](../../../../../../src/deeptune/brakerbox-jupiter2-blackdrive.sh) passed `bash -n` and `shellcheck -x` with zero warnings, converged via `sudo brakerrak --role brakerbox --tune blackdrive`, reported **`21/21 [SKIP]`** on Pass 2, passed `--dry-run`, and passed **`14/14 [OK]`** `verify`.
2. **Real Cold Reboot & Day-1 ORT:** Cold Reboot #1 (`25.664 s`) and Cold Reboot #2 (**`22.572 s`**: `4.366 s` kernel + `4.481 s` initrd + `13.724 s` userspace, `multi-user.target` `10.951 s`, `0` failed units) preserved all 8 tuning layers (`14/14 [OK]`, `21/21 [SKIP]`, `APST=0 / PS=0`, `0` Ganesha config warnings, `:111` closed) and passed **`13/13 [PASS]` Day-1 ORT** (`ORT-06_KERNEL_BUS_HEALTH = 0`, `2,150 MHz` X100 / `1,800 MHz` A100, `31.0 °C` idle, `1,720 RPM`).
3. **Audited Golden Image & Provenance Manifest:** Captured via `sudo brakerrak build-image --live-root` (`4Kn` UEFI GPT, `fstrim` zero-block punch, `[BRAKERRAK:AUDIT:OK]`, `zstd -19 -T0`): **`293 MiB`** compressed (`2,982 MiB` raw, `995 MiB` sysprepped ext4 across `33,277` files, `9.83%` compression ratio, SHA-256 `c2477f704b5dee808c5b5ea3fdc27c55ceb0921f478bf0859daeeb2c0013ac4d`). Checksums and tags are pinned in [src/images/brakerbox/jupiter2-blackdrive/media.json](../../../../../../src/images/brakerbox/jupiter2-blackdrive/media.json), [state/phase-3.json](./state/phase-3.json), and `drewvlabs-brakerbox-jupiter2-blackdrive-provenance.json`.

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
