<div align="center">

# BrakerBox-P550:Slonik18

*Hyper-Tuned Unlocked 1.80 GHz RockOS Pure PostgreSQL 18.7 `io_uring` Race-Car Edge Database Build for SiFive HiFive Premier P550 (`ESWIN EIC7700X`) + 1TB WD_BLACK SN850X (`4Kn` Single-LV XFS) + Dual-1GbE `bond0`*

<img src="../../../../assets/brakerbox-p550-ai-styled.jpg" alt="BrakerBox-P550" width="600"/>

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-P550:Slonik18`** as a bare-metal, unlocked **`1.80 GHz`** (`+28.6%` over Ubuntu's `1.40 GHz` floor), sub-`810 MiB` "Race Car" pure-PostgreSQL 18.7 `io_uring` edge database appliance built around the **[SiFive HiFive Premier P550](https://www.sifive.com/boards/hifive-premier-p550)** (`ESWIN EIC7700X`, 4× 3-Wide Out-of-Order `SiFive P550` harts @ `1.80 GHz`, `32 GiB` LPDDR5 split into `25.4 GiB` Linux RAM + `6 GiB` DTB-reserved MMZ pool) running **RockOS** (`Debian trixie/sid`, `Linux 6.6.88-win2030`) off soldered **128 GB HS400 eMMC (`mmcblk0`)** paired with a dedicated PCIe Gen3 ×4 native **`4Kn` (`4096`-byte) Single-LV XFS `1 TB WD_BLACK SN850X`** (`vg_braker/lv_pgdata`, `85%VG = 791.78 GiB` + `15%VG = 139.73 GiB` elastic reserve) and bonded dual-1GbE **`bond0` (`end0 + end1`, `balance-alb`)**.

Within the `BrakerRak` Build Editions taxonomy, **`Slonik18`** (invoked via `sudo brakerrak --role brakerbox --tune slonik18`) strips out NFS-Ganesha, `rpcbind`, Mosquitto, `PigeonCoop`, `Btrfs` (hard-blocked via `install btrfs /bin/false`), ESWIN NPU/DSP SDK, PowerVR GPU, `fusb303b`, wireless/BT/audio stacks, and build toolchains — dedicating **100% of the 4 OoO P550 harts, `25.4 GiB` LPDDR5, 4-hart PLIC IRQ lanes, dual-1GbE `st_gmac` NIC budget, and `4Kn` NVMe `io_uring` bandwidth exclusively to PostgreSQL 18.7 mixed OLTP + parallel `COPY` ETL + parallel OLAP data pipelines**.

Every hardware, kernel, network, storage, database, and Race-Car trim layer is compiled and verified idempotently (`17/17 [SKIP]` standalone; zero Pass-2 drift) in [brakerbox-p550-slonik18.sh](../../../../../src/deeptune/brakerbox-p550-slonik18.sh), establishing **four empirically proven architectural divergences** from multi-service `BrakerBox-P550:BlackDrive`:
* **Dedicated Pure-PG `shared_buffers = 8GB` (vs. `6GB` on `BlackDrive`):** Reclaiming `~4.5 GiB` previously reserved for NFS-Ganesha (`MemoryHigh=4G`) and `PigeonCoop` (`512 MiB`) lets `8 GiB` `shared_buffers` + a `15 GiB` warm working set fit cleanly inside `25.4 GiB` RockOS RAM without `CONFIG_HUGETLBFS`, winning **#1 across the entire `6–14 GB` sweep** (**`+6.7%` RW vs. `6GB`**, **`+9.2%` vs. `10GB`**, **`+22.4%` vs. `14GB`**) and lifting remote `Scale 1000` (`~15 GB`) `c=16` throughput **`+22.2%` RO (`17,055.6 TPS`) / `+7.6%` RW (`2,652.5 TPS`)** over `BlackDrive`.
* **SMMU-Safe `effective_io_concurrency = 32` & `maintenance_io_concurrency = 32` (vs. `200` on `BlackDrive`):** Our 78-pass `N = 3` cold-cache `io_method` showdown uncovered a sharp `arm-smmu-v3` `strict`-mode Bitmap Heap Scan cliff above `eic = 32`: **`io_uring eic = 32`** wins **#1 overall at `18,387.8 ms` (`416.1 MiB/s`, `3.03×` vs. `sync(0)`, `2.41×` vs. `sync(32)`, `-27.4%` LLC misses vs. `worker`)**, whereas `eic = 64` regresses **`+19.1%`** (`21,892.5 ms`) and RVDK's default `eic = 200` regresses **`+25.1%`** (`26,267.1 ms` vs. `20,998.2 ms` direct A/B).
* **Asymmetric Pure-SQL `st_gmac` Coalescing (`rx=25µs [24µs HW floor]`, `tx=1000µs/32f`, `RPS=0`, `RFS=0`, `busy_poll=0`, `GRO=on`):** Unlike multi-service `BlackDrive` (`RPS=0xc`, `tx=128µs/16f`), pure PostgreSQL `libpq` exchanges are request/response RTT-sensitive and burst-TX-friendly. Probing the `st_gmac` RIWT hardware floor (`25 → 24 µs`), batching TX completions (`1000 µs / 32 frames`), and disabling `RPS`/`RFS` eliminates cross-hart SBI IPI storms on `bond0` — cutting LAN RTT **`-32.6%` (`0.093 ms`)**, lifting `c=1` RO **`+16.6%`** (`3,703.0 TPS`, `0.270 ms`), `c=16` RW **`+13.8%`** (`2,930.4 TPS`), and `COPY` **`+19.8%`** vs. `RPS=0xc` (reaching **`216,655 rows/s` [`41.94 MiB/s`]** across 4-stream parallel `LOGGED COPY` over LAN).
* **Pure-XFS Writeback (`128M/512M`), HTAP Hart Reservation (`gather = 2`), `lz4` WAL & `2.18×` Faster Vacuum:** Removing Btrfs lets dirty writeback widen to **`128 MiB / 512 MiB`** (`+1.8%` under live forced checkpoints, `12 ms` sync) paired with aggressive `bgwriter` (`20ms / 800 / 6.0`), `1MB` `checkpoint/bgwriter_flush_after`, `backend_flush_after = 0`, `wal_compression = lz4` (`+13.5%` post-checkpoint TPS vs. `zstd`, `5.64×` WAL reduction), `vacuum_buffer_usage_limit = 64MB` (**`2.18×`** faster VACUUM read rate), and **`max_parallel_workers_per_gather = 2`** (reserving 1 OoO hart during 3-stream simultaneous HTAP for **`+17.6%` OLTP TPS**, **`-14.6%` latency jitter**, and **`+8.6%` ETL** at `99.9%` standalone Seq Scan parity).
* **Race-Car Pure-PG Footprint & `194 MiB` Golden Image:** Strips RockOS from **`524 → 317` packages (`-39.5%`)** and **`2,386 MiB → 804 MiB` clean rootfs (`-66.3%`, `132 MiB` leaner than `BlackDrive`)**, runs **`10` loaded kernel modules** and **`12` systemd services** with strictly **`:22` & `:5432`** open, cold-boots in **`24.87 s`** (`systemctl is-system-running = running`, `0` failed units), passes **`11/11 [PASS]` Day-1 ORT (`ORT-06 = 0`)**, and compresses to a hygiene-audited **`194 MiB`** `zstd -19` Golden Image (`5.6×` smaller than legacy Ubuntu 24.04 `P550:BlackDrive`).

*For the full bare-metal experimental methodology, factorial NIC and PG 18.7 ablation matrices, 78-pass PyArrow showdown, 3-stream HTAP soak, and root-cause postmortems, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe / Dual-1GbE Topology & 4-Hart PLIC IRQ Map

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | SiFive HiFive Premier P550 (`ESWIN EIC7700X`) | SPI NOR OpenSBI + U-Boot, headless RockOS (`Debian trixie/sid`), `Linux 6.6.88-win2030` (`SMP`, `Sv48`), dedicated STM32 BMC |
| **CPU Complex** | 4× `SiFive P550` @ **`1.80 GHz`** (locked `performance`) | 13-stage, 3-Wide Out-of-Order, `rv64imafdch_zicsr_zifencei_zca_zcd_zba_zbb_sscofpmf`, single shared `4 MiB` L3 (`rqa=1` optimal) |
| **System Memory** | `32 GiB` LPDDR5-6400 (`25.4 GiB` Linux + `6 GiB` DTB MMZ) | Stock DTB retained for upgrade portability; kernel lacks `CONFIG_HUGETLBFS`/`THP` → **`shared_buffers = 8GB`**, `huge_pages = off` |
| **OS / Root Storage** | `128 GB` Soldered HS400 eMMC (`mmcblk0`, GPT `p1` `/boot`, `p2` swap, `p3` `/`) | `sched=none`, `rqa=1`, `ra=128 KiB`, `noatime,nodiratime,commit=60`; `804 MiB` clean rootfs; `systemd-gpt-auto-generator` masked |
| **Tier 0 Payload NVMe** | `1 TB WD_BLACK SN850X` (`nvme0n1`, `0000:01:00.0`, PCIe Gen3 ×4) | Native **`4Kn` (`4096 B` LBA, `lbaf 1`)**, `APST=0 / PS0`, `sched=none`, `rqa=1`, `ra=256 KiB`, `max_hw_sectors_kb=128` (`arm-smmu-v3` `strict`) |
| **Single-LV Storage (`vg_braker`)** | `931.51 GiB` VG (`4 MiB` PE alignment) | **`lv_pgdata` (`791.78 GiB`, `85%VG`, `4Kn` XFS `agcount=4`, `/mnt/nvme_pgdata`)** + **`139.73 GiB` (`15%VG`)** online elastic reserve |
| **PostgreSQL 18.7** | `PostgreSQL 18.7 (Debian 18.7-1.pgdg+5)` (`data_checksums = on`) | Native `-O3 -march=rv64gc_zba_zbb` linked to `liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`, `libicu72`; `pg_test_timing = 311.59 ns/loop` (`99.99% < 2 µs`) |
| **Primary Network (`bond0`)** | Dual Onboard 1GbE `st_gmac` (`end0` + `end1` → `bond0` `balance-alb`) | Permanent `end0` MAC injected in `/run` before NM start (`dhcp-client-id=mac`), `1024/1024` rings, **`rx=25µs (24µs HW) / tx=1000µs / 32f`**, `GRO=on`, `BBR`, `16 MiB` TCP, **`RPS=0`, `RFS=0`, `busy_poll=0`** |
| **Telemetry & Cooling** | `pvt` (SoC/DDR) + `ina226` (12V Board W) + `pac1934` (SoM/SoC/CPU W) + `nvme` + `eswin_fan_control` | Idle `35.5/36.2 °C`, `11.94 W`, `28 °C` NVMe, `pwm1=60%` (`4,195 RPM`); 60 s 3-stream HTAP peak `39.68 °C` / `13.94 W` (`0` throttles) |

### 4-Hart PLIC IRQ Isolation Map (100% Verified Across 78-Pass Showdown & Cold Reboot)
| SiFive P550 Hart | Dedicated Subsystem Role | Pinned IRQ / Affinity Verification |
| :--- | :--- | :--- |
| **`CPU 0`** | **NVMe PCI-MSI (`nvme0q0..q4`)** | **`38.3M` NVMe IRQs on `CPU 0`** across Phase 1 soak (`0` on CPUs 1–3; `0` post-reboot leaks) |
| **`CPU 1`** | **HS400 eMMC (`mmc0`) + I2C + Fan + PVT + USB3** | `mmc0` (`IRQ 102`), `51838000.i2c` (`IRQ 143`), `50b50000.fan_control` (`IRQ 154`), `pvt` (`IRQs 97–98`), `xhci-hcd:usb3`, `ttyS2` (`1–3`) |
| **`CPU 2`** | **`end0` (`bond0` Slave 0, `RPS=0`)** | `end0` (`IRQ 92`, `4.39M` IRQs isolated on `CPU 2`, `0` CRC errors, `0` cross-hart RPS IPIs) |
| **`CPU 3`** | **`end1` (`bond0` Slave 1, `RPS=0`) + USB1** | `end1` (`IRQ 93`, `35.34M` IRQs isolated on `CPU 3`, `0` CRC errors) + `xhci-hcd:usb1` |

> **SMMU Stability Boundary (`arm-smmu-v3` `strict` mode):** ESWIN's PCIe root port (`54000000.pcie`, `max_hw_sectors_kb = 128`) executes strict SMMU TLB invalidation on every DMA unmap. Capping PostgreSQL `effective_io_concurrency = 32` and `maintenance_io_concurrency = 32` (with `io_combine_limit = 256kB`) eliminates the `+19.1%` (`eic = 64`) / `+25.1%` (`eic = 200`) Bitmap Heap Scan queue-saturation cliff.

---

## 3. Six-Layer `BrakerBox-P550:Slonik18` Tuning Stack

All six layers are compiled and converged idempotently (`17/17 [SKIP]`) in [brakerbox-p550-slonik18.sh](../../../../../src/deeptune/brakerbox-p550-slonik18.sh):

1. **Pure-PG Kernel Modules, Hard `btrfs` Blacklist & `128M/512M` VM / `BBR` Sysctls:** Auto-loads only `bonding`, `tcp_bbr`, `xfs`, `dm_mod` (`/etc/modules-load.d/96-brakerbox-p550-slonik18-net.conf`); hard-blocks `btrfs` (`install btrfs /bin/false`) and `fusb303b` (`install fusb303b /bin/false`) alongside `eic7700_npu`, `eic7700_dsp`, `pvrsrvkm`, ALSA, BT, and WiFi (`/etc/modprobe.d/95-brakerbox-p550-slonik18-blacklist.conf`) and unloads `btrfs`/`raid6_pq`/`xor`/`blake2b_generic` live (`10` loaded kernel modules total); scrubs dead `/etc/sysctl.d/90-rvdk-pg18-hugepages.conf`; converges `/etc/sysctl.d/96-brakerbox-p550-slonik18.conf` (`128M/512M` pure-XFS dirty bytes, `swappiness=1`, `vfs_cache_pressure=50`, `min_free_kbytes=131072`, `bbr`, `16 MiB` TCP, `netdev_max_backlog=16384`, `somaxconn=4096`, `tcp_slow_start_after_idle=0`, **`rps_sock_flow_entries=0`**, **`busy_poll=0`**, **`busy_read=0`**).
2. **Golden-Image-Safe Dual-1GbE `bond0` (`balance-alb`):** Persists MAC-free profiles in `/usr/lib/NetworkManager/system-connections/90-brakerbox-bond0{,-end0,-end1}.nmconnection` paired with RAM-only `ExecStartPre` helper `/usr/local/sbin/brakerbox-bond0-mac.sh` (`NetworkManager.service.d/90-brakerbox-bond0-mac.conf`) pinning each board's permanent `end0` MAC in `/run` (`dhcp-client-id=mac`, zero MAC addresses on disk), plus `nm-online -q -t 15` boot cap.
3. **Pure-PostgreSQL 18.7 `io_uring` Mixed-Pipeline Drop-In & VIP QoS:** `/etc/postgresql/18/main/conf.d/99-z-brakerbox-p550-slonik18.conf` (`shared_buffers = 8GB` on `>= 20 GiB` usable RAM / `4GB` fallback, `huge_pages = off`, `effective_cache_size = 20GB`, `work_mem = 64MB`, `hash_mem_multiplier = 2.0`, `maintenance_work_mem = 2GB`, `autovacuum_work_mem = 512MB`, `autovacuum_max_workers = 3`, `autovacuum_vacuum_cost_delay = 2ms`, `autovacuum_vacuum_cost_limit = 1000`, **`vacuum_buffer_usage_limit = 64MB`**, `io_method = io_uring`, `io_workers = 4`, `io_max_concurrency = 128`, **`effective_io_concurrency = 32`**, **`maintenance_io_concurrency = 32`**, `io_combine_limit = 256kB`, `io_max_combine_limit = 512kB`, `wal_compression = lz4`, `wal_buffers = 64MB`, `min_wal_size = 4GB`, `max_wal_size = 32GB`, `checkpoint_flush_after = 1MB`, `bgwriter_delay = 20ms`, `bgwriter_lru_maxpages = 800`, `bgwriter_lru_multiplier = 6.0`, `bgwriter_flush_after = 1MB`, `max_connections = 300`, `max_worker_processes = 16`, `max_parallel_workers = 4`, **`max_parallel_workers_per_gather = 2`**, `max_parallel_maintenance_workers = 3`, `track_io_timing = on`, `jit = off`) + VIP QoS (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`).
4. **Dual-Media Storage Udev, SN850X `APST=0/PS0` & eMMC Endurance:** `/etc/udev/rules.d/61-brakerbox-p550-slonik18-storage.rules` (`nvme*n*`: `none/rqa=1/add_random=0/ra=256`; `mmcblk*`: `none/rqa=1/add_random=0/ra=128`, `add_random` strictly before `read_ahead_kb`), SN850X `APST=0/PS0` (`-d /dev/zero </dev/null`), eMMC `/` & `/boot` `noatime,nodiratime,commit=60`, and `64M` journald cap.
5. **Race-Car Pure-PG Trim & Systemd Hygiene:** Installs `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`, pins `44` core Pure-PG/RVDK packages (`postgresql-18`, `liburing2`, `liblz4-1`, `libzstd1`, `libicu72`, `lvm2`, `xfsprogs`, `nvme-cli`, `network-manager`, `ethtool`, `nftables`, `git`, `gnupg`, `btop`, `linux-perf`, `zerofree`, etc.), purges `nfs-ganesha*`, `nfs-common`, `rpcbind`, `keyutils`, `mosquitto*`, `libmosquitto1`, `btrfs-progs`, ESWIN NPU/DSP SDK, GCC/G++/`*-dev`, `fio`/`iperf3`, docs/man/non-EN locales, and unused firmware, deletes `/usr/local/bin/{pigeoncoop,pigeoneer}` and `/etc/{pigeoncoop,ganesha,mosquitto}`, masks unused timers/services, and masks `systemd-gpt-auto-generator` (unformatted `mmcblk0p2` fix).
6. **Boot-Persistent Runtime Tune Service (`brakerbox-p550-slonik18-tune.service`):** Cycle-free `After=network-online.target local-fs.target` — locks `1.80 GHz`, sets `pwm1=60%` (`~4,195 RPM`), cures `fusb303b`/NPU/DSP/GPU/`btrfs`, locks NVMe `APST=0/PS0`, remounts eMMC `commit=60`, enforces dual-media sysfs, isolates 4-hart PLIC IRQs, configures `st_gmac` (`1024/1024`, `rx=25µs/tx=1000µs/32f`, `GRO=on`, `RPS=0`, `RFS=0`, `busy_poll=0`), and re-applies `96-brakerbox-p550-slonik18.conf`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-27` Characterization Log)

> **Testbed & Methodology Note:** All local storage, `VACUUM`, `50M`-row (`11 GB`) cold-cache showdowns, and local parity checks ran directly on bare-metal `SiFive HiFive Premier P550` (`ESWIN EIC7700X`, `4× P550 @ 1.80 GHz`, RockOS `Linux 6.6.88-win2030`, `32 GiB` LPDDR5 [`25.4 GiB` Linux], `128 GB` HS400 eMMC + PCIe Gen3 ×4 `1 TB WD_BLACK SN850X` native `4Kn` Single-LV XFS). All remote LAN, OLTP (`pgbench -M prepared`), single/4-stream `LOGGED COPY` ETL, and 60 s 3-stream HTAP contention soaks were driven over switched 1GbE from an external bare-metal RISC-V **`Milk-V Titan`** load generator (`UltraRISC UR-DP1000`, 8× OoO @ `2.0 GHz`, `64 GiB` DDR4 ECC). All 78 cold-cache PG showdown passes (`N = 3`, `seed = 20261227`) were aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`).

### A. Subsystem Ceilings: Stock / `BlackDrive` Reference vs. `BrakerBox-P550:Slonik18`

| Subsystem & Workload | Stock RVDK / `P550:BlackDrive` Reference | **`BrakerBox-P550:Slonik18` Verified** | Net Gain |
| :--- | :--- | :--- | :--- |
| **1GbE `bond0` Ping RTT (`min/avg/max/mdev`)** | `0.099 / 0.138 / 0.214 / 0.016 ms` (`N0` stock) | **`0.062 / 0.093 / 0.187 / 0.017 ms`** | **`-32.6%` avg RTT** |
| **Remote `S100` `c=1` RO / `c=16` RW (`pgbench`)** | `3,177.0 RO (0.315 ms)` · `2,575.7 RW` (`N0`) | **`3,703.0 RO (0.270 ms)` · `2,930.4 RW (5.46 ms)`** | **`+16.6%` `c=1` RO · `+13.8%` `c=16` RW** |
| **Remote `S1000` (`~15 GB`) `c=16` RO / RW** | `13,962.3 RO` · `2,466.3 RW` (`BlackDrive` `6GB`) | **`17,055.6 RO (0.938 ms)` · `2,652.5 RW (6.03 ms)`** | **`+22.2%` RO · `+7.6%` RW (`8GB` unlocked!)** |
| **Post-CKPT `wal_compression` (`S100 c=16 30s`)** | `2,587.8 TPS` (`zstd`, `63.6 MiB`) | **`2,937.8 TPS` (`lz4`, `102.7 MiB`, `5.64×` vs `off`)** | **`+13.5%` TPS vs. `zstd` (within `0.03%` of `off`)** |
| **`50M`-Row Seed (`11 GB`) / B-Tree Index Build** | `510 s` total / `93 s` B-Tree (`BlackDrive`) | **`500 s` (`8m 20s`, `-22.6%` vs `1.4 GHz`) / `64 s` (`781.3k/s`)** | **`-31.2%` faster B-Tree index build!** |
| **Cold `50M`-Row Bitmap (`eic=200` vs. `eic=32`)** | `26,267.1 ms` (`eic=200` RVDK) / `21,892.5 ms` (`eic=64`) | **`18,387.8 ms` (`416.1 MiB/s`, `3.03×` vs `sync(0)`)** | **Eliminates `+19.1%` / `+25.1%` SMMU cliff!** |
| **`VACUUM` Avg Read Rate (`256kB` → `64MB`)** | `67.01 MB/s` (`256kB` default) | **`146.26 MB/s` (`vacuum_buffer_usage_limit=64MB`)** | **`2.18×` faster VACUUM throughput** |
| **Remote `LOGGED COPY` ETL (`1s` / `4s` Parallel)** | `85,155 rows/s` (`RPS=0xc` `S2`) | **`102,052 rows/s` (`1s`, `+19.8%`) / `216,655 rows/s` (`4s`, `41.94 MiB/s`)** | Sustained `4M` rows (`774 MiB`) in `18.46 s` |
| **60 s 3-Stream Simultaneous HTAP Soak** | `880.7` OLTP (`σ=6.36 ms`) · `14,070` ETL (`H0`) | **`1,035.5` OLTP (`σ=5.43 ms`) · `15,282` ETL (`H2`)** | **`+17.6%` OLTP · `-14.6%` jitter · `+8.6%` ETL** |

### B. Canonical 78-Pass `50M`-Row (`11 GB`) Cold-Cache `io_method` + `O_DIRECT` Showdown (PyArrow P50)
*(Executed against `brakerrak.brakerrak_io_torture` [`1,351,353` heap blocks, `seed = 20261227`, `shared_buffers = 8GB`, `work_mem = 64MB`, `io_combine_limit = 256kB`, `gather_workers = 2`, `78/78` `plan_shape_valid = True`, `lossy_heap_blocks = 0`, `1,800.0 MHz` flat, `36.4–39.0 °C` across 59 min].)*

| Workload (`50M` Rows, Cold Cache) | `io_method` & Mode | EIC | `N` | P50 Exec (ms) | Stddev (ms) | NVMe Read (MiB/s) | I/O Wait (ms) | HW IPC | Ctx Switches | L1d Misses | LLC Misses | Peak °C | Speedup vs. `sync(0)` |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| **Bitmap Heap Scan (`991,580` blks)** | `sync` (strict blocking) | `0` | `3` | `55,691.99` | `334.6` | `138.7` | `47,602.7` | `0.72` | `550,352` | `4.99B` | `74.1M` | `37.3` | `1.00×` |
| **Bitmap Heap Scan** | `sync` (`posix_fadvise`) | `16` | `3` | `44,033.29` | `143.3` | `175.0` | `26,374.4` | `0.72` | `20,567` | `4.86B` | `68.1M` | `38.0` | `1.26×` |
| **Bitmap Heap Scan** | `sync` (`posix_fadvise`) | `32` | `3` | `44,359.48` | `99.9` | `173.8` | `26,504.4` | `0.71` | `20,220` | `4.88B` | `72.3M` | `38.3` | `1.26×` |
| **Bitmap Heap Scan** | `sync` (`posix_fadvise`) | `64` | `3` | `44,505.63` | `118.7` | `172.5` | `26,529.8` | `0.71` | `21,492` | `4.89B` | `77.3M` | `37.6` | `1.25×` |
| **Bitmap Heap Scan** | `worker` (`io_workers=4`) | `16` | `3` | `18,928.21` | `133.7` | `404.4` | `9,038.9` | `0.69` | `582,589` | `5.09B` | `101.6M` | `38.0` | `2.94×` |
| **Bitmap Heap Scan** | `worker` (`io_workers=4`) | `32` | `3` | `19,003.23` | `115.3` | `402.6` | `9,357.4` | `0.69` | `581,522` | `4.96B` | `99.3M` | `38.0` | `2.93×` |
| **Bitmap Heap Scan** | `worker` (`io_workers=4`) | `64` | `3` | `18,971.38` | `177.5` | `403.4` | `8,918.0` | `0.68` | `572,991` | `5.01B` | `103.1M` | `38.3` | `2.94×` |
| **Bitmap Heap Scan** | `io_uring` (buffered) | `16` | `3` | `18,773.26` | `95.3` | `407.6` | `7,376.4` | `0.67` | `653,723` | `5.31B` | `82.0M` | `38.5` | `2.97×` |
| **Bitmap Heap Scan** | **`io_uring` (buffered, #1 ALL)** | **`32`** | **`3`** | **`18,387.84`** | `292.1` | **`416.1`** | `8,305.8` | `0.64` | `575,504` | `5.23B` | **`72.1M`** | `39.0` | **`3.03×`** *(`2.41×` vs `sync 32`, `-27.4%` LLC vs `worker`)* |
| **Bitmap Heap Scan** | `io_uring` (buffered, cliff!) | `64` | `3` | `21,892.53` | `268.2` | `350.2` | `11,896.8` | `0.60` | `531,134` | `5.27B` | `70.0M` | `38.0` | `2.54×` *(**`+19.1%`** SMMU cliff!)* |
| **Bitmap Heap Scan** | `io_uring + O_DIRECT` | `16` | `3` | `50,792.45` | `73.0` | `151.8` | `13,039.4` | `0.57` | `26,947` | **`3.12B`** | `65.8M` | `37.3` | `1.10×` |
| **Bitmap Heap Scan** | `io_uring + O_DIRECT` | `32` | `3` | `50,928.98` | `164.8` | `151.4` | `12,886.7` | `0.56` | **`26,559`** | `3.16B` | **`64.2M`** | `37.8` | `1.09×` |
| **Bitmap Heap Scan** | `io_uring + O_DIRECT` | `64` | `3` | `51,275.32` | `95.0` | `150.4` | `12,869.7` | `0.55` | `26,811` | `3.14B` | `64.9M` | `36.9` | `1.09×` |
| **Parallel Seq Scan (`1,351,353` blks)** | `sync` (kernel readahead) | `0` | `3` | `31,797.84` | **`54.5`** | `329.6` | `39,735.8` | **`0.80`** | `21,902` | `5.29B` | **`71.0M`** | `38.5` | `1.00×` |
| **Parallel Seq Scan** | `sync` (`posix_fadvise`) | `32` | `3` | `33,531.35` | `181.3` | `312.7` | `42,954.7` | `0.75` | `23,134` | `5.23B` | `93.0M` | `38.5` | `0.95×` |
| **Parallel Seq Scan** | `worker` (`io_workers=4`) | `32` | `3` | `35,852.25` | `111.0` | `292.5` | **`281.0`** | `0.74` | `126,155` | `5.67B` | `96.1M` | `38.0` | `0.89×` |
| **Parallel Seq Scan** | `io_uring` (buffered) | `32` | `3` | `39,183.35` | `157.8` | `267.9` | `21,501.4` | `0.68` | `98,877` | `5.31B` | `88.8M` | `38.8` | `0.81×` |
| **Parallel Seq Scan** | `io_uring` (buffered) | `64` | `3` | `39,157.85` | `279.3` | `268.0` | `21,723.0` | `0.68` | `107,406` | `5.78B` | `100.3M` | `38.8` | `0.81×` |
| **Parallel Seq Scan** | `io_uring + O_DIRECT` | `16` | `3` | `31,195.21` | `53.0` | `335.9` | `17,755.7` | `0.76` | `16,390` | **`2.79B`** | `98.0M` | `38.5` | `1.02×` |
| **Parallel Seq Scan** | `io_uring + O_DIRECT` | `32` | `3` | `31,157.04` | `254.2` | `336.3` | `17,782.9` | `0.76` | `16,007` | `3.08B` | `80.2M` | `37.8` | `1.02×` |
| **Parallel Seq Scan** | **`io_uring + O_DIRECT` (#1 ALL)** | **`64`** | **`3`** | **`31,092.40`** | `77.5` | **`337.0`** | `17,614.9` | `0.76` | **`15,268`** | **`2.82B`** | `86.4M` | `38.0` | **`1.02×`** *(`-85.8%` ctx-sw, `-51.2%` L1d vs buf!)* |

### C. Remote OLTP Concurrency Sweeps & Parallel `LOGGED COPY` (`Milk-V Titan` → `P550:Slonik18`)

| Clients (`-c`) | `Scale 100` (`1.5 GB`, in-RAM) `RW / RO` | `Scale 1000` (`~15 GB`, `1.88×` SB; init `419.8 s`) `RW / RO` |
| ---: | :--- | :--- |
| **1** | `480.79 RW (2.080 ms)` / **`3,712.52 RO (0.269 ms, +10.6% vs. BlackDrive)`** | — |
| **4** | `1,697.68 RW` / `13,394.86 RO` | — |
| **8** | `2,527.75 RW` / `21,198.99 RO` | `2,390.98 RW` / **`16,016.90 RO (+19.1% vs. BlackDrive)`** |
| **16** | **`2,930.24 RW (5.460 ms)` / `22,674.67 RO (0.706 ms)`** | **`2,652.51 RW (6.032 ms, +7.6%)` / `17,055.56 RO (0.938 ms, +22.2%)`** |
| **32** | `2,646.16 RW` / `19,545.42 RO` | `2,349.87 RW` / `14,357.93 RO` |
| **64** | `2,264.93 RW` / `15,842.70 RO` | `2,107.67 RW` / **`12,319.95 RO (+23.2% vs. BlackDrive)`** |

* **Remote `LOGGED COPY` ETL (`Milk-V Titan` → `bond0`):** 1-stream `1M` rows = `94,062–102,052 rows/s` (`18.21–19.76 MiB/s`); **4-stream parallel (`4M` rows, `774.4 MiB`) = `216,655 rows/s` (`41.94 MiB/s`, `18.463 s`, NVMe `28 °C`, `0` warn/crit)**.
* **Post-Reboot Local Parity (`S100`):** `c=1` RO `3,489.40 TPS (0.287 ms)` | `c=16` RO `20,221.45 TPS (0.791 ms)` | **`c=16` RW `3,732.68 TPS (4.286 ms)`**.

### D. Race-Car Trim, Cold Boot, Day-1 ORT & Golden Image Summary
* **Race-Car Footprint:** `524 → 317` installed packages (`-39.5%`, `-18` vs. `BlackDrive`), `2,386 MiB → 804 MiB` clean rootfs (`-66.3%`, `-132 MiB` vs. `BlackDrive`), **`10` loaded kernel modules** (`btrfs`, `eic7700_npu`, `eic7700_dsp`, `pvrsrvkm`, `fusb303b` absent), `12` running systemd services, strictly **`:22` & `:5432`** open, `887 MiB` post-reboot quiescent RAM used (`25,094 MiB` available).
* **Cold Boot & ORT:** **`24.866 s`** cold boot (`10.539 s` kernel + `14.327 s` userspace; `multi-user.target` in `14.238 s`), **`systemctl is-system-running = running`** (`0` failed units), **`17/17 [SKIP]`** standalone idempotency, all `28/28` PG 18.7 GUCs + permanent `end0` MAC on `bond0` + `APST=0/PS0` + 4-hart PLIC IRQs verified post-reboot, and **`11/11 [PASS]`** Day-1 ORT (`ORT-06_KERNEL_BUS_HEALTH = 0`, `35.5 °C` SoC / `36.2 °C` DDR, `1,800.0 MHz` flat, `4,195.6 RPM`).
* **Golden Appliance Image:** `drewvlabs-brakerbox-p550-slonik18-rockos-trixie-riscv64.img.zst` — **`194 MiB`** (`zstd -19 -T0`, `8,982 MiB` / `8.77 GiB` raw [`19,343` files, `232,062` 4K blocks + `+1536 MiB` headroom + `zerofree`], `2.17%` compression ratio, `[BRAKERRAK:AUDIT:OK]`, SHA-256 `f4056620653038b1b0b14aac0ad745fed52f5a3db94295327f1089c28e102afa`).

---

## 5. Installation & Deployment

### Option A — Flash the Pre-Built Race-Car Golden Image (U-Boot Recovery USB → Onboard eMMC)
```bash
# 1. Stage the verified 194 MiB .img.zst onto an ext4 U-Boot recovery USB stick
brakerrak flash p550-slonik18 usb <disk> --from-staging

# 2. Halt U-Boot autoboot on serial console (115200 8N1) and write to onboard HS400 eMMC (mmc 0)
=> usb reset
=> ls usb 0
=> es_fs write usb 0 drewvlabs-brakerbox-p550-slonik18-rockos-trixie-riscv64.img mmc 0
=> reset

# 3. SSH in as default user 'braker' (password: raktime! -> change immediately with passwd),
#    then activate the dedicated PCIe NVMe (4Kn Single-LV 85%VG XFS + fresh PG 18.7 io_uring):
sudo brakerrak init-payload
sudo brakerrak deeptune --role brakerbox --tune slonik18 status
sudo brakerrak ort --stage day1-post-forge
```

### Option B — Converge an Existing RockOS HiFive Premier P550 Node from Scratch
```bash
# Full BrakerBox-P550:Slonik18 convergence (Single-LV 85%VG 4Kn XFS + PG 18.7 io_uring + bond0 + Race-Car trim)
sudo brakerrak --role brakerbox --tune slonik18 --nvme-dev /dev/nvme0n1 --subnet 192.0.2.0/24

# Verify Pass-2 idempotency and live tuning telemetry
sudo brakerrak --role brakerbox --tune slonik18 --no-apt-update
sudo brakerrak deeptune --role brakerbox --tune slonik18 status

# Cold reboot & validate 11/11 Day-1 Operational Readiness Test (ORT)
sudo systemctl reboot
sudo brakerrak ort --stage day1-post-forge
```

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-P550:Slonik18 Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-p550"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="nvme"
NVME_DEV="/dev/nvme0n1"
ADMIN_USER="braker"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="data"
BRAKERRAK_EDITION="slonik18"

# Pure PostgreSQL 18.7 Single-LV Edge Database Profile (NFS/MQTT/PigeonCoop disabled)
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="true"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="false"
```

#### 2. `/etc/sysctl.d/96-brakerbox-p550-slonik18.conf`
```ini
# DREW-V Labs // BrakerBox-P550:Slonik18 Pure PostgreSQL 18.7 VM & TCP Tuning
vm.dirty_background_bytes = 134217728
vm.dirty_bytes = 536870912
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 131072
vm.swappiness = 1

net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.core.rmem_default = 524288
net.core.wmem_default = 524288
net.ipv4.tcp_rmem = 4096 262144 16777216
net.ipv4.tcp_wmem = 4096 262144 16777216
net.core.netdev_max_backlog = 16384
net.core.netdev_budget = 600
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
net.ipv4.tcp_slow_start_after_idle = 0
net.core.rps_sock_flow_entries = 0
net.core.busy_poll = 0
net.core.busy_read = 0
```

#### 3. `/etc/postgresql/18/main/conf.d/99-z-brakerbox-p550-slonik18.conf`
```ini
# DREW-V Labs // BrakerBox-P550:Slonik18 Pure PostgreSQL 18.7 io_uring Tuning
max_connections = 300
max_worker_processes = 16
max_parallel_workers = 4
max_parallel_workers_per_gather = 2
max_parallel_maintenance_workers = 3

shared_buffers = 8GB
huge_pages = off
effective_cache_size = 20GB
work_mem = 64MB
hash_mem_multiplier = 2.0
maintenance_work_mem = 2GB
autovacuum_work_mem = 512MB
autovacuum_max_workers = 3
autovacuum_vacuum_cost_delay = 2ms
autovacuum_vacuum_cost_limit = 1000
vacuum_buffer_usage_limit = 64MB

io_method = io_uring
io_workers = 4
io_max_concurrency = 128
effective_io_concurrency = 32
maintenance_io_concurrency = 32
io_combine_limit = 256kB
io_max_combine_limit = 512kB
track_io_timing = on

wal_compression = lz4
wal_buffers = 64MB
wal_writer_delay = 20ms
wal_writer_flush_after = 1MB
min_wal_size = 4GB
max_wal_size = 32GB
checkpoint_timeout = 15min
checkpoint_completion_target = 0.9
checkpoint_flush_after = 1MB
bgwriter_delay = 20ms
bgwriter_lru_maxpages = 800
bgwriter_lru_multiplier = 6.0
bgwriter_flush_after = 1MB

random_page_cost = 1.1
seq_page_cost = 1.0
default_statistics_target = 200
jit = off
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
