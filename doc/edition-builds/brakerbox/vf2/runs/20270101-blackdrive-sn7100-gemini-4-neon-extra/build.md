<div align="center">

# BrakerBox-VF2:BlackDrive (`SN7100`)

*Hyper-Tuned StarFive VisionFive 2 (`JH7110`) + `1TB WD_BLACK SN7100` (`4Kn` NVMe) Lightweight Edge Data-Broker Edition*

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BrakerBox-VF2:BlackDrive` (`SN7100` Subgroup)** as a reproducible, single-NVMe (`nvme-direct`) 1U RISC-V edge data-broker Edition anchored on the **[StarFive VisionFive 2 v1.3B](https://www.starfivetech.com/en/site/boards)** (`StarFive JH7110`, 4× 2-Wide In-Order `SiFive U74-MC` harts @ `1.5 GHz`, `8 GB` LPDDR4) booting off microSD and paired with a dedicated underside M.2 **`1TB WD_BLACK SN7100`** NVMe payload (`15b7:5045`, FW `7615M0WD`, BiCS8 TLC, `32 MiB` active HMB, `MDTS=7` [`512 KiB`]) formatted in native **`4Kn` (`4096`-byte)** sectors.

Running **PostgreSQL 18.7 `io_uring`**, userspace **NFS-Ganesha V15.13**, and **`PigeonCoop` (`eb7e1d0`)** (embedded pure-Go MQTT v3.1.1 → PostgreSQL CTD ingestor), `BrakerBox-VF2:BlackDrive` is distinct from multi-drive RAID `BlackVault` hub topologies and is tuned directly against `JH7110` + `SN7100` silicon physics:
* **PostgreSQL 18.7 `io_uring` + `wal_compression = lz4` + `32 MiB` HMB Unlock:** Pairs native `4Kn` Dual-LVM (`ext4` `/mnt/nvme_pgdata` [since `CONFIG_XFS_FS` is unset in `6.12.5-starfive`] + `Btrfs zstd:1` `/mnt/nfs_vault`), exact `Sv39` `2 MB` HugePages (`vm.nr_hugepages = 1155`, `huge_pages = on`), **`wal_compression = lz4`** (**`+31.8%`** post-checkpoint In-Order U74 OLTP TPS vs. `zstd`!), `effective_io_concurrency = 16`, and `io_combine_limit = 256kB` (`io_max_combine_limit = 512kB` matching `SN7100` `MDTS=7`). Delivers **`1.83×`** cold-cache Bitmap Heap Scan speedup buffered (`45.83 s`, min `38.50 s`, **`6.63×`** vs. `worker`) and **`2.35×`** with `O_DIRECT` (`35.76 s`, **`-98.7%` context switches**, **`0` PLDA MSI timeouts**), while lifting sustained 180 s remote Scale 300 RW **`+19.8%`** (`1,430.7 → 1,714.5 TPS`, `p99 23.66 → 20.41 ms`) and Scale 100 peak RW to **`2,049.0 TPS`**.
* **Zero-SLC-Cliff Sustained Storage & JH7110 PLDA MSI-X Hardening:** Proved flat **`346.94 MiB/s`** (`<0.78%` variance) across `160 GiB` continuous sequential writes and **`332.10 MiB/s` (`42,509 IOPS`, `fsync p99 6.91 ms`)** across a `180 s` preconditioned `16 GiB` (`512×` HMB) 8K randwrite + `fsync=16` soak (`218.4 GiB` total writes, NVMe flat `24 °C`, `0` thermal throttles). Enforces `APST=0 / PS=0`, `io_timeout = 3000 ms`, `rq_affinity = 1`, stock `MRRS = 512 B`, and Linux `6.12` `add_random`-before-`read_ahead_kb` ordering (`nvme=256 KiB`, `mmcblk=512 KiB`).
* **3-Way SiFive PLIC IRQ Isolation & `starfive-dwmac` NIC:** Isolates `nvme0q0..q4` → **`CPU 0`**, `dw-mci` microSD → **`CPU 2`**, and `eth0` → **`CPU 3`**, leaving **`CPU 1`** uncontended for PostgreSQL / `PigeonCoop`. Combines `1024/1024` rings, `rx-usecs = 50` (hw `49`) / `tx-usecs = 250` / `tx-frames = 16`, `RPS = 0 / XPS = 0`, and L2-aware `2 MiB` CUBIC TCP buffers — cutting ping avg RTT **`-49.0%`** (`0.351 → 0.179 ms`), GMAC RX overflows **`-33.2%`**, and bidirectional outbound retransmits **`-36.3%`**.
* **Zero-Drop `PigeonCoop` (`eb7e1d0`) P2 Broker & Warning-Free NFS-Ganesha V15.13:** P2 batching (`batch_size = 4000`, `flush_interval = 50ms`, `queue_size = 131072`, `max_conns = 24`, `min_conns = 4`, `GOMEMLIMIT = 256MiB`, `GOGC = 100`, `MemoryHigh = 384M`) cuts heartbeat `p99` **`-50.0%`** (`100.1 → 50.0 ms`), lifts peak commit **`+68.8%`** (`4,742 → 8,003 rows/s`), and commits **`1,202,000 / 1,202,000` (`100.00%` zero-drop, `0` sequence gaps)** across a 5-minute multi-checkpoint mixed-payload soak at `34.8 MiB` peak memory. Warning-free Ganesha V15.13 + `Btrfs zstd:1` + `MemoryHigh = 2560M` boosts compressible `1M` NFS writes **`+38.7%`** (`p999 -51.4%`, `0` warnings, `0` cgroup stalls).
* **RaceCar Rootfs Trim (`-52.7%` Footprint):** Strips `74` build/compiler/bench/PG19/XFS bloat packages and masks NFSv3/RPC daemons (`rpcbind`, `nfs-ganesha-lock`, `rpc-statd`, `sysstat-rotate.timer`), shrinking rootfs from `1,721 MiB → 815 MiB` (`12` running services, 4 TCP ports `:22/:1883/:2049/:5432`, `0` failed units) with full post-trim parity (`-31.7%` idle CPU cycles, `12/12 [PASS]` Day-1 ORT).

*For full burst vs. sustained matrices, PyArrow showdown tables, rejected experiments, and portability caveats, see [tuning-process.md](./tuning-process.md).*

---

## 2. Hardware, Provenance Tags & 3-Way PLIC IRQ Topology

| Subsystem / Tag | Specification | Notes |
| :--- | :--- | :--- |
| **`run_id` / Model** | `20270101-blackdrive-sn7100-gemini-4-neon-extra` | `generator_model = gemini-4-neon-extra` |
| **Board / SoC** | StarFive VisionFive 2 v1.3B (`StarFive JH7110`) | 4× `SiFive U74-MC` (2-Wide In-Order) @ `1.5 GHz` (`performance`), `Sv39` MMU, `2 MiB` shared L2 |
| **OS / Kernel** | Debian `forky/sid`, `Linux 6.12.5-starfive #70SF SMP riscv64` | `CONFIG_PREEMPT_NONE=y`, `CONFIG_HZ=100`, `cubic + pfifo_fast`, `ext4` + `btrfs` (`CONFIG_XFS_FS` unset) |
| **System Memory** | `8 GB` LPDDR4 (`7,890 MiB` usable, `1.5 GiB` CMA; `4 GB` profile supported) | `1,155 × 2 MB` `Sv39` HugePages locked (`4.9 GiB` available quiescent, `0` swap) |
| **`boot_media`** | `sd` (`128 GB` microSD `mmcblk1`, `DW MMC` HS 4-bit) | `mmcblk1p4` `ext4` (`noatime,nodiratime,commit=60`, `sched=none`, `rq_affinity=2`, `ra=512 KiB`, `815 MiB` used) |
| **`drive_subgroup` / `broker_mode`** | **`sn7100`** / **`nvme-direct`** (single M.2 NVMe) | **`1TB WD_BLACK SN7100`** (`15b7:5045`, FW `7615M0WD`, `Gen2 ×1` `5.0 GT/s`, `MaxPayload 128 B`, `MRRS 512 B`, **`MDTS=7` [`512 KiB`]**, **`32 MiB` active HMB** [`hmpre=64 MiB`], native **`4Kn`**, `APST=0 / PS=0`, `io_timeout=3000 ms`, `rq_affinity=1`, `ra=256 KiB`) |
| **Dual-LVM Storage Layout** | `vg_braker` (`931.51 GiB` on `nvme0n1`) | `lv_pgdata` (`791.78 GiB`, `4Kn ext4`, `/mnt/nvme_pgdata`) + `lv_nfsvault` (`111.78 GiB`, `4Kn Btrfs compress=zstd:1`, `/mnt/nfs_vault`) + `27.95 GiB` VG free reserve |
| **Primary Network (`eth0`)** | `starfive-dwmac` (`stmmac` + `YT8531` GbE PHY, MTU `1500`) | `1000Mb/s` Full, `1024/1024` rings, `rx-usecs=49(50)` / `tx-usecs=250` / `tx-frames=16`, `RPS=0 / XPS=0`, `PLIC IRQ 15–17 → CPU 3` |
| **`CarrierPigeons` Runtime** | Commit **`eb7e1d0`** (`pigeoncoop`, `pigeoneer`, `pigeons`) | Static `go1.27.5` `CGO_ENABLED=0 GOOS=linux GOARCH=riscv64 GORISCV64=rva20u64` |

### 4-Hart Core Partitioning & 3-Way PLIC IRQ Map

| SiFive U74 Hart | Dedicated Subsystem Role | Pinned IRQ / Affinity Mechanism |
| :--- | :--- | :--- |
| **`CPU 0`** | **NVMe PCIe1 MSI-X Completions (`nvme0q0..q4`)** | PLDA `9c0000000.pcie` PCI-MSI funnel (isolated from NIC & microSD) |
| **`CPU 1`** | **Uncontended PostgreSQL 18.7 & `PigeonCoop` Compute** | Zero peripheral hardirq preemption |
| **`CPU 2`** | **microSD (`dw-mci`) Interrupts + Secondary Compute** | `/proc/irq/{71,79}/smp_affinity_list = 2` (`mmcblk1` `rq_affinity = 2`) |
| **`CPU 3`** | **1GbE `eth0` Hardirq + NAPI Softirq** | `/proc/irq/{15,16,17}/smp_affinity_list = 3` (`RPS = 0`, `XPS = 0`) |

---

## 3. Six-Layer `BrakerBox-VF2:BlackDrive` Tuning Stack

Compiled and converged idempotently (`62 [SKIP]` full Pass 2, `12/12 [SKIP]` edition layers) by [brakerbox-vf2-blackdrive.sh](../../../../../src/deeptune/brakerbox-vf2-blackdrive.sh), supporting `check [--pre-forge]`, `apply [--dry-run]`, `status`, `verify` / `--verify`, and `rollback` / `--rollback`:

1. **Kernel VM, `Sv39` HugePages & L2-Aware TCP (`/etc/sysctl.d/96-brakerbox-vf2-blackdrive.conf`):** Byte-bounded dirty writeback (`32 MiB` background / `128 MiB` hard cap), `vm.nr_hugepages = 1155` (8 GB) / `600` (4 GB), and `2 MiB` CUBIC TCP buffers (`tcp_limit_output_bytes = 1048576`, `tcp_slow_start_after_idle = 0`).
2. **PostgreSQL 18.7 `io_uring` + `lz4` WAL & VIP QoS (`/etc/postgresql/18/main/conf.d/99-z-brakerbox-vf2-blackdrive.conf`):** `shared_buffers = 2GB` (`1GB` on 4 GB boards), `huge_pages = on`, `io_method = io_uring`, `effective_io_concurrency = 16`, `io_combine_limit = 256kB`, `io_max_combine_limit = 512kB`, **`wal_compression = lz4`**, `wal_buffers = 64MB`, `max_worker_processes = 12`, `jit = off`, plus `CPUWeight=200`, `IOWeight=500`, `Nice=-5`, `LimitMEMLOCK=infinity`.
3. **Dual-Media Storage Udev Rule, `APST=0 / PS=0` & Slonik Cleanup (`/etc/udev/rules.d/61-brakerbox-vf2-blackdrive-storage.rules`):** Writes `add_random=0` strictly before `read_ahead_kb` (`256` NVMe, `512` microSD) for Linux `6.12+`, `rq_affinity=1` (NVMe) / `2` (SD), `io_timeout=3000`, disables NVMe APST (`-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null`) & locks PS 0, removes stale Slonik `btrfs` blacklists, remounts `/` (`noatime,nodiratime,commit=60`) and `/mnt/nfs_vault` (`compress=zstd:1`), and caps `journald` at `32M`.
4. **Warning-Free NFS-Ganesha V15.13 (`/etc/ganesha/ganesha-blackdrive.conf`):** Dynamically inherits `EXPORT` blocks from `/etc/ganesha/ganesha.conf` with zero hardcoded CIDRs, removes deprecated `Nb_Worker` / `Chunks_LWMark`, sets `RPC_Ioq_ThrdMax = 256`, `MDCACHE NParts = 17 / Entries_HWMark = 65536`, `1 MiB` `MaxRead/Write`, and cgroup yield (`CPUWeight=30`, `IOWeight=25`, `Nice=5`, `MemoryHigh=2560M`).
5. **`PigeonCoop` P2 QoS & Non-Broker/RPC Daemon Strip:** Sets `GOMEMLIMIT=256MiB`, `GOGC=100`, `MemoryHigh=384M` (`90-brakerbox-vf2-blackdrive.conf`), disables redundant `pigeoneer.service` when `pigeoncoop` (`self_observe=true`) is active, and disables/masks `isp-ctrl` (`SIGKILL` reap), `exim4`, `docker/containerd/registry`, `rpcbind.service/.socket`, `nfs-ganesha-lock.service`, `rpc-statd.service`, and `sysstat-rotate.timer`.
6. **Boot-Persistent IRQ/NIC/NVMe/Governor Unit (`brakerbox-vf2-blackdrive-tune.service`):** Locks 1.5 GHz `performance`, enforces NVMe `APST=0 / PS=0 / io_timeout=3000`, applies dual-media queue/mount guards, pins `dw-mci → CPU 2` and `eth0 → CPU 3`, and converges `starfive-dwmac` `1024/1024` rings, `50/250/16` coalescing, and `RPS=0 / XPS=0`.

---

## 4. Reference Telemetry & Benchmarks (`2027-01-01` `SN7100` Characterization)

| Subsystem & Regime | Stock Baseline | Tuned `BrakerBox-VF2:BlackDrive` (`SN7100`) | Verified Gain |
| :--- | :--- | :--- | :--- |
| **NVMe Burst (`fio-3.41`, `4Kn ext4`, `O_DIRECT`)** | `4K psync`: `38,894 IOPS` (`151.9 MiB/s`) | **`4K io_uring`: `94,988 IOPS` (`371.1 MiB/s`)** · `8K Mix`: **`431.4 MiB/s`** · `128K`: **`373.4 MiB/s`** | **`2.44×` IOPS** (`0` PLDA MSI timeouts) |
| **NVMe Sustained (`160 GiB` Seq + `180 s` `512×` HMB `fsync`)** | — *(untested on stock)* | **`346.94 MiB/s` flat (`<0.78%` var)** · **`332.1 MiB/s` (`42.5k IOPS`, `fsync p99 6.91 ms`)** | **Zero SLC cliff**, NVMe `24 °C` flat, `0` throttles |
| **1GbE `eth0` LAN (`MuleBox` `2.5GbE`)** | `0.351 ms` ping · `+464` GMAC ov · `100% CPU0` | **`0.179 ms` ping** · `+310` GMAC ov · **`100% CPU3`** | **`-49.0%` RTT**, **`-33.2%`** overflows, **`-36.3%`** retx |
| **PG 18.7 `wal_compression` (`S300`, `c=16`, post-ckpt)** | `zstd`: `1,233.87 TPS (12.97 ms)` | **`lz4`: `1,626.49 TPS (9.84 ms)`** | **`+31.8%` TPS / `-24.1%` latency** |
| **PG 18.7 Sustained 180 s `S300` (`~4.5 GB`, `c=16`)** | `1,430.71 TPS` (`p50 9.79 / p99 23.66 ms`) | **`1,714.47 TPS` (`p50 8.02 / p99 20.41 ms`)** | **`+19.8%` sustained TPS / `-13.7%` p99** |
| **PG 18.7 `50M`-Row Cold Bitmap (`991k` blks, PyArrow)** | `sync(0)`: `84.06 s` · `worker(3)`: `303.98 s` (`139` polls) | **`io_uring` buf: `45.83 s` (`38.50 s` min)** · **`O_DIRECT`: `35.76 s` (`0` polls)** | **`1.83×–2.35×` vs. `sync(0)` (`6.63×–8.50×` vs. `worker`)** |
| **`PigeonCoop` (`eb7e1d0`) Heartbeat & Peak Ramp** | HB `p99 100.1 ms` · Peak `4,742 rows/s` | **HB `p99 50.0 ms`** · **Peak `8,003 rows/s`** · Wave `94.15%` (`p99 -45.8%`) | **`-50.0%` HB p99 / `+68.8%` peak commit** |
| **`PigeonCoop` Sustained 5-Min Multi-Checkpoint (`4k/s`)** | — | **`1,202,000 / 1,202,000` (`100.00%`, `0` drops, `0` seq gaps)** | `34.8 MiB` peak RAM, `2` live `CHECKPOINT`s |
| **NFS-Ganesha V15.13 (`1M` Comp50 Write)** | `42.83 MiB/s` (`p99 658.5 / p999 2,466 ms`, `2` warns) | **`59.39 MiB/s` (`p99 467.7 / p999 1,200 ms`, `0` warns)** | **`+38.7%` BW / `-51.4%` p999 / `0` cgroup stalls** |
| **60 s Triple-Play Contention (PG + NFS + Coop)** | `137.95 TPS`, `84.3 MiB/s` NFS, `28.45%` Coop | **`210.28 TPS (+52.4%)`, `128.2 MiB/s (+52.1%)`, `97.89%` Coop** | **`+69.44 pt` Coop recovery**, `3-way` IRQs, `23 °C` NVMe |
| **Phase 2 RaceCar Trim & Day-1 ORT** | `1,721 MiB` (`474` pkgs) | **`815 MiB` (`400` pkgs, `-52.7%`)**, `62 [SKIP]` Pass 2, **`12/12 [PASS]` ORT** | `-31.7%` idle CPU cycles, `0` failed units, `100%` parity |

---

## 5. Installation, Verification, Rollback & Golden Image

### Quickstart Bootstrap & Lifecycle Commands
```bash
# 1. Dry-run preview (zero system mutation)
bash /usr/local/share/brakerrak/engine/src/deeptune/brakerbox-vf2-blackdrive.sh apply --dry-run

# 2. Provision & converge the full BrakerBox-VF2:BlackDrive build
sudo brakerrak --role brakerbox --tune blackdrive --hostname brakerbox-vf2 --subnet 192.0.2.0/24 --no-mqtt --nfs-ganesha

# 3. Verify Pass-2 idempotency (100% [SKIP] across all layers) and run fail-closed live checks
sudo brakerrak --role brakerbox --tune blackdrive --hostname brakerbox-vf2 --subnet 192.0.2.0/24 --no-mqtt --nfs-ganesha --no-apt-update
bash /usr/local/share/brakerrak/engine/src/deeptune/brakerbox-vf2-blackdrive.sh --verify
bash /usr/local/share/brakerrak/engine/src/deeptune/brakerbox-vf2-blackdrive.sh status

# 4. Capture Day-1 Operational Readiness Test (ORT) & CTD provenance snapshot (12/12 [PASS])
sudo brakerrak ort --stage day1-post-forge

# 5. Rollback to stock RVDK baseline (preview with --dry-run first)
sudo bash /usr/local/share/brakerrak/engine/src/deeptune/brakerbox-vf2-blackdrive.sh rollback --dry-run
sudo bash /usr/local/share/brakerrak/engine/src/deeptune/brakerbox-vf2-blackdrive.sh rollback
```
> **Hardware Reboot Note:** StarFive VisionFive 2 v1.3B boards with an active M.2 PCIe payload can stall in OpenSBI/PCIe reset during a software warm `systemctl reboot`. Perform a full power cycle when rebooting bare-metal nodes.

### Golden Image & Provenance Bundle
* **Artifact Directory:** `releases/brakerrak/`
* **Golden Image:** `drewvlabs-brakerbox-vf2-blackdrive-debian-13-riscv64.img.zst` (`273,462,245` bytes / `260.79 MiB` `zstd -19`, `9.84%` ratio from `2,651 MiB` raw image / `734.0 MiB` sysprepped `ext4`, `21,164` files; fail-closed audit `[BRAKERRAK:AUDIT:OK]`)
* **Golden Image SHA-256:** `42156c5dfacb383988bb5811973e0b6e63f04f4398701cc1804d34ea6d6e3fb9` (sidecar `.sha256` + `drewvlabs-brakerbox-vf2-blackdrive-provenance.json` manifest)
* **Default Appliance Login:** `braker` (UID/GID `1000`, passworded `sudo`), hostname `brakerbox-vf2`, scrubbed `/etc/machine-id`, zero SSH host keys or LAN CIDRs; run `sudo brakerrak init-payload` on first boot to initialize a unique payload cluster & cryptographic `PigeonCoop` secrets.

---

### Reference Configuration Artifacts

#### 1. `/etc/postgresql/18/main/conf.d/99-z-brakerbox-vf2-blackdrive.conf` (`8 GB` Profile)
```ini
max_connections = 150
max_worker_processes = 12
max_parallel_workers = 4
max_parallel_workers_per_gather = 3
max_parallel_maintenance_workers = 2

shared_buffers = 2GB
huge_pages = on
huge_page_size = 2MB
effective_cache_size = 5GB
work_mem = 32MB
maintenance_work_mem = 512MB

io_method = io_uring
io_workers = 3
io_max_concurrency = 64
effective_io_concurrency = 16
maintenance_io_concurrency = 16
io_combine_limit = 256kB
io_max_combine_limit = 512kB
track_io_timing = on

wal_compression = lz4
wal_buffers = 64MB
wal_writer_delay = 20ms
wal_writer_flush_after = 1MB
min_wal_size = 2GB
max_wal_size = 16GB
checkpoint_timeout = 15min
checkpoint_completion_target = 0.9
bgwriter_delay = 50ms
bgwriter_lru_maxpages = 400
bgwriter_lru_multiplier = 4.0

random_page_cost = 1.1
seq_page_cost = 1.0
default_statistics_target = 200
jit = off
```

#### 2. Recommended `/etc/pigeoncoop/pigeoncoop.toml` P2 Ingest & Observer Settings
```toml
self_observe   = true
poll_interval  = "5s"
spool_capacity = 10000

[database]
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
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
