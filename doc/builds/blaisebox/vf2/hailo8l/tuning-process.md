<div align="center">

# BlaiseBox-VF2:Hailo8L — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Systems Methodology, Multi-Context Mixed-Inference Ablation Proofs & Root-Cause Postmortems on StarFive VisionFive 2 (JH7110) + Hailo-8L M.2 NPU*

> The initial `BlaiseBox-VF2:Hailo8L` build was tuned & validated on bare-metal `riscv64` silicon (`DevBox-VF2`, StarFive VisionFive 2 v1.3B + Hailo-8L `HM21LB1C2LAE`) paired with an external x86_64 `MuleBox` synthetic load generator over switched 1GbE.

</div>

---

## 1. Document Purpose & Experimental Method

This engineering log accompanies [build.md](./build.md) as a complete, reproducible record of **how** and **why** `BlaiseBox-VF2:Hailo8L` was characterized, stressed under multi-context PCIe Gen2 ×1 saturation and I/O contention storms, diagnosed from kernel and PMU counters, tuned across eight "Race Car" software/hardware layers, compiled into [blaisebox-vf2-hailo8l.sh](../../../../../src/deeptune/blaisebox-vf2-hailo8l.sh), and validated end-to-end via `sudo brakerrak --role blaisebox --tune hailo8l` on bare-metal `riscv64` silicon (`StarFive VisionFive 2 v1.3B`, `JH7110`, `Linux 6.12.5-starfive`, `8GB` LPDDR4, `128GB` microSD, discrete `Hailo-8L` M.2 B+M Key NPU).

Every retained optimization passed a strict **Bare-Metal SRE Tuning Loop**:

```mermaid
flowchart LR
    A["1. Quiescent Baseline & Silicon Discovery"] --> B["2. Isolate Single Subsystem"]
    B --> C["3. Hypothesize Bottleneck from Counters"]
    C --> D["4. Apply Targeted Tune & Persist"]
    D --> E["5. Re-Measure Under Identical Protocol"]
    E -->|Improved| F["6. Lock into DeepTune & Pass-2 Verify"]
    E -->|Regressed / Neutral| G["Revert & Diagnose Root Cause"]
    G --> C
```

### Core Experimental Invariants
1. **Before/After Parity:** Stock runtime defaults (`no_power_mode=N`, `o_dbg=4`, PCIe `MRRS=512 B`, `eth0` `512/512` rings / `206 µs` RX / `5000 µs` TX / `IRQ → CPU 0`, `dw-mci IRQ → CPU 0`, `mmcblk1` `mq-deadline` / `ra=128 KiB` / `rq_affinity=1` / `relatime`, default VM dirty ratios & TCP buffers) were measured directly on `DevBox-VF2` against the tuned stack under identical payloads and durations.
2. **Authentic Multi-Model Async Harness:** Because `hailortcli run` benchmarks only one `.hef` at a time, we built a dedicated C++17 HailoRT `4.24.0` multi-model async server (`VDevice` Round-Robin scheduler + `InferModel::run_async` + optional page-aligned `DmaMappedBuffer` + per-model asymmetric batch/inflight + 1 Hz live `TS0`/`TS1`/`sfctemp`/per-CPU IRQ telemetry) and drove it locally and over switched 1GbE from a C++17 pipelined multi-stream TCP load generator running on an x86_64 `MuleBox` (`Intel Core i9-9900K`, 8C/16T, `32GB` DDR4, `2.5GbE` NIC).
3. **PyArrow-Verified Telemetry & Quantiles:** All 1 Hz dual-thermal (`Hailo-8L TS0/TS1` + `JH7110 sfctemp`), per-CPU IRQ deltas, and per-frame latency distributions (`p50`, `p95`, `p99`, `max`, `σ`) were recorded as CSVs and aggregated via `pyarrow` (`pyarrow.csv`, `pyarrow.compute`).
4. **Idempotency & Day-1 ORT Proof:** Tuning was locked only after `sudo brakerrak --role blaisebox --tune hailo8l` cleanly migrated sibling configs, achieved 100% `[SKIP]` Pass-2 idempotency in `20 s`, passed `7/7 [PASS]` Day-1 ORT assertions, and reproduced post-converge remote mixed-inference throughput (`62.70 FPS`, `0` errors) after the race-car toolchain purge.

---

## 2. Phase 0 — Silicon Reconnaissance & Hailo-8L vs. Hailo-8 Structural Discovery

### 2.1 Microarchitecture, Kernel & Bus Topology (`StarFive JH7110` + `Hailo-8L`)

| Subsystem / Attribute | Verified Hardware / Kernel Value | Systems Tuning Implication |
| :--- | :--- | :--- |
| **Board & SoC** | StarFive VisionFive 2 v1.3B (`StarFive JH7110`) | 4× `SiFive U74-MC` 2-Wide In-Order harts (`375–1500 MHz`) + `S7` monitor core |
| **ISA & MMU** | `rv64imafdc_zicntr_zicsr_zifencei_zihpm_zca_zcd_zba_zbb`, `Sv39` (4 KB pages) | `Sv39` 4 KB pages strictly cap `hailo_pci` vDMA `force_desc_page_size <= 4096 B` |
| **Cache & PMU** | `32 KB L1I + 32 KB L1D` per hart, `2 MB` shared L2 (`CCACHE`) | Shared 2 MB L2 makes cross-core RPS IPIs and >2 MiB CUBIC buffers regressive on U74 |
| **Memory & CMA** | `8 GB` LPDDR4 (`7,890 MiB` / `8,079,824 kB` usable, `1.5 GiB` CMA) | Ample RAM for `187 MB` `tmpfs` HEF staging and pre-pinned `DmaMappedBuffer` pools |
| **Kernel** | Debian 13.8 (`trixie`), `Linux 6.12.5-starfive #70SF` (`PREEMPT_NONE`, `RISCV_DMA_NONCOHERENT=y`) | Lacks `tcp_bbr`, `sch_fq`/`fq_codel`/`htb` — tuned cleanly around `cubic` + `pfifo_fast` |
| **PCIe1 (NPU Bus)** | `0001:00:00.0` PLDA XpressRich-AXI (`MaxPayload 128 B`) → `0001:01:00.0` **Hailo-8L (`1e60:2864`)** `5.0 GT/s ×1` (**Gen2 ×1 = `4.0 Gb/s`**) | **Identical PCI ID (`1e60:2864`) and Subsystem (`1e60:2864`) as Hailo-8!** Hardware discrimination requires `hailortcli fw-control identify` (`Device Architecture: HAILO8L`) |
| **Hailo-8L Silicon** | `Device Architecture: HAILO8L` (`13 TOPS` INT8), Part `HM21LB1C2LAE` (`HAILO-8L AI ACC M.2 B+M KEY MODULE EXT TMP`), FW & HailoRT `4.24.0`, NN Core **`400 MHz`** | Same `400 MHz` NN clock as Hailo-8, half the MACs/on-chip SRAM; dual die sensors `TS0`/`TS1` (`~21–22 °C`); `HAILO_CONTROL_OPCODE_POWER_MEASUEMENT` unsupported (`HAILO_UNSUPPORTED_OPCODE(48)`) |
| **Storage (`mmcblk1`)** | `128 GB` microSD (`DW MMC` `50 MHz` High-Speed 4-bit = `25 MB/s` bus cap, `ext4` root on `mmcblk1p4`) | Slow 4-bit SD bus (`~22 MB/s` seq read) requires `tmpfs` HEF staging and `8M/32M` byte-bounded dirty writeback |
| **Primary NIC (`eth0`)** | `starfive-dwmac` (`stmmac` + `Motorcomm YT8531` GbE PHY, managed by `NetworkManager`) | Stock `512/512` rings, `rx-usecs=206`, `tx-usecs=5000`, `PLIC IRQ 15–17` colliding on `CPU 0` with Hailo-8L MSI and `dw-mci` |

### 2.2 Benchmark Model Suite (9 Official Hailo-8L Model Zoo v2.14.0 `.hef`s)

To maintain strict apples-to-apples parity with [BlaiseBox-VF2:Hailo8](../hailo8/tuning-process.md), we downloaded and parsed the exact same 9 models from the official `hailo8l` Model Zoo `v2.14.0` release (`187 MB` total — **`2.0×` larger** than the `94 MB` Hailo-8 suite):

| Model Alias | Hailo-8L `.hef` Size *(vs. Hailo-8)* | Hailo-8L Contexts *(vs. Hailo-8)* | Input Tensor | Output Tensor(s) | Primary Stress Axis on VF2:Hailo8L |
| :--- | ---: | ---: | :--- | :--- | :--- |
| `arcface_mobilefacenet` | **6.2 MB** *(3.4 MB)* | **2** *(1)* | `112×112×3` (`37.6 KB`) | `512 B` | 2-ctx PCIe Gen2 ×1 reload & DMA map overhead |
| `resnet_v1_50` | **43.0 MB** *(18.0 MB)* | **3** *(1)* | `224×224×3` (`150.5 KB`) | `1,000 B` | **Extreme 43 MB 3-ctx PCIe Gen2 ×1 reload (`8.73×` batch scaling!)** |
| `scdepthv3` | **31.0 MB** *(13.0 MB)* | **3** *(1)* | `256×320×3` (`245.8 KB`) | `256×320×1` `UINT16` (`163.8 KB`) | Heavy 31 MB 3-ctx weight reload + dense depth |
| `scrfd_2.5g` | **5.6 MB** *(3.1 MB)* | **2** *(1)* | `640×640×3` (`1.23 MB`) | 9 outputs (`252 KB`) | High-rate 1.23 MB H2D + 2-ctx face detection |
| `yolov8n` | **12.0 MB** *(5.0 MB)* | **3** *(1)* | `640×640×3` (`1.23 MB`) | On-host NMS (`160.3 KB`) | **Hero Hailo-8L detector (`2.26×` faster than `yolov8s` at `bs=1`!)** |
| `yolov8s` | **22.0 MB** *(11.0 MB)* | **4** *(1)* | `640×640×3` (`1.23 MB`) | On-host NMS (`160.3 KB`) | 4-ctx compute + PCIe reload bound (far below U74 NMS cap) |
| `yolov8m` | **38.0 MB** *(30.0 MB)* | **5** *(3)* | `640×640×3` (`1.23 MB`) | On-host NMS (`160.3 KB`) | **5-context 38 MB Gen2 ×1 torture** |
| `yolov8s_pose` | **22.0 MB** *(9.9 MB)* | **4** *(1)* | `640×640×3` (`1.23 MB`) | 9 outputs (`1.40 MB`) | 4-ctx + bidirectional `2.63 MB/frame` DMA |
| `yolov5n_seg` | **8.6 MB** *(3.8 MB)* | **2** *(1)* | `640×640×3` (`1.23 MB`) | 4 outputs (`6.72 MB`) | **Extreme D2H DMA (`7.95 MB/frame`) + 2-ctx** |

> [!IMPORTANT]
> **Defining Architectural Discovery — Every Model on Hailo-8L Is Multi-Context (2–5 Contexts):** On Hailo-8 (`26 TOPS`), 8 of 9 models fit in a single on-chip context (`0` per-frame weight reloads when running solo). On Hailo-8L (`13 TOPS`), reduced on-chip SRAM splits **all 9 models into 2 to 5 contexts**, doubling the total HEF footprint (`94 MB → 187 MB`). Over VisionFive 2's PCIe Gen2 ×1 (`4.0 Gb/s`) link, **even single-model `batch_size=1` execution now thrashes PCIe weight reloads on every frame**—making batch amortization mandatory for **both** single-model and mixed-model workloads!

---

## 3. Phase 1 — Untuned Baselines: Single-Model Ceilings & Contention Collapse

### 3.1 Stock `VDevice` Open Latency & Single-Model Hailo-8L Ceilings (`MRRS=512 B`, `batch=1`, `performance`)
Under stock `hailo_pci` (`no_power_mode=N`), `lspci` confirmed the Hailo-8L dropped to `Status: D3` between sessions, yielding `VDevice::create()` open latencies of `13.309, 13.894, 13.688, 13.690, 13.672 ms` (**mean `13.65 ms`**).

| Model (`.hef`, Contexts) | Stream FPS (`bs=1`) | HW-Only FPS (`bs=1`) | HW Latency | Overall Latency | Bottleneck Signature at `bs=1` |
| :--- | ---: | ---: | ---: | ---: | :--- |
| `arcface_mobilefacenet` *(6.2 MB, 2-ctx)* | 156.82 | 157.61 | 5.88 ms | 6.28 ms | 2-ctx PCIe Gen2 ×1 switch overhead (`7.18×` unlocked via `bs=16`) |
| `scrfd_2.5g` *(5.6 MB, 2-ctx)* | 83.40 | 84.18 | 8.80 ms | 11.78 ms | 2-ctx reload + 1.23 MB H2D |
| `yolov8n` *(12.0 MB, 3-ctx)* | **38.54** | **39.74** | 18.72 ms | 39.36 ms | **3-ctx Gen2 ×1 reload (`2.26×` faster than `yolov8s`!)** |
| `yolov5n_seg` *(8.6 MB, 2-ctx)* | 24.23 | 25.23 | 33.16 ms | 57.29 ms | 2-ctx + `7.95 MB/f` Gen2 ×1 D2H |
| `scdepthv3` *(31.0 MB, 3-ctx)* | 20.37 | 20.27 | 46.69 ms | 48.68 ms | 31 MB 3-ctx PCIe Gen2 ×1 weight reload |
| `resnet_v1_50` *(43.0 MB, 3-ctx)* | 19.27 | 19.27 | 37.40 ms | 51.22 ms | **43 MB 3-ctx Gen2 ×1 reload (`8.73×` unlocked via `bs=16`!)** |
| `yolov8s_pose` *(22.0 MB, 4-ctx)* | 17.48 | 17.67 | 53.63 ms | 55.71 ms | 4-ctx reload + `2.63 MB/f` DMA |
| `yolov8s` *(22.0 MB, 4-ctx)* | **17.08** | **17.57** | 47.89 ms | 68.56 ms | 4-ctx reload + 13-TOPS compute (no longer U74 NMS-capped!) |
| `yolov8m` *(38.0 MB, 5-ctx)* | 9.34 | 9.53 | 93.62 ms | 114.34 ms | 5-ctx Gen2 ×1 + 13-TOPS compute |

> [!TIP]
> **Hailo-8 vs. Hailo-8L Model Selection Reversal (`yolov8n` vs. `yolov8s`):** On full Hailo-8, `yolov8n` (`68.48 FPS`) and `yolov8s` (`68.02 FPS`) delivered identical throughput because both were 1-context and collided with VF2's `~68 FPS` U74 host-NMS ceiling. On Hailo-8L, **`yolov8n` (3-ctx, 12 MB) outperforms `yolov8s` (4-ctx, 22 MB) by `2.26×` at `bs=1` (`38.54 vs. 17.08 FPS`) and `2.14×` at `bs=8` (`59.50 vs. 27.85 FPS`)**—making `yolov8n` the preferred real-time detector for concurrent VF2:Hailo8L pipelines!

### 3.2 Untuned Local & Remote Mixed-Pipeline Collapse (`MRRS=512 B`, `bs=1, inf=2, dma_map=0`)
* **Local Mix-3 (`yolov8s + resnet50 + scdepthv3`, 10 total contexts / 96 MB):** **`17.50 FPS`** (`5.80 / 5.80 / 5.90 FPS`), `p50 = 340.8 ms`, `p99 = 353.5–355.2 ms`, `10.83 MB/s` tensor DMA.
* **Local Mix-3 Nano (`yolov8n + resnet50 + scdepthv3`, 9 total contexts / 86 MB):** **`21.60 FPS`** (`7.20` each, **`+23.4%`** over Mix-3), `p50 = 276.4 ms`, `p99 = 281.6–283.2 ms`.
* **Local Mix-4 (`yolov8s + resnet50 + yolov5n_seg + scdepthv3`, 12 contexts / 105 MB):** **`18.80 FPS`** (`4.70` each), `p50 = 422.5 ms`, `p99 = 432.5–434.8 ms`.
* **Local Mix-2 Heavy (`yolov8m + yolov8s_pose`, 9 contexts / 60 MB):** **`12.20 FPS`** (`6.10` each), `p50 = 325.8 ms`.
* **Local Cascade-2 (`scrfd_2.5g + arcface`, 4 contexts / 11.8 MB):** **`86.70 FPS`** (`43.30 / 43.40`), `p50 = 45.81 ms`.
* **Remote Untuned Mix-4 Uncontended (`2F-1`, `MuleBox → VF2` over 1GbE):** **`18.60 FPS`** (`12.69 MB/s` wire TX = `106.47 Mbps`), `p50 = 428.9–429.4 ms`, `p99 = 437.9–440.5 ms`, `σ = 3.12–3.35 ms`.
* **Remote Untuned Mix-4 Contention Storm (`2F-2`, adding microSD `fio` 64K `fsync=16` + 2-stream bidir `iperf3`):**
  * Aggregate fell to **`15.40 FPS`** (`9.97 MB/s`), while **`yolov5n_seg` collapsed to `2.93 FPS` with `p99 = 4,769.00 ms`, `max = 5,237.88 ms`, `σ = 948.20 ms`!**
  * `scdepthv3 p99 = 1,610.20 ms` (`σ = 224.82 ms`), `resnet50 p99 = 879.71 ms`, `yolov8s p99 = 871.07 ms`.
  * **1 Hz IRQ Proof (`untuned_2f2_telem.csv`):** All three peripheral interrupt sources collided **100% on `CPU 0`**: `eth0 = [+78,319, 0, 0, 0]`, `hailo = [+1,300, 0, 0, 0]`, `dw-mci = [+18,309, 0, 0, 0]`.

---

## 4. Phase 2 — `hailo_pci` Kernel Driver, PCIe Gen2 ×1 & Power-Mode Ablation

### 4.1 Root-Cause Postmortem #1 — Shared PCI ID `1e60:2864`, `Sv39` Descriptor Page Limit & Power-Mode Neutrality
We systematically ablated every `hailo_pci` parameter, PCIe `MaxReadReq` step (`512 → 1024 → 2048 → 4096 B`), and HailoRT power mode on `0001:01:00.0`:

| Parameter / Register | Tested Values | Measured Bare-Metal Result on Hailo-8L | Verdict |
| :--- | :--- | :--- | :--- |
| **PCI ID Discrimination** | `lspci` `1e60:2864` + `hailortcli fw-control identify` | Hailo-8L exposes **identical** PCI vendor/device/subsystem `1e60:2864` as Hailo-8; only `Device Architecture: HAILO8L` discriminates them | **Enforce `HAILO8L` check in `blaisebox-vf2-hailo8l.sh`** |
| **`no_power_mode`** | `N` (stock D3) vs. **`Y` (hold D0)** | `VDevice::create()` open time: **`13.65 ms → 1.76 ms` (`7.74×` faster, `-87.1%`; steady-state `1.70 ms`)**; `lspci` holds `Status: D0` | **KEEP (`no_power_mode=Y`)** |
| **`o_dbg`** | `4` (info) vs. **`3` (errors only)** | Silences kernel `dmesg` open/close/vDMA info spam on bursty sessions | **KEEP (`o_dbg=3`)** |
| **`force_desc_page_size`** | `0` (4096 B) vs. `16384` | **`16384` FAILED probe (`NO_DEV_HAILO0`)** due to RISC-V `Sv39` 4 KB page constraint | **KEEP `0` (native 4 KB)** |
| **`force_allocation_from_driver`** | `0` (USER) vs. `2` (CMA) | `CMA=2` regressed heavy D2H `yolov5n_seg` **`-2.0%` (`25.54 → 25.03 FPS`)** and was neutral on Mix-3 (`37.50 vs 37.25 FPS`) | **KEEP `0` (native userspace)** |
| **PCIe `MaxReadReq` (`CAP_EXP+0x08.w`)** | `512 B`, `1024 B`, `2048 B`, **`4096 B`** *(MaxPayload 128 B intact)* | `yolov5n_seg` `+0.7%` (`25.29 → 25.46 FPS`); multi-ctx `bs=1` neutral due to control-plane context handshake; **`0` PCIe AER errors (`UESta`/`CESta` all `-`)** | **KEEP (`MRRS=4096 B`)** |
| **`hailo_power_mode_t`** | `performance` vs. `ultra_performance` (`bs=1` & `bs=8`) | Exact **`0.0%` delta** across all 6 models at both `bs=1` and `bs=8` (`yolov8n 61.47 vs 61.46`, `resnet50 109.11 vs 109.10`, `scdepthv3 51.33 vs 51.33`, `arcface 824.67 vs 821.31`) — Hailo-8L already clocks at full `400 MHz` in `performance` | **KEEP `HAILO_POWER_MODE_PERFORMANCE`** |

---

## 5. Phase 3 — Single-Model & Mixed-Pipeline Batch Amortization, `DmaMappedBuffer` & Little's Law

### 5.1 Single-Model Multi-Context Batch Scaling (`MRRS=4096 B`, `performance`, Streaming / HW-Only FPS)

Because every Hailo-8L model is 2–5 contexts, single-model batching yields dramatic gains across **all 9 models**—peaking at **`8.73×`** on `resnet_v1_50` and **`7.18×`** on `arcface_mobilefacenet`:

| Model (`.hef`, Contexts) | `bs=1` | `bs=2` | `bs=4` | `bs=8` | `bs=16` | Max Speedup (`bs=1 → best`) | Knee / Limiting Factor |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| **`resnet_v1_50`** *(43 MB, 3-ctx)* | 19.09 *(19.09)* | 36.21 *(36.20)* | 65.47 *(65.47)* | 109.11 *(109.11)* | **166.65** *(164.41)* | **`8.73×`** | 43 MB 3-ctx PCIe Gen2 ×1 amortization |
| **`arcface_mobilefacenet`** *(6.2 MB, 2-ctx)* | 158.21 *(156.23)* | 288.65 *(289.15)* | 507.87 *(510.87)* | 811.35 *(821.32)* | **1,136.00** *(1,130.77)* | **`7.18×`** | 2-ctx switch overhead amortization |
| **`scdepthv3`** *(31 MB, 3-ctx)* | 20.08 *(20.08)* | 30.75 *(30.75)* | 41.66 *(41.66)* | 51.57 *(51.91)* | **55.03** *(55.04)* | **`2.74×`** | Approaches 13-TOPS compute knee at `bs=8..16` |
| **`yolov8m`** *(38 MB, 5-ctx)* | 9.42 *(9.42)* | 12.45 *(12.39)* | 13.86 *(13.88)* | 15.65 *(15.97)* | **15.84** *(15.83)* | **`1.68×`** | 13-TOPS compute saturation at `bs=8` |
| **`yolov8s`** *(22 MB, 4-ctx)* | 17.10 *(17.35)* | 21.81 *(22.31)* | 25.43 *(25.78)* | **27.85** *(27.76)* | 26.89 *(27.50)* | **`1.63×`** | Peaks at `bs=8` (13-TOPS compute ceiling) |
| **`yolov8s_pose`** *(22 MB, 4-ctx)* | 17.71 *(17.59)* | 22.30 *(22.30)* | 25.77 *(25.77)* | **27.75** *(27.75)* | 27.75 *(27.50)* | **`1.57×`** | Peaks at `bs=8` |
| **`yolov8n`** *(12 MB, 3-ctx)* | 38.42 *(39.41)* | 48.83 *(49.57)* | 55.53 *(57.89)* | **59.50** *(61.38)* | 59.49 *(63.86)* | **`1.55×`** | Hits U74 host-NMS ceiling (`~60 FPS`) at `bs=8` |
| **`scrfd_2.5g`** *(5.6 MB, 2-ctx)* | 83.56 *(85.06)* | 97.88 *(99.12)* | 108.76 *(109.03)* | 114.47 *(115.75)* | **115.71** *(116.67)* | **`1.38×`** | Gen2 ×1 H2D + 13-TOPS compute knee at `bs=8` |
| **`yolov5n_seg`** *(8.6 MB, 2-ctx)* | 24.04 *(25.44)* | 26.39 *(27.23)* | 27.21 *(28.25)* | **27.93** *(28.94)* | 27.93 *(28.58)* | **`1.16×`** | Gen2 ×1 D2H ceiling (`7.95 MB/f × 28.9 = 230 MB/s`) |

### 5.2 `DmaMappedBuffer` & Little's Law Proofs (`perf stat` + `taskset -c 1,2`)
1. **Pre-Pinned `DmaMappedBuffer` (`dma_map=1` vs. `0` on Cascade-2 `bs=8, inf=8`, `196 FPS`, `142.5 MB/s` DMA):**
   * Kernel `sys` CPU time: **`1.421 s → 1.271 s` (`-10.6%`)**
   * `task-clock`: **`4,790.65 ms → 4,483.20 ms` (`-6.4%`)**
   * CPU cycles: **`7.109B → 6.649B` (`-6.5%`)** | Instructions: **`3.889B → 3.600B` (`-7.4%`)**
2. **Little's Law (`inflight = batch` vs. `2 × batch` on Mix-3):**
   * `bs=4, inf=4`: **`37.20 FPS`** at `p50 = 319.3 ms` vs. `bs=4, inf=8`: **`37.50 FPS`** at **`p50 = 640.0 ms` (`2.00×` latency for `+0.8%` FPS!)**
   * `bs=8, inf=8`: **`46.00 FPS`** at `p50 = 518.8 ms` vs. `bs=8, inf=16`: **`45.80 FPS`** at **`p50 = 1,039.9 ms` (`2.00×` latency for `-0.4%` FPS!)**

### 5.3 Local Mixed-Pipeline Pareto Frontier (`dma_map=1`, `MRRS=4096 B`, `taskset -c 1,2`)

| Mixed Pipeline | Untuned (`bs=1, inf=2`) | Balanced (`bs=4, inf=4`) | High-Throughput (`bs=8, inf=8`) | Max-Batch (`bs=16`) / Asymmetric Hero |
| :--- | :--- | :--- | :--- | :--- |
| **Mix-3** *(yolov8s + resnet50 + scdepthv3)* | 17.50 FPS *(p50 340.8 ms)* | **37.20 FPS (`2.13×`)** *(p50 **319.3 ms [-6.3%]**)* | **46.00 FPS (`2.63×`)** *(p50 518.8 ms)* | **52.70 FPS (`3.01×`)** *(bs=16)* · **67.20 FPS (`3.84×`)** *(asym `4/16/8`: 9.6/38.4/19.2, p50 420.1 ms)* |
| **Mix-3 Nano** *(yolov8n + resnet50 + scdepthv3)* | 21.60 FPS *(p50 276.4 ms)* | **50.40 FPS (`2.33×`)** *(p50 **237.8 ms [-14.0%]**)* | **63.70 FPS (`2.95×`, 21.2/m)** *(p50 372.0 ms)* | **75.20 FPS (`3.48×`)** *(bs=16)* · **80.20 FPS (`3.71×` / `4.58×` vs 8s)** *(asym `8/16/8`: 20.2/40.0/20.0, p50 398.1 ms)* |
| **Mix-4** *(+ yolov5n_seg 7.95 MB/f)* | 18.80 FPS *(p50 422.5 ms)* | **35.00 FPS (`1.86×`)** *(p50 456.2 ms, 81.5 MB/s)* | **40.90 FPS (`2.18×`)** *(p50 789.0 ms, 92.8 MB/s)* | **57.60 FPS (`3.06×`)** *(asym `4/16/4/8`: 7.2/28.8/7.2/14.4, p50 556.8 ms)* |
| **Mix-2 Heavy** *(yolov8m + yolov8s_pose)* | 12.20 FPS *(p50 325.8 ms)* | **19.20 FPS (`1.57×`)** *(p50 419.7 ms)* | **20.80 FPS (`1.70×`)** *(p50 759.0 ms — compute knee!)* | 20.80 FPS *(bs=16: flat FPS, `1,441 ms` p50 — cap at `bs=4..8`!)* |
| **Cascade-2** *(scrfd_2.5g + arcface)* | 86.70 FPS *(p50 45.8 ms)* | **167.20 FPS (`1.93×`)** *(p50 47.6 ms)* | **196.00 FPS (`2.26×`)** *(p50 81.1 ms, 142.5 MB/s)* | **218.60 FPS (`2.52×`)** *(bs=16)* · **372.10 FPS (`4.29×`)** *(asym `4/16`: 74.5 det + 297.6 Re-ID, p50 53.5 ms)* |

> [!WARNING]
> **Hailo-8L Heavy-Pair Compute Knee (`Mix-2 Heavy`):** Unlike PCIe-reload-dominated models (`resnet_v1_50`, `arcface`), pairing two 4–5-context heavy models (`yolov8m` + `yolov8s_pose`, 9 contexts total) hits Hailo-8L's `13 TOPS` compute ceiling right at **`bs=8`** (`20.80 FPS`). Pushing to `bs=16` yields **`+0.0%` throughput while doubling p50 latency (`759 ms → 1,441 ms`)**. Cap heavy pairs at `bs=4..8` and reserve `bs=16` for lightweight classification/Re-ID streams in asymmetric pipelines!

---

## 6. Phase 4 — 3-Way PLIC IRQ Isolation, `starfive-dwmac` NIC, microSD & Race-Car Strip

### 6.1 Network & microSD Ablation Delta (Stock vs. Tuned `BlaiseBox-VF2:Hailo8L`)

| Subsystem Metric | Stock (`512/512`, `206/5000 µs`, `IRQ 0`, `mq-deadline`, `ra=128K`) | Tuned (`1024/1024`, `99/500 µs`, `IRQ 3/2/0`, `RPS=0`, `none`, `ra=512K`) | Verified Improvement |
| :--- | :--- | :--- | :--- |
| **LAN ICMP Ping RTT (30 pkts)** | `0.281 / 0.377 / 0.676 ms` *(mdev `0.067 ms`)* | **`0.182 / 0.265 / 0.376 ms` *(mdev `0.044 ms`)*** | **`-29.7%` avg, `-44.4%` max, `-34.3%` jitter** |
| **Cold 43 MB `resnet_v1_50.hef` Read** | `2,065.1 ms` | **`2,017.4 ms`** | `-2.3%` *(hits 4-bit HS SD `~22 MB/s` bus floor → stage in `tmpfs`!)* |
| **microSD 4K Rand Write (`fio`)** | `1,123.3 IOPS` / `4.60 MB/s` / `p99 2.90 ms` / `p99.9 15.14 ms` | **`1,191.8 IOPS` / `4.88 MB/s` / `p99 2.64 ms` / `p99.9 8.72 ms`** | **`+6.1%` BW, `-9.0%` p99, `-42.4%` p99.9** |
| **60s Soak `eth0` GMAC Overflows** | `+1,576` under storm | **`0` overflows** *(`175,215` IRQs 100% on `CPU 3`)* | Zero wire drops at `272–804 Mbps` inference ingress |

### 6.2 Linux 6.12 `blk-sysfs` Ordering & Brownfield Hardware-Swap Guard
1. **Linux `6.12` `add_random` Reset Guard:** As proven on `Linux 6.12.5-starfive`, writing `queue/add_random` invokes `queue_limits_commit_update()` and resets `read_ahead_kb` to `128 KiB`. Both `/etc/udev/rules.d/61-blaisebox-vf2-sd-tune.rules` and `/usr/local/sbin/blaisebox-vf2-hailo8l-tune.sh` strictly write `read_ahead_kb=512` **LAST**, enforced by automated regression assertions in [test_edition_deeptune.py](../../../../../tests/test_edition_deeptune.py).
2. **Brownfield `Hailo-8 → Hailo-8L` Swap Hygiene:** Because StarFive VisionFive 2 nodes frequently swap between M.2 `Hailo-8` and `Hailo-8L` payloads on the same microSD card, `blaisebox-vf2-hailo8l.sh apply` idempotently disables and removes any leftover `blaisebox-vf2-hailo8-tune.service` and `95/96-blaisebox-vf2-hailo8*` config drop-ins before converging the `hailo8l` stack, avoiding duplicate boot units or conflicting modprobe/sysctl files.

---

## 7. Phase 5 — Remote Synthetic Load Tests, Contention Storm Recovery & 60s Thermal Soak

All remote workloads below streamed full raw uncompressed input tensors from the x86_64 `MuleBox` over switched 1GbE into `DevBox-VF2`:

### 7.1 Contention Storm Isolation & Full-Stack Remote Gains (`15 s` steady-state, `MuleBox → VF2`)

| Experiment (`MuleBox → VF2`, full raw frame wire ingress) | Aggregate FPS | Wire TX | `yolov8s`/`8n` p99 | `resnet50` p99 | `yolov5n_seg` p99 *(7.95 MB/f)* | `scdepthv3` p99 | Key Takeaway |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| **Untuned Mix-4 Uncontended (`2F-1`, `bs=1`)** | 18.60 | 12.69 MB/s *(106 Mbps)* | 437.9 ms *(σ 3.1)* | 440.5 ms *(σ 3.4)* | 440.1 ms *(σ 3.3)* | 439.8 ms *(σ 3.3)* | Stock baseline |
| **Untuned Mix-4 Storm (`2F-2`, `bs=1` + `fio` + `iperf3`)** | 15.40 | 9.97 MB/s *(84 Mbps)* | 871.1 ms *(σ 98)* | 879.7 ms *(σ 108)* | **4,769.0 ms** *(2.93 FPS, σ 948)* | 1,610.2 ms *(σ 225)* | CPU 0 IRQ pileup collapse |
| **Tuned OS/IRQ Parity Storm (`D2`, same `bs=1`!)** | **15.73** | **10.96 MB/s** | **524.3 ms** *(-39.8%)* | 895.7 ms | **524.2 ms** *(**-89.0% / 9.10×!**, 4.07 FPS, σ 47)* | **1,374.0 ms** *(-14.7%)* | **Pure OS + 3-way IRQ isolation win (zero batch change)** |
| **Full-Stack Mix-4 Uncontended (`D3-1`, `bs=4, inf=4`)** | **34.13 (`1.83×`)** | **23.23 MB/s** *(195 Mbps)* | 478.3 ms *(σ 4.3)* | 476.1 ms *(σ 3.1)* | 477.2 ms *(σ 3.2)* | 475.7 ms *(σ 3.1)* | `8.53 FPS`/model, `0` errors |
| **Full-Stack Mix-4 Storm (`D3-2`, `bs=4` + `fio` + `iperf3`)** | **29.40 (`1.91×`)** | **19.93 MB/s** *(2.00× TX)* | 973.0 ms | 1,822.3 ms | **1,706.7 ms** *(7.20 FPS, `2.46×`, -64.2% p99)* | **1,005.5 ms** *(-37.6%)* | **`1.91×` storm FPS, `0` errors under dual flood** |
| **Full-Stack Mix-4 Asymmetric (`D3-3`, `4/16/4/8`)** | **55.73 (`3.00×`)** | **23.79 MB/s** *(200 Mbps)* | 583.0 ms *(7.2 FPS)* | 581.3 ms *(27.7 FPS)* | 579.2 ms *(6.9 FPS)* | 584.7 ms *(13.9 FPS)* | **`3.00×` wire-fed Mix-4 FPS, `0` errors** |
| **Full-Stack Mix-3 (`D4-1`, `bs=8, inf=8`)** | **45.80 (`2.62×`)** | **23.77 MB/s** *(199 Mbps)* | 569.8 ms *(15.4 FPS)* | 536.2 ms *(15.5 FPS)* | — | 537.8 ms *(14.9 FPS)* | **`0` GMAC overflows**, `0` errors |
| **Full-Stack Mix-3 Nano (`D4-2`, `bs=8, inf=8`)** | **62.53 (`2.90×`)** | **32.39 MB/s** *(272 Mbps)* | **401.5 ms** *(20.9 FPS)* | **390.3 ms** *(20.8 FPS)* | — | **390.3 ms** *(20.8 FPS)* | **Hero 3-model pipeline (`~20.9 FPS`/model), `0` overflows** |
| **Full-Stack Cascade-2 (`D4-3`, `bs=8, inf=8`)** | **207.00 (`2.39×`)** | **95.89 MB/s** *(**804 Mbps**)* | — | — | — | — | **`85.5%` 1GbE saturation (`77.9` det + `129.1` Re-ID), `0` overflows** |
| **Full-Stack Cascade-2 Asym (`D4-4`, `scrfd:4, arcface:16`)** | **389.13 (`4.49×`)** | **78.95 MB/s** *(662 Mbps)* | — | — | — | — | **`57.2` face-det + `331.9` Re-ID FPS (`p50 49–53 ms`), `0/5,837` errors, `0` overflows** |

**Storm IRQ Isolation Telemetry Proof (`untuned_2f2_telem.csv` vs. `D2_parity_storm_bs1_telem.csv`):**
* **Untuned `2F-2` (`20 × 1 Hz` samples):** `eth0 = [78,319, 0, 0, 0]`, `hailo = [1,300, 0, 0, 0]`, `dw-mci = [18,309, 0, 0, 0]` (100% CPU 0 pileup).
* **Tuned Parity `D2` (`20 × 1 Hz` samples):** `eth0 = [0, 0, 0, 135,943]`, `hailo = [1,384, 0, 0, 0]`, `dw-mci = [0, 0, 26,962, 0]` — cleanly isolating `1.74×` more NIC IRQs onto `CPU 3` and `1.47×` more SD IRQs onto `CPU 2` while slashing `yolov5n_seg` p99 by **`-89.0%` (`9.10×`)**!

### 7.2 60-Second Remote Mix-3 Nano Soak (`D5`, `bs=8, inf=8`, `3,768` Frames, PyArrow Verified)

| Telemetry Channel (60 s Continuous Wire-Fed Inference, `65 × 1 Hz` Samples) | Start | Mean | Peak / Delta | Assessment |
| :--- | ---: | ---: | ---: | :--- |
| **Aggregate Throughput (`yolov8n + resnet50 + scdepthv3`)** | — | **62.80 FPS** (`20.93 / 20.93 / 20.93`) | **32.44 MB/s** (`272.15 Mbps`), **`0` errors** | Exact `1,256 / 1,256 / 1,256` 1:1:1 balance; `p50 381.1–381.5 ms`, `p99 393.9–406.0 ms` (`σ 3.41–8.84 ms`) |
| **Hailo-8L Die Sensor `TS0` (`Device::get_chip_temperature`)** | 21.79 °C | 22.10 °C | **22.19 °C** *(**`+0.40 °C`**)* | Ultra-cool 13-TOPS silicon (~`3.9 °C` cooler than Hailo-8 under soak!) |
| **Hailo-8L Die Sensor `TS1`** | 20.93 °C | 21.26 °C | **21.43 °C** *(**`+0.50 °C`**)* | Tight die uniformity (`< 0.9 °C` spread) |
| **JH7110 SoC Die (`sfctemp:temp1`)** | 33.41 °C | 33.97 °C | **34.28 °C** *(+0.87 °C)* | Zero throttling at locked `1.5 GHz` |
| **`eth0` PLIC IRQ Delta (`[CPU0, CPU1, CPU2, CPU3]`)** | — | — | **`[0, 0, 0, 175,215]`** | **100.0% CPU 3 isolation** |
| **`Hailo-8L` PCIe1 MSI Delta (`[CPU0, CPU1, CPU2, CPU3]`)** | — | — | **`[14,519, 0, 0, 0]`** | **100.0% CPU 0 isolation** |
| **`dw-mci` SD IRQ Delta (`[CPU0, CPU1, CPU2, CPU3]`)** | — | — | **`[0, 0, 102, 0]`** | **100.0% CPU 2 isolation** |
| **`eth0 rx_gmac_overflow` & PCIe AER (`UESta`/`CESta`)** | 0 / 0 | — | **`0` / ALL ZERO** | Zero hardware drops or bus errors |

---

## 8. Phase 6 — Edition Compilation, Pass-2 Idempotency & Day-1 ORT Verification

All eight Race-Car layers plus `HAILO8L` architecture validation and brownfield `hailo8 → hailo8l` cleanup were compiled into [blaisebox-vf2-hailo8l.sh](../../../../../src/deeptune/blaisebox-vf2-hailo8l.sh) and validated live on `DevBox-VF2`:

* **Pass 1 (`sudo brakerrak --role blaisebox --tune hailo8l --media sd --hostname devbox-vf2 --no-apt-update --noprogbar`):** Completed cleanly in **`81 s`**, validated `hailo8l=0001:01:00.0, arch=HAILO8L, harts=4, ram=7 GiB`, removed stale sibling `blaisebox-vf2-hailo8` units/configs, purged `28` temporary benchmark/compiler packages (`g++`, `fio`, `iperf3` + deps), and enabled `blaisebox-vf2-hailo8l-tune.service`.
* **Pass 2 Idempotency:** Identical invocation completed in **`20 s`** with **100% `[SKIP]`** across Stage 1 (`rvdk day0`), Stage 5D (`rvdk deeptune`), Stage 5E (`rvdk mods/hailo`), and every Stage 5F Race-Car layer.
* **Race-Car Footprint Verified:** **`655 MiB`** rootfs (`/dev/mmcblk1p4`), **`330`** installed Debian packages, **`1` loaded kernel module (`hailo_pci` ONLY)**, **`9` running services** (only `:22` listening), **`1` active timer** (`systemd-tmpfiles-clean`), `10 s` idle `perf stat`: **`1,044.3M` cycles** (`-37.4%` vs. stock Debian), **`557.6M` instructions** (`0.53` IPC), **`2,753` context switches** (`-28.6%`), **`20` CPU migrations**.
* **Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`):** **`7/7 [PASS]`** (`ORT-01`..`ORT-06` + `ORT-D1_HAILO_RUNTIME`, idle die `33.24–33.82 °C`, all 4 harts `1500.0 MHz`).
* **Post-Converge Remote Sanity Verification (`MuleBox → VF2`, `10 s` Mix-3 Nano `bs=8, inf=8, dma_map=1`):** **`vdev_open = 1.710 ms`**, **`62.70 FPS`** (`21.10 / 20.80 / 20.80 FPS`), **`32.59 MB/s` (`273.37 Mbps`)**, `p50 = 379.6–381.5 ms`, `p99 = 391.5–401.5 ms`, **`0` errors**.
* **Golden Appliance Image Capture (`sudo brakerrak build-image --live-root`, `+512 MiB` headroom, `zstd -19`):** Captured **`1.29 GiB`** (`1,321 MiB`) audited raw GPT image (`540 MiB` sysprepped rootfs across `138,148 / 308,480` 4K ext4 blocks; `p1` `2 MiB` `spl`, `p2` `4 MiB` `uboot`, `p3` `100 MiB` `image`, `p4` `1.2 GiB` `root`) compressed to **`219 MiB`** (`16.65%` ratio, `drewvlabs-blaisebox-vf2-hailo8l-debian-13-riscv64.img.zst`, `SHA-256: e8a5cfaebbdb0a17153afcd5fe43bd252718fa30fa7ae2f88d8d32fd286e8758`). Verified decompressed image via `sgdisk -v` (`No problems found`) and standalone fail-closed `--audit-only` (`[BRAKERRAK:AUDIT:OK]`), with flash manifest registered at [media.json](../../../../../src/images/blaisebox/vf2-hailo8l/media.json).

---

## 9. Diagnostic Quick-Reference for `BlaiseBox-VF2:Hailo8L`

| Diagnostic Question | Authoritative Live Probe Command | Expected Tuned State |
| :--- | :--- | :--- |
| Is the seated `1e60:2864` card truly `HAILO8L`? | `hailortcli fw-control identify \| grep "Device Architecture"` | `Device Architecture: HAILO8L` (`Part Number: HM21LB1C2LAE`) |
| Is Hailo-8L staying in PCIe `D0` at `MRRS=4096 B`? | `sudo lspci -vv -s 0001:01:00.0 \| grep -E "Status: D\|MaxReadReq\|UESta:\|CESta:"` | `Status: D0`, `MaxReadReq 4096 bytes`, all `UESta`/`CESta` flags `-` |
| Are Hailo-8L, NIC, and SD IRQs isolated 3 ways? | `for i in 15 16 17 65 73; do echo "IRQ $i: $(cat /proc/irq/$i/effective_affinity_list)"; done` | `eth0` (`15–17`) = `3`, `dw-mci` (`65, 73`) = `2`, Hailo MSI = `0` |
| Did Linux 6.12 `add_random` clobber `read_ahead_kb`? | `cat /sys/block/mmcblk1/queue/{scheduler,rq_affinity,add_random,read_ahead_kb}` | `[none]`, `2`, `0`, **`512`** |
| Are multi-context HEFs avoiding `bs=1` Gen2 ×1 thrash? | Compare `bs=1` vs. `bs=4..8` (or asym `8/16/8`, `4/16`) with `inflight=batch` | `2.3×–8.7×` FPS jump (`yolov8n` preferred over `yolov8s` for `2.1×–2.3×` headroom) |
| Is `blaisebox-vf2-hailo8l` converged cleanly? | `sudo brakerrak deeptune --role blaisebox --tune hailo8l --status` | All layers `converged`, `arch=HAILO8L`, `loaded kmods=1`, `running_svcs=9` |

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
