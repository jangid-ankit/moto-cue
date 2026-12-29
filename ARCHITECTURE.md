# NeuroTorq — Architecture

Component boundaries, ownership, data flow, and concurrency rules. For behavioral state machines see [`docs/FLOWS.md`](docs/FLOWS.md). For engineering rationale see [`docs/decisions/`](docs/decisions/README.md). Source code under `NeuroTorqV1/` is authoritative for implementation details.

---

## 1. System Overview

```mermaid
flowchart TB
    App["NeuroTorqV1App / AppDelegate"] --> Container["AppContainer (@MainActor)"]

    subgraph Voice["Voice Pipeline (Voice/)"]
        RVC["RideVoiceCoordinator (@MainActor)"]
        VSC["VoiceSessionCoordinator + CallKitSessionController"]
        STT["STTSession (Moonshine 1T ORT)"]
        LLM["LLMSession (LFM3 / Apple FM)"]
        TTS["TTSSession (Phonon ANE / Moonshine)"]
        Audio["StreamingAudioPlayer (AVAudioEngine)"]
        DL["GGUFDownloader"]
    end

    subgraph Bike["BLE & Telemetry (BLE/, Telemetry/)"]
        HondaMgr["HondaBTUManager (CB Central)"]
        HondaStore["HondaBTUStore (@MainActor)"]
        OBD2Mgr["OBD2Manager + ELM327Session"]
        Logger["OBD2RideLogger (csvIO queue)"]
        TelStore["TelemetryStore (@MainActor) + DisplayClock"]
        Ring["TelemetryRingBuffer + BikePromptFormatter"]
        Router["DeterministicIntentRouter"]
        Storage["RideStorage (actor)"]
    end

    subgraph Nav["Navigation & POIs (Navigation/)"]
        NavStore["NavigationStore (@MainActor)"]
        NavEng["NavigationEngine (non-MainActor)"]
        Geom["RouteGeometry + PolylineDecoder"]
        Routes["GoogleRoutesClient (REST v2)"]
        Places["GooglePlacesClient (Places New)"]
        POIs["RoutePOIClassifier"]
    end

    UI["SwiftUI Views (UI/)"]

    Container --> RVC
    Container --> STT
    Container --> LLM
    Container --> TTS
    Container --> HondaStore
    Container --> TelStore
    Container --> NavStore

    HondaMgr --> HondaStore --> RVC
    OBD2Mgr --> Logger --> Storage
    OBD2Mgr --> TelStore
    TelStore --> Ring --> LLM
    TelStore --> Storage
    TelStore -. "ECU speed" .-> NavStore

    NavStore --> NavEng --> Geom
    NavStore --> Routes
    NavStore --> Places --> POIs
    NavStore -. "cues & snapshots" .-> RVC
    NavStore -. "currentSnapshot / POIs" .-> LLM

    RVC --> VSC
    RVC --> STT
    RVC --> LLM
    RVC --> TTS
    LLM --> Router
    LLM --> DL
    STT --> Audio
    TTS --> Audio

    UI --> Container
    TelStore -. "TelemetryDisplayClock" .-> UI
    STT -. "MicMeterState" .-> UI
```

---

## 2. Application Lifecycle & Dependency Ownership

- **`AppDelegate`** handles CoreBluetooth central state restoration (`didFinishLaunchingWithOptions` forwards `launchOptions[.bluetoothCentrals]` to `HondaBTUManager.shared.restoreIfEnabled` and `OBD2Manager.shared.restoreIfEnabled`) and enforces orientation masks via `OrientationLock` (portrait tabs vs landscape `LiveConsoleView`).
- **`AppContainer` (`@MainActor ObservableObject`)** is the single composition root owning:
  - Voice sessions: `STTSession`, `LLMSession`, `TTSSession`.
  - Hardware/data stores: `HondaBTUStore`, `TelemetryStore`, `NavigationStore` (initialized with `telemetry` reference for ECU speed fusion and auto-recording).
  - Orchestrator: `RideVoiceCoordinator` (receives references to all five sessions/stores above).
- **Selective stack loading:** `AppContainer.stackLoadPlan(forceReload:)` and `RideVoiceCoordinator.loadMissingStack(forRideArm:)` share the pure `StackLoadPlan` policy, avoiding redundant reloads of already-matched STT/LLM/TTS components (comparing model, `singleThreadORT`, runtime `nGpuLayers`, `cpuThreads`, and `phononMimiMode`).
- **Launch auto-load:** Gated on `scenePhase == .active` so background CoreBluetooth wakes never load AI models. `scenePhase` changes are forwarded to `RideVoiceCoordinator.handleScenePhaseChange(_:)` ([`docs/FLOWS.md`](docs/FLOWS.md) §D).

---

## 3. Voice Pipeline Architecture

`RideVoiceCoordinator` wires Honda `ENT` events, lifecycle notifications, navigation cues, and turn execution across two modes (`VoiceEngineMode`): `alwaysOnGated` and `entOnDemand`.

| Component | Responsibility | Execution / Boundary |
|---|---|---|
| `STTSession` | `MoonshineVoice` (`small-streaming-en`) streaming STT, RMS silence gate (`400 ms` pre-roll, `1.2 s` holdover, optional `+6 dB` RPM boost), dynamic nav/destination keyterms, `MicMeterState` leaf telemetry | `@MainActor` coordinator + private `audioQueue` (`com.ankit.neurotorq.stt.audio`) + `MOONSHINE_ORT_SINGLE_THREAD=1` |
| `LLMSession` | Transcript routing (`handlePipelineTranscript`), static-prefix caching, `BackgroundTaskLease`, coalesced GPU/CPU/unload runtime actions, `GGUFDownloader` integration | `@MainActor` coordinator; `LlamaLFM3Backend` runs inference on serial `queue` (`com.ankit.neurotorq.llm.llama`) |
| `LLMGenerating` backends | `LlamaLFM3Backend` (`llama.cpp` `b13721`, Metal GPU `99` or CPU `0`, `Q4_0` / `Q4_K_M`, `ThinkStreamFilter`, `GGML_METAL_NO_RESIDENCY=1`) and optional `FoundationModelsBackend` | Swappable behind protocol; `systemPrompt` stays static ([ADR-002](docs/decisions/002-ephemeral-context.md)) |
| `TTSSession` & backends | `PhononTTSBackend` (`FluidAudio` `Phonon 31m`, ANE `fp16Fused`, default) and optional `MoonshineTTSBackend`; streams audio chunks via `TTSLiveStream` | `@MainActor` session; backend playback streams into shared `StreamingAudioPlayer` |
| `StreamingAudioPlayer` | Single duplex `AVAudioEngine` managing mic input tap + TTS playback; `NSRecursiveLock` + `audioWorkQueue`; interruption/route/reset/format-drift recovery scoped strictly to `configureAudioSession == true` | Owned/shared across STT & TTS; see [ADR-004](docs/decisions/004-audio-ownership.md) |
| `VoiceSessionCoordinator` & `CallKitSessionController` | Owns `AVAudioSession` activation/deactivation for `entOnDemand` turns (`Automatic`, `CallKit HFP`, `Direct` + optional A2DP TTS); resolves pipeline once per turn | Singleton coordinator; ensures zero idle mic drain so A2DP music resumes ([ADR-004](docs/decisions/004-audio-ownership.md)) |

---

## 4. Intent Routing & Ephemeral Context

1. Every completed utterance enters `LLMSession.handlePipelineTranscript(...)` and passes through `DeterministicIntentRouter` (pure, stateless Swift types testable offline).
2. High-frequency utility, navigation, POI, and telemetry/ride queries resolve deterministically in `<1 ms` directly to TTS without waking the LLM.
3. Queries that defer to inference call `BikePromptFormatter.buildEphemeralTurnContext(...)`, injecting only relevant dynamic blocks (`LIVE BIKE STATUS`, `NAVIGATION_JSON`, `POIS_*`, `LAST Xs STATS`, `RECENT SAVED RIDES`) into `turnContext`. The static `systemPrompt` KV + short-conv prefix remains cached ([ADR-002](docs/decisions/002-ephemeral-context.md)).

Exact precedence rules, bypass guards, and error fallbacks live in [`docs/FLOWS.md`](docs/FLOWS.md) §B.

---

## 5. BLE, Telemetry & Fuel Estimation

### Honda CB350RS BTU
- **`HondaBTUManager`** manages CoreBluetooth central scanning/restoration (`NeuroTorq.HondaBTU.central`), RSA-1024 + AES-ECB pairing handshake (`HondaCrypto`), Keychain persistence (`NeuroTorq.HondaBTU`), and gesture decoding (`HondaENT`, gated by `honda.allowTap`, default `true`).
- **`HondaBTUStore` (`@MainActor`)** bridges snapshots, `onShortEntTap`, and `onStateTransition` to UI and `RideVoiceCoordinator`. Simulated taps (`simulateEntShortTap()`) invoke `triggerVoice()` directly, bypassing gesture opt-in.

### ELM327 OBD2 & Telemetry Pipeline
- **`OBD2Manager`** owns CoreBluetooth central (`NeuroTorq.OBD2.central`) and serial command execution on `NeuroTorq.OBD2.serial` (`qos: .userInitiated`), driving `ELM327Session` (init, supported-PID bitmap, fast/slow scheduling, error backoff, ISO-TP multi-frame decoding).
- **Disconnecting OBD2** (`beginDisconnect`) automatically calls `rideLogger.stopRide()`, finalizing any active CSV recording.
- **`OBD2RideLogger`** computes instantaneous fuel estimates (`OBDFuelEstimator`), integrates distance and fuel used (`maxIntegrationDtMs = 10 s`), buffers CSV rows in memory until write succeeds, emits 60 s rollups, and writes atomically on `NeuroTorq.OBD2.csvIO` (`qos: .utility`) with `.completeFileProtectionUntilFirstUserAuthentication`.
- **`TelemetryStore` (`@MainActor`)** wraps `OBD2Manager`, handles **Mock Ride** (`~5 Hz` synthetic samples), enforces `Auto-Record Ride CSV` (ignores Mock mode), maintains `TelemetryRingBuffer` (1,500 samples) + `TripStatsAccumulator` (live additive counters independent of CSV recording), and pushes 5 Hz UI ticks exclusively onto `TelemetryDisplayClock` ([ADR-005](docs/decisions/005-telemetry-isolation.md)).

### Fuel Estimation
- Pure `OBDFuelEstimator` supports two models: **CB350RS OLS** (`ols`, default linear fit on `RPM × MAP_psi`) and **Speed-Density** (`speed-density`, displacement `0.34836 L`, VE `0.8`, AFR `14.7`, fuel density `745 g/L`, clamped STFT).
- `LiveContextSnapshot.estimateConservativeRangeKm(...)` excludes tank reserve (`default 2.0 L` of `15.0 L`) and applies a `0.85` safety factor. Full rationale and open caveats live in [ADR-006](docs/decisions/006-fuel-estimation.md).

---

## 6. Navigation & POI Architecture

- **`NavigationStore` (`@MainActor`)** owns `CLLocationManager` (one-shot GPS warm on `Nav` appearance, continuous tracking only while navigating), route/POI lifecycle (`routeGeneration` cancellation guard), `10-min` POI cache (`poiCacheTTLSec`), optional `12-min` moving traffic refresh (`trafficRefreshIntervalSec`), `DeferredNavigationCueSlot` (`20 s` TTL), and `SimulatedGPSDriver`.
- **`NavigationEngine` (non-`@MainActor`)** performs off-main tracking, dead reckoning (using ECU speed from `TelemetryStore`), off-route debounce, alternate-route expiry (`10 s` ENT window), and cue scheduling over immutable `RouteGeometry` / `IndexedRoute` projections decoded by `PolylineDecoder`.
- **REST Clients:**
  - `GoogleRoutesClient` — direct `URLSession` calls to Routes API v2 (`TWO_WHEELER`, `languageCode: "en-IN"`, `X-Ios-Bundle-Identifier`).
  - `GooglePlacesClient` — direct `URLSession` calls to Places API (New) for Autocomplete (`languageCode: "en-IN"`, `includedRegionCodes: ["IN"]`, session tokens), Place Details, and Search Along Route (`travelMode: "DRIVE"`).
  - Both accept an injected `dataLoader` closure for offline XCTests and store/read the shared API key via `NavigationKeychain` (`NeuroTorq.Navigation`) with `Config/Local.xcconfig` fallback.
- **`RoutePOIClassifier`** classifies POIs (`aheadOpen`, `aheadClosed`, `passed`), computes detours, formats spoken answers, and builds LLM prompt blocks (keeping raw HTTP errors out of TTS).
- Cue arbitration and `RideVoiceCoordinator` ownership rules are specified in [`docs/FLOWS.md`](docs/FLOWS.md) §C and [ADR-007](docs/decisions/007-navigation-arbitration.md).

---

## 7. SwiftUI Observation & Update Isolation

High-frequency state never lives as `@Published` on root tab models:
- **`TelemetryDisplayClock`** absorbs 5 Hz telemetry updates; only leaf views (`GlanceTelemetryStrip`, `OBD2LiveBadge`, `LiveTankStatusView`, `LiveConsoleView` gauges, `BikeDiagnosticsSheet` live sections) observe it.
- **`MicMeterState`** isolates audio-level metering to `MicMeterBarView` / `MicGateThresholdLabel`.
- **`NavigationStore` visibility gating:** `ContentView` calls `setNavTabVisible(_:)` / `setConsoleNavVisible(_:)`; `@Published` nav updates only fire when `isAppActive && (isNavTabVisible || isConsoleNavVisible)`. `currentSnapshot` remains always fresh (non-`@Published`) for voice queries.
- **`AppTheme` & `AppAppearance`** provide Light/Dark/System tokens (including crisp disabled styles) with optional OLED-dark override for `LiveConsoleView`.

Rationale and profiling evidence: [ADR-005](docs/decisions/005-telemetry-isolation.md) and [`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md).

---

## 8. Concurrency, Actor & Queue Boundaries

| Domain | Isolation / Threading | Key Safety Rule |
|---|---|---|
| App/UI stores (`AppContainer`, `RideVoiceCoordinator`, `STTSession`, `LLMSession`, `TTSSession`, `TelemetryStore`, `HondaBTUStore`, `NavigationStore`) | `@MainActor` | UI updates gated behind visibility/active checks |
| Persistence metadata (`RideStorage`) | Swift `actor` | Serializes `rides_index.json` / `app_state.json` and orphan recovery |
| OBD2 BLE & commands (`OBD2Manager`) | `DispatchQueue("NeuroTorq.OBD2.serial", .userInitiated)` | Lock-guarded callbacks; `activeToken` drains queue on disconnect |
| CSV disk IO (`OBD2RideLogger`) | `DispatchQueue("NeuroTorq.OBD2.csvIO", .utility)` | Memory buffer retained until write succeeds (500-row cap); reconnects suffix `_2.csv` |
| Unified event log (`RideSessionLogger`) | `DispatchQueue("NeuroTorq.RideLog.io", .utility)` | Write-through NDJSON (`mach_continuous_time()` `mono_ms`), regex redaction, 10/min error cap, 10 MB file cap |
| STT audio pump (`STTSession`) | `DispatchQueue("com.ankit.neurotorq.stt.audio")` | Flush & stop capture before closing `micStream` |
| Audio duplex hub (`StreamingAudioPlayer`) | `DispatchQueue("com.ankit.neurotorq.audiohub")` + `NSRecursiveLock` | Never call `removeTap(onBus: 0)` while holding `self.lock` |
| LLM inference (`LlamaLFM3Backend`) | `DispatchQueue("com.ankit.neurotorq.llm.llama", .userInitiated)` | `llama_synchronize` + cancel token before unload/CPU switch |
| Navigation math (`NavigationEngine`) | Non-`@MainActor` pure/value-driven tracker | Read `@MainActor`-owned `TelemetryRingBuffer` before crossing |

---

## 9. Storage & Persistence Boundaries

| Store / Path | Contents | Security / Lifecycle |
|---|---|---|
| `Documents/neurotorq/rides/*.csv` | Per-ride OBD2 telemetry CSVs (reconnect segments suffix `_2.csv`, `_3.csv`) | `UIFileSharingEnabled = YES`, `.completeFileProtectionUntilFirstUserAuthentication`; raw CSVs never committed to Git |
| `Documents/neurotorq/rides/*.jsonl` | Unified per-ride event logs (`session_start`/`end`, `csv_bound`, `device_health` 60 s battery/thermal/RAM, `telemetry_rollup`, `voice_turn`, `nav_event`, `nav_cue`, `compute_switch`, `honda_event`, redacted `error`) | Write-through, `.completeUntilFirstUserAuthentication`; omits raw `lat`/`lon`, **but** cue/destination/transcript text may reveal location — never commit to Git |
| `Documents/neurotorq/rides_index.json` | Ride summaries & file paths | Actor-serialized via `RideStorage`; corrupt JSON backed up; orphan CSVs recovered on launch |
| `Documents/neurotorq/app_state.json` | Fuel tank state & last OBD2 adapter | Actor-serialized via `RideStorage`; flushed on refill and backgrounding |
| `Documents/Models/*.gguf` | Downloaded LFM3 GGUF weights | Managed by `GGUFDownloader` (Hugging Face `LiquidAI/LFM3-1.7B-GGUF`) |
| Keychain `NeuroTorq.HondaBTU` | Honda CB350RS pairing credentials | Bound to `$(AppIdentifierPrefix)com.ankit.neurotorq` — never touch/rename |
| Keychain `NeuroTorq.Navigation` | Google API key (Routes + Places) | Separate from Honda pairing; falls back to `Config/Local.xcconfig` |
| `UserDefaults` | Voice/compute prefs, prompt + migration version, `autoRecordRideCSV`, `honda.allowTap`, appearance | Non-sensitive preferences only |

---

## 10. External Dependencies & Services

- **SwiftPM (`Package.resolved`):** `MoonshineVoice` (`0.1.6`), `FluidAudio` (`0.18.8`).
- **Binary xcframework (gitignored):** `Frameworks/llama.xcframework` (`llama.cpp` `b13721`, installed via `./scripts/setup-llama.sh`).
- **Runtime model downloads:** Moonshine `small-streaming-en`, `LiquidAI/LFM3-1.7B-GGUF` (`QAD-Q4_0` / `Q4_K_M`), `FluidAudio` `Phonon 31m`. Core voice + OBD2 work offline once cached.
- **External REST APIs:** Google Routes API v2 (`routes.googleapis.com`) and Google Places API (New) (`places.googleapis.com`), both via direct `URLSession` (no Google SDKs).
