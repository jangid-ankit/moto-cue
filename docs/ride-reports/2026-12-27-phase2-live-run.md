# Live Run Report — Phase 2 (`2026-12-27`, pre-`bc57274`)

> **Provenance note:** Compiled from repository notes recorded alongside commit `bc57274` / prior `state.md`. The raw 39-turn log is **not committed** in this repository, and the committed record does not specify whether this run was on a motorcycle or stationary/desk-simulated with live APIs. Unrecorded fields are marked unknown/unavailable.

---

## 1. Metadata & Test Conditions

- **Date / Identifier:** `2026-12-27` (Phase 2, 39-turn live run).
- **App Version / Commit Context:** Pre-`bc57274` (after `0abfaa2`).
- **Device & Configuration:** Physical iPhone 16 (`A18`); exact Debug/Release config not recorded (unknown).
- **Voice Mode & Compute Backend:** CPU `LFM3` (`27.4–32.8 tok/s`); exact `VoiceEngineMode` (`Always-On` vs `ENT On-Demand`) not explicitly recorded (unknown).
- **Test Conditions:** Active Phase 2 navigation + Places Along Route testing (exact real-ride vs stationary environment unspecified).

---

## 2. Performance Observations (Pre-Fix Run)

| Metric | Observed Value |
|---|---|
| `TTFA` | **777 ms avg** (`153–1,971 ms`; Fast-Path `153–297 ms` after warmup) |
| `STT` | **139 ms** |
| `TTFT` | **366 ms** |
| LLM Decode Speed (CPU `LFM3`) | **27.4–32.8 tok/s** |
| Memory (`RAM`) | **470–599 MB** |
| Thermal State | `nominal` |

---

## 3. Defects Identified & Fixes Implemented (`bc57274`)

| Area | Defect Observed | Fix Landed in `bc57274` |
|---|---|---|
| Navigation / Places API | Places Search Along Route returned **HTTP 400** when sending `travelMode: "TWO_WHEELER"` | Changed `GooglePlacesClient` `routingParameters.travelMode` to `"DRIVE"` |
| Voice Error Handling | Raw HTTP errors risked being spoken aloud via TTS | `LLMSession` speaks `"Couldn't search along the route right now."` and keeps raw error in `navigation.poiError` |
| Routing Intents | Gaps in `nav_distance_left` / `nav_next_turn` phrasing (`left or right`, `what to take next`, etc.) | Moved `nav_distance_left` ahead of `nav_eta` and broadened both patterns |
| Telemetry Intents | Missing `ride_distance`, `ride_avg_speed`, `ride_max_speed` Fast-Path answers | Added intents backed by `LiveContextSnapshot.rideAvgSpeedKmh` / `rideMaxSpeedKmh` + prompt formatter |
| POI Coverage | Missing restroom category | Added `.restroom` (`bathroom\|washroom\|restroom\|toilet\|loo`) |
| Filler Chatter | Standalone `"Okay."` / `"Okay, and uh..."` fragments triggered unnecessary turns | Added `DeterministicIntentRouter.isFillerOnlyUtterance(_:)` |
| STT Keyterms | Route destination names under-recognized | `RideVoiceCoordinator` appends up to 4 alphabetic destination tokens (`>= 4` chars) while navigating |

## 4. Telemetry / Post-Fix Validation

- **Telemetry CSV findings:** None recorded for this run (unavailable).
- **Post-fix validation:** Regression tests were added (`bc57274`, `NavigationTests`, `TelemetryAndVoicePolicyTests.testPhase2LiveLogRideIntentsAndFillerSuppression`). Real in-helmet validation of the combined Phase 2 + `3661b30` + `0c1de99` stack remains pending (see [`ROADMAP.md`](../../ROADMAP.md) P0 #1).
