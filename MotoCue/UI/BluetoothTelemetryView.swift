import SwiftUI

struct BluetoothTelemetryView: View {
  @ObservedObject var honda: HondaBTUStore
  @ObservedObject var telemetry: TelemetryStore
  @Environment(\.colorScheme) private var colorScheme

  @State private var showScanSheet = false
  @State private var showDiagnosticsSheet = false
  @AppStorage(TelemetryStore.autoRecordRideKey) private var autoRecordRideCSV: Bool = false

  private var theme: AppTheme { AppTheme.make(for: colorScheme) }

  var body: some View {
    NavigationStack {
      List {
        bikeConnectionsSection
        tankAndRideSection
        ridesHistorySection
        diagnosticsSection
      }
      .navigationTitle("Bike & Rides")
      .navigationBarTitleDisplayMode(.inline)
      .sheet(isPresented: $showScanSheet) {
        OBD2ScanSheet(telemetry: telemetry)
          .applyAppAppearance()
      }
      .sheet(isPresented: $showDiagnosticsSheet) {
        BikeDiagnosticsSheet(honda: honda, telemetry: telemetry)
          .applyAppAppearance()
      }
      .onAppear { telemetry.beginTelemetryDisplay() }
      .onDisappear { telemetry.endTelemetryDisplay() }
    }
  }

  // MARK: - Bike Connections

  private var bikeConnectionsSection: some View {
    Section("Bike Connections") {
      Toggle(isOn: Binding(
        get: { honda.snapshot.enabled },
        set: { honda.setEnabled($0) }
      )) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Honda CB350RS BTU")
            .font(.subheadline.bold())
          Text("\(honda.snapshot.device) · \(honda.snapshot.state)")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      Toggle("Allow Short ENT Voice Trigger", isOn: Binding(
        get: { honda.snapshot.allowTap },
        set: { honda.setAllowTap($0) }
      ))

      Toggle("Auto-Request Phone Mode", isOn: Binding(
        get: { honda.snapshot.autoRequestPhoneMode },
        set: { honda.setAutoRequestPhoneMode($0) }
      ))

      Button("Request Phone Mode") {
        honda.requestPhoneMode()
      }
      .font(.subheadline.weight(.semibold))
      .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))
      .disabled(!honda.snapshot.canRequestMode)

      Divider()

      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text("OBD2 Adapter")
            .font(.subheadline.bold())
          Spacer()
          OBD2LiveBadge(telemetry: telemetry, displayClock: telemetry.displayClock, theme: theme)
        }
        Text(telemetry.statusMessage)
          .font(.caption)
          .foregroundStyle(.secondary)
        if let err = telemetry.errorMessage {
          Text(err)
            .font(.caption)
            .foregroundStyle(theme.danger)
        }
      }

      HStack(spacing: 8) {
        if telemetry.connectedDeviceId == nil {
          Button("Scan OBD2") {
            telemetry.startScan()
            showScanSheet = true
          }
          .font(.caption.weight(.semibold))
          .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))

          if telemetry.lastAdapter != nil {
            Button(telemetry.connectingDeviceId != nil ? "Cancel" : "Reconnect") {
              if telemetry.connectingDeviceId != nil {
                telemetry.cancelConnect()
              } else {
                telemetry.reconnectLastAdapter()
              }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
          }
        } else {
          Button("Disconnect", role: .destructive) {
            telemetry.disconnect()
          }
          .font(.caption.weight(.semibold))
          .buttonStyle(CrispBorderedButtonStyle(tint: theme.danger, compact: true, cornerRadius: 8))
        }

        Button(telemetry.isMockMode ? "Stop Mock" : "Mock Ride") {
          if telemetry.isMockMode {
            telemetry.stopMockSession()
          } else {
            telemetry.startMockSession()
          }
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
      }
    }
  }

  // MARK: - Tank & Ride Recording

  private var tankAndRideSection: some View {
    Section("Tank & Ride Recording") {
      Picker("Fuel Model", selection: $telemetry.fuelModelMode) {
        Text("CB350RS OLS").tag(OBDFuelModelMode.ols)
        Text("Speed-Density").tag(OBDFuelModelMode.speedDensity)
      }
      .pickerStyle(.segmented)

      LiveTankStatusView(telemetry: telemetry, displayClock: telemetry.displayClock, theme: theme)

      Toggle("Keep Screen Awake", isOn: $telemetry.keepScreenAwake)
      Toggle(isOn: $autoRecordRideCSV) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Auto-Record Ride CSV")
          Text("Starts automatically when real (non-Mock) OBD2 is polling.")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }

      HStack(spacing: 10) {
        Button(telemetry.isRecording ? "Stop Ride CSV" : "Start Ride CSV") {
          if telemetry.isRecording {
            telemetry.stopRideRecording()
          } else {
            telemetry.startRideRecording()
          }
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(CrispProminentButtonStyle(
          tint: telemetry.isRecording ? theme.danger : theme.success,
          compact: true,
          cornerRadius: 8
        ))
        .disabled(telemetry.connectedDeviceId == nil && !telemetry.isRecording)

        if let hc = telemetry.healthCheck {
          Text("MIL: \(hc.milOn == true ? "ON" : "OFF") (\(hc.dtcCount ?? 0) DTC)")
            .font(.caption.monospaced())
            .foregroundStyle(hc.milOn == true ? theme.danger : theme.textSecondary)
        }
      }
    }
  }

  // MARK: - Saved Rides

  private var ridesHistorySection: some View {
    Section("Saved Rides (\(telemetry.rides.count))") {
      if telemetry.rides.isEmpty {
        Text("No rides recorded yet.")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        ForEach(telemetry.rides) { ride in
          HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
              Text(ride.displayName)
                .font(.caption.bold())
                .lineLimit(1)
              HStack(spacing: 6) {
                Text(rideSummaryLine(ride))
                  .font(.caption2.monospacedDigit())
                  .foregroundStyle(.secondary)
                if ride.hasCSV {
                  Text(ride.allCsvFileNames.count > 1 ? "CSV×\(ride.allCsvFileNames.count)" : "CSV")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(theme.accentBlue)
                }
                if ride.hasEventLog {
                  Text("LOG")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(theme.textSecondary)
                }
              }
            }
            Spacer()
            if ride.hasCSV {
              ShareLink(item: URL(fileURLWithPath: ride.filePath)) {
                Image(systemName: "tablecells")
              }
              .buttonStyle(.borderless)
              .accessibilityLabel("Share CSV for \(ride.displayName)")
            }
            if let logPath = ride.eventLogFilePath, ride.hasEventLog {
              ShareLink(item: URL(fileURLWithPath: logPath)) {
                Image(systemName: "doc.text")
              }
              .buttonStyle(.borderless)
              .accessibilityLabel("Share event log for \(ride.displayName)")
            }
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

  private var diagnosticsSection: some View {
    Section {
      Button {
        showDiagnosticsSheet = true
      } label: {
        HStack {
          Label("Diagnostics", systemImage: "wrench.and.screwdriver")
          Spacer()
          Image(systemName: "chevron.right")
            .font(.caption)
            .foregroundStyle(.tertiary)
        }
      }
    }
  }

  private func rideSummaryLine(_ ride: RideSummary) -> String {
    var parts: [String] = []
    if ride.hasCSV {
      parts.append(String(format: "%.2f km", ride.distanceEstKm))
    } else {
      parts.append("Voice/Nav")
    }
    if let ended = ride.endedAtMs, ended > ride.startedAtMs {
      let mins = max(1, Int(((Double(ended - ride.startedAtMs)) / 60_000.0).rounded()))
      parts.append("\(mins) min")
    }
    if let avg = ride.avgKmpl {
      parts.append(String(format: "%.1f km/L", avg))
    }
    return parts.joined(separator: " · ")
  }
}

private struct OBD2LiveBadge: View {
  let telemetry: TelemetryStore
  @ObservedObject var displayClock: TelemetryDisplayClock
  let theme: AppTheme

  private var text: String {
    if telemetry.connectedDeviceId != nil {
      return telemetry.isMockMode ? "Mock 5.0 Hz" : String(format: "%.1f Hz", telemetry.sweepHz)
    }
    if telemetry.connectingDeviceId != nil { return "Connecting…" }
    if telemetry.reconnecting { return "Reconnecting…" }
    return "Disconnected"
  }

  var body: some View {
    let _ = displayClock.tick
    Text(text)
      .font(.caption.monospaced())
      .foregroundStyle(telemetry.connectedDeviceId != nil ? theme.success : theme.textSecondary)
  }
}

private struct LiveTankStatusView: View {
  let telemetry: TelemetryStore
  @ObservedObject var displayClock: TelemetryDisplayClock
  let theme: AppTheme

  var body: some View {
    let _ = displayClock.tick
    let capacity = max(telemetry.fuelTank.capacityL, 0.1)
    let fraction = min(1.0, max(0.0, telemetry.fuelTank.remainingL / capacity))
    let estRangeKm = LiveContextSnapshot.estimateConservativeRangeKm(
      remainingL: telemetry.fuelTank.remainingL,
      avgKmpl: telemetry.activeRide?.avgKmpl ?? 35.0,
      reserveL: telemetry.fuelTank.reserveL
    )

    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(String(format: "Tank: %.1f / %.0f L", telemetry.fuelTank.remainingL, telemetry.fuelTank.capacityL))
          .font(.subheadline.monospacedDigit().bold())
        if let range = estRangeKm {
          Text("· ~\(range) km")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button("Refill") {
          telemetry.refillTank()
        }
        .font(.caption2.weight(.semibold))
        .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
      }
      ProgressView(value: fraction)
        .tint(telemetry.fuelTank.remainingL <= telemetry.fuelTank.reserveL ? theme.warning : theme.success)
    }
  }
}

private struct OBD2ScanSheet: View {
  @ObservedObject var telemetry: TelemetryStore
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section {
          HStack {
            Text(telemetry.isScanning ? "Scanning for ELM327 BLE adapters…" : telemetry.statusMessage)
              .font(.caption)
              .foregroundStyle(.secondary)
            Spacer()
            if telemetry.isScanning {
              ProgressView()
                .controlSize(.small)
            }
          }
          Button(telemetry.isScanning ? "Stop Scan" : "Scan Again") {
            if telemetry.isScanning {
              telemetry.stopScan()
            } else {
              telemetry.startScan()
            }
          }
          .font(.caption.weight(.semibold))
          .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
        }

        Section("Nearby Devices (\(telemetry.devices.count))") {
          if telemetry.devices.isEmpty {
            Text("No BLE devices found yet.")
              .font(.caption)
              .foregroundStyle(.secondary)
          } else {
            ForEach(telemetry.devices) { dev in
              Button {
                telemetry.connectDevice(dev)
                dismiss()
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
      .navigationTitle("Scan OBD2 BLE")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Done") {
            telemetry.stopScan()
            dismiss()
          }
          .bold()
        }
      }
    }
  }
}
