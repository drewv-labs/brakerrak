
# BrakerBox-Jupiter2:BlackDrive (SN750) Build Tuning, Optimization & Provenance Runbook

Workspace: `[@brakerrak](file:///Users/drew/lab/brakerrak/)`
Target Build Spec: `[@build.md](file:///Users/drew/lab/brakerrak/doc/edition-builds/brakerbox/jupiter2/runs/20270101-blackdrive-sn750-gemini-4-neon-extra/build.md)`
Outputs:
- Tuning & benchmark record: `[@tuning-process.md](file:///Users/drew/lab/brakerrak/doc/edition-builds/brakerbox/jupiter2/runs/20270101-blackdrive-sn750-gemini-4-neon-extra/tuning-process.md)`
- Idempotent tuner script: `[@brakerbox-jupiter2-blackdrive.sh](file:///Users/drew/lab/brakerrak/src/deeptune/brakerbox-jupiter2-blackdrive.sh)`
- Golden image & artifact bundle: `[@brakerrak](file:///Users/drew/lab/releases/brakerrak/)`

## Objective
Produce a reproducible, benchmark-backed `BrakerBox-Jupiter2:BlackDrive` lightweight edge data-broker Edition build—anchored on a single M.2 NVMe drive (booting from SD/eMMC or directly from NVMe, distinct from `BlackVault` flagship multi-RAID hubs)—tuned for `riscv64` edge/rack telemetry and storage, capturing both **burst** and **sustained/preconditioned** I/O behavior and emitting clean `riscv-commons` provenance metadata suitable for future deterministic `CarrierPigeons` / `BrakerRak` Pigeon Runner parity checks.

## Hardware & Topology Contract
- **Primary Role Target:** `BrakerBox` (`riscv64` lightweight edge data-broker role; align with active board bring-up—`DevBox-Jupiter2` at `10.0.10.106` and/or `Milk-V Titan` `BlakBox-Titan` at `10.0.10.88` as selected by the target manifest).
- **Load / Peer Drivers:** `Pigeoneer` edge daemons, `PigeonCoop` ingestion targets, and synthetic MQTT/telemetry + I/O clients over `10.0.10.0/24` (`BlakBox-Titan`, `DevShlf` nodes, `AdaStak` hosts); record message rate, payload distribution, batching cadence, drop/backpressure counts, MTU, IRQ affinity, and NIC ring stats.
- **Storage & Subgroup Tagging:** Tag every run with `boot_media` (`sd`, `emmc`, or `nvme`), `drive_model` (`sn7100` or `sn750` provenance subgroups, or `sn850x` reference baseline), `pcie_gen_width`, `hmb_state` (for DRAM-less drives), `fs_type` / `4kn` XFS alignment, WAL/ledger placement, and single-NVMe broker mode (`nvme-direct`; note `BlackVault`-only warm-vault `BigRed-WDR48` / cold-archive `LilBlu-WDB24` RAID arrays are out of scope for `BlackDrive` builds).
- **Non-Goals / Guardrails:** Do not invent numbers, do not mask sustained batch/fsync/checkpoint backpressure with burst averages, do not expand `BlackDrive` into multi-drive RAID hub topologies, and keep changes `kebab-case` / `flatcase` / `snake_case` consistent with repo conventions.

## Execution Rules (Strict Phase Gates)
- **No phase skipping.** Advance only after writing a phase checkpoint (`state/phase-{1,2,3}.json` in the run/release dir) with pass/fail criteria and rollback notes.
- **Quiescent baseline first:** Capture pre-run kernel/BSP version, Device Tree / DMA coherence notes, `nvme smart-log`, thermal state, Go runtime/GC settings, and broker / `sysctl` baselines before mutating anything.

### Phase 1: DeepTune Profile (Burst + Sustained Matrix)
1. Capture quiescent baseline and verify single-NVMe M.2 health, boot-media handoff (`sd`/`emmc`/`nvme`), buffered queue health, and edge data-broker commit path.
2. Run **both** regimes across mixed edge telemetry & storage profiles (steady sensor heartbeats, high-fanout burst storms, and long-horizon append/fsync streams):
   - **Burst regime:** Cold/short-window spike runs measuring peak ingest/throughput, queue depth absorption, and initial SLC-cache behavior.
   - **Sustained / preconditioned regime:** Multi-hour / multi-checkpoint runs past SLC-cache exhaustion measuring steady-state events/sec and MB/s, zero-drop guarantees, `p50`/`p95`/`p99`/`p999` end-to-end latency, and NVMe thermal/3.3V power throttling transitions.
3. Iterate batch sizing, worker concurrency, broker buffers, commit/WAL knobs, `sysctl` socket/VM tuning, and IRQ/CPU pinning; keep only changes that improve sustained tail latency or perf-per-watt without dropping packets or corrupting ledger ordering.
4. **Gate 1 Exit:** Reproducible before/after delta table + pinned candidate config + rollback commands.

### Phase 2: RaceCar Bloat & Image Tune (Locked Behind Phase 1)
1. Trim unused services, debug/build bloat, redundant packages, and stale logs on the tuned rootfs.
2. Preserve **only** the minimal `BlackDrive` / `CarrierPigeons` runtime, forensic hooks, and self-telemetry needed for incident triage.
3. Re-run the Phase 1 **sustained** verification suite (plus a broker-restart/replay smoke check and a burst sanity check) post-trim to prove zero regression from stripping.
4. **Gate 2 Exit:** Package/service diff, final disk footprint, and post-trim parity confirmation.

### Phase 3: Documentation, Tuner Script & Golden Image (Locked Behind Phase 2)
1. Populate `[@tuning-process.md](file:///Users/drew/lab/brakerrak/doc/edition-builds/brakerbox/jupiter2/runs/20270101-blackdrive-sn750-gemini-4-neon-extra/tuning-process.md)` with:
   - Exact hardware/kernel/BSP/`CarrierPigeons`-commit provenance, `boot_media`, and subgroup tags
   - Burst vs. sustained methodology, preconditions, backpressure/drop logs, and raw summary metrics
   - Rejected experiments & why (prevents repeating bad turns in future runs)
   - Explicit board-to-`BrakerBox-Jupiter2:BlackDrive` portability caveats (PCIe Gen3 vs. Gen4, HMB vs. DRAM, `sn7100` vs. `sn750` upsets, single-NVMe vs. `BlackVault` RAID boundaries)
2. Write `[@brakerbox-jupiter2-blackdrive.sh](file:///Users/drew/lab/brakerrak/src/deeptune/brakerbox-jupiter2-blackdrive-sn750.sh)` supporting `sudo brakerrak --role brakerbox --tune blackdrive` (idempotent, `--dry-run` / `--verify`, explicit rollback/restore, zero hardcoded lab secrets).
3. Emit a `provenance.json` manifest (SHA-256 checksums, `run_id`, generator model `gemini-4-neon-extra`, phase gates, drive/kernel tags) alongside the Golden Image in `[@brakerrak](file:///Users/drew/lab/releases/brakerrak/)`.
4. **Gate 3 Exit:** Verify script syntax/dry-run, config/service validation, checksum manifest integrity, and doc/script parameter alignment.
