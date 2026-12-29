# NeuroTorq — Current State

Last updated: 2026-12-29
Branch: `docs/restructure` (off `main` @ `9a82785`)
Last verified implementation commit: `f934010` (+ uncommitted unified `ride_*.jsonl` persistence & Ride 1/2 fixes)

## Current Objective

Re-test the newly installed `Release` build (with Ride 1 + Ride 2 reliability, nav, telemetry, and prompt fixes) on a live motorcycle ride, then review uncommitted changes on `docs/restructure`.

## Working Baseline

- Pure-Swift iOS `17.0+` app (`com.ankit.neurotorq`) integrating Moonshine `small-streaming-en` (`1T ORT`), `LFM3-1.7B` GGUF (`llama.cpp` `b13721`, Metal/CPU + optional Apple `FoundationModels`), `Phonon 31m` (`ANE fp16Fused`), Honda CB350RS `ENT`, ELM327 OBD2 + CSV logging, Google Routes v2 (`TWO_WHEELER`) + Places API (New), and landscape `LiveConsoleView`.
- P0/P1 efficiency fixes (`0c1de99`) active: `TelemetryDisplayClock` + visibility-gated `NavigationStore` + `GGML_METAL_NO_RESIDENCY=1`.
- Imminent nav-cue interruption & stale-cue suppression (`f934010`) committed (see [`docs/FLOWS.md`](docs/FLOWS.md) §C).
- Unified ride session persistence (uncommitted): `RideSessionLogger` writes append-only `ride_*.jsonl` with `mach_continuous_time()` `mono_ms`, write-through durability, `device_health` (60 s battery/thermal/RAM), `csv_bound` + `_2.csv` reconnect suffixing, CSV-less `RideSummary` support, regex error redaction, 10/min burst cap, and 10 MB file cap.
- Dev tooling (`9a82785`) active: `scripts/setup-llama.sh` (pinned `b13721` SHA-256 verifier) and `scripts/dev.sh` (`check` / `verify` / `release` / `symbols`).

## Latest Verification

- **Build status:** `./scripts/dev.sh verify` succeeded (`59` unique iOS 17+ SF Symbols; `llama.xcframework` `ios-arm64` verified; signed `Release` built & installed cleanly on 2026-12-29).
- **Test status:** **53/53 XCTests passed** in `0.199 s` on physical iPhone 16 (`A18` via `./scripts/dev.sh verify`: `HondaBTUTests` 9, `NavigationTests` 14, `OBD2ManagerTests` 9, `TelemetryAndVoicePolicyTests` 21).
- **Device and configuration:** Physical iPhone 16 (`A18`, iOS `27.3.1`); **signed `Release` build last installed** (`com.ankit.neurotorq`).
- **Live ride evidence (2026-12-29, Ride 1 + Ride 2):** Locked CPU LLM held across both rides (`n_gpu_runtime: 0`, zero `llama_process (-3)`, avg `29.1–29.5 tok/s`, nominal thermal across all samples). Fixes for Ride 1/2 issues are now unit-tested and installed, pending a live re-ride.
- **Relevant benchmark references:** Mock-only power/CPU profiling + post-P0/P1 delta + `S5` leak export in [`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md).

## Active Work

- Uncommitted unified ride logging + Mock Ride CSV + Ride 1/2 fixes (`CallKitSessionController.swift`, `VoiceSessionCoordinator.swift`, `RideVoiceCoordinator.swift`, `TelemetryStore.swift`, `NeuroTorqV1App.swift`, `NavigationEngine.swift`, `NavigationModels.swift`, `NavigationStore.swift`, `DeterministicIntentRouter.swift`, `TelemetryRingBuffer.swift`, `LLMModels.swift`, `LLMSession.swift`, plus earlier `RideSessionLogger.swift` / OBD2 / UI / `project.pbxproj` / tests / `AGENTS.md` edits on `docs/restructure`). Do not commit until instructed.

## Known Issues and Blockers

- **Post-fix live ride needed:** Ride 2 Seg 1 hung `@MainActor` (ENT dead + `.jsonl` stopped `71.9 s` before CSV, no `.ips` report) and Ride 1 left CallKit active for ~4 min alongside error 7 × 8 + `OSStatus 560557684` × 2. Off-MainActor nav audio + `telemetry_rollup`, CallKit `2.0 s` end watchdog / `90.0 s` max call backstop / orphan cleanup, follow-up cap + filler exit, `maxSpeechTimer` ordering, nav-cue external-cancel `endTurn`, and `'!int'` retry are installed — **not yet verified on a real motorcycle ride**.
- **Privacy tradeoff (documented):** `ride_*.jsonl` omits raw `lat`/`lon`, but `nav_cue.text`, `dest_label`, and `voice_turn` transcripts can still reveal location; treat as personal ride data (never commit).
- **Un-rerun mock profiling scenarios:** `S3a`, `S4a`, and `S4b` not re-captured post-P0/P1; `S6` (15–30 min unplugged soak) has not run.
- **Open code warnings / debt:** Swift 6 `lock()`/`unlock()` concurrency-readiness warnings remain in `MoonshineTTSBackend.swift` and `PhononTTSBackend.swift` on `wholemodule` Release builds; session history arrays and CSV tail reads are uncapped/non-streaming (see [`ROADMAP.md`](ROADMAP.md)).
- **Default `voice_mode`:** Still defaults to `.alwaysOnGated` on clean installs (kept per pending `S6` decision).

## Next Actions

1. Run a **long in-helmet motorcycle ride** on the installed `Release` build (with **ENT On-Demand** + **Auto-Record Ride CSV**) covering: locked-screen riding, an off-route/parallel service road near a flyover, rapid ENT `cancel_turn → start_turn`, and a destination containing a POI word like `"Clinic"`.
2. Verify in the exported `.jsonl` (and `.csv` if needed): zero `.jsonl`/CSV tail gap, zero CallKit error 7, zero `'!int'`, accurate `nav_cue.speed_kmh`, deduplicated `honda_event` rows, `llm_n_gpu_runtime: 0` when unloaded, no `"Name Change now."`, singular `"1 minute"`, no mid-word truncation, and no `m→km` / `"NeuroTorq"` hallucinations.
3. File a new report under `docs/ride-reports/` if desired; re-capture post-P0/P1 `S3a`/`S4a`/`S4b` and run `S6` unplugged soak comparing `Always-On` vs `ENT On-Demand`.
4. Tackle remaining backlog items in [`ROADMAP.md`](ROADMAP.md) (partial tank refill, portrait `Ride` nav banner, history caps, MAP smoothing).

## Pending Decisions

- Whether to add a compact active-nav / 10 s alt-route banner to portrait `Ride` (prevents blind `ENT` route acceptance).
- Whether `Always-On Gated` or `ENT On-Demand` should be the default mode (pending `S6` unplugged soak).
- Whether to gate secondary backends (`Apple FM`, `Moonshine TTS`, `Q4_K_M`) and `Developer Lab` behind `#if DEBUG`.
- Whether `GooglePlacesClient` autocomplete should remain hard-restricted to `includedRegionCodes: ["IN"]`.

## Last Session Handoff

Audited Ride 2 vs. Ride 1, implemented Batches 1–3 fixes, fixed the Ride 1 **4-minute stuck CallKit** paths (`2.0 s` end watchdog, `90.0 s` max call backstop, orphan cleanup, `maxSpeechTimer` ordering, adopted-CallKit `endTurn` on external nav-cue cancel, filler exit), and added **ENT-session-scoped follow-up memory** (`maxTurns = 4`, matching `maxFollowUpTurns = 4`, spoken `user`/`assistant` text only, fast-path + LLM completed turns included, cancelled turns excluded): `ConversationTurn` / `ConversationHistoryBuffer` (`LLMModels`), native ChatML turns after cached static prefix (`LlamaLFM3Backend`), `RECENT CONVERSATION:` prefix (`FoundationModelsBackend`), `priorQueries` context inheritance for pronoun follow-ups (`TelemetryRingBuffer`), local `sessionHistory` scoped to `runOnDemandEntTurn` (`RideVoiceCoordinator`), `history_turns` logging in `voice_turn` (`RideSessionLogger`, `LLMSession`), plus updated [`docs/FLOWS.md`](docs/FLOWS.md) §B and regression test in `TelemetryAndVoicePolicyTests`. Verified via `./scripts/dev.sh verify` (**53/53 XCTests passed in `0.199 s`**, 59 SF Symbols OK, signed `Release` installed on `A18`). Unverified: live motorcycle re-ride (especially locked CallKit watchdog/error-7 recovery, ENT follow-up memory + `history_turns` reset after ENT closure, background nav cues, and off-route reroutes).

## Relevant References

- [`AGENTS.md`](AGENTS.md) · [`ARCHITECTURE.md`](ARCHITECTURE.md) · [`DEV.md`](DEV.md) · [`ROADMAP.md`](ROADMAP.md)
- [`docs/FLOWS.md`](docs/FLOWS.md) · [`docs/decisions/`](docs/decisions/README.md)
- [`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md)
- [`docs/ride-reports/2026-12-28-outbound-ride.md`](docs/ride-reports/2026-12-28-outbound-ride.md) · [`docs/ride-reports/2026-12-27-phase2-live-run.md`](docs/ride-reports/2026-12-27-phase2-live-run.md)
