import CryptoKit
import Foundation
import Security

// MARK: - Models

enum SpotifyRepeatMode: String, Equatable, Sendable {
  case off
  case context
  case track

  var spokenLabel: String {
    switch self {
    case .off: return "Repeat off"
    case .context: return "Repeat all"
    case .track: return "Repeat track"
    }
  }
}

struct SpotifyPlaylist: Equatable, Identifiable, Sendable {
  let id: String
  let uri: String
  let name: String
  let trackCount: Int?
}

enum SpotifyPlaylistMatcher {
  static func normalize(_ raw: String) -> String {
    raw
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
      .replacingOccurrences(of: "[?.!,;:_\\-/]+", with: " ", options: .regularExpression)
      .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Fuzzy-matches a spoken playlist query against the rider's own Spotify playlists.
  /// Exact match wins; otherwise scores prefix, substring, and token overlap.
  static func bestMatch(query: String, in playlists: [SpotifyPlaylist]) -> SpotifyPlaylist? {
    let q = normalize(query)
    guard !q.isEmpty, !playlists.isEmpty else { return nil }
    let qTokens = Set(q.split(separator: " ").map(String.init))

    if let exact = playlists.first(where: { normalize($0.name) == q }) {
      return exact
    }

    var best: (playlist: SpotifyPlaylist, score: Double)?
    for playlist in playlists {
      let name = normalize(playlist.name)
      guard !name.isEmpty else { continue }
      let pTokens = Set(name.split(separator: " ").map(String.init))

      var score = 0.0
      if name.hasPrefix(q) {
        score = 0.90 + (0.05 * Double(q.count) / Double(max(name.count, 1)))
      } else if name.contains(q) {
        score = 0.78 + (0.10 * Double(q.count) / Double(max(name.count, 1)))
      } else if q.contains(name) && name.count >= 3 {
        score = 0.72 + (0.10 * Double(name.count) / Double(max(q.count, 1)))
      } else if !qTokens.isEmpty && !pTokens.isEmpty {
        let overlap = qTokens.intersection(pTokens).count
        if overlap > 0 {
          let recall = Double(overlap) / Double(qTokens.count)
          let precision = Double(overlap) / Double(pTokens.count)
          score = (0.65 * recall) + (0.20 * precision)
        }
      }

      if score >= 0.60, (best == nil || score > best!.score) {
        best = (playlist, score)
      }
    }
    return best?.playlist
  }
}

struct SpotifyCommandResult: Equatable, Sendable {
  let playbackState: SpotifyPlaybackState?
  let spokenMessage: String?

  init(playbackState: SpotifyPlaybackState? = nil, spokenMessage: String? = nil) {
    self.playbackState = playbackState
    self.spokenMessage = spokenMessage
  }
}

enum SpotifyVoiceCommand: Equatable, Sendable {
  case pause
  case resume
  case next
  case previous
  case nowPlaying
  case volumeUp(step: Int = 15)
  case volumeDown(step: Int = 15)
  case setVolume(percent: Int)
  case playPlaylist(query: String)
  case listPlaylists
  case setShuffle(enabled: Bool)
  case setRepeat(mode: SpotifyRepeatMode)

  var intentName: String {
    switch self {
    case .pause: return "spotify_pause"
    case .resume: return "spotify_resume"
    case .next: return "spotify_next"
    case .previous: return "spotify_previous"
    case .nowPlaying: return "spotify_now_playing"
    case .volumeUp: return "spotify_volume_up"
    case .volumeDown: return "spotify_volume_down"
    case .setVolume: return "spotify_volume_set"
    case .playPlaylist: return "spotify_play_playlist"
    case .listPlaylists: return "spotify_list_playlists"
    case .setShuffle(let enabled): return enabled ? "spotify_shuffle_on" : "spotify_shuffle_off"
    case .setRepeat(let mode): return "spotify_repeat_\(mode.rawValue)"
    }
  }

  /// Human-readable result saved in chat history & ride logs even when executed silently (no TTS).
  var defaultSuccessMessage: String {
    switch self {
    case .pause: return "Paused Spotify."
    case .resume: return "Resumed Spotify."
    case .next: return "Skipped to next track."
    case .previous: return "Skipped to previous track."
    case .nowPlaying: return "Checked now playing."
    case .volumeUp: return "Volume up."
    case .volumeDown: return "Volume down."
    case .setVolume(let pct): return "Volume set to \(pct)%."
    case .playPlaylist(let query): return "Playing playlist \(query)."
    case .listPlaylists: return "Listed playlists."
    case .setShuffle(let enabled): return enabled ? "Shuffle on." : "Shuffle off."
    case .setRepeat(let mode):
      switch mode {
      case .off: return "Repeat off."
      case .track: return "Repeat track."
      case .context: return "Repeat playlist."
      }
    }
  }

  /// Silent transport/mode/playlist-switch commands execute immediately with no TTS ack on success.
  var isSilentExecute: Bool {
    switch self {
    case .nowPlaying, .listPlaylists:
      return false
    case .pause, .resume, .next, .previous, .volumeUp, .volumeDown, .setVolume, .playPlaylist, .setShuffle, .setRepeat:
      return true
    }
  }

  /// Close the ENT On-Demand turn immediately so A2DP music resumes without the 8s wait.
  var shouldAutoCloseTurn: Bool {
    switch self {
    case .pause, .resume, .next, .previous, .volumeUp, .volumeDown, .setVolume, .playPlaylist, .setShuffle, .setRepeat:
      return true
    case .nowPlaying, .listPlaylists:
      return false
    }
  }
}

struct SpotifyTokens: Equatable, Codable, Sendable {
  let accessToken: String
  let refreshToken: String
  let expiresAt: Date

  func isExpiringSoon(now: Date = Date(), leewaySeconds: TimeInterval = 60) -> Bool {
    expiresAt.timeIntervalSince(now) <= leewaySeconds
  }
}

struct SpotifyPlaybackState: Equatable, Sendable {
  let isPlaying: Bool
  let trackName: String?
  let artistName: String?
  let albumName: String?
  let deviceName: String?
  let volumePercent: Int?
  let supportsVolume: Bool
  let progressMs: Int?
  let durationMs: Int?
  let shuffleState: Bool?
  let repeatState: SpotifyRepeatMode?

  init(
    isPlaying: Bool,
    trackName: String?,
    artistName: String?,
    albumName: String?,
    deviceName: String?,
    volumePercent: Int?,
    supportsVolume: Bool,
    progressMs: Int?,
    durationMs: Int?,
    shuffleState: Bool? = nil,
    repeatState: SpotifyRepeatMode? = nil
  ) {
    self.isPlaying = isPlaying
    self.trackName = trackName
    self.artistName = artistName
    self.albumName = albumName
    self.deviceName = deviceName
    self.volumePercent = volumePercent
    self.supportsVolume = supportsVolume
    self.progressMs = progressMs
    self.durationMs = durationMs
    self.shuffleState = shuffleState
    self.repeatState = repeatState
  }

  func spokenSummary() -> String {
    guard let track = trackName?.trimmingCharacters(in: .whitespacesAndNewlines), !track.isEmpty else {
      return isPlaying ? "Spotify is playing, but track info isn't available." : "Nothing is playing on Spotify."
    }
    let artistPart: String
    if let artist = artistName?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty {
      artistPart = " by \(artist)"
    } else {
      artistPart = ""
    }
    return isPlaying
      ? "Playing \(track)\(artistPart)."
      : "Spotify is paused on \(track)\(artistPart)."
  }

  /// Compact one-line summary for ephemeral LLM turn context (`NOW PLAYING: ...`).
  func promptLine() -> String? {
    guard let track = trackName?.trimmingCharacters(in: .whitespacesAndNewlines), !track.isEmpty else {
      return nil
    }
    let artistPart: String
    if let artist = artistName?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty {
      artistPart = " by \(artist)"
    } else {
      artistPart = ""
    }
    let albumPart: String
    if let album = albumName?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
      albumPart = " — \(album)"
    } else {
      albumPart = ""
    }
    let status = isPlaying ? "playing" : "paused"
    return "NOW PLAYING: \(track)\(artistPart)\(albumPart) (\(status))"
  }

  func with(isPlaying: Bool) -> SpotifyPlaybackState {
    SpotifyPlaybackState(
      isPlaying: isPlaying,
      trackName: trackName,
      artistName: artistName,
      albumName: albumName,
      deviceName: deviceName,
      volumePercent: volumePercent,
      supportsVolume: supportsVolume,
      progressMs: progressMs,
      durationMs: durationMs,
      shuffleState: shuffleState,
      repeatState: repeatState
    )
  }
}

enum SpotifyError: LocalizedError, Equatable, Sendable {
  case missingClientID
  case needsReconnect
  case noActiveDevice
  case premiumRequired
  case volumeUnsupported
  case playlistNotFound(query: String)
  case rateLimited
  case unauthorized
  case invalidURL
  case authCancelled
  case authStateMismatch
  case authDenied(String)
  case httpError(statusCode: Int, message: String)
  case decodingFailed(String)

  var errorDescription: String? {
    switch self {
    case .missingClientID:
      return "Add your Spotify Client ID in Settings first."
    case .needsReconnect:
      return "Reconnect Spotify in Settings."
    case .noActiveDevice:
      return "No active Spotify device. Open Spotify first."
    case .premiumRequired:
      return "Spotify Premium is required for playback control."
    case .volumeUnsupported:
      return "This Spotify device doesn't support remote volume."
    case .playlistNotFound(let query):
      return "No Spotify playlist matched \"\(query)\"."
    case .rateLimited:
      return "Spotify is busy right now. Try again shortly."
    case .unauthorized:
      return "Spotify session expired. Reconnect in Settings."
    case .invalidURL:
      return "Invalid Spotify request URL."
    case .authCancelled:
      return "Spotify sign-in was cancelled."
    case .authStateMismatch:
      return "Spotify sign-in security check failed."
    case .authDenied(let detail):
      return "Spotify sign-in failed: \(detail)"
    case .httpError(let code, let message):
      return "Spotify HTTP \(code): \(message)"
    case .decodingFailed(let detail):
      return "Spotify response decode failed: \(detail)"
    }
  }

  /// Concise spoken message safe for helmet audio (never exposes raw HTTP bodies).
  var spokenMessage: String {
    switch self {
    case .missingClientID:
      return "Connect Spotify in settings first."
    case .needsReconnect, .unauthorized:
      return "Reconnect Spotify in settings."
    case .noActiveDevice:
      return "No active Spotify device. Open Spotify first."
    case .premiumRequired:
      return "Spotify Premium is required for playback control."
    case .volumeUnsupported:
      return "Spotify can't change volume on this device."
    case .playlistNotFound(let query):
      return "Couldn't find playlist \(query)."
    case .rateLimited:
      return "Spotify is busy right now."
    case .authCancelled, .authStateMismatch, .authDenied, .invalidURL, .httpError, .decodingFailed:
      return "Spotify isn't responding right now."
    }
  }
}

// MARK: - Keychain (separate service from MotoCue.HondaBTU & MotoCue.Navigation)

enum SpotifyKeychain {
  static let service = "MotoCue.Spotify"
  private static let accountClientID = "spotify.clientID"
  private static let accountTokens = "spotify.tokens"

  static func loadClientID() -> String? {
    guard let data = loadData(account: accountClientID),
          let value = String(data: data, encoding: .utf8)
    else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  @discardableResult
  static func saveClientID(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      delete(account: accountClientID)
      return true
    }
    return saveData(Data(trimmed.utf8), account: accountClientID)
  }

  static func loadTokens() -> SpotifyTokens? {
    guard let data = loadData(account: accountTokens) else { return nil }
    return try? JSONDecoder().decode(SpotifyTokens.self, from: data)
  }

  @discardableResult
  static func saveTokens(_ tokens: SpotifyTokens) -> Bool {
    guard let data = try? JSONEncoder().encode(tokens) else { return false }
    return saveData(data, account: accountTokens)
  }

  static func clearTokens() {
    delete(account: accountTokens)
  }

  private static func loadData(account: String) -> Data? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else { return nil }
    return data
  }

  private static func saveData(_ data: Data, account: String) -> Bool {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    let attrs: [String: Any] = [kSecValueData as String: data]
    let updated = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
    if updated == errSecSuccess { return true }
    guard updated == errSecItemNotFound else { return false }
    var insert = query
    insert[kSecValueData as String] = data
    insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    return SecItemAdd(insert as CFDictionary, nil) == errSecSuccess
  }

  private static func delete(account: String) {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    SecItemDelete(query as CFDictionary)
  }
}

// MARK: - OAuth 2.0 PKCE Helpers

enum SpotifyPKCE {
  static let callbackScheme = "motocue"
  static let redirectURI = "motocue://spotify-callback"
  static let scopes: [String] = [
    "user-read-playback-state",
    "user-modify-playback-state",
    "user-read-currently-playing",
    "playlist-read-private",
    "playlist-read-collaborative",
  ]
  static let accountsBaseURL = URL(string: "https://accounts.spotify.com")!
  static let apiBaseURL = URL(string: "https://api.spotify.com/v1")!

  static func generateCodeVerifier(byteCount: Int = 48) -> String {
    var bytes = [UInt8](repeating: 0, count: max(32, byteCount))
    let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    if status != errSecSuccess {
      return UUID().uuidString.replacingOccurrences(of: "-", with: "")
        + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }
    return base64URLEncode(Data(bytes))
  }

  static func generateState() -> String {
    generateCodeVerifier(byteCount: 24)
  }

  static func codeChallenge(for verifier: String) -> String {
    let digest = SHA256.hash(data: Data(verifier.utf8))
    return base64URLEncode(Data(digest))
  }

  static func base64URLEncode(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  static func authorizeURL(
    clientID: String,
    redirectURI: String = Self.redirectURI,
    codeChallenge: String,
    state: String,
    scopes: [String] = Self.scopes
  ) -> URL? {
    var comps = URLComponents(url: accountsBaseURL.appendingPathComponent("authorize"), resolvingAgainstBaseURL: false)
    comps?.queryItems = [
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "client_id", value: clientID),
      URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
      URLQueryItem(name: "redirect_uri", value: redirectURI),
      URLQueryItem(name: "state", value: state),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      URLQueryItem(name: "code_challenge", value: codeChallenge),
    ]
    return comps?.url
  }

  static func extractAuthorizationCode(
    from callbackURL: URL,
    expectedState: String
  ) -> Result<String, SpotifyError> {
    guard let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
      return .failure(.authDenied("Invalid callback URL."))
    }
    let items = comps.queryItems ?? []
    let value: (String) -> String? = { name in items.first(where: { $0.name == name })?.value }

    if let error = value("error"), !error.isEmpty {
      return .failure(error == "access_denied" ? .authCancelled : .authDenied(error))
    }
    guard let returnedState = value("state"), returnedState == expectedState else {
      return .failure(.authStateMismatch)
    }
    guard let code = value("code"), !code.isEmpty else {
      return .failure(.authDenied("Missing authorization code."))
    }
    return .success(code)
  }

  static func formEncodedBody(_ pairs: [(String, String)]) -> Data {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "+&=")
    let encoded = pairs.map { key, value in
      let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
      let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
      return "\(k)=\(v)"
    }.joined(separator: "&")
    return Data(encoded.utf8)
  }
}

// MARK: - REST Client (pure Swift, injectable dataLoader for offline tests)

final class SpotifyClient: @unchecked Sendable {
  typealias DataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  private let dataLoader: DataLoader
  private let now: @Sendable () -> Date

  init(
    dataLoader: @escaping DataLoader = { request in
      try await URLSession.shared.data(for: request)
    },
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.dataLoader = dataLoader
    self.now = now
  }

  func exchangeCode(
    clientID: String,
    code: String,
    codeVerifier: String,
    redirectURI: String = SpotifyPKCE.redirectURI
  ) async throws -> SpotifyTokens {
    let url = SpotifyPKCE.accountsBaseURL.appendingPathComponent("api/token")
    var req = URLRequest(url: url, timeoutInterval: 12)
    req.httpMethod = "POST"
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    req.httpBody = SpotifyPKCE.formEncodedBody([
      ("client_id", clientID),
      ("grant_type", "authorization_code"),
      ("code", code),
      ("redirect_uri", redirectURI),
      ("code_verifier", codeVerifier),
    ])

    let (data, response) = try await dataLoader(req)
    return try decodeTokenResponse(data: data, response: response, fallbackRefreshToken: nil)
  }

  func refreshTokens(clientID: String, refreshToken: String) async throws -> SpotifyTokens {
    let url = SpotifyPKCE.accountsBaseURL.appendingPathComponent("api/token")
    var req = URLRequest(url: url, timeoutInterval: 12)
    req.httpMethod = "POST"
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    req.httpBody = SpotifyPKCE.formEncodedBody([
      ("client_id", clientID),
      ("grant_type", "refresh_token"),
      ("refresh_token", refreshToken),
    ])

    let (data, response) = try await dataLoader(req)
    return try decodeTokenResponse(data: data, response: response, fallbackRefreshToken: refreshToken)
  }

  func fetchPlaybackState(accessToken: String) async throws -> SpotifyPlaybackState? {
    let req = makeAPIRequest(path: "me/player", method: "GET", accessToken: accessToken)
    let (data, response) = try await dataLoader(req)
    guard let http = response as? HTTPURLResponse else {
      throw SpotifyError.decodingFailed("Non-HTTP response")
    }
    if http.statusCode == 204 || (http.statusCode == 200 && data.isEmpty) {
      return nil
    }
    guard (200..<300).contains(http.statusCode) else {
      throw mapAPIError(statusCode: http.statusCode, data: data)
    }
    return try Self.decodePlaybackState(data: data)
  }

  func pause(accessToken: String) async throws {
    let req = makeAPIRequest(path: "me/player/pause", method: "PUT", accessToken: accessToken)
    try await sendEmptyCommand(req)
  }

  func resume(accessToken: String) async throws {
    let req = makeAPIRequest(path: "me/player/play", method: "PUT", accessToken: accessToken)
    try await sendEmptyCommand(req)
  }

  func next(accessToken: String) async throws {
    let req = makeAPIRequest(path: "me/player/next", method: "POST", accessToken: accessToken)
    try await sendEmptyCommand(req)
  }

  func previous(accessToken: String) async throws {
    let req = makeAPIRequest(path: "me/player/previous", method: "POST", accessToken: accessToken)
    try await sendEmptyCommand(req)
  }

  func setVolume(percent: Int, accessToken: String) async throws {
    let clamped = max(0, min(100, percent))
    let req = makeAPIRequest(
      path: "me/player/volume",
      method: "PUT",
      accessToken: accessToken,
      queryItems: [URLQueryItem(name: "volume_percent", value: String(clamped))]
    )
    try await sendEmptyCommand(req)
  }

  func fetchPlaylists(limit: Int = 50, maxTotal: Int = 200, accessToken: String) async throws -> [SpotifyPlaylist] {
    let pageSize = max(1, min(50, limit))
    var collected: [SpotifyPlaylist] = []
    var offset = 0
    while collected.count < maxTotal {
      let req = makeAPIRequest(
        path: "me/playlists",
        method: "GET",
        accessToken: accessToken,
        queryItems: [
          URLQueryItem(name: "limit", value: String(pageSize)),
          URLQueryItem(name: "offset", value: String(offset)),
        ]
      )
      let (data, response) = try await dataLoader(req)
      guard let http = response as? HTTPURLResponse else {
        throw SpotifyError.decodingFailed("Non-HTTP response")
      }
      guard (200..<300).contains(http.statusCode) else {
        throw mapAPIError(statusCode: http.statusCode, data: data)
      }
      let page = try Self.decodePlaylists(data: data)
      collected.append(contentsOf: page)
      if page.count < pageSize { break }
      offset += page.count
    }
    return Array(collected.prefix(maxTotal))
  }

  func playPlaylist(uri: String, accessToken: String) async throws {
    var req = makeAPIRequest(path: "me/player/play", method: "PUT", accessToken: accessToken)
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONEncoder().encode(PlayContextBody(context_uri: uri))
    try await sendEmptyCommand(req)
  }

  func setShuffle(enabled: Bool, accessToken: String) async throws {
    let req = makeAPIRequest(
      path: "me/player/shuffle",
      method: "PUT",
      accessToken: accessToken,
      queryItems: [URLQueryItem(name: "state", value: enabled ? "true" : "false")]
    )
    try await sendEmptyCommand(req)
  }

  func setRepeat(mode: SpotifyRepeatMode, accessToken: String) async throws {
    let req = makeAPIRequest(
      path: "me/player/repeat",
      method: "PUT",
      accessToken: accessToken,
      queryItems: [URLQueryItem(name: "state", value: mode.rawValue)]
    )
    try await sendEmptyCommand(req)
  }

  // MARK: - Helpers

  private func makeAPIRequest(
    path: String,
    method: String,
    accessToken: String,
    queryItems: [URLQueryItem] = []
  ) -> URLRequest {
    let base = SpotifyPKCE.apiBaseURL.appendingPathComponent(path)
    var url = base
    if !queryItems.isEmpty,
       var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)
    {
      comps.queryItems = queryItems
      if let built = comps.url { url = built }
    }
    var req = URLRequest(url: url, timeoutInterval: 8)
    req.httpMethod = method
    req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
    return req
  }

  private func sendEmptyCommand(_ request: URLRequest) async throws {
    let (data, response) = try await dataLoader(request)
    guard let http = response as? HTTPURLResponse else {
      throw SpotifyError.decodingFailed("Non-HTTP response")
    }
    if (200..<300).contains(http.statusCode) {
      return
    }
    throw mapAPIError(statusCode: http.statusCode, data: data)
  }

  private func decodeTokenResponse(
    data: Data,
    response: URLResponse,
    fallbackRefreshToken: String?
  ) throws -> SpotifyTokens {
    guard let http = response as? HTTPURLResponse else {
      throw SpotifyError.decodingFailed("Non-HTTP response")
    }
    guard (200..<300).contains(http.statusCode) else {
      let envelope = try? JSONDecoder().decode(TokenErrorEnvelope.self, from: data)
      if envelope?.error == "invalid_grant" {
        throw SpotifyError.needsReconnect
      }
      let msg = envelope?.error_description ?? envelope?.error ?? "Token request failed"
      throw SpotifyError.httpError(statusCode: http.statusCode, message: msg)
    }

    let decoded: TokenResponseDTO
    do {
      decoded = try JSONDecoder().decode(TokenResponseDTO.self, from: data)
    } catch {
      throw SpotifyError.decodingFailed(error.localizedDescription)
    }
    guard let refresh = decoded.refresh_token ?? fallbackRefreshToken, !refresh.isEmpty else {
      throw SpotifyError.decodingFailed("Missing refresh_token in response")
    }
    return SpotifyTokens(
      accessToken: decoded.access_token,
      refreshToken: refresh,
      expiresAt: now().addingTimeInterval(TimeInterval(decoded.expires_in))
    )
  }

  private func mapAPIError(statusCode: Int, data: Data) -> SpotifyError {
    let envelope = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data)
    let reason = envelope?.error.reason ?? ""
    let message = envelope?.error.message ?? ""
    switch statusCode {
    case 401:
      return .unauthorized
    case 403:
      if reason == "PREMIUM_REQUIRED" || message.localizedCaseInsensitiveContains("premium") {
        return .premiumRequired
      }
      if reason == "VOLUME_CONTROL_DISALLOW" {
        return .volumeUnsupported
      }
      return .httpError(statusCode: statusCode, message: message.isEmpty ? "Forbidden" : message)
    case 404:
      if reason == "NO_ACTIVE_DEVICE" || message.localizedCaseInsensitiveContains("no active device") {
        return .noActiveDevice
      }
      return .noActiveDevice
    case 429:
      return .rateLimited
    default:
      return .httpError(statusCode: statusCode, message: message.isEmpty ? "Request failed" : message)
    }
  }

  static func decodePlaybackState(data: Data) throws -> SpotifyPlaybackState {
    let dto: PlaybackStateDTO
    do {
      dto = try JSONDecoder().decode(PlaybackStateDTO.self, from: data)
    } catch {
      throw SpotifyError.decodingFailed(error.localizedDescription)
    }
    let artists = dto.item?.artists?.compactMap(\.name).joined(separator: ", ")
    return SpotifyPlaybackState(
      isPlaying: dto.is_playing ?? false,
      trackName: dto.item?.name,
      artistName: (artists?.isEmpty == true) ? nil : artists,
      albumName: dto.item?.album?.name,
      deviceName: dto.device?.name,
      volumePercent: dto.device?.volume_percent,
      supportsVolume: dto.device?.supports_volume ?? true,
      progressMs: dto.progress_ms,
      durationMs: dto.item?.duration_ms,
      shuffleState: dto.shuffle_state,
      repeatState: dto.repeat_state.flatMap { SpotifyRepeatMode(rawValue: $0) }
    )
  }

  static func decodePlaylists(data: Data) throws -> [SpotifyPlaylist] {
    let dto: PlaylistsResponseDTO
    do {
      dto = try JSONDecoder().decode(PlaylistsResponseDTO.self, from: data)
    } catch {
      throw SpotifyError.decodingFailed(error.localizedDescription)
    }
    return (dto.items ?? []).compactMap { item in
      guard let id = item.id, let uri = item.uri, let name = item.name else { return nil }
      let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }
      return SpotifyPlaylist(id: id, uri: uri, name: trimmed, trackCount: item.tracks?.total)
    }
  }
}

// MARK: - DTOs

private struct PlayContextBody: Encodable {
  let context_uri: String
}

private struct PlaylistsResponseDTO: Decodable {
  struct TracksRef: Decodable {
    let total: Int?
  }
  struct PlaylistItem: Decodable {
    let id: String?
    let uri: String?
    let name: String?
    let tracks: TracksRef?
  }
  let items: [PlaylistItem]?
}

private struct TokenResponseDTO: Decodable {
  let access_token: String
  let refresh_token: String?
  let expires_in: Int
}

private struct TokenErrorEnvelope: Decodable {
  let error: String?
  let error_description: String?
}

private struct APIErrorEnvelope: Decodable {
  struct Inner: Decodable {
    let status: Int?
    let message: String?
    let reason: String?
  }
  let error: Inner
}

private struct PlaybackStateDTO: Decodable {
  struct Device: Decodable {
    let name: String?
    let volume_percent: Int?
    let supports_volume: Bool?
  }
  struct Artist: Decodable {
    let name: String?
  }
  struct Album: Decodable {
    let name: String?
  }
  struct Item: Decodable {
    let name: String?
    let duration_ms: Int?
    let artists: [Artist]?
    let album: Album?
  }
  let is_playing: Bool?
  let progress_ms: Int?
  let shuffle_state: Bool?
  let repeat_state: String?
  let device: Device?
  let item: Item?
}
