import SwiftUI

struct BikeDiagnosticsSheet: View {
  @ObservedObject var honda: HondaBTUStore
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject private var displayClock: TelemetryDisplayClock

  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @State private var rawCommandInput = "ATRV"
  @State private var rawCommandOutput = ""
  @State private var isSendingRaw = false
  @State private var probeButtonID = 1
  @State private var copiedHondaTrace = false

  init(honda: HondaBTUStore, telemetry: TelemetryStore) {
    self.honda = honda
    self.telemetry = telemetry
    self._displayClock = ObservedObject(wrappedValue: telemetry.displayClock)
  }

  private var theme: AppTheme { AppTheme.make(for: colorScheme) }

  var body: some View {
    NavigationStack {
      List {
        connectionSummarySection
        rawConsoleSection
        supportedPidsSection
        hondaTraceSection
        hondaProbeSection
      }
      .navigationTitle("Bike Diagnostics")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Done") { dismiss() }
            .bold()
        }
      }
      .onAppear { telemetry.beginTelemetryDisplay() }
      .onDisappear { telemetry.endTelemetryDisplay() }
    }
  }

  private var connectionSummarySection: some View {
    let _ = displayClock.tick
    return Section("OBD2 Link Summary") {
      LabeledContent("Status", value: telemetry.statusMessage)
      if let err = telemetry.errorMessage {
        Text(err)
          .font(.caption)
          .foregroundStyle(theme.danger)
      }
      LabeledContent("BLE State", value: telemetry.bleState)
      LabeledContent("Phase", value: telemetry.phase)
      LabeledContent("Sweep / Cmd Hz", value: String(format: "%.1f / %.1f Hz", telemetry.sweepHz, telemetry.cmdRateHz))
      if let avg = telemetry.avgLatencyMs {
        LabeledContent(
          "Latency avg/min/max",
          value: "\(avg) / \(telemetry.minLatencyMs ?? 0) / \(telemetry.maxLatencyMs ?? 0) ms"
        )
      }
      LabeledContent("Commands / Errors", value: "\(telemetry.totalCommands) / \(telemetry.totalErrors)")
      LabeledContent("Write Mode", value: telemetry.writeWithoutResponse ? "Without Response" : "With Response")
      if let hc = telemetry.healthCheck {
        LabeledContent("MIL / DTC") {
          Text("\(hc.milOn == true ? "ON" : "OFF") (\(hc.dtcCount ?? 0) DTC)")
            .foregroundStyle(hc.milOn == true ? theme.danger : theme.textSecondary)
        }
      }
    }
    .font(.caption)
  }

  private var rawConsoleSection: some View {
    Section("ELM327 Raw Console") {
      HStack {
        TextField("ATZ / 010C / ATRV", text: $rawCommandInput)
          .textInputAutocapitalization(.characters)
          .autocorrectionDisabled()
          .font(.caption.monospaced())
        Button(isSendingRaw ? "…" : "Send") {
          let cmd = rawCommandInput.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !cmd.isEmpty else { return }
          isSendingRaw = true
          Task {
            let res = await telemetry.sendRawCommand(cmd)
            rawCommandOutput = "\(res.command) (\(res.elapsedMs)ms): \(res.cleaned.isEmpty ? (res.error?.rawValue ?? res.raw) : res.cleaned)"
            isSendingRaw = false
          }
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
        .disabled(isSendingRaw || telemetry.connectedDeviceId == nil || telemetry.isMockMode)
      }
      if telemetry.connectedDeviceId == nil || telemetry.isMockMode {
        Text("Connect a real ELM327 adapter to send raw AT/OBD2 commands.")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      if !rawCommandOutput.isEmpty {
        Text(rawCommandOutput)
          .font(.caption2.monospaced())
          .foregroundStyle(.secondary)
      }
    }
  }

  private var supportedPidsSection: some View {
    let _ = displayClock.tick
    return Section("Supported PIDs (\(telemetry.supportedPids.count))") {
      let sortedMetrics = telemetry.supportedPids.compactMap { telemetry.metrics[$0] }
      if sortedMetrics.isEmpty {
        Text("No active OBD2 PIDs.")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        ForEach(sortedMetrics) { metric in
          HStack {
            VStack(alignment: .leading, spacing: 1) {
              Text(metric.name)
                .font(.caption.bold())
              Text(String(format: "PID 0x%02X · %@", metric.pidNumber, telemetry.pidModes[metric.pidNumber] ?? "off"))
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
            }
            Spacer()
            Text(metric.formatted)
              .font(.subheadline.monospacedDigit())
          }
        }
      }
    }
  }

  private var hondaTraceSection: some View {
    Section("Honda BTU Packet Trace") {
      LabeledContent("Device", value: honda.snapshot.device)
      LabeledContent("State", value: honda.snapshot.state)
      HStack {
        Text("Packet: \(honda.snapshot.packet)")
        Spacer()
        Text("Gesture: \(honda.snapshot.gesture)")
        Spacer()
        Text("Count: \(honda.snapshot.count)")
      }
      .font(.caption.monospaced())
      .foregroundStyle(.secondary)

      Button("Simulate ENT Tap") {
        honda.simulateEntShortTap()
      }
      .font(.caption.weight(.semibold))
      .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))

      if honda.snapshot.recent.isEmpty {
        Text("No recent ENT packets.")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        ForEach(honda.snapshot.recent, id: \.self) { line in
          Text(line)
            .font(.caption2.monospaced())
        }
      }
    }
  }

  private var hondaProbeSection: some View {
    Section {
      Text("Press Up/Down/Back in Ready mode first. If silent, probe an ID on assign (4F5FBE6B), check RX-ASN, tap Commit 03, then press the buttons.")
        .font(.caption)
        .foregroundStyle(.secondary)

      Stepper("Candidate ID: \(probeButtonID) (0x\(String(format: "%02X", probeButtonID)))", value: $probeButtonID, in: 1...15)
        .font(.subheadline)
        .padding(.vertical, 2)

      HStack(spacing: 10) {
        Button("Probe") {
          honda.probeButtonRegistration(buttonID: UInt8(probeButtonID), assignType: 2)
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))
        .disabled(!honda.snapshot.isConnected)

        Button("Commit 03") {
          honda.commitButtonRegistration()
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
        .disabled(!honda.snapshot.isConnected)

        Spacer()

        Button(copiedHondaTrace ? "Copied" : "Copy") {
          UIPasteboard.general.string = honda.snapshot.recent.joined(separator: "\n")
          copiedHondaTrace = true
          Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copiedHondaTrace = false
          }
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
        .disabled(honda.snapshot.recent.isEmpty)

        Button("Clear") {
          honda.clearButtonTrace()
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
        .disabled(honda.snapshot.recent.isEmpty)
      }
      .padding(.vertical, 4)
    } header: {
      Text("Button Probe (Parked Only)")
    }
  }
}
