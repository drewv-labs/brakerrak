<div align="center">

# BlaiseBox-P550:Eswin20T — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Systems Methodology, 5-Layer Controlled Mixed-Inference Ablation Proofs, Race-Car RockOS Trim, Cold-Reboot Verification & Pure-RISC-V ESWIN NPU Training/Compilation Workflow on SiFive HiFive Premier P550 (ESWIN EIC7700X)*

> The initial `BlaiseBox-P550:Eswin20T` build was tuned & validated by Google Gemini 4 Neon Extra via Antigravity CLI with live access to a bare-metal SiFive HiFive Premier P550 (`DevBox-P550`) test node and an external RISC-V `Milk-V Titan` (`BabbageBox-Titan`) synthetic load generator & model compiler workstation.

</div>

---

## 1. Document Purpose & Experimental Method

This engineering log accompanies [build.md](./build.md) as a complete, reproducible record of **how** and **why** `BlaiseBox-P550:Eswin20T` was characterized, tuned across five controlled ablation layers, trimmed into a sub-1 GiB "Race Car" edge AI appliance, compiled into [blaisebox-p550-eswin20t.sh](../../../../../src/deeptune/blaisebox-p550-eswin20t.sh), verified across a full cold reboot, captured as a sysprepped Golden Image, and paired with a working pure-RISC-V `BabbageBox-Titan` training/quantization/compilation toolchain.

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
1. **Before/After Parity:** Every subsystem (non-OS NVMe masking, NPU/DSP devfreq & module parameters, active cooling PWM, SMMU pre-mapping + MMZ cache mode + async depth, 4-hart PLIC IRQ isolation + `st_gmac` ring/coalescing/RPS/`BBR` TCP stack, HS400 eMMC queue/writeback, and Race-Car package/service trim) was ablated individually under identical workloads and durations.
2. **Authentic Mixed-Pipeline C++17 Harness:** Because `/opt/eswin/bin/es_run_model` benchmarks only one `.model` at a time, we built a dedicated C++17 `es-sdk-npu 1.8.0` multi-model inference server (`esnpu_srv`: configurable `sync`/`async`, `ES_NPU_Prepare`, `NOCACHE`/`CACHED` + explicit cache flush, inflight queue depth `q=1..8`, graceful `SIGTERM` drain) and drove it locally and over switched 1GbE from a separate C++17 multi-stream pipelined TCP load generator (`eswin_npu_loadgen`) running on `BabbageBox-Titan` (`UltraRISC UR-DP1000`, 8 harts @ `2.0 GHz`, `64 GiB` DDR4 ECC).
3. **PyArrow-Verified Telemetry & Quantiles:** All 1 Hz hardware telemetry (`npu_busy_ns` utilization, `npu_MHz`, `dsp0_MHz`, `pvt` SoC/DDR temps, `mpq8785` NPU temp/voltage/current, `ina226` board watts, `pac1934` SoM/SoC/CPU watts, `fan_rpm`), per-CPU `/proc/interrupts` deltas, and per-frame RTT/server/NPU latency quantiles (`p50`, `p95`, `p99`, `max`, `σ`) were aggregated via `pyarrow` (`pyarrow.csv`, `pyarrow.compute`).
4. **Zero-Wipe Non-OS NVMe Safety & Cold-Reboot Proof:** The test node carried a seated `1 TB WD_BLACK SN850X` (`0000:01:00.0`) which remained untouched (`0` writes) throughout all phases. No tune was finalized until `sudo brakerrak --role blaisebox --tune eswin20t` and `--tune native` achieved `18/18 [SKIP]` standalone idempotency, survived a full `21.06 s` cold reboot with every sysfs/IRQ/NIC/fan/fstab/NVMe-mask assertion intact, passed `7/7 [PASS]` Day-1 ORT (`ORT-06 = 0`), and reproduced unprivileged post-cold-boot remote mixed-pipeline performance.

---

## 2. Phase 0 — Silicon Reconnaissance & Kernel/Driver Constraints (`ESWIN EIC7700X`)

| Subsystem / Attribute | Verified Hardware / Kernel Value | Systems Tuning Implication |
| :--- | :--- | :--- |
| **Board & SoC** | SiFive HiFive Premier P550 (`ESWIN EIC7700X`) | 4× 3-Wide OoO `SiFive P550` harts (`1.80 GHz`), single shared `4 MiB` L3 cache (`rq_affinity=1` outperforms `rqa=2`!) |
| **Memory & NPU DMA Pool** | `32 GiB` LPDDR5: `25.4 GiB` Linux + `6,144 MiB` `mmz_nid_0_part_0` | Dedicated `6 GiB` contiguous MMZ pool (`SUBSYSTEM=="eswin_heap"`) + `llc_spram0` (`SUBSYSTEM=="dma_heap"`); zero `CONFIG_HUGETLBFS`/`THP` |
| **Integrated AI Complex** | `eic7700_npu` (`1.50 GHz @ 1.05 V`, 10× E31 cores, IOMMU grp 17) + 4× `eic7700_dsp` (`1.04 GHz`, IOMMU grps 13–16) | Non-coherent SMMU DMA: `ES_NPU_Prepare()` pre-mapping and `SYS_CACHE_MODE_CACHED` + `ES_SYS_MemFlushCache()` directly cut latency |
| **Kernel Capabilities** | RockOS (`Debian trixie/sid`), `Linux 6.6.88-win2030` | `CONFIG_BLK_DEV_NVME=y` (must PCIe-unbind non-OS NVMe), `CONFIG_TCP_CONG_BBR=y`, **no `sch_fq`/`sch_fq_codel`/`sch_htb`** (`pfifo_fast` only!) |
| **Thermal & Fan Control** | `thermal_zone0` (`power_allocator`, trip `65.0 °C`) + `eswin_fan_control` (`pwm1` range `0..99%`, stock `50%` = `3,520 RPM`) | `pwm1` is **unbound from `thermal_zone0`** and rejects `100` (`duty < period=100000` -> `-EINVAL`). Setting `pwm1=80` (`~5,275 RPM`) prevents `65 °C` passive NPU throttling at `31.4 W` |
| **Storage (`mmcblk0`)** | Soldered `128 GB` HS400 eMMC (GPT `p1` 2 GiB `/boot`, `p2` 4 GiB unformatted swap, `p3` 110.5 GiB `/`) | RockOS `/etc/fstab` declares `fstype=auto` (`x-systemd.growfs`); DeepTune must match both `ext4` and `auto` |
| **Primary NIC (`end0`)** | `st_gmac` (`50400000.ethernet` + `RTL8211F` GbE PHY) | Supports `ethtool -G` (up to `1024/1024`), `ethtool -C` (`rx-usecs` hardware quantized, e.g., `100 → 99 us`), and `GRO` |

### Critical ESWIN Driver & SDK Errata Discovered During Bring-Up
1. **`SIGKILL` Mid-Inference DSP Mailbox Wedge (`exccause=0x3107`):** Sending `SIGKILL` (`kill -9`) while an NPU/DSP transaction is in flight leaks `eic7700_npu` refcount and wedges the DSP mailbox (`tx mbxlock=0x1, fw_state=2`) until full hardware reboot. Always stop inference servers with `SIGTERM` and drain via `ES_NPU_SynchronizeStream()`.
2. **SDK `1.4.0` vs `1.8.0` Model ABI Incompatibility:** Running legacy `rtmpose_npu_b1_dyn_latency.model` (`es-sdk-sample-npu-rtmpose 1.4.0`) against `es-sdk-npu 1.8.0` triggers `npu_unprepare_dma_buf (-22)` and leaks kernel refcount even on clean `SIGINT`. Do not mix `1.4.0` sample `.model` binaries with `1.8.0` runtime.
3. **ESWIN Runtime API Gotchas:**
   - `ES_NPU_GetNumDevices(&n)` MUST be called prior to `ES_NPU_SetDevice(0)` or `ES_NPU_Submit*` fails with `0xa00f6040` (`NOT_INIT`).
   - `ES_NPU_SubmitAsync` requires an active `ES_NPU_ProcessReport` thread + non-null callback (`callback=nullptr` + `ES_NPU_SynchronizeStream` hangs indefinitely).
   - Always inspect actual tensor batch size via `in_descs[0].dims.n` (for example, `git_resnet50_mix_4x3x224x224_dyn_latency.model` is **batch=1 `150,528 B`** despite `4x3x224x224` in the filename, while `*_dyn_throughput.model` is **batch=4 `602,112 B`**).

---

## 3. Phase 1 — Untuned Baselines & Contention Storm Diagnosis

### 3.1 Untuned Quiescent Baseline (Stock RockOS + DataBroker Residue)
* **Footprint:** `909` installed packages, `4.9 GiB` used on `/`, `853 MiB` RAM used (`243 MiB` shared), `14` running services, `12.31 W` idle board power (`ina226`), `3,550 RPM` fan (`pwm1=50%`).
* **Interrupt Pileup on `CPU 0`:** `end1`, `mmc0`, `51838000.i2c`, `pvt`, and `fan_control` all shared `CPU 0` alongside `50a40000.mbox` (NPU) and `50a8..ae0000.mbox` (4× AI DSP).
* **Untuned HS400 eMMC (`mq-deadline`, `rqa=1`, `ra=128`, `relatime`):**
  * `seq_read`: `343.6 MB/s` (`p99 = 26.08 ms`) | `seq_write`: `218.3 MB/s` (`p99 = 82.31 ms`)
  * `rand_read_4k`: `37.5 MB/s` (`9,150 IOPS`, **`p99 = 5.67 ms`**) | `rand_write_4k`: `56.3 MB/s` (`13,747 IOPS`, `p99 = 9.24 ms`)
  * `rand_rw_70_30`: `5,668 IOPS` R (`p99 = 6.06 ms`) / `2,423 IOPS` W (**`p99 = 13.43 ms`**)
* **Untuned 1GbE (`end0`, `512/512` rings, `rx=204us`, `tx=1000us`, `rmem=212 KiB`, `bbr` on `pfifo_fast`):**
  * LAN ping RTT: `0.139 / 0.182 / 0.397 ms` (`mdev = 0.032 ms`)
  * `iperf3`: 1-stream RX `939 Mbps`, TX `936 Mbps`, 4-stream bidir `851 Mbps` RX (`~1,700 Mbps` agg).

### 3.2 Untuned 4-Model Mixed Pipeline (`yolov3_b1 + resnet50_lat + mobilenet_lat + resnet50_tp [b4]`)
* **Local Untuned (`sync, prep=0, nocache`):** `144.62` batches/s (`253.09` img/s), `yolov3_b1 p50 = 27.31 ms / p99 = 28.51 ms`, `resnet50_tp p99 = 31.39 ms / max = 35.35 ms`.
* **Remote Clean (`15 s, q=1`):** `163.15` batches/s (`259.08` img/s, `406.6 Mbps`), `npu_util = 85.2%`, `board_W = 25.85 avg / 30.44 W max`, `npu_C max = 53.0 °C`.
* **Remote Contention Storm (`15 s, q=1` + eMMC 4K RW `fio` + `200 Mbps iperf3`):**
  * **`npu_util` plunged to `73.2%` (`-12.0 pp`)**, `resnet50_lat max` spiked to **`42.53 ms`**, `resnet50_tp max` spiked to **`46.20 ms`**, `npu_C max = 56.0 °C`.
  * **Per-CPU IRQ Proof (`untuned/irq_storm`):** `mmc0` fired **`227,005` IRQs on `CPU 0`** (`[227005, 0, 0, 0]`) colliding head-on with `50a40000.mbox` (`[2949, 0, 0, 0]`), driving `213,171` reschedule IPIs (`IPI1`).

---

## 4. Phase 1 — Five-Layer Controlled Ablation Matrices

### Layer 1 — Non-OS PCIe NVMe Masking & DataBroker Scrub
Unbinding `0000:01:00.0` (`WD_BLACK SN850X`) from built-in `nvme` and disabling DataBroker services without touching NVMe blocks:
* **Quiescent RAM:** `853 MiB → 554 MiB` (**`-299 MiB`**)
* **Idle Board Power:** `12.31 W → 11.88 W` (**`-0.44 W`**)
* **NVMe IRQs:** `0` (`bound_count = 0`).

### Layer 2 — NPU/DSP Devfreq, Kernel Module Parameters & Active Cooling
| Controlled Ablation | Throughput / Latency Impact | Verdict |
| :--- | :--- | :--- |
| **NPU Devfreq (`1.04 GHz` vs. `1.50 GHz performance`, `polling=0`)** | `109.26 → 145.67` batches/s (**`+33.3%`**); `yolov3_b1` p50 **`36.32 → 27.01 ms` (`-25.6%`)**; eliminates 50 Hz devfreq polling wakeups across NPU + 4× DSP | **KEEP (`performance`, `polling=0`)** |
| **`loop_buf_enable` (`0` vs. `1`)** with `debug=0, dump=0, dsp_log=0` | `loop_buf_enable=1` regressed `resnet50_tp` p99 (`30.44 → 31.24 ms`) with neutral throughput | **KEEP (`loop_buf_enable=0`)** |
| **Active Cooling (`pwm1=50%` `3,520 RPM` vs. `pwm1=80%` `5,275 RPM`)** | Stock `50%` approaches `65.0 °C` passive throttle trip under 31 W soak; `pwm1=80%` holds `61.0 °C` SoC max across 60 s full load with **`0` cooling-device throttle activations** | **KEEP (`pwm1=80%`)** |

### Layer 3 — ESWIN Runtime SMMU Pre-Mapping, Cache Mode & Async Pipelining (`240` batches / `420` imgs local)
| Runtime Configuration | `yolov3_b1` (`p50 / p99 / max` ms) | `resnet50_tp` (`p50 / p99 / max` ms) | Local Throughput | Verdict |
| :--- | :--- | :--- | :--- | :--- |
| `prep=0, NOCACHE, sync (q=1)` | `27.38 / 29.30 / 29.31` | `27.36 / 29.14 / 29.61` | `144.62` bps | Baseline |
| **`prep=1` (SMMU pre-map once), `NOCACHE`, `sync`** | **`27.01 / 27.41 / 27.63`** (**`-1.89 ms` p99**) | `27.01 / 30.21 / 34.10` | `146.78` bps | **KEEP (`prep=1`)** |
| **`prep=1, CACHED + Flush`, `sync (q=1)`** | **`26.75 / 27.76 / 27.81`** (`-2.3%` p50) | **`26.75 / 29.92 / 32.07`** | **`148.03` bps** | **KEEP (`CACHED`)** |
| **`prep=1, CACHED`, `async q=2` (Sweet Spot)** | `53.04 / 55.01 / 55.08` | `52.99 / 55.35 / 55.74` | **`149.65` bps (`261.89` img/s, `99.6%` ceil)** | **KEEP (`q=2`)** |
| `prep=1, CACHED`, `async q=4` | `106.05 / 108.68 / 108.69` (`2×` lat) | `106.05 / 108.98 / 109.36` | `150.10` bps (`+0.3%` only) | Reject (queue bloat) |
| `prep=1, CACHED`, `async q=8` | `211.93 / 215.49 / 215.75` (`4×` lat) | `211.93 / 215.93 / 217.94` | `150.31` bps (`+0.4%` only) | Reject (4× latency) |

### Layer 4 — 4-Hart PLIC IRQ Isolation & `st_gmac` 1GbE Ablation
A 7-point `st_gmac` ablation on `6.6.88-win2030` (no `sch_fq`/`sch_fq_codel`) proved:
1. **`BBR` on `pfifo_fast` beats `cubic` by `+144 Mbps` bidir** (`1,846 Mbps` vs. `1,702 Mbps` aggregate) thanks to BBR's internal TCP pacing.
2. **`GRO = on` beats `GRO = off`** by `+48 Mbps` on `st_gmac` (unlike `x1_emac`, `st_gmac` handles RX checksum offload cleanly in hardware).
3. **Coalescing & RPS Contention Storm Trap Caught:** An intermediate setting (`rx-usecs=32`, `RPS=0xa` spraying softirqs across `CPU 1` + `CPU 3`) fired `494,373` `end0` IRQs and collided with `mmc0` on `CPU 1`, regressing storm throughput (`166.96` bps, `yolov3 max 73.78 ms`). Refining to **`rx-usecs=100` (`99` hw), `tx-usecs=128`, `tx-frames=16`, `RPS=0x8` (`CPU 3` ONLY)** crushed the contention storm:
   * **Throughput:** **`182.74` batches/s (`+5.1%`)**, **`279.71` img/s (`+3.8%`)**, **`431.2 Mbps`**
   * **Tail Latency Reduction vs. Untuned Storm:** `mobilenet_lat max 38.99 → 31.95 ms (-18.1%)`, `resnet50_lat max 42.53 → 33.18 ms (-22.0%)`, `resnet50_tp max 46.20 → 39.27 ms (-15.0%)`
   * **Per-CPU IRQ Isolation (`tuned_ref_storm`):** `50a40000.mbox = [3101, 0, 0, 0]`, **`mmc0 = [0, 214450, 0, 0]` (`0` on `CPU 0`!)**, `end0 = [0, 0, 280363, 0]`, `end1 = [0, 0, 0, 2]`.
   * **LAN Ping RTT:** `0.139 / 0.182 / 0.397 ms → 0.088 / 0.108 / 0.161 ms` (**`-40.7%` avg, `-59.4%` max, `-62.5%` jitter**).

### Layer 5 — HS400 eMMC (`mmcblk0`) 8-Point Queue Ablation (`fio --output-format=json`)
| Config ID | Scheduler / `rq_affinity` / `read_ahead_kb` | Mixed 4K 70/30 Read (`IOPS / p99`) | Mixed 4K 70/30 Write (`IOPS / p99`) | Seq Read (`MB/s / p99`) | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `E1` *(stock)* | `mq-deadline`, `rqa=1`, `ra=128K` | `5,635 / 5.60 ms` | `2,408 / 12.26 ms` | `173.8 / 53.74 ms` | Baseline |
| `E2` | `mq-deadline`, `rqa=2`, `ra=128K` | `5,498 / 5.41 ms` | `2,345 / 15.27 ms` *(regressed!)* | `175.3 / 60.03 ms` | Reject (`rqa=2` hurts single-L3) |
| **`E3` (Winner)** | **`none`, `rqa=1`, `ra=128K`** | **`5,443 / 3.95 ms` (`-29.5%`)** | **`2,320 / 4.01 ms` (`-67.3%`!)** | **`174.5 / 50.59 ms`** | **KEEP (`none, rqa=1, ra=128K`)** |
| `E4` | `none`, `rqa=2`, `ra=128K` | `5,479 / 4.18 ms` | `2,336 / 4.08 ms` | `175.0 / 50.07 ms` | Slightly worse than `E3` |
| `E5` | `kyber`, `rqa=1`, `ra=128K` | `5,566 / 4.23 ms` | `2,377 / 6.52 ms` | `174.1 / 64.23 ms` | Worse write & seq p99 |
| `E6` / `E7` | `none`, `rqa=1`, `ra=256K` / `512K` | `5,377–5,388 / 3.85–4.08 ms` | `2,296–2,299 / 4.11–4.18 ms` | `170.2–174.7 / 50.1–52.7 ms` | Neutral; `128K` avoids excess read-amp |

Applying `E3` (`none`, `rqa=1`, `add_random=0` before `read_ahead_kb=128`) + `noatime,nodiratime,commit=60` + `32M/128M` byte-bounded dirty writeback delivered full-suite validation gains: **`rand_read_4k` `+4.8%` IOPS (`9,150 → 9,586`) with `-58.0%` p99 (`5.67 → 2.38 ms`)**, and **`rand_rw_70_30` read p99 `-36.5%` (`6.06 → 3.85 ms`) / write p99 `-70.8%` (`13.43 → 3.92 ms`)**.

### 60-Second Continuous Full-Load Thermal, Power & Jitter Soak (`q=2, pwm1=80%`)
* **Sustained Throughput:** **`178.53` batches/s (`10,714` batches)**, **`277.47` images/s**, **`435.2 Mbps`**, **`93.9%` steady NPU util (+8.7 pp)**, `0` errors.
* **Power & Thermals:** `28.79 W` active avg / `31.38 W` peak board power, `soc_C` plateaued at **`61.0 °C` max** (< `65.0 °C` passive trip), `npu_MHz = 1500` flat, **`cooling_device0..5 = 0`** (zero throttling), `fan = 5,264–5,277 RPM`.
* **IRQ Isolation Across 60 s:** `50a40000.mbox = [11021, 0, 0, 0]`, `mmc0 = [0, 375, 0, 0]`, `end0 = [0, 0, 1353912, 0]`, `end1 = [0, 0, 0, 7]`.
* **Worker Pinning Finding:** Pinning all 4 streams onto a single CPU (`--worker-cpu 3`) caused occasional `203–210 ms` max spikes when `end0` RPS competed with 4 worker threads; unpinning workers across `CPUs 1–3` (`taskset -c 1-3`) tightened post-cold-boot `yolov3_b1 max` **`3.5×`** (`203.05 → 58.14 ms`, `p50=55.61 / p99=56.83 ms`!).

---

## 5. Phase 2 — "Race Car" Bloat & Footprint Trim

Executed strictly after Phase 1 tuning and soak verification:
1. **Explicit Runtime Pinning (`apt-mark manual`):** Pinned all ESWIN NPU/DSP runtime libraries (`es-sdk-npu`, `es-sdk-dsp`, `es-sdk-memory`, `es-sdk-sys`, `es-sdk-common`, `es-sdk-log`, `es-sdk-numa`, `es-hae`, `es-sdk-video-utils`, `es-hw-watcher`) and core appliance tools (`gdisk`, `cloud-guest-utils`, `zerofree`, `locales`, `linux-perf`, `ethtool`, `zstd`, `rsync`).
2. **Surgical Purge (`601` packages removed):** Purged `es-sdk-sample-npu-*`, `eswin-eic7x-gpu`/`libllvm16t64`/`libgl1-mesa-dri`, `qemu-*`/`ovmf`, `postgresql-18`, `lvm2`/`xfsprogs`/`btrfs-progs`/`nvme-cli`, `firmware-amd-graphics`, `bluez`/`alsa-utils`/`mpv`/`glmark2`, `libvtk9.3`/`libgdal35`/`libqt5*`/`xkb-data`, `binutils`/`gcc-14`/`g++-14`/`linux-headers`, and `fio`/`iperf3`/`cron`/`man-db`. Strictly avoided purging `gcc-14-base` (required by `libgcc-s1`) and `libc-l10n` (required by `locales`), and avoided purging `btop` (which RVDK Day-0 installs, preventing Pass-2 oscillation).
3. **Doc/Man/Locale Strip & Firmware Preservation:** Installed `/etc/dpkg/dpkg.cfg.d/01-blaisebox-nodoc` and stripped non-copyright docs, manpages, and non-EN locales while preserving `/lib/firmware/eic7700_*` and all 344 `/lib/firmware/dsp_kernels/*.pkg.lib`.
4. **Before vs. After Race-Car Metrics:**

| Metric | Untuned RockOS Baseline | Post-Trim & Post-Cold-Boot `BlaiseBox-P550:Eswin20T` | Delta |
| :--- | ---: | ---: | ---: |
| **Installed Packages (`dpkg`)** | 909 | **308** | **`-66.1%` (`-601` pkgs)** |
| **Root Filesystem Used (`/`)** | 4.9 GiB | **972 MiB** | **`-80.6%` (`-3.95 GiB`)** |
| **Loaded Kernel Modules (`lsmod`)** | 25+ (incl. `pvrsrvkm`, ALSA, BT, XFS) | **8** (`eic7700_npu/dsp`, netfilter, `ipv6`) | **`pvrsrvkm` unloaded** |
| **Quiescent RAM Used** | 853 MiB (`243 MiB` shared) | **542 MiB (`0 MiB` shared, `25,439 MiB` avail)** | **`-311 MiB` (`-36.5%`)** |
| **Cold Boot Time (`systemd-analyze`)** | — | **`21.064 s`** (`10.315 s` kernel + `10.749 s` user) | `multi-user` in `9.817 s` |
| **Quiescent 10 s `perf stat`** | `1.077B` cycles / `28,513` faults | **`999.4M` cycles (`0.77 IPC`) / `26,897` faults / `55` migrations** | Clean idle floor |
| **Post-Trim Non-Root Local NPU Parity** | `149.65` bps / `261.89` img/s | **`149.31` bps / `261.30` img/s** | `0%` regression, `ref=0` |

---

## 6. Phase 3 — DeepTune Convergence, Cold-Reboot ORT & Golden Image Capture

### 6.1 End-to-End CLI Convergence & Cold-Reboot Verification
* **Brownfield Persona Flip Safety:** Tested live brownfield flip from `NODE_ROLE="devbox"` (`STORAGE_MEDIA="nvme"`, `ENABLE_POSTGRES="true"`) directly to `sudo brakerrak --role blaisebox --tune eswin20t` and `--tune native`. Both resolved `BRAKERRAK_EDITION="eswin20t"`, switched `STORAGE_MEDIA="sd"` automatically, left the seated `WD_BLACK SN850X` 100% untouched (`bound_count=0`), and converged cleanly.
* **Standalone Idempotency:** `sudo bash src/deeptune/blaisebox-p550-eswin20t.sh apply` returned **`18/18 [SKIP]`** across every file, package, service, udev, sysctl, and fstab check.
* **Cold-Reboot Survival & Day-1 ORT (`day1-post-forge`):**
  * **`7/7 [PASS]`:** `ORT-01_CPU_HARTS=4`, `ORT-02_LPDDR5_CAPACITY=26605840 kB`, `ORT-03_NATIVE_NPU=/dev/npu0 (19.95 TOPS)`, `ORT-04_PRIMARY_NIC_END0=UP`, `ORT-05_THERMAL_IDLE_FLOOR=36.4 °C`, `ORT-06_KERNEL_BUS_HEALTH=0`, `ORT-D1_NATIVE_NPU_RUNTIME=ok`.
  * **Post-Cold-Boot Unprivileged Remote Verification (`15 s, q=2, taskset -c 1-3`):** **`168.07` batches/s (`276.67` img/s, `439.8 Mbps`)**, `yolov3_b1 p50=55.61 / p99=56.83 / max=58.14 ms`, `resnet50_tp p50=55.58 / p99=56.97 / max=58.66 ms`, `SHUTDOWN_CLEAN`, `eic7700_npu ref=0`.

### 6.2 Golden Image Capture & Hygiene Audit
* Before capture, `/boot` (`mmcblk0p1`) free blocks and unused unformatted `mmcblk0p2` (`PARTLABEL="swap"`, 4 GiB) were zeroed so the 6 GiB GPT prefix compresses cleanly under `zstd -19`.
* Captured via `sudo brakerrak build-image --live-root --image-name drewvlabs-blaisebox-p550-eswin20t-rockos-trixie-riscv64.img --hostname blaisebox-p550 --user braker --headroom-mib 1024` in private RAM `tmpfs` scratch (`10,205 MiB` scratch out of `25,435 MiB` free RAM).
* **Golden Image Artifact:** `drewvlabs-blaisebox-p550-eswin20t-rockos-trixie-riscv64.img.zst` (**`187 MiB`** compressed from `8,605 MiB` / `8.40 GiB` raw, **`2.17%`** `zstd -19` ratio, `21,222` files / `232,744` 4K blocks used on `p3`, **`[BRAKERRAK:AUDIT:OK]`**, SHA-256 `d45ba580ac4329cd73ea38ac48aab8f280745a5157e0181e4bee1778dfd95c74`, pinned in [media.json](../../../../../src/images/blaisebox/p550-eswin20t/media.json)).

---

## 7. Pure-RISC-V ESWIN NPU Training, Quantization & Compilation Toolchain (`BabbageBox-Titan`)

To train, quantize, compile, and simulate custom models for `BlaiseBox-P550:Eswin20T` entirely on RISC-V silicon (`BabbageBox-Titan`, `Milk-V Titan`, `UltraRISC UR-DP1000`), we overcame a critical x86-on-RVWMO emulation blocker and built a reusable RVDK toolkit release (`eswin-eic7700x-toolkit-20250730-box64-0.4.5-ultrarisc-dp1000-riscv64.tar.zst`, `62.4 MiB`, SHA-256 `3cb87e7df4afebd3db6e6dee7e4fe97d94c902a11f08b811dc9c78949a2d8ab8`):

### 7.1 Root-Cause Postmortem — Why Stock `qemu-x86_64` Fails on `EsAAC` & How Custom `Box64 v0.4.5` Cures It
* **Failure Mode:** Official `EIC7x_nn-tools_Release_20250730` ships `EsAAC` as a multithreaded x86_64 ELF (`libtimeloop`), `EsQuant 1.0` as CPython 3.10 `.pyc` bytecode (`magic=3439`), and `EsSimulator` as a 32-bit i386 ELF. Under Ubuntu 24.04's stock `qemu-x86_64` `8.2.2` on RVWMO silicon, `EsAAC` aborts immediately with `Fatal glibc error: __pthread_mutex_cond_lock: mutex->__data.__owner == 0`, while pinning to 1 hart causes `libtimeloop` threads to futex-livelock. Ubuntu's apt `box64` `v0.2.6` lacks modern glibc/libm wrappers.
* **The Fix:** Compiled upstream **`Box64 v0.4.5` (commit `f6182e5`)** natively on `UR-DP1000` with **RV64 Dynarec (`-DRV64=1 -DCMAKE_BUILD_TYPE=RelWithDebInfo`)** and **`BOX64_DYNAREC_STRONGMEM=1`**, augmented the extracted `esaac-rootfs` Python 3.10 environment with `esquant-1.0-py3-none-any.whl` + `numba 0.60.0` + `llvmlite 0.43.0`, wrapped `EsSimulator` (`i386`) cleanly via `qemu-i386-static` + explicit `/usr/lib32/ld-linux.so.2`, and paired it with a native `riscv64` Python 3.12 training venv (`PyTorch 2.15.0+cpu`, `torchvision 0.30.0`, `onnx 1.23.2`, `onnxruntime 1.31.0`, `onnxslim 0.1.87`, `opencv 4.11.0`, `pyarrow 26.0.0`).

### 7.2 End-to-End Silicon Validation (`BabbageBox-Titan` → `BlaiseBox-P550:Eswin20T`)
1. **Production Detection Model (`yolov5s_416-sim_extract.onnx`, `--mapper-opt=2`):**
   - Compiled on `BabbageBox-Titan` via `eswin-aac` (`Box64 v0.4.5` RV64 Dynarec) scaling to `~500% CPU` across all 8 harts in **`11m 25s`** (`yolov5s_416_box64_npu_b1.model`, `9.1 MiB`).
   - Executed live on `BlaiseBox-P550:Eswin20T` ESWIN 20T NPU (unprivileged): **`300.05 FPS`** (`min = 3.326 ms`, `avg = 3.333 ms`, `max = 3.344 ms`).
2. **Custom From-Scratch PyTorch Training Pipeline (`TinyAstroClassifier`, `1×3×64×64`, 4 classes):**
   - **Stage 1 (Native `riscv64` PyTorch 2.15 Training + ONNX/onnxslim Export):** `4.18 s` (8 epochs, `98 KB` slimmed ONNX).
   - **Stage 2 (`eswin-quant` INT8 Per-Channel PTQ under `Box64 v0.4.5`):** `87.64 s` including full graphwise & layerwise cosine error analysis (**`99.995%–100.000%` cosine similarity** across all 9 layers), producing `quantized.onnx` + `table.json`.
   - **Stage 3 (`eswin-aac` Compilation under `Box64 v0.4.5`):** `7.82 s` (`tiny_astro_q_npu_b1.model`, `119 KB`).
   - **Stage 4 (`eswin-sim` Hardware Simulation via `qemu-i386-static`):** Loaded SRAM/SDP/PDP/Conv buffers and simulated all 16 ops cleanly.
   - **Stage 5 (Live Execution on `BlaiseBox-P550:Eswin20T` ESWIN 20T NPU):** **`8,298.80 FPS`** (`min = 0.108 ms`, `avg = 0.1205 ms`, `max = 0.150 ms`).
