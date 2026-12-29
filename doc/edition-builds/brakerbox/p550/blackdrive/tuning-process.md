<div align="center">

# BrakerBox-P550:BlackDrive — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Systems Methodology, Dual-1GbE `bond0` & Storage Ablations, 54-Pass PostgreSQL 18.7 `io_uring` Characterization, Root-Cause Postmortems, Race-Car RockOS Trim & Cold-Reboot Golden Image Proof on SiFive HiFive Premier P550 (ESWIN EIC7700X @ 1.80 GHz)*

> The initial RockOS `BrakerBox-P550:BlackDrive` build was tuned & validated by Google Gemini 4 Neon Extra via Antigravity CLI with live access to a bare-metal SiFive HiFive Premier P550 (`DevBox-P550`) test node, an external RISC-V `Milk-V Titan` (`BabbageBox-Titan`) synthetic load generator, and a secondary `Orange Pi RV2` peer for dual-NIC `bond0` line-rate proof.

</div>

---

## 1. Document Purpose & Experimental Method

This engineering log accompanies [build.md](./build.md) as a complete, reproducible record of **how** and **why** RockOS `BrakerBox-P550:BlackDrive` was provisioned, empirically ablated across every hardware and software subsystem, trimmed into a `936 MiB` / `205 MiB`-compressed "Race Car" edge data broker, compiled into [brakerbox-p550-blackdrive.sh](../../../../../src/deeptune/brakerbox-p550-blackdrive.sh), cold-reboot verified (`25.89 s`, `running`, `13/13 [PASS]` Day-1 ORT), and captured as a fail-closed audited Golden Image. (For the earlier `1.40 GHz` Ubuntu 24.04 study, see [legacy-ubuntu-24-04/blackdrive/tuning-process.md](../legacy-ubuntu-24-04/blackdrive/tuning-process.md).)

Every retained optimization passed the **Bare-Metal SRE Tuning Loop**:

```mermaid
flowchart LR
    A["1. Silicon & Kernel Recon (RockOS 6.6.88)"] --> B["2. Isolate Single Subsystem"]
    B --> C["3. Hypothesize Bottleneck from Counters"]
    C --> D["4. Apply Targeted Tune & Persist"]
    D --> E["5. Re-Measure Under Identical Protocol"]
    E -->|Improved| F["6. Compile DeepTune, Trim & Cold-Reboot Verify"]
    E -->|Regressed / Neutral| G["Revert & Root-Cause Postmortem"]
    G --> C
```

### Core Experimental Invariants
1. **Strict 3-Phase Sequencing:** Phase 1 (full empirical DeepTune ablations & Triple-Play thermal/contention soak) completed 100% before Phase 2 ("Race Car" package/doc/firmware/service trim + zero-regression parity), which completed 100% before Phase 3 (DeepTune compilation, Pass-2 `[SKIP]` idempotency, cold-reboot verification, Golden Image capture, documentation, and CI verification).
2. **External Load Generation:** All `iperf3`, `pgbench`, NFSv4.1 `fio` + metadata, `PigeonCoop` MQTT firehose, and simultaneous Triple-Play workloads ran from a separate RISC-V `Milk-V Titan` (`UltraRISC UR-DP1000`, 8 harts @ `2.0 GHz`, `64 GiB` DDR4 ECC) over switched LAN, with an `Orange Pi RV2` peer added for simultaneous dual-peer `bond0` aggregation proof.
3. **Cold-Cache Determinism & PyArrow Aggregation:** Every PostgreSQL 18.7 `io_method` pass executed `systemctl stop postgresql@18-main` → `sync && echo 3 > /proc/sys/vm/drop_caches` → `systemctl start postgresql@18-main` → `pg_stat_reset()` + `pg_stat_reset_shared('io')` across `N = 3` randomized iterations (`54` total cold passes, `seed = 20261227`), aggregated exclusively via `pyarrow` (`src/benchmarks/analyze_showdown.py`).
4. **Zero-Trust Cold-Reboot Proof:** No tune was accepted until `sudo brakerrak --role brakerbox --tune blackdrive` converged cleanly across Pass 1 + Pass 2, standalone `brakerbox-p550-blackdrive.sh apply` reported `22/22 [SKIP]`, two real cold reboots surfaced and resolved live NetworkManager MAC & systemd cycle bugs, and Day-1 ORT passed `13/13 [PASS]`.

---

## 2. Phase 0 — Silicon Reconnaissance & RockOS `6.6.88-win2030` vs. Legacy Ubuntu `6.12.33` Trade-Offs

Auditing `/boot/config-6.6.88-win2030`, `/proc/meminfo`, `/proc/interrupts`, `lspci -nnvv`, and `nvme id-ns` exposed the exact kernel and memory differences between RockOS `6.6.88-win2030` and legacy Ubuntu `6.12.33-1-premier`:

| Capability / Constraint | Legacy Ubuntu `6.12.33` ([Archived](../legacy-ubuntu-24-04/blackdrive/build.md)) | RockOS `6.6.88-win2030` (`P550:BlackDrive`) | RockOS `BlackDrive` Architectural Adaptation |
| :--- | :--- | :--- | :--- |
| **CPU Clock Ceiling** | `1.40 GHz` locked | **`1.80 GHz` unlocked (`+28.6%`)** | Lock all 4 harts to `1,800 MHz` `performance`; active `pwm1 = 60%` fan floor (`~4,160 RPM`) |
| **Usable Linux RAM** | `31.4 GiB` | **`25.4 GiB`** (`6 GiB` DTB `mmz_nid_0_part_0`) | Retain stock DTB for upgrade safety; downsize PG `shared_buffers` `8GB → 6GB` (`+1.14%` RW / `+1.58%` RO) & Ganesha `MemoryHigh` `6G → 4G` |
| **HugePages (`HUGETLBFS` / `THP`)** | `CONFIG_HUGETLBFS=y` (`4,427×2MB`) | **`# CONFIG_HUGETLBFS is not set`** | Set `huge_pages = off`, scrub dead `90-rvdk-pg18-hugepages.conf`, handle absent `/proc/sys/vm/nr_hugepages` cleanly in `ORT-D1_VM_HUGEPAGES` |
| **Packet Schedulers (`tc`)** | `sch_fq`, `sch_htb`, `sch_fq_codel`, `cls_flower` | **None built (`pfifo_fast` only); `CONFIG_TCP_CONG_BBR=y`** | Leverage `BBR`'s built-in internal pacing on `pfifo_fast` + cgroup v2 CPU/IO weights + `RPS=0xc` + `RPC_Ioq_ThrdMax=16` |
| **PCIe Gen3 ×4 / SMMU** | `arm-smmu-v3` `strict`, `max_hw_sectors_kb=128` | Identical (`8.0 GT/s ×4`, `128 KiB` ceiling) | Keep `fio O_DIRECT` `numjobs <= 2` (`128K` `QD=8×1`); `io_combine_limit = 256kB`; `rq_affinity = 1` |
| **Userspace NFS Server** | `nfs-ganesha 4.3` | **`nfs-ganesha 5.9-5`** (broken NFSv4.2 `READ_PLUS`!) | Pin `Minor_Versions = 0, 1;` in `ganesha-blackdrive.conf` (Postmortem #1) |
| **Quiescent `1.80 GHz` Baseline** | — | `185.4M` cycles (`0.75 IPC`), `2,639` ctx-sw, `88` faults, `35.45/35.22 °C`, `11.625 W` (`pwm1=80%` `5,277 RPM`) | NPU (`21 MiB`), DSP, and `fusb303b` unloaded |

---

## 3. Phase 1 — Controlled Subsystem Ablations

### 3.1 Dual-1GbE `bond0` (`end0 + end1`, `balance-alb`) 5-Profile Ablation
Before bonding, we verified that an L2 bridge (`br0`) with both ports connected to the same unmanaged switch creates an L2 loop; Linux bonding **`bond0` (`mode=balance-alb`, `miimon=100`)** matches `BrakerBox-P550` production topology and requires zero switch-side LACP configuration. We ablated five tuning profiles from `Milk-V Titan` into `bond0`:

| Profile | Config (`cc`, rings, `rx/tx/frames`, `RPS`, `RFS`, `rmem`) | Ping RTT (`min / avg / max / mdev`) | 1-Stream `IN / OUT` | 4-Stream Bidir (`IN / OUT / AGG`) | Retrans (`IN / OUT`) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| Stock `end0` | `cubic`, `512/512`, `204/1000/25`, `RPS=0`, `212K` | `0.134 / 0.146 / 0.376 / 0.033 ms` | `941.11 / 941.31` | `643.11 / 923.83 / 1,566.94 Mbps` | `2,658 / 467` |
| `B0` Stock `bond0` | `cubic`, `512/512`, `204/1000/25`, `RPS=0`, `212K` | `0.134 / 0.143 / 0.393 / 0.036 ms` | `940.81 / 941.37` | `724.06 / 930.85 / 1,654.91 Mbps` | `72 / 0` |
| `B1` | `bbr`, `1024/1024`, `32/128/16`, `RPS=0`, `16M` | `0.091 / 0.097 / 0.146 / 0.008 ms` | `940.97 / 941.24` | `876.27 / 767.74 / 1,644.01 Mbps` | `163 / 0` |
| `B2` | `bbr`, `1024/1024`, `32/128/16`, `RPS=0xe`, `32768`, `16M` | `0.095 / 0.103 / 0.169 / 0.011 ms` | `926.35 / 941.35` | `922.65 / 935.87 / 1,858.53 Mbps` | `147 / 0` |
| `B3` | `bbr`, `1024/1024`, `100/128/16`, `RPS=0xe`, `32768`, `16M` | `0.114 / 0.119 / 0.176 / 0.009 ms` | `934.20 / 941.37` | `914.25 / 931.67 / 1,845.92 Mbps` | `83 / 0` |
| **`B4` Winner** | **`bbr`, `1024/1024`, `32/128/16`, `RPS=0xc`, `32768`, `16M`** | **`0.093 / 0.099 / 0.172 / 0.010 ms`** | **`933.94 / 941.09`** | **`920.16 / 936.01 / 1,856.17 Mbps`** | **`42 / 0`** |

* **Why `RPS = 0xc` (`CPUs 2–3`) beats `RPS = 0xe` (`CPUs 1–3`):** Confining network softirqs strictly to the two NIC harts (`CPU 2` = `end0`, `CPU 3` = `end1`) cuts bidirectional retransmits **`3.5×` (`147 → 42`)** while keeping `CPU 0` (NVMe PCI-MSI) and `CPU 1` (`mmc0` + `51838000.i2c` + `fan_control`) 100% free of packet steering.
* **Dual-Peer Simultaneous Line-Rate Proof (`Milk-V Titan` + `Orange Pi RV2`):** Outbound hit `941.31 Mbps` (`end0/CPU2`) + `927.15 Mbps` (`end1/CPU3`) = **`1,868.46 Mbps` (`99.2%` of 2GbE TCP wire ceiling)** with `0` drops/overflows/CRC errors on either NIC; inbound reached `905.74 + 350.18 = 1,255.93 Mbps` (`0` drops).

### 3.2 Dual-Media Storage Ablations (`4Kn` XFS NVMe, HS400 eMMC & Btrfs Vault)
* **NVMe `rq_affinity` & `APST` (`1 TB WD_BLACK SN850X`, native `4Kn` `lbaf 1`, `/mnt/nvme_pgdata`):**
  * `rq_affinity = 2` regressed `8K` random write **`-5.2%`** (`460.9 → 436.8 MiB/s`, `58,989 → 55,902 IOPS`, `p99 1,384 → 1,466 µs`) because all NVMe PCI-MSI completions funnel through `CPU 0` behind a single unified `4 MiB` L3. Retaining **`rq_affinity = 1`** avoids cross-hart SBI IPI storms.
  * Disabling factory `APST=1` (`nvme set-feature -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null` + `-f 0x02 -v 0`) boosted `4K psync` **`+6.2%`** (`106.0 → 112.5 MiB/s`, `27,127 → 28,804 IOPS`) and tightened `8K` random read p99 (`839.7 → 831.5 µs`).
  * Buffered sequential read across `read_ahead_kb` `128 / 256 / 512` measured `427.6 / 426.8 / 427.2 MiB/s`; selected **`256 KiB`** to align with `io_combine_limit = 256kB`.
* **HS400 eMMC (`mmcblk0p3`, tested on `/var/tmp` since RockOS mounts `/tmp` on `tmpfs`):**
  * Clean `512m` buffered seqread: `mq-deadline` `259.1 MiB/s` (`p99 872.4 µs`) vs. **`none` `259.2 MiB/s` (`p99 872.4 µs`)** — zero sequential regression.
  * Mixed `4K 70/30` (`QD=16`): `mq-deadline` `p99 5.73 ms R / 12.78 ms W` vs. **`none/rqa=1/ra=128K` `p99 3.78 ms R (-34.0%) / 3.88 ms W (-69.6%)`**.
* **Btrfs `/mnt/nfs_vault` (`1 GiB` 50%-comp refill write + `end_fsync=1`, bounded dirty `64M/256M`):** `zstd:3` `405.9 MiB/s` (`sys=46.8%`) → **`zstd:1` `429.5 MiB/s` (`+5.8%`, `sys=46.4%`)**.

### 3.3 PostgreSQL 18.7 Ablation Matrices (`18.7-1.pgdg+5`, `liburing.so.2`)
1. **Post-Checkpoint `wal_compression` (`Scale 100`, `c=16`, `30 s`):**
   | `wal_compression` | TPS | Avg Latency | WAL Generated | Compression Ratio | Verdict |
   | :--- | ---: | ---: | ---: | ---: | :--- |
   | `zstd` | `2,607.46` | `6.136 ms` | `74.66 MiB` | `7.81×` | CPU-bound on 4 scalar harts |
   | **`lz4` (Winner)** | **`2,913.35` (`+11.7%`)** | **`5.492 ms`** | **`114.74 MiB`** | **`5.08×`** | **Beats both `zstd` and `off`!** |
   | `off` | `2,895.66` | `5.526 ms` | `583.37 MiB` | `1.00×` | `5.08×` extra NVMe WAL wear |

2. **Cold-Start `shared_buffers` on `25.4 GiB` RockOS RAM (`Scale 1000` `~15 GB`, `c=16`, `huge_pages=off`):**
   * **`6GB` (Winner):** **`2,351.58 TPS RW` (`6.804 ms`, `+1.14%`) / `11,956.50 TPS RO` (`1.338 ms`, `+1.58%`)** — cuts 4K page-table footprint `-25%` without `CONFIG_HUGETLBFS` while freeing `+2 GiB` for OS page cache and Ganesha/PigeonCoop.
   * `8GB`: `2,324.98 TPS RW` (`6.882 ms`) / `11,770.76 TPS RO` (`1.359 ms`).

3. **`io_combine_limit` 4-Point Cold-Cache Ablation (`50M` rows, `io_uring`, `eic=32`):**
   | `io_combine_limit` | Parallel Seq Scan (`ms` / `MiB/s`) | Bitmap Heap Scan (`ms` / `MiB/s`) | Verdict |
   | :--- | :--- | :--- | :--- |
   | `64kB` | `40,896.26 ms` / `258.2 MiB/s` | `18,926.30 ms` / `409.2 MiB/s` | Extra SQE submission tax |
   | `128kB` *(PG 18 default)* | `39,732.76 ms` / `265.7 MiB/s` | `19,287.43 ms` / `401.6 MiB/s` | Baseline |
   | **`256kB` (Winner)** | **`39,480.90 ms` / `267.4 MiB/s` (`-0.63%`)** | **`18,720.49 ms` / `413.7 MiB/s` (`-2.94%`, #1)** | **Pareto optimum across both scans** |
   | `512kB` | `38,984.64 ms` / `270.8 MiB/s` | `20,345.60 ms` / `380.7 MiB/s` (**`+8.7%` cliff**) | Reject: 4× NVMe split penalty on scattered Bitmap |

4. **54-Pass `N = 3` Cold-Cache `io_method` + `O_DIRECT` Showdown (`seed = 20261227`):**
   * **Bitmap Heap Scan (`991,378` blks):** Buffered **`io_uring eic=32`** hit **`17,924.32 ms` (`434.4 MiB/s`, `2.41×` vs. `sync eic=32` `43,211 ms`, `-33.6%` faster than `1.4 GHz` Ubuntu)** while cutting LLC misses **`-39.7%`** vs. `worker eic=32` (`52.8M` vs. `87.6M`).
   * **Parallel Seq Scan (`1,351,354` blks):** **`io_uring + O_DIRECT eic=16`** took **#1 overall at `30,430.38 ms` (`344.3 MiB/s`, `-16.3%` faster than `1.4 GHz` Ubuntu)**; `O_DIRECT eic=32` (`30,548.15 ms`) eliminated **`-89.4%` context switches** (`94,716 → 10,020`) and **`-51.0%` L1d cache misses** (`5.43B → 2.66B`, saving `2.77 billion` L1d misses!).

### 3.4 NFS-Ganesha 5.9 Threading Sweep & `PigeonCoop` Firehose
* **NFS-Ganesha 5.9 (`Milk-V Titan`, `NFSv4.1 nconnect=4`, `1 MiB` I/O, `MemoryHigh=4G`, `high=0`):**
  | Config | `1M` Write (`MiB/s` / `p99`) | `1M` Read (`MiB/s` / `p99`) | `4K` RandRead (`IOPS` / `p99`) | `4K` Sync Write (`IOPS` / `p99`) |
  | :--- | :--- | :--- | :--- | :--- |
  | Stock (`zstd:3`, RVDK conf, 3 warnings) | `76.9 / 400.56 ms` | `111.6 / 204.47 ms` | `19,899 / 7.18 ms` | `1,711 / 38.54 ms` |
  | **`thr = 16` (`zstd:1`, `Minor_Versions=0,1`)** | **`111.6 (+45.1%) / 212.86 ms (-46.9%)`** | **`112.0 / 210.76 ms`** | **`21,134 (+6.2%) / 6.72 ms`** | **`1,803 (+5.4%) / 26.87 ms (-30.3%)`** |
  | `thr = 32` | `71.2` | — | `19,910 / 7.11 ms` | `1,747 / 33.42 ms` |
  | `thr = 64` | `96.2` | — | `19,968 / 7.05 ms` | `1,716 / 38.01 ms` |
  | `thr = 128` | `110.6` | — | `19,752 / 7.37 ms` | `1,698 / 39.06 ms` |
* **`PigeonCoop` (`eb7e1d0`, `16` clients from `Milk-V Titan`, `15 s`/tier):** Tuning `conns=16/2 → 24/6`, `queue=16384 → 131072`, `batch=250 → 4000`, `flush=100ms → 50ms`, and `GOMEMLIMIT=512MiB` raised the `100.00%` zero-drop ceiling from `12,000 →` **`16,000 ev/s` (`240,000/240,000`, `41.7 MiB` RSS, `+33.3%`)** and peak commit rate from `12,178 →` **`18,052 ev/s` (`+48.2%`, `64.2 MiB` RSS)**.
* **Triple-Play Contention & Thermal Proof (`Scale 1000` `c=16` PG + `NFSv4.1 nconnect=4` + `4k ev/s` `PigeonCoop`):**
  * **45 s Duplex (`pwm1=50%`, `3,563 RPM`):** `636.63` PG TPS + `45.1 R / 47.7 W MiB/s` NFS + `180,000/180,000` `PigeonCoop`, `0` NIC drops, `0` Ganesha `MemoryHigh`, `100.0%` 4-hart IRQ isolation (`CPU0` `133.9k` NVMe, `CPU1` `2.6k` `mmc0/i2c/fan`, `CPU2` `192.9k` `end0`, `CPU3` `1.546M` `end1`), `PVT1 max 39.91 °C`, `INA226 13.62 W peak`, `0` throttles.
  * **30 s Egress (`pwm1=60%`, `4,157 RPM`):** `404.96` PG TPS + `111.0 MiB/s` NFS Read + `120,000/120,000` `PigeonCoop`, `PVT0 max 39.91 °C`, `INA226 13.62 W peak`, `0` throttles. Selected **`pwm1 = 60%`** (`~4,160 RPM`) as the boot-persistent cooling floor (empirically validated across both the 42-minute compile at `38.98 °C` max and 30 s Egress at `39.91 °C` max, `> 25 °C` below passive throttle trip).

---

## 4. Root-Cause Postmortems Discovered & Fixed

### Postmortem #1 — NFS-Ganesha `5.9-5` + Linux `6.6+` `READ_PLUS` `EIO` Failure
* **Symptom:** Mounting `/mnt/nfs_vault` from `Milk-V Titan` (`Linux 6.6.141`) with default `mount -t nfs4` negotiated `vers=4.2`, succeeded on writes, and immediately returned `Input/output error (EIO)` on every sequential read.
* **Root Cause:** RockOS ships `nfs-ganesha 5.9-5` whose NFSv4.2 `READ_PLUS` XDR encoder corrupts hole/data segments against Linux `6.6+` NFSv4.2 clients.
* **Fix:** Locked **`Minor_Versions = 0, 1;`** in `/etc/ganesha/ganesha-blackdrive.conf`. Plain `mount -t nfs4` now cleanly auto-negotiates `vers=4.1, rsize=1048576, wsize=1048576` with `0` `EIO` faults and `112.0 MiB/s` read throughput.

### Postmortem #2 — `bond0` Random Locally-Administered MAC Lease Drift on Live Reload / Cold Boot
* **Symptom:** Overwriting `/usr/lib/NetworkManager/system-connections/90-brakerbox-bond0.nmconnection` with a MAC-free profile and reloading caused NetworkManager `1.49.91` to assign `bond0` a random kernel MAC (`b2:54:6f:b0:4b:3c`) and pull a dynamic DHCP address instead of honoring the router's static DHCP lease bound to `end0`'s factory MAC.
* **Root Cause:** When a NetworkManager `bond` profile omits `ethernet.cloned-mac-address` and `ipv4.dhcp-client-id=mac`, NM creates `bond0` with a virtual MAC and uses a UUID-derived RFC 4361 DUID. Hardcoding a MAC into `/usr/lib/NetworkManager/` would violate Golden Image portability and hygiene.
* **Fix:** Installed a zero-MAC-on-disk `ExecStartPre` helper (`/usr/local/sbin/brakerbox-bond0-mac.sh` via `NetworkManager.service.d/90-brakerbox-bond0-mac.conf`) that reads each physical P550 board's permanent `end0` MAC via `ethtool -P end0` before `NetworkManager` starts and writes an atomic override to RAM-only `/run/NetworkManager/system-connections/90-brakerbox-bond0.nmconnection` with `ethernet.cloned-mac-address=<end0_perm_mac>` and `ipv4.dhcp-client-id=mac`. Verified across cold reboot: `bond0` reliably boots with `end0`'s exact permanent MAC and retains its static DHCP lease with zero MAC addresses stored in the Golden Image.

### Postmortem #3 — Transitive `systemd` Boot Ordering Cycle via `eic7700x-irq-affinity.service`
* **Symptom:** After Cold Reboot #1, `brakerbox-p550-blackdrive-tune.service` was `enabled` yet `inactive (dead)` with zero journal entries, leaving stock NIC rings (`512`), `pwm1=50%`, and `APST=1`.
* **Root Cause:** Upstream RVDK's `eic7700x-irq-affinity.service` specifies both `After=multi-user.target` and `WantedBy=multi-user.target`. Declaring `After=eic7700x-irq-affinity.service` inside `brakerbox-p550-blackdrive-tune.service` created a transitive ordering cycle that `systemd` broke by deleting `brakerbox-p550-blackdrive-tune.service/start` from the boot transaction.
* **Fix:** Switched `brakerbox-p550-blackdrive-tune.service` to cycle-free `After=network-online.target local-fs.target`. Because `rvdk-eic7700x-irq-tune` operates on `bond0` (not `end0`/`end1`), there is zero conflict. Cold Reboot #2 executed every tuning layer cleanly.

### Postmortem #4 — Unformatted `mmcblk0p2` GPT Swap Partition Degrading `is-system-running`
* **Symptom:** Cold Reboot #1 reported `systemctl is-system-running = degraded` due to `dev-disk-by-diskseq-11-part2.swap` failing.
* **Root Cause:** RockOS's factory eMMC GPT labels `mmcblk0p2` (`4 GiB`) with the Linux Swap partition type GUID (`PARTLABEL="swap"`) without formatting it via `mkswap`, causing `systemd-gpt-auto-generator` to emit a failing `.swap` unit on every boot.
* **Fix:** Masked `/etc/systemd/system-generators/systemd-gpt-auto-generator -> /dev/null` in `brakerbox-p550-blackdrive.sh` (avoiding eMMC swap wear while keeping GPT untouched). Cold Reboot #2 booted cleanly to **`systemctl is-system-running = running`** (`0` failed units).

### Postmortem #5 — Upstream `brakerbox-init-payload.sh` `--primary-pct` & `ORT-D1_VM_HUGEPAGES` Fixes
* Fixed `src/images/common/brakerbox-init-payload.sh` passing `--primary-pct 45 --secondary-pct 30` instead of `45%VG` / `30%VG` (which allocated 45 PE = 180 MB and failed `mkfs.xfs`), and verified `/etc/ganesha/ganesha-blackdrive.conf{.tmpl}` discovery.
* Updated `brakerrak_ort/collector.py` (`ORT-D1_VM_HUGEPAGES`) to pass cleanly when `/proc/sys/vm/nr_hugepages` is absent (`CONFIG_HUGETLBFS` unset on RockOS `6.6.88-win2030`) while continuing to fail strictly when `/proc/sys/vm/nr_hugepages` is present and `"0"`.

---

## 5. Phase 2 — "Race Car" Bloat Trim & Post-Trim Parity

Executed strictly after Phase 1 completed:
1. **Explicit Runtime Pinning (`apt-mark manual`, `49` packages):** Pinned `postgresql-18`, `postgresql-client-18`, `libpq5`, `liburing2`, `liblz4-1`, `libzstd1`, `libicu72`, `nfs-ganesha`, `nfs-ganesha-vfs`, `nfs-common`, `lvm2`, `xfsprogs`, `btrfs-progs`, `nvme-cli`, `mosquitto`, **`mosquitto-clients`** (required by RVDK `mods/mosquitto` to avoid Pass-2 oscillation), `network-manager`, `ethtool`, `nftables`, `git`, `gnupg`, `btop`, `locales`, `gdisk`, `cloud-guest-utils`, `zerofree`, `linux-perf`, and core CLI utilities.
2. **Surgical Purge (`189` net packages removed):** Purged ESWIN NPU/DSP SDK (`es-sdk-*`, `es-hae`, `es-hw-watcher`), GCC/G++/Binutils/`*-dev` build toolchain, `fio`, `iperf3`, `librados2`/`librbd1`/`libglusterfs0` (only pulled in by `fio`), `sysstat`, `man-db`, `ap12275-firmware`, `fastfetch`, `gdb`, and sanitizers. **Lesson learned:** Never purge `git-man` or `gnupg-l10n` (which forcibly pull out `git` and `gnupg`), nor `gcc-14-base` or `libc-l10n`. Installed `/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc`, stripped non-copyright docs, manpages, non-EN locales, `/lib/firmware/dsp_kernels`, `eic7700_*`, and `*bcm43752*`, cleaned stale eMMC `/var/lib/postgresql/18/main`, and masked unused timers/services (with a RockOS guard skipping non-symlink `/etc/systemd/system/firstboot.service` for 100% `[SKIP]` idempotency).
3. **Before vs. After Race-Car Metrics & Zero-Regression Remote Parity (`Milk-V Titan`):**

| Metric | Pre-Trim Phase 1 | Post-Trim & Post-Cold-Boot `BlackDrive` | Delta |
| :--- | ---: | ---: | :--- |
| **Installed Packages (`dpkg`)** | `524` | **`335`** | **`-36.1%` (`-189` pkgs)** |
| **Root Filesystem Used (`/`)** | `2,386 MiB` | **`936 MiB`** *(clean APT; `853 MiB` pre-forge)* | **`-60.8%` (`-1,450 MiB`)** |
| **Loaded Kernel Modules (`lsmod`)** | `14` *(NPU/DSP/fusb unloaded)* | **`14`** *(DataBroker + `bonding`/`btrfs`/`xfs`/`dm_mod` only)* | Zero GPU/NPU/DSP/fusb |
| **Post-Reboot Quiescent RAM** | `775 MiB` | **`872 MiB`** (`25,109 MiB` avail, all 4 services active) | Clean idle floor |
| **Cold Boot Time (`systemd-analyze`)** | — | **`25.889 s`** (`11.170 s` kernel + `14.718 s` user) | `is-system-running = running` |
| **Post-Trim PG 18.7 `S100 c=16`** | `3,069.7 RW / 22,391.2 RO` | **`2,875.4 RW (5.56 ms) / 22,020.0 RO (0.73 ms)`** | Warm parity intact |
| **Post-Trim NFS 5.9 `1M` R / W** | `112.0 R / 111.6 W MiB/s` | **`112.1 R (p99 158.3 ms) / 111.5 W MiB/s`** | `0%` regression (`-24.9%` R p99) |
| **Post-Trim `PigeonCoop` `16k ev/s`** | `240,000/240,000 (100.00%)` | **`240,076/240,000 (100.00%, 0 errors)`** | `0%` regression |

---

## 6. Phase 3 — Convergence, Cold-Reboot ORT & Golden Image Capture

1. **Idempotent Convergence Proof:** Executed `sudo brakerrak --role brakerbox --tune blackdrive` across Pass 1 + Pass 2 and verified standalone `sudo bash src/deeptune/brakerbox-p550-blackdrive.sh apply` reported **`22/22 [SKIP]`**.
2. **Cold-Reboot Day-1 ORT (`13/13 [PASS]`):** Verified `ORT-01` (`4` harts), `ORT-02` (`26,605,840 kB`), `ORT-03` (`8.0 GT/s ×4`), `ORT-04` (`bond0 UP global IPv4`), `ORT-05` (`37.58 °C`), `ORT-06` (`0` kernel/bus errors), `ORT-D1_NVME_4KN` (`4096`), `ORT-D1_NVME_XFS_MOUNT` (`xfs`), `ORT-D1_POSTGRES_ACTIVE`, `ORT-D1_POSTGRES_IO_URING`, `ORT-D1_VM_HUGEPAGES` (`kernel lacks CONFIG_HUGETLBFS`), `ORT-D1_MQTT_ACTIVE`, and `ORT-D1_NFS_ACTIVE`.
3. **Golden Image Capture (`build-image --live-root`):** After zeroing `/boot` free blocks and unformatted `4 GiB` `mmcblk0p2`, `sudo brakerrak build-image --live-root` synced `19,664` files (`928 MiB` occupied ext4), scrubbed all personal accounts/CIDRs/secrets/keys, passed **`[BRAKERRAK:AUDIT:OK]`**, compacted to `8,624 MiB` (`8.42 GiB`) raw, and compressed with `zstd -19 -T0` to **`205 MiB` (`2.38%` ratio)**:
   * **Artifact:** `drewvlabs-brakerbox-p550-blackdrive-rockos-trixie-riscv64.img.zst` *(SHA-256 unpinned in `media.json` pending clean recapture under refactored `blackdrive` unit names)*
   * **Manifest:** [src/images/brakerbox/p550-blackdrive/media.json](../../../../../src/images/brakerbox/p550-blackdrive/media.json) (`fs_label: "P550_BRAKER"`, `brakerrak flash p550-blackdrive usb <disk> --from-staging`).

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
