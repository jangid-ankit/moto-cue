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

struct SavedDestination: Codable, Equatable, Sendable {
  var name: String
  var address: String?
  var latitude: Double
  var longitude: Double
  var placeId: String?
}

struct PersistedAppState: Codable, Equatable, Sendable {
  var fuelTank: FuelTankState
  var lastAdapter: SavedAdapterInfo?
  var activeBikeProfileId: String?
  var customBikeProfiles: [BikeProfile]?
  var homeDestination: SavedDestination?
}

// MARK: - Per-Bike Operating Ranges & Profile Model (macOS-testable)

enum BikeCoolingType: String, Codable, Equatable, Sendable {
  case airCooled = "air-cooled"
  case oilCooled = "oil-cooled"
  case liquidCooled = "liquid-cooled"
}

enum OperatingZone: String, Codable, Equatable, Sendable {
  case criticalLow
  case warningLow
  case cold
  case suboptimalLow
  case optimal
  case normal
  case warningHigh
  case criticalHigh

  var isConcern: Bool {
    switch self {
    case .criticalLow, .warningLow, .warningHigh, .criticalHigh: return true
    case .cold, .suboptimalLow, .optimal, .normal: return false
    }
  }

  var isNotable: Bool {
    self != .optimal && self != .normal
  }

  var defaultLabel: String {
    switch self {
    case .criticalLow: return "critical low"
    case .warningLow: return "warning low"
    case .cold: return "cold"
    case .suboptimalLow: return "warming"
    case .optimal: return "optimal"
    case .normal: return "normal"
    case .warningHigh: return "warning high"
    case .criticalHigh: return "critical high"
    }
  }
}

/// Ordered threshold band supporting monotonic high-risk (oil temp, RPM, TPS, IAT),
/// higher-is-better (fuel economy), and centered (STFT) parameters.
struct NumericThresholdBand: Codable, Equatable, Sendable {
  var criticalLowBelow: Double?
  var warningLowBelow: Double?
  var coldBelow: Double?
  var optimalMin: Double?
  var optimalMax: Double?
  var normalMax: Double?
  var warningMax: Double?
  var unit: String
  var suboptimalLowLabel: String?
  var optimalLabel: String?
  var warningHighLabel: String?
  var criticalHighLabel: String?
  var guidance: [String: String]

  init(
    criticalLowBelow: Double? = nil,
    warningLowBelow: Double? = nil,
    coldBelow: Double? = nil,
    optimalMin: Double? = nil,
    optimalMax: Double? = nil,
    normalMax: Double? = nil,
    warningMax: Double? = nil,
    unit: String,
    suboptimalLowLabel: String? = nil,
    optimalLabel: String? = nil,
    warningHighLabel: String? = nil,
    criticalHighLabel: String? = nil,
    guidance: [OperatingZone: String] = [:]
  ) {
    self.criticalLowBelow = criticalLowBelow
    self.warningLowBelow = warningLowBelow
    self.coldBelow = coldBelow
    self.optimalMin = optimalMin
    self.optimalMax = optimalMax
    self.normalMax = normalMax
    self.warningMax = warningMax
    self.unit = unit
    self.suboptimalLowLabel = suboptimalLowLabel
    self.optimalLabel = optimalLabel
    self.warningHighLabel = warningHighLabel
    self.criticalHighLabel = criticalHighLabel
    self.guidance = Dictionary(uniqueKeysWithValues: guidance.map { ($0.key.rawValue, $0.value) })
  }

  func advice(for zone: OperatingZone) -> String? {
    guidance[zone.rawValue]
  }

  func label(for zone: OperatingZone) -> String {
    switch zone {
    case .suboptimalLow: return suboptimalLowLabel ?? zone.defaultLabel
    case .optimal: return optimalLabel ?? zone.defaultLabel
    case .warningHigh: return warningHighLabel ?? zone.defaultLabel
    case .criticalHigh: return criticalHighLabel ?? zone.defaultLabel
    default: return zone.defaultLabel
    }
  }
}

struct RangeEvaluation: Equatable, Sendable {
  let zone: OperatingZone
  let label: String
  let summary: String
  let advice: String?
}

enum BikeRangeEvaluator {
  static func evaluate(value: Double, band: NumericThresholdBand) -> RangeEvaluation {
    let zone: OperatingZone
    if let criticalLowBelow = band.criticalLowBelow, value < criticalLowBelow {
      zone = .criticalLow
    } else if let warningLowBelow = band.warningLowBelow, value < warningLowBelow {
      zone = .warningLow
    } else if let coldBelow = band.coldBelow, value < coldBelow {
      zone = .cold
    } else if let optimalMin = band.optimalMin, value < optimalMin {
      // If there's a lower warning band and we're above it (e.g. economy 28..<36), treat as normal.
      if band.warningLowBelow != nil || band.criticalLowBelow != nil {
        zone = .normal
      } else {
        zone = .suboptimalLow
      }
    } else if let optimalMin = band.optimalMin {
      if let optimalMax = band.optimalMax {
        if value <= optimalMax {
          zone = .optimal
        } else if let normalMax = band.normalMax, value <= normalMax {
          zone = .normal
        } else if let warningMax = band.warningMax, value <= warningMax {
          zone = .warningHigh
        } else {
          zone = (band.warningMax != nil || band.normalMax != nil) ? .criticalHigh : .normal
        }
      } else {
        // Open-ended optimal upper bound (e.g. fuel economy >= 36 km/L).
        let _ = optimalMin
        zone = .optimal
      }
    } else if let normalMax = band.normalMax, value <= normalMax {
      zone = .normal
    } else if let warningMax = band.warningMax, value <= warningMax {
      zone = .warningHigh
    } else if band.warningMax != nil {
      zone = .criticalHigh
    } else {
      zone = .normal
    }

    let label = band.label(for: zone)
    let advice = band.advice(for: zone)
    var refParts: [String] = []
    if let cold = band.coldBelow {
      refParts.append("cold <\(formatNum(cold))")
    }
    if let optMin = band.optimalMin, let optMax = band.optimalMax {
      refParts.append("optimal \(formatNum(optMin))-\(formatNum(optMax))")
    } else if let optMin = band.optimalMin {
      refParts.append("optimal >=\(formatNum(optMin))")
    }
    if let normMax = band.normalMax {
      refParts.append("normal <=\(formatNum(normMax))")
    }
    if let warnMax = band.warningMax {
      refParts.append("critical >\(formatNum(warnMax))")
    }
    let refText = refParts.isEmpty ? "" : ": " + refParts.joined(separator: ", ") + (band.unit.isEmpty ? "" : " \(band.unit)")
    let valText = band.unit.isEmpty ? formatNum(value) : "\(formatNum(value)) \(band.unit)"
    let adviceText = advice.map { " (\($0))" } ?? ""
    return RangeEvaluation(
      zone: zone,
      label: label,
      summary: "\(valText) [\(label.uppercased())\(refText)]\(adviceText)",
      advice: advice
    )
  }

  static func compactReference(name: String, band: NumericThresholdBand) -> String {
    var parts: [String] = []
    if let critLow = band.criticalLowBelow {
      parts.append("critical <\(formatNum(critLow))")
    }
    if let warnLow = band.warningLowBelow {
      parts.append("low <\(formatNum(warnLow))")
    }
    if let cold = band.coldBelow {
      parts.append("cold <\(formatNum(cold))")
    }
    if let optMin = band.optimalMin, let optMax = band.optimalMax {
      let optName = band.optimalLabel ?? "optimal"
      parts.append("\(optName) \(formatNum(optMin))-\(formatNum(optMax))")
    } else if let optMin = band.optimalMin {
      parts.append("optimal >=\(formatNum(optMin))")
    }
    if let normMax = band.normalMax {
      parts.append("normal <=\(formatNum(normMax))")
    }
    if let warnMax = band.warningMax {
      if let normMax = band.normalMax {
        let warnStart = normMax == normMax.rounded() ? normMax + 1 : normMax
        parts.append("warning \(formatNum(warnStart))-\(formatNum(warnMax))")
      } else {
        parts.append("warning <=\(formatNum(warnMax))")
      }
      parts.append("critical >\(formatNum(warnMax))")
    }
    let unitSuffix = band.unit.isEmpty ? "" : " \(band.unit)"
    return "\(name) \(parts.joined(separator: ", "))\(unitSuffix)"
  }

  private static func formatNum(_ v: Double) -> String {
    v.rounded() == v ? String(format: "%.0f", v) : String(format: "%.1f", v)
  }
}

struct BikeFuelModelParams: Codable, Equatable, Sendable {
  var displacementL: Double
  var volumetricEfficiency: Double
  var afr: Double
  var fuelDensityGPerL: Double
  var defaultIatC: Double
  var olsInterceptLh: Double
  var olsRpmMapPsiSlope: Double
  var fallbackKmpl: Double
}

struct BikeOperatingRanges: Codable, Equatable, Sendable {
  var oilTempC: NumericThresholdBand
  var rpm: NumericThresholdBand
  var avgThrottlePct: NumericThresholdBand
  var rideAvgKmpl: NumericThresholdBand
  var stftPct: NumericThresholdBand
  var iatC: NumericThresholdBand
  var rpmGaugeMax: Double
  var rpmRedline: Double
}

struct BikeProfile: Codable, Equatable, Identifiable, Sendable {
  var id: String
  var name: String
  var coolingType: BikeCoolingType
  var cylinders: Int
  var hasCoolantSensor: Bool
  var tankCapacityL: Double
  var reserveL: Double
  var fuelModel: BikeFuelModelParams
  var ranges: BikeOperatingRanges

  static let cb350rs = BikeProfile(
    id: "honda-cb350rs",
    name: "Honda CB350RS",
    coolingType: .airCooled,
    cylinders: 1,
    hasCoolantSensor: false,
    tankCapacityL: 15.0,
    reserveL: 2.0,
    fuelModel: BikeFuelModelParams(
      displacementL: 0.34836,
      volumetricEfficiency: 0.8,
      afr: 14.7,
      fuelDensityGPerL: 745.0,
      defaultIatC: 30.0,
      olsInterceptLh: 0.009,
      olsRpmMapPsiSlope: 0.00006722,
      fallbackKmpl: 35.0
    ),
    ranges: BikeOperatingRanges(
      oilTempC: NumericThresholdBand(
        coldBelow: 65,
        optimalMin: 80,
        optimalMax: 100,
        normalMax: 109,
        warningMax: 119,
        unit: "C",
        suboptimalLowLabel: "warming",
        guidance: [
          .cold: "warm up gently, avoid high revs",
          .suboptimalLow: "still warming up, ride smoothly",
          .warningHigh: "ease off revs and keep steady airflow",
          .criticalHigh: "slow down or pull over briefly to cool down",
        ]
      ),
      rpm: NumericThresholdBand(
        optimalMin: 1200,
        optimalMax: 2500,
        normalMax: 5499,
        warningMax: 5999,
        unit: "RPM",
        suboptimalLowLabel: "below eco",
        optimalLabel: "eco",
        warningHighLabel: "high",
        criticalHighLabel: "redline",
        guidance: [
          .warningHigh: "near redline, consider upshifting",
          .criticalHigh: "at or above redline, shift up",
        ]
      ),
      avgThrottlePct: NumericThresholdBand(
        optimalMin: 0,
        optimalMax: 30,
        normalMax: 50,
        warningMax: 70,
        unit: "%",
        optimalLabel: "eco",
        warningHighLabel: "spirited",
        criticalHighLabel: "heavy"
      ),
      rideAvgKmpl: NumericThresholdBand(
        criticalLowBelow: 22,
        warningLowBelow: 28,
        optimalMin: 36,
        unit: "km/L",
        guidance: [
          .criticalLow: "well below usual CB350RS economy",
          .warningLow: "lower than typical city/highway economy",
        ]
      ),
      stftPct: NumericThresholdBand(
        criticalLowBelow: -20,
        warningLowBelow: -10,
        optimalMin: -5,
        optimalMax: 5,
        normalMax: 10,
        warningMax: 20,
        unit: "%",
        guidance: [
          .warningLow: "running noticeably rich",
          .criticalLow: "strongly rich trim, inspect air/fuel",
          .warningHigh: "running noticeably lean",
          .criticalHigh: "strongly lean trim, check for intake leak",
        ]
      ),
      iatC: NumericThresholdBand(
        optimalMin: 15,
        optimalMax: 38,
        normalMax: 50,
        warningMax: 60,
        unit: "C",
        warningHighLabel: "warm/heat-soak",
        criticalHighLabel: "very hot"
      ),
      rpmGaugeMax: 6500.0,
      rpmRedline: 6000.0
    )
  )

  static let builtInProfiles: [BikeProfile] = [.cb350rs]

  var oilWarningStartC: Double {
    guard let normMax = ranges.oilTempC.normalMax else { return 110.0 }
    return normMax == normMax.rounded() ? normMax + 1.0 : normMax
  }

  var rpmWarningStart: Double {
    guard let normMax = ranges.rpm.normalMax else { return 5500.0 }
    return normMax == normMax.rounded() ? normMax + 1.0 : normMax
  }

  var promptSummaryLine: String {
    let engineDesc = cylinders == 1 ? "\(coolingType.rawValue) single" : "\(coolingType.rawValue) \(cylinders)-cyl"
    let coolantNote = hasCoolantSensor ? "has coolant sensor" : "no liquid coolant sensor"
    return "BIKE PROFILE: \(name), \(engineDesc) (\(coolantNote)), \(Int(tankCapacityL.rounded())) L tank (\(Int(reserveL.rounded())) L reserve)."
  }

  func rangesReferenceLine(
    includeOil: Bool = true,
    includeRpm: Bool = true,
    includeThrottle: Bool = false,
    includeEconomy: Bool = false,
    includeStft: Bool = false,
    includeIat: Bool = false
  ) -> String {
    var parts: [String] = []
    if includeOil { parts.append(BikeRangeEvaluator.compactReference(name: "oil", band: ranges.oilTempC)) }
    if includeRpm { parts.append(BikeRangeEvaluator.compactReference(name: "RPM", band: ranges.rpm)) }
    if includeThrottle { parts.append(BikeRangeEvaluator.compactReference(name: "avg throttle", band: ranges.avgThrottlePct)) }
    if includeEconomy { parts.append(BikeRangeEvaluator.compactReference(name: "economy", band: ranges.rideAvgKmpl)) }
    if includeStft { parts.append(BikeRangeEvaluator.compactReference(name: "STFT", band: ranges.stftPct)) }
    if includeIat { parts.append(BikeRangeEvaluator.compactReference(name: "IAT", band: ranges.iatC)) }
    return "RANGES REFERENCE: " + parts.joined(separator: "; ") + "."
  }
}

/// Pure catalog helpers for managing built-in presets, overrides, and custom bike profiles.
enum BikeProfileCatalog {
  static func allProfiles(custom: [BikeProfile]) -> [BikeProfile] {
    var result: [BikeProfile] = []
    var overrideById: [String: BikeProfile] = [:]
    for profile in custom {
      overrideById[profile.id] = profile
    }
    var seen = Set<String>()
    for builtIn in BikeProfile.builtInProfiles {
      result.append(overrideById[builtIn.id] ?? builtIn)
      seen.insert(builtIn.id)
    }
    for profile in custom where !seen.contains(profile.id) {
      result.append(profile)
      seen.insert(profile.id)
    }
    return result
  }

  static func resolveActive(id: String?, custom: [BikeProfile]) -> BikeProfile {
    let all = allProfiles(custom: custom)
    if let id, let match = all.first(where: { $0.id == id }) {
      return match
    }
    return all.first ?? .cb350rs
  }

  static func builtInDefault(for id: String) -> BikeProfile? {
    BikeProfile.builtInProfiles.first(where: { $0.id == id })
  }

  static func isBuiltIn(_ id: String) -> Bool {
    builtInDefault(for: id) != nil
  }

  static func isCustomizedBuiltIn(_ id: String, custom: [BikeProfile]) -> Bool {
    guard let base = builtInDefault(for: id),
          let override = custom.first(where: { $0.id == id })
    else { return false }
    return override != base
  }

  static func upsert(_ profile: BikeProfile, in custom: [BikeProfile]) -> [BikeProfile] {
    let clean = sanitized(profile)
    var updated = custom
    // If the user edited a built-in profile back to factory values, drop the override entry.
    if let base = builtInDefault(for: clean.id), clean == base {
      updated.removeAll { $0.id == clean.id }
      return updated
    }
    if let idx = updated.firstIndex(where: { $0.id == clean.id }) {
      updated[idx] = clean
    } else {
      updated.append(clean)
    }
    return updated
  }

  static func deleteOrReset(id: String, from custom: [BikeProfile]) -> [BikeProfile] {
    var updated = custom
    updated.removeAll { $0.id == id }
    return updated
  }

  static func makeDuplicate(of profile: BikeProfile, existingIds: Set<String>) -> BikeProfile {
    var copy = profile
    var suffix = 2
    let baseSlug = profile.name
      .lowercased()
      .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
      .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    var candidateId = "\(baseSlug.isEmpty ? "bike" : baseSlug)-custom"
    while existingIds.contains(candidateId) {
      candidateId = "\(baseSlug.isEmpty ? "bike" : baseSlug)-custom-\(suffix)"
      suffix += 1
    }
    copy.id = candidateId
    copy.name = "\(profile.name) Custom"
    return copy
  }

  static func sanitized(_ input: BikeProfile) -> BikeProfile {
    var p = input
    p.name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
    if p.name.isEmpty { p.name = "My Motorcycle" }
    p.cylinders = max(1, min(6, p.cylinders))
    p.tankCapacityL = max(1.0, min(60.0, p.tankCapacityL))
    p.reserveL = max(0.0, min(p.tankCapacityL, p.reserveL))
    p.fuelModel.fallbackKmpl = max(5.0, min(120.0, p.fuelModel.fallbackKmpl))

    // Ensure oil temperature bands stay strictly monotonic.
    if let cold = p.ranges.oilTempC.coldBelow, let optMin = p.ranges.oilTempC.optimalMin, optMin < cold {
      p.ranges.oilTempC.optimalMin = cold
    }
    if let optMin = p.ranges.oilTempC.optimalMin, let optMax = p.ranges.oilTempC.optimalMax, optMax < optMin {
      p.ranges.oilTempC.optimalMax = optMin
    }
    if let optMax = p.ranges.oilTempC.optimalMax, let normMax = p.ranges.oilTempC.normalMax, normMax < optMax {
      p.ranges.oilTempC.normalMax = optMax
    }
    if let normMax = p.ranges.oilTempC.normalMax, let warnMax = p.ranges.oilTempC.warningMax, warnMax < normMax {
      p.ranges.oilTempC.warningMax = normMax
    }

    // Ensure RPM bands and cluster redline/gauge stay aligned.
    if let optMin = p.ranges.rpm.optimalMin, let optMax = p.ranges.rpm.optimalMax, optMax < optMin {
      p.ranges.rpm.optimalMax = optMin
    }
    if let optMax = p.ranges.rpm.optimalMax, let normMax = p.ranges.rpm.normalMax, normMax < optMax {
      p.ranges.rpm.normalMax = optMax
    }
    if let normMax = p.ranges.rpm.normalMax, let warnMax = p.ranges.rpm.warningMax, warnMax < normMax {
      p.ranges.rpm.warningMax = normMax
    }
    if let warnMax = p.ranges.rpm.warningMax {
      p.ranges.rpmRedline = max(warnMax + 1.0, p.ranges.rpmRedline)
    }
    p.ranges.rpmGaugeMax = max(p.ranges.rpmRedline + 250.0, p.ranges.rpmGaugeMax)

    // Ensure fuel economy bands (higher is better) stay ordered.
    if let crit = p.ranges.rideAvgKmpl.criticalLowBelow, let warn = p.ranges.rideAvgKmpl.warningLowBelow, warn < crit {
      p.ranges.rideAvgKmpl.warningLowBelow = crit
    }
    if let warn = p.ranges.rideAvgKmpl.warningLowBelow, let opt = p.ranges.rideAvgKmpl.optimalMin, opt < warn {
      p.ranges.rideAvgKmpl.optimalMin = warn
    }

    // Ensure throttle bands stay ordered (0..100%).
    if let optMax = p.ranges.avgThrottlePct.optimalMax {
      p.ranges.avgThrottlePct.optimalMax = max(0, min(100, optMax))
    }
    if let optMax = p.ranges.avgThrottlePct.optimalMax, let normMax = p.ranges.avgThrottlePct.normalMax, normMax < optMax {
      p.ranges.avgThrottlePct.normalMax = optMax
    }
    if let normMax = p.ranges.avgThrottlePct.normalMax, let warnMax = p.ranges.avgThrottlePct.warningMax, warnMax < normMax {
      p.ranges.avgThrottlePct.warningMax = warnMax
    }
    return p
  }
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
  let movingAvgSpeedKmh: Double?
  let maxSpeedKmh: Int?
  let avgThrottlePct: Double?
  let maxThrottlePct: Double?
  let avgMapKpa: Double?
  let avgFuelLh: Double?
  let avgKmpl: Double?
  let avgStftPct: Double?
  let maxOilTempC: Double?
  let latestOilTempC: Double?
  let latestIatC: Double?
  let stateBreakdownPct: [OBDRidingState: Int]

  init(
    windowSeconds: Int,
    sampleCount: Int,
    avgRpm: Int?,
    maxRpm: Int?,
    avgSpeedKmh: Double?,
    movingAvgSpeedKmh: Double? = nil,
    maxSpeedKmh: Int?,
    avgThrottlePct: Double? = nil,
    maxThrottlePct: Double? = nil,
    avgMapKpa: Double?,
    avgFuelLh: Double?,
    avgKmpl: Double?,
    avgStftPct: Double?,
    maxOilTempC: Double?,
    latestOilTempC: Double?,
    latestIatC: Double?,
    stateBreakdownPct: [OBDRidingState: Int]
  ) {
    self.windowSeconds = windowSeconds
    self.sampleCount = sampleCount
    self.avgRpm = avgRpm
    self.maxRpm = maxRpm
    self.avgSpeedKmh = avgSpeedKmh
    self.movingAvgSpeedKmh = movingAvgSpeedKmh
    self.maxSpeedKmh = maxSpeedKmh
    self.avgThrottlePct = avgThrottlePct
    self.maxThrottlePct = maxThrottlePct
    self.avgMapKpa = avgMapKpa
    self.avgFuelLh = avgFuelLh
    self.avgKmpl = avgKmpl
    self.avgStftPct = avgStftPct
    self.maxOilTempC = maxOilTempC
    self.latestOilTempC = latestOilTempC
    self.latestIatC = latestIatC
    self.stateBreakdownPct = stateBreakdownPct
  }
}

/// Full current-ride aggregates accumulated whenever OBD2 is polling (independent of CSV recording).
struct RideAggregatesSnapshot: Equatable, Sendable {
  let durationSec: Double
  let distanceKm: Double
  let fuelUsedL: Double
  let avgKmpl: Double?
  let avgFuelRateLh: Double?
  let overallAvgSpeedKmh: Double?
  let movingAvgSpeedKmh: Double?
  let maxSpeedKmh: Double?
  let avgRpm: Double?
  let maxRpm: Double?
  let pctRpmNearRedline: Int?
  let avgThrottlePct: Double?
  let maxThrottlePct: Double?
  let pctHighThrottle: Int?
  let avgThrottleDeltaPerSec: Double?
  let avgMapKpa: Double?
  let maxMapKpa: Double?
  let avgStftPct: Double?
  let minOilTempC: Double?
  let maxOilTempC: Double?
  let oilHotDurationSec: Double
  let avgIatC: Double?
  let maxIatC: Double?
  let stateBreakdownPct: [OBDRidingState: Int]
  let sampleCount: Int

  var hasData: Bool { sampleCount > 0 }
}

/// Pure, O(1) current-ride telemetry accumulator decoupled from CSV recording.
struct RideTelemetryAccumulator: Equatable, Sendable {
  static let movingSpeedThresholdKmh = 2.0
  static let highThrottleThresholdPct = 60.0

  private(set) var sampleCount = 0
  private(set) var durationMs: Int64 = 0
  private(set) var movingDurationMs: Int64 = 0
  private(set) var distanceKm: Double = 0
  private(set) var fuelUsedL: Double = 0

  private var speedSum = 0.0
  private var speedCount = 0
  private var movingSpeedSum = 0.0
  private var movingSpeedCount = 0
  private var maxSpeedKmh: Double?

  private var rpmSum = 0.0
  private var rpmCount = 0
  private var maxRpm: Double?
  private var rpmNearRedlineCount = 0

  private var throttleSum = 0.0
  private var throttleCount = 0
  private var maxThrottlePct: Double?
  private var highThrottleCount = 0
  private var lastThrottlePct: Double?
  private var throttleDeltaRateSum = 0.0
  private var throttleDeltaCount = 0

  private var mapSum = 0.0
  private var mapCount = 0
  private var maxMapKpa: Double?

  private var stftSum = 0.0
  private var stftCount = 0

  private var fuelRateSum = 0.0
  private var fuelRateCount = 0

  private var minOilTempC: Double?
  private var maxOilTempC: Double?
  private var oilHotDurationMs: Int64 = 0

  private var iatSum = 0.0
  private var iatCount = 0
  private var maxIatC: Double?

  private var stateCounts: [OBDRidingState: Int] = [:]

  mutating func record(
    sample: TelemetrySample,
    deltaMs: Int64,
    distanceKm distDelta: Double,
    fuelUsedL fuelDelta: Double,
    profile: BikeProfile = .cb350rs
  ) {
    let validDt = deltaMs > 0 && deltaMs <= OBDFuelEstimator.maxIntegrationDtMs
    sampleCount += 1
    stateCounts[sample.ridingState, default: 0] += 1

    if validDt {
      durationMs += deltaMs
      distanceKm += max(0, distDelta)
      fuelUsedL += max(0, fuelDelta)
      if let spd = sample.speedKmh, spd >= Self.movingSpeedThresholdKmh {
        movingDurationMs += deltaMs
      }
      if let oil = sample.oilTempC, oil >= profile.oilWarningStartC {
        oilHotDurationMs += deltaMs
      }
    }

    if let spd = sample.speedKmh {
      speedSum += spd
      speedCount += 1
      maxSpeedKmh = maxSpeedKmh.map { max($0, spd) } ?? spd
      if spd >= Self.movingSpeedThresholdKmh {
        movingSpeedSum += spd
        movingSpeedCount += 1
      }
    }

    if let rpm = sample.rpm {
      rpmSum += rpm
      rpmCount += 1
      maxRpm = maxRpm.map { max($0, rpm) } ?? rpm
      if rpm >= profile.rpmWarningStart {
        rpmNearRedlineCount += 1
      }
    }

    if let tps = sample.throttlePct {
      throttleSum += tps
      throttleCount += 1
      maxThrottlePct = maxThrottlePct.map { max($0, tps) } ?? tps
      if tps > Self.highThrottleThresholdPct {
        highThrottleCount += 1
      }
      if validDt, let prev = lastThrottlePct {
        let dtSec = Double(deltaMs) / 1000.0
        throttleDeltaRateSum += abs(tps - prev) / dtSec
        throttleDeltaCount += 1
      }
      lastThrottlePct = tps
    }

    if let map = sample.mapKpa {
      mapSum += map
      mapCount += 1
      maxMapKpa = maxMapKpa.map { max($0, map) } ?? map
    }

    if let stft = sample.stftB1Pct {
      stftSum += stft
      stftCount += 1
    }

    if let fuelLh = sample.fuelRateLh {
      fuelRateSum += fuelLh
      fuelRateCount += 1
    }

    if let oil = sample.oilTempC {
      minOilTempC = minOilTempC.map { min($0, oil) } ?? oil
      maxOilTempC = maxOilTempC.map { max($0, oil) } ?? oil
    }

    if let iat = sample.iatC {
      iatSum += iat
      iatCount += 1
      maxIatC = maxIatC.map { max($0, iat) } ?? iat
    }
  }

  mutating func reset() {
    self = RideTelemetryAccumulator()
  }

  func snapshot() -> RideAggregatesSnapshot {
    let durationSec = Double(durationMs) / 1000.0
    let avgKmpl: Double? = (fuelUsedL > 0.005 && distanceKm > 0.01)
      ? ((distanceKm / fuelUsedL) * 10.0).rounded() / 10.0
      : nil
    let avgFuelRateLh: Double? = fuelRateCount > 0
      ? ((fuelRateSum / Double(fuelRateCount)) * 100.0).rounded() / 100.0
      : nil
    let overallAvgSpeedKmh: Double? = durationMs >= 2_000
      ? ((distanceKm / (Double(durationMs) / 3_600_000.0)) * 10.0).rounded() / 10.0
      : (speedCount > 0 ? ((speedSum / Double(speedCount)) * 10.0).rounded() / 10.0 : nil)
    let movingAvgSpeedKmh: Double? = movingSpeedCount > 0
      ? ((movingSpeedSum / Double(movingSpeedCount)) * 10.0).rounded() / 10.0
      : nil
    let avgRpm: Double? = rpmCount > 0 ? (rpmSum / Double(rpmCount)).rounded() : nil
    let pctRpmNearRedline: Int? = rpmCount > 0
      ? Int(((Double(rpmNearRedlineCount) / Double(rpmCount)) * 100.0).rounded())
      : nil
    let avgThrottlePct: Double? = throttleCount > 0
      ? ((throttleSum / Double(throttleCount)) * 10.0).rounded() / 10.0
      : nil
    let pctHighThrottle: Int? = throttleCount > 0
      ? Int(((Double(highThrottleCount) / Double(throttleCount)) * 100.0).rounded())
      : nil
    let avgThrottleDeltaPerSec: Double? = throttleDeltaCount > 0
      ? ((throttleDeltaRateSum / Double(throttleDeltaCount)) * 10.0).rounded() / 10.0
      : nil
    let avgMapKpa: Double? = mapCount > 0
      ? ((mapSum / Double(mapCount)) * 10.0).rounded() / 10.0
      : nil
    let avgStftPct: Double? = stftCount > 0
      ? ((stftSum / Double(stftCount)) * 10.0).rounded() / 10.0
      : nil
    let avgIatC: Double? = iatCount > 0
      ? ((iatSum / Double(iatCount)) * 10.0).rounded() / 10.0
      : nil

    let total = Double(max(1, sampleCount))
    let breakdown: [OBDRidingState: Int] = [
      .acceleration: sampleCount > 0 ? Int(((Double(stateCounts[.acceleration] ?? 0) / total) * 100.0).rounded()) : 0,
      .constant: sampleCount > 0 ? Int(((Double(stateCounts[.constant] ?? 0) / total) * 100.0).rounded()) : 0,
      .deceleration: sampleCount > 0 ? Int(((Double(stateCounts[.deceleration] ?? 0) / total) * 100.0).rounded()) : 0,
      .stopped: sampleCount > 0 ? Int(((Double(stateCounts[.stopped] ?? 0) / total) * 100.0).rounded()) : 0,
    ]

    return RideAggregatesSnapshot(
      durationSec: durationSec,
      distanceKm: distanceKm,
      fuelUsedL: fuelUsedL,
      avgKmpl: avgKmpl,
      avgFuelRateLh: avgFuelRateLh,
      overallAvgSpeedKmh: overallAvgSpeedKmh,
      movingAvgSpeedKmh: movingAvgSpeedKmh,
      maxSpeedKmh: maxSpeedKmh,
      avgRpm: avgRpm,
      maxRpm: maxRpm,
      pctRpmNearRedline: pctRpmNearRedline,
      avgThrottlePct: avgThrottlePct,
      maxThrottlePct: maxThrottlePct,
      pctHighThrottle: pctHighThrottle,
      avgThrottleDeltaPerSec: avgThrottleDeltaPerSec,
      avgMapKpa: avgMapKpa,
      maxMapKpa: maxMapKpa,
      avgStftPct: avgStftPct,
      minOilTempC: minOilTempC,
      maxOilTempC: maxOilTempC,
      oilHotDurationSec: Double(oilHotDurationMs) / 1000.0,
      avgIatC: avgIatC,
      maxIatC: maxIatC,
      stateBreakdownPct: breakdown,
      sampleCount: sampleCount
    )
  }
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
  let rideAggregates: RideAggregatesSnapshot?
  let bikeProfile: BikeProfile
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
    rideAggregates: RideAggregatesSnapshot? = nil,
    bikeProfile: BikeProfile = .cb350rs,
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
    self.rideAggregates = rideAggregates
    self.bikeProfile = bikeProfile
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
  static let rpmMax = BikeProfile.cb350rs.ranges.rpmGaugeMax
  static let rpmRedline = BikeProfile.cb350rs.ranges.rpmRedline
  static let oilColdThresholdC = BikeProfile.cb350rs.ranges.oilTempC.coldBelow ?? 65.0
  static let oilHotThresholdC = BikeProfile.cb350rs.oilWarningStartC

  static func litRpmBars(for rpm: Double?, profile: BikeProfile = .cb350rs) -> Int {
    guard let rpm, rpm > 0 else { return 0 }
    return min(rpmBarCount, Int(ceil((rpm / profile.ranges.rpmGaugeMax) * Double(rpmBarCount))))
  }

  static func oilZone(for oilTempC: Double?, profile: BikeProfile = .cb350rs) -> OperatingZone? {
    guard let oilTempC else { return nil }
    return BikeRangeEvaluator.evaluate(value: oilTempC, band: profile.ranges.oilTempC).zone
  }

  static func oilStatus(for oilTempC: Double?, profile: BikeProfile = .cb350rs) -> String {
    guard let oilTempC else { return "Oil" }
    let zone = BikeRangeEvaluator.evaluate(value: oilTempC, band: profile.ranges.oilTempC).zone
    switch zone {
    case .cold: return "Oil, cold"
    case .suboptimalLow: return "Oil, warm"
    case .warningHigh, .criticalHigh: return "Oil, hot"
    default: return "Oil, ok"
    }
  }

  static func isOilHot(_ oilTempC: Double?, profile: BikeProfile = .cb350rs) -> Bool {
    guard let oilTempC else { return false }
    let zone = BikeRangeEvaluator.evaluate(value: oilTempC, band: profile.ranges.oilTempC).zone
    return zone == .warningHigh || zone == .criticalHigh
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
