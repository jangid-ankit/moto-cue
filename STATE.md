# NeuroTorq — Current State

Last updated: 2026-12-28
Branch: `docs/restructure` (off `main` @ `9a82785`)
Last verified implementation commit: `9a82785`

## Current Objective

Complete the documentation restructuring into modular, context-efficient docs on `docs/restructure` without modifying app code, then prepare for the next in-helmet live ride audit (transcript + OBD2 CSV).

## Working Baseline

- Pure-Swift iOS `17.0+` app (`com.ankit.neurotorq`) integrating Moonshine `small-streaming-en` (`1T ORT`), `LFM3-1.7B` GGUF (`llama.cpp` `b13721`, Metal/CPU + optional Apple `FoundationModels`), `Phonon 31m` (`ANE fp16Fused`), Honda CB350RS `ENT`, ELM327 OBD2 + CSV logging, Google Routes v2 (`TWO_WHEELER`) + Places API (New), and landscape `LiveConsoleView`.
- P0/P1 efficiency fixes (`0c1de99`) active: `TelemetryDisplayClock` + visibility-gated `NavigationStore` + `GGML_METAL_NO_RESIDENCY=1`.
- Dev tooling (`9a82785`) active: `scripts/setup-llama.sh` (pinned `b13721` SHA-256 verifier) and `scripts/dev.sh` (`check` / `verify` / `release` / `symbols`).

## Latest Verification

- **Build status:** Signed `Release` built cleanly and `./scripts/dev.sh check` passed (`58` unique iOS 17+ SF Symbols; `llama.xcframework` `ios-arm64` verified) at `9a82785`. No app build run for docs-only edits on `docs/restructure`.
- **Test status:** **45/45 XCTests passed** in `0.192 s` on physical iPhone 16 (`9a82785` via `./scripts/dev.sh verify`: `HondaBTUTests` 9, `NavigationTests` 12, `OBD2ManagerTests` 9, `TelemetryAndVoicePolicyTests` 15).
- **Device and configuration:** Physical iPhone 16 (`A18`, iOS `27.3.1`); **signed `Release` build last installed** (`com.ankit.neurotorq`). Note: mock/unit checks only — no new live ride verified since `3661b30`.
- **Relevant benchmark references:** Mock-only power/CPU profiling + post-P0/P1 delta + `S5` leak export in [`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md).

## Active Work

- Uncommitted documentation restructuring on branch `docs/restructure` (do not commit until instructed).
- Awaiting user review of pending ambiguities / product decisions below before starting the next implementation batch.

## Known Issues and Blockers

- **No in-helmet post-fix ride yet:** `3661b30` fixes (Places autocomplete, auto-record CSV, router/prompt patches) and `0c1de99` power fixes have not been audited on a live motorcycle ride.
- **Un-rerun mock profiling scenarios:** `S3a` (`Always-On` unlocked silent), `S4a` (`ENT On-Demand` idle), and `S4b` (CPU `Zero-GPU` 4 turns) were not re-captured post-P0/P1; `S6` (15–30 min unplugged soak) has not run.
- **Open code warnings / debt:** Swift 6 `lock()`/`unlock()` concurrency-readiness warnings remain in `MoonshineTTSBackend.swift` and `PhononTTSBackend.swift` on `wholemodule` Release builds; session history arrays and CSV tail reads are uncapped/non-streaming (see [`ROADMAP.md`](ROADMAP.md)).
- **Missing automated runtime coverage:** No automated tests cover live BLE, CallKit/audio routing, screen-lock transitions, SwiftUI layout, or model downloads.

## Next Actions

1. Review and approve the uncommitted `docs/restructure` changes (resolve pending ambiguities below if desired).
2. Run the next in-helmet motorcycle ride on the installed `Release` build (with **Auto-Record Ride CSV** enabled) and export both `.md` transcript and `.csv` log.
3. Audit the new ride against `docs/ride-reports/2026-12-28-outbound-ride.md`: STT accuracy, Fast-Path coverage, proactive cue timing/double-announcements, polling jitter, and MAP/fuel estimates; add regression XCTests and file a new report under `docs/ride-reports/`.
4. Re-capture post-P0/P1 `S3a`/`S4a`/`S4b` and run `S6` unplugged soak comparing `Always-On` vs `ENT On-Demand` before tuning audio buffer reuse or default mode.
5. Tackle highest-leverage backlog items in [`ROADMAP.md`](ROADMAP.md) (ride `.md` persistence, partial tank refill, portrait `Ride` nav banner, history caps, MAP smoothing).

## Pending Decisions

- Whether to add a compact active-nav / 10 s alt-route banner to portrait `Ride` (prevents blind `ENT` route acceptance).
- Whether `Always-On Gated` or `ENT On-Demand` should be the default mode (pending `S6` unplugged soak).
- Whether to gate secondary backends (`Apple FM`, `Moonshine TTS`, `Q4_K_M`) and `Developer Lab` behind `#if DEBUG`.
- Whether `GooglePlacesClient` autocomplete should remain hard-restricted to `includedRegionCodes: ["IN"]`.

## Last Session Handoff

Completed the modular docs restructuring on branch `docs/restructure` (no source/test/config edits; no commit). Migrated durable knowledge into `AGENTS.md`, `README.md`, `ARCHITECTURE.md`, `DEV.md`, `STATE.md`, `ROADMAP.md`, `docs/FLOWS.md`, 7 retrospective ADRs, the `2026-12-28` power-profiling benchmark, and 2 ride/live-run reports; removed superseded `ui.md` and case-renamed `dev.md`/`state.md`. Unverified: no app build or device test was executed in this docs-only session; `Release` remains installed from `9a82785`.

## Relevant References

- [`AGENTS.md`](AGENTS.md) · [`ARCHITECTURE.md`](ARCHITECTURE.md) · [`DEV.md`](DEV.md) · [`ROADMAP.md`](ROADMAP.md)
- [`docs/FLOWS.md`](docs/FLOWS.md) · [`docs/decisions/`](docs/decisions/README.md)
- [`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md)
- [`docs/ride-reports/2026-12-28-outbound-ride.md`](docs/ride-reports/2026-12-28-outbound-ride.md) · [`docs/ride-reports/2026-12-27-phase2-live-run.md`](docs/ride-reports/2026-12-27-phase2-live-run.md)
