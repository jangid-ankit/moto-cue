# moto-cue — Agent Instructions

Pure-Swift iOS (`17.0+`, physical iPhone required) motorcycle voice assistant:
- **Voice:** `MoonshineVoice` (`small-streaming-en`, `1T ORT`) + `LFM3-1.7B` GGUF (`llama.cpp` `b13721`, Metal/CPU; optional Apple `FoundationModels`) + `FluidAudio` `Phonon 31m` (`ANE fp16Fused`).
- **Bike BLE:** Honda CB350RS `ENT` switch (`HondaBTUManager`) + ELM327 OBD2 polling/CSV (`OBD2Manager`, `OBD2RideLogger`).
- **Nav:** Google Routes v2 (`TWO_WHEELER`) + Places (New) direct REST + landscape cluster (`LiveConsoleView`).

## Startup & Context Discipline

Read only `AGENTS.md` and [`STATE.md`](STATE.md) at session start (`git status -s` only if editing/committing). Load other docs on demand, reading only relevant sections:

| Task | Load |
|---|---|
| General / architecture | [`ARCHITECTURE.md`](ARCHITECTURE.md) (+ relevant ADR in `docs/decisions/`) |
| Voice pipeline | [`ARCHITECTURE.md`](ARCHITECTURE.md) + [`docs/FLOWS.md`](docs/FLOWS.md) + ADRs [`002`](docs/decisions/002-ephemeral-context.md)/[`003`](docs/decisions/003-background-compute.md)/[`004`](docs/decisions/004-audio-ownership.md) |
| ENT / nav / background | [`docs/FLOWS.md`](docs/FLOWS.md) §A / §B–§C + [ADR-008](docs/decisions/008-navigation-cue-interruption.md) / §D + [ADR-003](docs/decisions/003-background-compute.md) |
| Telemetry / fuel | [`ARCHITECTURE.md`](ARCHITECTURE.md) + [ADR-005](docs/decisions/005-telemetry-isolation.md) / [ADR-006](docs/decisions/006-fuel-estimation.md) |
| UI-only | Target files under `MotoCue/UI/` |
| Build / signing / profiling | [`DEV.md`](DEV.md) / [`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md) |
| Rides / backlog | Relevant `docs/ride-reports/` file / [`ROADMAP.md`](ROADMAP.md) |

**Doc ownership** (link, never duplicate): source code `MotoCue/` (behavior) · `STATE.md` (status/handoff, ≤120 lines) · `AGENTS.md` (rules) · `ARCHITECTURE.md` (boundaries/threading) · `DEV.md` (setup/commands/REST limits) · `docs/FLOWS.md` (state machines) · `docs/decisions/` (accepted ADRs, immutable—supersede instead) · `docs/benchmarks/` · `docs/ride-reports/` · `ROADMAP.md` (backlog).

## Critical Invariants

1. **Static `systemPrompt`, ephemeral `turnContext`:** Never inject live data into `LLMConfig.systemPrompt`; use `BikePromptFormatter.buildEphemeralTurnContext` ([ADR-002](docs/decisions/002-ephemeral-context.md)). ENT-scoped follow-up history (`ConversationHistoryBuffer`, `maxTurns=4`) stores spoken text only.
2. **Background Metal safety:** Never run `LlamaLFM3Backend` with `n_gpu > 0` while backgrounded/locked; quiesce via `unload()` + `llama_synchronize`. Follow `RideVoicePolicy` ([`docs/FLOWS.md`](docs/FLOWS.md) §D, [ADR-003](docs/decisions/003-background-compute.md)).
3. **Shared `BackgroundTaskLease`:** Acquire synchronously on real background/lock (not `.inactive`); hold until `!isLoading && !isSwitchingCompute && pendingRuntimeAction == nil`; check `pendingRuntimeAction` before `prewarm()`.
4. **`GGML_METAL_NO_RESIDENCY=1`:** Keep set before `llama_backend_init()` in `LlamaLFM3Backend.swift` ([ADR-003](docs/decisions/003-background-compute.md)).
5. **Audio ownership & locks:** In `ENT On-Demand`, `VoiceSessionCoordinator` owns `AVAudioSession` (`configureAudioSession: false` to `STTSession`/`TTSSession`). Keep `StreamingAudioPlayer` auto-recovery scoped to `configureAudioSession == true`, and never call `engine.inputNode.removeTap(onBus: 0)` while holding `self.lock` ([ADR-004](docs/decisions/004-audio-ownership.md)).
6. **Nav TTS ownership:** Guard `speakProactiveNavigationCue` with `activeNavCueToken` ([`docs/FLOWS.md`](docs/FLOWS.md) §C, [ADR-008](docs/decisions/008-navigation-cue-interruption.md)).
7. **SwiftUI isolation:** Keep 5 Hz telemetry (`TelemetryDisplayClock`), `MicMeterState`, and visibility-gated nav updates off root `@Published` graphs ([ADR-005](docs/decisions/005-telemetry-isolation.md)).
8. **Moonshine ORT:** Keep `MOONSHINE_ORT_SINGLE_THREAD=1` in `STTSession.swift`.
9. **Keychain & CB restoration IDs:** Never rename `MotoCue.HondaBTU`, `MotoCue.HondaBTU.central`, or `MotoCue.OBD2.central`. Cold launch stays `Off` unless CB state restoration wakes the app.
10. **Google REST & location:** Send `X-Ios-Bundle-Identifier` + `languageCode: "en-IN"` (Places autocomplete defaults `includedRegionCodes: ["IN"]`). Guard `startUpdatingLocation()` by auth status. Never mix `NARROW_ROAD_INFO_ON_POLYLINE`+`TWO_WHEELER` or `optimizeWaypointOrder`+`FLYOVER_INFO_ON_POLYLINE`; omit `computeAlternativeRoutes` with intermediates; handle omitted proto3 `0` indices; keep `travelMode: "DRIVE"` in `searchAlongRouteParameters` ([`DEV.md`](DEV.md)).
11. **Secrets & ride data:** Never commit `Config/Local.xcconfig`, API keys, `Frameworks/`, or raw `.csv`/`.jsonl`/location traces.

## Workflow & Closing

- Put testable logic in pure Swift types; add XCTests inside existing `MotoCueTests/*.swift` (no `xcodegen`, avoid unnecessary new files / `project.pbxproj` edits).
- **UI-only:** `./scripts/dev.sh check` (`generic/platform=iOS`; no simulator builds—`llama.xcframework` has no simulator slice).
- **Fast logic iteration:** `./scripts/dev.sh unit [Suite[/test]]` (pure-Swift XCTests natively on macOS, no phone needed).
- **Logic/BLE/routing/policy:** `./scripts/dev.sh verify` (symbols + `llama` verify + macOS XCTests + single signed **Release** install). Run `./scripts/dev.sh test --reinstall-release` on unlocked physical iPhone when testing iOS-only hardware/Keychain/BLE/CallKit behavior.
- **Docs-only:** check links, line budgets, and `git diff` (skip builds).
- **Auto-Record CSV:** ignores Mock OBD2 and stops on OBD2 disconnect (not nav end).
- Never invent results; do not commit/push unless asked.
- **Close:** run matching verification, replace handoff + update verified state/build (`Debug` vs `Release`) in [`STATE.md`](STATE.md), update owning docs only if contracts changed, and record unverified/blocked items.
