<div align="center">

# BrakerBox-VF2:BlackDrive (`SN7100`) — Tuning, Diagnosis & Validation Engineering Log

*Bare-Metal Systems Engineering Record for `StarFive VisionFive 2 v1.3B` (`JH7110`) + `1TB WD_BLACK SN7100` (`4Kn` PCIe Gen2 ×1)*

> **Run Provenance:** `run_id = 20270101-blackdrive-sn7100-gemini-4-neon-extra` · `generator_model = gemini-4-neon-extra` · `boot_media = sd` · `broker_mode = nvme-direct` · `drive_subgroup = sn7100` · `CarrierPigeons = eb7e1d0` · `RVDK = 79df392` · `BrakerRak = a66446f`

</div>

---

## 1. Document Purpose & Experimental Method

This document is the complete bare-metal systems engineering log behind the **`BrakerBox-VF2:BlackDrive` (`SN7100`)** edition ([build.md](./build.md) | [brakerbox-vf2-blackdrive.sh](../../../../../src/deeptune/brakerbox-vf2-blackdrive.sh)). It records every baseline capture, single-variable ablation, burst vs. sustained/preconditioned soak, rejected experiment, RaceCar bloat trim, and root-cause postmortem measured while tuning a **4-hart 2-Wide In-Order `SiFive U74-MC`** lightweight edge data broker running **PostgreSQL 18.7 `io_uring`**, userspace **NFS-Ganesha V15.13**, and **`PigeonCoop` (`eb7e1d0`)** over microSD root OS + a single M.2 **`1TB WD_BLACK SN7100`** NVMe drive (`nvme-direct`, distinct from multi-RAID `BlackVault` hub topologies).

### Strict Phase-Gate Execution & Invariants
1. **Phased Checkpoint Progression:** No phase was skipped. Every gate was written and verified before advancing:
   - [state/phase-0-baseline.json](./state/phase-0-baseline.json) — Untouched quiescent silicon, kernel, DMA, SMART/HMB/APST, thermal, and `perf stat` baseline.
   - [state/phase-1.json](./state/phase-1.json) — DeepTune Profile (Burst + Sustained/Preconditioned Matrix), before/after deltas, rejected experiments, pinned candidate config, and rollback commands.
   - [state/phase-2.json](./state/phase-2.json) — RaceCar bloat trim (`-906 MiB` / `-52.7%` rootfs, `-74` packages), post-trim sustained/burst/restart parity verification.
   - [state/phase-3.json](./state/phase-3.json) — Final Gate 3 exit: tuner script dry-run/verify/rollback/Pass-2 idempotency, Golden Image capture + hygiene audit, `provenance.json` checksum verification, and doc/script parameter alignment.
2. **Real Hardware-Driven Load Generation:** All LAN `iperf3`, remote `pgbench -M prepared`, `PigeonCoop` MQTT v3.1.1 firehose/heartbeat/soak, and combined Triple-Play contention tests were driven over switched 1GbE from an external x86_64 `MuleBox` load generator (`Intel Core i9-9900K`, 8C/16T, `32 GB` DDR4, `2.5GbE` NIC, strictly non-mutating client mode; inter-host NTP clock offset `< 0.7 ms`: VF2 `-476 µs`, `MuleBox` `+183 µs`). An initial peer probe against an active `Milk-V Titan` node detected background traffic (`254–428 Mbps` noisy floor) and was immediately discarded in favor of the uncontended `2.5GbE` `MuleBox` (`941.36 / 941.24 Mbps`, `0.179 ms` RTT).
3. **Both Burst and Sustained / Preconditioned Regimes:** Short cold/burst windows were paired with multi-minute, multi-checkpoint, and `>218 GiB` continuous preconditioned storage soaks reporting full `p50` / `p95` / `p99` / `p999` latency distributions, drop/backpressure counts, sequence ordering integrity, and NVMe/SoC thermal transitions.
4. **PyArrow Analytics & Cold-Cache Rigor:** All 34 cold-cache `50,000,000`-row (`11 GB`, `LOGGED`) PostgreSQL 18.7 `io_method` passes (`seed = 20270101`) executed full `systemctl stop postgresql` → `sync && drop_caches=3` → `systemctl start postgresql` → `pg_stat_reset()` barriers and were aggregated via `pyarrow` (`src/benchmarks/analyze_showdown.py`). All `PigeonCoop` end-to-end commit latency percentiles `(ingested_at - event_timestamp)` and per-client sequence monotonicity checks (`seq_gaps == 0`, `duplicate_events == 0`) were computed via `pyarrow.compute`.

---

## 2. Phase 0 — Quiescent Baseline, Silicon & Provenance Tags

### 2.1 Subgroup & Hardware Provenance Matrix

| Provenance Tag | Measured Value (`DevBox-VF2` Bare Metal) | Engineering Implication |
| :--- | :--- | :--- |
| **`boot_media`** | `sd` (`/dev/mmcblk1`, `119.2 GiB` microSD, `mmcblk1p3` `100M` vfat `/boot`, `mmcblk1p4` `107.2G` ext4 `/`) | Separate `DW MMC` bus (`PLIC IRQ 71, 79`); needs `noatime,nodiratime,commit=60`, `32M` journald, `rq_affinity=2`, `ra=512 KiB` |
| **`broker_mode`** | `nvme-direct` (single M.2 NVMe Dual-LVM; multi-drive RAID `BlackVault` arrays strictly out of scope) | `vg_braker` (`931.51 GiB`): `lv_pgdata` (`791.78 GiB` 4Kn `ext4`), `lv_nfsvault` (`111.78 GiB` 4Kn `Btrfs`), `27.95 GiB` VG free reserve |
| **`drive_subgroup` / `drive_model`** | **`sn7100`** / **`WD_BLACK SN7100 1TB`** (`15b7:5045`, FW `7615M0WD`, SN `26035J800579`, DRAM-less BiCS8 TLC) | Newer SanDisk/WD BiCS8 TLC controller; **`MDTS=7` (`512 KiB`)** vs. SN770's `MDTS=8` (`1024 KiB`); `wctemp=90 °C` / `cctemp=94 °C` |
| **`pcie_gen_width`** | **PCIe Gen2 ×1** (`5.0 GT/s ×1` downgraded from `16.0 GT/s ×4`, PLDA `0001:00:00.0`, `MaxPayload 128 B`, `MRRS 512 B`, ASPM Disabled) | Practical bus ceiling `~373 MiB/s` read / `~353 MiB/s` write / `~431 MiB/s` duplex; rate-limits writes below BiCS8 TLC direct-write speed |
| **`hmb_state`** | **Enabled** (`EHM=1`, `HSIZE=8192 × 4 KiB = 32 MiB` across `HMDLEC=8` descriptors; drive `hmpre=16384` [`64 MiB`], `hmmin=823` [`3.21 MiB`]) | Linux `6.12.5-starfive` allocates `32 MiB` HMB regardless of drive `hmpre`; forces `effective_io_concurrency=16` sweet spot |
| **`fs_type` & `4kn` Alignment** | **Native `4Kn` (`lbaf 1`, `4096 B`, `rp=0x1 Better`)** — `ext4` on `/mnt/nvme_pgdata` + `Btrfs` (`compress=zstd:1`) on `/mnt/nfs_vault` | **`CONFIG_XFS_FS` is NOT set** in `Linux 6.12.5-starfive`; pre-existing XFS volume could not mount, requiring `4Kn ext4` for Tier 0 PG18 |
| **SoC / CPU / Cache** | `StarFive JH7110` (`VisionFive 2 v1.3B`), 4× `SiFive U74-MC` (2-Wide In-Order @ `1.5 GHz`), `32 KiB L1I + 32 KiB L1D`/hart, **`2 MiB` unified shared L2 (`CCACHE`)** | Unified single L2 means `rq_affinity=2` (NVMe) and `RPS` cause cross-core IPI cache thrash; 2-wide In-Order makes `zstd` WAL compression costly |
| **OS / Kernel / DMA** | Debian `forky/sid`, `Linux 6.12.5-starfive #70SF SMP riscv64` (`CONFIG_PREEMPT_NONE=y`, `CONFIG_HZ=100`, `Sv39` `2 MB` HugePages) | `dt_dma_coherent_nodes=0`; `DMA32 [0x40000000-0xffffffff]`, `1,536 MiB` CMA (`shared-dma-pool`), `CONFIG_SWIOTLB=y`, `starfive-dwmac` 40/40-bit DMA |
| **Missing Kernel Features** | `# CONFIG_XFS_FS`, `# CONFIG_TRANSPARENT_HUGEPAGE`, `# CONFIG_TCP_CONG_BBR`, `# CONFIG_NET_SCH_HTB`, `# CONFIG_NET_SCH_FQ_CODEL`, `# CONFIG_NET_CLS_FLOWER`, `# CONFIG_NVME_HWMON` | `cubic` + `pfifo_fast` only; latency protection relies on 3-way PLIC IRQ isolation, L2-aware `2 MiB` TCP buffers, `starfive-dwmac` coalescing, and cgroup v2 QoS |
| **`CarrierPigeons` / Go Runtime** | Commit **`eb7e1d0`** (`pigeoncoop`, `pigeoneer`, `pigeons`), cross-compiled static `CGO_ENABLED=0 GOOS=linux GOARCH=riscv64 GORISCV64=rva20u64` (`go1.27.5`) | Native `rva20u64` static binaries (`12 MiB` `pigeoncoop`); idle RSS `6.6 MiB` with embedded Mochi-MQTT + `self_observe=true` |

### 2.2 Quiescent Pre-Run Baseline vs. Post-Trim Converged Footprint
* **Phase 0 Untouched Baseline:** `439` packages (`1,702,031,360 B` = `1.59 GiB` rootfs, carrying prior `Slonik19` remnants: `postgresql-19`, `gcc-16` build chain, `2192` HugePages, `95-brakerbox-vf2-slonik19-blacklist.conf` blocking `btrfs`), `sfctemp = 34.17 °C`, NVMe composite `23 °C` / Sensor 1 `30 °C` / Sensor 2 `24 °C`, `0` media errors, `0` thermal throttle transitions, 10 s `perf stat -a`: `584.9M` cycles, `324.9M` insns (`0.555 IPC`), `6.55M` LLC misses, `2,653` ctx-sw, `78` CPU migrations.
* **Post-Phase-2 Converged Quiescent Footprint:** `400` packages (**`854,249,472 B` = `814.7 MiB` rootfs, `-906.3 MiB` / `-52.7%` reduction** from pre-trim `1.68 GiB`), `12` lean running services, **4 listening TCP ports** (`:22`, `:1883`, `:2049`, `:5432`), **`0` failed units**, `sfctemp = 35.45 °C` (`34.94 °C` 5s ORT mean), `4.9 GiB` available RAM (`1,155 × 2 MB` `Sv39` HugePages locked), 10 s `perf stat -a`: **`399.7M` cycles (`-31.7%`)**, `3.40M` LLC misses (`-48.2%`), **`12` CPU migrations (`-84.6%`)**.

---

## 3. Phase 1A — Storage Layer (`WD_BLACK SN7100 1TB` Burst vs. Sustained/Preconditioned)

### 3.1 Burst Matrix & `MRRS` / `rq_affinity` / `read_ahead_kb` Ablations (`fio-3.41`, `4Kn ext4`, `O_DIRECT`)
Pre-written `4 × 256 MiB` files on `/mnt/nvme_pgdata` (`vg_braker/lv_pgdata`, `4Kn ext4`) eliminated unwritten-extent allocation noise (`12 s` runtime + `2 s` ramp, `APST=0 / PS=0 / io_timeout=3000 ms`):

| `fio-3.41` Burst Workload (`4Kn ext4`, `O_DIRECT`) | Stock (`MRRS=512 B`, `rqa=1`, `ra=128K`) | `MRRS=4096 B` Ablation | `rq_affinity=2` Ablation | Verdict |
| :--- | :--- | :--- | :--- | :--- |
| **`4K` RandRead (`psync`, `QD=1×4`)** | **`151.93 MiB/s` (`38,894 IOPS`, `p50 101.9 / p99 125.4 / p999 173.1 µs`)** | `149.00 MiB/s` (`38,144 IOPS`, `-1.9%`, `p99 130.6 µs`) | `150.41 MiB/s` (`38,504 IOPS`, `-1.0%`, `p99 132.1 µs`) | Keep stock `MRRS=512 B` & `rq_affinity=1` |
| **`4K` RandRead (`io_uring`, `QD=32×4`)** | **`371.09 MiB/s` (`94,988 IOPS`, `p99 3.85 / p999 5.08 ms`, `sys 38.1%`)** | `369.51 MiB/s` (`94,584 IOPS`, `p999 5.41 ms`) | `370.39 MiB/s` (`94,810 IOPS`) | **`2.44×` IOPS** vs. `psync` (PCIe Gen2 ×1 ceiling) |
| **`8K` RandRead (`io_uring`, `QD=32×4`)** | **`371.67 MiB/s` (`47,563 IOPS`, `p99 10.81 / p999 14.09 ms`)** | `368.01 MiB/s` (`47,094 IOPS`, `-1.0%`) | **`351.65 MiB/s` (`45,000 IOPS`, `-5.4%`!)** | **`rq_affinity=2` REJECTED** (`-5.4%` L2 IPI hit!) |
| **`8K` RandWrite (`io_uring`, `QD=32×4`)** | **`353.44 MiB/s` (`45,230 IOPS`, `p99 4.18 / p999 6.32 ms`)** | `353.59 MiB/s` (`45,249 IOPS`, neutral) | `353.86 MiB/s` (`45,284 IOPS`, neutral) | `-14.3%` lower p99 than SN770 (`4.88 ms`) |
| **`8K` 70/30 Mix (`io_uring`, `QD=32×4`)** | **`301.91 R / 129.45 W` (`431.36 MiB/s` duplex, `55,204 IOPS`)** | — | — | Full-duplex PCIe Gen2 ×1 saturation (`0` MSI polls) |
| **`128K` SeqRead (`QD=8×1` / `QD=16×4`)** | **`373.44 MiB/s` (`QD=8×1`, `p99 5.93 ms`)** · `286.67 MiB/s` (`4j`) | `287.01 MiB/s` (`4j`, `+0.1%` neutral) | — | Single-stream hits full Gen2 ×1 ceiling (`+3.6%` vs SN770) |
| **`128K` SeqWrite (`io_uring`, `QD=16×4`)** | **`325.16 MiB/s` (`2,596 IOPS`, `p99 35.91 / p999 44.30 ms`)** | — | — | Consistent Gen2 ×1 write ceiling |
| **Buffered SeqRead (`read_ahead_kb` sweep)** | `128K`: `253.21 MiB/s` · **`256K`: `265.56 MiB/s` (`+4.9%`)** · `512K`: `266.11 MiB/s` | — | — | **Selected `read_ahead_kb = 256`** (exact saturation knee) |

* **Linux `6.12` `blk-sysfs` Ordering Proof:** Confirmed writing `queue/add_random=0` resets `queue/read_ahead_kb` to `128 KiB` via `queue_limits_commit_update()`. Both `61-brakerbox-vf2-blackdrive-storage.rules` and `brakerbox-vf2-blackdrive-tune.sh` write `read_ahead_kb` strictly **last**, verified live after `udevadm trigger --subsystem-match=block --action=change` (`nvme0n1: add_random=0 ra=256`, `mmcblk1: add_random=0 ra=512`).

### 3.2 Sustained / Preconditioned Storage Regime (`218.4 GiB` Continuous Writes, SLC & HMB Soak)
To test beyond cold burst caches and prove sustained behavior past SLC/HMB limits, we executed two back-to-back preconditioned regimes (`nvme0n1` `data_units_written`: `1,788,183 → 2,253,370` = `+238.18 GB` host writes in `11m 09s`):

1. **`160 GiB` Continuous Sequential Write Sweep (`128K O_DIRECT QD=16`, `io_uring`, `472.24 s`, `31` × 15 s buckets):**
   * **Throughput:** **`346.94 MiB/s` average** — `first_3 = [346.39, 346.45, 347.88]`, `mid_3 = [346.19, 347.47, 346.77]`, `last_3 = [346.95, 348.27, 346.61] MiB/s` (`min = 345.58`, `max = 348.27 MiB/s` → **`<0.78%` variance across all 160 GiB**).
   * **Latency:** `p50 = 5.734 ms`, `p95 = 7.569 ms`, `p99 = 8.716 ms`, **`p999 = 10.682 ms`**.
   * **Physics Proof (Zero SLC Cliff):** `WD_BLACK SN7100 1TB` uses 218-layer BiCS8 TLC whose native direct-write + background folding floor exceeds JH7110's PCIe Gen2 ×1 link cap (`~347 MiB/s`). Consequently, PCIe Gen2 ×1 naturally paces writes below the TLC folding bottleneck, delivering completely flat sustained write throughput with zero SLC-exhaustion cliff.
2. **Preconditioned `16 GiB` (`512×` HMB) Sustained `8K` RandWrite + `fsync=16` Soak (`180.0 s`, `58.38 GiB` additional writes, `4 × 4 GiB` offsets):**
   * **Throughput:** **`332.10 MiB/s` (`42,509 IOPS`)** — retaining **`94.0%`** of burst non-fsync `8K` random write speed even while spanning `512×` the `32 MiB` active HMB and issuing `478,229` durability barriers!
   * **Write Latency:** `p50 = 1.286 ms`, `p95 = 1.892 ms`, `p99 = 2.277 ms`, **`p999 = 2.867 ms`**.
   * **`fsync()` Durability Latency (`478,229` syncs):** `p50 = 3.424 ms`, `p95 = 5.800 ms`, `p99 = 6.914 ms`, **`p999 = 8.225 ms`**.
3. **Thermal & Power-Rail Stability (After `218.4 GiB` Continuous Writes):**
   * NVMe Composite: **`24 °C → 24 °C`** (`297 K` flat) | Sensor 1 (Controller): **`31 °C → 33 °C`** (`+2 °C`, `57 °C` below `90 °C` `wctemp`) | Sensor 2 (NAND): **`25 °C → 25 °C`**.
   * `thm_temp1_trans_count = 0`, `thm_temp2_trans_count = 0`, `media_errors = 0`, **PLDA `completion polled` timeouts = `0`**, `sfctemp = 34.29 °C → 36.26 °C`.

---

## 4. Phase 1B — Network (`starfive-dwmac` `eth0`) & 3-Way PLIC IRQ Isolation

Driven over switched 1GbE from the x86_64 `MuleBox` (`2.5GbE`, MTU `1500`, `cubic` + `pfifo_fast`, 50-packet ping + 8 s `iperf3` 1-stream & 4-stream `--bidir`):

| Configuration (`eth0` on `6.12.5-starfive`) | LAN Ping RTT (min / avg / max / mdev) | 1-Stream In / Out (Mbps) | 4-Stream Bidir Out / In (Mbps) | Bidir Out Retx | GMAC RX Overflows Δ | `eth0` IRQ Δ `[CPU0,1,2,3]` | Verdict |
| :--- | :--- | :--- | :--- | ---: | ---: | :--- | :--- |
| **Stock (`512/512`, `205/5000/25`, `IRQ0`, `RPS=0`)** | `0.107 / 0.351 / 0.685 / 0.068 ms` | `941.26 / 941.10` | `728.69 / 937.88` | `358` | `+464` | `[137376, 0, 0, 0]` | CPU 0 collides w/ NVMe + SD |
| **WINNER: `1024/1024`, `50(49)/250/16`, `IRQ3`, `RPS=0`, `2M` TCP** | **`0.115 / 0.179 / 0.307 / 0.037 ms` (`-49.0%` avg!)** | **`941.36 / 941.24`** | `714.37 / 937.96` | **`228` (`-36.3%`)** | **`+310` (`-33.2%`)** | **`[0, 0, 0, 308847]`** | **Pareto optimal:** lowest retx/overflows & 100% CPU 3 isolation |
| `1024/1024`, `31(29)/128/8`, `IRQ3`, `RPS=0` | `0.092 / 0.142 / 0.192 / 0.033 ms` | `941.40 / 941.24` | `722.49 / 937.60` | `326` (`+43.0%`) | `+409` (`+31.9%`) | `[0, 0, 0, 460247]` (`+49.0%` IRQs) | Rejected for broker: floods U74 IRQ budget under contention |
| `1024/1024`, `50(49)/250/16`, `IRQ3`, **`RPS=6`** | `0.123 / 0.192 / 0.253 / 0.034 ms` (`+7.3%`) | `941.39 / 941.17` | `713.29 / 938.61` | `247` (`+8.3%`) | `+289` | `[0, 0, 0, 447553]` (`+44.9%` IRQs) | **Rejected:** thrashes unified 2 MiB L2 |

*(OLTP coalescing trade-off check on remote `pgbench` Scale 300 RO `c=1`: `50/250/16` delivered `1,709.56 TPS` [`0.585 ms`] vs. `31/128/8` `2,006.56 TPS` [`0.498 ms`]; `50/250/16` is retained for multi-service `BlackDrive` broker headroom while `31/128/8` belongs to pure single-service `Slonik` builds.)*

---

## 5. Phase 1C — PostgreSQL 18.7 `io_uring`, `wal_compression=lz4` Discovery & 34-Pass Showdown

### 5.1 Major Breakthrough — `wal_compression = lz4` vs. `zstd` on In-Order `SiFive U74`
The legacy `SN770` `BrakerBox-VF2:BlackDrive` script inherited `wal_compression = zstd` from out-of-order `Milk-V Titan` without ablating `lz4` on `SiFive U74`. Controlled post-`CHECKPOINT` ablation on remote `pgbench -M prepared` Scale 300 (`~4.5 GB`, `c=16`, `30 s`) exposed a massive in-order CPU bottleneck:

| `wal_compression` Mode (`S300`, `c=16`, post-`CHECKPOINT`) | Sustained RW TPS | Avg Latency (ms) | Delta vs. `zstd` | Verdict |
| :--- | ---: | ---: | ---: | :--- |
| `zstd` *(prior BlackDrive default)* | `1,233.87` | `12.967` | Baseline | **Rejected:** FPI `zstd` stalls 2-wide In-Order U74 |
| **`lz4` [New BlackDrive Default]** | **`1,626.49`** | **`9.837`** | **`+31.8%` TPS / `-24.1%` lat** | **Selected:** retains FPI compression w/ minimal CPU tax |
| `off` *(uncompressed FPI)* | `1,659.51` | `9.641` | `+34.5%` (only `+2.0%` over `lz4`) | Rejected: full NAND write amplification on DRAM-less TLC |

### 5.2 Remote `pgbench` Burst Sweep (Scale 100) & 180 s Sustained Scale 300 Soak (`MuleBox → VF2`)

| Workload (`pgbench -M prepared`) | Stock RVDK Baseline (`zstd`, `IRQ0`, `dirty_ratio=10%`) | Tuned `BlackDrive` (`lz4`, `32M/128M`, `1155 HP`, `IRQ3`, `50/250/16`) | Verified Delta |
| :--- | :--- | :--- | ---: |
| **Scale 100 (`~1.5 GB`) `c=1` RW / RO** | `219.23 TPS (4.561 ms)` / `1,412.97 TPS (0.708 ms)` | **`282.32 TPS (3.542 ms)` / `1,956.34 TPS (0.511 ms)`** | **`+28.8%` RW / `+38.5%` RO** |
| **Scale 100 `c=4` RW / RO** | `944.66 TPS (4.234 ms)` / `6,521.84 TPS (0.613 ms)` | **`1,122.58 TPS (3.563 ms)` / `9,660.69 TPS (0.414 ms)`** | **`+18.8%` RW / `+48.1%` RO** |
| **Scale 100 `c=8` RW / RO** | `1,616.21 TPS (4.950 ms)` / `13,311.65 TPS (0.601 ms)` | **`1,792.91 TPS (4.462 ms)` / `15,242.18 TPS (0.525 ms)`** | **`+10.9%` RW / `+14.5%` RO** |
| **Scale 100 `c=16` RW / RO** | `1,986.12 TPS (8.056 ms)` / `17,706.13 TPS (0.904 ms)` | **`2,049.00 TPS (7.809 ms)`** / `17,334.71 TPS (0.923 ms)` | **`+3.2%` peak RW (>2k TPS!)** |
| **Sustained 180 s Scale 300 (`~4.5 GB`) `c=16` RW** | `1,430.71 TPS` (`257,217` tx, avg `11.181 ms`) | **`1,714.47 TPS` (`308,190` tx, avg `9.330 ms`)** | **`+19.8%` sustained TPS** |
| **Sustained 180 s S300 `p50 / p95 / p99 / p999`** | `9.786 / 17.615 / 23.663 / 218.731 ms` | **`8.021 / 14.316 / 20.414 / 216.622 ms`** | **`-18.0%` p50 / `-18.7%` p95 / `-13.7%` p99** |

### 5.3 Canonical `50M`-Row (`11 GB`) Seed, `io_combine_limit` & 34-Pass Cold-Cache Showdown (PyArrow Verified)
Deterministic `50,000,000`-row `LOGGED` seed (`4` workers, `wal_compression=lz4`) completed in **`16m 32s` (`992 s`)** — `605 s` insert (`82.6k rows/s`), **`188 s` B-Tree build (`266.0k keys/s`, `-32.9%` faster than `SN770`'s `280 s`!)**, `180 s` `VACUUM FREEZE + CHECKPOINT`, with NVMe flat at `24 °C` (`5` PLDA `completion polled` events recovered cleanly in `3000 ms`).

#### Plan-Verified `io_combine_limit` Ablation (`io_uring`, `eic=16`, Cold Cache, `SN7100 MDTS=7 = 512 KiB`)

| `io_combine_limit` | Parallel Seq Scan (`1.35M` blks) | Bitmap Heap Scan (`990,964` blks) | `msi_poll` Δ | Delta vs. PG 18 Default (`128kB`) |
| :--- | ---: | ---: | ---: | :--- |
| `128kB` (PG 18 default) | `56,144.41 ms` | `48,698.71 ms` | `2` | Baseline |
| **`256kB` (Selected Default)** | **`55,518.92 ms`** | **`43,891.77 ms`** | **`1`** | **`-1.1%` Seq / `-9.9%` Bitmap / `-50%` MSI polls** |
| `512kB` (`io_max_combine_limit` = `MDTS=7`) | `55,417.15 ms` | `43,646.45 ms` | `1` | `-1.3%` Seq / `-10.4%` Bitmap (`256kB` captures `95.1%`) |

#### 34-Pass Cold-Cache `io_method` & `32 MiB` HMB `eic` Showdown (`seed = 20270101`, `analyze_showdown.py`)

| Workload (`50M` Rows, Cold Cache) | `io_method` & Mode | EIC | N | P50 Exec (ms) | Stddev (ms) | NVMe Read (MiB/s) | HW IPC | Context Switches | Speedup vs. `sync (0)` |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Bitmap Heap Scan (`991k` blks)** | `sync` (strict blocking) | `0` | 3 | `84,060.35` | `1,685.92` | `91.6` | `0.55` | `539,311` | `1.00×` |
| **Bitmap Heap Scan (`991k` blks)** | `worker` (`io_workers=3`, **139 MSI polls!**) | `16` | 2 | **`303,976.33`** | `36,995.65` | `25.7` | `0.50` | `737,914` | **`0.28×`** *(PLDA storm)* |
| **Bitmap Heap Scan (`991k` blks)** | `sync` (`posix_fadvise`) | `16` | 3 | `47,202.75` | `458.01` | `161.3` | `0.54` | `8,409` | `1.78×` |
| **Bitmap Heap Scan (`991k` blks)** | **`io_uring` (buffered, prod default)** | **`16`** | 3 | **`45,832.86`** *(min `38.50 s`)* | `8,925.53` | **`166.2`** *(peak `196.8`)* | `0.45` | `1,003,265` | **`1.83×`** (**`6.63×`** vs. `worker`) |
| **Bitmap Heap Scan (`991k` blks)** | **`io_uring + O_DIRECT`** (**`0` MSI polls!**) | **`16`** | 2 | **`35,757.79`** *(min `35.21 s`)* | `781.09` | **`212.0`** | **`0.57`** | **`13,354`** | **`2.35×`** (**`-98.7%`** ctx-sw, **`8.50×`** vs. `worker`!) |
| **Bitmap Heap Scan (`991k` blks)** | `io_uring + O_DIRECT` | `32` | 2 | `39,267.22` | `59.88` | `193.4` | `0.51` | `10,172` | `2.14×` *(32M HMB thrash)* |
| **Bitmap Heap Scan (`991k` blks)** | `io_uring + O_DIRECT` | `64` | 2 | `44,857.77` | `110.83` | `169.7` | `0.45` | `11,356` | `1.87×` *(HMB thrash worsens)* |
| **Parallel Seq Scan (`1.35M` blks)** | `sync` (kernel readahead) | `0` | 3 | `48,793.18` | `371.10` | `212.8` | `0.60` | `16,324` | `1.00×` |
| **Parallel Seq Scan (`1.35M` blks)** | `worker` (`io_workers=3`) | `16` | 2 | `49,016.59` | `454.56` | `211.9` | `0.58` | `91,904` | `1.00×` |
| **Parallel Seq Scan (`1.35M` blks)** | `io_uring` (buffered) | `16` | 3 | `52,988.79` | `539.98` | `196.3` | `0.54` | `75,819` | `0.92×` |
| **Parallel Seq Scan (`1.35M` blks)** | **`io_uring + O_DIRECT`** | **`16`** | 2 | **`44,716.28`** *(min `43.93 s`)* | `1,116.52` | **`232.1`** | **`0.57`** | **`11,913`** | **`1.09×`** (**`-84.3%`** ctx-sw vs. buf) |

* **Root-Cause Proof (PLDA MSI-X Storm Is Silicon-Bound, Not SN770-Specific):** Even on `WD_BLACK SN7100 1TB` with `APST=0 / PS=0 / io_timeout=3000 ms`, `io_method = worker` still triggered **`139` `completion polled` timeouts** across 2 Bitmap Heap Scan passes (`303.98 s` P50), whereas `io_uring + O_DIRECT` recorded **`0` lost MSIs across all 12 passes**. Thus `io_method = io_uring` + `APST=0 / PS=0` + `io_timeout=3000 ms` is mandatory for **every** NVMe drive on JH7110.

---

## 6. Phase 1D — `PigeonCoop` (`eb7e1d0`) Edge Broker Burst, GC & 5-Minute Sustained Soak

Driven from the `2.5GbE` `MuleBox` (`16` concurrent MQTT v3.1.1 clients emitting authentic `core.CTDPayload` JSON events; PyArrow verified end-to-end commit latency `(ingested_at - event_timestamp)` and per-client `seq` integrity):

### 6.1 Stock vs. Candidate P1 / P2 / P3 (`GOGC`) Matrix

All tuned candidates ran with `GOMEMLIMIT=256MiB`, `max_conns=24`, `min_conns=4`; winning profile **P2** locks `batch_size=4000`, `flush_interval=50ms`, `queue_size=131072`, `GOMEMLIMIT=256MiB`, `GOGC=100`.

| Profile & Tier (`16` MQTT Clients) | Published | Committed | Delivery | Dropped / Gaps | Commit Latency `p50 / p95 / p99 / p999` (ms) | Peak Cgroup RAM |
| :--- | ---: | ---: | ---: | ---: | :--- | ---: |
| **Stock (`b=250, f=100ms, q=16k`) — Heartbeat `500/s` mixed** | `10,272` | `10,272` | `100.00%` | `0 / 0` | `49.36 / 93.68 / 100.08 / 101.37` | `23.6 MiB` |
| **P1 (`b=2000, f=50ms, q=65k, GOGC=100`) — Heartbeat `500/s`** | `10,272` | `10,272` | `100.00%` | `0 / 0` | `25.50 / 47.82 / 50.06 / 99.86` | `13.8 MiB` |
| **P2 (`b=4000, f=50ms, q=131k, GOGC=100`) [WINNER] — HB `500/s`** | **`10,272`** | **`10,272`** | **`100.00%`** | **`0 / 0`** | **`24.84 / 47.79 / 50.04 / 76.05`** (`-50%` p99!) | **`17.3 MiB`** |
| **Stock — Burst Wave (`2k ↔ 8k/s`, `30.5 s`, mixed `114 MB`)** | `150,880` | `105,957` | `70.23%` | `44,923 / 38,743` | `3,778 / 5,133 / 5,432 / 5,504` | `70.9 MiB` |
| **P1 (`b=2000`) — Burst Wave (`2k ↔ 8k/s`)** | `150,880` | `139,019` | `92.14%` | `11,861 / 6,225` | `2,413 / 3,921 / 4,200 / 4,334` | `69.0 MiB` |
| **P2 (`b=4000, q=131k`) [WINNER] — Burst Wave (`2k ↔ 8k/s`)** | **`150,880`** | **`142,056`** | **`94.15%`** | **`8,824`** (`-80.4%` vs stock) | **`1,495 / 2,769 / 2,947 / 3,040`** (`-45.8%` p99!) | `62.0 MiB` |
| **Stock — Ramp `6k / 8k / 10k ev/s` (`15.5 s`)** | `93k / 124k / 155k` | `82.2k / 75.8k / 73.5k` | `88.5 / 61.1 / 47.4%` | Peak `4,742 rows/s` | `p99 3,891 / 4,421 / 5,493` | `70.9 MiB` |
| **P1 (`b=2000`) — Ramp `6k / 8k / 10k / 12k ev/s`** | `93k..186k` | `93.0k / 109.7k / 108.3k / 102.6k` | **`100%`** @ `6k` · Peak `6,990 rows/s` | `0` @ `6k` | `p99 415 / 5,587 / 5,599 / 5,523` | `69.2 MiB` |
| **P2 (`b=4000, q=131k`) [WINNER] — Ramp `8k / 10k / 12k ev/s`** | `124k / 155k / 186k` | **`119.4k / 124.0k / 109.9k`** | `96.3 / 80.0 / 59.1%` | **Peak `8,003 rows/s` (`+68.8%`!)** | **`p99 3,837 / 3,743 / 4,708`** (`-33%` vs P1!) | **`59.7–66.1 MiB`** |
| **P3 (`GOGC=200`) [REJECTED] — Ramp `8k / 10k / 12k ev/s`** | `124k / 155k / 186k` | `116.4k / 110.4k / 90.0k` | `93.9 / 71.2 / 48.4%` | Regressed vs. `GOGC=100` | `p99 4,420 / 7,057 / 8,510` | **`135.5 MiB` (`2.1×` bloat!)** |

### 6.2 Sustained 5-Minute Multi-Checkpoint Append/Fsync Soak (`4,000 ev/s`, Mixed Payloads)
Continuous `300.5 s` mixed-payload stream (`~770 B` avg, `924.1 MB` wire payload) across **2 forced PostgreSQL `CHECKPOINT`s** (`112,139` buffers flushed, `6,248 ms` write + `59 ms` sync):
* **Delivery & Ledger Integrity:** **`1,202,000 / 1,202,000` committed (`100.00%` ZERO DROP, `0` duplicates, `0` per-client sequence gaps across all 16 clients!)**.
* **End-to-End Commit Latency (PyArrow):** `p50 = 241.43 ms`, `p95 = 824.05 ms`, `p99 = 1,191.87 ms`, `p999 = 1,452.10 ms`, `max = 1,561.19 ms` (inclusive of both live checkpoint waves).
* **Memory & Thermal Ceiling:** `pigeoncoop` cgroup peak **`34.83 MiB`** (`VmRSS 34.7 MiB`), `sfctemp = 38.52–38.75 °C`, NVMe `23 → 24 °C` composite / `31 °C` Sensor 1 flat, `0` thermal throttles.

---

## 7. Phase 1E — NFS-Ganesha V15.13, Linux `6.12` `READ_PLUS` Catch & Triple-Play Contention

### 7.1 `Btrfs zstd:1` & Warning-Free NFS-Ganesha V15.13
* **Local `Btrfs` 50%-Compressible `1M` Writes (`512 MiB` on `SN7100`):** `zstd:3` `213.33 MiB/s` → **`zstd:1` `221.74 MiB/s` (`+3.9%`)** with lower U74 CPU burn.
* **Linux `6.12` Client `O_DIRECT` + `vers=4.2` `READ_PLUS` Postmortem:** On `Linux 6.12.5-starfive` loopback NFSv4.2 mounts against `Ganesha V15.13`, `fio --direct=1 --rw=read` returned `EIO` at `offset=1048576` due to NFSv4.2 `OP_READ_PLUS` sparse-read interaction; mounting `vers=4.1` (or buffered `vers=4.2`) eliminated `EIO` immediately (`100%` pass).
* **Stock (`zstd:3`, unbounded RAM, `Nb_Worker` + `CLIENT` warnings) vs. Tuned (`zstd:1`, `MemoryHigh=2560M`, `RPC_Ioq_ThrdMax=256`, `MDCACHE NParts=17/65536`, `0` warnings):**
  * `1M` 50%-compressible writes: `42.83 MiB/s` (`p99 658.5 ms`, `p999 2,466.3 ms`) → **`59.39 MiB/s` (`+38.7%`)**, **`p99 467.7 ms` (`-29.0%`)**, **`p999 1,199.6 ms` (`-51.4%`!)**
  * `1M` Direct Read: **`248.66 MiB/s`** (`p99 12.26 ms`, `-5.0%`) | `4K` Direct RandRead: `10,691 IOPS` (`p99 0.79 ms`) | `cgroup memory.events high = 0` | Config warnings: **`0`**.

### 7.2 Combined 60-Second Triple-Play Contention Soak (Stock vs. Tuned, 1 Hz Telemetry)
Simultaneous `MuleBox` remote `pgbench` Scale 300 `c=16` RW + `MuleBox` remote `PigeonCoop` `2,000 ev/s` mixed payloads + on-box NFS-Ganesha `1M` 50/50 duplex compressible I/O:

| Metric (`60 s` Simultaneous Triple-Play) | Untuned Stock Baseline | Tuned `BrakerBox-VF2:BlackDrive` | Verified Delta |
| :--- | :--- | :--- | ---: |
| **PG 18.7 Scale 300 (`c=16`) OLTP** | `137.95 TPS` (`115.99 ms` avg) | **`210.28 TPS` (`76.09 ms` avg)** | **`+52.4%` TPS / `-34.4%` lat** |
| **NFS-Ganesha `1M` 50/50 Duplex (`R / W`)** | `40.99 / 43.33 MiB/s` (`84.32 MiB/s`) | **`62.67 / 65.57 MiB/s` (`128.24 MiB/s`)** | **`+52.1%` duplex throughput** |
| **`PigeonCoop` (`2k ev/s` mixed payloads)** | `34,426 / 121,008` (**`28.45%`**, `86,582` dropped!) | **`118,473 / 121,021` (`97.89%`, `3.44×` rows!)** | **`+69.44 pt` recovery** |
| **Peak `load1m` / `gmac_ov` / `ganesha high`** | `61.14` / `0` / `0` | **`44.73` (`-26.8%`)** / **`0`** / **`0`** | Lower contention, zero cgroup stalls |
| **IRQ Isolation (`nvme` / `sd` / `eth0`)** | **100% CPU 0** (`21k / 4k / 81k`) | **`nvme CPU0 [31.6k]`, `sd CPU2 [4.9k]`, `eth0 CPU3 [166.8k]`** | **100.0% 3-way PLIC separation** |
| **1 Hz Thermals (`sfctemp` / NVMe Comp / S1)** | `36.84–38.75 °C` / `23 °C` / `31 °C` | **`36.37–38.93 °C` / `23 °C` / `31 °C`** | Zero thermal rise on SN7100 |

---

## 8. Phase 2 — RaceCar Bloat Trim & Post-Trim Parity Verification

1. **Rootfs Footprint & Package Diff:** Purged **`74` bloat packages** (`474 → 400`: `build-essential`, `gcc-16*`, `g++-16*`, `binutils*`, `libc6-dev`, `linux-libc-dev`, `libstdc++-16-dev`, `postgresql-19*`, Phase 1 `fio`/`iperf3` + Ceph/Gluster/Boost/RDMA deps, unused `xfsprogs`), cleaned `/var/cache/apt/archives` (`236 MiB`), unused `/var/lib/postgresql/18/main` (`40 MiB`), and stale `/etc/postgresql/19`. Rootfs shrunk **`-906.3 MiB` (`-52.7%`)**: `1,721.0 MiB → 814.7 MiB`!
2. **Service Hardening & Preserved Forensics:** Masked NFSv3/RPC & timer daemons (`rpcbind.service`, `rpcbind.socket`, `nfs-ganesha-lock.service`, `rpc-statd.service`, `sysstat-rotate.timer`) and disabled redundant `pigeoneer.service` (`12` running services, **4 listening TCP ports** `:22, :1883, :2049, :5432`, **`0` failed units**). Preserved all runtime & forensic hooks (`postgresql-18`, `pgbench`, `psql`, `nfs-ganesha`, `pigeoncoop`, `pigeons`, `btrfs-progs`, `lvm2`, `nvme-cli`, `ethtool`, `linux-perf`, `zstd`, `rsync`, `python3`, `git`, `brakerrak`, `rvdk`).
3. **Post-Trim Verification Parity (Zero Regression Proven):**
   * **Sustained PG18 Scale 300 (`120 s`, `c=16`):** **`1,707.36 TPS`** (`-0.41%` vs Phase 1 `1,714.47`, `p50 8.08 / p95 13.97 / p99 18.89 ms` — `p99` actually improved `-7.5%`!).
   * **Burst Sanity (`PigeonCoop` `6,000 ev/s`, `15.5 s`):** **`92,999 / 92,999` (`100.00%` zero drop, `0` seq gaps)**.
   * **Sustained Multi-Checkpoint (`PigeonCoop` `4,000 ev/s`, `120.5 s` mixed + live `CHECKPOINT`):** **`482,005 / 482,005` (`100.00%` zero drop, `0` seq gaps, `p50 242.5 ms` vs Phase 1 `241.4 ms`)**.
   * **Broker-Restart & Replay/Durability Smoke:** Restarted `postgresql@18-main`, `nfs-ganesha`, and `pigeoncoop` → **`1,104 / 1,104` pre-restart rows persisted**, **`1,104 / 1,104` post-restart rows committed**, rpcbind-free NFSv4.1 mount/write/read passed (`0` Ganesha warnings).

---

## 9. Rejected Experiments Summary

| Experiment | Measured Result | Why Rejected |
| :--- | :--- | :--- |
| **PCIe `MRRS=4096 B` on `SN7100`** | `4K psync` `-1.9%` (`38.9k → 38.1k IOPS`), `8K randread` `-1.0%`, `128K` neutral | Zero sequential gain over PLDA `MaxPayload=128 B`; retains stock `512 B` |
| **NVMe `rq_affinity=2`** | `8K randread` **`-5.4%`** (`371.7 → 351.7 MiB/s`) | Cross-core completion IPIs thrash JH7110's unified `2 MiB` L2; keep `rq_affinity=1` |
| **`eth0` `RPS=6`** | Ping RTT `+7.3%` (`0.179 → 0.192 ms`), IRQs `+44.9%` | Cross-core packet steering hurts unified `2 MiB` L2 locality; keep `RPS=0 / XPS=0` |
| **`eth0` `31/128/8` coalescing** | IRQs `+49.0%`, GMAC overflows `+31.9%`, bidir out retx `+43.0%` | Better single-client ping/RO, but erodes broker headroom vs. `50/250/16` |
| **PG 18 `io_method = worker`** | **`303.98 s` Bitmap P50 (`0.28×` vs. `sync`), `139` PLDA MSI polls** | Triggers JH7110 PLDA multi-queue MSI-X lost-edge storm on `SN7100` too |
| **PG 18 `eic = 32 / 64`** | `O_DIRECT` Bitmap slowed `35.8 s → 39.3 s → 44.9 s` (`+25.4%`) | Exceeds `32 MiB` active HMB translation working set; keep `eic = 16` |
| **PG 18 `wal_compression = zstd`** | Post-checkpoint S300 RW `1,233.9 TPS` vs. `lz4` `1,626.5 TPS` | Burns 2-wide In-Order U74 cycles on FPIs; switched to **`lz4` (`+31.8%`)** |
| **`PigeonCoop` `GOGC = 200`** | Peak RAM doubled (`142 MiB`), `12k` commit fell `110k → 90k`, `p99 8.5 s` | Larger GC pauses stall embedded MQTT + `CopyFrom`; keep **`GOGC=100`** |
| **`PigeonCoop` `batch=2000 / q=65k`** | Peak `6,990 rows/s`, `10k` `p99 5.60 s` vs. `batch=4000 / q=131k` `8,003 rows/s`, `p99 3.74 s` | Strictly dominated by P2 (`batch=4000, flush=50ms, queue=131072`) |

---

## 10. Portability Caveats & Architectural Boundaries

1. **PCIe Gen2 ×1 (`VF2`) vs. PCIe Gen3/Gen4 (`P550`, `Titan`, `Jupiter 2`):** On VisionFive 2's `5.0 GT/s ×1` link (`~350–373 MiB/s`), `WD_BLACK SN7100` never hits an SLC-exhaustion cliff even across `160+ GiB` continuous writes because Gen2 ×1 paces writes below BiCS8 TLC direct-write speed. On `Gen3 ×4` (`~3.2 GB/s`) or `Gen4 ×4` (`~6.5 GB/s`) hosts, sustained writes **will** outpace dynamic pSLC cache and expose native TLC folding transitions — do not extrapolate VF2's flat `347 MiB/s` curve to multi-gigabyte/s PCIe buses.
2. **DRAM-less HMB (`SN7100` / `SN770`) vs. DRAM-Backed (`SN850X`):** Linux `6.12.5-starfive` caps HMB allocation at `32 MiB` (`HSIZE=8192`) for both `SN7100` (`hmpre=64 MiB`) and `SN770` (`hmpre=200 MiB`), anchoring `effective_io_concurrency = 16`. DRAM-backed drives (`SN850X`) hold full FTL maps in onboard DRAM and tolerate `eic = 32–64` on wider PCIe links.
3. **`SN7100` vs. `SN770` Upsets on VisionFive 2:**
   * **Transfer Ceiling (`MDTS`):** `SN7100` reports **`MDTS=7` (`512 KiB`)** vs. `SN770`'s `MDTS=8` (`1024 KiB`); setting `io_max_combine_limit = 512kB` stays strictly inside hardware limits on both drives.
   * **Controller Efficiency:** `SN7100` outperformed `SN770` across raw `4K` `psync` (`+6.3%`, `-20%` p99), `4K`/`8K` `io_uring` (`+2.4%`), `128K` single-stream (`+3.6%`), cold Seq Scan (`44.7 s` vs. `47.2 s`), `50M` B-Tree build (`-32.9%`), and showed far milder `MRRS=4096 B` degradation (`-1.9%` vs. `-17.5%`).
   * **Shared JH7110 PLDA Silicon Constraint:** Both `SN7100` (`139` MSI polls under `worker`) and `SN770` suffer JH7110 PLDA PCIe1 lost-MSI timeouts unless `io_method = io_uring`, `APST=0 / PS=0`, and `io_timeout = 3000 ms` are enforced.
   * **Slonik Transition Hazard:** Moving a VisionFive 2 from `Slonik18`/`Slonik19` to `BlackDrive` must remove `/etc/modprobe.d/95-brakerbox-vf2-slonik*-blacklist.conf` (which installs `btrfs /bin/false`); `brakerbox-vf2-blackdrive.sh` now handles this automatically.
4. **Single-NVMe `BlackDrive` (`nvme-direct`) vs. `BlackVault` Multi-RAID Boundaries:** `BrakerBox-VF2:BlackDrive` is strictly a single-NVMe edge data-broker edition (`lv_pgdata` + `lv_nfsvault` on one M.2 SSD). Multi-bay USB/SATA Btrfs RAID 10 warm-vault and cold-archive arrays belong exclusively to `BlackVault` hub builds on higher-I/O platforms (`P550`, `Titan`).
5. **JH7110 Warm-Reboot PCIe Quirk & Missing Kernel Features:** `Linux 6.12.5-starfive` lacks `XFS`, `BBR`, and `tc` `htb`/`fq_codel`/`cls_flower`, and VisionFive 2 v1.3B boards with active M.2 PCIe payloads can stall in OpenSBI during software warm `systemctl reboot`; perform a full power cycle when cold-rebooting bare-metal nodes.

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
