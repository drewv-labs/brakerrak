<div align="center">

# BrakerBox-P550:Slonik19

*Hyper-Tuned Unlocked 1.80 GHz RockOS Pure PostgreSQL 19.0 `io_uring` Race-Car Edge Database Build for SiFive HiFive Premier P550 (`ESWIN EIC7700X`) + 1TB WD_BLACK SN850X (`4Kn` Single-LV XFS) + Dual-1GbE `bond0`*

<img src="../../../../assets/brakerbox-p550-ai-styled.jpg" alt="BrakerBox-P550" width="600"/>

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-P550:Slonik19`** as a bare-metal, unlocked **`1.80 GHz`** (`+28.6%` over Ubuntu's `1.40 GHz` floor), sub-`825 MiB` "Race Car" pure-PostgreSQL 19.0 `io_uring` edge database appliance built around the **[SiFive HiFive Premier P550](https://www.sifive.com/boards/hifive-premier-p550)** (`ESWIN EIC7700X`, 4× 3-Wide Out-of-Order `SiFive P550` harts @ `1.80 GHz`, `32 GiB` LPDDR5 split into `25.4 GiB` Linux RAM + `6 GiB` DTB-reserved MMZ pool) running **RockOS** (`Debian trixie/sid`, `Linux 6.6.88-win2030`) off soldered **128 GB HS400 eMMC (`mmcblk0`)** paired with a dedicated PCIe Gen3 ×4 native **`4Kn` (`4096`-byte) Single-LV XFS `1 TB WD_BLACK SN850X`** (`vg_braker/lv_pgdata`, `85%VG = 791.78 GiB` + `15%VG = 139.73 GiB` elastic reserve) and bonded dual-1GbE **`bond0` (`end0 + end1`, `balance-alb`)**.

Within the `BrakerRak` Build Editions taxonomy, **`Slonik19`** (invoked via `sudo brakerrak --role brakerbox --tune slonik` or `--tune slonik19`) succeeds `Slonik18` (`PG 18.7`) by upgrading to native **`PostgreSQL 19.0 (Debian 19.0-2.pgdg+1)`** compiled with `-O3 -march=rv64gc_zba_zbb`, `--with-liburing`, `--with-lz4`, `--with-zstd`, `--with-icu`, and `--with-libnuma`. It strips out NFS-Ganesha, `rpcbind`, Mosquitto, `PigeonCoop`, PostgreSQL 18, `Btrfs` (hard-blocked via `install btrfs /bin/false`), ESWIN NPU/DSP SDK, PowerVR GPU, `fusb303b`, wireless/BT/audio stacks, and build toolchains — dedicating **100% of the 4 OoO P550 harts, `25.4 GiB` LPDDR5, 4-hart PLIC IRQ lanes, dual-1GbE `st_gmac` NIC budget, and `4Kn` NVMe `io_uring` bandwidth exclusively to PostgreSQL 19.0 mixed OLTP + parallel `COPY` ETL + parallel OLAP data pipelines**.

Every hardware, kernel, network, storage, database, and Race-Car trim layer is compiled and verified idempotently (`18/18 [SKIP]` standalone; zero Pass-2 drift) in [brakerbox-p550-slonik19.sh](../../../../../src/deeptune/brakerbox-p550-slonik19.sh), establishing **five empirically proven PostgreSQL 19.0 architectural findings** (and three direct GUC evolutions over `Slonik18`):
* **PG 19.0 `io_uring` vs. Auto-Scaling `worker (2..8)` — Cache Locality Wins Mixed HTAP:** PostgreSQL 19.0 replaced PG 18's static `io_workers` GUC with dynamic worker pools (`io_min_workers`, `io_max_workers`, `io_worker_idle_timeout`, `io_worker_launch_interval`). Our 78-pass `N = 3` PyArrow-aggregated cold-cache showdown proved that while PG 19's 8-worker pool edges `io_uring` on standalone cold scans (`16,893.6 ms` vs. `18,023.6 ms` Bitmap; `35,065.6 ms` vs. `37,257.2 ms` Seq Scan), it inflicts **`2.43×` higher L3 cache misses (`144.3M` vs. `59.5M` LLC misses)** across P550's shared `4 MiB` L3. Under real 60 s 3-stream simultaneous HTAP contention, **`io_method = io_uring`** beats `worker (2/8)` on **BOTH OLTP (`1,315.74 TPS` vs. `1,259.70 TPS`, `+4.4%`, `+27.1%` vs. `Slonik18`) AND indexed `LOGGED COPY` ETL (`15,920` vs. `15,783 rows/s`)**, while keeping `io_min_workers = 2` / `io_max_workers = 8` pre-tuned for operators who explicitly toggle `io_method = worker` for isolated cold-scan batch windows.
* **Upgraded `io_max_concurrency = 256` & SMMU-Safe `eic = 32` (`io_combine_limit = 256kB / 512kB`):** Raising `io_max_concurrency` from PG 19's `64` default (`128` in `Slonik18`) to **`256`** trimmed cold Bitmap Heap Scan latency **`-3.4%`** with razor-tight `±4.4 ms` repeatability (`17,539.5 / 17,548.4 ms`), while keeping `effective_io_concurrency = 32` / `maintenance_io_concurrency = 32` avoids the `arm-smmu-v3` strict-mode Bitmap cliff (`+18.1%` at `eic = 64` [`21,293.9 ms`], `+33.3%` at `eic = 128` [`23,800.7 ms`], `+32.8%` at `eic = 200` [`23,707.3 ms`]). Stepping `io_combine_limit` from PG 19's `128kB` default to `256kB` (`io_max_combine_limit = 512kB`) cuts Bitmap latency `-3.5%`.
* **PG 19.0 Parallel Autovacuum (`autovacuum_max_parallel_workers = 2`) + `vacuum_buffer_usage_limit = 64MB` & Eager Aggregation (`1.81×`):** Enabling PG 19's brand-new **`autovacuum_max_parallel_workers = 2`** (default `0`) accelerates multi-index VACUUM throughput **`+22.6%` (`107.48 → 131.73 MB/s`, `-18.4%` wall time)** while reserving 1 OoO hart; raising `vacuum_buffer_usage_limit` from PG 19's new `2MB` default to `64MB` adds another **`+9.8%`** (`102.46 → 112.54 MB/s`). PG 19's default `enable_eager_aggregate = on` pushes `Partial HashAggregate` below star-schema joins for **`1.81×` faster warm analytical joins (`9,420.6 → 5,202.2 ms`, `-44.8%`)**.
* **Dedicated Pure-PG `shared_buffers = 8GB`, `lz4` WAL, `128M/512M` Writeback & Asymmetric `st_gmac` (`rx=25µs/tx=1000µs/32f`, `RPS=0`):** Empirically re-verified #1 across PG 19.0 sweeps: `8GB` `shared_buffers` hits `17,780.6 TPS` RO / `2,575.5 TPS` RW on `Scale 1000` (`+16.0%` RO vs. `10GB`, `+20.1%` vs. `12GB`); `wal_compression = lz4` beats BOTH `zstd` (`+9.5%`) and `off` (`+1.7%`) at `5.62×` less WAL; `128M/512M` pure-XFS writeback + `bgwriter 20ms/800/6.0` hits `2,611.1 TPS` (`9.53 s` live checkpoint wall); and `rx=25µs [24µs HW] / tx=1000µs/32f / RPS=0 / GRO=on / BBR` lifts remote `S100 c=16` to **`3,140.0 RW (+7.2% vs. Slonik18) / 23,956.2 RO (+5.7% post-reboot)`** and 4-stream parallel `LOGGED COPY` to **`250,760 rows/s` (`44.64 MiB/s`, `+15.7%` vs. `Slonik18`)**.
* **Race-Car Pure-PG19 Footprint & `202 MiB` Audited Golden Image:** Strips RockOS from **`524 → 321` packages (`-38.7%`)** and **`2,386 MiB → 815 MiB` clean rootfs (`-65.8%`)** while preserving all `22` local PG 19.0 `.deb` packages in `/var/lib/rvdk/pgdg-riscv64/19/debs/`, runs strictly **`10` kernel modules** and **`12` systemd services** with only **`:22` & `:5432`** listening, cold-boots in **`25.11 s`** (`running`, `0` failed units, `854 MiB` quiescent RAM), passes **`11/11 [PASS]` Day-1 ORT (`ORT-06 = 0`)**, and compresses to a fail-closed audited **`202 MiB`** `zstd -19` Golden Image.

*For the full bare-metal experimental methodology, factorial NIC and PG 19.0 ablation matrices, 78-pass PyArrow showdown, 3-stream HTAP soak, and root-cause postmortems, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe / Dual-1GbE Topology & 4-Hart PLIC IRQ Map

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | SiFive HiFive Premier P550 (`ESWIN EIC7700X`) | SPI NOR OpenSBI + U-Boot, headless RockOS (`Debian trixie/sid`), `Linux 6.6.88-win2030` (`SMP`, `Sv48`), dedicated STM32 BMC |
| **CPU Complex** | 4× `SiFive P550` @ **`1.80 GHz`** (locked `performance`) | 13-stage, 3-Wide Out-of-Order, `rv64imafdch_zicsr_zifencei_zca_zcd_zba_zbb_sscofpmf`, single shared `4 MiB` L3 (`rqa=1` optimal) |
| **System Memory** | `32 GiB` LPDDR5-6400 (`25.4 GiB` Linux + `6 GiB` DTB MMZ) | Stock DTB retained for upgrade portability; kernel lacks `CONFIG_HUGETLBFS`/`THP` → **`shared_buffers = 8GB`**, `huge_pages = off` |
| **OS / Root Storage** | `128 GB` Soldered HS400 eMMC (`mmcblk0`, GPT `p1` `/boot`, `p2` swap, `p3` `/`) | `sched=none`, `rqa=1`, `ra=128 KiB`, `noatime,nodiratime,commit=60`; `815 MiB` clean rootfs (`821 MiB` at capture); `systemd-gpt-auto-generator` masked |
| **Tier 0 Payload NVMe** | `1 TB WD_BLACK SN850X` (`nvme0n1`, `0000:01:00.0`, PCIe Gen3 ×4) | Native **`4Kn` (`4096 B` LBA, `lbaf 1`)**, `APST=0 / PS0`, `sched=none`, `rqa=1`, `ra=256 KiB`, `max_hw_sectors_kb=128` (`arm-smmu-v3` `strict`) |
| **Single-LV Storage (`vg_braker`)** | `931.51 GiB` VG (`4 MiB` PE alignment) | **`lv_pgdata` (`791.78 GiB`, `85%VG`, `4Kn` XFS `agcount=4`, `/mnt/nvme_pgdata`)** + **`139.73 GiB` (`15%VG`)** online elastic reserve |
| **PostgreSQL 19.0** | `PostgreSQL 19.0 (Debian 19.0-2.pgdg+1)` (`data_checksums = on`) | Native `-O3 -march=rv64gc_zba_zbb` linked to `liburing.so.2`, `liblz4.so.1`, `libzstd.so.1`, `libicu72`, `libnuma1`; `pg_jit_available() = f`; `pg_test_timing = 309.49 ns/loop` (`99.9918% <= 1023 ns`) |
| **Primary Network (`bond0`)** | Dual Onboard 1GbE `st_gmac` (`end0` + `end1` → `bond0` `balance-alb`) | Permanent `end0` MAC injected in `/run` before NM start (`dhcp-client-id=mac`), `1024/1024` rings, **`rx=25µs (24µs HW) / tx=1000µs / 32f`**, `GRO=on`, `BBR`, `16 MiB` TCP, `pfifo_fast` (`sch_fq`/`fq_codel` absent in RockOS 6.6.88), **`RPS=0`, `RFS=0`, `busy_poll=0`** |
| **Telemetry & Cooling** | `pvt` (SoC/DDR) + `ina226` (12V Board W) + `pac1934` (SoM/SoC/CPU W) + `nvme` + `eswin_fan_control` | Post-reboot quiescent `36.16/36.68 °C` mean, `11.94 W`, `28 °C` NVMe, `pwm1=60%` (`4,190 RPM`); 60 s 3-stream HTAP peak `39.68 °C` / `13.75 W` (`0` throttles) |

### 4-Hart PLIC IRQ Isolation Map (100% Verified Across 78-Pass Showdown, HTAP Soak & Cold Reboot)
| SiFive P550 Hart | Dedicated Subsystem Role | Pinned IRQ / Affinity Verification |
| :--- | :--- | :--- |
| **`CPU 0`** | **NVMe PCI-MSI (`nvme0q0..q4`)** | **`35.44M` NVMe IRQs on `CPU 0`** across Phase 1 soak (`0` on CPUs 1–3; `0` post-reboot leaks) |
| **`CPU 1`** | **HS400 eMMC (`mmc0`) + I2C + Fan + PVT + USB3** | `mmc0` (`IRQ 102`, `651k` IRQs), `51838000.i2c` (`IRQ 143`), `50b50000.fan_control` (`IRQ 154`), `pvt` (`IRQs 97–98`), `xhci-hcd:usb3`, `ttyS2` (`1–3`) |
| **`CPU 2`** | **`end0` (`bond0` Slave 0, `RPS=0`)** | `end0` (`IRQ 92`, `2.50M` IRQs isolated on `CPU 2`, `0` CRC errors, `0` cross-hart RPS IPIs) |
| **`CPU 3`** | **`end1` (`bond0` Slave 1, `RPS=0`) + USB1** | `end1` (`IRQ 93`, `27.75M` IRQs isolated on `CPU 3`, `0` CRC errors) + `xhci-hcd:usb1` |

> **SMMU Stability Boundary (`arm-smmu-v3` `strict` mode):** ESWIN's PCIe root port (`54000000.pcie`, `max_hw_sectors_kb = 128`) executes strict SMMU TLB invalidation on every DMA unmap. Capping PostgreSQL 19.0 `effective_io_concurrency = 32` and `maintenance_io_concurrency = 32` (with `io_combine_limit = 256kB`, `io_max_combine_limit = 512kB`, and `io_max_concurrency = 256`) eliminates the `+18.1%` (`eic = 64`) / `+33.3%` (`eic = 128`) / `+32.8%` (`eic = 200`) Bitmap Heap Scan queue-saturation cliff.

---

## 3. Six-Layer `BrakerBox-P550:Slonik19` Tuning Stack

All six layers are compiled and converged idempotently (`18/18 [SKIP]`) in [brakerbox-p550-slonik19.sh](../../../../../src/deeptune/brakerbox-p550-slonik19.sh):

1. **Clean Transition Guard, Pure-PG Kernel Modules, Hard `btrfs` Blacklist & `128M/512M` VM / `BBR` Sysctls:** Scrubs stale `ganesha`, `blackdrive`, `blackvault`, `slonik`, and `slonik18` units/drop-ins, unmasks `postgresql.service` and `postgresql@19-main.service` if previously masked, auto-loads strictly `bonding`, `tcp_bbr`, `xfs`, `dm_mod` (`/etc/modules-load.d/96-brakerbox-p550-slonik19-net.conf`), hard-blocks `btrfs` (`install btrfs /bin/false`) and `fusb303b` (`install fusb303b /bin/false`) alongside `eic7700_npu`, `eic7700_dsp`, `pvrsrvkm`, ALSA, BT, and WiFi (`/etc/modprobe.d/95-brakerbox-p550-slonik19-blacklist.conf`), unloads `btrfs`/`raid6_pq`/`xor`/`blake2b_generic` live (`10` loaded modules total), scrubs dead `/etc/sysctl.d/90-rvdk-pg{18,19}-hugepages.conf`, and converges `/etc/sysctl.d/96-brakerbox-p550-slonik19.conf` (`128M/512M` pure-XFS dirty bytes, `swappiness=1`, `vfs_cache_pressure=50`, `min_free_kbytes=131072`, `bbr`, `16 MiB` TCP, `netdev_max_backlog=16384`, `somaxconn=4096`, `tcp_slow_start_after_idle=0`, `rps_sock_flow_entries=0`, `busy_poll=0`, `busy_read=0`).
2. **Golden-Image-Safe Dual-1GbE `bond0` (`balance-alb`):** Persists MAC-free profiles in `/usr/lib/NetworkManager/system-connections/90-brakerbox-bond0{,-end0,-end1}.nmconnection` paired with RAM-only `ExecStartPre` helper `/usr/local/sbin/brakerbox-bond0-mac.sh` (`NetworkManager.service.d/90-brakerbox-bond0-mac.conf`) pinning each board's permanent `end0` MAC in `/run` (`dhcp-client-id=mac`, zero MAC addresses on disk), plus `nm-online -q -t 15` boot cap.
3. **Pure-PostgreSQL 19.0 `io_uring` Mixed-Pipeline Drop-In & VIP QoS:** `/etc/postgresql/19/main/conf.d/99-z-brakerbox-p550-slonik19.conf` (`shared_buffers = 8GB` on `>= 20 GiB` usable RAM / `4GB` fallback, `huge_pages = off`, `effective_cache_size = 20GB`, `work_mem = 64MB`, `hash_mem_multiplier = 2.0`, `maintenance_work_mem = 2GB`, `autovacuum_work_mem = 512MB`, `autovacuum_max_workers = 3`, **`autovacuum_max_parallel_workers = 2`**, `autovacuum_vacuum_cost_delay = 2ms`, `autovacuum_vacuum_cost_limit = 1000`, `vacuum_buffer_usage_limit = 64MB`, `io_method = io_uring`, **`io_min_workers = 2`**, **`io_max_workers = 8`**, **`io_max_concurrency = 256`**, `effective_io_concurrency = 32`, `maintenance_io_concurrency = 32`, `io_combine_limit = 256kB`, `io_max_combine_limit = 512kB`, `wal_compression = lz4`, `wal_buffers = 64MB`, `min_wal_size = 4GB`, `max_wal_size = 32GB`, `checkpoint_flush_after = 1MB`, `bgwriter_delay = 20ms`, `bgwriter_lru_maxpages = 800`, `bgwriter_lru_multiplier = 6.0`, `bgwriter_flush_after = 1MB`, `max_connections = 300`, `max_worker_processes = 16`, `max_parallel_workers = 4`, `max_parallel_workers_per_gather = 2`, `max_parallel_maintenance_workers = 3`, `track_io_timing = on`, `jit = off`) + VIP QoS (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`, `LimitNOFILE=1048576`).
4. **Dual-Media Storage Udev, SN850X `APST=0/PS0` & eMMC Endurance:** `/etc/udev/rules.d/61-brakerbox-p550-slonik19-storage.rules` (`nvme*n*`: `none/rqa=1/add_random=0/ra=256`; `mmcblk*`: `none/rqa=1/add_random=0/ra=128`, `add_random` strictly before `read_ahead_kb`), SN850X `APST=0/PS0` (`-d /dev/zero </dev/null`), eMMC `/` & `/boot` `noatime,nodiratime,commit=60`, and `64M` journald cap.
5. **Race-Car Pure-PG19 Trim & Systemd Hygiene:** Installs `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`, pins `45` core Pure-PG19/RVDK runtime packages (including `postgresql-19`, `postgresql-client-19`, `libnuma1`, `liburing2`, `liblz4-1`, `libzstd1`, `libicu72`, `lvm2`, `xfsprogs`, `nvme-cli`, `network-manager`, `ethtool`, `nftables`, `git`, `gnupg`, `btop`, `linux-perf`, `zerofree`), preserves `/var/lib/rvdk/pgdg-riscv64/19/debs/` (`22` `.deb`s) for offline `init-payload`, purges `nfs-ganesha*`, `nfs-common`, `rpcbind`, `keyutils`, `mosquitto*`, `btrfs-progs`, `postgresql-18*`, ESWIN NPU/DSP SDK, GCC/G++/`*-dev`, `fio`/`iperf3`/`sysstat`, docs/man/non-EN locales, and unused firmware, deletes leftover broker/PG18 dirs, masks unused timers/services, and masks `systemd-gpt-auto-generator`.
6. **Boot-Persistent Runtime Tune Service (`brakerbox-p550-slonik19-tune.service`):** Cycle-free `After=network-online.target local-fs.target` — locks `1.80 GHz`, sets `pwm1=60%` (`~4,190 RPM`), cures `fusb303b`/NPU/DSP/GPU/`btrfs`, locks NVMe `APST=0/PS0`, remounts eMMC `commit=60`, enforces dual-media sysfs, isolates 4-hart PLIC IRQs, configures `st_gmac` (`1024/1024`, `rx=25µs/tx=1000µs/32f`, `GRO=on`, `RPS=0`, `RFS=0`, `busy_poll=0`), and re-applies `96-brakerbox-p550-slonik19.conf`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-28` Characterization Log)

> **Testbed & Methodology Note:** All local storage, `VACUUM`, `50M`-row (`11 GB`) cold-cache showdowns, planner ablations, and local parity checks ran directly on bare-metal `SiFive HiFive Premier P550` (`ESWIN EIC7700X`, `4× P550 @ 1.80 GHz`, RockOS `Linux 6.6.88-win2030`, `32 GiB` LPDDR5 [`25.4 GiB` Linux], `128 GB` HS400 eMMC + PCIe Gen3 ×4 `1 TB WD_BLACK SN850X` native `4Kn` Single-LV XFS). All remote LAN, OLTP (`pgbench -M prepared` & `simple`), single/4-stream `LOGGED COPY` ETL, and 60 s 3-stream HTAP contention soaks were driven over switched 1GbE from an external bare-metal RISC-V **`Milk-V Titan`** load generator (`UltraRISC UR-DP1000`, 8× OoO @ `2.0 GHz`, `64 GiB` DDR4 ECC, PostgreSQL 19.0 client tools). All 78 cold-cache PG 19.0 showdown passes (`N = 3`, `seed = 20261228`) were aggregated via PyArrow (`src/benchmarks/analyze_showdown.py`).

### A. Subsystem Ceilings: Stock PG 19.0 / `Slonik18` (`PG 18.7`) vs. `BrakerBox-P550:Slonik19` (`PG 19.0`)

| Subsystem & Workload | Stock PG 19.0 Base (`128M`, `worker`) | `P550:Slonik18` (`PG 18.7`) | **`P550:Slonik19` (`PG 19.0`) Verified** | Delta vs. `Slonik18` / Stock PG19 |
| :--- | :--- | :--- | :--- | :--- |
| **1GbE `bond0` Ping RTT (`min/avg/max`)** | `0.110 / 0.144 / 0.399 ms` | `0.062 / 0.093 / 0.187 ms` | **`0.088 / 0.096 / 0.162 ms`** | **`-33.3%` avg RTT vs. stock** |
| **Remote `S100` `c=1` RO / RW (`prepared`)** | `2,913.1 RO (0.343 ms)` | `3,712.5 RO` · `480.8 RW` | **`3,891.6 RO (0.257 ms)` · `501.8 RW (1.993 ms)`** | **`+4.8%` RO · `+4.4%` RW vs. `Slonik18`** |
| **Remote `S100` `c=16` RO / RW (`prepared`)** | `18,527.5 RO` · `2,600.9 RW` | `22,674.7 RO` · `2,930.2 RW` | **`23,956.2 RO (0.668 ms)` · `3,140.0 RW (5.095 ms)`** | **`+5.7%` RO · `+7.2%` RW vs. `Slonik18`** |
| **Remote `S100` `c=16` RW (`simple`)** | `1,974.9 RW (8.102 ms)` | — | **`2,234.3 RW (7.161 ms)`** | **`+13.1%` vs. stock PG 19.0** |
| **Remote `S1000` (`15 GB`) `c=16` RO / RW** | — | `17,055.6 RO` · `2,652.5 RW` | **`17,780.6 RO (0.900 ms)` · `2,611.1 RW (6.128 ms)`** | **`+4.3%` RO vs. `Slonik18`** (`8GB` peak) |
| **Post-CKPT `wal_compression` (`S100 c=16`)** | `2,848.2` (`off`, `750.7 MiB`) | `2,937.8` (`lz4`, `5.64×` cut) | **`2,897.6` (`lz4`, `133.7 MiB`, `5.62×` cut)** | **`+9.5%` vs. `zstd` · `+1.7%` vs. `off`** |
| **`50M`-Row Seed (`11 GB`) / B-Tree Index** | — | `500 s` / `64 s` (`781.3k/s`) | **`480 s` (`8m 00s`) / `59 s` (`847.5k/s`)** | **`-4.0%` seed · `-7.8%` B-Tree vs. `Slonik18`** |
| **Cold `50M`-Row Bitmap (`io_uring eic=32`)** | `48,636.6 ms` (`sync(0)`) | `18,387.8 ms` (`416.1 MiB/s`) | **`18,023.6 ms` (`432.3 MiB/s`, `59.5M` LLC)** | **`-2.0%` faster · `-17.5%` LLC vs. `Slonik18`** |
| **Cold `50M`-Row Bitmap (`worker(8) eic=32`)** | — | `19,003.2 ms` (`worker(4)`) | **`16,893.6 ms` (`459.6 MiB/s`, `144.3M` LLC)** | **`-11.1%` vs. PG18 `worker(4)` (`2.43×` LLC)** |
| **Cold `50M`-Row Seq (`io_uring eic=32`)** | `39,794.3 ms` (`sync(0)`) | `39,183.4 ms` (`267.9 MiB/s`) | **`37,257.2 ms` (`281.5 MiB/s`, `208 ms` I/O wait)** | **`-4.9%` faster · `-99.0%` I/O wait vs. `Slonik18`** |
| **Multi-Index `VACUUM` (`PARALLEL 2` + `64M`)** | `102.46 MB/s` (`2MB`, `P0`) | `146.26 MB/s` (single-idx) | **`131.73 MB/s` (`-18.4%` wall via PG 19 `P2`)** | **`+22.6%` vs. `P0` · `+9.8%` `64MB` vs. `2MB`** |
| **PG 19 Star-Schema Join (`eager_aggregate`)** | `9,420.6 ms` (`off`) | — | **`5,202.2 ms` (`enable_eager_aggregate = on`)** | **`1.81×` faster (`-44.8%`) warm analytical join** |
| **Remote 4-Stream Parallel `LOGGED COPY`** | `85,827 rows/s` (`1s` stock) | `216,655 rows/s` (`41.94 MiB/s`) | **`250,760 rows/s` (`44.64 MiB/s`, `15.95 s`)** | **`+15.7%` rows/s · `+6.4%` MiB/s vs. `Slonik18`** |
| **60 s 3-Stream Simultaneous HTAP Soak** | `1,225.0` OLTP (`H0` stock) | `1,035.5` OLTP · `15,282` ETL | **`1,315.7` OLTP (`9.12 ms`) · `15,920` ETL (`H2`)** | **`+27.1%` OLTP · `+4.2%` ETL vs. `Slonik18`** |

### B. Canonical 78-Pass `50M`-Row (`11 GB`) Cold-Cache `io_method` + `O_DIRECT` Showdown (PyArrow P50)
*(Executed against `brakerrak.brakerrak_io_torture` [`1,351,353` heap blocks, `seed = 20261228`, `shared_buffers = 8GB`, `work_mem = 64MB`, `io_combine_limit = 256kB`, `io_max_combine_limit = 512kB`, `io_max_concurrency = 256`, `gather_workers = 2`, `78/78` `plan_shape_valid = True`, `lossy_heap_blocks = 0`, `1,800.0 MHz` flat, `37.8–39.2 °C` across 60 min].)*

| Workload (`50M` Rows, Cold Cache) | `io_method` & Mode | EIC | `N` | P50 Exec (ms) | Stddev (ms) | NVMe Read (MiB/s) | I/O Wait (ms) | HW IPC | Ctx Switches | L1d Misses | LLC Misses | dTLB Misses | Peak °C | Speedup vs. `sync(0)` |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| **Bitmap Heap Scan (`991,458` blks)** | `sync` (strict blocking) | `0` | `3` | `48,636.62` | `45.5` | `172.6` | `40,726.7` | `0.73` | `426,579` | `4.82B` | `54.2M` | `181.6M` | `38.3` | `1.00×` |
| **Bitmap Heap Scan** | `sync` (`posix_fadvise`) | `16` | `3` | `44,052.99` | `32.2` | `176.3` | `26,579.7` | `0.71` | `23,313` | `4.83B` | `63.7M` | `202.6M` | `37.8` | `1.10×` |
| **Bitmap Heap Scan** | `sync` (`posix_fadvise`) | `32` | `3` | `44,389.95` | `81.2` | `174.9` | `26,707.4` | `0.71` | `24,180` | `4.85B` | `59.0M` | `207.1M` | `38.3` | `1.10×` |
| **Bitmap Heap Scan** | `sync` (`posix_fadvise`) | `64` | `3` | `44,538.44` | `127.8` | `174.4` | `26,730.8` | `0.71` | `24,604` | `4.84B` | `67.0M` | `208.2M` | `38.3` | `1.09×` |
| **Bitmap Heap Scan** | `worker` (`io_max_workers=8`) | `16` | `3` | `17,850.17` | `48.1` | `435.2` | `4,765.6` | `0.64` | `634,670` | `5.28B` | `155.7M` | `241.4M` | `38.5` | `2.72×` |
| **Bitmap Heap Scan** | **`worker` (`io_max_workers=8`, #1 Cold)** | **`32`** | **`3`** | **`16,893.59`** | `154.2` | **`459.6`** | `2,435.3` | `0.64` | `541,445` | `5.26B` | `144.3M` | `250.1M` | `38.5` | **`2.88×`** *(`2.43×` LLC vs `io_uring`!)* |
| **Bitmap Heap Scan** | `worker` (`io_max_workers=8`) | `64` | `3` | `16,953.56` | `48.0` | `457.9` | `1,256.0` | `0.64` | `543,028` | `5.20B` | `143.4M` | `242.5M` | `39.2` | `2.87×` |
| **Bitmap Heap Scan** | `io_uring` (buffered) | `16` | `3` | `18,374.48` | **`9.7`** | `424.0` | `4,764.5` | `0.67` | `659,785` | `5.27B` | `63.4M` | `231.5M` | `39.0` | `2.65×` |
| **Bitmap Heap Scan** | **`io_uring` (buffered, HTAP Winner)** | **`32`** | **`3`** | **`18,023.59`** | `239.5` | **`432.3`** | `1,186.2` | `0.64` | `551,841` | `5.17B` | **`59.5M`** | `228.6M` | `39.0` | **`2.70×`** *(`-58.8%` LLC vs `worker`!)* |
| **Bitmap Heap Scan** | `io_uring` (buffered, SMMU cliff!) | `64` | `3` | `21,293.85` | `2.4` | `366.9` | `484.8` | `0.59` | `518,550` | `5.22B` | `62.7M` | `234.3M` | `39.0` | `2.28×` *(**`+18.1%`** SMMU cliff!)* |
| **Bitmap Heap Scan** | `io_uring + O_DIRECT` | `16` | `3` | `50,694.80` | `20.9` | `152.1` | `556.5` | `0.56` | **`23,819`** | `3.08B` | `61.1M` | `189.9M` | `37.8` | `0.96×` |
| **Bitmap Heap Scan** | `io_uring + O_DIRECT` | `32` | `3` | `50,716.88` | `92.2` | `152.0` | `558.3` | `0.56` | `24,353` | **`3.07B`** | `57.1M` | `196.6M` | `38.0` | `0.96×` |
| **Bitmap Heap Scan** | `io_uring + O_DIRECT` | `64` | `3` | `50,866.04` | `21.9` | `151.6` | `549.3` | `0.55` | `24,377` | `3.08B` | **`56.8M`** | `197.3M` | `37.8` | `0.96×` |
| **Parallel Seq Scan (`1,351,353` blks)** | `sync` (kernel readahead) | `0` | `3` | `39,794.33` | `387.9` | `263.7` | `36,161.4` | `0.82` | `19,333` | `5.70B` | `58.1M` | `994.4M` | `38.5` | `1.00×` |
| **Parallel Seq Scan** | `sync` (`posix_fadvise`) | `32` | `3` | `41,925.76` | **`11.4`** | `250.4` | `39,772.4` | `0.78` | `20,812` | `5.34B` | `59.1M` | `974.6M` | `38.5` | `0.95×` |
| **Parallel Seq Scan** | **`worker` (`io_max_workers=8`, #1 Cold)** | **`16`** | **`3`** | **`35,023.95`** | `86.5` | **`299.4`** | `207.0` | `0.75` | `94,839` | `5.27B` | `85.2M` | `965.9M` | `38.8` | **`1.14×`** |
| **Parallel Seq Scan** | `worker` (`io_max_workers=8`) | `32` | `3` | `35,065.62` | `810.9` | `299.0` | `227.7` | `0.75` | `94,722` | `5.34B` | `98.6M` | `986.6M` | `38.5` | `1.13×` |
| **Parallel Seq Scan** | `io_uring` (buffered) | `32` | `3` | `37,257.19` | `305.9` | `281.5` | `208.4` | `0.71` | `118,168` | `5.38B` | `95.2M` | `981.5M` | `38.8` | `1.07×` *(`-4.9%` vs `Slonik18`!)* |
| **Parallel Seq Scan** | `io_uring` (buffered) | `64` | `3` | `38,208.55` | `262.9` | `274.6` | `203.9` | `0.70` | `118,526` | `5.63B` | `92.0M` | `1,029.5M` | `38.8` | `1.04×` |
| **Parallel Seq Scan** | `io_uring + O_DIRECT` | `16` | `3` | `36,905.11` | `262.9` | `284.2` | **`162.4`** | **`0.83`** | **`14,584`** | `2.89B` | `53.9M` | **`947.3M`** | `37.8` | `1.08×` *(`-87.7%` ctx-sw vs buf!)* |
| **Parallel Seq Scan** | `io_uring + O_DIRECT` | `32` | `3` | `37,010.16` | `154.8` | `283.4` | `166.8` | `0.82` | `14,847` | **`2.87B`** | **`52.1M`** | `961.0M` | `38.0` | `1.08×` *(`-46.7%` L1d, `-45.3%` LLC!)* |
| **Parallel Seq Scan** | `io_uring + O_DIRECT` | `64` | `3` | `37,138.65` | `249.4` | `282.4` | `167.1` | `0.81` | `14,726` | `3.30B` | `57.0M` | `984.2M` | `37.8` | `1.07×` |

### C. Remote OLTP Concurrency Sweeps & Parallel `LOGGED COPY` (`Milk-V Titan` → `P550:Slonik19`)

| Clients (`-c`) | `Scale 100` (`1.5 GB`, in-RAM, `-M prepared`) `RW / RO` | `Scale 1000` (`15 GB`, `1.88×` SB; local init `395.0 s`) `RW / RO` |
| ---: | :--- | :--- |
| **1** | **`501.84 RW (1.993 ms, +4.4% vs. Slonik18)`** / **`3,891.58 RO (0.257 ms, +4.8% vs. Slonik18)`** | — |
| **4** | **`1,759.68 RW (+3.7%)`** / **`13,706.26 RO (+2.3%)`** | — |
| **8** | **`2,735.37 RW (+8.2%)`** / **`22,683.75 RO (+7.0%)`** | `2,272.53 RW` / `14,540.78 RO` |
| **16** | **`3,140.03 RW (5.095 ms, +7.2%)` / `23,438.74 RO` (`23,956.19` post-reboot, `+5.7%`)** | **`2,575.46 RW` (`2,611.06` live-CKPT) / `17,780.63 RO (0.900 ms, +4.3%)`** |
| **32** | **`2,753.00 RW (+4.0%)`** / `19,167.96 RO` | `2,233.55 RW` / `14,256.79 RO` |
| **64** | **`2,333.27 RW (+3.0%)`** / **`16,167.96 RO (+2.1%)`** | `1,978.48 RW` / `12,248.60 RO` |
| **16 (`simple`)** | **`2,234.28 RW (7.161 ms, +13.1% vs. stock PG 19.0)`** / **`15,834.88 RO (1.010 ms)`** | — |

* **Remote `LOGGED COPY` ETL (`Milk-V Titan` → `bond0`):** 1-stream `1M` rows = `88,113 rows/s` (`15.69 MiB/s`); **4-stream parallel (`4M` rows, `712.12 MiB`) = `250,760 rows/s` (`44.64 MiB/s`, `15.951 s`, `+15.7%` vs. `Slonik18`, NVMe `28 °C`, `0` warn/crit)**.
* **Post-Reboot Local & Remote Parity (`S100` warm):**
  * **Local Unix Socket:** `c=1` RO **`9,907.18 TPS (0.101 ms)`** | `c=16` RO **`30,269.70 TPS (0.529 ms)`** | `c=16` RW **`3,892.20 TPS (4.111 ms, +4.3% vs. Slonik18)`**.
  * **Remote `Milk-V Titan` LAN:** `c=1` RO **`3,698.31 TPS (0.270 ms)`** | `c=16` RO **`23,956.19 TPS (0.668 ms)`** | `c=16` RW **`3,107.70 TPS (5.149 ms)`**.

### D. Race-Car Trim, Cold Boot, Day-1 ORT & Golden Image Summary
* **Race-Car Footprint:** `524 → 321` installed packages (`-38.7%` vs. stock RockOS; `486 → 321` from prior Ganesha base), `2,386 MiB → 815 MiB` clean rootfs (`-65.8%`; `821 MiB` at capture, preserving all `22` local PG 19.0 `.deb`s in `/var/lib/rvdk/pgdg-riscv64/19/debs/`), **`10` loaded kernel modules** (`btrfs`, `eic7700_npu`, `eic7700_dsp`, `pvrsrvkm`, `fusb303b` absent), `12` running systemd services, strictly **`:22` & `:5432`** open, **`854 MiB`** post-reboot quiescent RAM used (`25,127 MiB` available, `-33 MiB` vs. `Slonik18`).
* **Cold Boot & ORT:** **`25.112 s`** cold boot (`10.542 s` kernel + `14.569 s` userspace; `multi-user.target` in `14.489 s`), **`systemctl is-system-running = running`** (`0` failed units), **`18/18 [SKIP]`** standalone idempotency, all **`43/43` PG 19.0 GUCs** + permanent `end0` MAC on `bond0` + `APST=0/PS0` + 4-hart PLIC IRQs verified post-reboot, and **`11/11 [PASS]`** Day-1 ORT (`ORT-06_KERNEL_BUS_HEALTH = 0`, `36.16 °C` SoC / `36.68 °C` DDR mean, `1,800.0 MHz` flat, `4,190.0 RPM`).
* **Golden Appliance Image:** `drewvlabs-brakerbox-p550-slonik19-rockos-trixie-riscv64.img.zst` — **`202 MiB`** (`zstd -19 -T0`, `9,119 MiB` / `8.91 GiB` raw [`19,574` files, `235,045` 4K blocks + `+1536 MiB` headroom + `zerofree`], `2.22%` compression ratio, `[BRAKERRAK:AUDIT:OK]`, SHA-256 `63b1d94614776a62ebd723540d41b4fe93ad4d237a7f4a830e75b76e1cf59846`).

---

## 5. Installation & Deployment

### Option A — Flash the Pre-Built Race-Car Golden Image (U-Boot Recovery USB → Onboard eMMC)
```bash
# 1. Stage the verified 202 MiB .img.zst onto an ext4 U-Boot recovery USB stick
brakerrak flash p550-slonik19 usb <disk> --from-staging

# 2. Halt U-Boot autoboot on serial console (115200 8N1) and write to onboard HS400 eMMC (mmc 0)
=> usb reset
=> ls usb 0
=> es_fs write usb 0 drewvlabs-brakerbox-p550-slonik19-rockos-trixie-riscv64.img mmc 0
=> reset

# 3. SSH in as default user 'braker' (password: raktime! -> change immediately with passwd),
#    then activate the dedicated PCIe NVMe (4Kn Single-LV 85%VG XFS + fresh PG 19.0 io_uring):
sudo brakerrak init-payload
sudo brakerrak deeptune --role brakerbox --tune slonik status
sudo brakerrak ort --stage day1-post-forge
```

### Option B — Converge an Existing RockOS HiFive Premier P550 Node from Scratch
```bash
# Full BrakerBox-P550:Slonik19 convergence (Single-LV 85%VG 4Kn XFS + PG 19.0 io_uring + bond0 + Race-Car trim)
sudo brakerrak --role brakerbox --tune slonik --nvme-dev /dev/nvme0n1 --subnet 192.0.2.0/24

# Verify Pass-2 idempotency and live tuning telemetry
sudo brakerrak --role brakerbox --tune slonik --no-apt-update
sudo brakerrak deeptune --role brakerbox --tune slonik status

# Cold reboot & validate 11/11 Day-1 Operational Readiness Test (ORT)
sudo systemctl reboot
sudo brakerrak ort --stage day1-post-forge
```

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-P550:Slonik19 Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-p550"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="nvme"
NVME_DEV="/dev/nvme0n1"
ADMIN_USER="braker"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="data"
BRAKERRAK_EDITION="slonik19"

# Pure PostgreSQL 19.0 Single-LV Edge Database Profile (NFS/MQTT/PigeonCoop disabled)
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="true"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="false"
```

#### 2. `/etc/sysctl.d/96-brakerbox-p550-slonik19.conf`
```ini
# DREW-V Labs // BrakerBox-P550:Slonik19 Pure PostgreSQL 19.0 VM & TCP Tuning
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

#### 3. `/etc/postgresql/19/main/conf.d/99-z-brakerbox-p550-slonik19.conf`
```ini
# DREW-V Labs // BrakerBox-P550:Slonik19 Pure PostgreSQL 19.0 io_uring Tuning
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
autovacuum_max_parallel_workers = 2
autovacuum_vacuum_cost_delay = 2ms
autovacuum_vacuum_cost_limit = 1000
vacuum_buffer_usage_limit = 64MB

io_method = io_uring
io_min_workers = 2
io_max_workers = 8
io_max_concurrency = 256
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

#### 4. `/etc/udev/rules.d/61-brakerbox-p550-slonik19-storage.rules`
```udev
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="128"
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
