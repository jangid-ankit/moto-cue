# ADR-008 — Navigation Cue Interruption, Preemption, and Freshness

Status: Accepted
Date: 2026-12-30
Supersedes: [ADR-007](007-navigation-arbitration.md)

## Context

[ADR-007](007-navigation-arbitration.md) established `activeNavCueToken` ownership, the single-slot `DeferredNavigationCueSlot` (`20 s` TTL), and brief `.playback` / `.spokenAudio` ducking for idle proactive cues. However, dropping **all** time-critical navigation cues whenever the assistant was generating or speaking meant an imminent turn, hairpin, curve, or flyover could be silently missed during a long LLM reply. At the same time, queuing or playing delayed cues after a rider passed the maneuver created misleading audio, and an active low-priority nav cue could block a higher-priority `.turnNow` announcement.

## Decision

Retain ADR-007's core ownership model (`activeNavCueToken`, single-slot `20 s` `DeferredNavigationCueSlot`, and `.playback` / `.spokenAudio` `[.duckOthers]` on `MotoCue.NavTTS.session` when idle) and extend arbitration (`NavigationSpeechPolicy.decision(...)`, `NavigationCueFreshness`, `RideVoiceCoordinator.speakProactiveNavigationCue(_:)`) with four rules:

1. **Interrupt the assistant, never the rider:**
   - Imminent cues may interrupt an active assistant LLM/TTS turn (`.interruptAssistantAndSpeak`): `.turnNow` (priority `3`), `.hairpin` / `.curve` / `.turnWarning` / `.flyover` (priority `2`).
   - `.turnPreview` drops during an assistant response; other priority-`1` non-critical cues (`.trafficJam`, `.offRoute`, `.rerouted`, `.arrived`, `.alternateAvailable`, `.commandAck`) defer to `DeferredNavigationCueSlot` (`20 s` TTL, flushed by `NavigationStore`'s `1 s` watchdog).
   - When the **rider** holds the floor (`isUserSpeaking`, `.activatingAudio`, `.listening*`), no cue interrupts: time-critical drops, non-critical defers.
   - If an `entOnDemand` cue interrupts the assistant and adopts an active `VoiceSessionCoordinator` session, it calls `endTurn("nav_cue_interrupt")` → `.entReady` (including on external task cancellation so CallKit never leaks).
2. **Priority preemption across active nav cues (`.preemptActiveNavCue`):**
   - A fresh cue with strictly higher `speechPriority` preempts the currently playing nav cue. Session/mic ownership flags transfer to the new `activeNavCueToken` before cancelling the old stream so the old `defer` block cannot tear down the new cue's audio.
3. **Freshness validation (`.dropStale`):**
   - Drop cues (never interrupting, never updating `lastSpokenCue`) when navigation stopped, `routeID` changed, cue age exceeds `maxFreshAgeSec` (`4 s` `.turnNow`, `5 s` `.hairpin`/`.curve`, `8 s` `.turnWarning`, `10 s` `.flyover`, `15 s` `.turnPreview`, `20 s` others), or the rider passed `targetAlongM + passToleranceM` (`10 m` curves, `15 m` turns, `20 m` flyover, `30 m` traffic jam, `∞` others).
   - Re-check freshness **after** cancelling an assistant turn and after TTS prep, before speaking. `.commandAck` bypasses mute and skips route/step/along checks.
4. **Route activation clears stale audio:** `activateRoute` cancels active/deferred cues and rotates `activeRouteID`.

## Alternatives Considered

- Dropping time-critical cues whenever LLM/TTS is busy (ADR-007 baseline; replaced in `f934010` so imminent safety/maneuver cues are not silenced by multi-second assistant replies).
- Interrupting the rider while speaking or listening (rejected; breaks ENT push-to-talk trust and clips rider transcripts).
- Allowing stale cues to speak after assistant cancellation completes (rejected via post-cancel and post-prep `isCueFresh` re-checks).

## Consequences

- Rider safety improves: imminent turns, curves, and flyovers cut through assistant replies without talking over the rider.
- Stale or superseded maneuvers are suppressed cleanly rather than confusing the rider after the turn.
- Increases coordination complexity between `NavigationStore` and `RideVoiceCoordinator`, covered by `NavigationTests`.

## Constraints for Future Changes

- Never interrupt the rider when `isUserSpeaking` or `ridePhase` is `.activatingAudio`/`.listening*`.
- Always clear or transfer `activeNavCueToken` before cancelling an in-flight nav cue task, and re-check `isCueFresh` before emitting audio.
- Always release an adopted `VoiceSessionCoordinator` / CallKit session on cancellation or completion.

## Evidence and References

- `MotoCue/Navigation/NavigationModels.swift` (`NavigationCueKind`), `MotoCue/Navigation/NavigationStore.swift` (`DeferredNavigationCueSlot`, `NavigationCueFreshness`, `NavigationSpeechPolicy`), `MotoCue/Voice/RideVoiceCoordinator.swift` (`activeNavCueToken`, `speakProactiveNavigationCue`).
- Commit `f934010` (imminent cue interruption + stale suppression).
- Full arbitration matrix: [`docs/FLOWS.md`](../FLOWS.md) §C.
