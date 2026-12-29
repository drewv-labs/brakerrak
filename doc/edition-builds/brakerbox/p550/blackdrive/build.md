<div align="center">

# BrakerBox-P550 BlackDrive Edition

*Hyper-Tuned SiFive HiFive Premier P550 Single-NVMe Edge Data Broker*

<img src="../assets/brakerbox-p550-ai-styled.jpg" alt="BrakerBox-P550" width="600"/>

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-P550:BlackDrive`** as an unlocked **`1.80 GHz`** (`+28.6%` over legacy Ubuntu's `1.40 GHz` floor), sub-1 GiB "Race Car" RISC-V edge data broker built around the **[SiFive HiFive Premier P550](https://www.sifive.com/boards/hifive-premier-p550)** (`ESWIN EIC7700X`, 4× 3-Wide Out-of-Order `SiFive P550` harts @ `1.80 GHz`, `32 GiB` LPDDR5 split into `25.4 GiB` Linux RAM + `6 GiB` DTB-reserved MMZ pool) running **RockOS** (`Debian trixie/sid`, `Linux 6.6.88-win2030`) off soldered **128 GB HS400 eMMC (`mmcblk0`)** paired with a dedicated PCIe Gen3 ×4 native **`4Kn` Dual-LVM `1 TB WD_BLACK SN850X`** (`nvme0n1`) and bonded dual-1GbE **`bond0` (`end0 + end1`, `balance-alb`)**.

Within the `BrakerRak` Build Editions taxonomy, **`BlackDrive`** (invoked via `sudo brakerrak --role brakerbox --tune blackdrive`) is the canonical single-NVMe edge data broker edition, defaulting to **RockOS (`1.80 GHz`)** on SiFive HiFive Premier P550 nodes — exchanging the [archived Ubuntu 24.04 (`6.12.33`) build](../legacy-ubuntu-24-04/blackdrive/build.md)'s `CONFIG_HUGETLBFS` and Layer-4 `tc htb` for RockOS `6.6.88-win2030`'s unlocked **`1.80 GHz`** silicon clocks, delivering **`-16.1%`** faster native PG 18.7 compilation, **`-21.1%`** faster 50M-row database seeding, **`-33.6%`** faster cold-cache Bitmap Heap Scans (`17.92 s`), and **`-16.3%`** faster `io_uring + O_DIRECT` Parallel Sequential Scans (`30.43 s`), all inside a **`205 MiB`** `zstd -19` Race-Car Golden Image (`5.4×` smaller than the legacy Ubuntu 24.04 `P550:BlackDrive` image).

Every hardware, kernel, network, database, NFS, telemetry, and thermal layer is compiled and verified idempotently (`22/22 [SKIP]`) in [brakerbox-p550-blackdrive.sh](../../../../../src/deeptune/brakerbox-p550-blackdrive.sh):
* **Unlocked `1.80 GHz` + Active `pwm1 = 60%` Cooling:** Locks all 4 `SiFive P550` harts to `1,800 MHz` (`performance`) and pins `eswin_fan_control/pwm1 = 60%` (`~4,160–4,191 RPM`), holding SoC thermals at **`38.98 °C` max** across a 42-minute full-CPU GCC compilation and **`39.91 °C` max** under 45-second simultaneous Triple-Play saturation (`13.62 W` peak `INA226`, **`0` throttles**).
* **Golden-Image-Safe Dual-1GbE `bond0` (`end0 + end1`, `balance-alb`) & `RPS = 0xc`:** Persists MAC-free `NetworkManager` `bond0` profiles under `/usr/lib/NetworkManager/system-connections/` alongside a zero-MAC-on-disk `ExecStartPre` helper (`/usr/local/sbin/brakerbox-bond0-mac.sh`) that pins `bond0` to each physical board's permanent `end0` MAC in RAM-only `/run` with `ipv4.dhcp-client-id=mac`. Pairing **`BBR` + `16 MiB` TCP buffers**, `1024/1024` `st_gmac` rings, `rx-usecs=32 / tx-usecs=128 / tx-frames=16`, `GRO=on`, `RFS=32768`, and **`RPS = 0xc` (`CPUs 2–3` ONLY)** slashes LAN ping RTT **`-30.8%` avg / `-56.2%` max / `-72.2%` jitter**, cuts bidirectional retransmits **`3.5×`** vs. `RPS = 0xe`, and achieves **`1,868.46 Mbps` (`99.2%` of 2GbE)** simultaneous dual-peer outbound throughput with `0` NIC drops.
* **PostgreSQL 18.7 (`io_uring` + `6GB` `shared_buffers` + `wal_compression=lz4` + `io_combine_limit=256kB`):** Native `-O3 -march=rv64gc_zba_zbb` PGDG `18.7-1.pgdg+5` build compiled against `liburing.so.2` (`pg_test_timing = 312.00 ns/loop`, `-13.3%` vs. `1.4 GHz`). Because RockOS reserves `6 GiB` MMZ (`25.4 GiB` Linux RAM) and lacks `CONFIG_HUGETLBFS`, `huge_pages = off` + **`shared_buffers = 6GB`** empirically beats `8GB` (`+1.14%` RW / `+1.58%` RO on `Scale 1000` `~15 GB`), **`wal_compression = lz4`** beats `zstd` by **`+11.7%`** post-checkpoint TPS with `5.08×` WAL reduction, and **`io_combine_limit = 256kB`** delivers #1 cold-cache Bitmap throughput (`413.7 MiB/s`, avoiding `512kB`'s `+8.7%` Bitmap cliff).
* **Dual-Media `4Kn` NVMe + HS400 eMMC Queue & Endurance Tuning:** Native `4Kn` (`4096B` LBA) Dual-LVM `vg_braker` (`45%VG` XFS `/mnt/nvme_pgdata` + `30%VG` Btrfs `zstd:1` `/mnt/nfs_vault` + `25%VG` `232.88 GiB` elastic reserve). Retains **`rq_affinity = 1`** on both media (avoiding single-L3 P550 cross-hart SBI IPI storms), locks SN850X **`APST = 0 / PS0`** (`+6.2%` 4K `psync` IOPS), sets HS400 eMMC to **`scheduler = none`** (`-34.0%` mixed read p99 / **`-69.6%`** mixed write p99 with zero sequential regression), remounts `/mnt/nfs_vault` to **`compress=zstd:1`** (`+5.8%` vs. `zstd:3`), and hardens eMMC `/` & `/boot` with `noatime,nodiratime,commit=60` and a `64M` journald cap.
* **Warning-Free NFS-Ganesha 5.9 (`Minor_Versions = 0, 1` + `RPC_Ioq_ThrdMax = 16`):** Resolves RockOS Ganesha `5.9-5`'s broken NFSv4.2 `READ_PLUS` encoder (`EIO` on Linux `6.6+` clients) server-side by advertising `Minor_Versions = 0, 1;` so standard `mount -t nfs4` auto-negotiates clean `1 MiB` NFSv4.1, and tunes `RPC_Ioq_ThrdMax = 16` (`+45.1%` `1M` Write to **`111.6 MiB/s`**, `-46.9%` write p99, `+6.2%` `4K` RandRead to `21,134 IOPS`, `-30.3%` `4K` sync write p99) under cgroup v2 yield (`MemoryHigh=4G`, `high=0` verified) with legacy `rpcbind` / `nfs-ganesha-lock` masked (`:111` closed).
* **`PigeonCoop` (`eb7e1d0`) Least-Privilege CTD Hub:** Pure-Go (`CGO_ENABLED=0`, `GORISCV64=rva20u64`) embedded `mochi-mqtt` hub on `:1884` (preserving loopback Mosquitto on `127.0.0.1:1883`) ingesting strictly as `ctd_ingestor` with `batch_size = 4000`, `flush_interval = 50ms`, `queue_size = 131072`, `max_conns = 24 / min_conns = 6`, and `GOMEMLIMIT=512MiB` — lifting zero-drop CTD throughput **`+33.3%`** (`12k → 16,000 ev/s` at `100.00%` delivery under `41.7 MiB` RSS) and peak commit rate **`+48.2%`** (`18,052 ev/s`).
* **Race-Car Footprint & `13/13 [PASS]` Cold-Boot Verification:** Strips RockOS from **`524 → 335` packages (`-36.1%`)** and **`2,386 MiB → 936 MiB` rootfs (`-60.8%`)** (purging ESWIN NPU/DSP SDK, GCC/G++/`*-dev` toolchain, `fio`/`iperf3`/Ceph/Gluster, docs/man/non-EN locales, and NPU/WiFi firmware while strictly preserving all DataBroker runtimes, `git`, `gnupg`, `btop`, `mosquitto-clients`, and local PG 18.7 `.deb` cache), cold-boots in **`25.89 s`** with `systemctl is-system-running = running`, passes **`13/13 [PASS]` Day-1 ORT**, and compresses to a **`205 MiB`** Golden Image (`[BRAKERRAK:AUDIT:OK]`).

*For the full bare-metal experimental methodology, ablation matrices, and root-cause postmortems (`Ganesha 5.9 READ_PLUS`, `bond0` random-MAC lease drift, systemd ordering cycle, and `mmcblk0p2` GPT swap degradation), see [tuning-process.md](./tuning-process.md).*

---
<div align="center">

<img src="../assets/brakerbox-p550-topdown.jpg" alt="BrakerBox-P550" width="600"/>

</div>

## 2. Hardware, PCIe / Dual-1GbE Topology & 4-Hart PLIC IRQ Map


| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | SiFive HiFive Premier P550 (`ESWIN EIC7700X`) | SPI NOR OpenSBI + U-Boot, headless RockOS (`Debian trixie/sid`), `Linux 6.6.88-win2030` (`SMP`, `Sv48`), dedicated STM32 BMC |
| **CPU Complex** | 4× `SiFive P550` @ **`1.80 GHz`** (locked `performance`) | 13-stage, 3-Wide Out-of-Order, `rv64imafdch_zicsr_zifencei_zca_zcd_zba_zbb_sscofpmf`, single shared `4 MiB` L3 (`rqa=1` optimal) |
| **System Memory** | `32 GiB` LPDDR5-6400 (`25.4 GiB` Linux + `6 GiB` DTB MMZ) | Stock DTB retained for upgrade portability; kernel lacks `CONFIG_HUGETLBFS`/`THP` → `shared_buffers = 6GB`, `huge_pages = off` |
| **OS / Root Storage** | `128 GB` Soldered HS400 eMMC (`mmcblk0`, GPT `p1` `/boot`, `p2` swap, `p3` `/`) | `259.2 MiB/s` buffered seq read; `sched=none`, `rqa=1`, `ra=128 KiB`, `noatime,nodiratime,commit=60`; `systemd-gpt-auto-generator` masked |
| **Tier 0 Payload NVMe** | `1 TB WD_BLACK SN850X` (`nvme0n1`, `0000:01:00.0`, PCIe Gen3 ×4) | Native **`4Kn` (`4096B` LBA, `lbaf 1`)**, `APST=0 / PS0`, `sched=none`, `rqa=1`, `ra=256 KiB`, `max_hw_sectors_kb=128` (`arm-smmu-v3` `strict`) |
| **Dual-LVM Layout (`vg_braker`)** | `931.51 GiB` VG (`4 MiB` PE alignment) | `lv_pgdata` (`419.18 GiB`, `45%VG`, XFS `4Kn`, `/mnt/nvme_pgdata`), `lv_nfsvault` (`279.45 GiB`, `30%VG`, Btrfs `zstd:1`, `/mnt/nfs_vault`), `232.88 GiB` (`25%VG`) elastic reserve |
| **Primary Network (`bond0`)** | Dual Onboard 1GbE `st_gmac` (`end0` + `end1` → `bond0` `balance-alb`) | Permanent `end0` MAC injected in `/run` before NM start (`dhcp-client-id=mac`), `1024/1024` rings, `rx=32µs / tx=128µs / 16f`, `GRO=on`, `BBR`, `16 MiB` TCP, `RPS=0xc`, `RFS=32768` |
| **Telemetry & Cooling** | `pvt` (SoC/DDR) + `ina226` (12V Board W) + `pac1934` (SoM/SoC/CPU W) + `nvme` + `eswin_fan_control` | Idle `36.8/37.3 °C`, `12.06 W`, `28 °C` NVMe, `pwm1=60%` (`4,190 RPM`); full Triple-Play peak `39.91 °C` / `13.62 W` (`0` throttles) |

### 4-Hart PLIC IRQ Isolation Map (100% Verified Under Triple-Play Contention)
| SiFive P550 Hart | Dedicated Subsystem Role | Pinned IRQ / Affinity Verification |
| :--- | :--- | :--- |
| **`CPU 0`** | **NVMe PCI-MSI (`nvme0q0..q4`)** | `133,870` NVMe IRQs on `CPU 0` during 45 s Triple-Play (`0` on CPUs 1–3; `0` NIC/eMMC/I2C collisions) |
| **`CPU 1`** | **HS400 eMMC (`mmc0`) + I2C + Fan + PVT + USB3** | `mmc0` (`IRQ 102`), `51838000.i2c` (`IRQ 143`), `50b50000.fan_control` (`IRQ 154`), `pvt`, `xhci-hcd:usb3` (`IRQ 95`), `ttyS2` (`cpus=1-3`) |
| **`CPU 2`** | **`end0` (`bond0` Slave 0) + `RPS` Pool** | `end0` (`IRQ 92`, `192,899–308,123` IRQs isolated on `CPU 2`) + `RPS = 0xc` (`CPUs 2–3`) |
| **`CPU 3`** | **`end1` (`bond0` Slave 1) + `RPS` Pool + USB1** | `end1` (`IRQ 93`, `752,846–1,545,917` IRQs isolated on `CPU 3`), `xhci-hcd:usb1` (`IRQ 94`) + `RPS = 0xc` (`CPUs 2–3`) |

> **SMMU Stability Boundary (`arm-smmu-v3` `strict` mode):** Just as on Ubuntu `6.12.33`, ESWIN's PCIe root port (`54000000.pcie`, `max_hw_sectors_kb=128`) operates behind `arm-smmu-v3` `strict` TLB invalidation. Keep synthetic `fio` `O_DIRECT` tests at `numjobs <= 2` (`128K` at `QD=8×1`); all production PostgreSQL 18.7 `io_uring`, NFS-Ganesha, and Triple-Play workloads are rock-solid.

---

## 3. Eight-Layer `BrakerBox-P550:BlackDrive` Tuning Stack

All eight layers are compiled into [brakerbox-p550-blackdrive.sh](../../../../../src/deeptune/brakerbox-p550-blackdrive.sh):

1. **Kernel Modules, Blacklist & Byte-Bounded VM / `BBR` Sysctls:** Auto-loads `bonding`, `tcp_bbr`, `xfs`, `btrfs`, `dm_mod` (`/etc/modules-load.d/96-brakerbox-p550-blackdrive-net.conf`), blacklists `eic7700_npu`, `eic7700_dsp`, `pvrsrvkm`, `fusb303b` (`install /bin/false`), ALSA, BT, and WiFi (`/etc/modprobe.d/95-brakerbox-p550-blackdrive-blacklist.conf`), scrubs dead `/etc/sysctl.d/90-rvdk-pg18-hugepages.conf` when `/proc/sys/vm/nr_hugepages` is absent, and converges `/etc/sysctl.d/96-brakerbox-p550-blackdrive.conf` (`64M/256M` dirty bytes, `swappiness=1`, `vfs_cache_pressure=50`, `min_free_kbytes=131072`, `bbr` internal pacing on `pfifo_fast`, `16 MiB` TCP buffers, `netdev_max_backlog=16384`, `somaxconn=4096`, `tcp_slow_start_after_idle=0`, `rps_sock_flow_entries=32768`).
2. **Golden-Image-Safe Dual-1GbE `bond0` (`balance-alb`):** Installs MAC-free profiles in `/usr/lib/NetworkManager/system-connections/90-brakerbox-bond0{,-end0,-end1}.nmconnection` (survives `build-image.sh` sysprep), pairs them with `/usr/local/sbin/brakerbox-bond0-mac.sh` (`NetworkManager.service.d/90-brakerbox-bond0-mac.conf` `ExecStartPre`) injecting each board's permanent `end0` MAC into RAM-only `/run/NetworkManager/system-connections/` (`dhcp-client-id=mac`), and caps `NetworkManager-wait-online` at `15 s`.
3. **PostgreSQL 18.7 `io_uring` + `6GB` + `lz4` + VIP QoS:** `/etc/postgresql/18/main/conf.d/99-z-brakerbox-p550-blackdrive.conf` (`shared_buffers = 6GB` on `>= 20 GiB` usable RAM / `4GB` on `16 GB` boards, `huge_pages = off`, `effective_cache_size = 18GB`, `work_mem = 64MB`, `maintenance_work_mem = 2GB`, `io_method = io_uring`, `io_max_concurrency = 128`, `effective_io_concurrency = 200`, `io_combine_limit = 256kB`, `io_max_combine_limit = 512kB`, `wal_compression = lz4`, `max_connections = 250`, `max_worker_processes = 12`, `max_parallel_workers = 4`, `max_parallel_workers_per_gather = 3`, `track_io_timing = on`, `jit = off`) plus cgroup v2 VIP QoS (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`).
4. **Dual-Media Storage Udev, SN850X `APST=0/PS0` & Endurance:** `/etc/udev/rules.d/61-brakerbox-p550-blackdrive-storage.rules` (`nvme*n*`: `none/rqa=1/add_random=0/ra=256`; `mmcblk*`: `none/rqa=1/add_random=0/ra=128`, ordering `add_random` strictly before `read_ahead_kb`), SN850X `APST=0` / `PS0`, eMMC `/` & `/boot` `noatime,nodiratime,commit=60` (handling RockOS `fstype=auto`), `/mnt/nfs_vault` Btrfs `compress=zstd:1`, and `64M` journald cap.
5. **Warning-Free NFS-Ganesha 5.9 (`Minor_Versions = 0, 1`, `RPC_Ioq_ThrdMax = 16`):** `/etc/ganesha/ganesha-blackdrive.conf` dynamically inherits `EXPORT` blocks from `/etc/ganesha/ganesha.conf`, fixes Ganesha 5.9's Linux `6.6+` `READ_PLUS` `EIO` bug via `Minor_Versions = 0, 1;`, sets `RPC_Ioq_ThrdMax = 16`, `NParts = 17`, `1 MiB` I/O, runs under cgroup v2 yield (`CPUWeight=30`, `IOWeight=25`, `Nice=5`, `MemoryHigh=4G`), and masks `rpcbind.socket`, `rpcbind.service`, and `nfs-ganesha-lock.service`.
6. **`PigeonCoop` (`eb7e1d0`) Batching & QoS:** Tunes `batch_size = 4000`, `flush_interval = "50ms"`, `queue_size = 131072`, `max_conns = 24`, `min_conns = 6`, `gpu = false`, `npu = false`, sets `GOMEMLIMIT=512MiB` + `MemoryHigh=512M` (`CPUWeight=100`, `IOWeight=100`), and disables redundant `pigeoneer.service`.
7. **Race-Car Footprint & Systemd Hygiene:** Installs `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`, pins 49 core DataBroker/RVDK packages, purges ESWIN NPU/DSP SDK, GCC/G++/`*-dev`, `fio`/`iperf3`/Ceph/Gluster, docs/man/non-EN locales, and NPU/WiFi firmware, cleans stale eMMC `/var/lib/postgresql/18/main`, masks unused timers/services, and masks `systemd-gpt-auto-generator` so unformatted `mmcblk0p2` never degrades boot.
8. **Boot-Persistent Runtime Tune Service (`brakerbox-p550-blackdrive-tune.service`):** Ordered strictly `After=network-online.target local-fs.target` (cycle-free) — locks `1.80 GHz`, sets `pwm1=60%`, cures `fusb303b`/NPU/DSP/GPU, locks NVMe `APST=0/PS0`, remounts eMMC & Btrfs `zstd:1`, applies NVMe/eMMC sysfs, isolates 4-hart PLIC IRQs, configures `st_gmac` (`1024/1024`, `32/128/16`, `GRO=on`, `RPS=c`, `RFS=32768`), and re-applies `96-brakerbox-p550-blackdrive.conf`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-27` Characterization Log)

> **Testbed & Methodology Note:** All local compilation, storage, and PostgreSQL 18.7 cold-cache ablations executed directly on bare-metal `SiFive HiFive Premier P550` (`ESWIN EIC7700X`, `4× P550 @ 1.80 GHz`, RockOS `Linux 6.6.88-win2030`, `32 GiB` LPDDR5 [`25.4 GiB` Linux], `128 GB` HS400 eMMC + PCIe Gen3 ×4 `1 TB WD_BLACK SN850X` native `4Kn` Dual-LVM). All remote network (`iperf3`), OLTP (`pgbench`), NFSv4.1 (`fio` + metadata), `PigeonCoop` MQTT firehose, and Triple-Play contention tests were driven over a switched LAN from an external RISC-V `Milk-V Titan` load generator (`UltraRISC UR-DP1000`, 8 harts @ `2.0 GHz`, `64 GiB` DDR4 ECC), with an `Orange Pi RV2` peer added for simultaneous dual-peer `bond0` egress saturation. All 54 cold-cache PG showdown passes (`N = 3`, `seed = 20261227`) were aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`).

### A. Native `1.80 GHz` PostgreSQL 18.7 Source Compilation (`perf stat` + `INA226` / `PVT`)
* **Build:** `postgresql-18` `18.7-1.pgdg+5` (`GCC 14.2.0`, `-O3 -pipe -march=rv64gc_zba_zbb -mabi=lp64d`, linked against `liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`).
* **Wall Time & PMU (`Sscofpmf`):** **`2,525.92 s` (`42m 06s`, `-16.1%` faster than `1.4 GHz` Ubuntu's `50m 12s`)** — retired **`4.84 trillion` instructions** across **`4.89 trillion` cycles** (`0.99` sustained IPC), `698.8B` branches (**`95.47%`** accuracy), `139.8B` L1d / `5.64B` LLC / `31.6B` dTLB misses, `2.95M` ctx-sw.
* **42-Minute Thermal & Power Envelope (`473` samples @ `pwm1=60%` / `4,180 RPM`):** `1,800 MHz` flat across all 4 harts, **`PVT0` `34.98 / 37.03 mean / 38.98 °C max`**, `PVT1` `38.52 °C max`, **`INA226` `11.56 / 12.10 mean / 13.44 W peak`**, **`0` throttles**.
* **Timer Precision (`pg_test_timing -d 3`):** **`312.00 ns/loop`** (`99.99% < 2 µs`, **`-13.3%`** faster than `1.4 GHz` Ubuntu's `359.71 ns`).

### B. Dual-1GbE `bond0` (`end0 + end1`, `balance-alb`) Ablation & Dual-Peer 2GbE Proof
| Profile (`Milk-V Titan` → `bond0`) | Ping RTT (`min / avg / max / mdev`) | 1-Stream `IN / OUT` | 4-Stream Bidir (`IN / OUT / AGG`) | Bidir Retrans (`IN / OUT`) | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- |
| Stock Single-NIC `end0` (`cubic`, `512`, `204/1000/25`, `RPS=0`) | `0.134 / 0.146 / 0.376 / 0.033 ms` | `941.11 / 941.31 Mbps` | `643.11 / 923.83 / 1,566.94 Mbps` | `2,658 / 467` | Single-NIC baseline |
| `B0` Stock `bond0` (`cubic`, `512`, `204/1000/25`, `RPS=0`) | `0.134 / 0.143 / 0.393 / 0.036 ms` | `940.81 / 941.37 Mbps` | `724.06 / 930.85 / 1,654.91 Mbps` | `72 / 0` | `bond0` baseline |
| `B1` (`bbr`, `1024`, `32/128/16`, `RPS=0`, `16M`) | `0.091 / 0.097 / 0.146 / 0.008 ms` | `940.97 / 941.24 Mbps` | `876.27 / 767.74 / 1,644.01 Mbps` | `163 / 0` | Single-hart softirq bottleneck |
| `B2` (`bbr`, `1024`, `32/128/16`, `RPS=0xe`, `RFS=32768`, `16M`) | `0.095 / 0.103 / 0.169 / 0.011 ms` | `926.35 / 941.35 Mbps` | `922.65 / 935.87 / 1,858.53 Mbps` | `147 / 0` | Sprays onto `CPU 1` (`mmc0`/`i2c`) |
| `B3` (`bbr`, `1024`, `100/128/16`, `RPS=0xe`, `RFS=32768`, `16M`) | `0.114 / 0.119 / 0.176 / 0.009 ms` | `934.20 / 941.37 Mbps` | `914.25 / 931.67 / 1,845.92 Mbps` | `83 / 0` | Higher RTT from `rx=100µs` |
| **`B4` Winner (`bbr`, `1024`, `32/128/16`, `RPS=0xc`, `RFS=32768`, `16M`)** | **`0.093 / 0.099 / 0.172 / 0.010 ms`** | **`933.94 / 941.09 Mbps`** (`0/0`) | **`920.16 / 936.01 / 1,856.17 Mbps`** | **`42 / 0`** (`3.5×` lower!) | **Selected:** `-30.8%` avg RTT, `-72.2%` jitter, `CPU 0/1` clean |
| **Dual-Peer Aggregate (`Milk-V Titan` + `Orange Pi RV2`)** | — | — | **Outbound: `941.31` (`end0/CPU2`) + `927.15` (`end1/CPU3`) = `1,868.46 Mbps` (`99.2%` of 2GbE)** | **`0` drops / `0` CRC errors** | Inbound: `905.74 + 350.18 = 1,255.93 Mbps` (`0` drops) |

### C. Dual-Media Storage Benchmarks (`4Kn` XFS NVMe + HS400 eMMC + Btrfs `zstd:1`)
* **Tier 0 `4Kn` XFS NVMe (`/mnt/nvme_pgdata`, `SN850X`, `APST=0/PS0`, `none/rqa=1/ra=256K`):**
  * `1M` Pre-write (`io_uring 16×2`): **`2,509.8 MiB/s`** | `128K` Seq Read (`8×1`): **`1,096.1 MiB/s`** | `128K` Seq Write (`8×1`): **`880.8 MiB/s`**
  * `4K` Rand Read (`psync 1×2`): `106.0 →` **`112.5 MiB/s` (`28,804 IOPS`, `+6.2%` via `APST=0/PS0`)**
  * `4K` Rand Read (`io_uring 32×2`): **`396.2 MiB/s` (`101,416 IOPS`, `p99 1,044.5 µs`)** | `4K` Rand Write (`io_uring 32×2`): **`253.3 MiB/s` (`64,844 IOPS`, `p99 1,220.6 µs`)**
  * `8K` Rand Read (`io_uring 32×2`): **`608.9 MiB/s` (`77,928 IOPS`, `p99 831.5 µs`)** | `8K` Rand Write (`io_uring 32×2`): **`460.9 MiB/s` (`58,989 IOPS`, `p99 1,384.4 µs`; `rqa=2` regressed `-5.2%` to `436.8 MiB/s`)** | `8K` 70/30: `378.9 / 162.9 MiB/s` (`69.3k IOPS`)
* **HS400 eMMC (`mmcblk0p3`, `/var/tmp`):**
  * Buffered Seq Read (`512m`): `mq-deadline` `259.1 MiB/s` vs. **`none` `259.2 MiB/s` (`p99 872.4 µs`, zero regression)**
  * Mixed `4K 70/30` (`QD=16`): `mq-deadline` `6,129/2,607 IOPS` (`p99 5.73 ms R / 12.78 ms W`) vs. **`none/rqa=1/ra=128K` `5,779/2,467 IOPS` (`p99 3.78 ms R [-34.0%] / 3.88 ms W [-69.6%]`)**
* **Tier 0 Btrfs NFS Vault (`/mnt/nfs_vault`, `1 GiB` 50%-comp write + `end_fsync=1`):** `zstd:3` `405.9 MiB/s` → **`zstd:1` `429.5 MiB/s` (`+5.8%`)**.

### D. PostgreSQL 18.7 Ablations, Remote OLTP & 54-Pass Cold-Cache `io_method` Showdown
* **Post-Checkpoint `wal_compression` (`Scale 100`, `c=16`, `30 s`):** `zstd` `2,607.46 TPS` (`74.66 MiB` WAL) | `off` `2,895.66 TPS` (`583.37 MiB` WAL) | **`lz4` Winner: `2,913.35 TPS (5.492 ms, +11.7% vs. zstd)`, `114.74 MiB` WAL (`5.08×` reduction)**.
* **Cold-Start `shared_buffers` (`Scale 1000` `~15 GB`, `c=16`, `25.4 GiB` Linux RAM, `huge_pages=off`):** `8GB` `2,324.98 RW / 11,770.76 RO` vs. **`6GB` Winner: `2,351.58 TPS RW (+1.14%, 6.804 ms) / 11,956.50 TPS RO (+1.58%, 1.338 ms)`** (`-25%` 4K page-table footprint, `+2 GiB` page-cache/broker headroom).
* **`io_combine_limit` Cold-Cache Ablation (`50M` rows, `io_uring`, `eic=32`):**
  * `64kB`: Seq `40,896.3 ms` (`258.2 MiB/s`) | Bitmap `18,926.3 ms` (`409.2 MiB/s`)
  * `128kB` *(PG 18 default)*: Seq `39,732.8 ms` (`265.7 MiB/s`) | Bitmap `19,287.4 ms` (`401.6 MiB/s`)
  * **`256kB` *(Winner)***: Seq **`39,480.9 ms` (`267.4 MiB/s`, `-0.63%`)** | Bitmap **`18,720.5 ms` (`413.7 MiB/s`, `-2.94%`, #1 overall)**
  * `512kB`: Seq `38,984.6 ms` (`270.8 MiB/s`) | Bitmap **`20,345.6 ms` (`380.7 MiB/s`, `+8.7%` regression!)**
* **Remote OLTP Sweeps (`pgbench -M prepared` from `Milk-V Titan`, `6GB / lz4 / 12w / 256kB / track_io_timing=on`):**
  * `Scale 100` init: **`45.17 s` (`-22.4%` vs. `1.4 GHz` `58.19 s`)** | `c=1`: `464.43 RW / 3,357.72 RO (3,456.13 w/ timing=off)` | `c=4`: `1,712.07 / 11,882.23` | `c=8`: `2,661.06 / 21,854.78` | **`c=16`: `3,069.68 TPS RW (5.212 ms) / 22,391.23 TPS RO (0.715 ms)`** | `c=32`: `2,717.91 / 19,488.10`.
  * `Scale 1000` (`~15 GB`, init `463.31 s`): `c=8`: `2,315.80 / 13,446.33` | **`c=16`: `2,466.28 TPS RW (6.488 ms) / 13,962.30 TPS RO (1.146 ms)`** | `c=32`: `2,246.09 / 12,088.51` | `c=64`: `2,040.19 / 9,999.76`.
* **Canonical 50M-Row (`11 GB`, `LOGGED`) Seed:** `342 s` insert (`146.2k rows/s`) + `93 s` B-Tree (`537.6k keys/s`) + `74 s` `VACUUM FREEZE + CHECKPOINT` = **`8m 30s` (`510 s`, `-21.1%` vs. `1.4 GHz` `10m 46s`)**.

#### 54-Pass `N = 3` Cold-Cache `io_method` + `O_DIRECT` Showdown (`seed = 20261227`, PyArrow P50)
| Method & `eic` | Bitmap Heap Scan (`991,378` blks) P50 (`σ`) | Bitmap `MiB/s` / `IPC` / `ctx` / `L1d` / `LLC` | Parallel Seq Scan (`1,351,354` blks) P50 (`σ`) | Seq `MiB/s` / `IPC` / `ctx` / `L1d` / `LLC` |
| :--- | :--- | :--- | :--- | :--- |
| `sync eic=0` | `47,204.00 ms` (`57.1`) | `178.3` / `0.72` / `419.7k` / `4.44B` / `52.2M` | `31,087.09 ms` (`181.3`) | `337.1` / `0.80` / `14.6k` / `5.41B` / `78.1M` |
| `sync eic=32` | `43,211.49 ms` (`28.7`) | `179.6` / `0.71` / `18.1k` / `4.52B` / `58.9M` | `33,153.90 ms` (`44.7`) | `316.2` / `0.75` / `16.7k` / `5.34B` / `95.2M` |
| `worker eic=32` | **`17,907.41 ms`** (`240.8`) | `434.1` / `0.68` / `568.2k` / `4.74B` / `87.6M` | `35,377.78 ms` (`129.7`) | `296.5` / `0.74` / `92.7k` / `5.29B` / `121.2M` |
| **`io_uring eic=32` (Buffered)** | **`17,924.32 ms`** (`1,073.0`) | **`434.4` / `0.64` / `562.3k` / `4.93B` / `52.8M` (`-39.7%` LLC!)** | `39,112.62 ms` (`511.5`) | `268.3` / `0.68` / `94.7k` / `5.43B` / `94.0M` |
| **`io_uring + O_DIRECT eic=16`** | `47,408.64 ms` (`16.1`) | `162.6` / `0.57` / `18.0k` / `2.76B` / `50.8M` | **`30,430.38 ms`** (`102.7`) | **`344.3` (#1) / `0.77` / `10.1k` / `2.84B` / `82.8M`** |
| `io_uring + O_DIRECT eic=32` | `47,486.78 ms` (`113.6`) | `162.3` / `0.57` / `18.5k` / `2.75B` / `49.7M` | **`30,548.15 ms`** (`105.6`) | **`343.0` / `0.77` / `10.0k` (`-89.4%`) / `2.66B` (`-51.0%` L1d!) / `112.2M`** |

### E. NFS-Ganesha 5.9, `PigeonCoop` Firehose & Triple-Play Contention
* **NFS-Ganesha 5.9 (`Milk-V Titan`, `NFSv4.1 nconnect=4`, `1 MiB` I/O, `MemoryHigh=4G`, `high=0`):**
  * Stock (`zstd:3`, RVDK `ganesha.conf`, 3 warnings): `1M W 76.9 MiB/s (p99 400.56 ms)` | `1M R 111.6 MiB/s (204.47 ms)` | `4K RR 77.8 MiB/s (19,899 IOPS, 7.18 ms)` | `4K RW sync 6.7 MiB/s (1,711 IOPS, 38.54 ms)`.
  * **Tuned (`zstd:1`, `Minor_Versions = 0, 1;`, `RPC_Ioq_ThrdMax = 16`, `NParts = 17`):** **`1M W 111.6 MiB/s (+45.1%, p99 212.86 ms [-46.9%])`** | **`1M R 112.0 MiB/s`** | **`4K RR 82.6 MiB/s (21,134 IOPS [+6.2%], p99 6.72 ms)`** | **`4K RW sync 7.1 MiB/s (1,803 IOPS [+5.4%], p99 26.87 ms [-30.3%])`** | `meta`: `393.7 create / 3,432.0 stat / 1,301.2 unlink` (`:111` closed).
* **`PigeonCoop` (`eb7e1d0`, `16` authenticated clients from `Milk-V Titan`, `15 s` per tier):**
  * Baseline (`conns=16/2, q=16384, batch=250, flush=100ms`): zero-drop ceiling `12,000 ev/s` (`11,998.4/s, 100.00%`), collapsed at `16k` (`12,178.4/s, 76.12%`).
  * **Tuned (`conns=24/6, q=131072, batch=4000, flush=50ms, GOMEMLIMIT=512MiB`):** **Zero-Drop Ceiling `16,000 ev/s` (`15,998.9/s`, `240,000/240,000`, `100.00%`, `41.7 MiB` RSS — `+33.3%`)**; **Peak Commit Rate `18,051.8 ev/s` (`+48.2%`, `270,795/299,997` at `20k` load, `64.2 MiB` RSS)**.
* **Triple-Play Simultaneous Contention (`Scale 1000` `~15 GB` PG `c=16` RW + `NFSv4.1` `nconnect=4` + `4,000 ev/s` `PigeonCoop`):**
  * **45 s Duplex (`pwm1=50%`, `3,563 RPM`):** **`636.63` PG TPS (`25.13 ms`)** + **`92.8 MiB/s` duplex NFS** (`45.1 R / 47.7 W`) + **`180,000/180,000` (`100.00%`) `PigeonCoop`**, `0` NIC drops, `0` Ganesha `MemoryHigh`, `100.0%` 4-hart IRQ isolation, `PVT1 max 39.91 °C`, `INA226 13.26 avg / 13.62 W peak`, **`0` throttles**.
  * **30 s Egress (`pwm1=60%`, `4,157 RPM`):** **`404.96` PG TPS (`39.51 ms`)** + **`111.0 MiB/s` NFS Read (`99.1%` 1GbE)** + **`120,000/120,000` (`100.00%`) `PigeonCoop`**, `0` NIC drops, `0` Ganesha `MemoryHigh`, `PVT0 max 39.91 °C`, `INA226 13.62 W peak`, **`0` throttles**.

### F. Race-Car Trim, Cold Boot, Day-1 ORT & Golden Image Summary
* **Race-Car Footprint:** `524 → 335` installed packages (`-36.1%`), `2,386 MiB → 936 MiB` clean rootfs (`-60.8%`), `14` loaded kernel modules (`fusb303b`, `eic7700_npu`, `eic7700_dsp`, `pvrsrvkm` unloaded), `872 MiB` post-reboot quiescent RAM used (`25,109 MiB` available), and `0%` post-trim remote parity regression (`2,875.38 TPS RW / 22,020.03 TPS RO`, `111.5 W / 112.1 R MiB/s` NFS, `240,076/240,000` `PigeonCoop` at `16k ev/s`).
* **Cold Boot & ORT:** **`25.889 s`** cold boot (`11.170 s` kernel + `14.718 s` userspace; `multi-user.target` in `14.636 s`), **`systemctl is-system-running = running`**, **`22/22 [SKIP]`** standalone idempotency, and **`13/13 [PASS]`** Day-1 ORT (`ORT-06_KERNEL_BUS_HEALTH = 0`).
* **Golden Appliance Image:** `drewvlabs-brakerbox-p550-blackdrive-rockos-trixie-riscv64.img.zst` — **`205 MiB`** measured Race-Car `zstd -19 -T0` footprint (`8.42 GiB` raw, `2.38%` compression ratio, `[BRAKERRAK:AUDIT:OK]`; `media.json` SHA-256 unpinned pending recapture under refactored `blackdrive` unit names).

---

## 5. Installation & Deployment

### Option A — Flash the Pre-Built Race-Car Golden Image (U-Boot Recovery USB → Onboard eMMC)
```bash
# 1. Stage the verified .img.zst onto an ext4 U-Boot recovery USB stick
brakerrak flash p550-blackdrive usb <disk> --from-staging

# 2. Halt U-Boot autoboot on serial console (115200 8N1) and write to onboard HS400 eMMC (mmc 0)
=> usb reset
=> ls usb 0
=> es_fs write usb 0 drewvlabs-brakerbox-p550-blackdrive-rockos-trixie-riscv64.img mmc 0
=> reset

# 3. SSH in as default user 'braker' (password: raktime! -> change immediately with passwd),
#    then activate the dedicated PCIe NVMe (4Kn Dual-LVM + fresh PG 18.7 + Ganesha 5.9 + PigeonCoop):
sudo brakerrak init-payload
sudo brakerrak deeptune --role brakerbox --tune blackdrive status
sudo brakerrak ort --stage day1-post-forge
```

### Option B — Converge an Existing RockOS HiFive Premier P550 Node from Scratch
```bash
# Full BrakerBox-P550:BlackDrive convergence (Dual-LVM 4Kn NVMe + PG 18.7 + Ganesha 5.9 + Mosquitto + bond0 + Race-Car trim)
sudo brakerrak --role brakerbox --tune blackdrive --nvme-dev /dev/nvme0n1 --subnet 192.0.2.0/24

# Verify Pass-2 idempotency and live tuning telemetry
sudo brakerrak --role brakerbox --tune blackdrive --no-apt-update
sudo brakerrak deeptune --role brakerbox --tune blackdrive status

# Cold reboot & validate 13/13 Day-1 Operational Readiness Test (ORT)
sudo systemctl reboot
sudo brakerrak ort --stage day1-post-forge
```

---

### Reference `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-P550:BlackDrive Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-p550"
TARGET_ARCH="riscv64"
TARGET_BOARD="eswin-eic7700x"
TARGET_TAG="p550"
RVDK_TUNE_PROFILE="data"
BRAKERRAK_EDITION="blackdrive"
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
