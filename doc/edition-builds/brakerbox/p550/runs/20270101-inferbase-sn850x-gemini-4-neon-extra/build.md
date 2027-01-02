<div align="center">

# BrakerBox-P550 InferBase Edition (`SN850X` / `Eswin20T`)

*Hyper-Tuned SiFive HiFive Premier P550 Hybrid Edge Data Broker + Integrated 20 TOPS NPU & 4× AI DSP*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-P550:InferBase`** (`SN850X/Eswin20T`) as an unlocked **`1.80 GHz`**, sub-1 GiB "Race Car" hybrid RISC-V edge appliance built around the **[SiFive HiFive Premier P550](https://www.sifive.com/boards/hifive-premier-p550)** (`ESWIN EIC7700X`, 4× 3-Wide Out-of-Order `SiFive P550` harts @ `1.80 GHz`, `32 GiB` LPDDR5 split into `25.4 GiB` Linux RAM + `6 GiB` DTB-reserved MMZ pool + `512 MiB` CMA) running **RockOS** (`Debian trixie/sid`, `Linux 6.6.88-win2030`) off soldered **128 GB HS400 eMMC (`mmcblk0`)**, paired with a dedicated PCIe Gen3 ×4 native **`4Kn` Dual-LVM `1 TB WD_BLACK SN850X`** (`nvme0n1`) and bonded dual-1GbE **`bond0` (`end0 + end1`, `balance-alb`)**.

Within the `BrakerRak` Build Editions taxonomy, **`InferBase`** (invoked via `sudo brakerrak --role brakerbox --tune inferbase`) fuses the full **`BrakerBox-P550:BlackDrive`** data-brokering stack (**PostgreSQL `18.7 io_uring`**, **NFS-Ganesha `5.9`**, **`CarrierPigeons` / `PigeonCoop` `eb7e1d0`**, loopback **Mosquitto**, dual-1GbE **`bond0`**) with the **`BlaiseBox-P550:Eswin20T`** onboard inference fabric (**`ESWIN 20T NPU`** `19.95 TOPS` INT8 @ `1.50 GHz` + **`4× AI DSP`** @ `1.04 GHz` via `es-sdk-npu 1.8.0` / `es-sdk-dsp 1.8.0` + `344` DSP kernels) — tuned specifically for **simultaneous co-resident mixed ingestion + inference** under sustained thermal soak and live PostgreSQL `CHECKPOINT` contention.

Every hardware, kernel, network, database, NFS, telemetry, NPU/DSP, thermal, and Race-Car trim layer is compiled and verified idempotently (`24/24 [SKIP]`, `30/30 --verify [PASS]`) in [brakerbox-p550-inferbase.sh](../../../../../../src/deeptune/brakerbox-p550-inferbase.sh):

* **4-Hart SiFive PLIC + PCI-MSI Interference Partitioning:** Respects the ESWIN `DWC PCI-MSI` hardware constraint (which fixes `nvme0q0..q4` IRQs to `CPU 0` and rejects affinity writes with `-EIO`) by dedicating **`CPU 0`** exclusively to NVMe PCI-MSI, isolating **`50a40000.mbox` (ESWIN 20T NPU)** + **`50a8..ae0000.mbox` (4× AI DSP)** + quiescent `mmc0`/`i2c`/`fan`/`pvt`/`usb3` onto **`CPU 1`**, pinning **`end0` → `CPU 2`** and **`end1` → `CPU 3`**, and restricting packet steering to **`RPS = 0xc` (`CPUs 2–3` ONLY)** with `RFS = 32768`.
* **Hybrid `st_gmac` Coalescing Optimum (`rx-usecs = 64`):** Empirically bridges `BlackDrive`'s `32 µs` (excessive hardirq load under hybrid NPU + broker traffic) and `BlaiseBox`'s `100 µs` (`-36.9%` NFS duplex collapse). Setting **`rx-usecs = 64`, `tx-usecs = 128`, `tx-frames = 16`, `1024/1024` rings, `GRO = on`, `BBR` + `16 MiB` TCP** simultaneously beats `32 µs` on PG18 TPS (`+17.2%`), PG18 p99 (`-28.8%`), NFS duplex (`+10.1%`), and NPU throughput (`+3.1%`).
* **Unlocked `1.80 GHz` CPU + `1.50 GHz` NPU + `1.04 GHz` DSP + `pwm1 = 90%` Thermal Floor:** Locks all 4 SiFive P550 harts (`1.80 GHz`), `51c00000.eswin-npu` (`1.50 GHz`, `polling_interval = 0`), and all 4 `dsp_subsys:es_dsp@0..3` (`1.04 GHz`) to `performance` with quiet kmod parameters (`npu_debug_control=0`, `npu_dump_data_enable=0`, `loop_buf_enable=0`, `dsp_log_level=0`) and non-root `0666` udev access. Pinning `eswin_fan_control/pwm1 = 90%` (`~5,707 RPM`, `99.3%` of fan max) stabilizes 120 s pre-heated **`28–33 W`** hybrid soaks at **`62.86 °C` `tz0_max`** (`2.14 °C` below RockOS's `65.0 °C` passive trip) with **`0` thermal throttle events**.
* **PostgreSQL `18.7 io_uring` VIP QoS + `PigeonCoop` Elevated Hybrid QoS:** Retains `shared_buffers = 6GB` (`huge_pages = off`, `wal_compression = lz4`, `io_combine_limit = 256kB`, `max_parallel_workers_per_gather = 3`) and VIP cgroup v2 priority (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`) — proven mandatory under hybrid load (lowering VIP QoS or `shared_buffers` collapsed OLTP `-48%` to `-50%`) — paired with **`PigeonCoop` (`eb7e1d0`)** elevated QoS (`CPUWeight=150`, `IOWeight=200`, `GOMEMLIMIT=512MiB`, `batch_size=4000`, `flush_interval=50ms`, `queue_size=131072`, `max_conns=24/min_conns=6`) and warning-free **NFS-Ganesha `5.9`** (`Minor_Versions = 0, 1;`, `RPC_Ioq_ThrdMax = 16`, `MemoryHigh=4G`).
* **Sustained Hybrid Performance & Zero-Drop Guarantee:** Under 120 s thermally-soaked multi-checkpoint hybrid saturation (4 concurrent quantized CNN models on ESWIN 20T NPU + 12-client Scale 500 PG18 TPC-B + NFSv4.1 1 MiB duplex + `4,000 ev/s` `PigeonCoop` firehose + 2 forced live `CHECKPOINT`s flushing `207,440` buffers):
  * **NPU Throughput:** `104.52 →` **`152.82 batches/s (+46.2%)`**, `168.30 →` **`237.04 img/s (+40.8%)`**, `70.2% → 85.9%` util, **`7.03 → 8.61 img/s/W (+22.5%)`**.
  * **`PigeonCoop` CTD Ledger:** Drops eliminated **`60.31% (217,112 lost) → 0.00% (480,016/480,016 committed)`**; commit p50 slashed **`11,430 → 282.8 ms (-97.5%, 40.4× faster)`**; zero-drop ceiling **`16,000 ev/s` (`240,014/240,014`)**.
  * **NFS-Ganesha 5.9:** Duplex throughput lifted **`33.39 → 48.70 MiB/s (+45.8%)`** (`write p99 329.3 → 254.8 ms, -22.6%`).
  * **PostgreSQL 18.7:** Sustains **`340.63 TPS`** (`p50 27.40 ms`) even while absorbing `100%` of the telemetry firehose, 2 live `CHECKPOINT`s, and `+46%` NPU + `+46%` NFS pressure; cold-cache `io_uring + O_DIRECT (data)` cuts Scale 500 scan time **`-20.8%`** (`24.61 s → 19.49 s`, `330.3 MiB/s`).
* **Sub-1 GiB Hybrid Race-Car Golden Image:** Trims RockOS from **`762 → 342` packages (`-55.1%`)** and **`3,576 MiB → 891 MiB` clean rootfs (`-75.1%`)**, cold-boots in **`26.763 s`** with **`systemctl is-system-running = running`**, passes **`30/30 --verify`** and **`13/13 [PASS]` Day-1 ORT**, and compresses to a fail-closed audited **`214.81 MiB` (`225,241,088 bytes`)** `zstd -19` Golden Image (`[BRAKERRAK:AUDIT:OK]`).

*For full experimental methodology, all 21 Phase 1 ablation runs, Phase 2 post-trim parity verification, rejected experiments, root-cause postmortems, and cross-board/NVMe/NPU portability caveats, see [tuning-process.md](./tuning-process.md).*

---

## 2. Provenance Tags, Hardware Topology & 4-Hart PLIC IRQ Map

### Required Subgroup & Provenance Metadata
| Provenance Key | Verified Value |
| :--- | :--- |
| **`run_id`** | `20270101-inferbase-sn850x-gemini-4-neon-extra` |
| **`edition`** | `brakerbox-p550:inferbase` |
| **`generator_model`** | `gemini-4-neon-extra` |
| **`npu_model`** | `eswin20t` (`19.95 TOPS` INT8 @ `1.50 GHz` + `4× AI DSP` @ `1.04 GHz`) |
| **`hailort_version`** | `n/a (es-sdk-npu 1.8.0, es-sdk-dsp 1.8.0, es-hw-watcher 1.8.0)` |
| **`hef_model_set`** | 4-model quantized INT8 ESWIN `.model` suite: `mobilenet_v2_int8_b1` (`224×224×3`), `resnet50_int8_b1` (`224×224×3`), `resnet50_int8_b4` (`4×224×224×3`), `yolov3_int8_b1` (`416×416×3`) |
| **`pcie_gen_width_map`** | `PCIe Gen3 ×4` (`8.0 GT/s ×4`, `LnkCap 16GT/s ×4`) → `0000:01:00.0` `WD_BLACK SN850X 1000GB`; ESWIN 20T NPU & 4× DSP on internal SoC AXI/SMMU (zero PCIe bifurcation) |
| **`aspm_state`** | `Disabled` (`pcie_aspm/policy = [performance]`, `LnkCtl: ASPM Disabled`, `L1.1/L1.2` off) |
| **`dma_coherence`** | `noncoherent` (`arm-smmu-v3` `strict` TLB invalidation + ESWIN `6 GiB` DTB MMZ explicit cache flush) |
| **`storage_layout`** | `blackdrive-nvme` (`4Kn` Dual-LVM `vg_braker`: `45%` XFS `lv_pgdata` + `30%` Btrfs `lv_nfsvault` + `25%` reserve) |
| **`drive_subgroup`** | `sn850x` (`WD_BLACK SN850X 1000GB`, `WDS100T2X0E-00BCA0`, DRAM-backed) |
| **`hmb_state`** | `n/a (DRAM-backed; nvme get-feature -f 0x0d -> Invalid Field 0x4002)` |
| **`fs_type` / `4kn`** | `xfs` (`/mnt/nvme_pgdata`) + `btrfs` (`/mnt/nfs_vault`, `zstd:1`) + `ext4` (`/` & `/boot` eMMC) / **`4kn = true`** (`4096B` `lbaf 1`) |

### Hardware Subsystem Inventory
| Subsystem | Specification | Runtime Convergence |
| :--- | :--- | :--- |
| **Board / SoC** | SiFive HiFive Premier P550 (`ESWIN EIC7700X`) | RockOS (`Debian trixie/sid`), `Linux 6.6.88-win2030` (`SMP`, `Sv48`, `riscv64`) |
| **CPU Complex** | 4× `SiFive P550` 3-Wide OoO @ `1.80 GHz` | `performance` governor locked at `1,800 MHz`; single shared `4 MiB` L3 |
| **NPU & AI DSP** | ESWIN `EIC7700X` 20T NPU + 4× DSP | `1,500 MHz` NPU + `1,040 MHz` DSP0..3 (`performance`, `polling_interval=0`), `/dev/npu0` & `/dev/es-dsp0..3` `0666` |
| **Memory & Pools** | `32 GiB` LPDDR5-6400 (`25.4 GiB` Linux RAM) | `6 GiB` DTB `mmz_nid_0_part_0` + `512 MiB` CMA (`490,872 kB` free, `0` leaks); `CONFIG_HUGETLBFS=n` |
| **OS Storage** | `128 GB` HS400 eMMC (`mmcblk0`) | `sched=none`, `rqa=1`, `add_random=0`, `ra=128 KiB`, `noatime,nodiratime,commit=60`, `systemd-gpt-auto-generator` masked |
| **Payload NVMe** | `1 TB WD_BLACK SN850X` (`nvme0n1`, `4Kn`) | `APST=0 / PS0`, `sched=none`, `rqa=1`, `add_random=0`, `ra=256 KiB`, `max_hw_sectors_kb=128`, steady `28 °C` |
| **Network (`bond0`)** | Dual 1GbE `st_gmac` (`end0` + `end1`) | `balance-alb` (`miimon=100`, MTU `1500`), permanent `end0` MAC in `/run`, `1024/1024` rings, `rx=64µs/tx=128µs/16f`, `GRO=on`, `BBR`, `16 MiB` TCP, `RPS=0xc`, `RFS=32768` |
| **Cooling** | `eswin_fan_control` + `pvt` + `mpq8785` + `ina226` | `pwm1 = 90%` (`~5,707–5,729 RPM`), idle `36.4–37.1 °C`, 120 s `28–33 W` hybrid soak peak `62.86 °C` (`0` throttles) |

### InferBase 4-Hart SiFive PLIC IRQ Isolation Map
| SiFive P550 Hart | Dedicated Subsystem Ownership | Verified Live Affinity (`effective_affinity_list`) |
| :--- | :--- | :--- |
| **`CPU 0`** | **NVMe PCI-MSI ONLY (`nvme0q0..q4`)** | Hardware-fixed by `DWC PCI-MSI` (`smp_affinity` writes return `-EIO`); zero NIC/NPU/eMMC collisions |
| **`CPU 1`** | **ESWIN 20T NPU + 4× AI DSP + Quiescent Peripherals** | `50a40000.mbox` (IRQ 162, `eff=1`), `50a8..ae0000.mbox` (IRQs 158–161, `eff=1`), `mmc0` (`eff=1`), `51838000.i2c`, `fan_control`, `pvt`, `xhci:usb3` |
| **`CPU 2`** | **`end0` (`bond0` Slave 0) + `RPS` Pool** | `end0` (`IRQ 92`, `eff=2`) + `RPS = 0xc` (`CPUs 2–3`) |
| **`CPU 3`** | **`end1` (`bond0` Slave 1) + `RPS` Pool + USB1** | `end1` (`IRQ 93`, `eff=3`), `xhci:usb1` + `RPS = 0xc` (`CPUs 2–3`) |

---

## 3. Nine-Layer `BrakerBox-P550:InferBase` Tuning Stack

All nine layers are compiled into [brakerbox-p550-inferbase.sh](../../../../../../src/deeptune/brakerbox-p550-inferbase.sh) (`check [--pre-forge] | apply [--dry-run] | verify | rollback | status`):

1. **Hybrid Kernel Modules, NPU/DSP Hygiene & Sysctls:** Scrubs `blacklist eic7700_npu/dsp` from `/etc/modprobe.d/90-rvdk-eic7700x-deeptune.conf` (preventing Stage 5D `rvdk --tune data` regressions), auto-loads `bonding`, `tcp_bbr`, `xfs`, `btrfs`, `dm_mod`, `eic7700_dsp`, `eic7700_npu`, sets quiet NPU/DSP options (`npu_debug_control=0 npu_dump_data_enable=0 loop_buf_enable=0`, `dsp_log_level=0`), blacklists only `pvrsrvkm`, `fusb303b` (`/bin/false`), ALSA, BT, and WiFi, scrubs dead `90-rvdk-pg18-hugepages.conf`, and converges `/etc/sysctl.d/96-brakerbox-p550-inferbase.conf` (`64M/256M` dirty bytes, `swappiness=1`, `vfs_cache_pressure=50`, `min_free_kbytes=131072`, `bbr`, `16 MiB` TCP, `netdev_max_backlog=16384`, `netdev_budget=600`, `netdev_budget_usecs=8000`, `somaxconn=4096`, `tcp_tw_reuse=2`, `rps_sock_flow_entries=32768`).
2. **Golden-Image-Safe Dual-1GbE `bond0` (`balance-alb`):** MAC-free `NetworkManager` profiles in `/usr/lib/NetworkManager/system-connections/` + `/usr/local/sbin/brakerbox-bond0-mac.sh` injecting permanent `end0` MAC in `/run` (`dhcp-client-id=mac`) + 15 s `NetworkManager-wait-online` cap.
3. **Non-Root ESWIN 20T NPU / 4× AI DSP / MMZ Udev Rule:** `/etc/udev/rules.d/62-brakerbox-p550-inferbase-npu.rules` (`0666` on `/dev/npu*`, `/dev/es-dsp*`, `/dev/mmz_vb`, `/dev/es_vb*`, `/dev/es_sys*`, `/dev/es_mem*`, `/dev/dma_heap/llc_spram0`, `mmz_nid_*`).
4. **PostgreSQL `18.7 io_uring` + VIP QoS:** `shared_buffers = 6GB` (`4GB` on 16 GB boards), `huge_pages = off`, `effective_cache_size = 18GB`, `work_mem = 64MB`, `maintenance_work_mem = 2GB`, `io_method = io_uring`, `io_workers = 4`, `io_max_concurrency = 128`, `effective_io_concurrency = 200`, `io_combine_limit = 256kB`, `io_max_combine_limit = 512kB`, `wal_compression = lz4`, `max_worker_processes = 12`, `max_parallel_workers = 4`, `max_parallel_workers_per_gather = 3`, `jit = off`, `track_io_timing = on`, plus cgroup v2 VIP QoS (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`).
5. **Dual-Media Storage Udev, SN850X `APST=0/PS0` & Endurance:** `/etc/udev/rules.d/61-brakerbox-p550-inferbase-storage.rules` (`nvme*n*`: `none/rqa=1/add_random=0/ra=256`; `mmcblk*`: `none/rqa=1/add_random=0/ra=128` with `add_random` strictly before `read_ahead_kb`), SN850X `APST=0/PS0`, eMMC `noatime,nodiratime,commit=60`, `/mnt/nfs_vault` Btrfs `compress=zstd:1`, and `64M` journald cap.
6. **Warning-Free NFS-Ganesha 5.9 (`ganesha-inferbase.conf`):** `Minor_Versions = 0, 1;` (avoids Linux `6.6+` `READ_PLUS` `EIO` bug), `RPC_Ioq_ThrdMax = 16`, `RPC_Max_Connections = 256`, `NParts = 17`, `1 MiB` I/O, yield cgroup QoS (`CPUWeight=30`, `IOWeight=25`, `Nice=5`, `MemoryHigh=4G`), and masked legacy `rpcbind`/`nfs-ganesha-lock`.
7. **`PigeonCoop` Hybrid Batching & Elevated QoS:** `batch_size = 4000`, `flush_interval = "50ms"`, `queue_size = 131072`, `max_conns = 24`, `min_conns = 6`, `gpu = false`, `npu = false`, plus `GOMEMLIMIT=512MiB`, **`CPUWeight=150`, `IOWeight=200`**, `MemoryHigh=512M` (and redundant `pigeoneer.service` disabled).
8. **Hybrid Race-Car Trim:** `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`, pins BOTH DataBroker AND ESWIN NPU/DSP runtime packages (`es-sdk-npu`, `es-sdk-dsp`, `es-sdk-video-utils`, `es-hw-watcher`, plus `linux-libc-dev` required by `es-sdk-memory`), purges `420` bloat packages (`es-sdk-sample-npu-*`, OpenCV/VTK/GDAL/Qt/Mesa/LLVM/GCC/`*-dev`/`fio`/`iperf3`), preserves `/lib/firmware/eic7700_*` & `344` `/lib/firmware/dsp_kernels/*.pkg.lib`, and masks unused timers + `systemd-gpt-auto-generator`.
9. **Boot-Persistent Runtime Tune Service (`brakerbox-p550-inferbase-tune.service`):** Cycle-free `After=network-online.target local-fs.target` — locks `1.80 GHz` CPU, `1.50 GHz` NPU & `1.04 GHz` DSP (`performance`, `polling=0`), `0666` NPU/DSP/MMZ perms, **`pwm1 = 90%`**, cures `fusb303b`/`pvrsrvkm`, locks NVMe `APST=0/PS0`, applies InferBase 4-hart PLIC split, sets `st_gmac` (`1024/1024`, **`rx-usecs=64`**, `tx=128/16f`, `GRO=on`, `RPS=c`, `RFS=32768`), and detects/heals live runtime drift automatically on re-runs.

---

## 4. Reference Telemetry & Benchmark Summary (`PyArrow`-Verified)

> **Methodology:** All remote workloads (4-model TCP inference client `eswin_npu_loadgen`, 12-client Scale 500 `pgbench -M prepared`, `fio` NFSv4.1 `1 MiB` 50/50 duplex, and 16-client `pigeon_firehose` MQTT CTD publisher) were driven over switched 1GbE LAN from an external RISC-V `Milk-V Titan` load generator into `DevBox-P550` (`bond0`). Synchronized 1 Hz hardware telemetry (`pvt`, `thermal_zone0`, `mpq8785` NPU rail, `ina226` board W, `eswin_fan_control`, `/proc/esnpu/stat`, `/proc/meminfo` CMA, `/proc/interrupts`, `/sys/class/net` drops, `dmesg` error delta) was aggregated strictly via `pyarrow`.

### A. Isolated Controls vs. Hybrid Burst & Sustained Multi-Checkpoint Matrix
| Regime | Experiment | NPU (`bps` / `ips` / `Mbps`) | NPU `p99` / `YOLOv3 p99` | PG18 `TPS` (`p50` / `p99`) | NFS Duplex (`write p99`) | `PigeonCoop` Drop (`p50` / `p99`) | `tz0 max` / Board W / `ips/W` / Throttles |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Iso NPU (Base)** | `u01_iso_npu` | `162.66 / 258.73 / 406.2` | `35.6 / 36.8 ms` | — | — | — | `54.97 °C` / `25.10 W` / `10.31` / `0` |
| **Iso NPU (Tuned)** | **`t06a_iso_npu`** | **`186.25 (+14.5%) / 278.58 (+7.7%) / 433.1`** | `86.9 / 74.1 ms` *(q=2)* | — | — | — | `55.19 °C` / `25.96 W` / **`10.73 (+4.1%)`** / `0` |
| **Iso Broker (Base)** | `u02_iso_broker` | — | — | `512.85` (`19.7 / 80.2 ms`) | `84.56 MiB/s` (`233.8 ms`) | `8.72%` (`2,983 / 5,346 ms`) | `46.33 °C` / `13.59 W` / — / `0` |
| **Iso Broker (Tuned)** | **`t06b_iso_broker`** | — | — | **`625.69 (+22.0%)`** (`16.6 / 71.2 ms`) | **`95.26 (+12.7%)`** (**`115.9 ms, -50.4%`**) | **`0.00%` (`60,014/60,014`)** (**`119.1 / 456.7 ms`**) | `45.88 °C` / `13.79 W` / — / `0` |
| **Burst Hybrid (Base)** | `u03_burst_hybrid` (`15s, 6k/s`) | `121.81 / 191.11 / 297.3` | `83.5 / 97.2 ms` | `287.47` (`38.4 / 123.4 ms`) | `85.80 MiB/s` (`233.8 ms`) | `49.86%` (`45,131/90,012`, `6,765 / 11,681 ms`) | `53.00 °C` / `22.46 W` / `8.51` / `0` |
| **Burst Hybrid (Tuned)** | **`t06c_burst_hybrid`** (`15s, 6k/s`) | **`137.52 (+12.9%) / 220.83 (+15.6%) / 355.5`** | `195.2 / 153.5 ms` | `190.64` *(absorbing 100% COPY burst)* | `60.31 MiB/s` (`274.7 ms`) | **`0.00%` (`90,014/90,014`)** (**`452.0 / 1,344.8 ms`**) | `53.66 °C` / `26.77 W` / `8.25` / `0` |
| **Burst Hybrid (Post-Trim)** | **`p2_burst_hybrid`** (`15s, 6k/s`) | `130.07 / 215.21 / 344.0` | **`126.6 / 126.9 ms`** | **`368.67`** (`27.8 / 109.5 ms`) | **`81.22 MiB/s`** (`198.2 ms`) | **`0.00%` (`90,013/90,013`)** | `47.91 °C` / `25.30 W` / **`8.51`** / `0` |
| **Sustained Hybrid (Base)** | `u04_sustained_hybrid` (`90s, 4k/s`) | `104.52 / 168.30 / 263.4` | `103.1 / 117.9 ms` | `350.72` (`27.8 / 112.6 ms`) | `33.39 MiB/s` (`329.3 ms`) | `60.31%` (`142,903/360,015`, `11,430 / 12,796 ms`) | `57.77 °C` / `23.93 W` / `7.03` / `0` |
| **Sustained Hybrid (Tuned)** | **`t06d_sustained_multickpt`** (`120s, 2× CKPT`) | **`152.82 (+46.2%) / 237.04 (+40.8%) / 369.3`** | `113.5` / **`112.4 ms`** | **`340.63`** (`27.4 / 244.2 ms`) | **`48.70 (+45.8%)`** (**`254.8 ms, -22.6%`**) | **`0.00%` (`480,016/480,016`)** (**`282.8 / 2,928.4 ms`**) | `58.42 °C` / `27.54 W` / **`8.61 (+22.5%)`** / `0` |
| **Sustained Hybrid (Post-Trim)** | **`p2_sustained_hybrid`** (`90s, CKPT`) | `136.60 / 227.79 / 364.7` | **`98.6 / 102.9 ms`** | **`395.46`** (**`26.9 / 86.9 ms`**) | **`61.46 MiB/s`** (**`208.7 ms`**) | **`0.00%` (`360,013/360,013`)** | `56.70 °C` / `27.91 W` / `8.16` / `0` |

### B. Specialized Proof Points, Cold Boot, ORT & Golden Image
* **`PigeonCoop` Zero-Drop Ceiling (`t06e`):** **`240,014 / 240,014` (`100.00%` zero drops) at `15,999.22 ev/s`** (`668.41 ms` mean commit). Clean-table post-trim replay smoke (`p2_replay_smoke`, `20,013/20,013` @ `4,000 ev/s`): **`p50 = 7.18 ms`, `p99 = 31.59 ms`**.
* **PG 18.7 Cold-Cache `io_method` (`t06f`, Scale 500 `823,969` blks = `6.29 GiB`):** `sync` `24,614.8 ms` (`261.5 MiB/s`) | `worker` `21,470.5 ms` (`299.8 MiB/s`) | `io_uring` buffered `22,991.4 ms` (`280.0 MiB/s`) | **`io_uring + O_DIRECT (data)` `19,489.7 ms` (`330.3 MiB/s`, `-20.8%` vs. `sync`)**.
* **Unprivileged NPU Runtime (`es_run_model` as non-root user, MobileNetV2 INT8):** `min = 0.693 ms`, **`avg = 0.706–0.714 ms` (`1,400–1,417 FPS`)**; `es_hw_watcher`: `1500 MHz`, `1050 mV`, `36.4 °C` idle.
* **Race-Car Trim, Cold Boot & Day-1 ORT:** `762 → 342` packages (`-55.1%`), `3,576 MiB → 891 MiB` clean rootfs (`-75.1%`), **`26.763 s`** cold boot (`11.190 s` kernel + `15.572 s` userspace), **`systemctl is-system-running = running`**, `975 MiB` quiescent RAM used (`25,007 MiB` avail), `24/24 [SKIP]` Pass-2 idempotency, **`30/30 --verify [PASS]`**, and **`13/13 [PASS]` Day-1 ORT** (`ORT-06_KERNEL_BUS_HEALTH = 0`).
* **Golden Appliance Image (`[BRAKERRAK:AUDIT:OK]`):**
  * **Filename:** `drewvlabs-brakerbox-p550-inferbase-rockos-trixie-riscv64.img.zst`
  * **Size:** **`214.81 MiB` (`225,241,088 bytes`)** (`8.48 GiB` audited raw image, **`2.47%`** `zstd -19 -T0` compression ratio)
  * **SHA-256:** `0578a7ce6df938bdae5c69858ca06b47aecd7a3589fd9402cfb6ce2526fb3b48`

---

## 5. Installation & Deployment

### Option A — Flash the Pre-Built Hybrid Golden Image (U-Boot Recovery USB → Onboard eMMC)
```bash
# 1. Stage the verified .img.zst onto an ext4 U-Boot recovery USB stick
brakerrak flash p550-inferbase usb <disk> --from-staging

# 2. Halt U-Boot autoboot on serial console (115200 8N1) and write to onboard HS400 eMMC (mmc 0)
=> usb reset
=> ls usb 0
=> es_fs write usb 0 drewvlabs-brakerbox-p550-inferbase-rockos-trixie-riscv64.img mmc 0
=> reset

# 3. SSH in as default user 'braker' (password: raktime! -> change immediately with passwd),
#    activate the PCIe NVMe payload (4Kn Dual-LVM + fresh PG 18.7 + Ganesha 5.9 + PigeonCoop):
sudo brakerrak init-payload

# 4. Validate Hybrid DataBroker + ESWIN 20T NPU & Day-1 readiness:
sudo /opt/eswin/bin/es_hw_watcher -i 1 -c 2
sudo brakerrak deeptune --role brakerbox --tune inferbase status
sudo bash /usr/local/share/brakerrak/engine/src/deeptune/brakerbox-p550-inferbase.sh --verify
sudo brakerrak ort --stage day1-post-forge
```

### Option B — Converge an Existing RockOS HiFive Premier P550 Node from Scratch
```bash
# Full BrakerBox-P550:InferBase convergence (Dual-LVM 4Kn NVMe + PG 18.7 + Ganesha 5.9 + Mosquitto + ESWIN 20T NPU + bond0 + Race-Car trim)
sudo brakerrak --role brakerbox --tune inferbase --nvme-dev /dev/nvme0n1 --subnet 192.0.2.0/24

# Dry-run, Pass-2 idempotency, live 30/30 invariant verification & rollback
sudo bash /usr/local/share/brakerrak/engine/src/deeptune/brakerbox-p550-inferbase.sh apply --dry-run
sudo brakerrak --role brakerbox --tune inferbase --no-apt-update
sudo bash /usr/local/share/brakerrak/engine/src/deeptune/brakerbox-p550-inferbase.sh --verify
sudo brakerrak deeptune --role brakerbox --tune inferbase status

# Cold reboot & validate 13/13 Day-1 Operational Readiness Test (ORT)
sudo systemctl reboot
sudo brakerrak ort --stage day1-post-forge
```

---

### Reference `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-P550:InferBase Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-p550"
TARGET_ARCH="riscv64"
TARGET_BOARD="eswin-eic7700x"
TARGET_TAG="p550"
RVDK_TUNE_PROFILE="data"
BRAKERRAK_EDITION="inferbase"
STORAGE_MEDIA="nvme"
NVME_DEV="/dev/nvme0n1"
WITH_RAID="false"
LAB_SUBNET="192.0.2.0/24"
ENABLE_POSTGRES="true"
ENABLE_MQTT_BROKER="true"
ENABLE_NFS_SERVER="true"
NFS_BACKEND="ganesha"
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
