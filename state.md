# Project State — `neurotorq-ai-v1`

Last updated: **2026-12-28** (branch `feature/navigation`, commit `c368fff` + efficiency/power profiling plan)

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

> **Test note:** All 42 XCTests are pure unit tests (no live BLE, mic/CallKit, Google REST, SwiftUI layout, screen-lock transitions, or model loading). Only run physical-device `xcodebuild test` once per logic/model/policy batch when the phone is unlocked — use `build-for-testing` on `generic/platform=iOS` for pure UI/layout edits.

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
│   │   └── NeuroTorqV1App.swift             # AppContainer + selective loadAllModels/downloadAndPrepareAll + .active-gated auto-load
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
│   │   ├── LLMSession.swift                 # Fast-Path + filler guard + coalesced GPU/CPU/unload + single BackgroundTaskLease + loadedCpuThreads
│   │   ├── TTSModels.swift / TTSSession.swift / PhononTTSBackend.swift / MoonshineTTSBackend.swift # + loadedPhononMimiMode
│   │   ├── StreamingAudioPlayer.swift       # Single duplex AVAudioEngine + Always-On interruption/route/reset/format recovery + mic debug stats
│   │   ├── CallKitSessionController.swift   # Local CallKit HFP session for locked-screen background audio
│   │   ├── VoiceSessionCoordinator.swift    # Automatic / CallKitHFP / DirectDocked + A2DP TTS + Follow-up reopen
│   │   ├── STTSession.swift                 # Moonshine 1T ORT + RMS gate + dynamic nav keyterms + mic recovery/diagnostics
│   │   └── RideVoiceCoordinator.swift       # StackLoadPlan + RideVoicePolicy + 5s Metal prompt + BG-only downgrade + TTS cue owner token
│   └── UI/
│       ├── AppTheme.swift                   # AppAppearance (System/Light/Dark) + WCAG daylight/dark & disabled tokens
│       ├── ContentView.swift                # 3-tab layout (Ride | Nav | Bike & Rides) + LiveConsole cover + MetalSwitchPromptBanner
│       ├── LeanRideView.swift               # Lean primary screen + leaf observers + lazy-load Mic Only + crisp disabled buttons
│       ├── LiveConsoleView.swift            # OLED-dark/daylight landscape cluster + Nav Mute + MetalSwitchPromptBanner + leaf observers
│       ├── NavigationLabView.swift          # Routes API lab, Mumbai presets, Sim GPS, Along-Route Places
│       ├── VoiceAndComputeSettingsSheet.swift # PresetActionButton/LoadAllActionButton, saved-vs-CPU indicator, Mic/Switch diagnostics
│       ├── SharedVoiceComponents.swift      # BalancedActionButton, CrispProminent/BorderedButtonStyle, MetalSwitchPromptBanner, SystemPromptSheet, MicMeterBarView, MetricTile
│       ├── BikeDiagnosticsSheet.swift       # Raw ELM327 console, supported PIDs, Honda packet trace
│       ├── BluetoothTelemetryView.swift     # Streamlined Bike & Rides tab + OBD2ScanSheet
│       └── ComponentLabView.swift           # Balanced Developer Lab (STT/LLM/TTS) + STTBenchmarkView
└── NeuroTorqV1Tests/
    ├── HondaBTUTests.swift                  # 9 tests
    ├── OBD2ManagerTests.swift               # 9 tests
    ├── TelemetryAndVoicePolicyTests.swift   # 12 tests (+ StackLoadPlan & background/unlock policy tests)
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
- `a0b73a5` — `docs(state): update handoff state and plan selective stack loading`.
- **Current commit (selective loading, lock/unlock hardening, mic recovery & UI contrast)**:
  - **Selective Stack Loading**: Pure `StackLoadPlan` in `RideVoiceCoordinator.swift` shared across `AppContainer.loadAllModels(forceReload:)`, `downloadAndPrepareAll()` (now guarded by `!isPreparingStack && !isAnyLoading`), and `RideVoiceCoordinator.loadMissingStack(forRideArm:)`. Added `TTSSession.loadedPhononMimiMode` and `LLMSession.loadedCpuThreads`; `VoiceAndComputeSettingsSheet` button switches cleanly between `Load All` (selective sync) and `Reload` (forced full reload).
  - **Lock/Unlock Power & Stress Hardening**: Stopped switching on transient `.inactive` / `willResignActive` overlays (Control Center, Notification Center, banners). Deduplicated real-background triggers (`didEnterBackgroundNotification`, `protectedDataWillBecomeUnavailableNotification`, `scenePhase == .background`). Added `RideVoicePolicy.backgroundLLMAction(...)` to unload Metal when idle (Ride Voice off & mic off) with lazy reload on `Start Ride Voice`, `Mic Only` (now enabled whenever `!app.isAnyLoading`), `Load All`, or Lab `Load`, leaving Zero-GPU idle CPU untouched. Gated `autoLoadOnLaunch` on `scenePhase == .active` so background CoreBluetooth wakes never load models.
  - **Single `BackgroundTaskLease` + Mid-Load Prewarm Skip**: Moved one shared `BackgroundTaskLease` onto `LLMSession` held until loads/switches/`pendingRuntimeAction` drain completely; both `loadSelectedBackend` and `performRuntimeAction` check `pendingRuntimeAction` before `prewarm()` so locking mid-load skips Metal `prewarm()`.
  - **5 s Floating Metal Opt-In Prompt & Saved-vs-Runtime UI**: Added `MetalSwitchPromptBanner` (`SharedVoiceComponents.swift`) overlaid on both `ContentView` and `LiveConsoleView` (5 s countdown bar, `Metal (Xs)` tap, `×` dismiss; stays on CPU if ignored). Updated `VoiceAndComputeSettingsSheet` to show `Fast Metal` as outlined amber + `CPU (pref: M)` + amber note only when saved = Metal and runtime = CPU (guarded by `!isAnyLoading && !pendingSwitchToMetal` to prevent the Zero-GPU → Fast Metal flash/layout jump), plus compact `5s Metal prompt` toggle tip.
  - **Always-On Mic Recovery & Diagnostics**: Added `AVAudioSession` interruption, route-change, media-services-reset, and input-format-drift recovery to `StreamingAudioPlayer` (strictly scoped to `configureAudioSession == true` so CallKit / `ENT On-Demand` is untouched) plus lifecycle health checks in `STTSession.verifyMicCaptureAliveAfterLifecycleChange(...)`, real `stream.addAudio` error capture in `MicAudioPump`, and a `Mic` row in `Voice & Compute → Runtime Status`.
  - **Disabled Button Contrast (Light & Dark Mode)**: Added `disabledBackground`, `disabledBorder`, and `disabledForeground` to `AppTheme.swift`; updated `BalancedActionButton`; added `CrispProminentButtonStyle` / `CrispBorderedButtonStyle` across `LeanRideView`, `BluetoothTelemetryView`, `BikeDiagnosticsSheet`, `NavigationLabView`, and `ComponentLabView`; extracted `PresetActionButton` and `LoadAllActionButton` in `VoiceAndComputeSettingsSheet` to read `@Environment(\.isEnabled)`.

- **Current commit (on top of `3eed01d`) — Full UI Consistency & Code Audit Fixes (38 files, +1,652 / -777 lines)**:
  - **Voice, App & Audio Safety (`App/`, `Voice/`)**: Stopped mic capture + flushed `audioQueue` before `micStream?.close()` (`STTSession`); cleared `lineStartTimes`/`lineFirstPartialMs` on `stopRecording()` and stream rebuild; moved `setenv`/`unsetenv` to main thread and cleared `lastStreamError` on success; added `deinit` observer cleanup and `SendableTranscriberBox`; locked `BackgroundTaskLease` to call `endBackgroundTask` synchronously on expiration; set `isLoading = true` before `unloadCurrent()` in `LLMSession` and `TTSSession`; recomputed `effectiveGpuLayers` after GGUF download + clamped background loads to CPU & guarded `prewarm()` (`Error 6` safety); drained `pendingRuntimeAction` in `prewarmPrefix()`; added `activeTurnID` delta guard, `FirstAudioTimestampBox`, `cancelGeneration` token in `LlamaLFM3Backend`, `guard let vocab`, static `llama_backend_init()`, `FoundationModelsBackend` `withLock` + post-unload prewarm guard, `TTSSession.activeComputeTag` using `loadedPhononMimiMode` + reset `isSpeaking` on throw; added `playbackGeneration` + cancelable `DispatchWorkItem` timeout in `StreamingAudioPlayer`, thread-safe `lastPlaybackDebug`, `enqueue` start-error rollback, shared `overrideToSpeakerIfInternalRoute`; fixed `CallKitSessionController` watchdog double-end and `callUUID` match; tracked/cancelled `alwaysOnTurnTask`, cue-owned mic mute/playback/stream (`cancelActiveNavCueFromNavigation`), `stream.cancel()` on cancelled nav cue, locked Always-On reconnect ENT fallback to `startOnDemandEntTurn()`, `backgroundLLMAction` idle Metal unload regardless of `autoSwitchOnBackground`, `startRideVoice` / `listenForSingleUtterance` cancellation guards, `toggleForegroundVoiceAgent` mic-start check, and post-switch unlock Metal prompt re-check (`RideVoiceCoordinator`).
  - **BLE, Telemetry, Storage & Router (`BLE/`, `Telemetry/`)**: Fixed `OBD2Manager.willRestoreState` peripheral matching & `.poweredOn` resume; lock-guarded callback closures; gated `.withoutResponse` chunks on `canSendWriteWithoutResponse` and ignored stale `.withResponse` ACKs; added `latencySumMs` + disconnect stat reset; backed off empty-PID polling & surfaced `"ECU offline"`; added `ELM327CommandQueue.activeToken` and post-`ATZ` disconnect guard; retained `OBD2RideLogger.csvBuffer` until write succeeds (500-row cap), counted sample #1 in `rowCount`/`errorCount`/maxima, added unique CSV filename fallback & `.completeFileProtectionUntilFirstUserAuthentication`; persisted `honda.id` only after validation & cleared `isReconnectingSession` off-power (`HondaBTUManager`); added corrupt JSON backup, logged decode failures, refused blind overwrite in `upsertRideSummary`, and scanned `rides/` for orphan CSVs (`RideStorage`); removed `@Published` from high-frequency `TelemetryStore` fields (throttled via `uiTick` + `didMutate*` merge safety + `didEnterBackground` fuel save + `ringBuffer.clear()` on disconnect/stop-mock); added `WindowStats` fields to `BikePromptFormatter`; fixed `DeterministicIntentRouter` (`nav_distance_left`/`nav_eta` POI/ride/jam guards, `stop navigation`, negation guard, plural POI regex, `"map"` tightening, spelled-out window, `last N`/`previous` ride stats, `"what's the time"`, `nav_repeat`, `"oil pump"`/`"bad food"` false positives).
  - **Navigation (`Navigation/`)**: Added `routeGeneration` + cancellable `routeTask`/`trafficRefreshTask` and preserved `options.isMuted` (`NavigationStore`); guarded POI fetches by `routeGeneration`/`isNavigating`, kept `activeBrandFilter`, enforced 10-min cache TTL & pruning, diff-guarded `@Published`, `.common` runloop mode timers, backward sim scrub reload, `disableBackgroundLocation()`, `deinit` cleanup, fixed `recordCueOnly` ordering & duplicate deferred `cueLog`, rejected invalid/out-of-order GPS fixes (`NavigationStore` + `NavigationEngine`); fixed `considerAlternateRoute` (`durationSeconds > 0`), `consumePendingAlternate`, DR unlatch, stopped off-route debounce reset, `roundMetersForSpeech` (`0`/`999`), word-boundary `matchesBrand` (`hp`/`bp`/`ioc`), `IndexedRoute.project` out-of-range `hintIndex` + `.infinity` `projectRange`, antimeridian wrap, adjacent `TRAFFIC_JAM` merge, chord `< 1 m` curve guard; truncated/redacted raw HTTP bodies, removed force unwraps (`textQueryOverride!`, `offRouteSince!`), tightened `PolylineDecoder` bounds, and fixed `NavigationKeychain` update error handling.
  - **UI Consistency & Performance (`UI/`)**: Gated `ContentView`'s `MetalSwitchPromptBanner` on `!showLiveConsole` and moved both banners out of top-bar overlaps (`safeAreaInset` in `ContentView`, layout flow in `LiveConsoleView`, 15 fps `TimelineView`, ≥44 pt hit targets); removed nested `NavigationStack` in `DeveloperLabSheet`; allowed `"Stop Ride CSV"` when disconnected/mock; fixed `MicGateControlStrip` `MicMeterState` observation; removed unused `@ObservedObject var telemetry` in `ComponentLabView`/`LLMLabPane`; added static `DateFormatter` + `TTSReadinessHint` + non-observing `NavigationAPIKeySheet` in `NavigationLabView`; unified `RideActionDock` buttons on `CrispProminentButtonStyle` with crisp border & 375 pt labels; darkened Light Mode `ConsoleClusterPalette.amber` (`#9A4306`), `AppTheme` Light `warning` (`#9A4306`), and Dark `textTertiary` (`#838C98`); migrated remaining raw `.bordered`/`.borderedProminent`/unstyled buttons and raw `.red`/`.orange`/`.green`/`.accentColor`; added `.applyAppAppearance()` uniformly across sheets; fixed `CompactOBD2Pill` stop-scan tap & `uiTick` binding, `FirstRunDownloadBanner` styling & `isAnyLoading`, `LiveConsoleView` crisp disabled `Start log`, VoiceOver labels (`ShareLink`, `ConsoleVoiceChip`), stale caption clear, `E2E` danger tier, `VoiceAndComputeSettingsSheet` `BalancedActionButton` reuse & leaf `SystemResourceTile`.

### Verified Runs & Test Status
- **Build Checks (post-audit fixes)**:
  - `build-for-testing` (`generic/platform=iOS`, Debug) — **`** TEST BUILD SUCCEEDED **`**, **0 Swift warnings**.
  - `build-for-testing` (signed iPhone 16 `00008140-0011395E3430801C`, Debug) — **`** TEST BUILD SUCCEEDED **`**.
  - Signed **Release** `build` & install (iPhone 16 `00008140-0011395E3430801C`, `com.ankit.neurotorq`) — **`** BUILD SUCCEEDED **`** (only remaining Swift 6 warnings are untouched `lock()`/`unlock()` in `MoonshineTTSBackend.swift` and `PhononTTSBackend.swift`).
- **XCTest**: **42/42 passed** on iPhone 16 (`00008140-0011395E3430801C`, 0.208 s unit suite / 20 s end-to-end, `** TEST SUCCEEDED **`) — `HondaBTUTests` 9/9, `NavigationTests` 11/11, `OBD2ManagerTests` 9/9, `TelemetryAndVoicePolicyTests` 13/13.
  - Caught & fixed 2 test items on first run: `GoogleRoutesClient`/`GooglePlacesClient` API-key redaction now guards `apiKey.count >= 8` (preventing dummy key `"k"` from turning `"API key restricted"` into `"API [REDACTED]ey restricted"`), and `testAuditRegressionsIntentRouterAndOrphanRideScan` now checks `tryNavigationIntent("Repeat my RPM") == nil` + `tryDeterministicAnswer("Repeat my RPM") == "rpm"`.
- **21-turn locked CallKit run (`bb8bd2d`, CPU `LFM3` + `Phonon 31m` ANE `fp16` + `Small-S` `1T ORT`)**: `TTFA` **1,025 ms avg** (`106–1,749 ms`) · `STT` **124 ms** · `TTFT` **489 ms** · **22.9 tok/s** · `RAM` **479–646 MB** · `Thermal: nominal`.
- **39-turn Phase 2 live run (pre-`bc57274`)**: `TTFA` **777 ms avg** (`153–1,971 ms`; Fast-Path `153–297 ms` after warmup) · `STT` **139 ms** · `TTFT` **366 ms** · CPU `LFM3` **27.4–32.8 tok/s** · `RAM` **470–599 MB** · `Thermal: nominal` (exposed HTTP 400 `TWO_WHEELER` Places bug, `nav_distance_left`/`nav_next_turn` gaps, missing ride max/avg speed, restroom POI gap, and standalone filler chatter — all patched in `bc57274`).

---

## 5. Planned Next — Efficiency, Power & Resource Profiling (Mock-Only)

Goal: Profile **CPU, RAM, leaks, SwiftUI redraws, audio/GPU/ANE rails, thermal, and power consumption** using **OBD2 Mock Ride + Simulated GPS Nav** (no bike needed) to identify concrete optimization targets.

### Automation Split (`xcrun xctrace` Confirmed Available)
- **Automated by agent (CLI)**: `xcrun xctrace record` against `A18 (27.3.1)` (`00008140-0011395E3430801C`) — available templates include `Power Profiler`, `Time Profiler`, `SwiftUI`, `Animation Hitches`, `Allocations`, `Leaks`, `Audio System Trace`, `Metal System Trace`, `Core ML`, `Activity Monitor`, and `System Trace`. Agent can start/stop timed recordings, export `.trace` tables via `xcrun xctrace export`, and summarize top hotspots, wakeups, SwiftUI body counts, memory growth, and power rails.
- **Manual by user**: Driving app UI/scenarios during each 60–90 s window (Mock Ride, Load All, Start Ride Voice, speaking turns, screen lock/unlock, mode switches), and unplugging USB for any true battery-%/thermal soak (charging masks battery drain and adds heat).
- **Workflow**: User says *"Ready for Sx"* → agent starts `xctrace` → user performs scenario → agent stops, exports, and reports optimization findings.

### Test Scenarios (60–90 s steady-state windows each)
1. **S1 — Cold Idle Baseline**: Launch app, leave on `Ride` tab with models unloaded and nothing running (verifies ~0% idle CPU, flat RAM, zero stray timers).
2. **S2 — Mock OBD2 + Simulated Nav (Voice Off)**: Run `Mock Ride` (~5 Hz) + Mumbai preset `Simulate` (~5 Hz); capture `Ride` tab, `Nav` tab, and landscape `LiveConsoleView` (OLED Dark vs Light) to measure `uiTick` throttling, sim loop overhead, and SwiftUI diffs.
3. **S3 — Always-On Gated Listening (Silent Room + Mock + Nav Sim)**: Capture unlocked (90 s) and screen-locked (90 s) to isolate continuous `AVAudioEngine` duplex tap, converter allocations, RMS gate, and `MoonshineVoice` 1T ORT idle cost.
4. **S4 — ENT On-Demand Idle vs Active Turns (Mock + Nav Sim)**: Capture armed idle (`ENT Ready`, mic off, 90 s), then 3–5 mixed Fast-Path + LLM turns comparing **Zero-GPU (CPU)** vs **Fast Metal (GPU)** with `Phonon 31m` ANE `fp16` (measures idle savings and energy-per-turn / RAM / thermal).
5. **S5 — Lock/Unlock & Load/Unload Churn**: 2× idle lock/unlock (`Unloaded · Entered Background` → lazy reload) + 2× `Mic Only` lock→unlock→lock to verify leak-free teardown, zero GPU errors, and flat post-churn RAM.
6. **S6 — Unplugged Thermal & Battery Soak (15–30 min, optional)**: Unplugged mock ride + nav sim locked (comparing Always-On vs ENT On-Demand) for real battery % drain & thermal behavior without USB charging noise.

### Trace Passes (Keep Overhead Isolated)
- **Pass A (Power & CPU)**: `Power Profiler` (standalone first for clean rails), then `Time Profiler` + `Activity Monitor` across S1–S4.
- **Pass B (UI Efficiency)**: `SwiftUI` + `Animation Hitches` on S2 (catch unnecessary body evaluations on `Ride`, `Nav`, and `LiveConsoleView`).
- **Pass C (Memory & Leaks)**: `Allocations` + `Leaks` across S4–S5 (check history arrays, pre-roll/audio buffers, retain cycles).
- **Pass D (Audio / GPU / ANE)**: `Audio System Trace` on S3; `Metal System Trace` / `Core ML` on S4 (Fast Metal vs Zero-GPU + Phonon ANE).

### Key Metrics & Optimization Triggers
- **S1 Idle**: Target `< 2%` CPU, flat RAM, minimal wakeups.
- **S2 Mock + Nav**: Target `< 10%` avg CPU; no root-view SwiftUI diff storms at 5 Hz.
- **S3 vs S4 Idle**: Quantify exact CPU % / power rail savings of `ENT On-Demand` vs `Always-On Gated` (plus tap buffer reuse opportunity).
- **S4 Turns**: Energy/CPU/RAM/thermal comparison of **Zero-GPU** vs **Fast Metal** per spoken turn.
- **S5 Churn**: 0 leaks; RAM returns near baseline after unload.

### Deferred Low-Risk Cleanup (Optional, Post-Profiling)
- Replace pre-existing invalid SF Symbol `"figure.motorcycling"` in `LeanRideView.swift` (flagged in runtime log).
- Migrate `lock()`/`unlock()` → `withLock` in `MoonshineTTSBackend.swift` and `PhononTTSBackend.swift` (last remaining Swift 6 async-locking warnings in Release build).
- Extract shared HTTP helper between `GoogleRoutesClient` & `GooglePlacesClient`; cap unbounded session history arrays (`STTSession.lines`, `LLMSession.results`, `pipelineTurns`, `TTSSession.results`); streaming tail-read in `RideStorage.inspectRideCsvTail`; ring-buffer `MicAudioPump` pre-roll; check curve suppression near intersection turns if live rides double-announce `TURN_RIGHT` + `curve`.

---

## 6. Critical Technical Gotchas (Do Not Regress)
1. **Keep `systemPrompt` static for prefix caching**: Never inject live OBD2 or navigation values into `LLMConfig.systemPrompt` (that busts `LlamaLFM3Backend`'s `cachedStateBytes` and forces a ~1.5–2 s re-prefill). Always inject `LIVE BIKE STATUS` / `NAVIGATION_JSON` / `POIS_*` / `LAST Xs STATS` / `RECENT SAVED RIDES` ephemerally via `turnContext`.
2. **Metal `Error 6` lock safety**: Never invoke `LlamaLFM3Backend` with `n_gpu > 0` while backgrounded/locked. Always quiesce via `unload()` + `llama_synchronize` before suspending or switching to `n_gpu = 0`. Acquire `LLMSession`'s single shared `BackgroundTaskLease` synchronously on real background/lock notifications (`didEnterBackground`, `protectedDataWillBecomeUnavailable`, `scenePhase == .background`) and keep it held until `isLoading == false && isSwitchingCompute == false && pendingRuntimeAction == nil`. Check `pendingRuntimeAction` before `prewarm()` so locking mid-load skips Metal prefill.
3. **CallKit vs `StreamingAudioPlayer` ownership**: In `ENT On-Demand`, `VoiceSessionCoordinator` owns `AVAudioSession` activation/deactivation; pass `configureAudioSession: false` into `STTSession.startRecording` and `TTSSession.openLiveStream`. Idle proactive nav cues briefly activate `.playback` / `.spokenAudio` with `[.duckOthers]` (never CallKit) and deactivate afterward. Always wait `~250 ms` acoustic tail after `player.waitUntilDrained()` before reopening mic.
4. **Proactive nav TTS arbitration**: Guard `speakProactiveNavigationCue` with `activeNavCueToken` so preempting voice turns, `stopRideVoice()`, or nav mute cancel cleanly without `defer` touching the new turn's session or mic mute state. `DeferredNavigationCueSlot` drops time-critical cues when busy and expires non-critical cues after `20 s`.
5. **`StreamingAudioPlayer` lock ordering & ownership**: Never call `engine.inputNode.removeTap(onBus: 0)` while holding `self.lock` (`NSRecursiveLock`), and always keep `StreamingAudioPlayer`'s interruption/route/reset/format-drift auto-recovery scoped to `configureAudioSession == true` so it never interferes with CallKit / `ENT On-Demand`.
6. **`ORT: 1T`, `MicMeterState` & Leaf Observers**: Keep `MOONSHINE_ORT_SINGLE_THREAD=1` and keep high-frequency meter/telemetry/GPS state isolated to leaf views (`MicMeterBarView`, `GlanceTelemetryStrip`, `LiveConsoleView` leaf views) so SwiftUI never runs 5–10 Hz full-screen diffs.
7. **Honda Keychain & Ignition Reconnect**: Keep `NeuroTorq.HondaBTU` Keychain service and `NeuroTorq.HondaBTU.central` / `NeuroTorq.OBD2.central` restoration IDs unchanged. Cold launch must stay `Off` unless CoreBluetooth state restoration wakes the app.
8. **Google Routes / Places REST Headers & Locale**: Direct `URLSession` calls to `routes.googleapis.com` and `places.googleapis.com` **must** send `X-Ios-Bundle-Identifier: com.ankit.neurotorq` (otherwise iOS-restricted keys HTTP-403) and `languageCode: "en-IN"` (omitting returns Assamese turn instructions in India). Guard `CLLocationManager.startUpdatingLocation()` behind authorization status.
9. **Google Routes v2 & Places API (New) Guardrails**: Never include `NARROW_ROAD_INFO_ON_POLYLINE` with `TWO_WHEELER`, never include `optimizeWaypointOrder` with `FLYOVER_INFO_ON_POLYLINE`, omit `computeAlternativeRoutes` when intermediates exist, handle omitted proto3 `0` indices, and **always use `travelMode: "DRIVE"`** with Places API (New) `searchAlongRouteParameters` (non-`DRIVE` returns HTTP 400).
10. **Fast verification workflow**: Use `build-for-testing` on `generic/platform=iOS` (~6 s) for pure UI/layout changes. Only run `xcodebuild test` on the physical iPhone 16 when logic/models/policies change and the phone is unlocked (end-to-end duration is 17 s–7 min, not the 0.15 s unit-suite time).
