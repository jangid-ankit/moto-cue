# moto-cue — Development & Operations

Setup, signing, commands, profiling, and troubleshooting. Agent rules/invariants: [`AGENTS.md`](AGENTS.md). Structure: [`ARCHITECTURE.md`](ARCHITECTURE.md).

## 1. Requirements & Pinned Dependencies

- **Host:** macOS (`arm64` recommended; verified Xcode `27.3` / `27C47`, Swift `5.0`, no `xcodegen`). Release `wholemodule` emits Swift 6 warnings only for `lock()`/`unlock()` in `MoonshineTTSBackend.swift` & `PhononTTSBackend.swift`.
- **Target:** **iOS `17.0+` physical iPhone required** (no simulator slice in `Frameworks/llama.xcframework`). `increased-memory-limit` entitlement enabled; profiled on iPhone 16 (`A18`, iOS `27.3.1`).
- **SwiftPM (`Package.resolved`):** `MoonshineVoice` (`0.1.6`), `FluidAudio` (`0.18.8`).
- **Binary (gitignored):** `Frameworks/llama.xcframework` (`llama.cpp` `b13721`, SHA-256 `3028175c92adbabddf5838077d7ae15b2b970dbab0a6e6fc2aead3c74c92a4cf` pinned in [`scripts/setup-llama.sh`](scripts/setup-llama.sh)).
- **Runtime models (cached on iPhone):** Moonshine `small-streaming-en`, `LFM3-1.7B-QAD-Q4_0.gguf` (`~1.05 GB`) or `Q4_K_M` (`~1.10 GB`), `FluidAudio` `Phonon 31m` (`en_us_Easton`). Optional fallback: Apple `FoundationModels`.

## 2. First-Time Setup

1. **Install `llama.xcframework`:** `./scripts/setup-llama.sh` (`--verify-only` to check, `--force` to replace; verifies `ios-arm64` slice + `GGML_METAL_NO_RESIDENCY`).
2. **Signing (`MotoCue.xcodeproj`):** defaults `com.ankit.motocue` (tests `com.ankit.MotoCueTests`), `Automatic` signing, `MotoCue/MotoCue.entitlements` (`increased-memory-limit`, `keychain-access-groups = $(AppIdentifierPrefix)com.ankit.motocue`). Forks must change `DEVELOPMENT_TEAM` + bundle ID + Keychain group; original owner must keep `com.ankit.motocue` for Honda pairing. Enable iPhone Developer Mode.
3. **Google API key (Routes API + Places API New, iOS Bundle ID restricted):**
   - Recommended: **Nav → key icon** → Keychain `MotoCue.Navigation`.
   - Optional: `cp Config/Local.xcconfig.example Config/Local.xcconfig` and set `GOOGLE_ROUTES_API_KEY = <KEY>` (never commit).
   - Autocomplete defaults to `languageCode: "en-IN"` and `includedRegionCodes: ["IN"]`.
4. **Spotify Web API (optional, Premium required for playback control):**
   - Create an app in the Spotify Developer Dashboard (Web API only, Personal tier allows your account + up to 5 test users), add Redirect URI `motocue://spotify-callback`, and paste the **Client ID** under **Voice & Compute → Spotify Voice Control** (stored in Keychain `MotoCue.Spotify`; OAuth PKCE needs no Client Secret).
   - Scopes: `user-read-playback-state`, `user-modify-playback-state`, `user-read-currently-playing`, `playlist-read-private`, `playlist-read-collaborative`. Users upgrading from Phase 1 must **Disconnect → Connect Spotify** once to grant playlist scopes (otherwise `GET /v1/me/playlists` returns `HTTP 403 insufficient client scope`).
   - Playlists are paginated up to `200` from `/v1/me/playlists` (only saved/followed library playlists appear; save/follow public Spotify editorial playlists to switch to them by voice).
   - iPhone does not support remote Spotify volume (`supports_volume: false`). Start playback in Spotify once before invoking commands so an active device exists.
5. **Permissions (`Info.plist`):** Bluetooth (`Always`/`Peripheral`), Location (`When In Use`/`Always`), Mic; background modes `bluetooth-central`, `audio`, `voip`, `location`; `UIFileSharingEnabled = YES`.

## 3. Build, Test & Profile Commands

Use [`scripts/dev.sh`](scripts/dev.sh) (set `MOTOCUE_UDID=<UDID>` if multiple phones):

```sh
./scripts/dev.sh devices    # List connected devices
./scripts/dev.sh symbols    # iOS 17+ SF Symbol audit
./scripts/dev.sh unit       # Pure-Swift XCTests on macOS (~0.25 s cached / ~3 s after test edit; optional Suite[/test])
./scripts/dev.sh check      # llama verify + symbols + Debug build-for-testing (generic/platform=iOS, no phone)
./scripts/dev.sh verify     # symbols + llama verify + macOS unit tests + signed Release install
./scripts/dev.sh release    # Build & install signed Release only (retries once on CoreDevice 1011)
./scripts/dev.sh test       # On-device iPhone XCTests (unlock iPhone; supports -only-testing: & --reinstall-release)
```

- **macOS unit tests (`dev.sh unit`):** Compiles the pure-Swift `MotoCue` slice (skipping `MoonshineVoice`, `FluidAudio`, and `llama.xcframework`) plus `MotoCueTests/*.swift` into gitignored `.build/mac-tests/MotoCueTests.xctest` and runs `xcrun xctest` incrementally (`~0.25 s` cached, `~3.3 s` after test edit, optional `Suite[/testMethod]` filter). Keep new pure testable logic in macOS-clean files (no unguarded `UIKit` / `MoonshineVoice` / `FluidAudio` imports); gate iOS-only assertions with `#if canImport(UIKit)` / `#if os(iOS)` so they still run under `dev.sh test`.
- **Device note:** `verify` runs unit tests on macOS and installs **Release** once (no Debug install, no unlock wait during tests; `~11.5 s` cached / `~39 s` after `MotoCue` Swift edit on Wi-Fi). Use `dev.sh test` only when verifying real-iPhone APIs (BLE/CallKit/Keychain entitlements), and keep the iPhone unlocked (`xcodebuild test` stalls while locked). `xcodebuild test` installs **Debug** (`-Onone`), skewing CPU/power; always finish with `verify` or `release`.
- **Build timing & caching:** `dev.sh` enables `-showBuildTimingSummary` (set `DEV_TIMING=0` to disable) and passes `-skipPackagePluginValidation -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile` when `Package.resolved` exists. Version/SHA changes stay isolated to `MotoCue` via `Config/BuildVersion.xcconfig`, so `FluidAudio` (`456` files) stays cached (`0.00 s` across commits/dirty flips).
- **Desk test (no bike):** **Bike & Rides → Mock Ride** (`~5 Hz`, ignored by `Auto-Record Ride CSV`), **Nav → Preset → Simulate**, **Bike & Rides → Diagnostics → Simulate ENT Tap** (bypasses `allowTap`), **Voice & Compute → Developer Lab**.
- **Profiling:** Signed **Release** over wireless CoreDevice using `xcrun xctrace` (`Power Profiler`, `Time Profiler`, `SwiftUI`, `Audio System Trace`, `Leaks`). Export via track XPath (`/trace-toc/run[@number="1"]/tracks/track[@name="Leaks"]/details/detail[@name="Leaks"]` or `Allocations`/`Statistics`). Save write-ups in `docs/benchmarks/` (no `.trace` files in Git). Baseline: [`docs/benchmarks/2026-12-28-power-profiling.md`](docs/benchmarks/2026-12-28-power-profiling.md).

### Versioning & Ride Log Traceability

- `MARKETING_VERSION` (`CFBundleShortVersionString`) uses SemVer (`0.10.0`, staying `< 1.0.0` until real-bike `Release` soak passes).
- `scripts/dev.sh` writes `CURRENT_PROJECT_VERSION` (`git rev-list --count HEAD`) and `GIT_COMMIT_SHA` (`git rev-parse --short HEAD`, `-dirty` when uncommitted) into gitignored `Config/BuildVersion.xcconfig` (included only by the `MotoCue` target via `Config/Secrets.xcconfig`, which defaults `CURRENT_PROJECT_VERSION = 1` for clean checkouts). This avoids global `xcodebuild` CLI overrides that invalidate `FluidAudio`/`MoonshineVoice` Release caches.
- `ride_*.jsonl` `session_start` records `app_version`, `build_number`, `git_sha`, and `app_build` (`"0.10.0 (39, 461130b)"`).
- Tag ride/release commits with annotated `vMAJOR.MINOR.PATCH` tags (e.g., `git tag -a v0.10.0 -m "..."`).

## 4. Google REST Request Constraints

- Always send `X-Ios-Bundle-Identifier` (else HTTP 403) and `languageCode: "en-IN"` (else regional non-English turns).
- Never combine `NARROW_ROAD_INFO_ON_POLYLINE` + `TWO_WHEELER` or `optimizeWaypointOrder` + `FLYOVER_INFO_ON_POLYLINE`.
- Omit `computeAlternativeRoutes` with intermediates; handle omitted proto3 `0` indices.
- Keep `routingParameters.travelMode: "DRIVE"` in Places Search Along Route (else HTTP 400).
- Guard `CLLocationManager.startUpdatingLocation()` by authorization status.

## 5. Troubleshooting

| Symptom | Fix |
|---|---|
| Simulator build fails (`missing llama slice`) | Use `./scripts/dev.sh check` (`generic/platform=iOS`) or physical iPhone. |
| Missing/mismatched `llama.xcframework` | `./scripts/setup-llama.sh` (or `--force`). |
| Google HTTP 403 / 400 | Check `Routes API` + `Places API (New)` + bundle-ID match (403); keep `travelMode: "DRIVE"` (400). |
| No autocomplete outside India | `GooglePlacesClient` hard-filters `includedRegionCodes: ["IN"]`. |
| `xcodebuild test` hangs | Unlock and keep iPhone awake. |
| `CoreDeviceError 1011` | Retry `./scripts/dev.sh release`. |
| High idle CPU | Ensure signed **Release** is installed (not **Debug**). |
| Honda BTU won't auto-reconnect | Bundle ID / Keychain group changed; re-pair once. |
| No origin GPS fix | Grant Location permission in **Nav** tab / Settings. |

Hygiene check before commit: `git status -s && git diff --stat` (no `Config/Local.xcconfig`, `Frameworks/`, or raw `.csv`/`.jsonl`).
