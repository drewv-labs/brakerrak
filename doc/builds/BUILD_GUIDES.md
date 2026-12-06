# BrakerRak Build Guides  


Build Guides serve to document bare-metal production nodes curated by DREW-V Labs. The guides include real benchmark data produced by the featured node along with the specific BrakerRak configuration that drove the benchmarked figures. These documents are meant to act as published artifacts to support the BrakerRak project in addition to providing complete, optimized RISC-V edge data brokering & AI devices that are ready to tackle the most demanding of projects.

If BrakerRak provides the engine, these build guides provide the instruction manual on how to leverage BrakerRak to get the most out of each specific node and to provide reliable data so you can get an idea of what to expect from each board and help choosing which RISC-V system is right for your project. 

As living documents, these build docs will continuously be updated to reflect the latest curated build configs & benchmarks in a logging format meeting add the latest & greatest info while keeping existing configs & benchmarks.


## Current (and Ongoing) Build Guides:

- **[BrakerBox-P550](brakerbox-p550.md):** High throughput SiFive HiFive Premier P550 data broker node that boots from onboard eMMC and pairs M.2 NVMe + USB RAID drives using optimized disk formats, PostgreSQL 18.7 `io_uring`, NFS-Ganesha, and MQTT. Powered by CarrierPigeons continuous telemetric documentation mesh & tuned by RVDK (riscv-data-kit), the Premier P550 makes for an exceptionally powerful data engine or state machine at the edge or in the homelab. 

- **[BrakerBox-VF2](brakerbox-vf2.md):** At about $100, you'd be foolish to overlook StarFive's VisionFive 2 as a dedicated data systems machine. Despite the four SiFive U74 2-Wide In-Order cores @ 1.5GHz and LPDDR4 memory, the 8GB RAM model booting from SD card and partitioned M.2 NVMe SSD dedicated to PSQL + NFS-Ganesha drive is a scrappy little data workhorse for smaller projects.

- **[ThingBox-P4](thingbox-p4.md):** The Lab's first IoT centric device and 32bit architecture, this Build Guide dives into ESP32-P4 32bit RISC-V microcontroller for applications such as external environment observability & sensor fusion.


## Planned Build Guides:

### HiFive Premier P550:
- **DevBox-P550** 32GB + onboard 13TOPS NPU AI + 1TB SN850X Data+AI Dev machine. 

### StarFive VisionFive 2:
- **VisionBox-VF2:H8L** 8GB + SD boot + Hailo-8L 13TOPS NPU M.2 NVMe AI machine.
- **VisionBox-VF2:H8** 8GB + SD boot + Hailo-8 26TOPS NPU M.2 NVMe AI machine.
- **VisionBox-VF2:H10H** 8GB + SD boot + 20TOPS/8GB 13TOPS NPU M.2 NVMe AI machine.

### OrangePi RV2:
- **BrakerBox-RV2** 8GB + SD boot + 1TB SN7100 M.2 NVMe SSD data broker.
- **VisionBox-RV2:X1** 8GB + SD boot + integrated Ky X1 2TOPS (INT8) AI machine.
- **VisionBox-RV2:H8L** 8GB + SD boot + Hailo-8L 13TOPS NPU M.2 NVMe AI machine.
- **VisionBox-RV2:H8** 8GB + SD boot + Hailo-8 26TOPS NPU M.2 NVMe AI machine.
- **VisionBox-RV2:H10H** 8GB + SD boot + Hailo-10H 20TOPS/8GB NPU M.2 NVMe AI machine.

### Milk-V Titan:
- **BrakerBox-Titan** 32GB-64GB Titan + 1TB SN850X M.2 NVMe SSD + 10GbE PCIe NIC data broker
- **BabbageBox-Titan:Blackhole** Aka "BlakBox", this 64GB ECC Titan + 1TB SN850X M.2 NVMe SSD + Tenstorrent Blackhole p150a PCIe APU AI/ML machine represents one of the most powerful pure RISC-V ML engineering systems available to retail consumers and will serve as the Labs main PyTorch driven model training machine. Will also dig into ONNX quantization and QEMU emulated .hef compilation for Hailo powered VisionBoxes such as Lab sweetheart VisionBox-VF2:H8 (VisionFive 2 + Hailo-8) nodes. The goal, end-to-end RISC-V edge data, AI, & IoT applications researched, trained, & developed by RISC-V lab.

### Milk-V Jupiter 2:
- **BrakerBox-Jupiter2** 32GB RAM + 1TB SN850X M.2 NVMe SSD data broker machine.
- **VisionBox-Jupiter2:A100** 32GB + integrated 8x A100 cores 30TOPS (INT8) AI machine. 
- **VisionBox-Jupiter2:8L** 32GB + Hailo-8L 13TOPS NPU M.2 NVMe AI machine.
- **VisionBox-Jupiter2:8** 32GB + Hailo-8 26TOPS NPU M.2 NVMe AI machine.
- **VisionBox-Jupiter2:10H** 32GB + Hailo-10H 20TOPS/8GB NPU M.2 NVMe AI machine.

### Tenstorrent Atlantis:
- **BrakerBox-Atlantis** Upcoming board powered by 8 Tenstorrent Ascalon-X OoO harts and upgrading Titan's PCIe4.0 slot to PCIe5.0, Tenstorrent Atlantis is a high interest kit for the Lab as a Titan competitor. The BrakerBox-Atlantis will leverage a 1GB SN850X M.2 NVMe SSD + 10GbE PCIe NIC to dig into this board's potential as a dedicated data box.
- **BabbageBox-Atlantis:Blackhole:** Tenstorrent Atlantis +  Blackhole p150a Will replace the Titan as prod BlakBox + DevBench; At that time, its highly likely we'll replace our prod BrakerBox-P550 with prod BrakerBox-Titan using 64GB ECC RAM kit + 2TB SN850X M.2 NVMe SSD + 10GbE PCIe NIC configuration.

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
