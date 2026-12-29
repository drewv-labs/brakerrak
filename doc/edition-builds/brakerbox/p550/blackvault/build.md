<div align="center">

# BrakerBox-P550:BlackVault

*Hyper-Tuned Unlocked 1.80 GHz RockOS SiFive HiFive Premier P550 4Kn NVMe + Dual-xHCI 72TB USB3 RAID 10 Heavy Edge Data Broker & Storage Hub Build*

<img src="../../../../assets/brakerbox-p550-ai-styled.jpg" alt="BrakerBox-P550" width="600"/>

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-P550:BlackVault`** as the unlocked **`1.80 GHz`** (`+28.6%` over legacy Ubuntu's `1.40 GHz` floor), sub-1.1 GiB "Race Car" RISC-V heavy edge data broker, Continuous Telemetric Documentation (CTD) hub, and multi-tier NFSv4.1/PostgreSQL storage vault built around the **[SiFive HiFive Premier P550](https://www.sifive.com/boards/hifive-premier-p550)** (`ESWIN EIC7700X`, 4× 3-Wide Out-of-Order `SiFive P550` harts @ `1.80 GHz`, `32 GiB` LPDDR5 split into `25.4 GiB` Linux RAM + `6 GiB` DTB-reserved MMZ pool) running **RockOS** (`Debian trixie/sid`, `Linux 6.6.88-win2030`) off soldered **128 GB HS400 eMMC (`mmcblk0`)**.

Within the `BrakerRak` Build Editions taxonomy, **`BlackVault`** (invoked via `sudo brakerrak --role brakerbox --tune blackvault`) is the heavy multi-tier NVMe + external RAID 10 storage hub edition, defaulting to **RockOS (`1.80 GHz`)** on SiFive HiFive Premier P550 nodes — pairing a PCIe Gen3 ×4 native **`4Kn` `2 TB WD_BLACK SN850X`** (`vg_braker/lv_pgdata`, Tier 0 transactional NVMe) with **`72 TB` raw / `33 TiB` usable** external USB 3.2 Gen 1 Btrfs RAID 10 storage across **two independent `5 Gbps` xHCI root controllers** (`WarmVault` `4×12 TB` CMR + `ColdVault` `4×6 TB`) and dual-1GbE **`bond0` (`end0 + end1`, `balance-alb`)** inside a `9.9–12.2 W` motherboard power envelope (`INA226` verified). Compared to the [archived `1.40 GHz` Ubuntu 24.04 `P550:BlackVault` build](../legacy-ubuntu-24-04/blackvault/build.md), RockOS `BlackVault` delivers **`+41.0%`** higher `Scale 100` RW TPS (`3,008.8`), **`+74.1%`** higher `Scale 1000` (`15 GB`) RW TPS (`2,699.2`), **`1.37×`** faster 50M-row cold-cache `io_uring` Bitmap Heap Scans (`19.27 s`), **`-14.5%`** faster `io_uring + O_DIRECT` Parallel Sequential Scans (`30.63 s`), **`1.79×`** faster cold WarmVault tablespace scans, and **`+33.3%`** higher `100.00%` zero-drop `PigeonCoop` ingestion (`16,000 ev/s`).

Every hardware, kernel, network, 3-tier storage, database, dual-vault NFS-Ganesha 5.9, telemetry, and Race-Car layer is compiled and verified idempotently (`22/22 [SKIP]`) in [brakerbox-p550-blackvault.sh](../../../../../src/deeptune/brakerbox-p550-blackvault.sh):
* **Unlocked `1.80 GHz` SPI NOR Firmware + `pwm1 = 60%` Active Cooling:** Upgrades SPI NOR to RockOS `Firmware v1.5` / `OpenSBI v1.5` / `U-Boot 2024.01-gb53a75e3`, locks all 4 `SiFive P550` harts to `1,800 MHz` (`performance`), and pins `eswin_fan_control/pwm1 = 60%` (`~3,750–3,760 RPM`), holding quiescent SoC thermals at **`39.2–40.2 °C`** (`9.94–10.69 W` `INA226`) and peak simultaneous Triple-Play contention at **`43.14 °C` max / `12.19 W` peak** (`> 21.8 °C` below the `65 °C` passive throttle trip, **`0` throttles**).
* **3-Tier Storage & Dual-xHCI Bus Isolation:** Isolates OS root on HS400 eMMC (`sched=none`, `-68.6%` 4K RR p99, `-69.2%` mixed write p99, `noatime,nodiratime,commit=60`, `64M` journald), Tier 0 PostgreSQL 18.7 on native `4Kn` XFS NVMe (`APST=0/PS0`, `none/rqa=1/ra=256K`, `101,083` 4K `io_uring` IOPS), and Tier 1 (`WarmVault`, `4×12 TB` CMR on `xhci-hcd:usb1` `PLIC 85`) + Tier 2 (`ColdVault`, `4×6 TB` on `xhci-hcd:usb3` `PLIC 86`) Btrfs RAID 10 vaults across separate `dwc3` controllers (`97.8%` linear dual-vault read scaling). Migrating Btrfs from `zstd:3` → **`compress=zstd:1`** with `64M/256M` bounded dirty writeback and `mq-deadline / ra=1024K` slashes write system CPU **`4.48×`** (`47.9% → 10.7%`) on `WarmVault` and **`4.40×`** (`27.7% → 6.3%`) on `ColdVault`.
* **Golden-Image-Safe Dual-1GbE `bond0` (`end0 + end1`, `balance-alb`) & 4-Hart PLIC IRQ Isolation:** Persists MAC-free `NetworkManager` `bond0` profiles under `/usr/lib/NetworkManager/system-connections/` alongside a zero-MAC-on-disk `ExecStartPre` helper (`/usr/local/sbin/brakerbox-bond0-mac.sh`) injecting each board's permanent `end0` MAC into RAM-only `/run` (`dhcp-client-id=mac`). Pairing **`BBR` internal pacing on `pfifo_fast`**, `16 MiB` TCP buffers, `1024/1024` `st_gmac` rings, `rx-usecs=32 / tx-usecs=128 / tx-frames=16`, `GRO=on`, `RPS=0xe`, and `RFS=32768` cuts LAN RTT **`-28.9%`** (`0.142 → 0.101 ms`) and boosts 4-stream bidirectional aggregate throughput **`+21.6%`** (`1,527.0 → 1,856.9 Mbps`, **`0` retransmits IN/OUT**), while an `ExecStartPost` drop-in on `eic7700x-irq-affinity.service` guarantees `BlackVault`'s 4-hart IRQ map survives cold reboots with zero systemd cycles.
* **PostgreSQL 18.7 (`io_uring` + `6GB` `shared_buffers` + `wal_compression=lz4` + `io_combine_limit=256kB`):** Native `-O3 -march=rv64gc_zba_zbb` PGDG `18.7-1.pgdg+5` linked against `liburing.so.2` (`pg_test_timing = 313.06 ns/loop`). Because RockOS `6.6.88-win2030` reserves `6 GiB` MMZ (`25.4 GiB` usable Linux RAM) and lacks `CONFIG_HUGETLBFS`, **`shared_buffers = 6GB` + `huge_pages = off`** dramatically outperforms `8GB` on `Scale 1000` (`15 GB`) (`2,699.2` vs. `1,536.3` TPS RW = **`+75.7%`**, `16,153.6` vs. `9,913.4` TPS RO = **`+62.9%`**), while **`wal_compression = lz4`** beats `zstd` by **`+16.9%`** post-checkpoint OLTP TPS with `4.29×` WAL reduction.
* **Warning-Free NFS-Ganesha 5.9 Dual-Vault (`Minor_Versions = 0, 1` + `RPC_Ioq_ThrdMax = 64`):** Resolves RockOS Ganesha `5.9-5`'s broken NFSv4.2 `READ_PLUS` `EIO` defect server-side by advertising `Minor_Versions = 0, 1;` so standard `mount -t nfs4` negotiates clean `1 MiB` NFSv4.1 across both vaults. Unlike single-NVMe `BlackDrive` (`ThrdMax = 16`), multi-bay rotational USB3 RAID 10 requires **`RPC_Ioq_ThrdMax = 64`**, cutting `4K` sync write p99 **`-52.9%`** vs. `16` (`125.3 → 59.0 ms`), boosting `4K` warm read IOPS **`+44.8%`** (`WarmVault` `37,891 IOPS`) and **`+50.2%`** (`ColdVault` `38,479 IOPS`), and lifting `ColdVault` `1M` sequential write **`+34.7%`** (`32.9 → 44.3 MB/s`) under cgroup v2 yield (`MemoryHigh=4G`, `high=0` verified) with legacy `:111` (`rpcbind`) masked.
* **`PigeonCoop` (`eb7e1d0`) Least-Privilege CTD Hub:** Pure-Go (`CGO_ENABLED=0`, `GORISCV64=rva20u64`) embedded `mochi-mqtt` hub on `:1884` ingesting strictly as `ctd_ingestor` with `batch_size = 4000`, `flush_interval = 50ms`, `queue_size = 131072`, `max_conns = 24 / min_conns = 6`, and `GOMEMLIMIT=512MiB` — lifting `100.00%` zero-drop CTD ingestion **`+33.3%`** (`12,000 → 16,000 ev/s` at `27.3 MiB` RSS) and peak `COPY` commit rate to **`17,697 rows/s`**.
* **Race-Car Footprint & `20/20 [PASS]` Cold-Boot Verification:** Strips stock RockOS desktop from **`1,472 → 360` packages (`-75.5%`)** and **`6,314 MiB → 1,030 MiB` rootfs (`-83.7%`, `-5.28 GiB`)**, cold-boots with all 3 storage tiers + 8 external RAID drives in **`33.07 s`** (`systemctl is-system-running = running`, `881 MiB` quiescent RAM, `15` modules), achieves **`22/22 [SKIP]`** idempotency, passes **`20/20 [PASS]` Day-1 ORT**, and compresses to a fail-closed audited **`243 MiB`** `zstd -19` Golden Image (`[BRAKERRAK:AUDIT:OK]`).

*For the full bare-metal experimental methodology, controlled ablations, root-cause postmortems (`Ganesha 5.9 READ_PLUS EIO`, `CONFIG_HUGETLBFS=n` dTLB PMU proof, `rq_affinity` on `6.6.88` vs. `6.12.33`, Python GIL MQTT client bottleneck, and `eic7700x-irq-affinity` boot ordering), see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, 3-Tier Storage Topology & 4-Hart PLIC IRQ Map

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | SiFive HiFive Premier P550 (`ESWIN EIC7700X`) | SPI NOR `Firmware v1.5` / `OpenSBI v1.5` / `U-Boot 2024.01-gb53a75e3`, headless RockOS (`Debian trixie/sid`), `Linux 6.6.88-win2030`, dedicated STM32 BMC v2.7 |
| **CPU Complex** | 4× `SiFive P550` @ **`1.80 GHz`** (locked `performance`) | 13-stage, 3-Wide Out-of-Order, `rv64imafdch_zicsr_zifencei_zca_zcd_zba_zbb_sscofpmf`, single shared `4 MiB` L3 (`0-3`) |
| **System Memory** | `32 GiB` LPDDR5-6400 (`25.4 GiB` Linux + `6 GiB` DTB MMZ) | Stock DTB retained for upgrade safety; kernel lacks `CONFIG_HUGETLBFS`/`THP` → `shared_buffers = 6GB`, `huge_pages = off` |
| **OS / Root Storage** | `128 GB` Soldered HS400 eMMC (`mmcblk0`, GPT `p1` `/boot`, `p2` swap off, `p3` `/`) | `sched=none`, `rqa=1`, `ra=128 KiB`, `noatime,nodiratime,commit=60`; `systemd-gpt-auto-generator` masked (zero eMMC swap wear) |
| **Tier 0 (Hot NVMe)** | `2 TB WD_BLACK SN850X` (`nvme0n1`, `0000:01:00.0`, PCIe Gen3 ×4) | Native **`4Kn` (`4096B` LBA, `lbaf 1`)**, `vg_braker/lv_pgdata` (`85%VG` `1.55 TiB` XFS + `15%VG` reserve), `APST=0/PS0`, `none/rqa=1/ra=256 KiB`, `max_hw_sectors_kb=128` (`arm-smmu-v3` `strict`) |
| **Tier 1 (`WarmVault`)** | 4-Bay USB 3.2 Gen 1 JBOD (`4×12 TB` CMR 7200 RPM) | `xhci-hcd:usb1` (`50480000.dwc3`, `PLIC 85`, `5000M`), `22 TiB` usable Btrfs RAID 10 (`compress=zstd:1`, `mq-deadline`, `ra=1024 KiB`, `/mnt/warm_vault`, `ts_warm_vault`) |
| **Tier 2 (`ColdVault`)** | 4-Bay USB 3.2 Gen 1 JBOD (`4×6 TB` 5400 RPM) | `xhci-hcd:usb3` (`50490000.dwc3`, `PLIC 86`, `5000M`), `11 TiB` usable Btrfs RAID 10 (`compress=zstd:1`, `mq-deadline`, `ra=1024 KiB`, `/mnt/cold_vault`, `ts_cold_vault`) |
| **Primary Network (`bond0`)** | Dual Onboard 1GbE `st_gmac` (`end0` + `end1` → `bond0` `balance-alb`) | Permanent `end0` MAC injected into `/run` before NM start (`dhcp-client-id=mac`), `1024/1024` rings, `rx=32µs / tx=128µs / 16f`, `GRO=on`, `BBR`, `16 MiB` TCP, `RPS=0xe`, `RFS=32768` |
| **Telemetry & Cooling** | Dual `pvt` + `pac1934` + `ina226` + `mpq8785` + `eswin_fan_control` + `nvme` | Post-trim idle `39.2/39.5 °C`, `9.94 W` (`pwm1=60%` `3,749 RPM`), `26–27 °C` NVMe; Triple-Play peak `43.14 °C` / `12.19 W` (`0` throttles) |

### 4-Hart PLIC IRQ Isolation Map (100.0% Verified Under Triple-Play Contention)
| SiFive P550 Hart | Dedicated Subsystem Role | Live Triple-Play Verification (`45 s` Duplex Soak) |
| :--- | :--- | :--- |
| **`CPU 0`** | **Tier 0 NVMe PCI-MSI (`nvme0q0..q4`)** | **`100,082` NVMe IRQs strictly on `CPU 0`** (`0` on CPUs 1–3; `0` NIC, `0` USB, `0` eMMC, `0` I2C/Fan/PVT collisions) |
| **`CPU 1`** | **Tier 1 `WarmVault` (`xhci-hcd:usb1`) + HS400 eMMC (`mmc0`) + I2C/Fan/PVT** | **`56,713` `xhci-hcd:usb1` IRQs** + `1,794` `mmc0` + `795` `i2c` + `481` `fan_control` + `182` `pvt` (`0` NVMe/NIC collisions) |
| **`CPU 2`** | **`end0` (`bond0` Slave 0) + `RPS` Pool** | **`861,856` `end0` IRQs** isolated on `CPU 2` (`RPS = 0xe` across `CPUs 1–3`) |
| **`CPU 3`** | **`end1` (`bond0` Slave 1) + Tier 2 `ColdVault` (`xhci-hcd:usb3`) + `RPS` Pool** | **`20,678` `end1` IRQs** + `xhci-hcd:usb3` (`IRQ 95`) isolated on `CPU 3` (`0` NVMe collisions) |

> **SMMU Stability Boundary (`arm-smmu-v3` `strict` mode):** ESWIN's PCIe root port (`54000000.pcie`, `max_hw_sectors_kb=128`) operates behind `arm-smmu-v3` `strict` TLB invalidation on both Ubuntu `6.12` and RockOS `6.6.88`. Keep synthetic `fio` `O_DIRECT` tests at `numjobs <= 2` (`128K` at `QD=8×1`); all production PostgreSQL 18.7 `io_uring`, dual-vault NFS-Ganesha, and Triple-Play workloads are rock-solid.

---

## 3. Eight-Layer `BrakerBox-P550:BlackVault` Tuning Stack

All eight layers are compiled into [brakerbox-p550-blackvault.sh](../../../../../src/deeptune/brakerbox-p550-blackvault.sh):

1. **Kernel Modules, Race-Car Blacklist & VM / `BBR` Sysctls:** Auto-loads `bonding`, `tcp_bbr`, `xfs`, `btrfs`, `dm_mod`, blacklists `eic7700_npu`, `eic7700_dsp`, `pvrsrvkm`, `fusb303b` (`install /bin/false`), ALSA, BT, and WiFi (preserving `sd_mod`/`usb_storage`/`uas`), scrubs dead `90-rvdk-pg18-hugepages.conf` when `nr_hugepages` is absent, and converges `/etc/sysctl.d/96-brakerbox-p550-blackvault.conf` (`64M/256M` dirty bytes, `swappiness=1`, `vfs_cache_pressure=50`, `min_free_kbytes=131072`, `bbr` on `pfifo_fast`, `16 MiB` TCP buffers, `netdev_max_backlog=16384`, `somaxconn=4096`, `tcp_slow_start_after_idle=0`, `rps_sock_flow_entries=32768`).
2. **Golden-Image-Safe Dual-1GbE `bond0` (`balance-alb`):** Installs MAC-free profiles in `/usr/lib/NetworkManager/system-connections/90-brakerbox-bond0{,-end0,-end1}.nmconnection` paired with `/usr/local/sbin/brakerbox-bond0-mac.sh` (`NetworkManager.service.d/90-brakerbox-bond0-mac.conf` `ExecStartPre`) injecting each board's permanent `end0` MAC into RAM-only `/run` (`dhcp-client-id=mac`), plus a `15 s` `NetworkManager-wait-online` cap.
3. **PostgreSQL 18.7 `io_uring` + `6GB` + `lz4` + VIP QoS:** `/etc/postgresql/18/main/conf.d/99-z-brakerbox-p550-blackvault.conf` (`shared_buffers = 6GB` on `>= 20 GiB` usable RAM / `4GB` on `16 GB` boards, `huge_pages = off`, `effective_cache_size = 18GB`, `work_mem = 64MB`, `maintenance_work_mem = 2GB`, `io_method = io_uring`, `io_max_concurrency = 128`, `effective_io_concurrency = 200`, `io_combine_limit = 256kB`, `io_max_combine_limit = 512kB`, `wal_compression = lz4`, `max_connections = 250`, `max_worker_processes = 12`, `max_parallel_workers = 4`, `max_parallel_workers_per_gather = 3`, `track_io_timing = on`, `jit = off`) + VIP cgroup v2 QoS (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`).
4. **3-Tier Storage Udev, SN850X `APST=0/PS0` & Dynamic Btrfs `zstd:1`:** `/etc/udev/rules.d/61-brakerbox-p550-blackvault-storage.rules` (`nvme*n*`: `none/rqa=1/add_random=0/ra=256`; `mmcblk*`: `none/rqa=1/add_random=0/ra=128`; rotational `sd*`: `mq-deadline/add_random=0/ra=1024`, ordering `add_random` strictly before `read_ahead_kb`), SN850X `APST=0/PS0`, eMMC `/` & `/boot` `noatime,nodiratime,commit=60` (handling RockOS `fstype=auto`), dynamic `compress=zstd:1,noatime,nodiratime` remount across all mounted Btrfs RAID vaults, and `64M` journald cap.
5. **Warning-Free NFS-Ganesha 5.9 Dual-Vault (`Minor_Versions = 0, 1`, `RPC_Ioq_ThrdMax = 64`):** Dynamically parses `EXPORT` blocks from `/etc/ganesha/ganesha.conf` into `/etc/ganesha/ganesha-blackvault.conf`, fixes Ganesha 5.9's Linux `6.6+` `READ_PLUS` `EIO` defect via `Minor_Versions = 0, 1;`, sets `RPC_Ioq_ThrdMax = 64`, `NParts = 17`, `1 MiB` I/O, runs under cgroup v2 yield (`CPUWeight=30`, `IOWeight=25`, `Nice=5`, `MemoryHigh=4G`), and masks legacy `rpcbind` / `nfs-ganesha-lock` (`:111` closed).
6. **`PigeonCoop` (`eb7e1d0`) Batching & QoS:** Tunes `batch_size = 4000`, `flush_interval = "50ms"`, `queue_size = 131072`, `max_conns = 24`, `min_conns = 6`, `gpu = false`, `npu = false`, sets `GOMEMLIMIT=512MiB` + `MemoryHigh=512M` (`CPUWeight=100`, `IOWeight=100`), and disables redundant `pigeoneer.service`.
7. **Race-Car Footprint & Systemd Hygiene:** Installs `/etc/dpkg/dpkg.cfg.d/01-blackvault-nodoc`, pins core DataBroker/Storage Hub packages, purges desktop/GPU/NPU/QEMU/build/dev bloat, strips docs/man/non-EN locales and unused GPU/NPU/WiFi firmware, masks background timers/services, and masks `systemd-gpt-auto-generator` (zero eMMC swap wear and zero failed swap units on fresh Golden Image boots).
8. **Boot-Persistent Runtime Tune Service (`brakerbox-p550-blackvault-tune.service`) + Cycle-Free RVDK IRQ Ordering:** Ordered `After=network-online.target local-fs.target` alongside an `ExecStartPost` drop-in on `eic7700x-irq-affinity.service` (`/etc/systemd/system/eic7700x-irq-affinity.service.d/95-brakerbox-p550-blackvault.conf`) guaranteeing `BlackVault`'s `1.80 GHz`, `pwm1=60%`, `fusb303b`/NPU/DSP/GPU suppression, NVMe `APST=0/PS0`, 3-tier queue sysfs, dual-xHCI 4-hart PLIC IRQ map, and `st_gmac` `bond0` (`1024/1024`, `32/128/16`, `GRO=on`, `RPS=0xe`, `RFS=32768`) always win cleanly on cold boot.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-27` Characterization Log)

> **Testbed & Methodology Note:** All local storage and PostgreSQL 18.7 cold-cache ablations executed directly on bare-metal `SiFive HiFive Premier P550` (`ESWIN EIC7700X`, `4× P550 @ 1.80 GHz`, RockOS `Linux 6.6.88-win2030`, `32 GiB` LPDDR5 [`25.4 GiB` Linux], `128 GB` HS400 eMMC, PCIe Gen3 ×4 `2 TB WD_BLACK SN850X` native `4Kn` XFS, `WarmVault` `4×12 TB` CMR Btrfs RAID 10 on `xhci-hcd:usb1`, `ColdVault` `4×6 TB` Btrfs RAID 10 on `xhci-hcd:usb3`). All remote network (`iperf3`), OLTP (`pgbench`), NFSv4.1 (`fio` + metadata), `PigeonCoop` pure-Go MQTT firehose, and simultaneous Triple-Play workloads were driven over a switched LAN from an external RISC-V `Milk-V Titan` load generator (`UltraRISC UR-DP1000`, 8 harts @ `2.0 GHz`, `64 GiB` DDR4 ECC). All 54 cold-cache PG showdown passes (`N = 3`, `seed = 20261227`) and 1 Hz Triple-Play telemetry logs were aggregated via PyArrow.

### A. 3-Tier Storage Benchmarks (`4Kn` XFS NVMe + Dual-xHCI Btrfs RAID 10 + HS400 eMMC)
* **Tier 0 `4Kn` XFS NVMe (`/mnt/nvme_pgdata`, `2 TB SN850X`, `APST=0/PS0`, `none/rqa=1/ra=256K`):**
  * `1M` Pre-write (`io_uring 16×2`): **`2,417.9 MiB/s`** | `128K` Seq Read (`8×1`): **`1,097.4 MiB/s` (`p99 831.5 µs`)** | `128K` Seq Write (`8×1`): **`886.4 MiB/s`**
  * `4K` Rand Read (`io_uring 32×2`): **`394.9 MiB/s` (`101,083 IOPS`, `p99 1,056.8 µs`, `+36.8%` vs. legacy `1.4 GHz` Ubuntu `BlackVault`)** | `4K` Rand Read (`psync 1×2`): `110.1 MiB/s` (`28,190 IOPS`, `p99 81.4 µs`)
  * `4K` Rand Write (`io_uring 32×2`): **`260.2 MiB/s` (`66,616 IOPS`, `p99 1,253.4 µs`)** | `8K` Rand Read (`io_uring 32×2`, `APST=0`): **`606.3 MiB/s` (`77,593 IOPS`, `p99 831.5 µs`, `+10.7%` over stock APST)** | `8K` Rand Write: `440.9 MiB/s` (`56,433 IOPS`) | `8K 70/30`: `363.4 / 156.2 MiB/s` (`66.5k IOPS`)
* **Tier 1 (`WarmVault`) & Tier 2 (`ColdVault`) Dual-xHCI USB 3.2 Btrfs RAID 10:**
  * Independent xHCI controllers verified via `/proc/interrupts`: `WarmVault` → `xhci-hcd:usb1` (`IRQ 94`), `ColdVault` → `xhci-hcd:usb3` (`IRQ 95`).
  * Simultaneous `1M` `O_DIRECT` Read: `94.0` (`WarmVault`) + `63.2` (`ColdVault`) = **`157.2 MiB/s`** vs. `96.6 + 64.2 = 160.8 MiB/s` solo (**`97.8%` linear scaling**).
  * Btrfs `compress=zstd:3` → **`compress=zstd:1`** (`1 GiB` 50%-comp write + `end_fsync=1`, `64M/256M` dirty cap, `ra=1024K`): write sys CPU plunged **`4.48×`** on `WarmVault` (`47.9% → 10.7%`) and **`4.40×`** on `ColdVault` (`27.7% → 6.3%`); cold buffered sequential reads reached **`152.8 MiB/s`** (`WarmVault`) and **`100.0 MiB/s`** (`ColdVault`).
* **OS HS400 eMMC (`mmcblk0p3`, `/var/tmp`):** `mq-deadline` vs. **`none/rqa=1/ra=128K`** cut `4K` RandRead p99 **`-68.6%`** (`5,603.3 → 1,761.3 µs`, `9,762 IOPS`) and mixed `4K 70/30` write p99 **`-69.2%`** (`12.91 → 3.98 ms`, read p99 `6.00 → 3.95 ms`).

### B. Dual-1GbE `bond0` (`end0 + end1`, `balance-alb`) + 4-Hart PLIC Ablation
| Profile (`Milk-V Titan` → `bond0`) | Ping RTT (`min / avg / max / mdev`) | 1-Stream `IN / OUT` | 4-Stream Bidir (`IN / OUT / AGG`) | Bidir Retrans (`IN / OUT`) | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- |
| Stock `bond0` (`cubic`, `512`, `204/1000/25`, `CPU0` pileup, `RPS=0`) | `0.135 / 0.142 / 0.200 / 0.010 ms` | `940.92 / 941.42 Mbps` | `835.08 / 691.89 / 1,526.98 Mbps` | `10,809 / 0` | Baseline (`CPU0` bottleneck) |
| `N1` (`bbr`, `1024`, `32/128/16`, `RPS=0`, `16M`) | `0.092 / 0.106 / 0.321 / 0.032 ms` | `940.61 / 944.21 Mbps` | `835.16 / 660.31 / 1,495.47 Mbps` | `0 / 0` | Single-hart softirq ceiling |
| `N2` (`bbr`, `1024`, `32/128/16`, `RPS=0xc`, `RFS=32768`, `16M`) | `0.093 / 0.103 / 0.193 / 0.015 ms` | `934.51 / 944.73 Mbps` | `910.12 / 942.78 / 1,852.90 Mbps` | `0 / 0` | Strong, slightly higher L6 load |
| **`N3` Winner (`bbr`, `1024`, `32/128/16`, `RPS=0xe`, `RFS=32768`, `16M`)** | **`0.093 / 0.101 / 0.159 / 0.010 ms`** | **`933.26 / 943.79 Mbps`** (`0/0`) | **`913.69 / 943.20 / 1,856.89 Mbps`** | **`0 / 0`** | **Selected (`-28.9%` RTT, `+21.6%` agg, `+36.3%` egress, #1 Triple-Play PG TPS)** |
| `N4` (`bbr`, `1024`, `100/128/16`, `RPS=0xc`, `RFS=32768`, `16M`) | `0.109 / 0.115 / 0.206 / 0.013 ms` | `941.01 / 944.20 Mbps` | `903.51 / 943.00 / 1,846.52 Mbps` | `0 / 1` | Higher RTT from `rx=100µs` |
| `N5` (`bbr`, `1024`, `100/128/16`, `RPS=0xe`, `RFS=32768`, `16M`) | `0.110 / 0.117 / 0.201 / 0.013 ms` | `940.96 / 943.58 Mbps` | `906.05 / 942.89 / 1,848.94 Mbps` | `0 / 0` | Higher RTT from `rx=100µs` |

### C. PostgreSQL 18.7 Ablations, Remote OLTP, Tablespace Tiering & 54-Pass Showdown
* **Timer Precision (`pg_test_timing -d 3`):** **`313.06 ns/loop`** (`99.99% < 2 µs`).
* **Post-Checkpoint `wal_compression` (`Scale 100`, `c=16`, `30 s`):** `zstd` `2,447.0 TPS (6.539 ms, 89.5 MiB WAL)` | **`lz4` Winner: `2,861.3 TPS (5.592 ms, +16.9% vs. zstd, 99.4% of off)`, `144.0 MiB` WAL (`4.29×` reduction vs. `off`'s `618.3 MiB`)** | `off` `2,879.4 TPS (618.3 MiB WAL)`.
* **`shared_buffers` on `25.4 GiB` RockOS RAM (`Scale 1000` `~15 GB`, `c=16`, `huge_pages=off`):** **`6GB` Winner: `2,699.2 TPS RW (5.928 ms) / 16,153.6 TPS RO (0.990 ms)`** vs. `8GB` (`1,536.3 RW / 9,913.4 RO` — **`+75.7%` RW / `+62.9%` RO** advantage by eliminating double-buffering & 4K PTE thrash!).
* **Remote OLTP Sweeps (`pgbench -M prepared` from `Milk-V Titan`):**
  * Stock `Scale 100` (`128MB / worker / off`, init `45.39 s`): Peak RW `2,579.5 TPS` (`c=16`), Peak RO `16,861.1 TPS` (`c=8`).
  * **Tuned `Scale 100` (`6GB / io_uring / lz4 / 12w`):** `c=1`: `470.1 / 3,236.7` | `c=4`: `1,683.5 / 13,304.2` | `c=8`: `2,631.0 /` **`22,606.0 TPS RO (0.354 ms, +34.7% vs. legacy Ubuntu)`** | `c=16`: **`3,008.8 TPS RW (5.318 ms, +41.0% vs. legacy Ubuntu)`** `/ 19,592.5` | `c=32`: `2,692.3 / 20,506.5` | `c=64`: `2,218.8 / 16,517.8`.
  * **Tuned `Scale 1000` (`~15 GB`, init `417.09 s`):** `c=8`: `2,372.6 / 15,043.6` | **`c=16`: `2,699.2 TPS RW (5.928 ms, +74.1% vs. legacy Ubuntu) / 16,153.6 TPS RO (0.990 ms, +60.5% vs. legacy Ubuntu)`** | `c=32`: `2,200.1 / 13,369.2` | `c=64`: `2,160.5 / 11,998.0`.
* **Tablespace Tiering Proof (`5M` rows, `953 MB`):** `pg_default` (Tier 0 `4Kn` NVMe): `66.81 s` insert+ckpt / **`4,823.5 ms`** cold parallel scan vs. `ts_warm_vault` (Tier 1 `WarmVault` RAID 10 `zstd:1`): `77.54 s` insert+ckpt / **`7,324.6 ms`** cold scan (**`1.79×`** faster than legacy `1.4 GHz` Ubuntu `BlackVault`).
* **Canonical 50M-Row (`11 GB`) Seed:** `340 s` insert (`147.1k rows/s`) + `93 s` B-Tree (`537.6k keys/s`) + `73 s` `VACUUM FREEZE + CHECKPOINT` = **`8m 36s` (`516 s`)**.
* **`io_combine_limit` Cold-Cache Ablation (`io_uring, eic=32`):** `64kB` (`39.80 s / 18.69 s`), `128kB` (`39.87 s / 18.75 s`), **`256kB` Winner (`39.00 s / 18.66 s`)**, `512kB` (`38.83 s / 18.68 s`).

#### 54-Pass `N = 3` Cold-Cache `io_method` + `O_DIRECT` Showdown (`seed = 20261227`, PyArrow P50)
| Method & `eic` | Bitmap Heap Scan (`991.5k` blks) P50 (`σ`) | Bitmap `MiB/s` / `IPC` / `ctx` / `L1d` / `LLC` / `dTLB` | Parallel Seq Scan (`1.35M` blks) P50 (`σ`) | Seq `MiB/s` / `IPC` / `ctx` / `L1d` / `LLC` / `dTLB` |
| :--- | :--- | :--- | :--- | :--- |
| `sync eic=0` | `47,167.89 ms` (`314.6`) | `178.1` / `0.73` / `421.5k` / `4.43B` / `47.3M` / `161.9M` | `31,440.47 ms` (`158.6`) | `333.2` / `0.80` / `14.6k` / `5.35B` / `91.5M` / `709.4M` |
| `sync eic=16` | `42,988.91 ms` (`45.0`) | `180.5` / `0.71` / `17.0k` / `4.50B` / `50.3M` / `194.3M` | `33,031.56 ms` (`76.4`) | `317.2` / `0.76` / `16.1k` / `5.43B` / `96.5M` / `696.3M` |
| `sync eic=32` | `43,352.68 ms` (`67.5`) | `179.0` / `0.71` / `17.3k` / `4.53B` / `54.7M` / `199.0M` | `33,402.99 ms` (`96.6`) | `313.7` / `0.75` / `15.8k` / `5.46B` / `115.9M` / `796.7M` |
| `worker eic=32` | **`17,889.25 ms`** (`18.6`) | **`434.3`** / `0.68` / `560.4k` / `4.76B` / `82.7M` / `226.9M` | `35,608.03 ms` (`324.2`) | `294.5` / `0.74` / `92.2k` / `5.44B` / `104.6M` / `822.7M` |
| **`io_uring eic=32` (Buffered)** | **`19,273.59 ms`** (`966.7`) | **`404.6` (`2.25×` vs sync, `1.37×` vs legacy Ubuntu)** / `0.64` / `616.7k` / `4.94B` / **`47.2M` (`-42.9%` LLC vs worker)** / `224.1M` | `39,062.45 ms` (`789.2`) | `268.6` / `0.68` / `92.5k` / `5.45B` / `87.6M` / `844.3M` |
| **`io_uring + O_DIRECT eic=16`** | `47,394.98 ms` (`96.5`) | `162.6` / `0.58` / `18.3k` / **`2.78B` (`-44.1%` L1d)** / `47.6M` / `186.0M` | **`30,627.69 ms`** (`169.8`) | **`341.9` (#1, `-14.5%` vs legacy Ubuntu)** / `0.77` / **`10.7k`** / **`2.88B` (`-47.2%` L1d)** / `94.9M` / `717.9M` |
| `io_uring + O_DIRECT eic=32` | `47,752.35 ms` (`190.2`) | `161.4` / `0.58` / `18.5k` / `2.79B` / `49.0M` / `190.8M` | `30,698.91 ms` (`149.3`) | `341.2` / `0.77` / `10.5k` / `2.79B` / `76.8M` / `801.4M` |

### D. Dual-Vault NFS-Ganesha 5.9, `PigeonCoop` Firehose & Triple-Play Contention
* **NFS-Ganesha 5.9 (`Milk-V Titan`, `NFSv4.1 nconnect=4`, `1 MiB` I/O, `Minor_Versions = 0, 1;`, `RPC_Ioq_ThrdMax = 64`, `MemoryHigh = 4G`, `high = 0`):**
  * **`WarmVault` (`4×12 TB` CMR):** `1M W` `50.8 →` **`54.0 MB/s` (`p99 513.8 → 467.7 ms`)** | `1M R` **`117.2 MB/s`** (`99.3%` 1GbE) | `4K` Warm RR `26,169 →` **`37,891 IOPS (+44.8%, p99 12.4 ms)`** | `4K` Sync W **`692 IOPS (p99 59.0 ms, -52.9% vs. thr=16)`** | `meta`: `213.8 create / 3,315.6 stat / 1,272.1 unlink`.
  * **`ColdVault` (`4×6 TB`):** `1M W` `32.9 →` **`44.3 MB/s (+34.7%)`** | `1M R` **`117.3 MB/s`** | `4K` Warm RR `25,613 →` **`38,479 IOPS (+50.2%, p99 11.7 ms)`** | `4K` Sync W `591 IOPS` | `meta`: `187.6 create / 3,331.1 stat / 1,298.4 unlink` (`:111` closed).
* **`PigeonCoop` (`eb7e1d0`, pure-Go `mqtt_firehose`, `16` authenticated clients from `Milk-V Titan`, `15 s`/tier):**
  * Baseline (`conns=16/2, q=16384, batch=250, flush=100ms`): `100.00%` zero-drop ceiling `12,000 ev/s` (`180,000/180,000`, `20.6 MiB` RSS); dropped `7,482` events at `16k` (`96.88%`, `15,499 rows/s`).
  * **Tuned (`conns=24/6, q=131072, batch=4000, flush=50ms, GOMEMLIMIT=512MiB`):** **`100.00%` Zero-Drop Ceiling `16,000 ev/s` (`240,000/240,000`, `27.3 MiB` RSS — `+33.3%`)**; **Peak Sustained Commit Rate `17,697.2 rows/s`** (`265,475/299,986` at `20k` load, `29.0 MiB` RSS).
* **Triple-Play Simultaneous Contention (`Scale 1000` `~15 GB` PG `c=16` RW + `NFSv4.1 nconnect=4` + `4,000 ev/s` `PigeonCoop`, `pwm1 = 60%`):**
  * **45 s Duplex (`WarmVault` 50/50 R/W, `RPS = 0xe` Winner):** **`745.12` PG TPS (`21.45 ms`, `+17.0%` over single-NVMe `P550:BlackDrive`!)** + **`64.1 MiB/s` (`67.2 MB/s`) duplex NFS** (`31.1 R / 33.0 W MiB/s`) + **`180,000/180,000` (`100.00%`) `PigeonCoop`**, `0` NIC drops, `0` Ganesha `MemoryHigh`, `100.0%` 4-hart PLIC IRQ isolation, `PVT0/1 max 42.69 °C`, `INA226 11.85 avg / 12.12 W peak`, **`0` throttles**.
  * **30 s Simultaneous Dual-Vault Egress (`WarmVault` + `ColdVault` 1M R):** **`294.64` PG TPS** + **`55.7 + 55.6 = 111.3 MiB/s` (`116.7 MB/s`, `99.4%` 1GbE balanced 50/50 across both vaults)** + **`120,000/120,000` (`100.00%`) `PigeonCoop`**, `0` NIC drops, `0` Ganesha `MemoryHigh`, `PVT0 max 43.14 °C`, `INA226 11.44 avg / 12.00 W peak`, **`0` throttles**.

### E. Race-Car Trim, Cold Boot, `20/20 [PASS]` Day-1 ORT & Golden Image Summary
* **Race-Car Footprint:** `1,472 → 360` installed packages (`-75.5%`), `6,314 MiB → 1,030 MiB` rootfs (`-83.7%`, `-5,284 MiB`), `15` loaded kernel modules (`pvrsrvkm`, `fusb303b`, `eic7700_npu`, `eic7700_dsp` unloaded), idle `INA226` reduced to **`9.94 W`** even at `pwm1 = 60%`, `881 MiB` post-reboot quiescent RAM used (`25,100 MiB` available), and `0%` post-trim parity regression (`2,388.6` `S1000` RW TPS, `117 MB/s` NFS read, `240,000/240,000` `PigeonCoop` at `16k ev/s`).
* **Cold Boot & Day-1 ORT:** **`33.072 s`** full cold boot (`13.443 s` kernel + `19.629 s` userspace; `multi-user.target` in `15.301 s` with all 3 tiers & 8 USB3 RAID drives auto-mounted), **`systemctl is-system-running = running`** (`0` failed units), **`22/22 [SKIP]`** standalone & zero-oscillation RVDK Pass-2 convergence, and **`20/20 [PASS]` Day-1 ORT** (`ORT-09_KERNEL_BUS_HEALTH = 0`, `0` Btrfs device errors on both vaults).
* **Golden Appliance Image:** `drewvlabs-brakerbox-p550-blackvault-rockos-trixie-riscv64.img.zst` — **`243 MiB`** measured Race-Car `zstd -19 -T0` footprint (`9,415 MiB` raw, `2.59%` compression ratio, `[BRAKERRAK:AUDIT:OK]`; `media.json` SHA-256 unpinned pending recapture under refactored `blackvault` unit names).

---

## 5. Installation & Deployment

### Option A — Flash the Pre-Built Race-Car Golden Image (U-Boot Recovery USB → Onboard eMMC)
```bash
# 1. Stage the verified .img.zst onto an ext4 U-Boot recovery USB stick
brakerrak flash p550-blackvault usb <disk> --from-staging

# 2. Halt U-Boot autoboot on serial console (115200 8N1) and write to onboard HS400 eMMC (mmc 0)
=> usb reset
=> ls usb 0
=> es_fs write usb 0 drewvlabs-brakerbox-p550-blackvault-rockos-trixie-riscv64.img mmc 0
=> reset

# 3. SSH in as default user 'braker' (password: raktime! -> change immediately with passwd),
#    activate Tier 0 PCIe NVMe + external RAID vaults, and converge BlackVault:
sudo brakerrak init-payload
sudo brakerrak --role brakerbox --tune blackvault
sudo brakerrak deeptune --role brakerbox --tune blackvault status
sudo brakerrak ort --stage day1-post-forge
```

### Option B — Converge an Existing RockOS HiFive Premier P550 + Dual-RAID Node from Scratch
```bash
# Full BrakerBox-P550:BlackVault convergence (4Kn NVMe + Dual Btrfs RAID 10 + PG 18.7 + Ganesha 5.9 + bond0 + Race-Car trim)
sudo brakerrak --role brakerbox --tune blackvault --nvme-dev /dev/nvme0n1 --with-raid --subnet 192.0.2.0/24

# Verify Pass-2 idempotency and live tuning telemetry
sudo brakerrak deeptune --role brakerbox --tune blackvault
sudo brakerrak deeptune --role brakerbox --tune blackvault status

# Cold reboot & validate 20/20 Day-1 Operational Readiness Test (ORT)
sudo systemctl reboot
sudo brakerrak ort --stage day1-post-forge
```

---

### Reference `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-P550:BlackVault Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-p550"
TARGET_ARCH="riscv64"
TARGET_BOARD="eswin-eic7700x"
TARGET_TAG="p550"
RVDK_TUNE_PROFILE="data"
BRAKERRAK_EDITION="blackvault"
STORAGE_MEDIA="nvme"
NVME_DEV="/dev/nvme0n1"
WITH_RAID="true"
RAID_ARRAYS_JSON='[{"name":"WarmVault","id":"warmvault","type":"warm","label":"WARM_VAULT","mount":"/mnt/warm_vault","disks":4,"min_bytes":11000000000000,"max_bytes":13000000000000,"tablespace":"ts_warm_vault","nfs_fsid":10},{"name":"ColdVault","id":"coldvault","type":"cold","label":"COLD_VAULT","mount":"/mnt/cold_vault","disks":4,"min_bytes":5500000000000,"max_bytes":6500000000000,"tablespace":"ts_cold_vault","nfs_fsid":20}]'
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
