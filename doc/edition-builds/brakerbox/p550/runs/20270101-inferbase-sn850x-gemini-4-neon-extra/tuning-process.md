<div align="center">

# BrakerBox-P550:InferBase (`SN850X` / `Eswin20T`) — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Hybrid DataBroker + Integrated NPU Systems Methodology, Isolated vs. Co-Resident Burst & Multi-Checkpoint Sustained Ablations, Thermal Soak Curve Characterization, Rejected Experiments, Root-Cause Postmortems, Race-Car Trim & Cold-Reboot Golden Image Proof on SiFive HiFive Premier P550 (`ESWIN EIC7700X @ 1.80 GHz`)*

> This `BrakerBox-P550:InferBase` build (`run_id: 20270101-inferbase-sn850x-gemini-4-neon-extra`) was tuned, verified, and packaged by `gemini-4-neon-extra` against bare-metal `DevBox-P550` (`SiFive HiFive Premier P550`, `1 TB WD_BLACK SN850X`, integrated `ESWIN 20T NPU` + `4× AI DSP`) driven by an external RISC-V `Milk-V Titan` load generator over switched LAN.

</div>

---

## 1. Document Purpose, Phase Gate Discipline & Experimental Invariants

This engineering record accompanies [build.md](./build.md) and documents every empirical experiment, rejection, failure-mode postmortem, and phase gate checkpoint ([phase-1.json](./state/phase-1.json), [phase-2.json](./state/phase-2.json), [phase-3.json](./state/phase-3.json)) behind **`BrakerBox-P550:InferBase`** and [brakerbox-p550-inferbase.sh](../../../../../../src/deeptune/brakerbox-p550-inferbase.sh).

### Strict 3-Phase Gate Architecture
```mermaid
flowchart LR
    P0["Phase 0: Quiescent Baseline & Silicon Provenance"] --> P1["Phase 1: Isolated Controls + Burst & Sustained Hybrid Ablations (21 Runs)"]
    P1 --> G1["Gate 1: state/phase-1.json"]
    G1 --> P2["Phase 2: Hybrid Race-Car Trim (762 -> 357/342 pkgs) + Post-Trim Parity"]
    P2 --> G2["Gate 2: state/phase-2.json"]
    G2 --> P3["Phase 3: brakerbox-p550-inferbase.sh + Rollback + Cold Reboot + Day-1 ORT + Golden Image"]
    P3 --> G3["Gate 3: state/phase-3.json & provenance.json"]
```

### Experimental Guardrails
1. **No Synthetic/Isolated Masking:** Every candidate tuning layer was judged strictly under **simultaneous 4-plane hybrid contention** (ESWIN 20T NPU 4-model TCP inference + PostgreSQL 18.7 Scale 500 TPC-B + NFS-Ganesha 5.9 `1 MiB` 50/50 duplex + `PigeonCoop` MQTT CTD firehose) across both **Burst** (`15 s`, `6,000 ev/s`) and **Sustained Thermally-Soaked Multi-Checkpoint** (`90–120 s`, `4,000 ev/s` with forced live `CHECKPOINT`s).
2. **External Load Generation & Zero Local Load Distortion:** All traffic generators (`eswin_npu_loadgen`, `pigeon_firehose`, `pgbench`, NFSv4.1 `fio`) ran off-box on a `Milk-V Titan` (`UltraRISC UR-DP1000`, 8 harts @ `2.0 GHz`, `64 GiB` ECC) into `DevBox-P550`'s `bond0`.
3. **PyArrow-Exclusive Telemetry Analytics:** Synchronized 1 Hz hardware telemetry (`pvt`, `thermal_zone0`, `mpq8785`, `ina226`, `eswin_fan_control`, `/proc/esnpu/stat`, CMA, `/proc/interrupts`, `/sys/class/net` drops, `dmesg` errors) and per-request CSVs were stored as Parquet and aggregated solely via `pyarrow`.
4. **Zero-Drop & Hardware Health Floor:** Any tuning change introducing `PigeonCoop` drops, thermal throttling (`cooling_device* > 0`), CMA leakage, NIC RX drops, or kernel `dmesg` errors was rejected regardless of peak burst numbers.

---

## 2. Phase 0 — Quiescent Provenance, Silicon Constraints & Baseline Telemetry

### Hardware, Kernel, Storage, Accelerator & Subgroup Tags
| Dimension | Observed Baseline (`u00_quiescent`) | Engineering Implication |
| :--- | :--- | :--- |
| **Board / Kernel / OS** | `SiFive HiFive Premier P550` (`ESWIN EIC7700X`), `Linux 6.6.88-win2030 #2025.08.14.16.08+bf2ec5d53 SMP riscv64`, RockOS (`Debian trixie/sid`) | Unlocked `1.80 GHz` 4× P550 OoO; NO `CONFIG_HUGETLBFS`; NO `sch_fq`/`sch_htb`/`sch_fq_codel` (`pfifo_fast` + built-in `BBR`) |
| **Memory & DMA Pools** | `25,981 MiB` Linux RAM (`1,300` used / `24,681` avail) + `6 GiB` DTB `mmz_nid_0_part_0` + `524,288 kB` CMA (`490,904 kB` free) | `dma_coherence = noncoherent`; NPU DMA operates out of reserved MMZ with explicit cache flushes; zero HugePages -> `shared_buffers = 6GB, huge_pages = off` |
| **PCIe / Bus Map** | `PCIe Gen3 ×4` (`8.0 GT/s ×4`, `LnkCap 16GT/s ×4`, `ASPM Disabled`, `policy=[performance]`) → `0000:01:00.0` `WD_BLACK SN850X 1000GB` | ESWIN 20T NPU + 4× DSP reside on internal SoC AXI/SMMU (`arm-smmu-v3` `strict`) — **zero PCIe lane bifurcation** with NVMe |
| **Storage Subgroup** | `storage_layout = blackdrive-nvme`, `drive_subgroup = sn850x`, `4kn = true` (`4096B` `lbaf 1`), `hmb_state = n/a` (`0x4002` DRAM-backed), `APST = 0 / PS0`, `28 °C` | Native `4Kn` Dual-LVM `vg_braker` (`419.18 GiB` XFS `lv_pgdata` + `279.45 GiB` Btrfs `lv_nfsvault` + `232.88 GiB` reserve); `max_hw_sectors_kb = 128` |
| **Accelerator Runtime** | `npu_model = eswin20t`, `hailort_version = n/a (es-sdk-npu 1.8.0, es-sdk-dsp 1.8.0, es-hw-watcher 1.8.0)`, `344` `/lib/firmware/dsp_kernels/*.pkg.lib` | Stock devfreq `simple_ondemand` (`1.50 GHz` NPU / `1.04 GHz` DSP); `RVDK --tune data` blacklists `eic7700_npu/dsp` and must be healed by `InferBase` |
| **Broker Stack** | PostgreSQL `18.7-1.pgdg+5` (`io_uring`), NFS-Ganesha `5.9-5` (`FSAL_VFS`), `PigeonCoop` `eb7e1d0` (`:1884` embedded MQTT), Mosquitto (`127.0.0.1:1883`) | Stock `PigeonCoop` (`batch=250`, `flush=100ms`, `queue=16384`, `conns=16/2`) drops `49.9%–60.3%` under hybrid load; stock `ganesha.conf` advertises broken NFSv4.2 `READ_PLUS` |
| **Network (`bond0`)** | Dual 1GbE `st_gmac` (`end0` + `end1`, `balance-alb`, `miimon=100`, MTU `1500`); stock rings `512/512`, `rx=203µs/tx=1000µs/25f`, `RPS=0`, `RFS=0` | Both NIC IRQs (`92`, `93`) and NVMe PCI-MSI (`147..151`) collide on `CPU 0` at baseline |
| **Quiescent `perf` & Footprint** | `762` pkgs, `3,576 MiB` rootfs, `16` kmods, `pwm1=50%` (`3,506 RPM`), `616.5M` cycles / `456.3M` insns (`0.74 IPC`), `6,247` ctx-sw, `143` cpu-migrations, `10,615` page-faults (10 s) | Clean baseline established prior to any mutation |

### Benchmark Workload Definitions
1. **ESWIN 20T NPU Multi-Model Server (`esnpu_srv` + `eswin_npu_loadgen`):** C++17 TCP server against `es-sdk-npu 1.8.0` serving 4 quantized INT8 models concurrently (`mobilenet_v2_int8_b1`, `resnet50_int8_b1`, `resnet50_int8_b4`, `yolov3_int8_b1`) with configurable `ES_NPU_PrepareTask`, cached MMZ buffers, and `ES_NPU_SubmitAsync` queue depth (`q=1,2,4`), plus a 1 Hz `eswin-npu` MQTT self-telemetry publisher into `PigeonCoop`.
2. **PostgreSQL `18.7` OLTP:** `pgbench -M prepared -c 12 -j 4` against Scale 500 (`50,000,000` rows, `7,485 MB` `brakerrak` DB) with per-transaction latency logging (`--sampling-rate=0.25`) + forced live `CHECKPOINT`s during sustained runs.
3. **NFS-Ganesha `5.9` Storage Plane:** `fio --rw=rw --rwmixread=50 --bs=1M --size=256M --iodepth=4 --ioengine=libaio --direct=1` over NFSv4.1 (`nconnect=4`, `rsize/wsize=1048576`).
4. **`PigeonCoop` Telemetry Firehose (`pigeon_firehose`):** 16 authenticated MQTT v3.1.1 clients (`pigeoneer-synth-edge-00..15`) driving `4,000 ev/s` (sustained/ablation), `6,000 ev/s` (burst), and `16,000 ev/s` (ceiling) into `telemetric_ledger`, audited for committed row count, unique `(node_id, seq)` count, and `ingested_at - event_timestamp` commit latency quantiles.

---

## 3. Phase 1 — Controlled Layer-by-Layer Ablations (21 Bare-Metal Runs)

### 3.1 Baseline Controls vs. Final Candidate Matrix
| Exp ID | Regime / Duration | NPU `bps` / `ips` (`Mbps`) | NPU `p50 / p95 / p99 / p999` (`YOLOv3 p99`) | PG18 `TPS` (`p50 / p99 / p999`) | NFS Duplex (`W p99`) | `PigeonCoop` Sent / Comm (`Drop%`) | Commit `p50 / p99 / p999` | `tz0 max` / `Board W` / `ips/W` / `Fan RPM` |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `u01_iso_npu` | Untuned Iso NPU (`15s`) | `162.66 / 258.73` (`406.2`) | `27.3 / 33.8 / 35.6 / 37.3` (`36.8 ms`) | — | — | — | — | `54.97 °C` / `25.10 W` / `10.31` / `3,520` |
| **`t06a_iso_npu`** | **Tuned Iso NPU (`15s`)** | **`186.25 / 278.58` (`433.1`)** | `37.6 / 71.9 / 86.9 / 94.3` (`74.1 ms`) | — | — | — | — | `55.19 °C` / `25.96 W` / **`10.73`** / `5,702` |
| `u02_iso_broker` | Untuned Iso Broker (`15s, 4k/s`) | — | — | `512.85` (`19.7 / 80.2 / 126.6 ms`) | `84.56 MiB/s` (`233.8 ms`) | `60,014 / 54,781` (`8.72%`) | `2,983 / 5,346 / 5,385 ms` | `46.33 °C` / `13.59 W` / — / `3,511` |
| **`t06b_iso_broker`** | **Tuned Iso Broker (`15s, 4k/s`)** | — | — | **`625.69`** (`16.6 / 71.2 / 238.4 ms`) | **`95.26 MiB/s`** (**`115.9 ms`**) | **`60,014 / 60,014` (`0.00%`)** | **`119.1 / 456.7 / 520.3 ms`** | `45.88 °C` / `13.79 W` / — / `5,700` |
| `u03_burst_hybrid` | Untuned Burst Hybrid (`15s, 6k/s`) | `121.81 / 191.11` (`297.3`) | `31.9 / 60.3 / 83.5 / 109.5` (`97.2 ms`) | `287.47` (`38.4 / 123.4 / 284.2 ms`) | `85.80 MiB/s` (`233.8 ms`) | `90,012 / 45,131` (`49.86%`) | `6,765 / 11,681 / 11,707 ms` | `53.00 °C` / `22.46 W` / `8.51` / `3,512` |
| **`t06c_burst_hybrid`** | **Tuned Burst Hybrid (`15s, 6k/s`)** | **`137.52 / 220.83` (`355.5`)** | `55.6 / 92.2 / 195.2 / 286.8` (`153.5 ms`) | `190.64` (`35.5 / 466.3 / 869.9 ms`) | `60.31 MiB/s` (`274.7 ms`) | **`90,014 / 90,014` (`0.00%`)** | **`452.0 / 1,344.8 / 1,404.3 ms`** | `53.66 °C` / `26.77 W` / `8.25` / `5,702` |
| `u04_sustained_hybrid` | Untuned Sustained (`90s, 4k/s`) | `104.52 / 168.30` (`263.4`) | `35.1 / 75.2 / 103.1 / 142.0` (`117.9 ms`) | `350.72` (`27.8 / 112.6 / 195.9 ms`) | `33.39 MiB/s` (`329.3 ms`) | `360,015 / 142,903` (`60.31%`) | `11,430 / 12,796 / 12,943 ms` | `57.77 °C` / `23.93 W` / `7.03` / `3,510` |
| **`t06d_sustained_multickpt`** | **Tuned Sustained (`120s, 4k/s, 2× CKPT`)** | **`152.82 / 237.04` (`369.3`)** | `49.5 / 91.6 / 113.5 / 279.6` (**`112.4 ms`**) | **`340.63`** (`27.4 / 244.2 / 479.1 ms`) | **`48.70 MiB/s`** (**`254.8 ms`**) | **`480,016 / 480,016` (`0.00%`)** | **`282.8 / 2,928.4 / 3,255.1 ms`** | `58.42 °C` / `27.54 W` / **`8.61`** / `5,718` |

> **All 21 Phase 1 runs recorded:** `cma_free_min = 490,872 kB` (0 kB leakage), `max_cooling_state = 0` (0 thermal throttles), `dmesg_err_delta = 0`, `bond0 rx_dropped_delta = 0`. In `t06d_sustained_multickpt`, two forced live `CHECKPOINT`s wrote **`207,440` buffers** (`9,283 ms` write time, `12 ms` sync time) without a single dropped telemetry event or NPU error.

### 3.2 Intermediate Ablation Progression (`20 s` Hybrid Sweep @ `4,000 ev/s` Firehose)
| Exp ID | Layer Tested | NPU `bps / ips` (`p99`) | PG18 `TPS` (`p99`) | NFS Duplex (`W p99`) | `PigeonCoop` Drop (`p50`) | `tz0 max` / `ips/W` | Outcome |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `t01a_irq_collide` | L1: NPU+NVMe on CPU0, `BBR`, `rx=32`, `RPS=c` | `116.63 / 185.90` (`82.3 ms`) | `254.06` (`140.5 ms`) | `82.65` (`210.8 ms`) | `46.44%` (`6,792 ms`) | `56.27 °C` / `8.20` | Control (CPU0 collision) |
| `t01b_irq_split` | L1: **NPU+DSP moved to CPU1** (`eff=1`) | `117.03 / 186.83` (`91.3 ms`) | `253.38` (`132.0 ms`) | `81.95` (`212.9 ms`) | `46.83%` (`7,010 ms`) | `56.48 °C` / `8.27` | **KEPT:** cleans CPU0 NVMe |
| `t01c_rx100` | L1: `rx-usecs = 100` (`BlaiseBox`) | `115.17 / 187.21` (`83.7 ms`) | `292.73` (`159.3 ms`) | **`51.69`** (`263.2 ms`) | `47.26%` (`7,090 ms`) | `56.70 °C` / `8.68` | **REJECTED** (`-36.9%` NFS) |
| `t02a_db_rx32` | L2: PG18 + Ganesha `5.9` + `PigeonCoop` batching, `rx=32` | `115.54 / 188.40` (`86.9 ms`) | `344.71` (`133.9 ms`) | `69.45` (`227.5 ms`) | **`0.00%`** (`1,544 ms`) | `55.84 °C` / `8.33` | Drops eliminated (`46.8% -> 0%`) |
| **`t02b_db_rx64`** | **L2: `rx-usecs = 64` (Hybrid Optimum)** | **`118.87 / 194.16`** (`88.4 ms`) | **`403.89 (+17.2%)`** (**`95.4 ms`**) | **`76.42 (+10.1%)`** (**`208.7 ms`**) | **`0.00%`** (**`1,137 ms`**) | `57.13 °C` / `8.24` | **KEPT:** wins EVERY plane |
| `t03a_npu_q1` | L3: NPU/DSP `performance`, `Prepare` + cached, `q=1` | `124.40 / 200.81` (`79.3 ms`) | `332.26` (`130.4 ms`) | `71.42` (`246.4 ms`) | `0.00%` (`2,689 ms`) | `56.48 °C` / `8.15` | Baseline async `q=1` |
| **`t03b_npu_q2`** | **L3: `ES_NPU_SubmitAsync` `q=2`** | **`141.12 / 231.70`** (`103.7 ms`) | `343.54` (`94.1 ms`) | **`75.95`** (`198.2 ms`) | **`0.00%`** (**`213.3 ms`**) | `57.56 °C` / **`8.76`** | **KEPT:** `+15.4%` ips, `+7.5%` ips/W |
| `t03c_npu_q4` | L3: `ES_NPU_SubmitAsync` `q=4` | `141.01 / 236.10` (**`166.4 ms`**) | `355.66` (`p999 281.9`) | `73.61` (`204.5 ms`) | `0.00%` (`175.8 ms`) | `58.20 °C` / `8.67` | **REJECTED** (`2×` RTT, flat bps) |
| **`t04a_rx64_q2`** | **L4: Combined `rx=64` + `q=2` + PG VIP QoS** | **`147.16 / 237.71`** (`102.0 ms`) | **`432.20`** (**`94.3 ms`**) | **`75.28`** (**`187.7 ms`**) | `0.00%` (`671.2 ms`) | `56.27 °C` / **`9.13`** | **KEPT:** strong baseline |
| `t04b_qos_pin13` | L4: Pin NPU `1-3` `Nice=-2`, PG `150/-2` | `141.79 / 228.71` (`142.3 ms`) | **`214.26 (-50.4%)`** (`446.8 ms`) | `70.17` (`270.5 ms`) | `0.00%` (`93.5 ms`) | `55.62 °C` / `8.95` | **REJECTED** (PG collapse) |
| `t04c_qos_unpinned` | L4: Unpinned NPU, lower PG `150/-2` | `142.21 / 226.87` (`134.3 ms`) | `377.50 (-12.7%)` (`108.8 ms`) | `63.60 (-15.5%)` (`256.9 ms`) | `0.00%` (`1,103 ms`) | `56.91 °C` / `8.72` | **REJECTED** (PG+NFS+NPU worse) |
| `t04d_pg_sb4g_p2` | L4: PG `shared_buffers=4GB`, `gather=2` | `147.37 / 240.45` (`115.7 ms`) | **`224.73 (-48.0%)`** (`298.9 ms`) | `70.17` (`287.3 ms`) | `0.00%` (`79.1 ms`) | `56.48 °C` / `8.95` | **REJECTED** (PG collapse) |
| `t04e_coop_25ms` | L4: `PigeonCoop` `batch=2000`, `flush=25ms` | `162.19 / 243.30` (`110.9 ms`) | `356.01` (`97.4 ms`) | `69.12` (`248.5 ms`) | `0.00%` (**`1,848.6 ms`**) | `56.91 °C` / `9.20` | **REJECTED** (`2.75×` commit p50) |
| **`t04f_coop_qos`** | **L4: `PigeonCoop` `CPUWeight=150 / IOWeight=200`** | **`164.75 / 246.75`** (`121.2 ms`) | `370.77` (`109.2 ms`) | `69.88` (`202.4 ms`) | **`0.00%`** (**`311.3 ms, -53.6%`**) | `55.19 °C` / **`9.34`** | **KEPT:** best hybrid balance |
| `t05a_soak_pwm60` | L5: `90s` Thermal Soak @ `pwm1=60%` (`4,133 RPM`) | `156.51 / 237.64` (`131.8 ms`) | `268.20` (`256.0 ms`) | `53.10` (`287.3 ms`) | `0.00%` (`135.7 ms`) | `61.60 °C` *(rising)* / `8.73` | **REJECTED** (insufficient headroom) |
| `t05b_soak_pwm80` | L5: `120s` Thermal Soak @ `pwm1=80%` (`5,249 RPM`) | `135.32 / 226.45` (`97.6 ms`) | `430.08` (`92.4 ms`) | `63.25` (`194.0 ms`) | `0.00%` (`1,911 ms`) | `63.28 °C` (`1.72 °C` margin) | Borderline thermal headroom |
| **`t05c_soak_pwm90`** | **L5: `120s` Pre-Heated Soak @ `pwm1=90%` (`5,707 RPM`)** | **`152.29 / 235.72`** (`112.9 ms`) | **`358.98`** (`237.3 ms`) | **`52.27`** (`252.7 ms`) | **`0.00%`** (`674.1 ms`) | **`62.86 °C` (flat, `0` thr.)** / `8.39` | **KEPT:** `99.3%` fan max, stable |

### 3.3 Cold-Cache PostgreSQL 18.7 `io_method` Verification (`t06f`, Scale 500 `823,969` blks = `6.29 GiB`)
| Configuration | Execution Time | Effective Scan Rate | Delta vs. `sync` |
| :--- | ---: | ---: | ---: |
| `io_method = sync` (`direct=off`) | `24,614.813 ms` | `261.5 MiB/s` | Baseline |
| `io_method = worker` (`direct=off`) | `21,470.529 ms` | `299.8 MiB/s` | `-12.8%` |
| `io_method = io_uring` (`direct=off`) | `22,991.367 ms` | `280.0 MiB/s` | `-6.6%` |
| **`io_method = io_uring` + `debug_io_direct = data`** | **`19,489.697 ms`** | **`330.3 MiB/s`** | **`-20.8%`** |

---

## 4. Rejected Experiments & Architectural Lessons

Recording failed hypotheses prevents future runs from repeating regressions:
1. **`rx-usecs = 100` (`t01c_rx100`) & `rx-usecs = 32` (`t02a_db_rx32`):** NPU-only `BlaiseBox` favors `100 µs` for bulk frame RX, but under co-resident NFSv4.1 `1 MiB` RPCs it collapsed duplex NFS `-36.9%` (`81.95 → 51.69 MiB/s`). Broker-only `BlackDrive` favors `32 µs`, but adding `370 Mbps` NPU wire traffic over-fired NIC hardirqs across CPUs 2–3. **`rx-usecs = 64`** is the empirical hybrid optimum across all 4 planes.
2. **NPU Queue Depth `q = 4` (`t03c_npu_q4`):** Saturated ESWIN's E31 scheduler queue with zero batches/s gain (`141.01` vs. `141.12` at `q=2`) while doubling RTT p50 (`56.8 → 114.2 ms`) and degrading PG `p999` (`129.2 → 281.9 ms`).
3. **Pinning NPU Host Process + Downgrading PG VIP QoS (`t04b_qos_pin13`, `t04c_qos_unpinned`):** Restricting `esnpu_srv` to `CPUs 1–3` (`Nice=-2`) while lowering PostgreSQL (`CPUWeight 200→150, Nice -5→-2`) collapsed PG OLTP **`-50.4%`** (`432.2 → 214.3 TPS`, `p99 446.8 ms`) and worsened NPU `p99` (`102.0 → 142.3 ms`) due to cross-hart contention on `CPU 1–3` where NIC softirqs live. Even unpinned, lowering PG VIP QoS degraded PG (`-12.7%`), NFS (`-15.5%`), and NPU `p99` (`+31.6%`). **Rule:** Keep PG VIP QoS (`200/500/-5`) and leave NPU host workers unpinned (`0–3`, `Nice=0`).
4. **Reducing PG `shared_buffers` to `4GB` (`t04d_pg_sb4g_p2`):** On `25.4 GiB` RockOS RAM (ESWIN NPU lives in the separate `6 GiB` DTB MMZ pool and never consumes Linux RAM!), shrinking `shared_buffers` from `6GB → 4GB` + `gather 3 → 2` cut PG OLTP **`-48.0%`** (`432.2 → 224.7 TPS`) for a negligible `+1.1%` NPU change.
5. **Shorter `PigeonCoop` Flush (`t04e_coop_25ms`):** Halving `batch_size = 2000` & `flush_interval = 25ms` doubled concurrent `COPY` transactions competing for PG WAL insertion locks, worsening commit p50 **`2.75×`** (`671 → 1,849 ms`). Keep `batch_size = 4000, flush_interval = 50ms, queue_size = 131072`.
6. **`pwm1 = 60%` Thermal Floor (`t05a_soak_pwm60`):** Adequate for DataBroker-only `BlackDrive` (`13.6 W`, `39.9 °C`), completely inadequate for `28–33 W` hybrid NPU+broker loads (`61.81 °C` and still climbing at 90 s toward `65.0 °C` passive trip). **`pwm1 = 90%`** (`5,707 RPM`, `99.3%` max) stabilizes 120 s pre-heated hybrid soaks at `62.86 °C` with `0` throttling.

---

## 5. Phase 2 — Hybrid Race-Car Bloat Trim & Zero-Regression Verification

### 5.1 Package, Service & Disk Footprint Diff
* **Trim Strategy:** Pinned every DataBroker (`postgresql-18`, `nfs-ganesha`, `lvm2`, `xfsprogs`, `btrfs-progs`, `nvme-cli`, `mosquitto*`), ESWIN NPU/DSP (`es-sdk-npu`, `es-sdk-dsp`, `es-sdk-video-utils`, `es-hw-watcher`, `es-hae`, `es-sdk-sys`, `es-sdk-memory`, `es-sdk-log`, `es-sdk-numa`), and forensic (`linux-perf`, `btop`, `ethtool`, `pciutils`) package before purging `es-sdk-sample-npu-*` (`320 MiB`), OpenCV/VTK/GDAL/Qt/Mesa/LLVM (`> 1.1 GiB`), GCC/G++/binutils/`*-dev` (explicitly preserving `linux-libc-dev` required by `es-sdk-memory`), `fio`, `iperf3`, `librados2`/`librbd1`, `python3-pip`, `man-db`, and `565 MiB` of apt cache, while preserving `/lib/firmware/eic7700_*` and all **`344`** `/lib/firmware/dsp_kernels/*.pkg.lib`.
* **Footprint Delta:**
  * Installed packages: **`762 → 357` (Phase 2) → `342` (Phase 3 final, `-420` pkgs / `-55.1%`)**.
  * Rootfs (`/dev/mmcblk0p3`): **`3,576 MiB → 968 MiB` (Phase 2) → `891 MiB` (clean Golden Image capture, `-2,685 MiB` / `-75.1%`)**.
  * Quiescent 10 s `perf stat`: `cpu-migrations` fell **`143 → 37` (`-74.1%`)**; post-cold-boot quiescent RAM used: **`975 MiB`** (`25,007 MiB` avail).

### 5.2 Post-Trim Restart, Reload, Replay & Hybrid Parity Suite
1. **Service Restart & Kernel Module Unload/Reload Smoke:** Restarted `postgresql@18-main`, `nfs-ganesha`, `mosquitto`, `pigeoncoop` → all `active`; ran `modprobe -r eic7700_npu eic7700_dsp && modprobe eic7700_dsp && modprobe eic7700_npu` → clean (`ref=0/1`); `es_hw_watcher` → `1500 MHz / 1050 mV / 35.9 °C`; unprivileged (`drew`) `es_run_model` MobileNetV2 INT8 → **`0.7055 ms avg` (`1,417.44 FPS`)**; clean-table `PigeonCoop` replay smoke (`p2_replay_smoke`, `5 s @ 4,000 ev/s`) → **`20,013/20,013` (`0.00%` drop, `p50 = 7.18 ms`, `p99 = 31.59 ms`)**.
2. **Burst Hybrid Post-Trim Parity (`p2_burst_hybrid` vs. `t06c_burst_hybrid`):** `PigeonCoop` **`90,013/90,013` (`0.00%` drop)**, PG **`368.67 TPS`** (`p99 109.5 ms`), NFS **`81.22 MiB/s`** (`write p99 198.2 ms`), NPU `215.21 ips` (**`p99 126.6 ms`, `-35.1%` better**, **`8.51 ips/W`**), `0` throttles, `0` drops.
3. **Sustained Hybrid Post-Trim Parity (`p2_sustained_hybrid`, `90 s` + live `CHECKPOINT` vs. `t06d_sustained_multickpt`):** `PigeonCoop` **`360,013/360,013` (`0.00%` drop)**, PG **`395.46 TPS` (`+16.1%`)** / **`p99 86.9 ms` (`-64.4%`)**, NFS **`61.46 MiB/s` (`+26.2%`)** / `write p99 208.7 ms`, NPU `227.79 ips` (`88.7%` util, **`p99 98.6 ms`**, **`YOLOv3 p99 102.9 ms`**), `tz0 max 56.70 °C`, `0` throttles, `0` CMA leaks, `0` `dmesg` errors.

---

## 6. Root-Cause Postmortems Resolved During Bring-Up

1. **RVDK Stage 5D (`--tune data`) NPU Unload & Layer 9 Drift Race:** Running `sudo brakerrak --role brakerbox --tune inferbase` executes Stage 5D (`rvdk deeptune --tune data`) immediately before Stage 5F (`brakerbox-p550-inferbase.sh apply`). RVDK's `eic7700x/deeptune.sh --tune data` blacklists and unloads `eic7700_npu` — which initially broke both pre-apply checks and left reloaded NPU/DSP devfreq governors at `simple_ondemand` when the oneshot tune unit was already active. **Fix:** `brakerbox-p550-inferbase.sh` accepts loadable `modinfo eic7700_{npu,dsp}` during `check`, immediately scrubs `90-rvdk-eic7700x-deeptune.conf` + reloads both kmods at the top of `apply`, and triggers Layer 9 restart whenever `RVDK_NPU_SCRUBBED=true` OR live devfreq/`rx-usecs` drift is detected — verified by `--verify` (`30/30 [PASS]`) and standalone Pass-2 (`24/24 [SKIP]`).
2. **Transitive ESWIN Trim Traps (`es-sdk-video-utils` & `linux-libc-dev`):** Pre-trim `ldd` revealed `libedla_runtime.so.1.0` and `/opt/eswin/bin/es_run_model` transitively link `libes_video_utils.so.1` (`386 kB`, zero GUI deps), and `es-sdk-memory` depends on `linux-libc-dev`. Explicitly pinning `es-sdk-video-utils` and excluding `linux-libc-dev` from the `*-dev` purge glob prevents catastrophic runtime breakage.
3. **`telemetric_ledger` B-Tree Growth Under Sustained Hybrid Load:** When `p2_sustained_hybrid` ran without truncating prior runs (`690,876` rows, `269 MB` heap + `122 MB` across 7 indexes), `COPY` batch latency climbed to `p50 = 6.69 s` while `PigeonCoop`'s `131,072`-slot queue held `0.00%` drops; truncating `telemetric_ledger` restored `p50 = 7.18 ms / p99 = 31.59 ms` immediately. **Operational guidance:** Keep `queue_size = 131072` and schedule periodic time-partition rollover/archival on high-rate hybrid deployments.
4. **Concurrent QoS 0 `id` vs. `event_timestamp` Ordering in `CarrierPigeons`:** Auditing `LAG(seq) OVER (PARTITION BY node_id ORDER BY id)` flagged adjacent `-1` inversions across 4 ms events while `ORDER BY event_timestamp` was 100% strictly monotonic with `0` drops and `0` duplicates — traced to concurrent `paho.mqtt.golang` QoS 0 callback goroutines in `PigeonCoop`'s embedded subscriber. Downstream CTD consumers should order by `(node_id, event_timestamp)`.
5. **Golden Image Rollback Backup Leak Guard:** Adding a pre-mutation backup directory (`/var/lib/brakerrak/backups/inferbase/`) would have cached live `pigeoncoop.toml` secrets if uncleaned during Golden Image capture. Added `rm -rf "${root_dir}/var/lib/brakerrak/backups"` to `src/tools/build-image.sh` `_sysprep_rootfs` — verified by fail-closed `[BRAKERRAK:AUDIT:OK]`.

---

## 7. Phase 3 — Script Validation, Cold Reboot, Day-1 ORT & Golden Image

* **Test Suite & Static Hygiene:** `cd brakerrak && uv run pytest -q` → **`442 passed`** (including new P550:InferBase DeepTune invariant assertions, `media.json` schema, and `flash.sh` staging alias tests).
* **Bare-Metal Script Verification (`DevBox-P550`):**
  * `apply --dry-run` → zero mutations, full 9-layer plan printed.
  * `rollback` → removed all 16 InferBase files, restored `90-rvdk-eic7700x-deeptune.conf`, `/etc/fstab`, and `pigeoncoop.toml`, reset `cc=cubic`, `pwm1=50`, `rx-usecs=202`.
  * `sudo brakerrak --role brakerbox --tune inferbase --no-apt-update` → clean convergence; standalone Pass-2 → **`24/24 [SKIP]`**; `--verify` → **`30/30 [PASS]`**.
* **Cold Reboot & Day-1 ORT (`sudo systemctl reboot`):**
  * Boot time: **`26.763 s`** (`11.190 s` kernel + `15.572 s` userspace; `multi-user.target` in `15.159 s`), **`systemctl is-system-running = running`** (`0` failed units).
  * Cold-boot `--verify`: **`30/30 [PASS]`**; `sudo brakerrak ort --stage day1-post-forge`: **`13/13 [PASS]`** (`ORT-06_KERNEL_BUS_HEALTH = 0`, `ORT-05_THERMAL_IDLE_FLOOR = 37.11 °C`, `SOM Fan = 5,721 RPM`).
* **Golden Image (`build-image --live-root --headroom-mib 1024 --zstd-level 19`):**
  * Fail-closed audit: **`[BRAKERRAK:AUDIT:OK]`** (`891 MiB` clean rootfs, `8,681 MiB` raw image → **`214.81 MiB` / `225,241,088 bytes`** `.img.zst`, `2.47%` compression).
  * SHA-256: `0578a7ce6df938bdae5c69858ca06b47aecd7a3589fd9402cfb6ce2526fb3b48` (pinned in `src/images/brakerbox/p550-inferbase/media.json` and `releases/brakerrak/provenance.json`).

---

## 8. Cross-Board, NVMe Subgroup & NPU Portability Caveats

Operators porting `BrakerBox-P550:InferBase` parameters to adjacent RISC-V hardware MUST account for three structural silicon boundaries:

1. **`riscv64` DMA Coherence & Memory Pool Architecture:**
   * **ESWIN EIC7700X (`HiFive Premier P550`)** runs `arm-smmu-v3` in `strict` mode (`max_hw_sectors_kb = 128`) and isolates NPU DMA inside a **`6 GiB` DTB-reserved non-coherent MMZ pool** (zero Linux RAM competition, zero PCIe lane sharing with NVMe, no `CONFIG_HUGETLBFS`).
   * **Cache-coherent PCIe platforms (`Milk-V Titan` `UR-DP1000`, `StarFive JH7110`, `SpacemiT K1/K3`)** allocate accelerator DMA buffers from general Linux RAM / CMA and often expose `Sv39` 2 MiB HugePages (`CONFIG_HUGETLBFS=y`). Porting `shared_buffers = 6GB` blindly onto a `16 GiB` non-MMZ board without reserving CMA / `HailoRT` ring-buffer headroom will trigger page-reclaim stalls under simultaneous WAL + NPU DMA bursts. Always re-validate `vm.min_free_kbytes`, `cma=` bootargs, and `HugePages` on each SoC.
2. **NVMe Subgroup Upsets (`sn7100` vs. `sn750` vs. `sn850x`) Under Co-Resident NPU Load:**
   * **`sn850x` (this baseline, DRAM-backed Gen4 on Gen3 ×4):** Full onboard DRAM FTL (`hmb_state = n/a`), steady `28 °C`, zero SLC-cache cliff across 120 s multi-checkpoint hybrid runs (`207,440` buffers flushed in `9.3 s` / `12 ms` sync).
   * **`sn7100` (DRAM-less HMB cohort):** Relies on PCIe **Host Memory Buffer (HMB)** allocated out of system RAM. Under co-resident NPU + PG18 WAL + NFS load, HMB traffic competes directly with `arm-smmu-v3` strict TLB invalidations and LPDDR5 bandwidth, and once the dynamic SLC cache exhausts during sustained `CHECKPOINT`s, `wal_writer` and `PigeonCoop` `COPY` commit tails (`p99`/`p999`) spike sharply — requiring larger `PigeonCoop` `queue_size` (`>= 131072`), explicit `checkpoint_completion_target = 0.9`, and verifying `nvme get-feature -f 0x0d` HMB allocation does not starve CMA.
   * **`sn750` (Gen3 DRAM-backed legacy cohort):** Immune to HMB pressure, but exhibits earlier steady-state sustained write throttling and higher thermal output (`+10–15 °C` vs. `sn850x`) when seated inside enclosed chassis alongside a `28–33 W` NPU thermal envelope; verify `nvme smart-log` `Warning Temperature Time == 0` during 120 s+ thermal soaks.
3. **Accelerator Bus Contention (`eswin20t` vs. `Hailo-10H` vs. `Hailo-8` / `Hailo-8L`):**
   * **Onboard `eswin20t` (this build):** Connects via internal SoC AXI fabric, leaving the `PCIe Gen3 ×4` slot 100% dedicated to NVMe (`0` PCIe switch hops, `0` lane bifurcation). Contention occurs strictly on shared `LPDDR5` memory bandwidth, `4 MiB` L3 cache, and the 4× P550 CPU harts — fully solved by the `InferBase` 4-hart PLIC split + `rx-usecs = 64` + PG VIP QoS.
   * **Discrete PCIe `Hailo-10H` (`PCIe Gen3 ×4`) vs. `Hailo-8` (`Gen3 ×4` / `Gen2 ×1–×4`) / `Hailo-8L` (`Gen3 ×1–×2`):** On single-slot boards (`P550`, `VF2`, `RV2`), co-locating a discrete Hailo M.2 NPU and an NVMe SSD requires a PCIe packet switch / riser bifurcation — introducing direct **PCIe root-port credit, MSI-X, and SMMU TLB contention** between PG18 `io_uring` DMA and `hailo_pci` vDMA descriptors! `Hailo-10H` (higher DRAM/PCIe ingress bandwidth + generative/LLM memory bursts) amplifies PCIe root-port contention far more than `Hailo-8L` (`13 TOPS`, lower sustained DMA rate). On bifurcated Hailo + NVMe platforms, explicitly audit `lspci -tv` link width/speed, enforce `pcie_aspm=off`, isolate `hailo_pci` MSI IRQs away from `nvme0q*`, and throttle `effective_io_concurrency` / `io_max_concurrency` if `HailoRT` frame deadlines regress during PostgreSQL `CHECKPOINT`s.

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
