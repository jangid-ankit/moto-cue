import SwiftUI

struct BalancedActionButton: View {
  let title: String
  var systemImage: String? = nil
  var isPrimary: Bool = false
  var isPreferredOnly: Bool = false
  var tint: Color? = nil
  var unselectedBackground: Color? = nil
  var isLoading: Bool = false
  var minHeight: CGFloat = 38
  let action: () -> Void

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    let fillColor: Color = isEnabled
      ? (isPrimary ? (tint ?? theme.accentBlue) : (unselectedBackground ?? theme.surfaceSubtle))
      : theme.disabledBackground
    let inkColor: Color = isEnabled
      ? (isPrimary ? theme.filledActionForeground : (tint ?? theme.textPrimary))
      : theme.disabledForeground
    let borderColor: Color = isEnabled
      ? (isPrimary ? fillColor : (isPreferredOnly ? (tint ?? theme.accentBlue) : theme.border))
      : theme.disabledBorder
    let borderWidth: CGFloat = (isEnabled && isPreferredOnly) ? 1.5 : ((isEnabled && isPrimary) ? 0 : 1)

    Button(action: action) {
      HStack(spacing: 4) {
        if isLoading {
          ProgressView()
            .controlSize(.mini)
            .tint(inkColor)
        } else if let systemImage {
          Image(systemName: systemImage)
            .font(.caption2.weight(.semibold))
        }
        Text(title)
          .font(.caption.weight(.semibold))
          .lineLimit(1)
          .minimumScaleFactor(0.78)
      }
      .foregroundStyle(inkColor)
      .frame(maxWidth: .infinity, minHeight: minHeight)
      .padding(.horizontal, 6)
      .background(fillColor, in: RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .stroke(borderColor, lineWidth: borderWidth)
      )
    }
    .buttonStyle(.plain)
  }
}

/// Drop-in prominent button style with readable high-contrast disabled colors in Light & Dark modes.
struct CrispProminentButtonStyle: ButtonStyle {
  var tint: Color? = nil
  var foreground: Color? = nil
  var borderColor: Color? = nil
  var compact: Bool = false
  var cornerRadius: CGFloat = 10

  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.colorScheme) private var colorScheme

  func makeBody(configuration: Configuration) -> some View {
    let theme = AppTheme.make(for: colorScheme)
    let activeFill = tint ?? theme.accentBlue
    let activeInk = foreground ?? theme.filledActionForeground
    let fill = isEnabled ? activeFill : theme.disabledBackground
    let ink = isEnabled ? activeInk : theme.disabledForeground
    let stroke = isEnabled ? (borderColor ?? activeFill) : theme.disabledBorder
    let showStroke = !isEnabled || borderColor != nil

    configuration.label
      .foregroundStyle(ink)
      .padding(.horizontal, compact ? 10 : 12)
      .padding(.vertical, compact ? 6 : 8)
      .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius))
      .overlay(
        RoundedRectangle(cornerRadius: cornerRadius)
          .stroke(stroke, lineWidth: showStroke ? 1 : 0)
      )
      .opacity(configuration.isPressed && isEnabled ? 0.85 : 1.0)
  }
}

/// Drop-in bordered button style with readable high-contrast disabled colors in Light & Dark modes.
struct CrispBorderedButtonStyle: ButtonStyle {
  var tint: Color? = nil
  var compact: Bool = false
  var cornerRadius: CGFloat = 8

  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.colorScheme) private var colorScheme

  func makeBody(configuration: Configuration) -> some View {
    let theme = AppTheme.make(for: colorScheme)
    let fill = isEnabled ? theme.surfaceSubtle : theme.disabledBackground
    let ink = isEnabled ? (tint ?? theme.accentBlue) : theme.disabledForeground
    let stroke = isEnabled ? theme.border : theme.disabledBorder

    configuration.label
      .foregroundStyle(ink)
      .padding(.horizontal, compact ? 10 : 12)
      .padding(.vertical, compact ? 6 : 8)
      .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius))
      .overlay(
        RoundedRectangle(cornerRadius: cornerRadius)
          .stroke(stroke, lineWidth: 1)
      )
      .opacity(configuration.isPressed && isEnabled ? 0.82 : 1.0)
  }
}

enum SystemPromptPreset: Equatable, Sendable {
  case bikeRoute
  case telemetry
  case general
  case custom

  static let generalAssistantPrompt =
    "You are an ultra-concise voice assistant. Answer in one short spoken sentence (under 20 words), plain text only, no markdown or bullet points."

  static func matching(_ raw: String) -> SystemPromptPreset {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed == LLMConfig.bikeNavigationSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines) {
      return .bikeRoute
    }
    if trimmed == LLMConfig.defaultSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines) {
      return .telemetry
    }
    if trimmed == generalAssistantPrompt.trimmingCharacters(in: .whitespacesAndNewlines) {
      return .general
    }
    return .custom
  }
}

struct SystemPromptSheet: View {
  @ObservedObject var llm: LLMSession
  @ObservedObject var stt: STTSession
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @State private var draftPrompt: String = ""

  private var activePreset: SystemPromptPreset {
    SystemPromptPreset.matching(draftPrompt)
  }

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    NavigationStack {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 6) {
          BalancedActionButton(
            title: "Bike + Route",
            isPrimary: activePreset == .bikeRoute,
            minHeight: 34
          ) {
            draftPrompt = LLMConfig.bikeNavigationSystemPrompt
          }

          BalancedActionButton(
            title: "Telemetry",
            isPrimary: activePreset == .telemetry,
            minHeight: 34
          ) {
            draftPrompt = LLMConfig.defaultSystemPrompt
          }

          BalancedActionButton(
            title: "General",
            isPrimary: activePreset == .general,
            minHeight: 34
          ) {
            draftPrompt = SystemPromptPreset.generalAssistantPrompt
          }

          BalancedActionButton(
            title: "Clear",
            tint: theme.danger,
            minHeight: 34
          ) {
            draftPrompt = ""
          }
          .fixedSize(horizontal: true, vertical: false)
          .disabled(draftPrompt.isEmpty)
        }

        TextEditor(text: $draftPrompt)
          .font(.caption.monospaced())
          .scrollContentBackground(.hidden)
          .padding(6)
          .background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
          .overlay(
            RoundedRectangle(cornerRadius: 10)
              .stroke(theme.border, lineWidth: 1)
          )

        HStack {
          Text("\(draftPrompt.count) chars · ~\(max(0, draftPrompt.split(whereSeparator: \.isWhitespace).count)) words")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(theme.textSecondary)
          Spacer()
          Text("Saved across launches")
            .font(.caption2)
            .foregroundStyle(theme.textTertiary)
        }

        Text("Saving clears the current conversation and re-prewarms the LLM prefix cache. Live OBD2 readings attach per-turn without busting this cached prefix.")
          .font(.caption2)
          .foregroundStyle(theme.textSecondary)
      }
      .padding()
      .background(theme.canvasBackground.ignoresSafeArea())
      .navigationTitle("Prompt")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("Save & Rewarm") {
            llm.systemPrompt = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            stt.clearTranscript()
            stt.resetGateStats()
            Task { await llm.resetConversation() }
            dismiss()
          }
          .bold()
          .disabled(llm.isGenerating)
        }
      }
      .onAppear { draftPrompt = llm.systemPrompt }
    }
    .applyAppAppearance()
  }
}

struct MicMeterBarView: View {
  @ObservedObject var meter: MicMeterState
  let isMicMuted: Bool
  let gateMode: MicGateMode
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    let activeColor = isMicMuted ? theme.warning : (meter.isGateOpen ? theme.success : theme.textTertiary.opacity(0.45))
    HStack(spacing: 8) {
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          Capsule().fill(theme.surfaceSubtle)
          Capsule()
            .fill(activeColor)
            .frame(width: max(4, geo.size.width * CGFloat(isMicMuted ? 0 : meter.level)))
        }
      }
      .frame(height: 6)

      Text(String(format: "%.0f dB", meter.rmsDB))
        .font(.caption2.monospacedDigit())
        .foregroundStyle(theme.textSecondary)
        .frame(width: 48, alignment: .trailing)

      Text(isMicMuted ? "MUTED" : (gateMode == .rmsGate ? (meter.isGateOpen ? "OPEN" : "GATED") : "LIVE"))
        .font(.caption2.bold())
        .foregroundStyle(isMicMuted ? theme.warning : (meter.isGateOpen ? theme.success : theme.textSecondary))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
          isMicMuted ? theme.warning.opacity(0.18) : (meter.isGateOpen ? theme.success.opacity(0.18) : theme.surfaceSubtle),
          in: Capsule()
        )
    }
  }
}

struct MicGateControlStrip: View {
  @ObservedObject var session: STTSession

  var body: some View {
    VStack(spacing: 6) {
      HStack(spacing: 8) {
        Picker("Gate", selection: $session.micGateMode) {
          ForEach(MicGateMode.allCases) { mode in
            Text(mode.label).tag(mode)
          }
        }
        .pickerStyle(.segmented)

        Toggle("1T ORT", isOn: $session.singleThreadORT)
          .font(.caption2)
          .toggleStyle(.switch)
          .controlSize(.mini)
          .fixedSize()
          .disabled(session.isRecording || session.isLoading)
      }

      if session.micGateMode == .rmsGate {
        HStack(spacing: 6) {
          MicGateThresholdLabel(meter: session.micMeter, thresholdDB: session.effectiveThresholdDB)
          Slider(value: $session.gateThresholdDB, in: -52.0 ... -14.0, step: 2.0)
          Toggle("+6dB RPM", isOn: $session.engineNoiseCompensation)
            .font(.caption2)
            .toggleStyle(.button)
            .controlSize(.mini)
        }
      }
    }
  }
}

private struct MicGateThresholdLabel: View {
  @ObservedObject var meter: MicMeterState
  let thresholdDB: Float
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    Text(String(format: "Gate %.0f dB", thresholdDB))
      .font(.caption2.monospacedDigit())
      .foregroundStyle(meter.engineBoostActive ? theme.warning : theme.textSecondary)
  }
}

struct MetricTile: View {
  let title: String
  let value: String
  let subtitle: String
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.caption2)
        .foregroundStyle(theme.textSecondary)
      Text(value)
        .font(.caption.bold())
        .foregroundStyle(theme.textPrimary)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
      Text(subtitle)
        .font(.caption2)
        .foregroundStyle(theme.textTertiary)
        .lineLimit(1)
        .minimumScaleFactor(0.72)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(8)
    .background(theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.border.opacity(0.8), lineWidth: 0.5))
  }
}

/// Floating opt-in banner shown briefly on unlock when LFM3 stayed on CPU after a background lock.
/// Observes only `rideVoice` so high-frequency telemetry/nav ticks never trigger redraws.
struct MetalSwitchPromptBanner: View {
  @ObservedObject var rideVoice: RideVoiceCoordinator
  var compactLandscape: Bool = false

  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    if let prompt = rideVoice.metalSwitchPrompt {
      let theme = AppTheme.make(for: colorScheme)
      TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { context in
        let remaining = max(0, prompt.expiresAt.timeIntervalSince(context.date))
        let fraction = prompt.durationSec > 0 ? min(1, remaining / prompt.durationSec) : 0

        VStack(spacing: 0) {
          HStack(spacing: 8) {
            Image(systemName: "bolt.circle.fill")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(theme.warning)

            Text("On CPU · Switch to Metal?")
              .font(.caption.weight(.semibold))
              .foregroundStyle(theme.textPrimary)
              .lineLimit(1)
              .minimumScaleFactor(0.82)

            Spacer(minLength: 4)

            Button {
              rideVoice.acceptMetalSwitchPrompt()
            } label: {
              Text("Metal (\(Int(ceil(remaining)))s)")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(theme.filledActionForeground)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(minHeight: compactLandscape ? 30 : 32)
                .background(theme.warning, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Switch LLM to Metal GPU")

            Button {
              rideVoice.dismissMetalSwitchPrompt()
            } label: {
              Image(systemName: "xmark")
                .font(.caption2.weight(.bold))
                .foregroundStyle(theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(theme.surfaceSubtle, in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stay on CPU")
          }
          .padding(.horizontal, 10)
          .padding(.vertical, compactLandscape ? 0 : 2)

          Rectangle()
            .fill(theme.warning.opacity(0.22))
            .frame(height: 3)
            .overlay(alignment: .leading) {
              Rectangle()
                .fill(theme.warning)
                .scaleEffect(x: fraction, y: 1, anchor: .leading)
            }
        }
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
          RoundedRectangle(cornerRadius: 14)
            .stroke(theme.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(theme.isDark ? 0.45 : 0.14), radius: 10, x: 0, y: 4)
        .frame(maxWidth: compactLandscape ? 420 : .infinity)
      }
      .transition(.move(edge: .top).combined(with: .opacity))
      .animation(.easeOut(duration: 0.2), value: rideVoice.metalSwitchPrompt?.id)
    }
  }
}
