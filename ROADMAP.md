# moto-cue — Roadmap

Prioritized open backlog only (completed work lives in Git history).

## P0 — Reliability & Correctness

1. **Post-`v0.9.0` live motorcycle ride audit:** Validate Ride 1/2 fixes (`bf08842`), follow-up cap `10` (`55b8bfc`), off-bike `Wait Bike` fix (`22e02b8`), and rename/versioning (`no @MainActor/ENT hang`, CallKit teardown + error-7/`'!int'` recovery, `nav_cue.speed_kmh`, off-route spacing, `NAME_CHANGE`, `m→km`, `history_turns`) on a real **Release** ride with real OBD2. File findings under `docs/ride-reports/`.
2. **Bounded histories & streaming CSV tail:** Cap `STTSession.lines`, `LLMSession.results`, `pipelineTurns`, `TTSSession.results`, `NavigationStore.poiCache` (entry count alongside 10-min TTL), and `rides_index.json` growth; replace full-file read in `RideStorage.inspectRideCsvTail` with streaming tail reads.
3. **MAP smoothing for fuel estimates:** Evaluate smoothing before `OBDFuelEstimator` rate/economy calculations to reduce jitter in `fuel`/`efficiency` Fast-Path and `LiveConsoleView` range badge (tune against real `.csv` data).

## P1 — High-Impact Improvements

4. **In-helmet RMS gate & `engineNoiseCompensation`:** Re-tune `gateThresholdDB` and `+6 dB` boost with in-helmet audio.
5. **Post-P0/P1 profiling & `S6` soak:** Re-capture `S3a`, `S4a`, `S4b`, then run `S6` (15–30 min unplugged locked soak comparing `Always-On` vs `ENT On-Demand`). Save to `docs/benchmarks/`.
6. **Curve vs intersection double-announcement guard:** Suppress redundant curve cues near `TURN_LEFT`/`TURN_RIGHT` if live transcripts show overlap.
7. **Swift 6 locking warnings:** Migrate `lock()`/`unlock()` to `withLock` in `MoonshineTTSBackend.swift` and `PhononTTSBackend.swift`.
8. **Shared Google REST helper:** Deduplicate request building, `X-Ios-Bundle-Identifier`, error mapping, and key redaction across `GoogleRoutesClient` and `GooglePlacesClient`.
9. **Honda BTU Up/Down/Back long-press test (parked):** Verify whether holding `Up (01)`, `Down (02)`, or `Back (03)` sends repeat packets without triggering dash mode changes (unlike `ENT (04)`), before mapping secondary hold actions (e.g., volume up/down or mute nav). Use the parked Button Probe trace in `BikeDiagnosticsSheet`.
10. **Customizable bike button mapping:** Allow riders to remap `ENT`, `Up`, `Down`, and `Back` (short tap, plus long-press for non-`ENT` buttons after #9) to actions (Voice trigger / alt-route accept, Media play/pause/next/prev, Nav repeat/mute/next-turn, Telemetry readout, or Disabled). Persist in `UserDefaults` (`motocue.hondaButtonMapping`) with current defaults (`ENT`→Voice, `Up`→Next, `Down`→Prev, `Back`→Play/Pause) and expose pickers in `BluetoothTelemetryView`.
11. **Major UI upgrade (setup, daily usage & color palette consistency):** Streamline first-time setup and daily pre-ride flows, and unify `AppTheme` color tokens, surfaces, and accents across all screens (`LeanRideView`, `NavigationLabView`, `BluetoothTelemetryView`, `LiveConsoleView`, `SetupFlowView`, and sheets).
12. **Long-ride power efficiency (beyond ~8.8%/hr baseline):** Tighten `LFM3` `maxTokens` (~40–50) to shorten CPU/TTS bursts, step down CoreLocation `distanceFilter`/accuracy when stationary or post-arrival, add BLE reconnect backoff for Honda/OBD2 when ignition stays off >30–60 s, and evaluate a 2–3 Hz OBD2 polling option for all-day rides.

## P2 / Optional Cleanup

13. **Fixed-size ring buffer** for `MicAudioPump` 400 ms pre-roll.
14. **Audio tap buffer reuse** (`AVAudioConverter` buffers; low priority after `104→3 ms` drop).
15. **Light integration harness** for `StreamingAudioPlayer`, lock/background transitions, and `LLMSession` coalescing.
16. **Optional `.md` transcript export:** Export formatted ride summary alongside existing `ride_*.jsonl` / `.csv` if needed beyond `.jsonl`.

## Deferred / Research

- `S4c` Metal `gpu-impact` delta (`54→90` after `GGML_METAL_NO_RESIDENCY=1`) with fixed prompts.
- `S5` 16-byte leak (`Malloc 16 Bytes`, count `1`) only if RAM grows over long rides.
- Live upstream `./scripts/setup-llama.sh --force` check & actual combined download size vs `"~1.2 GB"` label.

## Pending Product Decisions

- Portrait `Ride` active-nav / 10 s alt-route banner + mute (avoids blind `ENT` route acceptance)?
- Partial fuel refill + configurable tank/reserve capacity?
- Default `voice_mode`: keep `Always-On Gated` or switch to `ENT On-Demand` after `S6`?
- Gate secondary backends (`Apple FM`, `Moonshine TTS`, `Q4_K_M`) and `Developer Lab` behind `#if DEBUG`?
- Keep `includedRegionCodes: ["IN"]` hardcoded in `GooglePlacesClient`?
- Stop `Auto-Record Ride CSV` on OBD2 disconnect only, or also on nav end?
- Glove-facing button/preset clarity (`Stop Ride Voice`, `End · 8s`, preset overwrite confirms) & `OBD2` header pill behavior (`OBD2ScanSheet` vs blind scan)?
- Rename `"Routes API Key"` sheet title to reflect Routes + Places?
