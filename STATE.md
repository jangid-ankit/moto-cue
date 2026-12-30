# moto-cue — Current State

Updated: 2026-12-30 · Branch: `main` (`HEAD` `28d90e9`, tag `v0.9.0` at `edef206`)

## Baseline & Last Verified Build

- Pure-Swift iOS `17.0+` (`com.ankit.motocue`, formerly `NeuroTorq` / `com.ankit.neurotorq`) on physical iPhone 16 (`A18`, iOS `27.3.1`).
- **Build/install:** `./scripts/dev.sh verify` passed (59 SF Symbols OK, `llama.xcframework` `ios-arm64` verified, **signed `Release` `MotoCue.app` `0.9.0` (33, `28d90e9-dirty`) installed** on `A18`).
- **Tests:** **56/56 XCTests** passed in `0.194 s` (`HondaBTUTests` 9, `NavigationTests` 15, `OBD2ManagerTests` 10, `TelemetryAndVoicePolicyTests` 22).
- **Doc & code audit fixes (2026-12-30):** Fixed doc mismatches (`STATE.md`, `ARCHITECTURE.md`, `ROADMAP.md`, `docs/decisions/README.md`, `006-fuel-estimation.md`, `2026-12-28-outbound-ride.md`, `Config/Local.xcconfig.example`), Fast-Path over-matching guards (past/future/trend/evaluation + fuel consumption/planning), ephemeral no-active-nav & CB350RS air-cooled (`60-115 C`, no coolant) grounding, `ThinkStreamFilter` trailing-comma cleanup, unconditional `"Pass by …"` landmark stripping on spoken cues, Always-On locked CallKit cancel leak, `.directDocked` retry cancellation & follow-up `.ending` race, CallKit watchdog `lastCallUUID` cleanup, `RideSessionLogger.recordError` `seq` ordering, `RideStorage.deleteRide` corrupt-index guard, `NavigationStore.pendingDestinationRequest` `optionsOverride`, `LLMSession` `turnContext` without `telemetry`, strict `placeId` path-segment encoding, ISO-TP noise filtering, `OBD2Manager.lastDisconnectAt` boot-time rapid-drop fix, `PhononTTSBackend` `.fp16Fused` default, `FoundationModelsBackend.load` cancel reset, and `Auto-Record Ride CSV` UI copy.
- **Versioning & ride log traceability (2026-12-30):** Set `MARKETING_VERSION = 0.9.0` (`project.pbxproj`), added `GitCommitSHA` (`Info.plist`), injected `CURRENT_PROJECT_VERSION` (`git rev-list --count HEAD`) + `GIT_COMMIT_SHA` (`-dirty` when uncommitted) in `scripts/dev.sh`, and added `RideAppBuildInfo` + `app_version`/`build_number`/`git_sha` (plus updated `app_build` label) to `ride_*.jsonl` `session_start`. Documented in `DEV.md`.
- **Full rename to `moto-cue` / `MotoCue` (2026-12-30):** Renamed display name (`moto-cue`), Xcode project/target/scheme/folders/entitlements/app struct (`MotoCue` / `MotoCueTests` / `MotoCueApp`), bundle IDs (`com.ankit.motocue` / `com.ankit.MotoCueTests`), Keychain & CB restoration IDs (`MotoCue.HondaBTU`, `MotoCue.Navigation`, `MotoCue.HondaBTU.central`, `MotoCue.OBD2.central`), queues/leases/error domain, storage (`Documents/motocue`), telemetry UserDefaults (`motocue.*`), scripts (`MOTOCUE_UDID`), and living docs. *(Legacy `ntq.voice.*` and `lab.*` UserDefaults keys remain unmigrated for upgrade continuity; accepted ADRs and ride reports remain historically immutable — see `docs/decisions/README.md`.)*
- **P0 #1 fixed (`Wait Bike` trap off-bike):** `RideVoicePolicy.shouldTrackBikeConnection(hondaSnapshot:)` tracks `isConnected || isReady` (dropped `enabled`), and `nextPhaseOnHondaTransition` ignores scanning/reconnecting/idle Honda updates until the bike actually connects in-session. `LeanRideView` replaces the misleading no-op `"Cancel"` button in `.waitingBikeReconnect` with a disabled `"Wait Bike"` button and accurate armed/waiting empty-state copy. Covered in `TelemetryAndVoicePolicyTests`.
- **2026-12-30 off-bike stress tests + `xctrace` (`Release`, unplugged, `Nominal` thermal & `rsets_init = 0 ms` throughout):**
  - **Test 1 (`ride_1798625390979`, locked `CallKit HFP` CPU):** **PASS** — 10 turns completely locked (`>128.7 s`, proving `renewMaxCallTimer()` past `90.0 s`), `history_turns` `0→1→2→3→4→4…`, 0 errors; `26.43%` avg CPU (`max 411.0%`), `19.17%/hr`, RAM `537→777.9→506.3 MiB`. *(Prior foreground run `ride_1798624400407` also passed 11 turns / `152.1 s`.)*
  - **Test 2 (`ride_1798626970468`, Metal + chaos):** **PASS** — `8×` rapid ENT `start_turn→cancel_turn` (`~1.0 s` apart), 0 error 7 / `'!int'` / Metal errors, `.inactive` zero churn, `161–349 ms` switches; `11.84%` avg CPU (`max 166.8%`), `18.02%/hr`, RAM `363→651.0→442.5 MiB`.
  - **Test 3b (`ride_1798628103344`, cold start + Metal + Nav Sim):** **PASS** — `Test Alt` accepted in `1.75 s` w/o waking mic, deferred `rerouted` flushed `62 ms` post-cancel, rider listening protected (`drop`), `preemptActiveNavCue`, `Nav Mute`, `speed_kmh = 100`; `15.86%` avg CPU (`max 91.2%`), `15.42%/hr`, `ggml_metal 1,222 ms`, RAM `27.1→606.6→548.5 MiB`, CoreLocation released to `None`.
  - **Idle baseline (Test 3a):** `0.19%` avg CPU, `0.0` power impact, `446.3 MiB` flat, `6.3` wakeups/s, `10.56%/hr`.
- **Committed (`bf08842`):** Unified `ride_*.jsonl` logging (`RideSessionLogger`), Mock Ride CSV recording, locked-CPU `offload_kqv`/`op_offload` fix, Ride 1/2 reliability fixes, and ENT-scoped follow-up memory (`maxTurns=4`, `history_turns`).

## Unverified / Open

- **Open stress-test / audit items:** `"destination as home"` (needs saved Home coordinate); minor `Progress Scrub` `turnPreview` burst & `.turnWarning`/`.flyover` overlap; `Mock Ride` CSV button mismatch (`LiveConsoleView` disabled vs `BluetoothTelemetryView` enabled); `1T ORT` toggle exposed in UI despite invariant #8; `RoutePOIClassifier` missing `shell`/`starbucks` brand matching; `StreamingAudioPlayer.handleConfigurationChange` local restart when `!ownsSession` & `lock` held across `AVAudioSession`/engine start (`removeTap` stays outside `lock`); `BikeDiagnosticsSheet` root `displayClock` observation; `RideSessionLogger` `recordNavCue`/`recordVoiceTurn` unredacted text.
- **Minor stress-test notes:** Scrubbing `Progress Scrub` logged `13×` `turnPreview` events in `190 ms` (`1000 m`/`1.0 km` rounding jitter); `.turnWarning` + `.flyover` overlap `0–400 ms` apart when step text mentions `"flyover"`.
- **Post-rename first-time device setup:** Fresh `com.ankit.motocue` install requires re-granting iOS permissions (Bluetooth, Location, Mic), re-entering Google API key (**Nav → key icon**, plus updating the Google Cloud Console bundle-ID restriction to `com.ankit.motocue`), re-downloading on-device AI models (`LFM3` / `Moonshine` / `Phonon`), re-pairing Honda CB350RS BTU, and re-selecting OBD2 adapter. Old `NeuroTorq` app on phone can be uninstalled once verified.
- **Pending live validation:** Real motorcycle/OBD2/Honda BTU **Release** ride (ELM327 jitter/CSV/`_2.csv`, physical `ENT` switch, in-helmet acoustics) + verifying `Wait Bike` fix on-device with Honda BTU toggle ON while off-bike.
- **Profiling gaps:** `S3a`, `S4a`, `S4b` un-rerun post-P0/P1; `S6` unplugged soak not run ([`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md)).
- **Known debt:** Swift 6 `lock()`/`unlock()` warnings in `MoonshineTTSBackend.swift` / `PhononTTSBackend.swift`; uncapped session history arrays; non-streaming CSV tail reads ([`ROADMAP.md`](ROADMAP.md)).
- **Privacy:** `ride_*.jsonl` omits raw `lat`/`lon`, but cue/dest/transcript text can reveal location—never commit.

## Next Actions

1. Re-run off-bike stress tests on `0.9.0 (33, 28d90e9-dirty)` to confirm Fast-Path guards, no-nav/CB350RS grounding, trailing-comma cleanup, and stripped `"Pass by …"` cues live.
2. Run a long **Release** motorcycle ride (`ENT On-Demand` + `Auto-Record Ride CSV`) with real OBD2 + Honda BTU.
3. Run `S6` unplugged soak (`Always-On` vs `ENT On-Demand`) and remaining [`ROADMAP.md`](ROADMAP.md) items.

## Pending Decisions

- Portrait `Ride` active-nav / alt-route banner? · Default `voice_mode` (stays `.alwaysOnGated` pending `S6`) · Partial tank refill? · `#if DEBUG` gate for secondary backends/Developer Lab? · Hard-filtered `IN` autocomplete?

## Last Session Handoff

Audited all code and 18 markdown files, fixed doc discrepancies and `Config/Local.xcconfig.example`, bundled and fixed the 2026-12-30 stress-test queue + audited BLE/session/logger/storage/UI bugs, and added 3 XCTests. Verified via `./scripts/dev.sh verify` (59 SF Symbols OK, **56/56 XCTests** in `0.194 s`, signed **Release** `MotoCue.app` `0.9.0 (33, 28d90e9-dirty)` installed on `A18`). Uncommitted working tree ready for review; next: re-run off-bike stress tests, complete post-rename device setup (API key, models, BTU/OBD2), and run a live **Release** ride.
