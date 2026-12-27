<div align="center">

# BlaiseBox-P550:Eswin20T

*Hyper-Tuned SiFive HiFive Premier P550 (ESWIN EIC7700X) Integrated 20 TOPS NPU + 4× AI DSP Edge AI Inference Build*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BlaiseBox-P550:Eswin20T`** as a self-contained, zero-discrete-accelerator RISC-V edge AI inference appliance built around the **[SiFive HiFive Premier P550](https://www.sifive.com/boards/hifive-premier-p550)** (`ESWIN EIC7700X`, 4× 3-Wide Out-of-Order `SiFive P550` harts @ `1.80 GHz`, `32 GiB` LPDDR5 split into `25.4 GiB` Linux RAM + `6 GiB` reserved `mmz_nid_0_part_0` NPU DMA pool) running **RockOS** (`Debian trixie/sid`, `Linux 6.6.88-win2030`) off soldered **128 GB HS400 eMMC (`mmcblk0`)**, driving the integrated **ESWIN 20T NPU (`19.95 TOPS` INT8 @ `1.50 GHz`)** and **4× AI DSPs (`1.04 GHz`)** directly over on-SoC AXI/SMMU without consuming the PCIe Gen3 ×4 expansion slot.

Within the `BrakerRak` Build Editions taxonomy, **`BlaiseBox`** is the dedicated edge AI node role (PostgreSQL, Mosquitto, and NFS-Ganesha cleanly disabled) and **`Eswin20T`** (invoked as `--role blaisebox --tune eswin20t` or `--role blaisebox --tune native`) is the board-native ESWIN EIC7700X NPU + 4× AI DSP edition.

`BlaiseBox-P550:Eswin20T` aligns every hardware, kernel, storage, thermal, and runtime layer:
* **ESWIN 20T NPU (`1.50 GHz`) + 4× AI DSP (`1.04 GHz`) Determinism & Non-Root Access:** Scrubs any stale DataBroker `eic7700_npu`/`eic7700_dsp` blacklist, locks all 4 P550 CPU harts to `1.80 GHz` (`performance`), locks `51c00000.eswin-npu` (`1.50 GHz`) and `52280400.dsp_subsys:es_dsp@0..3` (`1.04 GHz`) to `performance` with `polling_interval = 0` (`+33.3%` throughput and `-25.6%` p50 vs. `1.04 GHz` floor, eliminating 50 Hz devfreq polling wakeups), silences kernel debug/dump paths (`npu_debug_control=0`, `npu_dump_data_enable=0`, `loop_buf_enable=0`, `dsp_log_level=0`), and grants unprivileged access (`0666`) to `/dev/npu0`, `/dev/es-dsp0..3`, `/dev/mmz_vb`, `/dev/dma_heap/llc_spram0`, and `/dev/dma_heap/mmz_nid_*` (`SUBSYSTEM=="eswin_heap"`).
* **Active Thermal Headroom (`pwm1 = 80%`, ~`5,275 RPM`):** RockOS's `eswin_fan_control` PWM controller (`0..99%` scale, stock `50%` = `3,520 RPM`) is NOT bound to `thermal_zone0` (`power_allocator`, passive NPU throttle trip at `65.0 °C`). Raising the boot-persistent cooling floor to **`pwm1 = 80%` (`~5,275 RPM`)** holds a full 60-second `31.4 W` continuous 4-model NPU soak at **`61.0 °C` SoC** with **zero thermal throttling (`cooling_device0..5 = 0`)** and **`1500 MHz` flat** throughout.
* **Non-OS PCIe NVMe Masking (Zero Wipe):** On HiFive Premier P550 nodes carrying a seated PCIe Gen3 ×4 NVMe drive (e.g., `1 TB WD_BLACK SN850X` at `0000:01:00.0`), `BlaiseBox-P550:Eswin20T` automatically defaults `STORAGE_MEDIA=sd` when `/` is on `mmcblk*`, scrubs DataBroker services/fstab/PGDG repos, and unbinds PCIe class `0x010802` from the built-in `nvme` driver (`CONFIG_BLK_DEV_NVME=y`) at boot without writing a single byte to the NVMe drive — releasing `-299 MiB` RAM, `-0.44 W` idle power, and `0` NVMe IRQs.
* **4-Hart PLIC IRQ Isolation & `st_gmac` `BBR + pfifo_fast` 1GbE Stack:** Separates all four high-rate interrupt sources onto dedicated P550 harts — **`CPU 0`** (`50a40000.mbox` NPU + `50a8..ae0000.mbox` 4× DSP), **`CPU 1`** (`mmc0` HS400 eMMC + `51838000.i2c` + `fan_control` + `pvt` + `xhci:usb3`), **`CPU 2`** (`end0` primary 1GbE), **`CPU 3`** (`end1` + `xhci:usb1` + `end0` RPS `0x8` ONLY) — paired with `1024/1024` TX/RX rings, `rx-usecs = 100` (`99` hardware quantized), `tx-usecs = 128`, `tx-frames = 16`, `GRO = on`, `RFS = 32768`, and **`BBR` on `pfifo_fast` (`8 MiB` TCP buffers)** (internal BBR pacing beats `cubic` by **`+144 Mbps` bidir** on `6.6.88-win2030`, cuts LAN ping avg `-40.7%` / max `-59.4%` / jitter `-62.5%`, and eliminates `227,005 → 0` `mmc0` IRQs colliding on `CPU 0` during contention storms).
* **Mixed-Pipeline SMMU Pre-Mapping, Cached MMZ & Async Depth `q = 2`:** Combining one-time `ES_NPU_Prepare()` (`-2.05 ms` / `-7.0%` YOLOv3 p99), `SYS_CACHE_MODE_CACHED` + explicit `ES_SYS_MemFlushCache()`, `q = 2` async pipelining (`99.6%` of hardware ceiling without `q = 4..8` queueing bloat), and spreading worker threads across `CPUs 1–3` (`taskset -c 1-3`) sustains **`178.57` batches/s (`277.52` img/s, `435.2 Mbps`, `93.9%` NPU util)** across a 60-second remote soak and **`168.07` batches/s (`276.67` img/s, `439.8 Mbps`)** post-cold-boot with **`1.22 ms` p50→p99 tail spread** (`yolov3_b1` `p50=55.61 / p99=56.83 / max=58.14 ms`).
* **HS400 eMMC Queue & "Race Car" Footprint:** Applies `scheduler=none`, `rq_affinity=1` (avoiding single-L3 P550 `rqa=2` write-tail regression), `add_random=0` before `read_ahead_kb=128` (Linux `6.12+` safe ordering), `ext4 noatime,nodiratime,commit=60`, and `32 MiB / 128 MiB` byte-bounded dirty writeback — slashing 4K random read p99 **`-58.0%`** (`5.67 → 2.38 ms`) and 70/30 mixed write p99 **`-70.8%`** (`13.43 → 3.92 ms`). Trims RockOS from **`909 → 308` packages (`-66.1%`)**, **`4.9 GiB → 972 MiB` rootfs (`-80.6%`)**, **`8` loaded kernel modules** (`pvrsrvkm` unloaded), **`542 MiB` RAM used**, **`21.06 s` cold boot**, and **`7/7 [PASS]` Day-1 ORT**.

*For the full experimental methodology, ablation matrices, `SIGKILL` driver erratum, and `BabbageBox-Titan` pure-RISC-V training/quantization/compilation workflow, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, AXI/MMZ DMA & 4-Hart PLIC IRQ Topology

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | SiFive HiFive Premier P550 (`ESWIN EIC7700X`) | SPI NOR OpenSBI + U-Boot boot, headless RockOS (`Debian trixie/sid`), `Linux 6.6.88-win2030` (`SMP`, `Sv48`) |
| **CPU Complex** | 4× `SiFive P550` @ `1.80 GHz` (locked `performance`) | 3-Wide Out-of-Order, `rv64gc_zba_zbb`, single shared `4 MiB` L3 cache (`rqa=1` optimal) |
| **System Memory** | `32 GiB` LPDDR5 (`25.4 GiB` Linux + `6 GiB` MMZ DMA) | `mmz_nid_0_part_0` (`6,144 MiB` reserved NPU/DSP DMA heap) + `llc_spram0`; `542 MiB` post-boot RAM used (`25.4 GiB` available) |
| **OS & Model Storage** | `128 GB` HS400 eMMC (`mmcblk0`, GPT `p1` `/boot`, `p2` swap, `p3` `/`) | `331–344 MB/s` seq read, `9,586` 4K read IOPS (`p99 2.38 ms`); `noatime,nodiratime,commit=60`, `sched=none`, `rqa=1`, `ra=128 KiB` |
| **Integrated AI Complex** | **ESWIN 20T NPU (`19.95 TOPS` INT8 @ `1.50 GHz`) + 4× AI DSP (`1.04 GHz`)** | `eic7700_npu` (IOMMU group 17, 10× E31 cores, `/dev/npu0`) + `eic7700_dsp` (IOMMU groups 13–16, `/dev/es-dsp0..3`, 344 DSP kernels); `es-sdk-npu 1.8.0` |
| **PCIe Gen3 ×4 Slot** | Masked / Unbound Non-OS NVMe (`0000:01:00.0`) | Built-in `nvme` (`=y`) unbound at boot when `/` is on `mmcblk*`; NVMe data 100% untouched, `0` NVMe IRQs |
| **Primary Network (`end0`)** | `st_gmac` (`50400000.ethernet` + `RTL8211F` 1GbE PHY) | `1000Mb/s` Full Duplex, `1024/1024` rings, `rx=99us`, `tx=128us/16f`, `GRO=on`, **`BBR` + `pfifo_fast`**, `8 MiB` TCP, `IRQ 92 → CPU 2`, `RPS=0x8` (`CPU 3`), `RFS=32768` |
| **Hardware Telemetry & Cooling** | `pvt` (SoC/DDR) + `mpq8785` (NPU V/I/T) + `ina226` (Board W) + `pac1934` + `eswin_fan_control` | Idle `36.0 °C` SoC / `36.0 °C` NPU / `12.75 W` (`pwm1=80%`, `5,283 RPM`); 60 s full-load soak `61.0 °C` SoC max / `31.38 W` peak (`0` throttling) |

### 4-Hart PLIC IRQ Isolation Map
Because all 4 `SiFive P550` harts share a single L3 cache domain while NPU/DSP mailbox IRQs, HS400 eMMC completions, and 1GbE NAPI compete for CPU latency, every peripheral IRQ domain is pinned to a dedicated hart:

| SiFive P550 Hart | Dedicated Subsystem Role | Pinned IRQ / Affinity Mechanism |
| :--- | :--- | :--- |
| **`CPU 0` (`mask 1`)** | **ESWIN 20T NPU + 4× AI DSP Mailboxes** | `50a40000.mbox` (`IRQ 161`) + `50a8..ae0000.mbox` (`IRQ 157..160`), 100% isolated from eMMC & 1GbE |
| **`CPU 1` (`mask 2`)** | **HS400 eMMC (`mmc0`) + Thermal/I2C/USB3** | `mmc0` (`IRQ 102`), `51838000.i2c`, `fan_control`, `pvt`, `xhci-hcd:usb3` (`rq_affinity=1`) |
| **`CPU 2` (`mask 4`)** | **Primary 1GbE (`end0`) Hardirq + NAPI** | `end0` (`IRQ 92`, `1024/1024` rings, `rx=99us`, `tx=128us/16f`, `GRO=on`) |
| **`CPU 3` (`mask 8`)** | **Secondary 1GbE (`end1`) + `end0` RPS Softirq + USB1** | `end1` (`IRQ 93`), `xhci-hcd:usb1`, `end0/rx-0/rps_cpus = 8` (`CPU 3` ONLY — never sprays onto `CPU 1 mmc0`!) |
| **`CPUs 1–3`** | **Inference Worker Threads (`taskset -c 1-3`)** | Spreads multi-stream worker I/O and tensor copies across 3 harts without touching `CPU 0` NPU mailbox IRQs |

---

## 3. Nine-Layer `BlaiseBox-P550:Eswin20T` Tuning Stack

All layers below are compiled and applied idempotently (`18/18 [SKIP]` on re-run) by [blaisebox-p550-eswin20t.sh](../../../../../src/deeptune/blaisebox-p550-eswin20t.sh):

### A. ESWIN 20T NPU + 4× AI DSP Kernel Hygiene & Non-Root Device Access
* **`/etc/modprobe.d/95-blaisebox-p550-eswin20t.conf` & `/etc/modules-load.d/95-blaisebox-p550-eswin20t.conf`:** Scrubs any stale DataBroker `eic7700_npu`/`eic7700_dsp` blacklist from `90-rvdk-eic7700x-deeptune.conf`, loads `eic7700_dsp` and `eic7700_npu` cleanly at boot, and enforces `options eic7700_npu npu_debug_control=0 npu_dump_data_enable=0 loop_buf_enable=0` and `options eic7700_dsp dsp_log_level=0` (ablation proved `loop_buf_enable=1` regressed `resnet50_tp` p99 `28.70 → 30.99 ms`).
* **Non-Root Udev Rule (`/etc/udev/rules.d/62-blaisebox-p550-eswin20t-npu.rules`):** Sets `MODE="0666"` on `/dev/npu*`, `/dev/es-dsp*`, `/dev/mmz_vb`, `SUBSYSTEM=="dma_heap", KERNEL=="llc_spram0"`, and `SUBSYSTEM=="eswin_heap", KERNEL=="mmz_nid_*"` so inference daemons run unprivileged without `sudo`.

### B. Non-OS PCIe NVMe Masking & DataBroker Scrub (Zero Wipe)
* **`forge.sh` SD Auto-Default Guard:** Automatically sets `STORAGE_MEDIA="sd"` (including across brownfield `devbox → blaisebox` persona flips) whenever `/` is on `/dev/mmcblk*` and PG/NFS are disabled, guaranteeing Stage 2 never formats or touches a seated PCIe NVMe drive.
* **Boot-Persistent PCIe Unbind (`CONFIG_BLK_DEV_NVME=y`):** Stops/disables PG18/Ganesha/Mosquitto, unmounts DataBroker LVs, deactivates `vg_braker`, scrubs `/etc/fstab`, stale `90-rvdk-pg18-hugepages.conf`, and PGDG apt repo files, and unbinds PCIe class `0x010802` (`0000:01:00.0`) from `/sys/bus/pci/drivers/nvme/unbind` on every boot (`bound_count=0`, data 100% preserved).

### C. Clock Locking, Active Cooling Floor (`pwm1=80%`), PLIC IRQ Isolation & `st_gmac` 1GbE
* **`blaisebox-p550-eswin20t-tune.service` (`/usr/local/sbin/blaisebox-p550-eswin20t-tune.sh`):** Ordered strictly **`After=network-online.target multi-user.target eic7700x-cpufreq-performance.service eic7700x-irq-affinity.service rvdk-p550-fusb-off.service`** so RVDK's generic IRQ balancer never clobbers BlaiseBox affinity on cold boot. Locks 4× P550 CPUs (`1.80 GHz`), NPU (`1.50 GHz`, `performance`, `polling_interval=0`), and 4× AI DSP (`1.04 GHz`, `performance`), sets `eswin_fan_control/pwm1 = 80` (`~5,275 RPM`), unloads unused `pvrsrvkm`, pins all 4 PLIC IRQ lanes, and configures `st_gmac` (`1024/1024` rings, `rx-usecs=100`, `tx-usecs=128`, `tx-frames=16`, `GRO=on`, `RPS=0x8` CPU 3 only, `rps_flow_cnt=4096`).
* **`/etc/sysctl.d/96-blaisebox-p550-eswin20t.conf`:** Enables **`BBR`** on `pfifo_fast` (RockOS `6.6.88-win2030` ships `CONFIG_TCP_CONG_BBR=y` without `sch_fq`; internal BBR pacing beats `cubic` by **`+144 Mbps` bidir**) with `8 MiB` TCP buffers, `netdev_max_backlog = 4096`, `rps_sock_flow_entries = 32768`, `tcp_slow_start_after_idle = 0`, `tcp_mtu_probing = 1`, and byte-bounded HS400 eMMC writeback (`32 MiB / 128 MiB`).

### D. HS400 eMMC Queue, Writeback & "Race Car" Footprint Trim
* **Udev Rule (`/etc/udev/rules.d/61-blaisebox-p550-emmc-tune.rules`):** Sets `scheduler="none"`, `rq_affinity="1"`, `add_random="0"`, and **`read_ahead_kb="128"` strictly LAST** (Linux `6.12+` forward-compatible ordering), paired with `ext4`/`auto` `/etc/fstab` `noatime,nodiratime,commit=60`, `32M` `journald`, and a `15s` `NetworkManager-wait-online` cap.
* **Race-Car Package, kmod & Unit Trim:** Pins all ESWIN NPU/DSP runtime packages (`es-sdk-npu`, `es-sdk-dsp`, `es-sdk-memory`, `es-sdk-sys`, `es-sdk-common`, `es-sdk-log`, `es-sdk-numa`, `es-hae`, `es-sdk-video-utils`, `es-hw-watcher`) and appliance utilities (`gdisk`, `cloud-guest-utils`, `zerofree`, `locales`, `linux-perf`), purges 600+ non-AI packages (PowerVR GPU/LLVM/Mesa, QEMU/OVMF, PG18/LVM2/XFS/Btrfs/NVMe CLI, BT/ALSA/Qt/VTK/GDAL, GCC/headers/sample data), blacklists `pvrsrvkm`, `fusb303b`, ALSA, BT/wireless, XFS/Btrfs/DM, strips non-copyright docs/manpages/non-EN locales while strictly preserving `/lib/firmware/eic7700_*` and all 344 `/lib/firmware/dsp_kernels/*.pkg.lib`, and masks non-AI timers/sockets/services.

### E. ESWIN Runtime C++17 Mixed-Pipeline Engineering Rules
1. **Call `ES_NPU_GetNumDevices(&n)` before `ES_NPU_SetDevice(0)`:** Omitting device enumeration returns `0xa00f6040` (`NOT_INIT`) on `ES_NPU_Submit*`.
2. **Pre-Map Task Buffers Once (`ES_NPU_Prepare()`):** Eliminates per-frame SMMU mapping overhead (`-2.05 ms` / `-7.0%` YOLOv3 p99).
3. **Use `SYS_CACHE_MODE_CACHED` + `ES_SYS_MemFlushCache()` & `q = 2` Async Depth:** Pairs `ES_NPU_SubmitAsync()` with a dedicated `ES_NPU_ProcessReport()` thread + callback (`callback = nullptr` hangs `ES_NPU_SynchronizeStream()`). Depth `q = 2` achieves `99.6%` of hardware throughput ceiling (`149.65` vs `150.31` batches/s at `q = 8`) at `4×` lower latency (`53 ms` vs `212 ms`).
4. **Spread Worker Threads Across `CPUs 1–3` (`taskset -c 1-3`):** Avoids saturating a single hart (`yolov3_b1 max` drops **`3.5×`** from `203.05 ms → 58.14 ms`) while keeping `CPU 0` dedicated to NPU/DSP mailbox IRQs.
5. **Graceful `SIGTERM` Drain ONLY (Driver Erratum):** Never `SIGKILL` (`kill -9`) a process mid-inference; abrupt termination leaks `eic7700_npu` refcount and can wedge the DSP mailbox (`exccause=0x3107`) until hardware reboot. Systemd services MUST use `KillSignal=SIGTERM` and drain via `ES_NPU_SynchronizeStream()`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-26` Characterization Log)

> **Testbed & Methodology Note:** All local single-model and mixed-pipeline benchmarks ran directly on bare-metal `SiFive HiFive Premier P550` (`ESWIN EIC7700X`, `Linux 6.6.88-win2030 riscv64`, `32 GiB` LPDDR5, `128 GB` HS400 eMMC, integrated `20T NPU + 4× AI DSP`, `es-sdk-npu 1.8.0`; seated `1 TB WD_BLACK SN850X` NVMe unbound/masked). All remote wire-fed inference, `iperf3`, contention storm, and 60-second soak benchmarks were driven over switched 1GbE from an external RISC-V `BabbageBox-Titan` load generator (`Milk-V Titan`, `UltraRISC UR-DP1000` 8-hart @ `2.0 GHz`, `64 GiB` DDR4 ECC). All CSV latency quantiles and 1 Hz hardware telemetry were aggregated with `pyarrow`.

### A. Single-Model ESWIN 20T NPU & 4× AI DSP Reference Ceilings (`es_run_model`, `1.50 GHz` NPU / `1.04 GHz` DSP)

| Model (`.model`) | Target Engine | Actual Batch (`in_descs[0].dims.n`) | Avg Batch Latency | Throughput | Peak Board Power |
| :--- | :--- | ---: | ---: | ---: | ---: |
| `git_mobilenetv2_mix_4x3x224x224_dyn_throughput.model` | ESWIN 20T NPU | 4 | 2.007 ms | **1,993.0 img/s** | 16.81 W |
| `git_mobilenetv2_mix_4x3x224x224_dyn_latency.model` | ESWIN 20T NPU | 1 (`150,528 B`) | 0.708 ms | **1,412.1 img/s** | 18.63 W |
| `git_resnet50_mix_4x3x224x224_dyn_throughput.model` | ESWIN 20T NPU | 4 (`602,112 B`) | 7.460 ms | **536.2 img/s** | 28.38 W |
| `git_resnet50_mix_4x3x224x224_dyn_latency.model` | ESWIN 20T NPU | 1 (`150,528 B`) | 2.390 ms | **418.2 img/s** | 27.06 W |
| `yolov5s_416_box64_npu_b1.model` *(compiled on Titan via Box64 v0.4.5)* | ESWIN 20T NPU | 1 (`519,168 B`) | 3.333 ms | **300.05 img/s** | — |
| `git_yolov3_416_mix_1x3x416x416_dyn_latency.model` | ESWIN 20T NPU | 1 (`519,168 B`) | 15.950 ms | **62.70 img/s** | 29.88 W |
| `tiny_astro_q_npu_b1.model` *(custom PyTorch → EsQuant → EsAAC on Titan)* | ESWIN 20T NPU | 1 (`12,288 B`) | 0.1205 ms | **8,298.8 img/s** | — |
| `git_mobilenetv2_mix_4x3x224x224_dyn.model` | **4× AI DSP** | 4 | 16.72 ms | **239.2 img/s** | 13.56 W |
| `git_resnet50_mix_4x3x224x224_dyn.model` | **4× AI DSP** | 4 | 36.31 ms | **110.2 img/s** | 14.13 W |

### B. 4-Model Mixed-Pipeline Remote Validation (`BabbageBox-Titan → P550` over 1GbE: `yolov3_b1 + resnet50_lat + mobilenet_lat + resnet50_tp [b4]`)

| Scenario (Raw Wire Ingress, `15 s` steady-state / `60 s` Soak) | Agg. Batches/s | Agg. Images/s | Wire Throughput | Latency (`p50` / `p99` / `max` ms) | Hardware Telemetry / Verified Delta |
| :--- | ---: | ---: | ---: | :--- | :--- |
| **Untuned Clean (`sync, prep=0, nocache, q=1`)** | 163.15 | 259.08 | 406.6 Mbps | `yolov3`: `30.84 / 37.65 / 39.65` · `mobilenet`: `20.21 / 32.23 / 37.97` | `npu_util 85.2%`, `30.44 W` peak, `53.0 °C` NPU (`3,550 RPM`) |
| **Untuned Contention Storm (`q=1` + eMMC `fio` + `200 Mbps iperf3`)** | 173.88 | 269.42 | 418.5 Mbps | `resnet_lat max 42.53` · `resnet_tp max 46.20` · `yolov3 max 42.98` | **`npu_util` dropped to `73.2%` (-12.0 pp)**; **`227,005` `mmc0` IRQs on `CPU 0`**! |
| **Tuned Clean Low-Latency (`q=1, prep=1, cached`)** | **177.03** | **259.51** | — | `mobilenet`: **`14.43 / 28.39`** (`-28.6%` p50) · `resnet_lat`: **`15.04 / 29.32`** (`-25.0%` p50) | `5,272 RPM`, `30.12 W` peak, `56.5 °C` SoC |
| **Tuned Contention Storm (`q=1` + `fio` + `iperf3`, `RPS=0x8`)** | **182.74** | **279.71** | **431.2 Mbps** | `mobilenet max 31.95` (`-18.1%`) · `resnet_lat max 33.18` (`-22.0%`) · `resnet_tp max 39.27` (`-15.0%`) | **`+5.1%` bps, `+3.8%` img/s, `0` `mmc0` IRQs on `CPU 0`** (`214,450` isolated on `CPU 1`) |
| **Tuned 60-Second Continuous Full-Load Soak (`q=2`, `pwm1=80%`)** | **178.53** | **277.47** | **435.2 Mbps** | `10,714` batches sustained, `0` errors | **`93.9%` steady NPU util (+8.7 pp)**, **`31.38 W` peak**, `soc_C max 61.0 °C` (< `65 °C` trip, **`0` throttle**), `1500 MHz` flat |
| **Post-Cold-Boot Race-Car Remote Check (`q=2`, `taskset -c 1-3`, unprivileged)** | **168.07** | **276.67** | **439.8 Mbps** | **`yolov3`: `55.61 / 56.83 / 58.14`** (`1.22 ms` p50→p99!) · **`resnet_tp`: `55.58 / 56.97 / 58.66`** | **`3.5×` tighter `max` tail vs. single-CPU pinning**, `SHUTDOWN_CLEAN`, `eic7700_npu ref=0` |

### C. Storage, Network, Idle Footprint & Cold-Boot Summary
* **HS400 eMMC (`mmcblk0p3` `ext4`):** 4K random read **`9,150 → 9,586 IOPS` (`+4.8%`)**, read p99 **`5.67 → 2.38 ms` (`-58.0%`)**; 70/30 mixed 4K read p99 **`6.06 → 3.85 ms` (`-36.5%`)**, write p99 **`13.43 → 3.92 ms` (`-70.8%` — `3.4×` tighter!)**; sequential read `331.4 MB/s`, sequential write `214.2 MB/s` (`p99 82.31 → 77.07 ms`).
* **1GbE `end0` (`st_gmac`):** LAN ping RTT **`0.139 / 0.182 / 0.397 ms → 0.088 / 0.108 / 0.161 ms`** (**`-40.7%` avg, `-59.4%` max, `-62.5%` jitter**); 4-stream bidir (`BBR` on `pfifo_fast`) **`1,846 Mbps` aggregate** (`+144 Mbps` over `cubic`); zero cross-hart IRQ collisions across `1,353,912` `end0` IRQs in the 60 s soak.
* **Cold-Boot, Race-Car Golden Image & Day-1 ORT:** Full cold reboot in **`21.064 s`** (`10.315 s` kernel + `10.749 s` userspace; `multi-user.target` in `9.817 s`), **`8` loaded kernel modules** (`pvrsrvkm` unloaded), **`308` packages** (`-66.1%` vs. `909`), **`972 MiB` rootfs** (`-80.6%` vs. `4.9 GiB`), **`542 MiB` RAM used / `25,439 MiB` available**, **`0` `fusb303b` IRQs**, **`0` bound NVMe devices**, **`7/7 [PASS]` Day-1 ORT** (`ORT-06_KERNEL_BUS_HEALTH = 0`), **`18/18 [SKIP]`** standalone idempotency, and golden appliance image `drewvlabs-blaisebox-p550-eswin20t-rockos-trixie-riscv64.img.zst` (**`187 MiB`** `zstd -19`, `8.40 GiB` raw, `2.17%` ratio, GPT `p1/p2/p3`, `[BRAKERRAK:AUDIT:OK]`, SHA-256 `d45ba580ac4329cd73ea38ac48aab8f280745a5157e0181e4bee1778dfd95c74`).

---

## 5. Installation, Flashing & Companion Model Training

### Option A — Flash the Pre-Built Race-Car Golden Image (U-Boot Recovery USB → Onboard eMMC)
```bash
# 1. Stage the verified .img.zst onto an ext4 U-Boot recovery USB stick
brakerrak flash p550-eswin20t usb <disk> --from-staging

# 2. Halt U-Boot autoboot on serial console (115200 8N1) and write to onboard HS400 eMMC (mmc 0)
=> usb reset
=> ls usb 0
=> es_fs write usb 0 drewvlabs-blaisebox-p550-eswin20t-rockos-trixie-riscv64.img mmc 0
=> reset
```

### Option B — Converge an Existing RockOS HiFive Premier P550 Node from Scratch
```bash
# Converge BlaiseBox-P550:Eswin20T (both --tune eswin20t and --tune native resolve identically on P550;
# auto-selects STORAGE_MEDIA=sd and leaves any seated PCIe NVMe drive untouched)
sudo brakerrak --role blaisebox --tune eswin20t
# or:
sudo brakerrak --role blaisebox --tune native

# Verify Pass-2 idempotency and live tuning telemetry
sudo brakerrak --role blaisebox --tune eswin20t --no-apt-update
sudo brakerrak deeptune --role blaisebox --tune native status

# Reboot cleanly and verify Day-1 Operational Readiness Test (ORT) & CTD provenance snapshot
sudo systemctl reboot
sudo brakerrak ort --stage day1-post-forge
sudo /opt/eswin/bin/es_hw_watcher -i 1 -c 2
```

### Pure-RISC-V Model Training & Compilation (`BabbageBox-Titan` → `BlaiseBox-P550:Eswin20T`)
Pair `BlaiseBox-P550:Eswin20T` with a `Milk-V Titan` (`BabbageBox-Titan`) equipped with the RVDK ESWIN EIC7700X Toolkit (`eswin-eic7700x-toolkit-20250730-box64-0.4.5-ultrarisc-dp1000-riscv64.tar.zst`) for end-to-end pure-RISC-V model authoring:
```bash
# 1. Train & export ONNX natively on riscv64 (PyTorch 2.15 + torchvision + onnx + onnxslim + pyarrow)
eswin-train-python /opt/rvdk/eswin-ennp/scripts/eswin_e2e_train_compile.py --work-dir /tmp/my_model

# 2. Or invoke each stage independently:
eswin-quant --config_path config.json --preprocess_name ImagenetOpencv   # EsQuant 1.0 PTQ (or QAT via eswin-python310)
eswin-aac --input-model=quant_out/quantized.onnx --quant-stats=quant_out/table.json \
    --batchsize=1 --mapper-opt=2 --output-dir=aac_out --loadable-name=my_model
eswin-sim --model=aac_out/my_model_npu_b1.model --input=ifmap.bin --output=ofmap.bin

# 3. Deploy & benchmark unprivileged on BlaiseBox-P550:Eswin20T:
/opt/eswin/bin/es_run_model -m my_model_npu_b1.model -w 5 -r 100
```
> **Important Compilation Contract:** Always pass **`EsQuant`'s exported `quantized.onnx`** together with `table.json` into `eswin-aac` (not the pre-quantization raw ONNX); compiling pre-quantized ONNX can emit a loadable that segfaults `libedla_runtime.so.1.0` at load time.

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BlaiseBox-P550:Eswin20T Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="blaisebox"
TARGET_HOSTNAME="blaisebox-p550"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="sd"
ADMIN_USER="braker"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="ai:native"
BRAKERRAK_EDITION="eswin20t"
PIGEON_ROLE="pigeoneer"

# Edge AI Node Profile (Data Broker Services Disabled; Non-OS PCIe NVMe Masked)
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="false"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="false"
```

#### 2. `/etc/modprobe.d/95-blaisebox-p550-eswin20t.conf`
```conf
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh)
# Silence kernel debug/dump paths; keep loop_buf_enable=0 (empirical p99 winner)
options eic7700_npu npu_debug_control=0 npu_dump_data_enable=0 loop_buf_enable=0
options eic7700_dsp dsp_log_level=0
```

#### 3. `/etc/sysctl.d/96-blaisebox-p550-eswin20t.conf`
```ini
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh)
# Empirical st_gmac 1GbE winner on 6.6.88-win2030 (no sch_fq; internal BBR pacing beats cubic by +144 Mbps bidir)
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 8388608
net.core.wmem_max = 8388608
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 262144 8388608
net.ipv4.tcp_wmem = 4096 131072 8388608
net.core.netdev_max_backlog = 4096
net.core.rps_sock_flow_entries = 32768
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1

# Byte-bounded HS400 eMMC VM writeback (eliminates 5.1 GiB stock dirty_ratio write stalls)
vm.dirty_background_bytes = 33554432
vm.dirty_bytes = 134217728
vm.dirty_writeback_centisecs = 500
vm.dirty_expire_centisecs = 3000
vm.swappiness = 1
vm.vfs_cache_pressure = 50
```

#### 4. `/etc/udev/rules.d/61-blaisebox-p550-emmc-tune.rules` & `62-blaisebox-p550-eswin20t-npu.rules`
```udev
# HS400 eMMC: none scheduler (-70.8% mixed 4K write p99 vs mq-deadline), rq_affinity=1 (single-L3 P550),
# add_random=0 ordered strictly before read_ahead_kb=128 (Linux 6.12+ blk-sysfs forward-compat)
ACTION=="add|change", KERNEL=="mmcblk[0-9]", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="128"

# Allow unprivileged edge-AI processes access to ESWIN 20T NPU, 4x AI DSP, MMZ VB & LLC SPRAM
KERNEL=="npu[0-9]*", MODE="0666"
KERNEL=="es-dsp[0-9]*", MODE="0666"
KERNEL=="mmz_vb", MODE="0666"
SUBSYSTEM=="dma_heap", KERNEL=="llc_spram0", MODE="0666"
SUBSYSTEM=="eswin_heap", KERNEL=="mmz_nid_*", MODE="0666"
```

#### 5. Reference ESWIN Runtime C++17 Mixed-Pipeline Pattern (`ES_NPU_Prepare` + `CACHED` + Async `q = 2` + Graceful Drain)
```cpp
// Launch unprivileged across CPUs 1-3 (leaving CPU 0 dedicated to NPU/DSP mailbox IRQs):
//   taskset -c 1-3 ./your_eswin_inference_service
ES_U32 dev_count = 0;
ES_NPU_GetNumDevices(&dev_count);  // Required before ES_NPU_SetDevice(0)
ES_NPU_SetDevice(0);

// Load models, query true batch from in_descs[0].dims.n (never guess from filename),
// allocate CACHED MMZ ring buffers (pool = 2 slots/model), and SMMU pre-map once:
ES_SYS_MemAlloc(&buf.phy, &buf.vir, "mmz_in", buf.bytes, SYS_CACHE_MODE_CACHED);
ES_NPU_Prepare(model_id, slot.in_task, slot.out_task);  // Shaves -2.05 ms (-7.0%) off YOLOv3 p99

// Dedicated report thread (mandatory for ES_NPU_SubmitAsync):
//   while (running) ES_NPU_ProcessReport(50 /* ms */);
// Per frame: memcpy -> ES_SYS_MemFlushCache(phy, vir, bytes) -> ES_NPU_SubmitAsync(..., cb, ctx)
// On SIGTERM (NEVER SIGKILL mid-frame!): stop intake -> ES_NPU_SynchronizeStream() -> Unprepare/Unload
```
