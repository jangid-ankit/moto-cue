# User Flows & UI Reference (`ui.md`)

Complete catalog of every screen, sheet, modal, overlay, control, and user flow in **`neurotorq-ai-v1`** (verified directly against `NeuroTorqV1/UI/`, `Navigation/`, `Telemetry/`, and `Voice/`).

For setup and build instructions, see [`dev.md`](dev.md). For architecture, benchmarks, and roadmap, see [`state.md`](state.md).

---

## 1. Navigation Architecture

```mermaid
flowchart LR
    Root["TabView (ContentView)"]

    Root --> T0["Tab 0: Ride (LeanRideView)"]
    Root --> T1["Tab 1: Nav (NavigationLabView)"]
    Root --> T2["Tab 2: Bike & Rides (BluetoothTelemetryView)"]
    Root -. "Developer Lab toggle ON" .-> T3["Tab 3: Lab (ComponentLabView)"]
    Root -. "Developer Lab toggle ON" .-> T4["Tab 4: STT Bench (STTBenchmarkView)"]

    Root -. "Full-screen cover (locks landscape)" .-> Console["Live Console (LiveConsoleView)"]
    Root -. "Global top safeAreaInset (when Console closed)" .-> MetalBanner["MetalSwitchPromptBanner (5 s)"]

    T0 --> Settings["Sheet: Voice & Compute"]
    T0 --> Prompt["Sheet: Prompt (SystemPromptSheet)"]
    T0 --> DevSheet["Sheet: Developer Lab"]
    T0 --> Console

    T1 --> KeySheet["Sheet: Routes API Key"]
    T1 --> Console

    T2 --> ScanSheet["Sheet: Scan OBD2 BLE"]
    T2 --> DiagSheet["Sheet: Bike Diagnostics"]
    T2 --> Share["iOS Share Sheet (Ride CSV)"]

    DevSheet --> LabPane["Component Lab (STT / LLM / TTS)"]
    DevSheet --> BenchPane["STT Benchmark"]
```

- **Default tabs (3):** `Ride`, `Nav`, `Bike & Rides`.
- **Optional tabs (+2):** `Lab` and `STT Bench` appear when **Voice & Compute → Developer Lab** (`ui.developerLabEnabled`) is enabled. Disabling it while on tab `3`/`4` returns to tab `0` (`Ride`).
- **Always-available sheet access:** `Developer Lab` can also be opened from **Ride → `⋯` Overflow Menu → Open Developer Lab** without enabling the extra tabs.
- **UI update gating:** `ContentView` informs `NavigationStore` of active visibility (`setNavTabVisible` / `setConsoleNavVisible`) so GPS/nav `@Published` updates only drive SwiftUI while the app is active (`isAppActive`) and `Nav` or `Live Console` is actually on screen.

---

## 2. Global Chrome & Lifecycle Flows

### 2.1 Appearance & Theme
- Configured in **Voice & Compute → Display & Developer**:
  - **Appearance:** `System` / `Light` / `Dark` (`AppAppearance`). Applied to the root `TabView` and all modal sheets.
  - **Keep Live Console Dark** (shown when Appearance ≠ `Dark`): forces OLED black on the landscape `Live Console` while keeping portrait tabs light/system.

### 2.2 Unlock Metal Opt-In Banner (`MetalSwitchPromptBanner`)
Triggered when returning to foreground after a background lock **if** `Auto-Switch GPU↔CPU` is ON, saved preference is Metal (`nGpuLayers > 0`), a GGUF LLM is loaded, runtime is currently CPU (`nGpuLayers == 0`), and the LLM is idle.
- Displays inside `ContentView`'s top `safeAreaInset` (portrait) or in `LiveConsoleView`'s top layout flow (landscape), **never overlapping** toolbar/top buttons.
- Shows a **5-second shrinking countdown bar**:
  - Tap **`Metal (Xs)`** → hot-switches LFM3 back to Metal GPU (`nGpuLayers = saved`).
  - Tap **`×`** or let timer expire → dismisses banner and **stays on CPU** safely.

### 2.3 Auto-Load on Launch
- If **Voice & Compute → Auto-Load on Launch** (`lab.pipeline.autoLoadOnLaunch`) is ON, models load automatically **only** when `scenePhase == .active` (background CoreBluetooth wakes never load models).

---

## 3. `Ride` Tab (`LeanRideView`)

Primary riding surface with high-frequency data isolated to leaf views (`displayClock`, `MicMeterState`).

### 3.1 Toolbar Actions (Top Right)
| Control | Action |
| :--- | :--- |
| Speedometer icon | Opens full-screen landscape **Live Console**. |
| Gear icon | Opens **Voice & Compute** settings sheet. |
| Speech bubble icon | Opens **Prompt** (`SystemPromptSheet`) editor. |
| `⋯` Overflow menu | **Copy MD Report** (clipboard-only; not saved to `Documents/rides/`; disabled when no turns) · **Clear Conversation** (destructive; clears transcript, gate stats, LLM history; disabled while generating/loading/empty) · **Open Developer Lab**. |

### 3.2 Status Pill Bar (`CompactBikeHeaderView`)
Three compact pills sit at the top of the screen:
1. **`CB350RS` pill:**
   - Dot color: green (`Ready`), blue (`Connected`), amber (`enabled`), gray (`Off`).
   - Short label: `Ready`, `Mode?`, `Off`, `Reconn…`, or raw state.
   - **Tap:** requests phone mode if `canRequestMode && !isReady`; otherwise toggles Honda BTU enable/disable.
2. **`OBD2` pill:**
   - Dot color: green (connected), amber (connecting/reconnecting), gray (off).
   - Short label: `Mock` / `X.X Hz` / `Conn…` / `Reconn…` / `Scan…` / `Tap` (saved adapter present) / `Off`.
   - **Tap flow:** `connecting` → cancel connect · `connected` → disconnect · `scanning` → stop scan · saved adapter exists → reconnect last adapter · otherwise → start BLE scan directly in-place (does not open `OBD2ScanSheet`, unlike **Bike & Rides**).
3. **Voice phase pill (`CompactVoicePhasePill`):**
   - Read-only indicator: `Off` / `ENT Off` / `Arming…` / `Gated` / `ENT Ready` / `Opening…` / `Listening` / `Thinking…` / `Speaking` / `Follow-Up 8s` / `Wait Bike`.

### 3.3 Glanceable Telemetry Strip (`GlanceTelemetryStrip`)
- **Hidden when OBD2 is disconnected.**
- **Visible when connected (real or Mock):** 4 cells updated at `~5 Hz`:
  - `RPM` · `km/h` · `Oil °C` · `Fuel · ~X km` (shows liters + conservative range excluding reserve, or `Fuel L` if unavailable).
- Shows a red **`REC`** badge in the corner while CSV ride logging is active.

### 3.4 First-Run Voice Stack Download Flow (`FirstRunDownloadBanner`)
Visible only when the stack is not yet ready and required assets are missing, downloading, preparing, or errored (banner label displays `~1.2 GB`; note the LLM GGUF alone is `~1.05–1.10 GB` before Moonshine STT and Phonon 31m).
1. User taps **Download & Prepare** → downloads missing STT/LLM/TTS models and loads the stack with live progress bar and status message.
2. While downloading a GGUF: **Cancel** aborts the download.
3. On error: displays error message and button changes to **Retry Download**.
4. Once `app.isStackReady` is true, the banner hides automatically.

### 3.5 Mic Activity Bar & Conversation Feed
- **Mic meter (`LeanMicActivityBar`):** shown only while `stt.isRecording`; displays level bar, dB readout, and state pill (`MUTED`, `OPEN`, `GATED`, or `LIVE`).
- **Conversation feed (`LeanTurnListView`):**
  - **Empty state:** waveform icon, `"Ready to ride"`, and example prompts.
  - **Live partial draft:** italic rounded bubble while user is speaking.
  - **Active response:** `"Speaking…"` (if TTS ready) or `"Answering…"` with streaming text.
  - **Completed turns (newest first):** query, response text, and latency chip:
    - `TTFA X ms` (when TTS played) or `E2E X ms` (no TTS), color-coded: green `≤ 600 ms`, amber `≤ 1000 ms`, red `> 1000 ms`.
    - `Fast-Path` tag for `<1 ms` deterministic answers.
    - When **Show Timing Details** is ON: adds `STT`, `TTFT`, `tok/s`, and `RAM MB` on LLM turns.

### 3.6 Glove-Friendly Action Dock (`RideActionDock`)
| State / Audio Mode | Primary Button | Secondary Button | Third Button (conditional) |
| :--- | :--- | :--- | :--- |
| Disarmed (`Always-On`) | **Start Ride Voice** (green; disabled if loading or selected GGUF not downloaded) | **Mic Only** (blue; lazy-loads stack if needed, or **Pause** amber while recording; disabled while loading) | — |
| Disarmed (`ENT On-Demand`) | **Start Ride Voice** (green; disabled if loading or selected GGUF not downloaded) | — | — |
| Armed (`Always-On`) | **Stop Ride Voice** / **Stop** while generating or speaking (blue when listening, red otherwise) | **Mute** / **Unmute** mic toggle | Speaker-slash **Stop speaking** (only while generating or speaking) |
| Armed (`ENT On-Demand`, `ENT Ready`) | **Stop Ride Voice** (red) | **Ask (ENT)** (blue) | — |
| Armed (`ENT On-Demand`, active turn) | **Stop Ride Voice** / **End · 8s** / **Follow-Up · Stop** *(same button ends the turn or stops Ride Voice depending on phase)* | **Cancel** (amber) | Speaker-slash **Stop speaking** (only while generating or speaking) |
| Loading / Arming | **Preparing…** (spinner, disabled) | Disabled if `Mic Only` | — |

> **Current UI note:** `Ride` has no navigation strip, alt-route banner, or nav mute control in portrait (even while navigating); `Stop Ride Voice` renders blue while listening and red otherwise.

---

## 4. Voice & Handlebar `ENT` Flows

### 4.1 Audio Engine Modes
1. **Always-On Gated (`alwaysOnGated`):**
   - Continuous duplex `AVAudioEngine` with RMS silence gate (`400 ms` pre-roll, `1.2 s` holdover) + optional `+6 dB` running-engine threshold boost when OBD2 reports live `RPM > 0`.
   - Automatic recovery on `AVAudioSession` interruptions, route changes, media-services resets, and input format drift.
   - Mutes mic during TTS playback and unmutes after playback finishes.
2. **ENT On-Demand (`entOnDemand`):**
   - Zero idle mic drain; `AVAudioSession` is deactivated between turns so background music (A2DP) resumes.
   - Session policy (`Automatic`, `CallKit HFP`, `Direct`): `Automatic` uses `Direct` in foreground and `CallKit HFP` when locked/backgrounded; optional **Switch Direct Mode to A2DP for TTS**.
   - Single-turn loop: Activate audio → **8 s** speech window (bypasses RMS gate) → think & speak → brief `250 ms` acoustic tail → optional **8 s Follow-Up Window** → deactivate session back to `ENT Ready`.

### 4.2 Honda `ENT` Short-Tap Priority
Works identically for physical Honda CB350RS handlebar `ENT` taps (gated by **Bike & Rides → Allow Short ENT Voice Trigger**), the **Live Console** voice chip, and **Bike Diagnostics → Simulate ENT Tap**:
1. **Pending faster alternate route (10 s window)?** → Accepts the alternate route without waking the mic *(note: portrait `Ride` does not display this banner)*.
2. **Proactive navigation cue currently speaking?** (`Always-On`) → Interrupts/cancels the nav cue and unmutes mic.
3. **LLM generating or TTS speaking?** → Barge-in / cancels active turn.
4. **`Always-On` locked reconnect fallback (`entReady`)?** → Launches an on-demand HFP turn.
5. **`Always-On` idle listening?** → Toggles mic mute/unmute.
6. **`ENT On-Demand` armed (`entReady`)?** → Starts a single voice turn.
7. **`ENT On-Demand` mid-turn?** → Cancels turn and returns to `ENT Ready`.
8. **Ride Voice disarmed?** → Starts Ride Voice.

### 4.3 Transcript Routing Pipeline (`LLMSession.handlePipelineTranscript`)
Every completed utterance follows this strict order:
1. **Filler suppression:** standalone fragments (`"Okay."`, `"Okay, and uh..."`, `"Uh"`) are ignored silently.
2. **Utility Fast-Path (`<1 ms`):** e.g. `"What's the time?"` → `current_time`.
3. **Navigation Fast-Path (`<1 ms`):** `nav_mute` (including *"stop nav/navigation alerts/cues"*, not stopping navigation), `nav_unmute`, `nav_avoid_tolls` / `allow_tolls`, `nav_avoid_highways` / `allow_highways`, `nav_reroute`, `nav_repeat`, `nav_distance_left`, `nav_eta`, `nav_next_turn` (analytical/fuel-feasibility/traffic-severity questions defer to LLM).
4. **Along-Route POI Search (when navigating):** matches fuel (with brand filters `HP`/`BP`/`Shell`/`Indian Oil`), mechanic, hospital, cafe, food/dhaba/restaurant, mall, restroom. Analytical questions pass POIs into LLM; direct questions speak `RoutePOIClassifier` answer directly (raw HTTP errors are never spoken — falls back to `"Couldn't search along the route right now."`).
5. **Telemetry & Ride Fast-Path (`<1 ms`):** `past_rides_summary`, `ride_avg_rpm`, `ride_avg_speed`, `ride_max_speed`, `ride_avg_kmpl`, `ride_distance`, shortened `ride_summary` (`< 8 s`), `rpm`, `speed`, `throttle`, `oil_temp` (trend/rate questions like *"growing fast?"* defer to LLM), `iat`, `map`, `fuel` (notes reserve excluded), `efficiency`, `diagnostics`. Defers to LLM when disconnected and no saved rides exist (so desk prompt presets work).
6. **On-device LLM fallback (`LFM3` or `Apple FM`):** injects ephemeral `LIVE BIKE STATUS` (including `"engine idling"` when `rpm > 0 && speed < 2`), `NAVIGATION_JSON`, `POIS_*`, `LAST Xs STATS`, and/or `RECENT SAVED RIDES` into `turnContext`, keeping `systemPrompt` static and prefix-cached.

### 4.4 Background / Lock Compute Safety
- Entering real background / screen lock acquires `LLMSession`'s shared `BackgroundTaskLease`:
  - **Idle (Ride Voice off & mic off) on Metal:** *always* unloads resident/loading Metal weights (`.unloadIdle`) to prevent `Error 6`, even when `Auto-Switch GPU↔CPU` is OFF (reloaded lazily next time you start voice/mic/Load All).
  - **Armed or recording on Metal:** switches LFM3 to CPU (`n_gpu = 0`) when `Auto-Switch GPU↔CPU` is ON (skipping mid-load `prewarm()` if locked mid-load); when `Auto-Switch` is OFF, armed Ride Voice runs CPU-only from the start (`effectiveGpuLayers`).
  - **Zero-GPU (already CPU):** no change.
- Returning to foreground triggers the 5 s **MetalSwitchPromptBanner** if eligible (`Auto-Switch GPU↔CPU` must be ON; see §2.2).
- Transient overlays (Control Center, Notification Center) do **not** trigger CPU downgrade.

---

## 5. `Nav` Tab (`NavigationLabView`)

### 5.1 Toolbar Actions (Top Right)
- **Speedometer icon:** Opens landscape **Live Console**.
- **Key icon** (green when configured, amber `key.slash` when missing): Opens **Routes API Key** sheet (legacy title — configures the single Google key `GOOGLE_ROUTES_API_KEY` powering **both** `Routes API v2` and `Places API (New)`):
  - Paste restricted Google API key → **Save to Keychain** (stored in `NeuroTorq.Navigation`, separate from Honda pairing).
  - If stored in Keychain: **Remove Keychain Key**.
  - **Cancel** / **Done**.

### 5.2 Location Permission Flow
- Whenever `locationAuthStatus` is `.notDetermined`, `.denied`, or `.restricted`, an amber warning card appears right above **Destination**:
  - **`.notDetermined`:** `"Location Needed for Routing"` + **Enable Location** (triggers iOS prompt).
  - **`.denied` / `.restricted`:** `"Location Access Off"` + **Open Settings** (deep-links to iOS Settings).
- **Auto-resume:** If the user taps a destination while permission is `.notDetermined`, the pending destination is saved, the iOS prompt appears, and upon tapping **Allow** the error clears and routing **starts automatically** without re-searching or re-tapping.
- Opening the `Nav` tab while already authorized warms a single one-shot GPS fix (`requestLocation()`, never continuous tracking at idle) so autocomplete bias and route start are ready immediately.

### 5.3 Destination Search Flow
- **Search bar:** `"Search place or address"` (word capitalization, Search submit key, clear `×` button).
- **Live autocomplete (Google Places API New):**
  - Starts at `≥ 2` chars with `300 ms` debounce (skipped if input matches `lat,lng`).
  - Biased to current fresh GPS (`languageCode: "en-IN"`, hard-filtered to `includedRegionCodes: ["IN"]`), using session tokens rotated after selection or clear.
  - Displays spinner while loading, inline error if API fails, and up to **6 tappable suggestions** (`primaryText`, `secondaryText`).
  - **Tap suggestion:** dismisses keyboard → calls Place Details (`places/{id}`) → awaits fresh origin GPS fix (up to `8 s`, ignoring transient `locationUnknown`) → computes `TWO_WHEELER` route → triggers **Auto-Record Ride CSV** if enabled and OBD2 is polling → starts tracking + announces route summary cue.
- **Manual fallback (`Compute Route` button or keyboard Search key):**
  - Accepts pasted `lat,lng` (e.g. `18.9438,72.8235`) or raw address text.
- **Keyboard dismissal:**
  - **Done** button in the keyboard toolbar.
  - Interactive drag-to-dismiss on the form (`.scrollDismissesKeyboard(.interactively)`).
  - Automatic dismissal on tapping a suggestion, `Compute Route`, keyboard Search, **Enable Location** / **Open Settings**, or a preset.
- Shows total route API `Calls: N` and last fetch reason/summary.

### 5.4 Mumbai Ride Presets
- Predefined origin/destination pairs (no GPS fix required): **Tap any preset** → dismisses keyboard → replaces any active route using `preset.defaultOptions` (overwriting current avoid-toggles, preserving only `isMuted`) → starts tracking.

### 5.5 Two-Wheeler Options
- **Avoid Tolls** · **Avoid Highways** · **Avoid Tunnels (Optimal Traffic)** (`TRAFFIC_AWARE_OPTIMAL`) · **HIGH_QUALITY Polyline** (curve/hairpin alerts) · **12-min Traffic Refresh (while moving)**.

### 5.6 Active Route HUD (shown only while navigating)
- **Pending faster alternate banner:** `"Faster route saves X min"` with **Accept** button (or press Honda `ENT` within `10 s`).
- **Maneuver header:** rounded distance to next turn, maneuver label, optional time-to-next-step, full instruction text.
- **4-tile strip:** `ETA` (with clock time), `Rem` (`X.X km`, step `i/N`), `Speed` (`ECU`/`GPS`/`SIM`), `Jam` (`X.X km`, `FLYOVER` / `Fly Xm` / `Clear`).
- **Status badges (conditional):** `ON FLYOVER`, `OFF ROUTE (Xm)`, `DEAD RECKONING`, `MUTED`, `CURVE X°`, `Load TTS for audio`.
- **Actions:** **Reroute** · **Mute / Unmute** · **Test Alt** (simulates a 6-min faster alternate banner) · **Stop** (ends navigation, stops GPS/sim, clears cues).

### 5.7 Desk Simulation Controls (shown only while navigating)
- **Simulate / Pause** · **Reset** (scrubs to `0%`) · progress `%`.
- **Sim Speed** slider (`15–120 km/h`, step `5`).
- **Progress Scrub** slider (`0–100%`).
- **Inject +80 m Off-Route Offset** toggle (tests off-route debounce and rerouting).

### 5.8 Along-Route Places (shown only while navigating)
- Horizontal quick-preset chips (`POICategory.quickPresets`): tapping queries Google Places Search Along Route (`travelMode: "DRIVE"`, 10-min POI cache) and highlights the selected category.
- **Include Rating & Live Open Status** toggle (switches between Enterprise & Pro field masks).
- Shows spinner while searching, `Places calls: N`, and **Refresh** (bypasses cache).
- Renders results grouped as `aheadOpen` (`OPEN`/`AHEAD`), `aheadClosed` (`CLOSED`), and `passed` (`PASSED`), showing ahead/passed distance, detour distance, and star rating.

### 5.9 Config, Permissions & Spoken Cue Log
- **Config & Permissions:** shows **Routes API Key** source (`Keychain` / `Build Config` / `Missing (Tap)`) and **Location Auth** (`Not Set` / `Restricted` / `Denied` / `When In Use` / `Always`) with **Request** button when `.notDetermined` or `.authorizedWhenInUse`.
- **Spoken Cue Log:** reverse/chronological log (up to `50` cues) with kind tag, timestamp, and spoken text.
- **Proactive cue arbitration:** when Ride Voice is off, cues speak directly via `.playback`/`.spokenAudio` ducking. While the user is speaking, LLM is generating, or TTS is speaking, time-critical cues drop and 1 non-critical cue is queued in `DeferredNavigationCueSlot` (`20 s` TTL). Muting or stopping nav cancels active and queued cues immediately.

---

## 6. `Live Console` (Landscape Cluster — `LiveConsoleView`)

Full-screen OLED-black (or daylight) instrument cluster. Locks device to landscape on appear and restores portrait on dismiss. All high-frequency data uses isolated leaf observers.

### 6.1 Layout & Interactive Flows
1. **Top Bar:**
   - **Close (`×`)** → unlocks portrait and returns to previous tab.
   - **Combined Status Chip (`ConsoleVoiceChip`):** optional `CB350RS` dot/status + Voice phase dot/status. **Tap:** triggers `ENT` tap if armed, otherwise starts Ride Voice.
   - **Link readout:** `X.X Hz · Y ms` (or `BT <state>` / `Disconnected`).
   - **Mock ride / Stop mock** toggle.
   - **Awake** toggle (`isIdleTimerDisabled` / keep screen awake).
   - **Start log / Stop log** button (red while recording; disabled when disconnected or mock unless already recording).
2. **Compact `MetalSwitchPromptBanner`** (in layout flow; only visible during 5 s unlock prompt).
3. **10 s Alternate-Route ENT Banner** (only visible when `pendingAlternate` active; countdown in seconds; **Tap** accepts alternate route).
4. **24-Segment Progressive RPM Shift Bar:** numeric RPM + `Redline 6k` label; blue → amber → red segments scaled to `6500 RPM`.
5. **Hero Split:**
   - **Left:** large monospaced speed + `km/h` + source pill (`ECU`, `GPS`, or `SIM`).
   - **Right:** instantaneous `Fuel economy` (`km/L`, `L/h`) + **Fuel Range Risk Badge** (`Fuel X.X L · ~Y km` — gray/ok, amber warning when range `< 1.15×` remaining km, red critical when range `<` remaining km) + `Oil` (`cold` `<60°C`, `ok`, `hot` `>115°C` red), `Intake °C`, and `Throttle %`.
6. **Live Nav Strip (`ConsoleNavStripView`, shown only when navigating):**
   - Maneuver icon + distance + step instruction.
   - Badges: `OFF-ROUTE`, `FLYOVER`, `CURVE X°`, `DR`, `Jam X.X km`.
   - `ETA` + remaining `km`.
   - **One-tap Nav Audio Mute / Unmute** button (`speaker.wave.2.fill` / `speaker.slash.fill`).
   - Optional single-line **Next Cached POI pill** below strip (`Next <Category>: <Name> X.X km · open/ahead/closed`).
7. **Ephemeral Voice Reply Caption (`ConsoleVoiceCaptionView`):**
   - Floating non-interactive capsule (`allowsHitTesting(false)`) near the bottom.
   - Shows `"Thinking…"` / streaming reply while generating, holds completed reply while TTS speaks, and auto-hides **`5.5 s`** after speech ends.
8. **Bottom Trip Bar (`ConsoleTripBarView`):**
   - Live additive trip counters (independent of CSV recording): `Trip km`, `Avg km/L`, `Avg km/h`, `Avg rpm`, `Fuel used L`.
   - **Reset (`↻`)** button resets trip counters to zero.

---

## 7. `Bike & Rides` Tab (`BluetoothTelemetryView`)

### 7.1 Bike Connections
- **Honda CB350RS BTU:**
  - Enable/disable toggle (shows device name + state).
  - **Allow Short ENT Voice Trigger** toggle.
  - **Auto-Request Phone Mode** toggle.
  - **Request Phone Mode** button (enabled only when `canRequestMode`).
- **OBD2 Adapter:**
  - Live status badge (`Mock 5.0 Hz` / `X.X Hz` / `Connecting…` / `Reconnecting…` / `Disconnected`), status message, and error line.
  - When disconnected: **Scan OBD2** (starts scan & opens **Scan OBD2 BLE** sheet) · **Reconnect** / **Cancel** (shown if a saved adapter exists).
  - When connected: **Disconnect** (destructive).
  - Always: **Mock Ride / Stop Mock**.
- **Scan OBD2 BLE Sheet (`OBD2ScanSheet`):**
  - Scan status + spinner + **Stop Scan / Scan Again**.
  - Nearby devices list (name, UUID, RSSI dBm) — **Tap device** → connects and dismisses sheet.
  - **Done** stops scan and dismisses.

### 7.2 Tank & Ride Recording
- **Fuel Model** segmented picker: `CB350RS OLS` / `Speed-Density`.
- **Tank status:** `Tank: X.X / Y L` (defaults `15.0 L` capacity, `2.0 L` reserve), `· ~Z km` range estimate, progress bar (amber at/below reserve), and **Refill** button (resets strictly to full `capacityL` & persists — no partial-refill input).
- **Keep Screen Awake** toggle.
- **Auto-Record Ride CSV** toggle (synced with Settings; starts logging automatically when real non-Mock OBD2 begins polling or navigation starts while real OBD2 is polling. Disconnecting OBD2 auto-stops and finalizes the CSV; stopping navigation alone does not).
- **Start Ride CSV / Stop Ride CSV** button (disabled if disconnected/mock unless already recording) + inline `MIL: ON/OFF (N DTC)` badge.

### 7.3 Saved Rides & Diagnostics
- **Saved Rides (`N`):**
  - Empty state: `"No ride CSV files recorded yet."`
  - Each row: filename, distance · duration · avg km/L, **Share** (`ShareLink` exporting raw CSV), and **swipe-to-delete**.
  - Orphan CSVs in `Documents/rides/` are recovered automatically on launch.
- **Diagnostics** row → opens **Bike Diagnostics** sheet (`BikeDiagnosticsSheet`):
  - **OBD2 Link Summary:** status, error, BLE state, phase, sweep/cmd Hz, latency avg/min/max, commands/errors, write mode, MIL/DTC.
  - **ELM327 Raw Console:** command field (default `ATRV`, uppercase) + **Send** (disabled if disconnected or mock) + response printout with elapsed ms.
  - **Supported PIDs:** live value + hex PID + poll mode (`fast`/`slow`/`off`).
  - **Honda BTU Packet Trace:** device, state, last packet, gesture, count, **Simulate ENT Tap** button, and recent packet log.

---

## 8. Settings & Prompt Sheets

### 8.1 Voice & Compute Settings (`VoiceAndComputeSettingsSheet`)
- **Voice Stack & Compute:**
  - 4-tile readout: `STT (CPU)`, `LLM` (shows `CPU (pref: M)` if saved = Metal and runtime = CPU), `TTS`, and live `RAM` + thermal state (refreshed every `2 s`).
  - Action row: **Zero-GPU** preset · **Fast Metal** preset (outlined amber when saved = Metal but currently on CPU, with explanation note) · **Load All** (shown when `stackLoadPlan(forceReload: false).needsAnyAction` is true) / **Reload** (forced full reload once loaded/synced). Hot-switches LLM compute cleanly without reloading STT/TTS when already loaded.
  - **Auto-Switch GPU↔CPU** toggle (*"Drops to CPU on lock; 5s Metal prompt on unlock. Off keeps rides CPU-only."*).
  - **Auto-Load on Launch** toggle.
  - **Auto-Record Ride CSV** toggle (synced with `Bike & Rides`).
- **Audio Mode & Session:**
  - Segmented picker: `Always-On` / `ENT On-Demand` + descriptive subtitle.
  - When **`ENT On-Demand`:** **Session Policy** (`Automatic` / `CallKit HFP` / `Direct`), **8s Follow-Up Window After Reply**, **Switch Direct Mode to A2DP for TTS**.
  - When **`Always-On`:** `MicGateControlStrip` (`Gate` mode: `Always On` / `RMS Gate`, `1T ORT` toggle, threshold slider `-52` to `-14 dB`, `+6dB RPM` boost toggle).
- **Display & Developer:**
  - **Appearance** (`System` / `Light` / `Dark`), **Keep Live Console Dark** (when Appearance ≠ `Dark`), **Show Timing Details**, **Developer Lab**.
- **Runtime Status:** `Ride`, `LLM`, `Last Switch`, `Switch History (n_gpu=X)`, `STT`, `Mic` diagnostic summary, and `Audio Out` debug line (when non-empty).

### 8.2 Prompt Editor (`SystemPromptSheet`)
- Quick preset buttons (highlighted accurately via `SystemPromptPreset.matching(_:)`):
  - **Bike + Route** (`LLMConfig.bikeNavigationSystemPrompt` — static desk/route scenario; not intended for live rides, though listed first)
  - **Telemetry** (`LLMConfig.defaultSystemPrompt` — default live riding prompt)
  - **General** (`generalAssistantPrompt`)
  - **Clear** (red; disabled when empty)
- Monospaced `TextEditor` with live `chars · words` counter.
- **Save & Rewarm:** persists prompt, clears conversation & gate stats, resets/re-prewarms LLM prefix cache, and dismisses. (**Cancel** discards edits.)
- **One-time migration:** On first launch below `lab.llm.systemPromptMigrationVersion = 1`, `LLMSession` silently resets stale saved prompts to `LLMConfig.defaultSystemPrompt`.

---

## 9. Developer Lab & STT Benchmark (`ComponentLabView`, `STTBenchmarkView`)

Accessible via **Ride → `⋯` → Open Developer Lab** (segmented sheet) or tabs **Lab** & **STT Bench** (when `Developer Lab` toggle is ON).

- **`STT` Pane:** Model picker, Update Interval (`0.1s` / `0.2s` / `0.5s`), `Single-Thread ORT (1T)`, comma-separated keyterms editor, **Load/Reload**, **Apply Keyterms**, `MicGateControlStrip`, **Start Mic / Stop Mic**, live partial text & completed transcript list with latency/duration.
- **`LLM` Pane:** Backend picker (`LFM3 Q4_0` / `LFM3 Q4_K_M` / `Apple FM`), GGUF **Download GGUF** / **Cancel** / disk size + **Delete**, Compute picker (`Metal GPU (99)` / `CPU Only (0)`), `CPU Threads` (`2–6`), `Max Tokens` (`24–256`), `Hybrid Prefix Cache`, **Load LLM**, **4 Queries** sweep, **Copy MD**, plus custom prompt field & **Send** with results (`TTFT`, `1st Sent`, `tok/s`, compute label).
- **`TTS` Pane:** Backend picker (`Phonon 31m` / `Moonshine`), `Mimi Precision` (for Phonon), Voice picker, **Load TTS**, **4 Replies** sweep, **Copy MD**, custom text field & **Speak** with results (`TTFA`, `RTFx`, audio duration).
- **`STT Bench`:** `Include Non-Streaming Models` toggle, **Bench** (selected model on bundled `two_cities.wav`), **Sweep All**, **Copy MD**, and results list (avg/min/max ms, load ms, RTF, memory delta/peak, keyterm count).

---

## 10. Key Empty, Disabled & Error States

| Surface | Condition | Visible UX |
| :--- | :--- | :--- |
| `Ride` → Action Dock | Selected GGUF missing on disk | **Start Ride Voice** disabled; **FirstRunDownloadBanner** prompts **Download & Prepare** |
| `Ride` → Feed | No turns yet | `"Ready to ride"` empty prompt with example questions |
| `Ride` → Glance Strip | OBD2 disconnected | Strip hidden to keep UI clean |
| `Nav` → Top | Location `.notDetermined` / `.denied` | Amber warning card with **Enable Location** (auto-resumes route) or **Open Settings** |
| `Nav` → Search | Autocomplete / Details error | Red inline error below search field; manual **Compute Route** (`lat,lng` or address) remains available |
| `Nav` → Search | GPS fix timeout (`> 8 s`) | `"Could not get a GPS fix yet. Move outdoors or retry in a moment."` |
| `Nav` → Places | No matching POIs | `"No <category> found along this route."` (API errors stay in UI, never spoken raw) |
| `Bike & Rides` | No saved CSVs | `"No ride CSV files recorded yet."` |
| `Bike & Rides` / `Console` | Disconnected or Mock mode | **Start Ride CSV** / **Start log** disabled (unless stopping an active recording); ELM327 raw **Send** disabled |
| Any disabled control | `isEnabled == false` | Uses explicit `AppTheme.disabledBackground` / `disabledBorder` / `disabledForeground` tokens for Light & Dark readability |
