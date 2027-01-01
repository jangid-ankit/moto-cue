import SwiftUI

/// Ultra-lean primary riding surface.
/// High-frequency sources (`telemetry`, `honda`, `stt.micMeter`, `llm.downloader`)
/// are strictly observed inside leaf subviews so 5 Hz OBD2 and 10 Hz audio ticks
/// never re-render the conversation feed or action dock.
struct LeanRideView: View {
  let app: AppContainer
  let stt: STTSession
  let llm: LLMSession
  let tts: TTSSession
  let honda: HondaBTUStore
  let telemetry: TelemetryStore
  let rideVoice: RideVoiceCoordinator
  let onOpenLiveConsole: () -> Void
  let onOpenDeveloperLab: () -> Void
  let onOpenSetup: () -> Void

  @Environment(\.colorScheme) private var colorScheme
  @State private var showSettingsSheet = false
  @State private var showSystemPromptSheet = false

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    NavigationStack {
      VStack(spacing: 10) {
        CompactBikeHeaderView(
          honda: honda,
          telemetry: telemetry,
          rideVoice: rideVoice
        )

        GlanceTelemetryStrip(telemetry: telemetry, displayClock: telemetry.displayClock)

        FirstRunDownloadBanner(
          app: app,
          stt: stt,
          llm: llm,
          tts: tts,
          downloader: llm.downloader
        )

        LeanMicActivityBar(stt: stt)

        LeanTurnListView(
          stt: stt,
          llm: llm,
          tts: tts,
          rideVoice: rideVoice
        )

        RideActionDock(
          app: app,
          stt: stt,
          llm: llm,
          tts: tts,
          downloader: llm.downloader,
          rideVoice: rideVoice
        )
      }
      .padding(.horizontal)
      .padding(.bottom, 8)
      .background(theme.canvasBackground.ignoresSafeArea())
      .navigationTitle("Ride")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button {
            onOpenLiveConsole()
          } label: {
            Image(systemName: "speedometer")
          }
          .accessibilityLabel("Open landscape live console")

          Button {
            showSettingsSheet = true
          } label: {
            Image(systemName: "gearshape")
          }
          .accessibilityLabel("Voice and compute settings")

          Button {
            showSystemPromptSheet = true
          } label: {
            Image(systemName: "text.bubble")
          }
          .accessibilityLabel("System prompt")

          LeanRideOverflowMenu(
            app: app,
            stt: stt,
            llm: llm,
            tts: tts,
            onOpenDeveloperLab: onOpenDeveloperLab,
            onOpenSetup: onOpenSetup
          )
        }
      }
      .sheet(isPresented: $showSettingsSheet) {
        VoiceAndComputeSettingsSheet(
          app: app,
          stt: stt,
          llm: llm,
          tts: tts,
          rideVoice: rideVoice
        )
      }
      .sheet(isPresented: $showSystemPromptSheet) {
        SystemPromptSheet(llm: llm, stt: stt)
      }
    }
  }
}

// MARK: - Toolbar Overflow Menu (Leaf Observer)

private struct LeanRideOverflowMenu: View {
  @ObservedObject var app: AppContainer
  @ObservedObject var stt: STTSession
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  let onOpenDeveloperLab: () -> Void
  let onOpenSetup: () -> Void

  private var cannotClear: Bool {
    llm.isGenerating
      || app.isAnyLoading
      || (llm.pipelineTurns.isEmpty
          && llm.streamingText.isEmpty
          && stt.lines.isEmpty
          && stt.liveText.isEmpty)
  }

  var body: some View {
    Menu {
      Button {
        llm.copyPipelineMarkdownReport(stt: stt, tts: tts)
      } label: {
        Label("Copy MD Report", systemImage: "doc.on.doc")
      }
      .disabled(llm.pipelineTurns.isEmpty)

      Button(role: .destructive) {
        stt.clearTranscript()
        stt.resetGateStats()
        Task { await llm.resetConversation() }
      } label: {
        Label("Clear Conversation", systemImage: "trash")
      }
      .disabled(cannotClear)

      Divider()

      Button {
        onOpenSetup()
      } label: {
        Label("Setup Checklist", systemImage: "checklist")
      }

      Button {
        onOpenDeveloperLab()
      } label: {
        Label("Open Developer Lab", systemImage: "slider.horizontal.3")
      }
    } label: {
      Image(systemName: "ellipsis.circle")
    }
    .accessibilityLabel("More actions")
  }
}

// MARK: - Top Status Pill (Isolated Leaf Observers)

private struct CompactBikeHeaderView: View {
  let honda: HondaBTUStore
  let telemetry: TelemetryStore
  let rideVoice: RideVoiceCoordinator
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    VStack(spacing: 6) {
      HStack(spacing: 6) {
        CompactHondaPill(honda: honda)
        CompactOBD2Pill(telemetry: telemetry, displayClock: telemetry.displayClock)
        Spacer(minLength: 4)
        CompactVoicePhasePill(rideVoice: rideVoice)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(theme.surfaceSubtle, in: Capsule())
      .overlay(Capsule().stroke(theme.border, lineWidth: 0.75))

      CompactBikeStatusBanner(honda: honda, telemetry: telemetry)
    }
  }
}

private struct CompactHondaPill: View {
  @ObservedObject var honda: HondaBTUStore
  @Environment(\.colorScheme) private var colorScheme

  private var isErrorState: Bool {
    let s = honda.snapshot.state
    if s == "Bluetooth permission denied" || s == "Bluetooth is turned off" || s == "Bluetooth unavailable" {
      return true
    }
    return s.contains(" · ") && !s.localizedCaseInsensitiveContains("reconnect")
  }

  private func dotColor(theme: AppTheme) -> Color {
    if honda.snapshot.isReady { return theme.success }
    if honda.snapshot.isConnected { return theme.accentBlue }
    if isErrorState { return theme.danger }
    if honda.snapshot.enabled { return theme.warning }
    return theme.textTertiary
  }

  private var shortStatus: String {
    if honda.snapshot.isReady { return "Ready" }
    if honda.snapshot.canRequestMode { return "Mode?" }
    let s = honda.snapshot.state
    switch s {
    case "Off": return "Off"
    case "Bluetooth permission denied": return "No Perm"
    case "Bluetooth is turned off", "Bluetooth unavailable": return "BT Off"
    case "Scanning": return "Scan…"
    case "Connecting": return "Conn…"
    case "Discovering services": return "Setup…"
    case "Authenticating": return "Auth…"
    case "Setting up buttons": return "Pairing…"
    case "Requesting phone mode": return "Mode…"
    default:
      if s.hasPrefix("Registering") { return "Pairing…" }
      if s.localizedCaseInsensitiveContains("reconnect") { return "Reconn…" }
      if s.contains(" · ") { return "Error" }
      return s
    }
  }

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    Button {
      if honda.snapshot.canRequestMode && !honda.snapshot.isReady {
        honda.requestPhoneMode()
      } else {
        honda.setEnabled(!honda.snapshot.enabled)
      }
    } label: {
      HStack(spacing: 5) {
        Circle()
          .fill(dotColor(theme: theme))
          .frame(width: 8, height: 8)
        Text("Bike")
          .font(.caption2.bold())
          .foregroundStyle(theme.textPrimary)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
        Text(shortStatus)
          .font(.caption2)
          .foregroundStyle(isErrorState ? theme.danger : theme.textSecondary)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .background(theme.surface, in: Capsule())
      .overlay(Capsule().stroke(theme.border.opacity(0.8), lineWidth: 0.5))
    }
    .buttonStyle(.plain)
    .accessibilityHint(honda.snapshot.canRequestMode && !honda.snapshot.isReady ? "Requests phone mode on the bike" : "Toggles Honda handlebar switch connection")
  }
}

private struct CompactBikeStatusBanner: View {
  @ObservedObject var honda: HondaBTUStore
  @ObservedObject var telemetry: TelemetryStore
  @Environment(\.colorScheme) private var colorScheme

  private enum BannerTone {
    case progress
    case warning
  }

  private struct BannerContent: Equatable {
    let text: String
    let tone: BannerTone
    let actionTitle: String
    let actionKind: ActionKind

    enum ActionKind: Equatable {
      case requestHondaMode
      case cancelHonda
      case cancelOBD2Connect
      case stopOBD2Scan
      case cancelOBD2Reconnect
    }
  }

  private var bannerContent: BannerContent? {
    let hs = honda.snapshot
    if !hs.isReady {
      if hs.canRequestMode {
        return BannerContent(
          text: "Bike · Ready for Phone Mode",
          tone: .warning,
          actionTitle: "Mode",
          actionKind: .requestHondaMode
        )
      }
      let isError = hs.state == "Bluetooth permission denied"
        || hs.state == "Bluetooth is turned off"
        || hs.state == "Bluetooth unavailable"
        || (hs.state.contains(" · ") && !hs.state.localizedCaseInsensitiveContains("reconnect"))
      if hs.enabled && hs.state != "Off" && !isError {
        return BannerContent(
          text: "Bike · \(hs.state)…",
          tone: .progress,
          actionTitle: "Cancel",
          actionKind: .cancelHonda
        )
      }
    }

    if telemetry.connectedDeviceId == nil {
      if telemetry.connectingDeviceId != nil {
        return BannerContent(
          text: "ECU · \(telemetry.statusMessage)",
          tone: .progress,
          actionTitle: "Cancel",
          actionKind: .cancelOBD2Connect
        )
      }
      if telemetry.reconnecting {
        return BannerContent(
          text: "ECU · \(telemetry.statusMessage)",
          tone: .progress,
          actionTitle: "Cancel",
          actionKind: .cancelOBD2Reconnect
        )
      }
      if telemetry.isScanning {
        return BannerContent(
          text: "ECU · Scanning for adapter…",
          tone: .progress,
          actionTitle: "Stop",
          actionKind: .stopOBD2Scan
        )
      }
    }

    return nil
  }

  private func runAction(_ kind: BannerContent.ActionKind) {
    switch kind {
    case .requestHondaMode:
      honda.requestPhoneMode()
    case .cancelHonda:
      honda.setEnabled(false)
    case .cancelOBD2Connect:
      telemetry.cancelConnect()
    case .stopOBD2Scan:
      telemetry.stopScan()
    case .cancelOBD2Reconnect:
      telemetry.disconnect()
    }
  }

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    Group {
      if let content = bannerContent {
        let accent: Color = content.tone == .warning ? theme.warning : theme.accentBlue
        HStack(spacing: 8) {
          switch content.tone {
          case .progress:
            ProgressView()
              .controlSize(.mini)
              .tint(accent)
          case .warning:
            Image(systemName: "hand.tap.fill")
              .font(.caption2)
              .foregroundStyle(accent)
          }

          Text(content.text)
            .font(.caption2)
            .foregroundStyle(theme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

          Button(content.actionTitle) {
            runAction(content.actionKind)
          }
          .font(.caption2.bold())
          .foregroundStyle(accent)
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(accent.opacity(0.14), in: Capsule())
          .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(accent.opacity(0.28), lineWidth: 0.75)
        )
        .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
    .animation(.easeInOut(duration: 0.2), value: bannerContent)
  }
}

private struct CompactOBD2Pill: View {
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject var displayClock: TelemetryDisplayClock
  @Environment(\.colorScheme) private var colorScheme

  private var isErrorState: Bool {
    guard telemetry.connectedDeviceId == nil,
          let err = telemetry.errorMessage, !err.isEmpty else { return false }
    return telemetry.connectingDeviceId == nil && !telemetry.reconnecting && !telemetry.isScanning
  }

  private func dotColor(theme: AppTheme) -> Color {
    if telemetry.connectedDeviceId != nil { return theme.success }
    if isErrorState { return theme.danger }
    if telemetry.connectingDeviceId != nil || telemetry.reconnecting || telemetry.isScanning {
      return theme.warning
    }
    return theme.textTertiary
  }

  private var shortStatus: String {
    if telemetry.connectedDeviceId != nil {
      return telemetry.isMockMode ? "Mock" : String(format: "%.1f Hz", telemetry.sweepHz)
    }
    if telemetry.connectingDeviceId != nil { return "Conn…" }
    if telemetry.reconnecting { return "Reconn…" }
    if telemetry.isScanning { return "Scan…" }
    if let err = telemetry.errorMessage, !err.isEmpty {
      if err == "Bluetooth permission denied" { return "No Perm" }
      if err == "Bluetooth is turned off" || err == "Bluetooth unavailable" || err == "Bluetooth is unavailable" {
        return "BT Off"
      }
      return "Error"
    }
    return telemetry.lastAdapter != nil ? "Tap" : "Off"
  }

  var body: some View {
    let _ = displayClock.tick
    let theme = AppTheme.make(for: colorScheme)
    Button {
      if telemetry.connectingDeviceId != nil {
        telemetry.cancelConnect()
      } else if telemetry.connectedDeviceId != nil {
        telemetry.disconnect()
      } else if telemetry.isScanning {
        telemetry.stopScan()
      } else if telemetry.lastAdapter != nil {
        telemetry.reconnectLastAdapter()
      } else {
        telemetry.startScan()
      }
    } label: {
      HStack(spacing: 5) {
        Circle()
          .fill(dotColor(theme: theme))
          .frame(width: 8, height: 8)
        Text("ECU")
          .font(.caption2.bold())
          .foregroundStyle(theme.textPrimary)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
        Text(shortStatus)
          .font(.caption2)
          .foregroundStyle(isErrorState ? theme.danger : theme.textSecondary)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .background(theme.surface, in: Capsule())
      .overlay(Capsule().stroke(theme.border.opacity(0.8), lineWidth: 0.5))
    }
    .buttonStyle(.plain)
    .accessibilityHint("Connects, disconnects, or stops scanning for the ECU OBD2 adapter")
  }
}

private struct CompactVoicePhasePill: View {
  @ObservedObject var rideVoice: RideVoiceCoordinator
  @Environment(\.colorScheme) private var colorScheme

  private func tintColor(theme: AppTheme) -> Color {
    switch rideVoice.ridePhase {
    case .listeningGated, .listeningTurn, .listeningFollowUp:
      return theme.accentBlue
    case .entReady:
      return theme.success
    case .speaking, .thinking, .activatingAudio, .arming, .waitingBikeReconnect:
      return theme.warning
    case .off:
      return theme.textSecondary
    }
  }

  private var shortLabel: String {
    switch rideVoice.ridePhase {
    case .off:
      return rideVoice.audioEngineMode == .entOnDemand ? "ENT Off" : "Off"
    case .listeningGated:
      return "Gated"
    case .listeningFollowUp:
      return "Follow-Up 8s"
    case .waitingBikeReconnect:
      return "Wait Bike"
    default:
      return rideVoice.ridePhase.displayLabel
    }
  }

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    let tint = tintColor(theme: theme)
    HStack(spacing: 4) {
      Image(systemName: rideVoice.isRideVoiceArmed ? "waveform.circle.fill" : "waveform.circle")
        .foregroundStyle(tint)
        .font(.caption)
      Text(shortLabel)
        .font(.caption2.bold())
        .foregroundStyle(rideVoice.isRideVoiceArmed ? theme.textPrimary : theme.textSecondary)
        .lineLimit(1)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 5)
    .background(tint.opacity(rideVoice.isRideVoiceArmed ? 0.16 : 0.10), in: Capsule())
  }
}

// MARK: - Glanceable 5 Hz Telemetry Strip (Leaf Observer)

private struct GlanceTelemetryStrip: View {
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject var displayClock: TelemetryDisplayClock
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let _ = displayClock.tick
    let theme = AppTheme.make(for: colorScheme)
    if telemetry.connectedDeviceId != nil {
      let rpmText = telemetry.metrics[0x0C]?.numericValue.map { "\(Int($0.rounded()))" } ?? "—"
      let speedText = telemetry.metrics[0x0D]?.numericValue.map { "\(Int($0.rounded()))" } ?? "—"
      let oilText = telemetry.metrics[0x5C]?.numericValue.map { "\(Int($0.rounded()))°" } ?? "—"
      let fuelText = String(format: "%.1fL", telemetry.fuelTank.remainingL)
      let rangeKm = LiveContextSnapshot.estimateConservativeRangeKm(
        remainingL: telemetry.fuelTank.remainingL,
        avgKmpl: telemetry.activeRide?.avgKmpl ?? 35.0,
        reserveL: telemetry.fuelTank.reserveL
      )

      VStack(spacing: 4) {
        HStack(spacing: 8) {
          GlanceCell(label: "RPM", value: rpmText)
          Divider().frame(height: 32)
          GlanceCell(label: "km/h", value: speedText)
          Divider().frame(height: 32)
          GlanceCell(label: "Oil °C", value: oilText)
          Divider().frame(height: 32)
          GlanceCell(
            label: rangeKm.map { "Fuel · ~\($0) km" } ?? "Fuel L",
            value: fuelText
          )
        }
        if telemetry.isRecording {
          HStack(spacing: 4) {
            Spacer()
            Label("REC", systemImage: "record.circle.fill")
              .font(.caption2.bold())
              .foregroundStyle(theme.danger)
          }
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      .background(theme.surface, in: RoundedRectangle(cornerRadius: 14))
      .overlay(RoundedRectangle(cornerRadius: 14).stroke(theme.border, lineWidth: 0.75))
      .onAppear { telemetry.beginTelemetryDisplay() }
      .onDisappear { telemetry.endTelemetryDisplay() }
    }
  }
}

private struct GlanceCell: View {
  let label: String
  let value: String
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    VStack(spacing: 2) {
      Text(value)
        .font(.title3.weight(.bold).monospacedDigit())
        .foregroundStyle(theme.textPrimary)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
      Text(label)
        .font(.caption2)
        .foregroundStyle(theme.textSecondary)
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity)
  }
}

// MARK: - First-Run Setup Banner (Leaf Observer)

private struct FirstRunDownloadBanner: View {
  @ObservedObject var app: AppContainer
  @ObservedObject var stt: STTSession
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  @ObservedObject var downloader: GGUFDownloader
  @Environment(\.colorScheme) private var colorScheme

  private var shouldShow: Bool {
    guard !app.isStackReady else { return false }
    return app.hasMissingRequiredAssets
      || app.isPreparingStack
      || downloader.isDownloading
      || app.prepareError != nil
  }

  private var activeProgress: Double? {
    if downloader.isDownloading { return downloader.progress }
    if let p = stt.downloadProgress { return p }
    if let p = tts.downloadProgress { return p }
    return nil
  }

  private var activeDetail: String {
    if downloader.isDownloading { return downloader.statusMessage }
    if stt.isLoading && stt.downloadProgress != nil { return stt.status }
    if tts.isLoading && tts.downloadProgress != nil { return tts.status }
    if app.isPreparingStack {
      return app.prepareStatus.isEmpty ? "Loading voice stack…" : app.prepareStatus
    }
    if let err = app.prepareError { return err }
    return app.missingAssetsSummary.isEmpty
      ? "Download required on-device models to start Ride Voice."
      : "Missing: \(app.missingAssetsSummary)"
  }

  var body: some View {
    if shouldShow {
      let theme = AppTheme.make(for: colorScheme)
      let iconName: String = app.prepareError != nil
        ? "exclamationmark.triangle.fill"
        : (app.isPreparingStack ? "arrow.down.circle.fill" : "square.and.arrow.down")

      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Image(systemName: iconName)
            .foregroundStyle(app.prepareError != nil ? theme.danger : theme.accentBlue)
          Text(app.isPreparingStack ? "Preparing Voice Stack…" : "Download Voice Stack (~1.2 GB)")
            .font(.subheadline.bold())
            .foregroundStyle(theme.textPrimary)
          Spacer()
        }

        Text(activeDetail)
          .font(.caption)
          .foregroundStyle(app.prepareError != nil ? theme.danger : theme.textSecondary)
          .lineLimit(2)

        if app.isPreparingStack || downloader.isDownloading || stt.downloadProgress != nil || tts.downloadProgress != nil {
          if let progress = activeProgress, progress > 0 {
            ProgressView(value: min(1, max(0, progress)))
              .tint(theme.accentBlue)
          } else {
            ProgressView()
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }

        HStack {
          Spacer()
          if downloader.isDownloading {
            Button("Cancel", role: .cancel) {
              downloader.cancel()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
          } else {
            Button(app.prepareError != nil ? "Retry Download" : "Download & Prepare") {
              Task { await app.downloadAndPrepareAll() }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))
            .disabled(app.isAnyLoading)
          }
        }
      }
      .padding(12)
      .background(theme.surface, in: RoundedRectangle(cornerRadius: 14))
      .overlay(RoundedRectangle(cornerRadius: 14).stroke(theme.border, lineWidth: 0.75))
    }
  }
}

// MARK: - Mic Activity Strip (Isolates MicMeterBarView)

private struct LeanMicActivityBar: View {
  @ObservedObject var stt: STTSession

  var body: some View {
    if stt.isRecording {
      MicMeterBarView(
        meter: stt.micMeter,
        isMicMuted: stt.isMicMuted,
        gateMode: stt.micGateMode
      )
      .padding(.horizontal, 4)
    }
  }
}

// MARK: - Minimal Conversation Feed

private struct LeanTurnListView: View {
  @ObservedObject var stt: STTSession
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  @ObservedObject var rideVoice: RideVoiceCoordinator
  @Environment(\.colorScheme) private var colorScheme

  @AppStorage("ui.showTimingDetails") private var showTimingDetails: Bool = false

  private var emptyStateMessage: String {
    if !rideVoice.isRideVoiceArmed {
      return "Tap Start Ride Voice below, then ask about RPM, speed, oil temp, fuel range, or your last ride."
    }
    switch rideVoice.ridePhase {
    case .entReady:
      return "Tap Ask (ENT) below or press the handlebar switch to ask a question."
    case .waitingBikeReconnect:
      return "Waiting for Honda BTU to reconnect. Tap Stop Ride Voice to end this session."
    case .listeningGated:
      return "Listening for your voice. Ask about RPM, speed, oil temp, fuel range, or your last ride."
    default:
      return rideVoice.statusBanner
    }
  }

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 10) {
        if llm.pipelineTurns.isEmpty && !llm.isGenerating && !(stt.isRecording && !stt.liveText.isEmpty) {
          VStack(spacing: 6) {
            Image(systemName: "waveform")
              .font(.title2)
              .foregroundStyle(theme.textSecondary.opacity(0.75))
            Text(rideVoice.isRideVoiceArmed ? rideVoice.statusBanner : "Ready to ride")
              .font(.headline)
              .foregroundStyle(theme.textSecondary)
              .multilineTextAlignment(.center)
            Text(emptyStateMessage)
              .font(.callout)
              .foregroundStyle(theme.textTertiary)
              .multilineTextAlignment(.center)
          }
          .frame(maxWidth: .infinity)
          .padding(.top, 48)
          .padding(.horizontal, 20)
        }

        if stt.isRecording && !stt.liveText.isEmpty {
          Text(stt.liveText)
            .font(.callout.italic())
            .foregroundStyle(theme.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(theme.liveDraftBg, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.accentBlue.opacity(0.35), lineWidth: 0.75))
        }

        if llm.isGenerating {
          VStack(alignment: .leading, spacing: 4) {
            Text(tts.isReady ? "Speaking…" : "Answering…")
              .font(.caption2.bold())
              .foregroundStyle(theme.success)
            Text(llm.streamingText.isEmpty ? "…" : llm.streamingText)
              .font(.body)
              .foregroundStyle(theme.textPrimary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .background(theme.assistantTurnBg, in: RoundedRectangle(cornerRadius: 12))
          .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.success.opacity(0.35), lineWidth: 0.75))
        }

        ForEach(llm.pipelineTurns.reversed()) { turn in
          VStack(alignment: .leading, spacing: 6) {
            Text(turn.query)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(theme.textSecondary)
            Text(turn.responseText)
              .font(.body)
              .foregroundStyle(theme.textPrimary)
            HStack(spacing: 8) {
              if let ttfa = turn.totalToFirstAudioMs {
                Text(String(format: "TTFA %.0f ms", ttfa))
                  .bold()
                  .foregroundStyle(ttfa <= 600 ? theme.success : (ttfa <= 1000 ? theme.warning : theme.danger))
              } else {
                Text(String(format: "E2E %.0f ms", turn.totalToFirstSentenceMs))
                  .bold()
                  .foregroundStyle(
                    turn.totalToFirstSentenceMs <= 600
                      ? theme.success
                      : (turn.totalToFirstSentenceMs <= 1000 ? theme.warning : theme.danger)
                  )
              }
              if turn.usedFastPath {
                Text(turn.computeTag.contains("silent") ? "Fast-Path · Silent" : "Fast-Path")
              } else if showTimingDetails {
                Text(String(format: "STT %.0f", turn.sttLatencyMs))
                Text(String(format: "TTFT %.0f", turn.llmTTFTMs))
                Text(String(format: "%.1f tok/s", turn.tokPerSec))
              }
              if showTimingDetails {
                Text(String(format: "%.0f MB", turn.combinedMemoryMB))
              }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(theme.textSecondary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .background(theme.userTurnBg, in: RoundedRectangle(cornerRadius: 14))
          .overlay(RoundedRectangle(cornerRadius: 14).stroke(theme.border, lineWidth: 0.75))
        }
      }
      .padding(.vertical, 4)
    }
  }
}

// MARK: - Glove-Friendly Action Dock

private struct RideActionDock: View {
  @ObservedObject var app: AppContainer
  @ObservedObject var stt: STTSession
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  @ObservedObject var downloader: GGUFDownloader
  @ObservedObject var rideVoice: RideVoiceCoordinator
  @Environment(\.colorScheme) private var colorScheme

  private var isListeningActive: Bool {
    switch rideVoice.ridePhase {
    case .listeningGated, .listeningTurn, .listeningFollowUp:
      return true
    default:
      return false
    }
  }

  private func primaryTint(theme: AppTheme) -> Color {
    if !rideVoice.isRideVoiceArmed { return theme.success }
    return isListeningActive ? theme.accentBlue : theme.danger
  }

  private var hasStopSpeakingButton: Bool {
    llm.isGenerating || tts.isSpeaking
  }

  private var primaryLabel: String {
    if !rideVoice.isRideVoiceArmed { return "Start Ride Voice" }
    if rideVoice.ridePhase == .listeningFollowUp {
      return hasStopSpeakingButton ? "End · 8s" : "Follow-Up · Stop"
    }
    return hasStopSpeakingButton ? "Stop" : "Stop Ride Voice"
  }

  private var isPrimaryDisabled: Bool {
    if app.isAnyLoading { return true }
    if rideVoice.isRideVoiceArmed { return false }
    return llm.selectedBackend.requiresDownload && !downloader.isPresent(llm.selectedBackend)
  }

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    HStack(spacing: 8) {
      Button {
        rideVoice.toggleRideVoice()
      } label: {
        HStack(spacing: 6) {
          if app.isAnyLoading {
            ProgressView()
              .tint(isPrimaryDisabled ? theme.disabledForeground : theme.filledActionForeground)
          } else {
            Image(systemName: rideVoice.isRideVoiceArmed ? "stop.circle.fill" : "play.circle.fill")
              .font(.title3)
          }
          Text(app.isAnyLoading ? "Preparing…" : primaryLabel)
            .font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
      }
      .buttonStyle(CrispProminentButtonStyle(tint: primaryTint(theme: theme), compact: true, cornerRadius: 12))
      .disabled(isPrimaryDisabled)

      secondaryActionButton(theme: theme)

      if hasStopSpeakingButton {
        Button(role: .destructive) {
          llm.cancelGeneration()
          Task { await tts.stopSpeaking() }
          stt.setMuted(false)
        } label: {
          Image(systemName: "speaker.slash.fill")
            .font(.title3)
            .frame(minWidth: 48, minHeight: 56)
        }
        .buttonStyle(CrispProminentButtonStyle(tint: theme.danger, compact: true, cornerRadius: 12))
        .accessibilityLabel("Stop speaking")
      }
    }
  }

  @ViewBuilder
  private func secondaryActionButton(theme: AppTheme) -> some View {
    if rideVoice.audioEngineMode == .entOnDemand && rideVoice.isRideVoiceArmed {
      let isWaitingBike = rideVoice.ridePhase == .waitingBikeReconnect
      let isEntReady = rideVoice.ridePhase == .entReady
      Button {
        rideVoice.triggerEntTap()
      } label: {
        Label(
          isEntReady ? "Ask (ENT)" : (isWaitingBike ? "Wait Bike" : "Cancel"),
          systemImage: isEntReady
            ? "mic.badge.plus"
            : (isWaitingBike ? "antenna.radiowaves.left.and.right" : "xmark.circle.fill")
        )
        .font(.subheadline.bold())
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(minHeight: 56)
        .padding(.horizontal, 4)
      }
      .buttonStyle(CrispProminentButtonStyle(
        tint: isEntReady ? theme.accentBlue : theme.warning,
        compact: true,
        cornerRadius: 12
      ))
      .disabled(isWaitingBike)
    } else if rideVoice.audioEngineMode == .alwaysOnGated && rideVoice.isRideVoiceArmed {
      Button {
        stt.setMuted(!stt.isMicMuted)
      } label: {
        Label(
          stt.isMicMuted ? "Unmute" : "Mute",
          systemImage: stt.isMicMuted ? "mic.slash.fill" : "mic.fill"
        )
        .font(.subheadline.bold())
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(minHeight: 56)
        .padding(.horizontal, 4)
      }
      .buttonStyle(CrispProminentButtonStyle(
        tint: stt.isMicMuted ? theme.warning : theme.surfaceSubtle,
        foreground: stt.isMicMuted ? theme.filledActionForeground : theme.textPrimary,
        borderColor: stt.isMicMuted ? nil : theme.border,
        compact: true,
        cornerRadius: 12
      ))
    } else if !rideVoice.isRideVoiceArmed && rideVoice.audioEngineMode == .alwaysOnGated {
      Button {
        Task { await rideVoice.toggleForegroundVoiceAgent() }
      } label: {
        Label(
          stt.isRecording ? "Pause" : "Mic Only",
          systemImage: stt.isRecording ? "pause.circle.fill" : "mic.circle.fill"
        )
        .font(.subheadline.bold())
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(minHeight: 56)
        .padding(.horizontal, 4)
      }
      .buttonStyle(CrispProminentButtonStyle(
        tint: stt.isRecording ? theme.warning : theme.accentBlue,
        compact: true,
        cornerRadius: 12
      ))
      .disabled(app.isAnyLoading)
    }
  }
}
