# Developer Guide (`dev.md`)

Guide for setting up, building, testing, and extending **`neurotorq-ai-v1`** — a pure-Swift iOS motorcycle riding voice assistant combining on-device speech/LLM/TTS, native CoreBluetooth telemetry (OBD2 + Honda CB350RS handlebar `ENT` switch), and turn-by-turn navigation.

For current session status, profiling benchmarks, and roadmap context, see [`state.md`](state.md). For a quick architectural summary, see [`README.md`](README.md).

---

## 1. System Requirements & Platforms

| Requirement | Supported / Notes |
| :--- | :--- |
| **Host OS** | macOS (`arm64` / Apple Silicon recommended; verified on macOS with Xcode `27.3` / `27C47`). |
| **IDE / Toolchain** | Xcode with iOS SDK (`Swift 5.0` language mode; `xcodegen` is **not** used). Full `wholemodule` Release builds emit Swift 6 concurrency-readiness warnings only for untouched `lock()`/`unlock()` calls in `MoonshineTTSBackend.swift` and `PhononTTSBackend.swift`. |
| **Target Platform** | **iOS `17.0+`** physical iPhone (**Simulator is not supported** — `Frameworks/llama.xcframework` contains only `ios-arm64` and `macos-arm64_x86_64`, with no `ios-arm64-simulator` slice). |
| **Recommended Device** | iPhone with 8 GB RAM and Neural Engine (developed/verified on iPhone 16 / `A18`, iOS `27.3.1`). Increased memory limit entitlement (`com.apple.developer.kernel.increased-memory-limit`) is enabled. |
| **Apple Signing** | Apple Developer account (free or paid team) capable of signing for a physical iPhone with the entitlements in `NeuroTorqV1/NeuroTorqV1.entitlements`. |
| **Hardware (Optional)** | ELM327 BLE OBD2 adapter + Honda CB350RS BTU handlebar controller. **Not required for desk dev** — the app includes Mock OBD2 (`~5 Hz`), Simulated GPS playback, and on-screen simulated `ENT` taps. |
| **Network (First Run & Nav)** | Required to download on-device STT/LLM/TTS models into app storage and to call Google Routes API v2 / Places API (New). Core voice + OBD2 + telemetry work offline once models are cached. |

---

## 2. Dependencies

### Swift Package Manager (resolved automatically by Xcode)
Pinned in `NeuroTorqV1.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`:
- **`MoonshineVoice`** (`https://github.com/moonshine-ai/moonshine-swift.git` @ `0.1.6`) — streaming on-device STT (`small-streaming-en`, ORT single-threaded CPU).
- **`FluidAudio`** (`https://github.com/FluidInference/FluidAudio.git` @ `0.18.8`) — on-device TTS (`Phonon 31m`, Apple Neural Engine `fp16Fused`).

### Binary Framework (NOT committed to Git)
- **`Frameworks/llama.xcframework`** (`llama.cpp` `b13721`, Embed & Sign) — ignored via `.gitignore`.
  - Required slices: `ios-arm64` (and optionally `macos-arm64_x86_64`).
  - Place it at:
    ```text
    Frameworks/llama.xcframework
    ```
  - Without this framework, the project will not build. Run `./scripts/setup-llama.sh` to download the pinned `llama.cpp` `b13721` release zip, verify its SHA-256, extract `Frameworks/llama.xcframework`, and confirm the `ios-arm64` slice contains `GGML_METAL_NO_RESIDENCY` / `ggml_metal_rsets_init`.

### On-Device Models (downloaded at runtime on the iPhone)
- **STT:** `Moonshine` `small-streaming-en` (cached via `AssetDownloader` / `ModelCache`).
- **LLM:** `LFM3-1.7B-QAD-Q4_0.gguf` (`~1.05 GB`) or `LFM3-1.7B-Q4_K_M.gguf` (`~1.10 GB`) from Hugging Face (`LiquidAI/LFM3-1.7B-GGUF`), saved to `Documents/Models/`. Optional built-in fallback: Apple `FoundationModels` on supported OS/devices.
- **TTS:** `Phonon 31m` (`ANE fp16Fused`, voice `en_us_Easton`) downloaded/cached via `FluidAudio`.

---

## 3. First-Time Setup

### Step 1: Clone & install `llama.xcframework`
```sh
git clone <your-repo-url> neurotorq-ai-v1
cd neurotorq-ai-v1
./scripts/setup-llama.sh           # Downloads b13721, verifies SHA-256 & symbols
./scripts/setup-llama.sh --verify-only
```

### Step 2: Configure Signing & Bundle ID
Open `NeuroTorqV1.xcodeproj` in Xcode (or edit build settings if forking):
- Current project defaults:
  - `PRODUCT_BUNDLE_IDENTIFIER`: `com.ankit.neurotorq` (test target: `com.ankit.NeuroTorqV1Tests`)
  - `DEVELOPMENT_TEAM`: `535MB94MSY`
  - `CODE_SIGN_STYLE`: `Automatic`
  - Entitlements: `NeuroTorqV1/NeuroTorqV1.entitlements` (`com.apple.developer.kernel.increased-memory-limit`, `keychain-access-groups: $(AppIdentifierPrefix)com.ankit.neurotorq`)
- **If building under your own Apple account/fork:**
  1. Change `DEVELOPMENT_TEAM` to your team ID.
  2. Change `PRODUCT_BUNDLE_IDENTIFIER` (and the `keychain-access-groups` entry in `NeuroTorqV1.entitlements`) if `com.ankit.neurotorq` is unavailable.
  3. **If you are the original owner:** keep `com.ankit.neurotorq` unchanged so existing Honda BTU Keychain pairing is preserved.
  4. Enable Developer Mode on your iPhone and trust the developer certificate if needed.

### Step 3: Configure Google Maps API Key (for Navigation & Address Search)
The app uses **direct `URLSession` REST calls** (no Google Maps/Places SDK) to:
- **Routes API v2** (`routes.googleapis.com`) — turn-by-turn `TWO_WHEELER` routing
- **Places API (New)** (`places.googleapis.com`) — destination **Autocomplete**, **Place Details**, and **Search Along Route**

Enable **both** `Routes API` and `Places API (New)` on your Google Cloud API key. Restrict the key to your iOS Bundle ID (default: `com.ankit.neurotorq`). Note that the in-app sheet (**Routes API Key**) and build variable (`GOOGLE_ROUTES_API_KEY`) retain the legacy name for compatibility, even though this single key powers **both** APIs. `GooglePlacesClient` also defaults autocomplete to `languageCode: "en-IN"` and `includedRegionCodes: ["IN"]` (update if testing outside India).

You have two ways to supply the key:
1. **In-app (recommended for testing):** Open the **Nav** tab → tap the key icon (top right) → paste your key. It is stored securely in iOS Keychain under service `NeuroTorq.Navigation` (separate from Honda pairing under `NeuroTorq.HondaBTU`).
2. **Build-time config (optional):**
   ```sh
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   # Edit Config/Local.xcconfig:
   # GOOGLE_ROUTES_API_KEY = <your-key>
   ```
   `Config/Secrets.xcconfig` uses `#include? "Local.xcconfig"`, so clean checkouts build safely without it. **`Config/Local.xcconfig` is gitignored — never commit real API keys.**

### Step 4: Permissions & Background Modes
Already declared in `NeuroTorqV1/Info.plist`:
- **Usage strings:** Bluetooth (`Always` & `Peripheral`), Location (`When In Use` & `Always And When In Use`), Microphone.
- **Background modes:** `bluetooth-central`, `audio`, `voip`, `location`.
- **File Sharing:** `UIFileSharingEnabled = YES` (recorded ride CSVs are accessible via the iOS Files app and `ShareLink` in the **Bike & Rides** tab).

---

## 4. Build, Install & Test Commands

Run all commands from the repository root. Prefer `./scripts/dev.sh` so SF Symbol checks, `llama.xcframework` verification, and Release restoration happen automatically:

```sh
# 1. List connected physical/simulated devices
./scripts/dev.sh devices

# 2. Fast compile check + xcframework verify + iOS 17 SF Symbol audit (~6 s, no signing)
./scripts/dev.sh check

# 3. Run unit test suite (unlocked physical iPhone) AND immediately restore Release
#    (or run './scripts/dev.sh test' alone — it prints a loud Debug-installed warning)
./scripts/dev.sh verify

# 4. Signed Release build + install on physical iPhone (recommended for rides & profiling)
./scripts/dev.sh release
```

Equivalent raw `xcodebuild` commands (e.g. if overriding flags; pass `NEUROTORQ_UDID=<UDID>` to `./scripts/dev.sh` when multiple physical iPhones are attached):
```sh
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'generic/platform=iOS' -configuration Debug -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build-for-testing
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'id=<DEVICE_UDID>' -derivedDataPath .build/DerivedData -allowProvisioningUpdates test
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'id=<DEVICE_UDID>' -configuration Release -derivedDataPath .build/DerivedData -allowProvisioningUpdates build
xcrun devicectl device install app --device <DEVICE_UDID> .build/DerivedData/Build/Products/Release-iphoneos/NeuroTorqV1.app
```

### Desk Testing Without a Bike
- **Mock OBD2:** **Bike & Rides** tab → **Mock Ride** (`~5 Hz` synthetic RPM, speed, MAP, TPS, oil temp).
- **Navigation Simulation:** **Nav** tab → pick a **Mumbai Ride Preset** (or search a destination) → **Simulate** (speed slider, scrub bar, `+80 m` off-route injector, **Test Alt** route prompt).
- **Voice Pipeline / Developer Lab:** Settings (`Voice & Compute`) → toggle **Developer Lab** to reveal the standalone STT/LLM/TTS lab and benchmark sweeps.
- **CSV Recording:** Toggle **Auto-Record Ride CSV** in **Voice & Compute** Settings or on the **Bike & Rides** tab to log automatically when real (non-Mock) OBD2 begins polling or when navigation starts while real OBD2 is polling. Disconnecting OBD2 auto-stops and finalizes the CSV; stopping navigation alone does not.

---

## 5. Repository Layout

```text
neurotorq-ai-v1/
├── README.md                                # Short project overview
├── dev.md                                   # This developer & agent guide
├── ui.md                                    # Complete screen, sheet, control & user-flow catalog
├── state.md                                 # Live handoff state, profiling metrics, roadmap
├── Config/
│   ├── Secrets.xcconfig                     # Committed wrapper (#include? "Local.xcconfig")
│   └── Local.xcconfig.example               # Template for gitignored Local.xcconfig
├── Frameworks/
│   └── llama.xcframework/                   # Gitignored binary dependency (ios-arm64)
├── NeuroTorqV1.xcodeproj/
├── NeuroTorqV1/
│   ├── Info.plist                           # Background modes, usage strings, GOOGLE_ROUTES_API_KEY
│   ├── NeuroTorqV1.entitlements             # Increased memory limit + Keychain access group
│   ├── Assets.xcassets/                     # Adaptive AccentColor (Light / Dark)
│   ├── Resources/two_cities.wav             # Deterministic STT WAV benchmark fixture
│   ├── App/                                 # AppDelegate (BLE restoration, orientation), AppContainer
│   ├── BLE/
│   │   ├── Honda/                           # HondaCrypto, HondaENT, HondaBTUManager
│   │   └── OBD2/                            # ELM327Session, OBD2RideLogger, OBD2Manager
│   ├── Telemetry/                           # TelemetryModels, TelemetryRingBuffer, DeterministicIntentRouter,
│   │                                        # RideStorage, HondaBTUStore, TelemetryStore
│   ├── Navigation/                          # NavigationModels, PolylineDecoder, GoogleRoutesClient,
│   │                                        # GooglePlacesClient, RoutePOIModels, RouteGeometry,
│   │                                        # NavigationEngine, NavigationStore
│   ├── Voice/                               # STTSession, LLMSession, LlamaLFM3Backend, FoundationModelsBackend,
│   │                                        # TTSSession, PhononTTSBackend, MoonshineTTSBackend,
│   │                                        # StreamingAudioPlayer, CallKitSessionController,
│   │                                        # VoiceSessionCoordinator, RideVoiceCoordinator
│   └── UI/                                  # AppTheme, ContentView, LeanRideView, LiveConsoleView,
│                                            # NavigationLabView, BluetoothTelemetryView, BikeDiagnosticsSheet,
│                                            # VoiceAndComputeSettingsSheet, SharedVoiceComponents, ComponentLabView
└── NeuroTorqV1Tests/                        # Pure unit tests (no live BLE/mic/REST required)
    ├── HondaBTUTests.swift
    ├── OBD2ManagerTests.swift
    ├── TelemetryAndVoicePolicyTests.swift
    ├── NavigationTests.swift
    └── Fixtures/                            # JSON fixtures for Routes & Places APIs
```

---

## 6. Coding Agent Workflow

This repo is structured for fast, safe collaboration with AI coding agents (Antigravity, Claude Code, Codex, Cursor, etc.).

### Recommended Session Loop
1. **Start by reading `state.md`** (and this file on first setup). `state.md` tracks the current baseline, verified test count, profiling findings, and known technical gotchas.
2. **Keep changes scoped & pure:** Put new routing, geometry, parsing, state-machine, and policy logic in pure Swift types/enums (`DeterministicIntentRouter`, `NavigationEngine`, `RideVoicePolicy`, `StackLoadPlan`, `OBDFuelEstimator`) so they remain unit-testable without hardware.
3. **Add unit tests alongside logic fixes** in `NeuroTorqV1Tests/` (mock `URLSession` via the injected `dataLoader` closure on `GoogleRoutesClient` / `GooglePlacesClient`; use temp directories for `RideStorage` / `OBD2RideLogger`).
4. **Verify efficiently:**
   - Pure UI/layout edits → `build-for-testing` on `generic/platform=iOS` (`CODE_SIGNING_ALLOWED=NO`).
   - Logic/model/policy batches → run `xcodebuild test` **once per batch** on an unlocked physical iPhone.
   - Before handing the phone back for a real ride or battery soak → reinstall **Release** (`xcodebuild test` leaves **Debug** installed).
5. **Update `state.md`** at the end of a session with what changed, current XCTest count, and any remaining caveats.

### Critical Invariants (Canonical Reference — Do Not Break)
1. **Static `systemPrompt` for prefix caching:** Never interpolate live OBD2/nav/POI data into `LLMConfig.systemPrompt` — that busts `LlamaLFM3Backend`'s `cachedStateBytes` KV + short-conv prefix cache (`~1.5–2 s` re-prefill). Always inject `LIVE BIKE STATUS`, `NAVIGATION_JSON`, `POIS_*`, `LAST Xs STATS`, and `RECENT SAVED RIDES` ephemerally via `turnContext` (`BikePromptFormatter.buildEphemeralTurnContext`).
2. **Metal `Error 6` lock/background safety:** Never execute `LlamaLFM3Backend` with `n_gpu > 0` while backgrounded or locked; always quiesce via `unload()` + `llama_synchronize` before suspending or switching to `n_gpu = 0`. Acquire `LLMSession`'s shared `BackgroundTaskLease` synchronously on real background/lock notifications (`didEnterBackground`, `protectedDataWillBecomeUnavailable`, `scenePhase == .background`) and hold it until `isLoading == false && isSwitchingCompute == false && pendingRuntimeAction == nil`. Check `pendingRuntimeAction` before `prewarm()` so locking mid-load skips Metal prefill. Per `RideVoicePolicy`, **idle** resident/loading Metal weights always unload (`.unloadIdle`) on backgrounding even when `Auto-Switch GPU↔CPU` is OFF; **armed/recording** runs CPU-only from the start when `Auto-Switch` is OFF (`effectiveGpuLayers`) and drops to CPU on lock when ON; `shouldOfferMetalSwitchOnUnlock` (5 s `MetalSwitchPromptBanner`) requires `Auto-Switch` ON.
3. **`GGML_METAL_NO_RESIDENCY=1`:** Keep this env var set before `llama_backend_init()` in `LlamaLFM3Backend.swift` to avoid the Metal residency-set background CPU timer loop.
4. **Audio session ownership & proactive nav TTS arbitration:** In `ENT On-Demand`, `VoiceSessionCoordinator` owns `AVAudioSession` activation/deactivation; pass `configureAudioSession: false` to `STTSession.startRecording` and `TTSSession.openLiveStream`. Idle proactive nav cues briefly activate `.playback` / `.spokenAudio` with `[.duckOthers]` (never CallKit) and deactivate afterward; wait `~250 ms` acoustic tail after `player.waitUntilDrained()` before reopening the mic. Guard `speakProactiveNavigationCue` with `activeNavCueToken` so preempting turns, `stopRideVoice()`, or nav mute cancel cleanly without touching a new turn's session or mic mute state (`DeferredNavigationCueSlot` drops time-critical cues when busy and expires non-critical cues after `20 s`). Keep `StreamingAudioPlayer`'s interruption/route/reset/format recovery scoped to `configureAudioSession == true`, and never call `engine.inputNode.removeTap(onBus: 0)` while holding `self.lock` (`NSRecursiveLock`).
5. **SwiftUI 5 Hz isolation & `ORT: 1T`:** Keep high-frequency telemetry (`TelemetryDisplayClock`), mic meter (`MicMeterState`), and nav updates off root tab `@Published` graphs; observe them only in leaf views. Keep `MOONSHINE_ORT_SINGLE_THREAD=1`.
6. **CoreBluetooth & Keychain preservation:** Do not rename `NeuroTorq.HondaBTU`, `NeuroTorq.HondaBTU.central`, or `NeuroTorq.OBD2.central` restoration IDs. Cold launch must stay `Off` unless CoreBluetooth state restoration wakes the app.
7. **Google REST & Location guardrails:**
   - Always send `X-Ios-Bundle-Identifier` (matching `Bundle.main.bundleIdentifier`; otherwise iOS-restricted keys HTTP-403) and `languageCode: "en-IN"` (omitting returns regional non-English instructions such as Assamese in India). Guard `CLLocationManager.startUpdatingLocation()` behind authorization status.
   - Never send `NARROW_ROAD_INFO_ON_POLYLINE` with `TWO_WHEELER` or `optimizeWaypointOrder` with `FLYOVER_INFO_ON_POLYLINE`; omit `computeAlternativeRoutes` when intermediates exist; handle omitted proto3 `0` indices.
   - Always send `travelMode: "DRIVE"` in Places API (New) `searchAlongRouteParameters` (non-`DRIVE` returns HTTP 400).
   - Never commit `Config/Local.xcconfig`, API keys, or raw personal ride CSVs.
8. **Fast verification workflow:** Use `build-for-testing` on `generic/platform=iOS` (`~6 s`) for pure UI/layout edits. Run `xcodebuild test` (`17 s–7 min` end-to-end) only once per logic/model/policy batch on an unlocked physical iPhone, then reinstall **Release** before live rides or battery soaks.

### Useful Git & Hygiene Checks
```sh
git status -s                  # Ensure Config/Local.xcconfig and Frameworks/ stay out of git
git diff --stat                # Review scope before committing
```

---

## 7. Troubleshooting

| Symptom | Cause & Fix |
| :--- | :--- |
| Simulator build fails mentioning missing `llama` slice | `llama.xcframework` only ships `ios-arm64` + `macos-arm64_x86_64`. Build against `generic/platform=iOS` or a physical iPhone UDID. |
| `Missing framework 'llama.xcframework'` | Place `llama.xcframework` (`b13721`) at `Frameworks/llama.xcframework/`. |
| Google Routes / Places returns **HTTP 403** | API key is missing `Routes API` or `Places API (New)` in Google Cloud Console, or the key's iOS app restriction doesn't match `PRODUCT_BUNDLE_IDENTIFIER` (`X-Ios-Bundle-Identifier`). |
| Places Search Along Route returns **HTTP 400** | Ensure `routingParameters.travelMode` stays `"DRIVE"` (Places API New rejects `"TWO_WHEELER"` with `searchAlongRouteParameters`). |
| `xcodebuild test` hangs or takes several minutes | Physical iPhone is locked or screen turned off. Unlock the device and keep it awake during test execution. |
| High idle CPU during a ride / battery soak | Confirm you installed a **Release** build (not Debug from `xcodebuild test`). |
| Ride voice audio crashes / freezes when locking phone | Idle Metal weights always unload on backgrounding. With `Auto-Switch GPU↔CPU` **ON**, armed/recording Metal switches to CPU on lock (with a 5 s Metal prompt on unlock); with it **OFF**, armed Ride Voice runs CPU-only from the start (no Metal lock crash). |
| Honda BTU won't auto-reconnect after fork | Bundle ID / Keychain access group changed; re-pair Honda BTU once under the new bundle ID. |
| Navigation shows no origin GPS fix | Grant Location permission via the banner in the **Nav** tab (or iOS Settings); routing auto-resumes after tapping **Allow**. |
