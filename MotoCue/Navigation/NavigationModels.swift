import CoreLocation
import Foundation

// MARK: - Google Duration Parsing

enum GoogleDurationParser {
  /// Parses Google Routes API v2 duration strings like `"1245s"` or `"1245.5s"` into seconds.
  static func parse(_ raw: String?) -> TimeInterval? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasSuffix("s"), trimmed.count >= 2 else { return nil }
    let numberPart = trimmed.dropLast()
    guard let seconds = Double(numberPart), seconds.isFinite, seconds >= 0 else { return nil }
    return seconds
  }
}

// MARK: - Request Models

struct RouteLatLng: Codable, Equatable, Sendable {
  let latitude: Double
  let longitude: Double

  var coordinate: CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
  }

  init(latitude: Double, longitude: Double) {
    self.latitude = latitude
    self.longitude = longitude
  }

  init(_ coordinate: CLLocationCoordinate2D) {
    self.latitude = coordinate.latitude
    self.longitude = coordinate.longitude
  }
}

struct RouteLocation: Codable, Equatable, Sendable {
  let latLng: RouteLatLng
}

struct RouteWaypoint: Codable, Equatable, Sendable {
  let location: RouteLocation?
  let address: String?

  static func coordinate(_ coord: CLLocationCoordinate2D) -> RouteWaypoint {
    RouteWaypoint(location: RouteLocation(latLng: RouteLatLng(coord)), address: nil)
  }

  static func address(_ text: String) -> RouteWaypoint {
    RouteWaypoint(location: nil, address: text)
  }
}

/// Standard Google Routes API v2 REST `RouteModifiers`.
/// Note: `avoidTunnels` is intentionally not emitted as a JSON field because REST v2
/// does not define it; enabling `avoidTunnels` switches `routingPreference` to
/// `TRAFFIC_AWARE_OPTIMAL`.
struct RouteModifiers: Codable, Equatable, Sendable {
  var avoidTolls: Bool?
  var avoidHighways: Bool?
  var avoidFerries: Bool?
  var avoidIndoor: Bool?

  var isEmpty: Bool {
    avoidTolls != true && avoidHighways != true && avoidFerries != true && avoidIndoor != true
  }
}

struct NavigationOptions: Equatable, Sendable {
  var avoidTolls: Bool = false
  var avoidHighways: Bool = false
  var avoidTunnels: Bool = false
  var highQualityPolyline: Bool = false
  var trafficRefreshEnabled: Bool = false
  var isMuted: Bool = false
  var languageCode: String = "en-IN"

  static let `default` = NavigationOptions()
}

struct ComputeRoutesRequest: Codable, Equatable, Sendable {
  static let travelModeTwoWheeler = "TWO_WHEELER"
  static let routingTrafficAware = "TRAFFIC_AWARE"
  static let routingTrafficAwareOptimal = "TRAFFIC_AWARE_OPTIMAL"
  static let polylineOverview = "OVERVIEW"
  static let polylineHighQuality = "HIGH_QUALITY"
  static let encodingEncodedPolyline = "ENCODED_POLYLINE"
  static let unitsMetric = "METRIC"
  static let extraTrafficOnPolyline = "TRAFFIC_ON_POLYLINE"
  static let extraFlyoverOnPolyline = "FLYOVER_INFO_ON_POLYLINE"
  static let extraNarrowRoadInfo = "NARROW_ROAD_INFO_ON_POLYLINE"

  let origin: RouteWaypoint
  let destination: RouteWaypoint
  let intermediates: [RouteWaypoint]?
  let travelMode: String
  let routingPreference: String
  let computeAlternativeRoutes: Bool?
  let routeModifiers: RouteModifiers?
  let polylineQuality: String
  let polylineEncoding: String
  let languageCode: String
  let units: String
  let extraComputations: [String]
  let optimizeWaypointOrder: Bool?

  /// Builds a validated `TWO_WHEELER` request enforcing Routes API v2 guardrails:
  /// - Never emits `NARROW_ROAD_INFO_ON_POLYLINE` with `TWO_WHEELER`.
  /// - Never emits `optimizeWaypointOrder` when `FLYOVER_INFO_ON_POLYLINE` is present.
  /// - Omits `computeAlternativeRoutes` when intermediate waypoints are supplied.
  static func make(
    origin: RouteWaypoint,
    destination: RouteWaypoint,
    intermediates: [RouteWaypoint] = [],
    options: NavigationOptions = .default,
    extraComputations requestedExtras: [String] = [extraTrafficOnPolyline, extraFlyoverOnPolyline],
    optimizeWaypointOrder requestedOptimizeWaypointOrder: Bool? = nil
  ) -> ComputeRoutesRequest {
    let sanitizedExtras = requestedExtras.filter { extra in
      extra != extraNarrowRoadInfo
    }
    let hasFlyoverExtra = sanitizedExtras.contains(extraFlyoverOnPolyline)
    let safeOptimize: Bool? = hasFlyoverExtra ? nil : requestedOptimizeWaypointOrder
    let nonEmptyIntermediates: [RouteWaypoint]? = intermediates.isEmpty ? nil : intermediates
    let allowAlternatives: Bool? = intermediates.isEmpty ? true : nil

    let rawModifiers = RouteModifiers(
      avoidTolls: options.avoidTolls ? true : nil,
      avoidHighways: options.avoidHighways ? true : nil,
      avoidFerries: nil,
      avoidIndoor: nil
    )

    return ComputeRoutesRequest(
      origin: origin,
      destination: destination,
      intermediates: nonEmptyIntermediates,
      travelMode: travelModeTwoWheeler,
      routingPreference: options.avoidTunnels ? routingTrafficAwareOptimal : routingTrafficAware,
      computeAlternativeRoutes: allowAlternatives,
      routeModifiers: rawModifiers.isEmpty ? nil : rawModifiers,
      polylineQuality: options.highQualityPolyline ? polylineHighQuality : polylineOverview,
      polylineEncoding: encodingEncodedPolyline,
      languageCode: options.languageCode,
      units: unitsMetric,
      extraComputations: sanitizedExtras,
      optimizeWaypointOrder: safeOptimize
    )
  }
}

// MARK: - Response Models

struct ComputeRoutesResponse: Codable, Equatable, Sendable {
  let routes: [RouteResult]?
}

struct RouteResult: Codable, Equatable, Sendable {
  let distanceMeters: Int?
  let duration: String?
  let staticDuration: String?
  let description: String?
  let routeLabels: [String]?
  let polyline: EncodedPolyline?
  let polylineDetails: RoutePolylineDetails?
  let travelAdvisory: RouteTravelAdvisory?
  let legs: [RouteLeg]?

  var durationSeconds: TimeInterval {
    GoogleDurationParser.parse(duration) ?? staticDurationSeconds
  }

  var staticDurationSeconds: TimeInterval {
    GoogleDurationParser.parse(staticDuration) ?? 0
  }

  var isDefaultRoute: Bool {
    routeLabels?.contains("DEFAULT_ROUTE") == true
  }

  var isAlternateRoute: Bool {
    routeLabels?.contains("DEFAULT_ROUTE_ALTERNATE") == true
  }

  var summaryLabel: String {
    if let description, !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return description
    }
    return isAlternateRoute ? "Alternate route" : "Primary route"
  }
}

struct EncodedPolyline: Codable, Equatable, Sendable {
  let encodedPolyline: String?
}

struct RoutePolylineDetails: Codable, Equatable, Sendable {
  let flyoverInfo: [FlyoverInfo]?
}

enum FlyoverPresence: Equatable, Sendable, Codable {
  case exists
  case doesNotExist
  case unspecified
  case unknown(String)

  init(from decoder: Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    switch raw {
    case "EXISTS": self = .exists
    case "DOES_NOT_EXIST": self = .doesNotExist
    case "FLYOVER_PRESENCE_UNSPECIFIED": self = .unspecified
    default: self = .unknown(raw)
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .exists: try container.encode("EXISTS")
    case .doesNotExist: try container.encode("DOES_NOT_EXIST")
    case .unspecified: try container.encode("FLYOVER_PRESENCE_UNSPECIFIED")
    case .unknown(let raw): try container.encode(raw)
    }
  }
}

struct PolylinePointIndex: Codable, Equatable, Sendable {
  let startIndex: Int
  let endIndex: Int

  init(startIndex: Int, endIndex: Int) {
    self.startIndex = startIndex
    self.endIndex = endIndex
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    // Proto3 JSON omits default zero integer values.
    self.startIndex = try container.decodeIfPresent(Int.self, forKey: .startIndex) ?? 0
    self.endIndex = try container.decodeIfPresent(Int.self, forKey: .endIndex) ?? self.startIndex
  }
}

struct FlyoverInfo: Codable, Equatable, Sendable {
  let flyoverPresence: FlyoverPresence?
  let polylinePointIndex: PolylinePointIndex?
}

struct RouteTravelAdvisory: Codable, Equatable, Sendable {
  let speedReadingIntervals: [SpeedReadingInterval]?
}

enum TrafficSpeed: Equatable, Sendable, Codable {
  case normal
  case slow
  case trafficJam
  case unknown(String)

  init(from decoder: Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    switch raw {
    case "NORMAL": self = .normal
    case "SLOW": self = .slow
    case "TRAFFIC_JAM": self = .trafficJam
    default: self = .unknown(raw)
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .normal: try container.encode("NORMAL")
    case .slow: try container.encode("SLOW")
    case .trafficJam: try container.encode("TRAFFIC_JAM")
    case .unknown(let raw): try container.encode(raw)
    }
  }
}

struct SpeedReadingInterval: Codable, Equatable, Sendable {
  let startPolylinePointIndex: Int
  let endPolylinePointIndex: Int
  let speed: TrafficSpeed?

  init(startPolylinePointIndex: Int, endPolylinePointIndex: Int, speed: TrafficSpeed?) {
    self.startPolylinePointIndex = startPolylinePointIndex
    self.endPolylinePointIndex = endPolylinePointIndex
    self.speed = speed
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    // Proto3 JSON omits default zero integer values.
    self.startPolylinePointIndex = try container.decodeIfPresent(Int.self, forKey: .startPolylinePointIndex) ?? 0
    self.endPolylinePointIndex = try container.decodeIfPresent(Int.self, forKey: .endPolylinePointIndex) ?? self.startPolylinePointIndex
    self.speed = try container.decodeIfPresent(TrafficSpeed.self, forKey: .speed)
  }
}

struct RouteLeg: Codable, Equatable, Sendable {
  let distanceMeters: Int?
  let duration: String?
  let steps: [RouteStep]?

  var durationSeconds: TimeInterval? {
    GoogleDurationParser.parse(duration)
  }
}

struct RouteStep: Codable, Equatable, Sendable {
  let distanceMeters: Int?
  let staticDuration: String?
  let startLocation: RouteLocation?
  let endLocation: RouteLocation?
  let polyline: EncodedPolyline?
  let navigationInstruction: NavigationInstruction?

  var staticDurationSeconds: TimeInterval {
    GoogleDurationParser.parse(staticDuration) ?? 0
  }
}

struct NavigationInstruction: Codable, Equatable, Sendable {
  let maneuver: String?
  let instructions: String?

  var conciseSpokenInstruction: String {
    let cleaned = (instructions ?? "")
      .replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleaned.isEmpty {
      return cleaned
    }
    return Self.humanizeManeuver(maneuver)
  }

  static func humanizeManeuver(_ maneuver: String?) -> String {
    guard let maneuver, !maneuver.isEmpty else { return "Continue ahead" }
    switch maneuver {
    case "TURN_LEFT": return "Turn left"
    case "TURN_RIGHT": return "Turn right"
    case "TURN_SLIGHT_LEFT": return "Keep slight left"
    case "TURN_SLIGHT_RIGHT": return "Keep slight right"
    case "TURN_SHARP_LEFT": return "Sharp left"
    case "TURN_SHARP_RIGHT": return "Sharp right"
    case "UTURN_LEFT": return "Make a U-turn left"
    case "UTURN_RIGHT": return "Make a U-turn right"
    case "MERGE": return "Merge"
    case "FORK_LEFT": return "Keep left at fork"
    case "FORK_RIGHT": return "Keep right at fork"
    case "RAMP_LEFT": return "Take ramp on left"
    case "RAMP_RIGHT": return "Take ramp on right"
    case "ROUNDABOUT_LEFT": return "Take roundabout left"
    case "ROUNDABOUT_RIGHT": return "Take roundabout right"
    case "STRAIGHT": return "Continue straight"
    case "NAME_CHANGE": return "Continue ahead"
    case "DEPART": return "Head out"
    default:
      return maneuver.lowercased().replacingOccurrences(of: "_", with: " ").capitalized
    }
  }

  static func formatMinutesRemaining(_ minutes: Int) -> String {
    minutes == 1 ? "1 minute" : "\(minutes) minutes"
  }

  /// Strips verbose trailing "Pass by ..." landmark clauses unconditionally so spoken cues stay crisp.
  static func stripLandmarkClauses(_ raw: String) -> String {
    let normalized = raw
      .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalized.isEmpty else { return normalized }
    if let passRange = normalized.range(
      of: "(?:[,.\\-–]\\s+)?Pass by\\b",
      options: [.regularExpression, .caseInsensitive]
    ) {
      let stripped = String(normalized[..<passRange.lowerBound])
        .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-–/"))
      if !stripped.isEmpty {
        return stripped
      }
    }
    return normalized
  }

  /// Strips verbose trailing "Pass by ..." landmark clauses and cuts on a word boundary when over budget.
  static func truncateCleanly(_ raw: String, maxChars: Int) -> String {
    let candidate = stripLandmarkClauses(raw)
    guard maxChars > 0, candidate.count > maxChars else { return candidate }

    let prefixSlice = candidate.prefix(maxChars)
    if let lastSpace = prefixSlice.lastIndex(where: { $0 == " " || $0 == "/" }) {
      let wordBound = String(prefixSlice[..<lastSpace]).trimmingCharacters(in: CharacterSet(charactersIn: " ,;/"))
      let cleaned = wordBound.replacingOccurrences(
        of: "\\s+(?:continue(?:\\s+to)?|toward|onto|to)$",
        with: "",
        options: [.regularExpression, .caseInsensitive]
      ).trimmingCharacters(in: CharacterSet(charactersIn: " ,;/"))
      if !cleaned.isEmpty { return cleaned }
      if !wordBound.isEmpty { return wordBound }
    }
    return String(prefixSlice).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

// MARK: - Runtime Navigation State & Compact LLM Snapshot

/// Compact (~45–70 token JSON) navigation snapshot injected ephemerally into
/// LFM3-1.7B `turnContext` so the cached system prompt prefix stays intact.
struct NavigationSnapshot: Codable, Equatable, Sendable {
  let active: Bool
  let dest: String
  let etaMin: Int
  let remKm: Double
  let nextStep: String
  let nextDistM: Int
  let jamAheadKm: Double
  let onFlyover: Bool
  let altSaveMin: Int

  init(
    active: Bool,
    dest: String = "",
    etaMin: Int,
    remKm: Double,
    nextStep: String,
    nextDistM: Int,
    jamAheadKm: Double,
    onFlyover: Bool,
    altSaveMin: Int
  ) {
    self.active = active
    self.dest = dest
    self.etaMin = etaMin
    self.remKm = remKm
    self.nextStep = nextStep
    self.nextDistM = nextDistM
    self.jamAheadKm = jamAheadKm
    self.onFlyover = onFlyover
    self.altSaveMin = altSaveMin
  }

  static let inactive = NavigationSnapshot(
    active: false,
    dest: "",
    etaMin: 0,
    remKm: 0,
    nextStep: "",
    nextDistM: 0,
    jamAheadKm: 0,
    onFlyover: false,
    altSaveMin: 0
  )

  func toCompactJSON() -> String {
    let encoder = JSONEncoder()
    guard let data = try? encoder.encode(self),
          let text = String(data: data, encoding: .utf8)
    else {
      return "{\"active\":false}"
    }
    return text
  }
}

enum NavigationCueKind: String, Equatable, Sendable {
  case turnPreview
  case turnWarning
  case turnNow
  case flyover
  case trafficJam
  case curve
  case hairpin
  case offRoute
  case rerouted
  case arrived
  case alternateAvailable
  case commandAck

  /// Imminent maneuver and road-hazard cues may interrupt an active assistant response.
  /// Distant previews (e.g. 40 s highway `.turnPreview`) and informational cues do not.
  var canInterruptAssistant: Bool {
    switch self {
    case .turnNow, .turnWarning, .flyover, .hairpin, .curve:
      return true
    case .turnPreview, .trafficJam, .offRoute, .rerouted, .arrived, .alternateAvailable, .commandAck:
      return false
    }
  }

  /// Higher priority cues may preempt lower priority active nav cues (e.g. `.turnNow` > `.trafficJam`).
  var speechPriority: Int {
    switch self {
    case .turnNow:
      return 3
    case .turnWarning, .hairpin, .curve, .flyover:
      return 2
    case .turnPreview, .trafficJam, .offRoute, .rerouted, .arrived, .alternateAvailable, .commandAck:
      return 1
    }
  }

  /// Tight maximum age before a cue is suppressed as stale.
  var maxFreshAgeSec: TimeInterval {
    switch self {
    case .turnNow:
      return 4.0
    case .hairpin, .curve:
      return 5.0
    case .turnWarning:
      return 8.0
    case .flyover:
      return 10.0
    case .turnPreview:
      return 15.0
    case .trafficJam, .offRoute, .rerouted, .arrived, .alternateAvailable, .commandAck:
      return 20.0
    }
  }

  /// Along-route overshoot tolerance (meters) past the target point before suppressing as stale.
  var passToleranceM: Double {
    switch self {
    case .turnNow, .turnWarning, .turnPreview:
      return 15.0
    case .hairpin, .curve:
      return 10.0
    case .flyover:
      return 20.0
    case .trafficJam:
      return 30.0
    case .offRoute, .rerouted, .arrived, .alternateAvailable, .commandAck:
      return .infinity
    }
  }
}

struct NavigationCue: Identifiable, Equatable, Sendable {
  let id: UUID
  let kind: NavigationCueKind
  let text: String
  let timestamp: Date
  /// Maneuver cues become stale if the rider passes the step while voice is busy.
  let isTimeCritical: Bool
  /// Optional target step index for maneuver staleness checks on multi-step routes.
  let targetStepIndex: Int?
  /// Optional along-route distance (meters) of the maneuver / flyover / curve / jam start.
  let targetAlongM: Double?
  /// Route instance identifier stamped by `NavigationStore` to suppress cues across reroutes.
  let routeID: UUID?

  init(
    id: UUID = UUID(),
    kind: NavigationCueKind,
    text: String,
    timestamp: Date = Date(),
    isTimeCritical: Bool = true,
    targetStepIndex: Int? = nil,
    targetAlongM: Double? = nil,
    routeID: UUID? = nil
  ) {
    self.id = id
    self.kind = kind
    self.text = text
    self.timestamp = timestamp
    self.isTimeCritical = isTimeCritical
    self.targetStepIndex = targetStepIndex
    self.targetAlongM = targetAlongM
    self.routeID = routeID
  }

  func withRouteID(_ routeID: UUID?) -> NavigationCue {
    guard self.routeID == nil, let routeID else { return self }
    return NavigationCue(
      id: id,
      kind: kind,
      text: text,
      timestamp: timestamp,
      isTimeCritical: isTimeCritical,
      targetStepIndex: targetStepIndex,
      targetAlongM: targetAlongM,
      routeID: routeID
    )
  }
}

enum NavigationVoiceCommand: Equatable, Sendable {
  case mute
  case unmute
  case repeatCue
  case reroute
  case setAvoidTolls(Bool)
  case setAvoidHighways(Bool)
  case navigateHome
}

struct PendingAlternateRoutePrompt: Equatable, Sendable {
  let route: RouteResult
  let saveMinutes: Int
  let expiresAt: Date
}

enum NavigationAction: Equatable, Sendable {
  case speak(NavigationCue)
  case requestReroute(reason: String)
  case offerAlternate(route: RouteResult, saveMinutes: Int)
}

struct NavigationUpdateResult: Equatable, Sendable {
  let snapshot: NavigationSnapshot
  let currentStepIndex: Int
  let totalSteps: Int
  let currentStepInstruction: String
  let nextManeuverLabel: String
  let etaDate: Date?
  let remainingDurationSec: TimeInterval
  let remainingDistanceM: Double
  let distanceToNextStepM: Double
  let timeToNextStepSec: TimeInterval?
  let effectiveSpeedKmh: Double
  let speedSource: SpeedSource
  let distanceFromRouteM: Double
  let matchedPolylineIndex: Int
  let progressFraction: Double
  let isOffRoute: Bool
  let isDeadReckoning: Bool
  let onFlyover: Bool
  let upcomingFlyoverM: Int?
  let jamAheadKm: Double
  let upcomingCurveDeg: Double?
  let actions: [NavigationAction]
}

enum SpeedSource: String, Equatable, Sendable {
  case ecu
  case gps
  case simulated
  case none
}

struct SimulatedGPSFix: Equatable, Sendable {
  let coordinate: CLLocationCoordinate2D
  let speedMps: Double
  let courseDeg: Double
  let horizontalAccuracyM: Double
  let timestamp: Date
  let progressFraction: Double

  static func == (lhs: SimulatedGPSFix, rhs: SimulatedGPSFix) -> Bool {
    lhs.coordinate.latitude == rhs.coordinate.latitude
      && lhs.coordinate.longitude == rhs.coordinate.longitude
      && lhs.speedMps == rhs.speedMps
      && lhs.courseDeg == rhs.courseDeg
      && lhs.horizontalAccuracyM == rhs.horizontalAccuracyM
      && lhs.timestamp == rhs.timestamp
      && lhs.progressFraction == rhs.progressFraction
  }
}

struct NavigationPresetRoute: Identifiable, Equatable, Sendable {
  let id: String
  let name: String
  let subtitle: String
  let origin: RouteLatLng
  let destination: RouteLatLng
  let defaultOptions: NavigationOptions

  static let mumbaiPresets: [NavigationPresetRoute] = [
    NavigationPresetRoute(
      id: "bandra_marine_drive",
      name: "Bandra → Marine Drive",
      subtitle: "South Mumbai coastal run (2-wheeler)",
      origin: RouteLatLng(latitude: 19.0596, longitude: 72.8295),
      destination: RouteLatLng(latitude: 18.9438, longitude: 72.8235),
      defaultOptions: NavigationOptions(avoidTolls: true, avoidHighways: false, avoidTunnels: false, highQualityPolyline: false)
    ),
    NavigationPresetRoute(
      id: "powai_lonavala",
      name: "Powai → Lonavala",
      subtitle: "Old highway ghat ride (avoid tolls/expressway)",
      origin: RouteLatLng(latitude: 19.1176, longitude: 72.9060),
      destination: RouteLatLng(latitude: 18.7557, longitude: 73.4091),
      defaultOptions: NavigationOptions(avoidTolls: true, avoidHighways: true, avoidTunnels: false, highQualityPolyline: true)
    ),
    NavigationPresetRoute(
      id: "thane_alibaug",
      name: "Thane → Alibaug",
      subtitle: "Weekend coastal loop test",
      origin: RouteLatLng(latitude: 19.2183, longitude: 72.9781),
      destination: RouteLatLng(latitude: 18.6414, longitude: 72.8722),
      defaultOptions: NavigationOptions(avoidTolls: false, avoidHighways: false, avoidTunnels: false, highQualityPolyline: true)
    ),
  ]
}
