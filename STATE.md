# moto-cue — Current State

Updated: 2026-12-30 · Branch: `main` after merge · Walkthrough source: `8282193`

## Baseline & Last Verified Build

- Pure-Swift iOS `17.0+` (`com.ankit.motocue`, formerly `NeuroTorq` / `com.ankit.neurotorq`) on physical iPhone 16 (`A18`, iOS `27.3.1`).
- **Build/install:** `./scripts/dev.sh verify` passed (59 SF Symbols OK, `llama.xcframework` `ios-arm64` verified, **signed `Release` `MotoCue.app` `0.9.0` (30, `f9f4cbd-dirty`) installed**).
- **Tests:** **53/53 XCTests** passed in `0.176 s` (`HondaBTUTests` 9, `NavigationTests` 14, `OBD2ManagerTests` 9, `TelemetryAndVoicePolicyTests` 21).
- **Versioning & ride log traceability (2026-12-30):** Set `MARKETING_VERSION = 0.9.0` (`project.pbxproj`), added `GitCommitSHA` (`Info.plist`), injected `CURRENT_PROJECT_VERSION` (`git rev-list --count HEAD`) + `GIT_COMMIT_SHA` (`-dirty` when uncommitted) in `scripts/dev.sh`, and added `RideAppBuildInfo` + `app_version`/`build_number`/`git_sha` (plus updated `app_build` label) to `ride_*.jsonl` `session_start`. Documented in `DEV.md`.
- **Full rename to `moto-cue` / `MotoCue` (2026-12-30):** Renamed display name (`moto-cue`), Xcode project/target/scheme/folders/entitlements/app struct (`MotoCue` / `MotoCueTests` / `MotoCueApp`), bundle IDs (`com.ankit.motocue` / `com.ankit.MotoCueTests`), Keychain & CB restoration IDs (`MotoCue.HondaBTU`, `MotoCue.Navigation`, `MotoCue.HondaBTU.central`, `MotoCue.OBD2.central`), queues/leases/error domain, storage/UserDefaults (`Documents/motocue`, `motocue.*`), scripts (`MOTOCUE_UDID`), and living docs. Accepted ADRs and ride reports remain historically immutable (note added in `docs/decisions/README.md`).
- **P0 #1 fixed (`Wait Bike` trap off-bike):** `RideVoicePolicy.shouldTrackBikeConnection(hondaSnapshot:)` tracks `isConnected || isReady` (dropped `enabled`), and `nextPhaseOnHondaTransition` ignores scanning/reconnecting/idle Honda updates until the bike actually connects in-session. `LeanRideView` replaces the misleading no-op `"Cancel"` button in `.waitingBikeReconnect` with a disabled `"Wait Bike"` button and accurate armed/waiting empty-state copy. Covered in `TelemetryAndVoicePolicyTests`.
- **2026-12-30 off-bike stress tests + `xctrace` (`Release`, unplugged, `Nominal` thermal & `rsets_init = 0 ms` throughout):**
  - **Test 1 (`ride_1798625390979`, locked `CallKit HFP` CPU):** **PASS** — 10 turns completely locked (`>128.7 s`, proving `renewMaxCallTimer()` past `90.0 s`), `history_turns` `0→1→2→3→4→4…`, 0 errors; `26.43%` avg CPU (`max 411.0%`), `19.17%/hr`, RAM `537→777.9→506.3 MiB`. *(Prior foreground run `ride_1798624400407` also passed 11 turns / `152.1 s`.)*
  - **Test 2 (`ride_1798626970468`, Metal + chaos):** **PASS** — `8×` rapid ENT `start_turn→cancel_turn` (`~1.0 s` apart), 0 error 7 / `'!int'` / Metal errors, `.inactive` zero churn, `161–349 ms` switches; `11.84%` avg CPU (`max 166.8%`), `18.02%/hr`, RAM `363→651.0→442.5 MiB`.
  - **Test 3b (`ride_1798628103344`, cold start + Metal + Nav Sim):** **PASS** — `Test Alt` accepted in `1.75 s` w/o waking mic, deferred `rerouted` flushed `62 ms` post-cancel, rider listening protected (`drop`), `preemptActiveNavCue`, `Nav Mute`, `speed_kmh = 100`; `15.86%` avg CPU (`max 91.2%`), `15.42%/hr`, `ggml_metal 1,222 ms`, RAM `27.1→606.6→548.5 MiB`, CoreLocation released to `None`.
  - **Idle baseline (Test 3a):** `0.19%` avg CPU, `0.0` power impact, `446.3 MiB` flat, `6.3` wakeups/s, `10.56%/hr`.
- **Committed (`bf08842`):** Unified `ride_*.jsonl` logging (`RideSessionLogger`), Mock Ride CSV recording, locked-CPU `offload_kqv`/`op_offload` fix, Ride 1/2 reliability fixes, and ENT-scoped follow-up memory (`maxTurns=4`, `history_turns`).

## Unverified / Open

- **Next session fix queue (from 2026-12-30 stress tests):**
  - **P0 #2 — Fast-Path over-matching:** `"how much fuel did i burn"` / `"will I use"` hit `Fast-Path (fuel)` reporting remaining fuel; `"what was my RPM"` hit `Fast-Path (rpm)` returning live RPM; `"what is my speed is it towards the higher end or is it okay"` hit `Fast-Path (speed)` (needs analytical guard like `oil_temp`). *(Also open from 2026-12-29: `"destination as home"` fell through to LLM.)*
  - **P0 #3 — LLM hallucination guardrails & truncation:** Add explicit `"no active navigation"` block when `nav_snapshot.active == false` (stopped fabricated Canada coords `45.2° N, 73.7° W` and `"can't confirm"`); ground CB350RS air/oil-cooled facts (stopped `"15 L engine"`, `91°C` `"high"`, `"0.3 g/km coolant / 85 mph"` on cutoff query); curb `17–25 s` rambling replies & context leaks (`"no recording"` / `"no jam ahead"`); strip trailing-comma cutoff truncation.
  - **P1 #6 — Verbose Google landmark clauses:** Strip `"Pass by ..."` landmark suffixes on spoken cues (e.g., local restaurant/bank names) so `.turnWarning`/`.turnPreview` don't linger `9 s+`.
- **Minor stress-test notes:** Scrubbing `Progress Scrub` logged `13×` `turnPreview` events in `190 ms` (`1000 m`/`1.0 km` rounding jitter); `.turnWarning` + `.flyover` overlap `0–400 ms` apart when step text mentions `"flyover"`.
- **Post-rename first-time device setup:** Fresh `com.ankit.motocue` install requires re-granting iOS permissions (Bluetooth, Location, Mic), re-entering Google API key (**Nav → key icon**, plus updating the Google Cloud Console bundle-ID restriction to `com.ankit.motocue`), re-downloading on-device AI models (`LFM3` / `Moonshine` / `Phonon`), re-pairing Honda CB350RS BTU, and re-selecting OBD2 adapter. Old `NeuroTorq` app on phone can be uninstalled once verified.
- **Pending live validation:** Real motorcycle/OBD2/Honda BTU **Release** ride (ELM327 jitter/CSV/`_2.csv`, physical `ENT` switch, in-helmet acoustics) + verifying `Wait Bike` fix on-device with Honda BTU toggle ON while off-bike.
- **Profiling gaps:** `S3a`, `S4a`, `S4b` un-rerun post-P0/P1; `S6` unplugged soak not run ([`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md)).
- **Known debt:** Swift 6 `lock()`/`unlock()` warnings in `MoonshineTTSBackend.swift` / `PhononTTSBackend.swift`; uncapped session history arrays; non-streaming CSV tail reads ([`ROADMAP.md`](ROADMAP.md)).
- **Privacy:** `ride_*.jsonl` omits raw `lat`/`lon`, but cue/dest/transcript text can reveal location—never commit.

## Next Actions

1. Fix **P0 #2** (Fast-Path guards), **P0 #3** (no-nav/domain hallucination guardrails + truncation), and **P1 #6** (strip verbose Google `"Pass by …"` landmark clauses), add XCTests, and run `./scripts/dev.sh verify`.
2. Run a long **Release** motorcycle ride (`ENT On-Demand` + `Auto-Record Ride CSV`) with real OBD2 + Honda BTU.
3. Run `S6` unplugged soak (`Always-On` vs `ENT On-Demand`) and remaining [`ROADMAP.md`](ROADMAP.md) items.

## Pending Decisions

- Portrait `Ride` active-nav / alt-route banner? · Default `voice_mode` (stays `.alwaysOnGated` pending `S6`) · Partial tank refill? · `#if DEBUG` gate for secondary backends/Developer Lab? · Hard-filtered `IN` autocomplete?

## Last Session Handoff

Established `0.9.0` SemVer convention with git-backed build number/SHA injection in `scripts/dev.sh` and `app_version`/`build_number`/`git_sha`/`app_build` traceability in `ride_*.jsonl` `session_start` (cleared stale `.build/DerivedData` after the folder rename). Verified via `./scripts/dev.sh verify` (59 SF Symbols OK, 53/53 XCTests in `0.176 s`, signed **Release** `MotoCue.app` `0.9.0 (30, f9f4cbd-dirty)` installed on `A18`). Next: optionally commit + `git tag -a v0.9.0`, complete fresh bike/API-key/model setup under `com.ankit.motocue`, and tackle **P0 #2**, **P0 #3**, and **P1 #6** queued above.
