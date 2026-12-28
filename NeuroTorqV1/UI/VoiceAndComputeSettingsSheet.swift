import SwiftUI

struct VoiceAndComputeSettingsSheet: View {
  @ObservedObject var app: AppContainer
  @ObservedObject var stt: STTSession
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  @ObservedObject var rideVoice: RideVoiceCoordinator

  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @AppStorage("lab.pipeline.autoLoadOnLaunch") private var autoLoadOnLaunch: Bool = false
  @AppStorage("ui.showTimingDetails") private var showTimingDetails: Bool = false
  @AppStorage("ui.developerLabEnabled") private var developerLabEnabled: Bool = false
  @AppStorage(AppAppearance.storageKey) private var appearanceRaw: String = AppAppearance.system.rawValue
  @AppStorage(AppAppearance.consoleAlwaysDarkKey) private var consoleAlwaysDark: Bool = false

  private var theme: AppTheme { AppTheme.make(for: colorScheme) }
  private var selectedAppearance: AppAppearance { AppAppearance(rawValue: appearanceRaw) ?? .system }

  private var isAnyLoading: Bool {
    app.isAnyLoading
  }

  private var isStackReady: Bool {
    stt.isReadyForMic && llm.isReady && tts.isReady
  }

  private var isZeroGPUPresetActive: Bool {
    llm.selectedBackend == .llamaLFM3Q4_0
      && llm.nGpuLayers == 0
      && tts.selectedBackend == .phonon31mANE
      && tts.phononMimiMode == .fp16Fused
  }

  private var isFastMetalPresetActive: Bool {
    llm.selectedBackend == .llamaLFM3Q4_0
      && llm.nGpuLayers > 0
      && tts.selectedBackend == .phonon31mANE
      && tts.phononMimiMode == .fp16Fused
  }

  var body: some View {
    NavigationStack {
      Form {
        stackSection
        audioModeSection
        displayAndDeveloperSection
        statusSection
      }
      .navigationTitle("Voice & Compute")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Done") { dismiss() }
            .bold()
        }
      }
      .preferredColorScheme(selectedAppearance.colorScheme)
    }
  }

  private var stackSection: some View {
    Section("Voice Stack & Compute") {
      HStack(spacing: 6) {
        MetricTile(
          title: "STT (CPU)",
          value: stt.loadedModel?.shortName ?? "—",
          subtitle: stt.isLoading
            ? "loading…"
            : (stt.avgLatencyMs.map { String(format: "%.0f ms", $0) } ?? stt.selectedModel.shortName)
        )
        MetricTile(
          title: "LLM",
          value: llm.loadedBackend?.shortName ?? "—",
          subtitle: llm.isLoading || llm.isSwitchingCompute
            ? "loading…"
            : (llm.loadedBackend != nil ? llm.activeComputeTag : (llm.nGpuLayers == 0 ? "CPU" : "Metal"))
        )
        MetricTile(
          title: "TTS",
          value: tts.loadedBackend?.shortName ?? "Off",
          subtitle: tts.isLoading ? "loading…" : tts.activeComputeTag
        )
        MetricTile(
          title: "RAM",
          value: String(format: "%.0f MB", MemorySampler.currentFootprintMB()),
          subtitle: ThermalHelper.label()
        )
      }
      .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))

      HStack(spacing: 8) {
        presetButton(
          title: "Zero-GPU",
          systemImage: "lock.shield",
          isActive: isZeroGPUPresetActive,
          activeTint: theme.success
        ) {
          applyPreset(zeroGPU: true)
        }
        .disabled(isAnyLoading)

        presetButton(
          title: "Fast Metal",
          systemImage: "bolt.fill",
          isActive: isFastMetalPresetActive,
          activeTint: theme.warning
        ) {
          applyPreset(zeroGPU: false)
        }
        .disabled(isAnyLoading)

        Button {
          Task { await app.loadAllModels() }
        } label: {
          HStack(spacing: 4) {
            if isAnyLoading {
              ProgressView()
                .controlSize(.mini)
            } else {
              Image(systemName: "arrow.clockwise")
                .font(.caption2.weight(.semibold))
            }
            Text(isAnyLoading ? "Loading" : (isStackReady ? "Reload" : "Load All"))
              .font(.caption.weight(.semibold))
              .lineLimit(1)
              .minimumScaleFactor(0.8)
          }
          .foregroundStyle(theme.textPrimary)
          .frame(maxWidth: .infinity, minHeight: 38)
          .background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
          .overlay(
            RoundedRectangle(cornerRadius: 10)
              .stroke(theme.border, lineWidth: 1)
          )
        }
        .buttonStyle(.plain)
        .disabled(isAnyLoading || stt.isRecording || llm.isGenerating)
      }

      Toggle(isOn: $rideVoice.autoSwitchComputeOnBackground) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Auto-Switch GPU↔CPU")
          Text("Uses Metal in foreground and CPU while locked/backgrounded.")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }

      Toggle("Auto-Load on Launch", isOn: $autoLoadOnLaunch)
    }
  }

  private var audioModeSection: some View {
    Section("Audio Mode & Session") {
      Picker("Audio Mode", selection: Binding(
        get: { rideVoice.audioEngineMode },
        set: { rideVoice.setAudioEngineMode($0) }
      )) {
        ForEach(VoiceEngineMode.allCases) { mode in
          Text(mode.shortLabel).tag(mode)
        }
      }
      .pickerStyle(.segmented)

      Text(rideVoice.audioEngineMode.subtitle)
        .font(.caption2)
        .foregroundStyle(.secondary)

      if rideVoice.audioEngineMode == .entOnDemand {
        Picker("Session Policy", selection: $rideVoice.onDemandAudioPolicy) {
          ForEach(VoiceAudioMode.allCases) { policy in
            Text(policy.label).tag(policy)
          }
        }
        .pickerStyle(.segmented)

        Toggle("8s Follow-Up Window After Reply", isOn: $rideVoice.followUpWindowEnabled)
        Toggle("Switch Direct Mode to A2DP for TTS", isOn: $rideVoice.useA2DPForDockedTTS)
      } else {
        MicGateControlStrip(session: stt)
      }
    }
  }

  private var displayAndDeveloperSection: some View {
    Section("Display & Developer") {
      VStack(alignment: .leading, spacing: 6) {
        Text("Appearance")
          .font(.subheadline)
        Picker("Appearance", selection: $appearanceRaw) {
          ForEach(AppAppearance.allCases) { option in
            Text(option.label).tag(option.rawValue)
          }
        }
        .pickerStyle(.segmented)
      }

      if selectedAppearance != .dark {
        Toggle(isOn: $consoleAlwaysDark) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Keep Live Console Dark")
            Text("Uses OLED black cluster even in Light Mode.")
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
        }
      }

      Toggle("Show Timing Details", isOn: $showTimingDetails)
      Toggle(isOn: $developerLabEnabled) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Developer Lab")
          Text("Reveals Lab and STT Bench tabs for sweeps & component tests.")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  private var statusSection: some View {
    Section("Runtime Status") {
      LabeledContent("Ride") {
        Text(rideVoice.statusBanner)
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.trailing)
      }
      LabeledContent("LLM") {
        Text(llm.status)
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.trailing)
      }
      LabeledContent("Last Switch") {
        Text(llm.lastComputeSwitch)
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.trailing)
      }
      if !llm.computeSwitchLog.isEmpty {
        VStack(alignment: .leading, spacing: 2) {
          Text("Switch History (n_gpu=\(llm.activeRuntimeGpuLayers))")
            .font(.caption2.bold())
            .foregroundStyle(.secondary)
          ForEach(Array(llm.computeSwitchLog.enumerated()), id: \.offset) { _, entry in
            Text(entry)
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
      }
      LabeledContent("STT") {
        Text(stt.status)
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.trailing)
      }
      if !tts.player.lastPlaybackDebug.isEmpty {
        LabeledContent("Audio Out") {
          Text(tts.player.lastPlaybackDebug)
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
        }
      }
    }
  }

  private func presetButton(
    title: String,
    systemImage: String,
    isActive: Bool,
    activeTint: Color,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Image(systemName: systemImage)
          .font(.caption2.weight(.semibold))
        Text(title)
          .font(.caption.weight(.semibold))
          .lineLimit(1)
          .minimumScaleFactor(0.8)
      }
      .foregroundStyle(isActive ? theme.filledActionForeground : theme.textPrimary)
      .frame(maxWidth: .infinity, minHeight: 38)
      .background(isActive ? activeTint : theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .stroke(isActive ? activeTint : theme.border, lineWidth: isActive ? 0 : 1)
      )
    }
    .buttonStyle(.plain)
  }

  private func applyPreset(zeroGPU: Bool) {
    llm.selectedBackend = .llamaLFM3Q4_0
    llm.nGpuLayers = zeroGPU ? 0 : 99
    llm.cpuThreads = 4
    tts.selectedBackend = .phonon31mANE
    tts.phononMimiMode = .fp16Fused

    let canHotSwitchLLMOnly =
      llm.loadedBackend == .llamaLFM3Q4_0
      && stt.isReadyForMic
      && tts.isReady
      && tts.loadedBackend == .phonon31mANE
      && tts.phononMimiMode == .fp16Fused

    if canHotSwitchLLMOnly || ((stt.isRecording || rideVoice.isRideVoiceArmed) && llm.loadedBackend == .llamaLFM3Q4_0) {
      let targetLayers = RideVoicePolicy.effectiveGpuLayers(
        savedGpuLayers: llm.nGpuLayers,
        isRideArmed: rideVoice.isRideVoiceArmed,
        autoSwitchOnBackground: rideVoice.autoSwitchComputeOnBackground,
        isAppActive: UIApplication.shared.applicationState == .active
      )
      if !zeroGPU && rideVoice.isRideVoiceArmed && !rideVoice.autoSwitchComputeOnBackground {
        llm.status = "Saved Metal preference · stays CPU while Ride Voice armed (enable Auto-Switch for foreground Metal)."
        return
      }
      let reason = zeroGPU ? "Manual Zero-GPU" : "Manual Fast Metal"
      Task { await llm.switchRuntimeGpuLayers(targetLayers, reason: reason) }
      return
    }

    guard !stt.isRecording && !rideVoice.isRideVoiceArmed else { return }
    Task { await app.loadAllModels() }
  }
}
