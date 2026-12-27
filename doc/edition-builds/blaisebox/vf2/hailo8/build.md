<div align="center">

# BlaiseBox-VF2:Hailo8

*Hyper-Tuned StarFive VisionFive 2 (JH7110) + Hailo-8 M.2 NPU Edge AI Inference Build*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BlaiseBox-VF2:Hailo8`** as a deterministic, low-power RISC-V edge AI inference node built around the **[StarFive VisionFive 2 v1.3B](https://www.starfivetech.com/en/site/boards)** (`StarFive JH7110`, 4× 2-Wide In-Order `SiFive U74-MC` harts @ `1.5 GHz`, `8GB` LPDDR4) running off microSD and paired with an onboard M.2 M-Key **Hailo-8 (`26 TOPS` INT8)** neural processing unit.

Within the `BrakerRak` Build Editions taxonomy, **`BlaiseBox`** is the dedicated edge AI node role (PostgreSQL, Mosquitto, and NFS-Ganesha cleanly disabled) and **`Hailo8`** is the discrete Hailo-8 (`1e60:2864`) accelerator edition. Unlike PCIe Gen3 ×4 x86 hosts, the VisionFive 2 connects its M.2 slot over **PCIe Gen2 ×1 (`4.0 Gb/s`)** and pairs it with 2-wide in-order RISC-V cores sharing a `2 MB` L2 cache—turning default mixed-model inference into a PCIe weight-reload and CPU 0 interrupt-collision bottleneck.

`BlaiseBox-VF2:Hailo8` aligns every layer from PCIe bus transactions to HailoRT async burst scheduling:
* **PCIe Gen2 ×1 Bus & Driver Unlock:** Keeps Hailo-8 pinned in PCIe `D0` (`no_power_mode=Y`, slashing `VDevice::create()` open latency **`8.0×`** from `13.81 ms` → `1.73 ms`), silences `dmesg` info spam (`o_dbg=3`), retains native `Sv39` 4 KB userspace vDMA (`force_allocation_from_driver=0`, `force_desc_page_size=0`), and raises endpoint `MaxReadReq` (`MRRS`) `512 B → 4096 B` (`+2.3%` on 3-context `yolov8m`, `0` AER errors).
* **Mixed-Pipeline Burst Scheduling & Zero-Copy `DmaMappedBuffer`:** Amortizing PCIe Gen2 ×1 HEF weight reloads via `batch_size = 4..8` with Little's Law-matched `inflight = batch_size` and pre-pinned `DmaMappedBuffer` pools (`-19.8%` kernel sys CPU) multiplies concurrent mixed-model throughput **`2.18×–5.39×`** while simultaneously **reducing p50/p99 latency** (`-12.2%` p99 and `-70%` variance on 4-model remote inference).
* **3-Way SiFive PLIC IRQ Isolation:** Eliminates stock `CPU 0` interrupt pileups by steering `eth0` (`PLIC IRQ 15–17`) to **`CPU 3`** and `dw-mci` microSD (`PLIC IRQ 65, 73`) to **`CPU 2`**, leaving **`CPU 0`** solely for Hailo-8 PCIe1 MSI completions and **`CPU 1`** free for inference dispatch and host NMS—cutting `yolov5n_seg` p99 under simultaneous SD + NIC contention storms by **`-88.5%` (`8.7×` recovery: `3,767 ms → 434 ms`)** even at identical `batch=1`.
* **In-Order `U74`-Optimal `starfive-dwmac` 1GbE Stack:** Pairs `1024/1024` hardware rings, `99 µs` RX / `500 µs` TX coalescing, `RPS=0 / XPS=0` (avoiding 2 MB L2 cross-core IPI thrashing), and L2-aware `2 MiB` TCP buffers for `Linux 6.12.5-starfive` (`cubic` + `pfifo_fast`), cutting LAN ping RTT `-34.6%` (`-68.2%` jitter) and sustaining **`301.6 FPS` (`937.0 Mbps` = `99.3%` 1GbE wire saturation)** on remote face-detection + Re-ID cascades with zero GMAC overflows.
* **microSD Flash Longevity & Headless Daemon Stripping:** Enforces `scheduler=none`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=512` (ordered cleanly for Linux `6.12` `blk-sysfs`), `ext4 noatime,nodiratime,commit=60`, `8 MiB / 32 MiB` byte-bounded dirty writeback, `32 MiB` `journald`, global `HAILORT_LOGGER_PATH=NONE`, and strips non-AI daemons including StarFive's broken `isp-ctrl` polling loop (`17 → 11` services, `-24.1%` idle cycles, `-29.1%` idle ctx-sw).

*For the full experimental methodology, ablation matrices, and six root-cause postmortems, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe Gen2 ×1 & 3-Way PLIC IRQ Topology

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | StarFive VisionFive 2 v1.3B (`StarFive JH7110`) | OpenSBI + U-Boot SPI flash boot, headless Debian 13 (`trixie`), `multi-user.target` |
| **CPU Complex** | 4× `SiFive U74-MC` @ `1.5 GHz` (locked `performance`) | 2-Wide In-Order, `Sv39` MMU, `rv64imafdc_zicntr_zicsr_zifencei_zihpm_zca_zcd_zba_zbb` |
| **Cache Hierarchy** | `32 KB L1I + 32 KB L1D` per hart / `2 MB` Shared L2 (`CCACHE`) | Shared L2 + SBI PMU (`cycles`, `instructions`, `context-switches`, `cpu-migrations`) |
| **System Memory** | `8 GB` LPDDR4 (`7,890 MiB` usable, `1.5 GiB` CMA) | `301 MiB` quiescent post-boot footprint (`7,588 MiB` available, `0` swap) |
| **OS & Model Storage** | `128 GB` microSD (`mmcblk1`, `DW MMC` 50 MHz HS 4-bit) | `25 MB/s` bus ceiling; `mmcblk1p4` `ext4` (`noatime,nodiratime,commit=60`, `sched=none`, `ra=512 KiB`) |
| **AI Accelerator (PCIe1)** | **Hailo-8 M.2 (`1e60:2864`, 26 TOPS INT8)** | `0001:01:00.0` behind PLDA XpressRich-AXI (`0001:00:00.0`), Gen2 ×1 (`5.0 GT/s`, `MaxPayload 128 B`, **`MaxReadReq 4096 B`**), FW & HailoRT `4.24.0`, NN Core `400 MHz` |
| **USB 3.0 Controller (PCIe0)** | VIA `VL805` xHCI (`0000:01:00.0`, Gen2 ×1) | Independent root complex from Hailo-8; available for USB cameras or sensor peripherals |
| **Primary Network (`eth0`)** | `starfive-dwmac` (`stmmac` + `Motorcomm YT8531` GbE PHY) | `1000Mb/s` Full Duplex (`NetworkManager`), `1024/1024` rings, `rx-usecs=99` / `tx-usecs=500`, `RPS=0`, `PLIC IRQ 15–17 → CPU 3` |
| **Hardware Telemetry** | `sfctemp` (`hwmon0`) + Hailo-8 dual die `TS0`/`TS1` | `JH7110` die `35.3–36.7 °C` & Hailo-8 `TS0/TS1` `23.0–26.0 °C` across continuous 60 s inference |

### 4-Hart Core Partitioning & 3-Way PLIC IRQ Map
On a 4-hart in-order SoC, allowing all peripheral interrupts to default onto `CPU 0` creates severe scheduling and cache collisions whenever microSD writes or 1GbE frame ingress overlap with Hailo-8 inference:

| SiFive U74 Hart | Dedicated Subsystem Role | Pinned IRQ / Affinity Mechanism |
| :--- | :--- | :--- |
| **`CPU 0`** | **Hailo-8 PCIe1 MSI Completions** | PLDA `9c0000000.pcie` PCI-MSI parent funnel (isolated from NIC & SD IRQs) |
| **`CPU 1`** | **Primary Inference Dispatch & Host NMS** | Inference process (`taskset -c 1,2`); zero hardware IRQ preemption |
| **`CPU 2`** | **microSD (`dw-mci`) Interrupts + Secondary Compute** | `/proc/irq/{65,73}/smp_affinity_list = 2` (`rq_affinity=2` local completions) |
| **`CPU 3`** | **1GbE `eth0` Hardirq + NAPI Softirq** | `/proc/irq/{15,16,17}/smp_affinity_list = 3` (`RPS=0`, `XPS=0` for L2 locality) |

---

## 3. Six-Layer `BlaiseBox-VF2:Hailo8` Tuning Stack

All six layers below are compiled and applied idempotently (`[OK]` / `[SKIP]`) by [blaisebox-vf2-hailo8.sh](../../../../../src/deeptune/blaisebox-vf2-hailo8.sh):

### A. `hailo_pci` Driver, PCIe `MRRS=4096 B` & HailoRT SD-Wear Guard
* **`/etc/modprobe.d/95-blaisebox-vf2-hailo8.conf`:** Sets `options hailo_pci no_power_mode=Y o_dbg=3 force_allocation_from_driver=0 force_desc_page_size=0`. Holding PCIe `D0` eliminates the `~12 ms` D3 wake penalty on every `VDevice::create()` (`13.81 ms → 1.73 ms`, **`8.0×`** faster). Both `force_desc_page_size > 4096` (fails probe on `Sv39` 4 KB kernels) and `force_allocation_from_driver=2` (uncached CMA slows D2H `-1.5%`) are explicitly kept at `0`.
* **PCIe `MaxReadReq = 4096 B`:** Applied on boot via `setpci -s 0001:01:00.0 CAP_EXP+0x08.w` (bitmasking only bits `14:12` to `5` while leaving `MaxPayload=128 B` untouched).
* **Global SD-Wear Log Guard (`/etc/profile.d/95-blaisebox-hailo8.sh` & `/etc/environment.d/95-blaisebox-hailo8.conf`):** Exports `HAILORT_LOGGER_PATH=NONE` and `HAILO_MONITOR=0` so HailoRT never emits `./hailort.log` write bursts onto microSD.

### B. Mixed-Pipeline Burst Scheduling & `DmaMappedBuffer` Design Rules
For application workloads sharing the Hailo-8 across multiple `.hef` models over VF2's PCIe Gen2 ×1 link:
1. **Use `HAILO_SCHEDULING_ALGORITHM_ROUND_ROBIN` with `batch_size = 4..8`:** Never leave multi-model services at `batch_size = 1`, which wastes `> 85%` of wall time reloading HEF weights across PCIe Gen2 ×1. Use `batch_size = 4` for latency-sensitive 4-model pipelines (`~320 ms` p50, `2.2×` FPS) and `batch_size = 8` for high-throughput 2–3-model pipelines (`~270 ms` p50, `3.3×–4.1×` FPS).
2. **Match `inflight = batch_size` (Little's Law):** Queuing `2 × batch_size` frames per stream doubles queueing latency with zero throughput gain.
3. **Pre-Map Tensor Pools with `DmaMappedBuffer`:** Eliminates per-frame non-coherent DMA mapping churn (`-19.8%` kernel `sys` CPU, `-7.6%` instructions).
4. **Keep `HAILO_POWER_MODE_PERFORMANCE`:** `ultra_performance` yields `< 0.2%` gain behind PCIe Gen2 ×1 while running warmer; `performance` holds the NPU die at `24–26 °C`.
5. **Stage `.hef` Models in `tmpfs` (or Pre-Load Once):** Reading a 30 MB `.hef` cold from microSD takes `1.31 s` (`1.52 s` untuned); once loaded into HailoRT, all runtime traffic stays in LPDDR4.

### C. 3-Way PLIC IRQ Isolation & `starfive-dwmac` NIC Stack
* **`blaisebox-vf2-hailo8-tune.service` (`/usr/local/sbin/blaisebox-vf2-hailo8-tune.sh`):**
  * Locks all 4 U74 harts to `performance` (`1.5 GHz`).
  * Pins `dw-mci` IRQs → `CPU 2` and `eth0` IRQs → `CPU 3`.
  * Configures `ethtool -G eth0 rx 1024 tx 1024`, `ethtool -C eth0 rx-usecs 100 tx-usecs 500 tx-frames 25`, `txqueuelen 1000`, and explicitly zeroes `rps_cpus=0`, `rps_flow_cnt=0`, and `xps_cpus=0` to prevent L2 thrashing on the 2-wide in-order U74 cores.
* **L2-Aware TCP Sysctls (`/etc/sysctl.d/96-blaisebox-vf2-hailo8.conf`):** `net.core.rmem_max = net.core.wmem_max = 2097152` (`2 MiB`), `net.ipv4.tcp_rmem = 4096 131072 2097152`, `net.ipv4.tcp_wmem = 4096 65536 2097152`, `net.ipv4.tcp_limit_output_bytes = 1048576`, `net.ipv4.tcp_slow_start_after_idle = 0`, `net.core.netdev_budget = 600`, `net.core.netdev_max_backlog = 4096`.

### D. microSD Queue, Writeback & Linux 6.12 `blk-sysfs` Ordering Guard
* **Udev Rule (`/etc/udev/rules.d/61-blaisebox-vf2-sd-tune.rules`):** Applies `scheduler="none"`, `rq_affinity="2"`, `add_random="0"`, and **`read_ahead_kb="512"` strictly LAST** (Linux `6.12` `queue_limits_commit_update()` silently resets `read_ahead_kb` to `128` if `add_random` is written afterward).
* **Byte-Bounded VM Writeback (`/etc/sysctl.d/96-blaisebox-vf2-hailo8.conf`):** `vm.dirty_background_bytes = 8388608` (`8 MiB`), `vm.dirty_bytes = 33554432` (`32 MiB`), `vm.dirty_writeback_centisecs = 100`, `vm.dirty_expire_centisecs = 500`, `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 65536`, `vm.swappiness = 1` — preventing 40–80 s flush stalls on a `19 MB/s` microSD bus.
* **Filesystem & Journal Guard:** Remounts `/` (`mmcblk1p4` `ext4`) with `noatime,nodiratime,commit=60` and caps persistent `systemd-journald` to `32M` (`SyncIntervalSec=30s`).

### E. "Race Car" Bloat Strip, Kernel Module Blacklist & Zombie `isp-ctrl` Reaping
* **Package & Artifact Purge:** Installs `/etc/dpkg/dpkg.cfg.d/01-blaisebox-nodoc`, purges `214` non-AI packages (StarFive PowerVR GPU `img-pvr-rogue`, VPU `vpu-modules-*`, camera ISP `v4l2test`/`/opt/ISP`, audio/BT/Wi-Fi, Docker/containerd/registry, Mesa OpenCL/LLVM-19/Clang, GNOME PIM, Exim4, LVM2/XFS/SAN, AppArmor, compile-only toolchains, and legacy Debian 12 ABI orphans), scrubs StarFive desktop vars from `/etc/environment`, trims manpages/docs/non-EN locales, and ensures `ethtool`, `pciutils`, `gdisk`, and `cloud-guest-utils`. Shrinks rootfs **`2.5 GiB → 648 MiB` (`-74.1%`)** and packages **`544 → 330`**.
* **Kernel Module Blacklist (`/etc/modprobe.d/95-blaisebox-vf2-racecar-blacklist.conf`):** Blacklists and live-unloads `vdec`, `venc`, `jpu`, `stf_vin`, `stf_isp`, `pvrsrvkm`, `dm_mod`, `bluetooth`, `btusb`, `cfg80211`, `mac80211`, `snd*`, and `uvcvideo`, leaving **`hailo_pci` as the sole loaded kernel module (`lsmod = 1`)**.
* **Daemon, Socket & Timer Strip:** Reaps `isp-ctrl.service` (`SIGKILL` + SysV removal), removes `/etc/systemd/system/expand-disk.service` (delegating 100% rootfs expansion cleanly to `brakerbox-firstboot.service`), and masks `exim4`, `docker*`, `containerd`, `apparmor`, `lvm2*`, `networking`, `cron`, `getty@tty1`, `dm-event`/`rfkill`/`uuidd` sockets, and `exim4`/`xfs`/`dpkg-db-backup`/`fstrim`/`logrotate`/`man-db`/`e2scrub` timers while strictly preserving `NetworkManager`, `ssh`, and `serial-getty@ttyS0`. Cuts running services **`17 → 9`**, active timers **`6 → 1`**, idle cycles `-24.1%`, and idle context switches `-29.1%`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-19` Characterization Log)

> **Testbed & Methodology Note:** All local single-model and mixed-pipeline benchmarks ran directly on bare-metal `StarFive VisionFive 2 v1.3B` (`Linux 6.12.5-starfive riscv64`, `8GB` LPDDR4, `128GB` microSD, `Hailo-8` FW/HailoRT `4.24.0`). All remote multi-stream wire-fed inference, `iperf3`, contention storm, and 60-second soak benchmarks were driven over switched 1GbE from an x86_64 `MuleBox` load generator (`Intel Core i9-9900K` 8C/16T, `32GB` DDR4, `2.5GbE` NIC).

### A. Single-Model Hailo-8 Reference Ceilings (`hailortcli run`, `batch=1`, `performance`, Official Model Zoo v2.14.0)

| Model (`.hef`, Contexts) | Stream FPS | HW-Only FPS | HW Latency | Overall Latency | Primary Bottleneck |
| :--- | ---: | ---: | ---: | ---: | :--- |
| `arcface_mobilefacenet` *(3.4 MB, 1-ctx)* | **3,455.17** | 3,449.40 | 1.30 ms | 1.51 ms | Compute / DMA dispatch |
| `resnet_v1_50` *(18.0 MB, 1-ctx)* | **1,358.16** | 1,353.40 | 3.11 ms | 3.50 ms | Compute-bound |
| `scrfd_2.5g` *(3.1 MB, 1-ctx)* | **188.87** | 193.09 | 4.83 ms | 7.55 ms | H2D Gen2 ×1 (`232 MB/s`) |
| `scdepthv3` *(13.0 MB, 1-ctx)* | **111.07** | 112.07 | 10.10 ms | 10.97 ms | Compute + D2H |
| `yolov8s_pose` *(9.9 MB, 1-ctx)* | **98.42** | 102.27 | 9.32 ms | 13.25 ms | Duplex DMA (`259 MB/s`) |
| `yolov8n` *(5.0 MB, 1-ctx)* | **68.48** | 115.77 | 7.28 ms | 28.69 ms | U74 host-NMS ceiling |
| `yolov8s` *(11.0 MB, 1-ctx)* | **68.02** | 115.02 | 8.16 ms | 29.54 ms | U74 host-NMS ceiling (same FPS as `8n`!) |
| `yolov5n_seg` *(3.8 MB, 1-ctx, 7.95 MB/f)* | **31.75** *(33.94 HW @ MRRS=4K)* | 33.94 | 28.23 ms | 41.81 ms | PCIe Gen2 ×1 D2H (`270 MB/s`) |
| `yolov8m` *(30.0 MB, 3-ctx)* | **10.73** (`bs=1`) → **25.42** (`bs=16`) | 10.91 (`bs=1`, MRRS=4K) | 70.64 ms | 91.57 ms | **2.37×** via batching over Gen2 ×1 |

### B. Local Mixed-Pipeline Scaling (`VDevice` Round-Robin, `DmaMappedBuffer`, `MRRS=4096 B`)

| Concurrent Pipeline | Untuned (`bs=1, inf=2`) | Tuned Balanced (`bs=4, inf=4`) | Tuned High-Throughput (`bs=8, inf=8`) | Max-Batch / Asymmetric |
| :--- | :--- | :--- | :--- | :--- |
| **Mix-3** *(yolov8s + resnet50 + scdepthv3)* | 22.30 FPS *(p50 267.7 ms)* | **63.33 FPS (`2.84×`)** *(p50 189.2 ms [-29.4%])* | **92.17 FPS (`4.13×`)** *(p50 258.7 ms [-3.4%])* | **119.88 FPS (`5.39×`)** *(bs=16)* · **120.00 FPS** *(asym 4/16/8)* |
| **Mix-4** *(+ yolov5n_seg)* | 23.20 FPS *(p50 343.3 ms)* | **51.17 FPS (`2.21×`)** *(p50 312.8 ms [-8.9%])* | **64.17 FPS (`2.77×`)** *(158.3 MB/s DMA)* | — |
| **Mix-2 Heavy** *(yolov8m + yolov8s_pose)* | 15.25 FPS *(p50 262.7 ms)* | **31.88 FPS (`2.09×`)** | **38.00 FPS (`2.49×`)** | — |
| **Cascade-2** *(scrfd_2.5g + arcface)* | 89.80 FPS *(p50 44.2 ms)* | — | **275.17 FPS (`3.06×`, -19.8% sys CPU)** | — |

### C. Remote Wire-Fed Inference & Contention Storm Validation (`MuleBox → VF2` over 1GbE)

| Scenario (Raw Frame Wire Ingress, 15 s steady-state / 60 s Soak) | Aggregate FPS | Wire TX | Latency (`p50` / `p99`) | Verified Delta vs. Untuned |
| :--- | ---: | ---: | :--- | :--- |
| **Untuned Mix-4 Uncontended (`bs=1`)** | 22.80 | 16.27 MB/s | 349.1 ms / 366.9–371.8 ms *(σ 5.3–5.8 ms)* | Baseline |
| **Tuned Mix-4 Uncontended (`bs=4, inf=4`)** | **49.60** | **35.40 MB/s** | **319.7 ms / 325.9–326.3 ms *(σ 1.6–1.9 ms)*** | **`2.18×` FPS, `-12.2%` p99, `-70%` variance, 0 errors** |
| **Tuned Mix-4 High-Rate (`bs=8, inf=8`)** | **62.13** | **44.47 MB/s** | 512.8 ms / 521–554 ms | **`2.73×` FPS** (`356 Mbps`), 0 errors |
| **Untuned Mix-4 Storm (`bs=1` + SD `fio` + `iperf3`)** | 17.07 | 10.97 MB/s | `yolov5n_seg`: **3,767.3 ms p99** *(2.47 FPS)* | Severe CPU 0 IRQ + GMAC overflow collapse |
| **Tuned OS/IRQ Parity Storm (`bs=1` + SD `fio` + `iperf3`)** | **19.27** | 13.70 MB/s | `yolov5n_seg`: **434.3 ms p99** *(5.00 FPS)* | **`-88.5%` (`8.7×`) p99 drop from pure OS/IRQ isolation** |
| **Full-Stack Tuned Mix-4 Storm (`bs=4, inf=4` + `fio` + `iperf3`)** | **41.93** | **30.09 MB/s** | `yolov8s` 710.6 ms / `yolov5n_seg` 2,074.9 ms *(9.0 FPS)* | **`2.46×` storm FPS (`2.74×` wire TX), `3.64×` seg FPS** |
| **Tuned Mix-3 Remote (`bs=8, inf=8`, 60 s Soak)** | **88.37** | **47.85 MB/s** | **270.4 ms / 279.0–294.3 ms** *(σ 2.4–6.2 ms)* | **5,302 frames, 0 errors, `TS0 max 26.04 °C`, `0` GMAC overflows** |
| **Tuned Cascade-2 Remote (`scrfd + arcface`, `bs=8, inf=8`)** | **301.60** | **117.13 MB/s** | `88.8` face-det + `212.8` Re-ID FPS | **`937.0 Mbps` (`99.3%` 1GbE line rate!), 0/4,524 errors** |

### D. Storage, Network, Idle Footprint & Cold-Boot Summary
* **microSD (`mmcblk1p4` `ext4`):** Cold 30 MB `yolov8m.hef` read **`1,517 → 1,314 ms` (`-13.4%`)**, 4K random read p99 **`14.5 → 8.16 ms` (`-43.7%`)**, 4K random write **`4.88 → 5.41 MB/s` (`+10.9%`), p99 `37.0 → 14.75 ms` (`-60.3%`)**.
* **1GbE `eth0` (`starfive-dwmac`):** Ping RTT **`0.402 → 0.263 ms` (`-34.6%`, max `-63.3%`, jitter `-68.2%`)**, 1-stream `941 Mbps`, GMAC RX overflows cut `-77%` under `iperf3` and **`0`** across the 60 s Mix-3 soak (`245,846` IRQs 100% on `CPU 3`).
* **Hailo-8 `VDevice` Open Latency:** **`13.81 ms → 1.73 ms` (`8.0×` faster)** via `no_power_mode=Y` (`1.77 ms` verified immediately post-cold-boot).
* **Cold-Boot, Race-Car Golden Image & Day-1 ORT:** Full cold power-cycle boot in **`28.94 s`** (`multi-user.target` in `18.64 s`), **`9` running services** (only `:22` listening), **`1` loaded kernel module (`hailo_pci`)**, **`648 MiB` rootfs** (`330` packages), **`218 MiB` `zstd -19` golden appliance image** (`drewvlabs-blaisebox-vf2-hailo8-debian-13-riscv64.img.zst`), **`7/7 [PASS]`** Day-1 ORT (`ORT-01`..`ORT-06` + `ORT-D1_HAILO_RUNTIME`), and **`87.50 FPS`** post-boot remote Mix-3 sanity verification. *(Hardware note: StarFive VisionFive 2 with an active M.2 Hailo-8 may stall on software warm `systemctl reboot`; perform a full power cycle when rebooting bare-metal nodes.)*

---

## 5. Installation & Reproducibility

*See the [BrakerRak README](../../../../../README.md) for CLI installation and `rvdk mods/hailo` prebuilt catalog bundle details.*

### Quickstart Bootstrap (Or Flash Pre-Built Golden Image)
```bash
# Option A: Flash the 218 MiB race-car golden microSD image directly
brakerrak flash vf2-hailo8 sd <disk> --from-staging --ssh-key auto

# Option B: Converge an existing StarFive VisionFive 2 Debian node from scratch
#           (RVDK Day-0 JH7110 BSP + RVDK --tune ai + RVDK mods/hailo + Race-Car DeepTune)
sudo brakerrak --role blaisebox --tune hailo8 --media sd --hostname blaisebox-vf2

# Verify Pass-2 idempotency (100% [SKIP]) and inspect live hardware state
sudo brakerrak --role blaisebox --tune hailo8 --media sd --hostname blaisebox-vf2 --no-apt-update
sudo brakerrak deeptune --role blaisebox --tune hailo8 --status

# After cold power cycle, capture Day-1 Operational Readiness Test (ORT) & CTD provenance snapshot
sudo brakerrak ort --stage day1-post-forge
```

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BlaiseBox-VF2:Hailo8 Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="blaisebox"
TARGET_HOSTNAME="blaisebox-vf2"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="sd"
ADMIN_USER="user"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="ai:hailo"
BRAKERRAK_EDITION="hailo8"
PIGEON_ROLE="pigeoneer"

# Edge AI Node Profile (Data Broker Services Disabled)
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="false"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="false"
```

#### 2. `/etc/modprobe.d/95-blaisebox-vf2-hailo8.conf`
```conf
# DREW-V Labs // BlaiseBox-VF2:Hailo8 Kernel Driver Tuning
# - no_power_mode=Y: disables PCIe D0->D3 sleep (cuts VDevice open 13.8ms -> 1.7ms)
# - o_dbg=3: errors only (prevents dmesg spam on bursty inference sessions)
# - force_allocation_from_driver=0 & force_desc_page_size=0: native Sv39 4KB userspace vDMA
options hailo_pci no_power_mode=Y o_dbg=3 force_allocation_from_driver=0 force_desc_page_size=0
```

#### 3. `/etc/sysctl.d/96-blaisebox-vf2-hailo8.conf`
```ini
# DREW-V Labs // BlaiseBox-VF2:Hailo8 Kernel VM & Network Tuning
# Target: StarFive VisionFive 2 (JH7110 4x U74 @ 1.5GHz, 2MB L2, SD + Hailo-8 PCIe Gen2 x1)
# Bounded microSD dirty writeback (prevents 40s-80s 19MB/s flush stalls)
vm.dirty_background_bytes = 8388608
vm.dirty_bytes = 33554432
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1

# L2-cache-aware 1GbE TCP buffers for CUBIC + pfifo_fast (Linux 6.12.5-starfive)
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
# DREW-V Labs // BlaiseBox-VF2:Hailo8 microSD Queue Tuning
# Proven on DW MMC 50MHz HS SDXC: -13.4% cold 30MB HEF load, -43.7% 4K read p99, -60.3% 4K write p99
# Order matters on Linux 6.12+: add_random resets read_ahead_kb via queue_limits_commit_update, so read_ahead_kb is last.
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
```

#### 5. `/usr/local/sbin/blaisebox-vf2-hailo8-tune.sh` *(invoked by `blaisebox-vf2-hailo8-tune.service`)*
```bash
#!/usr/bin/env bash
# DREW-V Labs // BlaiseBox-VF2:Hailo8 Boot-Persistent PCIe, IRQ, NIC, SD & CPU Governor Tune
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock all 4x SiFive U74 harts to 1.5 GHz performance governor
for gov in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
    [[ -w "$gov" ]] && echo performance > "$gov" 2>/dev/null || true
done

# 2. Raise Hailo-8 (1e60:2864) PCIe MaxReadReq (MRRS) 512B -> 4096B (preserving MaxPayload=128B)
if command -v setpci >/dev/null 2>&1; then
    for dev in /sys/bus/pci/devices/*; do
        [[ -r "${dev}/vendor" && -r "${dev}/device" ]] || continue
        v="$(tr -d '[:space:]' < "${dev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        d="$(tr -d '[:space:]' < "${dev}/device" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$v" == "0x1e60" && "$d" == "0x2864" ]]; then
            bdf="$(basename "$dev")"
            orig="$(setpci -s "$bdf" CAP_EXP+0x08.w 2>/dev/null || true)"
            if [[ "$orig" =~ ^[0-9a-fA-F]{4}$ ]]; then
                val="$(printf '%04x' $(( (5 << 12) | (0x${orig} & 0x0FFF) )))"
                [[ "${orig,,}" != "${val,,}" ]] && setpci -s "$bdf" CAP_EXP+0x08.w="$val" 2>/dev/null || true
            fi
        fi
    done
fi

# 3. Apply SD root mount & block queue guard on boot (read_ahead_kb LAST for Linux 6.12+)
root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
if [[ "$root_src" == /dev/mmcblk* && "$root_fstype" == "ext4" ]]; then
    mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
fi
for mmc in /sys/block/mmcblk[0-9]*; do
    [[ -d "${mmc}/queue" ]] || continue
    [[ -w "${mmc}/queue/scheduler" ]] && echo none > "${mmc}/queue/scheduler" 2>/dev/null || true
    [[ -w "${mmc}/queue/rq_affinity" ]] && echo 2 > "${mmc}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${mmc}/queue/add_random" ]] && echo 0 > "${mmc}/queue/add_random" 2>/dev/null || true
    [[ -w "${mmc}/queue/read_ahead_kb" ]] && echo 512 > "${mmc}/queue/read_ahead_kb" 2>/dev/null || true
done

# 4. 3-Way SiFive PLIC IRQ Isolation:
#    CPU 0 = Hailo-8 PCIe1 MSI | CPU 1 = Inference Compute | CPU 2 = dw-mci SD | CPU 3 = eth0 GbE
while IFS= read -r sd_irq; do
    [[ -n "$sd_irq" && -w "/proc/irq/${sd_irq}/smp_affinity_list" ]] || continue
    echo 2 > "/proc/irq/${sd_irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk '$0 ~ /dw-mci/ {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)

NIC=""
for _ in $(seq 1 15); do
    NIC="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
    if [[ -z "$NIC" ]]; then
        for cand in eth0 end0; do
            [[ -d "/sys/class/net/${cand}" ]] && { NIC="$cand"; break; }
        done
    fi
    [[ -n "$NIC" && "$(cat "/sys/class/net/${NIC}/operstate" 2>/dev/null || true)" == "up" ]] && break
    sleep 1
done
[[ -n "$NIC" && -d "/sys/class/net/${NIC}" ]] || exit 0

while IFS= read -r nic_irq; do
    [[ -n "$nic_irq" && -w "/proc/irq/${nic_irq}/smp_affinity_list" ]] || continue
    echo 3 > "/proc/irq/${nic_irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk -v nic="$NIC" '$NF == nic {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)

# 5. starfive-dwmac 1024-entry rings, U74-optimal coalescing (100us RX / 500us TX) & RPS/XPS=0
if command -v ethtool >/dev/null 2>&1; then
    ethtool -G "$NIC" rx 1024 tx 1024 2>/dev/null || true
    ethtool -C "$NIC" rx-usecs 100 tx-usecs 500 tx-frames 25 2>/dev/null || true
fi
ip link set dev "$NIC" txqueuelen 1000 2>/dev/null || true
for rps in /sys/class/net/"$NIC"/queues/rx-*/rps_cpus; do [[ -w "$rps" ]] && echo 0 > "$rps" 2>/dev/null || true; done
for rfc in /sys/class/net/"$NIC"/queues/rx-*/rps_flow_cnt; do [[ -w "$rfc" ]] && echo 0 > "$rfc" 2>/dev/null || true; done
for xps in /sys/class/net/"$NIC"/queues/tx-*/xps_cpus; do [[ -w "$xps" ]] && echo 0 > "$xps" 2>/dev/null || true; done
```

#### 6. Reference HailoRT C++17 Mixed-Pipeline Pattern (`VDevice` + `DmaMappedBuffer`)
```cpp
// Pin inference process off Hailo MSI (CPU 0) and eth0 (CPU 3):
//   HAILORT_LOGGER_PATH=NONE HAILO_MONITOR=0 taskset -c 1,2 ./your_inference_service
hailo_vdevice_params_t vparams{};
hailo_init_vdevice_params(&vparams);
vparams.device_count = 1;
vparams.scheduling_algorithm = HAILO_SCHEDULING_ALGORITHM_ROUND_ROBIN;
auto vdevice = hailort::VDevice::create(vparams).release();

// For each concurrent .hef model in the mixed pipeline:
auto infer_model = vdevice->create_infer_model(hef_path).release();
infer_model->set_batch_size(batch_size);                 // 4 (low-latency) or 8 (high-throughput)
infer_model->set_power_mode(HAILO_POWER_MODE_PERFORMANCE);
auto configured = infer_model->configure().release();

// Pre-map reusable page-aligned tensor buffers (cuts kernel sys CPU ~20% on Sv39 non-coherent DMA):
void *aligned_in = std::aligned_alloc(4096, ((in_bytes + 4095) / 4096) * 4096);
auto dma_in = hailort::DmaMappedBuffer::create(
    *vdevice, aligned_in, in_bytes, HAILO_DMA_BUFFER_DIRECTION_H2D).release();
// Match per-stream inflight queue depth == batch_size (Little's Law latency optimum).
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
