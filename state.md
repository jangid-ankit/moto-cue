# Project State — `neurotorq-ai-v1`

Last updated: **2026-12-27**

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
- **Background Modes** (`NeuroTorqV1/Info.plist`): `bluetooth-central`, `audio`, `voip`, `UIFileSharingEnabled = YES`
- **SwiftPM / Binary Dependencies**:
  - `https://github.com/moonshine-ai/moonshine-swift.git` @ `0.1.6` (`MoonshineVoice`)
  - `https://github.com/FluidInference/FluidAudio.git` @ `0.18.8` (`FluidAudio`)
  - `Frameworks/llama.xcframework` (`llama.cpp` `b13721`, Embed & Sign, `ios-arm64` + `macos-arm64_x86_64` — **no `ios-arm64-simulator` slice**, so always build/test against `generic/platform=iOS` or physical device UDID)

### Build & Test Commands
```sh
cd /Users/Ankit/Desktop/repos/neurotorq-ai-v1

# Build app + unit tests
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'generic/platform=iOS' -configuration Debug CODE_SIGNING_ALLOWED=NO build-for-testing

# Signed Release install on physical iPhone 16 (device unlocked to launch/test)
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'id=00008140-0011395E3430801C' -configuration Release -allowProvisioningUpdates build
xcrun devicectl device install app --device 00008140-0011395E3430801C .build/DerivedData/Build/Products/Release-iphoneos/NeuroTorqV1.app

# Run XCTests on unlocked iPhone 16
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'id=00008140-0011395E3430801C' -allowProvisioningUpdates test
```

---

## 3. Repository Layout
```text
/Users/Ankit/Desktop/repos/neurotorq-ai-v1/
├── state.md                                 # This handoff & UI plan doc
├── README.md
├── Frameworks/llama.xcframework             # Ignored by git (.gitignore)
├── NeuroTorqV1.xcodeproj/
├── NeuroTorqV1/
│   ├── Info.plist
│   ├── NeuroTorqV1.entitlements
│   ├── Assets.xcassets/
│   ├── Resources/two_cities.wav
│   ├── App/
│   │   ├── AppDelegate.swift                # CoreBluetooth state restoration (HondaBTU + OBD2)
│   │   └── NeuroTorqV1App.swift             # Owns AppContainer + optional auto-load on launch
│   ├── BLE/
│   │   ├── Honda/                           # HondaCrypto.swift, HondaENT.swift, HondaBTUManager.swift
│   │   └── OBD2/                            # ELM327Session.swift, OBD2RideLogger.swift, OBD2Manager.swift
│   ├── Telemetry/
│   │   ├── TelemetryModels.swift            # FuelTankState, RideSummary, LiveContextSnapshot, WindowStats
│   │   ├── TelemetryRingBuffer.swift        # 1500-sample ring buffer + BikePromptFormatter
│   │   ├── DeterministicIntentRouter.swift  # <1 ms Fast-Path + isBikeTelemetryQuery + STT RPM repair
│   │   ├── RideStorage.swift                # Actor-serialized rides_index.json & app_state.json + orphan CSV recovery
│   │   ├── HondaBTUStore.swift              # @MainActor wrapper over HondaBTUManager
│   │   └── TelemetryStore.swift             # @MainActor wrapper over OBD2Manager + FuelTank + Mock mode
│   ├── Voice/
│   │   ├── Models.swift                     # STTModelOption, VoiceEngineMode, RideVoicePhase, MemorySampler
│   │   ├── LLMModels.swift                  # LLMConfig, ThinkStreamFilter, SentenceBoundary
│   │   ├── GGUFDownloader.swift             # HF download -> Documents/Models/
│   │   ├── LlamaLFM3Backend.swift           # llama.cpp Metal/CPU + hybrid prefix snapshot + ThinkStreamFilter
│   │   ├── FoundationModelsBackend.swift    # Apple FoundationModels optional backend
│   │   ├── LLMSession.swift                 # Fast-Path + ephemeral turnContext + runtime Metal<->CPU reload
│   │   ├── TTSModels.swift / TTSSession.swift / PhononTTSBackend.swift / MoonshineTTSBackend.swift
│   │   ├── StreamingAudioPlayer.swift       # Single duplex AVAudioEngine (supports external CallKit session ownership)
│   │   ├── CallKitSessionController.swift   # Local CallKit HFP session for locked-screen background audio
│   │   ├── VoiceSessionCoordinator.swift    # Automatic / CallKitHFP / DirectDocked + A2DP TTS + Follow-up reopen
│   │   ├── STTSession.swift                 # Moonshine 1T ORT + RMS gate + pre-roll + +6 dB RPM boost
│   │   └── RideVoiceCoordinator.swift       # Audio Mode toggle + Auto-Switch toggle + Ride Voice + 8s post-TTS window
│   └── UI/
│       ├── ContentView.swift                # Current 4-tab layout (Ride | Bike & OBD2 | Lab | STT Bench)
│       ├── LiveBikeBarView.swift
│       ├── RidePipelineView.swift
│       ├── BluetoothTelemetryView.swift
│       └── ComponentLabView.swift
└── NeuroTorqV1Tests/
    ├── HondaBTUTests.swift
    ├── OBD2ManagerTests.swift
    └── TelemetryAndVoicePolicyTests.swift
```

---

## 4. Current Implemented Behavior & Verified Runs

### Implemented Toggles & Features
1. **Audio Engine Mode Toggle (`VoiceEngineMode`)**:
   - **Always-On Gated (`alwaysOnGated`)**: Continuous duplex `AVAudioEngine` with RMS silence gate (`400 ms` pre-roll, `1.2 s` holdover, `2 × 0.4 s` VAD close flush) + `ORT: 1T` + OBD2 `+6 dB` running-engine threshold boost. Honda `ENT` tap = barge-in/mute.
   - **ENT On-Demand (`entOnDemand`)**: Zero idle mic drain; A2DP music plays between questions. Short `ENT` tap triggers `VoiceSessionCoordinator` (`Automatic` / `CallKit HFP` / `Direct`) with an **8 s initial speech window** and an **8 s post-TTS follow-up window** (`followUpWindowEnabled`, `250 ms` acoustic tail before mic reopens; 2nd `ENT` tap or 8 s silence closes CallKit cleanly).
2. **Auto-Switch GPU ↔ CPU Toggle + Ride Voice Button**:
   - `autoSwitchComputeOnBackground`: Switches `LFM3` between saved `nGpuLayers` (Metal GPU) in foreground and `0` (CPU) on `willResignActive` (wrapped in `UIApplication.beginBackgroundTask` + `llama_synchronize`) without mutating saved preferences.
   - When `autoSwitchComputeOnBackground == false`, arming **Start Ride Voice** enforces CPU (`n_gpu=0`) to prevent locked-screen Metal `Error 6`.
   - `RideVoiceCoordinator` keeps the conversation and stack alive across transient Honda brownout/ignition reconnects.

### Verified Device Run (iPhone 16, iOS `27.3.1`, Locked / CallKit `ENT On-Demand`, CPU `LFM3` + `Phonon 31m` ANE `fp16` + `Small-S` `1T ORT`)
- **21 turns (`bb8bd2d`)**: `TTFA` **1,025 ms avg** (**106–1,749 ms**) · `STT` **124 ms** · `TTFT` **489 ms** · **22.9 tok/s** · `RAM` **479–646 MB** · `Thermal: nominal`
- **Fast-Path hits**: `106 ms` (`oil_temp`), `153 ms` (`oil_temp`), `157 ms` (`past_rides_summary` real CSV ride), `197 ms` (`rpm`)

### Patches Applied Since `bb8bd2d` (Pending On-Device Reinstall & Re-Test)
1. **8-second post-TTS follow-up window** in `ENT On-Demand` (`RideVoiceCoordinator.runOnDemandEntTurn` + `VoiceSessionCoordinator.prepareForFollowUpAsync`), with `followUpWindowEnabled` toggle and `RideVoicePhase.listeningFollowUp`.
2. **`ThinkStreamFilter`** (`LLMModels.swift` + `LlamaLFM3Backend.swift`): suppresses spontaneous `<think>...</think>` reasoning blocks across split tokens and emits a clean fallback if unclosed, fixing Turn #4's 18.4 s reasoning leak.
3. **Relaxed Fast-Path `rpm` & `speed` matching + STT `"R. P. N"` repair** (`DeterministicIntentRouter.swift`): normalizes `"r. p. n"` / `"r p m"` / `"rpms"` → `"rpm"` before word matching and handles conversational filler (`"Hi, can you tell me what is my bikes RPM?"`, `"current speed please"`) while guarding compound multi-metric queries.

---

## 5. Critical Technical Gotchas (Do Not Regress)
1. **Keep `systemPrompt` static for prefix caching**: Never inject live OBD2 values into `LLMConfig.systemPrompt` (that busts `LlamaLFM3Backend`'s `cachedStateBytes` and forces a ~1.5–2 s re-prefill). Always inject `LIVE BIKE STATUS` / `LAST Xs STATS` / `RECENT SAVED RIDES` via `turnContext` inside the user prompt.
2. **Metal `Error 6` lock safety**: Never invoke `LlamaLFM3Backend` with `n_gpu > 0` while backgrounded/locked. Always quiesce via `unload()` + `llama_synchronize` before suspending or switching to `n_gpu = 0`.
3. **CallKit vs `StreamingAudioPlayer` ownership**: In `ENT On-Demand`, `VoiceSessionCoordinator` owns `AVAudioSession` activation/deactivation; pass `configureAudioSession: false` into `STTSession.startRecording` and `TTSSession.openLiveStream`. Always wait `~250 ms` acoustic tail after `player.waitUntilDrained()` before reopening mic.
4. **`StreamingAudioPlayer` lock ordering**: Never call `engine.inputNode.removeTap(onBus: 0)` while holding `self.lock` (`NSRecursiveLock`).
5. **`ORT: 1T` & `MicMeterState`**: Keep `MOONSHINE_ORT_SINGLE_THREAD=1` and keep high-frequency meter state isolated to leaf views (`MicMeterBarView`) so SwiftUI never runs 10 Hz full-screen diffs.
6. **Honda Keychain & Ignition Reconnect**: Keep `NeuroTorq.HondaBTU` Keychain service and `NeuroTorq.HondaBTU.central` / `NeuroTorq.OBD2.central` restoration IDs unchanged. Cold launch must stay `Off` unless CoreBluetooth state restoration wakes the app.

---

## 6. Lean UI Implementation Plan (Next Coding Session)

### Problem With Current Prototype UI
The current `RidePipelineView` (`~605` lines) and `ContentView` (`4` tabs) expose all lab/benchmark controls (`4 MetricTiles`, `Zero-GPU` / `Fast Metal` / `Load All`, `Auto-Switch`, `Audio Mode`, `Session Policy`, `MicGateControlStrip`, raw debug footers, plus separate `Lab` and `STT Bench` tabs) directly on the primary riding surface. For daily motorcycle use and background/foreground CPU efficiency, the primary UI should be ultra-lean, glove-friendly, and free of constant layout churn.

### Target Information Architecture (2 Primary Tabs + Sheets)

#### Tab 1 — `Ride` (`LeanRideView.swift`, replaces `RidePipelineView` as primary screen)
1. **Top Status Pill (`CompactBikeHeaderView`)**:
   - Single compact capsule bar: `[CB350RS dot + state]` · `[OBD2 dot + Hz/Reconnect]` · `[Voice Phase pill (`ENT Ready` / `Follow-Up 8s` / `Gated` / `Off`)]`
   - Top-right toolbar:
     - **Settings (`gearshape`)** → opens `VoiceAndComputeSettingsSheet`
     - **Prompt (`text.bubble`)** → opens `SystemPromptSheet`
     - **Overflow (`ellipsis.circle`)** → Copy MD report, Clear conversation, Open Developer Lab
2. **Glanceable Bike Strip (`GlanceTelemetryStrip`, shown when OBD2/Mock active)**:
   - 4 oversized high-contrast monospaced readouts in one horizontal row: **RPM**, **km/h**, **Oil °C**, **Fuel L / Range km** (observing `telemetry.uiTick` only inside this leaf view so the rest of `RideView` does not re-render at 5 Hz).
   - Quick `"REC"` indicator if CSV ride logging is active.
3. **First-Run Setup Banner (shown only when models are missing on disk)**:
   - Single clean card (`"Download Voice Stack (~1.2 GB)"` + progress bar) so a fresh install requires zero trips to the `Lab` tab.
4. **Minimal Conversation Feed (`LeanTurnListView`)**:
   - Shows live partial STT / streaming reply bubble when active, plus clean user/assistant cards (`TTFA` badge only in compact `caption2`; hide verbose `TTFT`/`tok/s`/`MB` breakdowns unless a `Show Timing Details` dev toggle is enabled).
5. **Bottom Glove-Friendly Action Dock (`RideActionDock`)**:
   - Oversized primary button (`minHeight >= 56`): **Start Ride Voice** / **Stop Ride Voice** (with color-coded state: Green = Ready/Start, Blue = Listening/Follow-Up, Red = Stop).
   - Attached secondary button (shown dynamically):
     - In `ENT On-Demand` when armed: **Ask (ENT)** / **Cancel**
     - In `Always-On Gated`: **Mute / Unmute** (or **Mic Only** when Ride Voice is off)
     - While speaking/generating: **Stop Speaking** barge-in button.

#### Tab 2 — `Bike & Rides` (`BluetoothTelemetryView.swift`, streamlined)
1. **Bike Connections Card**: Honda BTU enable + Phone mode + Auto-Phone mode; OBD2 quick connect / scan sheet / Mock toggle.
2. **Tank & Ride Recording Card**: Fuel model (`OLS` / `Speed-Density`), Tank gauge + Refill, `Start / Stop CSV Ride`.
3. **Saved Rides List**: Distance, duration, avg km/L, Share CSV (`ShareLink`), swipe-to-delete.
4. **Collapsed `Diagnostics` Sheet (`BikeDiagnosticsSheet`)**: Moves Raw ELM327 console, full PID table (`supportedPids`), and Honda 10-packet hex trace out of the main scroll view behind one `"Diagnostics"` button.

#### Sheets & Optional Developer Lab
- **`VoiceAndComputeSettingsSheet`** (opened from `Ride` gear button):
  - Compute preset (`Zero-GPU` vs `Fast Metal`), **`Auto-Switch GPU↔CPU`** toggle, `Auto-Load on Launch` toggle
  - **`Audio Mode` (`Always-On Gated` vs `ENT On-Demand`)**, `Session Policy` (`Automatic` / `CallKit HFP` / `Direct`), **`8s Follow-Up Window`** toggle, `A2DP TTS` toggle
  - `RMS Gate` mode / dB slider / `+6 dB RPM Boost` / `ORT 1T`
  - **`Developer Lab` toggle** (reveals `Lab` + `STT Bench` sheet/tab for `two_cities.wav` sweeps & individual component testing).

### Implementation Phases for Next Session
1. **Phase 1 — Extract Sheets (`VoiceAndComputeSettingsSheet`, `BikeDiagnosticsSheet`)**: Move all tuning/debug controls out of `RidePipelineView` & `BluetoothTelemetryView` with zero behavior change.
2. **Phase 2 — Build `LeanRideView` + Leaf Observers**: Isolate `GlanceTelemetryStrip` (`telemetry.uiTick`), `MicMeterBarView` (`stt.micMeter`), and `CompactBikeHeaderView` (`honda.snapshot`) into leaf structs so 5 Hz OBD2 and 10 Hz audio updates never re-layout the conversation feed or action dock.
3. **Phase 3 — First-Run Download & Auto-Load Flow**: Add a one-tap `"Download & Prepare All"` helper on `AppContainer` so missing GGUF/Moonshine/Phonon assets download cleanly from the `Ride` screen without entering `Lab`.
4. **Phase 4 — Verify & Benchmark**: Confirm `xcodebuild` Debug + Release builds, run `NeuroTorqV1Tests` on unlocked iPhone 16, and profile `Time Profiler` (`ui_main` CPU < 3% FG, < 0.5% idle) + test 8s CallKit follow-up + Fast-Path + `<think>` guard on the bike.

---

## 7. Remaining Feature Backlog (Post-Lean-UI)
1. **Dynamic Navigation Keyterms (`NavSnapshot` + `NavKeytermStore`)**: Pruned ~35 location-aware keyterms pushed via `STTSession.applyDynamicKeyterms` as route/POIs advance (`state.md` in `voice-agent-lab`).
2. **Phonon Cold-Start Warmup**: Synthesize 1 tiny silent/dummy phrase during `PhononTTSBackend.load()` to eliminate cold Turn-1 latency bump.
3. **Expand Fast-Path Compound / Unit Coverage**: Handle compound bike queries (e.g. `"speed and RPM"`, `"coolant and oil temp"`) directly in `DeterministicIntentRouter` and tune `keyterm_boost` for `"Highway Dhaba 44"` / `"last ride"`.
