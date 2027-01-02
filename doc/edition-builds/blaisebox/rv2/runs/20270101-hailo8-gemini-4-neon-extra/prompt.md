# BlaiseBox-RV2:Hailo8 Build Tuning, Optimization & Provenance Runbook

Workspace: `[@brakerrak](file:///Users/drew/lab/brakerrak/)`
Target Build Spec: `[@build.md](file:///Users/drew/lab/brakerrak/doc/edition-builds/blaisebox/rv2/runs/20270101-hailo8-gemini-4-neon-extra/build.md)`
Outputs:
- Tuning & benchmark record: `[@tuning-process.md](file:///Users/drew/lab/brakerrak/doc/edition-builds/blaisebox/rv2/runs/20270101-hailo8-gemini-4-neon-extra/tuning-process.md)`
- Idempotent tuner script: `[@blaisebox-rv2-hailo8.sh](file:///Users/drew/lab/brakerrak/src/deeptune/blaisebox-rv2-hailo8.sh)`
- Golden image & artifact bundle: `[@brakerrak](file:///Users/drew/lab/releases/brakerrak/)`

## Objective
Produce a reproducible, benchmark-backed `BlaiseBox-RV2:Hailo8` edge NPU Edition build anchored on the **Hailo-8** accelerator (26 TOPS INT8, M.2 PCIe Gen3 x4, higher sustained throughput/headroom than `Hailo-8L` within `HailoNPUKit`), tuned for `riscv64` edge inference and `CarrierPigeons` telemetry (`JanskyRoof` / `AdaStak` / `BrakerRak` sidecar workloads), capturing both **burst** and **sustained/thermally-stabilized** inference behavior and emitting clean `riscv-commons` provenance metadata suitable for future deterministic `CarrierPigeons` / `BrakerRak` Pigeon Runner parity checks.

## Hardware & Topology Contract
- **Primary Role Target:** `BlaiseBox` (`riscv64` edge NPU node; align with active board bring-up—`DevBox-RV2` at `10.0.10.102` and/or `Milk-V Titan` `BlakBox-Titan` at `10.0.10.88` as selected by the target manifest).
- **Load / Peer Drivers:** `Pigeoneer` edge daemons, `PigeonCoop` telemetry brokers, and synthetic/replay inference clients over `10.0.10.0/24` (`BlakBox-Titan`, `DevShlf` nodes, `AdaStak` hosts); record FPS, `hw_only` vs. streaming throughput, `p50`/`p95`/`p99`/`p999` inference latency, queue depth, drop/backpressure counts, MTU, IRQ affinity, and PCIe lane/ASPM state.
- **Accelerator & Subgroup Tagging:** Tag every run with `npu_model` (`hailo-8`), `m2_form_factor` (`2280` M-key or `2242`/`2260` as applicable), `pcie_gen_width` (negotiated vs. max), `aspm_state` (`L1`/`disabled` impact on idle draw & latency), `hailort_version`, `hef_model_set`, `host_boot_media` (`sd`/`emmc`/`nvme`), `dma_coherence` (`coherent`/`noncoherent`), and host storage subgroup (`sn7100`, `sn750`, or `sn850x` reference baseline when co-resident).
- **Non-Goals / Guardrails:** Do not invent numbers, do not mask thermal throttling or PCIe DMA stall regressions with cold-burst averages, do not treat `Hailo-8` as a local LLM/VLM runtime (scope to CNN/vision/RF `.hef` workloads within `HailoNPUKit` parity bounds), and keep changes `kebab-case` / `flatcase` / `snake_case` consistent with repo conventions.

## Execution Rules (Strict Phase Gates)
- **No phase skipping.** Advance only after writing a phase checkpoint (`state/phase-{1,2,3}.json` in the run/release dir) with pass/fail criteria and rollback notes.
- **Quiescent baseline first:** Capture pre-run kernel/BSP version, Device Tree / DMA coherence notes, `lspci -vv` link width/speed, `hailortcli fw-control identify`, NPU/board thermals, power rail/ASPM state, and `sysctl` baselines before mutating anything.

### Phase 1: DeepTune Profile (Burst + Sustained Matrix)
1. Capture quiescent baseline and verify PCIe enumeration, `HailoRT` driver/DKMS health, `.hef` load path, and `CarrierPigeons` telemetry sink.
2. Run **both** regimes across mixed edge NPU profiles (single-stream low-latency vision/RF inference, multi-stream concurrent CNNs, and telemetry-coupled `Pigeoneer` batching):
   - **Burst regime:** Cold/short-window spike runs measuring peak FPS, initial scheduler queue absorption, and first-frame latency.
   - **Sustained / preconditioned regime:** Thermally soaked, multi-minute/multi-hour runs past initial thermal rise measuring steady-state FPS, `p50`/`p95`/`p99`/`p999` latency, `CarrierPigeons` drop counts, thermal throttling transitions, and power-per-FPS efficiency.
3. Iterate `HailoRT` scheduler/stream settings, batch/pre-post-processing placement, PCIe ASPM/IRQ pinning, `sysctl` socket/VM knobs, and host CPU governor; keep only changes that improve sustained latency-adjusted FPS or perf-per-watt without Xruns or DMA errors.
4. **Gate 1 Exit:** Reproducible before/after delta table + pinned candidate config + rollback commands.

### Phase 2: RaceCar Bloat & Image Tune (Locked Behind Phase 1)
1. Trim unused services, debug/build bloat, redundant SDK samples, and stale logs on the tuned rootfs.
2. Preserve **only** the minimal `HailoRT` runtime, `.hef` runner, forensic hooks, and `CarrierPigeons` self-telemetry needed for incident triage.
3. Re-run the Phase 1 **sustained** verification suite (plus a driver-reload/service-restart smoke check and a burst sanity check) post-trim to prove zero regression from stripping.
4. **Gate 2 Exit:** Package/service diff, final disk footprint, and post-trim parity confirmation.

### Phase 3: Documentation, Tuner Script & Golden Image (Locked Behind Phase 2)
1. Populate `[@tuning-process.md](file:///Users/drew/lab/brakerrak/doc/edition-builds/blaisebox/rv2/runs/20270101-hailo8-gemini-4-neon-extra/tuning-process.md)` with:
   - Exact hardware/kernel/BSP/`HailoRT`/`CarrierPigeons` provenance, M.2 slot/ASPM config, and subgroup tags
   - Burst vs. thermally-stabilized methodology, preconditions, throttle/DMA logs, and raw summary metrics
   - Rejected experiments & why (prevents repeating bad turns in future runs)
   - Explicit board-to-`BlaiseBox-RV2:Hailo8` portability caveats (Gen3 x4 lane caps vs. `Hailo-8L` x2, `riscv64` DMA coherence, `Hailo-8L` / `Hailo-10H` parity boundaries)
2. Write `[@blaisebox-rv2-hailo8.sh](file:///Users/drew/lab/brakerrak/src/deeptune/blaisebox-rv2-hailo8.sh)` supporting `sudo brakerrak --role blaisebox --tune hailo8` (idempotent, `--dry-run` / `--verify`, explicit rollback/restore, zero hardcoded lab secrets).
3. Emit a `provenance.json` manifest (SHA-256 checksums, `run_id`, generator model `gemini-4-neon-extra`, phase gates, NPU/kernel tags) alongside the Golden Image in `[@brakerrak](file:///Users/drew/lab/releases/brakerrak/)`.
4. **Gate 3 Exit:** Verify script syntax/dry-run, `HailoRT`/service validation, checksum manifest integrity, and doc/script parameter alignment.
