# ADR-003 — Background Compute Switching and Metal Safety

Status: Accepted
Date: 2026-12-28

## Context

On iOS, submitting Metal GPU commands from a backgrounded or locked app triggers Metal `Error 6` failures/crashes. Separately, Power/Time Profiler traces on iPhone 16 (`A18`) showed `llama.xcframework`'s `ggml-metal` residency-set keep-alive timer (`___ggml_metal_rsets_init_block_invoke`) firing continuously even when running CPU-only or screen-locked (`101`–`246` samples in baseline traces). Transient `.inactive` overlays (Control Center, Notification Center, banners) previously risked unnecessary GPU↔CPU reload churn.

## Decision

1. Never execute `LlamaLFM3Backend` with `n_gpu > 0` while backgrounded or locked; quiesce via `unload()` + `llama_synchronize` before switching to `n_gpu = 0` or suspending.
2. Centralize transitions in pure `RideVoicePolicy` (`effectiveGpuLayers`, `backgroundLLMAction`, `shouldOfferMetalSwitchOnUnlock`) and coalesce overlapping transitions in `LLMSession` behind a single shared `BackgroundTaskLease` acquired synchronously on real background/lock events (ignoring transient `.inactive`).
3. Always unload idle resident/loading Metal weights (`.unloadIdle`) on real backgrounding, even when `Auto-Switch GPU↔CPU` is OFF. When `Auto-Switch` is OFF, armed Ride Voice runs CPU-only from the start (`effectiveGpuLayers == 0`). When `Auto-Switch` is ON, armed/recording Metal drops to CPU on lock and offers a 5-second opt-in `MetalSwitchPromptBanner` on foreground return (never auto-reloading Metal unexpectedly).
4. Set `GGML_METAL_NO_RESIDENCY=1` before `llama_backend_init()` in `LlamaLFM3Backend.swift` to disable the Metal residency-set timer loop.

## Alternatives Considered

- Triggering GPU↔CPU switches on `willResignActive` / `.inactive` (rejected after transient overlays caused needless churn; removed in `3eed01d`).
- Auto-reloading Metal immediately upon unlock (replaced with the 5 s opt-in `MetalSwitchPromptBanner` in `3eed01d` so riders can stay on CPU safely).
- Leaving idle Metal weights loaded when `Auto-Switch` is OFF (tightened to `.unloadIdle` in `c368fff` to prevent Metal `Error 6`).
- Upstream rebuild/patch of `ggml-metal` instead of `GGML_METAL_NO_RESIDENCY=1` (unknown / not recorded whether evaluated).

## Consequences

- `___ggml_metal_rsets_init_block_invoke` dropped to `0` samples post-P1 (`0c1de99`).
- Locked `S3b` (`Always-On` active) dropped `14.33% → 0.91%` CPU combined with P0 UI isolation.
- Post-P1 `S4c` Metal `gpu-impact` rose `54 (4 s, max 23) → 90 (6 s, max 30)` (unexplained — possibly longer turn #4 reply or per-buffer residency work; see [`ROADMAP.md`](../../ROADMAP.md)).
- Switching back to Metal after a lock incurs an explicit user tap within 5 s (or manual preset tap in Settings).

## Constraints for Future Changes

- Keep `GGML_METAL_NO_RESIDENCY=1` set before `llama_backend_init()` (verified by `scripts/setup-llama.sh`).
- Check `pendingRuntimeAction` before `prewarm()` so locking mid-load skips Metal prefill.
- Do not move `BackgroundTaskLease` acquisition to async tasks after background notifications fire, and call `endBackgroundTask(_:)` synchronously inside expiration handlers.

## Evidence and References

- `NeuroTorqV1/Voice/RideVoiceCoordinator.swift`, `NeuroTorqV1/Voice/LLMSession.swift`, `NeuroTorqV1/Voice/LlamaLFM3Backend.swift`.
- Commits `66fe1a1`, `3eed01d`, `c368fff`, `0c1de99`.
- Full state machine: [`docs/FLOWS.md`](../FLOWS.md) §D; measurements: [`docs/benchmarks/2026-12-28-power-profiling.md`](../benchmarks/2026-12-28-power-profiling.md).
