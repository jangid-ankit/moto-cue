# Project State — `neurotorq-ai-v1`

Last updated: **2026-12-28** (branch `feature/navigation`, HEAD `66fe1a1`)

## 1. Goal & Scope
**Pure-Swift iOS motorcycle riding voice assistant** combining:
- **`voice-agent-lab` (LLM + Voice Pipeline)**: 3-chip on-device pipeline — `MoonshineVoice` (`small-streaming-en`, CPU `1T ORT`) + `LFM3-1.7B QAD-Q4_0` (`llama.cpp` `b13721`, Metal GPU or `n_gpu=0` CPU) + `Phonon 31m` (`FluidAudio` `0.18.8`, ANE `fp16Fused`) over a single fresh duplex `StreamingAudioPlayer`.
- **`neurotorq-ai` (BLE + Telemetry)**: Native CoreBluetooth Honda CB350RS handlebar `ENT` switch (`HondaBTUManager`, RSA-1024 + AES-ECB + Keychain), ELM327 BLE OBD2 polling (`OBD2Manager`, `ELM327Session`), background-safe CSV logging (`OBD2RideLogger`), `TelemetryRingBuffer`, `<1 ms` `DeterministicIntentRouter`, and optional `CallKitSessionController` / `VoiceSessionCoordinator` for zero-idle-mic `ENT On-Demand` sessions.

React Native, Hermes, CocoaPods, `llama.rn`, `whisper.rn`, and JS BLE layers are **not used** — everything runs natively in Swift/SwiftUI.

---

## 2. Environment, Signing & Build
- **Host**: macOS `arm64`, Xcode `27.3` (`27C47`), `xcodegen` NOT installed
- **Target Device**: iPhone 16 (`A18`, 8 GB RAM, UDID `00008140-0011395E3430801C`, iOS `27.3.1`)
- **Bundle ID**: `com.ankit.neurotorq` (reused to preserve existing Honda BTU Keychain pairing)
- **Team / Signing**: Automatic, Team `535MB94MSY`, `Apple Development: waitforitankit@gmail.com (WG82XY4BWG)`
- **Deployment Target**: `iOS 17.0`
- **Entitlements** (`NeuroTorqV1/NeuroTorqV1.entitlements`):
  - `com.apple.developer.kernel.increased-memory-limit = true`
  - `keychain-access-groups = $(AppIdentifierPrefix)com.ankit.neurotorq`
- **Background Modes** (`NeuroTorqV1/Info.plist`): `bluetooth-central`, `audio`, `voip`, `location`, `UIFileSharingEnabled = YES`
- **API Keys**: Separate Keychain service `NeuroTorq.Navigation` (editable in `Nav` tab) with optional fallback via gitignored `Config/Local.xcconfig` (`#include? "Local.xcconfig"` in `Config/Secrets.xcconfig`). Never commit keys; never touch `NeuroTorq.HondaBTU`.
- **SwiftPM / Binary Dependencies**:
  - `https://github.com/moonshine-ai/moonshine-swift.git` @ `0.1.6` (`MoonshineVoice`)
  - `https://github.com/FluidInference/FluidAudio.git` @ `0.18.8` (`FluidAudio`)
  - `Frameworks/llama.xcframework` (`llama.cpp` `b13721`, Embed & Sign, `ios-arm64` + `macos-arm64_x86_64` — **no `ios-arm64-simulator` slice**, so always build/test against `generic/platform=iOS` or physical device UDID)

### Build & Test Commands
```sh
cd /Users/Ankit/Desktop/repos/neurotorq-ai-v1

# Fast compile check for UI/layout edits (~6 s, no device lock wait)
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'generic/platform=iOS' -configuration Debug -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build-for-testing

# Signed Release install on physical iPhone 16 (device unlocked to launch/test)
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'id=00008140-0011395E3430801C' -configuration Release -derivedDataPath .build/DerivedData -allowProvisioningUpdates build
xcrun devicectl device install app --device 00008140-0011395E3430801C .build/DerivedData/Build/Products/Release-iphoneos/NeuroTorqV1.app

# Run XCTests on unlocked iPhone 16 (unit suite ~0.15 s; end-to-end ~17 s incremental unlocked, 2–7 min if locked/cold)
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'id=00008140-0011395E3430801C' -derivedDataPath .build/DerivedData -allowProvisioningUpdates test
```

> **Test note:** All 38 XCTests are pure unit tests (no live BLE, mic/CallKit, Google REST, SwiftUI layout, screen-lock transitions, or model loading). Only run physical-device `xcodebuild test` once per logic/model/policy batch when the phone is unlocked — use `build-for-testing` on `generic/platform=iOS` for pure UI/layout edits.

---

## 3. Repository Layout
```text
/Users/Ankit/Desktop/repos/neurotorq-ai-v1/
├── state.md                                 # This handoff & roadmap doc
├── README.md
├── Config/
│   ├── Secrets.xcconfig                     # Committed wrapper (`#include? "Local.xcconfig"`)
│   └── Local.xcconfig.example               # Template (copy to gitignored Local.xcconfig)
├── Frameworks/llama.xcframework             # Ignored by git (.gitignore)
├── NeuroTorqV1.xcodeproj/
├── NeuroTorqV1/
│   ├── Info.plist                           # + location background mode, usage strings, GOOGLE_ROUTES_API_KEY
│   ├── NeuroTorqV1.entitlements
│   ├── Assets.xcassets/                     # Adaptive AccentColor (#0066B8 Light / #29B6F6 Dark)
│   ├── Resources/two_cities.wav
│   ├── App/
│   │   ├── AppDelegate.swift                # CoreBluetooth state restoration + OrientationLock helper
│   │   └── NeuroTorqV1App.swift             # Owns AppContainer + scenePhase forwarding + optional auto-load
│   ├── BLE/
│   │   ├── Honda/                           # HondaCrypto.swift, HondaENT.swift, HondaBTUManager.swift
│   │   └── OBD2/                            # ELM327Session.swift, OBD2RideLogger.swift, OBD2Manager.swift
│   ├── Telemetry/
│   │   ├── TelemetryModels.swift            # FuelTankState, RideSummary, LiveContextSnapshot (+ ride max/avg speed)
│   │   ├── TelemetryRingBuffer.swift        # 1500-sample ring buffer + BikePromptFormatter (+ nav JSON & POIs)
│   │   ├── DeterministicIntentRouter.swift  # <1 ms Fast-Path (bike, ride, nav, current_time, POI, filler guard)
│   │   ├── RideStorage.swift                # Actor-serialized rides_index.json & app_state.json + orphan CSV recovery
│   │   ├── HondaBTUStore.swift              # @MainActor wrapper over HondaBTUManager
│   │   └── TelemetryStore.swift             # @MainActor wrapper over OBD2Manager + TripStatsAccumulator + Mock mode
│   ├── Navigation/
│   │   ├── NavigationModels.swift           # Routes API v2 Codable, NavigationOptions, NavigationSnapshot (+ dest)
│   │   ├── PolylineDecoder.swift            # Pure-Swift 1e-5 Google Encoded Polyline decoder/encoder
│   │   ├── GoogleRoutesClient.swift         # URLSession client + NavigationKeychain + TWO_WHEELER guardrails
│   │   ├── RoutePOIModels.swift             # POICategory (+ .restroom), RoutePOI, RoutePOIClassifier
│   │   ├── GooglePlacesClient.swift         # Places API (New) Search Along Route (travelMode: DRIVE) + detour calc
│   │   ├── RouteGeometry.swift              # Local projection, step map, flyover/jam indices, curve clusters
│   │   ├── NavigationEngine.swift           # Time-to-maneuver cues, DR, off-route debounce, SimulatedGPSDriver
│   │   └── NavigationStore.swift            # CLLocationManager, 10-min POI cache, DeferredNavigationCueSlot (20s TTL)
│   ├── Voice/
│   │   ├── Models.swift                     # STTModelOption, VoiceEngineMode, RideVoicePhase, MemorySampler
│   │   ├── LLMModels.swift                  # LLMConfig, ThinkStreamFilter, SentenceBoundary
│   │   ├── GGUFDownloader.swift             # HF download -> Documents/Models/
│   │   ├── LlamaLFM3Backend.swift           # llama.cpp Metal/CPU + hybrid prefix snapshot + ThinkStreamFilter
│   │   ├── FoundationModelsBackend.swift    # Apple FoundationModels optional backend
│   │   ├── LLMSession.swift                 # Fast-Path + filler guard + coalesced GPU/CPU switch + computeSwitchLog
│   │   ├── TTSModels.swift / TTSSession.swift / PhononTTSBackend.swift / MoonshineTTSBackend.swift
│   │   ├── StreamingAudioPlayer.swift       # Single duplex AVAudioEngine (supports external CallKit session ownership)
│   │   ├── CallKitSessionController.swift   # Local CallKit HFP session for locked-screen background audio
│   │   ├── VoiceSessionCoordinator.swift    # Automatic / CallKitHFP / DirectDocked + A2DP TTS + Follow-up reopen
│   │   ├── STTSession.swift                 # Moonshine 1T ORT + RMS gate + dynamic nav keyterms
│   │   └── RideVoiceCoordinator.swift       # Audio Mode + Auto-Switch + BackgroundTaskLease + TTS cue owner token
│   └── UI/
│       ├── AppTheme.swift                   # AppAppearance (System/Light/Dark) + WCAG daylight/dark palette tokens
│       ├── ContentView.swift                # 3-tab layout (Ride | Nav | Bike & Rides) + LiveConsole cover + theme
│       ├── LeanRideView.swift               # Lean primary screen with isolated leaf observers + speedometer launch
│       ├── LiveConsoleView.swift            # OLED-dark/daylight landscape cluster + Nav Mute + leaf observers
│       ├── NavigationLabView.swift          # Routes API lab, Mumbai presets, Sim GPS, Along-Route Places
│       ├── VoiceAndComputeSettingsSheet.swift # Balanced presets, Appearance, Switch History, Audio/Mic/Lab settings
│       ├── SharedVoiceComponents.swift      # BalancedActionButton, SystemPromptSheet, MicMeterBarView, MetricTile
│       ├── BikeDiagnosticsSheet.swift       # Raw ELM327 console, supported PIDs, Honda packet trace
│       ├── BluetoothTelemetryView.swift     # Streamlined Bike & Rides tab + OBD2ScanSheet
│       └── ComponentLabView.swift           # Balanced Developer Lab (STT/LLM/TTS) + STTBenchmarkView
└── NeuroTorqV1Tests/
    ├── HondaBTUTests.swift                  # 9 tests
    ├── OBD2ManagerTests.swift               # 9 tests
    ├── TelemetryAndVoicePolicyTests.swift   # 10 tests
    ├── NavigationTests.swift                # 10 tests (incl. Places DRIVE, live-log regressions, cue arbitration)
    └── Fixtures/
        ├── compute_routes_two_wheeler.json
        └── places_along_route.json
```

---

## 4. Current Implemented Behavior & Commit History

### Recent Commits on `feature/navigation`
- `181d0b8` — Phase 1 live navigation (`GoogleRoutesClient`, `PolylineDecoder`, `RouteGeometry`, `NavigationEngine`, `NavigationStore`, `NavigationLabView`).
- `0abfaa2` — Voice-log patches (`eta` repair, `current_time` Fast-Path, `dest` field, pure-nav context trim, dynamic nav keyterms) + Phase 2 Search Along Route (`GooglePlacesClient`, `RoutePOIModels`).
- `bc57274` — **Landscape `LiveConsoleView`** (`OrientationLock`, `TripStatsAccumulator`/`tripDisplay`/`resetTripStats()`, isolated leaf observers, nav strip, 10 s ENT alt-route banner, fuel range risk badge, voice chip + ephemeral caption, cached POI pill) + **Phase 2 39-turn live-log fixes**:
  - `GooglePlacesClient`: changed `routingParameters.travelMode` from `"TWO_WHEELER"` → `"DRIVE"` (Places API New rejects non-`DRIVE` with `searchAlongRouteParameters` HTTP 400).
  - `LLMSession`: never speaks raw HTTP errors via TTS (`"Couldn't search along the route right now."`).
  - `DeterministicIntentRouter`: `nav_distance_left` moved ahead of `nav_eta` & broadened; `nav_next_turn` broadened (`left or right`, `what to take next`, etc.); added `ride_distance`, `ride_avg_speed`, `ride_max_speed` (backed by `LiveContextSnapshot.rideAvgSpeedKmh` / `rideMaxSpeedKmh` + prompt formatter); added `.restroom` POI category (`bathroom|washroom|restroom|toilet|loo`); added `isFillerOnlyUtterance(_:)` suppressing bare `"Okay."` / `"Okay, and uh..."` fragments.
  - `RideVoiceCoordinator`: appends up to 4 alphabetic route destination tokens (`>= 4` chars) to dynamic STT keyterms while navigating.
- `6d0b4a8` — **Scenario-based TTS Arbitration** (nav audio stays independent when Ride Voice is `Off`, user voice always preempts):
  - `NavigationStore`: `DeferredNavigationCueSlot` (drops time-critical cues when busy, queues 1 non-critical cue with **20 s TTL**), `NavigationSpeechPolicy.canSpeakProactiveCue(...)`, `activeCueDispatchID`, and immediate cancel/clear on Nav Mute or `stopNavigation()`.
  - `RideVoiceCoordinator`: `activeNavCueToken` / `activeNavCueTask` ownership guarding `speakProactiveNavigationCue(_:)` so cancelled cues never deactivate a new turn's `AVAudioSession`, reset `isSpeaking`, or unmute the mic; `stopRideVoice()` cancels active cue and clears `deferredCue`.
  - `LiveConsoleView`: added one-tap Nav Mute/Unmute toggle inside `ConsoleNavStripView`.
- `66fe1a1` — **Light Mode, UI Balancing, Prompt Preset Fix & GPU↔CPU Auto-Switch Hardening**:
  - `AppTheme.swift` + adaptive `AccentColor` + `Appearance` (`System` / `Light` / `Dark`) picker and `Keep Live Console Dark` toggle in `VoiceAndComputeSettingsSheet`.
  - Applied daylight-contrast `AppTheme` tokens across `LeanRideView`, `NavigationLabView`, `BluetoothTelemetryView`, `SharedVoiceComponents`, `VoiceAndComputeSettingsSheet`, and softened `LiveConsoleView` caption shadow in Light Mode.
  - Added reusable `BalancedActionButton` across `STTLabPane`, `LLMLabPane`, `TTSLabPane`, `STTBenchmarkView`, and `SystemPromptSheet`; replaced mismatched `Zero-GPU` / `Fast Metal` / `Reload` row with equal `minHeight: 38` single-line rounded-rect buttons; added `.minimumScaleFactor(0.75)` on `MetricTile`.
  - Fixed `SystemPromptSheet` preset highlighting (`SystemPromptPreset.matching(_:)`; previously `Bike + Route` was hardcoded active) and shortened nav title `"System P..."` → `"Prompt"`.
  - `LLMSession`: added `pendingRuntimeSwitch` coalescing + drain loop (no dropped lock switches during load/switch), `computeSwitchLog` (last 6 timestamped entries) + `lastComputeSwitch`, and `computeTag` captured from `metrics.computeLabel` (`nonisolated normalizedComputeTag`).
  - `RideVoiceCoordinator` + `NeuroTorqV1App`: synchronous `BackgroundTaskLease` on `willResignActiveNotification`, `didEnterBackgroundNotification`, and SwiftUI `@Environment(\.scenePhase)` forwarding; added `ensureCpuIfLockedBeforeTurn` safety guard before generation; unlocked live manual **Zero-GPU / Fast Metal** hot-switching of LFM3 while armed/recording.

### Verified Runs & Test Status
- **XCTest**: **38/38 passed** on iPhone 16 (`00008140-0011395E3430801C`) — `HondaBTUTests` 9/9, `NavigationTests` 10/10, `OBD2ManagerTests` 9/9, `TelemetryAndVoicePolicyTests` 10/10.
- **21-turn locked CallKit run (`bb8bd2d`, CPU `LFM3` + `Phonon 31m` ANE `fp16` + `Small-S` `1T ORT`)**: `TTFA` **1,025 ms avg** (`106–1,749 ms`) · `STT` **124 ms** · `TTFT` **489 ms** · **22.9 tok/s** · `RAM` **479–646 MB** · `Thermal: nominal`.
- **39-turn Phase 2 live run (pre-`bc57274`)**: `TTFA` **777 ms avg** (`153–1,971 ms`; Fast-Path `153–297 ms` after warmup) · `STT` **139 ms** · `TTFT` **366 ms** · CPU `LFM3` **27.4–32.8 tok/s** · `RAM` **470–599 MB** · `Thermal: nominal` (exposed HTTP 400 `TWO_WHEELER` Places bug, `nav_distance_left`/`nav_next_turn` gaps, missing ride max/avg speed, restroom POI gap, and standalone filler chatter — all patched in `bc57274`).

---

## 5. Planned Next — Selective Stack Loading (`Load All` / `downloadAndPrepareAll`)

**Problem confirmed in `NeuroTorqV1App.swift` (`loadAllModels()` and `downloadAndPrepareAll()`):**
Both currently call `stt.loadSelectedModel()`, `llm.loadSelectedBackend(...)`, and `tts.loadSelectedBackend()` unconditionally. Each loader immediately unloads its existing resident model (`unloadCurrentModel()` / `await unloadCurrent()`), so if `LFM3` is already loaded from a Component Lab prompt test and the user taps **Load All**, `LFM3` is wiped, reloaded from disk, and re-prewarmed redundantly. *(By contrast, `RideVoiceCoordinator.loadMissingStack()` already skips ready models.)*

### Implementation Plan
1. **`NeuroTorqV1/Voice/TTSSession.swift`**:
   - Add `@Published private(set) var loadedPhononMimiMode: PhononMimiMode?` (set on load, cleared in `unloadCurrent()`) so changing `fp16Fused` ↔ `fp32` triggers a TTS reload.
2. **`NeuroTorqV1/App/NeuroTorqV1App.swift`**:
   - Change `func loadAllModels(forceReload: Bool = false) async`:
     - **STT**: load only if `forceReload || !stt.isReadyForMic || stt.loadedModel != stt.selectedModel || stt.loadedSingleThreadORT != stt.singleThreadORT`.
     - **LLM**:
       - Full load only if `forceReload || !llm.isReady || llm.loadedBackend != llm.selectedBackend`.
       - If same GGUF is already loaded & ready, only `activeRuntimeGpuLayers != layers` differs (`llm.selectedBackend.requiresDownload`): call `await llm.switchRuntimeGpuLayers(layers, reason: "Load All sync")` instead of tearing down everything.
     - **TTS**: load only if `forceReload || !tts.isReady || tts.loadedBackend != tts.selectedBackend || (tts.selectedBackend == .phonon31mANE && tts.loadedPhononMimiMode != tts.phononMimiMode)`.
   - Apply the same per-component skip logic inside `downloadAndPrepareAll()` (so resuming after a partial download or preloaded LLM doesn't wipe resident models).
3. **`NeuroTorqV1/UI/VoiceAndComputeSettingsSheet.swift`**:
   - **`Reload`** (when `isStackReady`) calls `app.loadAllModels(forceReload: true)`.
   - **`Load All`** (when partially or fully unloaded) calls `app.loadAllModels(forceReload: false)`.
4. **Verification**:
   - Manual check: load `LFM3` in Component Lab → open `Voice & Compute` → tap `Load All` → confirm `LLM` stays resident (no reload / no KV re-prewarm) while only `STT` and `TTS` load; then tap `Reload` and confirm all three reload.
   - Extract a tiny pure helper (e.g. `StackLoadPlan.compute(...)`) if desired so selective load rules can be unit-tested offline.

### Open On-Device Checks Pending
- **Always-On Auto-Switch GPU↔CPU**: Re-test lock/unlock in Always-On mode on `66fe1a1` and inspect **`Voice & Compute → Runtime Status → Switch History (n_gpu=...)`** (or paste `Copy MD Report` after a locked turn). Remember unlocking immediately switches back to `Metal GPU`, so check `Switch History` — not just the top `LLM` tile.
- **Places API (New) Search Along Route**: Verify live `"shopping mall"` and `"bathroom"` queries after `travelMode: "DRIVE"` fix in `bc57274` (confirm `places.googleapis.com` is enabled on the Google Cloud API key).
- **Visual QA**: Confirm updated balanced button rows (`Voice & Compute`, `Component Lab`, `STT Benchmark`, `Prompt`), `SystemPromptSheet` preset highlights, and landscape `LiveConsoleView` in both Light and OLED-Dark modes.
- **Release Install**: Current phone build was installed via Debug `xcodebuild test`; install a signed **Release** build when ready for road testing.

---

## 6. Critical Technical Gotchas (Do Not Regress)
1. **Keep `systemPrompt` static for prefix caching**: Never inject live OBD2 or navigation values into `LLMConfig.systemPrompt` (that busts `LlamaLFM3Backend`'s `cachedStateBytes` and forces a ~1.5–2 s re-prefill). Always inject `LIVE BIKE STATUS` / `NAVIGATION_JSON` / `POIS_*` / `LAST Xs STATS` / `RECENT SAVED RIDES` ephemerally via `turnContext`.
2. **Metal `Error 6` lock safety**: Never invoke `LlamaLFM3Backend` with `n_gpu > 0` while backgrounded/locked. Always quiesce via `unload()` + `llama_synchronize` before suspending or switching to `n_gpu = 0`. Acquire `BackgroundTaskLease` synchronously in lifecycle observers before spawning async work.
3. **CallKit vs `StreamingAudioPlayer` ownership**: In `ENT On-Demand`, `VoiceSessionCoordinator` owns `AVAudioSession` activation/deactivation; pass `configureAudioSession: false` into `STTSession.startRecording` and `TTSSession.openLiveStream`. Idle proactive nav cues briefly activate `.playback` / `.spokenAudio` with `[.duckOthers]` (never CallKit) and deactivate afterward. Always wait `~250 ms` acoustic tail after `player.waitUntilDrained()` before reopening mic.
4. **Proactive nav TTS arbitration**: Guard `speakProactiveNavigationCue` with `activeNavCueToken` so preempting voice turns, `stopRideVoice()`, or nav mute cancel cleanly without `defer` touching the new turn's session or mic mute state. `DeferredNavigationCueSlot` drops time-critical cues when busy and expires non-critical cues after `20 s`.
5. **`StreamingAudioPlayer` lock ordering**: Never call `engine.inputNode.removeTap(onBus: 0)` while holding `self.lock` (`NSRecursiveLock`).
6. **`ORT: 1T`, `MicMeterState` & Leaf Observers**: Keep `MOONSHINE_ORT_SINGLE_THREAD=1` and keep high-frequency meter/telemetry/GPS state isolated to leaf views (`MicMeterBarView`, `GlanceTelemetryStrip`, `LiveConsoleView` leaf views) so SwiftUI never runs 5–10 Hz full-screen diffs.
7. **Honda Keychain & Ignition Reconnect**: Keep `NeuroTorq.HondaBTU` Keychain service and `NeuroTorq.HondaBTU.central` / `NeuroTorq.OBD2.central` restoration IDs unchanged. Cold launch must stay `Off` unless CoreBluetooth state restoration wakes the app.
8. **Google Routes / Places REST Headers & Locale**: Direct `URLSession` calls to `routes.googleapis.com` and `places.googleapis.com` **must** send `X-Ios-Bundle-Identifier: com.ankit.neurotorq` (otherwise iOS-restricted keys HTTP-403) and `languageCode: "en-IN"` (omitting returns Assamese turn instructions in India). Guard `CLLocationManager.startUpdatingLocation()` behind authorization status.
9. **Google Routes v2 & Places API (New) Guardrails**: Never include `NARROW_ROAD_INFO_ON_POLYLINE` with `TWO_WHEELER`, never include `optimizeWaypointOrder` with `FLYOVER_INFO_ON_POLYLINE`, omit `computeAlternativeRoutes` when intermediates exist, handle omitted proto3 `0` indices, and **always use `travelMode: "DRIVE"`** with Places API (New) `searchAlongRouteParameters` (non-`DRIVE` returns HTTP 400).
10. **Fast verification workflow**: Use `build-for-testing` on `generic/platform=iOS` (~6 s) for pure UI/layout changes. Only run `xcodebuild test` on the physical iPhone 16 when logic/models/policies change and the phone is unlocked (end-to-end duration is 17 s–7 min, not the 0.15 s unit-suite time).
