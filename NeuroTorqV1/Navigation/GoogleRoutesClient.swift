import Foundation
import Security

// MARK: - Keychain & API Key Resolution

/// Separate Keychain service from `NeuroTorq.HondaBTU` so Honda pairing is never touched.
enum NavigationKeychain {
  static let service = "NeuroTorq.Navigation"
  static let account = "google.routes.apiKey"

  static func loadAPIKey() -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess,
          let data = item as? Data,
          let value = String(data: data, encoding: .utf8)
    else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  @discardableResult
  static func saveAPIKey(_ rawKey: String) -> Bool {
    let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      deleteAPIKey()
      return true
    }
    let data = Data(trimmed.utf8)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    let attributes: [String: Any] = [kSecValueData as String: data]
    let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if updateStatus == errSecSuccess {
      return true
    }
    guard updateStatus == errSecItemNotFound else {
      return false
    }
    var insert = query
    insert[kSecValueData as String] = data
    insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    return SecItemAdd(insert as CFDictionary, nil) == errSecSuccess
  }

  static func deleteAPIKey() {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    SecItemDelete(query as CFDictionary)
  }
}

enum NavigationAPIKeySource: String, Equatable, Sendable {
  case keychain
  case buildConfig
  case missing
}

enum NavigationAPIKeyProvider {
  static let infoPlistKey = "GOOGLE_ROUTES_API_KEY"
  private static let placeholderValues: Set<String> = [
    "",
    "$(GOOGLE_ROUTES_API_KEY)",
    "YOUR_GOOGLE_ROUTES_API_KEY",
  ]

  static func resolve() -> (key: String?, source: NavigationAPIKeySource) {
    if let keychainKey = NavigationKeychain.loadAPIKey(),
       !placeholderValues.contains(keychainKey)
    {
      return (keychainKey, .keychain)
    }
    if let plistRaw = Bundle.main.object(forInfoDictionaryKey: infoPlistKey) as? String {
      let trimmed = plistRaw.trimmingCharacters(in: .whitespacesAndNewlines)
      if !placeholderValues.contains(trimmed) {
        return (trimmed, .buildConfig)
      }
    }
    return (nil, .missing)
  }
}

// MARK: - Google Routes API v2 Client

enum GoogleRoutesError: LocalizedError, Equatable {
  case missingAPIKey
  case invalidURL
  case httpError(statusCode: Int, message: String)
  case emptyRoutes
  case decodingFailed(String)

  var errorDescription: String? {
    switch self {
    case .missingAPIKey:
      return "Missing Google Routes API key. Add it in Nav settings (Keychain) or Config/Local.xcconfig."
    case .invalidURL:
      return "Invalid Google Routes API URL."
    case .httpError(let statusCode, let message):
      return "Routes API HTTP \(statusCode): \(message)"
    case .emptyRoutes:
      return "No two-wheeler route found for those waypoints."
    case .decodingFailed(let detail):
      return "Failed to decode Routes API response: \(detail)"
    }
  }
}

private struct GoogleAPIErrorEnvelope: Decodable {
  struct Detail: Decodable {
    let code: Int?
    let message: String?
    let status: String?
  }
  let error: Detail?
}

/// Pure `URLSession` client for Google Routes API v2 (`computeRoutes`).
/// Uses strict minimal field mask and enforces `TWO_WHEELER` request guardrails.
final class GoogleRoutesClient: Sendable {
  static let endpoint = URL(string: "https://routes.googleapis.com/directions/v2:computeRoutes")!

  /// Verified minimal field mask (no spaces, never `*`).
  static let fieldMask =
    "routes.distanceMeters,routes.duration,routes.staticDuration,routes.description,routes.routeLabels,routes.polyline.encodedPolyline,routes.polylineDetails.flyoverInfo,routes.travelAdvisory.speedReadingIntervals,routes.legs.distanceMeters,routes.legs.duration,routes.legs.steps.distanceMeters,routes.legs.steps.staticDuration,routes.legs.steps.startLocation,routes.legs.steps.endLocation,routes.legs.steps.polyline.encodedPolyline,routes.legs.steps.navigationInstruction"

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

  func buildURLRequest(for body: ComputeRoutesRequest, apiKey: String) throws -> URLRequest {
    var request = URLRequest(url: Self.endpoint)
    request.httpMethod = "POST"
    request.timeoutInterval = 15
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
    request.setValue(Self.fieldMask, forHTTPHeaderField: "X-Goog-FieldMask")
    if let bundleIdentifier, !bundleIdentifier.isEmpty {
      request.setValue(bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
    }
    request.httpBody = try JSONEncoder().encode(body)
    return request
  }

  func computeRoutes(
    origin: RouteWaypoint,
    destination: RouteWaypoint,
    intermediates: [RouteWaypoint] = [],
    options: NavigationOptions = .default
  ) async throws -> [RouteResult] {
    guard let rawKey = apiKeyLoader() else {
      throw GoogleRoutesError.missingAPIKey
    }
    let apiKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !apiKey.isEmpty else {
      throw GoogleRoutesError.missingAPIKey
    }
    let payload = ComputeRoutesRequest.make(
      origin: origin,
      destination: destination,
      intermediates: intermediates,
      options: options
    )
    return try await execute(payload: payload, apiKey: apiKey)
  }

  func execute(payload: ComputeRoutesRequest, apiKey: String) async throws -> [RouteResult] {
    let urlRequest = try buildURLRequest(for: payload, apiKey: apiKey)
    let (data, response) = try await dataLoader(urlRequest)

    let decoder = JSONDecoder()
    guard let http = response as? HTTPURLResponse else {
      throw GoogleRoutesError.httpError(statusCode: 0, message: "Invalid HTTP response")
    }
    if !(200...299).contains(http.statusCode) {
      let detail = (try? decoder.decode(GoogleAPIErrorEnvelope.self, from: data))?.error
      let rawMsg: String
      if let apiMsg = detail?.message, let status = detail?.status, !status.isEmpty {
        rawMsg = "\(status): \(apiMsg)"
      } else {
        rawMsg = detail?.message ?? String(data: data, encoding: .utf8) ?? "Request failed"
      }
      let redacted = apiKey.count >= 8
        ? rawMsg.replacingOccurrences(of: apiKey, with: "[REDACTED]")
        : rawMsg
      throw GoogleRoutesError.httpError(
        statusCode: http.statusCode,
        message: String(redacted.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
      )
    }

    let decoded: ComputeRoutesResponse
    do {
      decoded = try decoder.decode(ComputeRoutesResponse.self, from: data)
    } catch {
      throw GoogleRoutesError.decodingFailed(error.localizedDescription)
    }

    guard let routes = decoded.routes, !routes.isEmpty else {
      throw GoogleRoutesError.emptyRoutes
    }
    return routes
  }
}
