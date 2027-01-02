<div align="center">

# BlaiseBox-RV2:Hailo8L — Tuning, Optimization & Provenance Engineering Log

*End-to-End Bare-Metal Silicon Validation, Burst vs. Thermally-Stabilized 180-Second Soak Analysis, Rejected Experiment Ledger & Portability Boundaries on Orange Pi RV2 (SpacemiT K1 / Ky X1) + Hailo-8L M.2 NPU*

> **Run ID:** `20270101-hailo8-gemini-4-neon-extra` · **Generator Model:** `gemini-4-neon-extra` · **Target Edition:** `BlaiseBox-RV2:Hailo8L` (operator-confirmed correction from initial prompt typo `Hailo8` after fail-fast Phase 0/1 hardware identification detected seated `HM21LB1C2LAE` `HAILO8L` silicon).

</div>

---

## 1. Experimental Method, Provenance Tags & Phase Gate Discipline

This engineering log documents every phase-gated measurement behind [build.md](./build.md) and [blaisebox-rv2-hailo8l.sh](../../../../../src/deeptune/blaisebox-rv2-hailo8l.sh) on bare-metal `riscv64` silicon (`Orange Pi RV2`, `SpacemiT K1 / Ky X1`, `Linux 6.6.63-ky #5 SMP PREEMPT`, Debian 13 `trixie`, `8GB` LPDDR4X, `64GB` UHS-I SDR104 microSD, discrete `Hailo-8L` M.2 B+M Key over PCIe Gen2 ×2). Every phase gate was checkpointed on disk (`state/phase-0-baseline.json`, `state/phase-1.json`, `state/phase-2.json`, `state/phase-3.json`) before advancing.

### Complete Subgroup & Hardware Provenance

| Attribute / Tag | Verified Bare-Metal Value |
| :--- | :--- |
| **Board / SoC / DT Model** | Orange Pi RV2 / `spacemit/k1` / `ky x1 orangepi-rv2 board` (8× `SpacemiT X60` 2-Wide In-Order, `614.4–1600.0 MHz`, `2× 512 KB` Cluster L2, no L3) |
| **OS / Kernel / Preempt / HZ** | Orange Pi `1.0.0` Trixie (Debian 13) / `6.6.63-ky #5 SMP PREEMPT` / `HZ=250` / `Sv39` (4 KB pages) |
| **`npu_model` / Silicon ID** | `hailo-8l` · `Device Architecture: HAILO8L` · Part `HM21LB1C2LAE` · `HAILO-8L AI ACC M.2 B+M KEY MODULE EXT TMP` (`13 TOPS` INT8, NN Core `400 MHz`) |
| **`m2_form_factor` / Slot** | `2242/2280` B+M key seated in M-key PCIe2 (`0002:00:00.0` `SpacemiT X60 PCIe 2.0 x2` → `0002:01:00.0` `1e60:2864` rev `01`) |
| **`pcie_gen_width`** | `Gen2 x2` negotiated (`5.0 GT/s x2`, `8.000 Gb/s`) vs. `Gen3 x4` endpoint PCIe IP cap (`MaxPayload 128 B`, `MaxReadReq 512 B → 4096 B`) |
| **`aspm_state`** | `disabled` (`LnkCtl: ASPM Disabled`, `L1SubCtl1: all off`; kernel `CONFIG_PCIEASPM=y`, `CONFIG_PCIEASPM_DEFAULT=y`; stays hardware-disabled even under `powersave` policy) |
| **`hailort_version`** | `4.24.0` (`libhailort.so.4.24.0` `rv64gc_zba_zbb_zbc_zbs` ABI, `hailo_pci.ko` `4.24.0`, FW `4.24.0` `extended context switch buffer`) |
| **`hef_model_set`** | Official Hailo Model Zoo `v2.14.0` `hailo8l` (`10` models, `195 MiB`, `1–5` contexts staged in `tmpfs`) |
| **`host_boot_media` / Storage** | `sd` (`/dev/mmcblk0p1` `64 GB` UHS-I SDR104 `ext4`, `rvdk_sd_root`); `host_storage_subgroup = sd-only` (PCIe1 `0001:00:00.0` unpopulated; non-OS NVMe unbind guard retained) |
| **`dma_coherence`** | `noncoherent` (`CONFIG_RISCV_DMA_NONCOHERENT=y`, `CONFIG_DMA_NONCOHERENT_MMAP=y`, `dt_dma_coherent_nodes=0`, `swiotlb=65536` = `128 MiB`, `384 MiB` CMA) |
| **Telemetry & Peer Fabric** | `CarrierPigeons` `pigeoneer` (`poll_interval=5s`, `spool=10000`, `host-os`/`net`/`npu` observers → `PigeonCoop` MQTT); external x86_64 `MuleBox` (`Intel i9-9900K`, `2.5GbE`) load generator over switched `1GbE` (`end0`, `MTU 1500`) |

### Core Experimental Invariants
1. **Fail-Fast Hardware Verification:** Both `Hailo-8` and `Hailo-8L` expose identical PCIe Vendor:Device (`1e60:2864`). Unblocking `hailo_pci` and querying `hailortcli fw-control identify` immediately caught that the seated card was `HAILO8L` (`HM21LB1C2LAE`), failing `HAILO8` HEFs with `HAILO_HEF_NOT_COMPATIBLE_WITH_DEVICE(93)` before any tuning began.
2. **Authentic Multi-Stream C++17 Harness + `pyarrow` Quantiles:** A custom C++17 HailoRT `4.24.0` async server/benchmark binary (`h8l_bench`, compiled `-O3 -march=rv64gc_zba_zbb_zbc_zbs`) and matching x86_64 pipelined TCP client (`h8l_client`) recorded every per-frame RTT (`µs`), cold TTFF, and 1 Hz hardware telemetry (`Device::get_chip_temperature()` `TS0`/`TS1`, `Device::get_health_information()` throttle level & NN clock, `cluster0`/`cluster1`, `swiotlb_used`, `end0` drops, and per-CPU `hailo`/`end0`/`mmc0` IRQs). All percentiles (`p50`/`p95`/`p99`/`p999`/`max`/`σ`) were computed with `pyarrow` (`pyarrow.csv`, `pyarrow.compute`).
3. **Harness Audit Catch (`SO_RCVTIMEO` Inheritance):** During the initial Phase 1F Mix-4 remote pass, inspecting per-model CSV frame counts revealed occasional single-stream stalls when storm latencies exceeded `200 ms`. Root cause: `SO_RCVTIMEO = 200 ms` on the listening socket (`srv_fd`) was inherited by `accept()`ed client sockets on Linux. Replacing `SO_RCVTIMEO` with `poll()` on `srv_fd` eliminated all spurious timeouts (`0` stalled streams, `0` errors across all re-runs).

---

## 2. Phase 0 — Quiescent Pre-Run Baseline & Leftover State Audit

Before modifying any system configuration, `state/phase-0-baseline.json` captured the raw pre-run state inherited from a prior `BrakerBox-RV2:Slonik19` database build:
* **Blocked NPU:** `/etc/modprobe.d/95-brakerbox-rv2-slonik19-blacklist.conf` actively blacklisted `hailo_pci` (`install hailo_pci /bin/false`), leaving `/dev/hailo0` absent and `pigeoneer`'s Hailo observer idle.
* **Locked Memory:** `/etc/sysctl.d/90-rvdk-pg19-hugepages.conf` pinned `vm.nr_hugepages = 1696` (`3,473,408 kB` = **`3.31 GiB`** unavailable RAM; `MemAvailable = 4,113 MiB`).
* **Leftover Network/Storage Knobs:** `brakerbox-rv2-slonik19-tune.service` enforced `rmem_max = wmem_max = 8 MiB`, `rps_cpus = 60` (`CPUs 5–6`), and `dirty_background_bytes = 32 MiB` / `dirty_bytes = 128 MiB`.
* **Quiescent Idle Floor:** `342` installed packages, `977 MiB` (`1,024,434,176 B`) rootfs, `10` running services, `4` active timers, `6` loaded kmods, `cluster0/cluster1 = 33.0 / 32.0 °C`, `10 s` `perf stat -a`: `1,378,349,369` cycles, `383,361,140` instructions (`0.28` IPC), `2,996,297` L1-dcache load misses (`3.16%`), `3,597` context switches, `34` CPU migrations.
* **Hailo-8L Untuned Probe (immediately after unblocking `hailo_pci` with stock `no_power_mode=N`, `o_dbg=5`, `MRRS=512 B`):** `TS0 = 22.70 °C`, `TS1 = 21.74 °C`, `th_lvl = -1` (no throttling), `orange = 104 °C`, `red = 120 °C`, `nn_clk = 400.0 MHz`, `VDevice::create()` (`15` iters) = **`14.216 ms` mean (`p50 = 14.258 ms`, `p95 = 14.467 ms`)** due to PCIe `D3` idle sleep. Power measurement opcode `HAILO_CONTROL_OPCODE_POWER_MEASUEMENT` returns `HAILO_UNSUPPORTED_OPCODE(48)` on `HM21LB1C2LAE` (no onboard INA231 current shunt on the B+M key carrier).

---

## 3. Phase 1 — Systematic Ablation Matrix (Kept vs. Rejected Knobs)

### 3.1 `hailo_pci` Driver, PCIe Gen2 ×2 Link, ASPM & CPU Governor Ablations

| Subsystem / Knob | Tested Values | Bare-Metal Measurement | Decision |
| :--- | :--- | :--- | :--- |
| **`no_power_mode`** | `N` (stock D3) vs. **`Y` (hold D0)** | `VDevice::create()` (`15` iters): **`14.216 ms → 2.306 ms` (`6.16×` faster)**; post-cold-boot **`2.132 ms` (`6.67×`, p50 `1.999 ms`)**; `lspci` holds `Status: D0` | **KEEP (`Y`)** |
| **`o_dbg`** | `5` (stock) vs. **`3` (errors only)** | Eliminates bursty `dmesg` open/close/vDMA spam without hiding bus errors | **KEEP (`3`)** |
| **`force_desc_page_size`** | `0` (4 KB) vs. `16384` | **`16384` FAILED probe (`-22 / -EINVAL`):** `force_desc_page_size 16384 mustn't be larger than 4096` (`Sv39` limit) | **REJECT `16384`; KEEP `0`** |
| **`force_allocation_from_driver`** | `0` (userspace) vs. `2` (CMA) | `yolov5n_seg` `68.82 vs 69.60 FPS` (`+1.1%`), `resnet50` `154.99 vs 155.78 FPS` (`+0.5%`), at the cost of consuming RV2's limited `384 MiB` CMA pool | **REJECT `2`; KEEP `0`** |
| **PCIe ASPM (`l1_aspm` & `pcie_aspm.policy`)** | `l1_aspm=0` vs `1`; policy `default` vs `powersave` vs `performance` | Both `0002:00:00.0` RC and `0002:01:00.0` Hailo-8L remain strictly `LnkCtl: ASPM Disabled` (`L1SubCtl1: all off`) under all policies (`vdev_open 2.314 vs 2.250 ms`, `mobilenet 376.5 vs 374.9 FPS`, `0` AER) | **REJECT `powersave` (no-op); document `ASPM Disabled`** |
| **PCIe `MaxReadReq` (`CAP_EXP+0x08.w`)** | `512 B` → `1024 B` → `2048 B` → **`4096 B`** *(MaxPayload 128 B intact)* | `yolov5n_seg` (`bs=4`): `68.12 → 69.77 FPS` (**`+2.4%`**, `3,662 → 3,751 Mbit/s` D2H); `yolov8m` (`bs=4`): `44.37 → 44.62 FPS` (`+0.6%`); **`0` PCIe AER errors** | **KEEP (`MRRS=4096 B`)** |
| **CPU Governor** | `schedutil` (`1228.8 MHz` idle) vs. **`performance` (`1600.0 MHz` locked)** | `mobilenet_v2_1.0` (`bs=1, inf=1` burst): **`314.46 → 374.19 FPS` (`+19.0%`)**, **`p50 3.104 → 2.601 ms` (`-16.2%`)**; `Mix-3 Nano` (`bs=4`): `yolov8n σ 19.26 → 13.90 ms` (**`-27.8%` jitter**) | **KEEP (`performance`)** |
| **`hailo_power_mode_t`** | `performance` vs. `ultra_performance` (`bs=8`, 7 models) | Exact **`0.0%` delta** (`resnet50 258.11 vs 258.11`, `scdepthv3 130.38 vs 130.38`, `mobilenet 1735.19 vs 1734.84`, `yolov8m 48.69 vs 48.75`); Hailo-8L locks `400 MHz` in both | **REJECT `ultra_performance`; KEEP `performance`** |

### 3.2 Single-Model `HAILO8L` Multi-Context Batch Scaling (`10` Models, `195 MiB`, Gen2 ×2)

Because 9 of 10 `HAILO8L` models span `2–5` contexts, RV2's PCIe Gen2 ×2 (`8.0 Gb/s`) unlocks `1.83×–8.61×` single-model batch gains and `2.30×–3.61×` peak throughput over `VF2:Hailo8L` (Gen2 ×1):

| Model (`HAILO8L` v2.14.0) | Contexts | `bs=1` *(Untuned HW Lat)* | `bs=2` | `bs=4` | `bs=8` *(HW-Only)* | `bs=16` | Scaling & Bottleneck Signature |
| :--- | :---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `mobilenet_v2_1.0` *(8.2 MB)* | **1** | **1,735.09** *(2.19 ms)* | 1,734.60 | 1,734.87 | 1,734.99 *(1,734.89)* | 1,735.02 | `1.00×` flat — 1-ctx compute ceiling (zero reload penalty) |
| `arcface_mobilefacenet` *(6.2 MB)* | **2** | 262.80 *(3.33 ms)* | 492.66 | 859.97 | 1,131.64 | **1,356.98** | **`5.16×`** — 2-ctx switch amortization |
| `resnet_v1_50` *(43.0 MB)* | **3** | 44.52 *(16.11 ms)* | 85.73 | 154.32 | 258.12 *(258.11)* | **383.21** | **`8.61×`** (`2.30×` VF2) — 43 MB 3-ctx weight-reload amortization |
| `scrfd_2.5g` *(5.6 MB)* | **2** | 170.86 *(4.82 ms)* | 223.85 | 260.67 | 295.00 | **313.43** | **`1.83×`** (`2.71×` VF2) — 1.23 MB H2D + 2-ctx |
| `scdepthv3` *(31.0 MB)* | **3** | 51.11 *(18.42 ms)* | 77.82 | 105.52 | 130.37 *(130.36)* | **142.46** | **`2.79×`** (`2.59×` VF2) — 31 MB 3-ctx → 13-TOPS knee |
| `yolov8s_pose` *(22.0 MB)* | **4** | 49.39 *(18.50 ms)* | 68.49 | 84.29 | 94.83 | **100.07** | **`2.03×`** (`3.61×` VF2) — 4-ctx + `2.63 MB/f` duplex DMA |
| `yolov5n_seg` *(8.6 MB)* | **2** | **69.48** *(12.50 ms)* | 67.39 | 68.41 | 66.74 *(**89.24**)* | 64.63 | **`89.24 FPS` HW (`709 MB/s` Gen2 ×2 D2H, `3.08×` VF2!)**; host transform caps stream ~69 FPS |
| `yolov8n` *(12.0 MB)* | **3** | **57.70** *(6.66 ms)* | 56.98 | 55.79 | 53.01 *(**208.21**)* | 52.68 | Hits X60 host-NMS cap (`~58 FPS`) at `bs=1`; **`208.2 FPS` HW headroom** for concurrent mixes |
| `yolov8s` *(22.0 MB)* | **4** | 49.77 *(16.60 ms)* | **57.03** | 56.11 | 55.15 *(**94.88**)* | 54.02 | **Ties `yolov8n` solo at `bs=2` (`57.03 FPS`)** — free solo accuracy upgrade over `VF2:Hailo8L`! |
| `yolov8m` *(38.0 MB)* | **5** | 26.37 *(34.76 ms)* | 36.26 | 44.30 | 48.67 *(50.07)* | **49.31** | **`1.87×`** (`3.11×` VF2; `86%` of full Hailo-8 on RV2!) |

### 3.3 `DmaMappedBuffer`, Little's Law & Dual-Cluster Affinity Proofs

1. **Zero-Copy Pre-Pinned `DmaMappedBuffer` (`perf stat` on `Cascade-2 bs=8, inf=8, taskset -c 1-3`):**
   * `dma_map=0` → `dma_map=1`: Kernel `sys` CPU **`4.582 s → 3.633 s` (`-20.7%`)**, `task-clock` **`11,160.3 → 9,978.3 ms` (`-10.6%`)**, cycles **`17.714B → 15.831B` (`-10.6%`)**, instructions **`5.994B → 5.236B` (`-12.6%`)**, context switches **`38,593 → 36,683` (`-4.9%`)**, L1-dcache misses **`45.66M → 43.54M` (`-4.6%`)**, FPS `395.64 → 399.28` (`0` errors).
2. **Little's Law (`inflight = batch` vs. `2 × batch` on `Mix-3 Nano`):**
   * `bs=4, inf=4`: **`128.98 FPS`**, `p50 = 90.36 ms`, `p99 = 129.18 ms` vs. `bs=4, inf=8`: `130.81 FPS` (`+1.4%`), **`p50 = 183.78 ms` (`+103.4%` — `2.03×` latency!)**.
   * `bs=8, inf=8`: **`168.97 FPS`**, `p50 = 136.12 ms` vs. `bs=8, inf=16`: `174.60 FPS` (`+3.3%`), **`p50 = 275.64 ms` (`+102.5%` — `2.02×` latency!)**.
   * **Verdict:** Lock `inflight = batch_size` (reject `2 × batch`).
3. **Dual-Cluster CPU Affinity (`Mix-3 Nano bs=8, inf=8`, `12 s`):**
   * Cluster 0 (`taskset -c 1-3`, sharing `512 KB L2_0` with `CPU 0` Hailo MSI): `resnet50 σ = 4.11 ms`, `scdepthv3 σ = 3.97 ms`, `yolov8n σ = 14.65 ms`.
   * Cluster 1 (`taskset -c 4-7`, crossing `L2_0 ↔ L2_1`): `resnet50 σ = 5.59 ms` (**`+36.1%`**), `scdepthv3 σ = 5.69 ms` (**`+43.3%`**), `yolov8n σ = 19.41 ms` (**`+32.5%`**) — plus Cluster 1 absorbs 100% of `end0` + `mmc0` IRQs during wire-fed operation.

### 3.4 Network (`x1_emac` `end0`) & SDR104 microSD (`mmcblk0`) Ablations

| Network Profile (`MuleBox 2.5GbE → RV2 end0 1GbE`) | Ping RTT (`min/avg/max/mdev`) | 1-Stream RX (Retrans) | 1-Stream TX (Retrans) | 4-Stream Bidir (`IN / OUT`) | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Stock RVDK** (`GRO=on, IRQ=1, RPS=0e, RFS=0, 212KB`) | `0.069/0.135/0.232/0.043 ms` | 940.3 Mbps (**30,372!**) | 940.4 Mbps (2) | 863.4 / 936.7 Mbps | **REJECT** (30k retrans + Cluster-0 collision) |
| **Slonik19 Leftover** (`GRO=off, IRQ=7, RPS=60, 8 MiB`) | `0.082/0.139/0.245/0.039 ms` | 823.9 Mbps (1,181) | 939.8 Mbps (0) | 937.1 / 932.3 Mbps | **REJECT** (`-47.3 Mbps` slower 1s RX) |
| **BlaiseBox Dual-Cluster (`GRO=off, IRQ=7, RPS=70, RFS=32768, 4 MiB, fq_codel`)** | `0.077/0.152/0.311/0.054 ms` | **871.2 Mbps (`1,290`, `-95.8%`)** | **940.3 Mbps (3)** | **938.4 (`+8.7%`) / 932.3 Mbps** | **KEEP** (`99.6%` 1GbE bidir + 100% Cluster-1 isolation) |

**SDR104 microSD (`mmcblk0`) Queue Ablation (`A-B-A` Verified Against Flash GC):**
* Cold 43 MB `resnet_v1_50.hef` read (caches dropped): `mq-deadline / ra=128K` = `556.29 ms` (`77.24 MB/s`) → **`none / rq_affinity=2 / add_random=0 / ra=512K (LAST)` = `533.47 ms` (`80.55 MB/s`, `+4.3%`)**.
* `fio` 4K randwrite A-B-A (`32 MiB`, `O_DIRECT`, `psync`): `none` Pass 1 = **`4.47 MB/s` (`1,090.4 IOPS`, `p99 1.171 ms`, `p99.9 4.620 ms`)** → `mq-deadline` Pass 2 = `3.18 MB/s` (`776.4 IOPS`, `p99 7.438 ms`, `p99.9 27.394 ms`) → `none` Pass 3 = **`3.78 MB/s` (`+18.9%` vs `mq-deadline`), `923.0 IOPS`, `p99 7.242 ms`, `p99.9 21.365 ms` (`-22.0%` post-GC)**.

---

## 4. Burst vs. Thermally-Stabilized Sustained Analysis & `Pigeoneer` Coexistence

### 4.1 `Pigeoneer` Telemetry-Coupled Batching Coexistence (`30 s` ON vs. `30 s` OFF)
Running remote `Mix-3 Nano` (`bs=8, inf=8, dma_map=1, taskset -c 1-3`) with `pigeoneer.service` active (`poll_interval=5s`, `host-os` + `net` + `npu` observers publishing over switched 1GbE LAN to `PigeonCoop`) vs. stopped:
* **`pigeoneer` ACTIVE:** **`158.95 FPS`** (`611.22 Mbps`), `p50 = 140.50 ms`, `p99 = 218.98 ms`, `p999 = 269.44 ms`, `0` inference errors, `0` MQTT relay timeouts/drops; `pigeoneer` consumed **`0.176 s` CPU in 30 s (`0.59%` of 1 hart = `0.07%` of 8 harts)** and `13.1 MiB` RAM.
* **`pigeoneer` STOPPED:** `160.93 FPS` (`624.69 Mbps`), `p50 = 139.24 ms`, `p99 = 217.13 ms`, `p999 = 292.07 ms`.
* **Upstream `CarrierPigeons` Finding (`npu_hailo.go`):** In `HailoRT 4.24.0`, `hailortcli` exposes `measure-power` (which returns `HAILO_UNSUPPORTED_OPCODE(48)` on `HM21LB1C2LAE`) and does **not** expose a `measure-temp` CLI subcommand (die `TS0`/`TS1` require C++ `Device::get_chip_temperature()`). `pigeoneer`'s `hailoProbeBackoff` safely backs off to 60 s without ever disrupting active VDevice sessions (`0` `HAILO_DEVICE_IN_USE` stalls to the inference server).

### 4.2 180-Second Thermally-Stabilized Continuous Remote Soak (`Mix-3 Nano bs=8`, `pigeoneer` ACTIVE)

| Metric Channel (`178 × 1 Hz` Telemetry Samples, `28,780` Total Frames) | Early Burst (`[1..30 s]`) | Thermally-Stabilized (`[60..180 s]`) | Full 180 s Assessment |
| :--- | ---: | ---: | :--- |
| **Aggregate Throughput (`yolov8n + resnet50 + scdepthv3`)** | **158.56 FPS** *(608.7 Mbps)* | **160.73 FPS** *(623.8 Mbps)* | **`+1.37%` steady-state FPS (ZERO thermal decay); `2.55×` `VF2:Hailo8L`** |
| **Latency (`p50` / `p95` / `p99` / `p999`)** | 140.8 / 205.4 / 226.4 / 306.2 ms | **139.5 / 203.3 / 220.8 / 286.0 ms** | `-2.5%` p99, `-6.6%` p999 after thermal stabilization |
| **Hailo-8L Die `TS0` / `TS1` (`Device::get_chip_temperature`)** | `24.16 °C` / `23.40 °C` start | **`25.07 °C` / `24.21 °C` end** *(max `25.43 / 24.47 °C`)* | **`78.6 °C` headroom below `104 °C` orange / `120 °C` red throttle** |
| **Firmware Throttle Level / NN Core Clock** | `-1` / `400.0 MHz` | **`-1` / `400.0 MHz`** | **`0` thermal or overcurrent throttle transitions across all 178 samples** |
| **SpacemiT K1 `cluster0` / `cluster1` Thermal** | `35.0 / 36.0 °C` start | **`38.0 / 38.0 °C` end** *(max `41.0 / 41.0 °C`)* | `~39 °C` headroom below SoC throttling |
| **Dual-Cluster PLIC IRQs (`hailo` / `end0` / `mmc0`)** | — | — | `hailo` `[101,884, 0..0]` (**100% CPU 0**), `end0` `[0..0, 9,219,951]` (**100% CPU 7**), `mmc0` `[0,0,0,0,300,0,0,0]` (**100% CPU 4**) |
| **`end0` Drops / Errors, PCIe AER & `pigeoneer` Overhead** | `0` / `0` / `0` | **`0` / `0` / `0`** | `9,631,180` RX pkts (`0` err/drop), `0` AER, `pigeoneer` `0.738 s` CPU (`0.41%` of 1 core), `7.3 MiB` RAM |

> [!IMPORTANT]
> **`swiotlb=65536` (`128 MiB`) Sizing Discovery (Post-Trim Root Telemetry):** Under root-level `debugfs` telemetry during the 60 s post-trim `Mix-3 Nano bs=8` soak (`3 × 10` pre-mapped `DmaMappedBuffer` slots), `io_tlb_used` held flat at **`34,952 / 65,536` slots (`68.3 MiB` = `53.3%` of the `128 MiB` pool, `min=max=34,952`)**. On SpacemiT K1's `2 GiB DMA32 + 6 GiB Normal` non-coherent RAM layout, a default Linux `64 MiB` `swiotlb` (`32,768` slots) would be **exhausted** by multi-model `bs=8` `DmaMappedBuffer` pools — making Orange Pi RV2's `swiotlb=65536` boot cmdline mandatory!

---

## 5. Phase 2 — RaceCar Trim, Cold-Reboot & Post-Trim Parity Proof

Executed via `sudo brakerrak --role blaisebox --tune hailo8l --media sd --hostname <host> --no-apt-update --noprogbar` using [blaisebox-rv2-hailo8l.sh](../../../../../src/deeptune/blaisebox-rv2-hailo8l.sh):
* **Package & Footprint Diff:** Installed packages dropped **`395` (with Phase 1 benchtools) / `342` (pre-run `slonik19`) → `327` (`-68` vs. benchtools, `-15` vs. pre-run: purged `postgresql-19*`, `lvm2`, `dmeventd`, `xfsprogs`, `nvme-cli`, `g++`, `gcc`, `binutils`, `fio`, `iperf3`, etc.)**; rootfs shrank **`1,545 MiB` / `977 MiB` → `952.2 MiB` (`998,445,056 B`)**; active timers **`4 → 1`** (`systemd-tmpfiles-clean.timer`); loaded kmods post-cold-boot **`7`** (`hailo_pci`, `motorcomm`, `sch_fq_codel`, `nf_tables`, `ip_tables`, `binfmt_misc`, `autofs4`); quiescent RAM **`340 MiB` used / `7,495 MiB` available** (`+3,382 MiB` vs. pre-run `4,113 MiB`); 10 s idle `perf stat` cycles **`-19.4%`** (`1,378.3M → 1,110.5M`) and L1-dcache misses **`-20.7%`** (`2.996M → 2.375M`).
* **Idempotency, Smoke Checks & Cold Reboot:** Pass 2 converged in `36 s`; standalone `apply` achieved **`15/15 [SKIP]`**; `--dry-run`, `verify`, `rollback --dry-run`, and live `rmmod`/`modprobe hailo_pci` + `blaisebox-rv2-hailo8l-tune.service` + `pigeoneer.service` restart all passed. Full cold reboot completed in **`14.601 s`** (`5.191 s` kernel + `9.409 s` userspace; `multi-user.target` in `5.841 s`) with **`0` failed units**, **`15/15 [SKIP]`**, `verify PASSED`, and **`7/7 [PASS]`** Day-1 ORT (`ORT-06_KERNEL_BUS_HEALTH = 0`, `cluster0/1` `32.7–33.0 °C` @ `1600.0 MHz`).
* **Post-Trim + Post-Cold-Boot Parity Suite (Zero Regression Confirmed):**
  * `VDevice::create()` (`15` iters): **`2.132 ms` mean (`p50 = 1.999 ms`, `min = 1.912 ms`, `6.67×` faster than untuned)**!
  * Burst remote `mobilenet_v2_1.0` (`6 s`, `bs=1, inf=1`): **`1,200` frames, `0` errors, `TTFF = 9.871 ms`, `p50 = 4.551 ms`** (`4.530 ms` in Phase 1).
  * Sustained remote `Mix-3 Nano` (`60 s`, `bs=8, inf=8, dma_map=1, taskset -c 1-3`, `pigeoneer` ACTIVE): **`9,457` total frames (`9,315` steady), `0` errors, `157.56 FPS` (`604.93 Mbps`), `p50 = 141.58 ms`, `p99 = 227.12 ms`, `p999 = 294.44 ms`, `TS0 max = 24.26 °C`, `swiotlb = 34,952 / 65,536 (53.3%)`, `0` drops, `0` AER**.
* **Golden Appliance Image Capture (`sudo brakerrak build-image --live-root --hostname blaisebox-rv2 --headroom-mib 512 --zstd-level 19`):** Captured directly from live `/dev/mmcblk0p1` (`946 MiB` used → `877 MiB` sysprepped rootfs across `224,574 / 489,984` 4K ext4 blocks, `15,398` files, `1,952 MiB` raw `zerofree`'d DOS/MBR image → **`226 MiB` `zstd -19` archive (`11.63%` ratio)**, `drewvlabs-blaisebox-rv2-hailo8l-debian-13-riscv64.img.zst`, `SHA-256: 0441d4d446d59a22fe23ef0472c46c158d200983bf2c8bc6bebdd9fa5706c343`), passing fail-closed hygiene audit (`[BRAKERRAK:AUDIT:OK]`), registered in [media.json](../../../../../src/images/blaisebox/rv2-hailo8l/media.json), and paired with `provenance.json`.

---

## 6. Portability Caveats & `HailoNPUKit` Parity Boundaries

1. **PCIe Bandwidth & Lane Caps (`VF2` Gen2 ×1 vs. `RV2` Gen2 ×2 vs. `Hailo-8` Gen3 ×4):** Orange Pi RV2 negotiates **`Gen2 ×2` (`8.0 Gb/s`, `~880–905 MB/s` usable duplex)** — doubling `VF2`'s `Gen2 ×1` (`4.0 Gb/s`) and unlocking `2.3×–3.6×` higher `HAILO8L` multi-context throughput, while remaining below `Hailo-8`'s full `Gen3 ×4` (`31.5 Gb/s`) ceiling on hosts like Milk-V Titan (`UR-DP1000`).
2. **`HAILO8L` vs. `HAILO8` vs. `HAILO10H` Compatibility:**
   * `HAILO8L` (`13 TOPS`, `HM21LB1C2LAE`) shares PCI ID `1e60:2864` with full `HAILO8` (`26 TOPS`) but **rejects `HAILO8`-compiled `.hef`s** with `HAILO_HEF_NOT_COMPATIBLE_WITH_DEVICE(93)`. Conversely, `HAILO8` executes both `hailo8` and `hailo8l` HEFs. Always compile/pull `hailo8l` HEFs for `BlaiseBox-RV2:Hailo8L`.
   * `Hailo-10H` enumerates under distinct PCI IDs (`1e60:45c4`/`1e60:45c5`), uses `hailo1x_pci` + HailoRT `5.x`, and targets on-NPU generative LLM/VLM workloads out of scope for `Hailo-8L`/`Hailo-8` CNN/vision/RF `.hef` workloads.
3. **`riscv64` Non-Coherent DMA, `Sv39` & RVV ABI Boundaries:**
   * Never raise `force_desc_page_size > 4096` on `Sv39` (`-EINVAL`).
   * Keep `swiotlb=65536` (`128 MiB`) on SpacemiT K1 whenever running multi-model `DmaMappedBuffer` batch pools (`bs >= 8`).
   * Always compile `libhailort` for `SpacemiT X60` with `-march=rv64gc_zba_zbb_zbc_zbs` (never `rv64gcv`) to avoid hardware `scause=6` `SIGBUS` on misaligned RVV `vse16.v` stores into packed HEF structs.
4. **Dual-M.2 Co-Resident NVMe Portability:** Although this run's test board had PCIe1 unpopulated (`sd-only`), `blaisebox-rv2-hailo8l.sh` and `blaisebox-rv2-hailo8l-tune.service` enforce zero-wipe PCIe class `0x010802` unbinding (`CONFIG_BLK_DEV_NVME=y`) so dual-M.2 RV2 boards carrying `sn7100`/`sn750`/`sn850x` payloads boot cleanly without mounting or mutating NVMe data.

---

## 7. Diagnostic Quick-Reference

| Check | Authoritative Command | Expected Tuned Output |
| :--- | :--- | :--- |
| Silicon Architecture | `HAILORT_LOGGER_PATH=NONE hailortcli fw-control identify \| grep "Device Architecture"` | `Device Architecture: HAILO8L` (`HM21LB1C2LAE`) |
| Full Convergence Audit | `sudo bash /usr/local/share/brakerrak/engine/src/deeptune/blaisebox-rv2-hailo8l.sh verify` | `BlaiseBox-RV2:Hailo8L verification PASSED` |
| PCIe D0, MRRS, ASPM & AER | `sudo lspci -vv -s 0002:01:00.0 \| grep -E "LnkSta:\|LnkCtl:\|MaxReadReq\|Status: D\|UESta:\|CESta:"` | `5GT/s x2`, `ASPM Disabled`, `MaxReadReq 4096 bytes`, `Status: D0`, all AER `-` |
| Dual-Cluster IRQ Split | `grep -E "hailo\|end0\|mmc0" /proc/interrupts` | `hailo` → `CPU 0`, `mmc0` → `CPU 4`, `end0` → `CPU 7` (`RPS=70`, `GRO=off`) |
| `swiotlb` Headroom | `sudo cat /sys/kernel/debug/swiotlb/io_tlb_{used,nslabs}` | `~35k / 65536` (`53%`) under Mix-3 Nano `bs=8` `DmaMappedBuffer` |
| SDR104 microSD Queue | `cat /sys/block/mmcblk0/queue/{scheduler,rq_affinity,add_random,read_ahead_kb}` | `[none]`, `2`, `0`, `512` (`read_ahead_kb` strictly LAST) |

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
