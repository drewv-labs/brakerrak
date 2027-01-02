# BrakerBox-P550:InferBase (SN850X/Eswin20T) Build Tuning, Optimization & Provenance Runbook

Workspace: `[@brakerrak](file:///Users/drew/lab/brakerrak/)`
Target Build Spec: `[@build.md](file:///Users/drew/lab/brakerrak/doc/edition-builds/brakerbox/p550/runs/20270101-inferbase-sn850x-gemini-4-neon-extra/build.md)`
Outputs:
- Tuning & benchmark record: `[@tuning-process.md](file:///Users/drew/lab/brakerrak/doc/edition-builds/brakerbox/p550/runs/20270101-inferbase-sn850x-gemini-4-neon-extra/tuning-process.md)`
- Idempotent tuner script: `[@brakerbox-p550-inferbase.sh](file:///Users/drew/lab/brakerrak/src/deeptune/brakerbox-p550-inferbase.sh)`
- Golden image & artifact bundle: `[@brakerrak](file:///Users/drew/lab/releases/brakerrak/)`

## Objective
Produce a reproducible, benchmark-backed `BrakerBox-P550:InferBase` hybrid Edition build—combining a `BrakerBox` data-brokering base (PostgreSQL `18.7 io_uring`, `NFS-Ganesha`, `CarrierPigeons` / `PigeonCoop` telemetry ingestion) with a `BlaiseBox`-class NPU accelerator (`Hailo-10H` standard, or `Hailo-8` / `Hailo-8L` / onboard NPU within `HailoNPUKit` parity bounds)—tuned for `riscv64` mixed ingestion + inference workloads, capturing both **burst** and **sustained/thermally-stabilized** interference behavior.

## Hardware & Topology Contract
- **Primary Role Target:** `BrakerBox` hybrid edge broker + NPU (`riscv64`; align with active board bring-up—`DevBox-P550` at `10.0.10.103` and/or `Milk-V Titan` `BlakBox-Titan` at `10.0.10.88` as selected by the target manifest).
- **Load / Peer Drivers:** `Pigeoneer` edge daemons, `PigeonCoop` upstream/downstream brokers, and synthetic/replay inference + DB/NFS clients over `10.0.10.0/24` (`BlakBox-Titan`, `DevShlf` nodes, `AdaStak` hosts); record events/sec, FPS/inference throughput, `p50`/`p95`/`p99`/`p999` broker-commit and inference latency, cross-workload contention deltas, drop/backpressure counts, MTU, IRQ affinity, and NIC ring stats.
- **Accelerator & Subgroup Tagging:** Tag every run with `npu_model` (`hailo-10h`, `hailo-8`, `hailo-8l`, or `eswin20t`), `hailort_version`, `hef_model_set`, `pcie_gen_width_map` (NVMe + NPU slot sharing/bifurcation), `aspm_state`, `dma_coherence` (`coherent`/`noncoherent`), `storage_layout` (`blackdrive-nvme`, `bidrive-dual-nvme`, or `blackvault-raid` with `BigRed-WDR48` / `LilBlu-WDB24`), `drive_subgroup` (`sn7100` or `sn750` provenance cohorts, or `sn850x` reference baseline), `hmb_state` (for DRAM-less drives), and `fs_type` / `4kn` XFS alignment.
- **Non-Goals / Guardrails:** Do not invent numbers, do not mask NPU-to-DB/WAL interference, PCIe DMA/CMA contention, or thermal throttling with isolated single-workload burst averages, and keep changes `kebab-case` / `flatcase` / `snake_case` consistent with repo conventions.

## Execution Rules (Strict Phase Gates)
- **No phase skipping.** Advance only after writing a phase checkpoint (`state/phase-{1,2,3}.json` in the run/release dir) with pass/fail criteria and rollback notes.
- **Quiescent baseline first:** Capture pre-run kernel/BSP version, Device Tree / DMA coherence notes, CMA/HugePages (`Sv39` 2MB) pool state, `lspci -tv` lane map, `hailortcli fw-control identify`, `nvme smart-log` + `hmb_size`, thermals, power rail/ASPM state, and `PostgreSQL` / `PigeonCoop` / `sysctl` baselines before mutating anything.

### Phase 1: DeepTune Profile (Burst + Sustained Matrix)
1. Capture quiescent baseline and verify both broker planes (MQTT/PostgreSQL/NFS-Ganesha) and the NPU runtime (`HailoRT` / `.hef` path + `CarrierPigeons` sink).
2. Run **isolated controls first**, then **co-resident hybrid regimes** across mixed ingestion + inference profiles:
   - **Burst regime:** Cold/short-window spike runs measuring peak ingest + FPS, queue/CMA/SLC-cache absorption, and first-frame/commit tail latency.
   - **Sustained / preconditioned regime:** Thermally soaked, multi-checkpoint runs past SLC-cache exhaustion measuring steady-state events/sec and FPS, zero-drop guarantees, `p50`/`p95`/`p99`/`p999` latency under simultaneous WAL/fsync and NPU DMA traffic, and thermal/3.3V power throttling transitions.
3. Iterate `PigeonCoop` batching, PostgreSQL `io_uring` / `O_DIRECT` / checkpoint knobs, `HailoRT` scheduler/stream settings, PCIe ASPM/IRQ/CPU pinning, and `sysctl` VM/socket buffers; keep only changes that improve sustained combined throughput-per-watt without drops, Xruns, CMA faults, or ledger ordering regressions.
4. **Gate 1 Exit:** Reproducible before/after delta table (isolated vs. hybrid) + pinned candidate config + rollback commands.

### Phase 2: RaceCar Bloat & Image Tune (Locked Behind Phase 1)
1. Trim unused services, debug/build bloat, redundant SDK samples, and stale logs on the tuned rootfs.
2. Preserve **only** the minimal broker, `HailoRT` runtime, forensic hooks, and `CarrierPigeons` self-telemetry needed for incident triage.
3. Re-run the Phase 1 **sustained hybrid** verification suite (plus a broker/NPU-driver restart and replay smoke check and a burst sanity check) post-trim to prove zero regression from stripping.
4. **Gate 2 Exit:** Package/service diff, final disk footprint, and post-trim parity confirmation.

### Phase 3: Documentation, Tuner Script & Golden Image (Locked Behind Phase 2)
1. Populate `[@tuning-process.md](file:///Users/drew/lab/brakerrak/doc/edition-builds/brakerbox/p550/runs/20270101-inferbase-sn850x-gemini-4-neon-extra/tuning-process.md)` with:
   - Exact hardware/kernel/BSP/`HailoRT`/`CarrierPigeons` provenance, slot/CMA/HMB config, and subgroup tags
   - Isolated vs. hybrid burst and thermally-stabilized methodology, preconditions, interference/throttle/DMA logs, and raw summary metrics
   - Rejected experiments & why (prevents repeating bad turns in future runs)
   - Explicit board-to-`BrakerBox-P550:InferBase` portability caveats (`riscv64` DMA coherence, `sn7100` vs. `sn750` upsets under co-resident NPU load, `Hailo-10H` vs. `Hailo-8`/`8L` contention boundaries)
2. Write `[@brakerbox-p550-inferbase.sh](file:///Users/drew/lab/brakerrak/src/deeptune/brakerbox-p550-inferbase-sn850x.sh)` supporting `sudo brakerrak --role brakerbox --tune inferbase` (idempotent, `--dry-run` / `--verify`, explicit rollback/restore, zero hardcoded lab secrets).
3. Emit a `provenance.json` manifest (SHA-256 checksums, `run_id`, generator model `gemini-4-neon-extra`, phase gates, broker/NPU/storage/kernel tags) alongside the Golden Image in `[@brakerrak](file:///Users/drew/lab/releases/brakerrak/)`.
4. **Gate 3 Exit:** Verify script syntax/dry-run, broker & NPU service validation, checksum manifest integrity, and doc/script parameter alignment.
