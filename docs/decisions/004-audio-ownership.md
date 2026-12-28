# ADR-004 — Audio Session Ownership and CallKit Integration

Status: Accepted
Date: 2026-12-27

## Context

NeuroTorq supports two distinct listening models on iOS (`VoiceEngineMode`): continuous duplex listening (`alwaysOnGated`) and zero-idle-mic single-turn sessions (`entOnDemand`) that allow background A2DP music to resume between turns and support locked-screen audio over Bluetooth HFP. Sharing a single `AVAudioEngine` (`StreamingAudioPlayer`) between `STTSession` and `TTSSession` caused ownership hazards if both sessions attempted to configure/deactivate `AVAudioSession`, handle interruptions, or remove input taps while holding a lock.

## Decision

1. Use one shared duplex `StreamingAudioPlayer` (`AVAudioEngine` + `NSRecursiveLock` + `audioWorkQueue`).
2. Assign strict `AVAudioSession` ownership by mode:
   - **`entOnDemand`:** `VoiceSessionCoordinator` owns `AVAudioSession` activation/deactivation (resolving `Automatic` → `Direct` foreground / `CallKit HFP` background **once** per turn — never switching mid-turn). Pass `configureAudioSession: false` to `STTSession.startRecording` and `TTSSession.openLiveStream`.
   - **`alwaysOnGated`:** `STTSession` / `StreamingAudioPlayer` own the duplex session (`configureAudioSession: true`), and `StreamingAudioPlayer`'s interruption, route-change, media-services-reset, and input-format-drift recovery runs **only** when `configureAudioSession == true`.
   - **Idle proactive nav cues:** Activate `.playback` / `.spokenAudio` `[.duckOthers]` briefly (never CallKit) and deactivate afterward.
3. Never call `engine.inputNode.removeTap(onBus: 0)` while holding `StreamingAudioPlayer.lock`. Wait an acoustic tail (`~250 ms` duplex, `~120 ms` idle nav cue) after `player.waitUntilDrained()` before reopening the mic.

## Alternatives Considered

- Separate `AVAudioEngine` instances for STT and TTS (rejected in favor of a single fresh duplex `StreamingAudioPlayer`; exact prior failure modes beyond ownership conflicts are unknown / not recorded in Git history).
- Switching `CallKit HFP` ↔ `Direct` mid-turn when the screen locks (rejected in `VoiceSessionCoordinator` comments to avoid tearing down an active turn).
- Always using CallKit for idle proactive nav cues (rejected; `.playback`/`.spokenAudio` ducking avoids CallKit overhead for one-way cues).

## Consequences

- `ENT On-Demand` eliminates idle mic drain (`S4a` baseline `12.54%` vs `S3a` `14.79%`, `-31%` active ticks) and lets A2DP music resume between turns.
- Locked `ENT` turns (and `Always-On` locked reconnect fallback) can route reliably through CallKit HFP.
- Adds ownership coordination complexity between `VoiceSessionCoordinator`, `CallKitSessionController`, `STTSession`, `TTSSession`, and `RideVoiceCoordinator`.

## Constraints for Future Changes

- Never enable `StreamingAudioPlayer` auto-recovery when `configureAudioSession == false`.
- Keep `removeTap(onBus: 0)` outside `self.lock` to prevent deadlocks.
- Stop mic capture and flush `audioQueue` before closing `micStream`.

## Evidence and References

- `NeuroTorqV1/Voice/VoiceSessionCoordinator.swift`, `CallKitSessionController.swift`, `StreamingAudioPlayer.swift`, `STTSession.swift`, `TTSSession.swift`.
- Commits `bb8bd2d`, `3eed01d`, `c368fff`.
- Cue/session interaction matrix: [`docs/FLOWS.md`](../FLOWS.md) §C.
