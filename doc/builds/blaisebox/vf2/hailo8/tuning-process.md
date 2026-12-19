<div align="center">

# BlaiseBox-VF2:Hailo8 — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Systems Methodology, Mixed-Inference Ablation Proofs & Root-Cause Postmortems on StarFive VisionFive 2 (JH7110) + Hailo-8 M.2 NPU*

> The initial `BlaiseBox-VF2:Hailo8` build was tuned & validated by Google Gemini 4 Neon ExtraHigh via Antigravity CLI with live access to a bare-metal StarFive VisionFive 2 (`DevBox-VF2`) test node and an external x86_64 `MuleBox` synthetic load generator.

</div>

---

## 1. Document Purpose & Experimental Method

This engineering log accompanies [build.md](./build.md) as a complete, reproducible record of **how** and **why** `BlaiseBox-VF2:Hailo8` was characterized, broken under contention, diagnosed from hardware counters, tuned across six software/hardware layers, compiled into [blaisebox-vf2-hailo8.sh](../../../../../src/deeptune/blaisebox-vf2-hailo8.sh), and validated across a cold power cycle on bare-metal `riscv64` silicon (`StarFive VisionFive 2 v1.3B`, `JH7110`, `Linux 6.12.5-starfive`, `8GB` LPDDR4, `128GB` microSD, discrete `Hailo-8` M.2 NPU).

Every retained optimization passed a strict **Bare-Metal SRE Tuning Loop**:

```mermaid
flowchart LR
    A["1. Quiescent Baseline & Silicon Discovery"] --> B["2. Isolate Single Subsystem"]
    B --> C["3. Hypothesize Bottleneck from Counters"]
    C --> D["4. Apply Targeted Tune & Persist"]
    D --> E["5. Re-Measure Under Identical Protocol"]
    E -->|Improved| F["6. Lock into DeepTune & Cold-Boot Verify"]
    E -->|Regressed / Neutral| G["Revert & Diagnose Root Cause"]
    G --> C
```

### Core Experimental Invariants
1. **Before/After Parity:** Every subsystem (`hailo_pci` parameters, PCIe `MaxReadReq`, HailoRT `VDevice` batch/inflight/DMA mapping, `eth0` rings/coalescing/IRQ/RPS, `mmcblk1` queue/ext4/writeback, and daemon footprint) was benchmarked before and after tuning under matching payloads and durations.
2. **Authentic Mixed-Pipeline Harness:** Because `hailortcli run` benchmarks only one HEF at a time, we built a dedicated C++17 HailoRT `4.24.0` multi-model async server (`VDevice` Round-Robin scheduler + `InferModel::run_async` + optional `DmaMappedBuffer` + 1 Hz live dual-thermal/IRQ telemetry) and drove it locally and over switched 1GbE from a separate C++17 pipelined multi-stream TCP load generator running on an x86_64 `MuleBox` (`Intel Core i9-9900K`, 8C/16T, `32GB` DDR4, `2.5GbE` NIC).
3. **PyArrow-Verified Telemetry & Quantiles:** All 1 Hz dual-thermal (`Hailo TS0/TS1` + `JH7110 sfctemp`), per-CPU IRQ deltas, and per-frame latency distributions (`p50`, `p95`, `p99`, `max`, `σ`) were recorded as CSVs and aggregated via `pyarrow`.
4. **Cold-Boot & Idempotency Proof:** No tuning was accepted until `sudo brakerrak --role blaisebox --tune hailo8` achieved 100% `[SKIP]` Pass-2 idempotency, survived a full cold power cycle with every sysfs/PCIe/IRQ/udev/sysctl value intact, passed `7/7` Day-1 ORT assertions, and reproduced post-boot mixed-inference throughput.

---

## 2. Phase 0 — Silicon Reconnaissance & Hardware Provenance

Before modifying a single knob, we profiled the live device tree, cache hierarchy, kernel build config, PCIe link negotiation, interrupt routing, and storage/NIC geometry on `DevBox-VF2`.

### 2.1 Microarchitecture, Kernel & Bus Topology (`StarFive JH7110` + `Hailo-8`)

| Subsystem / Attribute | Verified Hardware / Kernel Value | Systems Tuning Implication |
| :--- | :--- | :--- |
| **Board & SoC** | StarFive VisionFive 2 v1.3B (`StarFive JH7110`) | 4× `SiFive U74-MC` 2-Wide In-Order harts (`375–1500 MHz`) + `S7` monitor core (offline to Linux) |
| **ISA & MMU** | `rv64imafdc_zicntr_zicsr_zifencei_zihpm_zca_zcd_zba_zbb`, `Sv39` (4 KB pages) | `Sv39` + 4 KB pages enforce strict limits on PCIe vDMA descriptor page size (`<= 4096 B`) |
| **Cache & PMU** | `32 KB L1I + 32 KB L1D` per hart, `2 MB` shared L2 (`CCACHE`) | Shared 2 MB L2 makes cross-core RPS IPIs and oversized TCP socket buffers actively destructive on 2-wide in-order harts |
| **Memory & CMA** | `8 GB` LPDDR4 (`7,890 MiB` usable, `1.5 GiB` CMA) | Ample RAM for pre-pinned `DmaMappedBuffer` tensor pools and `tmpfs` HEF staging, zero swap needed |
| **Kernel** | Debian 13 (`trixie`), `Linux 6.12.5-starfive #70SF` (`HZ=100`, `PREEMPT_NONE`, `NO_HZ_IDLE`, `RISCV_DMA_NONCOHERENT=y`) | No `THP`, no `CONFIG_TCP_CONG_BBR`, no `sch_fq`/`fq_codel`/`htb`/`cls_flower` — networking must be tuned cleanly around `cubic` + `pfifo_fast` |
| **PCIe1 (NPU Bus)** | `0001:00:00.0` PLDA XpressRich-AXI (`MaxPayload 128 B`) → `0001:01:00.0` **Hailo-8 (`1e60:2864`)** `5.0 GT/s ×1` (**Gen2 ×1 = `4.0 Gb/s`**) | **Primary architectural constraint:** Hailo-8 is natively Gen3 ×4 (`32 Gb/s`), running at **1/8th native bus width** (`~380–420 MB/s` usable PCIe payload) |
| **PCIe0 (USB 3.0)** | `0000:01:00.0` VIA `VL805` xHCI (`5.0 GT/s ×1`) | Physically separate root complex from Hailo-8 (`0001:01:00.0`) |
| **Hailo-8 Silicon** | Architecture `HAILO8` (`26 TOPS` INT8), FW `4.24.0 (release,app,extended context switch buffer)`, HailoRT `4.24.0`, NN Core `400 MHz` | Dual internal die temp sensors (`TS0`/`TS1` via `Device::get_chip_temperature()`); no INA231 power DVM on module |
| **Storage (`mmcblk1`)** | `128 GB` microSD (`DW MMC` `50 MHz` High-Speed 4-bit = `25 MB/s` bus cap, `ext4` root on `mmcblk1p4`) | Slow 4-bit SD bus (`19 MB/s` seq write) causes catastrophic stalls under stock Linux 20% (`1.5 GiB`) dirty ratios |
| **Primary NIC (`eth0`)** | `starfive-dwmac` (`stmmac` + `Motorcomm YT8531` GbE PHY, managed by `NetworkManager`) | Stock `512/512` rings, `rx-usecs=206`, `tx-usecs=5000`, `PLIC IRQ 15` colliding on `CPU 0` with Hailo-8 MSI and `dw-mci` |

### 2.2 Benchmark Model Suite (9 Official Hailo-8 Model Zoo v2.14.0 `.hef`s)

To stress every physical bottleneck on `VF2:Hailo8` (compute, context-switch weight reload over PCIe Gen2 ×1, heavy D2H DMA, and U74 host-CPU NMS post-processing), we staged 9 official Hailo-8 `.hef` binaries in `tmpfs` (`94 MB` total):

| Model Alias | `.hef` Size | Contexts | Input Tensor | Output Tensor(s) | Primary Stress Axis |
| :--- | ---: | ---: | :--- | :--- | :--- |
| `arcface_mobilefacenet` | 3.4 MB | 1 | `112×112×3` (`37.6 KB`) | `512 B` | Ultra-high FPS, IRQ & DMA map overhead |
| `resnet_v1_50` | 18.0 MB | 1 | `224×224×3` (`150.5 KB`) | `1,000 B` | Large 1-ctx weight reload on context switch |
| `scdepthv3` | 13.0 MB | 1 | `256×320×3` (`245.8 KB`) | `256×320×1` `UINT16` (`163.8 KB`) | Dense depth estimation + medium weight reload |
| `scrfd_2.5g` | 3.1 MB | 1 | `640×640×3` (`1.23 MB`) | 9 outputs (`252 KB`) | High-rate 1.23 MB H2D face detection |
| `yolov8n` | 5.0 MB | 1 | `640×640×3` (`1.23 MB`) | On-host NMS (`160.3 KB`) | U74 host-CPU NMS post-processing bottleneck |
| `yolov8s` | 11.0 MB | 1 | `640×640×3` (`1.23 MB`) | On-host NMS (`160.3 KB`) | Balanced detection + U74 host NMS |
| `yolov8m` | 30.0 MB | **3** | `640×640×3` (`1.23 MB`) | On-host NMS (`160.3 KB`) | **3-context PCIe Gen2 ×1 internal switch torture** |
| `yolov8s_pose` | 9.9 MB | 1 | `640×640×3` (`1.23 MB`) | 9 outputs (`1.40 MB`) | Symmetric heavy H2D + D2H DMA (`2.63 MB/frame`) |
| `yolov5n_seg` | 3.8 MB | 1 | `640×640×3` (`1.23 MB`) | 4 outputs (`6.72 MB`) | **Extreme D2H DMA (`7.95 MB/frame` total)** |

---

## 3. Phase 1 — Untuned Baselines: Quiescent Idle, Single-Model Ceilings & Contention Collapse

### 3.1 Quiescent Idle Baseline (Stock Post-RVDK Image)
* **Memory & Services:** `341 MiB` used (incl. `95 MiB` `tmpfs` models → `~246 MiB` OS footprint), `17` running services (`dockerd`, `containerd`, `docker-registry` listening on `:5000`, `exim4` listening on `:25`, plus StarFive's `isp-ctrl.service` spawning `ps aux` every 5 s checking for an absent `imx219mipi` camera), `181` kernel/user threads.
* **Idle PMU (`10 s` system-wide `perf stat -a`):** `1,668,498,755` cycles (`0.042 GHz` active avg), `917,742,410` instructions (`0.55` IPC), `3,855` context switches (`96.3/s`), `71` CPU migrations.
* **Idle Thermal Floor:** `Hailo TS0 = 24.06 °C`, `Hailo TS1 = 23.81 °C`, `JH7110 sfctemp = 34.26 °C`.

### 3.2 Single-Model Hailo-8 Ceilings (`hailortcli run`, `batch=1`, `performance`)

| Model | Stream FPS (End-to-End) | HW-Only FPS | HW Latency | Overall Latency | Bottleneck Signature |
| :--- | ---: | ---: | ---: | ---: | :--- |
| `arcface_mobilefacenet` | 3,455.17 | 3,449.40 | 1.30 ms | 1.51 ms | Pure compute / DMA dispatch |
| `resnet_v1_50` | 1,358.16 | 1,353.40 | 3.11 ms | 3.50 ms | Compute-bound |
| `scrfd_2.5g` | 188.87 | 193.09 | 4.83 ms | 7.55 ms | H2D PCIe Gen2 ×1 (`232 MB/s`) |
| `scdepthv3` | 111.07 | 112.07 | 10.10 ms | 10.97 ms | Compute + D2H |
| `yolov8s_pose` | 98.42 | 102.27 | 9.32 ms | 13.25 ms | Bidirectional DMA (`259 MB/s`) |
| `yolov8n` | 68.48 | **115.77** | 7.28 ms | **28.69 ms** | **21.4 ms U74 CPU host-NMS / NHWC→NHCW gap!** |
| `yolov8s` | 68.02 | **115.02** | 8.16 ms | **29.54 ms** | **21.4 ms U74 CPU host-NMS ceiling (`~68 FPS` cap)** |
| `yolov5n_seg` | 31.75 | 33.69 | 28.23 ms | 41.81 ms | PCIe Gen2 ×1 D2H ceiling (`7.95 MB/frame × 33.7 = 268 MB/s`) |
| `yolov8m` *(3-ctx, 30 MB)* | 10.73 | 10.66 | **70.64 ms** | **91.57 ms** | **PCIe Gen2 ×1 3-context weight-reload ceiling (`batch=1`)** |

> [!IMPORTANT]
> **Critical Discovery on `yolov8n` vs. `yolov8s`:** Despite `yolov8n` being half the network size of `yolov8s`, both capped at **`~68 FPS`** end-to-end (`115 FPS` HW-only). On the 2-wide in-order SiFive `U74`, HailoRT's CPU-side `NHWC→NHCW` format transform and NMS post-processing on `640×640` detection heads take `~21 ms` per frame—meaning **on single-stream detection, `yolov8s` gives higher accuracy for effectively zero FPS penalty over `yolov8n`!**

### 3.3 Local & Remote Untuned Mixed-Pipeline Collapse (`batch=1, inflight=2, dma_map=0`)
Running concurrent models through a shared `VDevice` at default `batch_size=1` exposed the defining pathology of `VF2:Hailo8`:
* **Local Mix-3 (`yolov8s + resnet50 + scdepthv3`):** **`22.30 FPS`** aggregate (`7.50 / 7.40 / 7.40 FPS`), `p50 = 267.7 ms`, `p99 = 276.5 ms`, only `14.57 MB/s` tensor DMA — **over 85% of wall time was burned streaming HEF weights across PCIe Gen2 ×1 between every single frame!**
* **Local Mix-4 (`yolov8s + resnet50 + yolov5n_seg + scdepthv3`):** **`23.20 FPS`** (`5.80` each), `p50 = 343.3 ms`, `p99 = 351.5 ms`.
* **Local Mix-2 Heavy (`yolov8m + yolov8s_pose`):** **`15.20 FPS`** (`7.60` each), `p50 = 262.7 ms`.
* **Local Cascade-2 (`scrfd_2.5g + arcface`):** **`89.80 FPS`** (`44.90` each), `p50 = 44.16 ms`.
* **Remote Uncontended Mix-4 (`2F-1`, `MuleBox → VF2` over 1GbE):** **`22.80 FPS`** (`16.27 MB/s` wire TX), `p50 = 349.1 ms`, `p99 = 366.9–371.8 ms`, `σ = 5.32–5.84 ms`.
* **Remote Contention Storm Mix-4 (`2F-2`, adding `fio` 64K `fsync=16` microSD writes + 2-stream bidir `iperf3`):**
  * Aggregate collapsed to **`17.07 FPS`** (`10.97 MB/s`), and **`yolov5n_seg` collapsed to `2.47 FPS` with `p99 = 3,767.3 ms`, `max = 3,893.7 ms`, `σ = 837.3 ms`!**
  * `resnet50 p99 = 1,829.0 ms`, `scdepthv3 p99 = 1,587.7 ms`, `yolov8s p99 = 1,230.9 ms`.
  * **1 Hz IRQ Telemetry Proof (`baseline_2f_telem.csv`):** All three hardware interrupts piled **100% onto `CPU 0`**: `eth0 = [97,278, 0, 0, 0]`, `hailo = [3,539, 0, 0, 0]`, `dw-mci = [9,460, 0, 0, 0]`. Meanwhile `eth0` `rx_gmac_overflow` spiked **`+2,968`** (`1,043 → 4,011`).

---

## 4. Phase 2 — `hailo_pci` Kernel Driver & PCIe Gen2 ×1 Ablation

### 4.1 Root-Cause Postmortem #1 — `Sv39` Descriptor Page Limit & Uncached CMA Enum Trap
We systematically ablated every `hailo_pci` kernel module parameter and PCIe device-control register on `0001:01:00.0`:

| Parameter / Register | Tested Value(s) | Measured Result | Verdict |
| :--- | :--- | :--- | :--- |
| `no_power_mode` | `N` (stock D3 sleep) vs. **`Y` (hold D0)** | `VDevice::create()` open time: **`13.809 ms → 1.731 ms` (`8.0×` faster, `-87.5%`)**; `lspci` holds `Status: D0` | **KEEP (`no_power_mode=Y`)** |
| `o_dbg` | `4` (stock info) vs. **`3` (errors only)** | Silences kernel `dmesg` open/close/vDMA info spam on bursty inference sessions | **KEEP (`o_dbg=3`)** |
| `force_desc_page_size` | `0` (4096 B), `2048`, `16384`, `65536` | **`16384` & `65536` FAILED probe** (`NO_DEV_HAILO0` — `Sv39` 4 KB page-size violation); `2048` neutral | **REVERT → `0` (native 4 KB)** |
| `force_allocation_from_driver` | `0` (AUTO/user), `1` (USER), `2` (DRIVER/CMA) | `int` enum (not bool!). `=2` switched to uncached CMA vDMA, **regressing `yolov5n_seg` D2H `-1.5%` (`33.69 → 33.19 FPS`)** and neutral on Mix-3 (`63.20 FPS`) | **REVERT → `0` (native userspace)** |
| PCIe `MaxReadReq` (`CAP_EXP+0x08.w`) | `512 B` (stock) vs. **`4096 B`** (preserving `MaxPayload=128 B`) | 3-context 30 MB **`yolov8m` jumped `+2.3%` (`10.66 → 10.91 FPS`)**, `yolov5n_seg` `+0.7%` (`33.69 → 33.94 FPS`), **0 PCIe AER errors** | **KEEP (`MRRS=4096 B`)** |

**Why `MRRS = 4096 B` Works Without Touching `MaxPayload`:** The PLDA XpressRich-AXI root port caps `MaxPayload` at `128 B` in silicon, so raising `MaxPayload` is illegal. However, raising the Hailo-8 endpoint's **`MaxReadReq` (MRRS)** from `512 B` to `4096 B` allows the Hailo-8 DMA engine to issue `8×` larger PCIe memory-read requests when fetching HEF weights and input tensors from JH7110 LPDDR4, cutting TLP header turnaround overhead across the Gen2 ×1 link cleanly with zero `UESta`/`CESta` errors.

---

## 5. Phase 3 — HailoRT Mixed-Pipeline Scheduling, `DmaMappedBuffer` & Little's Law

### 5.1 Root-Cause Postmortem #2 — PCIe Gen2 ×1 Context-Switch Thrashing & Little's Law
With Hailo-8 behind PCIe Gen2 ×1 (`~400 MB/s` ceiling), switching between three `11–18 MB` HEFs on every single frame (`batch_size=1`) forces `~42 MB` of weight/config DMA per 3 frames—consuming `~110 ms` of pure PCIe transfer per round-robin cycle regardless of how fast the 400 MHz NN core runs!

1. **Power Mode Neutrality (`performance` vs. `ultra_performance`):** Ablating all 6 representative models showed **`< 0.2%`** delta between `performance` and `ultra_performance` because workloads are PCIe Gen2 ×1 or U74 host-NMS bound, not 400 MHz NN-core bound. Keeping `performance` preserves idle/load die temps at `24–26 °C`.
2. **Pre-Pinned `DmaMappedBuffer` (`dma_map=1` vs. `0`):** On high-rate `Cascade-2` (`275 FPS`, `209 MB/s` tensor DMA), pre-mapping reusable page-aligned tensor pools via `DmaMappedBuffer::create()` cut kernel `sys` CPU time by **`-19.8%` (`1.436 s → 1.151 s`)**, cycles by **`-5.0%`**, and instructions by **`-7.6%`** by eliminating per-frame `get_user_pages()` / non-coherent `riscv_dma_sync` scatter-gather teardown.
3. **Single-Model Multi-Context Scaling (`yolov8m`, 3 contexts, 30 MB):** Amortizing 3 internal context switches across a burst jumped `yolov8m` **`2.37×`**: `bs=1: 10.73` → `bs=2: 15.89` → `bs=4: 20.85` → `bs=8: 24.83` → `bs=16: 25.42 FPS`.
4. **Little's Law (`inflight = batch` vs. `2 × batch`):** On mixed pipelines, keeping per-stream `inflight = batch_size` (rather than double-buffering `2 × batch`) produced the **exact same throughput** while **cutting queueing latency nearly in half** (e.g., Mix-3 `bs=4`: `inf=4` hit `63.33 FPS` at `p50 = 189.2 ms` vs. `inf=8` at `p50 = 378 ms`!).

### 5.2 Local Mixed-Pipeline Pareto Frontier (`dma_map=1`, `MRRS=4096 B`, `pin=CPU 1,2`)

| Mixed Pipeline | Untuned (`bs=1, inf=2`) | Balanced Low-Latency (`bs=4, inf=4`) | High-Throughput Sweet Spot (`bs=8, inf=8`) | Max-Batch Ceiling (`bs=16` / Asymmetric) |
| :--- | :--- | :--- | :--- | :--- |
| **Mix-3** *(yolov8s + resnet50 + scdepthv3)* | 22.30 FPS *(p50 267.7 ms)* | **63.33 FPS (`2.84×`)** *(p50 **189.2 ms [-29.4%]**, p99 195.8 ms)* | **92.17 FPS (`4.13×`, 30.7/model)** *(p50 **258.7 ms [-3.4%]**, p99 268.7 ms)* | **119.88 FPS (`5.39×`)** *(bs=16)* · **120.00 FPS** *(asym 4/16/8: 17/68/35)* |
| **Mix-4** *(+ yolov5n_seg 7.95 MB/f)* | 23.20 FPS *(p50 343.3 ms)* | **51.17 FPS (`2.21×`)** *(p50 **312.8 ms [-8.9%]**, p99 318.3 ms)* | **64.17 FPS (`2.77×`, 158.3 MB/s DMA)** *(p50 495.0 ms, p99 499.8 ms)* | — |
| **Mix-2 Heavy** *(yolov8m 3-ctx + yolov8s_pose)* | 15.25 FPS *(p50 262.7 ms)* | **31.88 FPS (`2.09×`)** | **38.00 FPS (`2.49×`)** | — |
| **Cascade-2** *(scrfd_2.5g + arcface)* | 89.80 FPS *(p50 44.2 ms)* | — | **275.17 FPS (`3.06×`, 209.3 MB/s DMA)** | — |

> [!TIP]
> **Pareto Sweet Spot:** Moving from `bs=1` to `bs=4, inf=4` (Mix-4) or `bs=8, inf=8` (Mix-3) breaks the classic throughput-vs.-latency trade-off: amortizing PCIe Gen2 ×1 weight reloads delivers **`2.2×–4.1×` higher FPS while simultaneously *lowering* p50 and p99 latency below untuned `bs=1`!**

---

## 6. Phase 4 — 3-Way SiFive PLIC IRQ Isolation & `starfive-dwmac` NIC Tuning

### 6.1 Root-Cause Postmortem #3 — Why OoO/x86 NIC Tunes Regressed 2-Wide In-Order `U74`
Blindly porting high-frequency NIC tunings (`rx-usecs=31`, `RPS=0e`, `8–16 MiB` TCP buffers) from 4-wide OoO silicon (`Milk-V Titan` / x86_64) onto 2-wide in-order `SiFive U74` (`2 MB` shared L2, `CUBIC` + `pfifo_fast`) **actively regressed throughput**:
1. **`rx-usecs=31` + `RPS=0e` Regression:** Dropping coalescing to `31 µs` drove `22,500+` hardirqs/sec, and enabling `RPS` across sibling harts forced cross-core IPIs that thrashed the `2 MB` shared L2—dropping 1-stream inbound from `940 → 876 Mbps` and 4-stream bidir outbound from **`823 → 618 Mbps` (`-24.9%`)** (even `RPS=6` alone cost `-19%` outbound).
2. **`8 MiB` `tcp_wmem` Bufferbloat Under `CUBIC` + `pfifo_fast`:** Because `6.12.5-starfive` lacks `BBR` and `fq`/`fq_codel`, widening `tcp_wmem` to `8 MiB` let `CUBIC` inflate standing TX queues, dragging 4-stream bidir outbound down to `658 Mbps`.
3. **The `U74`-Optimal Operating Point:**
   * **3-Way PLIC IRQ Separation:** Pin `eth0` (`PLIC IRQ 15, 16, 17`) → **`CPU 3`**, `dw-mci` (`PLIC IRQ 65, 73`) → **`CPU 2`**, leaving **`CPU 0`** exclusively for `Hailo-8` PCIe1 MSI and **`CPU 1`** clean for inference compute / NMS.
   * **`starfive-dwmac` Hardware Settings:** Max rings `rx=1024 / tx=1024`, coalescing **`rx-usecs=100 / tx-usecs=500 / tx-frames=25`** (hardware snaps RX to `99 µs`), **`RPS=0 / XPS=0`**, `net.core.netdev_budget=600`, and **L2-aware `2 MiB` TCP buffers** (`rmem_max/wmem_max = 2097152`, `tcp_limit_output_bytes = 1048576`, `tcp_slow_start_after_idle = 0`).

### 6.2 Measured Network Ablation Delta (`MuleBox 2.5GbE → VF2 1GbE`)

| Metric | Stock (`512/512`, `206/5000 µs`, `IRQ 0`) | Bad OoO Port (`rx=31 µs`, `RPS=0e`, `8M`) | **Tuned VF2 (`1024/1024`, `99/500 µs`, `IRQ 3`, `RPS=0`, `2M`)** | Verified Delta vs. Stock |
| :--- | :--- | :--- | :--- | :--- |
| **LAN ICMP Ping RTT (30 pkts)** | 0.281 / 0.402 / 0.823 ms *(mdev 0.088 ms)* | — | **0.204 / 0.263 / 0.302 ms *(mdev 0.028 ms)*** | **-34.6% avg, -63.3% max, -68.2% jitter** |
| **1-Stream Inbound (`iperf3`)** | 940 Mbps | 876 Mbps *(regressed)* | **941 Mbps** | Full 1GbE line rate |
| **4-Stream Bidir (`iperf3 -P 4`)** | 927 in / 823 out (`d_ov=1,043`) | 876 in / 618–658 out *(regressed)* | **938 in / 739 out (`d_ov=244`)** | **-77% GMAC RX overflows** |
| **60s Inference Soak GMAC Overflows** | `+2,968` under contention | — | **`0` overflows** *(245,846 IRQs 100% on CPU 3)* | Complete isolation from Hailo-8 MSI |

---

## 7. Phase 5 — microSD Storage, Bloat Stripping & Two Kernel/Init Root-Cause Postmortems

### 7.1 microSD (`mmcblk1`) Queue Tuning & `fio` Ablation (`DW MMC` 50 MHz HS 4-Bit)
Switching `mmcblk1` from `mq-deadline`, `read_ahead_kb=128`, `rq_affinity=1`, `relatime` to **`scheduler=none`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=512`**, `noatime,nodiratime,commit=60`, byte-bounded dirty writeback (`vm.dirty_background_bytes=8M`, `vm.dirty_bytes=32M`, `vm.min_free_kbytes=64M`), `32M` `journald`, and global `HAILORT_LOGGER_PATH=NONE` produced immediate flash latency wins:

| microSD Workload (`/var/tmp` on `mmcblk1p4` ext4) | Stock (`mq-deadline`, `ra=128K`, `relatime`) | Tuned (`none`, `ra=512K`, `rq_aff=2`, `noatime`) | Verified Improvement |
| :--- | :--- | :--- | :--- |
| **Cold 30 MB `yolov8m.hef` Read** | 1,517 ms | **1,314 ms** | **-13.4% cold model load time** |
| **4K Rand Read (`p99` / `p99.9`)** | 14.5 ms / 35.4 ms *(2,431 IOPS baseline)* | **8.16 ms / 16.7 ms** | **-43.7% p99 / -52.9% p99.9** |
| **4K Rand Write (BW / `p99` / `p99.9`)** | 4.88 MB/s / 37.0 ms / 113.0 ms | **5.41 MB/s / 14.75 ms / 37.0 ms** | **+10.9% BW / -60.3% p99 / -67.3% p99.9** |

### 7.2 Root-Cause Postmortem #4 — StarFive's Zombie SysV `isp-ctrl.service` Loop
On StarFive's Debian image, `isp-ctrl.service` is a SysV init script (`/etc/init.d/isp-ctrl`) whose main body runs an infinite `while true; do ps aux | grep stf_isp_ctrl ...; sleep 5; done` polling loop for a MIPI CSI camera.
* **The Trap:** Running standard `systemctl disable --now isp-ctrl.service && systemctl mask isp-ctrl.service` invokes `/etc/init.d/isp-ctrl stop`, which only kills `stf_isp_ctrl` (not running!) and **leaves the parent polling bash loop alive inside the cgroup (`masked active running`)!**
* **The Fix:** `blaisebox-vf2-hailo8.sh` explicitly reaps the entire cgroup (`systemctl kill --signal=SIGKILL isp-ctrl.service`), clears SysV runlevel symlinks (`update-rc.d isp-ctrl disable && rm -f /etc/rc*.d/S*isp-ctrl`), and masks `isp-ctrl`, `exim4`, `docker`, `docker.socket`, `containerd`, and `docker-registry` while strictly preserving `NetworkManager` and `ssh`.
* **Measured Idle Savings:** Running services **`17 → 11`** (only SSH `:22` listening), threads `181 → 159`, OS RAM `-63 MiB`, 10 s idle `perf stat` cycles **`1,668.5M → 1,266.5M` (`-24.1%`)**, context switches **`3,855 → 2,734` (`-29.1%`)**.

### 7.3 Root-Cause Postmortem #5 — Linux 6.12 `blk-sysfs` `add_random` Clobbers `read_ahead_kb`
During Pass-2 verification on `DevBox-VF2`, `brakerrak deeptune --status` unexpectedly reported `ra=128 KiB` despite both `/etc/udev/rules.d/61-blaisebox-vf2-sd-tune.rules` and `/usr/local/sbin/blaisebox-vf2-hailo8-tune.sh` writing `512`!
* **Line-by-Line `bash -x` Isolation:**
  ```text
  + echo none > /sys/block/mmcblk1/queue/scheduler      → read_ahead_kb = 512
  + echo 2    > /sys/block/mmcblk1/queue/rq_affinity    → read_ahead_kb = 512
  + echo 0    > /sys/block/mmcblk1/queue/add_random     → read_ahead_kb = 128  <-- CLOBBERED!
  ```
* **Kernel Root Cause:** In Linux `6.12` (`blk-sysfs.c`), `queue/add_random` was converted to the atomic `queue_limits_commit_update()` path, which recalculates `bdi->ra_pages` and resets `read_ahead_kb` to `VM_READAHEAD_PAGES` (`128 KiB`) on every write! Because our udev rule listed `ATTR{queue/read_ahead_kb}="512"` *before* `ATTR{queue/add_random}="0"`, udev applied attributes left-to-right and immediately erased its own `512` setting.
* **The Fix:** Ordered `ATTR{queue/add_random}="0"` strictly **before** `ATTR{queue/read_ahead_kb}="512"` in both the udev rule and boot script, added live sysfs drift detection to `blaisebox-vf2-hailo8.sh`, and locked a regression assertion in [test_edition_deeptune.py](../../../../../tests/test_edition_deeptune.py). Verified `ra=512` across `udevadm trigger`, Pass-2 idempotency, and cold power cycle.

---

## 8. Phase 6 — Full-Stack Remote Validation, Contention Storm Recovery & 60s Thermal Soak

All remote workloads below streamed full raw frames from the x86_64 `MuleBox` over switched 1GbE into `DevBox-VF2`:

### 8.1 Contention Storm Isolation & Full-Stack Remote Gains (`15 s` steady-state, PyArrow verified)

| Experiment (`MuleBox → VF2`, full raw frame wire ingress) | Aggregate FPS | Wire TX (MB/s) | `yolov8s` p99 | `resnet50` p99 | `yolov5n_seg` p99 *(7.95 MB/f)* | `scdepthv3` p99 | Key Takeaway |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| **Untuned Mix-4 Uncontended (`2F-1`, `bs=1`)** | 22.80 | 16.27 | 366.9 ms *(σ 5.32)* | 371.8 ms *(σ 5.84)* | 370.9 ms *(σ 5.70)* | 369.6 ms *(σ 5.42)* | Stock baseline |
| **Untuned Mix-4 Storm (`2F-2`, `bs=1` + SD `fio` + `iperf3`)** | 17.07 | 10.97 | 1,230.9 ms | 1,829.0 ms | **3,767.3 ms** *(2.47 FPS, σ 837)* | 1,587.7 ms | CPU 0 IRQ collision catastrophe |
| **Tuned OS/IRQ Parity Storm (`4A`, same `bs=1`!)** | **19.27** *(+12.9%)* | 13.70 | — | **431.7 ms** *(-76.4%)* | **434.3 ms** *(**-88.5% / 8.7×!**, 5.00 FPS)* | **700.6 ms** *(-55.9%)* | **Pure OS + 3-way IRQ isolation win (zero batch change)** |
| **Full-Stack Mix-4 Uncontended (`4B-1a`, `bs=4, inf=4`)** | **49.60 (`2.18×`)** | **35.40** | **326.3 ms** *(σ 1.91)* | **325.9 ms** *(σ 1.59)* | **326.2 ms** *(σ 1.66)* | **326.3 ms** *(σ 1.73)* | **2.18× FPS, -12.2% p99, -70% variance, 0 errors** |
| **Full-Stack Mix-4 Storm (`4B-2`, `bs=4, inf=4` + `fio` + `iperf3`)** | **41.93 (`2.46×`)** | **30.09 (`2.74×`)** | **710.6 ms** *(-42.3%)* | **875.2 ms** *(-52.1%)* | **2,074.9 ms** *(9.00 FPS, `3.64×`, -44.9% p99)* | **1,484.3 ms** | **2.46× storm throughput under simultaneous SD+NIC flood** |
| **Full-Stack Mix-4 High-Rate (`4B-1b`, `bs=8, inf=8`)** | **62.13 (`2.73×`)** | **44.47** *(356 Mbps)* | 521–554 ms | 521–554 ms | 521–554 ms | 521–554 ms | Peak 4-model wire-fed throughput, 0 errors |
| **Full-Stack Mix-3 (`4C-1`, `bs=8, inf=8`)** | **88.13 (`3.95×`)** | **47.70** *(382 Mbps)* | 280.8 ms | 279.4 ms | — | 279.8 ms | `~29.4 FPS` per model concurrently over 1GbE |
| **Full-Stack Cascade-2 (`4C-2`, `scrfd + arcface`, `bs=8, inf=8`)** | **301.60 (`3.36×`)** | **117.13** *(**937.0 Mbps**)* | — | — | — | — | **99.3% 1GbE line-rate saturation (`88.8` det + `212.8` Re-ID FPS), 0/4,524 errors** |

### 8.2 60-Second Remote Mix-3 Soak (`4D`, `bs=8, inf=8`, `5,302` Frames, `65` × 1 Hz Telemetry Samples)

| Telemetry Channel (60 s Continuous Wire-Fed Inference) | Start | Mean | Peak / Delta | Assessment |
| :--- | ---: | ---: | ---: | :--- |
| **Aggregate Throughput (`yolov8s + resnet50 + scdepthv3`)** | — | **88.37 FPS** (`29.43 / 29.47 / 29.47`) | **47.85 MB/s** (`383 Mbps`), **`0` errors** | Tight latency jitter: `resnet50 σ = 2.47 ms`, `scdepthv3 σ = 2.41 ms`, `yolov8s σ = 6.18 ms` |
| **Hailo-8 Die Sensor `TS0` (`Device::get_chip_temperature`)** | 24.77 °C | 25.73 °C | **26.04 °C** *(+1.27 °C)* | Massive thermal margin |
| **Hailo-8 Die Sensor `TS1`** | 24.57 °C | 25.43 °C | **25.93 °C** *(+1.36 °C)* | Uniform NPU die spread (`< 0.3 °C` delta) |
| **JH7110 SoC Die (`sfctemp:temp1`)** | 35.27 °C | 36.26 °C | **36.66 °C** *(+1.39 °C)* | Zero thermal throttling at locked `1.5 GHz` |
| **`eth0` PLIC IRQ Delta (`[CPU0, CPU1, CPU2, CPU3]`)** | — | — | **`[0, 0, 0, 245,846]`** | **100.0% CPU 3 isolation** |
| **`Hailo-8` PCIe1 MSI Delta (`[CPU0, CPU1, CPU2, CPU3]`)** | — | — | **`[20,888, 0, 0, 0]`** | **100.0% CPU 0 isolation** |
| **`dw-mci` SD IRQ Delta (`[CPU0, CPU1, CPU2, CPU3]`)** | — | — | **`[0, 0, 348, 0]`** | **100.0% CPU 2 isolation** |
| **`eth0 rx_gmac_overflow` & PCIe AER (`UESta`/`CESta`)** | 0 / 0 | — | **`0` / ALL ZERO** | Zero hardware drops or bus errors |

---

## 9. Phase 7 — Edition Compilation, Upstream Fix & Cold-Boot Persistence Proof

### 9.1 Root-Cause Postmortem #6 — `forge.sh` `src/`-Layout Bug & JH7110 Warm-Reboot Quirk
Compiling the entire 6-layer stack into [blaisebox-vf2-hailo8.sh](../../../../../src/deeptune/blaisebox-vf2-hailo8.sh) and executing `sudo brakerrak --role blaisebox --tune hailo8` end-to-end on `DevBox-VF2` caught two additional production edge cases:
1. **BrakerRak Stage 5E RVDK `src/`-Layout Bug:** During Pass 1, Stage 5E warned `installed RVDK lacks mods/hailo/forge.sh` even though `/usr/local/share/rvdk/engine/src/mods/hailo/forge.sh` was present. `_brak_has_rvdk_script()` in [forge.sh](../../../../../forge.sh) only checked `${engine_dir}/${rel_path}` (pre-refactor flat layout) and missed `${engine_dir}/src/${rel_path}`. Updating `_brak_resolve_rvdk_engine_dir()` and `_brak_has_rvdk_script()` to check both layouts immediately restored clean Stage 5E delegation to `rvdk mods/hailo --if-present`, with unit-test coverage added in [test_edition_deeptune.py](../../../../../tests/test_edition_deeptune.py).
2. **StarFive JH7110 Warm-Reboot vs. Cold Power-Cycle Quirk:** Executing software `sudo systemctl reboot` cleanly flushed journals (`systemd-shutdown[1]: Syncing filesystems and block devices` → `Journal stopped`), then stalled inside the JH7110 warm-reboot hardware/PCIe reset path (a known VisionFive 2 platform quirk when active M.2 PCIe payloads stay powered across SBI warm reset). Following a physical cold power cycle, `DevBox-VF2` booted cleanly in **`28.94 s`** (`7.92 s` kernel + `21.02 s` userspace; `multi-user.target` in `18.64 s`) with `blaisebox-vf2-hailo8-tune.service` completing in `250 ms` (`status=0/SUCCESS`).

### 9.2 Verified Post-Cold-Boot Convergence Checklist
* **Pass-2 Idempotency:** `sudo brakerrak --role blaisebox --tune hailo8 --media sd --hostname devbox-vf2 --no-apt-update --noprogbar` exited `0` in `24 s` with **100% `[SKIP]`** across Stage 5E (`rvdk mods/hailo`) and all Stage 5F layers (protected by `/var/lib/brakerrak/racecar-trimmed.stamp` passing `--skip-upgrade` to `rvdk day0` on Pass 2).
* **Persisted Hardware State:** `hailo_pci` (`no_power_mode=Y`, `o_dbg=3`, `force_allocation_from_driver=0`, `force_desc_page_size=0`), `lspci` (`Status: D0`, `MaxPayload 128 bytes`, **`MaxReadReq 4096 bytes`**, zero AER errors), `eth0` (`RX/TX=1024`, `rx-usecs=99`, `tx-usecs=500`, `rps_cpus=0`, `xps_cpus=0`, `IRQ 15/16/17 eff=3`), `mmcblk1` (`[none]`, **`ra=512`**, `rq_affinity=2`, `add_random=0`, `IRQ 65/73 eff=2`, `/` `noatime,nodiratime,commit=60`), `performance @ 1500 MHz` on all 4 harts, only `:22` listening.
* **Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`):** **`7/7 [PASS]`** (`ORT-01`..`ORT-06` + `ORT-D1_HAILO_RUNTIME`, `35.16–35.85 °C` idle die, `Hailo TS0 = 23.20 °C / TS1 = 23.00 °C`).
* **Post-Cold-Boot Remote Sanity Proof (`MuleBox → VF2`, `10 s` Mix-3 `bs=8, inf=8, dma_map=1`):** **`vdev_open = 1.77 ms`**, **`87.50 FPS`** (`29.10 / 28.80 / 29.60 FPS`), **`47.37 MB/s`**, `p50 = 272.2 ms`, **`0` errors**, `0` PCIe AER errors.

### 9.3 Phase 8 — "Race Car" Appliance Trim & Golden Image Capture (`build-image --live-root`)
Following functional verification, [blaisebox-vf2-hailo8.sh](../../../../../src/deeptune/blaisebox-vf2-hailo8.sh) was expanded into a full **Race-Car Edition DeepTune** trimming every subsystem unrelated to VF2 Hailo-8 inference (StarFive PowerVR GPU `img-pvr-rogue`, VPU `vpu-modules-*`, camera ISP `v4l2test`/`/opt/ISP`, audio/BT/Wi-Fi, Docker/containerd/registry, Mesa OpenCL/LLVM-19/Clang, GNOME PIM/Evolution, Exim4, LVM2/XFS/SAN, AppArmor, compile-only toolchains, legacy Debian 12 ABI orphans, docs/manpages/non-English locales, and unused timers/sockets, while preserving `libbluetooth3` for `network-manager`, `git` for `brakerrak update`, `linux-perf`, `python3`, `HailoRT 4.24.0`, `gdisk`, and `cloud-guest-utils`):

| Race-Car Footprint Metric | Baseline Post-RVDK | Race-Car `BlaiseBox-VF2:Hailo8` | Delta |
| :--- | ---: | ---: | :--- |
| **Rootfs Disk Usage (`/dev/mmcblk1p4`)** | 2.5 GiB | **648 MiB** *(539 MiB sysprepped)* | **`-74.1%` (`-1.85 GiB`)** |
| **Installed Debian Packages** | 544 | **330** | **`-214` packages** |
| **Loaded Kernel Modules (`lsmod`)** | 5 (`vdec`, `venc`, `jpu`, `dm_mod`, `hailo_pci`) | **1 (`hailo_pci` ONLY)** | **Zero non-NPU kmods** |
| **Running Systemd Services** | 17 | **9** | **`-47%` (bare POSIX + SSH + NM)** |
| **Active Timers** | 6 | **1** (`systemd-tmpfiles-clean`) | **`-83%` background jitter** |
| **Golden Image (`zstd -19`, `+512 MiB` headroom)** | — | **218 MiB** (`1.29 GiB` raw, `16.59%` ratio) | Verified via `--audit-only`, `sgdisk -v`, & `7/7` Day-1 ORT |

* **Two Live Catches During Image Capture:**
  1. `expand-disk.service` lives directly in `/etc/systemd/system/` on StarFive Debian, causing `systemctl mask` to no-op until the file is deleted; removing `/etc/systemd/system/expand-disk.service` before masking achieves clean `masked` status and hands 100% partition expansion cleanly to `brakerbox-firstboot.service` (`sgdisk -e` + `growpart` + `resize2fs`).
  2. Added `udevadm settle` after `losetup --find --show -rP` in [build-image.sh](../../../../../src/tools/build-image.sh) `--audit-only <.img>` mode plus `--live-root` `WORK_IMG`/`OUT_DIR`/`/boot/*` rsync exclusions; verified decompressed GPT (`p1` `spl`, `p2` `uboot`, `p3` `100M` vfat `/boot`, `p4` `1.2G` ext4 `root`) passed `sgdisk -v` and standalone `--audit-only` (`[BRAKERRAK:AUDIT:OK]`).

---

## 10. Diagnostic Quick-Reference & Transferable Study Principles

Use this table as an operational checklist when tuning future `BlaiseBox` Hailo-8/Hailo-10H RISC-V nodes:

| Diagnostic Question | Authoritative Live Probe Command | What to Look For |
| :--- | :--- | :--- |
| Are Hailo-8, NIC, and SD IRQs colliding on CPU 0? | `grep -E "eth0\|dw-mci\|hailo" /proc/interrupts` | Non-zero IRQ counts on CPU 0 for `eth0` or `dw-mci` → steer `dw-mci` to CPU 2 and `eth0` to CPU 3 |
| Is Hailo-8 dropping to PCIe D3 between sessions? | `sudo lspci -vv -s 0001:01:00.0 \| grep -E "Status:\|MaxReadReq"` | Should read `Status: D0` and `MaxReadReq 4096 bytes`; `D3hot` adds `~12 ms` to every `VDevice::create()` |
| Are PCIe Gen2 ×1 AER errors occurring at MRRS=4096? | `sudo lspci -vv -s 0001:01:00.0 \| grep -E "UESta:\|CESta:"` | All flags must end in `-` (all zero); any `+` indicates link instability |
| Did Linux 6.12 `add_random` clobber `read_ahead_kb`? | `cat /sys/block/mmcblk1/queue/{scheduler,rq_affinity,add_random,read_ahead_kb}` | Must read `[none]`, `2`, `0`, **`512`**; always write `read_ahead_kb` strictly LAST |
| Is StarFive's `isp-ctrl` zombie polling loop still alive? | `systemctl status isp-ctrl.service; ps -ef \| grep isp-ctrl` | Must be `masked (dead)` with zero running shell loops |
| Is HailoRT spamming `./hailort.log` onto microSD? | `bash -lc 'env \| grep HAILO'` | Expect `HAILORT_LOGGER_PATH=NONE` and `HAILO_MONITOR=0` |
| Are mixed-model pipelines thrashing PCIe Gen2 ×1? | Compare `batch_size=1` vs. `4..8` with `inflight=batch_size` | `2.2×–4.1×` FPS jump with *lower* p50/p99 latency confirms Gen2 ×1 context-switch amortization |
| Is the NIC tuned for in-order U74 rather than OoO? | `/sbin/ethtool -g eth0 && /sbin/ethtool -c eth0 && cat /sys/class/net/eth0/queues/rx-0/rps_cpus` | Expect `1024/1024` rings, `rx-usecs=99`, `tx-usecs=500`, `rps_cpus=0` |

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
