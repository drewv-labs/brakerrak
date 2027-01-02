<div align="center">

# BlaiseBox-RV2:Hailo8L

*Hyper-Tuned Orange Pi RV2 (SpacemiT K1 / Ky X1) + Hailo-8L M.2 NPU Edge AI Inference Build*

> **Run Provenance:** `run_id = 20270101-hailo8-gemini-4-neon-extra` · Generator: `gemini-4-neon-extra` · Hardware-Verified Target: `BlaiseBox-RV2:Hailo8L` (`HM21LB1C2LAE`, 13 TOPS INT8 `HAILO8L`; corrected from initial prompt typo `Hailo8` via bare-metal `hailortcli fw-control identify` fail-fast gate).

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BlaiseBox-RV2:Hailo8L`** as a low-power, thermally flat, dual-cluster RISC-V edge inference build anchored on the **[Orange Pi RV2](http://www.orangepi.org/html/hardWare/computerAndMicrocontrollers/details/Orange-Pi-RV2.html)** (`SpacemiT K1 / Ky X1`, 8× 2-Wide In-Order `X60` harts @ `1.6 GHz`, `8GB` LPDDR4X) booted from UHS-I SDR104 microSD and paired with a discrete M.2 B+M Key **Hailo-8L (`13 TOPS` INT8, `HM21LB1C2LAE`)** accelerator over **PCIe Gen2 ×2 (`8.0 Gb/s`)**.

Within `BrakerRak` Build Editions, **`BlaiseBox`** is the dedicated edge AI node role (PostgreSQL, Mosquitto, and NFS-Ganesha cleanly disabled; `CarrierPigeons` `pigeoneer` edge telemetry preserved) and **`Hailo8L`** is the discrete `HAILO8L` (`1e60:2864`, `Device Architecture: HAILO8L`) edition within `HailoNPUKit`. Because `Hailo-8L` halves on-chip SRAM relative to full `Hailo-8` (`26 TOPS`), **9 of 10 standard Model Zoo `.hef` networks span 2 to 5 contexts (`195 MiB` total)**. Pairing `Hailo-8L` with Orange Pi RV2's **PCIe Gen2 ×2 (`8.0 Gb/s`, `2×` VisionFive 2's Gen2 ×1)** and **dual-cluster `2× 512 KB` L2** unlocks **`2.3×–3.6×`** higher multi-context throughput than `BlaiseBox-VF2:Hailo8L` on the exact same `HM21LB1C2LAE` module while holding die temperatures below `25.5 °C` across continuous multi-minute wire-fed soaks.

`BlaiseBox-RV2:Hailo8L` aligns every hardware and software layer from `HAILO8L` silicon discrimination to dual-cluster PLIC IRQ isolation:
* **Fail-Fast `HAILO8L` Discrimination, D0 Persistence & `rv64gc` HailoRT `4.24.0`:** Because `Hailo-8` and `Hailo-8L` expose identical PCIe Vendor:Device (`1e60:2864`), [blaisebox-rv2-hailo8l.sh](../../../../../src/deeptune/blaisebox-rv2-hailo8l.sh) enforces `Device Architecture: HAILO8L` via `hailortcli fw-control identify` (rejecting `HAILO8` and `HAILO10H`), holds PCIe `D0` (`no_power_mode=Y`, cutting `VDevice::create()` open latency **`6.16×–6.67×`** from `14.216 ms → 2.132–2.306 ms`), silences verbose driver logs (`o_dbg=3`), retains native `Sv39` 4 KB userspace vDMA (`force_allocation_from_driver=0`, `force_desc_page_size=0`), raises `MaxReadReq` (`MRRS`) `512 B → 4096 B` (`0` AER errors), and runs `rv64gc_zba_zbb_zbc_zbs`-compiled `libhailort.so.4.24.0` (avoiding X60 misaligned RVV `vse16.v` `SIGBUS`).
* **Dual-Cluster `512 KB` L2 Isolation & `x1_emac` `GRO=off` + `4 MiB` TCP Stack:** Dedicates **Cluster 0 (`CPU 0` Hailo-8L PCIe2 MSI + `CPUs 1–3` inference/NMS)** exclusively to NPU pipelines and isolates **100% of Network + Storage I/O inside Cluster 1 (`CPU 7` `end0` `GRO=off` + `CPUs 4–6` RPS `0x70` / `RFS=32768` + `fq_codel` + `CPU 4` `mmc0` SDR104)** with L2-aware `4 MiB` CUBIC TCP buffers — slashing 1-stream inbound TCP retransmits **`-95.8%`** (`30,372 → 1,290`), lifting 4-stream bidir inbound **`+8.7%`** (`863.4 → 938.4 Mbps`, `99.6%` 1GbE wire), and sustaining **`75.78 FPS` (`+73.1%`)** under 100% full-duplex 1GbE + microSD `fio` contention storms with `0` errors.
* **Multi-Context Batch Amortization, Little's Law & Zero-Copy `DmaMappedBuffer`:** Amortizing 2–5 context reloads via `batch_size = 4..16` (or asymmetric `8/16/8`, `4/16/8`, `4/16`, `16/4`), Little's Law `inflight = batch_size` (`0.49×` p50 latency vs `2×batch`), and pre-pinned 4 KB `DmaMappedBuffer` pools (`-20.7%` kernel `sys` CPU, `-10.6%` cycles, `-12.6%` instructions) scales `resnet_v1_50` **`8.61×` (`44.52 → 383.21 FPS`)**, `Cascade-2` Asym **`4.10×` (`639.18 FPS` local / `468.45 FPS` @ `863.1 Mbps` remote)**, `RF+Vision` (`mobilenet_v2_1.0` + `yolov8n`) to **`604.38 FPS` local / `402.37 FPS` @ `825.5 Mbps` remote**, and sustains **`160.73 FPS` (`623.75 Mbps`)** steady-state across a continuous **180-second** thermally-stabilized wire-fed Mix-3 Nano soak (`28,780` frames, `0` errors, `TS0 max 25.43 °C`, `0` throttle transitions, `pigeoneer` active at `0.41%` of 1 core).
* **Non-OS NVMe Masking, SDR104 Flash Longevity & "Race Car" Footprint:** Reclaims stale DataBroker HugePages (`vm.nr_hugepages = 0`, restoring `+3.31 GiB` RAM), scrubs leftover `BrakerBox` (`slonik18`/`slonik19`/`ganesha`/`blackdrive`) `hailo_pci` blacklists, unbinds any non-OS PCIe NVMe (`class 0x010802`) without wiping NVMe data, applies Linux `6.12+`-safe SDR104 microSD queue ordering (`scheduler=none`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=512` LAST; `+4.3%` cold 43 MB HEF read, `+18.9%` post-GC 4K randwrite, `-22.0%` p99.9), and trims to **`327` packages, `7` loaded kmods, `1` timer, `952.2 MiB` rootfs, `340 MiB` quiescent RAM (`7,495 MiB` available), `14.601 s` cold boot, and `7/7 [PASS]` Day-1 ORT (`ORT-06 = 0`)**.

*For the full experimental methodology, burst vs. thermally-stabilized soak trajectories, rejected experiments, `swiotlb` sizing analysis, and portability caveats, see [tuning-process.md](./tuning-process.md).*

---

## 2. Provenance Tags, Hardware & Dual-Cluster PLIC IRQ Topology

### Subgroup & Provenance Tag Matrix

| Provenance Tag | Verified Value |
| :--- | :--- |
| `edition` | `BlaiseBox-RV2:Hailo8L` (`--role blaisebox --tune hailo8l`) |
| `npu_model` | `hailo-8l` (`Device Architecture: HAILO8L`, `13 TOPS` INT8, NN Core `400 MHz`) |
| `part_number` / `product_name` | `HM21LB1C2LAE` / `HAILO-8L AI ACC M.2 B+M KEY MODULE EXT TMP` |
| `m2_form_factor` | `2242/2280` B+M key seated in Orange Pi RV2 M-key PCIe2 (`ca800000.pcie`) |
| `pcie_gen_width` | `Gen2 x2` negotiated (`5.0 GT/s x2`, `8.000 Gb/s`) vs. `Gen3 x4` PCIe IP cap (`MaxPayload 128 B`, `MaxReadReq 4096 B`) |
| `aspm_state` | `disabled` (`LnkCtl: ASPM Disabled`; hardware-disabled on `0002:00:00.0` & `0002:01:00.0` even under `pcie_aspm.policy=powersave`) |
| `hailort_version` | `4.24.0` (`libhailort.so.4.24.0` `rv64gc_zba_zbb_zbc_zbs` ABI, `hailo_pci.ko` `4.24.0`, FW `4.24.0`) |
| `hef_model_set` | Official Hailo Model Zoo `v2.14.0` `hailo8l` (`10` models, `195 MiB`, `1–5` contexts) |
| `host_boot_media` | `sd` (`64 GB` UHS-I SDR104 microSD `/dev/mmcblk0p1`, `ext4` label `rvdk_sd_root`) |
| `dma_coherence` | `noncoherent` (`CONFIG_RISCV_DMA_NONCOHERENT=y`, `CONFIG_DMA_NONCOHERENT_MMAP=y`, `swiotlb=65536` = `128 MiB`, `384 MiB` CMA) |
| `host_storage_subgroup` | `sd-only` (PCIe1 `0001:00:00.0` empty on test unit; zero-wipe non-OS NVMe unbind guard retained for dual-M.2 `sn7100`/`sn750`/`sn850x` deployments) |
| `os` / `kernel` | Orange Pi `1.0.0` Trixie (Debian `13`), `Linux 6.6.63-ky #5 SMP PREEMPT riscv64` (`HZ=250`, `Sv39`) |
| `telemetry_stack` | `CarrierPigeons` `pigeoneer` (`poll_interval=5s`, `spool=10000`, `host-os` + `net` + `npu` observers) |

### 8-Hart Dual-Cluster Partitioning & PLIC IRQ Map

| Cluster (`512 KB L2`) | SpacemiT X60 Hart(s) | Dedicated Subsystem Role | Pinned IRQ / Affinity Mechanism |
| :--- | :--- | :--- | :--- |
| **Cluster 0 (`L2_0`)** | **`CPU 0`** | **Hailo-8L PCIe2 MSI Completions** | `PCI-MSI` `hailo` (`100.0%` on `CPU 0`; `101,884` IRQs in 180 s soak) |
| **Cluster 0 (`L2_0`)** | **`CPUs 1–3`** | **Inference Dispatch & Host-CPU NMS** | Inference process (`taskset -c 1-3`); shares `L2_0` with `CPU 0` MSI (`-26%–30%` jitter vs Cluster 1) |
| **Cluster 1 (`L2_1`)** | **`CPU 4`** | **microSD (`mmc0` SDR104) IRQs + RPS Worker** | `/proc/irq/<mmc0>/smp_affinity_list = 4` (`rq_affinity=2`, `scheduler=none`, `ra=512 KiB`) |
| **Cluster 1 (`L2_1`)** | **`CPUs 4–6`** | **Intra-Cluster-1 `NET_RX` RPS/RFS Softirq** | `rps_cpus = 70`, `rps_flow_cnt = 32768` (parallel software `do_csum` inside `L2_1`) |
| **Cluster 1 (`L2_1`)** | **`CPU 7`** | **1GbE `end0` (`x1_emac`) Hardirq + NAPI** | `/proc/irq/<end0>/smp_affinity_list = 7` (`ethtool -K end0 gro off`, `fq_codel`, `9,219,951` IRQs in 180 s soak, `0` drops) |

---

## 3. Eight-Layer `BlaiseBox-RV2:Hailo8L` Tuning Stack

All layers below are applied idempotently (`[OK]` / `[SKIP]`) with `--dry-run`, `verify`, and `rollback` support by [blaisebox-rv2-hailo8l.sh](../../../../../src/deeptune/blaisebox-rv2-hailo8l.sh):

1. **Pre-Apply Rollback Snapshot & Cross-Edition Scrub:** Snapshots existing `/etc` drop-ins into `/var/lib/brakerrak/backups/blaisebox-rv2-hailo8l/` before first apply, disables and removes stale DataBroker (`slonik18`/`slonik19`/`ganesha`/`blackdrive` `hailo_pci` blacklists & `90-rvdk-pg*-hugepages.conf`) and sibling `blaisebox-rv2-hailo8` units/configs.
2. **`hailo_pci` Driver Lock (`/etc/modprobe.d/95-blaisebox-rv2-hailo8l.conf`):** `options hailo_pci no_power_mode=Y o_dbg=3 force_allocation_from_driver=0 force_desc_page_size=0`.
3. **Race-Car Kernel Module Blacklist (`/etc/modprobe.d/95-blaisebox-rv2-racecar-blacklist.conf`):** Blacklists `pvrsrvkm`, wireless/BT, ALSA, `uvcvideo`, `xfs`, `btrfs`, and `dm_mod` (`7` loaded kmods post-cold-boot).
4. **Non-OS M.2 NVMe Masking (Zero Wipe):** Unmounts DataBroker LVs, deactivates `vg_braker`, scrubs `/etc/fstab`, and unbinds non-OS PCIe class `0x010802` from built-in `nvme` (`CONFIG_BLK_DEV_NVME=y`) when `/` is on `mmcblk*`.
5. **Global HailoRT SD-Wear Guard:** Exports `HAILORT_LOGGER_PATH=NONE` and `HAILO_MONITOR=0` in `/etc/profile.d/95-blaisebox-hailo8l.sh`, `/etc/environment.d/95-blaisebox-hailo8l.conf`, and `/etc/environment`.
6. **VM & L2-Aware `4 MiB` TCP Sysctls (`/etc/sysctl.d/96-blaisebox-rv2-hailo8l.conf`):** `vm.nr_hugepages = 0`, `16 MiB / 64 MiB` SD dirty writeback, `cubic + fq_codel`, `rps_sock_flow_entries = 32768`, `rmem_max = wmem_max = 4194304`, `tcp_slow_start_after_idle = 0`.
7. **SDR104 microSD Queue & Race-Car Trim:** `/etc/udev/rules.d/61-blaisebox-rv2-sd-tune.rules` (`none`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=512` strictly LAST), `ext4 noatime,nodiratime,commit=60`, `32M` `journald`, `01-blaisebox-nodoc`, purges DataBroker/benchmark/compiler/wireless bloat while strictly preserving `HailoRT`, `hailo8_fw.bin`, `esos.elf`, `rtl_nic`, `pigeoneer`, `perf`, `NetworkManager`, `ssh`, and `serial-getty@ttyS0`.
8. **Boot-Persistent Dual-Cluster Unit (`blaisebox-rv2-hailo8l-tune.service`):** Ordered `After=network-online.target multi-user.target spacemit-k1-irq-affinity.service` (plus live-drift detection in `apply`) enforcing `1.6 GHz performance` governor, `MRRS=4096 B`, non-OS NVMe unbind, `mmc0 → CPU 4`, `end0 → CPU 7`, `GRO=off`, `fq_codel`, `RPS=70`, and `RFS=32768`.

---

## 4. Reference Telemetry & Benchmarks (`2027-01-01` Run)

> **Testbed & Methodology:** All local single-model and mixed-pipeline benchmarks ran on bare-metal `Orange Pi RV2` (`SpacemiT K1 / Ky X1`, `Linux 6.6.63-ky riscv64`, `8GB` LPDDR4X, `64GB` SDR104 microSD, `Hailo-8L` `HM21LB1C2LAE` FW & `rv64gc` HailoRT `4.24.0` over PCIe Gen2 ×2). All remote wire-fed burst, contention storm, `Pigeoneer` coexistence, and 180-second thermally-stabilized soak runs were driven over switched 1GbE from an external x86_64 `MuleBox` load generator (`Intel Core i9-9900K`, `32GB` DDR4, `2.5GbE` NIC). All quantiles (`p50`/`p95`/`p99`/`p999`/`σ`) and 1 Hz telemetry channels were aggregated exclusively with `pyarrow`.

### A. Single-Model `HAILO8L` Multi-Context Batch Scaling (`MRRS=4096 B`, `performance`, Model Zoo `v2.14.0`)

| Model (`.hef`, Size, Contexts) | `bs=1` Stream | `bs=2` | `bs=4` | `bs=8` *(HW-Only)* | `bs=16` | Speedup (`bs=1 → best`) | vs. `VF2:Hailo8L` Peak |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `mobilenet_v2_1.0` *(8.2 MB, 1-ctx)* | **1,735.09** | 1,734.60 | 1,734.87 | 1,734.99 *(1,734.89)* | 1,735.02 | `1.00×` *(0 switch cost)* | — |
| `arcface_mobilefacenet` *(6.2 MB, 2-ctx)* | 262.80 | 492.66 | 859.97 | 1,131.64 | **1,356.98** | **`5.16×`** | `1.19×` |
| `resnet_v1_50` *(43.0 MB, 3-ctx)* | 44.52 | 85.73 | 154.32 | 258.12 *(258.11)* | **383.21** | **`8.61×`** | **`2.30×`** |
| `scrfd_2.5g` *(5.6 MB, 2-ctx)* | 170.86 | 223.85 | 260.67 | 295.00 | **313.43** | **`1.83×`** | **`2.71×`** |
| `scdepthv3` *(31.0 MB, 3-ctx)* | 51.11 | 77.82 | 105.52 | 130.37 *(130.36)* | **142.46** | **`2.79×`** | **`2.59×`** |
| `yolov8s_pose` *(22.0 MB, 4-ctx)* | 49.39 | 68.49 | 84.29 | 94.83 | **100.07** | **`2.03×`** | **`3.61×`** |
| `yolov5n_seg` *(8.6 MB, 2-ctx, 7.95 MB/f)* | **69.48** | 67.39 | 68.41 | 66.74 *(**89.24**)* | 64.63 | `1.28×` HW (`709 MB/s`) | **`3.08×` HW** |
| `yolov8n` *(12.0 MB, 3-ctx)* | **57.70** | 56.98 | 55.79 | 53.01 *(**208.21**)* | 52.68 | X60 host-NMS cap (`~58 FPS`) | **`3.39×` HW** |
| `yolov8s` *(22.0 MB, 4-ctx)* | 49.77 | **57.03** | 56.11 | 55.15 *(**94.88**)* | 54.02 | Ties `8n` solo at `bs=2`! | **`3.42×` HW** |
| `yolov8m` *(38.0 MB, 5-ctx)* | 26.37 | 36.26 | 44.30 | 48.67 *(50.07)* | **49.31** | **`1.87×`** | **`3.11×`** |

### B. Local Mixed-Pipeline Pareto Frontier (`VDevice` Round-Robin, `dma_map=1`, `taskset -c 1-3`, `MRRS=4096 B`)

| Concurrent Pipeline | Untuned (`bs=1, inf=2`) | Balanced (`bs=4, inf=4`) | High-Throughput (`bs=8, inf=8`) | Max-Batch / Asymmetric Hero |
| :--- | :--- | :--- | :--- | :--- |
| **Mix-3 Nano** *(yolov8n + resnet50 + scdepthv3)* | 52.14 FPS *(p50 115.0 ms)* | **128.98 FPS (`2.47×`)** *(p50 **90.4 ms [-21.5%]**)* | **168.97 FPS (`3.24×`)** *(p50 136.1 ms)* | **204.48 FPS (`3.92×`)** *(bs=16)* · **212.96 FPS (`4.08×`)** *(asym `8/16/8`, p50 149.4 ms)* |
| **Mix-3** *(yolov8s + resnet50 + scdepthv3)* | 43.85 FPS *(p50 137.1 ms)* | **103.70 FPS (`2.36×`)** *(p50 **115.3 ms [-15.9%]**)* | **133.52 FPS (`3.04×`)** *(p50 172.7 ms)* | **158.51 FPS (`3.61×`)** *(bs=16)* · **176.31 FPS (`4.02×`)** *(asym `4/16/8`, p50 158.2 ms)* |
| **Mix-4** *(+ yolov5n_seg 7.95 MB/f)* | 47.10 FPS *(p50 169.9 ms)* | **97.93 FPS (`2.08×`)** *(p50 **164.0 ms [-3.5%]**, 231 MB/s)* | **117.83 FPS (`2.50×`)** *(277 MB/s DMA)* | **156.25 FPS (`3.32×`)** *(asym `4/16/4/8`, p50 206.5 ms, p99 210.4 ms)* |
| **Mix-2 Heavy** *(yolov8m 5-ctx + yolov8s_pose 4-ctx)* | 33.09 FPS *(p50 121.4 ms)* | **57.32 FPS (`1.73×`)** *(p50 136.7 ms)* | **68.08 FPS (`2.06×`)** *(p50 223.8 ms)* | **74.70 FPS (`2.26×`)** *(bs=16, 3.60× VF2:Hailo8L)* |
| **Cascade-2** *(scrfd_2.5g + arcface)* | 155.92 FPS *(p50 25.4 ms)* | **333.87 FPS (`2.14×`)** *(p50 **23.7 ms**)* | **399.28 FPS (`2.56×`, -20.7% sys CPU)** | **458.79 FPS (`2.94×`)** *(bs=16)* · **639.18 FPS (`4.10×`)** *(asym `4/16`, p50 31.1 ms, p999 34.0 ms)* |
| **RF + Vision** *(mobilenet_v2_1.0 + yolov8n)* | — | — | — | **604.38 FPS** *(asym `16/4`: 545.0 RF @ p50 30.3 ms + 59.4 `yolov8n` @ p50 67.4 ms)* |

### C. Remote Wire-Fed Burst, Contention Storm & 180-Second Thermally-Stabilized Soak (`MuleBox → RV2` 1GbE)

| Scenario (Raw Frame Wire Ingress, `0` Errors Across All Runs) | Aggregate FPS | Wire Rate | Latency (`p50` / `p99` / `p999`) | Key Finding |
| :--- | ---: | ---: | :--- | :--- |
| **Tuned Burst (`mobilenet_v2_1.0`, `bs=1, inf=1`, 6 s)** | **218.48** | 263.1 Mbps | **4.53 / 4.77 / 4.78 ms** *(TTFF 10.08 ms)* | Sub-5 ms end-to-end LAN inference (`σ = 0.066 ms`) |
| **Untuned Mix-4 Uncontended (`bs=1, inf=2`, 15 s)** | 46.67 | 266.1 Mbps | 171.0 / 178.7 / 180.0 ms | Stock `GRO=on`, `MRRS=512 B`, Cluster-0 IRQ pileup |
| **Tuned Mix-4 Uncontended (`bs=4, inf=4`, 15 s)** | **91.62 (`1.96×`)** | 520.6 Mbps | **171.8–174.0 / 191.8–282.3 / 350.7 ms** | `1.96×` FPS at matched p50; `23.0/23.0/22.8/22.7` balance |
| **Tuned Mix-4 Asymmetric (`4/16/4/8`, 15 s)** | **143.90 (`3.08×`)** | 511.7 Mbps | 221.1–222.2 / 238.8–248.4 / 428.4 ms | **`2.58×`** remote `VF2:Hailo8L`; `71.7/36.1/18.1/18.0` exact 4:2:1:1 |
| **Untuned Mix-4 Storm (`bs=1` + SD `fio` + 2-str bidir `iperf3`)** | 43.77 | 245.5 Mbps | `yolov5n_seg`: 183.2 / 267.7 / 279.7 ms | Cluster-0 `end0`+`mmc0`+`hailo` IRQ collision (`899.5 Mbps` wire) |
| **Full-Stack Mix-4 Storm (`bs=4` + SD `fio` + 2-str bidir `iperf3`)** | **75.78 (`1.73×`)** | **350.9 Mbps** | `scdepthv3` 126.0 ms p50; `0` errors | **`1,962 Mbps` full-duplex 1GbE saturation + SD `fio`, `0` drops** |
| **Tuned Mix-3 (`yolov8s + resnet50 + scdepthv3`, `bs=8`, 15 s)** | **129.34** | 500.7 Mbps | 171.5–228.0 / 190.3–288.0 / 319.6 ms | `35.9 / 46.8 / 46.7 FPS`, `0` drops |
| **Tuned Cascade-2 Remote (`bs=8` / Asym `4/16`, 15 s)** | **205.73 / 468.45** | **899.9 / 863.1 Mbps** | 29.2–52.4 / 62.2–86.8 / 169.4 ms *(asym)* | **`95.6%` 1GbE wire saturation (`392.7` Re-ID + `75.8` det), `0` drops** |
| **Tuned RF + Vision Remote (`mobilenet:16 + yolov8n:4`, 15 s)** | **402.37** | **825.5 Mbps** | 43.3–101.2 / 73.6–131.4 / 146.1 ms | `362.8` RF + `39.5` `yolov8n` concurrently over 1GbE |
| **180 s Thermally-Stabilized Soak (`Mix-3 Nano bs=8`, `pigeoneer` ON)** | **160.73 steady** *(159.85 all)* | **623.8 Mbps** | **139.51 / 220.83 / 286.02 ms** *(60–180 s)* | **`28,780` frames, `0` err, `TS0 max 25.43 °C`, `0` throttle, `0` drops, `0` AER** |
| **Post-Trim + Cold-Boot 60 s Soak (`Mix-3 Nano bs=8`, `pigeoneer` ON)** | **157.56** | **604.9 Mbps** | **141.58 / 227.12 / 294.44 ms** | **`9,457` frames, `0` err, `swiotlb = 34,952 / 65,536 (53.3%)`, `0` AER** |

---

## 5. Installation, Verification & Golden Image

```bash
# Option A: Flash the race-car golden microSD image directly
brakerrak flash rv2-hailo8l sd <disk> --from-staging --ssh-key auto

# Option B: Converge an existing Orange Pi RV2 Debian node with Hailo-8L seated
sudo brakerrak --role blaisebox --tune hailo8l

# Preview, verify convergence, inspect status, or roll back safely
bash /usr/local/share/brakerrak/engine/src/deeptune/blaisebox-rv2-hailo8l.sh apply --dry-run
sudo bash /usr/local/share/brakerrak/engine/src/deeptune/blaisebox-rv2-hailo8l.sh verify
sudo brakerrak deeptune --role blaisebox --tune hailo8l --status
sudo bash /usr/local/share/brakerrak/engine/src/deeptune/blaisebox-rv2-hailo8l.sh rollback

# Reboot cleanly and verify Day-1 Operational Readiness Test (ORT)
sudo systemctl reboot
sudo brakerrak ort --stage day1-post-forge
```

### Golden Image & Release Artifacts
* **Golden Image Archive:** `drewvlabs-blaisebox-rv2-hailo8l-debian-13-riscv64.img.zst` (`226 MiB` / `227 MB` `zstd -19`, `11.63%` compression ratio from `1,952 MiB` raw DOS/MBR image containing `877 MiB` sysprepped rootfs across `224,574 / 489,984` 4K ext4 blocks, `15,398` files, `[BRAKERRAK:AUDIT:OK]`)
* **SHA-256 Digest:** `0441d4d446d59a22fe23ef0472c46c158d200983bf2c8bc6bebdd9fa5706c343`
* **Provenance Manifest:** `drewvlabs-blaisebox-rv2-hailo8l-provenance.json` (staged alongside `.img.zst` and `.img.zst.sha256` in `~/lab/releases/brakerrak/`, plus local run copy at [provenance.json](./provenance.json)).
* **Flash Manifest:** [media.json](../../../../../src/images/blaisebox/rv2-hailo8l/media.json).
* **Idempotent Tuner Script:** [blaisebox-rv2-hailo8l.sh](../../../../../src/deeptune/blaisebox-rv2-hailo8l.sh).

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
NODE_ROLE="blaisebox"
TARGET_HOSTNAME="blaisebox-rv2"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="sd"
ADMIN_USER="user"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="ai:hailo"
BRAKERRAK_EDITION="hailo8l"
PIGEON_ROLE="pigeoneer"
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="false"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="false"
```

#### 2. `/etc/modprobe.d/95-blaisebox-rv2-hailo8l.conf`
```conf
options hailo_pci no_power_mode=Y o_dbg=3 force_allocation_from_driver=0 force_desc_page_size=0
```

#### 3. `/etc/sysctl.d/96-blaisebox-rv2-hailo8l.conf`
```ini
vm.nr_hugepages = 0
vm.dirty_background_bytes = 16777216
vm.dirty_bytes = 67108864
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1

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
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
