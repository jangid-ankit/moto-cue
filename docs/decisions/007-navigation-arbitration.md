# ADR-007 — Navigation Speech Arbitration

Status: Superseded by [ADR-008](008-navigation-cue-interruption.md)
Date: 2026-12-27

## Context

Proactive turn-by-turn navigation cues (turns, flyovers, jams, curves) must work even when Ride Voice is `Off`, yet must never talk over the rider's voice, LLM generation, or assistant TTS playback. Conversely, cancelling an in-flight proactive nav cue when a rider starts speaking, presses `ENT`, stops Ride Voice, or mutes navigation must not accidentally deactivate the new turn's `AVAudioSession`, reset `tts.isSpeaking`, or unmute the mic out from under an active interaction.

## Decision

1. Gate proactive cue playback with pure `NavigationSpeechPolicy.canSpeakProactiveCue(...)` (disallowed when nav muted, user speaking, LLM generating, TTS speaking/sweeping, `ridePhase.isInteractiveVoiceActive`, or another nav cue active).
2. When disallowed or busy, drop **time-critical** cues immediately and hold at most **one** non-critical cue in `DeferredNavigationCueSlot` (single-slot overwrite, **`20 s` TTL**), flushed by `NavigationStore.watchdogTimer` once the line is free.
3. Guard `RideVoiceCoordinator.speakProactiveNavigationCue(_:)` with an ownership UUID (`activeNavCueToken`). Cancellation clears `activeNavCueToken`, cancels the task and `activeNavCueStream`, and stops `tts.player`. The cue's `defer` checks `stillOwnsLine` (`activeNavCueToken == token && !Task.isCancelled`) before touching `AVAudioSession`, `finishLiveSpeakingState()`, or mic mute.
4. Keep idle proactive cues (Ride Voice `Off` or `ENT Ready`) on a brief `.playback` / `.spokenAudio` `[.duckOthers]` session (never CallKit).

## Alternatives Considered

- Multi-cue FIFO queue without TTL (not adopted; stale navigation announcements become misleading while riding — exact evaluation history is unknown).
- Routing proactive nav cues through CallKit when idle (rejected; `.playback`/`.spokenAudio` ducking avoids CallKit session churn for one-way cues).
- Letting cancelled cue `defer` blocks tear down shared audio state unconditionally (replaced by `activeNavCueToken` ownership in `6d0b4a8` due to race risk with newly starting turns).

## Consequences

- Nav audio remains independent when Ride Voice is `Off`.
- User voice and `ENT` preemptions always win cleanly without corrupting the new turn's audio session or mic state.
- At most one deferred non-critical cue survives a voice turn, and never past `20 s`.

## Constraints for Future Changes

- Never mutate `AVAudioSession`, `stt.setMuted`, or `tts.finishLiveSpeakingState()` from a cancelled nav cue's cleanup path.
- Ensure `stopRideVoice()` and nav mute both clear `deferredCueSlot` and cancel any active cue immediately.

## Evidence and References

- `NeuroTorqV1/Navigation/NavigationStore.swift` (`DeferredNavigationCueSlot`, `NavigationSpeechPolicy`), `NeuroTorqV1/Voice/RideVoiceCoordinator.swift` (`activeNavCueToken`, `speakProactiveNavigationCue`).
- Commits `6d0b4a8`, `c368fff`.
- Full arbitration matrix: [`docs/FLOWS.md`](../FLOWS.md) §C.
