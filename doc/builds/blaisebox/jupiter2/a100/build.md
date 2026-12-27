<div align="center">

# BlaiseBox-Jupiter2:A100

*Hyper-Tuned Milk-V Jupiter 2 (SpacemiT K3) 8× A100 + 3 MiB TCM Edge AI Inference Build*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BlaiseBox-Jupiter2:A100`** as a self-contained, heterogeneous RISC-V edge AI appliance built around the **[Milk-V Jupiter 2](https://milkv.io/jupiter2)** (`SpacemiT K3 Pico-ITX`, 16 harts: **8× `X100` @ `2.15 GHz`** + **8× `A100` @ `1.80 GHz`** with `1024-bit` RVV 1.0 + `IME2` matrix extensions + **`3 MiB` on-die TCM SRAM**, `32 GB` LPDDR5) running headless **Ubuntu 26.04.1 LTS (`resolute`, `Linux 6.18.3-9-spacemit-generic`)** strictly from onboard **128 GB 4Kn UFS** with zero M.2 or discrete PCIe accelerator payloads.

Within the `BrakerRak` Build Editions taxonomy, **`BlaiseBox`** is the dedicated edge AI inference persona (PostgreSQL, Mosquitto, and NFS-Ganesha cleanly disabled) and **`A100`** (`--tune native` or `--tune a100`) is the native SpacemiT K3 A100 accelerator edition. Unlike single-accelerator PCIe builds, SpacemiT K3 exposes **four physically distinct 4-hart clusters** (two `4 MiB`-L2 `X100` host clusters and two `1 MiB`-L2 `A100` AI clusters backed by four `768 KiB` TCM SRAM banks) over a unified 32 GB LPDDR5 memory fabric — unlocking simultaneous, zero-interference **mixed Vision + ViT + LLM** pipelines on a single board.

`BlaiseBox-Jupiter2:A100` aligns every layer from kernel THP policy to TCM bank allocation:
* **Upgraded Dec-2026 SpacemiT A100 Runtime Stack (`/opt/spacemit-a100`):** Replaces Ubuntu PPA `spacemit-onnxruntime 2.0.3` and deadlocking `llama.cpp-tools-spacemit 0.1.1` with upstream **`spine-runtime 0.7.6`**, **`spacemit-ort 2.1.0-a4`** (including **`epc_cli`** AOT TileCompiler + `epc_model_runner`), and **`spacemit-llama.cpp 0.2.8`** — delivering **`+18%` to `+67%`** higher vision/ViT throughput, **`563.4 FPS`** MobileNetV2 / **`225.7 FPS`** ResNet50-INT8 / **`134.9 FPS`** YOLOv8n-INT8 (`640×640`) via EPC AOT at `20–38 MiB` RSS, and **`410.45 tok/s`** prompt / **`48.81 tok/s`** decode on `Qwen2.5-0.5B Q4_K_M`.
* **Dual-Optimum THP Policy (`always` + `PR_SET_THP_DISABLE`):** Empirically resolved opposing Transparent HugePages behavior between ONNX vision models and LLMs — kernel-wide **`transparent_hugepage=always` (`defrag=never`)** speeds up all 6 ONNX vision & ViT models by **`+2.5%..+5.7%`**, while **`/usr/local/bin/blaisebox-nothp-exec`** wraps all `spacemit-llama-*` binaries with `prctl(PR_SET_THP_DISABLE, 1)` + `SPACEMIT_MEM_BACKEND=POSIX` to simultaneously capture **`+3.7%`** LLM prefill (`184.29 tok/s` pp512 / `20.72 tok/s` tg128 on `Qwen2.5-1.5B`) on the same kernel.
* **Multi-UID TCM `/dev/shm` Guard & Reaper:** Eliminates Ubuntu 26.04's `fs.protected_regular=2` `EACCES` trap on `/dev/shm/tcm_sync_standalone` (which silently degraded cross-UID `root`/service A100 inference by **`2.90×`**) and ships **`blaisebox-tcm-reaper`** to release leaked `/dev/tcm` locks from crashed PIDs and prune dead `spert-arbiter` files.
* **Quad-Cluster IRQ & TCM-Bank Isolation:** Confines 100% of `end0` 1GbE (`IRQ -> CPU 1`, `RPS=0x0005` on `CPUs 0,2`) and 4Kn UFS (`ufshcd IRQ -> CPU 3`) interrupts inside **Cluster 0 (`CPUs 0–3`)** on safe `2×2` channels (`rx-usecs=15`, `EEE=off`, `mq+fq`, `BBR`, `8 MiB` TCP -> `0.131 ms` RTT, **`1,855.6 Mbps`** full-duplex wire rate, `0` drops). Leaves **Cluster 1 (`4–7`)** IRQ-free for host TCP/preprocess, **Cluster 2 (`8–11`, TCM `0–3`)** dedicated to twin 2-core Vision banks (`8,9` + `10,11`), and **Cluster 3 (`12–15`, TCM `4–7`)** dedicated to live LLM decode — raising concurrent wire-fed Vision FPS **`+59.2%`** (`51.43 -> 81.87 FPS`), slashing ResNet50 p99 latency **`5.33×`** (`96.77 -> 18.16 ms`), slashing YOLOv8n p99 **`2.94×`** (`119.97 -> 40.86 ms`), and *increasing* live LLM decode **`+5.1%`** (`26.51 -> 27.87 tok/s`) on half the cores.
* **"Race Car" 4Kn UFS Footprint:** Purges `~700 MB` of dead non-K3 vendor firmware, desktop/cloud bloat, and broken PPA packages (`662 -> 500` packages, `3.2 GB -> 1.1 GB` rootfs, `9` loaded kmods, `11–12` running services), slashes userspace boot **`5.70×`** (`29.35 s -> 5.15 s`, `14.22 s` total), cuts quiescent idle PMU cycles **`-34.1%`** and L1d misses **`-47.6%`**, passes **`7/7 [PASS]`** Day-1 ORT (`0` bus errors), and compresses to a **`281 MiB`** audited 4Kn UEFI golden image.

*For the full experimental ablation matrices, hardware PMU proofs, `stmmac` `4×4` wedge postmortem, and RISC-V-to-RISC-V `BabbageBox-Titan` training/quantization pipeline, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, Quad-Cluster & TCM Bank Topology

| Subsystem | Specification | Tuned Configuration |
| :--- | :--- | :--- |
| **Board / SoC** | Milk-V Jupiter 2 (`SpacemiT K3 Pico-ITX`) | SPI NOR OpenSBI + EDK2 UEFI + GRUB2 (`timeout=1`, Plymouth stripped), Ubuntu 26.04.1 LTS (`Linux 6.18.3-9-spacemit-generic`) |
| **Host CPU (Clusters 0–1)** | **8× `SpacemiT X100`** (`CPUs 0–7`, `2× 4 MiB` L2) | Locked `2.15 GHz` `performance`; RVA23 + RVV 1.0 + Hypervisor `h` |
| **AI Complex (Clusters 2–3)** | **8× `SpacemiT A100`** (`CPUs 8–15`, `2× 1 MiB` L2) | Locked `1.80 GHz` `performance`; `1024-bit` RVV 1.0 (`vlen=128`) + `IME2` (`xsmtvdot`) |
| **On-Die TCM SRAM** | **`3 MiB` (`/dev/tcm`, `8 × 384 KiB` blocks)** | `spacemit-tcm 3.0.0` (`backend=v2`, `fake=no`); 4 dedicated `768 KiB` banks paired 1:2 per A100 core pair |
| **System Memory** | `32 GB` LPDDR5 (`32,856,000 kB` usable, `512 MiB` CMA) | `THP=always` + `defrag=never`, `vm.nr_hugepages=0`, `fs.protected_regular=0`, `blaisebox-nothp-exec` for LLMs |
| **OS & Model Storage** | `128 GB` onboard **4Kn UFS** (`/dev/sda`, `HS_GEAR3` 2-lane) | `4096/4096 B` LBA, `scheduler=none`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=512` (LAST), `power/control=on`, `ext4 noatime,nodiratime,commit=60` |
| **Primary Network (`end0`)** | Synopsys DWMAC4/5 1GbE (`dwmac-spacemit-ethqos`) | Safe **`2×2` channels**, `GRO=on`, `EEE=off`, `rx-usecs=15–16`, `mq+fq`, `BBR`, `8 MiB` TCP, `IRQ -> CPU 1`, `RPS=0x0005` (`CPUs 0,2`) |
| **Secondary Network (`enP2p1s0`)** | Realtek `r8127` 10GbE SFP+ (PCIe) | Driver & `linux-firmware-realtek` preserved (`0` idle IRQs when link down) |
| **Thermal Envelope** | Active SOM PWM Fan (`~1,750 RPM`) | **`28–32 °C`** quiescent idle · **`43.0 °C` peak** across 60s full-load mixed Vision + LLM + UFS/1GbE storm (`0` throttling) |

### 16-Hart Quad-Cluster Partitioning & IRQ Map

| Cluster | Harts & Cache / SRAM | Dedicated Workload Role | Verified 60s Storm IRQ Count (`end0` / `ufshcd`) |
| :--- | :--- | :--- | :--- |
| **Cluster 0** | `X100` `CPUs 0–3` (`4 MiB` L2) | OS Housekeeping + `CPU 1`: `end0` Hardirq + `CPUs 0,2`: `end0` RPS (`0x0005`) + `CPU 3`: `ufshcd` Hardirq | **`1,292,887` / `764,299`** (100% absorbed) |
| **Cluster 1** | `X100` `CPUs 4–7` (`4 MiB` L2) | Zero-IRQ Host TCP Framing, RGB Normalization, Async Orchestration, Optional X100 Offload | **`0` / `0`** |
| **Cluster 2** | `A100` `CPUs 8–11` (`1 MiB` L2 + `1.5 MiB` TCM `0–3`) | Real-Time Vision Pipelines (`8,9` Bank 0: `YOLOv8n.q`; `10,11` Bank 1: `ResNet50.q`) | **`0` / `0`** |
| **Cluster 3** | `A100` `CPUs 12–15` (`1 MiB` L2 + `1.5 MiB` TCM `4–7`) | Local LLM / SLM Server (`Qwen2.5-0.5B/1.5B` via `SPACEMIT_PERFER_CORE_ID=12,13,14,15` + `blaisebox-nothp-exec`) or 2nd Vision Pair | **`0` / `0`** |

---

## 3. High-Level Performance Benchmarks

### 3.1 Single-Model Peak Throughput (8× A100 vs. X100 & Stock PPA)

| Workload | Precision | X100 CPU | Stock PPA (`2.0.3` / `0.1.1`) | **BlaiseBox-Jupiter2:A100 Tuned** | Runtime Path | Gain vs. Stock PPA |
| :--- | :--- | ---: | ---: | ---: | :--- | :--- |
| **MobileNetV2** (`224²`) | FP16 | `126.9 FPS` (`7.88 ms`) | `348.4 FPS` (`2.87 ms`) | **`563.4 FPS` (`1.775 ms`)** | `epc_cli` AOT + `THP=always` | **`+61.7%`** (`4.44×` X100) |
| **ResNet50** (`224²`) | INT8 | `51.8 FPS` (`19.31 ms`) | `190.8 FPS` (`5.24 ms`) | **`225.7 FPS` (`4.431 ms`)** | `epc_cli` AOT + `THP=always` | **`+18.3%`** (`4.36×` X100) |
| **ResNet50** (`224²`) | FP16 | `12.2 FPS` (`81.89 ms`) | `58.6 FPS` (`17.06 ms`) | **`92.2 FPS` (`10.84 ms`)** | Eager EP `2.1.0-a4` + `THP=always` | **`+57.4%`** (`7.55×` X100) |
| **EfficientNet-B0** (`224²`) | FP16 | `61.7 FPS` (`16.21 ms`) | `102.4 FPS` (`9.77 ms`) | **`170.9 FPS` (`5.85 ms`)** | Eager EP `2.1.0-a4` + `THP=always` | **`+67.0%`** (`2.77×` X100) |
| **YOLOv8n** (`640²`) | INT8 | `33.1 FPS` (`30.23 ms`) | `103.0 FPS` (`9.71 ms`) | **`134.9 FPS` (`7.414 ms`)** | `epc_cli` AOT + `THP=always` | **`+31.0%`** (`4.08×` X100) |
| **ViT-B/16** (`224²`) | INT8 | `9.9 FPS` (`101.35 ms`) | `40.6 FPS` (`24.66 ms`) | **`57.3 FPS` (`17.44 ms`)** | Eager EP `2.1.0-a4` + `THP=always` | **`+41.3%`** (`5.81×` X100) |
| **Qwen2.5-0.5B** (`pp512` / `tg128`) | `Q4_K_M` | — | Deadlocks (`0.1.1`) | **`410.45 / 48.81 tok/s`** | `llama.cpp 0.2.8` + `nothp-exec` | **Eliminates deadlock** |
| **Qwen2.5-1.5B** (`pp512` / `tg128`) | `Q4_K_M` | — | Deadlocks (`0.1.1`) | **`184.29 / 20.72 tok/s`** | `llama.cpp 0.2.8` + `nothp-exec` | **`+3.7%` pp512 vs THP** |

### 3.2 Concurrent Mixed-Pipeline & 60-Second Remote Contention Soak (`PyArrow`-Aggregated)

Three simultaneous live streams fed over physical 1GbE (`end0`) from `BabbageBox-Titan`: `YOLOv8n.q` (`640×640` RGB), `ResNet50.q` (`224×224` RGB), and HTTP `/completion` `Qwen2.5-0.5B-Instruct`:

| Metric | Untuned Baseline (`3×8t`, Stock Kernel) | DeepTuned Isolated (Uncontended) | DeepTuned 60s Storm Soak (`50 MB/s` 4K UFS + `200M` `iperf3`) | Improvement |
| :--- | ---: | ---: | ---: | :--- |
| **Aggregate Vision FPS (during live LLM)** | `51.43 FPS` | **`81.87 FPS`** | **`82.77 FPS`** (`5,001` frames) | **`+59.2%`** |
| **YOLOv8n.q Wire-to-Wire `p99` / `max`** | `119.97 / 145.60 ms` | **`40.86 / 41.56 ms`** | **`44.48 / 95.19 ms`** | **`2.94×` lower p99** |
| **ResNet50.q FPS & Wire-to-Wire `p99`** | `26.07 FPS` / `96.77 ms` | **`57.80 FPS` / `18.16 ms`** | **`59.22 FPS` / `19.01 ms`** | **`2.22×` FPS, `5.33×` lower p99** |
| **Qwen2.5-0.5B Live HTTP Decode** | `26.51 tok/s` (`8t` contended) | **`27.87 tok/s`** (`4t` isolated) | **`27.08 tok/s`** (`1,536` tokens) | **`+5.1%` on half the cores** |
| **4-Model Local Steady-State Mix (CV+ViT)** | `207.1 FPS` (`36.3 ms` p99) | **`253.8 FPS`** (`4×2t` Quad TCM) | **`304.9 FPS`** (`+4t X100` 5-model) | **`+22.5%` / `+47.2%` FPS** |

### 3.3 Storage, Networking & Race-Car Footprint Summary

| Subsystem / Metric | Day-0 / Untuned | **BlaiseBox-Jupiter2:A100** | Delta |
| :--- | ---: | ---: | :--- |
| **4Kn UFS (`/dev/sda3`) Cold `1.1 GiB` GGUF Load / 4K RandRead** | `1.023 s` (`1,092 MB/s`) / `70.6K` (`63.0K` `mq-deadline`) | **`1.023 s` (`1,092 MB/s`) / `71.8K–72.8K` IOPS (`none`)** | **`+13.9%` vs `mq-deadline`** |
| **1GbE `end0` RTT (`avg / max / mdev`) & Full-Duplex BIDIR** | `0.260 / 0.593 / 0.054 ms` · `1,861 Mbps` | **`0.131 / 0.199 / 0.011 ms` · `1,856 Mbps` (`0` retr)** | **`-49.6%` RTT, `4.9×` tighter jitter** |
| **Userspace / Total Cold Boot (`systemd-analyze`)** | `29.351 s` / `35.334 s` | **`5.154 s`** (`multi-user` `4.602 s`) / **`14.220 s`** | **`5.70×` faster userspace (`-59.8%` total)** |
| **Rootfs Footprint / Packages / Loaded Kmods** | `2.2–3.2 GB` / `601–662` pkgs / `14+` kmods | **`1.1 GB` / `500` pkgs / `9` kmods** | **`-65.6%` disk vs pre-trim** |
| **10s Quiescent Idle PMU (`cycles` / `L1d misses`)** | `264.68 M` / `1,006,262` | **`174.37 M` / `527,049`** | **`-34.1%` cycles / `-47.6%` L1d misses** |

---

## 4. Deployment & Golden Image Flashing

### Option A — Deploy via BrakerRak CLI (Existing Ubuntu 26.04 Milk-V Jupiter 2)

Both `--tune native` (auto-resolved to `a100` on `spacemit-k3`) and explicit `--tune a100` converge the identical Edition DeepTune ([blaisebox-jupiter2-a100.sh](../../../../../src/deeptune/blaisebox-jupiter2-a100.sh)) idempotently:

```bash
# Full role convergence (or use --tune a100 explicitly)
sudo brakerrak --role blaisebox --tune native

# Standalone Edition DeepTune or live status audit
sudo brakerrak deeptune --role blaisebox --tune a100
sudo brakerrak deeptune --role blaisebox --tune native status

# Day-1 Operational Readiness Test (must pass 7/7 with ORT-06 = 0)
sudo brakerrak ort --stage day1-post-forge --role blaisebox --tune ai:native
```

### Option B — Flash Audited 4Kn UEFI Golden Appliance Image

| Field | Value |
| :--- | :--- |
| **Image Filename** | `drewvlabs-blaisebox-jupiter2-a100-ubuntu-26.04-riscv64.img.zst` |
| **Compressed / Raw Size** | **`281 MiB`** (`zstd -19`, `9.53%` ratio) / `2,958 MiB` raw (`4096B` 4Kn GPT + `+1536 MiB` ext4 headroom) |
| **SHA-256 Digest** | `17981c895a290e5012279924bcd74a9a5ca8d2fda1dc4e7029ede932936d2d01` |
| **Default Account** | `braker` (UID `1000`, passworded `sudo`, default password `raktime!` — change on first login via `passwd`) |
| **First-Boot Automation** | Regenerates unique `/etc/machine-id` + OpenSSH host keys, expands 4Kn GPT root ext4 partition, drops A100 MOTD |

```bash
# Flash to a 4Kn (4096B LBA) M.2 NVMe SSD via RVDK host flasher (macOS or Linux)
brakerrak flash jupiter2-a100 nvme <disk> --from-staging --ssh-key auto
```

---

## 5. Production Mixed-Pipeline Launch Pattern

Always run concurrent models in **separate OS processes** (one process per TCM bank to avoid intra-process `spert-arbiter` lock contention), pin host I/O to Cluster 1 (`CPUs 4–7`), assign Vision banks inside Cluster 2 (`8,9` and `10,11`), and launch LLMs via `spacemit-llama-*` (`blaisebox-nothp-exec`) on Cluster 3 (`12–15`):

```bash
# Cluster 2 Bank 0 (CPUs 8-9, TCM 0-1): YOLOv8n INT8 detector
taskset -c 4-5 onnxruntime_ep_demo --model yolov8n.q.onnx \
    --options 'SPACEMIT_EP_INTRA_THREAD_NUM|2 SPACEMIT_EP_INTRA_THREAD_AFFINITY|8,9'

# Cluster 2 Bank 1 (CPUs 10-11, TCM 2-3): ResNet50 INT8 classifier
taskset -c 6-7 onnxruntime_ep_demo --model resnet50.q.onnx \
    --options 'SPACEMIT_EP_INTRA_THREAD_NUM|2 SPACEMIT_EP_INTRA_THREAD_AFFINITY|10,11'

# Cluster 3 (CPUs 12-15, TCM 4-7): Qwen2.5-0.5B HTTP server with PR_SET_THP_DISABLE + POSIX
SPACEMIT_PERFER_CORE_ID=12,13,14,15 spacemit-llama-server \
    -m qwen2.5-0.5b-instruct-q4_k_m.gguf --host 0.0.0.0 --port 8081 -c 2048 -t 4
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
