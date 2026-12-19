# BrakerRak Build Guides  


Build Guides serve to document bare-metal production nodes curated by DREW-V Labs using BrakerRak. The guides include real benchmark data produced by the featured node along with the specific BrakerRak configuration and tuning manifest that drove the benchmarked figures. These documents are meant to act as published artifacts to support the BrakerRak project in addition to providing complete, optimized RISC-V edge data brokering & AI devices that are ready to tackle the most demanding of projects.

Where BrakerRak provides the engine, these build guides provide the instruction manual on how to leverage BrakerRak to get the most out of each specific node and to provide reliable data so you can get an idea of what to expect from each board and help choosing which RISC-V system is right for your project. Each build will have a flashable image under BrakerRak releases, providing the fastest avenue from silicon delivery to deployment via `brakerrak flash` utility. 

Initial builds will be tuned via Google Gemini 4 Neon Extra model to give starting points that will be continusously updated as better tunes are achieved through continuous R&D. Gemini tuning is done achieved by giving the agent access to a bare-metal test node to run rigorous build tuning operations leveraging BrakerRak kit for tune provenance and CarrierPigeons as test harness + performance metric collection. Agent is tuning real silicon then documenting the process and providing data. Each tuned build & tuning process is closely reviewed and tested by human dev to ensure quality and spec alignment.

Lastly, DREW-V Labs actively deploys and leverages these builds in the lab running CarrierPigeons mesh full time to capture system information. This data is then used to compare with synthetic data testing as a kind of backtesting exercise which helps to improve the tuning process and produce leaner, meaner machines.

---

## Build Editions

Every curated BrakerRak reference build follows a canonical three-part grammar: **`<Role>-<Board>:<Edition>`** (for example, `BrakerBox-Titan:DualDrive`, `BrakerBox-P550:BlackVault`, or `BabbageBox-Titan:Blackhole`).

- **`<Role>`** defines the node's operational persona and software contract (`BrakerBox` data broker, `BlaiseBox` edge AI node, `BabbageBox` heavy AI/ML workhorse, `ThingBox` 32-bit IoT sensor node).
- **`<Board>`** identifies the physical RISC-V platform, SoC, and Board Support Package (BSP).
- **`<Edition>`** defines the **hardware payload architecture and optimization profile**—standardizing storage tiering, networking fabric, compute accelerator payloads, and platform-specific OS/BSP unlocks so performance expectations and tuning profiles remain directly comparable across boards.

### Data & Storage Editions (`BrakerBox`)

| Edition | Reference Hardware Payload | Operational Profile & Optimization Intent |
| :--- | :--- | :--- |
| **BlackDrive** | Single WD_BLACK NVMe SSD (SN7100/SN750 on SBC-class boards; SN850X/SN8x series on heavier boards: Premier P550, Milk-V Titan, and Milk-V Jupiter 2) | Canonical base BrakerBox edition. Lightweight, minimalistic single-drive edge data broker tuned for maximum I/O efficiency, low tail latency, and clean bare-metal determinism with minimal hardware overhead. |
| **DualDrive** | Dual WD_BLACK NVMe SSDs (dedicated OS boot NVMe + dedicated native 4Kn Dual-LVM payload NVMe on an independent PCIe root complex) | Effectively BlackDrive+. Physically isolates OS boot/journal traffic from PostgreSQL 18 io_uring WAL/PGDATA and NFSv4 vaults, unlocking native 4Kn LBA geometry and a stronger I/O optimization profile. |
| **BlackVault** | BlackDrive NVMe foundation + multi-bay external USB 3.2 or PCIe SATA HDD Btrfs RAID 10 storage | High-capacity, multi-tier big-storage hub node pairing Tier 0 transactional NVMe with multi-terabyte warm/cold PostgreSQL tablespaces and NFS-Ganesha vaults. |
| **DecaNIC** | BlackDrive NVMe foundation + discrete PCIe 10GbE NIC | High-speed LAN data server removing the 1GbE wire-speed bottleneck so concurrent PostgreSQL OLTP, NFSv4 streaming, and high-velocity telemetry replication can tap PCIe Gen4 NVMe bandwidth. |
| **InferBase** | BlackDrive NVMe foundation + onboard or discrete AI accelerator | Hybrid intelligent edge data broker uniting full transactional brokering (PostgreSQL 18 + NFSv4 + PigeonCoop) with local edge inference and lightweight LLM / embedding support. |

### Edge AI Editions (`BlaiseBox`)

Edge AI editions are named directly after their active inference accelerator:

| Edition | Accelerator Payload | Operational Profile & Optimization Intent |
| :--- | :--- | :--- |
| **Hailo8L / Hailo8 / Hailo10H** | Discrete M.2 / PCIe Hailo NPU modules (Hailo-8L 13 TOPS, Hailo-8 26 TOPS, Hailo-10H 20 TOPS with 8GB LPDDR4X) | Per-module HailoX editions providing PCIe, DMA/IRQ, thermal, and runtime tunes tailored to each specific Hailo silicon generation. |
| **A100** | Milk-V Jupiter 2 integrated 8-core A100 AI processor (30 TOPS INT8) | Self-contained native RISC-V edge inference node tuned around Jupiter 2's onboard NPU with zero discrete PCIe accelerator overhead. |
| **KyX1** | SpacemiT K1/M1 integrated Ky X1 vector/AI engine (2 TOPS INT8) | Ultra-compact SBC edge inference edition for low-power vision and sensor-pipeline workloads (e.g. OrangePi RV2). |

### Heavy AI Editions (`BabbageBox`)

Heavy AI/ML workstation and accelerator-cluster editions are named after their discrete PCIe compute payload:

| Edition | Accelerator Payload | Operational Profile & Optimization Intent |
| :--- | :--- | :--- |
| **Blackhole** | Tenstorrent Blackhole p150a PCIe Gen4/Gen5 APU | Flagship pure RISC-V ML engineering workhorse (including large-BAR PCIe iATU bypass tuning on UR-DP1000) built for PyTorch training, ONNX quantization, compilation, and heavy inference. |
| **HailoHive** | 1–4× Hailo-10H multi-NPU cluster via PCIe bifurcation/switching | Scaled multi-NPU inference hive delivering parallel multi-stream vision, batch inference, and concurrent edge LLM throughput inside a single chassis. |

### Special Editions (Platform / BSP-Specific)

Platform-exclusive editions built on alternate BSPs or vendor OS stacks that unlock additional silicon capabilities:

| Edition | Target Platform & OS Stack | Operational Profile & Optimization Intent |
| :--- | :--- | :--- |
| **RockDrive** | SiFive HiFive Premier P550 on RockOS | RockOS-driven BlackDrive edition unlocking higher ESWIN EIC7700X clock frequencies on single-NVMe data brokering. |
| **RockVault** | SiFive HiFive Premier P550 on RockOS | RockOS-driven BlackVault edition combining unlocked SoC clocks with Tier 0 4Kn NVMe and multi-bay RAID vault storage. |
| **RockAI** | SiFive HiFive Premier P550 on RockOS | RockOS-driven BlaiseBox AI edition activating and tuning the EIC7700X's native ~20 TOPS onboard NPU. |

> **Taxonomy Note (`BrakerBox-P550:InferBase`):** On the SiFive HiFive Premier P550, enabling the onboard `~20 TOPS` NPU alongside `BlackDrive` data brokering requires RockOS under the hood. Rather than introducing a separate `RockInfer` label, this build intentionally keeps the canonical **`InferBase`** edition name to preserve clean taxonomy parity across all `InferBase` builds (`Jupiter2`, `RV2`, and `P550`).

---

## Current (and Ongoing) Build Guides:

### BrakerBox:

- **[BrakerBox-Titan:DualDrive](brakerbox/titan/dualdrive/build.md):** High-velocity dual-NVMe (`BlackDrive+`) Milk-V Titan (`UltraRISC UR-DP1000`, 8× 4-Wide OoO `UR-CP100` @ `2.0 GHz`, `32GB` RAM) edge data broker pairing an onboard M.2 PCIe Gen4 ×4 OS SSD with a dedicated PCIe-adapted `4Kn` Dual-LVM payload SSD (`XFS` + `Btrfs zstd:1`), PostgreSQL 18.7 `io_uring`, tuned NFS-Ganesha 4.3, `PigeonCoop` unified CTD hub (`24k` events/sec zero-drop), PLIC IRQ isolation, and Layer-4 `tc htb + fq_codel` QoS.

- **[BrakerBox-P550:BlackVault](brakerbox/p550/blackvault/build.md):** Heavy 1U SiFive HiFive Premier P550 (`ESWIN EIC7700X`, 4× 3-Wide OoO `P550` @ `1.4 GHz`, `32GB` LPDDR5) edge data broker and multi-tier vault pairing eMMC boot, a `4Kn` PCIe Gen3 ×4 `2TB WD_BLACK SN850X`, and `72TB` raw / `33 TiB` usable dual-xHCI USB 3.2 Gen 1 Btrfs RAID 10 storage (`BigRed` `4×12TB` CMR + `LilBlu` `4×6TB` with `zstd:1`), dual-1GbE `bond0`, PostgreSQL 18.7 `io_uring`, warning-free NFS-Ganesha 4.3, `PigeonCoop` (`12k` ev/s zero-drop, `ctd_ingestor` RBAC), 4-hart PLIC IRQ isolation, and Layer-4 `tc htb + fq_codel` QoS inside an `~11 W` motherboard envelope.

- **[BrakerBox-P550:BlackDrive](brakerbox/p550/blackdrive/build.md):** High throughput SiFive HiFive Premier P550 data broker node that boots from onboard eMMC and pairs M.2 NVMe + USB RAID drives using optimized disk formats, PostgreSQL 18.7 `io_uring`, NFS-Ganesha, and MQTT. Powered by CarrierPigeons continuous telemetric documentation mesh & tuned by RVDK (riscv-data-kit), the Premier P550 makes for an exceptionally powerful data engine or state machine at the edge or in the homelab.

- **[BrakerBox-VF2:BlackDrive](brakerbox/vf2/blackdrive/build.md):** At about $100, you'd be foolish to overlook StarFive's VisionFive 2 as a dedicated data systems machine. Despite the four SiFive U74 2-Wide In-Order cores @ 1.5GHz and LPDDR4 memory, the 8GB RAM model booting from SD card and partitioned M.2 NVMe SSD dedicated to PSQL + NFS-Ganesha drive is a scrappy little data workhorse for smaller projects.

---

## Active Dev Build Guides:

### Milk-V Titan:
- **[BrakerBox-Titan:BlackDrive](brakerbox/titan/blackdrive/build.md):** Single-NVMe 32GB–64GB Titan + onboard M.2 `WD_BLACK SN850X` base edge data broker (leaves the PCIe Gen4 ×16 slot open).
- **[BrakerBox-Titan:DecaNIC](brakerbox/titan/decanic/build.md):** 64GB Titan + 2TB SN850X M.2 NVMe SSD + 10GbE PCIe NIC data server.
- **[BrakerBox-Titan:BlackVault](brakerbox/titan/blackvault/build.md):** 32GB-64GB Titan + 2TB SN850X NVMe storage + PCIe adapted SATA HDD RAID extensible data hub.
- **[BabbageBox-Titan:Blackhole](babbagebox/titan/blackhole/build.md):** 64GB ECC Titan + 1TB SN850X M.2 NVMe SSD + Tenstorrent Blackhole p150a PCIe APU AI/ML machine represents one of the most powerful pure RISC-V ML engineering systems available to retail consumers and will serve as the Labs main ML engineering machine. Will specifically dig into PyTorch model training, ONNX quantization, and QEMU emulated .hef compilation for Hailo powered BlaiseBoxes.
- **[BabbageBox-Titan:HailoHive](babbagebox/titan/hailohive/build.md):** 64GB ECC Titan + multi-Hailo PCIe NPU hive AI/ML machine.

### Milk-V Jupiter 2:
- **[BrakerBox-Jupiter2:BlackDrive](brakerbox/jupiter2/blackdrive/build.md):** 32GB RAM + 1TB SN850X M.2 NVMe SSD data broker machine.
- **[BrakerBox-Jupiter2:InferBase](brakerbox/jupiter2/inferbase/build.md):** 32GB RAM + NVMe SSD + NPU hybrid data broker & inference node.
- **[BlaiseBox-Jupiter2:A100](blaisebox/jupiter2/a100/build.md):** 32GB + integrated 8x A100 cores 30TOPS (INT8) AI machine.

### HiFive Premier P550:
- **[BrakerBox-P550:RockDrive](brakerbox/p550/rockdrive/build.md):** 32GB + RockOS BSP (unlocked clocks) + single NVMe data broker build.
- **[BrakerBox-P550:RockVault](brakerbox/p550/rockvault/build.md):** 32GB + RockOS BSP + NVMe + multi-bay RAID vault hub.
- **[BrakerBox-P550:InferBase](brakerbox/p550/inferbase/build.md):** 32GB + RockOS BSP + NVMe + onboard ~20 TOPS NPU hybrid data broker & edge inference node.
- **[BlaiseBox-P550:RockAI](blaisebox/p550/rockai/build.md):** 32GB + RockOS BSP + onboard ~20 TOPS NPU AI inference machine.
- **[BlaiseBox-P550:Hailo8](blaisebox/p550/hailo8/build.md):** 32GB + eMMC boot + Hailo-8 26TOPS NPU AI machine.
- **[BlaiseBox-P550:Hailo10H](blaisebox/p550/hailo10h/build.md):** 32GB + eMMC boot + Hailo-10H 20TOPS/8GB NPU AI machine.
- **[BabbageBox-P550:HailoHive](babbagebox/p550/hailohive/build.md):** 32GB + eMMC boot + multi-Hailo PCIe NPU hive AI/ML machine.

### StarFive VisionFive 2:
- **[BlaiseBox-VF2:Hailo8L](blaisebox/vf2/hailo8l/build.md):** 8GB + SD boot + Hailo-8L 13TOPS NPU M.2 NVMe AI machine.
- **[BlaiseBox-VF2:Hailo8](blaisebox/vf2/hailo8/build.md):** 8GB + SD boot + Hailo-8 26TOPS NPU M.2 NVMe AI machine.
- **[BlaiseBox-VF2:Hailo10H](blaisebox/vf2/hailo10h/build.md):** 8GB + SD boot + Hailo-10H 20TOPS/8GB NPU M.2 NVMe AI machine.

### OrangePi RV2:
- **[BrakerBox-RV2:BlackDrive](brakerbox/rv2/blackdrive/build.md):** 8GB + SD boot + 1TB SN7100 M.2 NVMe SSD data broker.
- **[BrakerBox-RV2:InferBase](brakerbox/rv2/inferbase/build.md):** 8GB + SD boot + M.2 NVMe SSD + NPU hybrid data broker & inference node.
- **[BlaiseBox-RV2:KyX1](blaisebox/rv2/kyx1/build.md):** 8GB + SD boot + integrated Ky X1 2TOPS (INT8) edge AI.
- **[BlaiseBox-RV2:Hailo8L](blaisebox/rv2/hailo8l/build.md):** 8GB + SD boot + Hailo-8L 13TOPS NPU M.2 NVMe edge AI.
- **[BlaiseBox-RV2:Hailo8](blaisebox/rv2/hailo8/build.md):** 8GB + SD boot + Hailo-8 26TOPS NPU M.2 NVMe edge AI.
- **[BlaiseBox-RV2:Hailo10H](blaisebox/rv2/hailo10h/build.md):** 8GB + SD boot + Hailo-10H 20TOPS/8GB NPU M.2 NVMe edge AI.

### Espressif ESP32-P4:
- **[ThingBox-P4:Base](thingbox/p4/base/build.md):** The Lab's first IoT centric device and 32bit architecture, this Build Guide dives into ESP32-P4 32bit RISC-V microcontroller for applications such as external environment observability & sensor fusion.

---

## Planned Build Guides:

### Tenstorrent Atlantis:
- **BrakerBox-Atlantis[:BlackVault | :DecaNIC]:** Upcoming board powered by 8 Tenstorrent Ascalon-X OoO harts and upgrading Titan's PCIe4.0 slot to PCIe5.0, Tenstorrent Atlantis is a high interest kit for the Lab as a Titan competitor.
- **BabbageBox-Atlantis:Blackhole:** Tenstorrent Atlantis + Blackhole p150a will replace the Titan as prod BlakBox + DevBench; at that time, it's highly likely we'll replace our prod BrakerBox-P550 with prod BrakerBox-Titan:BlackVault build.

### GPU:
- **Radeon AI PRO R9700:** On roadmap to purchase at least 1 unit for `BabbageBox- :R9700` builds and benchmarks.

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
