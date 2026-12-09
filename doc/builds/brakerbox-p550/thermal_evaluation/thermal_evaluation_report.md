# Thermal Management Evaluation Report — `brakerbox-p550.rak`

**Run ID:** `p550_thermal_20261208T214213Z`  
**Window (UTC):** `2026-12-08T21:42:13Z` → `2026-12-08T21:55:23Z` (13m 11s total: 60s baseline + 600s stress + 120s cooldown; `788` samples @ 1.0 Hz)  
**Physical Envelope:** 1U SilverStone `SST-RM100` chassis · **Ambient Intake ($T_{\text{amb}}$):** `23.0 °C` · **Chassis Airflow:** `3×` stock 1U chassis fans manually controlled & externally powered at **100% (FULL)** · **NVMe Cooling:** `be quiet! MC1 Pro` (heatpipe + finned aluminum M.2 cooler, fins aligned parallel to 1U airflow)  
**Overall Verdict:** **PASS (Over-Cooled Under Current 1U Full-Blast Airflow)** with **3 Actionable Bare-Metal SRE Risks** (unmonitored external-fan SPOF inside 1U lid; zero kernel thermal zones/failsafe throttling; `eswin_fan_control` tach glitch defect)

---

## 1. Executive Summary

A 10-minute full-system stress test simultaneously saturating all four SiFive P550 cores (`stress-ng --cpu 4 --cpu-method matrixprod`), the LPDDR5 memory subsystem (`stress-ng --vm 2 --vm-bytes 4G --vm-method all --vm-keep`), and the PCIe Gen3 x4 NVMe SSD (`fio` `io_uring`, 64 KiB random 80R/20W, QD32, `701.2 MiB/s` sustained) evaluated thermal performance inside the **1U `SST-RM100` chassis at `23.0 °C` ambient** with **3× stock chassis fans at FULL**:

- **Ambient-Normalized SoC Thermals ($\Delta T_{j-a}$):**
  - `PVT1` (`50b00000.pvt`, `fancontrol` input): `41.12 °C` (`+18.12 °C` $\Delta T_{\text{amb}}$) baseline → `45.41 °C` (`+22.41 °C`) steady-state → **`46.78 °C` (`+23.78 °C`) peak**.
  - `PVT2` (`52360000.pvt`, unmonitored hotspot): `41.58 °C` (`+18.58 °C` $\Delta T_{\text{amb}}$) baseline → `45.89 °C` (`+22.89 °C`) steady-state → **`48.13 °C` (`+25.13 °C`) peak**.
  - Total board-to-die thermal resistance ($R_{\text{th},j-a} = \Delta T_{j-a} / P_{\text{board}}$) stayed virtually invariant from idle to full load (**`1.76 → 1.74 °C/W`** on `PVT1`; **`1.81 → 1.78 °C/W`** on `PVT2`), proving the 1U forced-convection tunnel virtually eliminates chassis air-mass heat soak (`t_50%` cooldown in `9–10s`, zero drift outside workload phase transitions).
- **NVMe Forced-Convection & `MC1 Pro` Performance:** The `WD_BLACK SN850X` housed in a **`be quiet! MC1 Pro`** heatpipe cooler (oriented with fin channels parallel to the 1U front-to-back airflow) transferred **448.0 GB** in 10 minutes (`+354.6 GB` read, `+93.4 GB` written via SMART) yet rose only **`+6.85 °C → +11.85 °C` above ambient** (`29.85 °C → 34.85 °C` peak — **`55.0 °C` below `temp1_max=89.85 °C`**), with **0** SMART T1/T2 thermal transitions and **0** media/AER errors. Un-cooled SN850X drives routinely reach `+30–50 °C` over ambient under equivalent load; the smooth 7-minute thermal ramp (`+0.4 °C/min` into a flat `33.3–33.5 °C` equilibrium) and gradual cooldown directly reflect the combined high thermal mass of the `MC1 Pro` copper heatpipe/aluminum body and aligned 1U ducted fin airflow.
- **Power Accounting & Clock Stability:** `INA226` board 12V power rose from **`10.27 W`** idle to **`12.76 W`** mean / **`14.13 W`** peak (`12V` rail droop `-59 mV` / `-0.48%`). **Boundary note:** `INA226` measures only the P550 motherboard, on-board CPU fan, and NVMe SSD — it **excludes** the externally powered 3× `SST-RM100` chassis fans and external USB HDD enclosures. All 4 cores held **`1400.0 MHz`** flat (`0.0 MHz` std dev, zero throttling).
- **On-Board Fan & Chassis Over-Cooling Margin:** The on-board CPU fan ramped from `3,282 RPM` (`51.5%` PWM) to `4,035 RPM` (`65.1%` PWM), leaving **`34.9%` PWM (~1,850 RPM)** headroom on the CPU fan alone — *on top of* the 3× chassis fans running continuously at 100%. At `23 °C` ambient, the platform is significantly **over-cooled** (offering acoustic and fan-wear reduction headroom via a stepped chassis-fan sweep), and retains margin all the way to **`35–40 °C` rack intake** under full chassis airflow.
- **Critical 1U Architectural Risks:**
  1. **Unmonitored External Chassis-Fan SPOF + Zero Kernel Thermal Zones (HIGH):** The 3× `SST-RM100` chassis fans are manually controlled and externally powered with **zero tachometer/power visibility** to the P550 OS, while `/sys/class/thermal/thermal_zone*` is empty and `cpufreq` is pinned to `performance` (`1.4 GHz`). Loss of external fan power inside a sealed 1U (`44.45 mm`) chassis would leave the SN850X and SoC without forced convection, OS detection, or kernel failsafe throttling.
  2. **`eswin_fan_control` Tachometer Glitch Bug (MEDIUM):** `6/788` reads (`0.76%`) from `hwmon0/fan1_input` returned corrupt spikes (`6,575`, `7,622`, `1.53M–1.60M`, and `3,000,000,000 RPM` — a 50 MHz divide-by-one counter race), requiring median/bounds filtering before `pigeoncoop` / `pigeons_ctd` ingestion.
  3. **Unmonitored Hotspot (`PVT2`) & NVMe Blind Spot (LOW-MEDIUM):** `/etc/fancontrol` polls only `PVT1` (`50b00000.pvt`), ignoring the hotter `PVT2` (`52360000.pvt`, up to `+2.27 °C` hotter and `2.7×` deeper Vcore IR droop) and `hwmon3` (NVMe).

![brakerbox-p550.rak 10-Min Thermal Validation Telemetry](/Users/drew/.gemini/antigravity-cli/brain/5d0a1332-7aa1-4be3-9345-f9ba25ef1e0b/thermal_stress_telemetry.png)

---

## 2. Baseline Provenance & Physical Boundary Manifest

| Parameter | Observed / Declared Configuration |
|---|---|
| **Hostname / Architecture** | `brakerbox-p550` (`riscv64`), SiFive HiFive Premier P550 / ESWIN EIC7700X |
| **Chassis & Thermal Envelope** | **1U SilverStone `SST-RM100`** rackmount chassis; **$T_{\text{amb}} = 23.0 °C$** intake |
| **Chassis Cooling (External)** | **3× stock 1U chassis fans @ 100% (FULL)**, manually controlled, **externally powered** (unmonitored by P550 `hwmon` and excluded from `INA226` `sys_power`) |
| **On-Board Cooling (`hwmon0`)** | `eswin_fan_control` (`50b50000.fan_control`), regulated by `fancontrol.service` (`/etc/fancontrol`: `INTERVAL=5s`, `hwmon1/temp1_input` → `hwmon0/pwm1`, linear `25°C→25 PWM` to `60°C→255 PWM`) |
| **OS / Kernel / Firmware** | Ubuntu 24.04.5 LTS, `Linux 6.12.33-1-premier #6 SMP PREEMPT_DYNAMIC`, Firmware `2024.01` |
| **CPU Complex & Frequency** | 4× SiFive P550 (`rv64imafdch_zicsr_zifencei_zca_zcd_zba_zbb_sscofpmf`, `sv48`), `policy0` governor=`performance`, locked at `1400 MHz` (`24–1400 MHz` range) |
| **Memory & HugePages** | `32.98 GB` (`31.45 GiB`) LPDDR5, `Swap: 0 B`, `4,608 × 2 MiB` (`9.0 GiB`) HugePages reserved for PostgreSQL 18 (`MemAvailable: 22.0 GiB` baseline) |
| **NVMe Storage & Cooler (Tested)** | `nvme0n1`: Sandisk `WD_BLACK SN850X 2000GB` (`1.8 TiB` reported by `lsblk`), PCIe Gen3 x4 (`LnkSta: 8GT/s x4`, cap `16GT/s x4`), LVM+XFS at `/mnt/nvme_pgdata`; mounted in **`be quiet! MC1 Pro`** heatpipe M.2 cooler with fins aligned lengthwise to 1U airflow |
| **Other Storage (Isolated)** | Root eMMC `mmcblk0` (`116.5 GiB`); 8× external USB 3.0 SATA HDDs via JMicron JMS567 bridges (`/mnt/lilblu_wdb24`, `/mnt/bigred_wdr48`) — intentionally excluded |
| **Sensor Topology (`hwmon`)** | `hwmon0`: `eswin_fan_control` · `hwmon1`: `50b00000.pvt` (`temp1_offset=15`) · `hwmon2`: `52360000.pvt` (`temp1_offset=15`) · `hwmon3`: `nvme` (`max=89.85°C`, `crit=93.85°C`) · `hwmon4`: `ina226` (`Rshunt=1000 uOhm`). `/sys/class/thermal/thermal_zone*` = **empty**. |
| **Active Production Services** | `postgresql@18-main`, `nfs-ganesha`, `pigeoncoop`, `mosquitto`, `fancontrol`, `es-bmcd` (all `active` pre- and post-test) |

---

## 3. Stress Workload & Execution Profile

All three stressors ran concurrently at `nice -n 5` while the 1 Hz Python telemetry sampler & thermal watchdog (`nice -n -5`, abort thresholds: `PVT >= 85°C`, `NVMe >= 78°C`, `MemAvailable < 2 GiB`) recorded monotonic 1.000s intervals:

| Subsystem | Tool & Command Profile | Execution Summary |
|---|---|---|
| **CPU Compute (4 Cores)** | `stress-ng --cpu 4 --cpu-method matrixprod --timeout 600s` | `21,817 bogo ops` (`36.35 bogo ops/s` real, `1234.6s` user + `36.1s` sys), exit `0` |
| **Memory (LPDDR5)** | `stress-ng --vm 2 --vm-bytes 4G --vm-method all --vm-keep --timeout 600s` | `34,881,460 bogo ops` (`57,613.2 bogo ops/s` real, `605.4s`), exit `0`; `MemAvailable` held at `17.73–18.26 GiB` |
| **PCIe / NVMe I/O** | `fio --ioengine=io_uring --direct=1 --rw=randrw --rwmixread=80 --bs=64k --iodepth=32 --size=4G --runtime=600` on `/mnt/nvme_pgdata/.thermal_stress_scratch_*` | **Read:** `352.87 GB`, `560.87 MiB/s`, `8,974 IOPS` (lat mean `2.67 ms`, p95 `6.32 ms`, p99 `9.50 ms`)<br>**Write:** `88.27 GB`, `140.30 MiB/s`, `2,245 IOPS` (lat mean `3.57 ms`, p95 `8.45 ms`, p99 `11.99 ms`)<br>**Combined:** `701.17 MiB/s`, `11,219 IOPS`, exit `0`; scratch cleaned & verified |

---

## 4. Quantitative Telemetry Summary (Ambient-Normalized to $T_{\text{amb}} = 23.0 °C$)

### 4.1 Phase-by-Phase Comparison

| Metric | Quiescent Baseline (60s) | Full Stress — All (600s) | Stress Steady-State (Min 5–10) | Cooldown End (`t+120s`) | Stress Peak (All 600s) |
|---|---:|---:|---:|---:|---:|
| **SoC `PVT1` (`50b00000.pvt`)** | `41.12 °C` (`+18.12 °C`) | `45.03 °C` (`+22.03 °C`) | `45.41 °C` (`+22.41 °C`) | `41.30 °C` (`+18.30 °C`) | **`46.78 °C` (`+23.78 °C`)** |
| **SoC `PVT2` (`52360000.pvt`)** | `41.58 °C` (`+18.58 °C`) | `45.38 °C` (`+22.38 °C`) | `45.89 °C` (`+22.89 °C`) | `42.23 °C` (`+19.23 °C`) | **`48.13 °C` (`+25.13 °C`)** |
| **Die Delta (`PVT2 - PVT1`)** | `+0.46 °C` | `+0.35 °C` (`p95 +1.58`) | `+0.48 °C` | `+0.92 °C` | **`+2.27 °C`** |
| **NVMe Composite (`hwmon3`)** | `29.85 °C` (`+6.85 °C`) | `32.43 °C` (`+9.43 °C`) | `33.30 °C` (`+10.30 °C`) | `30.85 °C` (`+7.85 °C`) | **`34.85 °C` (`+11.85 °C`)** |
| **Board Power (`INA226`)* ** | `10.27 W` (`±0.08`) | `12.76 W` (`±0.45`) | `12.89 W` | `10.25 W` | **`14.13 W`** (`+512s`) |
| **Board-to-Die $R_{\text{th},j-a}$ (`PVT1` / `PVT2`)** | `1.76` / `1.81 °C/W` | `1.73` / `1.75 °C/W` | `1.74` / `1.78 °C/W` | `1.79` / `1.88 °C/W` | — |
| **12V Rail Voltage / Current** | `12.358 V` / `0.832 A` | `12.324 V` / `1.036 A` | `12.322 V` / `1.046 A` | `12.358 V` / `0.830 A` | `12.299 V` min (`-0.48%`) / `1.155 A` |
| **`PVT1` / `PVT2` Core Voltage** | `792.3` / `789.8 mV` | `791.0` / `785.7 mV` | `790.9` / `785.2 mV` | `792` / `790 mV` | `788.0` (`-4.3`) / **`778.0 mV` (`-11.8 mV`)** |
| **On-Board CPU Fan (filtered)** | `3,282 RPM` (`±50`) | `3,806 RPM` (`±105`) | `3,858 RPM` | `3,271 RPM` | **`4,035 RPM`** |
| **CPU Fan PWM / Duty Cycle** | `131.4` (`51.5%`) | `156.0` (`61.2%`) | `158.6` (`62.2%`) | `132` (`51.8%`) | **`166` (`65.1%`)** |
| **CPU Frequency (`policy0`)** | `1400.0 MHz` | `1400.0 MHz` (`±0.0`) | `1400.0 MHz` | `1400.0 MHz` | `1400.0 MHz` (0 throttle) |
| **CPU Utilization (`busy%`)** | `2.06%` | `99.54%` (`med 100.0%`) | `99.95%` | `0.8%` | `100.0%` (`81.5%` usr / `18.1%` sys) |
| **NVMe Throughput (R + W)** | `0.01 MiB/s` | `696.5 MiB/s` | `690.7 MiB/s` | `0.00 MiB/s` | `1,661.4 MiB/s` burst |

*\*Values in parentheses for temperatures indicate rise above ambient ($\Delta T_{\text{amb}} = T - 23.0 °C$). `INA226` board power excludes the 3× externally powered `SST-RM100` chassis fans.*

### 4.2 Ambient Intake Derating Envelope (1U `SST-RM100`, 3× Chassis Fans @ 100%)

Using linear superposition of the measured peak rises ($\Delta T_{\text{PVT1}} = +23.8 °C$, $\Delta T_{\text{PVT2}} = +25.1 °C$, $\Delta T_{\text{NVMe}} = +11.9 °C$) — which is slightly conservative above `23 °C` because the on-board CPU fan ramps up further toward 100% PWM:

| Intake $T_{\text{amb}}$ | Deployment Scenario | Projected Peak `PVT1` | Projected Peak `PVT2` | Projected Peak `NVMe` | Projected CPU Fan PWM | Thermal Margin Status |
|---:|---|---:|---:|---:|---:|---|
| **`23 °C`** | **Measured Lab Baseline (Dallas indoor)** | **`46.8 °C`** | **`48.1 °C`** | **`34.9 °C`** | **`65.1%`** (`166/255`) | **PASS — Over-cooled** |
| **`27 °C`** | ASHRAE Recommended Upper Bound | `50.8 °C` | `52.1 °C` | `38.9 °C` | `76.2%` (`194/255`) | **PASS — Ample headroom** |
| **`30 °C`** | Warm Homelab / Unconditioned Rack | `53.8 °C` | `55.1 °C` | `41.9 °C` | `84.0%` (`214/255`) | **PASS — Below `MAXTEMP`** |
| **`35 °C`** | ASHRAE A2 Max / Warm Garage Rack | `58.8 °C` | `60.1 °C` | `46.9 °C` | `96.9%` (`247/255`) | **PASS — CPU fan near 100%** |
| **`40 °C`** | Hot Observatory / Edge Enclosure | `63.8 °C` | `65.1 °C` | `51.9 °C` | `100.0%` (`255/255`) | **PASS — Saturated PWM, safe die** |
| **`45 °C`** | Extreme Summer Field Enclosure | `68.8 °C` | `70.1 °C` | `56.9 °C` | `100.0%` (`255/255`) | **MARGINAL — Watchdog mandatory** |

### 4.3 Minute-by-Minute Stress Progression

| Stress Min | `PVT1` Mean (Max) | `PVT2` Mean (Max) | `NVMe` Mean | Board Power | CPU PWM | NVMe I/O | Notes |
|---:|---:|---:|---:|---:|---:|---:|---|
| **Min 1** | `44.02 °C` (`45.20`) | `44.44 °C` (`45.65`) | `30.75 °C` | `12.73 W` | `148.6` | `640 MiB/s` | Initial thermal step response (`+3.5 °C` in 45s) |
| **Min 2** | `44.54 °C` (`45.65`) | `44.87 °C` (`46.55`) | `30.97 °C` | `12.60 W` | `152.7` | `709 MiB/s` | Rapid convergence to initial plateau |
| **Min 3** | `44.88 °C` (`45.65`) | `45.05 °C` (`46.33`) | `31.38 °C` | `12.69 W` | `154.8` | `681 MiB/s` | Equilibrium plateau #1 |
| **Min 4** | `44.90 °C` (`45.88`) | `44.98 °C` (`46.33`) | `31.92 °C` | `12.51 W` | `155.2` | `678 MiB/s` | Flat die temp; NVMe slow soak (`+0.5°C/min`) |
| **Min 5** | `44.90 °C` (`45.65`) | `45.00 °C` (`45.88`) | `32.60 °C` | `12.68 W` | `155.1` | `735 MiB/s` | Flat die temp |
| **Min 6** | `44.68 °C` (`45.88`) | `44.82 °C` (`45.42`) | `32.88 °C` | `12.49 W` | `154.2` | `713 MiB/s` | Flat die temp |
| **Min 7** | `44.90 °C` (`45.65`) | `45.01 °C` (`45.65`) | `33.32 °C` | `12.58 W` | `155.2` | `723 MiB/s` | NVMe equilibrium reached (`~33.4 °C`, `+10.4 °C ΔTamb`) |
| **Min 8** | `45.47 °C` (`46.55`) | `46.07 °C` (`47.23`) | `33.42 °C` | `13.04 W` | `159.0` | `684 MiB/s` | High-power `vm-method` transition (`+0.55 W` step) |
| **Min 9** | `46.01 °C` (`46.78`) | `46.96 °C` (`47.91`) | `33.33 °C` | `13.31 W` | `162.3` | `676 MiB/s` | Peak thermal/power phase (`V2` droop `-6.8 mV` avg) |
| **Min 10** | `46.00 °C` (`46.78`) | `46.62 °C` (`48.13`) | `33.47 °C` | `13.04 W` | `163.3` | `676 MiB/s` | Peak `PVT2 48.13 °C` @ `s+543s`; returns to `12.75 W` after `s+570s` |

---

## 5. Deep-Dive Engineering Analysis

### 5.1 1U `SST-RM100` Thermal Path Decomposition & Dynamics
- **Why Idle Die Temp Is `+18.1 °C` Above Ambient Despite Full 1U Airflow:** Even with 3× stock 1U fans at 100% and the CPU fan at `3,282 RPM`, `PVT1`/`PVT2` idle at `41.1–41.6 °C` (`+18.1–18.6 °C` above `23.0 °C` ambient) on `10.27 W` quiescent board power (`1.76–1.81 °C/W`). Because the NVMe sits only `+6.85 °C` above ambient (`29.85 °C`) and cooldown is exceptionally rapid (`t_50% = 9–10s`, `PVT1` returning to `+0.18 °C` above baseline in `120s`), the **chassis-to-ambient ($R_{\text{th},c-a}$) resistance is near zero** — the 3× 1U fans are flushing the `SST-RM100` interior completely. The `+18–25 °C` die rise is dominated by the local **SoC package → TIM → heatsink ($R_{\text{th},j-c} + R_{\text{th},c-s}$)** path (plus the driver's fixed `temp1_offset=15` sysfs calibration offset on both PVT sensors) and the `1400 MHz` `performance` governor holding idle clocks high.
- **Root Cause of the Minute 8–10 Step (`s+450..570s`):** Rather than 1U chassis heat soak, the `120s` step increase (`Pwr: 12.55 W → 13.31 W`, `PVT2: 45.0 °C → 47.2 °C`, `dPVT: +0.15 °C → +1.16 °C`, `V2: 786.5 mV → 783.0 mV`) coincided precisely with a high-toggle-rate `stress-ng --vm-method all` phase, and immediately reverted to `12.75 W` / `dPVT +0.07 °C` / `V2 786.1 mV` during `s+570..600s`.
- **Incremental Closed-Loop Thermal Impedance:** Across the baseline-to-steady-state delta (`ΔP = +2.62 W`, `ΔT_PVT1 = +4.28 °C`), the active heatsink + CPU fan loop achieves **`1.64 °C/W`** incremental impedance (assisted by `+576 RPM` on-board fan ramp).
- **Silicon Process Monitors (PVT Ring Oscillators):** `PVT2`'s on-die ring-oscillator counts shifted more strongly than `PVT1`'s (`ULVT: 466.5 → 463.2 [-3.2]`, `LVT: 346.1 → 343.6 [-2.5]`, `SVT: 266.9 → 264.5 [-2.3]` vs `PVT1`'s `-2.0 / -0.9 / -0.4`), corroborating that `52360000.pvt` sits physically closer to the active compute/memory current density peak.
- **NVMe `MC1 Pro` Thermal-Mass & Fin-Alignment Signature:** The NVMe temperature curve exhibits classic heatpipe-heatsink RC behavior: a slow, heavily damped soak over Minutes 1–7 (`29.85 → 33.32 °C`) as the `MC1 Pro`'s double-sided aluminum/copper mass absorbs controller/NAND heat, followed by flat equilibrium (`33.3–33.5 °C`, `+10.4 °C` $\Delta T_{\text{amb}}$) as lengthwise airflow down the fin channels matches dissipation, and a slower cooldown tail (`-3.0 °C` over 120s vs `50%` die decay in `9–10s`). This high thermal capacitance also provides meaningful transient ride-through buffer against short airflow dips compared to a bare M.2 module.
- **Total Wall-Power / Cooling-Efficiency Tradeoff:** At `10.3–14.1 W` board power, running 3× 1U high-static-pressure 40mm chassis fans at 100% externally likely consumes a comparable fraction of total system power (typically `~5–12 W` combined across 3× 1U fans) solely to remove ~13 W of heat. Paired with the `MC1 Pro`'s aligned fin surface area, there is substantial room to dial back chassis fan duty cycle once characterized.

### 5.2 Closed-Loop `fancontrol.service` Characterization (On-Board CPU Fan)
- **Control Law Verification:** `/etc/fancontrol` implements $\text{PWM}_{\text{target}} = 25 + 6.5714\,(T_{\text{PVT1}} - 25)$. Measured tracking error across all `788` samples was **`-0.55 ± 3.08 PWM`** (bounded by `INTERVAL=5s`).
- **Fan RPM Linearity & Ceiling:** Excluding the 6 hardware tach glitches (Section 5.3), the on-board fan obeys:
  $$\text{RPM} = 21.00 \times \text{PWM} + 527.8 \quad (R^2 = 0.9807)$$
  Extrapolated ceiling at `PWM = 255` (`MAXTEMP = 60 °C`) is **`~5,883 RPM`**. Peak stress operation (`4,035 RPM` @ `PWM 166`) used **65.1% PWM**, leaving **`34.9%` PWM (~1,850 RPM)** of unused on-board fan capacity.

### 5.3 Identified Hardware / Software Defects & 1U Architectural Risks

> [!CAUTION]
> **Finding 1 (HIGH) — Unmonitored External Chassis-Fan SPOF + Zero Kernel Thermal Protection in 1U Enclosure**
> - Inside a tight 1U `SST-RM100` (`44.45 mm` height), passive convection is minimal; the `34.9 °C` SN850X result and near-zero chassis heat soak depend directly on the **3× externally powered, manually controlled chassis fans**.
> - The P550 OS has **zero visibility** into external chassis fan power/tachometer state, `/sys/class/thermal/thermal_zone*` is completely empty (`dmesg`: `hwmon1/2/3: temp1_input not attached to any thermal zone`), and `cpufreq` is locked to `performance` (`1.4 GHz`).
> - **Compounded Failure Mode:** If the external fan rail loses power or a manual controller fails while unattended, the `MC1 Pro`'s thermal mass will delay the initial NVMe spike, but without forced convection inside the sealed 1U lid the VRM/SoC and NVMe will steadily heat-soak with **no OS fan-loss alert, no NVMe-driven CPU fan ramp, no passive cpufreq throttling, and no emergency thermal shutdown**.

> [!WARNING]
> **Finding 2 (MEDIUM) — `eswin_fan_control` Tachometer Counter Glitch (`0.76%` of Reads)**
> Six reads out of `788` from `/sys/class/hwmon/hwmon0/fan1_input` returned physically impossible RPM spikes:
> - `t=20.0s` (baseline): `6,575 RPM` (~2× actual `3,280 RPM`, half-period double-edge capture)
> - `t=489.0s` (stress): `7,622 RPM` (~2× actual `3,810 RPM`, half-period double-edge capture)
> - `t=136.0s`, `297.0s`, `614.0s` (stress): `1,602,136`, `1,599,573`, `1,533,742 RPM` (short-pulse capture race)
> - `t=732.0s` (cooldown): **`3,000,000,000 RPM`** (exact `60 × 50 MHz / 1` single-tick divide-by-one artifact)
> - **Impact:** Raw ingestion into `pigeoncoop` / `pigeons_ctd` corrupts `AVG()`/`MAX()` aggregations (e.g., cooldown raw mean inflated to `25,003,402 RPM`) and can trigger false alerts.

> [!NOTE]
> **Finding 3 (LOW-MEDIUM) — Single-Sensor Fan Control Blind Spots (`PVT2` & `NVMe`)**
> - `/etc/fancontrol` drives PWM solely from `hwmon1` (`50b00000.pvt`), ignoring the hotter `hwmon2` (`52360000.pvt`, up to `+2.27 °C` higher, `2.7×` deeper Vcore droop) and `hwmon3` (`WD_BLACK SN850X`). This blind spot becomes critical specifically if 1U chassis fan speed is reduced or fails.

### 5.4 Host Integrity & NVMe SMART Audit

| Health Check | Pre-Test | Post-Test | Status |
|---|---|---|---|
| **NVMe `Data Units Read / Written`** | `72.56 GB` / `91.63 GB` | `427.17 GB` / `185.01 GB` (`+354.61 GB` R / `+93.38 GB` W) | **PASS** |
| **NVMe `media_errors` / `err_log`** | `0` / `0` | `0` / `0` | **PASS** |
| **NVMe Thermal Throttle T1/T2 / Warn Time** | `0` / `0` / `0` | `0` / `0` / `0` | **PASS** |
| **NVMe `available_spare` / `percentage_used`** | `100%` / `0%` | `100%` / `0%` | **PASS** |
| **Kernel `dmesg` Errors / Warnings Delta** | — | `0` new lines | **PASS** |
| **Production Services (`pg18`, `nfs-ganesha`, `pigeoncoop`, `mosquitto`, `fancontrol`, `es-bmcd`)** | All `active` | All `active` | **PASS** |
| **Scratch Directory Cleanup** | — | `SCRATCH_CLEAN` | **PASS** |

---

## 6. Actionable Recommendations

1. **Deploy a Failsafe Thermal Watchdog Service (High Priority — Mitigates 1U External-Fan SPOF):**
   Because the P550 kernel lacks `thermal_zone` bindings and cannot see the externally powered `SST-RM100` fans, deploy a lightweight Go/systemd watchdog (`Restart=always`) polling `max(PVT1, PVT2)` and `NVMe` every `2s` plus `fancontrol.service` liveness:
   - **Alert / Mitigate (`max(PVT1, PVT2) >= 70 °C` OR `NVMe >= 65 °C` OR `fancontrol` inactive):** Force `hwmon0/pwm1 = 255`, emit an MQTT/CTD alert via `mosquitto`/`pigeoncoop` (early indicator of external chassis-fan power loss!), and cap `policy0/scaling_max_freq` to `700000` kHz.
   - **Emergency Trip (`max(PVT1, PVT2) >= 88 °C` OR `NVMe >= 80 °C` for 5s):** Clean `systemctl poweroff` to protect PostgreSQL 18 WAL integrity and hardware inside the 1U lid.
2. **Run a Stepped 1U Chassis-Fan Characterization Sweep (`100% → 75% → 50% → 30%`, Medium Priority):**
   At `23 °C` ambient with 3× `SST-RM100` fans at 100%, the system has massive thermal margin (`PVT2 48.1 °C`, `NVMe 34.9 °C`) while paying full acoustic, bearing-wear, and external fan power overhead. Running shortened 5-minute stress points at `75%`, `50%`, and `30%` manual chassis fan settings (monitoring both `PVT2` and `NVMe`, since `NVMe` will be the leading indicator of insufficient 1U airflow!) will identify the optimal quiet/low-power operating point (target: `NVMe <= 55 °C`, `PVT2 <= 60 °C` under load).
3. **Filter `eswin_fan_control` Tachometer Glitches in `pigeoncoop` (Medium Priority):**
   Apply a 3-sample median filter + bounds check (`0 <= rpm <= 8000`) on `hwmon0/fan1_input` prior to MQTT/PostgreSQL (`pigeons_ctd`) ingestion, logging rejected glitch counts as a separate counter.
4. **Integrate Chassis Fan Control / Telemetry (Long-Term Hardware Improvement):**
   If moving from manual bench validation toward unattended rack/observatory deployment, either split PWM control from `hwmon0` via a powered 4-pin PWM hub (if fans are 4-pin PWM) or monitor an intake thermistor + chassis tach via an MCU/I²C fan controller (e.g., `EMC2305` / `ADT7470` on I²C or `es-bmcd` / external ESP32 publishing to `mosquitto`), eliminating the external-fan blind spot.
5. **Re-Target `/etc/fancontrol` to `PVT2` (`hwmon2`, Low-Medium Priority):**
   Point `FCTEMPS` to `hwmon2/temp1_input` (`52360000.pvt`), or replace `fancontrol` with a unified Go controller driving `pwm1` from `max(T_pvt1, T_pvt2, T_nvme - 10°C)`.

---

## 7. Artifact & Raw Data Provenance

- **Telemetry Plot:** [thermal_stress_telemetry.png](file:///Users/drew/.gemini/antigravity-cli/brain/5d0a1332-7aa1-4be3-9345-f9ba25ef1e0b/thermal_stress_telemetry.png)
- **Raw 1 Hz Telemetry (CSV):** [telemetry_1hz.csv](file:///Users/drew/.gemini/antigravity-cli/brain/5d0a1332-7aa1-4be3-9345-f9ba25ef1e0b/scratch/p550_thermal_20261208T214213Z/telemetry_1hz.csv)
- **Columnar Telemetry Archive (Parquet/Zstd):** [telemetry_1hz.parquet](file:///Users/drew/.gemini/antigravity-cli/brain/5d0a1332-7aa1-4be3-9345-f9ba25ef1e0b/scratch/p550_thermal_20261208T214213Z/telemetry_1hz.parquet)
- **Pre/Post Provenance Manifests:** [manifest_pre.txt](file:///Users/drew/.gemini/antigravity-cli/brain/5d0a1332-7aa1-4be3-9345-f9ba25ef1e0b/scratch/p550_thermal_20261208T214213Z/manifest_pre.txt) · [manifest_post.txt](file:///Users/drew/.gemini/antigravity-cli/brain/5d0a1332-7aa1-4be3-9345-f9ba25ef1e0b/scratch/p550_thermal_20261208T214213Z/manifest_post.txt)
- **Workload Outputs:** [stress_ng.log](file:///Users/drew/.gemini/antigravity-cli/brain/5d0a1332-7aa1-4be3-9345-f9ba25ef1e0b/scratch/p550_thermal_20261208T214213Z/stress_ng.log) · [fio_results.json](file:///Users/drew/.gemini/antigravity-cli/brain/5d0a1332-7aa1-4be3-9345-f9ba25ef1e0b/scratch/p550_thermal_20261208T214213Z/fio_results.json)
