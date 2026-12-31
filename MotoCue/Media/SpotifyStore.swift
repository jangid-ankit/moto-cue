import AuthenticationServices
import Foundation
import UIKit

@MainActor
final class SpotifyStore: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
  @Published var clientID: String = "" {
    didSet {
      let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
      SpotifyKeychain.saveClientID(trimmed)
    }
  }
  @Published private(set) var isConnected: Bool = false {
    didSet {
      if oldValue != isConnected {
        onKeytermsContextChanged?()
      }
    }
  }
  @Published private(set) var isAuthenticating: Bool = false
  @Published private(set) var statusMessage: String = "Not connected"
  @Published private(set) var lastPlaybackState: SpotifyPlaybackState?
  @Published private(set) var playlists: [SpotifyPlaylist] = [] {
    didSet {
      if oldValue != playlists {
        onKeytermsContextChanged?()
      }
    }
  }

  /// Fired when connection state or loaded playlists change so STT keyterms stay in sync.
  var onKeytermsContextChanged: (() -> Void)?

  private let client: SpotifyClient
  private var tokens: SpotifyTokens?
  private var activeAuthSession: ASWebAuthenticationSession?
  private var inFlightRefresh: Task<SpotifyTokens, Error>?

  init(client: SpotifyClient = SpotifyClient()) {
    self.client = client
    super.init()
    self.clientID = SpotifyKeychain.loadClientID() ?? ""
    if let saved = SpotifyKeychain.loadTokens() {
      self.tokens = saved
      self.isConnected = true
      self.statusMessage = "Connected"
      Task { [weak self] in
        await self?.refreshPlaylists()
      }
    }
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
      .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
  }

  func connect() async {
    let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedID.isEmpty else {
      statusMessage = SpotifyError.missingClientID.localizedDescription
      return
    }
    guard !isAuthenticating else { return }

    let verifier = SpotifyPKCE.generateCodeVerifier()
    let challenge = SpotifyPKCE.codeChallenge(for: verifier)
    let state = SpotifyPKCE.generateState()
    guard let authURL = SpotifyPKCE.authorizeURL(
      clientID: trimmedID,
      codeChallenge: challenge,
      state: state
    ) else {
      statusMessage = SpotifyError.invalidURL.localizedDescription
      return
    }

    isAuthenticating = true
    statusMessage = "Opening Spotify sign-in…"
    defer {
      isAuthenticating = false
      activeAuthSession = nil
    }

    do {
      let callbackURL = try await startWebAuthSession(url: authURL)
      let code: String
      switch SpotifyPKCE.extractAuthorizationCode(from: callbackURL, expectedState: state) {
      case .success(let authCode):
        code = authCode
      case .failure(let err):
        statusMessage = err.localizedDescription
        return
      }
      statusMessage = "Exchanging token…"
      let newTokens = try await client.exchangeCode(
        clientID: trimmedID,
        code: code,
        codeVerifier: verifier
      )
      saveTokens(newTokens)
      statusMessage = "Connected"
      await refreshPlaylists()
    } catch let err as SpotifyError {
      statusMessage = err.localizedDescription
    } catch {
      let nsError = error as NSError
      if nsError.domain == ASWebAuthenticationSessionErrorDomain,
         nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue
      {
        statusMessage = SpotifyError.authCancelled.localizedDescription
      } else {
        statusMessage = error.localizedDescription
      }
    }
  }

  func disconnect() {
    activeAuthSession?.cancel()
    activeAuthSession = nil
    inFlightRefresh?.cancel()
    inFlightRefresh = nil
    tokens = nil
    lastPlaybackState = nil
    playlists = []
    isConnected = false
    SpotifyKeychain.clearTokens()
    statusMessage = "Disconnected"
  }

  @discardableResult
  func refreshPlaylists() async -> String? {
    guard isConnected else { return SpotifyError.missingClientID.localizedDescription }
    do {
      let fetched = try await withValidToken { token in
        try await self.client.fetchPlaylists(accessToken: token)
      }
      playlists = fetched
      return nil
    } catch let err as SpotifyError {
      statusMessage = err.localizedDescription
      if err == .needsReconnect || err == .unauthorized {
        clearExpiredAuth()
      }
      return err.localizedDescription
    } catch {
      statusMessage = error.localizedDescription
      return error.localizedDescription
    }
  }

  func playPlaylist(_ playlist: SpotifyPlaylist) async -> Result<SpotifyCommandResult, SpotifyError> {
    guard isConnected else { return .failure(.missingClientID) }
    do {
      try await withValidToken { token in
        try await self.client.playPlaylist(uri: playlist.uri, accessToken: token)
      }
      return .success(SpotifyCommandResult(spokenMessage: "Playing \(playlist.name)."))
    } catch let err as SpotifyError {
      statusMessage = err.localizedDescription
      if err == .needsReconnect || err == .unauthorized {
        clearExpiredAuth()
      }
      return .failure(err)
    } catch {
      statusMessage = error.localizedDescription
      return .failure(.httpError(statusCode: 0, message: error.localizedDescription))
    }
  }

  /// Executes a Spotify voice command with automatic token refresh (and a single retry on 401).
  func execute(_ command: SpotifyVoiceCommand) async -> Result<SpotifyCommandResult, SpotifyError> {
    guard isConnected else { return .failure(.missingClientID) }
    do {
      let outcome = try await withValidToken { token in
        try await self.perform(command, accessToken: token)
      }
      if let state = outcome.playbackState {
        lastPlaybackState = state
      }
      return .success(outcome)
    } catch let err as SpotifyError {
      statusMessage = err.localizedDescription
      if err == .needsReconnect || err == .unauthorized {
        clearExpiredAuth()
      }
      return .failure(err)
    } catch {
      statusMessage = error.localizedDescription
      return .failure(.httpError(statusCode: 0, message: error.localizedDescription))
    }
  }

  /// Queries live Spotify playback state so toggling stays accurate even after
  /// external play/pause changes from the phone or helmet. Returns `true` if now playing.
  func togglePlayPause() async -> Result<Bool, SpotifyError> {
    guard isConnected else { return .failure(.missingClientID) }
    do {
      let nowPlaying = try await withValidToken { token -> Bool in
        let state = try await self.client.fetchPlaybackState(accessToken: token)
        if state?.isPlaying == true {
          try await self.client.pause(accessToken: token)
          if let state {
            self.lastPlaybackState = state.with(isPlaying: false)
          }
          return false
        } else {
          try await self.client.resume(accessToken: token)
          if let state {
            self.lastPlaybackState = state.with(isPlaying: true)
          }
          return true
        }
      }
      return .success(nowPlaying)
    } catch let err as SpotifyError {
      statusMessage = err.localizedDescription
      if err == .needsReconnect || err == .unauthorized {
        clearExpiredAuth()
      }
      return .failure(err)
    } catch {
      statusMessage = error.localizedDescription
      return .failure(.httpError(statusCode: 0, message: error.localizedDescription))
    }
  }

  // MARK: - Private

  private func perform(
    _ command: SpotifyVoiceCommand,
    accessToken: String
  ) async throws -> SpotifyCommandResult {
    switch command {
    case .pause:
      try await client.pause(accessToken: accessToken)
      if let prev = lastPlaybackState {
        lastPlaybackState = prev.with(isPlaying: false)
      }
      return SpotifyCommandResult()
    case .resume:
      try await client.resume(accessToken: accessToken)
      if let prev = lastPlaybackState {
        lastPlaybackState = prev.with(isPlaying: true)
      }
      return SpotifyCommandResult()
    case .next:
      try await client.next(accessToken: accessToken)
      return SpotifyCommandResult()
    case .previous:
      try await client.previous(accessToken: accessToken)
      return SpotifyCommandResult()
    case .nowPlaying:
      let state = try await client.fetchPlaybackState(accessToken: accessToken)
      return SpotifyCommandResult(
        playbackState: state,
        spokenMessage: state?.spokenSummary() ?? "Nothing is playing on Spotify."
      )
    case .setVolume(let percent):
      try await client.setVolume(percent: percent, accessToken: accessToken)
      return SpotifyCommandResult()
    case .volumeUp(let step):
      guard let state = try await client.fetchPlaybackState(accessToken: accessToken) else {
        throw SpotifyError.noActiveDevice
      }
      guard state.supportsVolume else {
        throw SpotifyError.volumeUnsupported
      }
      let current = state.volumePercent ?? 50
      try await client.setVolume(percent: min(100, current + step), accessToken: accessToken)
      return SpotifyCommandResult()
    case .volumeDown(let step):
      guard let state = try await client.fetchPlaybackState(accessToken: accessToken) else {
        throw SpotifyError.noActiveDevice
      }
      guard state.supportsVolume else {
        throw SpotifyError.volumeUnsupported
      }
      let current = state.volumePercent ?? 50
      try await client.setVolume(percent: max(0, current - step), accessToken: accessToken)
      return SpotifyCommandResult()
    case .playPlaylist(let query):
      var matched = SpotifyPlaylistMatcher.bestMatch(query: query, in: playlists)
      if matched == nil {
        let fetched = try await client.fetchPlaylists(accessToken: accessToken)
        playlists = fetched
        matched = SpotifyPlaylistMatcher.bestMatch(query: query, in: fetched)
      }
      guard let playlist = matched else {
        throw SpotifyError.playlistNotFound(query: query)
      }
      try await client.playPlaylist(uri: playlist.uri, accessToken: accessToken)
      return SpotifyCommandResult(
        playbackState: nil,
        spokenMessage: "Playing playlist \(playlist.name)."
      )
    case .listPlaylists:
      var list = playlists
      if list.isEmpty {
        list = try await client.fetchPlaylists(accessToken: accessToken)
        playlists = list
      }
      guard !list.isEmpty else {
        return SpotifyCommandResult(spokenMessage: "No playlists found in your Spotify library.")
      }
      let preview = list.prefix(6).map(\.name)
      let extra = list.count - preview.count
      let body: String
      if extra > 0 {
        body = preview.joined(separator: ", ") + ", and \(extra) more"
      } else {
        body = preview.joined(separator: ", ")
      }
      return SpotifyCommandResult(spokenMessage: "Your playlists: \(body).")
    case .setShuffle(let enabled):
      try await client.setShuffle(enabled: enabled, accessToken: accessToken)
      if let prev = lastPlaybackState {
        lastPlaybackState = SpotifyPlaybackState(
          isPlaying: prev.isPlaying,
          trackName: prev.trackName,
          artistName: prev.artistName,
          albumName: prev.albumName,
          deviceName: prev.deviceName,
          volumePercent: prev.volumePercent,
          supportsVolume: prev.supportsVolume,
          progressMs: prev.progressMs,
          durationMs: prev.durationMs,
          shuffleState: enabled,
          repeatState: prev.repeatState
        )
      }
      return SpotifyCommandResult()
    case .setRepeat(let mode):
      try await client.setRepeat(mode: mode, accessToken: accessToken)
      if let prev = lastPlaybackState {
        lastPlaybackState = SpotifyPlaybackState(
          isPlaying: prev.isPlaying,
          trackName: prev.trackName,
          artistName: prev.artistName,
          albumName: prev.albumName,
          deviceName: prev.deviceName,
          volumePercent: prev.volumePercent,
          supportsVolume: prev.supportsVolume,
          progressMs: prev.progressMs,
          durationMs: prev.durationMs,
          shuffleState: prev.shuffleState,
          repeatState: mode
        )
      }
      return SpotifyCommandResult()
    }
  }

  private func withValidToken<T>(
    _ operation: (String) async throws -> T
  ) async throws -> T {
    let token = try await validAccessToken(forceRefresh: false)
    do {
      return try await operation(token)
    } catch SpotifyError.unauthorized {
      let refreshed = try await validAccessToken(forceRefresh: true)
      return try await operation(refreshed)
    }
  }

  private func validAccessToken(forceRefresh: Bool) async throws -> String {
    guard let current = tokens else { throw SpotifyError.needsReconnect }
    if !forceRefresh && !current.isExpiringSoon() {
      return current.accessToken
    }
    let refreshed = try await refreshTokensCoalesced(refreshToken: current.refreshToken)
    return refreshed.accessToken
  }

  private func refreshTokensCoalesced(refreshToken: String) async throws -> SpotifyTokens {
    if let existing = inFlightRefresh {
      return try await existing.value
    }
    let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedID.isEmpty else { throw SpotifyError.missingClientID }
    let apiClient = self.client
    let task = Task<SpotifyTokens, Error> {
      try await apiClient.refreshTokens(clientID: trimmedID, refreshToken: refreshToken)
    }
    inFlightRefresh = task
    defer { inFlightRefresh = nil }
    let updated = try await task.value
    saveTokens(updated)
    return updated
  }

  private func saveTokens(_ newTokens: SpotifyTokens) {
    tokens = newTokens
    isConnected = true
    SpotifyKeychain.saveTokens(newTokens)
  }

  private func clearExpiredAuth() {
    tokens = nil
    lastPlaybackState = nil
    playlists = []
    isConnected = false
    SpotifyKeychain.clearTokens()
  }

  private func startWebAuthSession(url: URL) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      let session = ASWebAuthenticationSession(
        url: url,
        callbackURLScheme: SpotifyPKCE.callbackScheme
      ) { callbackURL, error in
        if let error {
          continuation.resume(throwing: error)
        } else if let callbackURL {
          continuation.resume(returning: callbackURL)
        } else {
          continuation.resume(throwing: SpotifyError.authCancelled)
        }
      }
      session.presentationContextProvider = self
      session.prefersEphemeralWebBrowserSession = false
      self.activeAuthSession = session
      if !session.start() {
        self.activeAuthSession = nil
        continuation.resume(throwing: SpotifyError.authCancelled)
      }
    }
  }
}
