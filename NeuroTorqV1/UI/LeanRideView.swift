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

  @State private var showSettingsSheet = false
  @State private var showSystemPromptSheet = false

  var body: some View {
    NavigationStack {
      VStack(spacing: 10) {
        CompactBikeHeaderView(
          honda: honda,
          telemetry: telemetry,
          rideVoice: rideVoice
        )

        GlanceTelemetryStrip(telemetry: telemetry)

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
          tts: tts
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
            onOpenDeveloperLab: onOpenDeveloperLab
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

  var body: some View {
    HStack(spacing: 6) {
      CompactHondaPill(honda: honda)
      CompactOBD2Pill(telemetry: telemetry)
      Spacer(minLength: 4)
      CompactVoicePhasePill(rideVoice: rideVoice)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(.quaternary.opacity(0.35), in: Capsule())
  }
}

private struct CompactHondaPill: View {
  @ObservedObject var honda: HondaBTUStore

  private var dotColor: Color {
    if honda.snapshot.isReady { return .green }
    if honda.snapshot.isConnected { return .blue }
    if honda.snapshot.enabled { return .orange }
    return .secondary
  }

  private var shortStatus: String {
    if honda.snapshot.isReady { return "Ready" }
    if honda.snapshot.canRequestMode { return "Mode?" }
    if honda.snapshot.state == "Off" { return "Off" }
    if honda.snapshot.state.contains("Reconnect") { return "Reconn…" }
    return honda.snapshot.state
  }

  var body: some View {
    Button {
      if honda.snapshot.canRequestMode && !honda.snapshot.isReady {
        honda.requestPhoneMode()
      } else {
        honda.setEnabled(!honda.snapshot.enabled)
      }
    } label: {
      HStack(spacing: 5) {
        Circle()
          .fill(dotColor)
          .frame(width: 8, height: 8)
        Text("CB350RS")
          .font(.caption2.bold())
        Text(shortStatus)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .background(.background.opacity(0.55), in: Capsule())
    }
    .buttonStyle(.plain)
  }
}

private struct CompactOBD2Pill: View {
  @ObservedObject var telemetry: TelemetryStore

  private var dotColor: Color {
    if telemetry.connectedDeviceId != nil { return .green }
    if telemetry.connectingDeviceId != nil || telemetry.reconnecting { return .orange }
    return .secondary
  }

  private var shortStatus: String {
    if telemetry.connectedDeviceId != nil {
      return telemetry.isMockMode ? "Mock" : String(format: "%.1f Hz", telemetry.sweepHz)
    }
    if telemetry.connectingDeviceId != nil { return "Conn…" }
    if telemetry.reconnecting { return "Reconn…" }
    if telemetry.isScanning { return "Scan…" }
    return telemetry.lastAdapter != nil ? "Tap" : "Off"
  }

  var body: some View {
    Button {
      if telemetry.connectingDeviceId != nil {
        telemetry.cancelConnect()
      } else if telemetry.connectedDeviceId != nil {
        telemetry.disconnect()
      } else if telemetry.lastAdapter != nil {
        telemetry.reconnectLastAdapter()
      } else {
        telemetry.startScan()
      }
    } label: {
      HStack(spacing: 5) {
        Circle()
          .fill(dotColor)
          .frame(width: 8, height: 8)
        Text("OBD2")
          .font(.caption2.bold())
        Text(shortStatus)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .background(.background.opacity(0.55), in: Capsule())
    }
    .buttonStyle(.plain)
  }
}

private struct CompactVoicePhasePill: View {
  @ObservedObject var rideVoice: RideVoiceCoordinator

  private var tintColor: Color {
    switch rideVoice.ridePhase {
    case .listeningGated, .listeningTurn, .listeningFollowUp:
      return .blue
    case .entReady:
      return .green
    case .speaking, .thinking, .activatingAudio, .arming:
      return .orange
    case .waitingBikeReconnect:
      return .yellow
    case .off:
      return .secondary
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
    HStack(spacing: 4) {
      Image(systemName: rideVoice.isRideVoiceArmed ? "waveform.circle.fill" : "waveform.circle")
        .foregroundStyle(tintColor)
        .font(.caption)
      Text(shortLabel)
        .font(.caption2.bold())
        .foregroundStyle(rideVoice.isRideVoiceArmed ? .primary : .secondary)
        .lineLimit(1)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 5)
    .background(tintColor.opacity(rideVoice.isRideVoiceArmed ? 0.16 : 0.12), in: Capsule())
  }
}

// MARK: - Glanceable 5 Hz Telemetry Strip (Leaf Observer)

private struct GlanceTelemetryStrip: View {
  @ObservedObject var telemetry: TelemetryStore

  var body: some View {
    let _ = telemetry.uiTick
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
              .foregroundStyle(.red)
          }
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 14))
      .onAppear { telemetry.beginTelemetryDisplay() }
      .onDisappear { telemetry.endTelemetryDisplay() }
    }
  }
}

private struct GlanceCell: View {
  let label: String
  let value: String

  var body: some View {
    VStack(spacing: 2) {
      Text(value)
        .font(.title3.weight(.bold).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.75)
      Text(label)
        .font(.caption2)
        .foregroundStyle(.secondary)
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
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Image(systemName: app.isPreparingStack ? "arrow.down.circle.fill" : "square.and.arrow.down")
            .foregroundStyle(app.prepareError != nil ? .red : .accentColor)
          Text(app.isPreparingStack ? "Preparing Voice Stack…" : "Download Voice Stack (~1.2 GB)")
            .font(.subheadline.bold())
          Spacer()
        }

        Text(activeDetail)
          .font(.caption)
          .foregroundStyle(app.prepareError != nil ? .red : .secondary)
          .lineLimit(2)

        if app.isPreparingStack || downloader.isDownloading || stt.downloadProgress != nil || tts.downloadProgress != nil {
          if let progress = activeProgress, progress > 0 {
            ProgressView(value: min(1, max(0, progress)))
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
            .buttonStyle(.bordered)
            .controlSize(.small)
          } else {
            Button(app.prepareError != nil ? "Retry Download" : "Download & Prepare") {
              Task { await app.downloadAndPrepareAll() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(app.isPreparingStack)
          }
        }
      }
      .padding(12)
      .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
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

  @AppStorage("ui.showTimingDetails") private var showTimingDetails: Bool = false

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 10) {
        if llm.pipelineTurns.isEmpty && !llm.isGenerating && !(stt.isRecording && !stt.liveText.isEmpty) {
          VStack(spacing: 6) {
            Image(systemName: "waveform")
              .font(.title2)
              .foregroundStyle(.secondary.opacity(0.6))
            Text("Ready to ride")
              .font(.headline)
              .foregroundStyle(.secondary)
            Text("Tap Start Ride Voice below, then ask about RPM, speed, oil temp, fuel range, or your last ride.")
              .font(.callout)
              .foregroundStyle(.tertiary)
              .multilineTextAlignment(.center)
          }
          .frame(maxWidth: .infinity)
          .padding(.top, 48)
          .padding(.horizontal, 20)
        }

        if stt.isRecording && !stt.liveText.isEmpty {
          Text(stt.liveText)
            .font(.callout.italic())
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        }

        if llm.isGenerating {
          VStack(alignment: .leading, spacing: 4) {
            Text(tts.isReady ? "Speaking…" : "Answering…")
              .font(.caption2)
              .foregroundStyle(.secondary)
            Text(llm.streamingText.isEmpty ? "…" : llm.streamingText)
              .font(.body)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .background(.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        }

        ForEach(llm.pipelineTurns.reversed()) { turn in
          VStack(alignment: .leading, spacing: 6) {
            Text(turn.query)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.secondary)
            Text(turn.responseText)
              .font(.body)
            HStack(spacing: 8) {
              if let ttfa = turn.totalToFirstAudioMs {
                Text(String(format: "TTFA %.0f ms", ttfa))
                  .bold()
                  .foregroundStyle(ttfa <= 600 ? .green : (ttfa <= 1000 ? .orange : .red))
              } else {
                Text(String(format: "E2E %.0f ms", turn.totalToFirstSentenceMs))
                  .bold()
                  .foregroundStyle(turn.totalToFirstSentenceMs <= 600 ? .green : .orange)
              }
              if turn.usedFastPath {
                Text("Fast-Path")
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
            .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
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

  private var isListeningActive: Bool {
    switch rideVoice.ridePhase {
    case .listeningGated, .listeningTurn, .listeningFollowUp:
      return true
    default:
      return false
    }
  }

  private var primaryTint: Color {
    if !rideVoice.isRideVoiceArmed { return .green }
    return isListeningActive ? .blue : .red
  }

  private var primaryLabel: String {
    if !rideVoice.isRideVoiceArmed { return "Start Ride Voice" }
    if rideVoice.ridePhase == .listeningFollowUp { return "Follow-Up · Stop" }
    return "Stop Ride Voice"
  }

  private var isPrimaryDisabled: Bool {
    if app.isAnyLoading { return true }
    if rideVoice.isRideVoiceArmed { return false }
    return llm.selectedBackend.requiresDownload && !downloader.isPresent(llm.selectedBackend)
  }

  var body: some View {
    HStack(spacing: 10) {
      Button {
        rideVoice.toggleRideVoice()
      } label: {
        HStack(spacing: 8) {
          if app.isAnyLoading {
            ProgressView()
              .tint(.white)
          } else {
            Image(systemName: rideVoice.isRideVoiceArmed ? "stop.circle.fill" : "figure.motorcycling")
              .font(.title3)
          }
          Text(app.isAnyLoading ? "Preparing…" : primaryLabel)
            .font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
      }
      .buttonStyle(.borderedProminent)
      .tint(primaryTint)
      .disabled(isPrimaryDisabled)

      secondaryActionButton

      if llm.isGenerating || tts.isSpeaking {
        Button(role: .destructive) {
          llm.cancelGeneration()
          Task { await tts.stopSpeaking() }
          stt.setMuted(false)
        } label: {
          Image(systemName: "speaker.slash.fill")
            .font(.title3)
            .frame(minWidth: 52, minHeight: 56)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityLabel("Stop speaking")
      }
    }
  }

  @ViewBuilder
  private var secondaryActionButton: some View {
    if rideVoice.audioEngineMode == .entOnDemand && rideVoice.isRideVoiceArmed {
      Button {
        rideVoice.triggerEntTap()
      } label: {
        Label(
          rideVoice.ridePhase == .entReady ? "Ask (ENT)" : "Cancel",
          systemImage: rideVoice.ridePhase == .entReady ? "mic.badge.plus" : "xmark.circle.fill"
        )
        .font(.subheadline.bold())
        .frame(minHeight: 56)
        .padding(.horizontal, 6)
      }
      .buttonStyle(.borderedProminent)
      .tint(rideVoice.ridePhase == .entReady ? .blue : .orange)
    } else if rideVoice.audioEngineMode == .alwaysOnGated && rideVoice.isRideVoiceArmed {
      Button {
        stt.setMuted(!stt.isMicMuted)
      } label: {
        Label(
          stt.isMicMuted ? "Unmute" : "Mute",
          systemImage: stt.isMicMuted ? "mic.slash.fill" : "mic.fill"
        )
        .font(.subheadline.bold())
        .frame(minHeight: 56)
        .padding(.horizontal, 6)
      }
      .buttonStyle(.borderedProminent)
      .tint(stt.isMicMuted ? .orange : .secondary)
    } else if !rideVoice.isRideVoiceArmed && rideVoice.audioEngineMode == .alwaysOnGated {
      Button {
        Task { await rideVoice.toggleForegroundVoiceAgent() }
      } label: {
        Label(
          stt.isRecording ? "Pause" : "Mic Only",
          systemImage: stt.isRecording ? "pause.circle.fill" : "mic.circle.fill"
        )
        .font(.subheadline.bold())
        .frame(minHeight: 56)
        .padding(.horizontal, 6)
      }
      .buttonStyle(.borderedProminent)
      .tint(stt.isRecording ? .orange : .accentColor)
      .disabled(!stt.isReadyForMic || !llm.isReady || app.isAnyLoading)
    }
  }
}
