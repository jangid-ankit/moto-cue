# NeuroTorq v1 (`neurotorq-ai-v1`)

Pure-Swift iOS motorcycle riding voice assistant combining:
- **On-device 3-chip voice pipeline:** `MoonshineVoice` (`small-streaming-en`, CPU `1T ORT`) + `LFM3-1.7B` GGUF (`llama.cpp` `b13721`, Metal GPU or `n_gpu=0` CPU) + `FluidAudio` `Phonon 31m` (`ANE fp16Fused`) over a single duplex `StreamingAudioPlayer`.
- **Native CoreBluetooth bike integration:** Honda CB350RS handlebar `ENT` switch (`HondaBTUManager`, RSA-1024 + AES-ECB + Keychain) and ELM327 BLE OBD2 polling (`OBD2Manager`, `ELM327Session`, background-safe `OBD2RideLogger`).
- **Two-wheeler navigation & live cluster:** Direct REST `GoogleRoutesClient` (`TWO_WHEELER`) + `GooglePlacesClient` (address autocomplete, Place Details, and Search Along Route), proactive spoken cues, and a landscape `LiveConsoleView` instrument cluster.

---

## Documentation

| Doc | Contents |
| :--- | :--- |
| [`dev.md`](dev.md) | System requirements, dependencies, `llama.xcframework` & Google API key setup, build/test commands, coding agent workflow, and troubleshooting. |
| [`ui.md`](ui.md) | Complete catalog of screens, tabs, sheets, banners, controls, and user flows (including Mermaid navigation map). |
| [`state.md`](state.md) | Current repo status, verified XCTest count, CPU/power profiling results, roadmap, and critical technical invariants. |

---

## Key Features

### 1. Voice Pipeline & Audio Modes (`VoiceEngineMode`)
- **Always-On Gated (`alwaysOnGated`):** Continuous duplex `AVAudioEngine` with RMS silence gate (`400 ms` pre-roll, `1.2 s` holdover), `1T ORT` (`MOONSHINE_ORT_SINGLE_THREAD=1`), OBD2 `+6 dB` running-engine compensation, and automatic interruption/route/format recovery. Honda `ENT` taps accept faster alternate routes, interrupt nav cues, barge in, or toggle mic mute.
- **ENT On-Demand (`entOnDemand`):** Zero idle mic drain (`AVAudioSession` deactivated between turns so A2DP music resumes). Short `ENT` taps run single turns through `VoiceSessionCoordinator` (`Automatic`, `CallKit HFP`, or `Direct` + optional A2DP TTS) with an 8 s speech window and optional 8 s follow-up window.
- **Ride Voice & Auto-Record CSV:** Arms the stack with background `ENT` reconnection across ignition brownouts. Optional **Auto-Record Ride CSV** toggle starts logging automatically when OBD2 begins polling or when navigation starts while OBD2 is polling.

### 2. Compute Auto-Switch & Background Safety
- **Auto-Switch GPU ↔ CPU:** Runs `LFM3-1.7B` on Metal GPU (`n_gpu=99`) when unlocked in foreground. On real background/lock (ignoring transient overlays like Control Center), it **unloads Metal when idle** and **switches to CPU (`n_gpu=0`) when armed or recording** to prevent Metal `Error 6`.
- Returning to foreground displays a **5-second opt-in Metal banner** (`MetalSwitchPromptBanner`) instead of auto-reloading Metal unexpectedly — ignore or dismiss to stay on CPU.

### 3. `<1 ms` Deterministic Fast-Path & Ephemeral Context
- `DeterministicIntentRouter` handles high-frequency queries directly into Phonon TTS without waking the LLM: utility (`current_time`), navigation (`nav_distance_left`, `nav_eta`, `nav_next_turn`, `nav_repeat`, `nav_reroute`, mute/avoid commands), telemetry/rides (`rpm`, `speed`, `throttle`, `oil_temp`, `iat`, `map`, `fuel`, `efficiency`, `diagnostics`, `ride_distance`, `ride_avg_rpm`, `ride_avg_speed`, `ride_max_speed`, concise `ride_summary`, `past_rides_summary`), and standalone filler suppression.
- Complex, trend, or analytical queries inject `LIVE BIKE STATUS` (reporting `"engine idling"` when `rpm > 0 && speed < 2`), `NAVIGATION_JSON`, `POIS_*`, `LAST Xs STATS`, and `RECENT SAVED RIDES` ephemerally via `turnContext` so the static `systemPrompt` KV + short-conv prefix stays cached.

### 4. Navigation & Landscape Live Console
- **Destination Search:** Google Places Autocomplete (New) with `en-IN` bias, session tokens, Place Details coordinate lookup, Location permission banner with auto-resume after **Allow**, `8 s` origin GPS wait, keyboard dismissal controls, and `lat,lng` / Mumbai preset fallbacks.
- **Along-Route Intelligence:** Search Along Route (`fuel` with brand filters, `mechanic`, `hospital`, `cafe`, `food`, `mall`, `restroom`), `10-min` route cache, flyover/jam/curve alerts, `10 s` Honda `ENT` faster-route confirmation, and `20 s` TTL proactive cue deferral.
- **Live Console:** Landscape OLED-black (or daylight) instrument cluster with 24-segment RPM shift bar, hero speed (`ECU`/`GPS`/`SIM`), fuel economy + range risk badge, nav strip + cached next POI pill + one-tap nav mute, `5.5 s` ephemeral voice caption, and resettable trip counters.

---

## Quick Build & Test

- **Platform:** iOS `17.0+` **physical iPhone required** (`Frameworks/llama.xcframework` contains `ios-arm64` + `macos-arm64_x86_64`, no simulator slice).
- **Bundle ID:** `com.ankit.neurotorq` (preserves Honda BTU Keychain pairing under `$(AppIdentifierPrefix)com.ankit.neurotorq`).
- **Prerequisites:** Place `llama.xcframework` (`b13721`) under `Frameworks/` and configure a Google Cloud key (`Routes API` + `Places API (New)`) in-app or via gitignored `Config/Local.xcconfig`. See [`dev.md`](dev.md) for full setup.

```sh
# Fast compile check (UI/layout edits, no device signing)
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'generic/platform=iOS' -configuration Debug -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build-for-testing

# Signed Release install on physical iPhone
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'id=<UDID>' -configuration Release -derivedDataPath .build/DerivedData -allowProvisioningUpdates build
xcrun devicectl device install app --device <UDID> .build/DerivedData/Build/Products/Release-iphoneos/NeuroTorqV1.app

# Unit test suite (44 tests) on unlocked physical iPhone
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'id=<UDID>' -derivedDataPath .build/DerivedData -allowProvisioningUpdates test
```
