# NeuroTorq — Current State

Updated: 2026-12-30 · Branch: `main` after merge · Walkthrough source: `8282193`

## Baseline & Last Verified Build

- Pure-Swift iOS `17.0+` (`com.ankit.neurotorq`) on physical iPhone 16 (`A18`, iOS `27.3.1`).
- **Build/install:** `./scripts/dev.sh verify` passed (59 SF Symbols OK, `llama.xcframework` `ios-arm64` verified, **signed `Release` installed**).
- **Tests:** **53/53 XCTests** passed in `0.180 s` (`HondaBTUTests` 9, `NavigationTests` 14, `OBD2ManagerTests` 9, `TelemetryAndVoicePolicyTests` 21).
- **Follow-up & CallKit watchdog:** Decoupled `RideVoiceCoordinator.maxFollowUpTurns = 10` from sliding `ConversationHistoryBuffer(maxTurns: 4)`; added `CallKitSessionController.renewMaxCallTimer()` (with pure `canRenewMaxCallTimer(state:)`) invoked from `VoiceSessionCoordinator.prepareForFollowUp` for `.callKitHFP`; updated `docs/FLOWS.md` §B and `TelemetryAndVoicePolicyTests`.
- **Committed (`bf08842`):** Unified `ride_*.jsonl` logging (`RideSessionLogger`), Mock Ride CSV recording, locked-CPU `offload_kqv`/`op_offload` fix, Ride 1/2 reliability fixes (off-MainActor nav audio & direct `telemetry_rollup`, CallKit error-7 cleanup + `2.0 s` end watchdog + `90.0 s` max call backstop + orphan cleanup, `'!int'` retry, background-fresh `latestEffectiveSpeedKmh`, `honda_event` dedup, `llm_n_gpu_runtime: 0` when unloaded, off-route tuning, `NAME_CHANGE`, singular `"1 minute"`, clean truncation, ETA-vs-`"Clinic"`, unit legend, prompt v2), and **ENT-scoped follow-up memory** (`maxTurns=4`, `history_turns` in `voice_turn`).

## Unverified / Open

- **2026-12-29 short docked ride (`ride_1798562326736`):** Clean stability (0 CallKit error 7, 0 `'!int'`, nominal thermal, `32.3–36.2 tok/s` Metal, `history_turns` `0→1→2→3→4` then reset on next ENT). Both auto follow-up sessions hit the prior `maxFollowUpTurns = 4` cap (`50.2 s` and `74.6 s`). Side issues logged for later: max-RPM LLM answer `1262` vs actual `2898` (`seq 60`), `"fuel did I burn/use"` hit `Fast-Path (fuel)` reporting remaining fuel (`seq 59`/`61`), and `"destination as home"` fell through to LLM hallucination (`seq 74`).
- **Pending live validation:** Long **Release** motorcycle ride for `bf08842` locked-screen/CallKit fixes + new `maxFollowUpTurns = 10` and per-turn CallKit watchdog renewal.
- **Profiling gaps:** `S3a`, `S4a`, `S4b` un-rerun post-P0/P1; `S6` unplugged soak not run ([`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md)).
- **Known debt:** Swift 6 `lock()`/`unlock()` warnings in `MoonshineTTSBackend.swift` / `PhononTTSBackend.swift`; uncapped session history arrays; non-streaming CSV tail reads ([`ROADMAP.md`](ROADMAP.md)).
- **Privacy:** `ride_*.jsonl` omits raw `lat`/`lon`, but cue/dest/transcript text can reveal location—never commit.

## Next Actions

1. Run a long **Release** ride (`ENT On-Demand` + `Auto-Record Ride CSV`): locked-screen nav, parallel service road/flyover, rapid ENT `cancel_turn → start_turn`, POI-word destination (`"Clinic"`), and 2–3 turn follow-up (`history_turns` climbing `0→1→2` then resetting to `0` on next ENT).
2. Audit exported `.jsonl` (and `.csv` tail if truncated) for zero tail gap, zero CallKit error 7 / `'!int'`, accurate `nav_cue.speed_kmh`, deduped `honda_event`, no `"Name Change now."` / `m→km` / `"NeuroTorq"`, and clean CallKit teardown.
3. Run `S6` unplugged soak (`Always-On` vs `ENT On-Demand`) and pending backlog items in [`ROADMAP.md`](ROADMAP.md).

## Pending Decisions

- Portrait `Ride` active-nav / alt-route banner? · Default `voice_mode` (stays `.alwaysOnGated` pending `S6`) · Partial tank refill? · `#if DEBUG` gate for secondary backends/Developer Lab? · Hard-filtered `IN` autocomplete?

## Last Session Handoff

Diagnosed the 2026-12-29 short ride auto follow-up cutoff as the prior `maxFollowUpTurns = 4` cap (`seq 57–62`, `seq 65–72`). Raised `RideVoiceCoordinator.maxFollowUpTurns` to `10` while keeping the `4`-turn sliding `ConversationHistoryBuffer`, added per-turn CallKit `90.0 s` watchdog renewal (`renewMaxCallTimer()` in `prepareForFollowUp`), updated `docs/FLOWS.md` and `TelemetryAndVoicePolicyTests`. Verified via `./scripts/dev.sh verify` (53/53 XCTests, signed **Release** installed). Live multi-turn (>5) and long locked-screen rides remain pending.
