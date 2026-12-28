import Foundation

// MARK: - Places API (New) Request & Response Models

struct PlacesLatLng: Codable, Equatable, Sendable {
  let latitude: Double
  let longitude: Double
}

struct PlacesEncodedPolyline: Codable, Equatable, Sendable {
  let encodedPolyline: String
}

struct SearchAlongRouteParameters: Codable, Equatable, Sendable {
  let polyline: PlacesEncodedPolyline
}

struct PlacesRoutingParameters: Codable, Equatable, Sendable {
  let origin: PlacesLatLng
  let travelMode: String
  let routingPreference: String
}

struct PlacesSearchTextRequest: Codable, Equatable, Sendable {
  let textQuery: String
  let includedType: String?
  let maxResultCount: Int
  let languageCode: String
  let searchAlongRouteParameters: SearchAlongRouteParameters?
  let routingParameters: PlacesRoutingParameters?

  static func make(
    textQuery: String,
    includedType: String?,
    routePolyline: String?,
    origin: RouteLatLng?,
    maxResultCount: Int = 10,
    languageCode: String = "en-IN"
  ) -> PlacesSearchTextRequest {
    let alongRoute = routePolyline.flatMap { poly in
      poly.isEmpty ? nil : SearchAlongRouteParameters(polyline: PlacesEncodedPolyline(encodedPolyline: poly))
    }
    let routingParams = origin.map { o in
      // Places API (New) rejects `searchAlongRouteParameters` with non-DRIVE travelMode (HTTP 400).
      PlacesRoutingParameters(
        origin: PlacesLatLng(latitude: o.latitude, longitude: o.longitude),
        travelMode: "DRIVE",
        routingPreference: "TRAFFIC_AWARE"
      )
    }
    return PlacesSearchTextRequest(
      textQuery: textQuery,
      includedType: includedType,
      maxResultCount: max(1, min(20, maxResultCount)),
      languageCode: languageCode,
      searchAlongRouteParameters: alongRoute,
      routingParameters: routingParams
    )
  }
}

struct PlacesSearchTextResponse: Codable, Equatable, Sendable {
  let places: [PlaceItem]?
  let routingSummaries: [PlaceRoutingSummary]?
}

struct PlaceItem: Codable, Equatable, Sendable {
  let id: String?
  let displayName: PlaceLocalizedText?
  let location: PlacesLatLng?
  let primaryType: String?
  let businessStatus: String?
  let currentOpeningHours: PlaceOpeningHours?
  let rating: Double?
}

struct PlaceLocalizedText: Codable, Equatable, Sendable {
  let text: String?
  let languageCode: String?
}

struct PlaceOpeningHours: Codable, Equatable, Sendable {
  let openNow: Bool?
}

struct PlaceRoutingSummary: Codable, Equatable, Sendable {
  let legs: [PlaceRoutingLeg]?
}

struct PlaceRoutingLeg: Codable, Equatable, Sendable {
  let duration: String?
  let distanceMeters: Int?
}

// MARK: - Client Errors

enum GooglePlacesError: LocalizedError, Equatable {
  case missingAPIKey
  case httpError(statusCode: Int, message: String)
  case decodingFailed(String)

  var errorDescription: String? {
    switch self {
    case .missingAPIKey:
      return "Missing Google API key. Add it in Nav settings (Keychain) or Config/Local.xcconfig."
    case .httpError(let code, let message):
      if code == 403 {
        return "Places API HTTP 403: \(message) (Ensure Places API (New) is enabled on your key.)"
      }
      return "Places API HTTP \(code): \(message)"
    case .decodingFailed(let detail):
      return "Failed to decode Places response: \(detail)"
    }
  }
}

private struct PlacesAPIErrorEnvelope: Decodable {
  struct Detail: Decodable {
    let status: String?
    let message: String?
  }
  let error: Detail?
}

// MARK: - Pure URLSession Client

/// Pure `URLSession` client for Google Places API (New) Search Along Route (`places:searchText`).
/// Reuses `NavigationAPIKeyProvider` and sends `X-Ios-Bundle-Identifier` for iOS-restricted keys.
final class GooglePlacesClient: Sendable {
  static let endpoint = URL(string: "https://places.googleapis.com/v1/places:searchText")!

  /// Minimal Enterprise field mask (includes live open status and rating, no spaces, never `*`).
  static let enterpriseFieldMask =
    "places.id,places.displayName,places.location,places.primaryType,places.businessStatus,places.currentOpeningHours.openNow,places.rating,routingSummaries.legs.distanceMeters,routingSummaries.legs.duration"

  /// Cheaper Pro field mask (omits `currentOpeningHours.openNow` and `rating`).
  static let proFieldMask =
    "places.id,places.displayName,places.location,places.primaryType,places.businessStatus,routingSummaries.legs.distanceMeters,routingSummaries.legs.duration"

  typealias DataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  private let apiKeyLoader: @Sendable () -> String?
  private let bundleIdentifier: String?
  private let dataLoader: DataLoader

  init(
    apiKeyLoader: @escaping @Sendable () -> String? = { NavigationAPIKeyProvider.resolve().key },
    bundleIdentifier: String? = Bundle.main.bundleIdentifier,
    dataLoader: @escaping DataLoader = { request in
      try await URLSession.shared.data(for: request)
    }
  ) {
    self.apiKeyLoader = apiKeyLoader
    self.bundleIdentifier = bundleIdentifier
    self.dataLoader = dataLoader
  }

  func buildURLRequest(
    for body: PlacesSearchTextRequest,
    apiKey: String,
    includeRatingAndOpenStatus: Bool = true
  ) throws -> URLRequest {
    var request = URLRequest(url: Self.endpoint)
    request.httpMethod = "POST"
    request.timeoutInterval = 15
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
    request.setValue(
      includeRatingAndOpenStatus ? Self.enterpriseFieldMask : Self.proFieldMask,
      forHTTPHeaderField: "X-Goog-FieldMask"
    )
    if let bundleIdentifier, !bundleIdentifier.isEmpty {
      request.setValue(bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
    }
    request.httpBody = try JSONEncoder().encode(body)
    return request
  }

  func searchAlongRoute(
    category: POICategory,
    textQueryOverride: String? = nil,
    indexedRoute: IndexedRoute,
    origin: RouteLatLng?,
    baselineRemainingDistanceM: Double,
    baselineRemainingDurationSec: TimeInterval,
    includeRatingAndOpenStatus: Bool = true
  ) async throws -> [RoutePOI] {
    guard let rawKey = apiKeyLoader() else {
      throw GooglePlacesError.missingAPIKey
    }
    let apiKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !apiKey.isEmpty else {
      throw GooglePlacesError.missingAPIKey
    }

    let trimmedOverride = textQueryOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
    let query = (trimmedOverride?.isEmpty == false ? trimmedOverride : nil) ?? category.textQuery
    let encodedPolyline = indexedRoute.route.polyline?.encodedPolyline
      ?? PolylineDecoder.encode(indexedRoute.coordinates.map(\.coordinate))
    let payload = PlacesSearchTextRequest.make(
      textQuery: query,
      includedType: (trimmedOverride?.isEmpty != false) ? category.includedType : nil,
      routePolyline: encodedPolyline,
      origin: origin,
      maxResultCount: 10
    )

    let urlRequest = try buildURLRequest(
      for: payload,
      apiKey: apiKey,
      includeRatingAndOpenStatus: includeRatingAndOpenStatus
    )
    let (data, response) = try await dataLoader(urlRequest)
    let decoder = JSONDecoder()

    guard let http = response as? HTTPURLResponse else {
      throw GooglePlacesError.httpError(statusCode: 0, message: "Invalid HTTP response")
    }
    if !(200...299).contains(http.statusCode) {
      let detail = (try? decoder.decode(PlacesAPIErrorEnvelope.self, from: data))?.error
      let rawMsg: String
      if let apiMsg = detail?.message, let status = detail?.status, !status.isEmpty {
        rawMsg = "\(status): \(apiMsg)"
      } else {
        rawMsg = detail?.message ?? String(data: data, encoding: .utf8) ?? "Request failed"
      }
      let redacted = apiKey.count >= 8
        ? rawMsg.replacingOccurrences(of: apiKey, with: "[REDACTED]")
        : rawMsg
      throw GooglePlacesError.httpError(
        statusCode: http.statusCode,
        message: String(redacted.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
      )
    }

    let decoded: PlacesSearchTextResponse
    do {
      decoded = try decoder.decode(PlacesSearchTextResponse.self, from: data)
    } catch {
      throw GooglePlacesError.decodingFailed(error.localizedDescription)
    }

    let places = decoded.places ?? []
    let summaries = decoded.routingSummaries ?? []
    var results: [RoutePOI] = []
    results.reserveCapacity(places.count)

    for (idx, item) in places.enumerated() {
      guard let loc = item.location,
            loc.latitude.isFinite, loc.longitude.isFinite,
            let name = item.displayName?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
            !name.isEmpty
      else { continue }

      let coord = RouteLatLng(latitude: loc.latitude, longitude: loc.longitude)
      let projection = indexedRoute.project(coord.coordinate)

      var detourDistM: Double?
      var detourDurSec: TimeInterval?
      if idx < summaries.count, let legs = summaries[idx].legs, legs.count >= 2 {
        let dists = legs.compactMap(\.distanceMeters)
        if dists.count == legs.count {
          let totalDist = dists.reduce(0, +)
          if totalDist > 0 {
            detourDistM = max(0, Double(totalDist) - baselineRemainingDistanceM)
          }
        }
        let durs = legs.compactMap { GoogleDurationParser.parse($0.duration) }
        if durs.count == legs.count {
          let totalDur = durs.reduce(0, +)
          if totalDur > 0 {
            detourDurSec = max(0, totalDur - baselineRemainingDurationSec)
          }
        }
      }

      results.append(RoutePOI(
        id: item.id ?? "\(idx)_\(loc.latitude)_\(loc.longitude)",
        name: name,
        category: category,
        primaryType: item.primaryType,
        coordinate: coord,
        alongRouteM: projection.alongRouteM,
        offRouteMeters: projection.perpendicularDistanceM,
        isOpenNow: item.currentOpeningHours?.openNow,
        businessStatus: item.businessStatus,
        rating: item.rating,
        detourDistanceM: detourDistM,
        detourDurationSec: detourDurSec
      ))
    }

    return results
  }
}
