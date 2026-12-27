<div align="center">

# BlaiseBox-Jupiter2:A100 — DeepTune Engineering Process & Empirical Validation Log

*Full Silicon Characterization, Runtime Upgrade, Dual-Optimum THP, Multi-UID TCM Audit, Quad-Cluster Partitioning, Storage/NIC Ablation, and Race-Car Trim Manifest*

</div>

---

## 1. Objective & Bare-Metal Validation Methodology

This document records the complete bare-metal engineering process used to build, characterize, tune, stress-test, and harden the **`BlaiseBox-Jupiter2:A100`** edge AI appliance on the **Milk-V Jupiter 2 (`SpacemiT K3 Pico-ITX`)** running headless **Ubuntu 26.04.1 LTS (`resolute`, `Linux 6.18.3-9-spacemit-generic`)** strictly off onboard **128 GB 4Kn UFS** (no M.2 NVMe or discrete PCIe accelerator payloads).

Every optimization compiled into [blaisebox-jupiter2-a100.sh](../../../../../src/deeptune/blaisebox-jupiter2-a100.sh) followed strict Silicon Validation and Bare-Metal SRE discipline:
1. **Zero-Guessing Differential Ablation:** Every runtime, kernel, VM/THP, block queue, NIC, IRQ, and thread-partitioning change was measured head-to-head against a clean Day-0 baseline on identical bare-metal silicon.
2. **Wire-Fed Synthetic Load Testing & Contention Storms:** All network ablations, 3-regime mixed-pipeline benchmarks, and the 60-second continuous soak were driven over physical 1GbE (`end0`) from a peer RISC-V workstation (**`BabbageBox-Titan`**, UltraRISC `UR-DP1000`, 8 scalar harts, 64 GB RAM) and aggregated exclusively with **`pyarrow`**.
3. **End-to-End RISC-V-to-RISC-V Model Lifecycle Validation:** Model training, ONNX export, and SpacemiT `xslim` FP16/INT8 PTQ quantization were validated natively on `BabbageBox-Titan` (`riscv64`) and deployed directly onto Milk-V Jupiter 2's 8× A100 cores — closing the full loop without an x86 host.
4. **Cold-Reboot & Strict `[SKIP]` Idempotency Verification:** Every setting was persisted across cold power-on/reboot, verified against Day-1 ORT (`7/7 [PASS]`, `ORT-06_KERNEL_BUS_HEALTH = 0`), and confirmed 100% `[SKIP]` on Pass-2 re-runs.

---

## 2. Phase 0 — Day-0 Silicon Topology & Baseline Provenance

### 2.1 Heterogeneous 16-Hart, 4-Cluster Hardware Inventory

| Subsystem | Observed Hardware / Kernel State (Day-0 Pre-Forge) |
| :--- | :--- |
| **Device-Tree Model** | `SpacemiT K3 Pico-ITX` (Milk-V Jupiter 2, EDK2 UEFI + GRUB2 on SPI NOR) |
| **Kernel / OS** | `Ubuntu 26.04.1 LTS (resolute)`, `Linux 6.18.3-9-spacemit-generic`, `PREEMPT_DYNAMIC (voluntary)`, `HZ=250` |
| **Clusters 0–1 (`CPUs 0–3`, `4–7`)** | **8× `SpacemiT X100`** (`uarch: spacemit,x100`, `marchid: 0x8000000058000002`), `policy0` `614.4–2150 MHz` (`performance`), `64 KB L1I + 64 KB L1D`, **`2× 4 MiB` Cluster L2**, RVA23 + Hypervisor `h` + RVV 1.0 + vector crypto |
| **Clusters 2–3 (`CPUs 8–11`, `12–15`)** | **8× `SpacemiT A100`** (`uarch: spacemit,a100`, `marchid: 0x8000000041000002`, DT `cpu-ai`, `arch_id: 0xa064`), `policy8` `614.4–1800 MHz` (`performance`), `32 KB L1I + 32 KB L1D`, **`2× 1 MiB` Cluster L2**, **`1024-bit` RVV 1.0 (`vlen=128`) + `IME2` (`xsmtvdot` / `xsmtvdotii`)** |
| **Process Affinity Mask** | Default `Cpus_allowed_list=0-7`; direct `sched_setaffinity({8..15})` returns `EINVAL` even for `root` — A100 execution is dispatched through the SpacemiT runtime (`libspert.so` + `/dev/tcm`) |
| **On-Die TCM SRAM (`/dev/tcm`)** | **`3 MiB` (`8 × 384 KiB` blocks)** via `spacemit-tcm 3.0.0` (`backend=v2`, `fake=no`), physically paired **2 blocks (`768 KiB`) per A100 core pair**: Blocks `0–1` (`0x300` -> `CPUs 8–9`), `2–3` (`0xc00` -> `CPUs 10–11`), `4–5` (`0x3000` -> `CPUs 12–13`), `6–7` (`0xc000` -> `CPUs 14–15`) |
| **AI-DMA & Memory Pools** | `/dev/ai_dma`, `/dev/aidma_list` (`soc:aidma-dev@0`), `d8804000..d880b000.hdma0..7`, `32,856,000 kB` (`31.3 GiB`) usable LPDDR5, `512 MiB` CMA, `32 MiB` SWIOTLB |
| **Storage (`/dev/sda`)** | `128 GB` (`119.2 GiB`) `YMUS8B5TH1A1C1` onboard **4Kn UFS** (`logical/physical = 4096/4096 B`, `optimal_io_size = 524,288 B`, `HS_GEAR3` 2-lane, `QD=32`). GPT: `p1=esp` (`100M vfat`), `p2=cidata` (`64M vfat`), `p3=writable` (`119G ext4`, start LBA `45056` = `360448` 512B kernel sectors) |
| **Networking** | `end0`: `dwmac-spacemit-ethqos` (Synopsys DWMAC4/5 1GbE, `1024/1024` rings, `2/2` channels, HW CSUM + TSO + GRO ON); `enP2p1s0`: Realtek `r8127` 10GbE SFP+ (link DOWN); `0004:01:00.0`: Realtek RTL8852BE Wi-Fi 6 (unused) |
| **Day-0 ORT Baseline** | `6/6 [PASS]` (`16` harts, `32,856,000 kB` RAM, `ORT-03_NATIVE_NPU PASS`, `end0 UP`, idle `30.0 °C`, `ORT-06_KERNEL_BUS_HEALTH = 0`) |
| **Day-0 Cold Boot & Footprint** | **`35.334 s`** total (`2.509 s` kernel + `3.472 s` initrd + **`29.351 s` userspace**; `plymouth-quit-wait.service = 16.088 s`!), `601` packages, `2.2 GB` `/` used (`3.2 GB` with temp build tools), 10s quiescent idle PMU: `264.68M` cycles / `156.22M` instructions / `1,006,262` L1d misses |

---

## 3. Critical Hardware, Kernel & Vendor Runtime Postmortems

Six non-obvious production bugs were uncovered and resolved empirically during Phase 1–2 validation:

### Postmortem 1 — Ubuntu 26.04 `fs.protected_regular=2` + `0600` `/dev/shm/tcm_sync_standalone` (Silent `2.90×` Cross-UID Cliff)
* **Symptom:** Running identical inference binaries via `sudo` (UID 0) after an unprivileged user (UID 1001) caused **ONNX `vit_b_16.q` latency to explode `2.90×`** (`17.79 ms -> 51.66 ms`), **`resnet50.fp16` to degrade `2.70×`** (`11.30 ms -> 31.41 ms`), and **`Qwen2.5-1.5B` LLM decode to crater `-43.7%`** (`20.47 -> 11.53 tok/s`) with `aicpu_id_offset` flipping from `8` to `0` — even though `ps -eLo psr` confirmed worker threads still sat on CPUs `8–15` and `LD_DEBUG=libs` confirmed identical shared libraries.
* **Root Cause (`strace -f -e openat,ioctl`):**
  ```text
  openat(AT_FDCWD, "/dev/shm/tcm_sync_standalone", O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC, 0600) = -1 EACCES (Permission denied)
  shm_open /tcm_sync_standalone: Permission denied
  ```
  `libspine_tcm.so` creates `/dev/shm/tcm_sync_standalone` with mode `0600` inside sticky `/dev/shm` (`1777`). Ubuntu 26.04 defaults `fs.protected_regular = 2`, which forbids *any* different UID (including `root`) from opening a pre-existing file with `O_CREAT` in a world-writable sticky directory. When `shm_open` fails, `libspine_tcm.so` silently disables hardware TCM synchronization without aborting.
* **Fix & Verification:** Setting `fs.protected_regular = 0` in `/etc/sysctl.d/96-blaisebox-jupiter2-a100.conf` plus enforcing `0666` permissions on `/dev/shm/tcm_sync_standalone` and `/dev/shm/spert-arbiter-*` via `blaisebox-tcm-reaper` immediately restored cross-UID `sudo` `resnet50.fp16` from `31.41 ms` -> **`10.91 ms`** (`2.88×` recovery) while preserving `10.86 ms` for unprivileged users.

### Postmortem 2 — PPA `llama.cpp-tools-spacemit 0.1.1` Triple Failure & Leaked `/dev/tcm` Locks
* **Failure Mode A (Packaging):** Ubuntu PPA `llama.cpp-tools-spacemit 0.1.1` omits `Depends: libgomp1`, failing at launch with `libgomp.so.1: cannot open shared object file`.
* **Failure Mode B (Deadlock):** `0.1.1` attempts to open obsolete `/dev/tcm_sync_mem` (`ENOENT`), falls back to an unsynchronized heap barrier, and **deadlocks indefinitely** on 8 threads while pinning all 8 A100 cores at 99% CPU.
* **Failure Mode C (TCM Leak):** Killing a deadlocked or crashed process leaves all 8 `/dev/tcm` blocks permanently `busy` (`available_blocks=0/8` in `spacemit-tcm-smi`) until `spine_tcm_runtime_mem_force_release(0..7)` is invoked via `libspine_tcm.so`. Additionally, `libspert.so` leaks 0-byte `/dev/shm/spert-arbiter-spacemit-k3.v5.own.<PID>` files after process exit.
* **Fix:** Purge PPA `llama.cpp-tools-spacemit 0.1.1`, `spacemit-onnxruntime 2.0.3`, and `python3-spacemit-ort 2.0.3`; install upstream Dec-2026 **`spine-runtime 0.7.6` + `spacemit-ort 2.1.0-a4` + `spacemit-llama.cpp 0.2.8`** into `/opt/spacemit-a100/`; and ship `/usr/local/bin/blaisebox-tcm-reaper` to release orphaned `/dev/tcm` blocks from dead PIDs and prune stale `.own.<dead_pid>` files.

### Postmortem 3 — Opposing THP Optima (CNNs/ViTs vs. LLMs) Solved Simultaneously
* **Observation:** Hardware PMU profiling (`perf stat`) revealed an opposing Transparent HugePages response between ONNX vision/ViT models and `spacemit-llama.cpp`:
  * **ONNX Vision & ViT (`spacemit-ep 2.1.0-a4`):** Standard heap allocations do not call `madvise(MADV_HUGEPAGE)`. Switching kernel-wide THP from `madvise` -> **`always` (`defrag=never`)** reduced latency across **all 6 models by `-2.5%` to `-5.4%`** (e.g., `resnet50.fp16` `11.46 -> 10.84 ms`, `yolov8n.q` `8.72 -> 8.33 ms`, `mobilenet_v2.fp16` `2.41 -> 2.34 ms`).
  * **LLM (`spacemit-llama.cpp v0.2.8`):** `HPAGE` (`MADV_HUGEPAGE`) *degraded* `Qwen2.5-1.5B` prefill by `-3.5%` (`178.15` vs `184.70 tok/s`, burning `+9.58 B` extra cycles: `520.46 B` vs `510.89 B`), attributable to 2 MiB contiguous-frame DRAM bank/L2 aliasing and narrower 2 MiB dTLB coverage on 1.1 GiB streaming weight scans.
* **Dual-Optimum Architecture:** Set kernel-wide **`transparent_hugepage=always`** + **`defrag=never`** so every ONNX CV/ViT runtime gets automatic `+2.5%..+5.7%` speedups, and launch all `spacemit-llama-*` binaries through our 10-line C shim **`/usr/local/bin/blaisebox-nothp-exec`**, which invokes `prctl(PR_SET_THP_DISABLE, 1)` + `SPACEMIT_MEM_BACKEND=POSIX` before `execvp()` — capturing **`184.29 tok/s` pp512 / `20.72 tok/s` tg128** on `Qwen2.5-1.5B` and **`410.45 tok/s` pp512 / `49.53 tok/s` tg64** on `Qwen2.5-0.5B` on the exact same kernel simultaneously.

### Postmortem 4 — `dwmac-spacemit-ethqos` (`stmmac`) `4×4` Channel & `GRO=off` TX Ring Wedge
* **Finding:** Although `ethtool -l end0` advertises `Pre-set maximums: RX 4 / TX 4` (stock `2 / 2`), executing `ethtool -L end0 rx 4 tx 4` causes `stmmac` on `Linux 6.18.3-9-spacemit-generic` to force `tx-usecs=5000` (5 ms, rejecting `ethtool -C tx-usecs`) and collapses full-duplex 4-stream `BIDIR` egress (`J2_TX`) from **`922.2 Mbps` -> `1.3–17.7 Mbps` (`-98%`)**. Subsequently toggling `ethtool -K end0 gro off` in `4×4` mode wedges the TX/RX ring completely (`100%` packet loss until power cycle).
* **Fix:** Lock `end0` strictly at factory **`RX=2 / TX=2` channels with `GRO=on`**, disable Energy Efficient Ethernet (`ethtool --set-eee end0 eee off`), lower RX coalescing from `133 us` -> **`15–16 us`** (`ethtool -C end0 rx-usecs 16`), instantiate `mq` with explicit `handle 1:` and **`fq`** on child queues `1:1` and `1:2` (fixing stock `pfifo_fast` inheritance), enable **`BBR`** with `8 MiB` buffers, and pin `end0` hardirqs to `CPU 1` + RPS `0x0005` (`CPUs 0,2`). Result: RTT drops **`-49.6%`** (`0.260 -> 0.131 ms`, max `0.593 -> 0.199 ms`, jitter `4.9×` tighter) at full **`1,855–1,863 Mbps`** duplex wire rate with **`0` retransmits**.

### Postmortem 5 — Linux `6.18` Udev `add_random` Resets `read_ahead_kb` + ULA IPv6 Stalls
* **Udev Ordering Bug:** On Linux 6.12+/6.18, writing `ATTR{queue/add_random}="0"` triggers `queue_limits_commit_update()`, which resets `read_ahead_kb` back to `optimal_io_size / 512` (`1024 KiB` on Jupiter 2's UFS). Stock RVDK `60-rvdk-jupiter2-storage.rules` placed `read_ahead_kb` before `add_random`. Our `61-blaisebox-jupiter2-ufs-tune.rules` places `ATTR{queue/read_ahead_kb}="512"` strictly **last**.
* **ULA IPv6 Stall:** When `end0` receives unrouted ULA IPv6 leases (`fd00::/8`), `curl` and APT stall on IPv6 connect attempts. Persisting `precedence ::ffff:0:0/96  100` in `/etc/gai.conf` enforces immediate IPv4 resolution.

### Postmortem 6 — Intra-Process Multi-Session `spert-arbiter` Deadlock & `nproc` Affinity Trap
* **Multi-Session Process Isolation:** `libspert.so` tracks A100 stream ownership per-PID (`/dev/shm/spert-arbiter-spacemit-k3.v5.own.<PID>`). Running two concurrent `All-8t` `Ort::Session::Run` calls from threads inside the *same* process deadlocked the arbiter (`>15 s` CV timeout and `llama-server` `[spert_adapter] spine_require_stream_with_config failed` HTTP 500 after 30 s). Isolating each concurrent model into its own worker process pinned to a dedicated 2-core TCM bank (`8,9` and `10,11`) completely eliminated arbiter starvation (`0` errors across 5,001 CV frames + 24 LLM requests in the 60s soak).
* **`nproc` vs `nproc --all`:** Because SpacemiT K3 sets default `Cpus_allowed_list=0-7`, bare `nproc` returns `8` instead of `16`. All precondition probes in `blaisebox-jupiter2-a100.sh` use `nproc --all` (falling back to `/proc/cpuinfo`).

---

## 4. Phase 1 — Detailed Subsystem Ablation Matrices

### 4.1 Runtime Evolution Ladder (Single-Model Latency, `t=8`, A100 vs. X100)

| Model | Input / Dtype | X100 CPU (`4t/8t`) | Stock PPA ORT `2.0.3` | Upstream EP `2.1.0-a4` (`THP=madvise`) | Upstream EP `2.1.0-a4` (`THP=always`) | **EPC AOT `epc_cli` (`THP=always`)** | **Best vs. Stock PPA** | **AOT VmHWM** |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `mobilenet_v2.fp16` | `1×3×224×224` FP16 | `7.88 ms` (`127 FPS`) | `2.87 ms` (`348 FPS`) | `2.41 ms` (`414 FPS`) | `2.34 ms` (`427 FPS`) | **`1.775 ms` (`563.4 FPS`)** | **`+61.7%` FPS** (`4.44×` X100) | `20.5 MiB` |
| `resnet50.q` | `1×3×224×224` INT8 | `19.31 ms` (`51.8 FPS`) | `5.24 ms` (`191 FPS`) | `5.28 ms` (`189 FPS`) | `5.15 ms` (`194 FPS`) | **`4.431 ms` (`225.7 FPS`)** | **`+18.3%` FPS** (`4.36×` X100) | `38.2 MiB` |
| `resnet50.fp16` | `1×3×224×224` FP16 | `81.89 ms` (`12.2 FPS`) | `17.06 ms` (`58.6 FPS`) | `11.46 ms` (`87.3 FPS`) | **`10.84 ms` (`92.2 FPS`)** | — | **`+57.4%` FPS** (`7.55×` X100) | — |
| `efficientnet_v1_b0.fp16` | `1×3×224×224` FP16 | `16.21 ms` (`61.7 FPS`) | `9.77 ms` (`102 FPS`) | `6.10 ms` (`164 FPS`) | **`5.85 ms` (`170.9 FPS`)** | — | **`+67.0%` FPS** (`2.77×` X100) | — |
| `yolov8n.q` | `1×3×640×640` INT8 | `30.23 ms` (`33.1 FPS`) | `9.71 ms` (`103 FPS`) | `8.72 ms` (`115 FPS`) | `8.33 ms` (`120 FPS`) | **`7.414 ms` (`134.9 FPS`)** | **`+31.0%` FPS** (`4.08×` X100) | `29.5 MiB` |
| `vit_b_16.q` | `1×3×224×224` INT8 | `101.35 ms` (`9.9 FPS`) | `24.66 ms` (`40.6 FPS`) | `18.01 ms` (`55.5 FPS`) | **`17.44 ms` (`57.3 FPS`)** | `19.813 ms` (`50.5 FPS`) | **`+41.3%` FPS** (`5.81×` X100) | `97.6 MiB` |

> **Architectural Rule:** Compile static CNNs (`MobileNetV2`, `ResNet50`, `YOLOv8n`) with **`epc_cli`** AOT TileCompiler (`+12%..+32%` faster than eager, `20–38 MiB` RSS). Run Vision Transformers (`ViT-B/16`) on **Eager `spacemit-ep 2.1.0-a4` + `THP=always`** (`+13.6%` faster than AOT due to hand-tuned IME2 attention kernels).

### 4.2 A100 Core Scaling & LLM THP / Memory Backend PMU Ablation

**ONNX Per-Model Scaling (`THP=always`, Eager `2.1.0-a4`):**

| Model | `2t` (Single TCM Bank `8–9`) | `4t` (Cluster 2 `8–11`) | `8t` (Dual-Cluster `8–15`) | `8t` Scaling Efficiency vs `2t` |
| :--- | ---: | ---: | ---: | ---: |
| `mobilenet_v2.fp16` | `5.27 ms` (`189.6 FPS`) | `3.37 ms` (`296.8 FPS`) | `2.35 ms` (`424.7 FPS`) | `2.24×` (56% efficiency -> favors `4×2t`!) |
| `resnet50.q` | `11.33 ms` (`88.2 FPS`) | `7.01 ms` (`142.7 FPS`) | `5.17 ms` (`193.6 FPS`) | `2.19×` (55% efficiency -> favors `4×2t`!) |
| `resnet50.fp16` | `20.02 ms` (`50.0 FPS`) | `13.83 ms` (`72.3 FPS`) | `10.90 ms` (`91.7 FPS`) | `1.84×` |
| `efficientnet_v1_b0.fp16` | `13.36 ms` (`74.8 FPS`) | `8.46 ms` (`118.3 FPS`) | `5.89 ms` (`169.9 FPS`) | `2.27×` |
| `yolov8n.q` | `22.51 ms` (`44.4 FPS`) | `12.98 ms` (`77.1 FPS`) | `8.35 ms` (`119.8 FPS`) | `2.70×` |
| `vit_b_16.q` | `45.78 ms` (`21.8 FPS`) | `26.35 ms` (`38.0 FPS`) | `17.40 ms` (`57.5 FPS`) | `2.63×` |

**LLM (`Qwen2.5-1.5B Q4_K_M`, `t=8`, `spacemit-llama.cpp v0.2.8`) THP × `SPACEMIT_MEM_BACKEND` Hardware PMU Proof:**

| Kernel THP | `SPACEMIT_MEM_BACKEND` | `PR_SET_THP_DISABLE` | `pp512` (tok/s) | `tg128` (tok/s) | Total Cycles | Instructions | Minor Faults |
| :--- | :--- | :---: | ---: | ---: | ---: | ---: | ---: |
| `madvise` (stock) | `HPAGE` (default) | No | `178.15 ± 0.31` | `20.41 ± 0.00` | `520.46 B` | `156.85 B` | `41,564` |
| `madvise` | `NONE` | No | `178.44 ± 0.05` | `20.41 ± 0.01` | `520.20 B` | `156.88 B` | `41,578` |
| `always` | `POSIX` | No | `177.74 ± 0.07` | `20.72 ± 0.02` | — | — | — |
| `madvise` | `POSIX` | No | `183.91 ± 0.19` | `20.67 ± 0.01` | `512.07 B` | `156.13 B` | `314,310` |
| `never` | `POSIX` | No | `184.70 ± 0.02` | `20.70 ± 0.00` | `510.89 B` | `155.86 B` | `314,390` |
| **`always` (`defrag=never`)** | **`POSIX`** | **Yes (`blaisebox-nothp-exec`)** | **`184.29 ± 0.12`** | **`20.72 ± 0.01`** | **Dual-Optimum** | **Dual-Optimum** | **Zero conflict w/ ONNX** |

**Cluster-Pinned LLM Throughput (`blaisebox-nothp-exec` under `THP=always`):**
* `Qwen2.5-0.5B Q4_K_M`: **`4t` Cluster 3 (`12–15`)** = `211.31 ± 0.01` pp512 / `38.53 ± 0.02` tg128 | **`8t` Dual-Cluster (`8–15`)** = **`410.45 ± 0.02` pp512 / `48.81 ± 0.02` tg128 (`49.53` tg64)**.
* `Qwen2.5-1.5B Q4_K_M`: **`4t` Cluster 3 (`12–15`)** = `96.31 ± 0.07` pp512 / `17.61 ± 0.00` tg128 | **`8t` Dual-Cluster (`8–15`)** = **`184.29 ± 0.12` pp512 / `20.72 ± 0.01` tg128**.

### 4.3 Steady-State Concurrent 4-Model & 5-Model Heterogeneous Mix (Local Overlap Window)

| Topology | MobileNetV2 (avg / **p99**) | ResNet50.q (avg / **p99**) | YOLOv8n.q (avg / **p99**) | ViT-B/16.q (avg / **p99**) | **Aggregate FPS** | **Batch Wall** |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| **Unpartitioned (`4×8t` auto)** | `11.00 / 36.22 ms` | `18.70 / 36.32 ms` | `28.58 / 36.39 ms` | `36.10 / 36.55 ms` | `207.1 FPS` | `17.61 s` |
| **Dual-Cluster (`2×4t`: `8–11`, `12–15`)** | `9.86 / 27.81 ms` | `17.06 / 28.01 ms` | `24.90 / 27.92 ms` | `39.33 / 43.00 ms` | `225.7 FPS` (`+9.0%`) | `15.10 s` |
| **Quad TCM-Bank (`4×2t`: `8-9`, `10-11`, `12-13`, `14-15`)** | **`7.59 / 8.02 ms`** | **`14.91 / 15.41 ms`** | **`26.58 / 27.06 ms`** | `57.55 / 58.63 ms` | **`253.8 FPS` (`+22.5%`)** | **`14.03 s` (`-20.3%`)** |
| **5-Model Heterogeneous (`4×2t A100` + `4t X100 C1:4-7`)** | `10.75 / 24.62 ms` | `20.07 / 26.38 ms` | `30.89 / 31.74 ms` | `61.66 / 63.28 ms` | **`304.9 FPS` (`+47.2%`, `+113.5 FPS` X100)** | `18.98 s` |

`PREEMPT_DYNAMIC` ablation on Quad TCM-Bank showed `voluntary` (`256.1 FPS`) vs. `full` (`255.3 FPS`) within `0.3%` noise — retained `voluntary` to avoid unnecessary preemption ticks inside hot SIMD loops.

### 4.4 4Kn UFS (`/dev/sda3`) Storage Ablation

Measured strictly on `/var/tmp` backed by `/dev/sda3` (`ext4`, `YMUS8B5TH1A1C1` 4Kn UFS; never `/tmp`, which is `tmpfs` on Ubuntu 26.04):

| Configuration | Cold `1.1 GiB` GGUF Load | 4K RandRead (`QD=32`) | 4K RandWrite (`QD=32`) | 1M SeqRead (`QD=4`, `O_DIRECT`) |
| :--- | ---: | ---: | ---: | ---: |
| **Stock (`none`, `ra=1024`, `pwr=auto`, `relatime`)** | `1.023 s` (`1,091.8 MB/s`) | `70,631 IOPS` (`275.9 MB/s`) | `45,613 IOPS` (`178.2 MB/s`) | `468.4 MB/s` |
| `none`, `ra=256`, `pwr=on`, `noatime,commit=60` | `1.024 s` (`1,091.3 MB/s`) | `71,031 IOPS` (`277.5 MB/s`) | `44,749 IOPS` (`174.8 MB/s`) | `466.1 MB/s` |
| **`none`, `ra=512`, `pwr=on`, `noatime,commit=60` (Selected)** | **`1.023 s` (`1,092.4 MB/s`)** | **`71,767 IOPS` (`280.3 MB/s`)** | **`45,045 IOPS` (`176.0 MB/s`)** | **`468.0 MB/s`** |
| `none`, `ra=2048`, `pwr=on`, `noatime,commit=60` | `1.021 s` (`1,094.2 MB/s`) | `72,752 IOPS` (`284.2 MB/s`) | `45,325 IOPS` (`177.1 MB/s`) | `467.0 MB/s` |
| `mq-deadline`, `ra=512`, `pwr=on`, `noatime,commit=60` | `1.036 s` (`1,078.0 MB/s`) | `63,010 IOPS` (`-13.4%`) | `38,884 IOPS` (`-14.2%`) | `473.2 MB/s` |

> `scheduler=none` beat `mq-deadline` by **`+13.9%` 4K randread** and **`+15.8%` 4K randwrite**; `read_ahead_kb=512` aligns 1:1 with the UFS `optimal_io_size=512 KiB` while `power/control=on` eliminates UFS runtime suspend wake jitter.

### 4.5 1GbE `end0` Network Ablation (Driven from `BabbageBox-Titan`)

| Configuration (`end0` `dwmac-spacemit-ethqos`) | Ping RTT (`min / avg / max / mdev`) | 1-Stream TX | 4-Stream TX | 4-Stream RX | 4-Stream BIDIR (`RX + TX`) |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Stock `2×2` (`mq+pfifo_fast`, `cubic`, `4M`, `rx=133`, `RPS=000e`)** | `0.225 / 0.260 / 0.593 / 0.054 ms` | `940.6 Mbps` (`0` retr) | `940.4 Mbps` (`0` retr) | `941.1 Mbps` (`0` retr) | `928.7 + 932.2 = 1,861.0 Mbps` |
| `4×4` (`mq+fq`, `BBR`, `8M`, `tx=5000` bug!) | `0.121 / 0.454 / 1.395 / 0.394 ms` | `608.1 Mbps` | `435.1 Mbps` | `935.9 Mbps` (`3,239` retr) | **`939.4 + 7.6 Mbps` (BROKEN!)** |
| `2×2` (`mq+fq`, `BBR`, `8M`, `rx=133`, `RPS=0005`, `EEE=default`) | `0.232 / 0.254 / 0.312 / 0.010 ms` | `940.8 Mbps` (`0` retr) | `940.4 Mbps` (`0` retr) | `941.4 Mbps` (`0` retr) | `930.4 + 932.5 = 1,863.0 Mbps` |
| `2×2` (`mq+fq_codel`, `cubic`, `8M`, `rx=133`, `RPS=0005`, `EEE=off`) | `0.225 / 0.232 / 0.308 / 0.012 ms` | `940.8 Mbps` (`0` retr) | `940.6 Mbps` (`0` retr) | `940.9 Mbps` (`0` retr) | `931.4 + 932.4 = 1,863.8 Mbps` |
| **`2×2` (`mq+fq`, `BBR`, `8M`, `rx=15`, `RPS=0005`, `EEE=off`) (Selected)** | **`0.121 / 0.131 / 0.199 / 0.011 ms`** | **`939.3 Mbps` (`0` retr)** | **`940+ Mbps`** | **`941+ Mbps`** | **`932.3 + 923.3 = 1,855.6 Mbps`** |

### 4.6 Wire-Fed Mixed Vision + LLM Pipeline & 60s Contention Soak (`BabbageBox-Titan` -> `Jupiter 2`)

Three simultaneous wire-fed streams (`YOLOv8n.q` `640×640` RGB `1.23 MB/frame`, `ResNet50.q` `224×224` RGB `150 KB/frame`, and `Qwen2.5-0.5B-Instruct` HTTP `/completion` `64`-token generations), aggregated strictly via `pyarrow`:

| Metric | Regime A: Untuned (`3×8t`, Stock Kernel, 30s) | Regime B: DeepTuned Isolated (30s Uncontended) | Regime C: DeepTuned 60s Soak + UFS (`50 MB/s` 4K `fio`) + `200 Mbps` `iperf3` Storm | Delta (B vs. A) |
| :--- | ---: | ---: | ---: | ---: |
| **Aggregate Vision FPS (during live LLM)** | `51.43 FPS` | **`81.87 FPS`** | **`82.77 FPS`** (`5,001` frames) | **`+59.2%`** |
| **YOLOv8n.q E2E `p50 / p99 / max`** | `37.79 / 119.97 / 145.60 ms` | **`39.20 / 40.86 / 41.56 ms`** | **`42.07 / 44.48 / 95.19 ms`** | **`-65.9%` p99 (`2.94×` lower)** |
| **YOLOv8n.q A100 Infer `p50 / p99 / max`** | `25.76 / 100.62 / 132.34 ms` | **`26.19 / 27.62 / 28.31 ms`** | **`26.51 / 27.90 / 34.19 ms`** | **`-72.6%` infer p99** |
| **ResNet50.q FPS** | `26.07 FPS` | **`57.80 FPS`** | **`59.22 FPS`** | **`+121.7%` (`2.22×`)** |
| **ResNet50.q E2E `p50 / p99 / max`** | `37.76 / 96.77 / 136.74 ms` | **`16.14 / 18.16 / 30.71 ms`** | **`16.75 / 19.01 / 22.06 ms`** | **`-81.2%` p99 (`5.33×` lower)** |
| **ResNet50.q A100 Infer `p50 / p99 / max`** | `35.91 / 93.81 / 134.96 ms` | **`14.02 / 15.11 / 18.95 ms`** | **`14.23 / 15.44 / 15.68 ms`** | **`-83.9%` infer p99 (`6.21×`)** |
| **Qwen2.5-0.5B HTTP Decode (`gen_tok_s`)** | `26.51 tok/s` (`25.53` sustained) | **`27.87 tok/s` (`25.98` sustained)** | **`27.08 tok/s`** (`1,536` tokens) | **`+5.1%` on half the cores (`4t` vs `8t`)!** |
| **Sustained Wire Ingress (`end0`)** | `280.8 Mbps` | `306.3 Mbps` | **`502.8 Mbps`** (`302.8` CV + `200` storm) | **`0` RX/TX drops, `0` errors** |
| **60s Soak Peak Die Temp / Clocks / Fan** | — | — | **`43.0 °C` peak** (`2150 / 1800 MHz` locked, `1,749 RPM`) | **Zero thermal throttling** |
| **60s Soak IRQ Isolation `[C0, C1, C2, C3]`** | — | — | `end0`: **`[1,292,887, 0, 0, 0]`** · `ufshcd`: **`[764,299, 0, 0, 0]`** | **100% Cluster-0 Containment** |

---

## 5. RISC-V-to-RISC-V Training & Quantization Toolkit (`BabbageBox-Titan`)

Prebuilt SpacemiT `riscv64` tools (`epc_cli`, `llama-quantize`) encode RVV 1.0 + `xsmtvdot` instructions and trap with `SIGILL` (`exit 132`) on scalar `UltraRISC UR-DP1000` (`rv64gc_zba_zbb_zbc_zbs`). To enable pure RISC-V-to-RISC-V model authoring on `BabbageBox-Titan`:
1. Compiled **`spacemit-com/llama.cpp v0.2.8`** natively on `UR-DP1000` (`-march=rv64gc_zba_zbb_zbc_zbs -DGGML_RV_ZICBOP=OFF`) producing scalar `spacemit-llama-{quantize,imatrix,gguf-split,bench,cli}` + `convert_hf_to_gguf.py`.
2. Built NumPy-2.5.5-compatible native `riscv64` Python 3.12 wheels (`pandas-2.3.3`, `torchvision-0.30.0`, trimmed `opencv_python_headless-4.11.0.86` without system BLAS) to run SpacemiT's **`xslim 2.1.4`** PTQ quantizer cleanly atop `torch 2.15.0+cpu` + `onnx 1.23.2` + `onnxruntime 1.31.0`.
3. **End-to-End Proof:** Trained a custom PyTorch CNN (`EdgeNetA100`, `224×224×3`) in `6.74 s` on `BabbageBox-Titan`, exported FP32 ONNX (`371 KB`), converted to FP16 (`187 KB`, `0.56 s`) and calibrated static INT8 (`100 KB`, `16` steps, `85.94 s`) via `xslim`, copied directly to Jupiter 2, and executed on K3 A100 (`0.495 ms` / `2,021 FPS` FP16; `2.831 ms` / `353 FPS` INT8).
4. Captured reproducible RVDK release bundles:
   * `spacemit-a100-toolkit-0.2.8-ultrarisc-dp1000-riscv64.tar.zst` (`26 MiB`, SHA-256 `1b3c94b4f26373dff3175c76e1486b18dfbd529e80a8ba53d4998cd18e6d9ea5`)
   * `spacemit-a100-runtime-2.1.0a4-spacemit-k3-riscv64.tar.zst` (`43 MiB`, SHA-256 `aa07c4cfa1c7ca2196295e277c53225201c1dee0ec2ebfc029f8be3a7462852a`)

---

## 6. Phase 2 — Race-Car Bloat, Firmware & Cold-Boot Trim

All 163 non-AI/non-K3 packages (including `~700 MB` of dead Qualcomm/NVIDIA/Intel/Mellanox/AMD/MediaTek/Marvell/Broadcom/SOF firmware, broken PPA `llama.cpp-tools-spacemit 0.1.1`, superseded PPA ORT `2.0.3`, `python3-botocore`, `img-gpu-powervr`, `plymouth`, `apparmor`, `vim-runtime`, and temporary compile/bench toolchains) were purged while strictly pinning all 8 SpacemiT K3 boot/firmware/TCM packages (`opensbi-spacemit`, `u-boot-spl-spacemit`, `esos-spacemit`, `spacemit-ec-firmware`, `linux-firmware-spacemit`, `linux-firmware-realtek`, `spacemit-tcm`, `spacemit-udev-rules`).

| Footprint & Quiescent Baseline Metric | Day-0 / Pre-Trim | Post-Phase-2 Cold Reboot | Delta |
| :--- | ---: | ---: | ---: |
| **Root Filesystem Used (`/dev/sda3`)** | `2.2 GB` (`3.2 GB` w/ Phase-1 tools) | **`1.1 GB`** (incl. `95 MB` `/opt/spacemit-a100`) | **`-50%` vs Day-0 (`-65.6%` vs pre-trim)** |
| **Installed APT Packages** | `601` (`662` w/ Phase-1 tools) | **`500`** | **`-162` packages** |
| **Loaded Kernel Modules** | `14+` (incl. `rtw89_*`, `bt`, `es8326`, `pvrsrvkm`) | **`9`** (`tcp_bbr`, `sch_fq`, `r8127`, `fusb301`) | **`-36%+` kmods** |
| **Running Systemd Services** | `14+` | **`11–12`** (strictly essential) | **20 idle units/timers masked** |
| **Userspace Boot (`systemd-analyze`)** | `29.351 s` (`plymouth 16.09 s` + `gmac-led 4.13 s`) | **`5.154 s`** (`multi-user.target` in **`4.602 s`**) | **`5.70×` faster userspace (`-82.4%`)** |
| **Total Cold Boot (`systemd-analyze`)** | `35.334 s` | **`14.220 s`** | **`-59.8%` (`-21.11 s`)** |
| **10s Quiescent Idle PMU Cycles** | `264.68 M` | **`174.37 M`** | **`-34.1%`** |
| **10s Quiescent Idle PMU Instructions** | `156.22 M` | **`96.02 M`** | **`-38.5%`** |
| **10s Quiescent Idle L1d Cache Misses** | `1,006,262` | **`527,049`** | **`-47.6%`** |
| **Day-1 Post-Forge ORT** | `6/6 [PASS]` (Day-0) | **`7/7 [PASS]`** (`ORT-06 = 0`, `32.0 °C` idle) | **Zero bus errors** |

---

## 7. Engineering Manifest & Persistence Verification

Every tuning artifact below is atomically written and enforced idempotently (`17/17 [SKIP]` verified after cold reboot) by `sudo brakerrak --role blaisebox --tune native|a100`:

| Artifact Path | Purpose |
| :--- | :--- |
| `/opt/spacemit-a100/` + `/etc/ld.so.conf.d/95-blaisebox-a100.conf` | `spine-runtime 0.7.6` + `spacemit-ort 2.1.0-a4` (`epc_cli`, `epc_model_runner`) + `spacemit-llama.cpp 0.2.8` |
| `/usr/local/bin/blaisebox-nothp-exec` + `/usr/local/bin/spacemit-llama-*` | Per-process `prctl(PR_SET_THP_DISABLE, 1)` + `SPACEMIT_MEM_BACKEND=POSIX` LLM launcher |
| `/usr/local/bin/blaisebox-tcm-reaper` | Reaps orphaned `/dev/tcm` locks from dead PIDs, prunes stale `spert-arbiter` `.own.<PID>` files, enforces `0666` shm mode |
| `/etc/gai.conf` | `precedence ::ffff:0:0/96  100` (prevents ULA IPv6 stalls) |
| `/etc/profile.d/95-blaisebox-a100.sh` & `/etc/environment.d/95-blaisebox-a100.conf` | Global `SPACEMIT_A100_ROOT`, `SPACEMIT_EP_LIB`, `GOMP_SPINCOUNT=0` |
| `/etc/modules-load.d/95-blaisebox-jupiter2-a100.conf` | Boot-autoloads `tcp_bbr` & `sch_fq` |
| `/etc/modprobe.d/95-blaisebox-jupiter2-racecar-blacklist.conf` | Blacklists `pvrsrvkm`, `snd_soc_es8326`, `rtw89_*`, `mac80211`, `cfg80211`, `bluetooth`/`rfcomm`, `xfs`, `btrfs`, `dm_mod` |
| `/etc/sysctl.d/96-blaisebox-jupiter2-a100.conf` | `fs.protected_regular=0`, `vm.nr_hugepages=0`, `32M/128M` UFS dirty writeback, `8 MiB` `BBR + fq` TCP stack |
| `/etc/udev/rules.d/61-blaisebox-jupiter2-ufs-tune.rules` | 4Kn UFS `scheduler=none`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=512` (strictly LAST for Linux 6.18+) |
| `/etc/default/grub.d/95-blaisebox-jupiter2-a100.cfg` | Strips Plymouth/splash, `GRUB_TIMEOUT=1`, `console=ttyS0,115200n8 transparent_hugepage=always` |
| `/etc/systemd/journald.conf.d/96-blaisebox-jupiter2-a100.conf` | `64M` persistent / `32M` runtime journald cap |
| `/etc/dpkg/dpkg.cfg.d/01-blaisebox-nodoc` | Permanent exclusion of future manpages, non-copyright docs, and non-EN locales |
| `/usr/local/sbin/blaisebox-jupiter2-a100-tune.sh` + `blaisebox-jupiter2-a100-tune.service` | Ordered strictly `After=network-online.target multi-user.target spacemit-k3-irq-affinity.service rvdk-jupiter2-net-tune.service rvdk-thp-tune.service` — locks 16-hart `performance`, `THP=always/defrag=never`, UFS `power/control=on`, safe `2×2` `end0` `mq+fq` + `rx-usecs=16` + `EEE=off`, Cluster-0 IRQ/RPS isolation (`0x0005`), and runs `blaisebox-tcm-reaper` |

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
