<div align="center">

# BrakerBox-P550:Ganesha

*Hyper-Tuned Unlocked 1.80 GHz RockOS Pure NFS-Ganesha 5.9 (`TCP :2049`, `NFSv4.1`) Race-Car Edge File Server Build for SiFive HiFive Premier P550 (`ESWIN EIC7700X`) + 1TB WD_BLACK SN850X (`4Kn` Single-LV Btrfs LZO) + Dual-1GbE `bond0`*

<img src="../../../../assets/brakerbox-p550-ai-styled.jpg" alt="BrakerBox-P550" width="600"/>

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-P550:Ganesha`** as a bare-metal, unlocked **`1.80 GHz`** (`+28.6%` over Ubuntu's `1.40 GHz` floor), sub-`780 MiB` "Race Car" pure userspace NFS-Ganesha 5.9 edge file server appliance built around the **[SiFive HiFive Premier P550](https://www.sifive.com/boards/hifive-premier-p550)** (`ESWIN EIC7700X`, 4× 3-Wide Out-of-Order `SiFive P550` harts @ `1.80 GHz`, `32 GiB` LPDDR5 split into `25.4 GiB` Linux RAM + `6 GiB` DTB-reserved MMZ pool) running **RockOS** (`Debian trixie/sid`, `Linux 6.6.88-win2030`) off soldered **128 GB HS400 eMMC (`mmcblk0`)** paired with a dedicated PCIe Gen3 ×4 native **`4Kn` (`4096`-byte) Single-LV Btrfs `1 TB WD_BLACK SN850X`** (`vg_braker/lv_nfsvault`, `85%VG = 791.78 GiB` + `15%VG = 139.73 GiB` elastic reserve) and bonded dual-1GbE **`bond0` (`end0 + end1`, `balance-alb`)**.

Within the `BrakerRak` Build Editions taxonomy, **`Ganesha`** (invoked via `sudo brakerrak --role brakerbox --tune ganesha`) strips out PostgreSQL 18, Mosquitto, `PigeonCoop`, `Pigeoneer`, `nfs-kernel-server`, legacy NFSv2/v3 `rpcbind`/`rpc-statd`/`nfs-ganesha-lock`, ESWIN NPU/DSP SDK, PowerVR GPU, `fusb303b`, wireless/BT/audio stacks, and build toolchains — dedicating **100% of the 4 OoO P550 harts, `24.8 GiB` free LPDDR5 VFS page cache + unlocked `MDCACHE`, 4-hart PLIC IRQ lanes, dual-1GbE `bond0`, and `4Kn` NVMe bandwidth exclusively to mixed data pipeline NFSv4 file serving** (large sequential ingest/egress, compressed/uncompressed scientific telemetry/CSV/Parquet streams, random `4K`/`8K` reads & writes, strict `FILE_SYNC` durability, and uncached metadata operations).

Every hardware, kernel, network, storage, NFS-Ganesha 5.9, and Race-Car trim layer is compiled and verified idempotently (`19/19 [SKIP]` standalone; zero Pass-2 drift) in [brakerbox-p550-ganesha.sh](../../../../../src/deeptune/brakerbox-p550-ganesha.sh), establishing **five empirically proven architectural wins** over Stock RVDK and multi-service `BrakerBox-P550:RockDrive`:
* **Warning-Free Pure-TCP VIP NFS-Ganesha 5.9 (`Minor_Versions = 0, 1`, `Enable_UDP = false`, `Enable_NFS_Stats = false`, `Only_Numeric_Owners = true`, `RPC_Ioq_ThrdMax = 64`, `NParts = 31 / 524,288` `MDCACHE`, `MemoryHigh = 18G`):** Pins `Minor_Versions = 0, 1;` to eliminate RockOS Ganesha `5.9-5`'s broken NFSv4.2 `READ_PLUS` `EIO` defect against Linux `6.6+` clients so any plain `mount -t nfs4` auto-negotiates `1 MiB` NFSv4.1 cleanly. Promotes Ganesha from RVDK's background yield (`CPUWeight=30`, `IOWeight=25`, `Nice=5`, `Nb_Worker=16`) to VIP priority (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitNOFILE=1048576`, `MemoryHigh=18G`), lifting uncached metadata **`+14.8%` create (`209 → 240/s`) / `+24.2%` stat (`389 → 483/s`) / `+20.1%` unlink (`354 → 425/s`)** and `8K 70/30` mixed IOPS **`+13.3%`** vs. `RPC_Ioq_ThrdMax = 16` (`4,975 → 5,636 IOPS`).
* **L3-Matched `4 MiB` `BBR` TCP + `1 MiB` TSQ + Asymmetric `st_gmac` (`rx=25µs [24µs HW] / tx=1000µs / 32f`, `RPS=0`, `RFS=0`, `busy_poll=0`, `netdev_budget=1200`):** Matching TCP buffers to the P550's shared `4 MiB` L3 cache while keeping `tcp_limit_output_bytes = 1 MiB` (fixing a `256 KiB` TSQ cliff that starved `1 MiB` Ganesha read replies by `-29%` outbound and `+30%` cold-read `p99`) delivers **`1,853.4 Mbps`** 4-stream bidirectional `iperf3` (`0/0` retransmits), cuts `1M` write `p99` **`-25.8%`** (`109.6 → 81.3 ms`), and beats `RPS = 0xc` by **`+7.0%` `4K` RandRead (`21,800` vs `20,384 IOPS`)** and **`+8.1%` 4-lane soak `SeqW`** while `bond0 balance-alb` splits `7.32 GB` TX onto `end0` (`CPU 2`) and `3.72 GB` RX onto `end1` (`CPU 3`) with `0` drops.
* **SMMU-Matched NVMe `read_ahead_kb = 128 KiB` (`arm-smmu-v3` Strict-Mode Discovery):** ESWIN EIC7700X's PCIe root port caps `max_hw_sectors_kb = 128`. Matching NVMe `read_ahead_kb = 128` 1:1 eliminates block-layer DMA splits and strict-SMMU TLB over-fetch, surging over-the-wire cold `4K` random read **`+20.8%`** (`15,184 → 18,343 IOPS`) and slashing `p99` **`-21.6%`** (`5.80 → 4.55 ms`) while holding **`111.9 MiB/s`** (`99.9%` 1GbE wire) on cold `1M` sequential reads.
* **`Btrfs compress=lzo,noatime` + `512M / 2048M @ 500/3000cs` VM Writeback:** Replaces stock `zstd:3` with `compress=lzo,noatime` (`+75.9%` local / `+8.4%` wire compressible telemetry CSV write at **`3.56×`** on-disk ratio, **`+32.3%`** faster local cold read — `+20.7%` faster than uncompressed `none`! — and **`-11.0%` L1d cache misses** across 60 s 4-lane mixed soaks) paired with `512 MiB / 2048 MiB` byte-bounded dirty writeback (`-11.1%` 4-lane soak `SeqW p99` vs. `256M/1024M`, #1 `5,814 IOPS` `8K` mixed, lowest `12.83 W` board draw).
* **Race-Car Pure-Ganesha Footprint & Golden Image:** Strips RockOS from **`524 → 317` packages (`-39.5%`)** and **`2,386 MiB → 775 MiB` clean rootfs (`-67.5%`, `29 MiB` leaner than `P550:Slonik` and `161 MiB` leaner than `P550:RockDrive`)**, boots in **`26.16 s`** (`systemctl is-system-running = running`, `0` failed units) with **`589 MiB` idle RAM used (`24.80 GiB` free!)**, `13` loaded kernel modules (`xfs`, NPU, DSP, GPU, `fusb303b` absent), strictly TCP **`:22` & `:2049`** open (`UDP :2049` and `:111` closed), passes **`9/9 [PASS]` Day-1 ORT (`ORT-06 = 0`)**, and compresses to a fail-closed audited **`182 MiB`** `zstd -19` Golden Image.

*For the full bare-metal experimental methodology, local & over-the-wire Btrfs/VM/NVMe/NIC/Ganesha ablation matrices, 60 s 4-lane mixed pipeline soak with `perf stat` HW PMU & power telemetry, and root-cause postmortems, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe / Dual-1GbE Topology & 4-Hart PLIC IRQ Map

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | SiFive HiFive Premier P550 (`ESWIN EIC7700X`) | SPI NOR OpenSBI + U-Boot, headless RockOS (`Debian trixie/sid`), `Linux 6.6.88-win2030` (`SMP`, `Sv48`), dedicated STM32 BMC |
| **CPU Complex** | 4× `SiFive P550` @ **`1.80 GHz`** (locked `performance`) | 13-stage, 3-Wide Out-of-Order, `rv64imafdch_zicsr_zifencei_zca_zcd_zba_zbb_sscofpmf`, single shared `4 MiB` L3 (`rqa=1` optimal) |
| **System Memory** | `32 GiB` LPDDR5-6400 (`25.4 GiB` Linux + `6 GiB` DTB MMZ) | Post-reboot idle **`589 MiB` used / `25,392 MiB` (`24.80 GiB`) available** for Linux VFS page cache & Ganesha `MDCACHE` (`MemoryHigh=18G`) |
| **OS / Root Storage** | `128 GB` Soldered HS400 eMMC (`mmcblk0`, GPT `p1` `/boot`, `p2` swap, `p3` `/`) | `sched=none`, `rqa=1`, `ra=128 KiB`, `noatime,nodiratime,commit=60`; **`775 MiB`** clean rootfs; `systemd-gpt-auto-generator` masked |
| **Tier 0 Payload NVMe** | `1 TB WD_BLACK SN850X` (`nvme0n1`, `0000:01:00.0`, PCIe Gen3 ×4) | Native **`4Kn` (`4096 B` LBA, `lbaf 1`)**, `APST=0 / PS0`, `sched=none`, `rqa=1`, **`ra=128 KiB`** (1:1 matched to `max_hw_sectors_kb=128` behind `arm-smmu-v3` `strict`) |
| **Single-LV Storage (`vg_braker`)** | `931.51 GiB` VG (`4 MiB` PE alignment) | **`lv_nfsvault` (`791.78 GiB`, `85%VG`, `4Kn` Btrfs `compress=lzo,noatime,ssd,discard=async,space_cache=v2`, `/mnt/nfs_vault`)** + **`139.73 GiB` (`15%VG`)** elastic reserve |
| **Userspace NFS Server** | `nfs-ganesha 5.9-5` (`FSAL_VFS`, `libntirpc 5.8-2`) | Pure TCP `:2049` (`Enable_UDP=false`, `rpcbind` masked), `Minor_Versions=0,1` (`READ_PLUS` `EIO` fix), `RPC_Ioq_ThrdMax=64`, `Enable_NFS_Stats=false`, `Only_Numeric_Owners=true`, `Delegations=None`, `MDCACHE NParts=31 / 524,288` entries, `1 MiB` I/O |
| **Primary Network (`bond0`)** | Dual Onboard 1GbE `st_gmac` (`end0` + `end1` → `bond0` `balance-alb`) | Permanent `end0` MAC injected in `/run` before NM start (`dhcp-client-id=mac`), `1024/1024` rings, **`rx=25µs (24µs HW) / tx=1000µs / 32f`**, `GRO=on`, `BBR`, **`4 MiB` L3-matched TCP**, **`1 MiB` TSQ**, `budget=1200`, **`RPS=0`, `RFS=0`, `busy_poll=0`** |
| **Telemetry & Cooling** | `pvt` (SoC/DDR) + `ina226` (12V Board W) + `pac1934` (SoM/SoC/CPU W) + `nvme` + `eswin_fan_control` | Idle `35.7/35.5 °C`, `12.00 W`, `26 °C` NVMe, `pwm1=60%` (`4,194 RPM`); 60 s 4-lane soak peak `38.98 °C` / `12.83 W` avg (`13.50 W` peak, `0` throttles) |

### 4-Hart PLIC IRQ Isolation Map (100% Verified Across 60 s 4-Lane Soak & Cold Reboot)
| SiFive P550 Hart | Dedicated Subsystem Role | 60 s 4-Lane Soak IRQ Delta & Verification |
| :--- | :--- | :--- |
| **`CPU 0`** | **NVMe PCI-MSI (`nvme0q0..q4`)** | **`130,353` NVMe IRQs on `CPU 0`** (`0` on CPUs 1–3; `0` post-reboot leaks) |
| **`CPU 1`** | **HS400 eMMC (`mmc0`) + I2C + Fan + PVT + USB3 + Ganesha Compute** | `mmc0` (`643`), `51838000.i2c` + `fan_control` (`2,291`), `pvt`, `xhci-hcd:usb3`, `ttyS2` (`1–3`) — leaves `CPU 1` >99% free for Ganesha workers |
| **`CPU 2`** | **`end0` (`bond0` Slave 0, `RPS=0`)** | **`308,992` `end0` IRQs on `CPU 2`** (`7.32 GB` TX outbound reads, `0` drops/CRC/overflows) |
| **`CPU 3`** | **`end1` (`bond0` Slave 1, `RPS=0`) + USB1** | **`979,325` `end1` IRQs on `CPU 3`** (`3.72 GB` RX inbound writes, `0` drops/CRC/overflows) + `xhci-hcd:usb1` |

---

## 3. Six-Layer `BrakerBox-P550:Ganesha` Tuning Stack

All six layers are compiled and converged idempotently (`19/19 [SKIP]`) in [brakerbox-p550-ganesha.sh](../../../../../src/deeptune/brakerbox-p550-ganesha.sh):

1. **Clean Transition Guard, Pure-Ganesha Kernel Modules & `512M/2048M` VM / `4 MiB` `BBR` Sysctls:** Strips stale P550 `Slonik`/`RockDrive`/`RockVault`/`BlackDrive` drop-ins and unblocks `btrfs`; auto-loads strictly `bonding`, `tcp_bbr`, `btrfs`, `dm_mod` (`/etc/modules-load.d/96-brakerbox-p550-ganesha-net.conf`) and unloads idle `xfs`; blacklists `eic7700_npu`, `eic7700_dsp`, `pvrsrvkm`, `fusb303b` (`install fusb303b /bin/false`), ALSA, BT, and WiFi (`/etc/modprobe.d/95-brakerbox-p550-ganesha-blacklist.conf`); scrubs dead `90-rvdk-pg18-hugepages.conf`; converges `/etc/sysctl.d/96-brakerbox-p550-ganesha.conf` (`512M/2048M @ 500/3000cs` on `>= 20 GiB` RAM / `256M/1024M` on 16GB, `vfs_cache_pressure=50`, `min_free_kbytes=131072`, `swappiness=1`, `bbr`, **`4 MiB` TCP buffers**, **`tcp_limit_output_bytes=1048576`**, `netdev_budget=1200`, `netdev_max_backlog=16384`, `somaxconn=4096`, `tcp_slow_start_after_idle=0`, **`rps_sock_flow_entries=0`**, **`busy_poll=0`**, **`busy_read=0`**).
2. **Golden-Image-Safe Dual-1GbE `bond0` (`balance-alb`):** Persists MAC-free profiles in `/usr/lib/NetworkManager/system-connections/90-brakerbox-bond0{,-end0,-end1}.nmconnection` paired with RAM-only `ExecStartPre` helper `/usr/local/sbin/brakerbox-bond0-mac.sh` (`NetworkManager.service.d/90-brakerbox-bond0-mac.conf`) pinning each board's permanent `end0` MAC in `/run` (`dhcp-client-id=mac`, zero MAC addresses on disk), plus `nm-online -q -t 15` boot cap.
3. **Warning-Free Pure-TCP VIP NFS-Ganesha 5.9 Config & QoS:** Dynamically inherits every `EXPORT` block from `/etc/ganesha/ganesha.conf` (keeping RVDK `mods/nfs-vault` `100% [SKIP]` on Pass 2, zero hardcoded LAN CIDRs) into `/etc/ganesha/ganesha-p550-ganesha.conf` (`Enable_UDP=false`, `Enable_NLM/RQUOTA/NFSACL=false`, `Enable_TCP_keepalive=true`, **`RPC_Ioq_ThrdMax=64`**, `RPC_Max_Connections=256`, **`Enable_NFS_Stats=false`**, `Graceless=true`, **`Minor_Versions=0, 1`**, **`Only_Numeric_Owners=true`**, `Delegations=false`/`None`, **`MDCACHE NParts=31 / Entries_HWMark=524288 / Chunks_HWMark=8192 / Chunks_LWMark=2048 / Dir_Chunk=256`**, `1 MiB` Max/Pref R/W, `Attr_Expiration_Time=60`) + VIP drop-in `/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-p550-ganesha.conf` (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `IOSchedulingPriority=0`, `LimitNOFILE=1048576`, `MemoryHigh=18G`).
4. **Dual-Media Storage Udev (`ra=128K` SMMU-Matched), SN850X `APST=0/PS0`, Btrfs `compress=lzo` & eMMC Endurance:** `/etc/udev/rules.d/61-brakerbox-p550-ganesha-storage.rules` (`nvme*n*`: `none/rqa=1/add_random=0/ra=128`; `mmcblk*`: `none/rqa=1/add_random=0/ra=128`, `add_random` strictly before `read_ahead_kb`), SN850X `APST=0/PS0` (`-d /dev/zero </dev/null`), `/mnt/nfs_vault` Btrfs `remount,compress=lzo,noatime` (boot-persisted so RVDK `fstab` stays `[SKIP]`), eMMC `/` & `/boot` `noatime,nodiratime,commit=60`, and `32M` journald cap.
5. **Pure-Ganesha Service Enforcement & Race-Car Trim:** Disables/masks PostgreSQL, Mosquitto, PigeonCoop, `nfs-kernel-server`, `rpcbind`, `rpc-statd`, and `nfs-ganesha-lock`; disables `pigeoneer`; strips PG18/PGDG/MQTT/PigeonCoop dirs; installs `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`; pins `45` core Pure-Ganesha & RVDK Pass-2 packages (keeping `rpcbind` pkg installed as Debian dep while masked and `xfsprogs` for RVDK Pass-2 `[SKIP]`); purges PG18, MQTT, ESWIN NPU/DSP SDK, toolchain, `fio`/`iperf3`/Ceph/Gluster, docs/man/non-EN locales, and unused firmware; masks unused timers/services & `systemd-gpt-auto-generator` (unformatted `mmcblk0p2` fix); writes `/var/lib/brakerrak/racecar-trimmed.stamp`.
6. **Cycle-Free Boot-Persistent Tune Service (`brakerbox-p550-ganesha-tune.service`):** `After=network-online.target local-fs.target` — locks `1.80 GHz`, sets `pwm1=60%` (`~4,194 RPM`), cures `fusb303b`/NPU/DSP/GPU & unloads idle `xfs`, locks NVMe `APST=0/PS0`, remounts Btrfs `lzo` & eMMC `commit=60`, enforces dual-media `ra=128K`, pins 4-hart PLIC IRQs, configures `st_gmac` (`1024/1024`, `rx=25µs/tx=1000µs/32f`, `GRO=on`, `RPS=0`, `RFS=0`), and re-applies `96-brakerbox-p550-ganesha.conf`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-28` Characterization Log)

> **Testbed & Methodology Note:** Local Btrfs compression & queue checks ran directly on bare-metal `SiFive HiFive Premier P550` (`ESWIN EIC7700X`, `4× P550 @ 1.80 GHz`, RockOS `Linux 6.6.88-win2030`, `32 GiB` LPDDR5 [`25.4 GiB` Linux], `128 GB` HS400 eMMC + PCIe Gen3 ×4 `1 TB WD_BLACK SN850X` native `4Kn` Single-LV Btrfs). All external `ping`, `iperf3`, NFSv4.1 `fio` (with server `sync && echo 3 > /proc/sys/vm/drop_caches` before cold runs), uncached `noac,lookupcache=none` metadata storms, and 60 s 4-lane simultaneous mixed data pipeline soaks were driven over switched 1GbE from an external bare-metal RISC-V **`Milk-V Titan`** load generator (`UltraRISC UR-DP1000`, 8× OoO @ `2.0 GHz`, `64 GiB` DDR4 ECC). Final `N = 3` champion metrics were aggregated via PyArrow.

### A. Subsystem Ceilings: Stock RVDK vs. `BrakerBox-P550:Ganesha`

| Subsystem & Workload (`Milk-V Titan` → `bond0`, `nconnect=4`) | Stock RVDK (`G0` / `N0` / `zstd:3` / `ra=256K`) | **`BrakerBox-P550:Ganesha` Verified** | Net Gain |
| :--- | :--- | :--- | :--- |
| **Default `mount -t nfs4` (`Linux 6.6+` Client)** | **`vers=4.2` → `Input/output error (EIO)` on ALL reads!** | **Auto-negotiates `vers=4.1` (`1 MiB` R/W, `0` errors)** | **100% `READ_PLUS` `EIO` cure!** |
| **`bond0` Ping RTT (`avg / mdev`) & 4-Stream Bidir `iperf3`** | `0.152 / 0.033 ms` · `1,777.3 Mbps` (`851.3 / 926.0`) | **`0.103 / 0.014 ms`** · **`1,853.4 Mbps` (`930.8 / 922.6`, `0/0` retrs)** | **`-32.2%` RTT · `+76.1 Mbps` bidir** |
| **Local 1 GiB Telemetry CSV Write / Cold Read (Btrfs)** | `192.1 W / 256.3 R MiB/s` (`zstd:3`, `10.67×`) | **`337.9 W / 339.2 R MiB/s` (`lzo`, `3.56×`)** | **`+75.9%` W · `+32.3%` R** *(+20.7% R vs `none`!)* |
| **Wire `1M` Seq Write (Incomp `W0` / Comp CSV `Wc`)** | `111.7 MiB/s (109.6 ms p99)` · `92.6 MiB/s` (`zstd:3`) | **`111.8 MiB/s (82.3–84.4 ms p99)` · `100.4–103.3 MiB/s` (`lzo`)** | **`-23.0%` W p99 · `+8.4%` comp W** |
| **Wire `1M` Seq Read (Cold `Rc` / Warm `Rw`)** | `111.7 MiB/s (83.4–115.9 ms)` · `112.1 MiB/s` | **`111.8 MiB/s (85.5 ms)` · `112.1 MiB/s` (post-reboot)** | Full 1GbE wire saturation |
| **Wire Cold `4K` RandRead (`ra=256K` vs. `ra=128K` SMMU)** | `15,184 IOPS (5.80 ms p99)` (`ra=256K`) | **`18,343 IOPS (4.55 ms p99)` (`ra=128K` SMMU-matched)** | **`+20.8%` IOPS · `-21.6%` p99!** |
| **Wire Warm `4K` RandRead (`nconnect=4` / `nconnect=8`)** | `13,268 IOPS (5.54 ms)` (`N0`) / `14,811` (`nc=1`) | **`21,808–22,089 IOPS (3.69 ms)` (`nc=4`) / `23,146` (`nc=8`)** | **`+66.5%` vs `N0` · `+47.3%` vs `nc=1`** |
| **Wire `4K` Sync Write (`FILE_SYNC`, 4 jobs `sync=1`)** | `942 IOPS (7.18 ms p99)` (`N0`) | **`1,059–1,102 IOPS (5.01–5.60 ms p99)`** | **`+17.0%` IOPS · `-30.2%` p99** |
| **Uncached `noac` Metadata (`create / stat / unlink`)** | `209 / 389 / 354 ops/s` (`G0b` stock) | **`238 / 466–483 / 421–428 ops/s`** (`32,481/s` `readdir`) | **`+13.9%` C · `+19.8–24.2%` S · `+18.9%` U** |

### B. 60-Second 4-Lane Simultaneous Mixed Data Pipeline Soak (`perf stat` PMU + Power/Thermal/IRQ)
*(Simultaneous `1M` Seq Write + `2× 1M` Seq Read + `2× 8K 70/30` RandRW + continuous `noac` create/stat/readdir/unlink loop from `Milk-V Titan` → `bond0` after server `drop_caches`; `1,800 MHz` flat, `pwm1 = 60%` `~4,185 RPM`, `0` NIC drops/CRC/overflows, `0` cgroup `MemoryHigh` events.)*

| Profile | `1M` SeqW (`MiB/s / p99`) | `1M` SeqR (`MiB/s / p99`) | `8K 70/30` RW (`IOPS / R/W p99`) | `noac` Meta (`ops/s`) | Agg Duplex (`MiB/s`) | L1d Misses | Insns | `PVT0/1` Max | `INA226` Avg / Peak |
| :--- | :--- | :--- | :--- | ---: | ---: | ---: | ---: | :--- | :--- |
| `S0` Stock RVDK (`zstd:3`, `N0`) | `52.9 / 164.6 ms` | `109.4 / 145.8 ms` | `396` (`110.6 / 125.3 ms`) | `4.7` | `165.3` | `13.67B` | `192.7B` | `38.1 / 39.0 °C` | `12.97 / 13.88 W` |
| `S4` `lzo + RPS=0xc + 16M` | `50.5 / 166.7 ms` | `107.5 / 145.8 ms` | `420` (`111.7 / 125.3 ms`) | `5.2` | `161.3` | `11.43B` | `176.2B` | `38.8 / 39.5 °C` | `12.84 / 13.50 W` |
| `S3` `zstd:1 + R1 + 256M/1G` | `54.3 / 170.9 ms` | `108.5 / 156.2 ms` | `421` (`111.7 / 129.5 ms`) | `5.6` | `166.1` | `13.40B` | `191.8B` | `39.0 / 39.7 °C` | `12.90 / 13.69 W` |
| **`S2` Champion (`lzo + R1 + 512M/2G`)** | **`54.4 / 152.0 ms` (`-7.7%` p99)** | **`108.6 / 145.8 ms`** | **`420` (`+6.1%`)** | **`5.3` (`+12.8%`)** | **`166.3`** | **`12.18B` (`-11.0%`)** | **`179.4B` (`-6.9%`)** | **`39.0 / 39.0 °C`** | **`12.83 / 13.50 W` (#1)** |

### C. Race-Car Trim, Cold Boot, Day-1 ORT & Golden Image Summary
* **Race-Car Footprint:** `524 → 317` installed packages (`-39.5%`), `2,386 MiB → 775 MiB` clean post-reboot rootfs (`-67.5%`, `-29 MiB` leaner than `P550:Slonik`, `-161 MiB` leaner than `P550:RockDrive`), **`13` loaded kernel modules** (`xfs`, `eic7700_npu`, `eic7700_dsp`, `pvrsrvkm`, `fusb303b` absent), `14` running systemd services, strictly TCP **`:22` & `:2049`** open (`UDP :2049` and `:111` closed), **`589 MiB` post-reboot quiescent RAM used (`25,392 MiB` / `24.80 GiB` available)**.
* **Cold Boot, Wire Auto-Negotiation & ORT:** **`26.155 s`** cold boot (`11.088 s` kernel + `15.067 s` userspace; `multi-user.target` in `14.673 s`), **`systemctl is-system-running = running`** (`0` failed units), **`19/19 [SKIP]`** standalone idempotency, plain `mount -t nfs4` auto-negotiated `vers=4.1` cleanly with post-reboot wire parity **`111.79 MiB/s` W (`82.31 ms` p99) / `112.08 MiB/s` R / `22,089 IOPS` 4K RR (`3.69 ms`) / `1,102 IOPS` 4K sync (`5.01 ms`)**, and **`9/9 [PASS]`** Day-1 ORT (`ORT-06_KERNEL_BUS_HEALTH = 0`, `36.35 °C` SoC / `36.85 °C` DDR, `1,800.0 MHz` flat, `4,194.3 RPM`).
* **Golden Appliance Image:** `drewvlabs-brakerbox-p550-ganesha-rockos-trixie-riscv64.img.zst` — **`182 MiB`** (`zstd -19 -T0`, `8,955 MiB` / `8.75 GiB` raw [`18,631` files, `224,814` 4K blocks + `+1536 MiB` headroom + `zerofree`], `2.03%` compression ratio, `[BRAKERRAK:AUDIT:OK]`, SHA-256 `efa6a14cf2dc5529880bb494d7870ebcfba05e3584a4bad227165a9ba65e52e7`).

---

## 5. Installation & Deployment

### Option A — Flash the Pre-Built Race-Car Golden Image (U-Boot Recovery USB → Onboard eMMC)
```bash
# 1. Stage the verified 182 MiB .img.zst onto an ext4 U-Boot recovery USB stick
brakerrak flash p550-ganesha usb <disk> --from-staging

# 2. Halt U-Boot autoboot on serial console (115200 8N1) and write to onboard HS400 eMMC (mmc 0)
=> usb reset
=> ls usb 0
=> es_fs write usb 0 drewvlabs-brakerbox-p550-ganesha-rockos-trixie-riscv64.img mmc 0
=> reset

# 3. SSH in as default user 'braker' (password: raktime! -> change immediately with passwd),
#    then activate the dedicated PCIe NVMe (4Kn Single-LV 85%VG Btrfs LZO + pure TCP Ganesha 5.9):
sudo brakerrak init-payload
sudo brakerrak deeptune --role brakerbox --tune ganesha status
sudo brakerrak ort --stage day1-post-forge

# 4. Mount from any Linux LAN client (recommended nconnect=4; plain mount auto-negotiates vers=4.1):
sudo mount -t nfs4 -o vers=4.1,proto=tcp,nconnect=4,rsize=1048576,wsize=1048576 <p550-ip>:/mnt/nfs_vault /mnt/vault
```

### Option B — Converge an Existing RockOS HiFive Premier P550 Node from Scratch
```bash
# Full BrakerBox-P550:Ganesha convergence (Single-LV 85%VG 4Kn Btrfs LZO + Ganesha 5.9 + bond0 + Race-Car trim)
sudo brakerrak --role brakerbox --tune ganesha --nvme-dev /dev/nvme0n1 --subnet 192.0.2.0/24

# Verify Pass-2 idempotency and live tuning telemetry
sudo brakerrak --role brakerbox --tune ganesha --no-apt-update
sudo brakerrak deeptune --role brakerbox --tune ganesha status

# Cold reboot & validate 9/9 Day-1 Operational Readiness Test (ORT)
sudo systemctl reboot
sudo brakerrak ort --stage day1-post-forge
```

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-P550:Ganesha Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-p550"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="nvme"
NVME_DEV="/dev/nvme0n1"
NFS_MOUNT_POINT="/mnt/nfs_vault"
ADMIN_USER="braker"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="data"
BRAKERRAK_EDITION="ganesha"

# Pure NFS-Ganesha Single-LV Edge File Server Profile (PG18/MQTT/PigeonCoop disabled)
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="false"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="true"
NFS_BACKEND="ganesha"
```

#### 2. `/etc/sysctl.d/96-brakerbox-p550-ganesha.conf`
```ini
# DREW-V Labs // BrakerBox-P550:Ganesha Pure NFS-Ganesha 5.9 VM & Dual-1GbE BBR Tuning
vm.dirty_background_bytes = 536870912
vm.dirty_bytes = 2147483648
vm.dirty_writeback_centisecs = 500
vm.dirty_expire_centisecs = 3000
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 131072
vm.swappiness = 1

net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 4194304
net.core.wmem_max = 4194304
net.core.rmem_default = 524288
net.core.wmem_default = 524288
net.ipv4.tcp_rmem = 4096 262144 4194304
net.ipv4.tcp_wmem = 4096 262144 4194304
net.ipv4.tcp_limit_output_bytes = 1048576
net.core.netdev_budget = 1200
net.core.netdev_max_backlog = 16384
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
net.ipv4.tcp_slow_start_after_idle = 0
net.core.rps_sock_flow_entries = 0
net.core.busy_poll = 0
net.core.busy_read = 0
```

#### 3. `/etc/ganesha/ganesha-p550-ganesha.conf`
```text
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_UDP = false;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    Enable_NFSACL = false;
    Enable_TCP_keepalive = true;
    RPC_Ioq_ThrdMax = 64;
    RPC_Max_Connections = 256;
    Enable_NFS_Stats = false;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 0, 1;
    Only_Numeric_Owners = true;
    Delegations = false;
}

MDCACHE {
    NParts = 31;
    Entries_HWMark = 524288;
    Chunks_HWMark = 8192;
    Chunks_LWMark = 2048;
    Dir_Chunk = 256;
    FD_Limit_Percent = 95;
    FD_HWMark_Percent = 90;
    FD_LWMark_Percent = 50;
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
    MaxRead = 1048576;
    MaxWrite = 1048576;
    PrefRead = 1048576;
    PrefWrite = 1048576;
    Attr_Expiration_Time = 60;
    Delegations = None;
    FSAL {
        Name = VFS;
    }
    CLIENT {
        Protocols = 4;
        Clients = 192.0.2.0/24, 127.0.0.1;
        Access_Type = RW;
        Squash = Root_Squash;
    }
}
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
