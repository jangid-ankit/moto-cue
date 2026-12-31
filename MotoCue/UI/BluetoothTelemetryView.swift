import SwiftUI

struct BluetoothTelemetryView: View {
  @ObservedObject var honda: HondaBTUStore
  @ObservedObject var telemetry: TelemetryStore
  @Environment(\.colorScheme) private var colorScheme

  @State private var showScanSheet = false
  @State private var showDiagnosticsSheet = false
  @State private var showBikeProfileSheet = false
  @AppStorage(TelemetryStore.autoRecordRideKey) private var autoRecordRideCSV: Bool = false

  private var theme: AppTheme { AppTheme.make(for: colorScheme) }

  var body: some View {
    NavigationStack {
      List {
        bikeConnectionsSection
        bikeProfileSection
        tankAndRideSection
        diagnosticsSection
        ridesHistorySection
      }
      .navigationTitle("Bike & Rides")
      .navigationBarTitleDisplayMode(.inline)
      .sheet(isPresented: $showScanSheet) {
        OBD2ScanSheet(telemetry: telemetry)
          .applyAppAppearance()
      }
      .sheet(isPresented: $showBikeProfileSheet) {
        BikeProfileEditorSheet(telemetry: telemetry)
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

  // MARK: - Bike Profile & Operating Ranges

  private var bikeProfileSection: some View {
    let profile = telemetry.activeBikeProfile
    let oilOpt = "\(Int((profile.ranges.oilTempC.optimalMin ?? 80).rounded()))–\(Int((profile.ranges.oilTempC.optimalMax ?? 100).rounded()))°C"
    let ecoMin = Int((profile.ranges.rpm.optimalMin ?? 1200).rounded())
    let ecoMax = Int((profile.ranges.rpm.optimalMax ?? 2500).rounded())
    let warnStart = Int(profile.oilWarningStartC.rounded())

    return Section("Bike Profile & Ranges") {
      Button {
        showBikeProfileSheet = true
      } label: {
        HStack(spacing: 10) {
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(profile.name)
                .font(.subheadline.bold())
                .foregroundStyle(.primary)
              if telemetry.isCustomizedBuiltInProfile(profile.id) {
                Text("Custom")
                  .font(.caption2.weight(.semibold))
                  .foregroundStyle(theme.accentBlue)
              }
            }
            Text("Oil opt \(oilOpt), warn ≥\(warnStart)°C · Eco \(ecoMin)–\(ecoMax) RPM · \(Int(profile.tankCapacityL.rounded())) L")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Spacer()
          Image(systemName: "chevron.right")
            .font(.caption)
            .foregroundStyle(.tertiary)
        }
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
      avgKmpl: telemetry.activeRide?.avgKmpl ?? telemetry.rideAggregates.avgKmpl ?? telemetry.activeBikeProfile.fuelModel.fallbackKmpl,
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

private struct BikeProfileEditorSheet: View {
  @ObservedObject var telemetry: TelemetryStore
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme

  @State private var draft: BikeProfile
  @State private var hasChanges = false

  init(telemetry: TelemetryStore) {
    self.telemetry = telemetry
    self._draft = State(initialValue: telemetry.activeBikeProfile)
  }

  private var theme: AppTheme { AppTheme.make(for: colorScheme) }
  private var isBuiltIn: Bool { BikeProfileCatalog.isBuiltIn(draft.id) }
  private var isCustomizedBuiltIn: Bool { telemetry.isCustomizedBuiltInProfile(draft.id) }

  var body: some View {
    NavigationStack {
      Form {
        profilePickerSection
        specsSection
        oilRangesSection
        rpmRangesSection
        throttleAndEconomySection
        actionsSection
      }
      .navigationTitle("Bike Profile & Ranges")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") {
            telemetry.saveBikeProfile(draft)
            draft = telemetry.activeBikeProfile
            hasChanges = false
            dismiss()
          }
          .bold()
          .disabled(!hasChanges && draft == telemetry.activeBikeProfile)
        }
      }
    }
  }

  private var profilePickerSection: some View {
    Section("Active Profile") {
      ForEach(telemetry.availableBikeProfiles) { profile in
        Button {
          telemetry.selectBikeProfile(id: profile.id)
          draft = telemetry.activeBikeProfile
          hasChanges = false
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(profile.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
              Text("\(profile.coolingType.rawValue) · \(profile.cylinders)-cyl · \(Int(profile.tankCapacityL.rounded())) L")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if profile.id == telemetry.activeBikeProfile.id {
              Image(systemName: "checkmark")
                .font(.caption.bold())
                .foregroundStyle(theme.accentBlue)
            }
          }
        }
      }

      Button {
        let copy = telemetry.duplicateActiveBikeProfile()
        draft = copy
        hasChanges = false
      } label: {
        Label("Add Custom Bike (Duplicate)", systemImage: "plus")
          .font(.subheadline.weight(.semibold))
      }
    }
  }

  private var specsSection: some View {
    Section("Bike Specs & Tank") {
      TextField("Profile name", text: binding(\.name))
        .autocorrectionDisabled()
      Picker("Cooling", selection: binding(\.coolingType)) {
        Text("Air-cooled").tag(BikeCoolingType.airCooled)
        Text("Oil-cooled").tag(BikeCoolingType.oilCooled)
        Text("Liquid-cooled").tag(BikeCoolingType.liquidCooled)
      }
      Stepper("Cylinders: \(draft.cylinders)", value: binding(\.cylinders), in: 1...6)
      Toggle("Has Liquid Coolant Sensor", isOn: binding(\.hasCoolantSensor))
      Stepper(
        String(format: "Tank Capacity: %.1f L", draft.tankCapacityL),
        value: binding(\.tankCapacityL),
        in: 3.0...40.0,
        step: 0.5
      )
      Stepper(
        String(format: "Reserve Fuel: %.1f L", draft.reserveL),
        value: binding(\.reserveL),
        in: 0.0...min(10.0, draft.tankCapacityL),
        step: 0.5
      )
      Stepper(
        String(format: "Fallback Economy: %.0f km/L", draft.fuelModel.fallbackKmpl),
        value: binding(\.fuelModel.fallbackKmpl),
        in: 10.0...90.0,
        step: 1.0
      )
    }
  }

  private var oilRangesSection: some View {
    let oil = draft.ranges.oilTempC
    let warnMax = Int((oil.warningMax ?? 119).rounded())
    return Section {
      optionalTempStepper("Cold below", value: optionalBinding(\.ranges.oilTempC.coldBelow, fallback: 65), range: 30...90)
      optionalTempStepper("Optimal min", value: optionalBinding(\.ranges.oilTempC.optimalMin, fallback: 80), range: 50...110)
      optionalTempStepper("Optimal max", value: optionalBinding(\.ranges.oilTempC.optimalMax, fallback: 100), range: 70...120)
      optionalTempStepper("Normal max", value: optionalBinding(\.ranges.oilTempC.normalMax, fallback: 109), range: 80...130)
      optionalTempStepper("Warning max", value: optionalBinding(\.ranges.oilTempC.warningMax, fallback: 119), range: 90...150)
    } header: {
      Text("Oil Temperature (°C)")
    } footer: {
      Text("Above \(warnMax)°C is treated as critical high.")
    }
  }

  private var rpmRangesSection: some View {
    Section("RPM Zones") {
      optionalRpmStepper("Eco min", value: optionalBinding(\.ranges.rpm.optimalMin, fallback: 1200), range: 800...5000)
      optionalRpmStepper("Eco max", value: optionalBinding(\.ranges.rpm.optimalMax, fallback: 2500), range: 1200...8000)
      optionalRpmStepper("Normal max", value: optionalBinding(\.ranges.rpm.normalMax, fallback: 5499), range: 2000...14000)
      optionalRpmStepper("Warning max", value: optionalBinding(\.ranges.rpm.warningMax, fallback: 5999), range: 2500...15000)
      Stepper(
        "Redline: \(Int(draft.ranges.rpmRedline.rounded())) RPM",
        value: binding(\.ranges.rpmRedline),
        in: 3000...16000,
        step: 250
      )
      Stepper(
        "Cluster max: \(Int(draft.ranges.rpmGaugeMax.rounded())) RPM",
        value: binding(\.ranges.rpmGaugeMax),
        in: 4000...18000,
        step: 250
      )
    }
  }

  private var throttleAndEconomySection: some View {
    Section("Throttle, Economy & Fuel Trim") {
      optionalIntStepper("Avg throttle eco max", unit: "%", value: optionalBinding(\.ranges.avgThrottlePct.optimalMax, fallback: 30), range: 10...60, step: 5)
      optionalIntStepper("Avg throttle normal max", unit: "%", value: optionalBinding(\.ranges.avgThrottlePct.normalMax, fallback: 50), range: 20...80, step: 5)
      optionalIntStepper("Avg throttle spirited max", unit: "%", value: optionalBinding(\.ranges.avgThrottlePct.warningMax, fallback: 70), range: 30...95, step: 5)
      optionalIntStepper("Economy critical below", unit: "km/L", value: optionalBinding(\.ranges.rideAvgKmpl.criticalLowBelow, fallback: 22), range: 5...60, step: 1)
      optionalIntStepper("Economy low below", unit: "km/L", value: optionalBinding(\.ranges.rideAvgKmpl.warningLowBelow, fallback: 28), range: 10...70, step: 1)
      optionalIntStepper("Economy optimal min", unit: "km/L", value: optionalBinding(\.ranges.rideAvgKmpl.optimalMin, fallback: 36), range: 15...90, step: 1)
      optionalIntStepper("STFT warning limit", unit: "%", value: symmetricStftBinding(high: \.ranges.stftPct.normalMax, low: \.ranges.stftPct.warningLowBelow, fallback: 10), range: 5...25, step: 1)
      optionalIntStepper("STFT critical limit", unit: "%", value: symmetricStftBinding(high: \.ranges.stftPct.warningMax, low: \.ranges.stftPct.criticalLowBelow, fallback: 20), range: 10...35, step: 1)
    }
  }

  @ViewBuilder
  private var actionsSection: some View {
    if isBuiltIn && (isCustomizedBuiltIn || hasChanges) {
      Section {
        Button(role: .destructive) {
          telemetry.resetOrDeleteBikeProfile(id: draft.id)
          draft = telemetry.activeBikeProfile
          hasChanges = false
        } label: {
          Label("Reset to Default Ranges", systemImage: "arrow.counterclockwise")
        }
      }
    } else if !isBuiltIn {
      Section {
        Button(role: .destructive) {
          telemetry.resetOrDeleteBikeProfile(id: draft.id)
          draft = telemetry.activeBikeProfile
          hasChanges = false
        } label: {
          Label("Delete Custom Profile", systemImage: "trash")
        }
      }
    }
  }

  private func binding<T>(_ keyPath: WritableKeyPath<BikeProfile, T>) -> Binding<T> {
    Binding(
      get: { draft[keyPath: keyPath] },
      set: {
        draft[keyPath: keyPath] = $0
        hasChanges = true
      }
    )
  }

  private func optionalBinding(_ keyPath: WritableKeyPath<BikeProfile, Double?>, fallback: Double) -> Binding<Double> {
    Binding(
      get: { draft[keyPath: keyPath] ?? fallback },
      set: {
        draft[keyPath: keyPath] = $0
        hasChanges = true
      }
    )
  }

  private func symmetricStftBinding(
    high: WritableKeyPath<BikeProfile, Double?>,
    low: WritableKeyPath<BikeProfile, Double?>,
    fallback: Double
  ) -> Binding<Double> {
    Binding(
      get: { abs(draft[keyPath: high] ?? fallback) },
      set: {
        let clamped = abs($0)
        draft[keyPath: high] = clamped
        draft[keyPath: low] = -clamped
        hasChanges = true
      }
    )
  }

  private func optionalTempStepper(_ label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
    Stepper("\(label): \(Int(value.wrappedValue.rounded()))°C", value: value, in: range, step: 1)
  }

  private func optionalRpmStepper(_ label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
    Stepper("\(label): \(Int(value.wrappedValue.rounded())) RPM", value: value, in: range, step: 100)
  }

  private func optionalIntStepper(
    _ label: String,
    unit: String,
    value: Binding<Double>,
    range: ClosedRange<Double>,
    step: Double
  ) -> some View {
    Stepper("\(label): \(Int(value.wrappedValue.rounded())) \(unit)", value: value, in: range, step: step)
  }
}
