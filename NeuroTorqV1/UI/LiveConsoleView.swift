import SwiftUI

// MARK: - Pure Cluster Math & Helpers (Unit-Testable)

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

// MARK: - OLED Dark / Daylight Cluster Palette

private struct ConsoleClusterPalette {
  let background: Color
  let surface: Color
  let text: Color
  let mutedText: Color
  let divider: Color
  let buttonBorder: Color
  let activeBg: Color
  let primaryBg: Color
  let primaryText: Color
  let recordingBg: Color
  let recordingText: Color
  let rpmBlueLit: Color
  let rpmBlueUnlit: Color
  let rpmAmberLit: Color
  let rpmAmberUnlit: Color
  let rpmRedLit: Color
  let rpmRedUnlit: Color
  let redlineText: Color
  let economyGreen: Color
  let oilHot: Color
  let amber: Color
  let flyover: Color
  let bannerBg: Color
  let bannerText: Color

  static func make(for colorScheme: ColorScheme) -> ConsoleClusterPalette {
    if colorScheme == .dark {
      return ConsoleClusterPalette(
        background: .hex(0x000000),
        surface: .hex(0x0B0D10),
        text: .hex(0xFFFFFF),
        mutedText: .hex(0x9AA3AF),
        divider: .hex(0x262B33),
        buttonBorder: .hex(0x2E343D),
        activeBg: .hex(0x1D2430),
        primaryBg: .hex(0xFFFFFF),
        primaryText: .hex(0x000000),
        recordingBg: .hex(0xDC2626),
        recordingText: .hex(0xFFFFFF),
        rpmBlueLit: .hex(0x29B6F6),
        rpmBlueUnlit: .hex(0x1E242E),
        rpmAmberLit: .hex(0xF5B700),
        rpmAmberUnlit: .hex(0x423514),
        rpmRedLit: .hex(0xEF4444),
        rpmRedUnlit: .hex(0x471C1C),
        redlineText: .hex(0xEF6B6B),
        economyGreen: .hex(0x2CE07F),
        oilHot: .hex(0xEF4444),
        amber: .hex(0xF5B700),
        flyover: .hex(0xA855F7),
        bannerBg: .hex(0x2CE07F),
        bannerText: .hex(0x04120B)
      )
    }
    return ConsoleClusterPalette(
      background: .hex(0xFFFFFF),
      surface: .hex(0xF6F8FA),
      text: .hex(0x0E141B),
      mutedText: .hex(0x57606A),
      divider: .hex(0xD8DEE4),
      buttonBorder: .hex(0xCBD2D9),
      activeBg: .hex(0xE6EEF6),
      primaryBg: .hex(0x0E141B),
      primaryText: .hex(0xFFFFFF),
      recordingBg: .hex(0xC62828),
      recordingText: .hex(0xFFFFFF),
      rpmBlueLit: .hex(0x0066B8),
      rpmBlueUnlit: .hex(0xDDE2E8),
      rpmAmberLit: .hex(0xD98A00),
      rpmAmberUnlit: .hex(0xFCE09B),
      rpmRedLit: .hex(0xC62828),
      rpmRedUnlit: .hex(0xF2B8B5),
      redlineText: .hex(0xB71C1C),
      economyGreen: .hex(0x0B7A43),
      oilHot: .hex(0xC62828),
      amber: .hex(0x9A4306),
      flyover: .hex(0x6D28D9),
      bannerBg: .hex(0x0B7A43),
      bannerText: .hex(0xFFFFFF)
    )
  }
}

private extension Color {
  static func hex(_ value: UInt32) -> Color {
    Color(
      red: Double((value >> 16) & 0xFF) / 255.0,
      green: Double((value >> 8) & 0xFF) / 255.0,
      blue: Double(value & 0xFF) / 255.0
    )
  }
}

// MARK: - Landscape Live Console Root (Zero @ObservedObject on Root)

/// OLED-black (or daylight) landscape motorcycle instrument cluster.
/// Every high-frequency source (`telemetry`, `navigation`, `honda`, `rideVoice`,
/// `llm`, `tts`, `stt`) is observed strictly inside isolated leaf subviews so
/// 5 Hz OBD2 and 3 Hz GPS ticks never trigger full-screen diffs.
struct LiveConsoleView: View {
  let honda: HondaBTUStore
  let telemetry: TelemetryStore
  let navigation: NavigationStore
  let rideVoice: RideVoiceCoordinator
  let llm: LLMSession
  let tts: TTSSession
  let stt: STTSession

  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @State private var didRestoreOrientation = false

  var body: some View {
    let palette = ConsoleClusterPalette.make(for: colorScheme)

    ZStack {
      palette.background.ignoresSafeArea()

      VStack(spacing: 6) {
        // Top Bar
        HStack(spacing: 10) {
          Button {
            dismissConsole()
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 14, weight: .bold))
              .foregroundStyle(palette.text)
              .frame(width: 36, height: 36)
              .overlay(
                RoundedRectangle(cornerRadius: 10)
                  .stroke(palette.buttonBorder, lineWidth: 1)
              )
              .frame(minWidth: 44, minHeight: 44)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Close live console")

          ConsoleVoiceChip(
            honda: honda,
            rideVoice: rideVoice,
            stt: stt,
            palette: palette
          )

          Spacer(minLength: 6)

          ConsoleTopControlsView(telemetry: telemetry, displayClock: telemetry.displayClock, palette: palette)
        }

        // 5s unlock Metal switch prompt (sits in layout flow so top controls stay tappable)
        MetalSwitchPromptBanner(rideVoice: rideVoice, compactLandscape: true)

        // 10s Alternate-Route ENT Banner (zero height when inactive)
        ConsoleAltRouteBannerView(navigation: navigation, palette: palette)

        // 24-Segment Progressive RPM Shift Bar
        ConsoleRPMBarView(telemetry: telemetry, displayClock: telemetry.displayClock, palette: palette)

        // Hero Split (Responsive height so nav strip never clips)
        GeometryReader { geo in
          HStack(spacing: 0) {
            ConsoleSpeedView(
              telemetry: telemetry,
              displayClock: telemetry.displayClock,
              navigation: navigation,
              availableHeight: geo.size.height,
              palette: palette
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.trailing, 14)

            Rectangle()
              .fill(palette.divider)
              .frame(width: 0.75)
              .padding(.vertical, 8)

            ConsoleEconomyBlock(
              telemetry: telemetry,
              displayClock: telemetry.displayClock,
              navigation: navigation,
              availableHeight: geo.size.height,
              palette: palette
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.leading, 18)
          }
        }
        .frame(maxHeight: .infinity)

        // Optional Live Nav Strip + Next Cached POI Pill
        ConsoleNavStripView(navigation: navigation, palette: palette)

        // Bottom Trip Strip + Reset
        ConsoleTripBarView(telemetry: telemetry, displayClock: telemetry.displayClock, palette: palette)
      }
      .padding(.horizontal, 16)
      .padding(.top, 8)
      .padding(.bottom, 6)
      .overlay(alignment: .bottom) {
        ConsoleVoiceCaptionView(llm: llm, tts: tts, palette: palette)
          .padding(.bottom, 52)
          .padding(.horizontal, 28)
      }
    }
    .statusBarHidden(true)
    .persistentSystemOverlays(.hidden)
    .onAppear {
      didRestoreOrientation = false
      OrientationLock.lockLandscape()
      telemetry.beginTelemetryDisplay()
    }
    .onDisappear {
      telemetry.endTelemetryDisplay()
      restoreOrientationIfNeeded()
    }
  }

  private func dismissConsole() {
    restoreOrientationIfNeeded()
    dismiss()
  }

  private func restoreOrientationIfNeeded() {
    guard !didRestoreOrientation else { return }
    didRestoreOrientation = true
    OrientationLock.unlockToPortrait()
  }
}

// MARK: - Top Left: Voice + CB350RS Status Chip (Leaf Observer)

private struct ConsoleVoiceChip: View {
  @ObservedObject var honda: HondaBTUStore
  @ObservedObject var rideVoice: RideVoiceCoordinator
  @ObservedObject var stt: STTSession
  let palette: ConsoleClusterPalette

  private var showHondaDot: Bool {
    honda.snapshot.enabled || honda.snapshot.isConnected || honda.snapshot.isReady
  }

  private var hondaDotColor: Color {
    if honda.snapshot.isReady { return palette.economyGreen }
    if honda.snapshot.isConnected { return palette.rpmBlueLit }
    return palette.amber
  }

  private var hondaLabel: String {
    if honda.snapshot.isReady { return "CB350RS Ready" }
    if honda.snapshot.canRequestMode { return "CB350RS Mode?" }
    if honda.snapshot.state.contains("Reconnect") { return "CB350RS Reconn…" }
    return "CB350RS"
  }

  private var voiceDotColor: Color {
    switch rideVoice.ridePhase {
    case .listeningGated:
      return stt.isMicMuted ? palette.amber : palette.rpmBlueLit
    case .listeningTurn, .listeningFollowUp:
      return palette.rpmBlueLit
    case .entReady:
      return palette.economyGreen
    case .speaking, .thinking, .activatingAudio, .arming:
      return palette.amber
    case .waitingBikeReconnect:
      return palette.amber
    case .off:
      return palette.mutedText
    }
  }

  private var voiceLabel: String {
    switch rideVoice.ridePhase {
    case .off:
      return rideVoice.audioEngineMode == .entOnDemand ? "Start ENT" : "Start Voice"
    case .arming:
      return "Loading…"
    case .listeningGated:
      return stt.isMicMuted ? "Muted" : "Listening"
    case .entReady:
      return "ENT Ready"
    case .activatingAudio:
      return "Opening…"
    case .listeningTurn:
      return "Listening"
    case .thinking:
      return "Thinking…"
    case .speaking:
      return "Speaking"
    case .listeningFollowUp:
      return "Follow-Up 8s"
    case .waitingBikeReconnect:
      return "Wait Bike"
    }
  }

  var body: some View {
    Button {
      if rideVoice.isRideVoiceArmed {
        rideVoice.triggerEntTap()
      } else {
        rideVoice.toggleRideVoice()
      }
    } label: {
      HStack(spacing: 7) {
        if showHondaDot {
          HStack(spacing: 5) {
            Circle()
              .fill(hondaDotColor)
              .frame(width: 7, height: 7)
            Text(hondaLabel)
              .font(.system(size: 12, weight: .bold))
              .foregroundStyle(palette.text)
              .lineLimit(1)
          }

          Text("·")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(palette.mutedText)
        }

        HStack(spacing: 5) {
          Circle()
            .fill(voiceDotColor)
            .frame(width: 7, height: 7)
          Text(voiceLabel)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(rideVoice.isRideVoiceArmed ? palette.text : palette.mutedText)
            .lineLimit(1)
        }
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 36)
      .background(
        rideVoice.isRideVoiceArmed ? palette.activeBg : palette.surface,
        in: RoundedRectangle(cornerRadius: 10)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .stroke(
            rideVoice.isRideVoiceArmed ? voiceDotColor.opacity(0.65) : palette.buttonBorder,
            lineWidth: 1
          )
      )
    }
    .buttonStyle(.plain)
    .accessibilityLabel(showHondaDot ? "\(hondaLabel), \(voiceLabel)" : voiceLabel)
    .accessibilityHint("Tap to ask, mute, or cancel voice assistant")
  }
}

// MARK: - Top Right Controls (Leaf Observer)

private struct ConsoleTopControlsView: View {
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject var displayClock: TelemetryDisplayClock
  let palette: ConsoleClusterPalette
  @Environment(\.colorScheme) private var colorScheme

  private var linkLabel: String {
    if telemetry.connectedDeviceId != nil {
      let latency = telemetry.avgLatencyMs.map { "\($0) ms" } ?? "-- ms"
      return String(format: "%.1f Hz · %@", telemetry.sweepHz, latency)
    }
    if telemetry.bleState != "poweredOn" && telemetry.bleState != "on" && telemetry.bleState != "unknown" {
      return "BT \(telemetry.bleState)"
    }
    return "Disconnected"
  }

  var body: some View {
    let _ = displayClock.tick
    let connected = telemetry.connectedDeviceId != nil
    let isMock = telemetry.isMockMode
    let isRecording = telemetry.isRecording
    let keepAwake = telemetry.keepScreenAwake

    HStack(spacing: 8) {
      Text(linkLabel)
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .foregroundStyle(palette.mutedText)
        .lineLimit(1)
        .padding(.trailing, 2)

      Button {
        if isMock {
          telemetry.stopMockSession()
        } else {
          telemetry.startMockSession()
        }
      } label: {
        Text(isMock ? "Stop mock" : "Mock ride")
          .font(.system(size: 12, weight: .bold))
          .foregroundStyle(palette.text)
          .padding(.horizontal, 12)
          .frame(height: 36)
          .background(isMock ? palette.activeBg : Color.clear, in: RoundedRectangle(cornerRadius: 10))
          .overlay(
            RoundedRectangle(cornerRadius: 10)
              .stroke(isMock ? palette.recordingBg : palette.buttonBorder, lineWidth: 1)
          )
      }
      .buttonStyle(.plain)

      Button {
        telemetry.keepScreenAwake.toggle()
      } label: {
        Text("Awake")
          .font(.system(size: 12, weight: .bold))
          .foregroundStyle(palette.text)
          .padding(.horizontal, 12)
          .frame(height: 36)
          .background(keepAwake ? palette.activeBg : Color.clear, in: RoundedRectangle(cornerRadius: 10))
          .overlay(
            RoundedRectangle(cornerRadius: 10)
              .stroke(keepAwake ? palette.rpmBlueLit : palette.buttonBorder, lineWidth: 1)
          )
      }
      .buttonStyle(.plain)

      let theme = AppTheme.make(for: colorScheme)
      let logDisabled = (!connected || isMock) && !isRecording
      Button {
        if isRecording {
          telemetry.stopRideRecording()
        } else if connected && !isMock {
          telemetry.startRideRecording()
        }
      } label: {
        Text(isRecording ? "Stop log" : "Start log")
          .font(.system(size: 12, weight: .bold))
          .foregroundStyle(logDisabled ? theme.disabledForeground : (isRecording ? palette.recordingText : palette.primaryText))
          .padding(.horizontal, 14)
          .frame(height: 36)
          .background(
            logDisabled ? theme.disabledBackground : (isRecording ? palette.recordingBg : palette.primaryBg),
            in: RoundedRectangle(cornerRadius: 10)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 10)
              .stroke(logDisabled ? theme.disabledBorder : Color.clear, lineWidth: logDisabled ? 1 : 0)
          )
      }
      .buttonStyle(.plain)
      .disabled(logDisabled)
    }
  }
}

// MARK: - 10 s Alternate-Route ENT Banner (Leaf Observer)

private struct ConsoleAltRouteBannerView: View {
  @ObservedObject var navigation: NavigationStore
  let palette: ConsoleClusterPalette

  var body: some View {
    if let alt = navigation.pendingAlternate {
      TimelineView(.periodic(from: .now, by: 1.0)) { context in
        let secondsLeft = max(0, Int(ceil(alt.expiresAt.timeIntervalSince(context.date))))
        if secondsLeft > 0 {
          Button {
            _ = navigation.consumePendingEntConfirmation()
          } label: {
            HStack(spacing: 10) {
              Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 14, weight: .bold))
              Text("Faster route saves \(alt.saveMinutes)m · Press ENT")
                .font(.system(size: 13, weight: .heavy))
                .lineLimit(1)
              Spacer()
              Text("\(secondsLeft)s")
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(palette.bannerText.opacity(0.16), in: Capsule())
            }
            .foregroundStyle(palette.bannerText)
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(palette.bannerBg, in: RoundedRectangle(cornerRadius: 10))
          }
          .buttonStyle(.plain)
        }
      }
    }
  }
}

// MARK: - 24-Segment Progressive RPM Shift Bar (Leaf Observer)

private struct ConsoleRPMBarView: View {
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject var displayClock: TelemetryDisplayClock
  let palette: ConsoleClusterPalette

  var body: some View {
    let _ = displayClock.tick
    let rpm = telemetry.connectedDeviceId != nil ? telemetry.ringBuffer.getLatest()?.rpm : nil
    let litBars = ConsoleClusterMath.litRpmBars(for: rpm)
    let rpmText = rpm.map { Int($0.rounded()).formatted() } ?? "—"

    VStack(spacing: 3) {
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text(rpmText)
          .font(.system(size: 24, weight: .heavy).monospacedDigit())
          .foregroundStyle(palette.text)
        Text("rpm")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(palette.mutedText)
        Spacer()
        Text("Redline 6k")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(palette.redlineText)
      }

      HStack(alignment: .bottom, spacing: 4) {
        let redZoneStart = Int((ConsoleClusterMath.rpmRedline / ConsoleClusterMath.rpmMax * Double(ConsoleClusterMath.rpmBarCount)).rounded()) - 2
        let amberZoneStart = max(0, redZoneStart - 4)
        ForEach(0..<ConsoleClusterMath.rpmBarCount, id: \.self) { index in
          let isLit = index < litBars
          let isRedZone = index >= redZoneStart
          let isAmberZone = index >= amberZoneStart && index < redZoneStart
          let barHeight = 10.0 + (Double(index) / Double(ConsoleClusterMath.rpmBarCount - 1)) * 26.0
          let color: Color = isRedZone
            ? (isLit ? palette.rpmRedLit : palette.rpmRedUnlit)
            : isAmberZone
              ? (isLit ? palette.rpmAmberLit : palette.rpmAmberUnlit)
              : (isLit ? palette.rpmBlueLit : palette.rpmBlueUnlit)

          RoundedRectangle(cornerRadius: 1.5)
            .fill(color)
            .frame(maxWidth: .infinity)
            .frame(height: barHeight)
        }
      }
      .frame(height: 36, alignment: .bottom)
    }
  }
}

// MARK: - Hero Speed View (Leaf Observer)

private struct ConsoleSpeedView: View {
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject var displayClock: TelemetryDisplayClock
  @ObservedObject var navigation: NavigationStore
  let availableHeight: CGFloat
  let palette: ConsoleClusterPalette

  var body: some View {
    let _ = displayClock.tick
    let reading = ConsoleClusterMath.resolveSpeed(
      ecuConnected: telemetry.connectedDeviceId != nil,
      ecuSpeedKmh: telemetry.ringBuffer.getLatest()?.speedKmh,
      isNavigating: navigation.isNavigating,
      navSpeedKmh: navigation.effectiveSpeedKmh,
      navSpeedSource: navigation.speedSource
    )
    let fontSize = min(148, max(72, availableHeight * 0.72))

    VStack(spacing: 2) {
      Text(reading.valueText)
        .font(.system(size: fontSize, weight: .heavy).monospacedDigit())
        .tracking(-3)
        .foregroundStyle(palette.text)
        .lineLimit(1)
        .minimumScaleFactor(0.55)

      HStack(spacing: 6) {
        Text("km/h")
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(palette.mutedText)
        if let source = reading.sourceTag {
          Text(source)
            .font(.system(size: 10, weight: .heavy))
            .foregroundStyle(source == "ECU" ? palette.economyGreen : palette.rpmBlueLit)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
              (source == "ECU" ? palette.economyGreen : palette.rpmBlueLit).opacity(0.16),
              in: Capsule()
            )
        }
      }
    }
  }
}

// MARK: - Right Metrics & Fuel Economy Block (Leaf Observer)

private struct ConsoleEconomyBlock: View {
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject var displayClock: TelemetryDisplayClock
  @ObservedObject var navigation: NavigationStore
  let availableHeight: CGFloat
  let palette: ConsoleClusterPalette

  var body: some View {
    let _ = displayClock.tick
    let latest = telemetry.connectedDeviceId != nil ? telemetry.ringBuffer.getLatest() : nil
    let kmpl = latest?.kmpl
    let fuelLh = latest?.fuelRateLh
    let oilTempC = latest?.oilTempC
    let iatC = latest?.iatC
    let throttlePct = latest?.throttlePct
    let isOilHot = ConsoleClusterMath.isOilHot(oilTempC)
    let economyFontSize = min(54, max(34, availableHeight * 0.28))
    let secondaryFontSize = min(28, max(20, availableHeight * 0.16))

    let estRangeKm = LiveContextSnapshot.estimateConservativeRangeKm(
      remainingL: telemetry.fuelTank.remainingL,
      avgKmpl: telemetry.activeRide?.avgKmpl ?? 35.0,
      reserveL: telemetry.fuelTank.reserveL
    )
    let risk = ConsoleClusterMath.fuelRiskLevel(
      estRangeKm: estRangeKm,
      remainingDistanceM: navigation.remainingDistanceM,
      isNavigating: navigation.isNavigating
    )

    VStack(alignment: .leading, spacing: max(8, min(14, availableHeight * 0.08))) {
      // Fuel Economy + Fuel Range Risk Indicator
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 8) {
          Text("Fuel economy, \(fuelLh.map { String(format: "%.2f L/h", $0) } ?? "-- L/h")")
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(palette.mutedText)
            .lineLimit(1)
          Spacer(minLength: 4)
          fuelRangeBadge(remainingL: telemetry.fuelTank.remainingL, estRangeKm: estRangeKm, risk: risk)
        }

        HStack(alignment: .firstTextBaseline, spacing: 5) {
          Text(kmpl.map { String(format: "%.1f", $0) } ?? "--")
            .font(.system(size: economyFontSize, weight: .heavy).monospacedDigit())
            .tracking(-1)
            .foregroundStyle(kmpl != nil ? palette.economyGreen : palette.mutedText)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
          Text("km/L")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(palette.mutedText)
        }
      }

      Rectangle()
        .fill(palette.divider)
        .frame(height: 0.75)

      // Oil / Intake / Throttle
      HStack(alignment: .top, spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text(ConsoleClusterMath.oilStatus(for: oilTempC))
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isOilHot ? palette.oilHot : palette.mutedText)
            .lineLimit(1)
          HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(oilTempC.map { "\(Int($0.rounded()))" } ?? "--")
              .font(.system(size: secondaryFontSize, weight: .heavy).monospacedDigit())
              .foregroundStyle(isOilHot ? palette.oilHot : palette.text)
            Text("°C")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(palette.mutedText)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        VStack(alignment: .leading, spacing: 2) {
          Text("Intake")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.mutedText)
            .lineLimit(1)
          HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(iatC.map { "\(Int($0.rounded()))" } ?? "--")
              .font(.system(size: secondaryFontSize, weight: .heavy).monospacedDigit())
              .foregroundStyle(palette.text)
            Text("°C")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(palette.mutedText)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        VStack(alignment: .leading, spacing: 2) {
          Text("Throttle")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.mutedText)
            .lineLimit(1)
          HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(throttlePct.map { "\(Int($0.rounded()))" } ?? "--")
              .font(.system(size: secondaryFontSize, weight: .heavy).monospacedDigit())
              .foregroundStyle(palette.text)
            Text("%")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(palette.mutedText)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  @ViewBuilder
  private func fuelRangeBadge(
    remainingL: Double,
    estRangeKm: Int?,
    risk: ConsoleFuelRiskLevel
  ) -> some View {
    let textColor: Color = {
      switch risk {
      case .critical: return palette.oilHot
      case .warning: return palette.amber
      case .ok, .none: return palette.mutedText
      }
    }()
    let bgColor: Color = {
      switch risk {
      case .critical: return palette.oilHot.opacity(0.18)
      case .warning: return palette.amber.opacity(0.18)
      case .ok, .none: return palette.surface
      }
    }()
    let label = estRangeKm.map { String(format: "Fuel %.1f L · ~%d km", remainingL, $0) }
      ?? String(format: "Fuel %.1f L", remainingL)

    HStack(spacing: 4) {
      if risk == .critical || risk == .warning {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: 10))
      }
      Text(label)
        .font(.system(size: 11, weight: .bold).monospacedDigit())
        .lineLimit(1)
    }
    .foregroundStyle(textColor)
    .padding(.horizontal, 7)
    .padding(.vertical, 3)
    .background(bgColor, in: Capsule())
    .overlay(
      Capsule()
        .stroke(risk == .critical ? palette.oilHot.opacity(0.5) : (risk == .warning ? palette.amber.opacity(0.5) : palette.buttonBorder), lineWidth: 0.75)
    )
  }
}

// MARK: - Live Navigation Strip + Next Cached POI Pill (Leaf Observer)

private struct ConsoleNavStripView: View {
  @ObservedObject var navigation: NavigationStore
  let palette: ConsoleClusterPalette

  private var nextPOIPill: (text: String, color: Color)? {
    guard let set = navigation.classifiedPOIs else { return nil }
    if let open = set.aheadOpen.first {
      let stateWord = open.status == .openAhead ? "open" : "ahead"
      let text = String(format: "Next %@: %@ %.1f km · %@", set.category.label, open.poi.name, open.distanceAheadKm, stateWord)
      return (text, open.status == .openAhead ? palette.economyGreen : palette.rpmBlueLit)
    }
    if let closed = set.aheadClosed.first {
      let text = String(format: "Next %@: %@ %.1f km · closed", set.category.label, closed.poi.name, closed.distanceAheadKm)
      return (text, palette.amber)
    }
    return nil
  }

  var body: some View {
    if navigation.isNavigating {
      VStack(spacing: 4) {
        HStack(spacing: 10) {
          // Maneuver icon + distance
          HStack(spacing: 6) {
            Image(systemName: ConsoleNavManeuverIcon.symbolName(for: navigation.nextManeuverLabel))
              .font(.system(size: 18, weight: .bold))
              .foregroundStyle(palette.rpmBlueLit)
            Text(ConsoleClusterMath.formatDistanceMeters(navigation.distanceToNextStepM))
              .font(.system(size: 15, weight: .heavy).monospacedDigit())
              .foregroundStyle(palette.text)
              .lineLimit(1)
          }

          // Street / step instruction
          Text(navigation.currentStepInstruction)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(palette.text)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

          // Badges
          if navigation.isOffRoute {
            badge("OFF-ROUTE", color: palette.oilHot)
          }
          if navigation.onFlyover {
            badge("FLYOVER", color: palette.flyover)
          }
          if let deg = navigation.upcomingCurveDeg {
            badge(String(format: "CURVE %.0f°", deg), color: palette.amber)
          }
          if navigation.isDeadReckoning {
            badge("DR", color: palette.amber)
          }
          if navigation.jamAheadKm > 0 {
            badge(String(format: "Jam %.1f km", navigation.jamAheadKm), color: palette.amber)
          }

          // ETA & Remaining km
          HStack(spacing: 8) {
            Text("ETA \(ConsoleClusterMath.formatDurationMinutes(navigation.snapshot.etaMin))")
              .font(.system(size: 12, weight: .bold).monospacedDigit())
              .foregroundStyle(palette.text)
              .lineLimit(1)
            Text(String(format: "%.1f km", navigation.snapshot.remKm))
              .font(.system(size: 12, weight: .semibold).monospacedDigit())
              .foregroundStyle(palette.mutedText)
              .lineLimit(1)
          }

          // One-tap Nav Audio Mute / Unmute
          Button {
            navigation.options.isMuted.toggle()
          } label: {
            Image(systemName: navigation.options.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
              .font(.system(size: 12, weight: .bold))
              .foregroundStyle(navigation.options.isMuted ? palette.amber : palette.rpmBlueLit)
              .frame(width: 30, height: 28)
              .background(
                (navigation.options.isMuted ? palette.amber : palette.rpmBlueLit).opacity(0.16),
                in: RoundedRectangle(cornerRadius: 7)
              )
              .frame(minWidth: 44, minHeight: 40)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(navigation.options.isMuted ? "Unmute navigation audio" : "Mute navigation audio")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
          RoundedRectangle(cornerRadius: 10)
            .stroke(navigation.isOffRoute ? palette.oilHot.opacity(0.7) : palette.buttonBorder, lineWidth: 1)
        )

        if let poi = nextPOIPill {
          HStack(spacing: 5) {
            Circle()
              .fill(poi.color)
              .frame(width: 6, height: 6)
            Text(poi.text)
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(palette.mutedText)
              .lineLimit(1)
            Spacer()
          }
          .padding(.horizontal, 8)
        }
      }
    }
  }

  private func badge(_ title: String, color: Color) -> some View {
    Text(title)
      .font(.system(size: 10, weight: .heavy))
      .foregroundStyle(color)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(color.opacity(0.18), in: Capsule())
      .lineLimit(1)
  }
}

// MARK: - Ephemeral Auto-Hiding Voice Reply Caption (Leaf Observer)

private struct ConsoleVoiceCaptionView: View {
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  let palette: ConsoleClusterPalette
  @Environment(\.colorScheme) private var colorScheme

  @State private var baselineTurnId: UUID?
  @State private var displayedText: String?
  @State private var hideTask: Task<Void, Never>?

  private var activeText: String? {
    if llm.isGenerating {
      let trimmed = llm.streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? "Thinking…" : trimmed
    }
    return displayedText
  }

  var body: some View {
    Group {
      if let text = activeText, !text.isEmpty {
        HStack(spacing: 8) {
          Image(systemName: tts.isSpeaking ? "waveform" : "bubble.left.fill")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(palette.economyGreen)
          Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(palette.text)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.surface.opacity(0.94), in: Capsule())
        .overlay(
          Capsule()
            .stroke(palette.economyGreen.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.12), radius: 8, y: 2)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .allowsHitTesting(false)
      }
    }
    .animation(.easeInOut(duration: 0.25), value: activeText)
    .onAppear {
      baselineTurnId = llm.pipelineTurns.last?.id
    }
    .onDisappear {
      hideTask?.cancel()
    }
    .onChange(of: llm.pipelineTurns.last?.id) { _, newId in
      guard let newId else {
        hideTask?.cancel()
        baselineTurnId = nil
        displayedText = nil
        return
      }
      guard newId != baselineTurnId, let turn = llm.pipelineTurns.last else { return }
      baselineTurnId = newId
      displayedText = turn.responseText
      scheduleAutoHide()
    }
    .onChange(of: tts.isSpeaking) { _, speaking in
      if speaking {
        hideTask?.cancel()
      } else if displayedText != nil {
        scheduleAutoHide()
      }
    }
  }

  private func scheduleAutoHide() {
    hideTask?.cancel()
    hideTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 5_500_000_000)
      guard !Task.isCancelled, !tts.isSpeaking, !llm.isGenerating else { return }
      displayedText = nil
    }
  }
}

// MARK: - Bottom Trip Strip + Reset (Leaf Observer)

private struct ConsoleTripBarView: View {
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject var displayClock: TelemetryDisplayClock
  let palette: ConsoleClusterPalette

  var body: some View {
    let _ = displayClock.tick
    let trip = telemetry.tripDisplay

    VStack(spacing: 0) {
      Rectangle()
        .fill(palette.divider)
        .frame(height: 0.75)
        .padding(.bottom, 7)

      HStack(spacing: 10) {
        HStack(spacing: 12) {
          tripStat(
            label: "Trip",
            value: String(format: "%.1f", trip.distanceKm),
            unit: "km"
          )
          tripStat(
            label: "Avg",
            value: trip.avgKmpl.map { String(format: "%.1f", $0) } ?? "--",
            unit: "km/L"
          )
          tripStat(
            label: "Avg",
            value: trip.avgSpeedKmh.map { "\($0)" } ?? "--",
            unit: "km/h"
          )
          tripStat(
            label: "Avg",
            value: trip.avgRpm.map { $0.formatted() } ?? "--",
            unit: "rpm"
          )
          tripStat(
            label: "Fuel used",
            value: String(format: "%.2f", trip.fuelUsedL),
            unit: "L"
          )
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        Button {
          telemetry.resetTripStats()
        } label: {
          Image(systemName: "arrow.clockwise")
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(palette.text)
            .frame(width: 36, height: 36)
            .overlay(
              RoundedRectangle(cornerRadius: 10)
                .stroke(palette.buttonBorder, lineWidth: 1)
            )
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reset trip counters")
      }
    }
  }

  private func tripStat(label: String, value: String, unit: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Text(label)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(palette.mutedText)
        .lineLimit(1)
      Text(value)
        .font(.system(size: 18, weight: .heavy).monospacedDigit())
        .foregroundStyle(palette.text)
        .lineLimit(1)
      Text(unit)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(palette.mutedText)
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
