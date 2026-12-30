import CoreLocation
import Foundation
import UIKit

/// Holds at most one non-critical deferred navigation cue with a short TTL so stale
/// announcements never blurt out long after a voice turn or Ride Voice stop.
struct DeferredNavigationCueSlot: Equatable, Sendable {
  static let defaultTTLSec: TimeInterval = 20.0

  private(set) var cue: NavigationCue?
  private(set) var expiresAt: Date?

  mutating func enqueueIfEligible(
    _ cue: NavigationCue,
    now: Date = Date(),
    ttlSec: TimeInterval = defaultTTLSec
  ) {
    guard !cue.isTimeCritical else { return }
    self.cue = cue
    self.expiresAt = now.addingTimeInterval(ttlSec)
  }

  mutating func clear() {
    cue = nil
    expiresAt = nil
  }

  mutating func pruneIfExpired(now: Date = Date()) {
    guard let expiresAt, now >= expiresAt else { return }
    clear()
  }

  mutating func dequeueIfValid(now: Date = Date()) -> NavigationCue? {
    guard let cue, let expiresAt else { return nil }
    clear()
    return now < expiresAt ? cue : nil
  }
}

/// Pure staleness gate preventing late or post-maneuver navigation cues from playing.
enum NavigationCueFreshness {
  static func staleReason(
    for cue: NavigationCue,
    isNavigating: Bool,
    activeRouteID: UUID?,
    currentStepIndex: Int,
    currentAlongM: Double,
    now: Date = Date()
  ) -> String? {
    if cue.kind == .commandAck {
      return now.timeIntervalSince(cue.timestamp) < cue.kind.maxFreshAgeSec ? nil : "age_expired"
    }
    guard isNavigating else { return "not_navigating" }
    if let cueRouteID = cue.routeID, cueRouteID != activeRouteID {
      return "route_mismatch"
    }
    if now.timeIntervalSince(cue.timestamp) >= cue.kind.maxFreshAgeSec {
      return "age_expired"
    }
    if let targetStep = cue.targetStepIndex, currentStepIndex >= targetStep {
      return "step_passed"
    }
    if let targetAlongM = cue.targetAlongM,
       cue.kind.passToleranceM.isFinite,
       currentAlongM > targetAlongM + cue.kind.passToleranceM
    {
      return "overshoot_m"
    }
    return nil
  }

  static func isFresh(
    _ cue: NavigationCue,
    isNavigating: Bool,
    activeRouteID: UUID?,
    currentStepIndex: Int,
    currentAlongM: Double,
    now: Date = Date()
  ) -> Bool {
    staleReason(
      for: cue,
      isNavigating: isNavigating,
      activeRouteID: activeRouteID,
      currentStepIndex: currentStepIndex,
      currentAlongM: currentAlongM,
      now: now
    ) == nil
  }
}

enum NavigationSpeechDecision: Equatable, Sendable {
  case speakNow
  case interruptAssistantAndSpeak
  case preemptActiveNavCue
  case deferNonCritical
  case dropStale
  case drop
}

/// Pure gating rule determining whether proactive navigation TTS may acquire or interrupt the shared audio line.
enum NavigationSpeechPolicy {
  static func canSpeakProactiveCue(
    isNavMuted: Bool,
    isUserSpeaking: Bool,
    isLLMGenerating: Bool,
    isTTSSpeaking: Bool,
    isTTSSweeping: Bool,
    ridePhase: RideVoicePhase,
    hasActiveNavCue: Bool
  ) -> Bool {
    guard !isNavMuted,
          !isUserSpeaking,
          !isLLMGenerating,
          !isTTSSpeaking,
          !isTTSSweeping,
          !ridePhase.isInteractiveVoiceActive,
          !hasActiveNavCue
    else { return false }
    return true
  }

  static func decision(
    for cue: NavigationCue,
    isFresh: Bool,
    isNavMuted: Bool,
    isTTSReady: Bool,
    isUserSpeaking: Bool,
    isLLMGenerating: Bool,
    isTTSSpeaking: Bool,
    isTTSSweeping: Bool,
    ridePhase: RideVoicePhase,
    activeNavCuePriority: Int?
  ) -> NavigationSpeechDecision {
    guard isFresh else { return .dropStale }
    if isNavMuted && cue.kind != .commandAck { return .drop }
    guard isTTSReady, !isTTSSweeping else { return .drop }

    let riderHoldingFloor = isUserSpeaking || {
      switch ridePhase {
      case .activatingAudio, .listeningTurn, .listeningFollowUp:
        return true
      case .off, .arming, .listeningGated, .entReady, .thinking, .speaking, .waitingBikeReconnect:
        return false
      }
    }()

    if let activePriority = activeNavCuePriority {
      if cue.kind.speechPriority > activePriority && !riderHoldingFloor {
        return .preemptActiveNavCue
      }
      return cue.isTimeCritical ? .drop : .deferNonCritical
    }

    if riderHoldingFloor {
      return cue.isTimeCritical ? .drop : .deferNonCritical
    }

    let assistantResponding = isLLMGenerating
      || isTTSSpeaking
      || ridePhase == .thinking
      || ridePhase == .speaking
    if assistantResponding {
      if cue.kind.canInterruptAssistant {
        return .interruptAssistantAndSpeak
      }
      return cue.isTimeCritical ? .drop : .deferNonCritical
    }

    return .speakNow
  }
}

/// `@MainActor` navigation state holder mirroring `TelemetryStore` and `HondaBTUStore`.
/// Coordinates `CLLocationManager`, `GoogleRoutesClient`, off-main `NavigationEngine`,
/// ECU speed fusion from `TelemetryStore`, spoken-cue delivery, and 10 s ENT prompts.
@MainActor
final class NavigationStore: NSObject, ObservableObject, CLLocationManagerDelegate {
  @Published var options: NavigationOptions = .default {
    didSet {
      var cfg = engineConfig
      cfg.highQualityPolyline = options.highQualityPolyline
      engineConfig = cfg
      engine.updateConfig(cfg)
      if options.isMuted && !oldValue.isMuted {
        cancelPendingAndResetSpeakingCue(notifyHandler: true)
      }
      if options.isMuted != oldValue.isMuted {
        rideLogger?.recordNavEvent(RideNavEventPayload(
          eventKind: "mute_changed",
          routeID: activeRouteID?.uuidString,
          destLabel: destinationLabel.isEmpty ? nil : String(destinationLabel.prefix(64)),
          reason: nil,
          etaMin: nil,
          remKm: nil,
          poiCategory: nil,
          poiCount: nil,
          isMuted: options.isMuted
        ))
      }
    }
  }

  @Published private(set) var isNavigating = false
  @Published private(set) var isFetchingRoute = false
  @Published private(set) var lastError: String?
  @Published private(set) var destinationLabel: String = ""
  @Published private(set) var activeRouteSummary: String = ""
  @Published private(set) var activeRoute: RouteResult?
  @Published private(set) var alternateRoutes: [RouteResult] = []
  @Published private(set) var locationAuthStatus: CLAuthorizationStatus = .notDetermined
  @Published private(set) var apiKeySource: NavigationAPIKeySource = .missing

  @Published private(set) var snapshot: NavigationSnapshot = .inactive
  /// Always-fresh navigation snapshot (updated even while backgrounded or when Nav UI is hidden)
  /// so voice Fast-Path and LLM context stay accurate with zero SwiftUI `@Published` churn.
  var currentSnapshot: NavigationSnapshot { latestSnapshot }
  @Published private(set) var currentStepIndex: Int = 0
  @Published private(set) var totalSteps: Int = 0
  @Published private(set) var currentStepInstruction: String = "No active route"
  @Published private(set) var nextManeuverLabel: String = "—"
  @Published private(set) var etaDate: Date?
  @Published private(set) var remainingDurationSec: TimeInterval = 0
  @Published private(set) var remainingDistanceM: Double = 0
  @Published private(set) var distanceToNextStepM: Double = 0
  @Published private(set) var timeToNextStepSec: TimeInterval?
  @Published private(set) var effectiveSpeedKmh: Double = 0
  /// Always-fresh non-published backing speed for background logging & traffic refresh (ADR-005).
  private var latestEffectiveSpeedKmh: Double = 0
  @Published private(set) var speedSource: SpeedSource = .none
  @Published private(set) var distanceFromRouteM: Double = 0
  @Published private(set) var isOffRoute = false
  @Published private(set) var isDeadReckoning = false
  @Published private(set) var onFlyover = false
  @Published private(set) var upcomingFlyoverM: Int?
  @Published private(set) var jamAheadKm: Double = 0
  @Published private(set) var upcomingCurveDeg: Double?
  @Published private(set) var progressFraction: Double = 0

  @Published private(set) var pendingAlternate: PendingAlternateRoutePrompt?
  @Published private(set) var cueLog: [NavigationCue] = []
  @Published private(set) var lastSpokenCue: NavigationCue?

  // Desk simulation controls
  @Published private(set) var isSimulating = false
  @Published private(set) var simPlaying = false
  @Published var simSpeedKmh: Double = 50.0 {
    didSet { simDriver?.speedKmh = simSpeedKmh }
  }
  @Published var simInjectOffRoute = false {
    didSet { simDriver?.lateralOffsetM = simInjectOffRoute ? 80.0 : 0.0 }
  }
  @Published private(set) var simProgress: Double = 0

  // Quota & diagnostics
  @Published private(set) var routeFetchCount = 0
  @Published private(set) var lastFetchAt: Date?
  @Published private(set) var lastFetchReason: String = "—"

  // Phase 2: Places Along Route
  @Published var includePOIRatingAndOpenStatus = true
  @Published private(set) var activePOICategory: POICategory = .fuel
  @Published private(set) var isSearchingPOIs = false
  @Published private(set) var poiError: String?
  @Published private(set) var placesFetchCount = 0
  @Published private(set) var classifiedPOIs: ClassifiedPOISet?
  @Published private(set) var placeSuggestions: [PlaceAutocompleteSuggestion] = []
  @Published private(set) var isSearchingPlaces = false
  @Published private(set) var placeSearchError: String?

  /// Returns `false` while user speech, LLM generation, or TTS output is active.
  var isSpeechAllowed: (() -> Bool)?
  /// Returns the arbitration decision for a candidate cue (wired by `RideVoiceCoordinator`).
  var speechDecision: ((NavigationCue) -> NavigationSpeechDecision)?
  /// Plays a concise spoken cue via Phonon TTS (`StreamingAudioPlayer`).
  var onSpeakCue: ((NavigationCue, NavigationSpeechDecision) async -> Void)?
  /// Cancels any currently playing proactive nav cue (wired by `RideVoiceCoordinator`).
  var onCancelActiveCue: (() -> Void)?
  /// Fires when navigation active state changes so STT can toggle dynamic nav keyterms.
  var onNavigationActiveChanged: ((Bool) -> Void)?

  private let telemetry: TelemetryStore
  private weak var rideLogger: RideSessionLogger?

  func attachRideLogger(_ logger: RideSessionLogger) {
    rideLogger = logger
  }
  private let routesClient: GoogleRoutesClient
  private let placesClient: GooglePlacesClient
  private let locationManager = CLLocationManager()

  private var engineConfig = NavigationEngineConfig.default
  private var engine = NavigationEngine()
  private var poiCache: [String: (fetchedAt: Date, pois: [RoutePOI])] = [:]
  private var activeBrandFilter: String?
  private var placeSearchTask: Task<Void, Never>?
  private var placeSessionToken: String = UUID().uuidString
  private var routeGeneration: Int = 0
  private var activeRouteID: UUID?
  private var routeTask: Task<Void, Never>?
  private var trafficRefreshTask: Task<Void, Never>?
  private var simDriver: SimulatedGPSDriver?
  private var currentOrigin: RouteWaypoint?
  private var currentDestination: RouteWaypoint?
  private var lastLocation: CLLocation?
  private var pendingOriginFixContinuation: CheckedContinuation<CLLocation?, Never>?
  private var originFixTimeoutTask: Task<Void, Never>?
  private var pendingDestinationRequest: (destination: RouteWaypoint, label: String?, optionsOverride: NavigationOptions?)?
  private var lastUiUpdateAt: Date = .distantPast
  private var lastTrafficRefreshAt: Date?
  private var deferredCueSlot = DeferredNavigationCueSlot()
  private var activeCueDispatchID: UUID?
  private var isSpeakingCue = false

  private var simTimer: Timer?
  private var watchdogTimer: Timer?
  private var isAppActive = UIApplication.shared.applicationState == .active
  private var isNavTabVisible = false
  private var isConsoleNavVisible = false
  private var latestSnapshot: NavigationSnapshot = .inactive
  private var pendingUiUpdate: NavigationUpdateResult?
  private var pendingSimProgress: Double?
  private var lifecycleObservers: [NSObjectProtocol] = []

  private var isNavigationUIVisible: Bool {
    isAppActive && (isNavTabVisible || isConsoleNavVisible)
  }

  private static let maxCueLogCount = 50
  private static let uiThrottleSec: TimeInterval = 0.25
  private static let trafficRefreshIntervalSec: TimeInterval = 12 * 60
  private static let poiCacheTTLSec: TimeInterval = 10 * 60
  private static let simTickIntervalSec: TimeInterval = 0.2

  init(
    telemetry: TelemetryStore,
    routesClient: GoogleRoutesClient = GoogleRoutesClient(),
    placesClient: GooglePlacesClient = GooglePlacesClient()
  ) {
    self.telemetry = telemetry
    self.routesClient = routesClient
    self.placesClient = placesClient
    super.init()
    self.locationManager.delegate = self
    self.locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
    self.locationManager.activityType = .automotiveNavigation
    self.locationManager.pausesLocationUpdatesAutomatically = false
    self.locationManager.distanceFilter = 5
    self.locationAuthStatus = locationManager.authorizationStatus
    refreshAPIKeyStatus()
    installLifecycleObservers()
  }

  deinit {
    simTimer?.invalidate()
    watchdogTimer?.invalidate()
    placeSearchTask?.cancel()
    originFixTimeoutTask?.cancel()
    pendingOriginFixContinuation?.resume(returning: nil)
    pendingOriginFixContinuation = nil
    routeTask?.cancel()
    trafficRefreshTask?.cancel()
    locationManager.stopUpdatingLocation()
    locationManager.delegate = nil
    for obs in lifecycleObservers {
      NotificationCenter.default.removeObserver(obs)
    }
  }

  func setNavTabVisible(_ visible: Bool) {
    guard isNavTabVisible != visible else { return }
    isNavTabVisible = visible
    if visible {
      warmOriginLocationIfNeeded()
      if isNavigationUIVisible {
        flushPendingUiUpdate()
      }
    }
  }

  private func warmOriginLocationIfNeeded() {
    guard !isNavigating, !isSimulating else { return }
    let status = locationManager.authorizationStatus
    guard status == .authorizedWhenInUse || status == .authorizedAlways else { return }
    if let loc = lastLocation, loc.horizontalAccuracy >= 0, abs(loc.timestamp.timeIntervalSinceNow) <= 120 {
      return
    }
    if let cached = locationManager.location,
       cached.horizontalAccuracy >= 0,
       abs(cached.timestamp.timeIntervalSinceNow) <= 120
    {
      lastLocation = cached
      return
    }
    locationManager.requestLocation()
  }

  func setConsoleNavVisible(_ visible: Bool) {
    guard isConsoleNavVisible != visible else { return }
    isConsoleNavVisible = visible
    if isNavigationUIVisible {
      flushPendingUiUpdate()
    }
  }

  private func installLifecycleObservers() {
    let center = NotificationCenter.default
    lifecycleObservers = [
      center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.isAppActive = true
          if self.isNavigationUIVisible {
            self.flushPendingUiUpdate()
          }
        }
      },
      center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.isAppActive = false
        }
      },
    ]
  }

  private func flushPendingUiUpdate() {
    if let p = pendingSimProgress {
      pendingSimProgress = nil
      if abs(simProgress - p) >= 0.0005 { simProgress = p }
    }
    if let pending = pendingUiUpdate {
      pendingUiUpdate = nil
      publishUpdate(pending, forceUI: true)
    }
  }

  // MARK: - API Key & Location Permissions

  func refreshAPIKeyStatus() {
    apiKeySource = NavigationAPIKeyProvider.resolve().source
  }

  func saveAPIKeyToKeychain(_ rawKey: String) {
    if !NavigationKeychain.saveAPIKey(rawKey) {
      lastError = "Failed to save API key to Keychain."
    }
    refreshAPIKeyStatus()
  }

  func deleteAPIKeyFromKeychain() {
    NavigationKeychain.deleteAPIKey()
    refreshAPIKeyStatus()
  }

  func requestLocationPermission() {
    let status = locationManager.authorizationStatus
    if status == .notDetermined {
      locationManager.requestWhenInUseAuthorization()
    } else if status == .authorizedWhenInUse {
      locationManager.requestAlwaysAuthorization()
    }
  }

  // MARK: - Destination Autocomplete (Google Places API New)

  func searchPlaces(query: String) {
    placeSearchTask?.cancel()
    placeSearchError = nil
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= 2, !Self.looksLikeCoordinatePair(trimmed) else {
      isSearchingPlaces = false
      placeSuggestions = []
      return
    }
    let token = placeSessionToken
    let bias: RouteLatLng?
    if let loc = lastLocation, loc.horizontalAccuracy >= 0, abs(loc.timestamp.timeIntervalSinceNow) <= 300 {
      bias = RouteLatLng(loc.coordinate)
    } else {
      bias = nil
    }
    isSearchingPlaces = true
    placeSearchTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 300_000_000)
      guard let self, !Task.isCancelled else { return }
      do {
        let items = try await self.placesClient.autocompletePlaces(
          query: trimmed,
          locationBias: bias,
          sessionToken: token
        )
        guard !Task.isCancelled else { return }
        self.placeSuggestions = items
        self.isSearchingPlaces = false
      } catch {
        guard !Task.isCancelled else { return }
        self.placeSuggestions = []
        self.placeSearchError = error.localizedDescription
        self.isSearchingPlaces = false
      }
    }
  }

  func clearPlaceSuggestions() {
    placeSearchTask?.cancel()
    placeSearchTask = nil
    placeSuggestions = []
    placeSearchError = nil
    isSearchingPlaces = false
    placeSessionToken = UUID().uuidString
  }

  func startNavigationToPlace(_ suggestion: PlaceAutocompleteSuggestion) async {
    placeSearchTask?.cancel()
    placeSearchError = nil
    isSearchingPlaces = true
    let token = placeSessionToken
    do {
      let resolved = try await placesClient.fetchPlaceDetails(
        placeId: suggestion.placeId,
        sessionToken: token
      )
      clearPlaceSuggestions()
      await startNavigation(
        origin: nil,
        destination: .coordinate(resolved.coordinate.coordinate),
        label: resolved.name
      )
    } catch {
      isSearchingPlaces = false
      placeSearchError = error.localizedDescription
    }
  }

  private static func looksLikeCoordinatePair(_ raw: String) -> Bool {
    let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    guard parts.count == 2,
          let lat = Double(parts[0]),
          let lng = Double(parts[1])
    else { return false }
    return (-90...90).contains(lat) && (-180...180).contains(lng)
  }

  // MARK: - Route Lifecycle

  func startPreset(_ preset: NavigationPresetRoute) async {
    let wasMuted = options.isMuted
    var nextOptions = preset.defaultOptions
    nextOptions.isMuted = wasMuted
    await startNavigation(
      origin: .coordinate(preset.origin.coordinate),
      destination: .coordinate(preset.destination.coordinate),
      label: preset.name,
      optionsOverride: nextOptions
    )
  }

  func startNavigation(
    origin: RouteWaypoint?,
    destination: RouteWaypoint,
    label: String? = nil,
    optionsOverride: NavigationOptions? = nil
  ) async {
    lastError = nil
    let resolvedOrigin: RouteWaypoint
    if let origin {
      resolvedOrigin = origin
    } else if let fresh = freshOriginLocation() {
      resolvedOrigin = .coordinate(fresh.coordinate)
    } else {
      let status = locationManager.authorizationStatus
      if status == .denied || status == .restricted {
        pendingDestinationRequest = nil
        lastError = "Location permission off — enable it in iOS Settings or select a Mumbai preset."
        return
      }
      if status == .notDetermined {
        pendingDestinationRequest = (destination: destination, label: label, optionsOverride: optionsOverride)
        locationManager.requestWhenInUseAuthorization()
        lastError = "Allow Location access when prompted — routing will start automatically."
        return
      }
      pendingDestinationRequest = nil
      isFetchingRoute = true
      let waited = await awaitFreshOriginFix(timeoutSeconds: 8.0)
      isFetchingRoute = false
      guard let waited else {
        if lastError == nil {
          lastError = "Could not get a GPS fix yet. Move outdoors or retry in a moment."
        }
        return
      }
      resolvedOrigin = .coordinate(waited.coordinate)
    }

    pendingDestinationRequest = nil

    routeGeneration &+= 1
    let gen = routeGeneration
    routeTask?.cancel()
    routeTask = nil
    trafficRefreshTask?.cancel()
    trafficRefreshTask = nil

    let requestOptions = optionsOverride ?? options
    if let optionsOverride {
      options = optionsOverride
    }
    let resolvedLabel = label ?? destination.address ?? "Destination"

    guard let routes = await fetchRoutes(
      origin: resolvedOrigin,
      destination: destination,
      reason: "trip_start",
      optionsOverride: requestOptions,
      generation: gen,
      allowPreempt: true
    ), gen == routeGeneration, let primary = routes.first else { return }

    currentOrigin = resolvedOrigin
    currentDestination = destination
    destinationLabel = resolvedLabel

    activateRoute(primary, alternates: Array(routes.dropFirst()), resetCooldown: true)
    telemetry.autoStartRideRecordingIfEnabled(trigger: "navigation")
    beginTrackingLoops()
    if !isSimulating {
      startRealLocationUpdatesIfAuthorized()
    }
    emitOrEnqueueCue(NavigationCue(
      kind: .rerouted,
      text: "Route ready. \(NavigationInstruction.formatMinutesRemaining(Int((primary.durationSeconds / 60.0).rounded()))), \(String(format: "%.1f", Double(primary.distanceMeters ?? 0) / 1000.0)) kilometers.",
      isTimeCritical: false
    ))
  }

  /// Loads a route directly (useful for offline fixture testing or alternate acceptance).
  func loadOfflineRoute(_ route: RouteResult, label: String = "Simulated Route") {
    lastError = nil
    destinationLabel = label
    activateRoute(route, alternates: [], resetCooldown: true)
    beginTrackingLoops()
  }

  func stopNavigation() {
    routeGeneration &+= 1
    routeTask?.cancel()
    routeTask = nil
    trafficRefreshTask?.cancel()
    trafficRefreshTask = nil
    stopSimulation()
    watchdogTimer?.invalidate()
    watchdogTimer = nil
    locationManager.stopUpdatingLocation()
    disableBackgroundLocation()
    engine.clear()
    let wasNavigating = isNavigating
    isNavigating = false
    activeRouteID = nil
    activeRoute = nil
    alternateRoutes = []
    activeRouteSummary = ""
    pendingAlternate = nil
    cancelPendingAndResetSpeakingCue(notifyHandler: true)
    latestSnapshot = .inactive
    pendingUiUpdate = nil
    pendingSimProgress = nil
    snapshot = .inactive
    currentStepIndex = 0
    totalSteps = 0
    currentStepInstruction = "No active route"
    nextManeuverLabel = "—"
    etaDate = nil
    remainingDurationSec = 0
    remainingDistanceM = 0
    distanceToNextStepM = 0
    timeToNextStepSec = nil
    effectiveSpeedKmh = 0
    latestEffectiveSpeedKmh = 0
    speedSource = .none
    distanceFromRouteM = 0
    isOffRoute = false
    isDeadReckoning = false
    onFlyover = false
    upcomingFlyoverM = nil
    jamAheadKm = 0
    upcomingCurveDeg = nil
    progressFraction = 0
    poiCache.removeAll()
    activeBrandFilter = nil
    classifiedPOIs = nil
    poiError = nil
    if wasNavigating {
      onNavigationActiveChanged?(false)
      rideLogger?.recordNavEvent(RideNavEventPayload(
        eventKind: "stopped",
        routeID: nil,
        destLabel: destinationLabel.isEmpty ? nil : String(destinationLabel.prefix(64)),
        reason: "nav_stopped",
        etaMin: nil,
        remKm: nil,
        poiCategory: nil,
        poiCount: nil,
        isMuted: options.isMuted
      ))
      rideLogger?.endTrigger(.navigation, reason: "nav_stopped")
    }
  }

  func triggerReroute(reason: String, forceIgnoreCooldown: Bool = false, alreadyDispatched: Bool = false) {
    guard isNavigating, let destination = currentDestination else { return }
    guard !isFetchingRoute else { return }

    let originWaypoint: RouteWaypoint
    if let simDriver {
      let fix = simDriver.route.interpolate(atAlongM: simDriver.alongM)
      originWaypoint = .coordinate(fix.coordinate)
    } else if let lastLocation, lastLocation.horizontalAccuracy >= 0 {
      originWaypoint = .coordinate(lastLocation.coordinate)
    } else if let currentOrigin {
      originWaypoint = currentOrigin
    } else {
      return
    }

    let now = Date()
    if !alreadyDispatched {
      guard forceIgnoreCooldown || engine.canTriggerManualReroute(at: now) else {
        recordCueOnly(NavigationCue(
          kind: .commandAck,
          text: "Reroute cooling down to protect API quota.",
          isTimeCritical: false
        ), updateLastSpoken: false)
        return
      }
      engine.markRerouteDispatched(at: now)
    }

    let gen = routeGeneration
    routeTask?.cancel()
    routeTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { if self.routeGeneration == gen { self.routeTask = nil } }
      guard let routes = await self.fetchRoutes(
              origin: originWaypoint,
              destination: destination,
              reason: reason,
              generation: gen
            ),
            !Task.isCancelled,
            self.routeGeneration == gen,
            self.isNavigating,
            let primary = routes.first
      else { return }
      self.activateRoute(primary, alternates: Array(routes.dropFirst()), resetCooldown: false)
      self.emitOrEnqueueCue(NavigationCue(
        kind: .rerouted,
        text: "Rerouted. \(NavigationInstruction.formatMinutesRemaining(Int((primary.durationSeconds / 60.0).rounded()))) remaining.",
        isTimeCritical: false
      ))
    }
  }

  // MARK: - Phase 2: Search Along Route (Cached)

  /// Searches Places API (New) along the active route polyline once per `(route, category)`
  /// with a 10-minute TTL, then classifies open-ahead / closed-ahead / passed locally.
  func fetchAndClassifyPOIs(
    category: POICategory,
    brandFilter: String? = nil,
    forceRefresh: Bool = false
  ) async -> ClassifiedPOISet? {
    guard let indexed = engine.indexedRoute else {
      poiError = "Start a route before searching along route."
      return nil
    }
    poiError = nil

    let gen = routeGeneration
    let cacheKey = category.id
    let now = Date()
    if !forceRefresh,
       let cached = poiCache[cacheKey],
       now.timeIntervalSince(cached.fetchedAt) <= Self.poiCacheTTLSec
    {
      activePOICategory = category
      activeBrandFilter = brandFilter
      let classified = RoutePOIClassifier.classify(
        cached.pois,
        category: category,
        currentAlongM: engine.currentAlongRouteM,
        brandFilter: brandFilter
      )
      classifiedPOIs = classified
      return classified
    }

    guard !isSearchingPOIs else { return nil }
    activePOICategory = category
    activeBrandFilter = brandFilter
    isSearchingPOIs = true
    defer { isSearchingPOIs = false }

    let currentInterp = indexed.interpolate(atAlongM: engine.currentAlongRouteM)
    let originCoord = lastLocation.flatMap { isSimulating || $0.horizontalAccuracy < 0 ? nil : RouteLatLng($0.coordinate) }
      ?? RouteLatLng(currentInterp.coordinate)
    let baselineRemDist = max(0, indexed.totalDistanceM - engine.currentAlongRouteM)
    let baselineRemDur = max(0, indexed.remainingDurationSec(atAlongM: engine.currentAlongRouteM))

    do {
      let pois = try await placesClient.searchAlongRoute(
        category: category,
        indexedRoute: indexed,
        origin: originCoord,
        baselineRemainingDistanceM: baselineRemDist,
        baselineRemainingDurationSec: baselineRemDur,
        includeRatingAndOpenStatus: includePOIRatingAndOpenStatus
      )
      guard routeGeneration == gen && isNavigating else { return nil }
      placesFetchCount += 1
      poiCache[cacheKey] = (fetchedAt: now, pois: pois)
      let classified = RoutePOIClassifier.classify(
        pois,
        category: category,
        currentAlongM: engine.currentAlongRouteM,
        brandFilter: brandFilter
      )
      classifiedPOIs = classified
      return classified
    } catch {
      guard routeGeneration == gen && isNavigating else { return nil }
      poiError = error.localizedDescription
      rideLogger?.recordError(subsystem: "nav_places", message: error.localizedDescription, recoverable: true)
      return nil
    }
  }

  /// Re-classifies cached POIs as the rider moves along the route (zero API calls).
  func currentPOIPromptBlock() -> String? {
    guard let activeSet = classifiedPOIs else { return nil }
    return RoutePOIClassifier.formatForPrompt(activeSet)
  }

  // MARK: - Voice Command & ENT Confirmation Hooks

  func execute(_ command: NavigationVoiceCommand) {
    switch command {
    case .mute:
      options.isMuted = true
    case .unmute:
      options.isMuted = false
    case .repeatCue:
      if let last = lastSpokenCue {
        emitOrEnqueueCue(NavigationCue(kind: .commandAck, text: last.text, isTimeCritical: false))
      }
    case .reroute:
      triggerReroute(reason: "voice_reroute", forceIgnoreCooldown: false)
    case .setAvoidTolls(let avoid):
      guard options.avoidTolls != avoid else { return }
      options.avoidTolls = avoid
      if isNavigating { triggerReroute(reason: avoid ? "voice_avoid_tolls" : "voice_allow_tolls", forceIgnoreCooldown: true) }
    case .setAvoidHighways(let avoid):
      guard options.avoidHighways != avoid else { return }
      options.avoidHighways = avoid
      if isNavigating { triggerReroute(reason: avoid ? "voice_avoid_highways" : "voice_allow_highways", forceIgnoreCooldown: true) }
    }
  }

  /// Synchronous check for `RideVoiceCoordinator.triggerEntTap()`.
  /// Returns `true` when an active 10-second alternate route prompt was consumed so the
  /// ENT tap accepts the faster route WITHOUT waking the mic or CallKit.
  @discardableResult
  func consumePendingEntConfirmation(now: Date = Date()) -> Bool {
    guard let accepted = engine.consumePendingAlternate(now: now) else {
      pendingAlternate = engine.pendingAlternate
      return false
    }
    pendingAlternate = nil
    activateRoute(accepted, alternates: alternateRoutes.filter { $0 != accepted }, resetCooldown: false)
    emitOrEnqueueCue(NavigationCue(
      kind: .rerouted,
      text: "Switched to faster route. \(NavigationInstruction.formatMinutesRemaining(Int((accepted.durationSeconds / 60.0).rounded()))) remaining.",
      isTimeCritical: false
    ))
    return true
  }

  func offerMockAlternateForTesting(saveMinutes: Int = 6) {
    guard let current = activeRoute else { return }
    let fasterSec = max(60, Int(current.durationSeconds) - saveMinutes * 60)
    let alt = RouteResult(
      distanceMeters: current.distanceMeters,
      duration: "\(fasterSec)s",
      staticDuration: current.staticDuration,
      description: "Faster Alternate (Test)",
      routeLabels: ["DEFAULT_ROUTE_ALTERNATE"],
      polyline: current.polyline,
      polylineDetails: current.polylineDetails,
      travelAdvisory: current.travelAdvisory,
      legs: current.legs
    )
    if let action = engine.considerAlternateRoute(alt) {
      handleEngineActions([action])
    }
  }

  // MARK: - Simulated GPS Playback Controls

  func startSimulation() {
    guard let indexed = engine.indexedRoute else {
      lastError = "Load or fetch a route before starting simulation."
      return
    }
    if simDriver == nil {
      simDriver = SimulatedGPSDriver(route: indexed, speedKmh: simSpeedKmh)
    }
    simDriver?.speedKmh = simSpeedKmh
    simDriver?.lateralOffsetM = simInjectOffRoute ? 80.0 : 0.0
    locationManager.stopUpdatingLocation()
    disableBackgroundLocation()
    isSimulating = true
    simPlaying = true
    if lastError?.hasPrefix("Location ") == true {
      lastError = nil
    }

    simTimer?.invalidate()
    let timer = Timer.scheduledTimer(withTimeInterval: Self.simTickIntervalSec, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.stepSimulationTick()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    simTimer = timer
  }

  func pauseSimulation() {
    simPlaying = false
    simTimer?.invalidate()
    simTimer = nil
  }

  func stopSimulation() {
    pauseSimulation()
    isSimulating = false
    simDriver = nil
    simProgress = 0
  }

  func scrubSimulation(to fraction: Double) {
    guard let activeRoute else { return }
    let clamped = max(0, min(1, fraction))
    if simDriver == nil || clamped < simProgress {
      if let reloaded = engine.loadRoute(
        activeRoute,
        destinationLabel: destinationLabel,
        highQualityPolyline: options.highQualityPolyline,
        resetRerouteCooldown: false
      ) {
        simDriver = SimulatedGPSDriver(route: reloaded, speedKmh: simSpeedKmh)
      }
    }
    simDriver?.scrub(to: clamped)
    simDriver?.lateralOffsetM = simInjectOffRoute ? 80.0 : 0.0
    simProgress = simDriver?.progressFraction ?? 0
    if let fix = simDriver?.step(dt: 0, timestamp: Date()) {
      applyLocationFix(NavigationLocationInput(
        coordinate: fix.coordinate,
        speedMps: fix.speedMps,
        horizontalAccuracyM: fix.horizontalAccuracyM,
        timestamp: fix.timestamp,
        isSimulated: true
      ), forceUI: true)
    }
  }

  // MARK: - CLLocationManagerDelegate

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    let status = manager.authorizationStatus
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.locationAuthStatus = status
      if status == .denied || status == .restricted {
        self.pendingDestinationRequest = nil
        return
      }
      guard status == .authorizedWhenInUse || status == .authorizedAlways else { return }
      if self.lastError?.hasPrefix("Location ") == true || self.lastError?.hasPrefix("Allow Location") == true {
        self.lastError = nil
      }
      guard !self.isSimulating else { return }
      if let pending = self.pendingDestinationRequest, !self.isNavigating {
        self.pendingDestinationRequest = nil
        await self.startNavigation(
          origin: nil,
          destination: pending.destination,
          label: pending.label,
          optionsOverride: pending.optionsOverride
        )
      } else if self.isNavigating {
        self.enableBackgroundLocationIfSupported()
        self.locationManager.startUpdatingLocation()
      } else if self.isNavTabVisible {
        self.warmOriginLocationIfNeeded()
      }
    }
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let latest = locations.last(where: {
      $0.horizontalAccuracy >= 0
        && $0.horizontalAccuracy.isFinite
        && $0.coordinate.latitude.isFinite
        && $0.coordinate.longitude.isFinite
    }) else { return }
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.lastLocation = latest
      if let cont = self.pendingOriginFixContinuation {
        self.originFixTimeoutTask?.cancel()
        self.originFixTimeoutTask = nil
        self.pendingOriginFixContinuation = nil
        cont.resume(returning: latest)
      }
      guard self.isNavigating && !self.isSimulating else { return }
      self.applyLocationFix(NavigationLocationInput(
        coordinate: latest.coordinate,
        speedMps: (latest.speed >= 0 && latest.speed.isFinite) ? latest.speed : nil,
        horizontalAccuracyM: latest.horizontalAccuracy,
        timestamp: latest.timestamp,
        isSimulated: false
      ))
    }
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      // Ignore CoreLocation errors while using desk simulation.
      guard !self.isSimulating else { return }
      if let clErr = error as? CLError {
        if clErr.code == .denied {
          self.lastError = "Location permission off — enable in iOS Settings or tap Simulate for desk testing."
          self.locationManager.stopUpdatingLocation()
          self.resolvePendingOriginFix(with: nil)
          return
        }
        // `locationUnknown` is transient while GPS is still acquiring a fix.
        if clErr.code == .locationUnknown && self.pendingOriginFixContinuation != nil {
          return
        }
      }
      self.lastError = "Location error: \(error.localizedDescription)"
      self.resolvePendingOriginFix(with: nil)
    }
  }

  private func freshOriginLocation() -> CLLocation? {
    if let lastLocation,
       lastLocation.horizontalAccuracy >= 0,
       abs(lastLocation.timestamp.timeIntervalSinceNow) <= 120
    {
      return lastLocation
    }
    if let cached = locationManager.location,
       cached.horizontalAccuracy >= 0,
       abs(cached.timestamp.timeIntervalSinceNow) <= 120
    {
      lastLocation = cached
      return cached
    }
    return nil
  }

  private func awaitFreshOriginFix(timeoutSeconds: TimeInterval) async -> CLLocation? {
    if let fresh = freshOriginLocation() {
      return fresh
    }
    resolvePendingOriginFix(with: nil)
    return await withCheckedContinuation { continuation in
      pendingOriginFixContinuation = continuation
      originFixTimeoutTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
        guard !Task.isCancelled else { return }
        self?.resolvePendingOriginFix(with: nil)
      }
      locationManager.requestLocation()
    }
  }

  private func resolvePendingOriginFix(with location: CLLocation?) {
    originFixTimeoutTask?.cancel()
    originFixTimeoutTask = nil
    let cont = pendingOriginFixContinuation
    pendingOriginFixContinuation = nil
    cont?.resume(returning: location)
  }

  // MARK: - Private Internals

  private func fetchRoutes(
    origin: RouteWaypoint,
    destination: RouteWaypoint,
    reason: String,
    optionsOverride: NavigationOptions? = nil,
    generation: Int? = nil,
    allowPreempt: Bool = false
  ) async -> [RouteResult]? {
    if isFetchingRoute && !allowPreempt { return nil }
    let requestGen = generation ?? routeGeneration
    isFetchingRoute = true
    defer {
      if requestGen == routeGeneration {
        isFetchingRoute = false
      }
    }
    do {
      let routes = try await routesClient.computeRoutes(
        origin: origin,
        destination: destination,
        options: optionsOverride ?? options
      )
      guard requestGen == routeGeneration else { return nil }
      routeFetchCount += 1
      lastFetchAt = Date()
      lastFetchReason = reason
      lastError = nil
      return routes
    } catch {
      guard requestGen == routeGeneration else { return nil }
      lastError = error.localizedDescription
      rideLogger?.recordError(subsystem: "nav_routes", message: error.localizedDescription, recoverable: true)
      return nil
    }
  }

  private func activateRoute(
    _ route: RouteResult,
    alternates: [RouteResult],
    resetCooldown: Bool
  ) {
    let wasNavigating = isNavigating
    if wasNavigating {
      cancelPendingAndResetSpeakingCue(notifyHandler: true)
    }
    guard let indexed = engine.loadRoute(
      route,
      destinationLabel: destinationLabel,
      highQualityPolyline: options.highQualityPolyline,
      resetRerouteCooldown: resetCooldown
    ) else {
      lastError = "Route polyline was empty or could not be decoded."
      return
    }
    isNavigating = true
    activeRouteID = UUID()
    activeRoute = route
    alternateRoutes = alternates
    activeRouteSummary = route.summaryLabel
    lastTrafficRefreshAt = Date()
    poiCache.removeAll()
    activeBrandFilter = nil
    classifiedPOIs = nil
    poiError = nil
    totalSteps = indexed.steps.count
    currentStepIndex = 0
    currentStepInstruction = indexed.steps.first?.instruction ?? route.summaryLabel
    nextManeuverLabel = NavigationInstruction.humanizeManeuver(indexed.steps.first?.maneuver)
    remainingDistanceM = indexed.totalDistanceM
    remainingDurationSec = indexed.totalDurationSec
    etaDate = Date().addingTimeInterval(indexed.totalDurationSec)
    distanceToNextStepM = indexed.steps.first?.distanceMeters ?? indexed.totalDistanceM
    latestEffectiveSpeedKmh = 0
    let initialSnapshot = NavigationSnapshot(
      active: true,
      dest: NavigationInstruction.truncateCleanly(destinationLabel, maxChars: 48),
      etaMin: max(0, Int((indexed.totalDurationSec / 60.0).rounded())),
      remKm: ((indexed.totalDistanceM / 1000.0) * 10.0).rounded() / 10.0,
      nextStep: NavigationInstruction.truncateCleanly(currentStepInstruction, maxChars: 72),
      nextDistM: Int(distanceToNextStepM.rounded()),
      jamAheadKm: 0,
      onFlyover: false,
      altSaveMin: 0
    )
    latestSnapshot = initialSnapshot
    snapshot = initialSnapshot

    if !wasNavigating {
      onNavigationActiveChanged?(true)
      rideLogger?.beginTrigger(.navigation)
    }
    rideLogger?.recordNavEvent(RideNavEventPayload(
      eventKind: wasNavigating ? "route_switched" : "route_started",
      routeID: activeRouteID?.uuidString,
      destLabel: destinationLabel.isEmpty ? nil : String(destinationLabel.prefix(64)),
      reason: lastFetchReason == "—" ? nil : lastFetchReason,
      etaMin: initialSnapshot.etaMin,
      remKm: initialSnapshot.remKm,
      poiCategory: nil,
      poiCount: nil,
      isMuted: options.isMuted
    ))

    if isSimulating {
      simDriver = SimulatedGPSDriver(route: indexed, speedKmh: simSpeedKmh)
      simDriver?.lateralOffsetM = simInjectOffRoute ? 80.0 : 0.0
      simProgress = 0
    }
  }

  private func stepSimulationTick() {
    guard isSimulating, simPlaying, var driver = simDriver else { return }
    let fix = driver.step(dt: Self.simTickIntervalSec, timestamp: Date())
    simDriver = driver
    pendingSimProgress = fix.progressFraction
    applyLocationFix(NavigationLocationInput(
      coordinate: fix.coordinate,
      speedMps: fix.speedMps,
      horizontalAccuracyM: fix.horizontalAccuracyM,
      timestamp: fix.timestamp,
      isSimulated: true
    ))
    if driver.isFinished {
      pauseSimulation()
    }
  }

  private func applyLocationFix(_ fix: NavigationLocationInput, forceUI: Bool = false) {
    let ecu = sampleECUSpeed()
    guard let result = engine.processFix(fix, ecuSpeedKmh: ecu.kmh, ecuTimestamp: ecu.timestamp) else {
      return
    }
    publishUpdate(result, forceUI: forceUI || !result.actions.isEmpty)
    handleEngineActions(result.actions)
  }

  private func sampleECUSpeed() -> (kmh: Double?, timestamp: Date?) {
    // TelemetryRingBuffer is @MainActor-owned; always read it here and pass value to engine.
    guard telemetry.connectedDeviceId != nil,
          let latest = telemetry.ringBuffer.getLatest(),
          let spd = latest.speedKmh
    else { return (nil, nil) }
    return (spd, Date(timeIntervalSince1970: Double(latest.timestampMs) / 1000.0))
  }

  private func publishUpdate(_ u: NavigationUpdateResult, forceUI: Bool) {
    latestSnapshot = u.snapshot
    latestEffectiveSpeedKmh = u.effectiveSpeedKmh
    guard isNavigationUIVisible else {
      pendingUiUpdate = u
      return
    }
    let now = Date()
    guard forceUI || now.timeIntervalSince(lastUiUpdateAt) >= Self.uiThrottleSec else { return }
    lastUiUpdateAt = now
    pendingUiUpdate = nil

    if let p = pendingSimProgress {
      pendingSimProgress = nil
      if abs(simProgress - p) >= 0.002 || p == 0 || p >= 1 {
        simProgress = p
      }
    }

    if snapshot != u.snapshot { snapshot = u.snapshot }
    if currentStepIndex != u.currentStepIndex { currentStepIndex = u.currentStepIndex }
    if totalSteps != u.totalSteps { totalSteps = u.totalSteps }
    if currentStepInstruction != u.currentStepInstruction { currentStepInstruction = u.currentStepInstruction }
    if nextManeuverLabel != u.nextManeuverLabel { nextManeuverLabel = u.nextManeuverLabel }
    if etaDate != u.etaDate { etaDate = u.etaDate }
    if remainingDurationSec != u.remainingDurationSec { remainingDurationSec = u.remainingDurationSec }
    if remainingDistanceM != u.remainingDistanceM { remainingDistanceM = u.remainingDistanceM }
    if distanceToNextStepM != u.distanceToNextStepM { distanceToNextStepM = u.distanceToNextStepM }
    if timeToNextStepSec != u.timeToNextStepSec { timeToNextStepSec = u.timeToNextStepSec }
    if effectiveSpeedKmh != u.effectiveSpeedKmh { effectiveSpeedKmh = u.effectiveSpeedKmh }
    if speedSource != u.speedSource { speedSource = u.speedSource }
    if distanceFromRouteM != u.distanceFromRouteM { distanceFromRouteM = u.distanceFromRouteM }
    if isOffRoute != u.isOffRoute { isOffRoute = u.isOffRoute }
    if isDeadReckoning != u.isDeadReckoning { isDeadReckoning = u.isDeadReckoning }
    if onFlyover != u.onFlyover { onFlyover = u.onFlyover }
    if upcomingFlyoverM != u.upcomingFlyoverM { upcomingFlyoverM = u.upcomingFlyoverM }
    if jamAheadKm != u.jamAheadKm { jamAheadKm = u.jamAheadKm }
    if upcomingCurveDeg != u.upcomingCurveDeg { upcomingCurveDeg = u.upcomingCurveDeg }
    if progressFraction != u.progressFraction { progressFraction = u.progressFraction }
    if pendingAlternate != engine.pendingAlternate { pendingAlternate = engine.pendingAlternate }

    if let cached = poiCache[activePOICategory.id] {
      if now.timeIntervalSince(cached.fetchedAt) <= Self.poiCacheTTLSec {
        let updated = RoutePOIClassifier.classify(
          cached.pois,
          category: activePOICategory,
          currentAlongM: engine.currentAlongRouteM,
          brandFilter: activeBrandFilter
        )
        if classifiedPOIs != updated {
          classifiedPOIs = updated
        }
      } else {
        poiCache.removeValue(forKey: activePOICategory.id)
      }
    }
  }

  func cueStaleReason(_ cue: NavigationCue, now: Date = Date()) -> String? {
    NavigationCueFreshness.staleReason(
      for: cue,
      isNavigating: isNavigating,
      activeRouteID: activeRouteID,
      currentStepIndex: engine.currentStepIndexForFreshness,
      currentAlongM: engine.currentAlongRouteM,
      now: now
    )
  }

  func isCueFresh(_ cue: NavigationCue, now: Date = Date()) -> Bool {
    cueStaleReason(cue, now: now) == nil
  }

  private func handleEngineActions(_ actions: [NavigationAction]) {
    var pendingCues: [NavigationCue] = []
    for action in actions {
      switch action {
      case .speak(let cue):
        pendingCues.append(cue)
      case .requestReroute(let reason):
        rideLogger?.recordNavEvent(RideNavEventPayload(
          eventKind: "reroute_requested",
          routeID: activeRouteID?.uuidString,
          destLabel: destinationLabel.isEmpty ? nil : String(destinationLabel.prefix(64)),
          reason: reason,
          etaMin: latestSnapshot.etaMin,
          remKm: latestSnapshot.remKm,
          poiCategory: nil,
          poiCount: nil,
          isMuted: options.isMuted
        ))
        triggerReroute(reason: reason, forceIgnoreCooldown: true, alreadyDispatched: true)
      case .offerAlternate(_, let saveMinutes):
        pendingAlternate = engine.pendingAlternate
        rideLogger?.recordNavEvent(RideNavEventPayload(
          eventKind: "alt_offered",
          routeID: activeRouteID?.uuidString,
          destLabel: destinationLabel.isEmpty ? nil : String(destinationLabel.prefix(64)),
          reason: "saves_\(saveMinutes)m",
          etaMin: latestSnapshot.etaMin,
          remKm: latestSnapshot.remKm,
          poiCategory: nil,
          poiCount: nil,
          isMuted: options.isMuted
        ))
        pendingCues.append(NavigationCue(
          kind: .alternateAvailable,
          text: "Faster route saves \(saveMinutes) minutes. Press ENT to switch.",
          isTimeCritical: false
        ))
      }
    }
    // Speak highest-priority cue first so a single GPS fix doesn't churn a lower-priority cue.
    if pendingCues.count > 1 {
      pendingCues.sort { $0.kind.speechPriority > $1.kind.speechPriority }
    }
    for cue in pendingCues {
      emitOrEnqueueCue(cue)
    }
  }

  func clearDeferredCue() {
    deferredCueSlot.clear()
  }

  func clearActiveCueDispatch() {
    activeCueDispatchID = nil
    isSpeakingCue = false
  }

  func cancelPendingAndResetSpeakingCue(notifyHandler: Bool) {
    deferredCueSlot.clear()
    activeCueDispatchID = nil
    isSpeakingCue = false
    if notifyHandler {
      onCancelActiveCue?()
    }
  }

  private func logNavCue(_ cue: NavigationCue, decision: String, staleReason: String? = nil) {
    rideLogger?.recordNavCue(RideNavCuePayload(
      cueID: cue.id.uuidString,
      cueKind: cue.kind.rawValue,
      text: cue.text,
      decision: decision,
      staleReason: staleReason,
      targetStepIndex: cue.targetStepIndex,
      targetAlongM: cue.targetAlongM,
      currentAlongM: isNavigating ? engine.currentAlongRouteM : nil,
      speedKmh: isNavigating ? latestEffectiveSpeedKmh : nil,
      routeID: (cue.routeID ?? activeRouteID)?.uuidString
    ))
  }

  private func emitOrEnqueueCue(_ cue: NavigationCue, recordInLog: Bool = true) {
    let stamped = cue.kind == .commandAck ? cue : cue.withRouteID(activeRouteID)
    if let staleReason = cueStaleReason(stamped) {
      print("NAV_CUE: suppressed stale \(stamped.kind.rawValue) (\(staleReason)): \(stamped.text)")
      logNavCue(stamped, decision: "dropStale", staleReason: staleReason)
      return
    }
    guard !options.isMuted || stamped.kind == .commandAck else {
      logNavCue(stamped, decision: "drop")
      if recordInLog { recordCueOnly(stamped, updateLastSpoken: false) }
      return
    }
    guard let onSpeakCue else {
      logNavCue(stamped, decision: "drop")
      if recordInLog { recordCueOnly(stamped, updateLastSpoken: false) }
      return
    }

    let decision: NavigationSpeechDecision
    if let speechDecision {
      decision = speechDecision(stamped)
    } else {
      let allowed = isSpeechAllowed?() ?? true
      decision = (allowed && !isSpeakingCue) ? .speakNow : (stamped.isTimeCritical ? .drop : .deferNonCritical)
    }

    switch decision {
    case .dropStale:
      let staleReason = cueStaleReason(stamped) ?? "stale"
      print("NAV_CUE: suppressed stale \(stamped.kind.rawValue) (\(staleReason)): \(stamped.text)")
      logNavCue(stamped, decision: "dropStale", staleReason: staleReason)
      return
    case .drop:
      logNavCue(stamped, decision: "drop")
      if recordInLog { recordCueOnly(stamped, updateLastSpoken: false) }
      return
    case .deferNonCritical:
      logNavCue(stamped, decision: "deferNonCritical")
      if !options.isMuted {
        deferredCueSlot.enqueueIfEligible(stamped)
      }
      if recordInLog { recordCueOnly(stamped, updateLastSpoken: false) }
      return
    case .speakNow:
      logNavCue(stamped, decision: "speakNow")
    case .interruptAssistantAndSpeak:
      logNavCue(stamped, decision: "interruptAssistantAndSpeak")
    case .preemptActiveNavCue:
      logNavCue(stamped, decision: "preemptActiveNavCue")
    }

    if recordInLog {
      recordCueOnly(stamped, updateLastSpoken: true)
    } else if stamped.kind != .commandAck {
      lastSpokenCue = stamped
    }

    let dispatchID = UUID()
    activeCueDispatchID = dispatchID
    isSpeakingCue = true
    Task { @MainActor [weak self] in
      await onSpeakCue(stamped, decision)
      guard let self else { return }
      if self.activeCueDispatchID == dispatchID {
        self.activeCueDispatchID = nil
        self.isSpeakingCue = false
      }
    }
  }

  private func recordCueOnly(_ cue: NavigationCue, updateLastSpoken: Bool = true) {
    if updateLastSpoken && cue.kind != .commandAck {
      lastSpokenCue = cue
    }
    cueLog.insert(cue, at: 0)
    if cueLog.count > Self.maxCueLogCount {
      cueLog.removeLast()
    }
  }

  private func beginTrackingLoops() {
    watchdogTimer?.invalidate()
    let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.handleWatchdogTick()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    watchdogTimer = timer
  }

  private func handleWatchdogTick() {
    guard isNavigating else { return }
    let now = Date()

    // Prune expired POI cache entries.
    poiCache = poiCache.filter { now.timeIntervalSince($0.value.fetchedAt) <= Self.poiCacheTTLSec }

    engine.clearExpiredAlternate(now: now)
    if pendingAlternate != engine.pendingAlternate {
      pendingAlternate = engine.pendingAlternate
    }

    // Expire stale deferred cues and flush one non-critical cue once the TTS line is free.
    deferredCueSlot.pruneIfExpired(now: now)
    if !isSpeakingCue,
       (isSpeechAllowed?() ?? true),
       let queued = deferredCueSlot.dequeueIfValid(now: now)
    {
      emitOrEnqueueCue(queued, recordInLog: false)
    }

    // Dead-reckoning during short real GPS drops.
    if !isSimulating {
      let ecu = sampleECUSpeed()
      if let dr = engine.advanceDeadReckoning(now: now, ecuSpeedKmh: ecu.kmh, ecuTimestamp: ecu.timestamp) {
        publishUpdate(dr, forceUI: !dr.actions.isEmpty)
        handleEngineActions(dr.actions)
      }
    }

    // Optional 12-min traffic refresh while moving.
    if options.trafficRefreshEnabled,
       !isSimulating,
       latestEffectiveSpeedKmh >= 5.0,
       let lastRefresh = lastTrafficRefreshAt,
       now.timeIntervalSince(lastRefresh) >= Self.trafficRefreshIntervalSec,
       let destination = currentDestination,
       let lastLocation,
       lastLocation.horizontalAccuracy >= 0,
       abs(lastLocation.timestamp.timeIntervalSinceNow) <= 120
    {
      lastTrafficRefreshAt = now
      let gen = routeGeneration
      trafficRefreshTask?.cancel()
      trafficRefreshTask = Task { @MainActor [weak self] in
        guard let self else { return }
        defer { if self.routeGeneration == gen { self.trafficRefreshTask = nil } }
        guard let routes = await self.fetchRoutes(
                origin: .coordinate(lastLocation.coordinate),
                destination: destination,
                reason: "traffic_refresh",
                generation: gen
              ),
              !Task.isCancelled,
              self.routeGeneration == gen,
              self.isNavigating,
              let best = routes.first
        else { return }
        if let action = self.engine.considerAlternateRoute(best) {
          self.handleEngineActions([action])
        }
      }
    }
  }

  private func startRealLocationUpdatesIfAuthorized() {
    switch locationManager.authorizationStatus {
    case .authorizedAlways, .authorizedWhenInUse:
      enableBackgroundLocationIfSupported()
      locationManager.startUpdatingLocation()
    case .notDetermined:
      locationManager.requestWhenInUseAuthorization()
    case .denied, .restricted:
      lastError = "Location permission off — enable in iOS Settings or tap Simulate for desk testing."
    @unknown default:
      break
    }
  }

  private func enableBackgroundLocationIfSupported() {
    let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
    guard modes.contains("location") else { return }
    locationManager.allowsBackgroundLocationUpdates = true
    locationManager.showsBackgroundLocationIndicator = true
  }

  private func disableBackgroundLocation() {
    locationManager.allowsBackgroundLocationUpdates = false
    locationManager.showsBackgroundLocationIndicator = false
  }
}
