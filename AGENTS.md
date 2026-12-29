# NeuroTorq — Agent Operating Instructions

Pure-Swift iOS (`17.0+`, physical iPhone required) motorcycle riding voice assistant combining:
- On-device 3-chip voice pipeline: `MoonshineVoice` (`small-streaming-en`, CPU `1T ORT`) + `LFM3-1.7B` GGUF (`llama.cpp` `b13721`, Metal or CPU; optional Apple `FoundationModels`) + `FluidAudio` `Phonon 31m` (`ANE fp16Fused`).
- Native CoreBluetooth bike integration: Honda CB350RS handlebar `ENT` switch (`HondaBTUManager`) and ELM327 BLE OBD2 polling/CSV logging (`OBD2Manager`, `OBD2RideLogger`).
- Direct REST two-wheeler navigation & live landscape cluster (`GoogleRoutesClient`, `GooglePlacesClient`, `LiveConsoleView`).

## Mandatory Session Startup

Every coding session **must** read these two files first before loading anything else:
1. `AGENTS.md` (this file)
2. [`STATE.md`](STATE.md)

After reading both:
- Check `git status -s` only if you plan to edit or commit files.
- Do **not** load unrelated documentation by default; load only the docs and Swift source files required for the assigned task.

## Selective Documentation Loading

| Task | Additional context to load |
|---|---|
| General implementation | Relevant sections of [`ARCHITECTURE.md`](ARCHITECTURE.md) |
| Voice pipeline | [`ARCHITECTURE.md`](ARCHITECTURE.md) + [`docs/FLOWS.md`](docs/FLOWS.md) + ADRs [`002`](docs/decisions/002-ephemeral-context.md), [`003`](docs/decisions/003-background-compute.md), [`004`](docs/decisions/004-audio-ownership.md) |
| ENT behavior | [`docs/FLOWS.md`](docs/FLOWS.md) §A |
| Navigation & POIs | [`ARCHITECTURE.md`](ARCHITECTURE.md) + [`docs/FLOWS.md`](docs/FLOWS.md) §B–§C + [ADR-007](docs/decisions/007-navigation-arbitration.md) |
| Background execution / lock | [`docs/FLOWS.md`](docs/FLOWS.md) §D + [ADR-003](docs/decisions/003-background-compute.md) |
| Telemetry & storage | [`ARCHITECTURE.md`](ARCHITECTURE.md) + [ADR-005](docs/decisions/005-telemetry-isolation.md) |
| Fuel estimation | [ADR-006](docs/decisions/006-fuel-estimation.md) + [`ARCHITECTURE.md`](ARCHITECTURE.md) |
| UI-only changes | Relevant SwiftUI source files under `NeuroTorqV1/UI/` only |
| Build, signing & setup | [`DEV.md`](DEV.md) |
| Performance optimization | [`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md) |
| Ride evaluation | Relevant file(s) in `docs/ride-reports/` |
| Feature planning | [`ROADMAP.md`](ROADMAP.md) |
| Architectural change | [`ARCHITECTURE.md`](ARCHITECTURE.md) + relevant ADRs in `docs/decisions/` |

## Documentation Ownership

| Information | Authority |
|---|---|
| Implemented behavior | Source code (`NeuroTorqV1/`) |
| Current status & handoff | [`STATE.md`](STATE.md) |
| Agent operating rules | `AGENTS.md` |
| Component boundaries & threading | [`ARCHITECTURE.md`](ARCHITECTURE.md) |
| Environment, build & secrets | [`DEV.md`](DEV.md) |
| Behavioral state machines | [`docs/FLOWS.md`](docs/FLOWS.md) |
| Engineering rationale | `docs/decisions/` (ADRs) |
| Performance evidence | `docs/benchmarks/` |
| Real-world ride evidence | `docs/ride-reports/` |
| Future work / backlog | [`ROADMAP.md`](ROADMAP.md) |
| Implementation history | Git history |

Never duplicate detailed content across files; link to the owning document with relative Markdown links.

## Critical Engineering Invariants

Do not regress any of these. Follow links for rationale and full state machines:
1. **Static `systemPrompt` & ephemeral `turnContext`:** Never interpolate live telemetry/nav/POI data into `LLMConfig.systemPrompt`; inject dynamically via `BikePromptFormatter.buildEphemeralTurnContext` ([ADR-002](docs/decisions/002-ephemeral-context.md)).
2. **Metal `Error 6` prevention & background compute safety:** Never run `LlamaLFM3Backend` with `n_gpu > 0` while backgrounded/locked; quiesce via `unload()` + `llama_synchronize` before switching or suspending. Always follow `RideVoicePolicy.effectiveGpuLayers` / `backgroundLLMAction` ([`docs/FLOWS.md`](docs/FLOWS.md) §D, [ADR-003](docs/decisions/003-background-compute.md)).
3. **Shared `BackgroundTaskLease` ownership:** Acquire `LLMSession`'s single lease synchronously on real background/lock events (not transient `.inactive`), hold until `isLoading == false && isSwitchingCompute == false && pendingRuntimeAction == nil`, and check `pendingRuntimeAction` before `prewarm()` ([`docs/FLOWS.md`](docs/FLOWS.md) §D).
4. **`GGML_METAL_NO_RESIDENCY=1`:** Keep set before `llama_backend_init()` in `LlamaLFM3Backend.swift` to disable `ggml-metal`'s residency-set CPU timer loop ([ADR-003](docs/decisions/003-background-compute.md)).
5. **Audio session ownership & lock ordering:** In `ENT On-Demand`, `VoiceSessionCoordinator` owns `AVAudioSession` (pass `configureAudioSession: false` to `STTSession`/`TTSSession`). Keep `StreamingAudioPlayer` auto-recovery scoped to `configureAudioSession == true`, and never call `engine.inputNode.removeTap(onBus: 0)` while holding `self.lock` (`NSRecursiveLock`) ([ADR-004](docs/decisions/004-audio-ownership.md)).
6. **Navigation TTS cancellation ownership:** Guard `speakProactiveNavigationCue` with `activeNavCueToken` so preempting voice turns, `stopRideVoice()`, or nav mute never corrupt a new turn's session or mic mute state ([`docs/FLOWS.md`](docs/FLOWS.md) §C, [ADR-007](docs/decisions/007-navigation-arbitration.md)).
7. **SwiftUI high-frequency isolation:** Keep 5 Hz telemetry (`TelemetryDisplayClock`), mic meter (`MicMeterState`), and nav updates off root tab `@Published` graphs; observe them only in leaf views ([ADR-005](docs/decisions/005-telemetry-isolation.md)).
8. **Single-thread Moonshine ORT:** Keep `MOONSHINE_ORT_SINGLE_THREAD=1` in `STTSession.swift` ([ADR-005](docs/decisions/005-telemetry-isolation.md)).
9. **Honda BTU Keychain & restoration IDs:** Never rename `NeuroTorq.HondaBTU`, `NeuroTorq.HondaBTU.central`, or `NeuroTorq.OBD2.central`. Cold launch stays `Off` unless CoreBluetooth state restoration wakes the app.
10. **Google Routes & Places REST constraints:** Always send `X-Ios-Bundle-Identifier` matching `Bundle.main.bundleIdentifier` and `languageCode: "en-IN"`. Guard `CLLocationManager.startUpdatingLocation()` by authorization status. Never combine `NARROW_ROAD_INFO_ON_POLYLINE` with `TWO_WHEELER` or `optimizeWaypointOrder` with `FLYOVER_INFO_ON_POLYLINE`; omit `computeAlternativeRoutes` with intermediates; handle omitted proto3 `0` indices; keep `travelMode: "DRIVE"` in Places `searchAlongRouteParameters` ([`DEV.md`](DEV.md)).
11. **Secrets & personal ride data:** Never commit `Config/Local.xcconfig`, API keys, `Frameworks/`, or raw ride CSVs/location traces.

## Development & Verification Workflow

- Keep new routing, geometry, parsing, policy, and state-machine logic in pure Swift types testable offline. Add regression tests in `NeuroTorqV1Tests/` alongside logic fixes (mock REST via `dataLoader`; use temp dirs for storage tests).
- **UI-only edits:** run `./scripts/dev.sh check` (`setup-llama.sh --verify-only` + iOS 17 SF Symbol audit + `build-for-testing` on `generic/platform=iOS`, no device required).
- **Logic, routing, BLE, or policy edits:** run `./scripts/dev.sh verify` on an unlocked physical iPhone (symbol audit + XCTests + automatic signed **Release** reinstall, because `xcodebuild test` leaves **Debug** installed).
- **Docs-only edits:** validate links/line budgets and inspect `git diff`; do **not** run unnecessary builds or physical-device tests.
- **No `xcodegen`:** avoid creating unnecessary new Swift files unless needed; keep test additions inside existing `NeuroTorqV1Tests/*.swift` files where practical to avoid fragile `project.pbxproj` edits.
- Never manufacture test, profiling, or ride results; mark unverified items explicitly.
- Do not commit or push unless the user asks.

### Key Non-Default Constraints

- **No iOS Simulator builds:** `Frameworks/llama.xcframework` contains no simulator slice (`generic/platform=iOS` for compile checks).
- **India autocomplete default:** `GooglePlacesClient` defaults `languageCode: "en-IN"` and `includedRegionCodes: ["IN"]`.
- **Auto-Record CSV scope:** ignores Mock OBD2 mode and stops on OBD2 disconnect (not navigation end).

## Documentation Maintenance Rules

- Update only the owning doc when underlying facts change; keep `STATE.md` ≤ 120 lines (target 60–100) by replacing stale facts rather than appending history.
- Accepted ADRs are historically stable — supersede decisions with a new ADR rather than rewriting history.
- Store new profiling data in `docs/benchmarks/` and new ride evaluations in `docs/ride-reports/` (no raw CSVs or GPS traces).
- Do not reintroduce exhaustive screen catalogs or commit-history logs into root docs.

## Mandatory Session Closing Protocol

1. Verify changes using the appropriate workflow above (`check`, `verify`, or docs validation).
2. Update [`STATE.md`](STATE.md) with the current verified state and last installed build (`Debug` vs `Release`).
3. Replace the previous session handoff inside [`STATE.md`](STATE.md) (do not stack old summaries).
4. Update [`ARCHITECTURE.md`](ARCHITECTURE.md) only when component boundaries, ownership, or concurrency change.
5. Update [`docs/FLOWS.md`](docs/FLOWS.md) only when one of its four behavioral contracts changes.
6. Update [`DEV.md`](DEV.md) only when setup, dependencies, commands, or invariants change.
7. Create or supersede an ADR in `docs/decisions/` for significant engineering decisions.
8. Update [`ROADMAP.md`](ROADMAP.md) when scope, priorities, or completed items change.
9. Store new profiling or ride-audit evidence in dedicated files under `docs/benchmarks/` or `docs/ride-reports/`.
10. Explicitly record anything that remains unverified or blocked.

## Context Discipline

- Read AGENTS.md and STATE.md at session start.
- Inspect relevant source code first.
- Load additional documentation only when necessary.
- Read individual relevant sections instead of entire documents.
- Never bulk-read ADRs, benchmarks or ride reports by default.
- Do not load historical context for isolated implementation tasks.
- Expand context incrementally when dependencies or uncertainties
  are discovered.
- Treat documentation as an indexed knowledge base available
  on demand.
