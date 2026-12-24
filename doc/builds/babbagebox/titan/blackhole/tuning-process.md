<div align="center">

# BabbageBox-Titan:Blackhole — Tuning, Diagnosis & Validation Engineering Log

*End-to-End Bare-Metal Systems Methodology, Build Specifications, Ablation Proofs & Root-Cause Postmortems on Milk-V Titan (UltraRISC UR-DP1000) + Tenstorrent Blackhole `p150a`*

> The initial BabbageBox-Titan:Blackhole build was tuned & tested by Google Gemini 4 Neon agent via Antigravity CLI. Agent had full access to the bare-metal Milk-V Titan + Tenstorrent Blackhole `p150a` test node & external x86_64 MuleBox load generator to execute synthetic loads, ablation sweeps, and cold-reboot verification.

</div>

---

## 1. Document Purpose, Build Specification & Experimental Method

This engineering log serves as the complete, reproducible build specification, architectural design record, and empirical validation report for **`BabbageBox-Titan:Blackhole`**—compiled directly into [`src/deeptune/babbagebox-titan-blackhole.sh`](../../../../../src/deeptune/babbagebox-titan-blackhole.sh) and applied via:

```bash
sudo brakerrak --role babbagebox --tune blackhole
```

Within the `BrakerRak` Build Editions taxonomy, **`BabbageBox-Titan:Blackhole`** is the flagship **general-purpose RISC-V ML engineering workstation & discrete AI accelerator node**. Unlike single-purpose `BrakerBox` data brokers (which pin `2 MiB` HugePages for PostgreSQL 18 and strip compile toolchains), **`BabbageBox-Titan:Blackhole`** pairs the Milk-V Titan (`UltraRISC UR-DP1000`, `64 GB` DDR4 ECC, onboard PCIe Gen4 ×4 `1TB WD_BLACK SN850X`) with a full-slot **Tenstorrent Blackhole `p150a`** (`1e52:b140`, PCIe Gen4 ×16, `120` Tensix cores, `32 GB` GDDR6) while optimizing the host Linux/CPU/storage/network stack for **concurrent mixed ML engineering workflows**: native `riscv64` PyTorch 2.15 training & export, ONNX Runtime 1.31 serving, Tenstorrent PCIe DMA host offload, and containerized QEMU `x86_64` `.hef` model compilation.

### 1.1 Reference Hardware & Software Build Specification

| Subsystem | Verified Specification | Architectural / Tuning Role |
| :--- | :--- | :--- |
| **Board / SoC** | Milk-V Titan V1.2 (`UltraRISC UR-DP1000`) | Micro-ATX (`ULRV Titan`), EDK2 UEFI firmware, dedicated ArtInChip RISC-V BMC |
| **CPU Complex** | 8× `UR-CP100` @ `2.0 GHz` (fixed clock) | 4-Wide Out-of-Order (OoO), dual 4-hart L3 clusters (`cpu0–3`, `cpu4–7`), `Sv48` MMU |
| **ISA Profile** | `rv64imafdch_zicbom_zicboz_ziccrse_zicntr_zicsr_zifencei_zihpm_zaamo_zalrsc_zca_zcd_zba_zbb_zbc_zbs_zkt_svade_svvptc` | RVA22-class scalar + bitmanip (`Zba/Zbb/Zbc/Zbs`), no RVV, no `Svpbmt` WC |
| **Cache Hierarchy** | `64 KB` L1I + `64 KB` L1D / `512 KB` L2 / `2 × 4 MB` Cluster L3 / `16 MB` Shared L4 SLC | `28 MB` total L2+L3+L4 cache (`24 MB` shared L3+L4); underpins 4-Zone contention isolation |
| **System Memory** | `64 GB` DDR4 ECC UDIMM (`65,570,152 kB` usable) | `4 × 1 GiB` (`4 GiB`) coherent DMA HugePages pinned at `/dev/hugepages-1G`; `~58 GiB` free for PyTorch/ONNX/QEMU; `vm.nr_hugepages = 0` (`2 MiB`) |
| **AI Accelerator** | **Tenstorrent Blackhole `p150a`** (`1e52:b140`, subsys `1e52:0040`, slot `0000:01:00.0`) | PCIe Gen4 ×16 (`16.0 GT/s ×16`, `MaxReadReq = 4096 B`, MSI `IRQ 47`, `dma_noncoherent = 0`), `32 GiB` BAR4 (8× 4G TLBs), `120` Tensix cols (`0xfff`), `32 GB` GDDR6 @ `16,000 MT/s` (`8/8` channels), `4× X280`, FW `19.17.1.0`, `150 W` TDP / `300 W` board limit |
| **Accelerator Driver & CLI** | `tenstorrent-dkms 2.13.0` + native `riscv64` `tt-smi 6.8.2` (`pyluwen 0.10.0`, `tt-umd 0.9.17`) | `power_policy=Y`, `idle_power_down_grace_ms=30000`, `fw_log_level=2`; `/dev/tenstorrent/0` + `/dev/tenstorrent/by-id/blackhole-*`; `19/19` `ttkmd_test` passing |
| **Primary Storage** | `1TB WD_BLACK SN850X` (`nvme0n1`, FW `620361WD`, `15b7:5030`) | Onboard M.2 Gen4 ×4 (`0001:01:00.0`, `MDTS=7` [`512 KiB`]), `512e` `ext4` (`noatime,nodiratime,commit=60`), `APST=0` / `PS0` locked, `scheduler=none`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=512` (LAST) |
| **Operating System & Kernel** | Ubuntu 24.04 LTS (`Linux 6.6.141-ur-dp1000-rvck riscv64`) | Official `ultrarisc-tech/rvck` PPA kernel + matching `linux-headers-6.6.141-ur-dp1000-rvck` (for DKMS), `THP = madvise`, `vm.max_map_count = 1048576`, `128M` journald cap, full C/C++/Rust/DKMS build toolchain preserved |
| **Native ML Stack** | `/opt/babbagebox/ml-venv` (RISE `riscv64` binary wheels via `uv`) | `torch 2.15.0+cpu`, `onnx 1.23.2`, `onnxruntime 1.31.0`, `numpy 2.5.5`, `scipy 1.18.1`, `pyarrow 26.0.0`; `GOMP_SPINCOUNT=0`, `OMP_PROC_BIND` unset, opt-in `libjemalloc2` (`babbage-jemalloc`, `babbage-serve`) |
| **Cross-Arch `.hef` Toolchain** | `docker.io 29.1.3` + `qemu-user-static` (`binfmt_misc` `qemu-x86_64`, `flags: POF`) | `/etc/docker/daemon.json` (`default-shm-size: "4G"`, `overlay2`, bounded `10m × 3` logs, unlimited `memlock`), `docker.service` yield drop-in (`CPUWeight=50`, `IOWeight=50`) |
| **Primary Network** | Onboard `1GbE` `st_gmac` (`eth0`, `SiFive PLIC IRQ 44`) | `1024/1024` rings, `rx-usecs=31 / tx-usecs=128`, PLIC IRQ pinned to `CPU 7`, `RPS=fe` (`32768` flows), `BBR+fq`, `16 MiB` TCP buffers, IPv4-first `/etc/gai.conf` |

### 1.2 Bare-Metal SRE Tuning Loop & 4-Zone Isolation Topology

```mermaid
flowchart LR
    subgraph Host["Milk-V Titan (UR-DP1000, 8x UR-CP100 @ 2.0 GHz, 64 GB ECC)"]
        subgraph C0["Cluster 0 (4 MB L3) — Interactive ML & PCIe Control"]
            Z0["Zone 0: CPU 0<br/>NVMe PCI-MSI + Blackhole DMA Control"]
            Z1["Zone 1: CPUs 1–3<br/>Zero-IRQ Interactive Serving (ORT / PyTorch)<br/>jemalloc + GOMP_SPINCOUNT=0"]
        end
        subgraph C1["Cluster 1 (4 MB L3) — Background Builds & Network"]
            Z2["Zone 2: CPUs 4–6<br/>QEMU x86_64 Docker .hef Compile<br/>--cpuset-cpus=4-6 | 4G /dev/shm"]
            Z3["Zone 3: CPU 7<br/>st_gmac PLIC IRQ 44 + 1GbE Ingest<br/>1024 Rings | BBR+fq | 16 MiB TCP"]
        end
        L4["16 MB Shared L4 System Level Cache (SLC)"]
        C0 --- L4
        C1 --- L4
        L4 --- BH["Tenstorrent Blackhole p150a<br/>PCIe Gen4 x16 | 32 GiB BAR4<br/>4 x 1 GiB Coherent DMA HugePages"]
        L4 --- NV["WD_BLACK SN850X 1TB<br/>PCIe Gen4 x4 | APST=0 / PS0<br/>ext4 noatime,commit=60 | ra=512K"]
    end
```

1. **Before/After Parity:** Every tuning layer—kernel/DTB/DKMS bring-up, `4 × 1 GiB` HugePage DMA pinning, SN850X `APST=0/PS0` & `read_ahead_kb`, `THP × Allocator` (`never/madvise/always × glibc/jemalloc`), OpenMP `GOMP_SPINCOUNT` & `OMP_PROC_BIND`, QEMU `x86_64` container `.hef` scaling, `st_gmac` networking (`N0` vs. `N1`), and a 5-pass concurrent Mixed ML Engineering Contention Storm—was measured empirically on bare metal.
2. **External Load Generation & PyArrow Analytics:** Network (`iperf3`, ICMP) and concurrent HTTP inference + 1GbE checkpoint-ingest storm workloads were driven from a physically separate x86_64 `MuleBox` load generator (`Intel Core i9-9900K`, 8C/16T, `32 GB` DDR4, `2.5GbE` NIC) over switched LAN, with every latency distribution aggregated exclusively via `pyarrow` (`pyarrow.compute.quantile` / `stddev`) alongside 1 Hz hardware telemetry.
3. **Cold-Reboot & Idempotency Gate:** No parameter was accepted until `sudo brakerrak --role babbagebox --tune blackhole` passed strict Pass-2 `[SKIP]` idempotency (`57 [SKIP]` total, **`14/14 [SKIP]`** inside Stage 5F) and survived a full **`61 s`** cold reboot with `0` failed systemd units and **`8/8 [PASS]`** Day-1 ORT.

---

## 2. Phase 0 — Kernel, Device-Tree, `tt-kmd 2.13.0` & Native `tt-smi` Bring-Up

### 2.1 Root-Cause Postmortem #1 — Kernel Headers, GRUB DTB & Native `riscv64` `pyluwen` Build
Transitioning the Milk-V Titan from a stripped `BrakerBox` appliance to a Tenstorrent Blackhole ML workstation surfaced three platform-specific bring-up traps that must be respected in every build:

1. **Kernel Headers & Official `ultrarisc-tech/rvck` PPA (`6.6.141-ur-dp1000-rvck`):** `tenstorrent-dkms 2.13.0` requires matching kernel headers to compile `tenstorrent.ko`. Upgrading from `6.6.137` to the official PPA pair `linux-image-6.6.141-ur-dp1000-rvck` + `linux-headers-6.6.141-ur-dp1000-rvck` (`6.6.141-0ubuntu1~ppa8`) provides clean APT-managed DKMS builds plus `CONFIG_TRANSPARENT_HUGEPAGE_MADVISE=y`, `CONFIG_PCI_PRI=y`, and `CONFIG_PCI_PASID=y`.
2. **Critical GRUB `10_linux` Device-Tree Requirement:** Inspecting `/boot/grub/grub.cfg` before reboot caught that `linux-image-6.6.141-ur-dp1000-rvck` drops its DTB at `/boot/dtbs/linux-image-6.6.141-ur-dp1000-rvck/ultrarisc/dp1000-titan-v1.dtb`, whereas `/etc/grub.d/10_linux` looks exclusively for `/boot/dtb-${version}`. Copying `dp1000-titan-v1.dtb` → `/boot/dtb-6.6.141-ur-dp1000-rvck` and running `update-grub` ensured GRUB emitted the `devicetree` directive cleanly.
3. **Native `riscv64` `tt-smi 6.8.2` & `pyluwen` `protoc` Fix:** PyPI's `pyluwen==0.10.0` sdist invokes `protoc-bin-vendored`, which fails on `riscv64` (`Error { os: "linux", arch: "riscv64" }`). Building `pyluwen` directly from upstream `tenstorrent/luwen` main with system `protobuf-compiler` (`PROTOC=/usr/bin/protoc PROTOC_INCLUDE=/usr/include`) alongside `tt-umd 0.9.17` produced a clean native `riscv64` `/opt/babbagebox/tt-venv/bin/tt-smi` (`v6.8.2`) symlinked to `/usr/local/bin/tt-smi`.

### 2.2 Root-Cause Postmortem #2 — IPv6 ULA Stalls on `rustup`, `uv`, `cargo` & Docker Hub
During initial Rust toolchain installation (`rustup`), `curl` hung for >10 minutes connecting to `static.rust-lang.org`. Packet tracing revealed the LAN router advertised an IPv6 ULA prefix (`fd00::/8`) without global IPv6 internet egress, causing RFC 6724 `getaddrinfo()` to prefer unreachable AAAA records before falling back to IPv4.
* **Compiled Fix:** `babbagebox-titan-blackhole.sh` idempotently enforces `precedence ::ffff:0:0/96  100` in `/etc/gai.conf`, keeping IPv6 intact on LAN while making `uv`, `cargo`, `docker pull`, `git`, and HuggingFace Hub downloads immediately IPv4-first with zero timeout stalls.

---

## 3. Phase 1 — Tenstorrent Blackhole `p150a` PCIe Gen4 ×16 & `4 × 1 GiB` Coherent DMA Verification

### 3.1 Large-BAR iATU Accounting & 19/19 Official `ttkmd_test` Hardware Proof
Booting `Linux 6.6.141-ur-dp1000-rvck` with `tenstorrent-dkms 2.13.0` brought up `/dev/tenstorrent/0` and `/dev/tenstorrent/by-id/blackhole-C666C20011F7FD20 -> ../0` at full PCIe Gen4 ×16 (`16.0 GT/s ×16`, `MaxPayload 128 B`, `MaxReadReq 4096 B`, MSI `IRQ 47`).

* **Large-BAR iATU Note:** `ultrarisc-pcie 21000000.pcie` logs `iATU: unroll T, 16 ob, 16 ib, align 64K, limit 4G` and a benign warning `Ranges exceed outbound iATU size (16)` because the Device-Tree declares a `52 GiB` PCIe window (`0x4000000000..0x4cffffffff`). Blackhole's `BAR4` (`32 GiB`, `0x4000000000..0x47ffffffff`, `8 × 4 GiB` TLBs), `BAR0` (`512 MiB`, `0x4800000000`), and `BAR2` (`1 MiB`, `0x4820000000`) fit completely inside the first 9 of 16 outbound iATU windows.
* **Hardware Test Suite (`ttkmd_test`):** Building and executing the official `tt-kmd` C++ verification suite passed **`19/19` tests (`exit 0`)**: device info, config space + AER, query mappings, DMA buffer allocation, userspace page pinning, `hwmon`, `2M` BAR0 TLBs, **`4G` BAR4 TLBs**, TLB `dmabuf` export, NoC I/O, ARC SMC messaging, and clean release.
* **Card Health Telemetry (`tt-smi -s`):** FW bundle `19.17.1.0` (CM `0.39.1.0`, DM App `0.33.1.0`, ETH `1.13.1`, GDDR `2.17`), `ENABLED_TENSIX_COL = 0xfff` (`12` cols / `120` Tensix), `ENABLED_GDDR = 0xff` (`8/8` GDDR6 channels = `32 GB` @ `16,000 MT/s`, all `training=pass`, `bist=pass`, `0` correctable/uncorrectable errors), `ENABLED_L2CPU = 0xf` (`4× X280`), `asic_fmax = 1350 MHz`, `0` PCIe AER `UESta`/`CESta` errors across the entire campaign.

### 3.2 Root-Cause Postmortem #3 — Missing `Svpbmt` Write-Combining Makes `4 × 1 GiB` Coherent DMA HugePages Mandatory
Benchmarking Blackhole BAR0 (`2 MiB`) and BAR4 (`4 GiB`) host MMIO (`UC` vs. `WC` mappings) alongside multi-hart scaling (`1 → 8` threads) and `4 × 1 GiB` HugePage DMA pinning (`/dev/hugepages-1G`) uncovered a critical `UR-DP1000` microarchitectural boundary:

| Tenstorrent Blackhole `p150a` Metric (`bh_bench` / `bh_mt`) | Empirical Bare-Metal Result | Architectural Significance |
| :--- | :--- | :--- |
| **PCIe DMA Coherency (`flags`)** | `flags = 0x0` (`dma_noncoherent = 0`) | **Hardware cache-coherent PCIe DMA** (`dma-coherent` in DT) |
| **Full `32 GiB` BAR4 TLB Allocation** | `8 × 4 GiB` TLBs allocated (`ok = 1`) | Entire `32 GiB` BAR4 window maps cleanly inside 16 outbound iATU slots |
| **`4 × 1 GiB` HugePage DMA Pinning** | **`4.0 GiB` pinned in `260.05 ms`** (`NoC 0x1000000000000000..0x10000000c0000000`) | Zero-copy contiguous `1 GiB` physical slabs (`0x200000000..0x140000000`) ready for device-initiated PCIe Gen4 ×16 DMA |
| **BAR0 / BAR4 Host MMIO (`UC` vs. `WC`, 1 thr)** | `H2D = 32.0 MB/s` (both `UC` & `WC`) · `D2H = 108.2 MB/s` | `UR-CP100` lacks `Svpbmt`; `WC` degrades to serialized uncached writes |
| **BAR4 Host MMIO Multi-Hart Scaling (`1 / 2 / 4 / 8` thr)** | `H2D: 31.9 / 32.0 / 32.0 / 32.0 MB/s` (flat) · **`D2H: 108.2 / 214.4 / 297.9 / 291.3 MB/s (2.75×)`** | Host MMIO writes are strictly serialized at `32 MB/s` regardless of thread count — **device-initiated DMA over pinned `1 GiB` HugePages is mandatory** |
| **Device Power Policy (`power_policy=Y`)** | Idle `16 W` / `800 MHz` → Active `27 W`; cold open **`1.652 ms`**, warm open **`1.513 ms`**, close `0.669 ms` | Keep `power_policy=Y` + `idle_power_down_grace_ms=30000` (saves `11 W` idle without thrashing ARC between consecutive ML jobs) |

* **Compiled Persistence:** `babbagebox-titan-blackhole.sh` compiles `options tenstorrent power_policy=Y idle_power_down_grace_ms=30000 fw_log_level=2`, `babbagebox-titan-hugepages.service` (allocating `4 × 1 GiB` HugePages per `1e52:b140` card via `/sys/devices/system/node/node0/hugepages/hugepages-1048576kB/nr_hugepages`), and `dev-hugepages\x2d1G.mount` (`hugetlbfs`, `pagesize=1G,mode=0777,nosuid,nodev`) with `vm.nr_hugepages = 0` (`2 MiB`) so `~58 GiB` remains free for PyTorch/ONNX/QEMU.

---

## 4. Phase 2 — SN850X NVMe Storage & `st_gmac` Network Ablations

### 4.1 SN850X NVMe `APST=0 / PS0` Lock, `read_ahead_kb` & `fio io_uring` Ceiling
On `6.6.141-ur-dp1000-rvck`, default Linux `nvme_core.default_ps_max_latency_us = 100000` enabled `APST=1`, dropping the SN850X into `PS3` between model-loading bursts. Locking `APST=0` + `PS0` (`-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null`, `-f 0x02 -v 0 </dev/null`, `default_ps_max_latency_us=0`) slashed idle-to-burst 4K `O_DIRECT` read latency **`-62.2%` (`2.65×` faster)**:

| Storage Benchmark (`WD_BLACK SN850X 1TB`, `nvme0n1`, `512e` `ext4`) | Stock (`APST=1`, `relatime`) | Tuned (`APST=0 / PS0`, `noatime,commit=60`, `ra=512K`) | Delta / Finding |
| :--- | :--- | :--- | :--- |
| **Idle-to-Burst 4K `O_DIRECT` Read (`150 ms` gaps)** | `248.4 µs` med (`236.2–297.7 µs`) | **`93.8 µs` med (`89.2–162.7 µs`)** | **`-62.2%` (`2.65×` faster) wake latency** |
| **Cold-Cache 2 GiB Buffered Checkpoint Read (`ra` sweep)** | `128K: 848.0 MB/s` · `256K: 829.3 MB/s` | **`512K: 834.4 MB/s`** · `1024K: 830.7 MB/s` | Aligned `read_ahead_kb=512` to SN850X `MDTS=7` (`512 KiB`), placed **strictly LAST** in udev rule |
| **`1M` Seq Read (`fio io_uring O_DIRECT`, `16×4`)** | — | **`6,303.6 MB/s` (`6,004 IOPS`, p99 `12.39 ms`)** | Saturates PCIe Gen4 ×4 read path |
| **`1M` Seq Write (`fio io_uring O_DIRECT`, `16×4`)** | — | **`5,748.1 MB/s` (`5,474 IOPS`, p99 `13.17 ms`)** | Rapid multi-GB checkpoint & Docker layer writes |
| **`4K` Rand Read (`fio io_uring O_DIRECT`, `64×4`)** | — | **`1,492.9 MB/s` (`364,453 IOPS`, p99 `774.1 µs`)** | High-IOPS dataset shard & `binfmt` overlayfs reads |

### 4.2 Onboard `1GbE` `st_gmac` (`eth0`) Network Ablation (`N0` vs. `N1`)
Driven from the external x86_64 `MuleBox` load generator (`2.5GbE` NIC → Titan `1GbE` `eth0`):

| Profile | ICMP RTT (min / avg / max) | 1-Stream TX (mean TCP RTT) | 4-Stream Bidir (In / Out) | `eth0` IRQ 44 & Retransmits |
| :--- | :--- | :--- | :--- | :--- |
| **`N0`: Stock** (`cubic`, 512 rings, `rx-usecs=163`, `IRQ=0`, `RPS=0`) | `0.224 / 0.296 / 0.342 ms` | `945.5 Mbps` (`2.055 ms`) | `949.3 / 906.4 Mbps` (`2` rx_retr) | Collides with NVMe MSI on `CPU 0` |
| **`N1`: Tuned [Compiled]** (`BBR+fq`, `16 MiB` TCP, `1024/1024` rings, `rx-usecs=31 / tx-usecs=128`, `IRQ=7`, `RPS=fe`) | **`0.105 / 0.178 / 0.328 ms`** | **`943.7 Mbps` (`1.748 ms`)** | **`949.7 / 926.9 Mbps` (`0` rx_retr)** | **`-39.9%` avg ICMP (`-53.1%` min), `-14.9%` TCP RTT, `+2.3%` bidir egress, `0` rx_retr, `100%` on `CPU 7`** |

---

## 5. Phase 3 — Native `riscv64` PyTorch 2.15, ONNX 1.23 & ONNX Runtime 1.31 Ablations

Installed native `riscv64` binary wheels into `/opt/babbagebox/ml-venv` via `uv` (`https://pypi.riseproject.dev/simple/`): `torch==2.15.0+cpu`, `onnx==1.23.2`, `onnxruntime==1.31.0`, `numpy==2.5.5`, `scipy==1.18.1`, `pyarrow==26.0.0`. Exporting a `TinyTransformer` (`3,140 KB`) to ONNX completed in **`697.2 ms`**; dynamic INT8 quantization (`3,900 KB`) completed in **`279.8 ms`**.

### 5.1 Transparent HugePages (`THP`) × Memory Allocator Matrix (8 Threads)

| Configuration (`8` threads) | FP32 GEMM (`1024³`) | CNN Train (`img/s`) | Transformer Train (`tok/s`) | ORT FP32 (`p50 / p99`, `seq/s`) | ORT INT8 (`p50 / p99`, `seq/s`) |
| :--- | ---: | ---: | ---: | :--- | :--- |
| `THP=never` + `glibc` *(DataBroker default)* | `29.47 GFLOP/s` (`72.87 ms`) | `47.86 img/s` | **`1,159.1 tok/s`** | `24.08 / 43.49 ms` (`166.1 seq/s`) | `44.98 / 87.89 ms` (`88.9 seq/s`) |
| `THP=never` + `jemalloc` | **`43.38 GFLOP/s` (`+47.2%`)** | `49.02 img/s` | `999.5 tok/s` | `22.41 / 48.24 ms` (`178.5 seq/s`) | — |
| **`THP=madvise` + `glibc` [System Default]** | `28.84 GFLOP/s` | **`54.59 img/s` (`+14.1%`)** | `1,107.8 tok/s` | **`22.17 / 34.62 ms` (`+8.7%`, `-20.4%` p99)** | `44.78 / 69.21 ms` (`89.3 seq/s`) |
| **`THP=madvise` + `jemalloc` [Opt-In Helper]** | **`41.20 GFLOP/s` (`+42.9%`)** | `48.88 img/s` | `1,022.9 tok/s` | **`22.11 / 31.96 ms` (`180.9 seq/s`)** | — |
| `THP=always` + `glibc` | `35.73 GFLOP/s` | `49.67 img/s` | `1,115.1 tok/s` | `22.01 / 40.86 ms` (`181.8 seq/s`) | — |
| `THP=always` + `jemalloc` | **`43.11 GFLOP/s`** | `43.17 img/s` | `1,031.4 tok/s` | **`21.71 / 21.92 ms` (`184.2 seq/s`, `-49.6%` p99)** | — |

**Architectural Verdict:** `THP = madvise` delivers the best all-around global default across mixed PyTorch CNN (`+14.1%`), ORT FP32 (`-20.4%` p99), and QEMU TCG (`+9.0%`) without inflating memory footprint on small-allocation training loops. Pre-installing `libjemalloc2` and exposing `babbage-jemalloc` in `/etc/profile.d/95-babbagebox-blackhole.sh` unlocks `+42.9–47.2%` GEMM (`43.38 GFLOP/s`) and tight ORT tail latency on demand.

### 5.2 Multi-Hart Thread Scaling (`1 → 8` Threads) & Root-Cause Postmortem #4 (Scalar FP32 vs. INT8)

| Threads (`THP=madvise`) | FP32 GEMM (`GFLOP/s`) | CNN Train (`img/s`) | Transformer Train (`tok/s`) | ORT FP32 (`seq/s`) | ORT INT8 (`seq/s`) |
| ---: | ---: | ---: | ---: | ---: | ---: |
| `1` | `5.46` (`1.00×`) | `8.66` (`1.00×`) | `371.9` (`1.00×`) | `26.3` (`1.00×`) | `15.2` (`1.00×`) |
| `2` | `10.35` (`1.90×`) | `16.90` (`1.95×`) | `621.3` (`1.67×`) | `50.9` (`1.94×`) | `28.7` (`1.89×`) |
| `4` | `21.94` (`4.02×`) | `31.68` (`3.66×`) | `904.2` (`2.43×`) | `98.1` (`3.73×`) | `52.0` (`3.42×`) |
| **`8`** | **`27.75` (`5.08×`; `43.38` = `7.95×` w/ `jemalloc`)** | **`54.01` (`6.24×`)** | **`1,093.5` (`2.94×`)** | **`181.2` (`6.89×`)** | **`89.3` (`5.88×`)** |

* **Root-Cause Postmortem #4 (`UR-CP100` Scalar FP32 Beats INT8 by `2.03×`):** Because `UR-CP100` is a 4-wide OoO RVA22 scalar core **without** RISC-V Vector (`RVV`) or integer dot-product instructions, ONNX Runtime's `QLinearMatMul` / dynamic INT8 fallback incurs per-block dequantization and scalar integer unpack overhead, running at half the speed of native pipelined FP32 (`89.3` vs. `181.2 seq/s`). **Engineering Rule:** Keep host CPU ONNX Runtime inference in **FP32**; reserve INT8/BF16 quantization strictly for Blackhole (`p150a`) and edge NPU (`.hef`) compilation targets.

### 5.3 Root-Cause Postmortem #5 — `OMP_PROC_BIND` `31.9×` ONNX Runtime Collapse & `GOMP_SPINCOUNT=0` Fix

| OpenMP Environment Policy (`8` threads, `THP=madvise`) | ORT FP32 `p50` | ORT FP32 `p99` | `p99 / p50` | Throughput | Verdict |
| :--- | ---: | ---: | ---: | ---: | :--- |
| Default (`OMP_PROC_BIND` unset, `GOMP_SPINCOUNT` default) | `22.06 ms` | `34.29 ms` | `1.554×` | `181.3 seq/s` | Baseline (OpenMP spin-wait tail jitter) |
| `OMP_PROC_BIND=close` *(Common x86 HPC advice)* | **`703.97 ms`** | **`708.84 ms`** | `1.007×` | **`5.7 seq/s`** | **CATASTROPHIC `31.9×` COLLAPSE!** |
| **`GOMP_SPINCOUNT=0` + `OMP_PROC_BIND` UNSET [Compiled]** | **`21.98 ms`** | **`22.11 ms` (`-35.5%`)** | **`1.006×`** | **`182.0 seq/s`** | **Flat deterministic tail (`0.13 ms` p50→p99 spread!)** |

* **Root Cause Proved:** Inspecting `os.sched_getaffinity(0)` immediately after `import torch` with `OMP_PROC_BIND=close` proved that PyTorch's OpenMP initialization pins the Python main thread's Linux affinity mask strictly to **`[0]`**. When the same process (or child worker) subsequently initializes ONNX Runtime's Eigen thread pool, every Eigen worker inherits CPU mask `[0]` and serializes 8 threads onto Hart 0—collapsing latency `31.9×`. Leaving `OMP_PROC_BIND` **unset** and exporting **`GOMP_SPINCOUNT=0`** eliminates busy-wait spin contention completely, collapsing `p99` by **`-35.5%`** (`34.29 → 22.11 ms`, `p99/p50 = 1.006×`).

---

## 6. Phase 4 — Cross-Architecture QEMU `x86_64` `.hef` Container Compilation

To support Hailo Dataflow Compiler (`.hef`) and x86_64-only ML build toolchains transparently on `riscv64`, we deployed `docker.io 29.1.3` + `qemu-user-static` (which registers `/proc/sys/fs/binfmt_misc/qemu-x86_64` with **`flags: POF`** — fix-binary mode so `--platform linux/amd64` containers execute without copying binaries into container rootfs) and benchmarked a multi-layer compiler pass (`400k` ops/layer inside `--platform linux/amd64 python:3.12-slim`):

| QEMU `x86_64` `.hef` Container Configuration | Throughput / Wall Time | Scaling / Gain |
| :--- | :--- | :--- |
| `THP=never`, default `64 MiB` `/dev/shm` (`1` worker) | `10.34 s` | Baseline (`64 MiB` shm risks DataLoader / compiler `SIGBUS`) |
| **`THP=madvise`, `4 GiB` `/dev/shm` (`1` worker)** | **`9.49 s`** (`0.13 layers/s`) | **`+9.0%` faster QEMU TCG JIT**; safe `4 GiB` `/dev/shm` |
| `THP=madvise`, `4 GiB` `/dev/shm` (`2` workers) | `0.21 layers/s` | `1.63×` |
| `THP=madvise`, `4 GiB` `/dev/shm` (`4` workers) | `0.46 layers/s` | `3.65×` |
| **`THP=madvise`, `4 GiB` `/dev/shm` (`8` workers)** | **`0.74 layers/s`** | **`5.85×` parallel compile scaling** across all 8 `UR-CP100` harts |

---

## 7. Phase 5 — Mixed ML Engineering Contention Storm & 4-Zone Zero-Convoy Proof

To validate real-world workstation behavior under simultaneous saturation, we executed a 4-workload storm for `30 s` per pass driven from the external x86_64 `MuleBox` load generator (`PyArrow` latency quantiles + `1 Hz` Blackhole/NVMe/IRQ telemetry):
1. **Interactive ONNX Runtime FP32 HTTP Serving** (`batch=4`, `concurrency=2` from remote load generator).
2. **Continuous 1GbE Checkpoint Ingest Sink** (`TCP :19090` streaming `~100 MB/s` into Titan).
3. **Tenstorrent Blackhole `p150a` PCIe DMA Soak (`bh_soak`)** (continuous `8 MiB` verified host↔device DMA transfers).
4. **Background QEMU `x86_64` Docker `.hef` Compile** (4-worker container executing emulated x86_64 compilation blocks).

### 7.1 Five-Pass Iterative Diagnosis & Zero-Convoy Breakthrough (`Pass A` – `Pass E`)

| Storm Pass (30s; Pass A = 15s uncontended) | Inference RPS (`seq/s`) | E2E `p50` | E2E `p95` | E2E `p99` | E2E `max` | E2E `stddev` | Checkpoint Ingest | Blackhole DMA (`errs`) | QEMU `.hef` Blocks | `eth0` IRQ 44 (`c0 / c7`) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| **Pass A:** Uncontended Baseline (8-thr ORT) | `40.47` (`161.9`) | `44.06 ms` | `75.96 ms` | `103.45 ms` | `160.25 ms` | `12.43 ms` | — | — | — | — |
| **Pass B:** Untuned Storm (all default, `IRQ=0`) | `8.82` (`35.3`) | `192.76 ms` | `463.70 ms` | `548.38 ms` | `637.74 ms` | `110.74 ms` | `106.1 MB/s` | `173` (`1,384 MB`, `0`) | `81` | `155,469 / 0` |
| **Pass C:** Unpinned `nice -5` 8-thr ORT | `10.22` (`40.9`) | `162.03 ms` | `397.43 ms` | `607.97 ms` | `953.82 ms` | `109.65 ms` | **`0.2 MB/s` *(starved!)*** | `172` (`1,376 MB`, `0`) | `83` | `0 / 2,755` |
| **Pass D:** 2-Cluster (`0-3` ORT+BH, `4-6` QEMU, `7` NIC) | `9.60` (`38.4`) | `224.01 ms` | `339.13 ms` | `420.83 ms` | `532.11 ms` | `77.84 ms` | `97.4 MB/s` | `174` (`1,392 MB`, `0`) | `63` | `0 / 646,241` |
| **Pass E: 4-Zone Zero-Convoy [Winner]** (`0`=NVMe+BH, `1-3`=ORT 3-thr+`jemalloc`+`GOMP_SPINCOUNT=0`, `4-6`=QEMU, `7`=NIC+Ingest) | **`17.03` (`68.1`)** | **`112.05 ms`** | **`142.07 ms`** | **`194.79 ms`** | **`356.00 ms`** | **`21.03 ms`** | **`99.4 MB/s`** | **`174` (`1,392 MB`, `0`)** | **`63`** | **`0 / 658,924`** |
| **Pass E vs. Pass B (Untuned Storm) Delta** | **`+93.1%` (`1.93×`)** | **`-41.9%`** | **`-69.4%`** | **`-64.5%`** | **`-44.1%`** | **`-81.0%`** | **`99.4 MB/s` sustained** | **`0` err, `0` AER** | **Zero starve** | **`100%` Cluster-1** |

### 7.2 Root-Cause Postmortem #6 — Why Naive `nice -5` Starved I/O & Why 5-on-4 Caused Eigen Barrier Convoys
1. **Why Pass C Failed:** Elevating an unpinned 8-thread ORT process to `nice -5` let Eigen workers preempt the TCP checkpoint-ingest process across all 8 harts, collapsing ingest from `106.1 MB/s → 0.2 MB/s` while still suffering `607.97 ms` p99 spikes from QEMU TCG preemption.
2. **Why Pass D Hit `224 ms` Median:** Putting 4-thread ORT and `bh_soak` together on Cluster 0 (`CPUs 0–3`) created **5 runnable threads on 4 physical harts** (`bh_soak` consumed 94% of one core), triggering classic OpenMP/Eigen barrier-convoy stalls whenever a barrier thread waited on the descheduled 5th thread.
3. **Why Pass E Won Decisively (`+93.1%` RPS, `-64.5%` p99, `-81.0%` jitter):** Splitting Cluster 0 into **Zone 0 (`CPU 0` = NVMe MSI + Blackhole DMA control)** and **Zone 1 (`CPUs 1–3` = 3 dedicated zero-IRQ harts for 3-thread ORT via `babbage-serve`)** guaranteed **1:1 physical-hart-to-Eigen-thread mapping** with zero interrupt preemption, while **Zone 2 (`CPUs 4–6` = QEMU `.hef`)** and **Zone 3 (`CPU 7` = `eth0` IRQ 44 + 1GbE ingest)** sustained `63` emulated compile blocks and `99.4 MB/s` wire-rate ingest simultaneously!

### 7.3 1 Hz Hardware Thermal, Voltage & Bus Health Telemetry (Pass E Storm)

| Hardware Telemetry Channel (`32` Samples @ 1 Hz) | Start / Min | Peak (Full 4-Workload Storm) | Assessment |
| :--- | ---: | ---: | :--- |
| Tenstorrent Blackhole `p150a` ASIC Temp | `41.88 °C` | **`47.39 °C`** | `+5.51 °C` rise under active DMA soak; massive thermal headroom |
| Blackhole `p150a` Board Power (`power_policy=Y`) | `17.0 W` | **`29.0 W`** | Drops cleanly to `16–17 W` post-run; `713–717 mV` Vcore (`1,558–1,568 RPM`) |
| Onboard `WD_BLACK SN850X` (`PS0` locked) | `29.85 °C` | **`30.85 °C`** | `+1.00 °C` rise under concurrent ingest + OS + Docker I/O |
| PCIe Gen4 ×16 AER (`UESta` / `CESta`) | `0` | **`0`** | Zero correctable or uncorrectable PCIe errors across entire campaign |
| `eth0` PLIC IRQ 44 (`CPU 0` vs. `CPU 7`) | `0` on `CPU 0` | **`658,924` on `CPU 7`** | **100.0% Cluster-1 isolation verified** (`max load1m = 6.00`) |

---

## 8. Phase 6 — Edition Compilation, Idempotency & Cold-Reboot Proof

All empirically proven optimizations were compiled into [`src/deeptune/babbagebox-titan-blackhole.sh`](../../../../../src/deeptune/babbagebox-titan-blackhole.sh) and validated end-to-end on bare metal:

1. **Pass-1 & Pass-2 Strict Idempotency:** Executing `sudo brakerrak --role babbagebox --tune blackhole --hostname <HOSTNAME> --subnet <LAN_SUBNET>` converged cleanly in **`32 s`** on Pass 1 (statelessly transitioning off `BrakerBox` while preserving the full C/C++/Rust/DKMS build toolchain), and achieved **`57 [SKIP]` markers** on Pass 2 (**`14/14 [SKIP]`** inside Stage 5F with zero file mutations).
2. **Cold-Reboot Persistence (`61 s`):** Executing `sudo systemctl reboot` returned SSH-ready in **`61 s`** with:
   * **`0` failed systemd units** and **`7/7` core units `active`** (`babbagebox-titan-hugepages.service`, `dev-hugepages\x2d1G.mount`, `babbagebox-titan-blackhole-tune.service`, `rvdk-thp-tune.service`, `rvdk-titan-net-tune.service`, `docker.service`, `ssh.service`).
   * **Blackhole PCIe & DMA HugePages:** `0000:01:00.0` at `16.0 GT/s ×16`, `MRRS = 4096 B`, `power_policy = Y`, `grace_ms = 30000`; **`4 × 1 GiB` HugePages** allocated (`2 MiB = 0`), mounted at `/dev/hugepages-1G` (`hugetlbfs`, `pagesize=1024M`), `57 GiB` RAM available.
   * **Storage & VM:** `THP = [madvise]`, `ext4` root mounted `rw,noatime,nodiratime,commit=60`, SN850X `APST=00000000`, `PS0=00000000`, `default_ps_max_latency_us=0`, `sched=[none]`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=512`.
   * **Network & Runtime Env:** `eth0` `1024/1024` rings, `rx-usecs=31 / tx-usecs=128`, `IRQ 44 eff=7`, `rps=fe`, `rfs=32768`, `bbr+fq`; login shell exports `GOMP_SPINCOUNT=0`, `OMP_PROC_BIND=UNSET`, `TT_HUGEPAGES_DIR=/dev/hugepages-1G`, `babbage-jemalloc`, and `babbage-serve`.
   * **QEMU `.hef` Container Verification:** `sudo docker run --rm --platform linux/amd64 python:3.12-slim` executed `x86_64` natively via `binfmt_misc` (`flags: POF`) with `/dev/shm = 4.0G`.
   * **Post-Reboot Day-1 ORT (`brakerrak ort --stage day1-post-forge --role babbagebox --tune ai:blackhole`):** **`8/8 [PASS]`** (`ORT-01` 8 harts, `ORT-02` `65,570,152 kB`, `ORT-03` `16.0 GT/s ×4` NVMe, `ORT-03B` `Tenstorrent [1e52:b140] 16.0 GT/s ×16`, `ORT-04` `eth0 UP`, `ORT-05` `41.75 °C` ASIC / `29.55 °C` NVMe / `1,503.6 RPM` fan, `ORT-06` `0` bus errors, `ORT-D1_TENSTORRENT_RUNTIME` `devs=/dev/tenstorrent/0,/dev/tenstorrent/by-id | kmod=loaded | tt-smi=ok`).
3. **Sanitized Golden Image Capture (`brakerrak build-image --live-root`):** After converging hostname `babbagebox-titan` and `rvdk mods/blackhole` (`17/17 [SKIP]` across Stages 5E+5F), captured, sysprepped (`braker` UID 1000, passworded `sudo`, `docker`, empty `/etc/machine-id`, stripped SSH host keys/personal state/CIDRs, enabled `brakerbox-firstboot.service` with `babbagebox` ready MOTD), shrunk in RAM `tmpfs`, verified read-only (`[BRAKERRAK:AUDIT:OK]`), and compressed with `zstd -19` to **`drewvlabs-babbagebox-titan-blackhole-ubuntu-24.04-riscv64.img.zst`** (**`1,195 MiB` / `1.17 GiB`**, `7,792 MiB` / `7.61 GiB` raw GPT UEFI, `15.34%` ratio, `SHA-256: 7a6281ff57e5253d15172205b37ab133f5465b1039b7307ddbe06be27800877a`) staged in `~/brakerrak-releases/`.

---

## 9. Quickstart & Reference Configuration Artifacts

### Quickstart Deployment
```bash
# 1. Provision & tune BabbageBox-Titan:Blackhole (Milk-V Titan + Tenstorrent Blackhole p150a)
sudo brakerrak --role babbagebox --tune blackhole --subnet 192.0.2.0/24

# 2. Verify live edition status & post-reboot Day-1 ORT (8/8 [PASS])
sudo brakerrak deeptune --role babbagebox --tune blackhole status
sudo brakerrak ort --stage day1-post-forge --role babbagebox --tune ai:blackhole

# 3. Run interactive PyTorch/ONNX serving with 4-Zone isolation & jemalloc,
#    concurrently with background QEMU x86_64 .hef Docker compilation:
babbage-serve /opt/babbagebox/ml-venv/bin/python serve_model.py
docker run --rm --platform linux/amd64 --cpuset-cpus=4-6 <hef-compiler-image>
```

### Key Compiled Artifacts (`src/deeptune/babbagebox-titan-blackhole.sh`)
* **`/etc/modprobe.d/95-babbagebox-titan-blackhole.conf` & `/etc/modules-load.d/babbagebox-blackhole.conf`:** `options tenstorrent power_policy=Y idle_power_down_grace_ms=30000 fw_log_level=2`, plus boot-load `tenstorrent`, `tcp_bbr`, `sch_fq`.
* **`/usr/local/sbin/babbagebox-titan-hugepages.sh` + `babbagebox-titan-hugepages.service` + `dev-hugepages\x2d1G.mount`:** Boot-persistent `4 × 1 GiB` contiguous coherent DMA HugePages per Blackhole card mounted at `/dev/hugepages-1G`.
* **`/etc/sysctl.d/96-babbagebox-titan-blackhole.conf`:** `bbr+fq`, `16 MiB` TCP buffers, `tcp_slow_start_after_idle=0`, `vm.nr_hugepages=0`, `vm.max_map_count=1048576`, `128M / 512M` byte-bounded dirty writeback, `vm.vfs_cache_pressure=50`, `vm.min_free_kbytes=262144`, `vm.swappiness=1`, `fs.inotify.max_user_watches=524288`, `fs.file-max=2097152`.
* **`/etc/udev/rules.d/61-babbagebox-titan-blackhole-nvme.rules`:** `scheduler=none`, `rq_affinity=2`, `add_random=0`, `read_ahead_kb=512` (strictly last for Linux 6.12+).
* **`/etc/profile.d/95-babbagebox-blackhole.sh` + `/etc/environment.d/95-babbagebox-blackhole.conf` + `/etc/security/limits.d/95-babbagebox-titan-blackhole.conf` + `/etc/gai.conf`:** `GOMP_SPINCOUNT=0`, `OPENBLAS_VERBOSE=0`, `TT_HUGEPAGES_DIR=/dev/hugepages-1G`, `babbage-jemalloc` & `babbage-serve` helpers, unlimited `memlock`, `nofile=1048576`, and IPv4-first `precedence ::ffff:0:0/96  100`.
* **`/etc/docker/daemon.json` + `/etc/systemd/system/docker.service.d/95-babbagebox-titan-blackhole.conf`:** `default-shm-size: "4G"`, `overlay2`, `10m × 3` log rotation, unlimited `memlock`, and `CPUWeight=50` / `IOWeight=50` yield QoS for QEMU `x86_64` `.hef` compilation.
* **`/etc/systemd/system/babbagebox-titan-blackhole-tune.service`:** Boot-persistent SN850X `APST=0/PS0`, queue alignment (`ra=512K`), `ext4` `noatime,nodiratime,commit=60`, `THP=madvise`, Blackhole `MaxReadReq=4096B`, and `st_gmac` `1024/1024` rings / `rx-usecs=31` / `PLIC IRQ 7` / `RPS=fe`.

---

<div align="center">

𓃰 **[DREW-V LABS](https://github.com/drewv-labs)** // Indie RISC-V Data Systems & Edge AI R&D<br>
`Simplicity in Architecture · Efficiency in Engineering · Purity in Science · Audacity in Art · Life in Logic`

</div>
