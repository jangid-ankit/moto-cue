# moto-cue — Architecture

Component boundaries, ownership, data flow, and concurrency. State machines: [`docs/FLOWS.md`](docs/FLOWS.md). Rationale: [`docs/decisions/`](docs/decisions/README.md). Source code under `MotoCue/` is authoritative.

## 1. Lifecycle & Ownership

- **`AppDelegate`:** CoreBluetooth restoration (`launchOptions[.bluetoothCentrals]` → `HondaBTUManager.shared.restoreIfEnabled`, `OBD2Manager.shared.restoreIfEnabled`) + `OrientationLock` (portrait tabs vs landscape `LiveConsoleView`).
- **`AppContainer` (`@MainActor`):** Single composition root owning `STTSession`, `LLMSession`, `TTSSession`, `HondaBTUStore`, `TelemetryStore`, `NavigationStore` (holds `telemetry` ref for ECU speed & auto-record), `SpotifyStore` (Web API REST + PKCE, Keychain `MotoCue.Spotify`), `RideVoiceCoordinator`, and `RideSessionLogger`.
- **Selective load & launch guard:** `StackLoadPlan` skips reloading matched STT/LLM/TTS components (`model`, `singleThreadORT`, `nGpuLayers`, `cpuThreads`, `phononMimiMode`). Auto-load is gated on `scenePhase == .active` so CB wakes never load AI models.

## 2. Voice Pipeline

`RideVoiceCoordinator` wires Honda `ENT`, lifecycle events, nav cues, and turns across `alwaysOnGated` and `entOnDemand`:

| Component | Responsibility | Execution / Key Rules |
|---|---|---|
| `STTSession` | `MoonshineVoice` (`small-streaming-en`), RMS gate (`400 ms` pre-roll, `1.2 s` holdover, `+6 dB` engine boost), dynamic keyterms, `MicMeterState` | `@MainActor` + `com.ankit.motocue.stt.audio` + `MOONSHINE_ORT_SINGLE_THREAD=1` |
| `LLMSession` | Transcript routing (`handlePipelineTranscript`), prefix caching, `BackgroundTaskLease`, coalesced runtime switches, `GGUFDownloader` | `@MainActor`; `LlamaLFM3Backend` runs on `com.ankit.motocue.llm.llama` |
| `LLMGenerating` | `LlamaLFM3Backend` (`llama.cpp` `b13721`, Metal `99` / CPU `0`, `Q4_0`/`Q4_K_M`, `ThinkStreamFilter`, `GGML_METAL_NO_RESIDENCY=1`) + optional `FoundationModelsBackend` | Static `systemPrompt` ([ADR-002](docs/decisions/002-ephemeral-context.md)); ENT-scoped follow-up history (`maxTurns=4`) |
| `TTSSession` | `PhononTTSBackend` (`FluidAudio` `Phonon 31m`, `ANE fp16Fused`, default) + optional `MoonshineTTSBackend` | Streams `TTSLiveStream` into `StreamingAudioPlayer` |
| `StreamingAudioPlayer` | Single duplex `AVAudioEngine` (mic tap + playback) | `com.ankit.motocue.audiohub` + `NSRecursiveLock`; recovery scoped to `configureAudioSession == true` ([ADR-004](docs/decisions/004-audio-ownership.md)) |
| `VoiceSessionCoordinator` + `CallKitSessionController` | `entOnDemand` `AVAudioSession` owner (`Automatic`, `CallKit HFP`, `Direct` + A2DP TTS); single pipeline per turn; `2.0 s` end watchdog, `90.0 s` max call backstop, error-7/`'!int'`/`XPC 4097/4099` retry | Zero idle mic drain ([ADR-004](docs/decisions/004-audio-ownership.md)) |

Intent routing order, ephemeral `turnContext`, and follow-up memory live in [`docs/FLOWS.md`](docs/FLOWS.md) §B.

## 3. BLE, Telemetry & Fuel

- **Honda CB350RS BTU:** `HondaBTUManager` (`MotoCue.HondaBTU.central`, `HondaCrypto` RSA-1024 + AES-ECB, Keychain `MotoCue.HondaBTU`, `HondaButton`/`HondaButtonTracker` auto-registering `ENT=4`, `Up=1`, `Down=2`, `Back=3`; `1/2/3` optional w/ `1.5 s` timeout, debounced once per tap, `honda.allowTap` default `true`). `HondaBTUStore` (`@MainActor`) bridges snapshots/`onShortEntTap`/`onButtonTap`/`onStateTransition` plus parked diagnostics probe/trace helpers (`BikeDiagnosticsSheet`). `simulateEntShortTap()` bypasses `allowTap`.
- **ELM327 OBD2:** `OBD2Manager` (`MotoCue.OBD2.central`, serial queue `MotoCue.OBD2.serial`) drives `ELM327Session`. Disconnect auto-stops `OBD2RideLogger` CSV.
- **CSV logging:** `OBD2RideLogger` (`MotoCue.OBD2.csvIO`) computes fuel (`OBDFuelEstimator`), integrates distance/fuel (`maxIntegrationDtMs = 10 s`), buffers up to 500 rows until write succeeds, emits 60 s rollups (incl. avg/max throttle, logged directly to `RideSessionLogger`, bypassing `@MainActor`), and suffixes collisions `_1`, `_2`, … (reconnect segments with `fileStemOverride` start at `_2.csv`).
- **Live store, profiles & fuel:** `TelemetryStore` (`@MainActor`) handles Mock Ride (`~5 Hz`, ignored by `Auto-Record Ride CSV`), `TelemetryRingBuffer` (1,500 samples), `TripStatsAccumulator`, `RideTelemetryAccumulator` (decoupled from CSV; survives brief BLE auto-reconnects), `TelemetryDisplayClock`, and `BikeProfile`/`BikeProfileCatalog`/`BikeRangeEvaluator` (default `.cb350rs`, backing `OBDFuelEstimator`, `ConsoleClusterMath`, and `BikeProfileEditorSheet`). `OBDFuelEstimator` supports `ols` (default) and `speed-density`; conservative range excludes reserve (`2.0 L` of `15.0 L`) × `0.85` ([ADR-006](docs/decisions/006-fuel-estimation.md)).

## 4. Navigation & POIs

- **`NavigationStore` (`@MainActor`):** `CLLocationManager`, `routeGeneration` guard, `10-min` POI cache, optional `12-min` moving traffic refresh (default `false`; uses non-`@Published` `latestEffectiveSpeedKmh`), `DeferredNavigationCueSlot` (`20 s` TTL), `SimulatedGPSDriver`.
- **`NavigationEngine` (non-`@MainActor`):** dead reckoning (ECU speed), off-route debounce (`65 m` / `8 s`, `30 s` cooldown, `15 s` on-route reset, suppressed post-arrival), `10 s` alternate window, cue scheduling over `RouteGeometry` / `IndexedRoute` / `PolylineDecoder`.
- **REST clients (direct `URLSession`, injectable `dataLoader` for tests):** `GoogleRoutesClient` (Routes v2 `TWO_WHEELER`) + `GooglePlacesClient` (Places New, `en-IN`, `includedRegionCodes: ["IN"]`, `travelMode: "DRIVE"`). Shared key in Keychain `MotoCue.Navigation` (fallback `Config/Local.xcconfig`).
- **`RoutePOIClassifier`:** classifies `aheadOpen`/`aheadClosed`/`passed`, detours, spoken answers, and prompt blocks. Cue arbitration: [`docs/FLOWS.md`](docs/FLOWS.md) §C & [ADR-008](docs/decisions/008-navigation-cue-interruption.md).

## 5. SwiftUI Isolation & Concurrency

- **Isolation ([ADR-005](docs/decisions/005-telemetry-isolation.md)):** `TelemetryDisplayClock` (5 Hz) and `MicMeterState` observed only by leaf views. `NavigationStore` gates `@Published` updates on `isAppActive && (isNavTabVisible || isConsoleNavVisible)`; `currentSnapshot` and `latestEffectiveSpeedKmh` stay fresh off-UI. `AppTheme`/`AppAppearance` handle Light/Dark/System (+ OLED `LiveConsoleView`).
- **Queues & actors:** `RideStorage` (`actor`, `rides_index.json` / `app_state.json`); `MotoCue.OBD2.serial` (`.userInitiated`); `MotoCue.OBD2.csvIO` (`.utility`); `MotoCue.RideLog.io` (`.utility`, write-through NDJSON, `mono_ms`, redaction, 10/min error cap, 10 MB cap); `MotoCue.NavTTS.session` (`.userInitiated`, proactive nav `AVAudioSession`); `com.ankit.motocue.stt.audio`; `com.ankit.motocue.audiohub` (never `removeTap` under `self.lock`); `com.ankit.motocue.llm.llama` (`.userInitiated`, `llama_synchronize` before unload/switch).

## 6. Storage & Dependencies

| Path / Keychain | Contents | Notes |
|---|---|---|
| `Documents/motocue/rides/*.csv` | OBD2 telemetry (`_2.csv` on reconnect) | File sharing ON; never commit |
| `Documents/motocue/rides/*.jsonl` | Unified event logs (`session_start`/`end`, `csv_bound`, `device_health`, `telemetry_rollup`, `voice_turn` w/ `history_turns`, `nav_event`, `nav_cue`, `compute_switch`, `honda_event`, redacted `error`) | Write-through; omits raw `lat`/`lon` but text reveals location—never commit |
| `Documents/motocue/{rides_index,app_state}.json` | Summaries, tank state, last adapter, active/custom bike profiles | `RideStorage` actor |
| `Documents/Models/*.gguf` | Downloaded LFM3 weights | `LiquidAI/LFM3-1.7B-GGUF` |
| Keychain `MotoCue.HondaBTU` / `MotoCue.Navigation` / `MotoCue.Spotify` | Honda pairing / Google API key / Spotify Client ID + OAuth tokens | Separate services; never rename `HondaBTU` |
| `UserDefaults` | `motocue.*` (auto-record, fuel model), `lab.*` (STT/LLM/TTS/auto-load), `ntq.voice.*` (ride-voice prefs), `honda.*`/`obd2.*`, `ui.*` | Non-sensitive; `ntq.voice.*`/`lab.*` retained for upgrade continuity |

**Dependencies:** SwiftPM `MoonshineVoice` (`0.1.6`), `FluidAudio` (`0.18.8`); gitignored `Frameworks/llama.xcframework` (`b13721` via `./scripts/setup-llama.sh`); runtime models `small-streaming-en`, `LFM3-1.7B-GGUF`, `Phonon 31m`; Google Routes v2 + Places (New) REST.
