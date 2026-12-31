# Ride Report — Outbound Ride (`2026-12-28`, `ride_20261228_133213`)

> **Provenance & privacy note:** Compiled strictly from repository audit notes recorded in commit `3661b30` and prior `state.md`. Raw `.md` transcript and `ride_20261228_133213.csv` files are **not committed** to this repository (no raw GPS/location history or personal ride data is stored here); unrecorded measurements are explicitly marked unavailable.

---

## 1. Metadata & Test Conditions

- **Ride Date / Identifier:** `2026-12-28` (`ride_20261228_133213`, 30-turn transcript + CSV log).
- **App Version / Commit Context:** Pre-`3661b30` build (fixes landed in `3661b30`; post-fix ride **not yet performed**).
- **Device & Configuration:** iPhone 16 (`A18`, iOS `27.3.1`); build config (Debug vs Release) not explicitly recorded in `3661b30` notes.
- **Voice Mode & Compute Backend:** Not recorded in committed notes (unknown).
- **Test Conditions:** Real outbound motorcycle ride. **Microphone was hanging outside the helmet** (not representative of in-helmet wind/engine acoustics).

---

## 2. Observations (Pre-Fix Audit)

### Transcript Findings (30 turns, raw file unavailable)
- Distance queries such as `"how much distance have I covered"` / `"how far have I ridden..."` missed the `ride_distance` Fast-Path.
- Oil-temperature trend/rate questions (e.g., `"growing fast?"`) hit the `oil_temp` Fast-Path instead of deferring to the LLM.
- Spoken `ride_summary` was overly verbose (`>= 8 s` target tightened post-audit) and `fuel` replies did not explicitly state reserve exclusion.
- `BikePromptFormatter` emitted `"state stopped"` when `rpm > 0 && speed < 2` instead of `"engine idling"`.
- Keyterms list missed common riding vocabulary (`speed`, `throttle`, `throttle position`, `engine`, `running`, `distance`, `current ride`, `summarize`, `petrol`).
- Stale saved `UserDefaults` system prompts could persist across updates and conflict with dynamic `turnContext`.
- Raw `lat,lng` destination entry UX proved cumbersome on-device before a ride.

### Telemetry Findings (raw CSV unavailable)
- Instantaneous `est_fuel_lh` / `est_kmpl` showed raw MAP sensitivity (MAP smoothing intentionally deferred until post-profiling in-helmet rides).
- Polling jitter / sample gap stats: **not recorded** in committed notes (unavailable).

### Navigation Findings
- Need for Google Places Autocomplete (New) destination search and an optional **Auto-Record Ride CSV** trigger.

### Performance Observations
- Exact `TTFA` / `STT` / `TTFT` / `tok/s` / `RAM` / thermal figures for this 30-turn ride: **not recorded** in committed notes (unavailable). Performance/polling jitter was intentionally deferred pending P0/P1 profiling ([`docs/benchmarks/2026-12-28-power-profiling.md`](../benchmarks/2026-12-28-power-profiling.md)).

---

## 3. Defects Identified & Fixes Implemented (`3661b30`)

| Defect / Gap | Fix Landed in `3661b30` | Status |
|---|---|---|
| Raw `lat,lng` destination input | Added Google Places Autocomplete (New) + Place Details (`languageCode: "en-IN"`, `includedRegionCodes: ["IN"]`, GPS bias, session tokens) with `lat,lng` fallback | **Fixed (untested on live ride)** |
| Manual-only ride CSV recording | Added **Auto-Record Ride CSV** toggle (`motocue.autoRecordRideCSV`, formerly `neurotorq.autoRecordRideCSV`; default `false`) starting on real non-Mock OBD2 polling or nav start while OBD2 polls | **Fixed (untested on live ride)** |
| Distance queries missed Fast-Path | Added `distance\|covered\|ridden\|traveled\|travelled` to `bikeQueryRegex` and expanded `ride_distance` matching | **Fixed + unit-tested** |
| Oil-temp trend questions answered statically | Guarded trend/rate/change verbs (`growing`, `rising`, `falling`, `warming`, `cooling`, `fast`, `slow`, `rate`, etc.) out of `oil_temp` Fast-Path | **Fixed + unit-tested** |
| Verbose `ride_summary` / unclear `fuel` | Shortened `ride_summary` (`< 8 s`, e.g., `"5.2 km, 14 min, 19.9 km/L, oil 62°C, safe range ~212 km."`); noted `"reserve excluded"` on `fuel` | **Fixed + unit-tested** |
| `"state stopped"` while idling | `BikePromptFormatter` emits `"engine idling"` when `rpm > 0 && speed < 2` | **Fixed + unit-tested** |
| Missing STT bike terms / stale saved prompts | Updated `STTSession.bikeKeytermsPreset` (one-time migration of exact legacy default); added `lab.llm.systemPromptMigrationVersion = 1` in `LLMSession` | **Fixed (untested in helmet)** |

---

## 4. Outstanding Issues & Validation Status

- **Post-fix validation:** **Pending** — no in-helmet ride has run on `3661b30` + `0c1de99` + `9a82785`.
- **Intentionally deferred:**
  - RMS gate / `engineNoiseCompensation` tuning (blocked on in-helmet mic audio).
  - MAP smoothing for `est_fuel_lh` / `est_kmpl` (tracked in [`ROADMAP.md`](../../ROADMAP.md) P0 #3).
  - Live polling jitter audit on post-P0/P1 `Release` build.

## 5. Regression Test References

- `NavigationTests.testGooglePlacesAutocompleteAndPlaceDetailsRequestsAndParsing`
- `TelemetryAndVoicePolicyTests.testOutboundRideTranscriptRegressions`
