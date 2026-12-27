import SwiftUI

struct BluetoothTelemetryView: View {
  @ObservedObject var honda: HondaBTUStore
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject var rideVoice: RideVoiceCoordinator

  @State private var rawCommandInput = "ATRV"
  @State private var rawCommandOutput = ""
  @State private var isSendingRaw = false

  var body: some View {
    NavigationStack {
      List {
        hondaSection
        obd2ConnectionSection
        if telemetry.connectedDeviceId != nil {
          liveTelemetrySection
          rawConsoleSection
        }
        ridesHistorySection
      }
      .navigationTitle("Bike & OBD2 BLE")
      .navigationBarTitleDisplayMode(.inline)
      .onAppear { telemetry.isTelemetryScreenVisible = true }
      .onDisappear { telemetry.isTelemetryScreenVisible = false }
    }
  }

  // MARK: - Honda CB350RS BTU

  private var hondaSection: some View {
    Section("Honda CB350RS Handlebar BTU") {
      Toggle(isOn: Binding(
        get: { honda.snapshot.enabled },
        set: { honda.setEnabled($0) }
      )) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Honda BTU Connection")
            .font(.subheadline.bold())
          Text("\(honda.snapshot.device) · \(honda.snapshot.state)")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      Toggle("Allow Short ENT Tap Voice Trigger", isOn: Binding(
        get: { honda.snapshot.allowTap },
        set: { honda.setAllowTap($0) }
      ))

      Toggle("Auto-Request Phone Mode on Connect", isOn: Binding(
        get: { honda.snapshot.autoRequestPhoneMode },
        set: { honda.setAutoRequestPhoneMode($0) }
      ))

      HStack(spacing: 8) {
        Button("Request Phone Mode") {
          honda.requestPhoneMode()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(!honda.snapshot.canRequestMode)

        Button("Simulate ENT Tap") {
          honda.simulateEntShortTap()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }

      HStack {
        Text("Packet: \(honda.snapshot.packet)")
        Spacer()
        Text("Gesture: \(honda.snapshot.gesture)")
        Spacer()
        Text("Count: \(honda.snapshot.count)")
      }
      .font(.caption.monospaced())
      .foregroundStyle(.secondary)

      if !honda.snapshot.recent.isEmpty {
        VStack(alignment: .leading, spacing: 2) {
          Text("Recent ENT Packets")
            .font(.caption2.bold())
            .foregroundStyle(.secondary)
          ForEach(honda.snapshot.recent, id: \.self) { line in
            Text(line)
              .font(.caption2.monospaced())
          }
        }
      }
    }
  }

  // MARK: - OBD2 Adapter

  private var obd2ConnectionSection: some View {
    Section("OBD2 ELM327 BLE Adapter") {
      VStack(alignment: .leading, spacing: 4) {
        Text("Status: \(telemetry.statusMessage)")
          .font(.subheadline)
        if let err = telemetry.errorMessage {
          Text(err)
            .font(.caption)
            .foregroundStyle(.red)
        }
        Text("BLE: \(telemetry.bleState) · Phase: \(telemetry.phase) · \(String(format: "%.1f", telemetry.sweepHz)) Hz")
          .font(.caption2.monospaced())
          .foregroundStyle(.secondary)
      }

      HStack(spacing: 8) {
        if telemetry.connectedDeviceId == nil {
          Button(telemetry.isScanning ? "Stop Scan" : "Scan BLE") {
            if telemetry.isScanning {
              telemetry.stopScan()
            } else {
              telemetry.startScan()
            }
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)

          if telemetry.lastAdapter != nil {
            Button(telemetry.connectingDeviceId != nil ? "Cancel" : "Reconnect Last") {
              if telemetry.connectingDeviceId != nil {
                telemetry.cancelConnect()
              } else {
                telemetry.reconnectLastAdapter()
              }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
        } else {
          Button("Disconnect", role: .destructive) {
            telemetry.disconnect()
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }

        Button(telemetry.isMockMode ? "Stop Mock" : "Mock CB350RS") {
          if telemetry.isMockMode {
            telemetry.stopMockSession()
          } else {
            telemetry.startMockSession()
          }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }

      if telemetry.connectedDeviceId == nil && !telemetry.devices.isEmpty {
        ForEach(telemetry.devices) { dev in
          Button {
            telemetry.connectDevice(dev)
          } label: {
            HStack {
              VStack(alignment: .leading, spacing: 2) {
                Text(dev.name ?? "Unnamed BLE Device")
                  .font(.subheadline.bold())
                Text(dev.id)
                  .font(.caption2.monospaced())
                  .foregroundStyle(.secondary)
              }
              Spacer()
              Text("\(dev.rssi) dBm")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }
        }
      }
    }
  }

  // MARK: - Live Telemetry & Fuel

  private var liveTelemetrySection: some View {
    Section("Live Telemetry & Ride Controls") {
      Picker("Fuel Model", selection: $telemetry.fuelModelMode) {
        Text("CB350RS OLS").tag(OBDFuelModelMode.ols)
        Text("Speed-Density").tag(OBDFuelModelMode.speedDensity)
      }
      .pickerStyle(.segmented)

      HStack {
        Text(String(format: "Tank: %.1f / %.0f L", telemetry.fuelTank.remainingL, telemetry.fuelTank.capacityL))
          .font(.caption.monospacedDigit())
        if let range = telemetry.liveSnapshot.estRangeKm {
          Text("· Est Range ~\(range) km")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button("Refill") {
          telemetry.refillTank()
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
      }

      Toggle("Keep Screen Awake", isOn: $telemetry.keepScreenAwake)

      HStack(spacing: 10) {
        if !telemetry.isMockMode {
          Button(telemetry.isRecording ? "Stop Ride CSV" : "Start Ride CSV") {
            if telemetry.isRecording {
              telemetry.stopRideRecording()
            } else {
              telemetry.startRideRecording()
            }
          }
          .buttonStyle(.borderedProminent)
          .tint(telemetry.isRecording ? .red : .green)
          .controlSize(.small)
        }
        if let hc = telemetry.healthCheck {
          Text("MIL: \(hc.milOn == true ? "ON" : "OFF") (\(hc.dtcCount ?? 0) DTC)")
            .font(.caption.monospaced())
            .foregroundStyle(hc.milOn == true ? .red : .secondary)
        }
      }

      let sortedMetrics = telemetry.supportedPids.compactMap { telemetry.metrics[$0] }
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
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(isSendingRaw || telemetry.isMockMode)
      }
      if !rawCommandOutput.isEmpty {
        Text(rawCommandOutput)
          .font(.caption2.monospaced())
          .foregroundStyle(.secondary)
      }
    }
  }

  private var ridesHistorySection: some View {
    Section("Saved CSV Rides (\(telemetry.rides.count))") {
      if telemetry.rides.isEmpty {
        Text("No ride CSV files recorded yet.")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        ForEach(telemetry.rides) { ride in
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(ride.fileName)
                .font(.caption.bold())
              Text(String(
                format: "%.2f km · %d rows · max %.0f RPM · %.0f km/h%@",
                ride.distanceEstKm,
                ride.rowCount,
                ride.maxRpm,
                ride.maxSpeedKmh,
                ride.avgKmpl.map { String(format: " · %.1f km/L", $0) } ?? ""
              ))
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
            }
            Spacer()
            ShareLink(item: URL(fileURLWithPath: ride.filePath)) {
              Image(systemName: "square.and.arrow.up")
            }
            .buttonStyle(.borderless)
          }
          .swipeActions {
            Button(role: .destructive) {
              telemetry.deleteRide(ride)
            } label: {
              Label("Delete", systemImage: "trash")
            }
          }
        }
      }
    }
  }
}
