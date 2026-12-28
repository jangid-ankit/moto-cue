# ADR-001 — Native Swift Architecture

Status: Accepted
Date: 2026-12-27

## Context

NeuroTorq merges two prior tracks referenced in repository history: an on-device voice pipeline (`voice-agent-lab`: Moonshine STT, LFM3-1.7B via `llama.cpp`, Phonon 31m TTS) and motorcycle BLE/OBD2 integration (`neurotorq-ai`: Honda CB350RS `ENT` switch and ELM327 OBD2 polling). Background iOS audio/CallKit, CoreBluetooth central restoration, Metal/ANE execution, and low-latency SwiftUI rendering all require tight native OS integration.

## Decision

Build NeuroTorq v1 exclusively as a pure-Swift / SwiftUI iOS application (`iOS 17.0+`) using Swift Package Manager (`MoonshineVoice`, `FluidAudio`), a binary `Frameworks/llama.xcframework`, direct `URLSession` REST calls for Google Routes v2 and Places (New), and native CoreBluetooth / CallKit / `AVAudioEngine` / CoreLocation. Do not use React Native, Hermes, CocoaPods, `llama.rn`, `whisper.rn`, or JS BLE layers.

## Alternatives Considered

- React Native / Hermes + CocoaPods + `llama.rn` / `whisper.rn` + JS BLE layers (explicitly excluded in repository docs; note exact side-by-side benchmark comparison between the JS stack and native Swift is unknown / not recorded in repository history).
- Official Google Maps/Places SDKs instead of direct REST (excluded in favor of direct `URLSession`; exact evaluation rationale is unknown).

## Consequences

- Direct access to CoreBluetooth state restoration, CallKit background HFP, `UIApplication` background task leases, and Instruments profiling with zero JS bridge overhead.
- Single-toolchain Xcode build (no Node/CocoaPods workspace); physical iPhone required because the installed `llama.xcframework` lacks an iOS Simulator slice.
- Manual `project.pbxproj` maintenance (`xcodegen` is not used) and direct REST schema/header responsibility (`X-Ios-Bundle-Identifier`, `languageCode: "en-IN"`, proto3 `0` defaults).

## Constraints for Future Changes

- Do not reintroduce JS runtimes, CocoaPods, or third-party Google SDK wrappers without a superseding ADR.
- Keep `NeuroTorq.HondaBTU` Keychain service and `NeuroTorq.HondaBTU.central` / `NeuroTorq.OBD2.central` restoration identifiers unchanged.

## Evidence and References

- Commit `bb8bd2d` (initial merged pure-Swift baseline).
- [`ARCHITECTURE.md`](../../ARCHITECTURE.md), [`DEV.md`](../../DEV.md).
