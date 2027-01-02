<div align="center">

# BrakerBox-Jupiter2:BlackDrive Edition

*Hyper-Tuned Milk-V Jupiter 2 (SpacemiT K3 16-Hart) Single-NVMe Edge Data Broker*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-Jupiter2:BlackDrive`** as a compact, deterministic, sub-1.1 GiB "Race Car" RISC-V edge data broker built around the **[Milk-V Jupiter 2](https://milkv.io/jupiter)** (`SpacemiT K3 Pico-ITX`, 16 harts: `8× SpacemiT X100 @ 2.15 GHz` across 2× `4 MiB` Cluster L2 caches + `8× SpacemiT A100 @ 1.80 GHz` across 2× `1 MiB` L2 + `3 MiB` TCM, `31.3 GiB` LPDDR5) running **Ubuntu 26.04.1 LTS** (`Resolute Raccoon`, `Linux 6.18.3-9-spacemit-generic`, `PREEMPT_DYNAMIC`) off onboard **128 GB native `4Kn` UFS (`/dev/sda`)** paired with a dedicated PCIe Gen3 ×4 M.2 **`4Kn` Dual-LVM NVMe** (`nvme0n1`, `broker_mode=nvme-direct`).

Within the `BrakerRak` Build Editions taxonomy, **`BlackDrive`** (invoked via `sudo brakerrak --role brakerbox --tune blackdrive`) is the canonical **single-NVMe** edge data-broker edition — intentionally scoped to a single M.2 NVMe payload drive paired with onboard OS media (`boot_media=ufs-4kn`), and strictly distinct from multi-drive `BlackVault` RAID hub topologies.

> **Hardware Provenance Note (`sn750` Cohort / Physical `WD_BLACK SN770 1TB`):** This characterization run (`20270101-blackdrive-sn750-gemini-4-neon-extra`) was commissioned under the `sn750` subgroup slot; physical bare-metal inspection of `DevBox-Jupiter2` confirmed an installed **`WD_BLACK SN770 1TB`** (`15b7:5017`, firmware `731100WD`, DRAM-less `32 MiB` HMB, PCIe Gen3 ×4 `8.0 GT/s`, native `4Kn`). Per operator approval, all provenance manifests and tables record true silicon/media identity (`drive_subgroup="sn750"`, `drive_model="sn770"`, `hmb_state="32 MiB across 8x 4 MiB segments"`), and [tuning-process.md](./tuning-process.md) documents explicit portability deltas across `sn7100`, `sn750`, `sn770`, and `sn850x` drives.

Every hardware, kernel, network, storage, database, NFS, telemetry, and Race-Car layer is compiled and verified idempotently (`21/21 [SKIP]`, `14/14 [OK]` live verification) in [brakerbox-jupiter2-blackdrive.sh](../../../../../../src/deeptune/brakerbox-jupiter2-blackdrive.sh):
* **Cluster-0 L2-Matched 1GbE `end0` (`4 MiB` `BBR+fq` + `RPS=0005` + `rx-usecs=16`):** Keeps `dwmac-spacemit-ethqos` safely at `2×2` channels (`GRO=on`), raises rings to `1024/1024`, disables EEE, pins `end0` hardirq (`IRQ 43`) to **`CPU 1`**, steers RPS strictly to **`CPUs 0,2` (`0005`)** (keeping `CPU 3` `ufshcd` and the entire Cluster-1 `CPUs 4–7` 100% IRQ-free), and caps TCP buffers at **`4 MiB`** matching K3's `4 MiB` Cluster-0 L2 cache (avoiding `16 MiB`'s `-36%` bidirectional ingress collapse and `751` retransmits). Slashes LAN ping RTT **`-47.7%` avg (`0.222 → 0.116 ms`) / `-62.5%` max (`0.522 → 0.196 ms`)** while sustaining **`1,862.28 Mbps`** 4-stream bidirectional throughput with `0` retransmits and `0` RX drops.
* **Dual-Cluster 8-Queue NVMe (`rq_affinity=2`, `APST=0/PS0`, `ra=512 KiB`) & `4Kn` UFS (`mq-deadline`, `ra=1024 KiB`):** On K3's true 1:1 per-hart PCIe MSI-X (`nvme0q1..q8` across `CPU 0..7` and two `4 MiB` L2 clusters), **`rq_affinity = 2`** doubles 4-job `4K` random read **`+98.3%`** (`167,531 → 332,142 IOPS`, `1,297.4 MiB/s`, `p99 1,019.9 → 518.1 µs`), **`APST=0 / PS0`** cuts 2.5 s idle-wake latency **`-76.3%`** (`829.2 → 196.8 µs`, `4.21×` faster), and **`read_ahead_kb = 512 KiB`** hits `2,064.5 MiB/s` buffered seq read (`p999` `-35.7%`). Onboard `4Kn` UFS (`/dev/sda3`) switched from `none/512K` to **`mq-deadline + rqa=2 + ra=1024K + power/control=on`**, lifting mixed `4K 70/30` IOPS **`+77.8%`** (`4,933/2,112 → 8,802/3,749 IOPS`, read `p99` `-34.7%`) and seq read **`+15.5%`** (`702.3 → 811.4 MiB/s`).
* **PostgreSQL 18.7 (`io_uring` + `10GB` `shared_buffers` + `5,420×2MB` `Sv39` HugePages + `lz4` + `io_combine_limit=512kB`):** PGDG `18.7-1.pgdg26.04+5` linked against `liburing.so.2`, `liblz4.so.1`, and `libzstd.so.1` (`pg_test_timing = 62.89 ns/loop`, `93.72% < 1 µs`). Explicit `Sv39` `2 MiB` HugePages (`THP=never`) + `10GB` `shared_buffers` boosts `Scale 1000` (`~15 GB`) RO TPS **`+92.0%`** (`14,730 → 28,280 TPS`, peaking at **`38,605 RO / 5,448 RW TPS`** at `c=32` and **`52,130 RO / 6,092 RW TPS`** on `Scale 100`), **`wal_compression = lz4`** beats `zstd` by **`+13.1%`** while cutting NVMe WAL writes **`3.78×`** to protect DRAM-less pSLC headroom, and **`io_combine_limit = 512kB`** leverages K3's `1,024 KiB` NVMe `MDTS` with zero Bitmap cliff (`985.9 MiB/s` Seq / `794.9 MiB/s` Bitmap). Sustained 180 s multi-checkpoint OLTP (`S1000 c=16`, `3` checkpoints, `1.13M` buffers written in `50 ms` sync) held **`4,809.77 TPS`** (`0` failed, PyArrow `p99 = 4.986 ms`).
* **Zero-Warning NFS-Ganesha `V6.5` (`6.5-8`, NFSv4.2 `READ_PLUS` Fixed, `RPC_Ioq_ThrdMax=128`):** Verified `0` `EIO` faults under Linux `6.6+` NFSv4.2 `READ_PLUS` (`Minor_Versions = 0, 1, 2;`). Overrides Ubuntu 26.04's `/etc/default/nfs-ganesha` `OPTIONS=` precedence cleanly via `ExecStart=`, moves `MaxRead/MaxWrite/PrefRead/PrefWrite` into `EXPORT` (`0` config warnings), pairs `Btrfs compress=zstd:1` with `RPC_Ioq_ThrdMax = 128` (`1M W 112.0 MiB/s`, `1M R 112.1 MiB/s [-41.0% p99]`, `4K RR 23,167 IOPS [+36.4%]`, `stat 3,380.7 /s [+87.1%]`), enforces `MemoryHigh=4G` (`high=0`), and masks `rpcbind`/`nfs-ganesha-lock` (`:111` closed).
* **`PigeonCoop` (`eb7e1d0`, `GORISCV64=rva23u64`) Zero-Drop CTD Hub:** Pure-Go embedded `mochi-mqtt` hub on `:1884` (`max_conns=32, min_conns=6, queue_size=131072, batch_size=4000, flush_interval=50ms, GOMEMLIMIT=512MiB`) lifts zero-drop ingestion **`+50.0%`** (`16,000 → 24,000 ev/s`, `359,996/359,996 = 100.00%`), peak commit rate **`+67.9%`** (`16,822 → 28,249 ev/s`), cuts `16k` end-to-end `p99` **`-84.1%`** (`229.65 → 36.56 ms` @ `29.7 MiB` RSS), and passes 120 s sustained `20,000 ev/s` (`2,400,013/2,400,013 = 100.00%`, `45.4 MiB` RSS).
* **Race-Car Footprint, Cold-Boot & `13/13 [PASS]` Day-1 ORT:** Strips Ubuntu 26.04 from **`583 → 510` packages (`-73`)** and **`1,901 → 1,031 MiB` rootfs (`-45.8%`)**, cuts 10 s quiescent idle cycles **`-79.4%`** (`1,525.4M → 313.7M`), cold-boots in **`22.572 s`** (`multi-user.target` in `10.951 s`, `0` failed units), passes **`13/13 [PASS]` Day-1 ORT** (`ORT-06 = 0`), and captures a fail-closed audited 4Kn UEFI Golden Image (`[BRAKERRAK:AUDIT:OK]`).

*For the complete bare-metal experimental methodology, burst vs. sustained post-SLC exhaustion trace, rejected experiments, seven root-cause postmortems, and cross-drive/board portability caveats, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe Gen3 ×4 / 1GbE Topology & Dual-Cluster IRQ Map

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | Milk-V Jupiter 2 (`SpacemiT K3 Pico-ITX`) | SPI NOR OpenSBI + EDK2 UEFI + GRUB, headless Ubuntu 26.04.1 LTS (`Linux 6.18.3-9-spacemit-generic`, `PREEMPT_DYNAMIC`, `HZ=250`) |
| **CPU Complex** | **16 Harts:** `8× SpacemiT X100 @ 2.15 GHz` + `8× SpacemiT A100 @ 1.80 GHz` | `X100` (`CPUs 0–7`, 2× `4 MiB` Cluster L2, `rva23u64` + RVV 1.0); `A100` (`CPUs 8–15`, 2× `1 MiB` L2 + `3 MiB` TCM); locked `performance` |
| **System Memory** | `31.3 GiB` LPDDR5 (`32,856,000 kB` usable; `512 MiB` CMA, `32 MiB` SWIOTLB) | `CONFIG_HUGETLBFS=y` → `5,420 × 2 MiB` `Sv39` HugePages (`10.59 GiB`), `THP=never` (`16 GB` SKU scales to `2,200` HugePages / `4GB` SB) |
| **OS Boot Media** | `128 GB` Onboard `4Kn` UFS (`/dev/sda`, `YMUS8B5TH1A1C1`, UEFI GPT) | `sda1` ESP, `sda3` `ext4` `/` (`noatime,nodiratime,commit=60`), `mq-deadline`, `rqa=2`, `ra=1024 KiB`, `power/control=on` (`811.4 MiB/s` seq read) |
| **Tier 0 Payload NVMe** | `WD_BLACK SN770 1TB` (`15b7:5017`, FW `731100WD`, `nvme0n1`, `sn750` cohort) | PCIe Gen3 ×4 (`8.0 GT/s`), native **`4Kn` (`4096 B`)**, `MDTS=8` (`1,024 KiB`), `32 MiB` HMB (`8× 4 MiB`), `APST=0/PS0`, `none`, `rqa=2`, `ra=512 KiB` |
| **Dual-LVM Layout (`vg_braker`)** | `931.51 GiB` VG (`4 MiB` PE alignment, `nvme-direct`) | `lv_pgdata` (`419.18 GiB`, `45%VG`, `4Kn` XFS `/mnt/nvme_pgdata`), `lv_nfsvault` (`279.45 GiB`, `30%VG`, `4Kn` Btrfs `zstd:1` `/mnt/nfs_vault`), `232.88 GiB` (`25%VG`) elastic reserve |
| **Primary Network (`end0`)** | Onboard 1GbE `dwmac-spacemit-ethqos` (`1000Mb/s` Full, `2×2` ch) | `bbr`, `mq+fq`, `1024/1024` rings, `rx-usecs=16` (hw `15`), `EEE=off`, `GRO=on`, `4 MiB` TCP, `IRQ 43 → CPU 1`, `RPS=0005` (`CPUs 0,2`), `RFS=32768`; secondary `enP2p1s0` (RTL8127 10GbE) `NO-CARRIER` |
| **Telemetry & Cooling** | `spacemit_thermal` (7 zones) + `cros_ec_fan1` + NVMe SMART (`nvme-cli`) | Idle `31.0 °C` SoC, `27 °C` NVMe, `1,720 RPM`; 390 GB post-SLC peak `37 °C` NVMe (`48 °C` S1); Triple-Play peak `34.0 °C` SoC / `29 °C` NVMe (`0` T1/T2 throttles) |

### Dual-Cluster 8-Hart X100 IRQ Isolation Map (Verified Under 60 s Duplex Triple-Play)

| X100 Cluster & Hart | Dedicated Subsystem Role | Verified 60 s Triple-Play IRQ Delta |
| :--- | :--- | :--- |
| **Cluster 0 — `CPU 0`** | `end0` RPS Softirq (`0005`) + `nvme0q1` MSI-X | `nvme0q1`: `26,957` (`0` NIC hardirq, `0` UFS) |
| **Cluster 0 — `CPU 1`** | **`end0` 1GbE Hardirq (`IRQ 43`)** + `nvme0q2` MSI-X | **`end0`: `2,101,841`** (`100.0%` on `CPU 1`), `nvme0q2`: `6,971` |
| **Cluster 0 — `CPU 2`** | `end0` RPS Softirq (`0005`) + `nvme0q3` MSI-X | `nvme0q3`: `24,815` (`0` NIC hardirq, `0` UFS) |
| **Cluster 0 — `CPU 3`** | **Onboard `4Kn` UFS (`IRQ 22: ufshcd`)** + `nvme0q0` / `nvme0q4` | **`ufshcd`: `143`** (`100.0%` on `CPU 3`), `nvme0q4`: `26,478` |
| **Cluster 1 — `CPUs 4–7`** | **Isolated Compute (`PG18` / `Ganesha` / `PigeonCoop`)** + `nvme0q5..q8` | `nvme0q5..q8`: `26,050 / 26,202 / 27,842 / 27,156` (**`0` NIC, `0` UFS, `0` RPS!**) |

---

## 3. Eight-Layer `BrakerBox-Jupiter2:BlackDrive` Tuning Stack

All eight layers are compiled and verified idempotently (`21/21 [SKIP]` Pass 2, `14/14 [OK]` `verify`, explicit `rollback`) in [brakerbox-jupiter2-blackdrive.sh](../../../../../../src/deeptune/brakerbox-jupiter2-blackdrive.sh):

1. **Prior-Edition Scrub & Kernel / GRUB / Sysctl Layer:** Scrubs stale `blaisebox-jupiter2-a100` overlays, ensures `lvm2-monitor`/`lvm2-lvmpolld`/`dm-event`/`blk-availability` remain unmasked, sets IPv4-first `/etc/gai.conf`, auto-loads `tcp_bbr`, `sch_fq`, `xfs`, `btrfs`, `dm_mod`, blacklists unused `pvrsrvkm`, `snd_soc_es8326`, `rtw89_*` Wi-Fi, and Bluetooth, enforces `GRUB_TIMEOUT=1` + `transparent_hugepage=never` (`/etc/default/grub.d/95-brakerbox-jupiter2-blackdrive.cfg`), and converges `/etc/sysctl.d/96-brakerbox-jupiter2-blackdrive.conf` (`vm.nr_hugepages = 5420` [2200 on 16GB SKU], `64M/256M` dirty bytes, `swappiness=1`, `vfs_cache_pressure=50`, `min_free_kbytes=131072`, `bbr`, `fq`, **`4 MiB` TCP buffers**, `rps_sock_flow_entries=32768`, `tcp_slow_start_after_idle=0`).
2. **PostgreSQL 18.7 `io_uring` + `Sv39` HugePages + VIP QoS:** `/etc/postgresql/18/main/conf.d/99-z-brakerbox-jupiter2-blackdrive.conf` (`shared_buffers = 10GB` [4GB on 16GB], `huge_pages = on`, `huge_page_size = 2MB`, `effective_cache_size = 22GB`, `work_mem = 64MB`, `maintenance_work_mem = 2GB`, `io_method = io_uring`, `io_workers = 6`, `io_max_concurrency = 128`, `effective_io_concurrency = 200`, `io_combine_limit = 512kB`, `io_max_combine_limit = 512kB`, `wal_compression = lz4`, `max_connections = 250`, `max_worker_processes = 12`, `max_parallel_workers = 8`, `max_parallel_workers_per_gather = 4`, `track_io_timing = on`, `jit = off`) + VIP QoS (`CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`).
3. **Dual-Media NVMe + `4Kn` UFS Udev & Endurance:** `/etc/udev/rules.d/61-brakerbox-jupiter2-blackdrive-storage.rules` strictly writes `add_random=0` BEFORE `read_ahead_kb` (Linux `6.18` `blk-sysfs` requirement): `nvme*n*` (`none / rqa=2 / ra=512 KiB`) and `sd[a-z]` non-rotational UFS (`mq-deadline / rqa=2 / ra=1024 KiB`), plus NVMe `APST=0/PS0`, UFS `power/control=on` + `noatime,nodiratime,commit=60`, Btrfs `compress=zstd:1`, and `64M` `journald` cap.
4. **Zero-Warning NFS-Ganesha `V6.5` (`ExecStart=` Override):** Renders `/etc/ganesha/ganesha-blackdrive.conf` (`Minor_Versions = 0, 1, 2;`, `RPC_Ioq_ThrdMax = 128`, `NParts = 17`, `Entries_HWMark = 65536`, `DIRECTORY_SERVICES`, `1 MiB` `MaxRead/MaxWrite/PrefRead/PrefWrite` inside `EXPORT`), overrides `ExecStart=` directly in `95-brakerbox-jupiter2-blackdrive.conf` (bypassing Ubuntu 26.04 `/etc/default/nfs-ganesha` `OPTIONS=` while keeping stock `/etc/ganesha/ganesha.conf` intact for RVDK Pass-2 `[SKIP]`), enforces `MemoryHigh=4G`, and masks `rpcbind.socket`, `rpcbind.service`, and `nfs-ganesha-lock.service` (`:111` closed).
5. **`PigeonCoop` (`eb7e1d0`) Batching & QoS:** Converges `max_conns=32`, `min_conns=6`, `queue_size=131072`, `batch_size=4000`, `flush_interval="50ms"`, `gpu=false`, `npu=false`, `GOMEMLIMIT=512MiB`, `MemoryHigh=512M`, and disables redundant `pigeoneer.service`.
6. **Race-Car Package, Doc & Service Trim:** Installs `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`, pins all K3 boot/firmware (`linux-image-6.18.3-9-spacemit-generic`, `opensbi-spacemit`, `u-boot-spl-spacemit`, `esos-spacemit`, `spacemit-ec-firmware`, `grub-efi-riscv64`) and DataBroker packages, purges GCC/G++/Binutils/`*-dev`/sanitizers, legacy `postgresql-19`, `fio`/`iperf3`/Ceph/Gluster, and `man-db`, and masks 16 idle timers/services while strictly preserving LVM2 units.
7. **Cycle-Free Boot-Persistent Runtime Tune Service (`brakerbox-jupiter2-blackdrive-tune.service`):** Uses `DefaultDependencies=no` ordered strictly `After=local-fs.target network-online.target multi-user.target spacemit-k3-irq-affinity.service rvdk-jupiter2-net-tune.service rvdk-thp-tune.service` so BlackDrive settings deterministically win after upstream RVDK units with zero ordering cycles on our unit.
8. **Built-In Drift Verification & Reversible Rollback:** Supports `check [--pre-forge]`, `apply [--dry-run]`, `status`, `verify` (`14` live runtime assertions), and `rollback`.

---

## 4. Reference Telemetry & Benchmarks (`2027-01-01` Characterization Log)

> **Testbed & Methodology Note:** All local NVMe/UFS/Btrfs `fio` ablations, the 340 GiB post-SLC exhaustion trace, and the 54-pass cold-cache PostgreSQL 18.7 `io_method` showdown (`N = 3`, `seed = 20270101`) executed directly on bare-metal `Milk-V Jupiter 2` (`SpacemiT K3 Pico-ITX`, `Linux 6.18.3-9-spacemit-generic`, `31.3 GiB` LPDDR5, `128 GB` `4Kn` UFS + PCIe Gen3 ×4 `WD_BLACK SN770 1TB` `4Kn` Dual-LVM). All remote network (`iperf3`), OLTP (`pgbench`), NFSv4.2 (`fio` + metadata), `PigeonCoop` MQTT firehose, and Triple-Play contention runs were driven over switched 1GbE from an external RISC-V `Milk-V Titan` load generator (`UltraRISC UR-DP1000`, 8× OoO @ `2.0 GHz`, `64 GiB` DDR4 ECC). All PostgreSQL showdown & 180 s soak percentiles were aggregated via `pyarrow`.

### A. 1GbE `end0` (`dwmac-spacemit-ethqos`, `2×2` ch) Network Ablation
| Profile (`Milk-V Titan` → `end0`) | Config (`cc / qdisc`, rings, `rx-usecs`, `EEE`, `RPS`, `rmem`) | Ping RTT (`min / avg / max / mdev`) | 1-Stream `IN / OUT` | 4-Stream Bidir (`IN / OUT / AGG`) | Retr (`IN/OUT`) | Verdict |
| :--- | :--- | :--- | :--- | :--- | :---: | :--- |
| `N0` Stock | `cubic / pfifo_fast`, `512`, `132`, `on`, `0000`, `4M` | `0.214 / 0.222 / 0.522 / 0.030 ms` | `943.84 / 941.31` | `935.88 / 932.37 / 1,868.25 Mbps` | `0 / 0` | Baseline |
| `N1` RVDK | `bbr / mq+fq`, `1024`, `31`, `on`, `000e`, `8M` | `0.119 / 0.127 / 0.327 / 0.020 ms` | `943.61 / 940.97` | `937.09 / 922.45 / 1,859.54 Mbps` | `0 / 0` | `000e` hits `CPU 3` UFS |
| **`N2a` Winner** | **`bbr / mq+fq`, `1024`, `15 (16)`, `off`, `0005`, `4M`** | **`0.104 / 0.116 / 0.196 / 0.018 ms`** | **`943.09 / 941.36`** | **`937.61 / 924.66 / 1,862.28 Mbps`** | **`0 / 0`** | **Selected:** `-47.7%` avg / `-62.5%` max RTT, `0` drops |
| `N2b` `8M` | `bbr / mq+fq`, `1024`, `15`, `off`, `0005`, `8M` | `0.103 / 0.124 / 0.204 / 0.027 ms` | — | `904.98 / 924.85 / 1,829.83 Mbps` | `0 / 0` | Exceeds `4 MiB` L2 (`-32.6` IN) |
| `N2c` `rx=32` | `bbr / mq+fq`, `1024`, `32`, `off`, `0005`, `8M` | `0.121 / 0.420 / 1.626 / 0.394 ms` | — | `619.52 / 927.46 / 1,546.98 Mbps` | `0 / 0` | Rejected: `3.6×` RTT spike |
| `N2d` `000d` | `bbr / mq+fq`, `1024`, `15`, `off`, `000d`, `8M` | `0.104 / 0.347 / 1.275 / 0.339 ms` | — | `934.07 / 924.88 / 1,858.95 Mbps` | `0 / 0` | Rejected: `CPU 3` UFS collision |
| `N3` `16M` | `bbr / mq+fq`, `1024`, `15`, `off`, `0005`, `16M` | `0.102 / 0.111 / 0.193 / 0.012 ms` | `943.13 / 941.37` | `598.35 / 927.56 / 1,525.91 Mbps` | `0 / 751` | Rejected: L2 thrash (`-36%` IN) |
| `N4` `RPS=0` | `bbr / mq+fq`, `1024`, `15`, `off`, `0000`, `16M` | `0.583 / 1.076 / 2.446 / 0.269 ms` | `307.43 / 941.37` | `937.93 / 924.95 / 1,862.88 Mbps` | `0 / 0` | Rejected: `9.3×` RTT spike |

### B. Dual-Media Storage: Burst Ceilings vs. Sustained 340 GiB Post-SLC Exhaustion
* **NVMe `WD_BLACK SN770 1TB` (`4Kn` XFS `/mnt/nvme_pgdata`, `APST=0/PS0`, `none / rqa=2 / ra=512K`):**
  * **Idle-Wake (`2.5 s` idle → `4K O_DIRECT` Read):** `APST=1 (PS4)` `829.2 µs` → **`APST=0 (PS0)` `196.8 µs` (`-76.3%`, `4.21×` faster)**.
  * **`rq_affinity` Ablation (`4K RandRead QD=32×4`):** `rqa=1` `167,531 IOPS` (`654.4 MiB/s`, `p99 1,019.9 µs`) → **`rqa=2` `332,142 IOPS` (`1,297.4 MiB/s`, `+98.3%`, `p99 518.1 µs` [`-49.2%`])**; `8K RandWrite QD=32×2` `+3.3%` (`926.8 → 957.7 MiB/s`).
  * **Burst Ceilings (SLC):** `1M SeqRead` **`3,141.3 MiB/s`** | `1M SeqWrite` **`3,117.1 MiB/s`** | `128K SeqRead` `2,628.1 MiB/s` | `128K SeqWrite` `1,988.4 MiB/s` | Buffered SeqRead (`ra=512K`) **`2,064.5 MiB/s`** (`p999 350.2 µs`, `-35.7%` vs `128K`) | `8K RandRead` `124,078 IOPS` (`969.4 MiB/s`) | `8K RandWrite` `122,584 IOPS` (`957.7 MiB/s`).
  * **Sustained Post-SLC Exhaustion Trace (`340 GiB` continuous stream → TLC steady state, `390 GB` total written):**
    * Dynamic pSLC cache absorbed `340 GiB` at **`2,746.8 MiB/s`** (`p99 6.13 ms`, `p999 6.46 ms`).
    * Immediate post-SLC TLC steady-state `1M SeqWrite (30 s)` dropped **`-75.7%` to `666.8 MiB/s`** (`p99 96.99 ms` [`15.8×`], `p999 233.83 ms` [`36.2×`]).
    * WAL `8K fdatasync=8` dropped **`-41.2%`** (`133.8 → 78.7 MiB/s`); WAL `8K fdatasync=1` dropped `-7.3%` (`17.9 → 16.6 MiB/s`); `8K 70/30` write `p99` rose **`13.9×`** (`536.6 → 7,438.3 µs`).
    * Peak NVMe thermals across `390 GB` written: **`37 °C` composite / `48 °C` Sensor 1 controller / `33 °C` Sensor 2 NAND**, **`0` T1 / `0` T2 thermal throttles**.
* **Onboard `4Kn` UFS (`/dev/sda3`, `YMUS8B5TH1A1C1`):** `none / rqa=2 / ra=512K` (`702.3 MiB/s` seq, `4,933 R / 2,112 W IOPS` mixed `4K 70/30`, read `p99 4,293 µs`) → **`mq-deadline / rqa=2 / ra=1024K / power=on`: `811.4 MiB/s` (`+15.5%`), `8,802 R / 3,749 W IOPS` (`+77.8%`), read `p99 2,802 µs` (`-34.7%`)**.
* **Btrfs Vault (`/mnt/nfs_vault`, `1 GiB` 50%-comp + `end_fsync=1`):** **`zstd:1` `498.2 MiB/s`** vs. `zstd:3` `496.6 MiB/s` and `lzo` `490.8 MiB/s`.

### C. PostgreSQL 18.7 Ablations, Sustained Multi-Checkpoint Soak & 54-Pass Showdown
* **Timer Precision (`pg_test_timing -d 3`):** **`62.89 ns/loop`** (`93.72% < 1 µs`, `4.96×` faster than P550).
* **Post-Checkpoint `wal_compression` (`Scale 100`, `c=16`, `30 s`):** `zstd` `4,308.01 TPS` (`161.61 MiB` WAL) | `off` `4,930.12 TPS` (`932.27 MiB` WAL) | **`lz4` Winner: `4,874.12 TPS (+13.1% vs. zstd, 3.283 ms)`, `246.56 MiB` WAL (`3.78×` reduction)**.
* **`shared_buffers × Sv39 HugePages` (`Scale 1000` `~15 GB`, `c=16`, init `254.45 s`):** `6GB HP=on` `4,334.3 RW / 19,257.8 RO` | `8GB HP=off` `2,842.4 RW / 14,730.4 RO` | `8GB HP=on` `2,431.0 RW / 27,264.9 RO` (`+85.1%`) | **`10GB HP=on (5,420×2MB)` Winner: `4,368.42 RW (3.663 ms) / 28,280.36 RO (0.566 ms, +92.0% vs. 4K)`**.
* **Remote OLTP Sweeps (`pgbench -M prepared` from `Milk-V Titan`, `10GB / 5420 HP / lz4`):**
  * `Scale 100` (init `28.22 s`): `c=1` `455.5 / 2,526.8` | `c=4` `1,760.5 / 12,506.9` | `c=8` `3,446.3 / 24,121.8` | `c=16` `5,100.3 / 42,760.4` | **`c=32` Peak: `6,092.34 TPS RW (5.252 ms) / 52,129.93 TPS RO (0.614 ms)`**.
  * `Scale 1000` (`~15 GB`): `c=8` `3,043.8 / 17,505.3` | `c=16` `4,666.3 / 31,854.4` | **`c=32` Peak: `5,448.15 TPS RW (5.874 ms) / 38,605.03 TPS RO (0.829 ms)`** | `c=64` `5,005.5 / 33,645.2`.
* **Sustained Multi-Checkpoint 180 s OLTP Soak (`Scale 1000`, `c=16`, `checkpoint_timeout=60s`):** **`4,809.77 TPS`** (`864,873` txns, `0` failed, `3` timed checkpoints, `1,129,201` buffers written, `50 ms` sync time), PyArrow (`43,262` samples): **`p50 = 3.226 ms / p95 = 4.370 ms / p99 = 4.986 ms / p999 = 6.019 ms / max = 10.818 ms`**, NVMe `27 °C` (`41 °C` S1), `0` throttles.
* **Canonical 50M-Row (`11 GB`, `LOGGED`) Seed:** `141 s` insert (`354.6k rows/s`) + `36 s` B-Tree (`1.389M keys/s`) + `38 s` `VACUUM FREEZE` = **`215 s` (`3m 35s`)**.
* **`io_combine_limit` 4-Point Cold-Cache Ablation (`io_uring`, `eic=32`):** `64kB` (`11,291.3 / 9,739.0 ms`) | `128kB` (`10,929.8 / 9,744.7 ms`) | `256kB` (`10,742.8 / 9,831.6 ms`) | **`512kB` Winner (`10,708.3 ms [985.9 MiB/s] / 9,744.3 ms [794.9 MiB/s]`, zero Bitmap cliff)**.

#### 54-Pass `N = 3` Cold-Cache `io_method` + `O_DIRECT` Showdown (`seed = 20270101`, PyArrow P50)
| Method & `eic` | Bitmap Heap Scan (`991,433` blks) P50 (`σ`) | Bitmap `MiB/s` / `IPC` / `ctx` / `L1d` | Parallel Seq Scan (`1,351,354` blks) P50 (`σ`) | Seq `MiB/s` / `IPC` / `ctx` / `L1d` |
| :--- | :--- | :--- | :--- | :--- |
| `sync eic=0` | `24,629.09 ms` (`50.8`) | `379.3` / `0.59` / `240.4k` / `0.21B` | **`10,105.21 ms`** (`136.3`) | **`1,026.8` / `1.02` / `15.6k` / `0.69B`** |
| `sync eic=16` | `20,633.37 ms` (`50.6`) | `372.2` / `0.64` / `18.1k` / `0.24B` | `10,592.18 ms` (`34.6`) | `980.3` / `0.98` / `18.0k` / `0.50B` |
| `sync eic=32` | `20,795.54 ms` (`95.8`) | `369.4` / `0.64` / `18.1k` / `0.25B` | `10,684.75 ms` (`47.4`) | `972.1` / `0.98` / `17.4k` / `0.49B` |
| `worker eic=16` | `9,545.59 ms` (`24.0`) | `796.6` / `0.55` / `599.5k` / `0.28B` | `10,244.46 ms` (`19.6`) | `1,013.4` / `0.84` / `149.9k` / `0.55B` |
| **`worker eic=32`** | **`9,444.13 ms` (`10.5`, `2.61×`)** | **`805.3` / `0.55` / `582.4k` / `0.28B`** | `10,289.77 ms` (`22.7`) | `1,008.9` / `0.84` / `149.8k` / `0.57B` |
| `io_uring eic=16` | `11,481.04 ms` (`24.9`) | `664.5` / `0.56` / `964.3k` / `0.29B` | `11,111.55 ms` (`71.2`) | `935.0` / `0.84` / `75.8k` / `0.52B` |
| **`io_uring eic=32` (Default)** | **`10,334.34 ms` (`70.7`, `2.38×`)** | **`736.7` / `0.55` / `870.6k` / `0.30B`** | `10,900.93 ms` (`19.5`) | `953.3` / `0.84` / `88.7k` / `0.51B` |
| **`io_uring + O_DIRECT eic=16`** | `15,125.06 ms` (`35.8`) | `506.0` / `0.57` / **`16.1k`** / **`0.15B`** | **`10,673.44 ms`** (`36.2`) | **`973.0` / `0.92` / `10.0k` (`-93.3%`!) / `0.53B`** |
| `io_uring + O_DIRECT eic=32` | `15,051.96 ms` (`116.0`) | `508.6` / `0.57` / **`16.4k` (`-98.1%`!)** / **`0.14B` (`-53.3%`!)** | `10,806.47 ms` (`53.9`) | `961.4` / `0.92` / **`9.5k`** / `0.49B` |

### D. NFS-Ganesha `V6.5`, `PigeonCoop` Firehose & Triple-Play Contention
* **NFS-Ganesha `V6.5` (`6.5-8`, `Milk-V Titan`, `NFSv4.2 nconnect=4`, `0` `READ_PLUS` EIO, `MemoryHigh=4G` `high=0`):**
  * Stock RVDK (`zstd:3`, 7 warnings): `1M W 111.6 MiB/s (p99 92.80 ms)` | `1M R 111.5 MiB/s (p99 125.30 ms)` | `4K RR 16,984 IOPS (p99 11.47 ms)` | `4K SyncW 1,243 IOPS` | `create 272.6 / stat 1,807.4 / unlink 521.9 /s`.
  * **Tuned (`zstd:1`, `RPC_Ioq_ThrdMax=128`, `0` warnings, `:111` closed):** **`1M W 112.0 MiB/s (p99 84.41 ms)`** | **`1M R 112.1 MiB/s (p99 73.92 ms, -41.0%)`** | **`4K RR 23,167 IOPS (+36.4%, p99 6.26 ms)`** | **`4K SyncW 1,617 IOPS (+30.1%, p99 3.56 ms)`** | **`create 461.3 (+69.2%) / stat 3,380.7 (+87.1%) / unlink 1,069.0 (+104.8%) /s`**.
* **`PigeonCoop` (`eb7e1d0`, `rva23u64`, `16` authenticated clients from `Milk-V Titan`, NTP skew `0.10 ms`):**
  * Stock (`16/2, q=16384, b=250, 100ms`): zero-drop ceiling `16,000 ev/s` (`p99 229.65 ms`), peak `16,821.8 ev/s`.
  * **Tuned `B4000` (`32/6, q=131072, b=4000, 50ms, GOMEMLIMIT=512MiB`):** **Zero-drop ceiling `24,000 ev/s` (`359,996/359,996 = 100.00%`, `+50.0%`, `54.0 MiB` RSS)**; **Peak `28,248.6 ev/s` (`+67.9%`)**; `16k` `p99` slashed **`-84.1%`** (`229.65 → 36.56 ms`, `29.7 MiB` RSS); **120 s sustained `20,000 ev/s`: `2,400,013/2,400,013 (100.00%)`, `45.4 MiB` RSS**; 5 s 32-client unthrottled flood (`1,055,232` events @ `211k/s`): backpressure capped RSS at `53.6 MiB`, zero OOM, immediate recovery.
* **Triple-Play Simultaneous Contention (`Scale 1000` PG `c=16` RW + `NFSv4.2 nconnect=4` + `8,000 ev/s` `PigeonCoop`):**
  * **60 s Duplex:** **`777.27` PG TPS (`p99 29.11 ms`)** + **`201.0 MiB/s` duplex NFS (`108.7 R / 92.3 W`)** + **`480,000/480,000` (`100.00%`) `PigeonCoop`** (`36.3 MiB` RSS), `0` NIC drops, `0` Ganesha `MemoryHigh`, `100%` Cluster-0/1 IRQ isolation, `34.0 °C` SoC / `27 °C` NVMe, `0` throttles.
  * **45 s Egress:** **`1,142.70` PG TPS (`p99 21.02 ms`)** + **`110.5 MiB/s` NFS Read** + **`360,000/360,000` (`100.00%`) `PigeonCoop`** (`30.3 MiB` RSS), `0` drops, `34.0 °C` SoC / `27 °C` NVMe, `0` throttles.

### E. Race-Car Trim, Cold Boot, Day-1 ORT & Golden Image Summary
* **Race-Car Footprint:** `583 → 510` packages (`-73`), `1,901 → 1,031 MiB` rootfs (`-870 MiB`, `-45.8%`; `1,137 MiB` post-reboot w/ fresh logs), 10 s idle PMU cycles slashed **`-79.4%`** (`1,525.4M → 313.7M`, page faults `-97.9%`), `0%` post-trim regression (`PG S100 4,742.1 RW / 41,330.7 RO`, `NFS 112.0 W / 112.1 R`, `PigeonCoop 24k 100.00%`, Triple-Play Duplex `750.37 TPS + 202.3 MiB/s NFS + 100.00% Coop [p99 164.3 ms]`, Egress `1,142.94 TPS + 110.6 MiB/s NFS + 100.00% Coop`).
* **Cold Boot & Day-1 ORT:** **`22.572 s`** cold boot (`4.366 s` kernel + `4.481 s` initrd + `13.724 s` userspace; `multi-user.target` `10.951 s`, `0` failed units), **`21/21 [SKIP]`** Pass-2 idempotency, **`14/14 [OK]`** live `verify`, and **`13/13 [PASS]`** Day-1 ORT (`ORT-06_KERNEL_BUS_HEALTH = 0`, `31.0 °C` idle, `1,720 RPM`).
* **Golden Appliance Image:** `drewvlabs-brakerbox-jupiter2-blackdrive-ubuntu-26.04-riscv64.img.zst` — **`293 MiB`** `zstd -19 -T0` compressed (`2,982 MiB` raw 4Kn UEFI GPT, `995 MiB` sysprepped ext4 across `33,277` files, `9.83%` ratio, `[BRAKERRAK:AUDIT:OK]`, SHA-256 `c2477f704b5dee808c5b5ea3fdc27c55ceb0921f478bf0859daeeb2c0013ac4d`; pinned in [src/images/brakerbox/jupiter2-blackdrive/media.json](../../../../../../src/images/brakerbox/jupiter2-blackdrive/media.json)).

---

## 5. Installation & Deployment

### Option A — Flash the Pre-Built Race-Car 4Kn UEFI Golden Image
```bash
# 1. Flash onto onboard 4Kn UFS or a dedicated 4Kn UEFI boot drive
brakerrak flash jupiter2-blackdrive nvme <disk> --from-staging --ssh-key auto

# 2. SSH in as default user 'braker' (password: raktime! -> change immediately with passwd),
#    then activate the dedicated M.2 NVMe (4Kn Dual-LVM + fresh PG 18.7 + Ganesha V6.5 + PigeonCoop):
sudo brakerrak init-payload
sudo brakerrak deeptune --role brakerbox --tune blackdrive verify
sudo brakerrak ort --stage day1-post-forge
```

### Option B — Converge an Existing Ubuntu 26.04 Milk-V Jupiter 2 Node from Scratch
```bash
# Full BrakerBox-Jupiter2:BlackDrive convergence (Dual-LVM 4Kn NVMe + PG 18.7 + Ganesha V6.5 + Mosquitto + Race-Car trim)
sudo brakerrak --role brakerbox --tune blackdrive --nvme-dev /dev/nvme0n1 --subnet 192.0.2.0/24

# Verify Pass-2 idempotency (21/21 [SKIP]) and live 14/14 runtime assertions
sudo bash /usr/local/share/brakerrak/engine/src/deeptune/brakerbox-jupiter2-blackdrive.sh apply
bash /usr/local/share/brakerrak/engine/src/deeptune/brakerbox-jupiter2-blackdrive.sh verify

# Cold reboot & validate 13/13 Day-1 Operational Readiness Test (ORT)
sudo systemctl reboot
sudo brakerrak ort --stage day1-post-forge
```

### Reference `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-Jupiter2:BlackDrive Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-jupiter2"
TARGET_ARCH="riscv64"
TARGET_BOARD="spacemit-k3"
TARGET_TAG="jupiter2"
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
