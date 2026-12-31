import Foundation

struct FuelTankState: Codable, Equatable, Sendable {
  var capacityL: Double
  var remainingL: Double
  var reserveL: Double
  var lastRefillAtMs: Int64

  static func makeDefault(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> FuelTankState {
    FuelTankState(capacityL: 15.0, remainingL: 15.0, reserveL: 2.0, lastRefillAtMs: nowMs)
  }
}

struct SavedAdapterInfo: Codable, Equatable, Sendable {
  let deviceId: String
  let name: String?
  let endpoints: OBD2UartEndpoints
}

struct PersistedAppState: Codable, Equatable, Sendable {
  var fuelTank: FuelTankState
  var lastAdapter: SavedAdapterInfo?
}

struct RideSummary: Codable, Identifiable, Equatable, Sendable {
  let id: String
  var fileName: String
  var filePath: String
  let startedAtMs: Int64
  var endedAtMs: Int64?
  var rowCount: Int
  var errorCount: Int
  var estFuelUsedL: Double
  var distanceEstKm: Double
  var maxRpm: Double
  var maxSpeedKmh: Double
  var maxOilTempC: Double?
  var milOn: Bool?
  var dtcCount: Int?
  var milDistanceKm: Double?
  /// Optional unified event log sidecar (`ride_*.jsonl`). Nil for legacy CSV-only rides.
  var eventLogFileName: String?
  var eventLogFilePath: String?
  /// All CSV segment filenames linked to this ride (e.g. `ride_x.csv`, `ride_x_2.csv`).
  var csvSegments: [String]?

  var hasCSV: Bool {
    !fileName.isEmpty && fileName.lowercased().hasSuffix(".csv")
  }

  var hasEventLog: Bool {
    guard let eventLogFileName else { return false }
    return !eventLogFileName.isEmpty
  }

  var allCsvFileNames: [String] {
    var seen = Set<String>()
    var out: [String] = []
    if hasCSV && seen.insert(fileName).inserted {
      out.append(fileName)
    }
    for name in csvSegments ?? [] where !name.isEmpty && seen.insert(name).inserted {
      out.append(name)
    }
    return out
  }

  var displayName: String {
    if hasCSV { return fileName }
    if let eventLogFileName, !eventLogFileName.isEmpty { return eventLogFileName }
    return id
  }

  var avgKmpl: Double? {
    guard estFuelUsedL > 0.005 else { return nil }
    return (distanceEstKm / estFuelUsedL * 10).rounded() / 10
  }

  init(
    id: String,
    fileName: String = "",
    filePath: String = "",
    startedAtMs: Int64,
    endedAtMs: Int64? = nil,
    rowCount: Int = 0,
    errorCount: Int = 0,
    estFuelUsedL: Double = 0,
    distanceEstKm: Double = 0,
    maxRpm: Double = 0,
    maxSpeedKmh: Double = 0,
    maxOilTempC: Double? = nil,
    milOn: Bool? = nil,
    dtcCount: Int? = nil,
    milDistanceKm: Double? = nil,
    eventLogFileName: String? = nil,
    eventLogFilePath: String? = nil,
    csvSegments: [String]? = nil
  ) {
    self.id = id
    self.fileName = fileName
    self.filePath = filePath
    self.startedAtMs = startedAtMs
    self.endedAtMs = endedAtMs
    self.rowCount = rowCount
    self.errorCount = errorCount
    self.estFuelUsedL = estFuelUsedL
    self.distanceEstKm = distanceEstKm
    self.maxRpm = maxRpm
    self.maxSpeedKmh = maxSpeedKmh
    self.maxOilTempC = maxOilTempC
    self.milOn = milOn
    self.dtcCount = dtcCount
    self.milDistanceKm = milDistanceKm
    self.eventLogFileName = eventLogFileName
    self.eventLogFilePath = eventLogFilePath
    self.csvSegments = csvSegments
  }

  init?(dictionary dict: [String: Any]) {
    guard let id = dict["id"] as? String,
          let fileName = dict["fileName"] as? String,
          let filePath = dict["filePath"] as? String,
          let startedAtMs = (dict["startedAtMs"] as? NSNumber)?.int64Value
    else { return nil }
    self.id = id
    self.fileName = fileName
    self.filePath = filePath
    self.startedAtMs = startedAtMs
    self.endedAtMs = (dict["endedAtMs"] as? NSNumber)?.int64Value
    self.rowCount = (dict["rowCount"] as? NSNumber)?.intValue ?? 0
    self.errorCount = (dict["errorCount"] as? NSNumber)?.intValue ?? 0
    self.estFuelUsedL = (dict["estFuelUsedL"] as? NSNumber)?.doubleValue ?? 0
    self.distanceEstKm = (dict["distanceEstKm"] as? NSNumber)?.doubleValue ?? 0
    self.maxRpm = (dict["maxRpm"] as? NSNumber)?.doubleValue ?? 0
    self.maxSpeedKmh = (dict["maxSpeedKmh"] as? NSNumber)?.doubleValue ?? 0
    self.maxOilTempC = (dict["maxOilTempC"] as? NSNumber)?.doubleValue
    self.milOn = (dict["milOn"] as? NSNumber)?.boolValue
    self.dtcCount = (dict["dtcCount"] as? NSNumber)?.intValue
    self.milDistanceKm = (dict["milDistanceKm"] as? NSNumber)?.doubleValue
    self.eventLogFileName = dict["eventLogFileName"] as? String
    self.eventLogFilePath = dict["eventLogFilePath"] as? String
    self.csvSegments = dict["csvSegments"] as? [String]
  }

  /// Merges incoming CSV/logger metadata without wiping an attached `.jsonl` log or prior CSV segments.
  mutating func merge(with incoming: RideSummary) {
    if !fileName.isEmpty {
      var segs = allCsvFileNames
      for seg in incoming.allCsvFileNames where !segs.contains(seg) {
        segs.append(seg)
      }
      csvSegments = segs.isEmpty ? nil : segs
    } else if incoming.hasCSV {
      fileName = incoming.fileName
      filePath = incoming.filePath
      csvSegments = incoming.allCsvFileNames.isEmpty ? nil : incoming.allCsvFileNames
    }
    if eventLogFileName == nil, let name = incoming.eventLogFileName {
      eventLogFileName = name
      eventLogFilePath = incoming.eventLogFilePath
    }
    if let end = incoming.endedAtMs {
      endedAtMs = max(endedAtMs ?? end, end)
    }
    rowCount = max(rowCount, incoming.rowCount)
    errorCount = max(errorCount, incoming.errorCount)
    estFuelUsedL = max(estFuelUsedL, incoming.estFuelUsedL)
    distanceEstKm = max(distanceEstKm, incoming.distanceEstKm)
    maxRpm = max(maxRpm, incoming.maxRpm)
    maxSpeedKmh = max(maxSpeedKmh, incoming.maxSpeedKmh)
    if let oil = incoming.maxOilTempC {
      maxOilTempC = max(maxOilTempC ?? oil, oil)
    }
    if milOn == nil { milOn = incoming.milOn }
    if dtcCount == nil { dtcCount = incoming.dtcCount }
    if milDistanceKm == nil { milDistanceKm = incoming.milDistanceKm }
  }
}

struct PidMetricSnapshot: Identifiable, Equatable, Sendable {
  var id: Int { pidNumber }
  let pidNumber: Int
  let name: String
  let unit: String
  var numericValue: Double?
  var formatted: String
  var lastTimestampMs: Int64?
  var lastError: String?
}

struct TelemetrySample: Equatable, Sendable {
  let timestampMs: Int64
  let rpm: Double?
  let speedKmh: Double?
  let mapKpa: Double?
  let throttlePct: Double?
  let stftB1Pct: Double?
  let iatC: Double?
  let oilTempC: Double?
  let fuelRateLh: Double?
  let kmpl: Double?
  let ridingState: OBDRidingState
}

struct WindowStats: Equatable, Sendable {
  let windowSeconds: Int
  let sampleCount: Int
  let avgRpm: Int?
  let maxRpm: Int?
  let avgSpeedKmh: Double?
  let maxSpeedKmh: Int?
  let avgMapKpa: Double?
  let avgFuelLh: Double?
  let avgKmpl: Double?
  let avgStftPct: Double?
  let maxOilTempC: Double?
  let latestOilTempC: Double?
  let latestIatC: Double?
  let stateBreakdownPct: [OBDRidingState: Int]
}

struct LiveContextSnapshot: Equatable, Sendable {
  let connected: Bool
  let riding: Bool
  let fuelModel: OBDFuelModelMode
  let latest: TelemetrySample?
  let remainingFuelL: Double
  let tankCapacityL: Double
  let estRangeKm: Int?
  let rideDistanceKm: Double
  let rideFuelUsedL: Double
  let rideDurationSec: Double
  let rideAvgKmpl: Double?
  let rideAvgRpm: Double?
  let rideMaxSpeedKmh: Double?
  let rideAvgSpeedKmh: Double?
  let milOn: Bool?
  let dtcCount: Int?
  let milDistanceKm: Double?
  let sweepHz: Double

  init(
    connected: Bool,
    riding: Bool,
    fuelModel: OBDFuelModelMode,
    latest: TelemetrySample?,
    remainingFuelL: Double,
    tankCapacityL: Double,
    estRangeKm: Int?,
    rideDistanceKm: Double,
    rideFuelUsedL: Double,
    rideDurationSec: Double,
    rideAvgKmpl: Double?,
    rideAvgRpm: Double?,
    rideMaxSpeedKmh: Double? = nil,
    rideAvgSpeedKmh: Double? = nil,
    milOn: Bool?,
    dtcCount: Int?,
    milDistanceKm: Double?,
    sweepHz: Double
  ) {
    self.connected = connected
    self.riding = riding
    self.fuelModel = fuelModel
    self.latest = latest
    self.remainingFuelL = remainingFuelL
    self.tankCapacityL = tankCapacityL
    self.estRangeKm = estRangeKm
    self.rideDistanceKm = rideDistanceKm
    self.rideFuelUsedL = rideFuelUsedL
    self.rideDurationSec = rideDurationSec
    self.rideAvgKmpl = rideAvgKmpl
    self.rideAvgRpm = rideAvgRpm
    self.rideMaxSpeedKmh = rideMaxSpeedKmh
    self.rideAvgSpeedKmh = rideAvgSpeedKmh
    self.milOn = milOn
    self.dtcCount = dtcCount
    self.milDistanceKm = milDistanceKm
    self.sweepHz = sweepHz
  }

  static func estimateConservativeRangeKm(
    remainingL: Double,
    avgKmpl: Double?,
    reserveL: Double,
    safetyFactor: Double = 0.85
  ) -> Int? {
    guard let avgKmpl, avgKmpl > 0 else { return nil }
    let usableL = max(0, remainingL - reserveL)
    return Int((usableL * avgKmpl * safetyFactor).rounded())
  }
}

// MARK: - Trip Stats & Pure Cluster Math (macOS-testable)

struct TripStatsDisplay: Equatable, Sendable {
  let distanceKm: Double
  let fuelUsedL: Double
  let avgKmpl: Double?
  let avgSpeedKmh: Int?
  let avgRpm: Int?

  static let zero = TripStatsDisplay(
    distanceKm: 0,
    fuelUsedL: 0,
    avgKmpl: nil,
    avgSpeedKmh: nil,
    avgRpm: nil
  )
}

/// Lightweight additive trip counters separate from CSV ride logging.
struct TripStatsAccumulator: Equatable, Sendable {
  private(set) var distanceKm: Double = 0
  private(set) var fuelUsedL: Double = 0
  private(set) var durationMs: Int64 = 0
  private(set) var rpmSum: Double = 0
  private(set) var rpmCount: Int = 0

  mutating func record(
    deltaMs: Int64,
    distanceKm distDelta: Double,
    fuelUsedL fuelDelta: Double,
    rpm: Double?
  ) {
    guard deltaMs > 0, deltaMs <= OBDFuelEstimator.maxIntegrationDtMs else { return }
    distanceKm += max(0, distDelta)
    fuelUsedL += max(0, fuelDelta)
    durationMs += deltaMs
    if let rpm {
      rpmSum += rpm
      rpmCount += 1
    }
  }

  mutating func reset() {
    self = TripStatsAccumulator()
  }

  var display: TripStatsDisplay {
    let avgKmpl: Double? = (fuelUsedL > 0.005 && distanceKm > 0.01)
      ? ((distanceKm / fuelUsedL) * 10.0).rounded() / 10.0
      : nil
    let avgSpeedKmh: Int?
    if durationMs >= 2_000 {
      let durationHours = Double(durationMs) / 3_600_000.0
      avgSpeedKmh = Int((distanceKm / durationHours).rounded())
    } else {
      avgSpeedKmh = nil
    }
    let avgRpm: Int? = rpmCount > 0 ? Int((rpmSum / Double(rpmCount)).rounded()) : nil
    return TripStatsDisplay(
      distanceKm: distanceKm,
      fuelUsedL: fuelUsedL,
      avgKmpl: avgKmpl,
      avgSpeedKmh: avgSpeedKmh,
      avgRpm: avgRpm
    )
  }
}

enum ConsoleFuelRiskLevel: Equatable, Sendable {
  case none
  case ok
  case warning
  case critical
}

struct ConsoleSpeedReading: Equatable, Sendable {
  let valueText: String
  let sourceTag: String?
}

enum ConsoleClusterMath {
  static let rpmBarCount = 24
  static let rpmMax = 6500.0
  static let rpmRedline = 6000.0
  static let oilColdThresholdC = 60.0
  static let oilHotThresholdC = 115.0

  static func litRpmBars(for rpm: Double?) -> Int {
    guard let rpm, rpm > 0 else { return 0 }
    return min(rpmBarCount, Int(ceil((rpm / rpmMax) * Double(rpmBarCount))))
  }

  static func oilStatus(for oilTempC: Double?) -> String {
    guard let oilTempC else { return "Oil" }
    if oilTempC < oilColdThresholdC { return "Oil, cold" }
    if oilTempC > oilHotThresholdC { return "Oil, hot" }
    return "Oil, ok"
  }

  static func isOilHot(_ oilTempC: Double?) -> Bool {
    guard let oilTempC else { return false }
    return oilTempC > oilHotThresholdC
  }

  static func fuelRiskLevel(
    estRangeKm: Int?,
    remainingDistanceM: Double,
    isNavigating: Bool
  ) -> ConsoleFuelRiskLevel {
    guard isNavigating, let estRangeKm, remainingDistanceM > 0 else { return .none }
    let remKm = remainingDistanceM / 1000.0
    if Double(estRangeKm) < remKm {
      return .critical
    }
    if Double(estRangeKm) < remKm * 1.15 {
      return .warning
    }
    return .ok
  }

  static func resolveSpeed(
    ecuConnected: Bool,
    ecuSpeedKmh: Double?,
    isNavigating: Bool,
    navSpeedKmh: Double,
    navSpeedSource: SpeedSource
  ) -> ConsoleSpeedReading {
    if ecuConnected, let ecuSpeedKmh {
      return ConsoleSpeedReading(valueText: "\(Int(ecuSpeedKmh.rounded()))", sourceTag: "ECU")
    }
    if isNavigating, navSpeedSource != .none {
      let tag: String
      switch navSpeedSource {
      case .ecu: tag = "ECU"
      case .gps: tag = "GPS"
      case .simulated: tag = "SIM"
      case .none: tag = ""
      }
      return ConsoleSpeedReading(
        valueText: "\(Int(navSpeedKmh.rounded()))",
        sourceTag: tag.isEmpty ? nil : tag
      )
    }
    return ConsoleSpeedReading(valueText: "--", sourceTag: nil)
  }

  static func formatDurationMinutes(_ minutes: Int) -> String {
    let clamped = max(0, minutes)
    if clamped >= 60 {
      return "\(clamped / 60)h \(clamped % 60)m"
    }
    return "\(clamped)m"
  }

  static func formatDistanceMeters(_ meters: Double) -> String {
    let clamped = max(0, meters)
    if clamped >= 1000 {
      return String(format: "%.1f km", clamped / 1000.0)
    }
    return "\(Int(clamped.rounded())) m"
  }
}

enum ConsoleNavManeuverIcon {
  static func symbolName(for maneuverLabel: String) -> String {
    let lower = maneuverLabel.lowercased()
    if lower.contains("u-turn") || lower.contains("uturn") {
      return lower.contains("right") ? "arrow.uturn.right" : "arrow.uturn.left"
    }
    if lower.contains("roundabout") {
      return "arrow.triangle.2.circlepath"
    }
    if lower.contains("merge") {
      return "arrow.triangle.merge"
    }
    if lower.contains("fork") || lower.contains("ramp") || lower.contains("slight") {
      return lower.contains("right") ? "arrow.up.right" : "arrow.up.left"
    }
    if lower.contains("sharp") || lower.contains("turn") {
      return lower.contains("right") ? "arrow.turn.up.right" : "arrow.turn.up.left"
    }
    if lower.contains("left") {
      return "arrow.turn.up.left"
    }
    if lower.contains("right") {
      return "arrow.turn.up.right"
    }
    return "arrow.up"
  }
}
