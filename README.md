# NeuroTorq v1 (`neurotorq-ai-v1`)

Pure-Swift iOS riding voice assistant merging:
- **`voice-agent-lab`** for the low-latency 3-chip voice/LLM pipeline (`MoonshineVoice` CPU 1T ORT + `LFM3-1.7B` GGUF via `llama.cpp` `b13721` + `FluidAudio` `Phonon 31m` ANE + single duplex `StreamingAudioPlayer`).
- **`neurotorq-ai`** for native Swift CoreBluetooth handlebar control (`HondaBTUManager` + `HondaCrypto` + `HondaENT`), ELM327 OBD2 telemetry (`OBD2Manager` + `ELM327Session` + `OBD2RideLogger`), deterministic `<1 ms` telemetry routing, and `CallKitSessionController` / `VoiceSessionCoordinator`.

---

## Architecture & Controls

### 1. Audio Mode Toggle (`VoiceEngineMode`)
- **Always-On Gated (`alwaysOnGated`)**: Continuous duplex `AVAudioEngine` (`StreamingAudioPlayer.shared`) with RMS silence gate (`400 ms` pre-roll, `1.2 s` holdover, `2 × 0.4 s` VAD close flush) + 1T ORT (`~0.1–0.65%` quiet idle CPU) and OBD2 `+6 dB` running-engine threshold compensation. Honda `ENT` taps act as barge-in/mute toggle.
- **ENT On-Demand (`entOnDemand`)**: Zero idle mic drain (`AVAudioSession` deactivated between turns so background A2DP music resumes). Short `ENT` taps trigger `VoiceSessionCoordinator` (`Automatic`, `CallKit HFP`, or `Direct` + optional A2DP TTS playback) with an 8-second speech window and mid-turn cancellation.

### 2. Compute Auto-Switch Toggle & Ride Voice Button
- **Auto-Switch GPU ↔ CPU**: Runs `LFM3-1.7B` on Metal GPU (`n_gpu=99`) when unlocked in the foreground, and automatically quiesces/unloads Metal and reloads CPU (`n_gpu=0`) on `willResignActive` to prevent background `Error 6` crashes, then restores Metal on unlock without overwriting your saved preset.
- **Ride Voice (`Start Ride Voice` / `Stop Ride Voice`)**: Arms the stack, registers background `ENT` re-arming with `HondaBTUManager`, and survives ignition-off/on BLE brownouts.

### 3. Ephemeral Telemetry + Deterministic Fast-Path
- `DeterministicIntentRouter` answers high-frequency riding queries (`RPM`, `speed`, `oil temp`, `fuel/range`, `diagnostics`, `ride summary`, `last rides`) in `<1 ms` directly into Phonon TTS (`~170–200 ms` TTFA) when OBD2 or saved rides are present, deferring to LFM3 when disconnected on a desk.
- Complex queries inject a plain-English `LIVE BIKE STATUS` / `LAST Xs STATS` / `RECENT SAVED RIDES` block ephemerally into the current user turn so `LlamaLFM3Backend`'s `~1.5–2 s` hybrid KV+short-conv system prefix remains warm (`~1 ms` restore).

---

## Build & Test

- **Bundle ID**: `com.ankit.neurotorq` (reused to preserve existing Honda BTU Keychain pairing under `$(AppIdentifierPrefix)com.ankit.neurotorq`).
- **Deployment Target**: `iOS 17.0` (`Frameworks/llama.xcframework` contains `ios-arm64` + `macos-arm64_x86_64`).

```sh
# Build app + unit test bundle for physical iPhone (A18)
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'generic/platform=iOS' -configuration Debug CODE_SIGNING_ALLOWED=NO build-for-testing

# Run NeuroTorqV1Tests on unlocked connected iPhone
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'id=<UDID>' -allowProvisioningUpdates test

# Release build check
xcodebuild -project NeuroTorqV1.xcodeproj -scheme NeuroTorqV1 -destination 'generic/platform=iOS' -configuration Release CODE_SIGNING_ALLOWED=NO build
```
