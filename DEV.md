# NeuroTorq — Development & Operations Guide

Reproducible setup, signing, build/test commands, desk simulation, profiling, and troubleshooting. For AI coding agent operating rules and critical invariants, see [`AGENTS.md`](AGENTS.md). For system structure, see [`ARCHITECTURE.md`](ARCHITECTURE.md).

---

## 1. System Requirements

| Requirement | Supported / Notes |
|---|---|
| Host OS | macOS (`arm64` / Apple Silicon recommended; verified with Xcode `27.3` / `27C47`). |
| IDE / Toolchain | Xcode with iOS SDK (`Swift 5.0` language mode; `xcodegen` is **not** used). Full `wholemodule` Release builds currently emit Swift 6 concurrency-readiness warnings only for untouched `lock()`/`unlock()` calls in `MoonshineTTSBackend.swift` and `PhononTTSBackend.swift`. |
| Target Platform | **iOS `17.0+` physical iPhone required.** The installed `Frameworks/llama.xcframework` contains `ios-arm64` + `macos-arm64_x86_64` with **no `ios-arm64-simulator` slice**. |
| Recommended Device | iPhone with 8 GB RAM and Neural Engine (profiled on iPhone 16 / `A18`, iOS `27.3.1`). `com.apple.developer.kernel.increased-memory-limit` is enabled. |
| Apple Signing | Developer team capable of signing the entitlements in `NeuroTorqV1/NeuroTorqV1.entitlements` (free or paid). |
| Optional Hardware | ELM327 BLE OBD2 adapter + Honda CB350RS BTU. Not required for desk dev (Mock OBD2, Simulated GPS, and simulated `ENT` taps are built in). |
| Network | Required for first-run model downloads and Google Routes v2 / Places (New) REST calls. Core voice + OBD2 work offline once models are cached. |

---

## 2. Dependencies & Pinned Versions

### Swift Package Manager (`Package.resolved`)
- **`MoonshineVoice`** (`https://github.com/moonshine-ai/moonshine-swift.git` @ `0.1.6`) — streaming on-device STT (`small-streaming-en`, ORT single-threaded CPU).
- **`FluidAudio`** (`https://github.com/FluidInference/FluidAudio.git` @ `0.18.8`) — on-device TTS (`Phonon 31m`, Apple Neural Engine `fp16Fused`).

### Binary Framework (gitignored)
- **`Frameworks/llama.xcframework`** (`llama.cpp` **`b13721`**, Embed & Sign).
- Upstream archive pinned in [`scripts/setup-llama.sh`](scripts/setup-llama.sh):
  - `llama-b13721-xcframework.zip` (`sha256: 3028175c92adbabddf5838077d7ae15b2b970dbab0a6e6fc2aead3c74c92a4cf`).

### Runtime On-Device Models (downloaded on iPhone)
- **STT:** `Moonshine` `small-streaming-en` (cached via `ModelCache`).
- **LLM:** `LFM3-1.7B-QAD-Q4_0.gguf` (`~1.05 GB`) or `LFM3-1.7B-Q4_K_M.gguf` (`~1.10 GB`) from Hugging Face (`LiquidAI/LFM3-1.7B-GGUF`), saved to `Documents/Models/`. Optional built-in fallback: Apple `FoundationModels` on supported OS/devices.
- **TTS:** `Phonon 31m` (`ANE fp16Fused`, default voice `en_us_Easton`) downloaded/cached via `FluidAudio`.

---

## 3. First-Time Setup

### Step 1: Clone & Install `llama.xcframework`
```sh
git clone <your-repo-url> neurotorq-ai-v1
cd neurotorq-ai-v1
./scripts/setup-llama.sh               # Downloads b13721, verifies SHA-256 & Metal symbols
./scripts/setup-llama.sh --verify-only # Verifies existing Frameworks/llama.xcframework
./scripts/setup-llama.sh --force       # Re-downloads and replaces existing copy
```
`setup-llama.sh` confirms `Info.plist`, the `ios-arm64` slice, and presence of `GGML_METAL_NO_RESIDENCY` / `ggml_metal_rsets_init`.

### Step 2: Signing, Bundle ID & Entitlements
Project defaults in `NeuroTorqV1.xcodeproj`:
- `PRODUCT_BUNDLE_IDENTIFIER`: `com.ankit.neurotorq` (test target: `com.ankit.NeuroTorqV1Tests`)
- `DEVELOPMENT_TEAM`: `<YOUR_TEAM_ID>` (currently configured for the project owner's team in Xcode project settings)
- `CODE_SIGN_STYLE`: `Automatic`
- Entitlements (`NeuroTorqV1/NeuroTorqV1.entitlements`):
  - `com.apple.developer.kernel.increased-memory-limit = true`
  - `keychain-access-groups = $(AppIdentifierPrefix)com.ankit.neurotorq`

If building under a fork/different Apple account:
1. Change `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER` (plus the matching `keychain-access-groups` entry in `NeuroTorqV1.entitlements`).
2. Original owner: keep `com.ankit.neurotorq` unchanged so Honda BTU Keychain pairing is preserved.
3. Enable **Developer Mode** on the physical iPhone and trust the signing certificate.

### Step 3: Google API Key (Navigation & Places)
Direct `URLSession` REST calls require **both** APIs enabled on one Google Cloud key, restricted to your iOS Bundle ID:
- **Routes API** (`routes.googleapis.com`) — `TWO_WHEELER` turn-by-turn routing.
- **Places API (New)** (`places.googleapis.com`) — Autocomplete, Place Details, and Search Along Route.

Supply the key in either way (legacy identifier `GOOGLE_ROUTES_API_KEY` / **Routes API Key** sheet powers **both** APIs):
1. **In-app (recommended):** **Nav → key icon** → save to Keychain service `NeuroTorq.Navigation` (separate from `NeuroTorq.HondaBTU`).
2. **Build-time config (optional):**
   ```sh
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   # Set: GOOGLE_ROUTES_API_KEY = <YOUR_GOOGLE_API_KEY>
   ```
   `Config/Secrets.xcconfig` uses `#include? "Local.xcconfig"` so clean checkouts build without it. Never commit `Config/Local.xcconfig`.

Note: `GooglePlacesClient` defaults autocomplete to `languageCode: "en-IN"` and `includedRegionCodes: ["IN"]` (update if testing outside India).

### Step 4: Permissions & Background Modes (`NeuroTorqV1/Info.plist`)
- Usage strings: Bluetooth (`Always`, `Peripheral`), Location (`When In Use`, `Always And When In Use`), Microphone.
- Background modes: `bluetooth-central`, `audio`, `voip`, `location`.
- `UIFileSharingEnabled = YES` (ride CSVs under `Documents/neurotorq/rides/` are visible in the iOS Files app and via `ShareLink`).

---

## 4. Build, Install & Test Commands

Use [`scripts/dev.sh`](scripts/dev.sh) from the repo root (auto-detects a single connected physical iPhone, or set `NEUROTORQ_UDID=<DEVICE_UDID>`):

```sh
./scripts/dev.sh devices    # List connected physical/simulated devices
./scripts/dev.sh symbols    # Audit UI SF Symbols for iOS 17.0+ compatibility
./scripts/dev.sh check      # Verify llama.xcframework + SF Symbols + Debug build-for-testing (~6–15 s, no phone)
./scripts/dev.sh verify     # Symbols + XCTests + automatic signed Release reinstall
./scripts/dev.sh release    # Build & install signed Release only (retries once on transient CoreDevice 1011)
./scripts/dev.sh test       # XCTests only (prints warning: leaves Debug installed)
```

Equivalent raw `xcodebuild` commands:
```sh
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'generic/platform=iOS' -configuration Debug -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build-for-testing
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'id=<DEVICE_UDID>' -derivedDataPath .build/DerivedData -allowProvisioningUpdates test
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'id=<DEVICE_UDID>' -configuration Release -derivedDataPath .build/DerivedData -allowProvisioningUpdates build
xcrun devicectl device install app --device <DEVICE_UDID> .build/DerivedData/Build/Products/Release-iphoneos/NeuroTorqV1.app
```

### Release vs Debug & Physical-Device Constraints
- **`xcodebuild test` installs `Debug`** (`-Onone`), causing higher idle CPU and skewed power profiling. Always run `./scripts/dev.sh verify` (or follow `test` with `./scripts/dev.sh release`) before live rides or battery soaks.
- **Keep the iPhone unlocked and awake** during `xcodebuild test`: end-to-end execution takes `~17–20 s` incremental unlocked (`~0.2 s` unit suite), vs `2–7 min` or stalling if locked/cold.
- **Do not run simulator builds:** `llama.xcframework` lacks an `ios-arm64-simulator` slice; use `generic/platform=iOS` for compile checks.

---

## 5. Desk Testing Without a Bike

- **Mock OBD2:** **Bike & Rides → Mock Ride** (`~5 Hz` synthetic RPM, speed, MAP, TPS, oil temp). Note: **Auto-Record Ride CSV** intentionally ignores Mock mode (`!isMockMode`); disconnecting real OBD2 auto-stops and finalizes CSVs, while stopping navigation alone does not.
- **Simulated Navigation:** **Nav** tab → choose a **Mumbai Ride Preset** (or search a destination) → **Simulate** (speed slider, scrub bar, `+80 m` off-route injector, **Test Alt** 6-min faster route banner).
- **Simulated `ENT` Tap:** **Bike & Rides → Diagnostics → Simulate ENT Tap** (calls `triggerVoice()` directly, bypassing `honda.allowTap`).
- **Component Lab:** **Voice & Compute → Developer Lab** (or **Ride → `⋯` → Open Developer Lab**) for isolated STT/LLM/TTS tests and `two_cities.wav` benchmark sweeps.

---

## 6. Profiling Workflow

- Always profile a signed **Release** build over wireless CoreDevice (no USB charging heat).
- Capture with `xcrun xctrace` (`Power Profiler`, `Time Profiler`, `SwiftUI`, `Audio System Trace`, `Leaks`).
- To export **`Leaks`** or **`Allocations → Statistics`** XML programmatically, query the **track** XPath rather than `/data/table`:
  ```sh
  xcrun xctrace export --input <path/to/run.trace> \
    --xpath '/trace-toc/run[@number="1"]/tracks/track[@name="Leaks"]/details/detail[@name="Leaks"]'
  xcrun xctrace export --input <path/to/run.trace> \
    --xpath '/trace-toc/run[@number="1"]/tracks/track[@name="Allocations"]/details/detail[@name="Statistics"]'
  ```
- Save new profiling write-ups under `docs/benchmarks/` (keep raw `.trace` bundles outside Git). See [`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md) for baseline scenarios `S1`–`S6`.

---

## 7. Google REST Request Constraints

Required to avoid HTTP 400/403 or localized non-English turn instructions:
- Send `X-Ios-Bundle-Identifier` matching `Bundle.main.bundleIdentifier` (otherwise iOS-restricted keys return HTTP 403).
- Send `languageCode: "en-IN"` (omitting returns regional non-English instructions such as Assamese in India).
- Never send `NARROW_ROAD_INFO_ON_POLYLINE` with `TWO_WHEELER`.
- Never send `optimizeWaypointOrder` with `FLYOVER_INFO_ON_POLYLINE`.
- Omit `computeAlternativeRoutes` when intermediate waypoints exist.
- Handle omitted proto3 `0` indices when decoding Routes v2 responses.
- Always send `travelMode: "DRIVE"` inside Places API (New) `searchAlongRouteParameters` (non-`DRIVE` returns HTTP 400).
- Guard `CLLocationManager.startUpdatingLocation()` behind authorization status.

---

## 8. Troubleshooting

| Symptom | Cause & Fix |
|---|---|
| Simulator build fails (`missing llama slice`) | Local `llama.xcframework` only targets `ios-arm64` + `macos-arm64_x86_64`. Use `./scripts/dev.sh check` (`generic/platform=iOS`) or a physical iPhone UDID. |
| `Missing framework 'llama.xcframework'` or symbol check fails | Run `./scripts/setup-llama.sh` (or `--force` to replace a mismatched binary). |
| Google Routes / Places returns **HTTP 403** | API key missing `Routes API` or `Places API (New)`, or iOS bundle-ID restriction doesn't match `X-Ios-Bundle-Identifier`. |
| Places Search Along Route returns **HTTP 400** | Ensure `routingParameters.travelMode` stays `"DRIVE"`. |
| Autocomplete returns no results outside India | `GooglePlacesClient` hard-filters `includedRegionCodes: ["IN"]`. |
| `xcodebuild test` hangs / takes minutes | Physical iPhone is locked or asleep. Unlock and keep awake during tests. |
| `CoreDeviceError 1011` on wireless install | Device transiently unreachable; retry `./scripts/dev.sh release` (script retries once automatically). |
| High idle CPU during a ride / soak | Confirm signed **Release** is installed (`./scripts/dev.sh release`), not **Debug** left by `xcodebuild test`. |
| Lock/background compute concerns | Idle Metal weights always unload on backgrounding. With `Auto-Switch GPU↔CPU` **ON**, armed/recording Metal drops to CPU on lock (with a 5 s opt-in Metal prompt on unlock). With it **OFF**, armed Ride Voice runs CPU-only from the start (no Metal lock crash). |
| Honda BTU won't auto-reconnect after fork | Bundle ID / Keychain access group changed; re-pair once under the new bundle ID. |
| No origin GPS fix when starting navigation | Grant Location permission via the **Nav** tab prompt (or iOS Settings); pending routes auto-resume after tapping **Allow**. |

---

## 9. Hygiene Checks

```sh
git status -s    # Confirm Config/Local.xcconfig, Frameworks/, and raw CSVs stay out of Git
git diff --stat  # Review scope before committing
```
