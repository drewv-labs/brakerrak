<div align="center">

# BrakerBox-RV2:Ganesha

*Hyper-Tuned Pure Userspace NFS-Ganesha 6.5 (NFSv4.2, TCP `:2049`) Race-Car Edge File Server Build for Orange Pi RV2 (`SpacemiT K1 / Ky X1`) + 1TB WD_BLACK SN7100 (`4Kn` Single-LV XFS)*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-RV2:Ganesha`** as a bare-metal, pure userspace **NFS-Ganesha 6.5 (`FSAL_VFS`, NFSv4.0/4.1/4.2)** Race-Car edge file server appliance built around the **[Orange Pi RV2](http://www.orangepi.org/html/hardWare/computerAndMicrocontrollers/details/Orange-Pi-RV2.html)** (`SpacemiT K1 / Ky X1`, 8× 2-Wide In-Order `X60` harts @ `1.6 GHz`, `8 GB` LPDDR4X) running Debian 13 Trixie off microSD (`mmcblk0`) paired with a dedicated M.2 **`1 TB WD_BLACK SN7100`** payload SSD formatted as a native **`4Kn` (`4096`-byte) Single-LV XFS** volume (`vg_braker/lv_nfsvault`, `85%VG = 791.78 GiB`, `agcount=32` at `/mnt/nfs_vault` + `15%VG = 139.73 GiB` elastic LVM snapshot/growth reserve). Any secondary M.2 `Hailo-8 / 8L` NPU installed on the board is kept **strictly masked and unbound**.

Within the `BrakerRak` Build Editions taxonomy, **`Ganesha`** (invoked via `sudo brakerrak --role brakerbox --tune ganesha`) strips out PostgreSQL 18, Mosquitto MQTT, `PigeonCoop`, `Btrfs`, legacy NFSv2/v3 `rpcbind`/`rpc-statd`/`nfs-ganesha-lock` daemons, IMG GPU (`pvrsrvkm`), HailoRT, wireless/BT/audio/camera stacks, and build toolchains — reclaiming **`~7.23 GiB` LPDDR4X** (`vm.nr_hugepages = 0`, `7,407 MiB` `MemAvailable`) into Linux VFS page cache, dentry/inode caches, and an unlocked `200,000`-entry Ganesha `MDCACHE`, and dedicating **100% of CPU harts, Dual-Cluster L2 caches, 3-way IRQ lanes, `x1_emac` 1GbE budget, and `4Kn` NVMe bandwidth exclusively to mixed-pipeline NFSv4 file serving**.

Every hardware, kernel, storage, network, NFS-Ganesha 6.5, and Race-Car trim layer is compiled and converged idempotently (**`17/17 [SKIP]`** standalone; zero Pass-2 drift) in [brakerbox-rv2-ganesha.sh](../../../../../src/deeptune/brakerbox-rv2-ganesha.sh):
* **Empirically Proven Native `4Kn` XFS (`85%VG`) Over `Btrfs zstd:1` on `SpacemiT X60` + DRAM-less `SN7100`:** In head-to-head over-the-wire 1GbE and 60 s 4-lane simultaneous mixed-pipeline soak testing against both `Btrfs zstd:1 -m dup` and `-m single`, native **`4Kn` XFS (`agcount=32`)** delivered **`3.66×` `4K FILE_SYNC4` IOPS (`1,441 → 1,491 IOPS`, `-79.7%` p99 `17.69 → 3.49 ms`)**, **`2.14×` `8K 70/30` IOPS (`6,740 → 6,984 IOPS`, `-68.7%` write p99 `52.2 → 14.61 ms`)**, **`+48.2%` durable `create+fsync`**, **`+25.7%` concurrent mixed-soak write ingest**, **`-28.0%` CPU cycles**, **`-47.3%` instructions**, **`-43.2%` NVMe IRQs**, and **`-7.0 °C` cooler peak SoC thermals** (`44/46 °C` vs. `51/51 °C`) while eliminating `btrfs` (`~14 MiB` kernel RAM) completely.
* **Native Debian 13 `nfs-ganesha 6.5-5` Over `9.14-1~bpo13+1` + Warning-Free Pure-TCP `:2049` Config:** Controlled A/B benchmarking proved Trixie main **`nfs-ganesha 6.5-5`** beats `9.14-1~bpo13+1` backports by **`+2.1%` to `+10.6%`** across every I/O and metadata metric on 2-wide in-order `X60` while remaining `572 kB` leaner. The compiled `/etc/ganesha/ganesha-rv2-ganesha.conf` enforces pure TCP `:2049` (`Enable_UDP=false`, `Enable_NLM/RQUOTA=false`), eliminates Kerberos `CRIT` logs (`NFS_KRB5 { Active_krb5 = false; }`), preserves Linux `7.0+` compatibility (`Minor_Versions = 0, 1, 2;`), enables **`Disable_ACL = true`** (`+6.7%` hot `noac` `stat`), locks `Delegations = None`, scales `RPC_Ioq_ThrdMax = 64` + `MDCACHE M3` (`NParts=31`, `Entries_HWMark=200000`, `Chunks 4096/1024`, `Dir_Chunk=256`, `FD 90/70/40`), and overrides RVDK yield QoS via a VIP systemd drop-in (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `MemoryHigh=6G`, `LimitNOFILE=1048576`) without mutating `/etc/ganesha/ganesha.conf`.
* **Pure-NFS `64 MiB / 256 MiB` VM Writeback & `vfs_cache_pressure = 25`:** Empirically selected over `32M/128M` and `128M/512M` for winning #1 `1 MiB` write throughput, lowest read and write p99 tails, and #1 `noac` metadata `stat` while retaining `dentry`/`inode` cache residency across `200,000`-entry `MDCACHE` workloads.
* **3-Way Dual-Cluster IRQ Isolation, `GRO=off`, Intra-Cluster-1 `RPS=60` & Pure `fq_codel`:** Because `x1_emac` (`cac80000.ethernet`) lacks hardware TCP checksum offload and still bounces Zone Normal buffers through `swiotlb` (`879–946` active slots even with `0` HugePages), disabling `GRO`, pinning `nvme0q → CPU 0`, `mmc0/xhci-hcd → CPU 4`, and `end0 → CPU 7`, fanning softirqs across intra-Cluster-1 **`RPS=60` (`CPUs 5–6`) + `RFS=32768`**, and installing pure **`fq_codel target 2ms interval 20ms ecn`** with `8 MiB` CUBIC TCP delivered **`939.3 Mbps` 1s RX (`99.8%` wire)**, **`869.8 Mbps` 4s duplex (`+19.0%`, `5.8×` fewer inbound retransmits, `0` outbound retransmits)**, and **100.0% IRQ isolation across `1,230,270` post-reboot interrupts**.
* **SN7100 `APST=0/PS0` + Dual-Media `none` Queues & Client `nconnect=4`:** Eliminates factory SN7100 `PS3/PS4` (`3–12 ms`) wake spikes, applies `none / rq_affinity=2 / add_random=0` (`nvme0n1 ra=256 KiB`, `mmcblk0 ra=512 KiB`), preserves microSD `data=ordered,commit=5` durability with `noatime,nodiratime`, filters `/dev/mtdblock*` QSPI probes in LVM, and pairs cleanly with **`vers=4.2,proto=tcp,nconnect=4`** (`+12.3%` `8K 70/30` IOPS, `-31.5%` read p99 vs. `nconnect=1`).
* **Race-Car Footprint & `190 MiB` Golden Image:** Trims rootfs **`-45.2%`** (`1.5 GiB → 842 MiB` clean; `15,460` files, `862.7 MiB` compacted ext4), `347` packages, **`7` idle loaded kernel modules**, **`10` appliance services**, strictly **`:22` & `:2049` TCP** open, **`18.53 s` cold boot** (`multi-user.target` `6.00 s`), **`9/9 [PASS]` Day-1 ORT (`0` bus errors)**, and compresses to a hygiene-audited **`190 MiB`** `zstd -19` microSD Golden Image (`6.46%` ratio — `26 MiB` smaller than `RV2:Slonik18`).

*For the complete experimental methodology, all Phase 1 local/network/Ganesha/wire ablations (`6.5-5` vs. `9.14-bpo`, `Btrfs -m dup` vs. `Btrfs -m single` vs. `XFS 4Kn`), 60 s soak PMU telemetry, and root-cause postmortems, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe Topology & 3-Way Dual-Cluster IRQ Map

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | Orange Pi RV2 (`ky x1 orangepi-rv2 board`) — SpacemiT K1 / Ky X1 | 89×56 mm SBC, U-Boot + OpenSBI on 16 MiB QSPI NOR (`mtdblock*` filtered from LVM), Debian 13 Trixie (`Linux 6.6.63-ky riscv64`) |
| **CPU Complex** | 8× SpacemiT `X60` @ `1,600 MHz` (locked `performance`) | 2-Wide In-Order, dual 4-hart clusters (`cpu0–3` Cluster 0 / `512 KiB L2_0`; `cpu4–7` Cluster 1 / `512 KiB L2_1`; no L3/SLC), `Sv39` MMU |
| **ISA / PMU** | `rv64imafdcv_zba_zbb_zbc_zbs_zfh_zkt_sscofpmf_sstc_svinval_svnapot_svpbmt` | RVA22 + 256-bit RVV 1.0 + hardware `riscv-pmu-sbi` (`cycles`, `instructions`, `L1d`, `dTLB` active) |
| **System Memory** | `8 GB` LPDDR4X (`7,836 MiB` / `8,024,488 kB` usable, `0` swap) | `2 GiB DMA32` + `6 GiB Normal`; `vm.nr_hugepages = 0` (**`7,407 MiB` `MemAvailable`** for VFS page cache + `200k`-entry `MDCACHE`) |
| **OS Boot Media** | `64 GB` SDR104 microSD (`mmcblk0p1`, `ext4`, `rvdk_sd_root`) | `noatime,nodiratime` (RVDK `data=ordered,commit=5`), `none / rq_affinity=2 / add_random=0 / ra=512 KiB`, `64M` journald; `842 MiB` clean rootfs |
| **Tier 0 Payload (`0001:01:00.0`)** | **`1 TB WD_BLACK SN7100`** (`15b7:5045`, FW `7615M0WD`, `nvme0n1`) | PCIe Gen2 ×2 (`5.0 GT/s ×2`), `64 MiB` HMB, `MDTS=7` (`512 KiB`), native **`4Kn` (`4096 B` LBA)**, `APST=0 / PS=0`, `none / rq_affinity=2 / add_random=0 / ra=256 KiB` |
| **Single-LV Storage** | `vg_braker` (`931.51 GiB`) → **`lv_nfsvault` (`791.78 GiB = 85%VG` `4Kn` XFS)** | `/mnt/nfs_vault` (`agcount=32`, `noatime,nodiratime,attr2,inode64,logbufs=8,logbsize=256k,sunit=64,swidth=512,noquota`) + `139.73 GiB` (`15%VG`) elastic reserve |
| **Secondary M.2 (`0002:01:00.0`)** | Optional `Hailo-8 / 8L` M.2 NPU (`1e60:2864`) | **Strictly inactive:** unbound, `hailo_pci`/`hailo1x_pci` blacklisted with `/bin/false`, HailoRT purged |
| **NFS-Ganesha Build** | `nfs-ganesha 6.5-5` + `nfs-ganesha-vfs 6.5-5` (`libntirpc6.3`) | Pure TCP `:2049`, `FSAL_VFS`, `Minor_Versions = 0, 1, 2`, `RPC_Ioq_ThrdMax = 64`, `Disable_ACL = true`, `Delegations = None`, `MDCACHE = 200k`, `MemoryHigh = 6G` |
| **Primary NIC (`end0`)** | Onboard 1GbE `x1_emac` (`cac80000.ethernet`, 32-bit DMA) | `1000Mb/s` Full, `cubic` + **`fq_codel target 2ms interval 20ms ecn`**, `GRO=off`, `8 MiB` TCP, `IRQ 87 → CPU 7`, `RPS=60 (CPUs 5–6)`, `RFS=32768` |
| **Hardware Telemetry** | `cluster0_thermal`, `cluster1_thermal`, `nvme smart-log` | Quiescent `34.0 / 34.4 °C` SoC, `24 °C` NVMe; 60 s 4-lane mixed soak `42.5 / 44.5 °C` mean (`44 / 46 °C` peak), `SN7100 25 °C` composite / `32 °C` S1 |

### 3-Way Dual-Cluster IRQ & Core Isolation Map (Verified Across `1,230,270` Post-Reboot Interrupts)

| SpacemiT X60 Cluster & Hart | Dedicated Role | Live 60 s Soak / Post-Reboot Wire Verification |
| :--- | :--- | :--- |
| **Cluster 0 — `CPU 0`** | **NVMe PCI-MSI (`nvme0q0..q8`)** + Ganesha Compute | **`15,725` soak / `93,499` post-reboot `nvme0q` IRQs on `CPU 0`** (`0` on CPUs 1–7) |
| **Cluster 0 — `CPUs 1–3`** | **Zero-IRQ Pure `ganesha.nfsd` & XFS Compute Harts** | **`0` storage or NIC IRQs**; shares `512 KiB L2_0` with NVMe completions |
| **Cluster 1 — `CPU 4`** | **SDR104 microSD (`mmc0`, `IRQ 102`) + `xhci-hcd`** + Ganesha Compute | **`290` soak / `1,191` post-reboot `mmc0` IRQs on `CPU 4`** (`0` on other harts) |
| **Cluster 1 — `CPUs 5–6`** | **Intra-Cluster-1 `x1_emac` RPS (`0x60`)** + Ganesha Workers | Shares `512 KiB L2_1` with `CPU 7` for zero cross-cluster `do_csum` / `swiotlb` bounce |
| **Cluster 1 — `CPU 7`** | **1GbE `end0` Hardirq (`PLIC IRQ 87`) + NAPI Softirq** | **`10,973` soak / `1,135,580` post-reboot `end0` IRQs on `CPU 7`** (`100.0%`, `0` leaks) |

---

## 3. Five-Layer `BrakerBox-RV2:Ganesha` Tuning Stack

All five layers are compiled and converged idempotently (**`17/17 [SKIP]`** standalone) by [brakerbox-rv2-ganesha.sh](../../../../../src/deeptune/brakerbox-rv2-ganesha.sh):

1. **Cross-Edition Hygiene, Race-Car Blacklist & Pure-NFS VM / TCP Sysctls (`95-brakerbox-rv2-ganesha-blacklist.conf`, `96-brakerbox-rv2-ganesha.conf`):** Strips stale BlaiseBox/BlackDrive/Slonik18/PG18 units and files; blacklists and enforces `/bin/false` on `hailo_pci`, `hailo1x_pci`, `pvrsrvkm`, and `btrfs` (on `4Kn` XFS vaults, plus WiFi/BT/ALSA/camera) and unbinds `0x1e60` PCI functions live; reclaims `vm.nr_hugepages = 0` (`7,407 MiB` `MemAvailable`); applies `vm.dirty_background_bytes = 67108864` (`64 MiB`), `vm.dirty_bytes = 268435456` (`256 MiB`), `vm.vfs_cache_pressure = 25`, `vm.min_free_kbytes = 65536`, `vm.swappiness = 1`, `cubic` + `fq_codel`, `8 MiB` TCP buffers, and `net.core.rps_sock_flow_entries = 32768`.
2. **Dual-Media Storage Udev Rule, SN7100 `APST=0/PS0`, microSD Endurance & QSPI Guard (`60-brakerbox-rv2-ganesha-storage.rules`):** Sets `none / rq_affinity=2 / add_random=0` strictly before `read_ahead_kb=256` (`nvme*`) and `512` (`mmcblk*`) for Linux `6.12+` forward safety; disables SN7100 APST & locks `PS0` (`-d /dev/zero </dev/null`); enforces microSD `noatime,nodiratime` (preserving RVDK `data=ordered,commit=5`); filters `/dev/mtdblock*` in `/etc/lvm/lvm.conf`; caps `systemd-journald` at `64M`.
3. **Warning-Free Pure-TCP NFS-Ganesha 6.5 Config (`/etc/ganesha/ganesha-rv2-ganesha.conf`) & VIP Cgroup QoS Drop-In (`95-brakerbox-rv2-ganesha.conf`):** Dynamically inherits `EXPORT` definitions from `/etc/ganesha/ganesha.conf` (leaving RVDK's config & `90-rvdk-qos.conf` untouched for zero Pass-2 drift); sets `Protocols = 4`, `Enable_UDP = false`, `Enable_NLM = false`, `Enable_RQUOTA = false`, `RPC_Ioq_ThrdMax = 64`, `RPC_Max_Connections = 256`, `NFS_KRB5 { Active_krb5 = false; }`, `DIRECTORY_SERVICES` idmapper, `NFSV4 { Graceless = true; Minor_Versions = 0, 1, 2; }`, `MDCACHE M3` (`NParts = 31`, `Entries_HWMark = 200000`, `Chunks 4096/1024`, `Dir_Chunk = 256`, `FD 90/70/40`), `Disable_ACL = true`, `Delegations = None`, `1 MiB` `Max/PrefRead/Write`, and VIP systemd QoS (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `MemoryHigh=6G`, `LimitNOFILE=1048576`).
4. **Race-Car Appliance Trim (`842 MiB` Clean Rootfs, `347` Packages):** Purges PostgreSQL 18 + PGDG cache (`/var/lib/rvdk/pgdg-riscv64`), `pigeoncoop`, HailoRT, Mosquitto, `btrfs-progs`, `fio`, `iperf3`, Ceph/Gluster/NBD/libnfs libraries, `binutils*`, build toolchain, docs, manpages, non-EN locales, factory media, and non-RV2 firmware (strictly preserving `/usr/lib/firmware/esos.elf`); enforces `01-brakerbox-nodoc`; pins Ganesha/XFS/LVM/RVDK packages (keeping `rpcbind` and `dbus` installed as Debian dependencies while masking `rpcbind.*`); masks 28 legacy NFSv2/v3 and unused units/timers while preserving `lvm2-monitor`, `fstrim.timer`, and `logrotate.timer`.
5. **Boot-Persistent 3-Way Dual-Cluster Tune (`brakerbox-rv2-ganesha-tune.service`):** Ordered strictly `After=network-online.target multi-user.target spacemit-k1-irq-affinity.service` to lock `1.6 GHz performance`, unbind Hailo `0x1e60`, apply SN7100 `APST=0/PS0` + block queues, pin `nvme0q → CPU 0`, `mmc0/xhci-hcd → CPU 4`, and `end0 → CPU 7`, disable `GRO`, set intra-Cluster-1 `rps_cpus=60` (`CPUs 5–6`) + `RFS=32768`, and install pure `fq_codel target 2ms interval 20ms ecn`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-27` Characterization Log)

> **Testbed & Methodology Note:** Local storage baselines ran directly on bare-metal `Orange Pi RV2` (`Linux 6.6.63-ky riscv64`, `8 GB` LPDDR4X, microSD + `1 TB WD_BLACK SN7100` native `4Kn`). All over-the-wire 1GbE LAN (`iperf3`, `ping`), single-lane NFSv4.2 (`vers=4.2,proto=tcp,nconnect=4,rsize=1048576,wsize=1048576`), `noac` metadata (`lookupcache=none`), and 60 s 4-lane simultaneous mixed-pipeline soak runs were driven over switched 1GbE from an external bare-metal RISC-V **`Milk-V Titan V1.2`** load generator (`UltraRISC UR-DP1000`, 8× OoO @ `2.0 GHz`, `64 GiB` DDR4 ECC) with server-side `riscv-pmu-sbi` `perf stat -a`, thermal, SMART, cgroup, and per-CPU IRQ capture.

### A. Over-the-Wire 1GbE NFSv4.2 Ceilings (`Milk-V Titan` → `RV2:Ganesha`, `vers=4.2, nconnect=4`)

| Workload (`1GbE`, `rsize=1M, wsize=1M, nconnect=4`) | `Btrfs zstd:1 -m dup` (`FS1`) | `Btrfs zstd:1 -m single` (`FS2`) | **Phase 1 `4Kn` XFS (`85%VG`)** | **Phase 2 Post-Trim Parity (`4Kn` XFS)** | Verified Gain vs. `Btrfs -m dup` |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **1GbE `iperf3` (`1s TX` · `1s RX` · `4s Bidir`)** | `713.0 · 898.9 · 731.2 Mbps` *(stock `N0`, `403`r)* | — | **`843.4 (0r) · 939.3 (99.8% wire) · 869.8 Mbps` (`N1`, `70/0`r)** | — *(iperf3 purged in trim)* | **`+18.3%` TX · `+19.0%` Bidir (`5.8×` < retrans)** |
| **`1 MiB` Seq Write (Incompressible)** | `91.46 MiB/s` | `92.05 MiB/s` | `107.25 MiB/s` (`p99 89.65 ms`) | **`111.60 MiB/s` (`p99 84.41 ms`)** | **`+22.0%` (full 1GbE wire saturation)** |
| **`1 MiB` Seq Read (Cold Cache)** | `100.75 MiB/s` | `102.01 MiB/s` (`p99 100.1 ms`) | `101.45 MiB/s` | **`110.34 MiB/s` (`p99 102.24 ms`)** | **`+9.5%` (full 1GbE wire saturation)** |
| **`1 MiB` Seq Write (Compressible NDJSON)** | `81.66 MiB/s` | `80.75 MiB/s` | `90.61 MiB/s` | **`107.29 MiB/s`** | **`+31.4%` sustained ingest** |
| **`8 KiB` `70/30` RandRW (`4j × QD=8`)** | `2,135 R / 942 W` (`Wp99 50.6 ms`) | `2,127 R / 939 W` (`Wp99 52.2 ms`) | `4,704 R / 2,036 W = 6,740 IOPS` (`Wp99 15.40 ms`) | **`4,874 R / 2,110 W = 6,984 IOPS` (`Rp99 10.68 / Wp99 14.61 ms`)** | **`2.27×` IOPS (`+127.0%`), `-71.1%` W p99!** |
| **`4 KiB` `FILE_SYNC4` RandWrite (`4j × sync`)** | `389 IOPS` (`p99 17.69 ms`) | `394 IOPS` (`p99 17.69 ms`) | `1,441 IOPS` (`p50 2.77 / p99 3.59 ms`) | **`1,491 IOPS` (`p50 2.67 / p99 3.49 ms`)** | **`3.83×` IOPS, `-80.3%` p99!** |
| **`4 KiB` RandRead (`4j × QD=16`)** | — | — | **`12,227 IOPS` (`47.8 MiB/s`, `p50 4.62 / p99 14.22 ms`)** | — | High-QD small-block serving |
| **`64 KiB` `70/30` RandRW (`4j × QD=8`)** | — | — | **`97.3 R (1,557) + 43.0 W (688) = 140.3 MiB/s` (`p99 22.9 / 28.2 ms`)** | — | Full-duplex random pipeline |
| **`1 MiB` `50/50` Duplex (`2R + 2W`)** | — | — | **`79.1 R + 53.7 W = 132.8 MiB/s AGG`** | — | Concurrent streaming duplex |
| **Metadata: Durable `create + fsync`** | `90.5 ops/s` | `92.9 ops/s` | `137.7 ops/s` | **`142.7 ops/s`** | **`+57.7%`** durable creates |
| **Metadata: `4,000`-File `MD4K` Bulk `mk`** | `323.0 ops/s` | `370.6 ops/s` | **`518.7 ops/s`** (`stat_hot 1,090.6/s`, `stat_cold 1,065.3/s`, `readdir 13,911/s`, `unlink 552.8/s`) | `readdir 18,234/s`, `stat 328.8/s`, `unlink 244.5/s` *(1k suite)* | **`+60.6%`** bulk directory population |

### B. 60 s 4-Lane Simultaneous Mixed-Pipeline Stress Soak (`Btrfs zstd:1 -m single` vs. `4Kn` XFS)
*(Simultaneous `1 MiB` compressible ingest + `1 MiB` cold/warm read + `8 KiB 70/30` randrw + live `noac` metadata loop over 1GbE with synchronized `riscv-pmu-sbi` `perf stat -a` telemetry.)*

| 60 s 4-Lane Mixed-Pipeline Metric | `Soak A`: `Btrfs zstd:1 -m single` (`T48`) | `Soak B`: `4Kn` XFS (`T48`) | **`Soak C`: `4Kn` XFS (`T64` — WINNER)** | Verified Delta (`Soak C` vs. `Soak A`) |
| :--- | :--- | :--- | :--- | :--- |
| **Aggregate Wire Throughput (`MiB/s` · `Mbps`)** | `108.04 MiB/s` (`906.3 Mbps`) | `111.47 MiB/s` (`935.1 Mbps`) | **`112.54 MiB/s` (`944.0 Mbps`)** | **`+4.2%`** (full mixed saturation) |
| **Lane 1 (`1M` Write) + Lane 2 (`1M` Read) + Lane 3 (`8K 70/30`)** | `33.31 W + 73.14 R + 1.59 (141R/62W)` | `41.95 W + 67.81 R + 1.70 (151R/67W)` | **`41.88 W + 68.91 R + 1.76 (156R/69W)`** | **`+25.7%` write ingest · `+10.8%` `8K` IOPS** |
| **Lane 4 (`noac` Metadata `p50 / p99` · Errors)** | `367.0 / 1,621.5 ms` · `0` errs | `329.9 / 1,521.9 ms` · `0` errs | **`275.1 / 1,399.7 ms` · `0` errs** | **`-25.1%` p50 · `-13.7%` p99** |
| **HW PMU (`Cycles` · `Insns` · `L1d` · `dTLB` Misses)** | `390.26 B · 212.1 B · 575.0M · 337.1M` | `279.97 B` cycles | **`281.14 B · 111.7 B · 487.5M · 276.1M`** | **`-28.0%` cycles · `-47.3%` insns · `-15.2%` L1d · `-18.1%` dTLB** |
| **CPU Migrations · NVMe IRQs (Leaks)** | `6,378` · `27,687` (`0` leaks) | — | **`2,560` · `15,725` (`0` leaks)** | **`-59.9%` migrations · `-43.2%` NVMe IRQs** |
| **SoC Thermals (`tz0/tz1` mean · peak) & SN7100** | `46.0/47.7 °C` (`51/51 °C` peak) | `43.0/44.8 °C` (`45/47 °C` peak) | **`42.5/44.5 °C` (`44/46 °C` peak) · SN7100 `25 / 32 °C`** | **`-7.0 °C / -5.0 °C` cooler SoC peak!** |
| **Ganesha Cgroup Peak (`MemoryHigh=6G`) & `MemAvail`** | `1,396 MiB` (`0` stalls) | `1,123 MiB` (`0` stalls) | **`1,140 MiB` (`0` stalls) · `7,202 MiB` avail** | **`-18.3%` RAM peak**, `0` stalls |

### C. Recommended Client Mount Options

| Client Mount Parameter | Verified Value | Measured Rationale on `BrakerBox-RV2:Ganesha` |
| :--- | :--- | :--- |
| **`vers` / `proto`** | `vers=4.2,proto=tcp` *(Linux `7.0+`: `vers=4.0`)* | Matches pure-TCP NFSv4 server; `Minor_Versions = 0, 1, 2` avoids Linux `7.0+` `OP_GET_DIR_DELEGATION` (`NFS4ERR_OP_ILLEGAL`) |
| **`nconnect`** | **`nconnect=4`** | **`+12.3%` `8K 70/30` IOPS** and **`-31.5%` read p99** (`8.09 → 5.54 ms`) vs. `nconnect=1` (`nconnect=8` regressed) |
| **`rsize` / `wsize`** | `rsize=1048576,wsize=1048576` | Matches server `MaxRead / MaxWrite / PrefRead / PrefWrite = 1048576` (`1 MiB`) |

### D. Cold-Reboot Persistence, Day-1 ORT & Golden Image Summary
* **Cold Reboot (`sudo systemctl reboot`):** **`18.534 s`** (`4.472 s` kernel + `14.062 s` userspace; `multi-user.target` `5.997 s`), `running` (`0` failed units), `esos.elf` loaded (`103,196 B`), Hailo-8 strictly unbound, **`7` idle loaded kernel modules**, **`10` appliance services**, strictly **`:22` & `:2049` TCP** open, `842 MiB` clean rootfs (`347` packages), `HugePages = 0` (`7,407 MiB` `MemAvailable`), 100.0% 3-way IRQ isolation across `1,230,270` post-reboot wire interrupts (`93,499` `nvme0q` on `CPU 0`, `1,191` `mmc0` on `CPU 4`, `1,135,580` `end0` on `CPU 7`; `0` leaks).
* **Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`):** **`9/9 [PASS]`** (`ORT-06_KERNEL_BUS_HEALTH = 0`, `ORT-D1_NVME_4KN = 4096`, `ORT-D1_NVME_XFS_MOUNT = mounted (xfs)` on `/mnt/nfs_vault`, `ORT-D1_NFS_ACTIVE = active`; quiescent idle `34.0 / 34.4 °C` at locked `1600.0 MHz`).
* **Golden Appliance Image:** `drewvlabs-brakerbox-rv2-ganesha-debian-13-riscv64.img.zst` — **`190 MiB`** (`zstd -19 -T0`, `2,949 MiB` [`2.88 GiB`] raw [`15,460` files, `220,856 / 745,216` 4K blocks + `+1536 MiB` headroom + `zerofree`], `6.46%` ratio, `[BRAKERRAK:AUDIT:OK]`, SHA-256 `9fb9327759a75ff3f4bb9691b929118c776dca93f8949ea9f81a2b3513d02b3f`).

---

## 5. Installation & Deployment

### Option A — Flash the Pre-Built Race-Car Golden Image (microSD)
```bash
# 1. Flash the verified 190 MiB microSD Golden Image
brakerrak flash rv2-ganesha sd <disk> --from-staging --ssh-key auto

# 2. Insert the microSD card into Orange Pi RV2 alongside a dedicated M.2 NVMe
#    (any secondary Hailo-8/8L M.2 NPU stays strictly inactive), connect 1GbE (end0),
#    and power on. Default user: braker (password: raktime! -> change immediately with passwd).

# 3. Activate the dedicated M.2 NVMe (4Kn Single-LV vg_braker/lv_nfsvault 85%VG XFS +
#    pure TCP :2049 NFS-Ganesha 6.5 export):
sudo brakerrak init-payload

# 4. Mount from any LAN Linux client (recommended nconnect=4; Linux 7.0+ use vers=4.0):
sudo mount -t nfs4 -o vers=4.2,proto=tcp,nconnect=4,rsize=1048576,wsize=1048576 <rv2-ip>:/mnt/nfs_vault /mnt/vault

# 5. Validate live edition status and Day-1 Operational Readiness Test (9/9 [PASS]):
sudo brakerrak deeptune --role brakerbox --tune ganesha status
sudo brakerrak ort --stage day1-post-forge
```

### Option B — Converge an Existing Orange Pi RV2 Debian Node from Scratch
```bash
# 1. Provision & converge the complete BrakerBox-RV2:Ganesha Race-Car build
sudo brakerrak --role brakerbox --tune ganesha --nvme-dev /dev/nvme0n1 --subnet 192.0.2.0/24

# 2. Verify Pass-2 idempotency, cold-reboot persistence & Day-1 ORT (9/9 [PASS])
sudo brakerrak --role brakerbox --tune ganesha --no-apt-update
sudo systemctl reboot
sudo brakerrak deeptune --role brakerbox --tune ganesha status
sudo brakerrak ort --stage day1-post-forge
```

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-RV2:Ganesha Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-rv2"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="nvme"
NVME_DEV="/dev/nvme0n1"
ADMIN_USER="braker"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="data"
BRAKERRAK_EDITION="ganesha"

# Pure NFS-Ganesha 6.5 Single-LV 4Kn XFS Edge File Server (PG18/MQTT/PigeonCoop disabled)
NFS_MOUNT_POINT="/mnt/nfs_vault"
NFS_LV_NAME="lv_nfsvault"
NFS_FS_LABEL="NFS_VAULT"
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="false"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="true"
NFS_BACKEND="ganesha"
```

#### 2. `/etc/sysctl.d/96-brakerbox-rv2-ganesha.conf`
```ini
# DREW-V Labs // BrakerBox-RV2:Ganesha Pure-NFS Kernel VM, Page-Cache & Network Tuning
vm.nr_hugepages = 0
vm.dirty_background_bytes = 67108864
vm.dirty_bytes = 268435456
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 25
vm.min_free_kbytes = 65536
vm.swappiness = 1

net.core.default_qdisc = fq_codel
net.ipv4.tcp_congestion_control = cubic
net.core.rmem_max = 8388608
net.core.wmem_max = 8388608
net.core.rmem_default = 524288
net.core.wmem_default = 524288
net.ipv4.tcp_rmem = 4096 262144 8388608
net.ipv4.tcp_wmem = 4096 262144 8388608
net.core.netdev_max_backlog = 8192
net.core.netdev_budget = 600
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
net.ipv4.tcp_slow_start_after_idle = 0
net.core.rps_sock_flow_entries = 32768
```

#### 3. `/etc/ganesha/ganesha-rv2-ganesha.conf`
```hcl
# DREW-V Labs // BrakerBox-RV2:Ganesha Pure NFS-Ganesha 6.5 (FSAL_VFS, 4Kn XFS)
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_UDP = false;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    RPC_Ioq_ThrdMax = 64;
    RPC_Max_Connections = 256;
    Mount_Path_Pseudo = true;
}

NFS_KRB5 {
    Active_krb5 = false;
}

DIRECTORY_SERVICES {
    DomainName = "localdomain";
    Idmapped_User_Time_Validity = 600;
    Idmapped_Group_Time_Validity = 600;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 0, 1, 2;
}

MDCACHE {
    NParts = 31;
    Entries_HWMark = 200000;
    Chunks_HWMark = 4096;
    Chunks_LWMark = 1024;
    Dir_Chunk = 256;
    FD_Limit_Percent = 90;
    FD_HWMark_Percent = 70;
    FD_LWMark_Percent = 40;
}

EXPORT {
    Export_Id = 10;
    Path = "/mnt/nfs_vault";
    Pseudo = "/mnt/nfs_vault";
    Protocols = 4;
    Transports = TCP;
    Access_Type = None;
    Squash = Root_Squash;
    SecType = sys;
    Disable_ACL = true;
    Delegations = None;
    Attr_Expiration_Time = 60;
    MaxRead = 1048576;
    MaxWrite = 1048576;
    PrefRead = 1048576;
    PrefWrite = 1048576;
    FSAL {
        Name = VFS;
    }
    CLIENT {
        Clients = 192.0.2.0/24, 127.0.0.1;
        Protocols = 4;
        Access_Type = RW;
        Squash = Root_Squash;
    }
}
```

#### 4. `/etc/udev/rules.d/60-brakerbox-rv2-ganesha-storage.rules`
```udev
# DREW-V Labs // BrakerBox-RV2:Ganesha Dual-Media Storage Queue Tuning
# Order matters on Linux 6.12+: add_random precedes read_ahead_kb.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
```

---

<div align="center">

𓃰 [DREW-V LABS](https://github.com/drewv-labs) // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
