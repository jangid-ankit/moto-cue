# ADR-002 — Static System Prompt and Ephemeral Turn Context

Status: Accepted
Date: 2026-12-27

## Context

`LlamaLFM3Backend` runs `LFM3-1.7B` on-device and caches the static `systemPrompt` KV + short-conv prefix state (`cachedStateBytes`) across turns. Motorcycle telemetry (RPM, speed, oil temp, fuel), active navigation state, and along-route POIs change continuously; interpolating them into `LLMConfig.systemPrompt` invalidates the cached prefix and forces a `~1.5–2 s` re-prefill on every voice turn.

## Decision

Keep `LLMConfig.systemPrompt` completely static for prefix caching. Handle high-frequency direct queries deterministically in `<1 ms` via `DeterministicIntentRouter`, and inject dynamic state (`LIVE BIKE STATUS`, `NAVIGATION_JSON`, `POIS_*`, `LAST Xs STATS`, `RECENT SAVED RIDES`) strictly per-turn via `turnContext` built by `BikePromptFormatter.buildEphemeralTurnContext(...)`.

## Alternatives Considered

- Interpolating live bike/navigation values directly into `systemPrompt` (rejected due to KV + short-conv prefix invalidation and `~1.5–2 s` re-prefill penalty).
- Sending all telemetry/navigation queries through the LLM without a deterministic fast-path (rejected in favor of `<1 ms` direct TTS routing; exact latency comparison in [`docs/benchmarks/2026-12-28-power-profiling.md`](../benchmarks/2026-12-28-power-profiling.md) and commit `bb8bd2d`).

## Consequences

- Keeps `cachedStateBytes` warm across turns while still grounding complex, trend, and analytical queries in live bike/nav/POI data.
- Requires one-time migration (`lab.llm.systemPromptMigrationVersion = 1`) when default prompts change so stale persisted prompts do not conflict with dynamic `turnContext`.
- Separates routing logic cleanly into pure Swift (`DeterministicIntentRouter`) testable offline.

## Constraints for Future Changes

- Never interpolate live OBD2, GPS, navigation, or POI fields into `LLMConfig.systemPrompt`.
- Preserve `buildEphemeralTurnContext(...)` gating so unrelated blocks (e.g., idle bike data during pure-nav queries) are not injected unnecessarily.

## Evidence and References

- `NeuroTorqV1/Telemetry/TelemetryRingBuffer.swift` (`BikePromptFormatter`), `NeuroTorqV1/Telemetry/DeterministicIntentRouter.swift`, `NeuroTorqV1/Voice/LLMSession.swift`.
- Commits `bb8bd2d`, `0abfaa2`, `3661b30`.
- Routing order contract: [`docs/FLOWS.md`](../FLOWS.md) §B.
