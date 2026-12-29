# NeuroTorq — Behavioral Contracts (`docs/FLOWS.md`)

Non-obvious behavioral contracts and state machines only (replaces the removed `ui.md` screen catalog). Update only when underlying logic changes. Source code under `NeuroTorqV1/` is authoritative.

---

## A. ENT Tap Priority

Entrypoint: `RideVoiceCoordinator.triggerEntTap()` (`NeuroTorqV1/Voice/RideVoiceCoordinator.swift`).

```mermaid
flowchart TD
    Tap["ENT Tap Event"] --> Alt{"Pending 10 s faster alternate route?"}
    Alt -- Yes --> Accept["consumePendingEntConfirmation() -> switch route (mic stays off)"]
    Alt -- No --> Mode{"audioEngineMode"}

    Mode -- alwaysOnGated --> NavCue{"activeNavCueToken != nil?"}
    NavCue -- Yes --> CancelCue["Cancel nav cue (keep deferred slot) -> unmute if armed & recording"]
    NavCue -- No --> Busy{"llm.isGenerating || tts.isSpeaking?"}
    Busy -- Yes --> BargeIn["cancelActiveTurn('ent_barge_in')"]
    Busy -- No --> Fallback{"isRideVoiceArmed && ridePhase == .entReady?"}
    Fallback -- Yes --> OnDemand1["startOnDemandEntTurn() (CallKit HFP fallback)"]
    Fallback -- No --> Mute{"isRideVoiceArmed && stt.isRecording?"}
    Mute -- Yes --> ToggleMute["Toggle stt.setMuted(!stt.isMicMuted)"]
    Mute -- No --> Start1["startRideVoice()"]

    Mode -- entOnDemand --> Armed{"isRideVoiceArmed?"}
    Armed -- No --> Start2["startRideVoice()"]
    Armed -- Yes --> Phase{"ridePhase"}
    Phase -- .entReady --> OnDemand2["startOnDemandEntTurn() (cancels active nav cue first)"]
    Phase -- "activating / listening* / thinking / speaking" --> CancelTurn["cancelActiveTurn('ent_cancel') -> .entReady"]
    Phase -- .waitingBikeReconnect --> Wait["No-op ('Waiting for Honda Ready…')"]
    Phase -- ".arming / .off / .listeningGated" --> Noop["No-op"]
```

### Ordered Decision Table

| Priority | Precondition | Mode(s) | Resulting Action |
|---:|---|---|---|
| 1 | `navigation?.consumePendingEntConfirmation() == true` (10 s window) | Both | Accepts faster alternate route **without** waking mic; preempts all voice/barge-in actions. |
| 2 | `activeNavCueToken != nil` | `alwaysOnGated` | Cancels active proactive nav cue (does **not** clear `deferredCueSlot`); unmutes mic if armed, recording, and not interactive. |
| 3 | `llm.isGenerating \|\| tts.isSpeaking` | `alwaysOnGated` | Barge-in: `cancelActiveTurn(reason: "ent_barge_in")`. |
| 4 | `isRideVoiceArmed && ridePhase == .entReady` | `alwaysOnGated` | Locked reconnect fallback: runs `startOnDemandEntTurn()` via CallKit HFP. |
| 5 | `isRideVoiceArmed && stt.isRecording` | `alwaysOnGated` | Toggles mic mute/unmute. |
| 6 | `isRideVoiceArmed && ridePhase == .entReady` | `entOnDemand` | Runs `startOnDemandEntTurn()` (which cancels any active nav cue before activating audio). |
| 7 | `isRideVoiceArmed && ridePhase` in `{activatingAudio, listeningTurn, listeningFollowUp, thinking, speaking}` | `entOnDemand` | `cancelActiveTurn(reason: "ent_cancel")` and transitions to `.entReady`. *(If `.waitingBikeReconnect`, updates banner only; `.arming`/`.off`/`.listeningGated` are no-ops.)* |
| 8 | `!isRideVoiceArmed` (and no pending alt route) | Both | Calls `startRideVoice()`. |

### Overlapping Conditions & Input Differences

- **Overlapping alt route + active TTS/cue:** Priority #1 always wins during the 10 s alternate-route window — even while TTS is speaking or generating — so an `ENT` tap intended to barge in will accept the route instead.
- **Physical Honda `ENT` vs simulated vs Console chip:**
  - **Physical CB350RS `ENT`** (`HondaBTUManager`): gated by `honda.allowTap` (default `true`) via `requestsVoice(allowTap:)` before invoking `onShortEntTap`.
  - **Simulated `ENT` Tap** (`HondaBTUStore.simulateEntShortTap()`): calls `manager.triggerVoice()` directly, **bypassing `honda.allowTap`**.
  - **`LiveConsoleView` voice chip:** calls `rideVoice.triggerEntTap()` only when `isRideVoiceArmed`; when disarmed it calls `rideVoice.toggleRideVoice()`, skipping priority #1 (pending alternate-route acceptance).

---

## B. Transcript Routing Order

Entrypoint: `LLMSession.handlePipelineTranscript(...)` (`NeuroTorqV1/Voice/LLMSession.swift`) delegating to `DeterministicIntentRouter` and `BikePromptFormatter`.

```mermaid
flowchart TD
    In["Completed STT utterance"] --> Empty{"Blank?"}
    Empty -- Yes --> Drop["Return"]
    Empty -- No --> Filler{"isFillerOnlyUtterance?"}
    Filler -- Yes --> Ignore["Log & ignore silently"]
    Filler -- No --> Gen{"isGenerating?"}
    Gen -- Yes --> Skip["Skip overlapping transcript"]
    Gen -- No --> Util["1. Utility Fast-Path (tryUtilityAnswer)"]

    Util -- Match --> SpeakFast["Speak via TTS (<1 ms, 0 LLM)"]
    Util -- Nil --> Nav["2. Navigation Fast-Path (tryNavigationIntent)"]
    Nav -- Match --> SpeakFastNav["Speak via TTS + execute nav command after drain"]
    Nav -- Nil --> POI{"navigation.isNavigating && parsePOISearchIntent?"}

    POI -- Match --> FetchPOI["fetchAndClassifyPOIs (10-min cache)"]
    FetchPOI -- "Result & !isAnalytical" --> SpeakPOI["Speak RoutePOIClassifier answer"]
    FetchPOI -- "Result & isAnalytical" --> TelCheck["Continue with dynamicPOIContext"]
    FetchPOI -- "Nil & poiError != nil & !isAnalytical" --> SpeakPOIErr["Speak generic fallback (hide raw HTTP error)"]
    FetchPOI -- "Otherwise" --> TelCheck

    POI -- "No match" --> Tel["3. Telemetry / Ride Fast-Path (tryDeterministicAnswer)"]
    TelCheck --> Tel
    Tel -- Match --> SpeakFast
    Tel -- Nil --> Ready{"LLM isReady?"}
    Ready -- No --> Err["Set status 'LLM not ready' & return"]
    Ready -- Yes --> Ctx["Build ephemeral turnContext (BikePromptFormatter)"]
    Ctx --> LLM["4. Stream LLM (LFM3 / Apple FM) + PhraseChunker -> TTS"]
```

### Routing Precedence & Bypass Rules

1. **Pre-guards:** Blank utterances return immediately; standalone fillers (`isFillerOnlyUtterance`) are ignored silently; transcripts arriving while `isGenerating == true` are skipped.
2. **Utility deterministic (`<1 ms`):** `tryUtilityAnswer(query:)` runs first (e.g., current time).
3. **Navigation deterministic (`<1 ms`):** `tryNavigationIntent(...)` runs only if utility returned `nil`; mutating nav commands (`mute`, `unmute`, `avoid`/`allow`, `reroute`) execute **after** TTS drains. Analytical, fuel-feasibility, and traffic-severity questions return `nil` to reach the LLM.
4. **Along-route POI search:** Runs only when `utility == nil && navIntent == nil && navigation.isNavigating` and `parsePOISearchIntent` matches.
   - Direct (`!isAnalytical`): speaks `RoutePOIClassifier.formatSpokenAnswer(...)`.
   - Analytical (`isAnalytical`): stores `RoutePOIClassifier.formatForPrompt(...)` as `dynamicPOIContext` and continues to telemetry/LLM routing.
   - Lookup failure (`poiSet == nil && poiError != nil && !isAnalytical`): speaks `"Couldn't search along the route right now."` — raw HTTP errors stay in `navigation.poiError` and are never spoken.
5. **Telemetry & ride deterministic (`<1 ms`):** `tryDeterministicAnswer(..., deferToPromptWhenDisconnected: true)` handles simple direct queries.
   - **Analytical / trend bypass:** Queries containing reasoning/comparison/trend/history words (e.g., `why`, `compare`, `trend`, `explain`, `should`, `last N`, oil-temp rate/change verbs) bypass deterministic answers and defer to the LLM.
   - **Disconnected telemetry:** When `deferToPromptWhenDisconnected == true` and neither live OBD2/riding nor saved rides exist (`!hasRealContext`), deterministic telemetry routing returns `nil` so LLM/desk prompt presets can answer.
6. **LLM fallback, ephemeral `turnContext` & ENT-scoped follow-up memory:** `BikePromptFormatter.buildEphemeralTurnContext(...)` returns `nil` (no context injected) unless at least one holds (checking both current `query` and `priorQueries` on ENT follow-ups so pronoun queries like *"Which one is closer?"* inherit fresh context):
   - `(hasLiveOrRides && (isBikeQuery || windowSec != nil || pastLimit != nil))`
   - `(hasNav && (isNavQuery || isBikeQuery))`
   - `(poiContext != nil && isNavQuery)`
   When non-nil, only the relevant blocks (`LIVE BIKE STATUS`, `NAVIGATION_JSON`, `POIS_*`, `LAST Xs STATS`, `RECENT SAVED RIDES`) are appended to the turn; `systemPrompt` stays static ([ADR-002](decisions/002-ephemeral-context.md)).
   - **Follow-up memory (`ENT On-Demand` only):** `RideVoiceCoordinator.runOnDemandEntTurn` holds a local `ConversationHistoryBuffer(maxTurns: 4)` (spoken `user`/`assistant` text only, never old telemetry blocks; fast-path + LLM completed turns included, cancelled turns excluded). `LlamaLFM3Backend` emits native ChatML turns after the cached static system prefix; `FoundationModelsBackend` prepends `RECENT CONVERSATION:`. Memory is destroyed immediately when the ENT session closes (`8 s` silence, cancel, filler exit, `maxFollowUpTurns = 4`, bike disconnect, or nav-cue preemption). `Always-On Gated` stays single-turn. `voice_turn` logs `history_turns`.

---

## C. TTS Cue Arbitration

Coordinated across `NavigationStore` (`DeferredNavigationCueSlot`, `NavigationCueFreshness`, `NavigationSpeechPolicy`) and `RideVoiceCoordinator` (`activeNavCueToken`, `alwaysOnTurnID`, `onDemandTurnID`). Updates the base policy recorded in [ADR-007](decisions/007-navigation-arbitration.md) so imminent maneuver/hazard cues can interrupt active assistant responses without playing stale cues.

```mermaid
sequenceDiagram
    participant Nav as NavigationStore
    participant Pol as Freshness / SpeechPolicy
    participant RVC as RideVoiceCoordinator
    participant Audio as AVAudioSession / TTS / Mic

    Nav->>Pol: emitOrEnqueueCue(cue) (stamps routeID)
    alt Stale (stopped, routeID mismatch, age >= maxFreshAgeSec, step/along overshoot)
        Pol-->>Nav: .dropStale (suppress, do not update lastSpokenCue)
    else Muted (and kind != .commandAck) OR TTS unready/sweeping OR rider holding floor
        Pol-->>Nav: .drop (time-critical) or .deferNonCritical (20 s single slot)
    else Assistant responding (LLM/TTS/thinking/speaking) AND cue.canInterruptAssistant
        Pol-->>RVC: .interruptAssistantAndSpeak
        RVC->>Audio: invalidate turnID, cancel task/LLM, stopSpeaking(); adopt coordinator session or mute duplex mic
        RVC->>Pol: re-check isCueFresh() after async cancel & TTS prep
        RVC->>Audio: speak cue -> defer restores ENT Ready (endTurn) or unmutes Always-On mic
    else Active nav cue AND cue.speechPriority > activeNavCuePriority
        Pol-->>RVC: .preemptActiveNavCue
        RVC->>Audio: transfer session/mic flags to new token, cancel old stream, re-check freshness, speak cue
    else Line free
        Pol-->>RVC: .speakNow
        RVC->>Audio: duplex (mute mic, 250 ms tail) OR idle (.playback/.spokenAudio [.duckOthers], 120 ms tail)
    end
```

### Cue Urgency & Staleness Rules

| Cue Kind(s) | `speechPriority` | `canInterruptAssistant` | `maxFreshAgeSec` | `passToleranceM` |
|---|---:|---|---:|---:|
| `.turnNow` | 3 | `true` | `4.0 s` | `15 m` |
| `.hairpin`, `.curve` | 2 | `true` | `5.0 s` | `10 m` |
| `.turnWarning` | 2 | `true` | `8.0 s` | `15 m` |
| `.flyover` | 2 | `true` | `10.0 s` | `20 m` |
| `.turnPreview` | 1 | `false` | `15.0 s` | `15 m` |
| `.trafficJam` | 1 | `false` | `20.0 s` | `30 m` |
| `.offRoute`, `.rerouted`, `.arrived`, `.alternateAvailable`, `.commandAck` | 1 | `false` | `20.0 s` | `∞` |

### Decision Matrix

| State / Event | Proactive Nav Cue Behavior | Audio Session & Mic Ownership |
|---|---|---|
| Ride Voice `Off` or `ENT Ready` (line free, fresh) | `.speakNow` via `speakProactiveNavigationCue`. | RVC activates `.playback` / `.spokenAudio` `[.duckOthers]` (never CallKit), waits `120 ms` tail, then deactivates. |
| `Always-On` idle listening (line free, fresh) | `.speakNow`. | Reuses duplex session; mutes mic only if previously unmuted, waits `250 ms` tail, restores mic only if still non-interactive and not `.waitingBikeReconnect`. |
| Assistant responding (`llm.isGenerating`, `tts.isSpeaking`, `.thinking`, `.speaking`) + imminent cue (fresh) | `.interruptAssistantAndSpeak`. Invalidates `alwaysOnTurnID`/`onDemandTurnID`, cancels LLM (`cancelEpoch`) & stops TTS before opening cue stream; re-checks `isCueFresh` after async cancel and TTS prep. | `entOnDemand`: adopts active coordinator session (zero CallKit teardown churn), calls `prepareForTTSAsync()`, then `endTurn("nav_cue_interrupt")` -> `.entReady` in `defer`. `alwaysOnGated`: keeps duplex session muted, resets `.thinking` -> `.listeningGated` before unmuting mic in `defer`. Cancelled `LLMSession.handlePipelineTranscript` skips `finishLiveSpeakingState()` / `muteMic?(false)` / post-drain `navCommand`. |
| Assistant responding + `.turnPreview` or non-critical cue | `.turnPreview` drops (`.drop`); non-critical enters single-slot `DeferredNavigationCueSlot` (replaces prior slot, **`20 s` TTL**). | Active voice turn retains full ownership; `watchdogTimer` (1 s, `.common` runloop) flushes deferred slot once free, unexpired, and still fresh (`recordInLog: false`). |
| Rider holding floor (`stt.isUserSpeaking`, `.activatingAudio`, `.listeningTurn`, `.listeningFollowUp`) | Never interrupts the rider. Time-critical cues drop; non-critical cues enter `DeferredNavigationCueSlot`. | Rider keeps mic / session ownership intact. |
| Active nav cue + higher-priority fresh cue (e.g., `.turnNow` > `.turnWarning` / `.trafficJam`) | `.preemptActiveNavCue`. | Transfers `duplexActive`/`wasMuted`/`activatedPlaybackSession`/`adoptedCoordinator`/`didInterruptAssistant` flags synchronously to the new `activeNavCueToken` before cancelling the old stream. |
| Stale cue (stopped, `routeID` mismatch, age ≥ `maxFreshAgeSec`, `currentStepIndex >= targetStepIndex`, or `currentAlongM > targetAlongM + passToleranceM`) | `.dropStale` (logged, never updates `lastSpokenCue`, never interrupts). Route change in `activateRoute` also cancels active/deferred cues and rotates `activeRouteID`. | If suppressed after interrupting an assistant turn, `defer` still ends the adopted session or restores `.listeningGated` + mic mute cleanly. |
| Preempted by voice turn start, `ENT` #2, `stopRideVoice()`, or Nav Mute | `clearActiveNavCueState()` clears token before task cancel; `stream.cancel()` + `tts.player.stop()` run immediately. `stopRideVoice()`, `activateRoute`, and Nav Mute also clear `deferredCueSlot`. | Cancelled cue's `defer` checks `stillOwnsLine` (`activeNavCueToken == token && !Task.isCancelled`) so it **cannot** deactivate a new turn's session, reset `isSpeaking`, or unmute the mic. Only `.commandAck` bypasses Nav Mute (and remains fresh without an active route). |

---

## D. Background GPU/CPU Policy

Governed by pure `RideVoicePolicy` (`NeuroTorqV1/Voice/RideVoiceCoordinator.swift`) and coalesced execution inside `LLMSession` (`NeuroTorqV1/Voice/LLMSession.swift`). See [ADR-003](decisions/003-background-compute.md) for rationale.

```mermaid
stateDiagram-v2
    [*] --> Unloaded
    Unloaded --> MetalFG : Load (saved=99, active, !(armed && !autoSwitch))
    Unloaded --> CPULoaded : Load (saved=0 OR bg OR (armed && !autoSwitch))

    MetalFG --> MetalFG : Transient .inactive (Control Center / banner) — ignored
    MetalFG --> Unloaded : Real background/lock & idle (Ride off & mic off) [.unloadIdle]
    MetalFG --> CPULoaded : Real background/lock & armed/recording [.switchToCPU]

    CPULoaded --> CPULoaded : Foreground return & Auto-Switch OFF (stays CPU)
    CPULoaded --> Prompt5s : Foreground return & Auto-Switch ON & saved=99 & idle LLM
    Prompt5s --> MetalFG : Tap 'Metal (Xs)' (acceptMetalSwitchPrompt)
    Prompt5s --> CPULoaded : Dismiss '×' or 5 s timer expires

    MetalFG --> CPULoaded : Manual Zero-GPU preset
    CPULoaded --> MetalFG : Manual Fast Metal (allowed only if active & !(armed && !autoSwitch))
```

### Decision Table (`RideVoicePolicy` + `LLMSession`)

| Scenario | Saved Pref (`nGpuLayers`) | `autoSwitchOnBackground` | Armed / Recording? | Resulting Action / Runtime `nGpuLayers` |
|---|---|---|---|---|
| Foreground load / arm | `0` (`Zero-GPU`) | Any | Any | `effectiveGpuLayers = 0` (CPU). |
| Foreground load / arm | `99` (`Metal`) | `true` | Any | `effectiveGpuLayers = 99` (Metal). |
| Foreground load / arm | `99` (`Metal`) | `false` | **Disarmed** | `effectiveGpuLayers = 99` (Metal). |
| Foreground load / arm | `99` (`Metal`) | `false` | **Armed** | **`effectiveGpuLayers = 0` (CPU-only from the start)** so locking never crashes Metal. |
| Transient `.inactive` (Control Center, notification banner, app switcher peek) | Any | Any | Any | **Ignored** (`handleScenePhaseChange(.inactive)` is a no-op). |
| Real background / lock (`didEnterBackground`, `protectedDataWillBecomeUnavailable`, `scenePhase == .background`) | `0` | Any | Any | `.none` (releases `BackgroundTaskLease` immediately). |
| Real background / lock | `99` (resident or mid-load) | **`true` or `false`** | **Idle** (Ride off & mic off) | **`.unloadIdle`** — always unloads Metal weights regardless of `autoSwitchOnBackground` (lazy reload next voice/mic/Load All). |
| Real background / lock | `99` (or switching/loading) | `true` | **Armed or recording** | **`.switchToCPU`** (`n_gpu = 0`); `ensureCpuIfLockedBeforeTurn` adds a pre-turn safety guard if still non-active. |
| Real background / lock | `99` | `false` | **Armed or recording** | Already `0` from `effectiveGpuLayers`; if somehow `!= 0` or mid-load/switch, `backgroundLLMAction` still forces **`.switchToCPU`**. |
| Unlock / foreground return | `99` (`runtime == 0`, GGUF loaded, LLM idle, not loading/switching) | **`true`** | Any | Shows **5 s `MetalSwitchPromptBanner`** (`shouldOfferMetalSwitchOnUnlock == true`); tap switches to Metal, ignore/dismiss stays on CPU. |
| Unlock / foreground return | `99` (`runtime == 0`) | **`false`** | Any | **No 5 s banner**; stays on CPU (settings UI shows saved-Metal vs runtime-CPU indicator while disarmed/applicable). |

### Concurrency & Lease Invariants

- **Shared `BackgroundTaskLease`:** Acquired synchronously on `didEnterBackgroundNotification`, `protectedDataWillBecomeUnavailableNotification`, and `scenePhase == .background`. Calls `endBackgroundTask(_:)` synchronously inside the expiration handler. Released only when `!isLoading && !isSwitchingCompute && pendingRuntimeAction == nil`.
- **Mid-load & mid-prewarm transitions:** Both `loadSelectedBackend` and `performRuntimeAction` check `pendingRuntimeAction` right after `instance.load(...)` and before `instance.prewarm(...)`. If backgrounded mid-load, Metal `prewarm()` is skipped entirely (either unloading immediately on `.unloadIdle` or chaining `.switchGpuLayers(0)`).
- **Pending action coalescing:** `LLMSession` holds one `pendingRuntimeAction` slot; overlapping `switchRuntimeGpuLayers` / `requestIdleUnload` calls during an in-flight load or switch overwrite it with the latest request and drain sequentially in `performRuntimeAction`'s `while` loop so lock transitions are never dropped.
- **Duplicate-background guard:** `isInBackground` deduplicates overlapping UIKit + SwiftUI background notifications; if a background `.switchToCPU` finishes after the app has already returned `.active`, `maybePresentMetalSwitchPrompt()` is re-checked.
- **Saved preference vs runtime backend:** Runtime transitions (`0` ↔ `99` or `.unloadIdle`) never overwrite persisted `llm.nGpuLayers`. Only explicit user presets (`Zero-GPU` / `Fast Metal`) mutate the saved preference.
