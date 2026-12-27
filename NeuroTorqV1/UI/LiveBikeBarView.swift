import SwiftUI

struct LiveBikeBarView: View {
  @ObservedObject var honda: HondaBTUStore
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject var rideVoice: RideVoiceCoordinator

  private var hondaDotColor: Color {
    if honda.snapshot.isReady { return .green }
    if honda.snapshot.isConnected { return .blue }
    if honda.snapshot.enabled { return .orange }
    return .secondary
  }

  private var obdDotColor: Color {
    if telemetry.connectedDeviceId != nil { return .green }
    if telemetry.connectingDeviceId != nil || telemetry.reconnecting { return .orange }
    return .secondary
  }

  var body: some View {
    VStack(spacing: 6) {
      HStack(spacing: 8) {
        // Honda BTU status + quick toggle
        Button {
          if honda.snapshot.canRequestMode && !honda.snapshot.isReady {
            honda.requestPhoneMode()
          } else {
            honda.setEnabled(!honda.snapshot.enabled)
          }
        } label: {
          HStack(spacing: 5) {
            Circle()
              .fill(hondaDotColor)
              .frame(width: 8, height: 8)
            Text("CB350RS")
              .font(.caption.bold())
            Text(hondaShortStatus)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .background(.quaternary.opacity(0.6), in: Capsule())
        }
        .buttonStyle(.plain)

        // OBD2 pill + quick reconnect / cancel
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
              .fill(obdDotColor)
              .frame(width: 8, height: 8)
            Text("OBD2")
              .font(.caption.bold())
            Text(obdShortStatus)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .background(.quaternary.opacity(0.6), in: Capsule())
        }
        .buttonStyle(.plain)

        Spacer(minLength: 4)

        // Ride Voice status chip
        HStack(spacing: 4) {
          Image(systemName: rideVoice.isRideVoiceArmed ? "waveform.circle.fill" : "waveform.circle")
            .foregroundStyle(rideVoice.isRideVoiceArmed ? .green : .secondary)
            .font(.caption)
          Text(rideVoice.ridePhase.displayLabel)
            .font(.caption2.bold())
            .foregroundStyle(rideVoice.isRideVoiceArmed ? .primary : .secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
          (rideVoice.isRideVoiceArmed ? Color.green.opacity(0.15) : Color.secondary.opacity(0.12)),
          in: Capsule()
        )
      }

      if telemetry.connectedDeviceId != nil {
        let rpm = telemetry.metrics[0x0C]?.numericValue.map { "\(Int($0.rounded())) RPM" } ?? "— RPM"
        let spd = telemetry.metrics[0x0D]?.numericValue.map { "\(Int($0.rounded())) km/h" } ?? "— km/h"
        let oil = telemetry.metrics[0x5C]?.numericValue.map { "\(Int($0.rounded()))°C" } ?? "—°C"
        let fuel = String(format: "%.1fL", telemetry.fuelTank.remainingL)

        HStack(spacing: 10) {
          Text(rpm)
          Text("·")
          Text(spd)
          Text("·")
          Text("Oil \(oil)")
          Text("·")
          Text("Fuel \(fuel)")
          Spacer()
          if telemetry.isRecording {
            Label("REC", systemImage: "record.circle.fill")
              .font(.caption2.bold())
              .foregroundStyle(.red)
          }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
      }
    }
    .padding(8)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    .onAppear { telemetry.isTelemetryScreenVisible = true }
    .onDisappear { telemetry.isTelemetryScreenVisible = false }
  }

  private var hondaShortStatus: String {
    if honda.snapshot.isReady { return "Ready" }
    if honda.snapshot.canRequestMode { return "Phone Mode?" }
    return honda.snapshot.state
  }

  private var obdShortStatus: String {
    if telemetry.connectedDeviceId != nil {
      return String(format: "%.1f Hz", telemetry.sweepHz)
    }
    if telemetry.connectingDeviceId != nil { return "Connecting…" }
    if telemetry.reconnecting { return "Reconnecting…" }
    if telemetry.isScanning { return "Scanning…" }
    return telemetry.lastAdapter != nil ? "Tap Reconnect" : "Off"
  }
}
