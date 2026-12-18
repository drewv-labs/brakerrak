# BrakerRak Build Guides  


Build Guides serve to document bare-metal production nodes curated by DREW-V Labs. The guides include real benchmark data produced by the featured node along with the specific BrakerRak configuration that drove the benchmarked figures. These documents are meant to act as published artifacts to support the BrakerRak project in addition to providing complete, optimized RISC-V edge data brokering & AI devices that are ready to tackle the most demanding of projects.

Where BrakerRak provides the engine, these build guides provide the instruction manual on how to leverage BrakerRak to get the most out of each specific node and to provide reliable data so you can get an idea of what to expect from each board and help choosing which RISC-V system is right for your project. 

As living documents, these build docs will continuously be updated to reflect the latest curated build configs & benchmarks in a logging format to add the latest & greatest info while keeping existing configs & benchmarks.


## Current (and Ongoing) Build Guides:

### BrakerBox:

- **[BrakerBox-Titan:BlackDrive](brakerbox/titan/blackdrive/build.md):** High-velocity dual-NVMe Milk-V Titan (`UltraRISC UR-DP1000`, 8× 4-Wide OoO `UR-CP100` @ `2.0 GHz`, `32GB` RAM) edge data broker pairing an onboard M.2 PCIe Gen4 ×4 OS SSD with a dedicated PCIe-adapted `4Kn` Dual-LVM payload SSD (`XFS` + `Btrfs zstd:1`), PostgreSQL 18.7 `io_uring`, tuned NFS-Ganesha 4.3, `PigeonCoop` unified CTD hub (`24k` events/sec zero-drop), PLIC IRQ isolation, and Layer-4 `tc htb + fq_codel` QoS.

- **[BrakerBox-P550:BlackDrive](brakerbox/p550/blackdrive/build.md):** High throughput SiFive HiFive Premier P550 data broker node that boots from onboard eMMC and pairs M.2 NVMe + USB RAID drives using optimized disk formats, PostgreSQL 18.7 `io_uring`, NFS-Ganesha, and MQTT. Powered by CarrierPigeons continuous telemetric documentation mesh & tuned by RVDK (riscv-data-kit), the Premier P550 makes for an exceptionally powerful data engine or state machine at the edge or in the homelab.

- **[BrakerBox-VF2:BlackDrive](brakerbox/vf2/blackdrive/build.md):** At about $100, you'd be foolish to overlook StarFive's VisionFive 2 as a dedicated data systems machine. Despite the four SiFive U74 2-Wide In-Order cores @ 1.5GHz and LPDDR4 memory, the 8GB RAM model booting from SD card and partitioned M.2 NVMe SSD dedicated to PSQL + NFS-Ganesha drive is a scrappy little data workhorse for smaller projects.

---

## Active Dev Build Guides:

### Milk-V Titan:
- **[BrakerBox-Titan:DecaNIC](brakerbox/titan/decanic/build.md):** 64GB Titan + 2TB SN850X M.2 NVMe SSD + 10GbE PCIe NIC data server.
- **[BrakerBox-Titan:BlackVault](brakerbox/titan/blackvault/build.md):** 32GB-64GB Titan + 2TB SN850X NVMe storage + PCIe adapted SATA HDD RAID extensible data hub.
- **[BabbageBox-Titan:Blackhole](babbagebox/titan/blackhole/build.md):** 64GB ECC Titan + 1TB SN850X M.2 NVMe SSD + Tenstorrent Blackhole p150a PCIe APU AI/ML machine represents one of the most powerful pure RISC-V ML engineering systems available to retail consumers and will serve as the Labs main ML engineering machine. Will specifically dig into PyTorch model training, ONNX quantization, and QEMU emulated .hef compilation for Hailo powered BillyBoxes.
- **[BabbageBox-Titan:HailoHive](babbagebox/titan/hailohive/build.md):** 64GB ECC Titan + multi-Hailo PCIe NPU hive AI/ML machine.

### Milk-V Jupiter 2:
- **[BrakerBox-Jupiter2:BlackDrive](brakerbox/jupiter2/blackdrive/build.md):** 32GB RAM + 1TB SN850X M.2 NVMe SSD data broker machine.
- **[BrakerBox-Jupiter2:InferBase](brakerbox/jupiter2/inferbase/build.md):** 32GB RAM + NVMe SSD + NPU hybrid data broker & inference node.
- **[BillyBox-Jupiter2:A100](billybox/jupiter2/a100/build.md):** 32GB + integrated 8x A100 cores 30TOPS (INT8) AI machine.

### HiFive Premier P550:
- **[BrakerBox-P550:RockOS](brakerbox/p550/rockos/build.md):** 32GB + RockOS BSP + NVMe data broker build.
- **[BillyBox-P550:RockOS](billybox/p550/rockos/build.md):** 32GB + RockOS onboard NPU AI + 1TB SN850X Data+AI machine.
- **[BillyBox-P550:Hailo8](billybox/p550/hailo8/build.md):** 32GB + eMMC boot + Hailo-8 26TOPS NPU AI machine.
- **[BillyBox-P550:Hailo10H](billybox/p550/hailo10h/build.md):** 32GB + eMMC boot + Hailo-10H 20TOPS/8GB NPU AI machine.
- **[BabbageBox-P550:HailoHive](babbagebox/p550/hailohive/build.md):** 32GB + eMMC boot + multi-Hailo PCIe NPU hive AI/ML machine.

### StarFive VisionFive 2:
- **[BillyBox-VF2:Hailo8L](billybox/vf2/hailo8l/build.md):** 8GB + SD boot + Hailo-8L 13TOPS NPU M.2 NVMe AI machine.
- **[BillyBox-VF2:Hailo8](billybox/vf2/hailo8/build.md):** 8GB + SD boot + Hailo-8 26TOPS NPU M.2 NVMe AI machine.
- **[BillyBox-VF2:Hailo10H](billybox/vf2/hailo10h/build.md):** 8GB + SD boot + Hailo-10H 20TOPS/8GB NPU M.2 NVMe AI machine.

### OrangePi RV2:
- **[BrakerBox-RV2:BlackDrive](brakerbox/rv2/blackdrive/build.md):** 8GB + SD boot + 1TB SN7100 M.2 NVMe SSD data broker.
- **[BrakerBox-RV2:InferBase](brakerbox/rv2/inferbase/build.md):** 8GB + SD boot + M.2 NVMe SSD + NPU hybrid data broker & inference node.
- **[BillyBox-RV2:KyX1](billybox/rv2/kyx1/build.md):** 8GB + SD boot + integrated Ky X1 2TOPS (INT8) edge AI.
- **[BillyBox-RV2:Hailo8L](billybox/rv2/hailo8l/build.md):** 8GB + SD boot + Hailo-8L 13TOPS NPU M.2 NVMe edge AI.
- **[BillyBox-RV2:Hailo8](billybox/rv2/hailo8/build.md):** 8GB + SD boot + Hailo-8 26TOPS NPU M.2 NVMe edge AI.
- **[BillyBox-RV2:Hailo10H](billybox/rv2/hailo10h/build.md):** 8GB + SD boot + Hailo-10H 20TOPS/8GB NPU M.2 NVMe edge AI.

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
