# NeuroTorq v1 (`neurotorq-ai-v1`)

Pure-Swift iOS motorcycle riding voice assistant combining:
- **On-device 3-chip voice pipeline:** `MoonshineVoice` (`small-streaming-en`, CPU `1T ORT`) + `LFM3-1.7B` GGUF (`llama.cpp` `b13721`, `QAD-Q4_0` default / `Q4_K_M`, Metal GPU or `n_gpu=0` CPU; optional Apple `FoundationModels` fallback) + `FluidAudio` `Phonon 31m` (`ANE fp16Fused`) over a single duplex `StreamingAudioPlayer`.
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
- **Auto-Switch GPU ↔ CPU:** Runs `LFM3-1.7B` on Metal GPU (`n_gpu=99`) when unlocked in foreground. On real background/lock (ignoring transient overlays like Control Center), idle Metal weights **always unload** to prevent Metal `Error 6`. With `Auto-Switch` **ON**, armed or recording rides drop to CPU (`n_gpu=0`) on lock and show a **5-second opt-in Metal banner** (`MetalSwitchPromptBanner`) on foreground return (ignore or dismiss to stay on CPU). With `Auto-Switch` **OFF**, armed Ride Voice runs CPU-only from the start (no 5 s banner).

### 3. `<1 ms` Deterministic Fast-Path & Ephemeral Context
- `DeterministicIntentRouter` handles high-frequency queries directly into Phonon TTS without waking the LLM: utility (`current_time`), navigation (`nav_distance_left`, `nav_eta`, `nav_next_turn`, `nav_repeat`, `nav_reroute`, mute/avoid commands), telemetry/rides (`rpm`, `speed`, `throttle`, `oil_temp`, `iat`, `map`, `fuel`, `efficiency`, `diagnostics`, `ride_distance`, `ride_avg_rpm`, `ride_avg_speed`, `ride_max_speed`, concise `ride_summary`, `past_rides_summary`), and standalone filler suppression.
- Complex, trend, or analytical queries inject `LIVE BIKE STATUS` (reporting `"engine idling"` when `rpm > 0 && speed < 2`), `NAVIGATION_JSON`, `POIS_*`, `LAST Xs STATS`, and `RECENT SAVED RIDES` ephemerally via `turnContext` so the static `systemPrompt` KV + short-conv prefix stays cached.

### 4. Navigation & Landscape Live Console
- **Destination Search:** Google Places Autocomplete (New) (`languageCode: "en-IN"`, `includedRegionCodes: ["IN"]` — India-only filter by default), session tokens, Place Details coordinate lookup, Location permission banner with auto-resume after **Allow**, `8 s` origin GPS wait, keyboard dismissal controls, and `lat,lng` / Mumbai preset fallbacks.
- **Along-Route Intelligence:** Search Along Route (`fuel` with brand filters, `mechanic`, `hospital`, `cafe`, `food`, `mall`, `restroom`), `10-min` POI cache (separate from the `12-min` traffic refresh), flyover/jam/curve alerts, `10 s` Honda `ENT` faster-route confirmation, and `20 s` TTL proactive cue deferral.
- **Live Console:** Landscape OLED-black (or daylight) instrument cluster with 24-segment RPM shift bar, hero speed (`ECU`/`GPS`/`SIM`), fuel economy + range risk badge, nav strip + cached next POI pill + one-tap nav mute, `5.5 s` ephemeral voice caption, and resettable trip counters.

---

## Quick Build & Test

- **Platform:** iOS `17.0+` **physical iPhone required** (`Frameworks/llama.xcframework` contains `ios-arm64` + `macos-arm64_x86_64`, no simulator slice).
- **Bundle ID:** `com.ankit.neurotorq` (preserves Honda BTU Keychain pairing under `$(AppIdentifierPrefix)com.ankit.neurotorq`).
- **Prerequisites:** Run `./scripts/setup-llama.sh` to install & verify `Frameworks/llama.xcframework` (`b13721`), and configure a single Google Cloud key (named `GOOGLE_ROUTES_API_KEY` / **Routes API Key** sheet, powering both `Routes API` and `Places API (New)`) in-app or via gitignored `Config/Local.xcconfig`. See [`dev.md`](dev.md) for full setup.

```sh
# Install/verify llama.xcframework (b13721, SHA-256 verified)
./scripts/setup-llama.sh

# Fast compile check + SF Symbol audit (no device signing)
./scripts/dev.sh check

# Unit tests + automatic signed Release reinstall on connected physical iPhone
./scripts/dev.sh verify

# Signed Release install only (recommended before real rides or battery soaks)
./scripts/dev.sh release
```
