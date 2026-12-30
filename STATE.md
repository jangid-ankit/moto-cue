# NeuroTorq — Current State

Updated: 2026-12-30 · Branch: `main` after merge · Walkthrough source: `8282193`

## Baseline & Last Verified Build

- Pure-Swift iOS `17.0+` (`com.ankit.neurotorq`) on physical iPhone 16 (`A18`, iOS `27.3.1`).
- **Build/install:** `./scripts/dev.sh verify` passed (59 SF Symbols OK, `llama.xcframework` `ios-arm64` verified, **signed `Release` installed**).
- **Tests:** **53/53 XCTests** passed in `0.199 s` (`HondaBTUTests` 9, `NavigationTests` 14, `OBD2ManagerTests` 9, `TelemetryAndVoicePolicyTests` 21).
- **Committed (`bf08842`):** Unified `ride_*.jsonl` logging (`RideSessionLogger`), Mock Ride CSV recording, locked-CPU `offload_kqv`/`op_offload` fix, Ride 1/2 reliability fixes (off-MainActor nav audio & direct `telemetry_rollup`, CallKit error-7 cleanup + `2.0 s` end watchdog + `90.0 s` max call backstop + orphan cleanup, `'!int'` retry, background-fresh `latestEffectiveSpeedKmh`, `honda_event` dedup, `llm_n_gpu_runtime: 0` when unloaded, off-route tuning, `NAME_CHANGE`, singular `"1 minute"`, clean truncation, ETA-vs-`"Clinic"`, unit legend, prompt v2), and **ENT-scoped follow-up memory** (`maxTurns=4`, `history_turns` in `voice_turn`).

## Unverified / Open

- **Post-`bf08842` live motorcycle ride pending:** Prior Ride 1/2 validated locked CPU LLM (`n_gpu_runtime: 0`, 0 `llama_process (-3)`, avg `29.1–29.5 tok/s`, nominal thermal), but exposed `@MainActor`/ENT freeze (Ride 2 Seg 1, no `.ips`) and 4-min stuck CallKit + error 7 + `'!int'` (Ride 1). None of the `bf08842` fixes or follow-up memory are yet verified on a real ride.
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

Generated the local [Archify walkthrough](.archify/architecture-neurotorq-20261229-205240/neurotorq.html) for `8282193`. Checked the diagram, Story playback and seeking in Chrome. Source references are local because the checkout has no remote. No app changes or rebuild. Last verified install remains **Release** at `bf08842` (53/53 tests). Live ride and log audit remain pending.
