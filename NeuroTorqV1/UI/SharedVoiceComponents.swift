import SwiftUI

struct SystemPromptSheet: View {
  @ObservedObject var llm: LLMSession
  @ObservedObject var stt: STTSession
  @Environment(\.dismiss) private var dismiss
  @State private var draftPrompt: String = ""

  private static let generalAssistantPrompt =
    "You are an ultra-concise voice assistant. Answer in one short spoken sentence (under 20 words), plain text only, no markdown or bullet points."

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 6) {
          Button("Bike + Route") {
            draftPrompt = LLMConfig.bikeNavigationSystemPrompt
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)

          Button("Telemetry") {
            draftPrompt = LLMConfig.defaultSystemPrompt
          }
          .buttonStyle(.bordered)
          .controlSize(.small)

          Button("General") {
            draftPrompt = Self.generalAssistantPrompt
          }
          .buttonStyle(.bordered)
          .controlSize(.small)

          Spacer()

          Button("Clear", role: .destructive) {
            draftPrompt = ""
          }
          .font(.caption)
        }

        TextEditor(text: $draftPrompt)
          .font(.caption.monospaced())
          .padding(6)
          .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
          .overlay(
            RoundedRectangle(cornerRadius: 10)
              .stroke(.separator.opacity(0.5), lineWidth: 1)
          )

        HStack {
          Text("\(draftPrompt.count) chars · ~\(max(0, draftPrompt.split(whereSeparator: \.isWhitespace).count)) words")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
          Spacer()
          Text("Saved across launches")
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }

        Text("Saving clears the current conversation and re-prewarms the LLM prefix cache. Live OBD2 readings attach per-turn without busting this cached prefix.")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      .padding()
      .navigationTitle("System Prompt & Context")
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
  }
}

struct MicMeterBarView: View {
  @ObservedObject var meter: MicMeterState
  let isMicMuted: Bool
  let gateMode: MicGateMode

  var body: some View {
    HStack(spacing: 8) {
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          Capsule().fill(.quaternary)
          Capsule()
            .fill(isMicMuted ? Color.orange : (meter.isGateOpen ? Color.green : Color.secondary.opacity(0.4)))
            .frame(width: max(4, geo.size.width * CGFloat(isMicMuted ? 0 : meter.level)))
        }
      }
      .frame(height: 6)

      Text(String(format: "%.0f dB", meter.rmsDB))
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(width: 48, alignment: .trailing)

      Text(isMicMuted ? "MUTED" : (gateMode == .rmsGate ? (meter.isGateOpen ? "OPEN" : "GATED") : "LIVE"))
        .font(.caption2.bold())
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
          isMicMuted ? Color.orange.opacity(0.2) : (meter.isGateOpen ? Color.green.opacity(0.2) : Color.secondary.opacity(0.15)),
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
          Text(String(format: "Gate %.0f dB", session.effectiveThresholdDB))
            .font(.caption2.monospacedDigit())
            .foregroundStyle(session.micMeter.engineBoostActive ? .orange : .secondary)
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

struct MetricTile: View {
  let title: String
  let value: String
  let subtitle: String

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.caption2)
        .foregroundStyle(.secondary)
      Text(value)
        .font(.caption.bold())
        .lineLimit(1)
      Text(subtitle)
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(8)
    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
  }
}
