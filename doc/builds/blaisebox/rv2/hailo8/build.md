<div align="center">

# BlaiseBox-RV2:Hailo8

*Hyper-Tuned Orange Pi RV2 (SpacemiT K1 / Ky X1) + Hailo-8 M.2 NPU Edge AI Inference Build*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BlaiseBox-RV2:Hailo8`** as a high-throughput, dual-cluster RISC-V edge AI inference node built around the **[Orange Pi RV2](http://www.orangepi.org/html/hardWare/computerAndMicrocontrollers/details/Orange-Pi-RV2.html)** (`SpacemiT K1 / Ky X1`, 8× 2-Wide In-Order `X60` harts @ `1.6 GHz`, `8GB` LPDDR4X) running off UHS-I SDR104 microSD and paired with a discrete M.2 **Hailo-8 (`26 TOPS` INT8)** neural processing unit over **PCIe Gen2 ×2 (`8.0 Gb/s`)**.

Within the `BrakerRak` Build Editions taxonomy, **`BlaiseBox`** is the dedicated edge AI node role (PostgreSQL, Mosquitto, and NFS-Ganesha cleanly disabled) and **`Hailo8`** is the discrete Hailo-8 (`1e60:2864`) accelerator edition. Where `BlaiseBox-VF2:Hailo8` is constrained by PCIe Gen2 ×1 (`4.0 Gb/s`) and 4 harts, `BlaiseBox-RV2:Hailo8` doubles both PCIe lane width (**Gen2 ×2, `~880–905 MB/s` usable duplex DMA**) and hart count (**8× `X60` across two `512 KB` L2 clusters**) — unlocking `2.2×–3.7×` higher raw NPU and mixed-pipeline throughput while demanding strict dual-cluster cache isolation and `x1_emac` checksum/DMA offloading.

`BlaiseBox-RV2:Hailo8` aligns every hardware and software layer from compiler ABI to dual-cluster PLIC IRQ steering:
* **PCIe Gen2 ×2 Bus, `hailo_pci` D0 Persistence & Fixed RV64GC HailoRT `4.24.0`:** Holds Hailo-8 permanently in PCIe `D0` (`no_power_mode=Y`, slashing `VDevice::create()` open latency **`6.03×`–`6.21×`** from `12.95 ms → 2.09–2.15 ms`), quiets driver logs (`o_dbg=3`, down from stock `5`), retains native `Sv39` 4 KB userspace vDMA (`force_allocation_from_driver=0`, `force_desc_page_size=0`, preserving the `384 MiB` CMA pool), raises endpoint `MaxReadReq` (`MRRS`) `512 B → 4096 B` (`0` PCIe AER errors), and pairs with `rv64gc_zba_zbb_zbc_zbs`-compiled `libhailort.so.4.24.0` that eliminates the SpacemiT X60 misaligned RVV 1.0 `vse16.v` `SIGBUS` (`scause=6`) trap.
* **Non-OS M.2 NVMe Payload Masking (Zero Wipe):** On dual-M.2 Orange Pi RV2 nodes carrying a secondary NVMe drive (e.g., `1TB WD_BLACK SN7100` in PCIe1 `0001:01:00.0`), `BlaiseBox-RV2:Hailo8` automatically defaults `STORAGE_MEDIA=sd` when `/` is on microSD, unmounts/deactivates any non-OS LVM volumes, scrubs stale `/etc/fstab` entries, and unbinds PCIe class `0x010802` from the built-in `nvme` driver (`CONFIG_BLK_DEV_NVME=y`) at boot — freeing `64 MiB` HMB RAM, all `9` `nvme0q0..q8` MSI IRQs, and `2.28 GiB` of unused PG18 HugePages without writing a single byte to the NVMe drive.
* **Dual-Cluster `512 KB` L2 Isolation & `x1_emac` `GRO=off` + Intra-Cluster-1 RPS/RFS:** Stock RVDK places `hailo` (`CPU 0`), `end0` (`CPU 1` + RPS `0e`), and `mmc0` (`CPU 3`) inside Cluster 0's shared `512 KB L2_0`, causing `resnet50` to starve to `0.13 FPS` (`12.25 s` max latency) under contention storms. `BlaiseBox-RV2:Hailo8` dedicates **Cluster 0 (`CPU 0` Hailo MSI + `CPUs 1–3` inference compute)** exclusively to NPU work and steers **100% of Network + Storage I/O into Cluster 1 (`CPU 7` `end0` `GRO=off` + `CPUs 4–6` RPS `0x70` / `RFS=32768` + `CPU 4` `mmc0` SDR104)** with L2-aware `4 MiB` `cubic + fq_codel` TCP buffers — eliminating `61,380 → 0` 1-stream inbound TCP retransmits, lifting 4-stream bidir inbound to **`937 / 931 Mbps`**, and recovering storm-starved `resnet50` **`74.8×`–`138×`**.
* **Mixed-Pipeline Burst Scheduling & Zero-Copy `DmaMappedBuffer`:** Combining `batch_size = 4..8`, Little's Law-matched `inflight = batch_size`, Cluster-0 pinning (`taskset -c 1-3`, cutting tail jitter `~3×` vs. cross-cluster `4-7`), and pre-pinned `DmaMappedBuffer` pools (`-22.2%` kernel `sys` CPU, `-9.9%` cycles, `-12.0%` instructions) scales local Mix-3 **`6.56×` (`47.30 → 310.40 FPS`)**, sustains **`194.03 FPS` (`750.83 Mbps`)** across a continuous 60-second remote Mix-3 soak (`11,642` frames, `0` errors), and saturates **`393.13 FPS` (`928.37 Mbps` = `98.6%` 1GbE line rate)** on remote Cascade-2 face-detection + Re-ID pipelines.
* **SDR104 microSD Longevity & "Race Car" Footprint:** Applies `scheduler=none`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=512` (Linux `6.12+` safe ordering), `ext4 noatime,nodiratime,commit=60`, `16 MiB / 64 MiB` byte-bounded dirty writeback, `32 MiB` `journald`, global `HAILORT_LOGGER_PATH=NONE`, and strips DataBroker/compile/wireless bloat (`421 → 340` packages, `14 → 7` kmods, `951 MiB` rootfs, **`14.15 s` cold boot**, **`7/7 [PASS]`** Day-1 ORT with `0` kernel bus errors).

*For the full experimental methodology, RVV `SIGBUS` disassembly, ablation matrices, and root-cause postmortems, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe Gen2 ×2 & Dual-Cluster PLIC IRQ Topology

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | Orange Pi RV2 (`SpacemiT K1 / Ky X1`) | QSPI SPI flash OpenSBI + U-Boot boot, headless Debian 13 (`trixie`), `Linux 6.6.63-ky` (`PREEMPT`, `HZ=250`, `swiotlb=65536`) |
| **CPU Complex** | 8× `SpacemiT X60` @ `1.6 GHz` (locked `performance`) | 2-Wide In-Order, `Sv39` MMU, `rv64gcv_zba_zbb_zbc_zbs`, 2× 4-hart clusters (`cpu0–3` & `cpu4–7`) |
| **Cache Hierarchy** | `32 KB L1I + 32 KB L1D` per hart / `2× 512 KB` Cluster L2 | No L3/SLC; `riscv-pmu-sbi` (`Sscofpmf`) counts `cycles`, `instructions`, `L1-dcache-*`, `context-switches`, `cpu-migrations` |
| **System Memory** | `8 GB` LPDDR4X (`7,836 MiB` usable, `384 MiB` CMA, `0` HugePages) | `2 GiB DMA32 + 6 GiB Normal`; `322 MiB` quiescent post-boot footprint (`7,513 MiB` available, `0` swap) |
| **OS & Model Storage** | `64 GB` microSD (`mmcblk0`, `d4280000.sdh` UHS-I SDR104 @ `204.8 MHz`) | `87.4 MB/s` sequential cold HEF read; `mmcblk0p1` `ext4` (`noatime,nodiratime,commit=60`, `sched=none`, `ra=512 KiB`) |
| **AI Accelerator (PCIe2)** | **Hailo-8 M.2 (`1e60:2864`, 26 TOPS INT8)** | `0002:01:00.0` behind `SpacemiT X60 PCIe 2.0 x2` (`0002:00:00.0`), **Gen2 ×2 (`5.0 GT/s ×2`, `MaxPayload 128 B`, `MaxReadReq 4096 B`)**, FW & fixed `rv64gc` HailoRT `4.24.0` |
| **Secondary M.2 Slot (PCIe1)** | Masked / Unbound Non-OS NVMe (`0001:01:00.0`) | Built-in `nvme` driver unbound at boot when `/` is on `mmcblk*`; data untouched, `0` NVMe IRQs, `0` HMB RAM reserved |
| **Primary Network (`end0`)** | `x1_emac` (`cac80000.ethernet` + `Motorcomm` GbE PHY) | `1000Mb/s` Full Duplex (`NetworkManager`), **`GRO=off`**, `fq_codel`, `4 MiB` TCP, `IRQ 87 → CPU 7`, `RPS=0x70`, `RFS=32768` |
| **Hardware Telemetry** | `cluster0_thermal` / `cluster1_thermal` + Hailo-8 `TS0`/`TS1` | Idle SoC `34.4–34.7 °C` (`45.0 °C` peak in 60 s soak) & Hailo-8 `TS0/TS1` `24.0–26.2 °C` |

### 8-Hart Dual-Cluster Partitioning & PLIC IRQ Map
Because `SpacemiT K1` has **no shared L3 cache** and splits its 8 `X60` harts into two independent `512 KB` L2 domains, keeping NPU completions and inference dispatch inside Cluster 0 while isolating all 1GbE + SD interrupts inside Cluster 1 eliminates both `L2_0` cache eviction and cross-cluster bounce:

| Cluster (`512 KB L2`) | SpacemiT X60 Hart(s) | Dedicated Subsystem Role | Pinned IRQ / Affinity Mechanism |
| :--- | :--- | :--- | :--- |
| **Cluster 0 (`L2_0`)** | **`CPU 0`** | **Hailo-8 PCIe2 MSI Completions** | `PCI-MSI 268959744` (`IRQ 77` `hailo`, 100% isolated from NIC & SD) |
| **Cluster 0 (`L2_0`)** | **`CPUs 1–3`** | **Inference Dispatch & Host-CPU NMS** | Inference process (`taskset -c 1-3`); shares `L2_0` with `CPU 0` MSI (`~3×` lower tail jitter) |
| **Cluster 1 (`L2_1`)** | **`CPU 4`** | **microSD (`mmc0` SDR104) IRQs + RPS Worker** | `/proc/irq/102/smp_affinity_list = 4` (`rq_affinity=2` local completions) |
| **Cluster 1 (`L2_1`)** | **`CPUs 4–6`** | **Intra-Cluster-1 `NET_RX` RPS/RFS Softirq** | `rps_cpus = 70`, `rps_flow_cnt = 32768` (parallel `do_csum` inside `L2_1`) |
| **Cluster 1 (`L2_1`)** | **`CPU 7`** | **1GbE `end0` (`x1_emac`) Hardirq + NAPI** | `/proc/irq/87/smp_affinity_list = 7` (`ethtool -K end0 gro off`, `fq_codel`) |

---

## 3. Eight-Layer `BlaiseBox-RV2:Hailo8` Tuning Stack

All eight layers below are compiled and applied idempotently (`[OK]` / `[SKIP]`) by [blaisebox-rv2-hailo8.sh](../../../../../src/deeptune/blaisebox-rv2-hailo8.sh):

### A. `hailo_pci` Driver, PCIe `MRRS=4096 B` & HailoRT SD-Wear Guard
* **`/etc/modprobe.d/95-blaisebox-rv2-hailo8.conf`:** Removes any stale DataBroker `95-brakerbox-rv2-hailo-disable.conf` and applies `options hailo_pci no_power_mode=Y o_dbg=3 force_allocation_from_driver=0 force_desc_page_size=0`. Holding `D0` eliminates the `~10.8 ms` D3 wake penalty (`12.95 ms → 2.09–2.15 ms`, **`6.03×–6.21×`** faster); `force_desc_page_size=0` avoids the `Sv39` `-EINVAL` probe abort; `force_allocation_from_driver=0` protects the `384 MiB` CMA pool.
* **PCIe `MaxReadReq = 4096 B`:** Applied on boot via `setpci -s 0002:01:00.0 CAP_EXP+0x08.w` (bitmasking bits `14:12` to `5` while preserving `MaxPayload=128 B`; zero AER errors across all soaks).
* **Global SD-Wear Log Guard (`/etc/profile.d/95-blaisebox-hailo8.sh`, `/etc/environment.d/95-blaisebox-hailo8.conf`, `/etc/environment`):** Exports `HAILORT_LOGGER_PATH=NONE` and `HAILO_MONITOR=0` globally.

### B. Non-OS M.2 NVMe Masking & DataBroker State Cleanup (Zero Wipe)
* **`forge.sh` SD Auto-Default Guard:** Automatically defaults `STORAGE_MEDIA="sd"` for `blaisebox --tune hailo8|hailo8l` when `/` is on `/dev/mmcblk*` and no DB/NFS flags are set, ensuring `sudo brakerrak --role blaisebox --tune hailo8` never touches a seated NVMe payload in Stage 2.
* **Runtime & Boot Unbind (`CONFIG_BLK_DEV_NVME=y`):** Stops/disables leftover PG18/Ganesha/PigeonCoop units, unmounts `/mnt/nvme_pgdata` & `/mnt/nfs_vault`, deactivates `vg_braker`, scrubs `/etc/fstab`, zeroes `vm.nr_hugepages = 0` (`+2.28 GiB` RAM), and unbinds any non-OS PCIe NVMe function (`class 0x010802`) from `/sys/bus/pci/drivers/nvme/unbind` on every boot (`0` NVMe IRQs, `+64 MiB` HMB freed, NVMe data 100% intact).

### C. Mixed-Pipeline Burst Scheduling, Cluster-0 Pinning & `DmaMappedBuffer` Design Rules
1. **Use `HAILO_SCHEDULING_ALGORITHM_ROUND_ROBIN` with `batch_size = 4..8`:** Multi-model `batch_size = 1` wastes `> 75%` of wall time reloading HEF weights across PCIe Gen2 ×2. Use `batch_size = 4` for low-latency 4-model pipelines (`132.6 ms` remote p50, `2.42×` FPS) and `batch_size = 8` for high-throughput 3–4-model pipelines (`194.0 FPS` remote Mix-3, `153.9 FPS` remote Mix-4).
2. **Match `inflight = batch_size` (Little's Law):** Doubling `inflight = 2 × batch_size` on `Mix-3 bs=4` produced `0.0%` FPS gain while doubling p50 latency (`80.1 ms → 160.3 ms`).
3. **Pin Inference Processes to Cluster 0 (`taskset -c 1-3`):** Keeps inference dispatch and host NMS inside `512 KB L2_0` alongside `CPU 0` Hailo-8 MSI completions (`~3×` lower tail jitter than cross-cluster `4-7`) while staying completely isolated from Cluster-1 `end0` + `mmc0` interrupts.
4. **Pre-Map Tensor Pools with `DmaMappedBuffer`:** Cuts kernel `sys` CPU **`-22.2%`**, cycles **`-9.9%`**, instructions **`-12.0%`**, and context switches **`-12.9%`** on `558 FPS` `Cascade-2` (`404 MB/s` DMA).
5. **Keep `HAILO_POWER_MODE_PERFORMANCE` & Compile HailoRT Without RVV (`-march=rv64gc_zba_zbb_zbc_zbs`):** `ultra_performance` yields `< 1%` gain behind Gen2 ×2 / X60 host-NMS; compiling `libhailort` without RVV avoids the X60 misaligned `vse16.v` `SIGBUS` trap on packed HEF structs.

### D. Dual-Cluster PLIC IRQ Isolation & `x1_emac` `GRO=off` + `4 MiB` TCP Stack
* **`blaisebox-rv2-hailo8-tune.service` (`/usr/local/sbin/blaisebox-rv2-hailo8-tune.sh`):** Ordered strictly **`After=network-online.target multi-user.target spacemit-k1-irq-affinity.service`** (with live-drift detection in `apply`) so RVDK's generic `IRQ=1 / RPS=0e` service never clobbers Cluster-1 isolation on reboot or Pass 2. Sets `ethtool -K end0 gro off`, `tc qdisc replace dev end0 root fq_codel`, `end0 IRQ → CPU 7`, `mmc0 IRQ → CPU 4`, `rps_cpus = 70`, `rps_flow_cnt = 32768`, and locks all 8 X60 harts to `performance` (`1.6 GHz`).
* **L2-Aware `4 MiB` TCP Sysctls (`/etc/sysctl.d/96-blaisebox-rv2-hailo8.conf`):** `net.core.default_qdisc = fq_codel`, `net.ipv4.tcp_congestion_control = cubic`, `net.core.rps_sock_flow_entries = 32768`, `rmem_max = wmem_max = 4194304` (`4 MiB`), `tcp_rmem = tcp_wmem = 4096 262144 4194304`, `netdev_max_backlog = 8192`, `netdev_budget = 600`, `tcp_slow_start_after_idle = 0`.

### E. SDR104 microSD Queue, Writeback & "Race Car" Footprint Trim
* **Udev Rule (`/etc/udev/rules.d/61-blaisebox-rv2-sd-tune.rules`):** Sets `scheduler="none"`, `rq_affinity="2"`, `add_random="0"`, and **`read_ahead_kb="512"` strictly LAST** (Linux `6.12+` forward-compatible ordering), paired with `ext4 noatime,nodiratime,commit=60`, `16 MiB / 64 MiB` byte-bounded dirty writeback, and `32M` persistent `journald`.
* **Race-Car Package, kmod & Unit Trim:** Installs `/etc/dpkg/dpkg.cfg.d/01-blaisebox-nodoc`, purges `81` non-AI packages (PG18, NFS-Ganesha, LVM2/XFS/Btrfs, `nvme-cli`, `fio`, compile toolchains, wireless/V4L/console bloat), blacklists `pvrsrvkm`, wireless/BT, ALSA, XFS, Btrfs, and `dm_mod`, strips non-EN locales/manpages/docs/non-RV2 firmware (strictly preserving `/usr/lib/firmware/hailo`, `esos.elf`, and `rtl_nic`), and masks non-AI timers/sockets/services while preserving `NetworkManager`, `ssh`, and `serial-getty@ttyS0`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-23` Characterization Log)

> **Testbed & Methodology Note:** All local single-model and mixed-pipeline benchmarks ran directly on bare-metal `Orange Pi RV2` (`SpacemiT K1 / Ky X1`, `Linux 6.6.63-ky riscv64`, `8GB` LPDDR4X, `64GB` UHS-I SDR104 microSD, discrete `Hailo-8` FW `4.24.0` + fixed `rv64gc_zba_zbb_zbc_zbs` HailoRT `4.24.0` over PCIe Gen2 ×2; secondary `1TB WD_BLACK SN7100` NVMe unbound/masked). All remote wire-fed inference, `iperf3`, contention storm, and 60-second soak benchmarks were driven over switched 1GbE from an external x86_64 `MuleBox` load generator (`Intel Core i9-9900K` 8C/16T, `32GB` DDR4, `2.5GbE` NIC).

### A. Single-Model Hailo-8 Reference Ceilings (`hailortcli run`, `batch=1`, `performance`, Official Model Zoo v2.14.0)

| Model (`.hef`, Contexts) | Stream FPS | HW-Only FPS | HW Latency | vs. `VF2:Hailo8` (Gen2 ×1) | Primary Bottleneck |
| :--- | ---: | ---: | ---: | ---: | :--- |
| `arcface_mobilefacenet` *(3.4 MB, 1-ctx)* | **3,454.94** | 3,455.65 | 1.31 ms | `1.00×` | Compute / DMA dispatch ceiling |
| `resnet_v1_50` *(18.0 MB, 1-ctx)* | **1,367.27** | 1,367.67 | 3.10 ms | `1.01×` | Compute-bound ceiling |
| `scrfd_2.5g` *(3.1 MB, 1-ctx)* | **565.28** | 566.33 | 2.76 ms | **`2.99×`** | PCIe Gen2 ×2 duplex (`856 MB/s`) |
| `scdepthv3` *(13.0 MB, 1-ctx)* | **411.45** | 411.88 | 5.19 ms | **`3.70×`** | Compute + Gen2 ×2 D2H |
| `yolov8s_pose` *(9.9 MB, 1-ctx)* | **325.27** | 325.59 | 7.53 ms | **`3.30×`** | Duplex Gen2 ×2 DMA (`882 MB/s`) |
| `yolov8n` *(5.0 MB, 1-ctx)* | **57.56** | **396.38** | 3.51 ms | `3.42×` HW | X60 single-thread host-NMS ceiling |
| `yolov8s` *(11.0 MB, 1-ctx)* | **57.96** | **397.83** | 6.71 ms | `3.46×` HW | X60 host-NMS ceiling (same FPS as `8n`!) |
| `yolov5n_seg` *(3.8 MB, 1-ctx, 7.95 MB/f)* | **113.56** | 113.86 | 12.46 ms | **`3.58×`** | PCIe Gen2 ×2 D2H (`905 MB/s` total!) |
| `yolov8m` *(30.0 MB, 3-ctx)* | **29.15** (`bs=1`) → **57.51** (`bs=4`) | 28.99 (`bs=1`) | 26.04 ms | **`2.72×` (`bs=1`) · `2.26×` (peak)** | **`1.98×`** via `bs=4`, hits X60 NMS cap |

### B. Local Mixed-Pipeline Scaling (`VDevice` Round-Robin, `DmaMappedBuffer`, `MRRS=4096 B`)

| Concurrent Pipeline | Untuned (`bs=1, inf=2`) | Tuned Balanced (`bs=4, inf=4`) | Tuned High-Throughput (`bs=8, inf=8`) | Max-Batch / Asymmetric |
| :--- | :--- | :--- | :--- | :--- |
| **Mix-3** *(yolov8s + resnet50 + scdepthv3)* | 47.30 FPS *(p50 126.5 ms)* | **149.50 FPS (`3.16×`)** *(p50 **80.1 ms [-36.7%]**)* | **216.90 FPS (`4.59×`)** *(p50 101–135 ms)* | **310.40 FPS (`6.56×`)** *(bs=16)* · **284.50 FPS** *(asym 4/16/8, p50 98.7 ms)* |
| **Mix-4** *(+ yolov5n_seg)* | 48.70 FPS *(p50 163.8 ms)* | **128.00 FPS (`2.63×`)** *(p50 **124.5 ms [-24.0%]**)* | **175.20 FPS (`3.60×`)** *(414.9 MB/s DMA)* | — |
| **Mix-2 Heavy** *(yolov8m + yolov8s_pose)* | 34.80 FPS *(p50 114.6 ms)* | **80.70 FPS (`2.32×`)** | **112.80 FPS (`3.24×`)** *(231.8 MB/s DMA)* | — |
| **Cascade-2** *(scrfd_2.5g + arcface)* | 141.30 FPS *(p50 28.1 ms)* | — | **558.40 FPS (`3.95×`, -22.2% sys CPU)** | `404.4 MB/s` DMA |

### C. Remote Wire-Fed Inference & Contention Storm Validation (`MuleBox → RV2` over 1GbE)

| Scenario (Raw Frame Wire Ingress, 15 s steady-state / 60 s Soak) | Aggregate FPS | Wire TX | Latency (`p50` / `p99`) | Verified Delta vs. Untuned |
| :--- | ---: | ---: | :--- | :--- |
| **Untuned Mix-4 Uncontended (`bs=1`)** | 48.47 | 33.09 MB/s | 164.8 ms / 169.2–281.3 ms | Baseline |
| **Tuned Mix-4 Uncontended (`bs=4, inf=4, pin=1-3`)** | **117.20** | **78.86 MB/s** | **132.6–137.3 ms / 150.9–255.2 ms** | **`2.42×` FPS, `-19.5%` p50, `-46.2%` resnet p99, `0` errors** |
| **Tuned Mix-4 High-Rate (`bs=8, inf=8, pin=1-3`)** | **153.93** | **101.20 MB/s** | 194.1–232.7 ms / 224.9–373.4 ms | **`3.18×` FPS (`848.9 Mbps` = `90.2%` 1GbE), `0` errors** |
| **Untuned Mix-4 Storm (`bs=1` + SD `fio` + `iperf3`)** | 46.60 | 39.60 MB/s | `resnet50`: **starved to `0.13 FPS` (`p50 8,055 ms`, `max 12,254 ms`)** | Cluster-0 L2 + `GRO=on` IRQ pileup catastrophe |
| **Tuned OS/IRQ Parity Storm (`bs=1` + SD `fio` + `iperf3`)** | 33.87 | 21.05 MB/s | `resnet50`: **`9.73 FPS` (`p50 156.0 ms`, `p99 1,052.5 ms`)** | **`74.8×` resnet FPS & `-98.1%` p50 from pure OS/IRQ isolation** |
| **Full-Stack Tuned Mix-4 Storm (`bs=4, inf=4` + `fio` + `iperf3`)** | **59.53** | **37.38 MB/s** | `resnet50`: **`18.00 FPS` (`p50 133.1 ms`)** · `scdepthv3`: `p99 676.5 ms` | **`138×` resnet recovery, `0` starvation, `0` errors** |
| **Tuned Mix-3 Remote (`bs=8, inf=8`, 60 s Soak)** | **194.03** | **89.51 MB/s** | **111.9–146.3 ms / 141.4–199.7 ms** | **11,642 frames (`750.8 Mbps`), `0` errors, `TS0 max 26.19 °C`, `0` drops** |
| **Tuned Cascade-2 Remote (`scrfd + arcface`, `bs=8, inf=8`)** | **393.13** | **110.67 MB/s** | `85.0` face-det + `308.1` Re-ID FPS | **`928.4 Mbps` (`98.6%` 1GbE line rate!), `0 / 5,897` errors** |

### D. Storage, Network, Idle Footprint & Cold-Boot Summary
* **SDR104 microSD (`mmcblk0p1` `ext4`):** Cold 30 MB `yolov8m.hef` read **`333.0 ms` (`87.4 MB/s`)**, 4K random write **`3.64 → 3.93 MB/s` (`+8.0%`, `932 → 1,007 IOPS`)**, write p99 **`7.11 → 6.06 ms` (`-14.8%`)**, write p99.9 **`15.40 → 13.57 ms` (`-11.9%`)**.
* **1GbE `end0` (`x1_emac`):** 1-stream inbound TCP retransmits **`61,380 → 0`** (`875 Mbps` clean at `4 MiB`), 1-stream outbound `941 Mbps` (`0` retransmits), 4-stream bidir **`850/937 → 937/931 Mbps` (`+10.2%` inbound)**, ping max RTT `-12.7%` (`0.353 → 0.308 ms`) and jitter `-26.1%`, **`0` RX drops / misses** across `3,827,992` IRQs (100% on `CPU 7`) during the 60 s soak.
* **Hailo-8 `VDevice` Open Latency:** **`12.951 ms → 2.086 ms` (`6.21×` faster)** post-cold-boot via `no_power_mode=Y`.
* **Cold-Boot, Race-Car Golden Image & Day-1 ORT:** Full cold reboot in **`14.150 s`** (`4.345 s` kernel + `9.804 s` userspace; `multi-user.target` in `6.063 s`), **`9` running services** (only `:22` listening), **`1` active timer**, **`7` loaded kernel modules** (`-50%`), **`340` packages** (`-81`), **`951 MiB` rootfs**, **`322 MiB` RAM used / `7,513 MiB` available**, **`214 MiB` `zstd -19` golden appliance image** (`drewvlabs-blaisebox-rv2-hailo8-debian-13-riscv64.img.zst`, `1.79 GiB` raw, `11.71%` ratio, DOS/MBR `p1` @ sector `61440`, `[BRAKERRAK:AUDIT:OK]`), **`7/7 [PASS]`** Day-1 ORT (`ORT-06_KERNEL_BUS_HEALTH = 0`), **`13/13 [SKIP]`** standalone idempotency, and **`194.00 FPS` (`753.94 Mbps`)** post-cold-boot remote Mix-3 verification.

---

## 5. Installation & Reproducibility

*See the [BrakerRak README](../../../../../README.md) for CLI installation and `rvdk mods/hailo` prebuilt catalog bundle details.*

### Quickstart Bootstrap (Or Flash Pre-Built Golden Image)
```bash
# Option A: Flash the 214 MiB race-car golden microSD image directly
brakerrak flash rv2-hailo8 sd <disk> --from-staging --ssh-key auto

# Option B: Converge an existing Orange Pi RV2 Debian node from scratch
#           (SD root + Hailo-8 M.2; auto-skips & masks any non-OS NVMe payload)
sudo brakerrak --role blaisebox --tune hailo8

# Verify Pass-2 idempotency and inspect live hardware state
sudo brakerrak --role blaisebox --tune hailo8 --no-apt-update
sudo brakerrak deeptune --role blaisebox --tune hailo8 --status

# Reboot cleanly and verify Day-1 Operational Readiness Test (ORT) & CTD provenance snapshot
sudo systemctl reboot
sudo brakerrak ort --stage day1-post-forge
```

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BlaiseBox-RV2:Hailo8 Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="blaisebox"
TARGET_HOSTNAME="blaisebox-rv2"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="sd"
ADMIN_USER="user"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="ai:hailo"
BRAKERRAK_EDITION="hailo8"
PIGEON_ROLE="pigeoneer"

# Edge AI Node Profile (Data Broker Services Disabled; Non-OS NVMe Masked)
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="false"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="false"
```

#### 2. `/etc/modprobe.d/95-blaisebox-rv2-hailo8.conf`
```conf
# DREW-V Labs // BlaiseBox-RV2:Hailo8 Kernel Driver Tuning
# - no_power_mode=Y: disables PCIe D0->D3 sleep (cuts VDevice open 12.95ms -> 2.15ms)
# - o_dbg=3: errors only (prevents dmesg spam on bursty inference sessions; stock=5)
# - force_allocation_from_driver=0 & force_desc_page_size=0: native Sv39 4KB userspace vDMA
#   (preserves 384 MiB CMA pool; desc_page_size > 4096 fails probe with -EINVAL on Sv39)
options hailo_pci no_power_mode=Y o_dbg=3 force_allocation_from_driver=0 force_desc_page_size=0
```

#### 3. `/etc/sysctl.d/96-blaisebox-rv2-hailo8.conf`
```ini
# DREW-V Labs // BlaiseBox-RV2:Hailo8 Kernel VM & Network Tuning
# Target: Orange Pi RV2 (SpacemiT K1 / Ky X1, 8x X60 @ 1.6GHz, 2x512KB L2, SDR104 SD + Hailo-8 Gen2 x2)
# Bounded SDR104 microSD dirty writeback & release unused DB HugePages
vm.nr_hugepages = 0
vm.dirty_background_bytes = 16777216
vm.dirty_bytes = 67108864
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1

# L2-aware 4 MiB 1GbE TCP buffers for CUBIC + fq_codel + intra-Cluster-1 RPS/RFS (Linux 6.6.63-ky)
net.core.default_qdisc = fq_codel
net.ipv4.tcp_congestion_control = cubic
net.core.rps_sock_flow_entries = 32768
net.core.rmem_max = 4194304
net.core.wmem_max = 4194304
net.core.rmem_default = 524288
net.core.wmem_default = 524288
net.ipv4.tcp_rmem = 4096 262144 4194304
net.ipv4.tcp_wmem = 4096 262144 4194304
net.core.netdev_max_backlog = 8192
net.core.netdev_budget = 600
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
net.ipv4.tcp_slow_start_after_idle = 0
```

#### 4. `/etc/udev/rules.d/61-blaisebox-rv2-sd-tune.rules`
```udev
# DREW-V Labs // BlaiseBox-RV2:Hailo8 SDR104 microSD Queue Tuning
# Proven on SpacemiT K1 204.8MHz SDR104 SDXC: +8.0% 4K randwrite, -14.8% write p99, 87.4 MB/s HEF load
# Order matters on Linux 6.12+: add_random resets read_ahead_kb via queue_limits_commit_update, so read_ahead_kb is last.
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
```

#### 5. Reference HailoRT C++17 Mixed-Pipeline Pattern (`VDevice` + Cluster-0 Pinning + `DmaMappedBuffer`)
```cpp
// Pin inference process to Cluster 0 (CPUs 1-3, sharing 512 KB L2_0 with CPU 0 Hailo MSI;
// 100% isolated from Cluster 1 end0 GRO=off/RPS + mmc0 interrupts):
//   HAILORT_LOGGER_PATH=NONE HAILO_MONITOR=0 taskset -c 1-3 ./your_inference_service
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

// Pre-map reusable 4KB page-aligned tensor pools (cuts kernel sys CPU -22.2% on Sv39 non-coherent DMA):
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
