# moto-cue — Behavioral Contracts (`docs/FLOWS.md`)

Non-obvious state machines and arbitration rules only. Source code under `MotoCue/` is authoritative.

## A. ENT Tap Priority

Entrypoint: `RideVoiceCoordinator.triggerEntTap()` (`MotoCue/Voice/RideVoiceCoordinator.swift`).

| Priority | Precondition | Mode(s) | Action |
|---:|---|---|---|
| 1 | `navigation?.consumePendingEntConfirmation() == true` (`10 s` window) | Both | Accept faster alternate route **without** waking mic (preempts TTS/barge-in too). |
| 2 | `activeNavCueToken != nil` | `alwaysOnGated` | Cancel nav cue (keep `deferredCueSlot`); unmute if armed, recording, non-interactive. |
| 3 | `llm.isGenerating \|\| tts.isSpeaking` | `alwaysOnGated` | Barge-in (`cancelActiveTurn("ent_barge_in")`). |
| 4 | `isRideVoiceArmed && ridePhase == .entReady` | `alwaysOnGated` | Locked fallback: `startOnDemandEntTurn()` via CallKit HFP. |
| 5 | `isRideVoiceArmed && stt.isRecording` | `alwaysOnGated` | Toggle mic mute/unmute. |
| 6 | `isRideVoiceArmed && ridePhase == .entReady` | `entOnDemand` | `startOnDemandEntTurn()` (cancels active nav cue first). |
| 7 | `isRideVoiceArmed && ridePhase` in `{activatingAudio, listeningTurn, listeningFollowUp, thinking, speaking}` | `entOnDemand` | `cancelActiveTurn("ent_cancel")` → `.entReady`. (`.waitingBikeReconnect` updates banner; `.arming`/`.off`/`.listeningGated` no-op.) |
| 8 | `!isRideVoiceArmed` (no pending alt route) | Both | `startRideVoice()`. |

**Input differences:** Physical Honda `ENT` is gated by `honda.allowTap` (default `true`); simulated `ENT` calls `triggerVoice()` directly (bypasses `allowTap`); `LiveConsoleView` chip calls `toggleRideVoice()` when disarmed (skips #1).

**Other handlebar buttons (`HondaBTUManager` auto-registers `ENT=4`, `Up=1`, `Down=2`, `Back=3` sequentially; `1/2/3` non-fatal w/ `1.5 s` timeout, debounced once per tap):**
- **`Up (01)`:** Spotify next track (`spotify.execute(.next)`).
- **`Down (02)`:** Spotify previous track (`spotify.execute(.previous)`).
- **`Back (03)`:** Cancel active voice turn (`back_cancel`) → dismiss active nav cue (`back_cancel_nav_cue`, keep deferred queue) → if navigating, speak next maneuver cue via `.commandAck` (`NavigationStore.speakNextTurnCue()`, bypasses mute) → if no active navigation, toggle Spotify play/pause (`spotify.togglePlayPause()`).

## B. Transcript Routing & Follow-Up Memory

Entrypoint: `LLMSession.handlePipelineTranscript(...)` → `DeterministicIntentRouter` / `BikePromptFormatter`.

1. **Pre-guards:** Ignore blank utterances, standalone fillers (`isFillerOnlyUtterance`), and transcripts arriving while `isGenerating == true`.
2. **Utility (`<1 ms`):** `tryUtilityAnswer(query:)` (e.g., current time).
3. **Navigation (`<1 ms`):** `tryNavigationIntent(...)` (`nav_eta`, `nav_distance_left`, `nav_next_turn`, `nav_destination`, `nav_home`, etc.); mutating commands (`mute`/`unmute`/`avoid`/`allow`/`reroute`) execute **after** TTS drains. Explicit destination ETA/arrival queries containing POI words (e.g., `"ETA to Sharma Clinic?"`) match `nav_eta` unless a POI-search qualifier (`nearest`, `find`, `along`, etc.) is present. Analytical/fuel/traffic queries return `nil` → LLM.
4. **Spotify (`<1 ms`):** `trySpotifyIntent(...)` (strips leading conversational fillers like `"uh"`/`"then"`, collision-guarded against nav/telemetry phrases; explicit media words only when disconnected; bare `"repeat"` stays reserved for Navigation). Transport/mode/playlist-switch commands (`pause`, `resume`, `next`, `previous`, `shuffle`, `repeat`, `volume`, `playPlaylist`) **execute silently** (speaking only on error), **auto-close** the `ENT On-Demand` turn (`spotify_one_shot`), and **record the full req + success message** in `pipelineTurns` (`Fast-Path · Silent`) and `ride_*.jsonl`. `listPlaylists` (reads library) and `now_playing` speak concise confirmation. Implicit playlist names without the word `"playlist"` match only against saved playlists loaded from paginated `/v1/me/playlists` (up to 200). `RideVoiceCoordinator.syncDynamicKeyterms` dynamically adds `STTKeyterms.spotify` + up to 12 short playlist names whenever `SpotifyStore.isConnected` or `playlists` changes.
5. **Along-route POIs:** When `navigation.isNavigating` and `parsePOISearchIntent` matches: direct → speak `RoutePOIClassifier.formatSpokenAnswer`; analytical → pass `dynamicPOIContext` to LLM; failure → generic fallback (never speak raw HTTP errors).
6. **Telemetry/ride (`<1 ms`):** `tryDeterministicAnswer(..., deferToPromptWhenDisconnected: true)` skips analytical/trend words and returns `nil` when disconnected with no saved rides.
7. **LLM fallback, ephemeral `turnContext` & ENT follow-up memory:** `BikePromptFormatter.buildEphemeralTurnContext(...)` checks current `query` and `priorQueries` (so pronoun follow-ups like *"Which one is closer?"* inherit fresh context), attaching only needed blocks (`BIKE PROFILE:`, `LIVE BIKE STATUS:` w/ inline `[ZONE]` verdicts, `RIDE AGGREGATES:`, topic-scoped `RANGES REFERENCE:`, `NAVIGATION_JSON` + unit legend, `POIS_*`, `NOW PLAYING:` for Spotify queries/follow-ups without dumping OBD2, `LAST Xs STATS`, `RECENT SAVED RIDES`). When `buildEphemeralTurnContext` returns `nil` with live stores present, `LLMSession` injects an ungrounded-turn `CONTEXT:` guard forbidding invented stats. `systemPrompt` stays static ([ADR-002](decisions/002-ephemeral-context.md)).
   - **`ENT On-Demand` memory:** Local `ConversationHistoryBuffer(maxTurns: 4)` inside `runOnDemandEntTurn` (spoken `user`/`assistant` text only; fast-path + LLM completed turns included; cancelled turns excluded). `LlamaLFM3Backend` emits native ChatML turns after the cached static prefix; `FoundationModelsBackend` prepends `RECENT CONVERSATION:`. Wiped immediately on `8 s` silence, cancel, filler exit, `maxFollowUpTurns = 10` (sliding 4-turn memory window; CallKit `90.0 s` watchdog renews per follow-up turn), bike disconnect, or nav-cue preemption. `Always-On Gated` stays single-turn. `voice_turn` logs `history_turns`.

## C. TTS Cue Arbitration

Coordinated across `NavigationEngine.swift` (`DeferredNavigationCueSlot`, `NavigationCueFreshness`, `NavigationSpeechPolicy`), `NavigationStore`, and `RideVoiceCoordinator` (`activeNavCueToken`, `alwaysOnTurnID`, `onDemandTurnID`; [ADR-008](decisions/008-navigation-cue-interruption.md)).

| Cue Kind(s) | Priority | Interrupts Assistant? | `maxFreshAgeSec` | `passToleranceM` |
|---|---:|---|---:|---:|
| `.turnNow` | 3 | `true` | `4.0 s` | `15 m` |
| `.hairpin`, `.curve` | 2 | `true` | `5.0 s` | `10 m` |
| `.turnWarning` | 2 | `true` | `8.0 s` | `15 m` |
| `.flyover` | 2 | `true` | `10.0 s` | `20 m` |
| `.turnPreview` | 1 | `false` | `15.0 s` | `15 m` |
| `.trafficJam` | 1 | `false` | `20.0 s` | `30 m` |
| `.offRoute`, `.rerouted`, `.arrived`, `.alternateAvailable`, `.commandAck` | 1 | `false` | `20.0 s` | `∞` |

| State / Event | Decision & Ownership |
|---|---|
| Free line, fresh | `.speakNow`: `Always-On` reuses duplex (mute if unmuted, `250 ms` tail); idle activates `.playback`/`.spokenAudio` `[.duckOthers]` on `navSessionQueue` (`120 ms` tail, then deactivate off-MainActor). |
| Assistant responding + imminent cue (fresh) | `.interruptAssistantAndSpeak`: invalidate turnID, cancel LLM/TTS, re-check `isCueFresh` after cancel & prep. `entOnDemand` adopts CallKit session (`endTurn("nav_cue_interrupt")` → `.entReady`, also on external task cancel); `alwaysOnGated` stays muted and resets `.thinking` → `.listeningGated` before unmuting. |
| Assistant responding + `.turnPreview` / non-critical | `.turnPreview` drops; non-critical enters single-slot `DeferredNavigationCueSlot` (`20 s` TTL, flushed by 1 s watchdog when free & fresh). |
| Rider holding floor (`isUserSpeaking`, `.activatingAudio`, `.listening*`) | Never interrupts rider. Time-critical drops; non-critical defers. |
| Active nav cue + higher-priority fresh cue | `.preemptActiveNavCue`: transfer session/mic flags to new `activeNavCueToken` before cancelling old stream. |
| Stale (stopped, `routeID` mismatch, expired, passed) | `.dropStale` (never updates `lastSpokenCue`, never interrupts). `activateRoute` cancels active/deferred cues and rotates `activeRouteID`. |
| Preempted by voice turn / `ENT` #2 / `stopRideVoice` / mute | Clear `activeNavCueToken` before cancelling task so old `defer` cannot deactivate a new turn's session or unmute mic. Only `.commandAck` bypasses mute. |

## D. Background GPU/CPU Policy

Governed by `RideVoicePolicy` (`LLMModels.swift`) and coalesced in `LLMSession.swift` ([ADR-003](decisions/003-background-compute.md)).

| Scenario | Saved `nGpuLayers` | `autoSwitch` | Armed / Rec? | Resulting Action / Runtime |
|---|---|---|---|---|
| Foreground load / arm | `0` | Any | Any | `effectiveGpuLayers = 0` (CPU). |
| Foreground load / arm | `99` | `true` | Any | `99` (Metal). |
| Foreground load / arm | `99` | `false` | Disarmed / Armed | `99` (Metal) when disarmed · **`0` (CPU)** when armed. |
| Transient `.inactive` | Any | Any | Any | Ignored (no churn). |
| Real bg/lock | `0` | Any | Any | `.none` (release lease). |
| Real bg/lock | `99` (or loading) | Any | Idle | **`.unloadIdle`** (lazy reload on next demand). |
| Real bg/lock | `99` (or switching) | Any | Armed / Rec | **`.switchToCPU`** (`n_gpu=0`; `ensureCpuIfLockedBeforeTurn` safety net). |
| Unlock / fg return | `99` (`runtime=0`, idle GGUF) | `true` / `false` | Any | `5 s` opt-in `MetalSwitchPromptBanner` if `true` · stay CPU if `false`. |

- **Lease & coalescing:** Acquire `BackgroundTaskLease` synchronously on `didEnterBackground`, `protectedDataWillBecomeUnavailable`, and `scenePhase == .background`; hold until `!isLoading && !isSwitchingCompute && pendingRuntimeAction == nil`. Check `pendingRuntimeAction` before `prewarm()` (skips Metal prewarm if backgrounded mid-load). Overlapping requests overwrite one slot and drain in `performRuntimeAction`'s loop. Runtime transitions never overwrite persisted `llm.nGpuLayers`.
