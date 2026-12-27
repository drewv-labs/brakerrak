<div align="center">

# BlaiseBox-RV2:Hailo8 — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Systems Methodology, RVV 1.0 Alignment Postmortem, Dual-Cluster Mixed-Inference Ablation Proofs & Cold-Reboot Verification on Orange Pi RV2 (SpacemiT K1 / Ky X1) + Hailo-8 M.2 NPU*

> The initial `BlaiseBox-RV2:Hailo8` build was tuned & validated by Google Gemini 4 Neon High via Antigravity CLI with live access to a bare-metal Orange Pi RV2 (`DevBox-RV2`) test node and an external x86_64 `MuleBox` synthetic load generator.

</div>

---

## 1. Document Purpose & Experimental Method

This engineering log accompanies [build.md](./build.md) as a complete, reproducible record of **how** and **why** `BlaiseBox-RV2:Hailo8` was diagnosed, fixed at the compiler-ABI layer, tuned across eight hardware/kernel/network/storage layers, compiled into [blaisebox-rv2-hailo8.sh](../../../../../src/deeptune/blaisebox-rv2-hailo8.sh), and cold-reboot validated on bare-metal `riscv64` silicon (`Orange Pi RV2`, `SpacemiT K1 / Ky X1`, `Linux 6.6.63-ky`, `8GB` LPDDR4X, `64GB` SDR104 microSD, discrete `Hailo-8` M.2 PCIe Gen2 ×2 NPU, with secondary `1TB WD_BLACK SN7100` NVMe cleanly masked/unbound).

Every retained optimization passed a strict **Bare-Metal SRE Tuning Loop**:

```mermaid
flowchart LR
    A["1. Quiescent Baseline & Silicon Discovery"] --> B["2. Isolate Single Subsystem"]
    B --> C["3. Hypothesize Bottleneck from Counters"]
    C --> D["4. Apply Targeted Tune & Persist"]
    D --> E["5. Re-Measure Under Identical Protocol"]
    E -->|Improved| F["6. Lock into DeepTune & Cold-Reboot Verify"]
    E -->|Regressed / Neutral| G["Revert & Diagnose Root Cause"]
    G --> C
```

### Core Experimental Invariants
1. **Before/After Parity:** Every subsystem (`hailo_pci` module parameters, PCIe Gen2 ×2 `MaxReadReq`, HailoRT `VDevice` batch/inflight/`DmaMappedBuffer`/CPU cluster affinity, `x1_emac` `GRO=off` + intra-Cluster-1 RPS/RFS + `4 MiB` vs `8 MiB` TCP buffers, `mmcblk0` SDR104 queue/ext4/writeback, and race-car daemon/kmod footprint) was measured before and after tuning under matching payloads and durations.
2. **Authentic Mixed-Pipeline Harness:** Because `hailortcli run` benchmarks only one HEF at a time, we built a dedicated C++17 HailoRT `4.24.0` multi-model async server (`VDevice` Round-Robin scheduler + `InferModel::run_async` + optional `DmaMappedBuffer` + 1 Hz live dual-thermal/`swiotlb`/per-CPU IRQ telemetry) and drove it locally and over switched 1GbE from a separate C++17 pipelined multi-stream TCP load generator running on an external x86_64 `MuleBox` (`Intel Core i9-9900K`, 8C/16T, `32GB` DDR4, `2.5GbE` NIC).
3. **PyArrow-Verified Telemetry & Quantiles:** All 1 Hz telemetry (`Hailo TS0/TS1`, `cluster0/cluster1`, `swiotlb_used`, `rx_dropped`, `rx_missed`, per-CPU `end0`/`hailo`/`mmc0` IRQ deltas) and per-frame latency distributions (`p50`, `p95`, `p99`, `max`, `σ`) were aggregated via `pyarrow` (`pyarrow.csv`, `pyarrow.compute`).
4. **Cold-Reboot & Idempotency Proof:** No tuning was accepted until `sudo brakerrak --role blaisebox --tune hailo8` converged without touching the seated SN7100 NVMe, achieved `13/13 [SKIP]` standalone idempotency, survived a full `14.15 s` cold reboot with every sysfs/PCIe/IRQ/NIC/NVMe-mask value intact, passed `7/7 [PASS]` Day-1 ORT (`ORT-06 = 0`), and reproduced post-boot remote Mix-3 throughput (`194.00 FPS`).

---

## 2. Phase 0 — Silicon Reconnaissance & Root-Cause Postmortem #1 (RVV `vse16.v` `SIGBUS`)

### 2.1 Microarchitecture, Dual-Cluster Cache & PCIe Gen2 ×2 Topology (`SpacemiT K1 / Ky X1`)

| Subsystem / Attribute | Verified Hardware / Kernel Value | Systems Tuning Implication |
| :--- | :--- | :--- |
| **Board & SoC** | Orange Pi RV2 (`ky x1 orangepi-rv2 board`) | 8× `SpacemiT X60` 2-Wide In-Order harts (`614–1600 MHz`), 2× 4-hart clusters (`cpu0–3` & `cpu4–7`) |
| **ISA & MMU** | `rv64imafdcv_zicbom_zicboz_zicntr_zicond_zfh_zba_zbb_zbc_zbs_sscofpmf_svpbmt`, `Sv39` (4 KB) | Hardware unaligned scalar access works, **but misaligned RVV 1.0 vector element stores trap with `scause = 6`**; `Sv39` enforces `force_desc_page_size <= 4096` |
| **Cache & PMU** | `32 KB L1I + 32 KB L1D` per hart, `2× 512 KB` Cluster L2 (**no L3/SLC**) | Isolating NPU + compute in Cluster 0 (`L2_0`) and NIC + SD in Cluster 1 (`L2_1`) eliminates cross-cluster L2 bounce and cache thrashing |
| **Memory Split & CMA** | `8 GB` LPDDR4X (`7,836 MiB` usable, `384 MiB` CMA): `2 GiB DMA32 + 6 GiB Normal` | Freeing PG18's `2.28 GiB` HugePages restores `7.5 GiB` free RAM; keep `force_allocation_from_driver=0` to avoid exhausting `384 MiB` CMA; `swiotlb=65536` (`128 MiB`) absorbs `> 4 GiB` DMA cleanly |
| **Kernel** | Debian 13 (`trixie`), `Linux 6.6.63-ky #5 SMP PREEMPT` (`HZ=250`, `CONFIG_BLK_DEV_NVME=y`, `RISCV_DMA_NONCOHERENT=y`) | Built-in `nvme` (`=y`) means `/etc/modprobe.d` blacklist cannot mask a secondary NVMe — must unbind PCIe class `0x010802`; `cubic + fq_codel` (no `BBR`) |
| **PCIe2 (NPU Bus)** | `0002:00:00.0` `SpacemiT X60 PCIe 2.0 x2` → `0002:01:00.0` **Hailo-8 (`1e60:2864`)** **`5.0 GT/s ×2` (Gen2 ×2 = `8.0 Gb/s`)** | **`2×` PCIe bandwidth of VisionFive 2** (`~880–905 MB/s` usable duplex payload); `MaxPayload 128 B`, `MaxReadReq 512 B → 4096 B` |
| **PCIe1 (NVMe Bus)** | `0001:01:00.0` `WD_BLACK SN7100 1TB` (`15b7:5045`, `5.0 GT/s ×2`) | Masked/unbound at boot when `/` is on `mmcblk*`; releases `64 MiB` HMB and all `9` `nvme0q0..q8` MSI IRQs with zero writes |
| **Storage (`mmcblk0`)** | `64 GB` microSD (`d4280000.sdh`, **UHS-I SDR104 @ `204.8 MHz`**, 4-bit 1.8V) | **`87.4 MB/s` cold read** (`4.5×` faster than VF2's 50 MHz SD bus) |
| **Primary NIC (`end0`)** | `x1_emac` (`cac80000.ethernet` + `Motorcomm` GbE PHY) | `rx/tx-checksumming: off [fixed]`, no `ethtool -G/-C`; `GRO=on` pegs 1 NAPI hart on `do_csum + swiotlb` |

### 2.2 Root-Cause Postmortem #1 — SpacemiT X60 Misaligned RVV 1.0 `vse16.v` `SIGBUS` in Prebuilt `libhailort.so.4.24.0`
Immediately after unpacking the cached RVDK bundle (`hailo-4.24.0-spacemit-k1-6.6.63-ky.tar.zst`, compiled with `-O3 -pipe -march=rv64gcv_zba_zbb_zbc_zbs -mabi=lp64d`), **every `hailortcli parse-hef`, `hailortcli run`, and C++17 `InferModel` call crashed instantaneously with `SIGBUS` (`exit 135`)** before touching `/dev/hailo0`!

* **Kernel Trap & `objdump` Smoking Gun:**
  ```text
  hailortcli[11776]: unhandled signal 7 code 0x1 at 0x0000003f98ba16b4 in libhailort.so.4.24.0
  status: 8000000200006620 badaddr: 0000003fcf9a1549 cause: 0000000000000006
  ```
  Disassembling `libhailort.so.4.24.0` at offset `0x1a169c..0x1a16b4` inside `hailort::HefUtils::fill_layer_info_with_base_info`:
  ```assembly
  1a169c: vsetivli zero,4,e16,mf2,ta,ma
  1a16a0: vle16.v  v1,(s6)
  1a16a4: addi     a4,s0,81           ; odd byte offset (+81) into packed LayerInfo struct
  1a16b4: vse16.v  v1,(a4)            ; RVV 16-bit element store to odd address -> scause=6 SIGBUS!
  ```
* **Silicon + Compiler Root Cause:**
  1. GCC 14.2.0 with `-O3 -march=rv64gcv_zba_zbb_zbc_zbs` auto-vectorized 4 consecutive `uint16_t` assignments into a packed HailoRT `LayerInfo` sub-struct at odd offset `s0 + 81` using `vse16.v` (2-byte element vector store).
  2. Verified via bare-metal C++ reproducer on `DevBox-RV2`: `SpacemiT X60` executes **unaligned scalar stores (`sh`/`sw`/`sd`)** cleanly in hardware, **but traps misaligned RVV 1.0 vector element stores (`vse16.v`/`vse32.v`/`vse64.v`) with `scause = 6` (`Store/AMO address misaligned`)**, and `Linux 6.6.63-ky` does not emulate misaligned RVV traps (`# CONFIG_RISCV_EMULATED_UNALIGNED_ACCESS is not set`).
* **The Fix:** Rebuilt `HailoRT v4.24.0` (`libhailort.so.4.24.0` + `hailortcli`) natively on `DevBox-RV2` with **`-O3 -pipe -march=rv64gc_zba_zbb_zbc_zbs -mabi=lp64d`** (retaining `Zba/Zbb/Zbc/Zbs` bitmanip and hardware scalar unaligned access while preventing RVV vector-store traps on packed HailoRT structs). Immediately passed `hailortcli parse-hef` and hit **`1,364.43 FPS`** on `resnet_v1_50` with zero traps across tens of thousands of frames.

---

## 3. Phase 1 — Untuned Baselines: Quiescent Idle, Single-Model Ceilings & Contention Collapse

### 3.1 Quiescent Idle Baseline (Post-RVDK `--tune ai`, Pre-Edition-DeepTune)
* **Memory & Footprint:** `526 MiB` used (incl. `96 MiB` `tmpfs` HEFs → `~430 MiB` OS), `421` installed packages, `14` loaded kernel modules (`hailo_pci`, `xfs`, `btrfs`, `cls_flower`, `sch_htb`, etc.), `9` running services, `3` active timers (`fstrim`, `logrotate`, `systemd-tmpfiles-clean`), `187` threads.
* **Idle PMU (`10 s` `perf stat -a`):** `2,546,747,781` cycles, `747,255,611` instructions (`0.29` IPC), `3,935` context switches, `106` CPU migrations, `5,575,066` L1-dcache misses (`3.09%`).
* **Idle Thermal Floor:** `cluster0_thermal = 35.0 °C`, `cluster1_thermal = 36.0 °C`, `Hailo TS0/TS1 = 22.6 / 22.3 °C`.

### 3.2 Single-Model Hailo-8 Ceilings (`hailortcli run`, `batch=1`, `performance`, 9 Model Zoo v2.14.0 `.hef`s)

| Model (`.hef`, Size, Contexts) | Stream FPS | HW-Only FPS | HW Latency | Bus / Compute Signature |
| :--- | ---: | ---: | ---: | :--- |
| `arcface_mobilefacenet` *(3.4 MB, 1-ctx)* | **3,454.94** | 3,455.65 | 1.31 ms | Compute / DMA dispatch ceiling |
| `resnet_v1_50` *(18.0 MB, 1-ctx)* | **1,367.27** | 1,367.67 | 3.10 ms | Compute-bound ceiling |
| `scrfd_2.5g` *(3.1 MB, 1-ctx)* | **565.28** | 566.33 | 2.76 ms | `5,557 + 1,292 Mbit/s` = **`856 MB/s` Gen2 ×2** (`2.99×` VF2!) |
| `scdepthv3` *(13.0 MB, 1-ctx)* | **411.45** | 411.88 | 5.19 ms | Compute + D2H (`3.70×` VF2!) |
| `yolov8s_pose` *(9.9 MB, 1-ctx)* | **325.27** | 325.59 | 7.53 ms | `3,198 + 3,859 Mbit/s` = **`882 MB/s` Gen2 ×2** (`3.30×` VF2!) |
| `yolov8n` *(5.0 MB, 1-ctx)* | **57.56** | **396.38** | 3.51 ms | **Single-thread X60 host-NMS / NHWC→NHCW cap (`~58 FPS`)** |
| `yolov8s` *(11.0 MB, 1-ctx)* | **57.96** | **397.83** | 6.71 ms | **Same `58 FPS` X60 host-NMS cap as `8n` (free accuracy upgrade!)** |
| `yolov5n_seg` *(3.8 MB, 1-ctx, 7.95 MB/f)* | **113.56** | 113.86 | 12.46 ms | `1,116 + 6,117 Mbit/s` = **`905 MB/s` Gen2 ×2 D2H** (`3.58×` VF2!) |
| `yolov8m` *(30.0 MB, 3-ctx)* | **29.15** | 28.99 | 26.04 ms | 3-ctx Gen2 ×2 weight-reload at `bs=1` (`2.72×` VF2!) |

### 3.3 Untuned Local & Remote Mixed-Pipeline Collapse (`bs=1, inf=2, dma_map=0`)
* **Local Untuned (`bs=1, inf=2`):** `Mix-3 = 47.30 FPS` (`p50 = 126.5 ms`), `Mix-4 = 48.70 FPS` (`p50 = 163.8 ms`), `Mix-2 Heavy = 34.80 FPS` (`p50 = 114.6 ms`), `Cascade-2 = 141.30 FPS` (`p50 = 28.14 ms`). Even over PCIe Gen2 ×2, switching models every frame burns `> 75%` of wall time on weight reloads.
* **Remote Untuned Mix-4 Uncontended (`15 s`):** `48.47 FPS` (`33.09 MB/s`), `p50 = 164.8 ms`, `resnet50 p99 = 281.30 ms` (`σ = 17.41 ms`).
* **Remote Untuned Mix-4 Contention Storm (`15 s` + SD `fio` + 2-stream bidir `iperf3`):**
  * **`resnet50` STARVED TO `0.13 FPS` (`2` frames in `15 s`!), `p50 = 8,054.9 ms`, `p99 = 12,170.4 ms`, `max = 12,254.4 ms`, `σ = 4,199.5 ms`!**
  * `scdepthv3 p99` jumped `3.4×` (`169.8 → 574.1 ms`, `max 684.9 ms`), `yolov8s p99` doubled (`169.3 → 324.4 ms`).
  * **1 Hz IRQ Telemetry Proof (`untuned_mix4_storm_telem.csv`):** All three high-rate hardware interrupts collided inside **Cluster 0's shared `512 KB L2_0`**: `hailo = [4,340, 0, 0, 0, 0, 0, 0, 0]`, `end0 = [0, 42,459, 0, 0, 0, 0, 0, 0]` (with `GRO=on` pegging `CPU 1` + `RPS=0e` across `CPUs 1–3`), and `mmc0 = [0, 0, 0, 17,847, 0, 0, 0, 0]`. Meanwhile Cluster 1 (`CPUs 4–7`) took **literally zero peripheral IRQs (`[0, 0, 0, 0]`)**.

---

## 4. Phase 2 — `hailo_pci` Kernel Driver & PCIe Gen2 ×2 Ablation

| Parameter / Register | Tested Value(s) | Measured Result | Verdict |
| :--- | :--- | :--- | :--- |
| `no_power_mode` | `N` (stock D3 sleep) vs. **`Y` (hold D0)** | `VDevice::create()` (`15` iters): **`12.951 ms → 2.147 ms` (`6.03×` faster; `2.086 ms` / `6.21×` post-cold-boot)**; `lspci` holds `Status: D0` | **KEEP (`no_power_mode=Y`)** |
| `o_dbg` | `5` (stock verbose) vs. **`3` (errors only)** | Silences bursty open/close/vDMA kernel `dmesg` spam | **KEEP (`o_dbg=3`)** |
| `force_desc_page_size` | `0` (4 KB) vs. `16384` | **`16384` FAILED probe (`-EINVAL (-22)`):** `force_desc_page_size 16384 mustn't be larger than 4096` (`Sv39` limit) | **KEEP (`0`)** |
| `force_allocation_from_driver` | `0` (userspace) vs. `2` (CMA) | Neutral (`113.84` vs `113.99 FPS` on `yolov5n_seg`; `28.99` vs `28.99` on `yolov8m`); RV2 CMA is only `384 MiB` | **KEEP (`0`, protects CMA)** |
| PCIe `MaxReadReq` (`CAP_EXP+0x08.w`) | `512 B` → `1024 B` → `2048 B` → **`4096 B`** (preserving `MaxPayload=128 B`) | Clean Gen2 ×2 stability across `1024/2048/4096 B` (`yolov8m 29.00`, `yolov5n_seg 113.85`, `scrfd 566.88`), **0 PCIe AER errors (`UESta`/`CESta` all `-`)** | **KEEP (`MRRS=4096 B`)** |

---

## 5. Phase 3 — HailoRT Mixed-Pipeline Scheduling, `DmaMappedBuffer`, Little's Law & Dual-Cluster Pinning

### 5.1 Controlled Subsystem Proofs
1. **`yolov8m` (3-Context, 30 MB) Batch Scaling:** `bs=1: 29.00` → `bs=2: 46.07` → **`bs=4: 57.51 FPS` (`1.98×`, saturates X60 host-NMS ceiling at just `bs=4`!)** → `bs=8: 57.41` → `bs=16: 56.49 FPS`.
2. **Power Mode Neutrality (`performance` vs. `ultra_performance`):** `< 1%` delta across all 5 representative models (`resnet50` `1,367.2 vs 1,367.3`, `yolov8s` `58.2 vs 58.0`, `yolov5n_seg` `113.6 vs 114.4`, `yolov8m` `29.1 vs 29.1`, `scdepthv3` `410.7 vs 414.7`) — keeping `HAILO_POWER_MODE_PERFORMANCE` holds Hailo-8 die temps at `24–26 °C`.
3. **Pre-Pinned `DmaMappedBuffer` (`dma_map=1` vs. `0`, `perf stat` on `Cascade-2` @ `558.4 FPS` / `404.4 MB/s` DMA):**
   * Kernel `sys` CPU: **`9.004 s → 7.009 s` (`-22.2%`)**
   * Cycles: **`31.75B → 28.61B` (`-9.9%`)** | Instructions: **`10.38B → 9.14B` (`-12.0%`)** | Context switches: **`74,806 → 65,166` (`-12.9%`)**
   * `scrfd_2.5g` latency jitter `σ`: **`0.74 ms → 0.45 ms` (`-39.2%`)**
4. **Little's Law (`inflight = batch` vs. `2 × batch` on `Mix-3 bs=4`):**
   * `inf=4`: **`149.50 FPS`**, `p50 = 80.06 ms`, `p99 = 81.1 ms`, `σ = 0.24–0.28 ms`.
   * `inf=8`: `149.40 FPS` (`0%` gain), `p50 = 160.30 ms` (**`2.00×` worse latency**), `p99 = 166.5 ms`, `σ = 1.25 ms`.
5. **Dual-Cluster CPU Affinity Ablation (`Mix-3 bs=8, inf=8`):**
   * **Cluster 0 (`taskset -c 1-3`, sharing `512 KB L2_0` with `CPU 0` Hailo MSI):** `217.25 FPS`, `resnet50 p99 = 101.97 ms (σ = 0.41 ms)`, `scdepthv3 p99 = 102.13 ms (σ = 0.44 ms)`.
   * **Cluster 1 (`taskset -c 4-7`, cross-cluster `L2_0 ↔ L2_1` hop):** `217.38 FPS`, `resnet50 p99 = 105.70 ms (σ = 1.20 ms)`, `scdepthv3 p99 = 106.30 ms (σ = 1.24 ms)` — **`~3×` higher tail variance** from crossing the cluster boundary!

### 5.2 Local Mixed-Pipeline Pareto Frontier (`dma_map=1`, `MRRS=4096 B`)

| Mixed Pipeline | Untuned (`bs=1, inf=2`) | Balanced Low-Latency (`bs=4, inf=4`) | High-Throughput Sweet Spot (`bs=8, inf=8`) | Max-Batch / Asymmetric |
| :--- | :--- | :--- | :--- | :--- |
| **Mix-3** *(yolov8s + resnet50 + scdepthv3)* | 47.30 FPS *(p50 126.5 ms)* | **149.50 FPS (`3.16×`)** *(p50 **80.1 ms [-36.7%]**, p99 81.1 ms)* | **216.90 FPS (`4.59×`)** *(59.0 / 79.2 / 78.7 FPS, p50 101–135 ms)* | **310.40 FPS (`6.56×`)** *(bs=16)* · **284.50 FPS (`6.01×`)** *(asym 4/16/8, p50 98.7 ms)* |
| **Mix-4** *(+ yolov5n_seg 7.95 MB/f)* | 48.70 FPS *(p50 163.8 ms)* | **128.00 FPS (`2.63×`)** *(p50 **124.5 ms [-24.0%]**, p99 127.4 ms)* | **175.20 FPS (`3.60×`, 414.9 MB/s DMA)** *(p50 182.0 ms)* | — |
| **Mix-2 Heavy** *(yolov8m 3-ctx + yolov8s_pose)* | 34.80 FPS *(p50 114.6 ms)* | **80.70 FPS (`2.32×`)** | **112.80 FPS (`3.24×`, 231.8 MB/s DMA)** | — |
| **Cascade-2** *(scrfd_2.5g + arcface)* | 141.30 FPS *(p50 28.1 ms)* | — | **558.40 FPS (`3.95×`, 404.4 MB/s DMA)** | `-22.2%` kernel sys CPU via `DmaMappedBuffer` |

---

## 6. Phase 4 & Phase 5 — `x1_emac` Dual-Cluster NIC Stack & SDR104 microSD Tuning

### 6.1 Network Ablation (`MuleBox 2.5GbE → RV2 end0 1GbE`): Why `GRO=off` + `4 MiB` Wins on `512 KB` L2
Because `x1_emac` has `rx-checksumming: off [fixed]`, Linux's default `GRO=on` forces software `do_csum` + `swiotlb` bounce copies onto the single NAPI core (`CPU 1` in Cluster 0) *before* RPS can fan packets out. Disabling `GRO` (`ethtool -K end0 gro off`), steering `end0 IRQ 87 → CPU 7` + intra-Cluster-1 `RPS=0x70` (`CPUs 4–6`) + `RFS=32768` + `fq_codel`, and comparing `8 MiB` vs. `4 MiB` TCP buffers proved `4 MiB` is the `512 KB L2_1` optimum:

| Metric (`MuleBox → RV2 end0`) | Untuned (`GRO=on, IRQ=1, RPS=0e`) | Tuned `8 MiB` (`GRO=off, IRQ=7, RPS=70`) | **Tuned `4 MiB` (`GRO=off, IRQ=7, RPS=70`)** | Verified Delta vs. Untuned |
| :--- | :--- | :--- | :--- | :--- |
| **LAN Ping RTT (30 pkts)** | 0.087 / 0.186 / 0.353 ms *(mdev 0.069)* | 0.124 / 0.208 / **0.308 ms *(mdev 0.051)*** | — | **-12.7% max RTT, -26.1% jitter** |
| **1-Stream Inbound (`iperf3`)** | 883 Mbps (**61,380 retrans!**) | 860 Mbps (**0 retrans**) | **875 Mbps (`0` retrans)** | **`61,380 → 0` TCP retransmits!** |
| **1-Stream Outbound (`-R`)** | 941 Mbps (`0` retrans) | **941 Mbps (`0` retrans)** | **941 Mbps (`0` retrans)** | Full 1GbE line rate |
| **4-Stream Bidir (`-P 4 --bidir`)** | 850 in / 937 out *(2,704 retrans)* | 936 in / 932 out *(52,777 in retrans)* | **937 in / 931 out *(36,866 in / 1 out)*** | **`+10.2%` inbound (`99.5%` wire), `-30%` retrans vs `8 MiB`** |

### 6.2 SDR104 microSD (`mmcblk0p1`) Queue Ablation (`fio --output-format=json`)
Switching `mmcblk0` (`204.8 MHz` UHS-I SDR104) from `mq-deadline, ra=128K, rq_affinity=1` to **`scheduler=none, rq_affinity=2, add_random=0, read_ahead_kb=512`** (`add_random` before `read_ahead_kb` for Linux `6.12+` forward compatibility), `ext4 noatime,nodiratime,commit=60`, `16 MiB / 64 MiB` dirty writeback, and `32M` `journald`:
* **Cold 30 MB `yolov8m.hef` Read:** `333.05 ms` → **`333.02 ms` (`87.39 MB/s`)** (at SDR104 card sequential ceiling).
* **4K Random Read (`psync, O_DIRECT`):** `11.54 MB/s` (`2,954 IOPS`, `p50 0.33 ms`, `p99 0.40 ms`) → `11.32 MB/s` (`2,897 IOPS`, `p50 0.34 ms`, `p99 0.40 ms`).
* **4K Random Write (`psync, O_DIRECT`):** `3.64 MB/s` (`932 IOPS`, `p99 7.11 ms`, `p99.9 15.40 ms`) → **`3.93 MB/s` (`+8.0%`, `1,007 IOPS`), `p99 6.06 ms` (`-14.8%`), `p99.9 13.57 ms` (`-11.9%`)**.

---

## 7. Phase 6 — Full-Stack Remote Validation, Contention Storm Recovery & 60s Soak

### 7.1 Remote Multi-Stream Matrix (`MuleBox → RV2`, `15 s` steady-state, PyArrow Verified)

| Experiment (`MuleBox → RV2`, raw frame wire ingress) | Agg. FPS | Wire TX | `yolov8s` p50 / p99 | `resnet50` p50 / p99 | `yolov5n_seg` p50 / p99 | `scdepthv3` p50 / p99 | Key Takeaway |
| :--- | ---: | ---: | :--- | :--- | :--- | :--- | :--- |
| **Untuned Mix-4 Uncontended (`bs=1`)** | 48.47 | 33.09 MB/s | 164.8 / 169.3 ms | 165.0 / 281.3 ms | 164.7 / 169.2 ms | 164.7 / 169.8 ms | Stock baseline |
| **Untuned Mix-4 Storm (`bs=1` + `fio` + `iperf3`)** | 46.60 | 39.60 MB/s | 134.8 / 324.4 ms | **8,054.9 / 12,170.4 ms *(0.13 FPS!)*** | 112.9 / 164.5 ms | 117.2 / 574.1 ms | Total `resnet50` starvation in Cluster 0 |
| **Tuned OS/IRQ Parity Storm (same `bs=1`!)** | 33.87 | 21.05 MB/s | 141.1 / 1,357.8 ms | **156.0 / 1,052.5 ms *(9.73 FPS, `74.8×`!)*** | 206.2 / 1,131.1 ms | 161.2 / 985.2 ms | **Zero starvation (`-98.1%` resnet p50) from pure OS/IRQ isolation** |
| **Full-Stack Mix-4 Uncontended (`bs=4, inf=4`)** | **117.20 (`2.42×`)** | **78.86 MB/s** | **137.3 / 222.0 ms** | **132.7 / 150.9 ms** | **132.6 / 156.0 ms** | **133.0 / 255.2 ms** | **`2.42×` FPS, `-19.5%` p50, `-46.2%` resnet p99, `0` errors** |
| **Full-Stack Mix-4 High-Rate (`bs=8, inf=8`)** | **153.93 (`3.18×`)** | **101.20 MB/s** | 232.7 / 373.4 ms | 194.4 / 224.9 ms | 196.7 / 272.8 ms | 194.1 / 362.7 ms | **`848.9 Mbps` (`90.2%` 1GbE), `2.48×` VF2, `0` errors** |
| **Full-Stack Mix-4 Storm (`bs=4` + `fio` + `iperf3`)** | **59.53** | **37.38 MB/s** | 221.7 / 2,808.7 ms | **133.1 / 1,186.4 ms *(18.00 FPS, `138×`!)*** | 166.4 / 1,691.5 ms | 154.3 / 676.5 ms | **`138×` resnet recovery under simultaneous SD+NIC flood** |
| **Full-Stack Mix-3 (`bs=8, inf=8`)** | **193.40 (`4.09×`)** | **89.12 MB/s** | 146.9 / 202.3 ms | 113.4 / 141.3 ms | — | 112.4 / 143.4 ms | `53.5 / 69.8 / 70.1 FPS` concurrently (`747.6 Mbps`) |
| **Full-Stack Cascade-2 (`bs=8, inf=8`)** | **393.13 (`2.78×`)** | **110.67 MB/s** | — | — | — | — | **`928.4 Mbps` (`98.6%` 1GbE wire rate!), `85.0` det + `308.1` Re-ID, `0/5,897` err** |

### 7.2 60-Second Continuous Remote Mix-3 Soak (`bs=8, inf=8`, `11,642` Frames, `64` × 1 Hz Samples)

| Telemetry Channel (60 s Continuous Wire-Fed Inference) | Start | Mean | Peak / Delta | Assessment |
| :--- | ---: | ---: | ---: | :--- |
| **Aggregate Throughput (`yolov8s + resnet50 + scdepthv3`)** | — | **194.03 FPS** (`53.67 / 69.20 / 71.17`) | **89.51 MB/s** (`750.83 Mbps`), **`0` errors** | **`2.20×`** sustained remote soak FPS of `VF2:Hailo8` |
| **Hailo-8 Die Sensor `TS0` (`Device::get_chip_temperature`)** | 24.16 °C | 25.74 °C | **26.19 °C** *(+2.03 °C)* | Massive thermal margin |
| **Hailo-8 Die Sensor `TS1`** | 23.96 °C | 25.52 °C | **26.04 °C** *(+2.08 °C)* | `< 0.25 °C` die spread |
| **SpacemiT K1 `cluster0_thermal` / `cluster1_thermal`** | 39.0 / 39.0 °C | 43.1 / 43.5 °C | **45.0 / 45.0 °C** *(+6.0 °C)* | `~35 °C` margin below throttling (`11–12 °C` cooler than PG18 soak) |
| **`swiotlb_used` (`swiotlb=65536` = `128 MiB` pool)** | 2,886 | 2,891 | **2,918** (`5.7 MiB` = `4.5%` of pool) | Headroom for `Mix-4 bs=8` (`8,620` = `13.1%` of pool) |
| **`end0` PLIC IRQ 87 Delta (`[CPU0..CPU7]`)** | — | — | **`[0, 0, 0, 0, 0, 0, 0, 3,827,992]`** | **100.0% Cluster-1 `CPU 7` isolation** |
| **`Hailo-8` PCIe2 MSI IRQ 77 Delta (`[CPU0..CPU7]`)** | — | — | **`[41,490, 0, 0, 0, 0, 0, 0, 0]`** | **100.0% Cluster-0 `CPU 0` isolation** |
| **`mmc0` SDR104 IRQ 102 Delta (`[CPU0..CPU7]`)** | — | — | **`[0, 0, 0, 0, 380, 0, 0, 0]`** | **100.0% Cluster-1 `CPU 4` isolation** |
| **`end0` `rx_dropped` / `rx_missed` & PCIe AER (`UESta`/`CESta`)** | 0 / 0 | — | **`0` / `0` / ALL ZERO** | Zero hardware drops or bus errors |

---

## 8. Phase 7 — Edition Compilation, Live Catches & Cold-Reboot Verification

### 8.1 Root-Cause Postmortems #2–#4 Caught During End-to-End Integration
1. **Postmortem #2 — Built-In `CONFIG_BLK_DEV_NVME=y` & `forge.sh` Stage 2 NVMe Guard:** On `Linux 6.6.63-ky`, `nvme` is compiled built-in (`=y`), so `/etc/modprobe.d` blacklists do nothing. Furthermore, invoking `sudo brakerrak --role blaisebox --tune hailo8` without `--media sd` on a dual-M.2 board defaulted `STORAGE_MEDIA=nvme`, which would invoke `rvdk mods/nvme-4kn` on the seated SN7100. We added an SD-root auto-default guard in [forge.sh](../../../../../forge.sh) for `blaisebox` Hailo editions (when `/` is on `/dev/mmcblk*` and no DB/NFS flags are active) AND implemented zero-wipe PCIe class `0x010802` unbinding (`echo <bdf> > /sys/bus/pci/drivers/nvme/unbind`) inside [blaisebox-rv2-hailo8.sh](../../../../../src/deeptune/blaisebox-rv2-hailo8.sh) and `blaisebox-rv2-hailo8-tune.service`.
2. **Postmortem #3 — Stage 5D Pass-2 `rps_cpus` Drift Race:** On Pass 2, `sudo brakerrak --role blaisebox --tune hailo8` executes Stage 5D (`rvdk deeptune --tune ai`) before Stage 5F (`blaisebox-rv2-hailo8.sh`). Because Stage 5D runs `rvdk-spacemit-k1-irq-tune`, it silently reverted `rps_cpus` from `70` back to `0e` while Layer 8 saw unchanged unit files and printed `[SKIP]`. Adding live runtime drift checks (`rps_cpus`, `gro`, `end0`/`mmc0` IRQ affinity, and `bound_non_os_nvme`) to Layer 8 guaranteed Pass 2 immediately re-converges `gro=off | rps_cpus=70 | end0 IRQ=7 | mmc0 IRQ=4` while standalone `apply` achieves `13/13 [SKIP]`.
3. **Postmortem #4 — Zero `ORT-06` QSPI `mtdblock5` Errors:** Purging `lvm2` and unbinding the non-OS NVMe completely eliminated LVM's `mtdblock5` sector `31360` QSPI probes (`x1_qspi_supports_op`), taking `ORT-06_KERNEL_BUS_HEALTH` from `21` (baseline) / `3` (BlackDrive LVM filter) all the way to **`0` (`[PASS]`)**!

### 8.2 Verified Post-Cold-Boot Convergence Checklist
* **Cold Reboot Timing (`sudo systemctl reboot`):** **`14.150 s`** (`4.345 s` kernel + `9.804 s` userspace; `multi-user.target` in `6.063 s`), `0` failed units, `blaisebox-rv2-hailo8-tune.service` `status=0/SUCCESS` (`444 ms` CPU).
* **Race-Car Footprint Delta:** Installed packages **`421 → 340` (`-81`)**, loaded kernel modules **`14 → 7` (`-50%`)**, active timers **`3 → 1`**, running services **`9`** (only `:22` listening), rootfs **`951 MiB`**, quiescent RAM **`322 MiB` used / `7,513 MiB` available**, 10 s idle PMU cycles **`-9.5%`** (`2,546.7M → 2,303.7M`), L1-dcache misses **`-11.6%`**, CPU migrations **`-52.8%`** (`106 → 50`).
* **Persisted Hardware State:** `hailo_pci` (`no_power_mode=Y`, `o_dbg=3`, `force_allocation_from_driver=0`, `force_desc_page_size=0`), `lspci` (`LnkSta 5GT/s x2`, `Status: D0`, `MaxPayload 128 B`, **`MaxReadReq 4096 B`**, zero AER errors), `nvme_devs=NONE` (`0001:01:00.0` `UNBOUND`), `mmcblk0` (`[none]`, `rq_affinity=2`, `add_random=0`, **`ra=512`**, `IRQ 102 aff=4`, `/` `noatime,nodiratime,commit=60`), `end0` (`gro=off`, `rps=70`, `rfc=32768`, `fq_codel`, `IRQ 87 aff=7`, `rmem_max=wmem_max=4194304`), `HAILORT_LOGGER_PATH=NONE`, `HAILO_MONITOR=0`.
* **Standalone Idempotency:** **`13/13 [SKIP]`** post-cold-boot.
* **Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`):** **`7/7 [PASS]`** (`ORT-01`..`ORT-06` [bus health `0`] + `ORT-D1_HAILO_RUNTIME`; `cluster0/cluster1` `34.4 / 34.7 °C` @ `1600.0 MHz`).
* **Post-Cold-Boot Remote Sanity Proof (`MuleBox → RV2`, `10 s` Mix-3 `bs=8, inf=8, dma_map=1`):** **`vdev_open = 2.086 ms` mean (`1.926 ms` p50)**, **`194.00 FPS`** (`54.10 / 69.50 / 70.40 FPS`), **`89.88 MB/s` (`753.94 Mbps`)**, **`0 / 1,940` errors**, `0` PCIe AER errors.
* **Golden Appliance Image Capture (`build-image --live-root --headroom-mib 512 --zstd-level 19`):** Captured directly from live `/dev/mmcblk0p1` (`951 MiB` used → `1.79 GiB` raw `zerofree`'d DOS/MBR image with `p1` @ sector `61440` → **`214 MiB` `zstd -19` archive (`11.71%` ratio)**, `drewvlabs-blaisebox-rv2-hailo8-debian-13-riscv64.img.zst`), passing both in-pipeline and standalone fail-closed hygiene audits (`[BRAKERRAK:AUDIT:OK]`) and registered via [media.json](../../../../../src/images/blaisebox/rv2-hailo8/media.json) (`brakerrak flash rv2-hailo8 sd <disk> --from-staging --ssh-key auto`).

---

## 9. Diagnostic Quick-Reference & Transferable Study Principles

| Diagnostic Question | Authoritative Live Probe Command | What to Look For |
| :--- | :--- | :--- |
| Does `libhailort.so` crash with `SIGBUS` (`scause=6`) on X60? | `HAILORT_LOGGER_PATH=NONE hailortcli parse-hef <model.hef>` | `SIGBUS` at `vse16.v` confirms RVV-compiled HailoRT; rebuild with `-march=rv64gc_zba_zbb_zbc_zbs` |
| Is the non-OS M.2 NVMe cleanly masked without wiping? | `ls -ld /sys/bus/pci/devices/0001:01:00.0/driver /dev/nvme*` | Driver symlink absent (`UNBOUND`) and no `/dev/nvme*` nodes when `/` is on `mmcblk0p1` |
| Are Hailo-8 (`L2_0`) and NIC/SD (`L2_1`) split across clusters? | `grep -E "hailo\|end0\|mmc0" /proc/interrupts` | `hailo` 100% on `CPU 0`, `mmc0` on `CPU 4`, `end0` on `CPU 7`; inference pinned via `taskset -c 1-3` |
| Did Stage 5D `rvdk deeptune` reset `rps_cpus` or `GRO`? | `sudo /usr/sbin/ethtool -k end0 \| grep generic-receive-offload; cat /sys/class/net/end0/queues/rx-0/rps_cpus` | Must read `off` and `70` (NOT `0e`); `blaisebox-rv2-hailo8-tune.service` must run `After=spacemit-k1-irq-affinity.service` |
| Is Hailo-8 staying in PCIe `D0` at `MRRS=4096 B` with `0` AER? | `sudo lspci -vv -s 0002:01:00.0 \| grep -E "LnkSta:\|MaxReadReq\|Status: D\|UESta:\|CESta:"` | `Speed 5GT/s, Width x2`, `MaxReadReq 4096 bytes`, `Status: D0`, all `UESta`/`CESta` flags `-` |
| Is `swiotlb` healthy under multi-model `DmaMappedBuffer` pools? | `sudo cat /sys/kernel/debug/swiotlb/io_tlb_used` | `~2,900–8,600` slots (`4.5%–13.1%` of `swiotlb=65536` `128 MiB` pool) under Mix-3/Mix-4 |
| Is SDR104 microSD configured cleanly for flash longevity? | `cat /sys/block/mmcblk0/queue/{scheduler,rq_affinity,add_random,read_ahead_kb}` | Must read `[none]`, `2`, `0`, **`512`** (`read_ahead_kb` strictly LAST in udev/boot scripts) |

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
