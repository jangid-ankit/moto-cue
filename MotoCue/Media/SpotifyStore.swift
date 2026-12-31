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
  @Published private(set) var isConnected: Bool = false
  @Published private(set) var isAuthenticating: Bool = false
  @Published private(set) var statusMessage: String = "Not connected"
  @Published private(set) var lastPlaybackState: SpotifyPlaybackState?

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
    isConnected = false
    SpotifyKeychain.clearTokens()
    statusMessage = "Disconnected"
  }

  /// Executes a Spotify voice command with automatic token refresh (and a single retry on 401).
  func execute(_ command: SpotifyVoiceCommand) async -> Result<SpotifyPlaybackState?, SpotifyError> {
    guard isConnected else { return .failure(.missingClientID) }
    do {
      let state = try await withValidToken { token in
        try await self.perform(command, accessToken: token)
      }
      if let state {
        lastPlaybackState = state
      }
      return .success(state)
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
  ) async throws -> SpotifyPlaybackState? {
    switch command {
    case .pause:
      try await client.pause(accessToken: accessToken)
      return nil
    case .resume:
      try await client.resume(accessToken: accessToken)
      return nil
    case .next:
      try await client.next(accessToken: accessToken)
      return nil
    case .previous:
      try await client.previous(accessToken: accessToken)
      return nil
    case .nowPlaying:
      return try await client.fetchPlaybackState(accessToken: accessToken)
    case .setVolume(let percent):
      try await client.setVolume(percent: percent, accessToken: accessToken)
      return nil
    case .volumeUp(let step):
      guard let state = try await client.fetchPlaybackState(accessToken: accessToken) else {
        throw SpotifyError.noActiveDevice
      }
      guard state.supportsVolume else {
        throw SpotifyError.volumeUnsupported
      }
      let current = state.volumePercent ?? 50
      try await client.setVolume(percent: min(100, current + step), accessToken: accessToken)
      return nil
    case .volumeDown(let step):
      guard let state = try await client.fetchPlaybackState(accessToken: accessToken) else {
        throw SpotifyError.noActiveDevice
      }
      guard state.supportsVolume else {
        throw SpotifyError.volumeUnsupported
      }
      let current = state.volumePercent ?? 50
      try await client.setVolume(percent: max(0, current - step), accessToken: accessToken)
      return nil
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
