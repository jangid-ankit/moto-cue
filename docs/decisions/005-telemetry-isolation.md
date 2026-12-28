# ADR-005 — High-Frequency Telemetry Observation Isolation

Status: Accepted
Date: 2026-12-28

## Context

OBD2/Mock telemetry updates at `~5 Hz`, mic level metering updates continuously during recording, and simulated/GPS navigation emits frequent position updates. Profiling baseline `S2` on iPhone 16 (`A18`, Release build) measured **`13.75%` avg CPU** (`112,233` SwiftUI updates / 30 s) with voice **off** and unloaded models — flat across `Ride` (`14.16%`), `Nav` (`13.54%`), and `Console` (`13.56%`) — and **`14.33%` avg CPU** when screen-locked (`Main Thread` burned `7,359 / 8,725 ms`), including `lstat()` = `4.2%` from re-evaluating `ridesHistorySection` / `ShareLink`. Separately, Moonshine ORT multi-threading adds CPU contention during Always-On listening.

## Decision

1. Move `TelemetryStore`'s 5 Hz UI tick off its `@Published` graph onto a dedicated `TelemetryDisplayClock`; pause ticks when `appStateString != "active"` and flush on `didBecomeActive`.
2. Isolate high-frequency mic levels onto `MicMeterState` observed only by leaf meter views (`MicMeterBarView`, `MicGateThresholdLabel`).
3. Gate `NavigationStore` `@Published` updates (and throttle `simProgress`) behind `isAppActive && (isNavTabVisible || isConsoleNavVisible)` driven deterministically by `ContentView`, while keeping non-`@Published` `currentSnapshot` always fresh for voice queries.
4. Keep `MOONSHINE_ORT_SINGLE_THREAD=1` in `STTSession.swift` to restrict Moonshine ORT to one CPU thread.

## Alternatives Considered

- Leaving `@Published` properties on `TelemetryStore` and `NavigationStore` and throttling only view bodies (rejected; baseline profiling showed SwiftUI still performed `112,233` diffs / 30 s across off-screen tabs and `ridesHistorySection`).
- Running Moonshine ORT multi-threaded (exact multi-thread CPU delta is unknown / not recorded in this repo).

## Consequences

- Post-P0/P1 (combined with [ADR-003](003-background-compute.md) `GGML_METAL_NO_RESIDENCY=1`), `S2` overall CPU dropped **`13.75% → 6.46%` (`-53%`)**, `ridesHistorySection` / `lstat()` dropped to **`0 ms`**, and locked `S3b` dropped **`14.2% → 0.53%`** (voice off) and **`14.33% → 0.91%`** (`Always-On` active).
- Views reading live telemetry/nav must explicitly observe `TelemetryDisplayClock` (or reside inside `Nav` / `LiveConsoleView`), and `NavigationStore` callers outside UI must read `currentSnapshot` rather than `@Published snapshot`.

## Constraints for Future Changes

- Do not restore `@Published` on 5 Hz OBD2 metrics or mic dB levels on root store graphs.
- Do not bypass `setNavTabVisible` / `setConsoleNavVisible` gating or remove `currentSnapshot`.
- Keep `MOONSHINE_ORT_SINGLE_THREAD=1` enabled by default.

## Evidence and References

- `NeuroTorqV1/Telemetry/TelemetryStore.swift`, `NeuroTorqV1/Navigation/NavigationStore.swift`, `NeuroTorqV1/Voice/STTSession.swift`, `NeuroTorqV1/UI/ContentView.swift`.
- Commit `0c1de99` (P0/P1 profiling fixes).
- Profiling evidence: [`docs/benchmarks/2026-12-28-power-profiling.md`](../benchmarks/2026-12-28-power-profiling.md).
