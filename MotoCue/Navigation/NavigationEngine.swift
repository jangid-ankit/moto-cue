import CoreLocation
import Foundation

struct NavigationEngineConfig: Equatable, Sendable {
  var earlyWarningSec: TimeInterval = 12.0
  var actionWarningSec: TimeInterval = 3.0
  var highwayPreviewSec: TimeInterval = 40.0
  var highwayPreviewMinSpeedMps: Double = 16.7 // ~60 km/h
  var offRouteDistanceM: Double = 65.0
  var onRouteHysteresisM: Double = 35.0
  var onRouteResetDurationSec: TimeInterval = 15.0
  var offRouteDurationSec: TimeInterval = 8.0
  var maxOffRouteAccuracyM: Double = 30.0
  var minOffRouteSpeedMps: Double = 1.5
  var rerouteCooldownSec: TimeInterval = 30.0
  var maxConsecutiveAutoReroutes: Int = 4
  var gpsStaleThresholdSec: TimeInterval = 1.5
  var maxDeadReckoningSec: TimeInterval = 15.0
  var ecuSpeedMaxAgeSec: TimeInterval = 3.0
  var arrivalDistanceM: Double = 35.0
  var flyoverLookaheadM: Double = 350.0
  var jamAlertMinMeters: Double = 300.0
  var jamAlertLookaheadM: Double = 1_500.0
  var sharpCurveMinSpeedKmh: Double = 35.0
  var hairpinMinSpeedKmh: Double = 25.0
  var curveLeadSec: TimeInterval = 7.0
  var alternateSaveThresholdMin: Int = 3
  var alternatePromptWindowSec: TimeInterval = 10.0
  var highQualityPolyline: Bool = false

  static let `default` = NavigationEngineConfig()
}

struct NavigationLocationInput: Sendable {
  let coordinate: CLLocationCoordinate2D
  let speedMps: Double?
  let horizontalAccuracyM: Double
  let timestamp: Date
  let isSimulated: Bool
}

/// Non-`@MainActor` navigation tracker & cue scheduler.
/// Fuses GPS fixes with optional ECU speed from `TelemetryRingBuffer`, handles short
/// GPS-drop dead-reckoning, off-route debounce + quota cooldown, time-to-maneuver
/// callouts, flyover/jam/curve alerts, and 10 s alternate-route ENT prompts.
struct NavigationEngine: Sendable {
  private(set) var indexedRoute: IndexedRoute?
  private(set) var destinationLabel: String = ""
  private(set) var config: NavigationEngineConfig
  private(set) var pendingAlternate: PendingAlternateRoutePrompt?
  private(set) var lastRerouteRequestAt: Date?
  private(set) var consecutiveAutoReroutes: Int = 0
  var currentAlongRouteM: Double { lastAlongM }
  var currentStepIndexForFreshness: Int { currentStepIndex }

  private var lastMatchedIndex: Int = 0
  private var lastAlongM: Double = 0
  private var currentStepIndex: Int = 0
  private var lastGPSFixAt: Date?
  private var lastEffectiveSpeedMps: Double = 0
  private var lastSpeedSource: SpeedSource = .none
  private var deadReckoningStartedAt: Date?
  private var wasDeadReckoning = false
  private var lastAdvanceAt: Date?
  private var offRouteSince: Date?
  private var onRouteSince: Date?
  private var didAnnounceArrival = false

  private var emittedStepCues: Set<String> = []
  private var emittedFlyovers: Set<Int> = []
  private var emittedJams: Set<Int> = []
  private var emittedCurves: Set<Int> = []

  init(config: NavigationEngineConfig = .default) {
    self.config = config
  }

  mutating func updateConfig(_ next: NavigationEngineConfig) {
    config = next
  }

  mutating func loadRoute(
    _ route: RouteResult,
    destinationLabel: String = "",
    highQualityPolyline: Bool? = nil,
    resetRerouteCooldown: Bool = false,
    now: Date = Date()
  ) -> IndexedRoute? {
    guard let indexed = IndexedRoute(route: route) else { return nil }
    indexedRoute = indexed
    self.destinationLabel = destinationLabel
    if let highQualityPolyline {
      config.highQualityPolyline = highQualityPolyline
    }
    lastMatchedIndex = 0
    lastAlongM = 0
    currentStepIndex = 0
    lastGPSFixAt = nil
    deadReckoningStartedAt = nil
    wasDeadReckoning = false
    lastAdvanceAt = now
    offRouteSince = nil
    onRouteSince = nil
    didAnnounceArrival = false
    pendingAlternate = nil
    emittedStepCues.removeAll()
    emittedFlyovers.removeAll()
    emittedJams.removeAll()
    emittedCurves.removeAll()
    if resetRerouteCooldown {
      lastRerouteRequestAt = nil
      consecutiveAutoReroutes = 0
    }
    return indexed
  }

  mutating func clear() {
    indexedRoute = nil
    destinationLabel = ""
    pendingAlternate = nil
    lastMatchedIndex = 0
    lastAlongM = 0
    currentStepIndex = 0
    lastGPSFixAt = nil
    lastEffectiveSpeedMps = 0
    lastSpeedSource = .none
    deadReckoningStartedAt = nil
    wasDeadReckoning = false
    lastAdvanceAt = nil
    offRouteSince = nil
    onRouteSince = nil
    didAnnounceArrival = false
    consecutiveAutoReroutes = 0
    emittedStepCues.removeAll()
    emittedFlyovers.removeAll()
    emittedJams.removeAll()
    emittedCurves.removeAll()
  }

  mutating func markRerouteDispatched(at now: Date = Date()) {
    lastRerouteRequestAt = now
    consecutiveAutoReroutes += 1
    offRouteSince = nil
    onRouteSince = nil
  }

  mutating func canTriggerManualReroute(at now: Date = Date()) -> Bool {
    guard let last = lastRerouteRequestAt else { return true }
    return now.timeIntervalSince(last) >= config.rerouteCooldownSec
  }

  mutating func clearExpiredAlternate(now: Date = Date()) {
    if let prompt = pendingAlternate, now > prompt.expiresAt {
      pendingAlternate = nil
    }
  }

  /// Opens a 10-second ENT confirmation window if `candidate` saves >= threshold minutes.
  @discardableResult
  mutating func considerAlternateRoute(_ candidate: RouteResult, now: Date = Date()) -> NavigationAction? {
    guard let active = indexedRoute else { return nil }
    let remainingNow = active.remainingDurationSec(atAlongM: lastAlongM)
    guard candidate.durationSeconds > 0, remainingNow.isFinite else { return nil }
    let saveSec = remainingNow - candidate.durationSeconds
    guard saveSec.isFinite else { return nil }
    let saveMin = Int((saveSec / 60.0).rounded())
    guard saveMin >= config.alternateSaveThresholdMin else { return nil }
    pendingAlternate = PendingAlternateRoutePrompt(
      route: candidate,
      saveMinutes: saveMin,
      expiresAt: now.addingTimeInterval(config.alternatePromptWindowSec)
    )
    return .offerAlternate(route: candidate, saveMinutes: saveMin)
  }

  /// Consumes an active alternate-route prompt (e.g., on Honda ENT short tap).
  mutating func consumePendingAlternate(now: Date = Date()) -> RouteResult? {
    clearExpiredAlternate(now: now)
    guard let prompt = pendingAlternate else { return nil }
    pendingAlternate = nil
    guard loadRoute(prompt.route, destinationLabel: destinationLabel, now: now) != nil else {
      return nil
    }
    return prompt.route
  }

  /// Processes a fresh GPS or simulated fix fused with optional ECU speed.
  mutating func processFix(
    _ fix: NavigationLocationInput,
    ecuSpeedKmh: Double? = nil,
    ecuTimestamp: Date? = nil
  ) -> NavigationUpdateResult? {
    guard let indexed = indexedRoute else { return nil }
    guard fix.horizontalAccuracyM >= 0,
          fix.horizontalAccuracyM.isFinite,
          fix.coordinate.latitude.isFinite,
          fix.coordinate.longitude.isFinite
    else { return nil }
    let now = fix.timestamp
    if let lastGPSFixAt, now < lastGPSFixAt {
      return nil
    }
    clearExpiredAlternate(now: now)

    let fused = resolveSpeed(
      gpsSpeedMps: fix.speedMps,
      isSimulated: fix.isSimulated,
      ecuSpeedKmh: ecuSpeedKmh,
      ecuTimestamp: ecuTimestamp,
      now: now
    )
    lastEffectiveSpeedMps = fused.speedMps
    lastSpeedSource = fused.source
    lastGPSFixAt = now
    lastAdvanceAt = now
    deadReckoningStartedAt = nil
    wasDeadReckoning = false

    let proj = indexed.project(fix.coordinate, hintIndex: lastMatchedIndex)
    lastMatchedIndex = proj.matchedIndex
    lastAlongM = proj.alongRouteM
    advanceStepIndex(alongM: proj.alongRouteM, in: indexed)

    var actions: [NavigationAction] = []
    let isOffRoute = evaluateOffRoute(
      distanceFromRouteM: proj.perpendicularDistanceM,
      horizontalAccuracyM: fix.horizontalAccuracyM,
      speedMps: fused.speedMps,
      now: now,
      actions: &actions
    )

    if !isOffRoute {
      evaluateCues(
        indexed: indexed,
        matchedIndex: proj.matchedIndex,
        alongM: proj.alongRouteM,
        speedMps: fused.speedMps,
        now: now,
        actions: &actions
      )
    }

    return buildResult(
      indexed: indexed,
      matchedIndex: proj.matchedIndex,
      alongM: proj.alongRouteM,
      distanceFromRouteM: proj.perpendicularDistanceM,
      speedMps: fused.speedMps,
      speedSource: fused.source,
      isOffRoute: isOffRoute,
      isDeadReckoning: false,
      now: now,
      actions: actions
    )
  }

  /// Advances position along the active polyline during short GPS drops using ECU/last speed.
  /// Never triggers off-route reroutes while dead-reckoning.
  mutating func advanceDeadReckoning(
    now: Date,
    ecuSpeedKmh: Double? = nil,
    ecuTimestamp: Date? = nil
  ) -> NavigationUpdateResult? {
    guard let indexed = indexedRoute, let lastGPSFixAt else { return nil }
    clearExpiredAlternate(now: now)

    let gpsAge = now.timeIntervalSince(lastGPSFixAt)
    guard gpsAge >= config.gpsStaleThresholdSec else { return nil }

    if deadReckoningStartedAt == nil {
      deadReckoningStartedAt = lastGPSFixAt.addingTimeInterval(config.gpsStaleThresholdSec)
    }
    let drElapsed = now.timeIntervalSince(deadReckoningStartedAt ?? now)
    let fused = resolveSpeed(
      gpsSpeedMps: lastEffectiveSpeedMps,
      isSimulated: false,
      ecuSpeedKmh: ecuSpeedKmh,
      ecuTimestamp: ecuTimestamp,
      now: now
    )
    guard drElapsed <= config.maxDeadReckoningSec, fused.speedMps > 1.0 else {
      if wasDeadReckoning {
        wasDeadReckoning = false
        return buildResult(
          indexed: indexed,
          matchedIndex: lastMatchedIndex,
          alongM: lastAlongM,
          distanceFromRouteM: 0,
          speedMps: fused.speedMps,
          speedSource: fused.source,
          isOffRoute: false,
          isDeadReckoning: false,
          now: now,
          actions: []
        )
      }
      return nil
    }
    wasDeadReckoning = true

    let dt = max(0, min(5.0, now.timeIntervalSince(lastAdvanceAt ?? now)))
    lastAdvanceAt = now
    lastEffectiveSpeedMps = fused.speedMps
    lastSpeedSource = fused.source
    lastAlongM = min(indexed.totalDistanceM, lastAlongM + fused.speedMps * dt)

    let interp = indexed.interpolate(atAlongM: lastAlongM)
    lastMatchedIndex = interp.segmentIndex
    advanceStepIndex(alongM: lastAlongM, in: indexed)

    var actions: [NavigationAction] = []
    evaluateCues(
      indexed: indexed,
      matchedIndex: lastMatchedIndex,
      alongM: lastAlongM,
      speedMps: fused.speedMps,
      now: now,
      actions: &actions
    )

    return buildResult(
      indexed: indexed,
      matchedIndex: lastMatchedIndex,
      alongM: lastAlongM,
      distanceFromRouteM: 0,
      speedMps: fused.speedMps,
      speedSource: fused.source,
      isOffRoute: false,
      isDeadReckoning: true,
      now: now,
      actions: actions
    )
  }

  // MARK: - Private Helpers

  private func resolveSpeed(
    gpsSpeedMps: Double?,
    isSimulated: Bool,
    ecuSpeedKmh: Double?,
    ecuTimestamp: Date?,
    now: Date
  ) -> (speedMps: Double, source: SpeedSource) {
    if !isSimulated,
       let ecuSpeedKmh, ecuSpeedKmh >= 0, ecuSpeedKmh.isFinite,
       let ecuTimestamp
    {
      let age = now.timeIntervalSince(ecuTimestamp)
      if age >= -1.0 && age <= config.ecuSpeedMaxAgeSec {
        return (ecuSpeedKmh / 3.6, .ecu)
      }
    }
    if let gpsSpeedMps, gpsSpeedMps >= 0, gpsSpeedMps.isFinite {
      return (gpsSpeedMps, isSimulated ? .simulated : .gps)
    }
    return (0, .none)
  }

  private mutating func advanceStepIndex(alongM: Double, in indexed: IndexedRoute) {
    while currentStepIndex + 1 < indexed.steps.count && alongM >= indexed.steps[currentStepIndex].endAlongM - 8.0 {
      currentStepIndex += 1
    }
  }

  private mutating func evaluateOffRoute(
    distanceFromRouteM: Double,
    horizontalAccuracyM: Double,
    speedMps: Double,
    now: Date,
    actions: inout [NavigationAction]
  ) -> Bool {
    guard !didAnnounceArrival else {
      offRouteSince = nil
      return false
    }
    guard horizontalAccuracyM <= config.maxOffRouteAccuracyM else {
      offRouteSince = nil
      return false
    }

    if distanceFromRouteM <= config.onRouteHysteresisM {
      offRouteSince = nil
      if let since = onRouteSince {
        if now.timeIntervalSince(since) >= config.onRouteResetDurationSec {
          consecutiveAutoReroutes = 0
        }
      } else {
        onRouteSince = now
      }
      return false
    }

    onRouteSince = nil

    guard distanceFromRouteM > config.offRouteDistanceM else {
      return offRouteSince != nil
    }

    guard speedMps >= config.minOffRouteSpeedMps else {
      offRouteSince = nil
      return true
    }

    guard let since = offRouteSince else {
      offRouteSince = now
      return true
    }

    let elapsed = now.timeIntervalSince(since)
    guard elapsed >= config.offRouteDurationSec else { return true }

    let cooldownOk = lastRerouteRequestAt.map { now.timeIntervalSince($0) >= config.rerouteCooldownSec } ?? true
    if cooldownOk && consecutiveAutoReroutes < config.maxConsecutiveAutoReroutes {
      markRerouteDispatched(at: now)
      actions.append(.speak(NavigationCue(
        kind: .offRoute,
        text: "Off route. Recalculating.",
        timestamp: now,
        isTimeCritical: false
      )))
      actions.append(.requestReroute(reason: "off_route"))
    }
    return true
  }

  private mutating func evaluateCues(
    indexed: IndexedRoute,
    matchedIndex: Int,
    alongM: Double,
    speedMps: Double,
    now: Date,
    actions: inout [NavigationAction]
  ) {
    let remainingM = max(0, indexed.totalDistanceM - alongM)
    if remainingM <= config.arrivalDistanceM && !didAnnounceArrival {
      didAnnounceArrival = true
      actions.append(.speak(NavigationCue(
        kind: .arrived,
        text: "You have arrived at your destination.",
        timestamp: now,
        isTimeCritical: false
      )))
      return
    }

    // 1. Maneuver cues (time-to-maneuver when moving >= 2 m/s, distance fallback when slow).
    let nextStepIdx = min(currentStepIndex + 1, max(0, indexed.steps.count - 1))
    let targetStep = indexed.steps[nextStepIdx]
    let isNameChangeOnly = targetStep.maneuver == "NAME_CHANGE"
    if !isNameChangeOnly && (nextStepIdx > currentStepIndex || indexed.steps.count == 1) {
      let distToTurn = max(0, targetStep.startAlongM - alongM)
      let ttm = speedMps >= 2.0 ? (distToTurn / speedMps) : nil
      let flyoverHint = indexed.flyoverStatus(atIndex: targetStep.startRouteIndex, alongM: targetStep.startAlongM, lookaheadM: 120).onFlyover
        ? ", stay on the flyover"
        : ""
      let cueText = Self.conciseTurnText(step: targetStep, distM: distToTurn, flyoverHint: flyoverHint)

      let previewKey = "\(nextStepIdx):preview"
      let warnKey = "\(nextStepIdx):warn"
      let nowKey = "\(nextStepIdx):now"
      let stepTargetIndex: Int? = nextStepIdx > currentStepIndex ? nextStepIdx : nil
      let stepTargetAlongM: Double? = nextStepIdx > currentStepIndex ? targetStep.startAlongM : nil

      if let ttm {
        if ttm <= config.actionWarningSec && distToTurn <= 120.0 && !emittedStepCues.contains(nowKey) {
          emittedStepCues.insert(nowKey)
          emittedStepCues.insert(warnKey)
          emittedStepCues.insert(previewKey)
          let actionLabel = NavigationInstruction.humanizeManeuver(targetStep.maneuver)
          actions.append(.speak(NavigationCue(
            kind: .turnNow,
            text: "\(actionLabel) now\(flyoverHint).",
            timestamp: now,
            isTimeCritical: true,
            targetStepIndex: stepTargetIndex,
            targetAlongM: stepTargetAlongM
          )))
        } else if ttm <= config.earlyWarningSec && !emittedStepCues.contains(warnKey) {
          emittedStepCues.insert(warnKey)
          actions.append(.speak(NavigationCue(
            kind: .turnWarning,
            text: cueText,
            timestamp: now,
            isTimeCritical: true,
            targetStepIndex: stepTargetIndex,
            targetAlongM: stepTargetAlongM
          )))
        } else if speedMps >= config.highwayPreviewMinSpeedMps
          && ttm <= config.highwayPreviewSec
          && distToTurn >= 350.0
          && !emittedStepCues.contains(previewKey)
        {
          emittedStepCues.insert(previewKey)
          actions.append(.speak(NavigationCue(
            kind: .turnPreview,
            text: cueText,
            timestamp: now,
            isTimeCritical: true,
            targetStepIndex: stepTargetIndex,
            targetAlongM: stepTargetAlongM
          )))
        }
      } else {
        // Low-speed / signal fallback using fixed meters.
        if distToTurn <= 30.0 && !emittedStepCues.contains(nowKey) {
          emittedStepCues.insert(nowKey)
          emittedStepCues.insert(warnKey)
          emittedStepCues.insert(previewKey)
          let actionLabel = NavigationInstruction.humanizeManeuver(targetStep.maneuver)
          actions.append(.speak(NavigationCue(
            kind: .turnNow,
            text: "\(actionLabel) now\(flyoverHint).",
            timestamp: now,
            isTimeCritical: true,
            targetStepIndex: stepTargetIndex,
            targetAlongM: stepTargetAlongM
          )))
        } else if distToTurn <= 180.0 && !emittedStepCues.contains(warnKey) {
          emittedStepCues.insert(warnKey)
          actions.append(.speak(NavigationCue(
            kind: .turnWarning,
            text: cueText,
            timestamp: now,
            isTimeCritical: true,
            targetStepIndex: stepTargetIndex,
            targetAlongM: stepTargetAlongM
          )))
        }
      }
    }

    // 2. Upcoming flyover alert.
    let fly = indexed.flyoverStatus(atIndex: matchedIndex, alongM: alongM, lookaheadM: config.flyoverLookaheadM)
    if let segIdx = fly.upcomingSegmentIndex, !fly.onFlyover, !emittedFlyovers.contains(segIdx) {
      let leadM = fly.upcomingMeters ?? 0
      if leadM <= Int(config.flyoverLookaheadM) {
        emittedFlyovers.insert(segIdx)
        actions.append(.speak(NavigationCue(
          kind: .flyover,
          text: "Flyover in \(Self.roundMetersForSpeech(leadM)) meters. Stay on main lane.",
          timestamp: now,
          isTimeCritical: true,
          targetAlongM: alongM + Double(leadM)
        )))
      }
    }

    // 3. Upcoming traffic jam alert.
    let jam = indexed.jamAheadMeters(atAlongM: alongM, lookaheadM: config.jamAlertLookaheadM)
    if let jamIdx = jam.nearestStartIndex,
       jam.nearestJamLengthM >= config.jamAlertMinMeters,
       let distToJam = jam.distanceToNearestM,
       distToJam > 30,
       !emittedJams.contains(jamIdx)
    {
      emittedJams.insert(jamIdx)
      let kmStr = String(format: "%.1f", max(0.3, jam.nearestJamLengthM / 1000.0))
      actions.append(.speak(NavigationCue(
        kind: .trafficJam,
        text: "Traffic jam in \(Self.roundMetersForSpeech(Int(distToJam.rounded()))) meters, stretching \(kmStr) kilometers.",
        timestamp: now,
        isTimeCritical: false,
        targetAlongM: alongM + distToJam
      )))
    }

    // 4. Sharp curve / hairpin alert (full fidelity on HIGH_QUALITY polyline; only severe hairpins on OVERVIEW).
    let speedKmh = speedMps * 3.6
    let curveLookahead = max(90.0, speedMps * config.curveLeadSec)
    if let curve = indexed.upcomingCurve(atAlongM: alongM, lookaheadM: curveLookahead),
       !emittedCurves.contains(curve.id)
    {
      let allowed = config.highQualityPolyline || curve.isHairpin
      let minSpd = curve.isHairpin ? config.hairpinMinSpeedKmh : config.sharpCurveMinSpeedKmh
      if allowed && speedKmh >= minSpd {
        emittedCurves.insert(curve.id)
        let dist = max(10, Int((curve.alongM - alongM).rounded()))
        let label = curve.isHairpin ? "Hairpin \(curve.direction)" : "Sharp \(curve.direction) curve"
        actions.append(.speak(NavigationCue(
          kind: curve.isHairpin ? .hairpin : .curve,
          text: "\(label) in \(Self.roundMetersForSpeech(dist)) meters.",
          timestamp: now,
          isTimeCritical: true,
          targetAlongM: curve.alongM
        )))
      }
    }
  }

  private func buildResult(
    indexed: IndexedRoute,
    matchedIndex: Int,
    alongM: Double,
    distanceFromRouteM: Double,
    speedMps: Double,
    speedSource: SpeedSource,
    isOffRoute: Bool,
    isDeadReckoning: Bool,
    now: Date,
    actions: [NavigationAction]
  ) -> NavigationUpdateResult {
    let remDistM = max(0, indexed.totalDistanceM - alongM)
    let remDurSec = indexed.remainingDurationSec(atAlongM: alongM)
    let etaDate = now.addingTimeInterval(remDurSec)

    let nextStepIdx = min(currentStepIndex + 1, max(0, indexed.steps.count - 1))
    let nextStep = indexed.steps[nextStepIdx]
    let distToNext = (nextStepIdx > currentStepIndex)
      ? max(0, nextStep.startAlongM - alongM)
      : remDistM
    let timeToNext = speedMps >= 2.0 ? (distToNext / speedMps) : nil

    let fly = indexed.flyoverStatus(atIndex: matchedIndex, alongM: alongM, lookaheadM: config.flyoverLookaheadM)
    let jam = indexed.jamAheadMeters(atAlongM: alongM, lookaheadM: 5_000.0)
    let jamKmRounded = ((jam.totalJamM / 1000.0) * 10.0).rounded() / 10.0
    let remKmRounded = ((remDistM / 1000.0) * 10.0).rounded() / 10.0
    let nextCurve = indexed.upcomingCurve(atAlongM: alongM, lookaheadM: max(120, speedMps * 8.0))
    let altSaveMin = pendingAlternate.flatMap { now <= $0.expiresAt ? $0.saveMinutes : nil } ?? 0

    let shortNextStep = NavigationInstruction.truncateCleanly(nextStep.instruction, maxChars: 72)
    let shortDest = NavigationInstruction.truncateCleanly(destinationLabel, maxChars: 48)
    let snapshot = NavigationSnapshot(
      active: true,
      dest: shortDest,
      etaMin: max(0, Int((remDurSec / 60.0).rounded())),
      remKm: remKmRounded,
      nextStep: shortNextStep,
      nextDistM: Int(distToNext.rounded()),
      jamAheadKm: jamKmRounded,
      onFlyover: fly.onFlyover,
      altSaveMin: altSaveMin
    )

    let progress = indexed.totalDistanceM > 0 ? max(0, min(1, alongM / indexed.totalDistanceM)) : 0
    return NavigationUpdateResult(
      snapshot: snapshot,
      currentStepIndex: currentStepIndex,
      totalSteps: indexed.steps.count,
      currentStepInstruction: nextStep.instruction,
      nextManeuverLabel: NavigationInstruction.humanizeManeuver(nextStep.maneuver),
      etaDate: etaDate,
      remainingDurationSec: remDurSec,
      remainingDistanceM: remDistM,
      distanceToNextStepM: distToNext,
      timeToNextStepSec: timeToNext,
      effectiveSpeedKmh: speedMps * 3.6,
      speedSource: speedSource,
      distanceFromRouteM: distanceFromRouteM,
      matchedPolylineIndex: matchedIndex,
      progressFraction: progress,
      isOffRoute: isOffRoute,
      isDeadReckoning: isDeadReckoning,
      onFlyover: fly.onFlyover,
      upcomingFlyoverM: fly.upcomingMeters,
      jamAheadKm: jamKmRounded,
      upcomingCurveDeg: nextCurve?.totalTurnDeg,
      actions: actions
    )
  }

  private static func conciseTurnText(step: IndexedStep, distM: Double, flyoverHint: String) -> String {
    let spokenDist: String
    if distM >= 1000 {
      spokenDist = String(format: "%.1f kilometers", distM / 1000.0)
    } else {
      spokenDist = "\(roundMetersForSpeech(Int(distM.rounded()))) meters"
    }
    let clean = NavigationInstruction.stripLandmarkClauses(step.instruction)
      .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    return "In \(spokenDist), \(clean)\(flyoverHint)."
  }

  static func roundMetersForSpeech(_ meters: Int) -> Int {
    if meters <= 0 { return 0 }
    if meters < 50 { return max(10, (meters / 10) * 10) }
    if meters < 250 { return ((meters + 12) / 25) * 25 }
    if meters >= 975 && meters < 1000 { return 950 }
    return ((meters + 25) / 50) * 50
  }
}

// MARK: - Simulated GPS Playback Driver

/// Deterministic polyline walker for desk testing cues, flyovers, curves, and off-route reroutes.
struct SimulatedGPSDriver: Sendable {
  let route: IndexedRoute
  private(set) var alongM: Double = 0
  var speedKmh: Double = 50.0
  var lateralOffsetM: Double = 0.0

  var isFinished: Bool { alongM >= route.totalDistanceM }
  var progressFraction: Double {
    route.totalDistanceM > 0 ? max(0, min(1, alongM / route.totalDistanceM)) : 0
  }

  init(route: IndexedRoute, speedKmh: Double = 50.0) {
    self.route = route
    self.speedKmh = speedKmh
  }

  mutating func scrub(to fraction: Double) {
    let clamped = max(0, min(1, fraction))
    alongM = route.totalDistanceM * clamped
  }

  mutating func step(dt: TimeInterval, timestamp: Date = Date()) -> SimulatedGPSFix {
    let speedMps = max(0, speedKmh / 3.6)
    alongM = min(route.totalDistanceM, alongM + speedMps * max(0, dt))
    let interp = route.interpolate(atAlongM: alongM)
    let coord = lateralOffsetM == 0
      ? interp.coordinate
      : IndexedRoute.offsetCoordinate(interp.coordinate, courseDeg: interp.courseDeg, offsetMeters: lateralOffsetM)
    return SimulatedGPSFix(
      coordinate: coord,
      speedMps: speedMps,
      courseDeg: interp.courseDeg,
      horizontalAccuracyM: 5.0,
      timestamp: timestamp,
      progressFraction: progressFraction
    )
  }
}

// MARK: - Cue Deferral, Freshness & Speech Arbitration (pure policies)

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
