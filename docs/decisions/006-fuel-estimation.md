# ADR-006 — Fuel Estimation Strategy

Status: Accepted
Date: 2026-12-27

## Context

The Honda CB350RS exposes RPM, speed, MAP, TPS, IAT, STFT, and oil temperature via ELM327 OBD2, without a direct mass-airflow (MAF) or fuel-injector pulse-width PID in the standard catalog used by the app. NeuroTorq needs instantaneous fuel rate (`L/h`), economy (`km/L`), cumulative fuel used (`L`), and conservative remaining range (`km`) both for CSV logging and voice/cluster queries.

## Decision

Implement pure, offline-testable `OBDFuelEstimator` (`NeuroTorqV1/BLE/OBD2/OBD2RideLogger.swift`, ported for parity with prior `src/telemetry/fuelEstimator.ts`) supporting two selectable models:
1. **`ols` (CB350RS OLS, default):** linear fit `max(0, 0.009 + 0.00006722 × RPM × MAP_psi)` (`kpaToPsi = 0.1450377377`).
2. **`speed-density`:** ideal-gas calculation using displacement `0.34836 L`, volumetric efficiency `0.8`, AFR `14.7`, fuel density `745.0 g/L`, default IAT `30.0 °C`, and STFT clamped to `[-30%, +30%]`.

Integrate fuel used and distance trapezoidally while ignoring gaps `> 10 s` (`maxIntegrationDtMs = 10_000`). Compute conservative range via `LiveContextSnapshot.estimateConservativeRangeKm(...)`, subtracting tank reserve (`2.0 L` default of `15.0 L` capacity) and multiplying by `0.85`. Spoken `fuel` Fast-Path replies explicitly state `"reserve excluded"`.

## Alternatives Considered

- Direct MAF / fuel-rate OBD2 PIDs (unavailable / not used on the target CB350RS setup; exact PID scan logs are not stored in this repo).
- MAP smoothing before estimating `est_fuel_lh` / `est_kmpl` (deferred pending in-helmet post-profiling ride data — see [`ROADMAP.md`](../../ROADMAP.md) P0 #4).

## Consequences

- Provides continuous range estimates and `Fuel Range Risk Badge` alerts (`< 1.15×` warning, `< 1.0×` critical) without extra hardware sensors.
- Raw unsmoothed MAP can introduce noise into instantaneous `est_fuel_lh` / `est_kmpl` (flagged as deferred in `3661b30`).
- Tank level relies on dead-reckoned integration since the last full `Refill` (no partial-refill input yet).
- The OLS coefficients are tuned specifically for the CB350RS; other motorcycles would require recalibration or `speed-density` displacement updates.

## Constraints for Future Changes

- Keep `OBDFuelEstimator` pure and deterministic so unit tests cover both models without BLE hardware.
- Clearly note reserve exclusion whenever reporting safe range to the rider.
- Validate any MAP smoothing filter against real ride CSVs before enabling by default so throttle transients remain accurate.

## Evidence and References

- `NeuroTorqV1/BLE/OBD2/OBD2RideLogger.swift` (`OBDFuelEstimator`), `NeuroTorqV1/Telemetry/TelemetryModels.swift` (`LiveContextSnapshot.estimateConservativeRangeKm`).
- Commits `bb8bd2d`, `3661b30`.
- Ride audit note: [`docs/ride-reports/2026-12-28-outbound-ride.md`](../ride-reports/2026-12-28-outbound-ride.md).
