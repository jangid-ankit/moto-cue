# NeuroTorq — Current State

Last updated: 2026-12-29
Branch: `docs/restructure` (off `main` @ `9a82785`)
Last verified implementation commit: `9a82785` (+ uncommitted imminent nav-cue interruption & stale suppression)

## Current Objective

Verify imminent maneuver/hazard nav-cue interruption & stale-cue suppression on a live motorcycle ride (alongside existing post-`3661b30` and post-`0c1de99` fixes), and finish reviewing uncommitted changes on `docs/restructure`.

## Working Baseline

- Pure-Swift iOS `17.0+` app (`com.ankit.neurotorq`) integrating Moonshine `small-streaming-en` (`1T ORT`), `LFM3-1.7B` GGUF (`llama.cpp` `b13721`, Metal/CPU + optional Apple `FoundationModels`), `Phonon 31m` (`ANE fp16Fused`), Honda CB350RS `ENT`, ELM327 OBD2 + CSV logging, Google Routes v2 (`TWO_WHEELER`) + Places API (New), and landscape `LiveConsoleView`.
- P0/P1 efficiency fixes (`0c1de99`) active: `TelemetryDisplayClock` + visibility-gated `NavigationStore` + `GGML_METAL_NO_RESIDENCY=1`.
- Imminent nav-cue interruption & stale-cue suppression (uncommitted): `NavigationCueFreshness`, `NavigationSpeechPolicy.decision`, `activeRouteID`/target geometry metadata, `LLMSession.cancelEpoch`, and ownership-transferred session/mic cleanup in `RideVoiceCoordinator` (see [`docs/FLOWS.md`](docs/FLOWS.md) §C).
- Dev tooling (`9a82785`) active: `scripts/setup-llama.sh` (pinned `b13721` SHA-256 verifier) and `scripts/dev.sh` (`check` / `verify` / `release` / `symbols`).

## Latest Verification

- **Build status:** `./scripts/dev.sh verify` succeeded (`58` unique iOS 17+ SF Symbols; `llama.xcframework` `ios-arm64` verified; signed `Release` built & installed cleanly on 2026-12-29).
- **Test status:** **46/46 XCTests passed** in `0.229 s` on physical iPhone 16 (`A18` via `./scripts/dev.sh verify`: `HondaBTUTests` 9, `NavigationTests` 13, `OBD2ManagerTests` 9, `TelemetryAndVoicePolicyTests` 15).
- **Device and configuration:** Physical iPhone 16 (`A18`, iOS `27.3.1`); **signed `Release` build last installed** (`com.ankit.neurotorq`). Note: mock/unit checks only — live audio interruption on helmet BT / CallKit HFP is not yet ride-verified.
- **Relevant benchmark references:** Mock-only power/CPU profiling + post-P0/P1 delta + `S5` leak export in [`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md).

## Active Work

- Uncommitted imminent nav-cue interruption & stale-cue suppression edits (`NavigationModels.swift`, `NavigationEngine.swift`, `NavigationStore.swift`, `LLMSession.swift`, `RideVoiceCoordinator.swift`, `NavigationTests.swift`, `docs/FLOWS.md`) plus prior uncommitted `AGENTS.md` edit on `docs/restructure` (do not commit until instructed).

## Known Issues and Blockers

- **Unverified live runtime behavior:** Imminent nav-cue interruption over active LLM/TTS in both `Always-On Gated` and `ENT On-Demand` (CallKit HFP & Direct Docked) has unit-test coverage for policy/freshness/geometry only — not yet verified on a live helmet ride.
- **No in-helmet post-fix ride yet:** `3661b30` fixes (Places autocomplete, auto-record CSV, router/prompt patches), `0c1de99` power fixes, and the new nav-cue interruption logic have not been audited on a live motorcycle ride.
- **Un-rerun mock profiling scenarios:** `S3a` (`Always-On` unlocked silent), `S4a` (`ENT On-Demand` idle), and `S4b` (CPU `Zero-GPU` 4 turns) were not re-captured post-P0/P1; `S6` (15–30 min unplugged soak) has not run.
- **Open code warnings / debt:** Swift 6 `lock()`/`unlock()` concurrency-readiness warnings remain in `MoonshineTTSBackend.swift` and `PhononTTSBackend.swift` on `wholemodule` Release builds; session history arrays and CSV tail reads are uncapped/non-streaming (see [`ROADMAP.md`](ROADMAP.md)).
- **Missing automated runtime coverage:** No automated tests cover live BLE, CallKit/audio routing, screen-lock transitions, SwiftUI layout, or model downloads.

## Next Actions

1. Desk-test or ride-test imminent nav-cue interruption during an active LLM/TTS reply in both `Always-On Gated` and `ENT On-Demand` (verify clean cancellation, no stuck muted mic, no orphaned CallKit session, and stale suppression on reroute).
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

Implemented imminent maneuver/hazard nav-cue interruption during assistant responses with stale-cue suppression (no commit). Added `canInterruptAssistant` / `speechPriority` / `maxFreshAgeSec` / `passToleranceM` and optional `targetStepIndex` / `targetAlongM` / `routeID` metadata (`NavigationModels.swift`, `NavigationEngine.swift`), `NavigationCueFreshness` + `NavigationSpeechPolicy.decision` + `activeRouteID` rotation & priority sorting (`NavigationStore.swift`), `cancelEpoch` / `cancelledTurnID` teardown guards so cancelled turns cannot clobber `tts.isSpeaking` or mic mute (`LLMSession.swift`), and ownership-safe interruption/preemption with `alwaysOnTurnID`/`onDemandTurnID` tokens (`RideVoiceCoordinator.swift`); updated `docs/FLOWS.md` §C and added `testImminentCueInterruptionAndStaleSuppression` (`NavigationTests.swift`). Verified via `./scripts/dev.sh verify` (46/46 XCTests passed on iPhone 16 in `0.229 s`, 58 SF Symbols OK, signed `Release` installed). Unverified: live audio/CallKit interruption behavior on hardware during an active conversation and live reroute stale suppression.

## Relevant References

- [`AGENTS.md`](AGENTS.md) · [`ARCHITECTURE.md`](ARCHITECTURE.md) · [`DEV.md`](DEV.md) · [`ROADMAP.md`](ROADMAP.md)
- [`docs/FLOWS.md`](docs/FLOWS.md) · [`docs/decisions/`](docs/decisions/README.md)
- [`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md)
- [`docs/ride-reports/2026-12-28-outbound-ride.md`](docs/ride-reports/2026-12-28-outbound-ride.md) · [`docs/ride-reports/2026-12-27-phase2-live-run.md`](docs/ride-reports/2026-12-27-phase2-live-run.md)
