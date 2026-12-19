<div align="center">

# BrakerBox-RV2:BlackDrive

*Hyper-Tuned Single-NVMe Orange Pi RV2 (SpacemiT K1 / Ky X1) Edge Data Broker Build*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-RV2:BlackDrive`** as a compact, low-power, single-NVMe edge data broker and Continuous Telemetric Documentation (CTD) hub built around the **[Orange Pi RV2](http://www.orangepi.org/html/hardWare/computerAndMicrocontrollers/details/Orange-Pi-RV2.html)** (`SpacemiT K1 / Ky X1`, 8× 2-Wide In-Order `X60` harts @ `1.6 GHz`, `8GB` LPDDR4X) running its root OS on microSD (`mmcblk0`) paired with a dedicated **1TB `WD_BLACK SN7100`** M.2 NVMe payload SSD (`nvme0n1`, PCIe Gen2 ×2).

Within the `BrakerRak` Build Editions taxonomy, **`BlackDrive`** is the canonical single-NVMe edge data broker edition. On the dual-M.2 Orange Pi RV2, the primary M.2 slot hosts the native `4Kn` Dual-LVM payload NVMe while the secondary M.2 slot (which may physically house a Hailo-8L NPU on lab hardware) is kept **strictly inactive** via kernel module blacklisting, `install /bin/false` directives, and PCI unbind guards so 100% of CPU, RAM, and PCIe budget belongs to transactional data brokering.

Every tuning layer is derived from bare-metal silicon counters and ablation runs (documented step-by-step in [tuning-process.md](./tuning-process.md)):
* **MicroSD OS + Dedicated Native `4Kn` Dual-LVM Payload NVMe:** Separates OS boot/journal traffic (`mmcblk0p1` ext4 with 64M journald cap) from the `WD_BLACK SN7100` (`nvme0n1`, `64 MiB` HMB active, formatted native **`4Kn` 4096B LBA**), provisioned into `vg_braker` (`XFS` for PostgreSQL + `Btrfs zstd:1` for NFSv4 + 25% online elastic reserve).
* **PostgreSQL 18.7 (`io_uring` + `Sv39` 2MB HugePages + `wal_compression = lz4`):** Native `rv64gcv_zba_zbb_zbc_zbs` build linked against `liburing`, tuned for dual 4-hart `512 KB` L2 clusters (`io_combine_limit = 256kB`, `io_max_combine_limit = 512kB`, `max_worker_processes = 16`, `max_connections = 150`, strict `huge_pages = on` backed by `1,167` × 2MB `Sv39` HugePages = `2.28 GiB`). Switching `wal_compression` from `zstd` to `lz4` unlocked **`+12.6%` post-checkpoint OLTP TPS** on in-order `X60` silicon.
* **Silicon-Aware `x1_emac` Network Unlock (`GRO=off` + Cluster-1 IRQ/RPS + Layer-4 `tc` QoS):** Profiling exposed two SpacemiT K1 NIC traps—32-bit DMA `swiotlb` bounce copies across the `2 GiB DMA32 / 6 GiB Normal` memory split and software TCP checksum (`do_csum`) NAPI saturation under `GRO=on`. Disabling `GRO` (`ethtool -K end0 gro off`), steering `end0` PLIC IRQ 87 to **`CPU 7`** (Cluster 1), restricting RPS strictly to intra-Cluster-1 **`rps_cpus=70`** (`CPUs 4–6`, sharing `512 KB L2_1` with `CPU 7` while leaving Cluster 0 `L2_0` clean for `CPU 0` NVMe MSI), and enforcing `tc htb + fq_codel + cls_flower` lifted 1-stream TX **`+31.5%`**, lifted 4-stream duplex RX **`+101%`** vs. `GRO=on` (`+63%` vs. stock RVDK) with **`84×` fewer retransmits** than cross-cluster RPS, and boosted contested OLTP TPS **`+32.8%`**.
* **Warning-Free Userspace NFS-Ganesha `6.5` (`FSAL_VFS`) over `Btrfs zstd:1`:** Replaces deprecated RVDK config keys, sizes `RPC_Ioq_ThrdMax = 64` for `512 KB` L2 locality, caps cgroup memory cleanly at `MemoryHigh=2G`, and switches Btrfs from `zstd:3` to `zstd:1`—delivering a **`2.85×` (`+185%`)** speedup on compressible 1 MiB streaming writes while holding full `112.2 MiB/s` (`117.7 MB/s`) 1GbE wire-rate reads.
* **`PigeonCoop` Unified CTD Hub:** Pure-Go (`CGO_ENABLED=0`, `GORISCV64=rva22u64`, `12 MiB` static binary) embedded `mochi-mqtt` broker (`:1883`) writing into `pigeons_ctd` as least-privilege `ctd_ingestor`, sustaining **`~7,500 rows/s`** real-time binary `COPY` ingestion and **`10,000 ev/s`** zero-drop bursts at `53.5 MiB` RSS (`7.9 MiB` idle).

---

## 2. Hardware, PCIe Topology & Memory Map

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | Orange Pi RV2 (`ky x1 orangepi-rv2 board`) — SpacemiT K1 / Ky X1 | Compact 89×56 mm SBC, U-Boot + OpenSBI on 16 MiB QSPI NOR (`mtd0–5`), Debian Trixie (`Linux 6.6.63-ky`, headless `multi-user.target`) |
| **CPU Complex** | 8× SpacemiT `X60` Cores @ `1.6 GHz` (`performance` governor) | 2-Wide In-Order, dual 4-hart clusters (`cpu0–3` Cluster 0, `cpu4–7` Cluster 1), single `cpufreq` `policy0`, `Sv39` MMU |
| **ISA Profile** | `rv64imafdcv_zicbom_zicboz_zicond_zicsr_zifencei_zihpm_zba_zbb_zbc_zbs_zfh_zkt_sscofpmf_sstc_svinval_svnapot_svpbmt` | RVA22 + 256-bit RVV 1.0 vector engine + full bitmanip (`Zba/Zbb/Zbc/Zbs`) + `Sscofpmf` hardware PMU (`cycles`, `instructions`, `L1d`, `dTLB` active via `riscv-pmu-sbi`) |
| **Cache Hierarchy** | 32KB L1I + 32KB L1D (per hart) / 2× 512KB Shared Cluster L2 (16-way) / **No L3/SLC** | 64B cache lines; only `1 MB` aggregate L2 across dual clusters makes intra-cluster IRQ/RPS/worker locality critical |
| **System Memory** | 8GB LPDDR4X-2666 (`7.65 GiB` / `8,024,488 kB` usable) | Split physical map: `2 GiB DMA32` (`0x0000_0000–0x7FFF_FFFF`) + 2 GiB MMIO hole + `6 GiB Normal` (`0x1_0000_0000–0x2_7FFF_FFFF`); `2.28 GiB` (`1,167 × 2MB` `Sv39` HugePages) locked to PG 18.7 |
| **Boot / Root OS** | 64GB microSD (`mmcblk0p1`, `59.5 GiB` ext4, `noatime`) | Dedicated to root OS & logs (`64M` journald cap); physically isolated from payload NVMe I/O queues |
| **Tier 0 (Hot Payload)** | 1TB `WD_BLACK SN7100` (`nvme0n1`, `15b7:5045`, FW `7615M0WD`) | M.2 M-Key (`0001:00:00.0`, `pcie@ca400000`, PCIe Gen2 ×2 `5.0 GT/s ×2`), DRAM-less with **`64 MiB` HMB active**, formatted native **`4Kn` (`4096B` LBA, `lbaf=1`)**, `MDTS=7` (`512 KiB`) |
| **Secondary M.2 Slot** | `pcie@ca800000` (`0002:00:00.0`, optional Hailo-8L M.2) | **Strictly inactive** in `BlackDrive` (`hailo_pci` / `hailo1x_pci` blacklisted + `/bin/false` + PCI unbind guard; `lsmod` and `/dev/hailo*` empty) |
| **Primary Network** | Onboard 1GbE `x1_emac` (`end0`, `cac80000.ethernet`, 32-bit DMA) | `1000Mb/s` Full Duplex, `rx/tx-checksumming: off [fixed]`, **`GRO=off`**, PLIC IRQ 87 steered to **`CPU 7`**, intra-Cluster-1 RPS **`0x70`**, `RFS=32768`, `tc htb + fq_codel` |
| **Hardware Telemetry** | `cluster0_thermal` (`hwmon0`/`tz0`), `cluster1_thermal` (`hwmon1`/`tz1`), `nvme smart-log` | Dual-cluster die temps (`34.5/34.8 °C` quiescent idle; `52–57 °C` 60s saturation) + NVMe composite/Sensor 1 temps (`25–35 °C`) |

> [!WARNING]
> **Thermal Profile & CPU Cooling Recommendation:** The compact Orange Pi RV2 (`SpacemiT K1 / Ky X1`) runs noticeably on the warmer side under sustained all-core compute—climbing `+15–18 °C` inside 60 seconds of Triple-Play saturation (`39–42 °C` → `56–57 °C`) and running even warmer during extended 8-hart builds or `zstd -19` image compression compared to larger actively cooled platforms like `Milk-V Titan` (`42.5 °C` peak). For continuous 24/7 production `BrakerBox-RV2:BlackDrive` deployments, plan on an upgraded CPU cooling solution (larger finned heatsink, quality thermal interface, and dedicated 5V active airflow across both the Ky X1 SoC and M.2 NVMe bay) to preserve generous thermal margin.

### PCIe Gen2 ×2 Bus, Memory-Split & Interrupt Topology Note
* **`0001:00:00.0` (`pcie@ca400000`, `LnkSta 5.0 GT/s ×2`):** Connects the `WD_BLACK SN7100 1TB` (`MaxPayload 128B`, `MaxReadReq 512B`, practical payload ceiling **`~834 MB/s`**). The SN7100 dynamically locks **`64 MiB` of LPDDR4X via NVMe Host Memory Buffer (HMB)** for its FTL mapping table. All 9 NVMe MSI queues (`nvme0q0..q8`, IRQs `77, 79–86`) funnel onto **`CPU 0` (Cluster 0)**.
* **`x1_emac` 32-Bit DMA & Cluster-1 Isolation:** Because the SpacemiT K1 places `6 GiB` of RAM above `4 GiB` (`Zone Normal`) while `x1_emac` uses a 32-bit DMA mask, Ethernet RX/TX descriptors allocated above `4 GiB` route through Linux's `swiotlb` bounce buffer (`swiotlb=65536`). Furthermore, `x1_emac` has no hardware TCP/IP checksum offload (`rx-checksumming: off [fixed]`) and kernel `6.6.63-ky` disables `CONFIG_TCP_CONG_BBR` (`cubic`/`reno` only). Steering `end0` PLIC IRQ 87 to **`CPU 7` (Cluster 1)** with `GRO=off` and `rps_cpus=70` (`CPUs 4,5,6`) keeps all NIC hardirq, `swiotlb` bounce copies, and software checksums inside Cluster 1's `512 KB L2_1` while leaving Cluster 0's `512 KB L2_0` dedicated to `CPU 0` NVMe MSI completions (`499,751` `end0` IRQs on `CPU 7` and `0` on `CPU 0` verified under 60s Triple-Play load).

---

## 3. Storage, Kernel, Network & Service Tuning Stack

All six layers below are compiled into the idempotent Edition DeepTune script [`src/deeptune/brakerbox-rv2-blackdrive.sh`](../../../../../src/deeptune/brakerbox-rv2-blackdrive.sh) and applied automatically via `sudo brakerrak --role brakerbox --tune blackdrive`.

### A. Native `4Kn` (`4096`-Byte) NVMe Alignment, Dual-LVM & QSPI Guard
Factory `WD_BLACK SN7100` drives ship in `512e` (`lbaf 0: lbads:9`) mode. `rvdk mods/nvme-4kn --with-nfs-lv` switches `/dev/nvme0n1` to native **`4Kn` (`lbaf 1: ms:0 lbads:12 rp:0x1`)**, aligns the LVM Physical Volume on a `4 MiB` boundary (`--dataalignment 4m`), and provisions **`vg_braker` (`931.51 GiB`)**:

| Logical Volume | Allocation | Filesystem & Verified Mount Options | Mountpoint & Role |
| :--- | :--- | :--- | :--- |
| **`/dev/vg_braker/lv_pgdata`** | 45%VG (~419 GiB) | **XFS (`4Kn`)** `rw,noatime,nodiratime,attr2,inode64,logbufs=8,logbsize=256k,sunit=64,swidth=512,noquota` | `/mnt/nvme_pgdata` — PostgreSQL 18.7 `PGDATA`, WAL, and `pigeons_ctd` ledger |
| **`/dev/vg_braker/lv_nfsvault`** | 30%VG (~279 GiB) | **Btrfs** `rw,noatime,compress=zstd:1,ssd,discard=async,space_cache=v2` | `/mnt/nfs_vault` — NFS-Ganesha `6.5` exported vault (`zstd:1` delivers `2.85×` faster compressible writes vs. `zstd:3`) |
| **Unallocated VG Reserve** | 25%VG (`232.88 GiB`) | Raw LVM extents | Zero-downtime `brakerrak storage [grow-psql\|grow-nfs\|autotune]` & CoW benchmark snapshots |

* **NVMe Block Queue Rule (`/etc/udev/rules.d/60-brakerbox-nvme-tune.rules`):** Sets `scheduler=none`, `rq_affinity=2` (forces completions onto the submitting cluster's `512 KB` L2), `add_random=0`, and `read_ahead_kb=256` (`add_random` placed before `read_ahead_kb` for Linux 6.12+ sysfs reset safety).
* **LVM QSPI `mtdblock` Filter (`/etc/lvm/lvm.conf`):** Adds `global_filter = [ "r|^/dev/mtdblock.*|", "a|.*|" ]` so LVM tools never probe `/dev/mtdblock5` past the SpacemiT `x1_qspi` 16 MiB memory-mapped read boundary (`-85.7%` reduction in boot/runtime `x1_qspi_supports_op` kernel bus errors).

### B. Kernel VM, `x1_emac` `GRO=off`, Cluster-1 IRQ/RPS & Layer-4 `tc` QoS
* **Bounded Dirty Writeback (`/etc/sysctl.d/96-brakerbox-rv2-blackdrive.conf`):** Caps writeback with deterministic byte thresholds suited for `8GB` RAM + microSD OS (`vm.dirty_background_bytes = 33554432` [32 MB], `vm.dirty_bytes = 134217728` [128 MB], `vm.dirty_writeback_centisecs = 100`, `vm.dirty_expire_centisecs = 500`, `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 65536`). Configures `cubic` + `fq_codel`, `8 MiB` TCP buffers (`rmem_max`/`wmem_max`), `tcp_slow_start_after_idle = 0`, `netdev_max_backlog = 8192`, and `rps_sock_flow_entries = 32768`. Transparent HugePages remain `never` (`rvdk-thp-tune.service`).
* **Boot-Persistent `x1_emac` Tuning (`brakerbox-rv2-net-tune.service`, ordered strictly `After=network-online.target multi-user.target spacemit-k1-irq-affinity.service`):**
  * Executes `ethtool -K end0 gro off` so software TCP checksums fan across RPS cores instead of pegging the single NAPI core at `100% %soft`.
  * Steers `end0` PLIC IRQ 87 → **`CPU 7`** and sets intra-Cluster-1 RPS **`rps_cpus=70`** (`CPUs 4–6`), `rps_flow_cnt=32768`.
  * Installs **`tc htb + fq_codel + cls_flower`** (`960 Mbit` root `r2q 2500`): VIP class `1:10` (`prio 0`, `fq_codel target 2ms`) for PostgreSQL `:5432`, `PigeonCoop` `:1883`, and SSH `:22`; Bulk class `1:20` (`prio 2`, `fq_codel target 5ms`) for NFS-Ganesha `:2049`.

### C. PostgreSQL 18.7 `io_uring` Drop-In (`99-z-brakerbox-rv2-blackdrive.conf`)
Layered after RVDK's baseline drop-in (protected by `CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`):
* **Async I/O Engine:** `io_method = io_uring`, `io_workers = 6`, `io_max_concurrency = 64`, `effective_io_concurrency = 64`, `maintenance_io_concurrency = 32`, **`io_combine_limit = 256kB`**, `io_max_combine_limit = 512kB` (`SN7100 MDTS=7`), `track_io_timing = on`.
* **Memory & Strict `Sv39` 2MB HugePages (`8GB` RAM):** `shared_buffers = 2GB`, `huge_pages = on`, `huge_page_size = 2MB`, backed by `vm.nr_hugepages = 1167` (`1,117` exact pages computed via `postgres -C shared_memory_size_in_huge_pages` + `50`-page margin = `2.28 GiB`, preserving `vm.hugetlb_shm_group`), `effective_cache_size = 4GB`, `work_mem = 16MB`, `maintenance_work_mem = 512MB`.
* **Dual-Cluster Concurrency & WAL:** `max_connections = 150`, `max_worker_processes = 16`, `max_parallel_workers = 8`, `max_parallel_workers_per_gather = 4` (1 full 4-hart `512 KB` L2 cluster), `max_parallel_maintenance_workers = 4`, `jit = off`, **`wal_compression = lz4`**, `wal_buffers = 16MB`, `wal_writer_delay = 20ms`, `wal_writer_flush_after = 1MB`, `min_wal_size = 1GB`, `max_wal_size = 4GB`, `checkpoint_timeout = 15min`, `checkpoint_completion_target = 0.9`, `bgwriter_delay = 50ms`, `bgwriter_lru_maxpages = 250`, `bgwriter_lru_multiplier = 3.0`.

### D. Userspace NFS-Ganesha `6.5` V2 Tuning (`/etc/ganesha/ganesha.conf`)
* Eliminates all Ganesha `6.5` config warnings (removes deprecated `Nb_Worker`, adds explicit `Protocols = 4;` inside `CLIENT`, sets valid `Chunks_HWMark = 1024` / `Chunks_LWMark = 256` respecting Ganesha `6.5`'s `Chunks_LWMark = 1000` default validation).
* Right-sizes `RPC_Ioq_ThrdMax = 64` (prevents 161-thread L2 cache thrashing on `X60`), `RPC_Max_Connections = 256`, `NFSV4 { Graceless = true; Minor_Versions = 0, 1, 2; }` (enabling seamless `vers=4.2` for Linux `<= 6.17` clients and `vers=4.0` fallback for Linux `7.0+` clients affected by Ganesha `6.5`'s unimplemented `OP_GET_DIR_DELEGATION`), `MDCACHE { NParts = 17; Entries_HWMark = 32768; Chunks_HWMark = 1024; Chunks_LWMark = 256; Dir_Chunk = 128; }`, and `EXPORT`-scoped `1 MiB` transfers (`MaxRead`/`MaxWrite`/`PrefRead`/`PrefWrite = 1048576`, `Attr_Expiration_Time = 60`).
* Cgroup v2 yield drop-in (`CPUWeight=30`, `IOWeight=25`, `MemoryHigh=2G`) caps Ganesha cleanly below PostgreSQL's memory footprint without triggering `memory.high` write stalls.

### E. `PigeonCoop` Unified CTD Hub (`/etc/pigeoncoop/pigeoncoop.toml`)
* Provisioned with `--no-mqtt` so `PigeonCoop`'s pure-Go embedded `mochi-mqtt` broker owns TCP `:1883` directly with fail-closed `pigeoneer-<node_id>` client-ID scoping (`CONNACK 0x05` verified) and least-privilege `ctd_ingestor` PostgreSQL RBAC.
* Tuned ingestion batcher for 8-hart `X60` / `8GB` RAM: `max_conns = 24`, `min_conns = 4`, `queue_size = 131072`, `batch_size = 4000`, `flush_interval = "50ms"`, `GOMEMLIMIT=256MiB`, cgroup balanced tier (`CPUWeight=100`, `IOWeight=100`, `MemoryHigh=256M`).

### F. "Race Car" Appliance Trim & Hailo-8L Strict Inactivity
Everything not directly required by `BrakerBox-RV2:BlackDrive` is stripped cleanly and idempotently inside [`src/deeptune/brakerbox-rv2-blackdrive.sh`](../../../../../src/deeptune/brakerbox-rv2-blackdrive.sh), cutting microSD rootfs consumption **`-40.4%` (`1.5 GiB` → `916 MiB`)**, trimming boot time **`39 s` → `34 s`**, leaving only **12 running system services**, and reducing exposed network listeners to **4 TCP ports** (`:22`, `:5432`, `:2049`, `:1883`):
* **Hailo-8L Complete Deactivation & Purge:** Enforces `/etc/modprobe.d/95-brakerbox-rv2-hailo-disable.conf` (`blacklist` + `install /bin/false`), unbinds any `0x1e60` PCI function, and purges stale autoload/udev rules plus leftover HailoRT binaries/libraries/firmware (`/usr/local/bin/hailortcli`, `/usr/local/lib/libhailort*`, `/usr/lib/firmware/hailo`).
* **Non-RV2 Service & Timer Masking:** Masks `rpcbind.socket`, `rpcbind.service`, and `nfs-ganesha-lock.service` (NFSv4-only eliminates port `111` completely), `orangepi-hardware-optimize.service` (stops OrangePi scripts from clobbering NVMe schedulers or stalling `basic.target`), `orangepi-hardware-monitor.service`, `orangepi-firstrun-config.service`, `bootsplash-*`, `dnsmasq`, `hostapd`, `console-setup`, `keyboard-setup`, `lm-sensors`, `systemd-pstore`, `blk-availability`, `getty@tty1` (keeps UART `serial-getty@ttyS0`), `cron`, and `dpkg-db-backup`/`sysstat-rotate`/`xfs_scrub_all` timers (keeps `fstrim.timer` and `logrotate.timer`).
* **Package, Locale, Doc & Firmware Trim:** Installs `cloud-guest-utils` (`growpart`) for automatic first-boot microSD expansion, enforces `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`, purges non-RV2 packages (`v4l-utils`, `hostapd`, `dnsmasq`, `wireless-tools`, `isc-dhcp-client`, `python3-pip`, `man-db`, `groff-base`, `console-setup*`, `keyboard-configuration`, `xkb-data`, `lm-sensors`, `fio` + Ceph `librados2`/`librbd1` + GlusterFS libs, `binutils*`, and compile-only toolchain), removes non-English locales, docs/manpages, factory media (`/usr/local/test.mp4`, `/opt/*.deb`, `/boot/*.bmp`), stale unused microSD PostgreSQL cluster (`/var/lib/postgresql/18/main` once verified active on `/mnt/nvme_pgdata`), and `62 MiB` of unrelated Wi-Fi/BT/VPU/x86/foreign-SoC firmware while **strictly preserving SpacemiT K1 RCPU firmware (`/usr/lib/firmware/esos.elf`, `103 KB`)**, `rtl_nic`, and `regulatory.db*`.
* **MicroSD Wear Protection:** Caps persistent `systemd-journald` at `64M` (`32M` runtime).

---

## 4. Reference Telemetry & Benchmarks (`2026-12-19` Characterization Log)

> **Testbed & Methodology Note:** All local storage and PostgreSQL 18.7 cold-cache ablations were executed directly on bare-metal `Orange Pi RV2` (`Linux 6.6.63-ky riscv64`, `8GB` LPDDR4X, microSD OS + `1TB WD_BLACK SN7100` PCIe Gen2 ×2 `4Kn` XFS). All remote network, OLTP (`pgbench`), NFSv4 (`fio` + metadata), `PigeonCoop` MQTT firehose, and simultaneous Triple-Play contention tests were driven over a switched LAN from a physically separate x86_64 `MuleBox` load generator (`Intel Core i9-9900K` 8C/16T, `32GB` DDR4, `2.5GbE` NIC) into the RV2's onboard `1GbE` `end0`.

### A. NVMe Storage Microbenchmarks: Raw `512e` vs. Raw `4Kn` vs. Mounted `4Kn` XFS (`fio`, `O_DIRECT`)

Evaluated on the M.2 PCIe Gen2 ×2 `WD_BLACK SN7100 1TB` (`nvme0n1`, `64 MiB` HMB, `numjobs=4`, `15s` steady-state + `3s` ramp, pre-conditioned):

| Workload (`bs`, engine, `QD×jobs`) | Raw `512e` (`nvme0n1`) | Raw `4Kn` (`nvme0n1`) | Mounted `4Kn` XFS (`/mnt/nvme_pgdata`, Tuned Queue) | Notes |
| :--- | :--- | :--- | :--- | :--- |
| **4K Rand Read (`io_uring`, `64×4`)** | 823.5 MB/s (201,041 IOPS, p99 3,228 µs) | **823.7 MB/s (201,072 IOPS, p99 3,195 µs)** | — | **4.39×** higher IOPS than `psync`; saturates Gen2 ×2 at 4K |
| **4K Rand Read (`psync`, `1×4`)** | 202.4 MB/s (49,417 IOPS, p99 101 µs) | 187.6 MB/s (45,797 IOPS, p99 117 µs) | — | Synchronous syscall ceiling per thread |
| **4K Rand Write (`io_uring`, `64×4`)** | 770.1 MB/s (187,997 IOPS, p99 2,114 µs) | **775.2 MB/s (189,238 IOPS, p99 2,114 µs)** | — | HMB-backed SLC cache saturation |
| **8K Rand Read (`io_uring`, `64×4`)** | 728.4 MB/s (88,899 IOPS, p99 5,276 µs) | 723.2 MB/s (88,265 IOPS, p99 5,210 µs) | **829.2 MB/s (101,208 IOPS, p99 8.98 ms)** | PostgreSQL 8KB page size saturates Gen2 ×2 on 4Kn XFS |
| **8K Rand Write (`io_uring`, `64×4`)** | 808.0 MB/s (98,610 IOPS, p99 3,949 µs) | **807.5 MB/s (98,558 IOPS, p99 3,359 µs)** | **751.8 MB/s (91,755 IOPS, p99 4.05 ms)**\* | **`-14.9%` raw p99 in `4Kn`**; `-5.7%` XFS p99 via `rq_affinity=2` (`93.1%` of raw; \*pre-written extents vs. `4,917 IOPS` unwritten `fallocate` trap) |
| **8K 70/30 RandRW (`io_uring`, `64×4`)** | 416.8 / 179.2 MB/s (72,742 IOPS) | 415.6 / 178.8 MB/s (72,543 IOPS) | **363.7 / 156.2 MB/s (63,441 IOPS, p99 12.26 / 7.57 ms)** | `-6.0%` read p99 via `rq_affinity=2` |
| **128K Seq Read (`io_uring`, `32×4`)** | 834.0 MB/s (6,355 IOPS, p99 23.20 ms) | **834.0 MB/s (6,355 IOPS, p99 23.46 ms)** | **833.7 MB/s (p99 23.20 ms)** | **`99.96%` of raw PCIe Gen2 ×2 ceiling** |
| **128K Seq Write (`io_uring`, `32×4`)** | 822.2 MB/s (6,265 IOPS, p99 20.32 ms) | **821.8 MB/s (6,261 IOPS, p99 20.32 ms)** | **819.9 MB/s (p99 22.15 ms)** | **`99.8%` of raw**, `-3.4%` p99 via `rq_affinity=2` |

---

### B. Network, `GRO=off` & Dual-Cluster IRQ/RPS Ablation (`end0` 1GbE `x1_emac`)

Measured from the x86_64 `MuleBox` (`2.5GbE`) into `DevBox-RV2` (`1GbE`, post-PG18 HugePages active with `swiotlb` bounce traffic):

| Configuration (`end0`, `cubic + fq_codel`, `8 MiB` TCP) | 1-Stream TX (into RV2) | 1-Stream RX (from RV2) | 4-Stream TX (into RV2) | 4-Stream Bidir (In / Out / Agg.) | Bidir Retrans (In) | Key Finding |
| :--- | ---: | ---: | ---: | :--- | ---: | :--- |
| **`GRO=on`, `IRQ=7`, `RPS=00`** *(unspread NAPI)* | 663 Mbps | 941 Mbps | 647 Mbps | 157 / 724 (**881 Mbps**) | — | Software `do_csum` pegs single NAPI core at `100% %soft` |
| **`GRO=on`, `IRQ=1`, `RPS=0e`** *(stock RVDK)* | 728 Mbps | 941 Mbps | 709 Mbps | 194 / 719 (**913 Mbps**) | — | `GRO` forces checksum before RPS; Cluster 0 collides with NVMe |
| **`G1`: `GRO=off`, `IRQ=7`, `RPS=70`, `RFS=0`** | **872 Mbps** | **941 Mbps** | 807 Mbps | 303 / 821 (**1,124 Mbps**) | — | `+31.5%` 1-stream TX; `0.162 ms` mean LAN ping RTT |
| **`G2`: `GRO=off`, `IRQ=7`, `RPS=70`, `RFS=32768` *(Selected)*** | **836–872 Mbps** | **941 Mbps** | **820 Mbps** | **316 / 833 (1,149 Mbps)** | **91** | **`+101%` bidir RX vs. `GRO=on`, `+63%` vs. RVDK; `84×` fewer retransmits than `G3`**, `0.126 / 0.213 / 0.402 ms` RTT |
| **`G3`: `GRO=off`, `IRQ=7`, `RPS=7e`, `RFS=32768`** *(cross-cluster)* | 828 Mbps | 941 Mbps | 831 Mbps | 328 / 827 (1,155 Mbps) | 7,637 | Cross-cluster `L2_1 ↔ L2_0` bounce spikes retransmits `84×` (`34,705` on 1-stream TX) |
| **`G4`: `GRO=off`, `IRQ=1`, `RPS=0c`, `RFS=0`** *(Cluster 0)* | 790 Mbps | 941 Mbps | 793 Mbps | 306 / 818 (1,124 Mbps) | — | Collides with `CPU 0` NVMe MSI inside `512 KB L2_0` |

---

### C. PostgreSQL 18.7 50M-Row Seed, `io_combine_limit`, 72-Pass Showdown & `wal_compression` Ablation

#### 1. Canonical 50,000,000-Row Deterministic Seed (`brakerrak bench seed --rows 50000000 --workers 8`)
* **Table Footprint:** `50,000,000` LOGGED rows (`10 GB` heap, `339 MB` B-Tree scatter index, `11 GB` total = `1,351,354` 8KB pages — **`5.5×` `shared_buffers`**).
* **Parallel Insert (8 workers):** **`378 s`** (**`132,275 rows/sec`** sustained LOGGED write + `md5()`).
* **Parallel B-Tree Index Build:** **`234 s`** (**`213,675 keys/sec`**).
* **`VACUUM (FREEZE, ANALYZE)` + `CHECKPOINT`:** **`113 s`** (total end-to-end build: **`12m 21s`**).

#### 2. `io_combine_limit` Cold-Cache Ablation (`io_method = io_uring`, `eic = 64`)
| `io_combine_limit` | Parallel Seq Scan (`50M` rows) | Scattered Bitmap Heap Scan | Delta vs. PG 18 Default (`128kB`) |
| :--- | ---: | ---: | :--- |
| `128kB` *(PG 18 default)* | 26,562.72 ms | 30,463.83 ms | Baseline |
| **`256kB` *(BlackDrive Default)*** | **25,823.18 ms** | **30,153.46 ms** | **`-2.8%` Seq Scan / `-1.0%` Bitmap Scan (fastest bitmap)** |
| `512kB` *(SN7100 `MDTS=7` ceiling)* | **25,358.29 ms** | 30,548.91 ms | `-4.5%` Seq Scan / `+0.3%` Bitmap Scan (over-fetch penalty) |

#### 3. 72-Pass 3-Way `io_method` + `O_DIRECT` Cold-Cache Showdown (`N = 3` Randomized Iterations, `seed = 20261219`)
Captured via `brakerrak bench showdown --iterations 3 --concurrencies 16,32,64 --sync-zero-baseline --io-workers 6 --work-mem 16MB --randomize-order --seed 20261219` (60 buffered passes + 12 `--with-direct-io` passes) with full `riscv-pmu-sbi` hardware PMU telemetry (`IPC`, `L1-dcache-load-misses`, `dTLB-load-misses`), aggregated via `src/benchmarks/analyze_showdown.py` (`pyarrow`):

| Workload & Metric (P50 across `N = 3` cold passes) | `sync (eic=0)` | `sync (eic=64)` | `worker (6, eic=64)` | `io_uring (eic=64)` | `io_uring + O_DIRECT (eic=64)` |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Bitmap Scan Exec Time (P50, ms)** | 53,060.78 | 53,635.82 | **24,015.96** *(σ 131.9)* | **30,468.48** *(σ 51.8)* | 40,081.23 *(σ 530.8)* |
| **Bitmap Scan Speedup vs. `sync (eic=0)`** | 1.00× | 0.99× | **2.21×** | **1.74×** | 1.32× |
| **Bitmap Scan NVMe Read (MiB/s)** | 173.6 | 142.5 | **313.5** | 270.5 | 189.9 |
| **Bitmap Scan Backend I/O Wait (ms)** | 34,548.2 | 14,415.2 | **1,532.5** | 5,329.9 | 5,462.7 |
| **Bitmap Scan IPC / Context Switches** | 0.28 / 260,721 | 0.29 / 28,465 | 0.24 / 724,407 | 0.27 / 777,989 | **0.28 / 24,988** *(-96.8%)* |
| **Bitmap Scan L1d Misses / dTLB Misses** | 269.7M / 270.0M | 313.2M / 326.3M | 383.3M / 354.2M | 364.6M / 353.7M | **250.5M (-31.3%) / 291.6M (-17.5%)** |
| **Bitmap Scan Die Peak Temp (°C)** | 40.0 °C | 42.0 °C | 47.0 °C | 45.0 °C | **42.0 °C** |
| **Seq Scan Exec Time (P50, ms)** | 29,223.86 | 29,853.66 | **25,882.11** *(eic=32: 25,418.8)* | **26,578.28** *(eic=32: 26,058.8)* | 26,705.92 *(σ 103.7)* |
| **Seq Scan Speedup vs. `sync (eic=0)`** | 1.00× | 0.98× | **1.13×** *(eic=32: 1.15×)* | **1.10×** *(eic=32: 1.12×)* | 1.09× |
| **Seq Scan NVMe Read (MiB/s)** | 352.9 | 345.5 | **397.2** *(eic=32: 404.3)* | 387.1 *(eic=32: 394.5)* | 385.4 |
| **Seq Scan Backend I/O Wait (ms)** | 25,476.0 | 26,168.6 | **533.8 (-97.9%)** | 6,314.3 | 6,249.2 |
| **Seq Scan IPC / Context Switches** | 0.43 / 23,136 | 0.42 / 22,756 | 0.40 / 117,467 | 0.42 / 96,294 | **0.47 (+11.9%) / 15,293 (-84.1%)** |

* **Cross-Board Milestone vs. `BrakerBox-P550`:** Despite costing a fraction of an ATX workstation board and running 2-wide in-order harts over PCIe Gen2 ×2, `BrakerBox-RV2:BlackDrive` **beats `BrakerBox-P550` (`ESWIN EIC7700X`) on 50M-row cold scattered bitmap scans**—completing buffered `io_uring` in **`30.47 s`** vs. `35.01 s` (**`13.0%` faster**) and `worker (6)` in **`24.02 s`** vs. `28.53 s` (**`15.8%` faster**) while running at only **`45–52 °C`**!
* **Hardware PMU Verification of `O_DIRECT`:** `riscv-pmu-sbi` directly proves what bypassing Linux's page cache saves on `X60` silicon: on bitmap scans, `io_uring + O_DIRECT` eliminates `io-wq` fallback and double-buffering—cutting context switches **`-96.8%` (`777,989 → 24,988`)**, L1-dcache misses **`-31.3%` (`364.6M → 250.5M`)**, and dTLB misses **`-17.5%` (`353.7M → 291.6M`)**; on sequential scans, it lifts hardware IPC **`+11.9%` (`0.42 → 0.47`)** and drops context switches **`-84.1%`**. Buffered `io_uring` remains the production default for `2.21× / 1.74×` cold-read parity with `51.8 ms` repeatability and warm page-cache safety.

#### 4. `wal_compression` Post-Checkpoint Full-Page-Image (FPI) Ablation (`Scale 100`, `c=32`, 30s)
| `wal_compression` Setting | Post-Checkpoint TPC-B RW TPS | Avg Latency | Delta vs. `zstd` |
| :--- | ---: | ---: | :--- |
| `zstd` *(stock RVDK default)* | 1,087.5 TPS | 29.425 ms | Baseline (CPU-bound FPI compression on in-order X60) |
| **`lz4` *(Selected BlackDrive Default)*** | **1,224.3 TPS** | **26.137 ms** | **`+12.6%` TPS / `-11.2%` latency** while preserving WAL compression & NAND endurance |
| `off` *(uncompressed)* | 1,259.0 TPS | 25.417 ms | `+15.8%` TPS, but sacrifices FPI WAL volume reduction on DRAM-less TLC NAND |

---

### D. Remote PostgreSQL 18.7 OLTP Concurrency Sweeps (`pgbench -M prepared` over 1GbE LAN)

Executed remotely from the x86_64 `MuleBox` load generator (`TCP :5432`, `scram-sha-256`):

#### 1. Scale 100 (`10M` rows, `~1.5 GB` — fits inside `2GB` `shared_buffers`; initialized in `93.41 s`)
| Clients (`-c`) | Threads (`-j`) | TPC-B Read-Write TPS (30s) | RW Avg Latency | Select-Only (`-S`) TPS (20s) | RO Avg Latency |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1 | 179.2 TPS | 5.581 ms | 1,338.1 TPS | **0.747 ms** |
| 8 | 8 | 1,179.2 TPS | 6.784 ms | 7,743.7 TPS | 1.033 ms |
| **16 *(RO Peak)*** | 16 | 1,271.3 TPS | 12.585 ms | **9,465.4 TPS** | **1.690 ms** |
| **32 *(RW Peak)*** | 16 | **1,287.8 TPS** | **24.849 ms** | 9,118.0 TPS | 3.510 ms |
| 64 | 16 | 1,263.1 TPS | 50.668 ms | 8,993.1 TPS | 7.117 ms |

#### 2. Scale 500 (`50M` rows, `~7.5 GB` — **`3.75×` `shared_buffers`**, NVMe `io_uring`-bound, `wal_compression=lz4`; initialized in `411.74 s`)
| Clients (`-c`) | Threads (`-j`) | TPC-B Read-Write TPS (45s) | RW Avg Latency | Select-Only (`-S`) TPS (30s) | RO Avg Latency |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 8 | 8 | 1,130.3 TPS | 7.077 ms | 6,029.1 TPS | 1.327 ms |
| **16 *(RO Peak)*** | 16 | 1,209.1 TPS | 13.233 ms | **6,360.4 TPS** | **2.516 ms** |
| **32 *(RW Peak)*** | 16 | **1,214.0 TPS** | **26.359 ms** | 5,943.6 TPS | 5.384 ms |
| 64 | 16 | 1,193.0 TPS | 53.644 ms | 5,838.0 TPS | 10.963 ms |

* Even at **`Scale 500` (`7.5 GB`, `3.75×` `shared_buffers`)**, `BrakerBox-RV2:BlackDrive` retains **`94.3%`** of its in-memory `Scale 100` write peak (`1,214.0` vs. `1,287.8 TPS`), confirming that `4Kn` XFS + `io_uring` + `wal_compression = lz4` keeps NVMe eviction nearly transparent under active OLTP concurrency.

---

### E. Remote NFS-Ganesha `6.5` Vault Performance (`rsize/wsize=1MiB`, `nconnect=4`)

Mounted on the x86_64 `MuleBox` (`vers=4.0,proto=tcp,rsize=1048576,wsize=1048576,nconnect=4,noatime,hard`), `20s` steady-state + `3s` ramp per workload:

| Workload (`fio libaio` / Python metadata) | Stock RVDK Ganesha `6.5` (`zstd:3`, unbounded `2.4G+` RAM) | Attempt V1 (`zstd:1`, `RPC_Ioq=256`, `MemoryHigh=1G`) | **Final V2 (`zstd:1`, `RPC_Ioq=64`, `MemoryHigh=2G`)** | V2 Verified Outcome |
| :--- | :--- | :--- | :--- | :--- |
| **1M Seq Write (50% Compressible, `QD=16×1`)** | 19.6 MiB/s (20.6 MB/s, p99 935.3 ms) | 57.2 MiB/s (p99 708.8 ms) | **55.9 MiB/s (58.6 MB/s, p99 534.8 ms)** | **`2.85×` (`+185%`) faster & `-42.8%` p99** via `zstd:1` |
| **1M Seq Write (Incompressible, `QD=16×1`)** | 111.4 MiB/s (116.8 MB/s, p99 438.3 ms) | 77.4 MiB/s (p99 1,652.6 ms — *throttled*) | **103.8 MiB/s (108.8 MB/s, p99 497.0 ms)** | `+34.1%` & `-70%` p99 vs. V1; strictly bounded `<= 2G` RAM |
| **1M Seq Read (`QD=16×1`)** | 112.2 MiB/s (117.7 MB/s, p99 145.8 ms) | 112.3 MiB/s (p99 147.9 ms) | **112.2 MiB/s (117.7 MB/s, p99 181.4 ms)** | **Full 1GbE wire rate (`117.7 MB/s`)** |
| **4K Rand Read (`QD=32×4`)** | 51.4 MiB/s (13,148 IOPS, p99 15.93 ms) | 44.1 MiB/s (11,278 IOPS, p99 18.74 ms) | **51.2 MiB/s (13,102 IOPS, p99 15.79 ms)** | Full recovery (`+16.2%` vs. V1) & `-0.9%` p99 |
| **4K Rand Write (`QD=32×4`)**\* | 5.9 MiB/s (1,511 IOPS, p99 158.3 ms) | 6.1 MiB/s (1,545 IOPS, p99 152.0 ms) | **5.2 MiB/s (1,314 IOPS, p99 152.0 ms)** | \*Sync `FILE_SYNC4` Btrfs CoW ceiling (OLTP belongs on 4Kn XFS at 91.8k IOPS) |
| **8K 70/30 RandRW (`QD=32×4`)** | 20.0 / 8.6 MiB/s (3,655 IOPS, W p99 194.0 ms) | 20.1 / 8.7 MiB/s (3,679 IOPS, W p99 206.6 ms) | **20.8 / 9.0 MiB/s (3,804 IOPS, W p99 137.4 ms)** | **`+4.1%` agg. IOPS & `-29.2%` write p99** |
| **Metadata (`1,000 × 4KB` files)** | 170.8 create/s · 2,134.1 stat/s · 462.7 unlink/s | 171.0 · 1,771.3 · 464.8 | **172.7 create/s · 1,756.8 stat/s · 460.2 unlink/s** | **Zero Ganesha `6.5` config warnings** |

> [!NOTE]
> **Linux `7.0+` Client Compatibility Note:** Linux `7.0` enables NFSv4.1/4.2 Directory Delegations (`nfsv4.directory_delegations=Y`) by default and sends `OP_GET_DIR_DELEGATION`, to which Debian Trixie's `NFS-Ganesha 6.5` responds `NFS4ERR_OP_ILLEGAL` (`-EREMOTEIO` on directory `statx`/`openat`). Because `BrakerBox-RV2:BlackDrive` enables `Minor_Versions = 0, 1, 2;`, Linux `<= 6.17` clients negotiate `vers=4.2` natively while Linux `7.0+` clients mount reliably via `-o vers=4.0,rsize=1048576,wsize=1048576,nconnect=4` (or `vers=4.2` with `nfsv4.directory_delegations=0` on the client).

---

### F. Remote `PigeonCoop` High-Velocity MQTT → PostgreSQL 18.7 `COPY` CTD Firehose

Driven remotely from the x86_64 `MuleBox` across `16` concurrent authenticated `pigeoneer-<node_id>` publishers sending JSON `core.CTDPayload` events (`~300 B` each) over TCP `:1883` (`15s` per tier; non-`pigeoneer-` client IDs verified fail-closed with MQTT `CONNACK 0x05`):

| Config Profile & Target Rate | Published Events | Committed in `telemetric_ledger` | Sustained `COPY` Commit Rate | Delivery % | `pigeoncoop` RSS / Peak |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Baseline (`batch=2000, flush=100ms, q=65k`) — 2,000 ev/s** | 30,000 | 30,000 | 2,000.0 rows/s | **100.00%** | — |
| **Baseline (`batch=2000, flush=100ms, q=65k`) — 4,000 ev/s** | 60,000 | 60,000 | 4,000.5 rows/s | **100.00%** | — |
| **Baseline (`batch=2000, flush=100ms, q=65k`) — 8,000 ev/s** | 120,000 | 120,000 | 7,642.0 rows/s | **100.00%** | 34.5 / 40.7 MiB |
| **Baseline — 10,000 ev/s** | 149,984 | 149,984 | 7,352.7 rows/s | **100.00%** | 56.6 MiB |
| **Baseline — 12,000 ev/s *(Oversubscribed)*** | 179,984 | 154,623 | 7,059.8 rows/s | 85.91% | 54.9 MiB |
| **Tuned (`batch=4000, flush=50ms, q=131k`) — 4,000 ev/s** | 60,000 | 60,000 | 3,989.0 rows/s | **100.00%** | 24.2 / 19.0 MiB |
| **Tuned (`batch=4000, flush=50ms, q=131k`) — 8,000 ev/s** | 119,984 | 119,984 | 7,500.4 rows/s | **100.00%** | 35.7 / 36.0 MiB |
| **Tuned — 10,000 ev/s *(15s Zero-Drop Burst Ceiling)*** | 149,984 | **149,984** | **7,441.0 rows/s** | **100.00%** | **53.5 / 57.8 MiB** |
| **Tuned — 12,000 ev/s *(Oversubscribed)*** | 179,968 | 151,844 | **7,459.8 rows/s** *(+5.7% vs. base)* | 84.37% | 54.1 / 62.2 MiB |
| **Tuned — 16,000 ev/s *(Oversubscribed)*** | 239,984 | 137,404 | 7,362.5 rows/s | 57.26% | 47.8 / 62.2 MiB |
| **Tuned — Unthrottled QoS-0 Flood (`43,923 ev/s`)** | 701,120 | 41,595 | 2,146.2 rows/s | Backpressured | **38.6 / 63.2 MiB** |

* **Steady-State Footprint:** Idle `pigeoncoop` (`self_observe=true` polling `host-os`, `net`, `coop-ingest` every `5s`) consumes **`7.9 MiB` RSS** (`8.8 MiB` peak). Sustained single-batcher binary `COPY` commits **`~7,500 rows/s`** (`450,000 rows/minute`), absorbs `10,000 ev/s` bursts with `100.00%` delivery, and stays strictly bounded below **`63.2 MiB`** even under a `43.9k ev/s` unthrottled flood.

---

### G. Combined "Triple-Play" Contention, Layer-4 QoS Proof & 1 Hz Thermal/IRQ Telemetry

Simultaneously drove **PostgreSQL 18.7 OLTP (`Scale 500`, `7.5 GB`, TPC-B RW)** + **NFS-Ganesha `6.5` Bulk `1M` Streaming** + **`PigeonCoop` CTD Firehose** from the x86_64 `MuleBox`:

| Contention Scenario | PG18 Scale 500 OLTP | NFS-Ganesha Bulk (`1M`) | `PigeonCoop` Firehose | Physical Regime & Verified Proof |
| :--- | :--- | :--- | :--- | :--- |
| **Standalone Baselines** | 1,209.1 TPS (`c=16`) / 1,214.0 TPS (`c=32`) | 112.2 MiB/s R / 103.8 MiB/s W | 4,000 / 2,000 ev/s (100%) | Uncontended subsystem ceilings |
| **Edge Production Egress — Unshaped (`c=16`, `2k ev/s`, 30s)** | 329.1 TPS (48.61 ms) | 111.5 MiB/s Read (p99 160.4 ms) | 60,000 / 60,000 (100.0%) | Bulk 1 MiB NFS reads queue behind `fq_codel` without L4 VIP preemption |
| **Edge Production Egress — `tc htb + fq_codel` (`c=16`, `2k ev/s`, 30s)** | **437.1 TPS (36.61 ms)** | **108.9 MiB/s Read (97.1% line rate)** | **60,000 / 60,000 (100.0%)** | **`+32.8%` OLTP TPS & `-24.7%` latency** while NFS retains `97.1%` wire rate |
| **Extreme Saturation Duplex — Unshaped (`c=32`, `4k ev/s`, 60s)** | 422.6 TPS (75.73 ms) | 35.9 R + 37.8 W MiB/s | 163,841 / 240,000 | CPU-saturated (`load1m = 34.46`, `56–57 °C`) across 8 in-order harts |
| **Extreme Saturation Duplex — `tc htb + fq_codel` (`c=32`, `4k ev/s`, 60s)** | 405.9 TPS (78.83 ms) | 33.6 R + 35.6 W MiB/s | 163,232 / 239,984 | **0 VIP drops** on 234,599 pkts (`1:10`) vs. 7,762 Bulk overlimits (`1:20`); CPU-bound at `load1m = 37.67` |
| **Extreme Saturation Egress — `tc htb + fq_codel` (`c=32`, `4k ev/s`, 30s)** | 426.7 TPS (74.99 ms) | **108.8 MiB/s Read** | 87,019 / 119,968 | **0 VIP drops** across 349,396 cumulative VIP pkts (`ldelay 5 µs`) vs. 44,522 Bulk overlimits |

* **1 Hz Hardware Thermal & IRQ Telemetry (`60s` Extreme Duplex Triple-Play Soak):**
  * **SoC Cluster Die Temperatures (`thermal_zone0/1`):** Cluster 0 `39.0 → 52.0 °C` (`49.1 °C` mean; `56.0 °C` unshaped peak) | Cluster 1 `39.0 → 54.0 °C` (`50.1 °C` mean; `57.0 °C` unshaped peak) — **~28–33 °C thermal headroom** at full `load1m = 37.67`.
  * **NVMe SSD Temperature (`SN7100` SMART):** Composite **`25–26 °C`** | Controller Sensor 1 **`31–32 °C`** (`+1 °C` delta under sustained concurrent PG18 + NFS I/O).
  * **Dual-Cluster Interrupt Isolation (`/proc/interrupts` 60s Delta):** **`end0` PLIC IRQ 87 = `499,751` on `CPU 7` / `0` on `CPU 0`**; **`nvme0q0..q8` PCIe MSI = `102,972` on `CPU 0` / `0` on `CPU 7`** (`100.0%` cluster separation).

---

### H. Cold-Reboot Persistence, Race-Car Footprint & Day-1 ORT Verification
* **Pass-2 & Edition Idempotency:** Full `sudo brakerrak --role brakerbox --tune blackdrive` Pass-2 converged with **`61 [SKIP]` markers**; standalone race-car `sudo brakerrak deeptune --tune blackdrive` converged **`18/18 [SKIP]`** with zero drift.
* **Race-Car Cold-Reboot Cycle:** Verified **`34 s`** U-Boot → Linux → SSH ready (`-5 s` faster after race-car trim) with **`0` failed units**, `esos.elf` RCPU firmware loaded cleanly, only **4 listening TCP ports** (`:22`, `:5432`, `:2049`, `:1883`), **916 MiB** microSD rootfs usage (`-40.4%` vs. `1.5 GiB` pre-trim), Hailo-8L inactive (`lsmod` and `/dev/hailo*` empty), `GRO=off`, `IRQ=7`, `RPS=70`, `tc htb + fq_codel`, `1,167` `Sv39` HugePages (`huge_pages_status=on`), and `4Kn` NVMe queue parameters intact.
* **Golden Appliance Image (`brakerrak build-image --live-root`):** Captured DOS/MBR microSD image (`drewvlabs-brakerbox-rv2-blackdrive-debian-13-riscv64.img.zst`), preserving all `407` U-Boot SPL/OpenSBI pre-partition boot blocks (`0..61439`), `rvdk_sd_root` ext4 UUID, and `growpart` first-boot expansion; shrunk to `3,025 MiB` raw (`939 MiB` used + `1,536 MiB` zeroed headroom), compressed with `zstd -19` to **`229 MiB` (`7.57%`)**, verified clean with `e2fsck -fn`, `zstd -t`, and fail-closed `--audit-only`.
* **Post-Reboot Day-1 ORT (`sudo brakerrak ort --stage day1-post-forge`):** **`11/12 [PASS]` + `1 [WARN]`** (`ORT-01`..`ORT-05`, `ORT-D1_NVME_4KN=4096`, `ORT-D1_NVME_XFS_MOUNT`, `ORT-D1_POSTGRES_ACTIVE`, `ORT-D1_POSTGRES_IO_URING`, `ORT-D1_VM_HUGEPAGES=1167/on`, `ORT-D1_NFS_ACTIVE` all `[PASS]`; `ORT-06_KERNEL_BUS_HEALTH = 3` down from `21` [`-85.7%`] due solely to early-boot `x1_qspi` `mtdblock5` 16 MiB map-size probe; quiescent idle floor `34.5 °C` Cluster 0 / `34.8 °C` Cluster 1 at locked `1600.0 MHz`).

---

## 5. Installation & Reproducibility

*See [BrakerRak README](https://github.com/drewv-labs/brakerrak) for full CLI documentation and [CarrierPigeons README](https://github.com/drewv-labs/carrierpigeons) for `PigeonCoop` deployment details.*

### Quickstart Bootstrap
```bash
# 1. Provision & apply full BrakerBox-RV2:BlackDrive stack in one command
#    (--no-mqtt reserves TCP :1883 cleanly for PigeonCoop's embedded pure-Go MQTT broker)
sudo brakerrak --role brakerbox --tune blackdrive \
  --nvme-dev /dev/nvme0n1 --no-mqtt --nfs-ganesha

# 2. Validate Pass-2 idempotency, reboot persistence & Day-1 ORT
sudo brakerrak --role brakerbox --tune blackdrive
sudo systemctl reboot
sudo brakerrak ort --stage day1-post-forge

# 3. Reproduce the 50M-row PostgreSQL 18.7 io_uring cold-cache showdown
sudo brakerrak bench seed --rows 50000000 --workers 8
sudo brakerrak bench showdown --iterations 3 --concurrencies 16,32,64 \
  --sync-zero-baseline --io-workers 6 --work-mem 16MB --nvme-dev /dev/nvme0n1 --randomize-order --analyze
```

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-RV2:BlackDrive Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-rv2"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="nvme"
ADMIN_USER="orangepi"
LAB_SUBNET=""
RVDK_TUNE_PROFILE="data"
BRAKERRAK_EDITION="blackdrive"
PIGEON_ROLE="pigeoncoop+pigeoneer"

# Tier 0 Dedicated M.2 PCIe Gen2 x2 4Kn Payload NVMe (45% PG XFS / 30% NFS Btrfs / 25% Reserve)
NVME_DEV="/dev/nvme0n1"
MOUNT_POINT="/mnt/nvme_pgdata"
NFS_MOUNT_POINT="/mnt/nfs_vault"
VG_NAME="vg_braker"
LV_NAME="lv_pgdata"
FS_LABEL="PGDATA_NVME"
NFS_LV_NAME="lv_nfsvault"
NFS_FS_LABEL="NFS_VAULT"

WITH_RAID="false"
RAID_ARRAYS_JSON='[]'

ENABLE_POSTGRES="true"
ENABLE_MQTT_BROKER="false"
MQTT_PORT="1883"
ENABLE_NFS_SERVER="true"
NFS_BACKEND="ganesha"
```

#### 2. `/etc/postgresql/18/main/conf.d/99-z-brakerbox-rv2-blackdrive.conf`
```ini
# DREW-V Labs // BrakerBox-RV2:BlackDrive PostgreSQL 18.7 io_uring Tuning
# Target: Orange Pi RV2 (8x SpacemiT X60 2-Wide In-Order @ 1.6GHz, 8GB LPDDR4X, 4Kn SN7100)
max_connections = 150
max_worker_processes = 16
max_parallel_workers = 8
max_parallel_workers_per_gather = 4
max_parallel_maintenance_workers = 4

shared_buffers = 2GB
huge_pages = on
huge_page_size = 2MB
effective_cache_size = 4GB
work_mem = 16MB
maintenance_work_mem = 512MB

io_method = io_uring
io_workers = 6
io_max_concurrency = 64
effective_io_concurrency = 64
maintenance_io_concurrency = 32
io_combine_limit = 256kB
io_max_combine_limit = 512kB
track_io_timing = on

wal_compression = lz4
wal_buffers = 16MB
wal_writer_delay = 20ms
wal_writer_flush_after = 1MB
min_wal_size = 1GB
max_wal_size = 4GB
checkpoint_timeout = 15min
checkpoint_completion_target = 0.9
bgwriter_delay = 50ms
bgwriter_lru_maxpages = 250
bgwriter_lru_multiplier = 3.0

random_page_cost = 1.1
seq_page_cost = 1.0
default_statistics_target = 200
jit = off
```
*(Reserve exact `Sv39` 2MB HugePages via `vm.nr_hugepages = 1167` and `vm.hugetlb_shm_group = <postgres_gid>` in `/etc/sysctl.d/90-rvdk-pg18-hugepages.conf`.)*

#### 3. `/etc/ganesha/ganesha.conf`
```conf
# DREW-V Labs // BrakerBox-RV2:BlackDrive Tuned NFS-Ganesha 6.5 (FSAL_VFS)
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    RPC_Ioq_ThrdMax = 64;
    RPC_Max_Connections = 256;
    Mount_Path_Pseudo = true;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 0, 1, 2;
}

MDCACHE {
    NParts = 17;
    Entries_HWMark = 32768;
    Chunks_HWMark = 1024;
    Chunks_LWMark = 256;
    Dir_Chunk = 128;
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
    Attr_Expiration_Time = 60;
    MaxRead = 1048576;
    MaxWrite = 1048576;
    PrefRead = 1048576;
    PrefWrite = 1048576;
    FSAL {
        Name = VFS;
    }
    CLIENT {
        Clients = 192.0.2.0/24, 127.0.0.1; # Replace with your LAN CIDR
        Protocols = 4;
        Access_Type = RW;
        Squash = Root_Squash;
    }
}
```

#### 4. `/etc/pigeoncoop/pigeoncoop.toml`
```toml
# DREW-V Labs // BrakerBox-RV2:BlackDrive PigeonCoop Unified CTD Hub
mesh_name      = "rv2-blackdrive"
node_id        = "brakerbox-rv2"
tags           = ["coop", "databroker", "brakerbox", "blackdrive", "riscv64", "spacemit-k1"]
self_observe   = true
poll_interval  = "5s"
spool_capacity = 10000

[mqtt]
mode          = "embedded"
listen        = "0.0.0.0:1883"
url           = "tcp://127.0.0.1:1883"
username      = "coop_admin"
password      = "<generate-strong-admin-secret>"
edge_username = "edge_pigeon"
edge_password = "<generate-strong-edge-secret>"

[database]
url       = "postgres://ctd_ingestor:<generate-strong-ingest-secret>@127.0.0.1:5432/pigeons_ctd"
max_conns = 24
min_conns = 4

[ingest]
queue_size     = 131072
batch_size     = 4000
flush_interval = "50ms"

[observers]
os  = true
net = true
gpu = false
npu = false

[runners]
enabled              = true
allow_ephemeral      = false
allowed_interpreters = ["sh", "bash", "python3"]
max_timeout_sec      = 300
```

#### 5. Kernel, NVMe Queue & `x1_emac` Cluster-1 IRQ / Layer-4 `tc` Persistence
```ini
# /etc/sysctl.d/96-brakerbox-rv2-blackdrive.conf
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
vm.dirty_background_bytes = 33554432
vm.dirty_bytes = 134217728
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
```

```udev
# /etc/udev/rules.d/60-brakerbox-nvme-tune.rules
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
```

```conf
# /etc/modprobe.d/95-brakerbox-rv2-hailo-disable.conf
blacklist hailo_pci
blacklist hailo1x_pci
install hailo_pci /bin/false
install hailo1x_pci /bin/false
```

*(Full boot-persistent network script `/usr/local/sbin/brakerbox-rv2-net-tune.sh` and `brakerbox-rv2-net-tune.service` are deployed automatically by [`src/deeptune/brakerbox-rv2-blackdrive.sh`](../../../../../src/deeptune/brakerbox-rv2-blackdrive.sh).)*

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
