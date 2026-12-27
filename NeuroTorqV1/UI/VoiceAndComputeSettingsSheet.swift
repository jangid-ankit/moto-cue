import SwiftUI

struct VoiceAndComputeSettingsSheet: View {
  @ObservedObject var app: AppContainer
  @ObservedObject var stt: STTSession
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  @ObservedObject var rideVoice: RideVoiceCoordinator

  @Environment(\.dismiss) private var dismiss
  @AppStorage("lab.pipeline.autoLoadOnLaunch") private var autoLoadOnLaunch: Bool = false
  @AppStorage("ui.showTimingDetails") private var showTimingDetails: Bool = false
  @AppStorage("ui.developerLabEnabled") private var developerLabEnabled: Bool = false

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
        Button {
          applyPreset(zeroGPU: true)
        } label: {
          Label("Zero-GPU", systemImage: "lock.shield")
            .font(.caption.bold())
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(isZeroGPUPresetActive ? .green : .secondary.opacity(0.35))
        .foregroundStyle(isZeroGPUPresetActive ? Color.white : Color.primary)
        .controlSize(.small)
        .disabled(isAnyLoading || stt.isRecording || llm.isGenerating || rideVoice.isRideVoiceArmed)

        Button {
          applyPreset(zeroGPU: false)
        } label: {
          Label("Fast Metal", systemImage: "bolt.fill")
            .font(.caption.bold())
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(isFastMetalPresetActive ? .orange : .secondary.opacity(0.35))
        .foregroundStyle(isFastMetalPresetActive ? Color.white : Color.primary)
        .controlSize(.small)
        .disabled(isAnyLoading || stt.isRecording || llm.isGenerating || rideVoice.isRideVoiceArmed)

        Button {
          Task { await app.loadAllModels() }
        } label: {
          if isAnyLoading {
            ProgressView()
              .controlSize(.small)
              .frame(minWidth: 68)
          } else {
            Text(isStackReady ? "Reload" : "Load All")
              .font(.caption.bold())
              .frame(minWidth: 68)
          }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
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

  private func applyPreset(zeroGPU: Bool) {
    llm.selectedBackend = .llamaLFM3Q4_0
    llm.nGpuLayers = zeroGPU ? 0 : 99
    llm.cpuThreads = 4
    tts.selectedBackend = .phonon31mANE
    tts.phononMimiMode = .fp16Fused
    Task { await app.loadAllModels() }
  }
}
