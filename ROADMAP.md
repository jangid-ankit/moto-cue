# NeuroTorq — Engineering & Product Roadmap

Prioritized backlog migrated from repository notes, profiling findings, and ride audits. Completed items are excluded (see Git history). Suggestions and open questions are listed under **Pending Product Decisions** rather than approved scope.

---

## P0 — Critical Reliability & Correctness

### 1. In-helmet post-fix live ride evaluation
- **Description:** Conduct an in-helmet ride on the current `Release` build (post-`0c1de99` + `3661b30`, **Auto-Record Ride CSV** enabled) producing both a `.md` transcript and `.csv` log; audit STT accuracy, Fast-Path coverage, proactive cue behavior, polling jitter, and telemetry-vs-speech consistency.
- **Reason / benefit:** `3661b30` and `0c1de99` have only been verified by unit tests and mock profiling, not on a real motorcycle ride.
- **Dependencies:** Physical iPhone with signed `Release` build (`./scripts/dev.sh release`), OBD2 adapter, helmet mic.
- **Acceptance criteria:** New report added to `docs/ride-reports/`; defects ranked; regression XCTests added for any reproduced bug.

### 2. Bounded in-memory session histories & streaming CSV tail inspection
- **Description:** Cap unbounded arrays (`STTSession.lines`, `LLMSession.results`, `pipelineTurns`, `TTSSession.results`) and replace full-file reads in `RideStorage.inspectRideCsvTail` with streaming tail reads.
- **Reason / benefit:** Prevents memory/UI growth on multi-hour rides and keeps launch-time orphan CSV recovery fast as ride files grow.
- **Acceptance criteria:** Configurable cap with unit tests verifying eviction; tail reader handles large CSVs without loading the entire file into memory.

### 3. Persist conversation transcript (`.md`) alongside ride CSV
- **Description:** Write each ride's `.md` transcript file to `Documents/neurotorq/rides/` (paired with its `.csv`) and expose via `ShareLink`, complementing clipboard-only `Copy MD Report`.
- **Reason / benefit:** Eliminates lost transcripts if the app terminates before the rider manually copies the report; streamlines ride audits.
- **Dependencies:** Align naming/retention with `OBD2RideLogger` and `RideStorage`.
- **Acceptance criteria:** Active ride transcript survives app termination; exportable from **Bike & Rides** without raw GPS/credential leaks.

### 4. MAP smoothing for instantaneous fuel estimates (`est_fuel_lh` / `est_kmpl`)
- **Description:** Evaluate and apply appropriate MAP smoothing before fuel-rate and fuel-economy estimation.
- **Reason / benefit:** Deferred from `3661b30`; both the `fuel`/`efficiency` Fast-Path and `LiveConsoleView` Fuel Range Risk Badge depend on fuel estimation stability.
- **Dependencies:** Next in-helmet `.csv` ride data (P0 #1) to tune smoothing without masking real throttle transients.
- **Acceptance criteria:** Unit tests covering step changes and steady cruise; reduced jitter compared against raw `ride_20261228_133213.csv` baseline.

---

## P1 — High-Impact Improvements

### 5. In-helmet RMS gate & `engineNoiseCompensation` tuning
- **Description:** Re-tune `gateThresholdDB` and `+6 dB` running-engine boost using in-helmet recordings (outbound `3661b30` ride had the mic hanging outside the helmet).
- **Reason / benefit:** Reduces false gate opens from wind/exhaust noise without clipping speech starts.
- **Dependencies:** P0 #1 in-helmet ride audio/transcript observations.

### 6. Re-run missing post-P0/P1 profiling & unplugged battery soak (`S6`)
- **Description:** Re-capture `S3a` (`Always-On` unlocked silent), `S4a` (`ENT On-Demand` idle), and `S4b` (CPU `Zero-GPU` 4 turns), then run `S6` (15–30 min unplugged locked soak comparing `Always-On` vs `ENT On-Demand`).
- **Reason / benefit:** Completes the post-P0/P1 comparison table and provides real battery/thermal evidence before selecting default audio mode or pursuing `S4c` GPU-impact investigation (`54 → 90`).
- **Acceptance criteria:** Results appended to a new report in `docs/benchmarks/`.

### 7. Curve vs intersection-turn double-announcement guard
- **Description:** Audit whether live rides double-announce `TURN_RIGHT` / `TURN_LEFT` alongside a curve warning near intersections and suppress redundant curve cues if observed.
- **Reason / benefit:** Avoids distracting/overlapping spoken instructions while maneuvering.
- **Dependencies:** P0 #1 live navigation transcript evidence.

### 8. Close Swift 6 concurrency-readiness warnings in TTS backends
- **Description:** Migrate `lock()`/`unlock()` calls to `withLock` in `MoonshineTTSBackend.swift` and `PhononTTSBackend.swift`.
- **Reason / benefit:** Eliminates the last remaining Swift 6 async-locking warnings reported on `wholemodule` Release builds.
- **Acceptance criteria:** Zero Swift warnings on clean `Release` build and `./scripts/dev.sh verify` passes.

### 9. Extract shared HTTP helper for Google REST clients
- **Description:** Deduplicate common request building, header injection (`X-Ios-Bundle-Identifier`), error mapping, and key redaction between `GoogleRoutesClient` and `GooglePlacesClient`.
- **Reason / benefit:** Reduces drift risk on required Google API headers and error-redaction guardrails.
- **Acceptance criteria:** Existing `NavigationTests` pass unchanged; no raw HTTP body or key leakage.

---

## P2 — Planned Enhancements / Optional Cleanup

### 10. Ring-buffer `MicAudioPump` pre-roll
- **Description:** Replace array slicing in `MicAudioPump`'s 400 ms pre-roll buffer with a fixed-size ring buffer.
- **Reason / benefit:** Reduces small periodic allocations during continuous Always-On listening.

### 11. Audio tap converter buffer reuse (`P2` profiling target)
- **Description:** Reuse `AVAudioConverter` buffers inside the audio input tap.
- **Reason / benefit:** Low priority — `ExtendedAudioBufferList_Destroy` already dropped `104 → 3 ms` post-P0/P1 in locked `S3b`; revisit only if future live rides show audio CPU overhead.

### 12. Automated verification beyond pure unit tests
- **Description:** Evaluate lightweight integration/harness coverage for `StreamingAudioPlayer`, lock/background transitions, and `LLMSession` state coalescing (beyond current pure unit + SF Symbol runtime tests).
- **Reason / benefit:** Reduces reliance on manual unlocked-device checks for the highest-risk runtime paths.

---

## Deferred / Research

- **Investigate `S4c` Metal `gpu-impact` delta (`54 → 90` after `GGML_METAL_NO_RESIDENCY=1`):** Verify with fixed identical prompts whether the increase came from a longer turn #4 reply or per-buffer residency overhead.
- **`S5` 16-byte leak (`Malloc 16 Bytes`, count `1`, stack limit reached):** Re-run Leaks with deeper stack capture only if persistent memory grows over longer rides.
- **Live upstream `llama-b13721-xcframework.zip` extraction test:** Verify `./scripts/setup-llama.sh --force` end-to-end against GitHub download when updating or setting up a clean Mac.
- **Verify actual first-run download total vs `"~1.2 GB"` banner label:** Measure combined download bytes of Moonshine `small-streaming-en` + selected LFM3 GGUF + Phonon 31m and update banner text if understated.

---

## Pending Product Decisions

These items came out of documentation and UX audits and are **not approved features** pending owner confirmation:

- **Portrait `Ride` tab navigation visibility:** Add a compact active-nav / 10 s alt-route banner + nav mute control to `Ride` so `ENT` tap priority #1 cannot silently accept an unseen reroute in portrait?
- **Fuel refill workflow:** Add partial-refill (add liters / set level) and configurable tank capacity/reserve, or keep full-tank `Refill` only?
- **Default voice mode:** Keep `Always-On Gated` or switch default to `ENT On-Demand` after `S6` unplugged soak data?
- **Secondary backends & Developer Lab scope:** Gate `Apple FoundationModels`, `Moonshine TTS`, `LFM3 Q4_K_M`, and `Developer Lab` behind `#if DEBUG` to shrink the selective-load matrix?
- **Autocomplete region restriction:** Keep `GooglePlacesClient` hard-filtered to `includedRegionCodes: ["IN"]`, or make region configurable?
- **`Auto-Record Ride CSV` lifecycle:** Keep auto-stop on OBD2 disconnect only, or also auto-stop on navigation end / provide explicit UI notice?
- **Glove-facing button & preset clarity:** Revise `Stop Ride Voice` blue/red tint, clarify `End · 8s` / `Follow-Up · Stop` vs `Cancel`, confirm before presets overwrite active routes/avoid-toggles, and reorder/warn on the static desk `Bike + Route` prompt preset?
- **`OBD2` header pill behavior:** Open `OBD2ScanSheet` when tapping with no saved adapter (matching **Bike & Rides**), or keep in-place blind scan?
- **Google API key naming:** Rename user-facing `"Routes API Key"` sheet title to reflect dual Routes + Places scope (keeping `GOOGLE_ROUTES_API_KEY` config compatibility)?
