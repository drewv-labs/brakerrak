<div align="center">

# BrakerBox-P550:Ganesha — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Pure NFS-Ganesha 5.9 (`TCP :2049`, `NFSv4.1`) Methodology, Local & Over-the-Wire Btrfs Compression Ablations, Dual-1GbE `bond0` `st_gmac` Coalescing / `TSQ` / `RPS=0` Root-Cause Diagnosis, `arm-smmu-v3` `read_ahead_kb = 128 KiB` Discovery, 60 s 4-Lane Mixed Data Pipeline Soak (`perf stat` PMU + Power/Thermal/IRQ), Race-Car Trim & Cold-Reboot Golden Image Proof on SiFive HiFive Premier P550 (ESWIN EIC7700X @ 1.80 GHz RockOS)*

> The initial `BrakerBox-P550:Ganesha` build was tuned & validated by Google Gemini 4 Neon Extra via Antigravity CLI with live access to a bare-metal SiFive HiFive Premier P550 (`DevBox-P550`) test node and an external RISC-V `Milk-V Titan` (`BabbageBox-Titan`) synthetic load generator.

</div>

---

## 1. Document Purpose & Experimental Method

This engineering log accompanies [build.md](./build.md) as a complete, reproducible record of **how** and **why** `BrakerBox-P550:Ganesha` was provisioned from a clean Single-LV `85%VG` Btrfs foundation, empirically ablated across every storage, Btrfs compression, VM writeback, dual-1GbE `bond0` `st_gmac`, and NFS-Ganesha 5.9 parameter, trimmed into a `775 MiB` / `182 MiB`-compressed pure-NFS "Race Car" appliance, compiled into [brakerbox-p550-ganesha.sh](../../../../../src/deeptune/brakerbox-p550-ganesha.sh), cold-reboot verified (`26.16 s`, `running`, `9/9 [PASS]` Day-1 ORT, plain `mount -t nfs4` `vers=4.1` auto-negotiation), and captured as a fail-closed audited Golden Image.

Every retained optimization passed the **Bare-Metal SRE Tuning Loop**:

```mermaid
flowchart LR
    A["1. Clean Single-LV Btrfs & Quiescent Baseline"] --> B["2. Isolate Single Subsystem"]
    B --> C["3. Hypothesize Bottleneck from Counters"]
    C --> D["4. Apply Targeted Tune & Persist"]
    D --> E["5. Re-Measure Under Identical Protocol"]
    E -->|Improved| F["6. Compile DeepTune, Trim & Cold-Reboot Verify"]
    E -->|Regressed / Neutral| G["Revert & Root-Cause Postmortem"]
    G --> C
```

### Core Experimental Invariants
1. **Strict 3-Phase Sequencing:** Phase 1 (local Btrfs/NVMe ablations, guarded 10-profile `bond0` NIC & RPC sweeps, 14-point Ganesha 5.9 config & `nconnect` matrix, cold-read `p99` root-cause factorial, over-the-wire Btrfs/VM/NVMe/threading sweeps, 5-way 60 s 4-lane mixed soak, and `N = 3` PyArrow-aggregated champion validation) completed 100% before Phase 2 ("Race Car" pure-NFS trim + zero-regression wire parity), which completed 100% before Phase 3 (DeepTune compilation, Pass-2 `[SKIP]` idempotency, cold-reboot verification, Golden Image capture, documentation, and CI verification).
2. **External Load Generation & Quiet-Wire Guard:** All `ping`, `iperf3`, `fio` NFSv4.1 I/O, uncached `noac,lookupcache=none` metadata storms, and 60 s 4-lane simultaneous mixed data pipeline soaks ran over switched 1GbE from an external bare-metal RISC-V `Milk-V Titan` (`UltraRISC UR-DP1000`, 8× OoO @ `2.0 GHz`, `64 GiB` DDR4 ECC). Every benchmark round enforced a pre-flight quiet-wire and foreign-process check on the load generator to eliminate cross-test LAN contention.
3. **Cold-Cache Determinism & PyArrow Aggregation:** Every cold sequential read and cold random read pass flushed and dropped server caches (`sync && echo 3 > /proc/sys/vm/drop_caches`) before executing client `O_DIRECT` I/O. Final `N = 3` validation statistics were aggregated exclusively via `pyarrow` (`pyarrow.Table`, `pyarrow.compute`).
4. **Zero-Trust Cold-Reboot Proof:** No tune was accepted until `sudo brakerrak --role brakerbox --tune ganesha` converged across Pass 1 + Pass 2 (`317` packages preserved), standalone `brakerbox-p550-ganesha.sh apply` reported `19/19 [SKIP]`, a real cold reboot verified `26.155 s` boot, `systemctl is-system-running = running`, `13` kernel modules, permanent `end0` MAC on `bond0`, `APST=0/PS0`, `ra=128 KiB`, `compress=lzo`, 4-hart PLIC IRQ isolation, plain `mount -t nfs4` `vers=4.1` auto-negotiation, post-reboot wire parity, and `9/9 [PASS]` Day-1 ORT.

---

## 2. Phase 0 — Clean Single-LV Btrfs Foundation & Quiescent Baseline Profiling

Starting from unlocked `1.80 GHz` RockOS (`Debian trixie/sid`, `Linux 6.6.88-win2030`) on `DevBox-P550`:
1. **Clean Pure-Ganesha Transition & Storage Re-Provisioning:** Stopped/disabled PostgreSQL 18, stripped prior `Slonik18` drop-ins (unblocking `btrfs`), installed `btrfs-progs 6.6.3-1.2+b1`, `nfs-ganesha 5.9-5`, `nfs-ganesha-vfs 5.9-5`, `nfs-common 1:2.7.1-3`, `rpcbind 1.2.6-8.1`, `fio 3.37-1`, `iperf3 3.17.1-1`, and `sysstat`, and provisioned `/dev/nvme0n1` (`1 TB WD_BLACK SN850X`, native `4Kn` `4096 B` LBA) via `rvdk mods/nvme-4kn --fs btrfs --pct 85%VG --force-wipe --yes` into Single-LV **`vg_braker/lv_nfsvault = 791.78 GiB`** (`850,168,643,584 B`, Btrfs `compress=zstd:3,ssd,discard=async,space_cache=v2`, `Data=single`, `Metadata=DUP`, `/mnt/nfs_vault`) + **`139.73 GiB` (`15%VG`)** online elastic reserve, followed by stock `rvdk mods/nfs-vault --backend ganesha`.
2. **Stock RVDK Observations:** Stock Ganesha `5.9-5` opened both TCP and UDP `:2049`, emitted three startup warnings (`Deprecated parameter (Nb_Worker)`, `CLIENT` protocol mismatch, `Cannot register NFS V4 on UDP`), ran under RVDK's background yield drop-in (`CPUWeight=30`, `IOWeight=25`, `Nice=5`, `FD limit = 524,288`), and **failed every default `mount -t nfs4` read with `Input/output error (EIO)`** (Postmortem #1).
3. **Quiescent `1.80 GHz` Baseline (`pwm1 = 60%`, `4,173 RPM`):**
   * **Thermals & Power:** `PVT0 = 35.69 °C`, `PVT1 = 35.45 °C`, `NVMe = 26 °C`, `INA226 = 12.000 W` (`12.421 V`, `965 mA`), `PAC1934 SoM = 3.95 W / SoC = 2.71 W / CPU = 0.48 W`.
   * **Memory & Footprint:** `MemAvailable = 25,116 MiB`, `350` installed packages (`1,018 MiB` `/`), `14` loaded kernel modules.
   * **5 s `perf stat` Quiescent Floor:** `362.5M` cycles, `268.7M` instructions (`0.74 IPC`), `1,316` ctx-sw, `58` migrations, `8,467` faults, `13.26M` L1d misses, `274.2k` LLC misses.

---

## 3. Phase 1 — Controlled Subsystem Ablations

### 3.1 Phase 1A — Local Btrfs Compression, `treelog` & Real Telemetry CSV Ratio Ablations
First caught a synthetic `fio` compression heuristic pitfall (`--buffer_compress_percentage=50` wrote random prefixes that caused Btrfs to mark extents `NOCOMPRESS` at `1.00×`), then re-tested with both `notreelog` sync stress and a **real `1 GiB` structured scientific telemetry/CSV payload** (`os.fsync` + server `drop_caches` cold read + `btrfs filesystem df -b` on-disk ratio):

| Btrfs Mount Mode (`4Kn` SN850X) | Local `1 GiB` CSV Write (`MiB/s` / Ratio) | Local `1 GiB` Cold Read (`MiB/s`) | Local `1 GiB` 50/50 Mix Write (`MiB/s`) | Local `4K` `fdatasync=1` (`IOPS` / `p99`) | Verdict |
| :--- | :--- | ---: | ---: | :--- | :--- |
| `compress=zstd:3,treelog` *(RVDK stock)* | `192.1` (`10.67×`) | `256.3` | `425.2` | `736` (`81.4 µs`) | Drops below 2GbE wire (`224 MiB/s`) on compressible writes |
| `compress=zstd:1,treelog` | `228.9` (`+19.2%`, `10.67×`) | `253.0` | `423.7` | `755` (`77.3 µs`) | High ratio, near 2GbE ceiling under CPU load |
| **`compress=lzo,treelog` (Winner)** | **`337.9` (`+75.9%`, `3.56×`)** | **`339.2` (`+32.3%`, #1!)** | **`442.1`** | **`754` (`76.3 µs`, #1 p99)** | **150%+ of 2GbE wire; `+20.7%` faster cold read than `none`!** |
| `compress=no,treelog` | `493.3` (`1.00×`) | `281.0` | `448.4` | `747` (`78.3 µs`) | Slower cold read than `lzo` (SMMU reads `3.56×` more NVMe blocks) |
| `zstd:1 + notreelog` / `lzo + notreelog` | — | — | — | **`609` (`-19.3%`) / `581` (`-22.9%`)** | **REJECT:** disabling Btrfs log tree forces full txn commits on `fsync` |

### 3.2 Phase 1B & 1D-1 — Dual-1GbE `bond0` (`st_gmac`) Coalescing, `RPS`, `busy_poll`, `BBR` & `TSQ` Factorial
Using quiet-wire guarded `ping` + 4-stream bidirectional `iperf3` + live NFSv4.1 RPC probes (`4K` RR, `8K 70/30` RW, `4K` sync, `noac` stat, and `1M` W/R `p99`), we exposed two critical `st_gmac` mechanisms on 4-hart P550:

1. **Asymmetric TX Coalescing Under `RPS = 0` (`N5`/`N10` vs. `N11`/`R1`):** With `RPS = 0`, setting aggressive TX IRQs (`tx-usecs = 128 / tx-frames = 16`) overwhelmed the single NIC hart during full-duplex traffic and collapsed 4-stream bidirectional `iperf3` **`-20.2%`** (`1,864 → 1,488 Mbps`). Batching TX completions (`tx-usecs = 1000 / tx-frames = 32`) while keeping the `24 µs` hardware RX RIWT floor (`rx-usecs = 25`) restored full duplex while keeping `RPS = 0`'s zero-IPI advantage.
2. **The `tcp_limit_output_bytes = 256 KiB` Starvation Cliff (`R0` vs. `R1`, Postmortem #2):**

| Profile (`Milk-V Titan` → `bond0`) | Config (`cc`, rings, `rx/tx/f`, `RPS`, `buf`, `tsq`, `busy`) | RTT (`avg/mdev`) | 4-Stream Bidir (`IN/OUT=AGG`, retrs) | `1M` W0 (`MiB/s / p99`) | `1M` Cold R (`MiB/s / p99`) | `4K` RR (`IOPS / p99`) | `noac` Stat | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | ---: | :--- |
| `N0_stock` | `cubic`, `512`, `204/1000/25`, `0`, `212K`, `1M`, `0` | `0.152 / 0.033 ms` | `851.3/926.0=1,777.3` (`0/0`) | `111.7 / 109.6 ms` | `111.7 / 83.4 ms` | `13,268 / 5.54 ms` | `407/s` | Stock baseline |
| `N5_rx25_norps` | `bbr`, `1024`, `25/128/16`, `0`, `16M`, `1M`, `0` | `0.110 / 0.017 ms` | `837.6/649.9=1,487.5` (`0/0`) | — | — | `21,177 / 3.95 ms` | `595/s` | **REJECT:** `tx=128` collapses `RPS=0` bidir `-20%` |
| `N9_busypoll50` | `bbr`, `1024`, `25/128/16`, `0xc`, `16M`, `1M`, `50` | `0.107 / 0.014 ms` | `911.3/933.8=1,845.0` (`0/0`) | — | — | `19,674 / 4.18 ms` | **`410/s` (`-30%`)** | **REJECT:** `busy_poll=50` crushes metadata |
| `R0_N11_tsq256` | `bbr`, `1024`, `25/1000/32`, `0`, `4M`, **`256K`**, `0` | `0.103 / 0.014 ms` | `849.8/656.6=1,506.4` (`0/0`) | `110.8 / 91.8 ms` | `111.8 / 108.5 ms` | `21,762 / 3.85 ms` | `590/s` | **REJECT:** `256K` TSQ starves `1 MiB` NFS reads! |
| **`R1` Winner** | **`bbr`, `1024`, `25/1000/32`, `0`, `4M`, `1M`, `0`** | **`0.103 / 0.014 ms`** | **`930.8/922.6=1,853.4` (`0/0`)** | **`111.8 / 81.3 ms` (#1)** | **`111.9 / 83.4 ms`** | **`21,800 / 3.69 ms`** | **`588–590/s`** | **Selected! `+23.0%` bidir & `-23.1%` Rc p99 vs `R0`** |
| `R2` (`RPS=0xc`) | `bbr`, `1024`, `25/128/16`, `0xc`, `16M`, `1M`, `0` | `0.103 / 0.012 ms` | `925.9/936.5=1,862.4` (`0/0`) | `111.5 / 90.7 ms` | `111.8 / 89.7 ms` | `20,384 / 3.88 ms` | `582/s` | `-6.5%` 4K RR & `-7.5%` soak SeqW vs `R1` |
| `R3` (`RPS=0xc`) | `bbr`, `1024`, `25/1000/32`, `0xc`, `16M`, `1M`, `0` | — | `925.6/937.1=1,862.7` (`0/0`) | `111.7 / 93.8 ms` | `111.8 / 84.4 ms` | `20,918 / 3.62 ms` | — | `-4.0%` 4K RR & `+15.4%` W0 p99 vs `R1` |
| `R4` (`CUBIC`) | `cubic`, `1024`, `25/1000/32`, `0`, `4M`, `1M`, `0` | — | `926.0/920.3=1,846.3` (`0/0`) | `111.9 / 85.5 ms` | `111.9 / 81.3 ms` | `21,862 / 3.75 ms` | — | Slightly slower bidir & W0/RR p99 than `BBR` |
| `R5` (`CUBIC 0xc`) | `cubic`, `1024`, `25/128/16`, `0xc`, `16M`, `1M`, `0` | — | `923.0/932.8=1,855.8` (`0/0`) | `111.5 / 179.3 ms` | `111.7 / 84.4 ms` | `20,274 / 3.85 ms` | — | Severe `179.3 ms` `W0` p99 spike! |
| `R6` (`BBR 16M`) | `bbr`, `1024`, `25/1000/32`, `0`, `16M`, `1M`, `0` | — | `929.7/921.7=1,851.4` (`0/0`) | `111.5 / 88.6 ms` | `111.9 / 82.3 ms` | `21,596 / 3.72 ms` | — | `4 MiB` L3-matched (`R1`) beats `16 MiB` (`R6`) |

### 3.3 Phase 1C & 1D-2D — Pure NFS-Ganesha 5.9 Configuration, Threading & `nconnect` Sweeps
1. **Clean `RPC_Ioq_ThrdMax` Shootout (under `R1 + LZO`):**
   | `RPC_Ioq_ThrdMax` | `1M` W0 (`MiB/s / p99`) | `4K` Warm RR (`IOPS / p99`) | `8K 70/30` RW (`IOPS`) | `4K` Sync (`IOPS / p99`) | `noac` `C / S / U` (`ops/s`) | Verdict |
   | ---: | :--- | :--- | ---: | :--- | :--- | :--- |
   | `16` | `111.8 / 86.5 ms` | `22,412 / 3.72 ms` | **`4,975` (`-11.9%` starved!)** | `1,082 / 5.54 ms` | `237 / 471 / 418` | Reject: 4 threads/hart starves mixed 8K RW |
   | `32` | `111.8 / 87.6 ms` | `21,606 / 3.75 ms` | `5,582` | `1,057 / 5.73 ms` | `240 / 474 / 424` | Solid; slightly higher W0/SW4K p99 |
   | **`64` (Winner)** | **`111.7 / 82.3 ms` (#1)** | **`21,702 / 3.72 ms`** | **`5,636` (`+13.3%` vs `16`)** | **`1,068 / 5.54 ms`** | **`241 / 469 / 420`** | **Selected: balanced mixed-pipeline peak** |
   | `128` | `111.8 / 83.4 ms` | `21,761 / 3.69 ms` | `5,648` | `1,067 / 5.60 ms` | `233 / 470 / 423` | 2× stack RSS, `-3.3%` create |
2. **Hot-Path Flags & `MDCACHE` (`Phase 1C`):**
   * `Enable_NFS_Stats = false` lifted `stat` `+2.6–5.2%` (`459 → 471–483/s`), `create` `+3.0%` (`233 → 240/s`), `4K RR` `+1.4%`, and `Wc` `+3.4%`.
   * `Only_Numeric_Owners = true` cut `W0 p99` `-8.2%` (`88.6 → 81.3 ms`) and lifted `stat` `+3.9%` (`465 → 483/s`) while eliminating `idmapd` lookup latency.
   * `MDCACHE` (`NParts = 31`, `Entries_HWMark = 524,288`, `Chunks = 8192/2048`, `Dir_Chunk = 256`) won #1 `4K RR` (`21,820 IOPS`) and #1 `unlink` (`424/s`) at `0` `MemoryHigh=18G` pressure.
3. **Client `nconnect` Scaling (`Phase 1C`):** `nc=1` (`14,811` 4K RR, `107.2` cold R, `89.0` comp W) → `nc=2` (`19,163` `+29.4%`) → **`nc=4` (`21,820` `+47.3%`, full `111.8` W/R wire)** → `nc=8` (`23,146` `+56.3%`, but `W0` regressed `111.8 → 108.2 MiB/s` / `p99 81 → 104 ms`). Recommended client mount: **`nconnect=4`**.

### 3.4 Phase 1D-2 — Over-the-Wire Btrfs Compression, VM Dirty Writeback & `arm-smmu-v3` `read_ahead_kb`
1. **Over-the-Wire Btrfs Compression (`R1`, `thrd=64`):**
   | Btrfs Compression | Wire `1M` Incomp W (`p99`) | Wire `512M` CSV W (Ratio) | Wire Cold CSV R | Wire `4K` Sync (`p99`) | `noac` `C / S / U` | Verdict |
   | :--- | :--- | :--- | ---: | :--- | :--- | :--- |
   | `zstd:3` *(RVDK stock)* | `111.7` (`82.3 ms`) | `92.6 MiB/s` (`10.64×`) | `81.5 MiB/s` | `1,064` (`5.73 ms`) | `237 / 469 / 408` | Capped `17%` below 1GbE wire |
   | `zstd:1` | `111.9` (`79.2 ms`) | `98.3 MiB/s` (`10.63×`) | `82.9 MiB/s` | `1,065` (`5.73 ms`) | `238 / 457 / 417` | Slower in 4-lane soak (`+11%` SeqW p99, `+10%` L1d misses) |
   | **`lzo` (Winner)** | **`111.8` (`94.9 ms`)** | **`100.4 MiB/s` (`+8.4%`, `3.56×`)** | **`84.2 MiB/s` (#1)** | **`1,072` (`5.47 ms` #1)** | **`240 / 468 / 426`** | **Selected: wins wire CSV W/R, sync p99, unlink & 4-lane soak** |
   | `none` | `111.8` (**`158.3 ms` spike!**) | `103.2 MiB/s` (`1.00×`) | `83.2 MiB/s` | `1,072` (`5.54 ms`) | `241 / 464 / 420` | Reject: `+67%` W0 p99 spike & `0×` space savings |
2. **Over-the-Wire NVMe `read_ahead_kb` (`arm-smmu-v3` `max_hw_sectors_kb = 128` Discovery):**
   | NVMe `read_ahead_kb` | Cold `1 GiB` Seq Read (`MiB/s / p99`) | Cold `4K` RandRead (`IOPS / p99`) | Verdict |
   | ---: | :--- | :--- | :--- |
   | **`128 KiB` (Winner)** | **`111.9 MiB/s` (`86.5 ms`)** | **`18,343 IOPS` (`4.55 ms`, #1!)** | **Matched 1:1 to `max_hw_sectors_kb=128`: `+20.8%` IOPS, `-21.6%` p99!** |
   | `256 KiB` *(Slonik18/RD)* | `111.8 MiB/s` (`84.4 ms`) | `15,184 IOPS` (`5.80 ms`) | 2× SMMU DMA split + over-fetch penalty |
   | `512 KiB` | `112.0 MiB/s` (`85.5 ms`) | `15,354 IOPS` (`5.41 ms`) | 4× SMMU DMA split |
   | `1024 KiB` | `111.9 MiB/s` (`87.6 ms`) | `15,340 IOPS` (`5.34 ms`) | 8× SMMU DMA split |
   | `2048 KiB` | `111.8 MiB/s` (`102.2 ms`) | `15,358 IOPS` (`5.34 ms`) | `+18.2%` Seq1G p99 regression |
3. **VM Dirty Writeback (`1D-2B` + `1E` 60 s Soak):** Narrow byte caps (`64M/256M`, `128M/512M`, `256M/1024M` @ `100–200cs`) triggered mid-burst Btrfs tree flushes (`5,308–5,383` `8K` mixed IOPS; `170.9 ms` soak `SeqW p99`), whereas **`512M / 2048M @ 500/3000cs`** (`2% / 8%` of `25.4 GiB` RAM, draining in `~1–4 s` on `SN850X`) won #1 `8K` mixed (`5,814 IOPS`) and cut 60 s soak `SeqW p99` **`-11.1%`** (`170.9 → 152.0 ms`, `-7.7%` vs. stock `164.6 ms`).

### 3.5 Phase 1E & 1F — 60 s 4-Lane Mixed Soak & `N = 3` PyArrow Champion Validation
* **60 s 4-Lane Soak (`S2` Champion vs. `S0` Stock & `S4` `RPS=0xc`):** `S2` beat `S0` across every lane (`SeqW 52.9 → 54.4 MiB/s`, `p99 164.6 → 152.0 ms [-7.7%]`; `8K RW 396 → 420 IOPS [+6.1%]`; `noac` meta `4.7 → 5.3 ops/s [+12.8%]`; `L1d` misses `13.67B → 12.18B [-11.0%]`; `INA226` `12.97 → 12.83 W` avg / `13.88 → 13.50 W` peak; `38.98 °C` max; `0` drops) and beat `S4` (`RPS=0xc`: `50.5 MiB/s` SeqW, `1,869,269` vs. `979,325` `end1` IRQs = `+90.9%` IRQ tax).
* **`N = 3` PyArrow Champion Suite (`phase1f_n3_champion.json`):** `1M` Incomp W P50 **`111.77 MiB/s`** (`σ=0.02`, `84.41 ms` p99), `1M` Comp CSV W P50 **`100.44 MiB/s`** (`σ=1.86`, `3.56×` LZO), `1M` Cold R P50 **`111.74 MiB/s`** (`85.46 ms` p99), `1M` Warm R P50 **`112.01 MiB/s`**, `4K` Warm RR P50 **`21,808 IOPS`** (`3.72 ms`), `8K 70/30` RW P50 **`5,683 IOPS`**, `4K` Sync W P50 **`1,059 IOPS`** (`5.60 ms`), `noac` metadata P50 **`238` create / `32,481` readdir / `466` stat / `421` unlink ops/s**.

---

## 4. Root-Cause Postmortems Discovered & Fixed

### Postmortem #1 — NFS-Ganesha `5.9-5` NFSv4.2 `READ_PLUS` `EIO` Failure on Linux `6.6+` Clients
* **Symptom:** Default `mount -t nfs4` from `Milk-V Titan` (`Linux 6.6.141`) negotiated `vers=4.2`, wrote `8 MiB` cleanly, and failed **both `O_DIRECT` and buffered reads** immediately with `Input/output error (EIO)`.
* **Root Cause:** RockOS ships `nfs-ganesha 5.9-5` whose NFSv4.2 `READ_PLUS` XDR encoder corrupts hole/data segments against Linux `6.6+` NFSv4.2 clients on `FSAL_VFS` + Btrfs.
* **Fix:** Pinned **`Minor_Versions = 0, 1;`** in `/etc/ganesha/ganesha-p550-ganesha.conf`. Verified post-reboot: plain `mount -t nfs4` auto-negotiates `vers=4.1, rsize=1048576, wsize=1048576` with `0` errors and `112.1 MiB/s` wire throughput.

### Postmortem #2 — `tcp_limit_output_bytes = 256 KiB` Starving `1 MiB` Ganesha NFS Read Replies
* **Symptom:** Carrying over VF2's `net.ipv4.tcp_limit_output_bytes = 262144` (`256 KiB`) onto P550 caused 4-stream bidirectional `iperf3` outbound to collapse `-29%` (`923 → 657 Mbps`) and `1M` cold read `p99` to climb to `108.5 ms` (`212–259 ms` right after mount).
* **Root Cause:** Under `tx-usecs = 1000 / tx-frames = 32`, a `256 KiB` TCP Small Queue ceiling stalls each socket four times per `1 MiB` (`PrefRead = 1048576`) Ganesha NFS read reply awaiting TX completion interrupts.
* **Fix:** Restored **`net.ipv4.tcp_limit_output_bytes = 1048576`** (`1 MiB`) alongside `4 MiB` L3-matched TCP buffers (`R1`): outbound `iperf3` immediately recovered `+40.5%` (`656.6 → 922.6 Mbps`, `1,853.4 Mbps` aggregate, `0/0` retrs) and cold-read `p99` dropped `-23.1%` (`108.5 → 83.4 ms`).

### Postmortem #3 — `arm-smmu-v3` `max_hw_sectors_kb = 128` vs. `read_ahead_kb >= 256 KiB`
* **Symptom:** Cold `4K` random read over NFS plateaued at `15,184–15,358 IOPS` (`5.34–5.80 ms` p99) across `read_ahead_kb = 256..2048 KiB`.
* **Root Cause:** EIC7700X's PCIe root port enforces `max_hw_sectors_kb = 128` under strict-mode `arm-smmu-v3` DMA unmapping; larger read-ahead requests split into multiple `128 KiB` SMMU-invalidated DMAs and over-fetch unused blocks.
* **Fix:** Locked **`ATTR{queue/read_ahead_kb}="128"`** (strictly after `add_random="0"` for Linux 6.12+ safety), boosting cold `4K` random read **`+20.8%` (`18,343 IOPS`)** and cutting `p99` **`-21.6%` (`4.55 ms`)** with zero sequential regression (`111.9 MiB/s`).

### Postmortem #4 — `fio` Synthetic Compression Heuristic & `btrfs-progs` Dependency Pinning
* `fio --buffer_compress_percentage=50` wrote incompressible extent headers that Btrfs skipped (`1.00×`); validating against a real structured telemetry CSV exposed `lzo`'s true `3.56×` ratio and `+75.9%` write / `+32.3%` read wins over `zstd:3`.
* Auditing `apt-cache depends btrfs-progs` prior to Phase 2 prevented touching `libreiserfscore0t64` (hard Debian dep of `btrfs-progs`) while keeping `rpcbind` installed (Debian dep of `nfs-ganesha`, masked in systemd) and `xfsprogs` installed (keeps RVDK `mods/nvme-4kn` `100% [SKIP]` on Pass 2).

---

## 5. Phase 2 — "Race Car" Pure-Ganesha Bloat Trim & Zero-Regression Parity

Executed strictly after Phase 1 completed:
1. **Explicit Runtime Pinning (`45` packages):** Pinned `nfs-ganesha`, `nfs-ganesha-vfs`, `nfs-common`, `rpcbind`, `libntirpc5.8`, `libnfsidmap1`, `keyutils`, `btrfs-progs`, `liblzo2-2`, `lvm2`, `dmeventd`, `xfsprogs`, `nvme-cli`, `network-manager`, `ethtool`, `pciutils`, `nftables`, `git`, `gnupg`, `btop`, `locales`, `gdisk`, `cloud-guest-utils`, `zerofree`, `linux-perf`, and core CLI utilities.
2. **Pure-Ganesha Surgical Purge (`33` packages removed in Phase 2; `207` net vs. stock RockOS):** Purged `postgresql-18`, `postgresql-client-18`, `postgresql-common`, `postgresql-client-common`, `libpq5`, `liburing2`, `ssl-cert`, `fio`, `iperf3`, `sysstat`, `librados2`, `librbd1`, `libglusterfs0`, `libgfapi0`, `libgfrpc0`, `libgfxdr0`, `libibverbs1`, `librdmacm1t64`, `libnbd0`, `libboost-*`, `libfmt9`, `libsensors*`, plus 7 orphaned libraries (`libjson-xs-perl`, `libnl-3-200`, `libxslt1.1`, etc.); removed `/var/lib/rvdk/pgdg-riscv64`, `/etc/postgresql`, `/etc/mosquitto`, `/etc/pigeoncoop`, `/usr/local/bin/{pigeoncoop,pigeoneer}`, docs/man/non-EN locales, and unused firmware; unloaded idle `xfs`.

| Metric | Stock RockOS | `P550:BlackDrive` | `P550:Slonik18` | **`P550:Ganesha` Post-Trim & Post-Reboot** | Delta vs. Stock |
| :--- | ---: | ---: | ---: | ---: | :--- |
| **Installed Packages (`dpkg`)** | `524` | `335` | `317` | **`317`** | **`-39.5%`** |
| **Clean Root Filesystem (`/`)** | `2,386 MiB` | `936 MiB` | `804 MiB` | **`775 MiB`** (`-29 MiB` vs. `Slonik18`) | **`-67.5%`** |
| **Loaded Kernel Modules (`lsmod`)** | `24+` | `14` | `10` | **`13`** (`xfs`/NPU/DSP/GPU/`fusb` absent) | Pure-Btrfs/NFS minimal |
| **Open Listening Ports** | Multi-service | `:22,:1883,:2049,:5432` | `:22,:5432` | **Strictly TCP `:22` & `:2049`** (`UDP :2049`, `:111` closed) | Zero auxiliary surface |
| **Post-Reboot Idle RAM Used** | `~2.2 GiB` | `872 MiB` | `887 MiB` | **`589 MiB`** (`25,392 MiB` / `24.80 GiB` avail!) | Maximum VFS page cache |
| **Cold Boot Time (`systemd-analyze`)** | `~35 s` | `25.889 s` | `24.866 s` | **`26.155 s`** (`11.088 s` kernel + `15.067 s` user) | `running` (`0` failed units) |
| **Golden Image Size (`zstd -19`)** | — | `205 MiB` | `194 MiB` | **`182 MiB`** (`2.03%` of `8.75 GiB` raw) | Fail-closed audited |

* **Post-Trim Zero-Regression Parity (`Milk-V Titan` → `bond0`, `nconnect=4`):** `1M` W **`111.81 MiB/s`** (`85.46 ms` p99), `1M` Cold / Warm R **`111.77 / 112.11 MiB/s`**, `4K` RR **`21,664 IOPS`** (`3.78 ms`), `8K 70/30` RW **`5,731 IOPS`**, `4K` Sync **`1,085 IOPS`** (`5.41 ms`), `noac` metadata **`237` create / `473` stat / `418` unlink ops/s** — `0%` regression.

---

## 6. Phase 3 — Compilation, Pass-2 Idempotency, Cold Reboot & Golden Image Proof

1. **Compiled DeepTune ([brakerbox-p550-ganesha.sh](../../../../../src/deeptune/brakerbox-p550-ganesha.sh)):** Passed `bash -n` and `shellcheck -x`. Converged live via `sudo brakerrak --role brakerbox --tune ganesha --nvme-dev /dev/nvme0n1 --subnet 192.0.2.0/24 --no-apt-update` across Pass 1 + Pass 2 (`317` packages preserved, zero systemd ordering cycles, `BRAKERRAK_EDITION="ganesha"`, `ENABLE_POSTGRES="false"`, `ENABLE_MQTT_BROKER="false"`, `ENABLE_NFS_SERVER="true"`). Standalone `brakerbox-p550-ganesha.sh apply` reported **`19/19 [SKIP]`**.
2. **Cold Reboot, Plain `mount -t nfs4` Proof & `9/9 [PASS]` Day-1 ORT (`2026-12-28T03:00:18Z`):**
   * Booted in **`26.155 s`** (`multi-user.target` `14.673 s`), `systemctl is-system-running = running` (`0` failed units), `brakerbox-p550-ganesha-tune.service = active (exited)` (`208 ms` CPU).
   * Verified permanent `end0` MAC on `bond0`, `ethtool -c end0/end1` (`rx=24 µs`, `tx=1000 µs / 32f`), `1024/1024` rings, `GRO=on`, `RPS=0`, `RFS=0`, `busy_poll=0`, `bbr`, `4 MiB` TCP, `1 MiB` TSQ, `budget=1200`, `512M/2048M` dirty bytes, `APST=0/PS0`, `nvme0n1 ra=128 KiB`, `Btrfs compress=lzo`, `13` kernel modules, strictly TCP `:22` & `:2049` open, and 4-hart PLIC IRQ isolation.
   * **`sudo brakerrak ort --stage day1-post-forge`:** **`9/9 [PASS]`** (`ORT-01..06`, `ORT-D1_NVME_4KN = 4096`, `ORT-D1_NVME_XFS_MOUNT = mounted (btrfs)`, `ORT-D1_NFS_ACTIVE = active`, `ORT-06_KERNEL_BUS_HEALTH = 0`; quiescent `36.35 °C` SoC / `36.85 °C` DDR, `1,800.0 MHz` flat, `4,194.3 RPM`).
   * **Post-Reboot Wire Auto-Negotiation & Parity (`Milk-V Titan`):** Plain `mount -t nfs4` auto-negotiated `vers=4.1, rsize=1048576, wsize=1048576` (`0` `EIO` errors); `nconnect=4` hit **`111.79 MiB/s` W (`82.31 ms` p99) / `112.08 MiB/s` R / `22,089 IOPS` 4K RR (`3.69 ms`) / `1,102 IOPS` 4K sync (`5.01 ms`)**.
3. **Golden Image Capture (`[BRAKERRAK:AUDIT:OK]`):**
   * Zeroed `/boot` free blocks and unformatted `4 GiB` `/dev/mmcblk0p2` with `oflag=direct` + `blockdev --flushbufs` + `drop_caches`, ran `sudo brakerrak build-image --live-root --image-name drewvlabs-brakerbox-p550-ganesha-rockos-trixie-riscv64.img --hostname brakerbox-p550` inside RAM `tmpfs` (`775 MiB` rootfs → `8,955 MiB` / `8.75 GiB` audited raw image, `18,631` files, `224,814` 4K blocks, `zerofree` + `[BRAKERRAK:AUDIT:OK]`).
   * Compressed with `zstd -19 -T0` to **`182 MiB`** (`2.03%` ratio), SHA-256 **`efa6a14cf2dc5529880bb494d7870ebcfba05e3584a4bad227165a9ba65e52e7`**, pinned in [media.json](../../../../../src/images/brakerbox/p550-ganesha/media.json) and verified via `shasum -a 256 -c`.

---

## 7. Operational Diagnostics Quick-Reference

```bash
# 1. Verify Ganesha DeepTune convergence, CPU clocks, fan, bond0, NVMe ra=128K & Btrfs LZO
sudo brakerrak deeptune --role brakerbox --tune ganesha status

# 2. Verify 4-hart PLIC IRQ isolation (CPU0=NVMe, CPU1=mmc0/i2c/fan, CPU2=end0, CPU3=end1)
grep -E 'nvme0q|mmc0|51838000|fan_control|end0|end1' /proc/interrupts

# 3. Verify pure TCP :2049 only (UDP :2049 & :111 closed), Ganesha cgroup & zero config warnings
sudo ss -tulnp
cat /sys/fs/cgroup/system.slice/nfs-ganesha.service/memory.events
grep -E 'WARN|CRIT|MAJ|Minor_Versions|RPC_Ioq_ThrdMax' /etc/ganesha/ganesha-p550-ganesha.conf /var/log/ganesha/ganesha.log

# 4. Run full 9-assertion Day-1 ORT & hardware CTD baseline snapshot
sudo brakerrak ort --stage day1-post-forge
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
