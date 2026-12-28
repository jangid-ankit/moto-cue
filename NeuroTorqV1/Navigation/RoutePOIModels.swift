import Foundation

enum POICategory: Hashable, Equatable, Sendable, Identifiable {
  case fuel
  case mechanic
  case hospital
  case cafe
  case food
  case mall
  case restroom
  case custom(String)

  var id: String {
    switch self {
    case .fuel: return "fuel"
    case .mechanic: return "mechanic"
    case .hospital: return "hospital"
    case .cafe: return "cafe"
    case .food: return "food"
    case .mall: return "mall"
    case .restroom: return "restroom"
    case .custom(let q): return "custom:\(q.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }
  }

  var label: String {
    switch self {
    case .fuel: return "Fuel"
    case .mechanic: return "Mechanic"
    case .hospital: return "Hospital"
    case .cafe: return "Cafe"
    case .food: return "Food"
    case .mall: return "Mall"
    case .restroom: return "Restroom"
    case .custom(let q): return q
    }
  }

  var textQuery: String {
    switch self {
    case .fuel: return "petrol pump fuel station"
    case .mechanic: return "motorcycle mechanic repair shop"
    case .hospital: return "hospital clinic"
    case .cafe: return "cafe coffee shop"
    case .food: return "restaurant dhaba"
    case .mall: return "shopping mall"
    case .restroom: return "public restroom toilet washroom"
    case .custom(let q): return q
    }
  }

  /// Single Google Places API (New) `includedType` when safe; `nil` for custom/brand queries.
  var includedType: String? {
    switch self {
    case .fuel: return "gas_station"
    case .mechanic: return nil // motorcycle repairs may use car_repair or other subtypes
    case .hospital: return "hospital"
    case .cafe: return "cafe"
    case .food: return "restaurant"
    case .mall: return "shopping_mall"
    case .restroom: return nil // fuel stations, malls, and restaurants often host restrooms
    case .custom: return nil
    }
  }

  var spokenSingular: String {
    switch self {
    case .fuel: return "fuel station"
    case .mechanic: return "mechanic"
    case .hospital: return "hospital"
    case .cafe: return "cafe"
    case .food: return "restaurant"
    case .mall: return "shopping mall"
    case .restroom: return "restroom"
    case .custom(let q): return q
    }
  }

  static let quickPresets: [POICategory] = [.fuel, .mechanic, .hospital, .cafe, .food, .mall, .restroom]
}

struct POISearchIntent: Equatable, Sendable {
  let category: POICategory
  let queryText: String
  let brandFilter: String?
  let isAnalytical: Bool
}

struct RoutePOI: Identifiable, Equatable, Sendable {
  let id: String
  let name: String
  let category: POICategory
  let primaryType: String?
  let coordinate: RouteLatLng
  let alongRouteM: Double
  let offRouteMeters: Double
  let isOpenNow: Bool?
  let businessStatus: String?
  let rating: Double?
  let detourDistanceM: Double?
  let detourDurationSec: TimeInterval?

  var isClosed: Bool {
    if businessStatus == "CLOSED_PERMANENTLY" || businessStatus == "CLOSED_TEMPORARILY" {
      return true
    }
    return isOpenNow == false
  }

  var effectiveDetourM: Double {
    detourDistanceM ?? offRouteMeters
  }
}

enum POIAlongStatus: String, Equatable, Sendable {
  case openAhead
  case unknownAhead
  case closedAhead
  case passed
}

struct ClassifiedRoutePOI: Identifiable, Equatable, Sendable {
  var id: String { poi.id }
  let poi: RoutePOI
  /// Positive = ahead of rider along route; negative = already behind rider.
  let deltaMeters: Double
  let status: POIAlongStatus

  var distanceAheadKm: Double { max(0, deltaMeters) / 1000.0 }
  var distancePassedKm: Double { max(0, -deltaMeters) / 1000.0 }
  var detourKm: Double { max(0, poi.effectiveDetourM) / 1000.0 }
}

struct ClassifiedPOISet: Equatable, Sendable {
  let category: POICategory
  let aheadOpen: [ClassifiedRoutePOI]
  let aheadClosed: [ClassifiedRoutePOI]
  let passed: [ClassifiedRoutePOI]

  var isEmpty: Bool {
    aheadOpen.isEmpty && aheadClosed.isEmpty && passed.isEmpty
  }

  var allOrdered: [ClassifiedRoutePOI] {
    aheadOpen + aheadClosed + passed
  }
}

enum RoutePOIClassifier {
  static func classify(
    _ pois: [RoutePOI],
    category: POICategory,
    currentAlongM: Double,
    passedThresholdM: Double = 150.0,
    brandFilter: String? = nil
  ) -> ClassifiedPOISet {
    let filtered: [RoutePOI]
    if let brand = brandFilter?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
       !brand.isEmpty
    {
      filtered = pois.filter { matchesBrand($0.name, brand: brand) }
    } else {
      filtered = pois
    }

    var aheadOpen: [ClassifiedRoutePOI] = []
    var aheadClosed: [ClassifiedRoutePOI] = []
    var passed: [ClassifiedRoutePOI] = []

    for poi in filtered {
      let delta = poi.alongRouteM - currentAlongM
      if delta < -passedThresholdM {
        passed.append(ClassifiedRoutePOI(poi: poi, deltaMeters: delta, status: .passed))
      } else if poi.isClosed {
        aheadClosed.append(ClassifiedRoutePOI(poi: poi, deltaMeters: delta, status: .closedAhead))
      } else if poi.isOpenNow == true {
        aheadOpen.append(ClassifiedRoutePOI(poi: poi, deltaMeters: delta, status: .openAhead))
      } else {
        aheadOpen.append(ClassifiedRoutePOI(poi: poi, deltaMeters: delta, status: .unknownAhead))
      }
    }

    aheadOpen.sort { $0.deltaMeters < $1.deltaMeters }
    aheadClosed.sort { $0.deltaMeters < $1.deltaMeters }
    passed.sort { $0.deltaMeters > $1.deltaMeters } // most recently passed first
    return ClassifiedPOISet(
      category: category,
      aheadOpen: aheadOpen,
      aheadClosed: aheadClosed,
      passed: passed
    )
  }

  static func formatSpokenAnswer(
    _ set: ClassifiedPOISet,
    brandFilter: String? = nil
  ) -> String {
    let subject = brandFilter.map { "\($0) \(set.category.spokenSingular)" } ?? set.category.spokenSingular

    if let first = set.aheadOpen.first {
      let openWord: String
      switch first.status {
      case .openAhead: openWord = ", open"
      case .unknownAhead: openWord = ""
      case .closedAhead, .passed: openWord = ""
      }
      let detourPart = first.detourKm >= 0.05
        ? String(format: ", %.1f km detour", first.detourKm)
        : ", directly on route"
      let ratingPart = first.poi.rating.map { String(format: ", rated %.1f", $0) } ?? ""
      let distanceClause: String
      if first.deltaMeters < 0 {
        distanceClause = "is right beside you"
      } else if first.distanceAheadKm < 0.1 {
        distanceClause = "is less than 100 meters ahead"
      } else {
        distanceClause = String(format: "is %.1f kilometers ahead", first.distanceAheadKm)
      }
      return String(
        format: "%@ %@%@%@%@.",
        first.poi.name, distanceClause, openWord, detourPart, ratingPart
      )
    }

    if let closed = set.aheadClosed.first {
      let passedHint = set.passed.first.map {
        String(format: " You passed %@ %.1f kilometers ago.", $0.poi.name, $0.distancePassedKm)
      } ?? ""
      return String(
        format: "The only %@ ahead is %@ in %.1f kilometers, currently closed.%@",
        subject, closed.poi.name, closed.distanceAheadKm, passedHint
      )
    }

    if let passed = set.passed.first {
      return String(
        format: "No %@ ahead on this route. You passed %@ %.1f kilometers ago.",
        subject, passed.poi.name, passed.distancePassedKm
      )
    }

    return "No \(subject) found along this route."
  }

  /// Compact plain-English context block (~50–90 tokens) for open-ended LFM3 queries.
  static func formatForPrompt(_ set: ClassifiedPOISet, maxPerGroup: Int = 3) -> String? {
    guard !set.isEmpty else { return nil }
    var lines: [String] = []
    if !set.aheadOpen.isEmpty {
      let items = set.aheadOpen.prefix(maxPerGroup).map { item -> String in
        let statusText = item.status == .openAhead ? "open" : "hours unknown"
        let ratingText = item.poi.rating.map { String(format: ", %.1f★", $0) } ?? ""
        return String(
          format: "%@ (%.1f km ahead, %@, %.1f km detour%@)",
          item.poi.name, item.distanceAheadKm, statusText, item.detourKm, ratingText
        )
      }
      lines.append("POIS_AHEAD (\(set.category.label)): " + items.joined(separator: "; "))
    }
    if !set.aheadClosed.isEmpty {
      let items = set.aheadClosed.prefix(2).map { item in
        String(format: "%@ (%.1f km ahead, CLOSED)", item.poi.name, item.distanceAheadKm)
      }
      lines.append("POIS_CLOSED (do not recommend): " + items.joined(separator: "; "))
    }
    if !set.passed.isEmpty {
      let items = set.passed.prefix(2).map { item in
        String(format: "%@ (passed %.1f km ago)", item.poi.name, item.distancePassedKm)
      }
      lines.append("POIS_PASSED (behind rider): " + items.joined(separator: "; "))
    }
    return lines.joined(separator: "\n")
  }

  private static func matchesBrand(_ name: String, brand: String) -> Bool {
    let lower = name.lowercased()
    switch brand {
    case "hp", "hpcl":
      return lower.range(of: #"\b(?:hp|hpcl)\b"#, options: .regularExpression) != nil
        || lower.contains("hindustan petroleum")
    case "bp", "bpcl":
      return lower.range(of: #"\b(?:bp|bpcl)\b"#, options: .regularExpression) != nil
        || lower.contains("bharat petroleum")
    case "ioc", "iocl", "indianoil":
      return lower.range(of: #"\b(?:ioc|iocl)\b"#, options: .regularExpression) != nil
        || lower.contains("indian oil")
        || lower.contains("indianoil")
    default:
      return lower.contains(brand)
    }
  }
}
