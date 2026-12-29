<div align="center">

# BabbageBox-Titan Blackhole Edition

*Hyper-Tuned Milk-V Titan + Tenstorrent Blackhole p150a RISC-V ML Engineering Workstation Build*

<img src="./assets/babbagebox-titan-blackhole-frontal-1.jpg" alt="BrakerBox-P550" width="600"/>

</div>

---

## 1. Architectural Overview

[DREW-V Labs](https://github.com/drewv-labs) presents **`BabbageBox-Titan:Blackhole`** as the flagship pure-RISC-V general-purpose ML engineering workstation and discrete AI accelerator node built around the **[Milk-V Titan](https://milkv.io/titan)** (`UltraRISC UR-DP1000`, 8× 4-Wide Out-of-Order `UR-CP100` harts @ `2.0 GHz`, `64 GB` DDR4 ECC UDIMM, onboard M.2 Gen4 ×4 `1TB WD_BLACK SN850X`) paired with a full-slot **Tenstorrent Blackhole `p150a`** (`1e52:b140`, `120` Tensix cores, `32 GB` GDDR6 @ `16,000 MT/s`, `4× SiFive X280` L2 CPUs) over **PCIe Gen4 ×16 (`252 Gb/s`)**.

Within the `BrakerRak` Build Editions taxonomy, **`BabbageBox`** is the dedicated heavy AI/ML workstation persona (PostgreSQL, Mosquitto, and NFS-Ganesha cleanly disabled; full C/C++/Rust/DKMS build toolchain preserved) and **`Blackhole`** is the Tenstorrent Blackhole (`1e52:b140`) accelerator edition. Designed for real-world mixed ML engineering workloads—native `riscv64` PyTorch training and ONNX export, low-jitter ONNX Runtime serving, Tenstorrent PCIe Gen4 ×16 DMA offload, and containerized QEMU `x86_64` `.hef` model compilation—every host subsystem is aligned around empirical silicon behavior:

* **Blackhole `p150a` Large-BAR iATU & Mandatory `4 × 1 GiB` Coherent DMA HugePages:** Runs the official `ultrarisc-tech/rvck` PPA kernel + matching headers (`Linux 6.6.141-ur-dp1000-rvck`), `tenstorrent-dkms 2.13.0` (`19/19` official `ttkmd_test` passing, `0` PCIe AER errors, full `32 GiB` `8 × 4 GiB` BAR4 aperture verified), and native `riscv64` `tt-smi 6.8.2` (`pyluwen 0.10.0`, `tt-umd 0.9.17`). Because `UR-CP100` lacks `Svpbmt` write-combining (serializing host MMIO writes at `32.0 MB/s` across 1–8 threads) while `UR-DP1000` PCIe DMA is hardware cache-coherent (`dma_noncoherent = 0`), **`4 × 1 GiB` contiguous HugePages** are allocated on every boot and mounted at `/dev/hugepages-1G` (`4.0 GiB` pinned in `260.05 ms`), leaving `~58 GiB` free for ML and container working sets (`vm.nr_hugepages = 0` for `2 MiB`).
* **Native `riscv64` PyTorch 2.15 + ONNX Runtime 1.31 OpenMP & Allocator Hygiene:** Ships `/opt/babbagebox/ml-venv` (`torch 2.15.0+cpu`, `onnx 1.23.2`, `onnxruntime 1.31.0`, `numpy 2.5.5`, `scipy 1.18.1`, `pyarrow 26.0.0`), global `THP = madvise` (`+14.1%` CNN training, `-20.4%` ORT p99, `+9.0%` QEMU TCG), **`GOMP_SPINCOUNT=0`** (`-35.5%` ORT FP32 p99 to `22.11 ms`, `p99/p50 = 1.006×`), and **never** exports `OMP_PROC_BIND` globally (which triggers a `31.9×` ONNX Runtime collapse when PyTorch pins the main thread to Hart 0). Provides opt-in `babbage-jemalloc` (`+47.2%` FP32 GEMM to `43.38 GFLOP/s`) and `babbage-serve` helpers.
* **Cross-Architecture QEMU `x86_64` `.hef` Container Compilation:** Configures `docker.io 29.1.3` + `qemu-user-static` (`binfmt_misc` `qemu-x86_64`, `flags: POF` fix-binary mode) with `default-shm-size: "4G"`, `overlay2`, bounded `10m × 3` log rotation, unlimited `memlock`, and `docker.service` cgroup yield QoS (`CPUWeight=50`, `IOWeight=50`)—scaling emulated `x86_64` `.hef` compilation **`5.85×`** across 8 harts when idle while yielding cleanly to interactive ML serving.
* **4-Zone Zero-Convoy Contention Isolation:** Partitions the dual 4-hart `UR-DP1000` clusters so interactive serving (`babbage-serve`, `CPUs 1–3`) achieves 1:1 physical-hart-to-Eigen-thread mapping with zero IRQ preemption while `CPU 0` handles NVMe MSI + Blackhole DMA control, `CPUs 4–6` run background QEMU `.hef` builds, and `CPU 7` handles `eth0` `PLIC IRQ 44` + `1GbE` checkpoint ingest—lifting storm inference throughput **`+93.1%` (`1.93×`)**, cutting E2E p99 **`-64.5%`**, and collapsing latency jitter **`-81.0%`**.
* **SN850X `APST=0 / PS0` Lock, `BBR+fq` & IPv4-First Package Hygiene:** Locks the onboard `WD_BLACK SN850X` in `PS0` (`-62.2%` idle-to-burst 4K read latency: `248.4 → 93.8 µs`), aligns `read_ahead_kb = 512` (`MDTS=7`) strictly last in udev rules, remounts `ext4` root `noatime,nodiratime,commit=60`, tunes `st_gmac` (`1024/1024` rings, `rx-usecs=31`, `IRQ 44 → CPU 7`, `RPS=fe`, `BBR+fq`, `16 MiB` TCP), and adds IPv4-first `/etc/gai.conf` (`precedence ::ffff:0:0/96  100`) to eliminate ULA IPv6 stalls on `uv`, `cargo`, `docker`, and HuggingFace Hub.

*For the full experimental methodology, `Svpbmt` MMIO proofs, `OMP_PROC_BIND` `31.9×` collapse root-cause analysis, ablation matrices, and storm telemetry, see [tuning-process.md](./tuning-process.md).*

---

<div align="center">

<img src="./assets/babbagebox-titan-blackhole-topdown.jpg" alt="BrakerBox-P550" width="600"/>

</div>

## 2. Hardware, PCIe Gen4 ×16 & 4-Zone Dual-Cluster Topology

| Subsystem | Specification | Notes |
| :--- | :--- | :--- |
| **Board / SoC** | Milk-V Titan V1.2 (`UltraRISC UR-DP1000`) | Micro-ATX, EDK2 UEFI firmware, dedicated ArtInChip RISC-V BMC; headless Ubuntu 24.04 LTS (`Linux 6.6.141-ur-dp1000-rvck`) |
| **CPU Complex** | 8× `UR-CP100` @ `2.0 GHz` (firmware-fixed) | 4-Wide OoO, `Sv48` MMU, RVA22-class scalar + `Zba/Zbb/Zbc/Zbs` (no RVV, no `Svpbmt` WC), 2× 4-hart clusters (`cpu0–3`, `cpu4–7`) |
| **Cache Hierarchy** | `64 KB L1I + 64 KB L1D` / `512 KB L2` / `2× 4 MB` L3 / `16 MB` Shared L4 SLC | `28 MB` total L2+L3+L4 cache (`24 MB` shared L3+L4) |
| **System Memory** | `64 GB` DDR4 ECC UDIMM (`65,570,152 kB` usable) | `4 × 1 GiB` (`4 GiB`) coherent DMA HugePages pinned at `/dev/hugepages-1G`; `57 GiB` available post-boot; `0` `2 MiB` HugePages |
| **AI Accelerator (PCIe ×16)** | **Tenstorrent Blackhole `p150a`** (`1e52:b140`, subsys `1e52:0040`) | Slot `0000:01:00.0`, **PCIe Gen4 ×16 (`16.0 GT/s ×16`, `MaxPayload 128 B`, `MaxReadReq 4096 B`)**, `32 GiB` BAR4 (`8 × 4 GiB` TLBs), `120` Tensix cols, `32 GB` GDDR6 @ `16,000 MT/s`, `4× X280`, FW `19.17.1.0`, `tt-kmd 2.13.0`, `tt-smi 6.8.2` |
| **Onboard OS & Dataset NVMe** | `1TB WD_BLACK SN850X` (`nvme0n1`, FW `620361WD`, `15b7:5030`) | Onboard M.2 Gen4 ×4 (`0001:01:00.0`, `MDTS=7` [`512 KiB`]), `512e` GPT UEFI, `ext4` (`noatime,nodiratime,commit=60`), `APST=0` / `PS0` locked, `sched=none`, `rq_affinity=2`, `ra=512 KiB` |
| **Primary Network (`eth0`)** | Onboard `1GbE` `st_gmac` (`SiFive PLIC IRQ 44`) | `1024/1024` rings, `rx-usecs=31 / tx-usecs=128`, `IRQ 44 → CPU 7`, `RPS=fe` (`32768` flows), `BBR+fq`, `16 MiB` TCP buffers |
| **Hardware Telemetry** | Blackhole `hwmon1` (`asic_temp`, power, Vcore, fan) + NVMe `hwmon0` | Idle ASIC `41.4–41.8 °C` (`16 W` @ `800 MHz`), storm peak `47.4 °C` (`29 W`); NVMe `28.9–30.9 °C`; `0` PCIe AER errors |

### 8-Hart Dual-Cluster 4-Zone Partitioning Map

| Cluster (`4 MB L3`) | UR-CP100 Hart(s) | Dedicated Workstation Zone | Isolation & Runtime Mechanism |
| :--- | :--- | :--- | :--- |
| **Cluster 0 (`L3_0`)** | **`CPU 0`** | **Zone 0: PCIe Control Plane (NVMe MSI + Blackhole DMA)** | Synopsys DWC PCI-MSI default target; keeps host DMA control threads off serving cores |
| **Cluster 0 (`L3_0`)** | **`CPUs 1–3`** | **Zone 1: Zero-IRQ Interactive ML Serving (PyTorch / ORT)** | `babbage-serve` (`taskset -c 1-3` + `jemalloc` + `GOMP_SPINCOUNT=0`); eliminates Eigen barrier convoys |
| **Cluster 1 (`L3_1`)** | **`CPUs 4–6`** | **Zone 2: Background QEMU `x86_64` Docker `.hef` Compile** | `docker run --platform linux/amd64 --cpuset-cpus=4-6`; `docker.service` `CPUWeight=50` / `IOWeight=50` |
| **Cluster 1 (`L3_1`)** | **`CPU 7`** | **Zone 3: `1GbE` `eth0` Hardirq + Checkpoint Ingest** | `/proc/irq/44/smp_affinity_list = 7`, `RPS=fe`, `RFS=32768`, `BBR+fq`, `16 MiB` TCP |

---

## 3. Seven-Layer `BabbageBox-Titan:Blackhole` Tuning Stack

All seven layers below are compiled and applied idempotently (`[OK]` / `[SKIP]`) by [babbagebox-titan-blackhole.sh](../../../../../src/deeptune/babbagebox-titan-blackhole.sh):

### A. DataBroker Role Cleanup & `2 MiB` HugePage Reclaim
* Cleanly disables/retires any legacy `BrakerBox` units (`postgresql@18-main`, `nfs-ganesha`, `pigeoncoop`, `brakerbox-titan-*-tune`), removes stale `96-brakerbox-titan-*` / `90-rvdk-pg18-hugepages.conf` / `61-brakerbox-titan-*` configs, and zeroes `vm.nr_hugepages = 0` (`2 MiB`) so `~58 GiB` stays available for ML workloads.

### B. Blackhole `tt-kmd` Persistence & `4 × 1 GiB` Coherent DMA HugePages
* **`/etc/modprobe.d/95-babbagebox-titan-blackhole.conf`:** `options tenstorrent power_policy=Y idle_power_down_grace_ms=30000 fw_log_level=2` (drops ASIC to `16 W` / `800 MHz` when idle with `1.51 ms` warm open latency while avoiding ARC wake thrash across back-to-back runs).
* **`babbagebox-titan-hugepages.service` + `dev-hugepages\x2d1G.mount`:** Dynamically allocates `4 × 1 GiB` contiguous HugePages per seated `1e52:b140` card via `/sys/devices/system/node/node0/hugepages/hugepages-1048576kB/nr_hugepages` and mounts `hugetlbfs` (`pagesize=1G,mode=0777,nosuid,nodev`) at `/dev/hugepages-1G`.

### C. ML Workstation Kernel VM, `THP=madvise` & `BBR+fq` Sysctls
* **`/etc/sysctl.d/96-babbagebox-titan-blackhole.conf`:** `vm.nr_hugepages = 0`, `vm.max_map_count = 1048576`, `128 MiB / 512 MiB` byte-bounded dirty writeback (`vm.dirty_background_bytes` / `vm.dirty_bytes`), `vm.vfs_cache_pressure = 50`, `vm.min_free_kbytes = 262144`, `vm.swappiness = 1`, `fs.inotify.max_user_watches = 524288`, `fs.file-max = 2097152`, `BBR + fq`, `16 MiB` TCP buffers, `tcp_slow_start_after_idle = 0`, `rps_sock_flow_entries = 32768`.
* **Transparent HugePages:** Aligned to `madvise` (harmonized with RVDK `--tune ai` `rvdk-thp-tune.service`).

### D. SN850X NVMe `APST=0 / PS0`, Queue Ordering & `ext4` Root Alignment
* **`/etc/udev/rules.d/61-babbagebox-titan-blackhole-nvme.rules`:** `scheduler="none"`, `rq_affinity="2"`, `add_random="0"`, and **`read_ahead_kb="512"` strictly LAST** (Linux `6.12+` safe ordering, matching SN850X `MDTS=7`).
* Locks `APST=0` (`-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null`), `PS0` (`-f 0x02 -v 0 </dev/null`), `default_ps_max_latency_us=0`, and remounts `ext4` root `noatime,nodiratime,commit=60`.

### E. ML Runtime Environment, OpenMP/jemalloc Hygiene & IPv4-First `gai.conf`
* **`/etc/profile.d/95-babbagebox-blackhole.sh` & `/etc/environment.d/95-babbagebox-blackhole.conf`:** Exports `GOMP_SPINCOUNT=0`, `OPENBLAS_VERBOSE=0`, `TT_HUGEPAGES_DIR=/dev/hugepages-1G` (explicitly leaves `OMP_PROC_BIND` unset to prevent the `31.9×` PyTorch→ORT affinity collapse), and exposes `babbage-jemalloc` and `babbage-serve` helpers.
* **`/etc/security/limits.d/95-babbagebox-titan-blackhole.conf`:** Unlimited `memlock`, `nofile = 1048576`, `nproc = 65536`.
* **`/etc/gai.conf`:** Appends `precedence ::ffff:0:0/96  100` to prevent ULA-only IPv6 stalls during `uv`, `cargo`, `docker`, and HuggingFace Hub downloads. Preserves the full C/C++/Rust/DKMS compiler toolchain.

### F. Docker + QEMU `x86_64` `.hef` Container Tuning & `128M` Journald Cap
* **`/etc/docker/daemon.json`:** `default-shm-size: "4G"`, `storage-driver: "overlay2"`, `json-file` (`10m × 3`), unlimited `memlock`, `nofile = 1048576`.
* **`/etc/systemd/system/docker.service.d/95-babbagebox-titan-blackhole.conf`:** `CPUWeight=50`, `IOWeight=50`, `LimitMEMLOCK=infinity`.
* **`/etc/systemd/journald.conf.d/96-babbagebox-titan-blackhole.conf`:** `SystemMaxUse=128M`, `RuntimeMaxUse=64M`, `SystemKeepFree=1G`.

### G. Boot-Persistent Hardware Tune Service
* **`babbagebox-titan-blackhole-tune.service` (`/usr/local/sbin/babbagebox-titan-blackhole-tune.sh`):** Ordered `After=network-online.target local-fs.target rvdk-titan-net-tune.service babbagebox-titan-hugepages.service` (no `multi-user.target` cycle). Enforces SN850X `APST=0/PS0` + `ra=512K`, `ext4` `noatime,nodiratime,commit=60`, `THP=madvise`, Blackhole `MaxReadReq=4096B`, and `st_gmac` `1024/1024` rings / `rx-usecs=31` / `PLIC IRQ 7` / `RPS=fe` on every cold boot.

---

<div align="center">

<img src="./assets/babbagebox-titan-blackhole-profile.jpg" alt="BrakerBox-P550" width="600"/>

</div>

## 4. Reference Telemetry & Benchmarks (`2026-12-23` Characterization Log)

> **Testbed & Methodology Note:** All hardware, PyTorch/ONNX, QEMU `.hef`, and Blackhole PCIe benchmarks ran on bare-metal `Milk-V Titan V1.2` (`UltraRISC UR-DP1000`, `64 GB` DDR4 ECC, `1TB WD_BLACK SN850X`, `Tenstorrent Blackhole p150a` FW `19.17.1.0`, `Linux 6.6.141-ur-dp1000-rvck riscv64`). All network and concurrent 4-workload storm benchmarks were driven over switched `1GbE` from an external x86_64 `MuleBox` load generator (`Intel Core i9-9900K`, 8C/16T, `32 GB` DDR4, `2.5GbE` NIC) with latency quantiles computed exclusively via `pyarrow`.

### A. Tenstorrent Blackhole `p150a`, NVMe & Network Ceilings

| Subsystem & Metric | Baseline / Untuned | Tuned `BabbageBox-Titan:Blackhole` | Verified Delta / Finding |
| :--- | :--- | :--- | :--- |
| **Blackhole `ttkmd_test` & PCIe AER** | — | **`19/19` PASS · `0` AER errors** | `16.0 GT/s ×16`, `MRRS=4096 B`, `32 GiB` (`8×4G`) BAR4, `dma_noncoherent=0` |
| **Blackhole `4 × 1 GiB` DMA Pinning** | Host MMIO capped @ `32.0 MB/s` (no `Svpbmt`) | **`4.0 GiB` pinned in `260.05 ms`** | Mandatory coherent DMA path (`1.51 ms` warm open, `16 W` idle) |
| **SN850X Idle-to-Burst 4K `O_DIRECT` Read** | `248.4 µs` med (`APST=1`) | **`93.8 µs` med (`APST=0 / PS0`)** | **`-62.2%` (`2.65×` faster)** wake latency |
| **SN850X `fio io_uring O_DIRECT` (`4` jobs)** | — | **`6,303.6 MB/s` R · `5,748.1 MB/s` W · `364,453 IOPS` 4K R** | Full PCIe Gen4 ×4 NVMe ceiling (`ra=512K` buffered read `834.4 MB/s`) |
| **`eth0` `st_gmac` (`MuleBox → Titan`)** | `0.296 ms` ICMP · `2.055 ms` TCP RTT · `906.4 Mbps` bidir out (`2` retr) | **`0.178 ms` ICMP · `1.748 ms` TCP RTT · `949.7 / 926.9 Mbps` (`0` retr)** | **`-39.9%` ICMP, `-14.9%` TCP RTT, `100%` `IRQ 44 → CPU 7`** |

### B. Native `riscv64` PyTorch 2.15, ONNX Runtime 1.31 & QEMU `x86_64` `.hef` Summary

| Workload (`8` threads unless noted) | Untuned / Baseline | Tuned (`THP=madvise`, `GOMP_SPINCOUNT=0`, opt-in `jemalloc`) | Verified Delta / Architectural Rule |
| :--- | :--- | :--- | :--- |
| **PyTorch FP32 GEMM (`1024³`)** | `29.47 GFLOP/s` (`THP=never + glibc`) | **`43.38 GFLOP/s`** (`babbage-jemalloc`) | **`+47.2%`** (`7.95×` scaling over 1 hart) |
| **PyTorch CNN Training (`img/s`)** | `47.86 img/s` (`THP=never`) | **`54.59 img/s`** (`THP=madvise`) | **`+14.1%`** (`6.24×` scaling) |
| **ONNX Export + Dynamic INT8 Quant** | — | **`697.2 ms` export · `279.8 ms` quant** | `TinyTransformer` (`3,140 KB` FP32 / `3,900 KB` INT8) |
| **ORT FP32 Serving (`8` thr)** | `24.08 / 43.49 ms` (`THP=never`) · `703.97 ms` (`OMP_PROC_BIND=close`!) | **`21.98 / 22.11 ms` (`182.0 seq/s`)** | **`-35.5%` p99 (`p99/p50 = 1.006×`)**; FP32 beats INT8 **`2.03×`** on scalar RVA22 |
| **QEMU `x86_64` `.hef` Docker Compile** | `10.34 s` (`THP=never`, `64 MiB` shm, 1w) | **`9.49 s` (1w) → `0.74 layers/s` (8w, `4G` shm)** | **`+9.0%`** single-worker TCG speedup; **`5.85×`** 8-worker scaling |

### C. Concurrent 4-Workload Mixed ML Contention Storm (`MuleBox → Titan`, `30 s`)

| Storm Pass | Inference RPS (`seq/s`) | E2E `p50` | E2E `p99` | E2E `stddev` | Checkpoint Ingest | Blackhole DMA (`errs`) | QEMU `.hef` | `eth0` IRQ (`c0/c7`) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| **Pass B: Untuned Storm** | `8.82` (`35.3`) | `192.76 ms` | `548.38 ms` | `110.74 ms` | `106.1 MB/s` | `173` (`0`) | `81` blks | `155,469 / 0` |
| **Pass E: 4-Zone Zero-Convoy (`babbage-serve` + `--cpuset-cpus=4-6`)** | **`17.03` (`68.1`)** | **`112.05 ms`** | **`194.79 ms`** | **`21.03 ms`** | **`99.4 MB/s`** | **`174` (`0`, `47.4 °C` max)** | **`63` blks** | **`0 / 658,924`** |
| **Delta (Pass E vs. Untuned)** | **`+93.1%` (`1.93×`)** | **`-41.9%`** | **`-64.5%`** | **`-81.0%`** | **Sustained** | **`0` AER** | **Unstarved** | **`100%` Cluster-1** |

### D. Cold-Boot, Golden Image & Day-1 ORT Verification
* **Cold Reboot:** **`61 s`** boot-to-SSH, **`0` failed systemd units**, `7/7` core units active (`babbagebox-titan-hugepages`, `dev-hugepages\x2d1G.mount`, `babbagebox-titan-blackhole-tune`, `rvdk-thp-tune`, `rvdk-titan-net-tune`, `docker`, `ssh`), `57 GiB` RAM available after pinning `4 × 1 GiB` HugePages.
* **Post-Reboot Day-1 ORT:** **`8/8 [PASS]`** (`ORT-01` 8 harts, `ORT-02` `65,570,152 kB`, `ORT-03` NVMe `16.0 GT/s ×4`, `ORT-03B` Tenstorrent `[1e52:b140]` `16.0 GT/s ×16`, `ORT-04` `eth0 UP`, `ORT-05` `41.75 °C` ASIC / `29.55 °C` NVMe, `ORT-06` `0` bus errors, `ORT-D1_TENSTORRENT_RUNTIME` `tt-smi=ok`).
* **Sanitized Golden Appliance Image:** `drewvlabs-babbagebox-titan-blackhole-ubuntu-24.04-riscv64.img.zst` — **`1,195 MiB` (`1.17 GiB`)** `zstd -19` (`7,792 MiB` / `7.61 GiB` audited raw GPT UEFI image, `15.34%` ratio, `+1536 MiB` ext4 headroom, `[BRAKERRAK:AUDIT:OK]`, `SHA-256: 7a6281ff57e5253d15172205b37ab133f5465b1039b7307ddbe06be27800877a`), pre-converged with `rvdk mods/blackhole` (`/opt/rvdk/blackhole-venv` → `/usr/local/bin/tt-smi`) and `/opt/babbagebox/ml-venv`, default user `braker` (UID 1000, passworded `sudo`, `docker`), hostname `babbagebox-titan`, automatic first-boot SSH host-key generation & GPT/ext4 expansion.

---

## 5. Installation & Reproducibility

*See the [BrakerRak README](../../../../../README.md) for CLI installation and `brakerrak flash` host flasher setup.*

### Quickstart Bootstrap (Or Flash Pre-Built Golden Image)
```bash
# Option A: Flash the 1.17 GiB sanitized golden image directly to a 512e M.2 NVMe (or USB-A)
brakerrak flash titan-blackhole nvme <disk> --from-staging --ssh-key auto
brakerrak flash titan-blackhole usb  <disk> --from-staging --ssh-key auto

# Option B: Converge an existing Milk-V Titan Ubuntu 24.04 node with Tenstorrent Blackhole p150a
sudo brakerrak --role babbagebox --tune blackhole --hostname babbagebox-titan

# Verify Pass-2 strict [SKIP] idempotency and live hardware status
sudo brakerrak --role babbagebox --tune blackhole --hostname babbagebox-titan
sudo brakerrak deeptune --role babbagebox --tune blackhole status

# Reboot cleanly and verify 8/8 Day-1 Operational Readiness Test (ORT)
sudo systemctl reboot
sudo brakerrak ort --stage day1-post-forge --role babbagebox --tune ai:blackhole

# Run 4-Zone Zero-Convoy serving concurrently with QEMU x86_64 .hef Docker compilation
babbage-serve /opt/babbagebox/ml-venv/bin/python serve_model.py
docker run --rm --platform linux/amd64 --cpuset-cpus=4-6 <hef-compiler-image>
```

---

### Reference Configuration Artifacts

#### 1. `/etc/brakerrak/node.env` (Sanitized Public Image Defaults)
```bash
# ==============================================================================
# DREW-V Labs // BabbageBox-Titan:Blackhole Node Config (/etc/brakerrak/node.env)
# ==============================================================================
NODE_ROLE="babbagebox"
TARGET_HOSTNAME="babbagebox-titan"
TARGET_ARCH="riscv64"
STORAGE_MEDIA="nvme"
ADMIN_USER="braker"
LAB_SUBNET=""
RVDK_TUNE_PROFILE="ai:blackhole"
BRAKERRAK_EDITION="blackhole"
PIGEON_ROLE="pigcan+pigeoneer"

# Heavy AI Workstation Profile (Data Broker Services Disabled)
WITH_RAID="false"
RAID_ARRAYS_JSON='[]'
ENABLE_POSTGRES="false"
ENABLE_MQTT_BROKER="false"
ENABLE_NFS_SERVER="false"
```

#### 2. `/etc/modprobe.d/95-babbagebox-titan-blackhole.conf`
```conf
# DREW-V Labs // BabbageBox-Titan:Blackhole Tenstorrent KMD Tuning
# - power_policy=Y: drops ASIC to 16 W / 800 MHz when idle (1.51 ms warm wake)
# - idle_power_down_grace_ms=30000: avoids ARC power-state thrash across back-to-back ML runs
# - fw_log_level=2: concise warning/error telemetry without dmesg spam
options tenstorrent power_policy=Y idle_power_down_grace_ms=30000 fw_log_level=2
```

#### 3. `/etc/sysctl.d/96-babbagebox-titan-blackhole.conf`
```ini
# DREW-V Labs // BabbageBox-Titan:Blackhole Kernel VM & Network Tuning
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.core.rmem_default = 1048576
net.core.wmem_default = 1048576
net.ipv4.tcp_rmem = 4096 262144 16777216
net.ipv4.tcp_wmem = 4096 262144 16777216
net.core.netdev_max_backlog = 16384
net.core.netdev_budget = 600
net.core.somaxconn = 8192
net.ipv4.tcp_max_syn_backlog = 8192
net.ipv4.tcp_slow_start_after_idle = 0
net.core.rps_sock_flow_entries = 32768

vm.nr_hugepages = 0
vm.max_map_count = 1048576
vm.dirty_background_bytes = 134217728
vm.dirty_bytes = 536870912
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 262144
vm.swappiness = 1

fs.inotify.max_user_watches = 524288
fs.inotify.max_user_instances = 1024
fs.file-max = 2097152
```

#### 4. `/etc/udev/rules.d/61-babbagebox-titan-blackhole-nvme.rules`
```udev
# DREW-V Labs // BabbageBox-Titan:Blackhole NVMe Dual-Cluster Queue Tuning
# Order matters on Linux 6.12+: add_random resets read_ahead_kb, so read_ahead_kb is strictly LAST.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
```

#### 5. `/etc/profile.d/95-babbagebox-blackhole.sh`
```bash
export GOMP_SPINCOUNT=0
export OPENBLAS_VERBOSE=0
export TT_HUGEPAGES_DIR=/dev/hugepages-1G
# NEVER export OMP_PROC_BIND globally (PyTorch locks main-thread affinity to [0], collapsing ORT 31.9x).

babbage-jemalloc() {
    if [ -r /usr/lib/riscv64-linux-gnu/libjemalloc.so.2 ]; then
        LD_PRELOAD="/usr/lib/riscv64-linux-gnu/libjemalloc.so.2${LD_PRELOAD:+:${LD_PRELOAD}}" "$@"
    else
        "$@"
    fi
}

babbage-serve() {
    if command -v taskset >/dev/null 2>&1; then
        babbage-jemalloc taskset -c 1-3 "$@"
    else
        babbage-jemalloc "$@"
    fi
}
```

<div align="center">

<img src="./assets/babbagebox-titan-blackhole-frontal-2.jpg" alt="BrakerBox-P550" width="600"/>

</div>


---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
