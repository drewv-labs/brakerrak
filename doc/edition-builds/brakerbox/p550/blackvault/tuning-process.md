<div align="center">

# BrakerBox-P550:BlackVault — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Systems Methodology, 3-Tier Storage & Dual-xHCI RAID 10 Ablations, Dual-1GbE `bond0` Characterization, 54-Pass PostgreSQL 18.7 `io_uring` PMU Showdown, Root-Cause Postmortems, Race-Car RockOS Trim & Cold-Reboot Golden Image Proof on SiFive HiFive Premier P550 (ESWIN EIC7700X @ 1.80 GHz)*

> The RockOS `BrakerBox-P550:BlackVault` build was tuned & validated on bare-metal SiFive HiFive Premier P550 (`ESWIN EIC7700X` @ `1.80 GHz` RockOS) hardware paired with a PCIe Gen3 ×4 `2 TB WD_BLACK SN850X`, two independent 4-bay USB 3.2 Gen 1 Btrfs RAID 10 enclosures (`WarmVault` `4×12 TB` CMR + `ColdVault` `4×6 TB`), and an external RISC-V `Milk-V Titan` synthetic load generator.

</div>

---

## 1. Document Purpose & Experimental Method

This engineering log accompanies [build.md](./build.md) as a complete, reproducible record of **how** and **why** `BrakerBox-P550:BlackVault` was migrated from [legacy `1.40 GHz` Ubuntu `24.04`](../legacy-ubuntu-24-04/blackvault/tuning-process.md) to `1.80 GHz` RockOS (`6.6.88-win2030`), empirically ablated across all six subsystem layers, trimmed from `6,314 MiB → 1,030 MiB` (`-83.7%`), compiled into [brakerbox-p550-blackvault.sh](../../../../../src/deeptune/brakerbox-p550-blackvault.sh), cold-reboot verified (`33.07 s`, `running`, `20/20 [PASS]` Day-1 ORT), and captured as a fail-closed audited Golden Image.

```mermaid
flowchart LR
    A["0. Backup & RockOS 1.80 GHz Flash"] --> B["1. L0–L6 Controlled Ablations"]
    B --> C["2. Race-Car Bloat Trim & Parity"]
    C --> D["3. Compile DeepTune & Cold-Reboot Proof"]
    D --> E["4. Audited Golden Image Capture"]
    E --> F["5. Production Restore & Mesh Verification"]
```

### Core Experimental Invariants
1. **Strict Phase Isolation:** Phase 1 (Layers 0–6 ablations + Triple-Play thermal/contention soak) completed 100% before Phase 2 (Race-Car trim + zero-regression parity), which completed 100% before Phase 3 (DeepTune compilation, Pass-2 `[SKIP]` idempotency, cold-reboot verification, Golden Image capture, and CI validation).
2. **External Load Generation:** All `iperf3`, `pgbench`, NFSv4.1 `fio` + metadata, pure-Go `PigeonCoop` MQTT firehose, and Triple-Play workloads executed from an external RISC-V `Milk-V Titan` (`UltraRISC UR-DP1000`, 8 harts @ `2.0 GHz`, `64 GiB` DDR4 ECC) over switched LAN.
3. **Cold-Cache Determinism & PyArrow Aggregation:** Every PostgreSQL 18.7 `io_method` pass stopped `postgresql@18-main`, dropped page cache (`sync && echo 3 > /proc/sys/vm/drop_caches`), restarted PG 18.7, reset stats, and collected `Sscofpmf` hardware PMU counters across `N = 3` randomized iterations (`54` total cold passes, `seed = 20261227`), aggregated exclusively via `pyarrow`.
4. **Zero-Trust Cold-Reboot Proof:** Every tuning layer was verified across a full cold reboot (`sudo systemctl reboot`), validating `bond0` permanent MAC adoption, `4-hart` PLIC IRQ persistence after `eic7700x-irq-affinity.service`, all 5 mounts, 3-tier queue sysfs, SN850X `APST=0/PS0`, and `20/20 [PASS]` Day-1 ORT.

---

## 2. Phase 0 — Migration from Ubuntu `6.12.33` to RockOS `6.6.88-win2030` (`1.80 GHz`)

### Bare-Metal OS & SPI NOR Firmware Upgrade
1. **Rescue Initramfs Raw Capture & RockOS Flash:** Booted into an initramfs shell over the SOM UART (`115200 8N1`), archived the unmounted Ubuntu `24.04` eMMC image with SHA-256 verification, wrote the RockOS GPT partition layout (`p1` `2G` `/boot`, `p2` `4G` swap, `p3` `110.5G` `/`), flashed RockOS `20250630_20250818` `boot-rockos.ext4` and `root-rockos.ext4`, and expanded both filesystems online.
2. **SPI NOR `1.80 GHz` Unlock:** Loaded `bootloader_secboot_ddr5_hifive-p550.bin` (`4,299,416` bytes, SHA-256 verified) via U-Boot `ext4load`, burned SPI NOR (`es_burn write 0x90000000 flash`), and reset U-Boot env (`env default -a -f; env save; reset`), upgrading to `Firmware v1.5` / `OpenSBI v1.5` / `U-Boot 2024.01-gb53a75e3` and unlocking **`1,800,000 kHz`** (`+28.6%`) across all 4 `SiFive P550` harts.
3. **Kernel Architectural Trade-Offs Audited (`/boot/config-6.6.88-win2030`):**

| Capability / Constraint | Legacy Ubuntu `6.12.33` ([Archived](../legacy-ubuntu-24-04/blackvault/build.md)) | RockOS `6.6.88-win2030` (`P550:BlackVault`) | RockOS `BlackVault` Architectural Adaptation |
| :--- | :--- | :--- | :--- |
| **CPU Clock Ceiling** | `1.40 GHz` locked | **`1.80 GHz` unlocked (`+28.6%`)** | Lock all 4 harts to `1,800 MHz` `performance`; active `pwm1 = 60%` fan floor (`~3,750 RPM`) |
| **Usable Linux RAM** | `31.4 GiB` | **`25.4 GiB`** (`6 GiB` DTB `mmz_nid_0_part_0`) | Retain stock DTB; downsize PG `shared_buffers` `8GB → 6GB` (`+75.7%` `S1000` RW over `8GB`!) & Ganesha `MemoryHigh` `6G → 4G` |
| **HugePages (`HUGETLBFS` / `THP`)** | `CONFIG_HUGETLBFS=y` (`4,283×2MB`) | **`# CONFIG_HUGETLBFS is not set`** | Set `huge_pages = off`, scrub dead `90-rvdk-pg18-hugepages.conf`, mitigate 4K dTLB overhead with `6GB` `shared_buffers` |
| **Packet Schedulers (`tc`)** | `sch_fq`, `sch_htb`, `sch_fq_codel`, `cls_flower` | **`pfifo_fast` only; `CONFIG_TCP_CONG_BBR=y`** | Rely on `BBR` internal pacing + `16 MiB` TCP + `RPS=0xe` + cgroup v2 CPU/IO weights (`0` bidir retransmits) |
| **Userspace NFS Server** | `nfs-ganesha 4.3` | **`nfs-ganesha 5.9-5`** (broken NFSv4.2 `READ_PLUS`) | Pin `Minor_Versions = 0, 1;` + `RPC_Ioq_ThrdMax = 64` (Postmortem #1) |
| **Stock Quiescent Baseline (L0)** | — | `470.0M` cyc / `445.5M` inst (`0.95` IPC), `2,055` ctx-sw, `10.44 W` `INA226`, `38.98/38.52 °C`, `1,472` pkgs, `6,314 MiB` rootfs, `pvrsrvkm` loaded | Race-Car trim eliminates `1,112` pkgs (`-5.28 GiB`) and drops idle power to `9.94 W` even at `pwm1 = 60%` |

---

## 3. Phase 1 — Controlled Layer 1–6 Ablations

### 3.1 Layer 1: 3-Tier Storage (`4Kn` XFS NVMe + Dual-xHCI RAID 10 + HS400 eMMC)

#### A. Tier 0 `4Kn` XFS NVMe (`2 TB WD_BLACK SN850X`, `numjobs <= 2` SMMU-Safe)
* **APST=1/PS4 Stock vs. APST=0/PS0 Tuned:** Disabling factory `APST` (`nvme set-feature -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null` + `-f 0x02 -v 0`) lifted `8K` `io_uring` random read **`+10.7%`** (`547.6 → 606.3 MiB/s`, `70,082 → 77,593 IOPS`) and tightened p99 latency **`-19.1%`** (`1,028.1 → 831.5 µs`).
* **`rq_affinity = 1` vs. `rq_affinity = 2` on Linux `6.6.88` vs. `6.12.33`:**
  * On `6.12.33` (`1.4 GHz`), `rqa=2` caused a `-52.6%` `8K` write cliff. On `6.6.88` (`1.8 GHz`), apples-to-apples synthetic `fio` showed `rqa=2` edged `rqa=1` by `+6.0%` (`77.7k` vs `73.3k` 8K RR) and `+3.5%` (`57.8k` vs `55.9k` 8K RW), **at the cost of `+35.2%` cross-hart RISC-V SBI `IPI1` interrupts** (`913,177 → 1,234,682`).
  * Testing both on real **50M-row cold-cache PostgreSQL 18.7 `io_uring` scans** resolved it decisively: `rqa=1` (`Seq 38,679.4 ms`, `Bitmap 18,735.9 ms`) vs. `rqa=2` (`Seq 38,857.7 ms`, `Bitmap 18,700.2 ms`) — `< 0.5%` neutral on real DB workloads while `rqa=1` saves `321k+` cross-hart SBI IPIs and protects forward compatibility with Linux `6.12+`. Retained **`rq_affinity = 1`**.

#### B. Tier 1 (`WarmVault`) & Tier 2 (`ColdVault`) Dual-xHCI RAID 10 + `zstd:3` vs. `zstd:1`
* **Dual-Controller Hardware Proof (`/proc/interrupts` deltas during solo `fio`):**
  * `WarmVault` (`4×12 TB` CMR) drove `IRQ 94` (`xhci-hcd:usb1`, `PLIC 85`) from `3,894 → 24,650` (`+20,756`), while `IRQ 95` (`xhci-hcd:usb3`) stayed `4,747 → 4,747` (`+0`).
  * `ColdVault` (`4×6 TB`) drove `IRQ 95` (`xhci-hcd:usb3`, `PLIC 86`) from `4,747 → 25,870` (`+21,123`), while `IRQ 94` moved `+105` (idle housekeeping).
  * Simultaneous `1M` `O_DIRECT` reads achieved **`94.0 + 63.2 = 157.2 MiB/s`** (`97.8%` of `96.6 + 64.2 = 160.8 MiB/s` solo).
* **Btrfs Compression CPU Ablation (`1 GiB` 50%-comp write + `end_fsync=1`, `64M/256M` dirty cap, `ra=1024K`):**
  | Vault | `compress=zstd:3` (Stock) | `compress=zstd:1` (Tuned) | Sys CPU Reduction | Cold Buffered Seq Read (`ra=1024K`) |
  | :--- | :--- | :--- | :--- | :--- |
  | **`WarmVault` (`4×12 TB`)** | `93.5 MiB/s`, `sys = 47.9%` | `84.1 MiB/s`, **`sys = 10.7%`** | **`4.48×` lower CPU** | **`152.8 MiB/s`** |
  | **`ColdVault` (`4×6 TB`)** | `53.9 MiB/s`, `sys = 27.7%` | `50.0 MiB/s`, **`sys = 6.3%`** | **`4.40×` lower CPU** | **`100.0 MiB/s`** |

#### C. Real HS400 eMMC (`mmcblk0p3` on `/var/tmp`, avoiding `/tmp` `tmpfs` trap)
* Initial eMMC `fio` inadvertently targeted `/tmp` (mounted on `tmpfs` in RockOS, yielding bogus `126k IOPS`). Re-running on `/var/tmp/emmc_fio` (verified `/dev/mmcblk0p3 ext4`) proved **`scheduler = none` + `rqa=1` + `ra=128K`** beats `mq-deadline`:
  * `4K` Rand Read: `9,578 IOPS (p99 5,603.3 µs)` → **`9,762 IOPS (p99 1,761.3 µs, -68.6%)`**
  * Mixed `4K 70/30`: `p99 5.997 ms R / 12.911 ms W` → **`p99 3.949 ms R (-34.2%) / 3.981 ms W (-69.2%)`**.

### 3.2 Layer 2: Dual-1GbE `bond0` (`end0 + end1`) + 4-Hart PLIC IRQ Isolation
Ablating five `st_gmac` ring/coalescing/RPS configurations from `Milk-V Titan` into `bond0` (`balance-alb`) established **`N3`** (`bbr`, `1024/1024` rings, `rx=32µs / tx=128µs / 16f`, `GRO=on`, `RPS=0xe`, `RFS=32768`, `16 MiB` TCP buffers) as #1 across RTT (`0.142 → 0.101 ms`, `-28.9%`), jitter (`0.010 ms`), and 4-stream bidirectional throughput (`1,527.0 → 1,856.9 Mbps`, `+21.6%` aggregate / `+36.3%` egress, **`0` retransmits IN and `0` retransmits OUT** vs. stock `10,809` client retransmits).

### 3.3 Layer 3: PostgreSQL 18.7 Ablation Matrices & 54-Pass Cold-Cache Showdown
1. **`wal_compression` (`Scale 100`, `c=16`, `30 s` post-`CHECKPOINT`):** `zstd` (`2,447.0 TPS`, `89.5 MiB` WAL) suffered severe scalar compression overhead on 4 harts; **`lz4`** delivered **`2,861.3 TPS` (`+16.9%` over `zstd`, `99.4%` of `off`'s `2,879.4 TPS`)** while cutting WAL **`4.29×`** (`618.3 → 144.0 MiB`).
2. **`shared_buffers` (`Scale 1000` `~15 GB`, `c=16`, `25.4 GiB` RockOS RAM without HugePages):**
   * `8GB`: collapsed to `1,536.3 TPS RW (10.414 ms)` / `9,913.4 TPS RO (1.614 ms)` due to oversized 4K page-table residency (`~2.09M` 4K PTEs without `CONFIG_HUGETLBFS`) colliding with OS page cache on the `15 GB` working set.
   * **`6GB` (Winner):** surged to **`2,699.2 TPS RW (5.928 ms, +75.7%)` / `16,153.6 TPS RO (0.990 ms, +62.9%)`**, preserving `+2 GiB` page cache for dual-vault Btrfs/Ganesha!
3. **`io_combine_limit` Cold-Cache Ablation (`50M` rows, `io_uring, eic=32`):** `64kB` (`39.80 s / 18.69 s`), `128kB` (`39.87 s / 18.75 s`), **`256kB` Winner (`39.00 s / 18.66 s`)**, `512kB` (`38.83 s / 18.68 s`).
4. **54-Pass `N = 3` Cold-Cache `Sscofpmf` PMU Analysis (`CONFIG_HUGETLBFS=n` dTLB Proof):**
   * Without `2 MiB` `Sv48` HugePages, `Parallel Seq Scan` recorded `709M–844M` `dTLB` load misses (vs. `~492M` on Ubuntu `6.12` with HugePages — `+44%–72%`), yet `1.80 GHz` clocks (`+28.6%`) overcame the 4K PTE penalty across every single workload:
   * **Bitmap Heap Scan (`991.5k` blks):** `worker eic=32` hit `17,889.25 ms` (`434.3 MiB/s`, `2.42×` vs. `sync`), while **`io_uring eic=32`** hit **`19,273.59 ms` (`404.6 MiB/s`, `2.25×` vs. `sync`, `1.37×` faster than legacy `1.4 GHz` Ubuntu `BlackVault`)** while slashing `LLC` load misses **`-42.9%`** vs. `worker` (`47.2M` vs. `82.7M`).
   * **Parallel Seq Scan (`1.35M` blks):** **`io_uring + O_DIRECT eic=16`** took **#1 overall at `30,627.69 ms` (`341.9 MiB/s`, `-14.5%` faster than legacy `1.4 GHz` Ubuntu `BlackVault`)**, cutting `L1d` misses **`-47.2%`** (`5.45B → 2.88B`) and context switches **`-88.4%`** (`92.5k → 10.7k`).

### 3.4 Layer 4: NFS-Ganesha 5.9 Dual-Vault Threading Sweep (`WarmVault` + `ColdVault`)
| `RPC_Ioq_ThrdMax` (`WarmVault`, `zstd:1`, `NFSv4.1 nconnect=4`, `1 MiB`) | `1M` Write (`MB/s` / `p99`) | `1M` Read (`MB/s` / `p99`) | `4K` Sync Write (`IOPS` / `p99`) | Verdict |
| :--- | :--- | :--- | :--- | :--- |
| Stock RVDK (`zstd:3`, `nconnect=1`, 3 warnings) | `50.8 MB/s` / `513.8 ms` | `116.4 MB/s` / `246.4 ms` | `681 IOPS` / `62.1 ms` | `4K` warm capped at `26,169 IOPS` |
| `thr = 16` (`P550:BlackDrive` single-NVMe setting) | `55.1 MB/s` / `434.1 ms` | `117.8 MB/s` / `248.5 ms` | **`418 IOPS` / `125.3 ms` (STARVED!)** | Reject: 4 threads/hart starves multi-bay HDD seek queues |
| `thr = 32` | `49.2 MB/s` / `530.6 ms` | `117.3 MB/s` / `259.0 ms` | `717 IOPS` / `92.8 ms` | Still elevated sync p99 |
| **`thr = 64` (Balanced Winner)** | **`54.0 MB/s` / `467.7 ms`** | **`117.2 MB/s` / `333.4 ms`** | **`692 IOPS` / `59.0 ms` (`-52.9%` vs. `16`)** | **Selected:** `37,891–38,479` 4K warm IOPS (`+45–50%`), `MemoryHigh=4G` `high=0` |
| `thr = 256` | `52.8 MB/s` / `513.8 ms` | `117.2 MB/s` / `325.1 ms` | `761 IOPS` / `56.9 ms` | Extra thread-stack RSS without 1M gain |

### 3.5 Layer 5: `PigeonCoop` (`eb7e1d0`) Firehose Ablation (Pure-Go Client)
| Target Rate (`16` Clients, `15 s`) | Baseline (`batch=250, flush=100ms, q=16k, 16/2`) | Tuned (`batch=4000, flush=50ms, q=131k, 24/6, 512MiB`) |
| :--- | :--- | :--- |
| `4,000 ev/s` | `60,000 / 60,000` (`100.00%`, `20.3 MiB` RSS) | — |
| `8,000 ev/s` | `120,000 / 120,000` (`100.00%`, `22.1 MiB` RSS) | `120,000 / 120,000` (`100.00%`, `24.8 MiB` RSS) |
| `12,000 ev/s` | **`180,000 / 180,000` (`100.00%`, Baseline Ceiling)** | `180,000 / 180,000` (`100.00%`, `23.6 MiB` RSS) |
| **`16,000 ev/s`** | `232,518 / 240,000` (`96.88%`, `7,482` queue drops) | **`240,000 / 240,000` (`100.00%` ZERO-DROP, `27.3 MiB` RSS, `+33.3%`)** |
| `20,000 ev/s` | — | **`265,475 / 299,986` (`17,697.2 rows/s` peak COPY, `29.0 MiB` RSS)** |
| `24,000 ev/s` | — | `264,399 / 359,996` (`17,624.3 rows/s`, `32.3 MiB` RSS) |

### 3.6 Layer 6: Triple-Play Contention Soak & `RPS=0xe` vs. `RPS=0xc` Ablation
| Pass (`pwm1 = 60%`, `~3,758 RPM`, `1,800 MHz` flat) | PG18 `S1000 c=16` RW | NFS-Ganesha 5.9 (`nconnect=4`, `1M`) | `PigeonCoop` (`4k/s`) | `Load1m` Max | `PVT` Max / `INA226` Peak | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **`45 s` Duplex (`RPS = 0xe`)** | **`745.12 TPS` (`21.45 ms`)** | `31.1 R / 33.0 W` = `64.1 MiB/s` (`WarmVault`) | **`180,000/180,000` (`100%`)** | **`20.24`** | `42.69 °C` / `12.12 W` | **Selected:** `+1.15%` PG TPS, `-18.3%` Load1m vs. `0xc`, `0` NIC drops, `100%` IRQ isolation |
| `45 s` Duplex (`RPS = 0xc`) | `736.66 TPS` (`21.71 ms`) | `31.4 R / 33.3 W` = `64.7 MiB/s` (`WarmVault`) | `180,000/180,000` (`100%`) | `24.76` | `43.14 °C` / `12.19 W` | Tighter 2-hart softirq pool raises runqueue backlog |
| **`30 s` Dual-Vault Egress** | **`294.64 TPS` (`53.99 ms`)** | **`55.7` (`Warm`) + `55.6` (`Cold`) = `111.3 MiB/s` (`99.4%` 1GbE)** | **`120,000/120,000` (`100%`)** | `20.95` | `43.14 °C` / `12.00 W` | Perfect 50/50 dual-vault wire saturation + `0` drops |

---

## 4. Root-Cause Engineering Postmortems

1. **Postmortem #1 — NFS-Ganesha `5.9-5` NFSv4.2 `READ_PLUS` `EIO` Defect on Linux `6.6+` Clients:**
   * *Symptom:* Default `mount -t nfs4` negotiated NFSv4.2 and immediately failed `O_DIRECT` reads on Btrfs exports with `Input/output error (EIO)`.
   * *Root Cause:* Debian Trixie's `nfs-ganesha 5.9-5` advertises NFSv4.2 `READ_PLUS` whose sparse-hole encoder misfires against Linux `6.6+` NFSv4.2 clients on `FSAL_VFS` + Btrfs.
   * *Fix:* Pin `NFSV4 { Graceless = true; Minor_Versions = 0, 1; }` in `/etc/ganesha/ganesha-blackvault.conf` so standard `mount -t nfs4` auto-negotiates clean `1 MiB` NFSv4.1 (`117.3 MB/s`, `0` errors) without requiring client mount-option hacks.
2. **Postmortem #2 — Python `paho-mqtt` GIL & Unflushed QoS 0 Socket Artifact:**
   * *Symptom:* Initial Python 16-thread `paho-mqtt` publisher plateaued at `~11.8k msg/s` and falsely reported `54%` delivery at `12k/s` despite **zero** `Queue saturated` entries in `pigeoncoop`'s journal.
   * *Root Cause:* CPython's GIL prevented 16 `loop_start()` threads from draining `_out_packet` queues before `loop_stop(); disconnect()` discarded unsent QoS 0 frames while counting them as published.
   * *Fix:* Cross-compiled a zero-dependency pure-Go MQTT 3.1.1 firehose (`CGO_ENABLED=0 GOOS=linux GOARCH=riscv64`) that flushes buffered TCP writes and sends clean `DISCONNECT` frames, exposing `PigeonCoop`'s true `16,000 ev/s` `100.00%` zero-drop ceiling (`+33.3%`) and `17,697 rows/s` peak commit rate.
3. **Postmortem #3 — RVDK `eic7700x-irq-affinity.service` Overwriting `BlackVault` Dual-xHCI IRQ Pinning:**
   * *Symptom:* Running `brakerrak deeptune` invoked RVDK's `eic7700x-irq-affinity.service` (which has `After=multi-user.target` and swaps `usb1 → CPU 3` / `usb3 → CPU 1`). Ordering `brakerbox-p550-blackvault-tune.service` directly `After=eic7700x-irq-affinity.service` while `WantedBy=multi-user.target` creates a systemd ordering cycle.
   * *Fix:* Installed a cycle-free drop-in `/etc/systemd/system/eic7700x-irq-affinity.service.d/95-brakerbox-p550-blackvault.conf` with `ExecStartPost=/usr/local/sbin/brakerbox-p550-blackvault-tune.sh`. `systemd-analyze verify` reports zero cycles, RVDK Pass-2 remains `100% [SKIP]`, and cold boot deterministically converges `IRQ 94 (usb1) → CPU 1`, `IRQ 95 (usb3) → CPU 3`, `IRQ 92 (end0) → CPU 2`, `IRQ 93 (end1) → CPU 3`, `nvme0q0..q4 → CPU 0`.
4. **Postmortem #4 — Golden Image Sysprep Leakage Risk for Multi-Vault Paths & `RAID_ARRAYS_JSON`:**
   * *Symptom:* Standard `build-image.sh` scrubbed `/mnt/nvme_pgdata` and `/mnt/nfs_vault`, but multi-vault deployments add custom `/mnt/*` `fstab` lines, custom Ganesha export paths, and `RAID_ARRAYS_JSON` in `/etc/brakerrak/node.env`.
   * *Fix:* Extended `src/tools/build-image.sh` to strip all `/mnt/*` `fstab` entries, scrub `RAID_ARRAYS_JSON` and `/etc/pigeons/pigeoncoop.toml` / `.secrets.env`, and normalize custom `*blackvault*` Ganesha export paths to vendor-neutral `/mnt/warm_vault` and `/mnt/cold_vault` (`Clients = 127.0.0.1;` live / `__BRAKERRAK_LAN_CIDR__` in `.tmpl`), verified fail-closed via `[BRAKERRAK:AUDIT:OK]` with `--extra-forbidden`.
5. **Postmortem #5 — Linux Block-Device Page-Cache Aliasing During Live-Root Golden Image Capture (`1,455 MiB → 243 MiB`):**
   * *Symptom:* Initial `build-image --live-root` produced a `1,455 MiB` `.img.zst` (`15.46%` ratio) despite `p3` holding only `1,010 MiB` of clean Race-Car rootfs; even after zeroing `mmcblk0p2`, a GiB histogram showed `3.38 GiB` of non-zero pre-flash Ubuntu blocks remaining in `GiB 2..6`.
   * *Root Cause:* Writing zeros to partition device `/dev/mmcblk0p2` and `/boot` (`mmcblk0p1`) without flushing the whole-disk `/dev/mmcblk0` block-device buffer cache caused `dd if=/dev/mmcblk0` inside `build-image --live-root` to read stale pre-zero pages from `/dev/mmcblk0`'s separate kernel page cache.
   * *Fix:* Zeroed `/dev/mmcblk0p2` and `/boot/.zero_fill` with `oflag=direct` followed by `blockdev --flushbufs /dev/mmcblk0p1 /dev/mmcblk0p2 /dev/mmcblk0` and `echo 3 > /proc/sys/vm/drop_caches`, verifying `0 non-zero MiB` across `GiB 2..6` and shrinking the audited `zstd -19` Golden Image **`6.0×`** (`1,455 → 243 MiB`, `2.59%` ratio) with zero residual pre-flash bytes.

---

## 5. Phase 2 — Race-Car Bloat Trim & Zero-Regression Parity

| Metric | Stock RockOS Desktop (Pre-Trim) | Race-Car `BlackVault` (Post-Trim) | Delta |
| :--- | ---: | ---: | :--- |
| **Installed `dpkg` Packages** | `1,472` | **`360`** | **`-1,112` (`-75.5%`)** |
| **Root Filesystem (`/`) Used** | `6,314 MiB` | **`1,030 MiB`** (`1%` of `mmcblk0p3`) | **`-5,284 MiB` (`-83.7%`)** |
| **Loaded Kernel Modules** | `16` (incl. `pvrsrvkm`) | **`15`** (`0` GPU/NPU/DSP/fusb/audio/BT) | Clean storage + net only |
| **Post-Reboot Quiescent RAM** | `2,262 MiB` used | **`881 MiB` used** (`25,100 MiB` avail) | **`-1,381 MiB` (`-61.1%`)** |
| **Idle Power (`INA226`)** | `10.44 W` (`pwm1=50%`) | **`9.94 W`** (`pwm1=60%`, `3,749 RPM`) | **`-0.50 W` (`-4.8%`)** w/ higher airflow |
| **Post-Trim Parity Check** | `S1000` RW `2.4–2.7k`, NFS `117 MB/s`, Coop `16k/s` | **`2,388.6` `S1000` RW, `117 MB/s` NFS R, `240,000/240,000` Coop (`27.8 MiB`)** | **`0%` regression** |

---

## 6. Phase 3 — Cold-Reboot Verification, `20/20 [PASS]` ORT & Golden Image Proof

* **Standalone & Full-CLI Idempotency:** `brakerbox-p550-blackvault.sh apply` Pass 2 returned **`22/22 [SKIP]`**; full `sudo brakerrak deeptune --role brakerbox --tune blackvault` Pass 2 returned `100% [SKIP]` across all 3 RVDK layers + `BlackVault` with zero oscillation.
* **Cold Reboot (`sudo systemctl reboot`):**
  * `systemd-analyze`: **`33.072 s`** (`13.443 s` kernel + `19.629 s` userspace; `multi-user.target` in `15.301 s`).
  * `systemctl is-system-running`: **`running`** (`0` failed units).
  * `bond0`: `balance-alb`, `end0` + `end1` UP, permanent `end0` MAC injected in RAM-only `/run`, `1024/1024` rings, `rx=32/tx=128/16f`, `RPS=e`, `RFS=32768`, `BBR`.
  * All 5 mounts (`/`, `/boot`, `/mnt/nvme_pgdata`, `WarmVault`, `ColdVault`), 3-tier block sysfs, SN850X `APST=0/PS0`, 4-hart PLIC IRQs, PG 18.7 GUCs, Ganesha 5.9 (`:111` closed), and `PigeonCoop` verified active.
* **Day-1 Operational Readiness Test:** **`20/20 [PASS]`** (`ORT-01` through `ORT-D1_NFS_ACTIVE`, `ORT-09_KERNEL_BUS_HEALTH = 0`, `0` Btrfs errors across both RAID 10 vaults).
* **Golden Image Artifact:** `drewvlabs-brakerbox-p550-blackvault-rockos-trixie-riscv64.img.zst` — **`243 MiB`** measured Race-Car `zstd -19 -T0` footprint (`9,415 MiB` `zerofree`-compacted raw GPT image, `2.59%` ratio, **`[BRAKERRAK:AUDIT:OK]`**; `media.json` SHA-256 unpinned pending clean recapture under refactored `blackvault` unit names; manifest: [src/images/brakerbox/p550-blackvault/media.json](../../../../../src/images/brakerbox/p550-blackvault/media.json), `fs_label: "P550_BVLT"`).

---

## 7. Operational Diagnostics Quick-Reference

```bash
# 1. Verify BlackVault convergence, CPU clocks, fan, bond0, 3-tier queues & RAID counts
sudo brakerrak deeptune --role brakerbox --tune blackvault status

# 2. Verify 4-hart PLIC IRQ isolation (CPU0=NVMe, CPU1=mmc0+usb1, CPU2=end0, CPU3=end1+usb3)
grep -E 'nvme0q1|mmc0|xhci-hcd:usb|end0|end1' /proc/interrupts

# 3. Verify Ganesha 5.9 NFSv4.1-only status, cgroup MemoryHigh pressure & closed port 111
grep -E 'Minor_Versions|RPC_Ioq_ThrdMax' /etc/ganesha/ganesha-blackvault.conf
cat /sys/fs/cgroup/system.slice/nfs-ganesha.service/memory.events
ss -tulnp | grep -E ':111 |:2049 |:5432 |:1884 '

# 4. Run full 20-assertion Day-1 ORT & hardware CTD baseline snapshot
sudo brakerrak ort --stage day1-post-forge
```

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
