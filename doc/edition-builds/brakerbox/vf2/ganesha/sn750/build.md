<div align="center">

# BrakerBox-VF2:Ganesha

*Hyper-Tuned Pure Userspace NFS-Ganesha 6.5 (NFSv4.2, TCP `:2049`) Race-Car Edge File Server Build for StarFive VisionFive 2 (JH7110) + 1TB WD_BLACK SN770 (`4Kn` Single-LV Btrfs LZO NVMe)*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-VF2:Ganesha`** as a bare-metal, pure userspace **NFS-Ganesha 6.5 (`FSAL_VFS`, NFSv4.0/4.1/4.2)** Race-Car edge file server appliance built around the **[StarFive VisionFive 2 v1.3B](https://www.starfivetech.com/en/site/boards)** (`StarFive JH7110`, 4× 2-Wide In-Order `SiFive U74-MC` harts @ `1.5 GHz`, `8 GiB` LPDDR4) running off microSD and paired with a dedicated underside M.2 **`1 TB WD_BLACK SN770`** NVMe payload formatted as a native **`4Kn` (`4096`-byte) Single-LV** (`vg_braker/lv_nfsvault`, `85%VG = 791.78 GiB` `Btrfs` `compress=lzo` at `/mnt/nfs_vault` + `15%VG = 139.73 GiB` elastic LVM snapshot/growth reserve).

Within the `BrakerRak` Build Editions taxonomy, **`Ganesha`** (invoked via `sudo brakerrak --role brakerbox --tune ganesha`) strips out PostgreSQL 18, Mosquitto MQTT, `PigeonCoop`, legacy NFSv2/v3 `rpcbind`/`rpc-statd`/`nfs-ganesha-lock` daemons, GPU/VPU/ISP/WiFi/BT stacks, containers, and build toolchains — reclaiming **`~7.5 GiB` LPDDR4** (`vm.nr_hugepages = 0`) into Linux VFS page cache, dentry/inode caches, and an unlocked Ganesha `MDCACHE`, and dedicating **100% of CPU harts, PLIC IRQ lanes, `starfive-dwmac` NIC budget, and `4Kn` NVMe bandwidth exclusively to mixed-pipeline NFSv4.2 file serving** (concurrent streaming ingest, sequential reads, `64 KiB` mixed random I/O, and metadata bursts).

Every hardware, kernel, network, storage, NFS-Ganesha 6.5, and Race-Car trim layer is compiled and converged idempotently (**`57 [SKIP]`** on Pass 2 in `25 s`) in [brakerbox-vf2-ganesha.sh](../../../../../src/deeptune/brakerbox-vf2-ganesha.sh):
* **Empirically Proven `Btrfs compress=lzo` on 2-Wide In-Order `SiFive U74`:** Stock RVDK `Btrfs zstd:3` throttled 50%-compressible `1 MiB` NFS writes to **`54.46 MiB/s`** (`p99 1,518.3 ms`) and even `zstd:1` capped at `79.13 MiB/s` on scalar in-order U74 harts. Switching live & boot-persistently to **`compress=lzo,noatime`** restores **full 1GbE wire saturation (`112.93 MiB/s`, `+107.4%` vs. `zstd:3`, `+42.7%` vs. `zstd:1`)**, cuts write p99 **`-72.0%`** (`1,518.3 → 425.7–467.7 ms`), matches `zstd:1` on cold compressed reads (`110.79` vs. `110.82 MiB/s`), and still delivers **`1.78×` on-disk space savings** (`18/32` blocks vs. `17/32` for `zstd:3`) with full Btrfs CoW snapshots and CRC32C data checksums.
* **Warning-Free Pure-TCP NFS-Ganesha 6.5 (`:2049` Only) & `Enable_NFS_Stats = false`:** Eliminates every Ganesha 6.5 parser deprecation warning, disables UDP (`Enable_UDP = false`) and legacy NLM/RQUOTA/NFSACL side-protocols, masks `rpcbind.socket`/`rpcbind.service`/`nfs-ganesha-lock.service`/`rpc-statd.service` (strictly TCP `:22` + `:2049` open), and unlocks `MDCACHE` (`131,072` entries, `NParts = 17`, `Chunks_HWMark = 2048`, `Chunks_LWMark = 512`, `Dir_Chunk = 128`, `MemoryHigh = 6144M`) with VIP cgroup QoS (`CPUWeight = 200`, `IOWeight = 500`, `Nice = -5`, `LimitNOFILE = 1048576`). Disabling per-op Ganesha stats counters (`Enable_NFS_Stats = false`) alone lifted cold `stat` **`+16.3%`**, `unlink` **`+15.3%`** (`-48.8%` p99), `readdir` **`+12.0%`**, and concurrent soak metadata **`+16.7%`**. Setting `RPC_Ioq_ThrdMax = 64` + `Only_Numeric_Owners = true` + `Delegations = None` + `1 MiB` `Max/PrefRead/Write` eliminates mixed-soak thread starvation (`+29.8%` vs. `16` threads).
* **3-Way PLIC IRQ Isolation, Pareto `starfive-dwmac` (`50 [hw 49]/250/16`) & TX Pacing:** Pins NVMe PCIe1 MSI-X exclusively on **`CPU 0`**, keeps **`CPU 1`** 100% interrupt-free for Ganesha + Btrfs LZO compute, parks `dw-mci` + `17030000.power-controller` + `ttyS0` on **`CPU 2`**, and isolates `eth0` on **`CPU 3`**. Pairing `1024/1024` rings, **`rx-usecs = 50` (hw `49 µs`) / `tx-usecs = 250` / `tx-frames = 16`**, `RPS = 0 / XPS = 0`, `2 MiB` L2-aware TCP buffers, **`net.core.netdev_budget = 1200`**, and **`net.ipv4.tcp_limit_output_bytes = 262144`** slashes LAN RTT **`-55.0%`** (`0.329 → 0.148 ms`), lifts metadata `stat` **`+47.1%`** (`1,531 → 2,252 ops/s`) and `unlink` **`+47.7%`** (`762 → 1,125 ops/s`), and cuts single-lane GMAC RX overflows **`-93.2%`** (`454 → 31`) and mixed-soak GMAC overflows **`-29.0%`**.
* **Pure-NFS `128 MiB / 384 MiB` VM Writeback & SN770 `ra = 512 KiB`:** Replacing `Slonik18`'s `32M/128M` HMB bound (which choked NFS buffered 1 MiB writes `-21.3%` with `2,768 ms` p99!) with **`128 MiB / 384 MiB @ 500/3000 cs`** + `vfs_cache_pressure = 50` boosts concurrent soak writes **`+21.7%`** and cuts buffered write p99 **`-24.7%`** (`127.4 → 95.9 ms`). Raising NVMe `read_ahead_kb` to **`512 KiB`** (strictly *after* `add_random = 0` on Linux `6.12`) cuts cold 1 MiB read p99 **`-20.1%`** (`501.2 → 400.6 ms`) while avoiding the `1024 KiB` `-18.4%` / `17.1 s` p99 cliff.
* **4-Lane Mixed-Pipeline Duplex Scaling & Client `nconnect = 4`:** Under simultaneous 4-lane load (`1 MiB` compressible write + `1 MiB` read + `64 KiB` 70/30 randrw + live `actimeo=0` metadata), converged `VF2:Ganesha` sustains **`165.81 MiB/s` aggregate duplex (`+49.4%` vs. stock `zstd:3` `110.95 MiB/s`)** with concurrent writes **`+174.8%`** (`24.90 → 68.43 MiB/s`, p99 **`-46.5%`**), `sfctemp = 40.15 °C` mean (`40.55 °C` max), NVMe `29 °C`, `MemAvailable >= 7,353 MiB`, `0` PLDA lost-MSI timeouts, `0` cgroup stalls, and `0` errors. Mounting clients with **`nconnect = 4`** lifts `4K` randread **`+41.0%`** (`11,673 → 16,464 IOPS`) without `nconnect = 8`'s `+37.4%` p99 inflation.
* **Race-Car Footprint & `196 MiB` Golden Image:** Trims rootfs **`-76.3%`** (`2,813 → 666 MiB` clean; `653.2 MiB` compacted ext4, `30 MiB` smaller than `VF2:Slonik18`), reduces packages **`-32.1%`** (`570 → 387`), leaves strictly **7 loaded modules** (`dm_mod` + `btrfs` stack), **10 running services** (`9` headless), **2 open TCP ports (`:22`, `:2049`)**, **`9/9 [PASS]` Day-1 ORT**, and compresses to a hygiene-audited **`196 MiB`** `zstd -19` microSD Golden Image.

*For the complete experimental methodology, all five controlled ablations, honest reversions, six root-cause postmortems (including `Btrfs lzo` vs. `ext4` trade-offs), and raw telemetry logs, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, PCIe Gen2 ×1 & 3-Way PLIC IRQ Topology

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | StarFive VisionFive 2 v1.3B (`StarFive JH7110`) | SPI flash OpenSBI + U-Boot, headless Debian `forky/sid` (`Linux 6.12.5-starfive #70SF SMP riscv64`), `multi-user.target` |
| **CPU Complex** | 4× `SiFive U74-MC` @ `1,500 MHz` (locked `performance`) | 2-Wide In-Order, `Sv39` MMU, `rv64imafdc_zba_zbb_zca_zcd_zicntr_zicsr_zifencei_zihpm` |
| **Cache Hierarchy** | `32 KiB L1I + 32 KiB L1D` per hart / **`2 MiB` Shared L2 (`CCACHE`)** | Single unified LLC across all 4 harts; SBI PMU (`cycles`, `instructions`, `LLC-load-misses`, `context-switches`) |
| **System Memory** | `8 GiB` LPDDR4 (`7,890 MiB` usable, `1,536 MiB` CMA; `4 GiB` profile supported) | `vm.nr_hugepages = 0` (**`~7,452 MiB` `MemAvailable`** for Linux VFS page cache + Ganesha `MDCACHE`; `0` swap) |
| **OS Boot Media** | `128 GB` microSD (`mmcblk1`, GPT `p1` BBL / `p2` FSBL / `p3` `/boot` / `p4` `/`) | `ext4` (`noatime,nodiratime,commit=60`, `sched=none`, `rq_affinity=2`, `add_random=0`, `ra=512 KiB`); `666 MiB` clean rootfs |
| **Tier 0 Payload (PCIe1)** | **`1 TB WD_BLACK SN770`** (`15b7:5017`, FW `731100WD`, `nvme0n1`) | Underside M.2 2280 behind PLDA XpressRich-AXI (`0001:00:00.0`), Gen2 ×1 (`5.0 GT/s`, `MaxPayload 128 B`, `MRRS 512 B`), `MDTS=8` (`1024 KiB`), `32 MiB` HMB, native **`4Kn` (`4096 B`)**, `APST=0 / PS=0`, `io_timeout=3000 ms`, `rq_affinity=1`, `ra=512 KiB` |
| **Single-LV Storage Layout** | `vg_braker` (`931.51 GiB` on `nvme0n1`) | **`lv_nfsvault` (`791.78 GiB = 85%VG`, `4Kn Btrfs` [`rw,noatime,compress=lzo,ssd,discard=async,space_cache=v2`], `/mnt/nfs_vault`)** + `139.73 GiB` (`15%VG`) elastic reserve (no `lv_pgdata`) |
| **NFS-Ganesha Build** | `nfs-ganesha 6.5-5` + `nfs-ganesha-vfs 6.5-5` (`libntirpc6.3`) | Userspace `FSAL_VFS` over NFSv4.0/4.1/4.2 (sparse `READ_PLUS` verified passing), pure TCP `:2049`, `Enable_UDP=false`, `Enable_NFS_Stats=false`, `RPC_Ioq_ThrdMax=64`, `MemoryHigh=6144M` |
| **Primary Network (`eth0`)** | `starfive-dwmac` (`stmmac` + `Motorcomm YT8531` GbE PHY) | `1000Mb/s` Full (`cubic` + `pfifo_fast`), `1024/1024` rings, **`rx-usecs=49 (50)` / `tx-usecs=250` / `tx-frames=16`**, `RPS=0 / XPS=0`, `2 MiB` TCP, `netdev_budget=1200`, `tcp_limit_output_bytes=256K`, `PLIC IRQ 15–17 → CPU 3` |
| **Hardware Telemetry** | `sfctemp` (`hwmon0`) + NVMe SMART (`nvme0n1`) | Quiescent `36.20 °C` SoC / `27 °C` NVMe; 60 s 4-lane soak `40.40 °C` mean (`40.67 °C` max) SoC / `29 °C` NVMe |

### 4-Hart Core Partitioning & 3-Way PLIC IRQ Map (Verified Under 45 s & 60 s 4-Lane Mixed Soaks)

| SiFive U74 Hart | Dedicated Subsystem Role | Live 45 s / 60 s Mixed-Soak IRQ Verification |
| :--- | :--- | :--- |
| **`CPU 0`** | **NVMe PCIe1 MSI-X Completions (`nvme0q0..q4`) — Exclusive** | **`46,939` / `60,797` NVMe IRQs** (`0` NIC, `0` SD, `0` power-controller collisions) |
| **`CPU 1`** | **Zero-IRQ Pure Ganesha & Btrfs LZO Compute Hart** | **`0` peripheral IRQs** (100% unpreempted `ganesha.nfsd` workers & LZO compression) |
| **`CPU 2`** | **microSD (`dw-mci`) + Power Controller + Serial UART + Compute** | `1,135` `dw-mci` + `283` `17030000.power-controller` + `ttyS0` pinned via `/proc/irq/*/smp_affinity_list = 2` (`mmcblk1` `rq_affinity = 2`) |
| **`CPU 3`** | **1GbE `eth0` Hardirq + NAPI Softirq** | **`1,064,662` / `1,308,213` `eth0` IRQs** (`100%` on `CPU 3`; `RPS = 0 / XPS = 0` for `2 MiB` L2 locality) |

---

## 3. Six-Layer `BrakerBox-VF2:Ganesha` Tuning Stack

All six layers below are compiled and converged idempotently (**`57 [SKIP]`** on Pass 2) by [brakerbox-vf2-ganesha.sh](../../../../../src/deeptune/brakerbox-vf2-ganesha.sh):

### A. Clean Transition Guard, Race-Car Module Blacklist, HugePages Reclamation, VM (`128M/384M`) & L2-Aware TCP
* Automatically strips legacy `VF2:BlackDrive` / `VF2:Slonik18` drop-ins (including `95-brakerbox-vf2-slonik18-blacklist.conf` which masked `btrfs` and `90-rvdk-pg18-hugepages.conf`) during role/edition transitions.
* Blacklists unused silicon modules in `/etc/modprobe.d/95-brakerbox-vf2-ganesha-blacklist.conf` (`venc`, `vdec`, `jpu`, `pvrsrvkm`, `aic8800_*`, `bluetooth`, `btusb`) while preserving `btrfs` + `dm_mod` (leaving strictly 7 loaded modules).
* Converges `/etc/sysctl.d/96-brakerbox-vf2-ganesha.conf`:
  * **Page-Cache & VM Writeback:** `vm.nr_hugepages = 0` (reclaims 100% of LPDDR4), `vm.dirty_background_bytes = 134217728` (`128 MiB`), `vm.dirty_bytes = 402653184` (`384 MiB`), `vm.dirty_writeback_centisecs = 500`, `vm.dirty_expire_centisecs = 3000`, `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 65536`, `vm.swappiness = 1` (4 GiB VF2 auto-scales to `64M/192M`).
  * **L2-Aware `2 MiB` CUBIC TCP & NAPI Pacing:** `rmem_max / wmem_max = 2097152`, `tcp_rmem = 4096 131072 2097152`, `tcp_wmem = 4096 65536 2097152`, **`tcp_limit_output_bytes = 262144`** (`256 KiB`), `tcp_slow_start_after_idle = 0`, `busy_read = 0`, `busy_poll = 0`, **`netdev_budget = 1200`**, `netdev_max_backlog = 4096`, `somaxconn = 4096`.

### B. Warning-Free Pure-TCP NFS-Ganesha 6.5 Config & VIP Cgroup QoS
* **`/etc/ganesha/ganesha-vf2-ganesha.conf`** (dynamically inherits `EXPORT` paths/CIDRs from `/etc/ganesha/ganesha.conf` so upstream RVDK `mods/nfs-vault` remains `[SKIP]` on Pass 2):
  * **`NFS_CORE_PARAM`:** `Protocols = 4`, **`Enable_UDP = false`**, `Enable_NLM = false`, `Enable_RQUOTA = false`, `Enable_NFSACL = false`, `Enable_TCP_keepalive = true`, `Mount_Path_Pseudo = true`, **`RPC_Ioq_ThrdMax = 64`**, `RPC_Max_Connections = 256`, **`Enable_NFS_Stats = false`**.
  * **`NFSV4`:** `Graceless = true`, `Minor_Versions = 0, 1, 2`, **`Only_Numeric_Owners = true`**, **`Delegations = false`**.
  * **`MDCACHE` (8 GiB Profile; 4 GiB auto-scales to `65536 / 1024 / 256`):** `NParts = 17`, `Entries_HWMark = 131072`, `Chunks_HWMark = 2048`, `Chunks_LWMark = 512`, `Dir_Chunk = 128`, `FD_Limit_Percent = 95`, `FD_HWMark_Percent = 90`, `FD_LWMark_Percent = 50`.
  * **`EXPORT`:** `Protocols = 4`, `Transports = TCP`, `MaxRead/MaxWrite/PrefRead/PrefWrite = 1048576` (`1 MiB`), `Attr_Expiration_Time = 60`, `Delegations = None`, `CLIENT { Protocols = 4; ... }`.
* **VIP QoS Drop-In (`/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-vf2-ganesha.conf`):** Overrides RVDK's `90-rvdk-qos.conf` yield without mutating it: `ExecStart=/usr/bin/ganesha.nfsd -C -L /var/log/ganesha/ganesha.log -f /etc/ganesha/ganesha-vf2-ganesha.conf -N NIV_EVENT`, `CPUWeight = 200`, `IOWeight = 500`, `Nice = -5`, `IOSchedulingClass = best-effort`, `IOSchedulingPriority = 0`, `LimitNOFILE = 1048576`, `MemoryHigh = 6144M`.

### C. Dual-Media Storage Udev Rule, SN770 `APST=0/PS=0`, `Btrfs compress=lzo`, SD Endurance & `32M` `journald`
* **`/etc/udev/rules.d/61-brakerbox-vf2-ganesha-storage.rules`:** Configures `nvme[0-9]*n[0-9]*` (`none`, `rq_affinity=1`, `io_timeout=3000`, `add_random=0`, **`read_ahead_kb=512` LAST**) and `mmcblk[0-9]*` (`none`, `rq_affinity=2`, `add_random=0`, **`read_ahead_kb=512` LAST**) — honoring Linux `6.12` `queue_limits_commit_update()` ordering.
* Disables SN770 APST (`nvme set-feature ... -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null`) and locks Power State 0 (`-f 0x02 -v 0`) while preserving stock `MRRS = 512 B`.
* Remounts `/mnt/nfs_vault` with **`compress=lzo,noatime`** (boot-persisted via `brakerbox-vf2-ganesha-tune.service` so RVDK's `/etc/fstab` remains `[SKIP]`), remounts microSD `/` with `noatime,nodiratime,commit=60`, and caps `systemd-journald` at `32M`.

### D. Pure-Ganesha Service Enforcement
* Masks `postgresql.service`, `postgresql@18-main.service`, `mosquitto.service`, `pigeoncoop.service`, `nfs-server.service`, `nfs-kernel-server.service`, `nfs-ganesha-lock.service`, `rpc-statd.service`, `rpcbind.socket`, and `rpcbind.service`; cleanly disables `pigeoneer.service` without masking; purges `/etc/postgresql`, `/var/lib/postgresql`, `/var/lib/rvdk/pgdg-riscv64`, and `/etc/pigeoncoop`.

### E. Race-Car Bloat & Image Trim (`666 MiB` Clean Rootfs, `387` Packages)
* Installs `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc` and pins core NFS-Ganesha 6.5, `btrfs-progs`, `lvm2`, `xfsprogs` *(kept for `rvdk mods/nvme-4kn` Pass-2 `[SKIP]`)*, `rpcbind` *(Debian `Depends` of `nfs-ganesha`; masked at systemd level)*, `nvme-cli`, `network-manager`, `ethtool`, first-boot utilities (`gdisk`, `cloud-guest-utils`, `zerofree`), and RVDK Pass-2 packages.
* Purges PostgreSQL 18 (`postgresql-18`, `libpq5`, `liburing2`, `ssl-cert`), Mosquitto, StarFive GPU/VPU/ISP/WiFi/BT/Audio stacks, Docker/containerd, Mesa/LLVM/Clang, GCC-16/headers/`*-dev` toolchains, `man-db`/`groff`, `iperf3`/`fio`/`sysstat`/`apparmor`/`cron`/`rocm-smi`, and `exim4` **alongside `bsd-mailx` & `gpg-wks-server`** (preventing `courier-mta` auto-installation).
* Strips docs, manpages, non-EN locales, `/opt/ISP`, and `/var/lib/rvdk/bundles`; masks 23 unused units/timers; writes `/var/lib/brakerrak/racecar-trimmed.stamp`.

### F. Boot-Persistent 3-Way PLIC IRQ, Pure-NFS NIC, NVMe, `Btrfs lzo` & Governor Unit (`brakerbox-vf2-ganesha-tune.service`)
* Runs `/usr/local/sbin/brakerbox-vf2-ganesha-tune.sh` (`After=local-fs.target network-online.target systemd-udevd.service`) to lock `performance` @ `1,500 MHz`, disable NVMe `APST/PS0`, remount `/` and `/mnt/nfs_vault` (`compress=lzo,noatime`), enforce block queues, pin `dw-mci` + `power-controller` + `ttyS0` → `CPU 2` and `eth0` → `CPU 3`, apply `starfive-dwmac` `1024/1024` rings + `rx-usecs 50 / tx-usecs 250 / tx-frames 16` + `RPS=0 / XPS=0`, and re-apply `96-brakerbox-vf2-ganesha.conf`.

---

## 4. Reference Telemetry & Benchmarks (`2026-12-27` Characterization Log)

> **Testbed & Methodology Note:** All NFSv4.2 synthetic single-lane (`fio` with `--fallocate=none --end_fsync=1` so Btrfs compression is genuinely exercised on new extents), metadata (`1,000` files, `4` threads, `actimeo=0` for true server `stat`/`readdir` RPCs), and 4-lane simultaneous mixed-pipeline soak runs (`1 MiB` 50%-compressible seq write + `1 MiB` seq read + `64 KiB` 70/30 randrw + live metadata) were driven over switched 1GbE LAN (`vers=4.2,proto=tcp,nconnect=4,rsize=1048576,wsize=1048576`) from an external bare-metal RISC-V **`Milk-V Titan V1.2`** load generator (`UltraRISC UR-DP1000`, 8× OoO harts @ `2.0 GHz`, `64 GiB` DDR4 ECC) against `StarFive VisionFive 2 v1.3B` (`Linux 6.12.5-starfive`, `8 GiB` LPDDR4, `128 GB` microSD + `1 TB WD_BLACK SN770` native `4Kn` Single-LV `Btrfs`). Every soak recorded synchronized 1 Hz PyArrow Parquet telemetry (`sfctemp`, NVMe SMART, `MemAvailable`, `Dirty`, `ganesha.nfsd` RSS, GMAC RX overflows, and per-CPU PLIC IRQ deltas).

### A. Full-Stack Subsystem Ceilings: Stock Pure-Ganesha (`zstd:3`) vs. Tuned `BrakerBox-VF2:Ganesha` (`lzo`) vs. Post-Trim Parity

| Subsystem & Workload (`Milk-V Titan` → `VF2:Ganesha` over 1GbE, `nconnect=4`) | Stock RVDK Pure-Ganesha (`Btrfs zstd:3`) | Phase 1 Tuned `VF2:Ganesha` (`Btrfs lzo`) | Phase 2 Post-Trim Parity *(Settled)* | Verified Net Gain |
| :--- | :--- | :--- | :--- | :--- |
| **1GbE LAN Ping RTT (`min / avg / max / mdev`)** | `0.309 / 0.329 / 0.381 / 0.017 ms` | **`0.136 / 0.148 / 0.237 / 0.016 ms`** *(converged `0.168 ms`)* | `0.147 / 0.175 / 0.317 ms` | **`-55.0%` avg RTT** (`-48.9%` steady) |
| **1GbE `iperf3` (1-Stream `IN / OUT` · 4-Stream Bidir)** | `941.0 (0r) / 939.6 (0r)` · `1,855.7 Mbps` (`+1,017` ov) | **`939.7 (0r) / 940.8 (0r)` · `1,857.9 Mbps` (`+633` ov)** | — *(iperf3 purged in trim)* | **`-37.8%` bidir GMAC overflows**, `0` 1-stream retrans |
| **`1 MiB` Seq Write (50% Compressible, `--fallocate=none`)** | `54.46 MiB/s` (`p99 1,518.3 ms`) | **`110.93–112.93 MiB/s` (`p99 425.7–501.2 ms`)** | **`111.41 MiB/s`** | **`+104.6%` to `+107.4%` (`2.07×`), `-72.0%` p99** at `1.78×` ratio |
| **`1 MiB` Seq Write (Incompressible)** | `113.02 MiB/s` (`p99 459.3 ms`) | `112.49 MiB/s` (`p99 471.9 ms`) | `111.95 MiB/s` (`p99 442.5 ms`) | Full 1GbE wire-speed parity |
| **`1 MiB` Seq Read (Cold / Warm)** | `111.04 (425.7 ms)` / `112.11 (459.3 ms)` | **`112.30 (471.9 ms)` / `112.59 MiB/s (p99 400.6 ms)`** | `107.86 MiB/s` warm | Full wire speed; **`-20.1%` cold read p99** (`ra=512K` vs `256K`) |
| **`4 KiB` RandRead (Warm / Cold)** | `16,864.5 IOPS (8.72 ms)` / `11,958.2 (17.17 ms)` | `16,794.0 IOPS (8.98 ms)` / `11,690.3 (18.48 ms)` | **`16,781 IOPS`** *(warm settled)* | Full parity (`+41.0%` vs. `nconnect=1`) |
| **`64 KiB` 70/30 RandRW (`Read / Write`)** | `96.47 / 42.65 MiB/s` (`p99 31.6 / 67.6 ms`) | `89.24 / 39.43 MiB/s` (`p99 22.2 / 80.2 ms`) | `80.99 / 35.90 MiB/s` (`p99 30.8 / 66.8 ms`) | **`-29.9%` Read p99** (`31.6 → 22.2 ms`) |
| **`4 KiB` `FILE_SYNC4` RandWrite (`sync=1`)** | `1,007–1,034 IOPS` (`p99 25.8–27.1 ms`) | **`1,112 IOPS`** (`Btrfs lzo`; `ext4` alt: `9,527 IOPS`) | `955.2 IOPS` (`p99 26.9 ms`) | Btrfs CoW fsync ceiling documented honestly |
| **Metadata: `create + 4K` (`1,000` files, `4` threads)** | `576.7–814.4 ops/s` (`p99 7.55–24.94 ms`) | **`957.2–996.7 ops/s` (`p99 5.72–6.11 ms`)** | **`971.5 ops/s`** (`p99 7.37 ms`) | **`+19.3%` to `+68.5%`** throughput |
| **Metadata: `readdir` (`1,000` entries, `actimeo=0`)** | `170.1–177.9 iters/s` (`p99 36.5–41.0 ms`) | **`223.9–229.3 iters/s` (`p99 33.1–34.0 ms`)** | `216.2 iters/s` | **`+25.9%` to `+31.6%`** server `READDIR` |
| **Metadata: `stat` Warm (`1,000` files, `actimeo=0`)** | `1,530.8–1,560.6 ops/s` (`p99 3.16–3.68 ms`) | **`2,197–2,295 ops/s` (`p99 2.00–2.15 ms`)** | **`2,199.1 ops/s`** *(settled)* | **`+43.7%` to `+49.9%`**, **`-42%` p99** |
| **Metadata: `unlink` (`1,000` files, `4` threads)** | `761.7–791.5 ops/s` (`p99 7.17–16.01 ms`) | **`1,072–1,125 ops/s` (`p99 4.13–4.35 ms`)** | **`1,082.9 ops/s`** *(settled)* | **`+42.2%` to `+47.7%`**, **`-73%` p99** |
| **Single-Lane Suite GMAC RX Overflows** | `454` overflows | `131` overflows (`-71.1%`) | **`31` overflows** | **`-93.2%` GMAC RX overflows** |
| **45 s 4-Lane Mixed-Pipeline Soak** *(Comp50 W + Seq R + 64K 70/30 + Meta)* | `110.95 MiB/s` duplex (`W 24.90 [p99 599.8]`, `R 79.62 [295.7]`, `64K 4.56/1.87`, `meta 9.5/s [1,047 ms]`) | **`165.81 MiB/s` duplex (`W 68.43 [p99 320.9]`, `R 88.25 [204.5]`, `64K 6.47/2.66`, `meta 10.5/s [874 ms]`)** | **`158.48 MiB/s` duplex (`W 58.57 [p99 304.1]`, `R 91.39 [196.1]`, `64K 6.02/2.50`, `meta 9.3/s [940 ms]`)** | **`+49.4%` duplex (`+174.8%` write, `-46.5%` W p99, `-30.9%` R p99, `-16.5%` meta p99)** |
| **60 s Sustained 4-Lane Mixed Soak (1 Hz PyArrow Telemetry)** | — | **`154.45 MiB/s` duplex** (`99.30 R + 55.15 W`, `0` errs, `0` MSI timeouts, `0` cgroup high events) | — | **`sfctemp 40.40 °C` mean (`40.67 °C` max), NVMe `29 °C`, `MemAvail >= 7,297 MiB`, `ganesha RSS <= 120 MiB`** |

### B. Recommended Client Mount Options (`Ablation 5` Verified)

| Client Mount Parameter | Verified Value | Measured Gain on `BrakerBox-VF2:Ganesha` |
| :--- | :--- | :--- |
| **`vers` / `proto`** | `vers=4.2,proto=tcp` | Matches pure-TCP NFSv4.2 server (`Enable_UDP=false`, `READ_PLUS` verified passing) |
| **`nconnect`** | **`nconnect=4`** | **`+41.0%` `4K` randread** (`11,673 → 16,464 IOPS`), **`+17.7%` `64K` 70/30**, **`-33.3%` `unlink` p99** vs. `nconnect=1` (`nconnect=8` inflated `4K` p99 `+37.4%` with zero IOPS gain) |
| **`rsize` / `wsize`** | `rsize=1048576,wsize=1048576` | Matches server `MaxRead / MaxWrite / PrefRead / PrefWrite = 1048576` (`1 MiB`) |

### C. Race-Car Footprint, Quiescent Efficiency, Pass-2 Idempotency & Golden Image Summary
* **Race-Car Footprint:** `2,813 MiB → 666 MiB` clean rootfs (**`-76.3%`**, `30 MiB` smaller than `VF2:Slonik18`), `570 → 387` installed packages (**`-32.1%`**), **`7` loaded kernel modules** (`dm_mod` + `btrfs` stack), **`10` running services** (`9` headless), strictly **`:22` & `:2049` TCP** open (`0` UDP `:2049`, `0` `:111`, `0` `:5432`, `0` `:1883`).
* **Quiescent Hardware Efficiency (10 s `perf stat -a`):** `930.1M` cycles, `555.2M` instructions, `sfctemp = 36.20 °C`, NVMe `27 °C`, `MemAvailable = 7,452 MiB`.
* **Convergence & Day-1 ORT:** **`57 [SKIP]`** in `25 s` on full Pass-2 `sudo brakerrak --role brakerbox --tune ganesha --no-apt-update` (zero restarts, zero rewrites, zero Ganesha config warnings), and **`9/9 [PASS]` Day-1 ORT** (`ORT-01`..`ORT-06` + `ORT-D1_NVME_4KN=4096`, `ORT-D1_NVME_XFS_MOUNT=mounted (btrfs)` on `/mnt/nfs_vault`, `ORT-D1_NFS_ACTIVE=active`; `0` kernel bus errors).
* **Golden Appliance Image:** `drewvlabs-brakerbox-vf2-ganesha-debian-13-riscv64.img.zst` — **`196 MiB`** (`zstd -19 -T0`, `2,570 MiB` raw [`19,566` files, `167,227` 4K blocks = `653.2 MiB` ext4 + `+1536 MiB` headroom + `zerofree`], `7.65%` ratio, `[BRAKERRAK:AUDIT:OK]`, SHA-256 `3c8dafd7886f60b801e8e17ad1b56fb163c48574323e8515f2c4a84b6b80efeb`).

---

## 5. Installation & Deployment

*See the [BrakerRak README](../../../../../README.md) for CLI installation and RVDK storage/NFS module details.*

### Option A — Flash the Pre-Built Race-Car Golden Image (microSD)
```bash
# 1. Flash the verified 196 MiB microSD Golden Image (GPT auto-expands on first boot)
brakerrak flash vf2-ganesha sd <disk> --from-staging --ssh-key auto

# 2. Insert the microSD card into VisionFive 2 v1.3B alongside a dedicated M.2 NVMe,
#    connect 1GbE (eth0), and power on (full cold boot).
#    Default account: braker (password: raktime! -> change immediately with passwd).

# 3. Activate the dedicated M.2 NVMe (4Kn Single-LV vg_braker/lv_nfsvault 85%VG
#    Btrfs LZO + pure TCP :2049 NFS-Ganesha 6.5 export):
sudo brakerrak init-payload

# 4. Mount from any LAN Linux client (recommended nconnect=4):
sudo mount -t nfs4 -o vers=4.2,proto=tcp,nconnect=4,rsize=1048576,wsize=1048576 <vf2-ip>:/mnt/nfs_vault /mnt/vault

# 5. Validate live edition status and Day-1 Operational Readiness Test (9/9 [PASS]):
sudo brakerrak deeptune --role brakerbox --tune ganesha status
sudo brakerrak ort --stage day1-post-forge
```

### Option B — Converge an Existing VisionFive 2 Debian Node from Scratch
```bash
# 1. Provision & converge the complete BrakerBox-VF2:Ganesha Race-Car build
#    (RVDK Day-0 JH7110 BSP + Single-LV 4Kn Btrfs NVMe + NFS-Ganesha 6.5 + Ganesha DeepTune & Race-Car Trim)
sudo brakerrak --role brakerbox --tune ganesha --hostname brakerbox-vf2 --subnet 192.0.2.0/24

# 2. Verify Pass-2 idempotency (57 [SKIP]) and inspect live telemetry
sudo brakerrak --role brakerbox --tune ganesha --hostname brakerbox-vf2 --subnet 192.0.2.0/24 --no-apt-update
sudo brakerrak deeptune --role brakerbox --tune ganesha status

# 3. Capture Day-1 Operational Readiness Test (9/9 [PASS])
sudo brakerrak ort --stage day1-post-forge
```
> **Hardware Reboot Note:** StarFive VisionFive 2 v1.3B boards with an active M.2 PCIe payload can stall in OpenSBI/PCIe reset during a software warm `systemctl reboot`. Perform a full power cycle when rebooting bare-metal nodes.

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env`
```bash
# ==============================================================================
# DREW-V Labs // BrakerBox-VF2:Ganesha Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="brakerbox"
TARGET_HOSTNAME="brakerbox-vf2"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="nvme"
NVME_DEV="/dev/nvme0n1"
ADMIN_USER="braker"
LAB_SUBNET="192.0.2.0/24"
RVDK_TUNE_PROFILE="data"
BRAKERRAK_EDITION="ganesha"

# Pure NFS-Ganesha 6.5 Single-LV Edge File Server Profile (PG18/MQTT/PigeonCoop disabled)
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

#### 2. `/etc/sysctl.d/96-brakerbox-vf2-ganesha.conf`
```ini
# DREW-V Labs // BrakerBox-VF2:Ganesha Kernel VM, Page-Cache & Pure-NFS Network Tuning
vm.nr_hugepages = 0

# Bounded NVMe/Btrfs lzo writeback: 128M/384M @ 500/3000cs avoids premature balance_dirty_pages stalls
vm.dirty_background_bytes = 134217728
vm.dirty_bytes = 402653184
vm.dirty_writeback_centisecs = 500
vm.dirty_expire_centisecs = 3000
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1

# L2-cache-aware 1GbE TCP buffers & TX pacing for CUBIC + pfifo_fast (Linux 6.12.5-starfive)
net.core.rmem_max = 2097152
net.core.wmem_max = 2097152
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 131072 2097152
net.ipv4.tcp_wmem = 4096 65536 2097152
net.ipv4.tcp_limit_output_bytes = 262144
net.ipv4.tcp_slow_start_after_idle = 0
net.core.busy_read = 0
net.core.busy_poll = 0
net.core.netdev_budget = 1200
net.core.netdev_max_backlog = 4096
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
```

#### 3. `/etc/ganesha/ganesha-vf2-ganesha.conf`
```hcl
# DREW-V Labs // BrakerBox-VF2:Ganesha Pure NFSv4.2 Server Config (Ganesha 6.5)
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_UDP = false;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    Enable_NFSACL = false;
    Enable_TCP_keepalive = true;
    Mount_Path_Pseudo = true;
    RPC_Ioq_ThrdMax = 64;
    RPC_Max_Connections = 256;
    Enable_NFS_Stats = false;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 0, 1, 2;
    Only_Numeric_Owners = true;
    Delegations = false;
}

MDCACHE {
    NParts = 17;
    Entries_HWMark = 131072;
    Chunks_HWMark = 2048;
    Chunks_LWMark = 512;
    Dir_Chunk = 128;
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

#### 4. `/etc/udev/rules.d/61-brakerbox-vf2-ganesha-storage.rules`
```udev
# DREW-V Labs // BrakerBox-VF2:Ganesha Dual-Media Storage Queue Tuning
# Order matters on Linux 6.12+: add_random resets read_ahead_kb via queue_limits_commit_update, so read_ahead_kb is strictly LAST.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/io_timeout}="3000", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
```

#### 5. `/etc/modprobe.d/95-brakerbox-vf2-ganesha-blacklist.conf`
```ini
# DREW-V Labs // BrakerBox-VF2:Ganesha Race-Car Kernel Module Blacklist (Pure NFS-Ganesha)
blacklist venc
blacklist vdec
blacklist jpu
blacklist pvrsrvkm
blacklist aic8800_bsp
blacklist aic8800_fdrv
blacklist aic8800_btlpm
blacklist bluetooth
blacklist btusb
```

---

<div align="center">

𓃰 [DREW-V LABS](https://github.com/drewv-labs) // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
