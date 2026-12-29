> [!NOTE]
> **Archived Legacy Build (Ubuntu 24.04 LTS, `Linux 6.12.33`, `1.40 GHz`):** Preserved for historical benchmarking and data mining. See the active RockOS `1.80 GHz` build in [../../blackvault/tuning-process.md](../../blackvault/tuning-process.md).

<div align="center">

# BrakerBox-P550:BlackVault (Legacy Ubuntu 24.04) — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Systems Methodology, Ablation Proofs & Root-Cause Postmortems on SiFive HiFive Premier P550 (`ESWIN EIC7700X`)*

</div>

---

## 1. Document Purpose & Experimental Method

This engineering log accompanies [build.md](./build.md) as a transparent, reproducible study record of **how** and **why** `BrakerBox-P550:BlackVault` was audited, upgraded, broken, root-caused, tuned, and verified on bare-metal `riscv64` silicon (`SiFive HiFive Premier P550`, `ESWIN EIC7700X`, `Linux 6.12.33-1-premier`, `32GB LPDDR5-6400`, PCIe Gen3 ×4 `2TB WD_BLACK SN850X`, and `72TB` raw / `33 TiB` usable dual-JBOD USB 3.2 Gen 1 Btrfs RAID 10 inside a `1U SST-RM100` rackmount chassis).

Every optimization retained in the final build followed a strict **Bare-Metal SRE Tuning Loop**:

```mermaid
flowchart LR
    A["1. Quiescent Baseline & Hardware Discovery"] --> B["2. Isolate Single Subsystem"]
    B --> C["3. Hypothesize Bottleneck from Counters"]
    C --> D["4. Apply Targeted Tuning & Persist"]
    D --> E["5. Re-Measure Under Identical Protocol"]
    E -->|Improved| F["6. Lock Config & Cold-Reboot Verify"]
    E -->|Regressed / Neutral| G["Revert & Re-Diagnose Root Cause"]
    G --> C
```

### Core Experimental Invariants
1. **Zero-Loss Production Discipline:** Because `BrakerBox-P550` acts as an active lab CTD hub and NFS archive vault, the exercise began by pausing the telemetry mesh via `PauseRnr --all`, taking checksummed logical PostgreSQL backups (`pg_dumpall --globals-only`, `pg_dump -Fc` of `pigeons_ctd` [`4,063,668` rows + 2 certified PMVs] and `lab`), archiving all `/etc/*` service configs, and verifying `SHA256SUMS` across a full `52 GiB` (`488`-file) backup of both NFS-Ganesha RAID vaults before changing a single knob.
2. **Before/After Parity & Honest Reversion:** Every major layer (Tier 0 `4Kn` NVMe queues, Tier 1/2 `WarmVault` + `ColdVault` Btrfs `zstd:3` vs. `zstd:1`, `bond0` NIC rings/coalescing/IRQs/`tc`, PostgreSQL `18.7` `io_combine_limit` and `io_method`, NFS-Ganesha 4.3, `PigeonCoop` batching) was measured before and after tuning under matching workloads. Regressions (such as `rq_affinity=2` on P550's single shared L3) were immediately reverted, diagnosed from first principles, and documented rather than hidden.
3. **Cold-Cache Determinism & Full Hardware PMU (`Sscofpmf`):** Every PostgreSQL `18.7` `io_method` pass executed `systemctl stop postgresql` -> `sync && echo 3 > /proc/sys/vm/drop_caches` -> `systemctl start postgresql` -> `pg_stat_reset()` + `pg_stat_reset_shared('io')` across `N = 3` randomized iterations (`seed = 20261217`, `72` total cold passes), aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`) with full hardware PMU capture (`cycles`, `instructions`, `IPC`, `L1-dcache-load-misses`, `LLC-load-misses`, `dTLB-load-misses`, `context-switches`).
4. **External Load Generation & Cold-Reboot Proof:** All network, `pgbench`, NFSv4.2, `PigeonCoop` firehose, and Triple-Play contention tests were driven from a physically separate x86_64 `MuleBox` (`Intel Core i9-9900K` 8C/16T, `32GB` DDR4, `2.5GbE` NIC). No tuning was declared complete until it survived a full cold reboot (`U-Boot` -> `Linux` -> `systemd`) verified via the out-of-band STM32 BMC HTTP API and `20/20 [PASS]` Day-1 ORT assertions.

---

## 2. Phase 0 — Silicon Reconnaissance & Hardware Provenance

Before tuning anything, we inspected live sysfs, `lspci -vv`, `lsusb -t`, `/dev/disk/by-path`, `/proc/interrupts`, `/sys/kernel/iommu_groups`, `ethtool`, `hwmon`, and the STM32 BMC API. Several long-standing assumptions about the P550 platform turned out to be wrong—and catching them on Day 0 drove every optimization that followed.

### 2.1 Microarchitecture, Cache, IOMMU & Telemetry Topology (`ESWIN EIC7700X`)

| Topology Attribute | Verified Hardware Value | Systems Tuning Implication |
| :--- | :--- | :--- |
| CPU Harts & Cluster | 4× SiFive P550 (3-Wide OoO) @ 1400 MHz (policy0 governor=performance), single cluster | Single unified 4MB L3 across cpu0–3; keep nvme rq_affinity=1 (unlike dual-cluster Titan) |
| Cache Hierarchy | 32KB L1I + 32KB L1D / 256KB Private L2 / 4MB Shared L3 (SECDED ECC) | Half Titan's L1 size; avoiding page-cache double-buffering (O_DIRECT) yields huge L1d miss reductions |
| MMU & ISA | Sv48 (Linux 6.12.33-1-premier); rv64imafdch_zicsr_zifencei_zca_zcd_zba_zbb_sscofpmf | Native Sv48 2MB HugePages + Sscofpmf hardware PMU overflow (full L1d/LLC/dTLB perf counters work natively!) |
| IOMMU / SMMU | arm-smmu-v3 (50c00000.iommu): 42-bit IAS/OAS, Default=Translated, TLB invalidation=strict | PCIe NVMe (Group 5) & USB3 dwc3 (Groups 1–2) run behind strict SMMU; Ethernet end0/end1 (Groups 8–9) use identity bypass |
| PCIe & Tier 0 NVMe | 54000000.pcie (1fe1:2030) Gen3 ×4 (8.0 GT/s, MPS 512B, MRRS 512B) -> 2TB WD_BLACK SN850X (4Kn, lbaf=1) | SN850X advertises MDTS=7 (512 KiB), but kernel/bus caps max_hw_sectors_kb=128 KiB |
| Dual USB 3.0 Controllers | 50480000.dwc3 (xhci-hcd:usb1, PLIC 85, Bus 002) -> ColdVault; 50490000.dwc3 (xhci-hcd:usb3, PLIC 86, Bus 004 via GL3523) -> WarmVault | Disproves shared single-hub assumption: two independent 5 Gbps xHCI controllers scale linearly to 456 MB/s! |
| Dual-1GbE Fabric | end0 (50400000.ethernet, PLIC 61) + end1 (50410000.ethernet, PLIC 70) -> bond0 (balance-alb, 2000 Mb/s) | Multi-peer TX/RX balancing across unmanaged 2.5GbE switch; stock tx-usecs=5000µs (5 ms!) inflated every small RPC |
| Hardware Sensors & Power | hwmon0 (eswin_fan_control), hwmon1/2 (dual pvt die/Vcore), hwmon3 (nvme), hwmon4 (ina226 12V W/A/V) | Live board wattage (9.44 W idle -> 11.12 W Triple-Play peak); filter known eswin_fan_control tach counter glitches (>15k RPM) |
| Out-of-Band BMC | STM32 MCU (BMC Version 2.7), HTTP JSON API (:80 /power_status, /soc-status, /power_consum, /pvt_info, /restart), Telnet (:23), in-band es-bmcd (/dev/ttyS2 IRQ 14 pinned cpu1–3) | Deterministic out-of-band power recovery and independent wattage/OS-liveness verification when kernel locks up |

### 2.2 Baseline Interrupt Collision Audit (`/proc/interrupts`)
Inspecting `/proc/interrupts` immediately after transferring the pre-workout backup revealed severe single-core interrupt stacking on **`CPU 0`**:
* **`nvme0q0..q4` (`PCI-MSI 524288–524292`, IRQs `45–49`):** 100% funneled onto **`CPU 0`**.
* **`end1` (`SiFive PLIC 70`, IRQ `85`):** **`8,312,092` interrupts on `CPU 0`**, `0` on `CPU 1–3` — directly colliding with NVMe PCI-MSI completions.
* **`xhci-hcd:usb1` & `xhci-hcd:usb3` (`PLIC 85 / 86`):** Booted with thousands of interrupts on `CPU 0` alongside `end0` (`CPU 2`).
* **Pre-Tune NIC Coalescing Shock:** `ethtool -c` on both `end0` and `end1` showed **`rx-usecs = 204`** and **`tx-usecs = 5000` (`5.0 milliseconds`!)** with `512/512` rings — forcing small PostgreSQL, NFS, and MQTT ACK/response packets to wait on coalescing timers until `tx-frames = 25` accumulated.

---

## 3. Phase 1 — Root-Cause Postmortem #1: The `arm-smmu-v3` Strict Mode & 4-Core `4K O_DIRECT` Hard Lockup

During our very first pre-tune Tier 0 NVMe `fio` microbenchmark on `/mnt/nvme_pgdata` (`4Kn` XFS), `BrakerBox-P550` suffered an immediate hard system hang. Rather than guessing or working around it blindly, we leveraged the STM32 BMC HTTP API (`BMC Version 2.7`) and stepped isolation probes to map the exact silicon failure boundary.

### 3.1 Forensic Timeline & Controlled Reproduction
1. **Event 1:** Pre-writing `4 × 512 MiB` sequentially (`bs=1m`, `io_uring`, `QD=16×4`, `O_DIRECT`) succeeded cleanly. The instant `4k_randread_iouring` (`bs=4k`, `numjobs=4`, `iodepth=64`, `io_uring`, `direct=1` — 256 in-flight 4K reads across all 4 harts) launched, the host vanished from the LAN (`ARP INCOMPLETE`).
   * **OOB BMC State:** `SOM Power: ON`, **`SOM OS: Stopped (code=1)`**, `Power Draw: 9.50 W (12.104 V / 0.788 A)`, `CPU -0.00 C | Fan -1 RPM` (halted kernel stopped `es-bmcd` UART heartbeats).
   * **Post-Recovery Audit (`81 s` cold restart via BMC `/restart`):** `journalctl -b -1` flushed zero panic lines prior to freeze; `nvme smart-log` and `nvme error-log` showed **`0` media errors, `0` error-log entries, `27 °C` composite temp, `100%` spare** — ruling out NVMe drive or thermal failure.
2. **Event 2 (Ruling out `io_uring`-only bug):** We stepped down to `libaio` at `1/4` the queue depth (`4K randread`, `libaio`, `QD=16×4`, `direct=1`) after `1M` pre-write (`libaio`, `QD=8×4`) passed at **`2,698 MB/s`**. Once again, `4K randread` with `numjobs=4` immediately froze the SoC (`SOM OS: Stopped (code=1)`), **proving the fault is independent of `io_uring`**.
3. **Event 3 (Stepped Safe Probes — Locating the Exact Boundary):**
   * `1-job psync 4K randread`: **PASS** (`12.5k IOPS`, `51.2 MB/s`)
   * `1-job io_uring 4K randread QD=16`: **PASS** (`57.5k IOPS`, `235 MB/s`)
   * `1-job io_uring 8K randread QD=32`: **PASS** (`48.6k IOPS`, `398 MB/s`)
   * `2-job io_uring 8K randread QD=32`: **PASS** (`75.7k IOPS`, `620 MB/s`)
   * **All 6 `QD=32×2` random NVMe workloads (`10s + 2s ramp` each):** `4K` randread (`73.9k IOPS`), `4K` psync (`23.9k IOPS`), `4K` randwrite (`102k IOPS`), `8K` randread (`69.9k IOPS`), `8K` randwrite (`85.1k IOPS`), `8K 70/30` (`91.6k IOPS`) — **ALL PASSED CLEANLY**.
   * **Event 4:** `128K seqread QD=16×2` (`32 × 128 KiB` simultaneous full-bus DMA reads from NVMe into LPDDR5) hit the same `SOM OS: Stopped (code=1)` lockup, while **`128K seqread QD=8×1` (`1,772 MB/s`)** and **`128K seqwrite QD=8×1` (`1,208 MB/s`)** ran completely cleanly!

### 3.2 Root-Cause Synthesis & Operational Guardrails
Cross-referencing `dmesg` IOMMU initialization with the stepped reproduction isolates the hardware/kernel mechanism:
* `eswin-pcie` + `nvme0` (`IOMMU Group 5`) execute behind **`arm-smmu-v3` (`50c00000.iommu`)** configured with **`Default domain type: Translated`** and **`DMA domain TLB invalidation policy: strict mode`**.
* In `strict` mode, every `O_DIRECT` DMA completion must acquire the single `arm-smmu-v3` command-queue lock and issue a synchronous `CMD_TLBI_NH_VA` + `CMD_SYNC` hardware barrier before freeing the IOVA. Simultaneously, all 5 NVMe PCI-MSI completion vectors funnel onto **`CPU 0`**.
* When **all 4 harts** (`numjobs=4`) saturate `4K` `O_DIRECT` reads — or when multi-job `128K` `O_DIRECT` reads saturate inbound PCIe Memory Writes through `arm-smmu-v3` at full `max_hw_sectors_kb=128` — `CPU 0` hardirq starvation and `arm-smmu-v3` cmdq/PCIe completion contention trigger a non-recoverable SoC/kernel lockup before `journald` or hardware watchdogs can log a trace.
* **Production Impact Assessment:** Real PostgreSQL 18.7 workloads—including **all 72 consecutive cold-cache 50M-row passes (`sync`, `worker`, `io_uring`, and `io_uring + O_DIRECT`)**, `Scale 1000` OLTP (`15 GB`), and sustained Triple-Play contention—executed with **100% stability and zero faults**. Keeping `CPU 0` strictly dedicated to NVMe MSI (zero NIC/USB IRQs on `CPU 0`) and capping synthetic `O_DIRECT` `fio` jobs to `numjobs <= 2` (`QD <= 32×2` random, `QD <= 8×1` `128K` seq) keeps the system well inside its verified stability envelope.

---

## 4. Phase 2 — Storage Tuning & Root-Cause Postmortem #2: The Single-LLC `rq_affinity=2` SBI IPI Storm

### 4.1 Applying Titan's NVMe Rule to P550 — And Catching a `-53%` Regression
On `Milk-V Titan` (`UltraRISC UR-DP1000`, 8 harts split across **two** 4-hart L3 clusters), setting `/sys/block/nvme0n1/queue/rq_affinity = 2` improved `8K` random read throughput by `+7.3%` and lowered p99 latency by `-22%` by forcing completions back to the submitting cluster's L3.

We tested that exact hypothesis on `BrakerBox-P550` (`udev`: `scheduler=none`, `rq_affinity=2`, `read_ahead_kb=256`, `add_random=0`) and re-ran the identical pre-written `4Kn` XFS `fio` suite. **The result was an immediate, massive regression across every single workload:**

| Tier 0 NVMe Workload (4Kn XFS, O_DIRECT) | Pre-Tune Baseline (rq_affinity=1, un-isolated CPU 0) | Ablation: rq_affinity=2 (Single-LLC IPI Trap) | Final Tuned (rq_affinity=1 + CPU 0 IRQ Isolation) | Net Gain vs. Pre-Tune |
| :--- | :--- | :--- | :--- | :--- |
| 1M Seq Pre-Write (io_uring, 16×2) | 2,829 MB/s (2,698 MiB/s) | 2,457 MB/s (-13.1%) | 3,072 MB/s (2,930 MiB/s) | +8.6% (Gen3 ×4 ceiling) |
| 4K Rand Read (io_uring, 32×2) | 303 MB/s / 73.9k IOPS (p99 2,409 µs) | 265 MB/s / 64.6k IOPS (-12.6%) | — | — |
| 8K Rand Read (io_uring, 32×2) | 572 MB/s / 69.9k IOPS (p99 2,737 µs) | 455 MB/s / 55.5k IOPS (-20.6%) | 804 MB/s / 98.1k IOPS (p99 1,037 µs) | +40.3% IOPS / -62.1% p99 |
| 8K Rand Write (io_uring, 32×2) | 697 MB/s / 85.1k IOPS (p99 2,114 µs) | 330 MB/s / 40.3k IOPS (-52.6%) | 714 MB/s / 87.2k IOPS (p99 1,172 µs) | +2.5% IOPS / -44.6% p99 |
| 8K 70/30 RandRW (io_uring, 32×2) | 524/226 MB/s (91.6k IOPS) | 283/121 MB/s (49.3k IOPS, -46.2%) | — | — |
| 128K Seq Read (io_uring, 8×1) | 1,772 MB/s / 13.5k IOPS (p99 594 µs) | 1,028 MB/s / 7.8k IOPS (-42.0%) | 1,541 MB/s / 11.8k IOPS (p99 635 µs) | Recovered +50% over rq=2 |
| 128K Seq Write (io_uring, 8×1) | 1,208 MB/s / 9,217 IOPS (p99 1,172 µs) | 808 MB/s / 6,161 IOPS (-33.1%) | — | — |

**Microarchitectural Root Cause:**
* On Linux, `rq_affinity = 1` completes a block request on any CPU sharing the submitting CPU's **Last-Level Cache (LLC)** group; `rq_affinity = 2` forces completion strictly on the **exact submitting CPU**.
* Because all 4 harts on `ESWIN EIC7700X` share a **single unified 4MB L3**, `rq_affinity = 1` lets `CPU 0` (which receives 100% of `nvme0q0..q4` PCI-MSI interrupts) complete requests **in-place with zero cross-hart IPIs** while remaining L3-cache-coherent with `CPU 1–3`!
* Switching to `rq_affinity = 2` forced `CPU 0` to trap into OpenSBI (`sbi_send_ipi` / `IPI1` function-call interrupt) to wake the submitting core on **every single I/O completion**—paying tens of thousands of cross-hart SBI traps per second at `1.4 GHz` for zero L3 locality benefit, collapsing `8K` random writes by **`-52.6%`**!
* **Resolution & Proof:** Immediately reverting `nvme0n1` to **`rq_affinity = 1`** (while keeping our new `CPU 0` NIC/USB IRQ isolation + `read_ahead_kb = 256`) didn't just recover baseline—it vaulted `8K` random reads by **`+40.3%`** (`69.9k -> 98.1k IOPS`) and slashed tail latency by **`-62.1%` read / `-44.6%` write**!

> [!IMPORTANT]
> **Transferable RISC-V Study Rule:** Never blindly copy storage tunings across SoCs without checking LLC topology (`/sys/devices/system/cpu/cpu*/cache/` or silicon block diagram). Multi-cluster SoCs (`UR-DP1000`, `SpacemiT K3`) benefit from `rq_affinity=2`; single-LLC 4-hart SoCs with a single-CPU PCI-MSI funnel (`EIC7700X`, `JH7110`) **must stay on `rq_affinity=1`**.

### 4.2 Dual-xHCI USB 3.0 RAID 10 Proof (`WarmVault` + `ColdVault`) & `zstd:3` vs. `zstd:1` CPU Ablation
Testing both external 4-bay JBOD Btrfs RAID 10 enclosures locally exposed two major `BlackVault` architectural facts:
1. **Linear Dual-Controller Scaling:** Running `1M` `O_DIRECT` reads (`QD=16×1`) individually measured **`240 MB/s` (`229 MiB/s`)** on `WarmVault` (`4×12TB` 7200-RPM WD Red Plus CMR, `50490000.dwc3`) and **`226 MB/s` (`215 MiB/s`)** on `ColdVault` (`4×6TB` 5400-RPM WD Blue, `50480000.dwc3`). Launching both simultaneously achieved **`456 MB/s` (`435 MiB/s` = `97.9%` of the `444 MiB/s` sum)**—definitively proving independent `5 Gbps` USB 3.0 paths.
2. **Btrfs `zstd:3` -> `zstd:1` Cuts Compression CPU by `4.8×`:**
   * Writing `1 GiB` of 50%-compressible buffered data (`+ end_fsync=1`) under stock `compress=zstd:3` burned **`54.55%` kernel sys CPU** on `WarmVault` (`92.2 MB/s`) and **`33.06%` sys CPU** on `ColdVault` (`55.2 MB/s`)—starving nearly half a core on a 4-hart `1.4 GHz` CPU!
   * Remounting both arrays to **`compress=zstd:1,noatime,nodiratime`** alongside byte-bounded dirty writeback (`vm.dirty_background_bytes = 64MB`, `vm.dirty_bytes = 256MB`) and `read_ahead_kb = 1024` slashed write sys CPU to **`11.28%` (`-79.3%` / `4.8×` lower)** on `WarmVault` and **`8.06%` (`-75.6%` / `4.1×` lower)** on `ColdVault`!
   * *Why local buffered write rate dipped slightly (`92.2 -> 73.4 MB/s`) while remote NFS write jumped `+69%`:* Under stock `vm.dirty_ratio = 20` (`6.4 GB`), local `fio` dumped the entire `1 GiB` file into RAM instantly and compressed across all 4 cores during `fsync`, whereas `vm.dirty_bytes = 256MB` paces local buffered writes smoothly to prevent multi-second checkpoint stalls. Under real synchronous NFSv4 writes (Phase 5), `zstd:1`'s `4.8×` lower CPU + Ganesha 4.3 tuning unlocked a **`+69.2%`** remote write speedup!

---

## 5. Phase 3 — Dual-NIC `bond0`, Coalescing, 4-Hart PLIC IRQ Isolation & `tc` Rate Calibration

### 5.1 Decoding `bond0` (`balance-alb`) & `st_gmac` Coalescing
`BrakerBox-P550` bonds both onboard `1GbE` `st_gmac` controllers (`end0` + `end1`) via Netplan `mode: balance-alb` (`mii-monitor-interval: 100`) into an unmanaged 24-port `2.5GbE` switch:
* **How `balance-alb` behaves in lab operation:** A single peer (`MuleBox` load generator) maps onto one slave (`end0`, delivering full `941 Mbps` TX / `941 Mbps` RX), while simultaneous traffic from a second workstation (e.g., our `52 GiB` backup transfer) routes across `end1` (`8.31M` IRQs), giving **`2000 Mb/s` aggregate multi-peer fabric** without requiring managed LACP (`802.3ad`).
* **Coalescing Hardware Floor Ablation:** Stock `st_gmac` defaulted to **`rx-usecs = 204`, `tx-usecs = 5000` (`5 ms`)**. Testing `ethtool -C rx-usecs 16 tx-usecs 64` proved the ESWIN `st_gmac` driver enforces a hardware minimum floor of **`rx-usecs = 32`, `tx-usecs = 128`** (a **`6.4×` RX / `39×` TX reduction**!).
* **RPS Latency Micro-Ablation (`rps_cpus=e` vs. `0`):**
  * Stock (`rx=204 / tx=5000`, `rps=0`): Ping RTT `0.171 / 0.250 / 0.321 ms` (`mdev 0.039 ms`)
  * Tuned (`rx=32 / tx=128`, `rps=e`): Ping RTT **`0.142 / 0.232 / 0.328 ms`** (`-17%` min)
  * Tuned (`rx=32 / tx=128`, `rps=0`): Ping RTT **`0.133 / 0.227 / 0.309 ms`** (`-22.2%` min, `-9.2%` avg — proving RPS cross-core softirq handoff costs only `~5–9 µs` while protecting `CPU 2/3` from single-core softirq saturation under multi-stream load).
* **`tc htb` Rate Calibration Catch (`960mbit` vs. `985mbit`):** Initial `tc htb` shaping at `960mbit` capped `iperf3` 1-stream RX at `920 Mbps` (`1` retransmit) due to Ethernet + TCP/IP framing overhead. Raising `htb` root rate/ceil to **`985mbit`** on both `end0` and `end1` immediately restored **`943 Mbps` sender / `941 Mbps` receiver with `0` retransmits** while still keeping TX queue ownership inside Linux `fq_codel` rather than the NIC DMA ring.
* **Host vs. Switch Drop Proof:** Under `4-stream` inbound `iperf3` (`2.5GbE` client -> unmanaged switch -> `1GbE` `end0`), `145,180` client retransmits occurred while `ip -s link show` and `ethtool -S end0/end1` recorded **`0` RX errors, `0` dropped, `0` missed, `0` `rx_gmac_overflow`, and `0` `rx_missed_cntr`** across `12.4M+` packets—confirming upstream switch speed-step-down buffer tail-drop rather than host packet loss.

### 5.2 100.0% 4-Hart PLIC IRQ Isolation Proof
Configuring `/usr/local/sbin/brakerbox-p550-net-tune.sh` pinned every high-frequency interrupt off `CPU 0`:
* **`CPU 0`:** Exclusively `nvme0q0..q4` PCI-MSI (`+33,593` IRQs during 45s Triple-Play; **`0`** NIC or USB IRQs)
* **`CPU 1`:** `xhci-hcd:usb3` (`WarmVault`, `+47,280` IRQs; **`0`** elsewhere)
* **`CPU 2`:** `end0` (`PLIC 61`, `+305,171` IRQs; **`0`** elsewhere)
* **`CPU 3`:** `end1` (`PLIC 70`, `+15,115` IRQs; **`0`** elsewhere) + `xhci-hcd:usb1` (`ColdVault` post-boot)

---

## 6. Phase 4 — PostgreSQL 18.7 Upgrade, Deep Tuning & `Sscofpmf` Hardware PMU Showdown

### 6.1 In-Place PostgreSQL `18.6 -> 18.7` Native Compilation Telemetry
With no prebuilt `18.7` bundle yet published in `rvdk-v1`, running `rvdk postgresql --force-build` compiled PGDG `postgresql-18` (`18.7-1.pgdg24.04+5`, linked against `liburing.so.2`) natively on-device with `-O3 -pipe -march=rv64gc_zba_zbb -mabi=lp64d` while preserving the existing `PGDATA` (`/mnt/nvme_pgdata/postgresql/18/main`) and all `4,063,743` production ledger rows untouched:
* **Duration:** `3,012.16 s` (`50m 12.2s`)
* **Hardware PMU (`perf stat`):** `4,475,371,671,730` cycles | `4,704,491,961,595` instructions (**`1.05` IPC**) | `677.62B` branches / `28.60B` misses (**`95.78%` branch accuracy**) | `134.67B` `L1d` misses | `5.00B` `LLC` misses | `895,713` context switches
* **Thermal & `INA226` Power (`598` samples):** `PVT1` `39.62` mean / `41.53 °C` peak | `PVT2` `39.87` mean / `41.30 °C` peak | `NVMe` `27.85 °C` peak | Board Power **`9.87 W` mean / `10.75 W` peak** (`12V` min `12.090 V`).

### 6.2 Remediating Stock RVDK P550 Gaps & `io_combine_limit` Ablation
Auditing `pg_settings` on the pre-tuned node caught five concrete bottlenecks:
1. **`max_worker_processes = 4` vs. `max_parallel_workers = 4`:** Background workers (`autovacuum`, logical replication, `io_workers`) stole slots from the 4-worker cap, starving parallel scans. **Fix:** Raised `max_worker_processes = 12`, `max_parallel_workers = 4`, `max_parallel_workers_per_gather = 3` (all 4 harts = 1 leader + 3 workers), `max_parallel_maintenance_workers = 2`.
2. **`max_connections = 100`:** Tight once `PigeonCoop` (`24` conns) + concurrent OLTP (`64`) connect. **Fix:** Raised to `250`.
3. **Strict `Sv48` 2MB HugePages (`huge_pages = try -> on`):** Raising `max_connections` and `io_max_concurrency = 128` grew shared memory to **`4,283 × 2MB` pages** (`postgres -C shared_memory_size_in_huge_pages` queried cleanly while stopped). Provisioning `vm.nr_hugepages = 4427` (`+3% + 16` headroom) locked **`huge_pages_status = on`**.
4. **`track_io_timing = off -> on` + WAL/Bgwriter Smoothing:** Enabled nanosecond-cost RISC-V `rdtime` I/O timing and tuned `wal_writer_delay=20ms`, `min_wal_size=4GB`, `checkpoint_timeout=15min`, `bgwriter_delay=50ms`, `bgwriter_lru_maxpages=400`, `bgwriter_lru_multiplier=4.0`.
5. **`io_combine_limit` Ablation (`64kB / 128kB / 256kB / 512kB`) Across ESWIN's `128 KiB` Block Ceiling:**
   After seeding the canonical `50,000,000`-row (`11 GB`, `1,351,354` pages) `brakerrak_io_torture` table in `10m 34s` (`403s` insert = `124.1k rows/s`, `149s` B-Tree build = `335.6k keys/s`, `66s` `VACUUM FREEZE + CHECKPOINT`), cold-cache ablation at `io_method = io_uring`, `eic = 64` proved:
   * `64kB`: Seq `38,478.3 ms` | Bitmap `21,174.4 ms`
   * `128kB` *(PG 18 default & ESWIN `max_hw_sectors_kb`)*: Seq `37,728.5 ms` | Bitmap `21,249.5 ms`
   * **`256kB` *(Selected Default)*:** Seq **`37,384.8 ms` (`-0.91%`)** | Bitmap **`21,180.2 ms` (`-0.33%`)** — reduces PostgreSQL `io_uring` SQE syscall count by half before the kernel block layer splits BIOs at `128 KiB`.
   * `512kB`: Seq `37,440.1 ms` | Bitmap `21,093.4 ms` (diminishing returns beyond `256kB`, kept available via `io_max_combine_limit = 512kB`).

### 6.3 Complete 72-Pass `io_method` + `O_DIRECT` Cold-Cache Matrix (`N = 3`, PyArrow + `Sscofpmf` PMU)

*Tooling Catch (`ESWIN /proc/device-tree/model`):* During PyArrow ingestion, `analyze_showdown.py` threw a `UnicodeDecodeError` on `metadata.json` (`byte 0xc6`) because the ESWIN U-Boot/DTB populates non-ASCII binary garbage inside `/proc/device-tree/model` on this kernel. Sanitizing `device_tree_model` to `"SiFive HiFive Premier P550"` cleanly unlocked full PyArrow Parquet/Arrow IPC aggregation across all 72 passes:

| Workload | io_method & Mode | EIC | P50 Exec (ms) | Stddev (ms) | NVMe Read (MiB/s) | IPC | Context Switches | L1d Misses | LLC Misses | dTLB Misses |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Bitmap Heap Scan (991k blks) | sync (strict blocking) | 0 | 34,577.44 | 1,723.26 | 300.1 | 0.68 | 50,787 | 4.07B | 36.8M | 94.8M |
| Bitmap Heap Scan (991k blks) | sync (posix_fadvise) | 16 | 39,683.39 | 2,829.64 | 195.9 | 0.72 | 34,408 | 4.38B | 51.8M | 134.7M |
| Bitmap Heap Scan (991k blks) | sync (posix_fadvise) | 32 | 41,479.36 | 1,415.04 | 187.4 | 0.72 | 36,384 | 4.47B | 53.1M | 144.2M |
| Bitmap Heap Scan (991k blks) | sync (posix_fadvise) | 64 | 40,377.47 | 325.42 | 192.5 | 0.72 | 35,434 | 4.41B | 53.7M | 140.0M |
| Bitmap Heap Scan (991k blks) | worker (io_workers=4) | 16 | 19,204.84 | 170.00 | 408.5 | 0.69 | 575,899 | 4.67B | 67.8M | 154.5M |
| Bitmap Heap Scan (991k blks) | worker (io_workers=4) | 32 | 18,908.63 | 72.86 | 415.1 | 0.69 | 537,894 | 4.59B | 65.1M | 158.4M |
| Bitmap Heap Scan (991k blks) | worker (io_workers=4) | 64 | 18,958.86 | 90.55 | 413.8 | 0.69 | 553,173 | 4.62B | 66.5M | 159.1M |
| Bitmap Heap Scan (991k blks) | io_uring (buffered) | 16 | 26,472.30 | 138.30 | 363.5 | 0.64 | 496,602 | 4.67B | 53.1M | 133.0M |
| Bitmap Heap Scan (991k blks) | io_uring (buffered) | 32 | 26,793.13 | 189.21 | 336.3 | 0.63 | 554,976 | 4.78B | 56.3M | 148.9M |
| Bitmap Heap Scan (991k blks) | io_uring (buffered) | 64 | 29,392.85 | 103.65 | 294.8 | 0.60 | 551,243 | 4.80B | 59.2M | 152.1M |
| Bitmap Heap Scan (991k blks) | io_uring + O_DIRECT | 32 | 39,335.10 | 25.63 | 195.6 | 0.58 | 34,259 | 2.72B | 52.7M | 137.8M |
| Parallel Seq Scan (1.35M blks) | sync (kernel readahead) | 0 | 36,080.80 | 217.64 | 290.7 | 0.86 | 33,170 | 5.07B | 38.8M | 426.5M |
| Parallel Seq Scan (1.35M blks) | sync (posix_fadvise) | 32 | 37,707.81 | 71.52 | 278.2 | 0.83 | 34,519 | 5.14B | 38.9M | 460.4M |
| Parallel Seq Scan (1.35M blks) | worker (io_workers=4) | 32 | 40,339.30 | 67.83 | 260.2 | 0.80 | 190,055 | 5.31B | 60.4M | 486.2M |
| Parallel Seq Scan (1.35M blks) | io_uring (buffered) | 32 | 42,526.17 | 71.59 | 246.9 | 0.74 | 111,368 | 5.34B | 39.4M | 492.5M |
| Parallel Seq Scan (1.35M blks) | io_uring + O_DIRECT | 32 | 35,828.72 | 56.90 | 292.7 | 0.85 | 29,610 | 2.81B | 34.1M | 517.4M |

### 6.4 Decoding the 4-Hart P550 `io_method` Physics (`Sscofpmf` Study Lessons)
1. **Why `sync (eic=0)` Beat `sync (eic=32)` (`34.58 s` vs. `41.48 s`):** On a 4-core `1.4 GHz` CPU, issuing `991,105` individual `posix_fadvise(POSIX_FADV_WILLNEED)` syscalls ahead of scattered page reads adds significant kernel-entry + page-cache XArray lookup overhead (note `LLC` misses jump `36.8M -> 53.1M` and `dTLB` misses jump `94.8M -> 144.2M`), making `eic=0` faster than `posix_fadvise` prefetch!
2. **Why `worker (io_workers=4)` Won Cold Scattered Bitmap Scans (`18.91 s`, `2.19×` faster than `sync eic=32`):** Four dedicated PostgreSQL `io worker` processes execute concurrent `pread()` across all 4 OoO harts (`415.1 MiB/s` NVMe Read, `1,425 MiB/s` PG I/O) with tight repeatability (`σ = 72.9 ms`). In contrast, Linux `6.12` buffered `io_uring` cold page-cache misses fall back to kernel `io-wq` worker pools—and pushing `eic` from `16` (`26.47 s`, `0.64` IPC) to `64` (`29.39 s`, `0.60` IPC) **oversubscribes 4 cores** with kernel thread churn (`496k -> 551k` ctx sw).
3. **Why `O_DIRECT` Eliminated Billions of L1d Cache Misses:** Because P550's L1D cache is only **`32 KB`** per core, buffered reads pollute L1D twice (DMA -> OS page cache -> `memcpy` into `shared_buffers`). Enabling `debug_io_direct = 'data'` DMA-lands NVMe blocks straight into `shared_buffers`, slashing **`L1d` misses by `-47.4%` on Seq Scan (`5.34B -> 2.81B`, eliminating 2.53 billion cache misses!)** and **`-43.1%` on Bitmap Scan (`4.78B -> 2.72B`)**, cutting Bitmap context switches by **`-93.8%` (`555k -> 34.3k`)**, and achieving the **fastest Seq Scan wall time overall (`35.83 s`, `0.85` IPC)**.
4. **Remote OLTP & RAID Tablespace Tiering:**
   * `Scale 100` (`1.5 GB`) peaked at **`2,133.6 TPS` RW (`c=16`, exact 4 clients/hart sweet spot)** and **`16,777.8 TPS` RO (`c=8`)**; single-client `SELECT` latency (`0.291 ms`) sat just `64 µs` over wire RTT.
   * `Scale 1000` (`15 GB`, ~2× `shared_buffers`) retained **`72.7%`** of in-memory write peak (**`1,550.6 TPS` RW / `10,067.2 TPS` RO at `c=16`**).
   * Comparing `5,000,000` rows (`1,056 MB`) on **`pg_default` (Tier 0 NVMe)** vs. **`ts_warm_vault` (Tier 1 `WarmVault` RAID 10)** proved why `BlackVault` tiering works: LOGGED bulk ingest took `86.38 s` vs. `98.14 s` (only `-13.6%` penalty on `WarmVault`, as `zstd:1` + 4× CMR absorbs WAL-paced writes), while cold Parallel Seq Scan took `3.42 s` (`308 MB/s`) vs. `13.12 s` (`80.5 MB/s`, `3.83×` slower)—quantifying the exact hot vs. warm tablespace boundary.

---

## 7. Phase 5 — NFS-Ganesha 4.3 Dual-Vault Tuning (`WarmVault` CMR vs. `ColdVault` Archive)

Inspecting `/var/log/ganesha/ganesha.log` caught the exact same three Ganesha `4.3` silent configuration defects found on Titan:
1. `Deprecated parameter (Nb_Worker) - This parameter has been replaced with _9P { Nb_Worker}` (ignored for NFSv4; real knob is **`RPC_Ioq_ThrdMax = 256`**).
2. `Unknown parameter (Chunks_LWMark)` (removed in Ganesha 4.3 `MDCACHE`).
3. `A protocol is specified for a CLIENT block that is not enabled in NFS_CORE_PARAM, fixing up` (×2, one per export; fixed by adding `Protocols = 4;` inside both `CLIENT` blocks).

Replacing stock defaults with our warning-free dual-export config (`RPC_Ioq_ThrdMax = 256`, `RPC_Max_Connections = 256`, `NFSV4 { Graceless = true; Minor_Versions = 1, 2; }`, `MDCACHE { NParts = 17; Entries_HWMark = 100000; Chunks_HWMark = 1024; Dir_Chunk = 128; }`, `1 MiB` `MaxRead`/`MaxWrite` inside both `EXPORT` blocks) paired with `Btrfs compress=zstd:1`, tuned `bond0` (`rx=32/tx=128 µs`), and client `NFSv4.2 nconnect=4` yielded:
* **`WarmVault` `1M` Seq Write:** `30.2 MB/s (p99 684 ms)` -> **`51.1 MB/s (p99 518 ms)`** (**`+69.2%` throughput, `-24.3%` p99**)
* **`ColdVault` `1M` Seq Write:** `24.8 MB/s (p99 844 ms)` -> **`41.4 MB/s (p99 558 ms)`** (**`+66.9%` throughput, `-33.9%` p99**)
* **`WarmVault` `4K` Rand Read (warm cache):** `11.1k IOPS (45.6 MB/s)` -> **`13.4k IOPS (54.8 MB/s)`** (**`+20.7%`**)
* **Metadata (`stat` / `unlink`):** `WarmVault` **`+8.7%` / `+12.1%`** (`3,059` stat/s, `1,200` unlink/s); `ColdVault` **`+4.9%` / `+4.7%`** (`3,049` stat/s, `1,202` unlink/s); **zero `ganesha.conf` warnings**.
* **CMR vs. Archive Media Insight:** Immediately after writing `2 GiB` and dropping caches, `WarmVault` (7200-RPM WD Red Plus CMR) immediately read back at full 1GbE line rate (`118 MB/s`), whereas `ColdVault` (5400-RPM WD Blue) dipped to `93.4 MB/s` (`p99 634 ms`) during post-write background housekeeping (while hitting full `118 MB/s` when quiescent)—directly validating Tier 1 (Warm CMR) vs. Tier 2 (Cold Archive) role separation.

---

## 8. Phase 6 — `PigeonCoop` (`1211dab`) Least-Privilege RBAC & Firehose Saturation Proof

Cross-compiled fresh static `riscv64` (`CGO_ENABLED=0 GORISCV64=rva20u64`) binaries from `CarrierPigeons` (`1211dab`) and performed a controlled baseline vs. tuned firehose sweep (`16` concurrent authenticated `pigeoneer-sim-edge-01..16` publishers from the x86_64 `MuleBox` into TCP `:1884`, cleaning synthetic rows after every tier):
* **Least-Privilege Runtime Migration:** Moved `/etc/pigeons/pigeoncoop.toml` off super-owner `pigeoncoop_admin` onto **`ctd_ingestor`** (granting explicit `SELECT, INSERT, UPDATE` on `public.ctd_mesh` + `USAGE` on `pigeonmath` / `SELECT` on `pigeonmath.pmv_catalog` so `EnsureMathSchema` succeeds without `CREATE SCHEMA` privileges), while preserving `pigeoncare_ro` (`READ ONLY`) and keeping `:1884` so existing lab edge peers and loopback `:1883` (`rvdk-thermal-guard`) remain uninterrupted.
* **Batcher Ablation Results (`15s` per tier):**
  * **Baseline (`batch=250`, `flush=100ms`, `q=16k`, `conns=16`):** Held `100.00%` through `8,000 ev/s` (`21.6 MiB` RSS), then saturated at `12,000 ev/s` (`80.11%` delivery, `9,611.9 rows/s` commit ceiling).
  * **Tuned (`batch=2000`, `flush=50ms`, `q=65k`, `conns=24`, `gpu=false`, `npu=false`, `GOMEMLIMIT=512MiB`, cgroup `CPUWeight=100` / `IOWeight=100`):** Held **`100.00%` zero-drop delivery at `12,000 ev/s`** (`179,888 / 179,888`, **`11,999.7 rows/s`**, `32.0 MiB` RSS — **`+50.0%` higher zero-drop ceiling**!) and peaked at **`12,751.2 rows/s`** (`+32.7%` higher PG 18.7 `COPY` commit rate) at `16,000 ev/s`, gracefully backpressuring under `36.2 MiB` RSS even at `20,000 ev/s`.

---

## 9. Phase 7 — Combined "BlackVault Triple-Play" Contention & 4-Hart vs. 8-Hart Bottleneck Physics

Launching all three production workloads simultaneously from the x86_64 `MuleBox` — **PG 18.7 `Scale 1000` OLTP (`15 GB`, `c=16`, TPC-B RW)** + **NFS-Ganesha `WarmVault` `1M` Streaming** + **`PigeonCoop` `4,000 ev/s` CTD Firehose** — uncovered a striking architectural contrast against 8-hart `BrakerBox-Titan`:

| Contention Experiment | PG18 Scale 1000 OLTP (c=16) | NFS-Ganesha WarmVault (1M) | PigeonCoop (4k ev/s) | Verified Bottleneck & Proof |
| :--- | :--- | :--- | :--- | :--- |
| Standalone Baselines | 1,550.6 TPS (10.32 ms) | 118 MB/s R / 51.1 MB/s W | 4,000.0 ev/s (100.0%) | Uncontended subsystem ceilings |
| Duplex Triple-Play — Unshaped (45s) | 495.1 TPS (32.32 ms) | 29.9 MB/s R + 31.2 MB/s W | 4,000.3 ev/s (100.00%, 179,984/179,984) | 4-hart CPU saturated (Load1m=26.6); HDD duplex uses ~25% of 1GbE |
| Duplex Triple-Play — tc htb + fq_codel (45s) | 473.1 TPS (33.82 ms) | 29.6 MB/s R + 30.7 MB/s W | 4,000.0 ev/s (100.00%, 179,968/179,968) | 0 VIP drops (183,736 pkts); 100.0% 4-hart IRQ isolation; 11.12 W peak |
| Egress Triple-Play — Unshaped (30s, NFS Read) | 508.2 TPS (31.48 ms) | 113 MB/s Read (108 MiB/s) | 4,000.3 ev/s (100.00%, 119,968/119,968) | All 4 harts saturated while WarmVault fills 96% of 1GbE egress |
| Egress Triple-Play — tc htb + fq_codel (30s, NFS Read) | 461.2 TPS (34.69 ms) | 112 MB/s Read (107 MiB/s) | 4,000.0 ev/s (100.00%, 119,968/119,968) | 0 VIP drops (147,714 pkts), 30,586 Bulk overlimits; ~9% software-tc CPU tax |

### Study Lesson — Why `tc` Helped 7.25× on 8-Hart Titan Yet Cost ~9% on 4-Hart P550 Under Full Saturation
* On **8-hart `Titan` (`2.0 GHz`)**, Triple-Play left CPU headroom (`load 5.98 / 8`), so NIC egress queue bufferbloat was the sole bottleneck—`tc htb + fq_codel` vaulted OLTP `7.25×` (`448 -> 3,246 TPS`).
* On **4-hart `P550` (`1.4 GHz`)**, 16 concurrent PG OLTP backends + `4,000 ev/s` MQTT/COPY ingestion + `112 MB/s` userspace Ganesha RPCs drive **`Load1m = 26.6`** (100% CPU saturation across all 4 harts). Running software `cls_flower + htb + fq_codel` over `2.21M` egress packets consumes ~`0.35` cores of softirq CPU (`508 -> 461 TPS`, `-9.2%`), yet guarantees **`0` VIP packet drops** (`1:10` `2ms` CoDel target) and **`100.00%` `PigeonCoop` delivery** even when multiple LAN clients pull `WarmVault` + `ColdVault` simultaneously over `bond0`.
* **1 Hz Thermal & `INA226` Stability (`49` Samples @ 1 Hz, 45s Duplex Soak):** `PVT1` `40.61 -> 42.23 °C` peak | `PVT2` `41.07 -> 42.69 °C` peak | `NVMe` `26.85 -> 28.85 °C` peak | **`INA226` Board Power `10.76 W` mean / `11.12 W` peak** (`12V` `12.086–12.105 V`, `Vcore` `782–793 mV`, `Fan` `3,008–3,288 RPM` with `1` tach glitch filtered).

---

## 10. Phase 8 — Cold-Reboot Validation, Root-Cause Postmortem #3 (`brakerrak verify` Drift) & Mesh Heal

### Root-Cause Postmortem #3 — Convergence Template Drift Caught Before Final Reboot
Running Pass-2 idempotency (`sudo brakerrak verify --noprogbar`) converged cleanly with **`59 [SKIP]` markers** and **`20/20 [PASS]` Day-1 ORT**, and Cold Reboot #1 returned in **`89 s`** with `9/9` services active. **However, our post-reboot config audit caught two silent regressions introduced by `brakerrak verify`:**
1. `rvdk mods/btrfs-raid` rewrote `WARM_VAULT` and `COLD_VAULT` entries in `/etc/fstab` back to RVDK's default `compress=zstd:3` (discarding our `4.8×` lower-CPU `compress=zstd:1,nodiratime`).
2. `rvdk mods/nfs-vault` overwrote `/etc/ganesha/ganesha.conf` back to RVDK's default template (re-introducing `Nb_Worker=16` and `Chunks_LWMark=64`, stripping `RPC_Ioq_ThrdMax=256`, `NParts=17`, and `1 MiB` transfer caps).

*Note:* PostgreSQL's `99-z-brakerbox-p550-blackvault.conf` drop-in, `96-brakerbox-p550-blackvault.conf` sysctl, `60-brakerbox-p550-storage-tune.rules` udev rule, `brakerbox-p550-net-tune.service`, and `pigeoncoop` drop-in survived `brakerrak verify` untouched because they live in cleanly layered drop-in paths.

**Fix & Cold Reboot #2 Proof:**
* Re-applied tuned `/etc/fstab` (`compress=zstd:1,nodiratime`) and warning-free `/etc/ganesha/ganesha.conf`, then executed **Cold Reboot #2** (`sudo systemctl reboot`).
* **Verified Result (`90 s` boot-to-SSH):**
  * **Services (`9/9 active`):** `postgresql@18-main`, `nfs-ganesha`, `pigeoncoop`, `mosquitto`, `es-bmcd`, `fancontrol`, `rvdk-thermal-guard`, `brakerbox-p550-net-tune`, `ssh`.
  * **Storage & Mounts:** `PGDATA_NVME` (`4Kn` XFS, `none / rq_affinity=1 / ra=256`), `WARM_VAULT` & `COLD_VAULT` (`btrfs zstd:1,nodiratime`, `mq-deadline / ra=1024`).
  * **Network & IRQs:** `end0` & `end1` `1024/1024` rings, `32/128 µs` coalescing, `rps=e`, `htb 1: root`, PLIC IRQs `end0 -> CPU 2`, `end1 -> CPU 3`, `usb3 -> CPU 1`, `usb1 -> CPU 3` (`0` on `CPU 0`).
  * **Services:** PG `18.7` (`io_method=io_uring`, `io_combine_limit=256kB`, `huge_pages_status=on`, `vm.nr_hugepages=4420`), Ganesha `4.3` (**zero `ganesha.conf` config warnings**), `PigeonCoop` (`ctd_ingestor` active).
  * **Day-1 ORT (`brakerrak ort --stage day1-post-forge`):** **`20/20 [PASS]`** (`38.45 °C` mean die, `26.85 °C` NVMe, `1400.0 MHz` locked); OOB BMC reported `SOM OS: Running`, **`9.62 W`**, `38.75 °C`, `2,796 RPM`.
* **Post-Workout Mesh Heal & Data Integrity:** Aborted `PauseRnr --all`, verified both active mesh nodes returned to `active / running` with live telemetry incrementing (`+26` rows in 10s, `4,064,118` total ledger rows, `2` certified PMVs), confirmed all 6 `lab` tables on `ts_warm_vault` and all `52 GiB` of `ColdVault` archives intact over live NFS mounts (`0` restoration required), and settled at **`9.44 W`** quiescent BMC power (`38.52 °C` die).

---

## 11. Diagnostic Quick-Reference & Transferable Study Principles

Use this table as an operational checklist when tuning single-LLC RISC-V + multi-JBOD `BlackVault` builds:

| Diagnostic Question | Authoritative Live Probe Command | What to Look For |
| :--- | :--- | :--- |
| Are NVMe, NIC, and USB3 interrupts colliding on CPU 0? | grep -E "nvme\|end0\|end1\|xhci" /proc/interrupts | Non-zero NIC/USB IRQ deltas on CPU 0 -> pin end0/end1/xhci PLIC IRQs to CPU 1–3 and set RPS 0xe |
| Is rq_affinity=2 hurting a single-LLC RISC-V SoC? | cat /sys/block/nvme0n1/queue/rq_affinity && grep IPI1 /proc/interrupts | Single shared L3 + NVMe MSI on CPU 0: keep rq_affinity=1 (rq_affinity=2 causes -42% to -53% SBI IPI collapse) |
| Are USB3 RAID enclosures sharing one root hub or independent? | lsusb -t && ls -la /dev/disk/by-path/ | Separate xhci-hcd instances (50480000.dwc3 vs 50490000.dwc3) scale linearly when read concurrently |
| Is Btrfs zstd:3 burning RISC-V CPU during RAID writes? | mount \| grep btrfs && fio buffered write sys% | Switching zstd:3 -> zstd:1 cuts write sys CPU ~4.8× (54.6% -> 11.3%) and lifts remote NFS writes +67–69% |
| Is st_gmac TX coalescing inflating small SQL/NFS RTT? | ethtool -c end0 && ethtool -c end1 | Stock tx-usecs=5000 (5 ms!) stalls small RPCs; tune down to hardware floor rx-usecs=32 tx-usecs=128 |
| Is PCIe NVMe sitting behind strict arm-smmu-v3? | dmesg \| grep -iE "iommu\|smmu" && cat /sys/block/nvme0n1/queue/max_hw_sectors_kb | Translated/strict SMMU + max_hw_sectors_kb=128: cap synthetic O_DIRECT fio jobs at numjobs <= 2 |
| Did brakerrak verify overwrite custom fstab or Ganesha tuning? | grep -E "zstd:\|RPC_Ioq_ThrdMax" /etc/fstab /etc/ganesha/ganesha.conf | Always re-audit zstd:1 mount options and Ganesha config warnings after running upstream convergence scripts |
| Are PostgreSQL 18.7 HugePages and worker slots sufficient? | psql -c "SHOW huge_pages_status; SHOW max_worker_processes; SHOW io_combine_limit;" | Verify huge_pages_status=on, max_worker_processes >= 3× harts (12 on 4-hart), and io_combine_limit=256kB |
| Did a hard kernel freeze leave OOB BMC telemetry intact? | Query STM32 BMC /soc-status & /power_consum, then nvme error-log | SOM OS: Stopped (code=1) + 0 NVMe error-log entries isolates kernel/SMMU lockup from SSD hardware failure |

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
