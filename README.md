# moto-cue

Pure-Swift iOS motorcycle riding voice assistant combining offline on-device voice AI, native CoreBluetooth bike telemetry, and two-wheeler turn-by-turn navigation.

## Core Capabilities

- **On-device voice assistant:** Streaming speech-to-text, deterministic `<1 ms` telemetry/navigation/Spotify fast-path routing, local LLM inference with ephemeral context, and Neural Engine speech synthesis.
- **Native bike integration:** Honda CB350RS 4-button handlebar controls (`ENT`, `Up`, `Down`, `Back`), ELM327 BLE OBD2 polling with background-safe CSV ride logging, ride-aggregated telemetry, configurable per-bike operating ranges, and fuel/range estimation.
- **Spotify voice & handlebar control:** OAuth PKCE Web API playback control, transport/shuffle/repeat/volume, saved-playlist switching (`Fast-Path · Silent` with preserved chat trail), and dynamic STT keyterms.
- **Two-wheeler navigation:** Google Routes v2 (`TWO_WHEELER`) routing, Places API (New) autocomplete and along-route search, proactive spoken cue arbitration, and a landscape instrument cluster.

## Technology Stack

- **Language & UI:** Swift / SwiftUI (`iOS 17.0+`, no React Native or CocoaPods)
- **Voice pipeline:** `MoonshineVoice` (`small-streaming-en`, CPU) + `LFM3-1.7B` GGUF via `llama.cpp` (`b13721`, Metal/CPU; optional Apple `FoundationModels`) + `FluidAudio` (`Phonon 31m`, ANE)
- **Hardware & Services:** CoreBluetooth, CallKit, `AVAudioEngine`, CoreLocation, Google Routes API v2, Google Places API (New)

## Platform

- **Physical iPhone required** (`iOS 17.0+`, arm64; 8 GB RAM / A-series recommended). The installed `llama.xcframework` contains no iOS Simulator slice.
- Optional hardware: ELM327 BLE OBD2 adapter and Honda CB350RS BTU (mock OBD2, simulated GPS, and simulated `ENT` taps are built in for desk development).

## Quick Start

1. Install and verify `Frameworks/llama.xcframework` (`b13721`):
   ```sh
   ./scripts/setup-llama.sh
   ```
2. Configure a Google Cloud key with **Routes API** and **Places API (New)** enabled — in-app (**Nav → key icon**) or via gitignored `Config/Local.xcconfig` (see [`DEV.md`](DEV.md)).
3. Check, test, and install on a connected physical iPhone:
   ```sh
   ./scripts/dev.sh unit      # Fast pure-Swift XCTests on macOS (~0.25 s cached, no phone needed)
   ./scripts/dev.sh check     # Fast iOS Debug compile + SF Symbol check (no device needed)
   ./scripts/dev.sh verify    # Symbols + llama verify + macOS unit tests + signed Release install
   ./scripts/dev.sh release   # Build & install signed Release only
   ```

## Documentation Index

| Document | Purpose |
|---|---|
| [`AGENTS.md`](AGENTS.md) | AI coding agent rules, selective loading, invariants, and closing protocol |
| [`STATE.md`](STATE.md) | Compact current status, latest verification, and next session handoff |
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | System boundaries, data flow, observation isolation, and concurrency |
| [`DEV.md`](DEV.md) | Environment setup, signing, API keys, build/test, profiling, and troubleshooting |
| [`ROADMAP.md`](ROADMAP.md) | Prioritized engineering backlog and pending decisions |
| [`docs/FLOWS.md`](docs/FLOWS.md) | Behavioral contracts: ENT tap, transcript routing, TTS cues, background compute |
| [`docs/decisions/`](docs/decisions/README.md) | Architecture Decision Records (ADRs) |
| [`docs/benchmarks/`](docs/benchmarks/2026-12-28-power-profiling.md) | Profiling methodology and benchmark evidence |
| [`docs/ride-reports/`](docs/ride-reports/2026-12-28-outbound-ride.md) | Real-world ride audit reports |

## Repository Hygiene

- Never commit `Config/Local.xcconfig`, `Config/BuildVersion.xcconfig`, API keys, `Frameworks/llama.xcframework/`, or raw ride CSVs/location traces.
- Use `./scripts/dev.sh unit` for fast logic iteration, `./scripts/dev.sh check` for UI-only verification, `./scripts/dev.sh verify` to test on macOS and install signed **Release**, and `./scripts/dev.sh test --reinstall-release` when testing iOS-only hardware/BLE/CallKit behavior.
