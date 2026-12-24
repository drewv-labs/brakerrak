<div align="center">

# BlaiseBox-VF2:Hailo8L

*Hyper-Tuned StarFive VisionFive 2 (JH7110) + Hailo-8L M.2 NPU Edge AI Inference Build*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BlaiseBox-VF2:Hailo8L`** as a low-power, ultra-cool RISC-V edge AI inference node built around the **[StarFive VisionFive 2 v1.3B](https://www.starfivetech.com/en/site/boards)** (`StarFive JH7110`, 4× 2-Wide In-Order `SiFive U74-MC` harts @ `1.5 GHz`, `8GB` LPDDR4) running off microSD and paired with an onboard M.2 B+M Key **Hailo-8L (`13 TOPS` INT8, `HM21LB1C2LAE`)** neural processing unit.

Within the `BrakerRak` Build Editions taxonomy, **`BlaiseBox`** is the dedicated edge AI node role (PostgreSQL, Mosquitto, and NFS-Ganesha cleanly disabled) and **`Hailo8L`** is the discrete Hailo-8L (`1e60:2864`, `Device Architecture: HAILO8L`) accelerator edition. Unlike full Hailo-8 (`26 TOPS`, where most edge models fit in 1 on-chip context), **every standard Model Zoo `.hef` compiled for `HAILO8L` spans 2 to 5 contexts (`187 MB` across 9 reference models)**. Over VisionFive 2's **PCIe Gen2 ×1 (`4.0 Gb/s`)** M.2 link, untuned `batch_size=1` execution thrashes PCIe weight reloads on every single frame—even during single-model inference.

`BlaiseBox-VF2:Hailo8L` aligns every layer from PCIe bus transactions to multi-context asymmetric batch scheduling:
* **PCIe Gen2 ×1 Bus, `HAILO8L` Validation & Driver Unlock:** Verifies `Device Architecture: HAILO8L` (rejecting full `HAILO8` and `HAILO10H` despite shared `1e60:2864` PCI IDs), holds PCIe `D0` (`no_power_mode=Y`, slashing `VDevice::create()` open latency **`7.74×`** from `13.65 ms → 1.76 ms`), silences `dmesg` info spam (`o_dbg=3`), locks native `Sv39` 4 KB userspace vDMA (`force_allocation_from_driver=0`, `force_desc_page_size=0`), and raises endpoint `MaxReadReq` (`MRRS`) `512 B → 4096 B` (`0` AER errors).
* **Multi-Context Batch Amortization & Asymmetric Pipelines:** Amortizing 2–5 context reloads across `batch_size = 4..16` with Little's Law-matched `inflight = batch_size` and pre-pinned `DmaMappedBuffer` pools (`-10.6%` kernel sys CPU, `-7.4%` instructions) unlocks up to **`8.73×`** single-model speedup (`resnet_v1_50` `19.1 → 166.7 FPS`), **`7.18×`** on `arcface_mobilefacenet` (`158.2 → 1,136.0 FPS`), **`3.71×`** on Mix-3 Nano Asymmetric (`80.20 FPS`), and **`4.49×`** on remote Cascade-2 Asymmetric (`389.13 FPS` = `57.2` face-det + `331.9` Re-ID FPS).
* **3-Way SiFive PLIC IRQ Isolation:** Steers `eth0` (`PLIC IRQ 15–17`) → **`CPU 3`** and `dw-mci` microSD (`PLIC IRQ 65, 73`) → **`CPU 2`**, leaving **`CPU 0`** solely for Hailo-8L PCIe1 MSI completions and **`CPU 1`** clean for inference dispatch and host NMS—cutting `yolov5n_seg` p99 under simultaneous SD + NIC contention storms by **`-89.0%` (`9.10×`: `4,769 ms → 524 ms`)** at identical `batch=1`.
* **In-Order `U74`-Optimal `starfive-dwmac` 1GbE Stack:** Pairs `1024/1024` hardware rings, `99 µs` RX / `500 µs` TX coalescing, `RPS=0 / XPS=0`, and L2-aware `2 MiB` CUBIC TCP buffers, cutting LAN ping RTT **`-29.7%`** (`-44.4%` max, `-34.3%` jitter) and sustaining **`804 Mbps` (`207 FPS`)** symmetric / **`662 Mbps` (`389 FPS`)** asymmetric wire-fed cascades with **`0` GMAC overflows**.
* **"Race Car" Footprint & microSD Flash Guard:** Enforces Linux `6.12`-safe `mmcblk1` queue ordering (`scheduler=none`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=512` strictly LAST; `-42.4%` 4K write p99.9), `ext4 noatime,nodiratime,commit=60`, `8M/32M` dirty writeback, `32M` `journald`, global `HAILORT_LOGGER_PATH=NONE`, and trims to **`655 MiB` rootfs (`540 MiB` sysprepped), `330` packages, `1` loaded kmod (`hailo_pci`), `9` running services, and a `219 MiB` `zstd -19` golden microSD image (`drewvlabs-blaisebox-vf2-hailo8l-debian-13-riscv64.img.zst`)**.

*For the complete experimental methodology, single-model batch curves, ablation matrices, and root-cause postmortems, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe Gen2 ×1 & 3-Way PLIC IRQ Topology

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | StarFive VisionFive 2 v1.3B (`StarFive JH7110`) | OpenSBI + U-Boot SPI flash boot, headless Debian 13.8 (`trixie`), `multi-user.target` |
| **CPU Complex** | 4× `SiFive U74-MC` @ `1.5 GHz` (locked `performance`) | 2-Wide In-Order, `Sv39` MMU, `rv64imafdc_zicntr_zicsr_zifencei_zihpm_zca_zcd_zba_zbb` |
| **Cache Hierarchy** | `32 KB L1I + 32 KB L1D` per hart / `2 MB` Shared L2 (`CCACHE`) | Shared L2 + SBI PMU (`cycles`, `instructions`, `context-switches`, `cpu-migrations`) |
| **System Memory** | `8 GB` LPDDR4 (`7,890 MiB` usable, `1.5 GiB` CMA) | `277 MiB` quiescent post-boot footprint (`0` swap) |
| **OS & Model Storage** | `128 GB` microSD (`mmcblk1`, `DW MMC` 50 MHz HS 4-bit) | `25 MB/s` bus cap; `mmcblk1p4` `ext4` (`noatime,nodiratime,commit=60`, `sched=none`, `ra=512 KiB`) |
| **AI Accelerator (PCIe1)** | **Hailo-8L M.2 B+M Key (`1e60:2864`, `HAILO8L`, 13 TOPS INT8)** | `0001:01:00.0` behind PLDA XpressRich-AXI (`0001:00:00.0`), Gen2 ×1 (`5.0 GT/s`, `MaxPayload 128 B`, **`MaxReadReq 4096 B`**), Part `HM21LB1C2LAE`, FW & HailoRT `4.24.0`, NN Core `400 MHz` |
| **USB 3.0 Controller (PCIe0)** | VIA `VL805` xHCI (`0000:01:00.0`, Gen2 ×1) | Independent root complex from Hailo-8L |
| **Primary Network (`eth0`)** | `starfive-dwmac` (`stmmac` + `Motorcomm YT8531` GbE PHY) | `1000Mb/s` Full Duplex (`NetworkManager`), `1024/1024` rings, `rx-usecs=99` / `tx-usecs=500`, `RPS=0`, `PLIC IRQ 15–17 → CPU 3` |
| **Hardware Telemetry** | `sfctemp` (`hwmon0`) + Hailo-8L dual die `TS0`/`TS1` | `JH7110` die `33.4–34.3 °C` & Hailo-8L `TS0/TS1` **`20.9–22.2 °C`** across continuous 60 s soak |

### 4-Hart Core Partitioning & 3-Way PLIC IRQ Map

| SiFive U74 Hart | Dedicated Subsystem Role | Pinned IRQ / Affinity Mechanism |
| :--- | :--- | :--- |
| **`CPU 0`** | **Hailo-8L PCIe1 MSI Completions** | PLDA `9c0000000.pcie` PCI-MSI parent funnel (isolated from NIC & SD IRQs) |
| **`CPU 1`** | **Primary Inference Dispatch & Host NMS** | Inference process (`taskset -c 1,2`); zero hardware IRQ preemption |
| **`CPU 2`** | **microSD (`dw-mci`) Interrupts + Secondary Compute** | `/proc/irq/{65,73}/smp_affinity_list = 2` (`rq_affinity=2` local completions) |
| **`CPU 3`** | **1GbE `eth0` Hardirq + NAPI Softirq** | `/proc/irq/{15,16,17}/smp_affinity_list = 3` (`RPS=0`, `XPS=0` for L2 locality) |

---

## 3. Hailo-8L Mixed-Pipeline Design Rules

Because every Hailo-8L model is multi-context (`2–5` contexts) behind VF2's PCIe Gen2 ×1 bus, application pipelines should follow five empirically validated rules:
1. **Prefer `yolov8n` (3-ctx, 12 MB) over `yolov8s` (4-ctx, 22 MB) for Real-Time Detection:** Unlike Hailo-8 (where both tie at `~68 FPS`), on Hailo-8L `yolov8n` runs **`2.26×` faster** at `bs=1` (`38.5 vs. 17.1 FPS`) and **`2.14×` faster** at `bs=8` (`59.5 vs. 27.9 FPS`), lifting Mix-3 remote throughput from `45.8` → **`62.8 FPS`**.
2. **Use `HAILO_SCHEDULING_ALGORITHM_ROUND_ROBIN` with `batch_size = 4..8` (or Asymmetric `4/16/8`, `8/16/8`, `4/16`):** Single-model `bs=1` wastes most wall time reloading 2–5 contexts across Gen2 ×1 (`resnet_v1_50` scales **`8.73×`** from `bs=1 → bs=16`). Cap heavy 9-context pairs (`yolov8m + yolov8s_pose`) at **`bs=4..8`** where Hailo-8L hits its 13-TOPS compute knee.
3. **Enforce Little's Law (`inflight = batch_size`):** Setting `inflight = 2 × batch_size` doubles queueing latency (`319 ms → 640 ms` at `bs=4`, `519 ms → 1,040 ms` at `bs=8`) with zero throughput gain.
4. **Pre-Map Reusable Tensor Pools with `DmaMappedBuffer`:** Eliminates per-frame `Sv39` non-coherent DMA mapping churn (`-10.6%` kernel `sys` CPU, `-7.4%` instructions).
5. **Keep `HAILO_POWER_MODE_PERFORMANCE` & Stage `.hef`s in `tmpfs`:** `ultra_performance` yields `0.0%` speedup (`400 MHz` NN clock in both modes), and staging the `187 MB` multi-context HEF set in `tmpfs` avoids `2.0 s` microSD cold loads (`43 MB` `resnet_v1_50.hef`).

---

## 4. Reference Telemetry & Benchmarks (`2026-12-23` Characterization Log)

> **Testbed & Methodology Note:** All local single-model and mixed-pipeline benchmarks ran directly on bare-metal `StarFive VisionFive 2 v1.3B` (`Linux 6.12.5-starfive riscv64`, `8GB` LPDDR4, `128GB` microSD, `Hailo-8L` `HM21LB1C2LAE` FW/HailoRT `4.24.0`). All remote wire-fed inference, contention storm, and 60-second soak benchmarks were driven over switched 1GbE from an x86_64 `MuleBox` load generator (`Intel Core i9-9900K` 8C/16T, `32GB` DDR4, `2.5GbE` NIC).

### A. Single-Model Hailo-8L Batch Scaling (`hailortcli run`, `MRRS=4096 B`, `performance`, Model Zoo v2.14.0 `hailo8l`)

| Model (`.hef`, Contexts) | `bs=1` Stream FPS | `bs=4` Stream FPS | `bs=8` Stream FPS | `bs=16` Stream FPS | Speedup (`bs=1 → best`) | Primary Bottleneck |
| :--- | ---: | ---: | ---: | ---: | ---: | :--- |
| `arcface_mobilefacenet` *(6.2 MB, 2-ctx)* | 158.21 | 507.87 | 811.35 | **1,136.00** | **`7.18×`** | 2-ctx Gen2 ×1 switch amortization |
| `resnet_v1_50` *(43.0 MB, 3-ctx)* | 19.09 | 65.47 | 109.11 | **166.65** | **`8.73×`** | 43 MB 3-ctx Gen2 ×1 weight reload |
| `scrfd_2.5g` *(5.6 MB, 2-ctx)* | 83.56 | 108.76 | 114.47 | **115.71** | **`1.38×`** | 2-ctx + 1.23 MB H2D |
| `yolov8n` *(12.0 MB, 3-ctx)* | 38.42 | 55.53 | **59.50** | 59.49 *(63.86 HW)* | **`1.55×`** | U74 host-NMS ceiling at `bs=8` |
| `scdepthv3` *(31.0 MB, 3-ctx)* | 20.08 | 41.66 | 51.57 | **55.03** | **`2.74×`** | 31 MB 3-ctx reload → compute knee |
| `yolov5n_seg` *(8.6 MB, 2-ctx, 7.95 MB/f)* | 24.04 | 27.21 | **27.93** *(28.94 HW)* | 27.93 | **`1.16×`** | PCIe Gen2 ×1 D2H (`230 MB/s`) |
| `yolov8s` *(22.0 MB, 4-ctx)* | 17.10 | 25.43 | **27.85** | 26.89 | **`1.63×`** | 4-ctx reload → 13-TOPS compute |
| `yolov8s_pose` *(22.0 MB, 4-ctx)* | 17.71 | 25.77 | **27.75** | 27.75 | **`1.57×`** | 4-ctx + `2.63 MB/f` duplex DMA |
| `yolov8m` *(38.0 MB, 5-ctx)* | 9.42 | 13.86 | 15.65 | **15.84** | **`1.68×`** | 5-ctx Gen2 ×1 + 13-TOPS compute |

### B. Local Mixed-Pipeline Scaling (`VDevice` Round-Robin, `DmaMappedBuffer`, `MRRS=4096 B`)

| Concurrent Pipeline | Untuned (`bs=1, inf=2`) | Balanced (`bs=4, inf=4`) | High-Throughput (`bs=8, inf=8`) | Max-Batch / Asymmetric |
| :--- | :--- | :--- | :--- | :--- |
| **Mix-3 Nano** *(yolov8n + resnet50 + scdepthv3)* | 21.60 FPS *(p50 276.4 ms)* | **50.40 FPS (`2.33×`)** *(p50 237.8 ms [-14.0%])* | **63.70 FPS (`2.95×`)** *(p50 372.0 ms)* | **75.20 FPS (`3.48×`)** *(bs=16)* · **80.20 FPS (`3.71×`)** *(asym 8/16/8)* |
| **Mix-3** *(yolov8s + resnet50 + scdepthv3)* | 17.50 FPS *(p50 340.8 ms)* | **37.20 FPS (`2.13×`)** *(p50 319.3 ms [-6.3%])* | **46.00 FPS (`2.63×`)** *(p50 518.8 ms)* | **52.70 FPS (`3.01×`)** *(bs=16)* · **67.20 FPS (`3.84×`)** *(asym 4/16/8)* |
| **Mix-4** *(+ yolov5n_seg)* | 18.80 FPS *(p50 422.5 ms)* | **35.00 FPS (`1.86×`)** *(p50 456.2 ms)* | **40.90 FPS (`2.18×`)** *(92.8 MB/s DMA)* | **57.60 FPS (`3.06×`)** *(asym 4/16/4/8)* |
| **Mix-2 Heavy** *(yolov8m + yolov8s_pose)* | 12.20 FPS *(p50 325.8 ms)* | **19.20 FPS (`1.57×`)** | **20.80 FPS (`1.70×`)** *(compute knee)* | — |
| **Cascade-2** *(scrfd_2.5g + arcface)* | 86.70 FPS *(p50 45.8 ms)* | **167.20 FPS (`1.93×`)** *(p50 47.6 ms)* | **196.00 FPS (`2.26×`)** | **218.60 FPS (`2.52×`)** *(bs=16)* · **372.10 FPS (`4.29×`)** *(asym 4/16)* |

### C. Remote Wire-Fed Inference, Contention Storm & 60s Thermal Soak (`MuleBox → VF2` over 1GbE)

| Scenario (Raw Frame Wire Ingress, 15 s steady-state / 60 s Soak) | Aggregate FPS | Wire TX | Latency (`p50` / `p99`) | Verified Delta vs. Untuned |
| :--- | ---: | ---: | :--- | :--- |
| **Untuned Mix-4 Uncontended (`bs=1`)** | 18.60 | 12.69 MB/s | 429.1 ms / 437.9–440.5 ms *(σ 3.1–3.4 ms)* | Baseline |
| **Untuned Mix-4 Storm (`bs=1` + SD `fio` + `iperf3`)** | 15.40 | 9.97 MB/s | `yolov5n_seg`: **4,769.0 ms p99** *(2.93 FPS)* | Severe CPU 0 IRQ collision collapse |
| **Tuned OS/IRQ Parity Storm (`bs=1` + SD `fio` + `iperf3`)** | **15.73** | 10.96 MB/s | `yolov5n_seg`: **524.2 ms p99** *(4.07 FPS)* | **`-89.0%` (`9.10×`) p99 drop from pure OS/IRQ isolation** |
| **Full-Stack Mix-4 Uncontended (`bs=4, inf=4`)** | **34.13** | **23.23 MB/s** | 467.9 ms / 475.7–478.3 ms *(σ 3.1–4.3 ms)* | **`1.83×` FPS, `0` errors** |
| **Full-Stack Mix-4 Storm (`bs=4, inf=4` + `fio` + `iperf3`)** | **29.40** | **19.93 MB/s** | `yolov5n_seg`: **1,706.7 ms p99** *(7.20 FPS)* | **`1.91×` storm FPS (`2.00×` TX), `2.46×` seg FPS, `0` errors** |
| **Full-Stack Mix-4 Asymmetric (`4/16/4/8`)** | **55.73** | **23.79 MB/s** | 569.8 ms / 579.2–584.7 ms | **`3.00×` wire-fed Mix-4 FPS, `0` errors** |
| **Tuned Mix-3 Nano Remote (`bs=8, inf=8`, 60 s Soak)** | **62.80** | **32.44 MB/s** | **381.3 ms / 393.9–406.0 ms** *(σ 3.4–8.8 ms)* | **`3,768` frames, `0` errors, `TS0 max 22.19 °C`, `0` GMAC overflows** |
| **Tuned Cascade-2 Remote (`bs=8` / Asym `4/16`)** | **207.00 / 389.13** | **95.89 / 78.95 MB/s** | `49.2–53.3 ms` p50 *(asym)* | **`804 Mbps` (`85.5%` 1GbE) / `4.49×` FPS (`57.2` det + `331.9` Re-ID), `0` overflows** |

---

## 5. Installation & Reproducibility

```bash
# Option A: Flash the 219 MiB race-car golden microSD image directly
brakerrak flash vf2-hailo8l sd <disk> --from-staging --ssh-key auto

# Option B: Converge an existing StarFive VisionFive 2 Debian node with seated Hailo-8L M.2 NPU
#           (RVDK Day-0 JH7110 BSP + RVDK --tune ai + RVDK mods/hailo + BlaiseBox-VF2:Hailo8L Race-Car DeepTune)
sudo brakerrak --role blaisebox --tune hailo8l --media sd --hostname blaisebox-vf2

# Verify Pass-2 idempotency (100% [SKIP]) and inspect live hardware state
sudo brakerrak --role blaisebox --tune hailo8l --media sd --hostname blaisebox-vf2 --no-apt-update
sudo brakerrak deeptune --role blaisebox --tune hailo8l --status

# Capture Day-1 Operational Readiness Test (ORT) & CTD provenance snapshot
sudo brakerrak ort --stage day1-post-forge
```

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BlaiseBox-VF2:Hailo8L Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="blaisebox"
TARGET_HOSTNAME="blaisebox-vf2"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="sd"
ADMIN_USER="user"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="ai:hailo"
BRAKERRAK_EDITION="hailo8l"
PIGEON_ROLE="pigeoneer"

# Edge AI Node Profile (Data Broker Services Disabled)
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="false"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="false"
```

#### 2. `/etc/modprobe.d/95-blaisebox-vf2-hailo8l.conf`
```conf
# DREW-V Labs // BlaiseBox-VF2:Hailo8L Kernel Driver Tuning
# - no_power_mode=Y: disables PCIe D0->D3 sleep (cuts VDevice open 13.65ms -> 1.76ms)
# - o_dbg=3: errors only (prevents dmesg spam on bursty inference sessions)
# - force_allocation_from_driver=0 & force_desc_page_size=0: native Sv39 4KB userspace vDMA
options hailo_pci no_power_mode=Y o_dbg=3 force_allocation_from_driver=0 force_desc_page_size=0
```

#### 3. `/etc/sysctl.d/96-blaisebox-vf2-hailo8l.conf`
```ini
# DREW-V Labs // BlaiseBox-VF2:Hailo8L Kernel VM & Network Tuning
# Target: StarFive VisionFive 2 (JH7110 4x U74 @ 1.5GHz, 2MB L2, SD + Hailo-8L PCIe Gen2 x1)
vm.dirty_background_bytes = 8388608
vm.dirty_bytes = 33554432
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1

net.core.rmem_max = 2097152
net.core.wmem_max = 2097152
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 131072 2097152
net.ipv4.tcp_wmem = 4096 65536 2097152
net.ipv4.tcp_limit_output_bytes = 1048576
net.ipv4.tcp_slow_start_after_idle = 0
net.core.netdev_budget = 600
net.core.netdev_max_backlog = 4096
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
```

#### 4. `/etc/udev/rules.d/61-blaisebox-vf2-sd-tune.rules`
```udev
# DREW-V Labs // BlaiseBox-VF2:Hailo8L microSD Queue Tuning
# Order matters on Linux 6.12+: add_random resets read_ahead_kb via queue_limits_commit_update, so read_ahead_kb is last.
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
