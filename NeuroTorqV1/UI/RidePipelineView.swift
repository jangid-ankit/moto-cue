import SwiftUI

struct RidePipelineView: View {
  @ObservedObject var stt: STTSession
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  @ObservedObject var honda: HondaBTUStore
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject var rideVoice: RideVoiceCoordinator

  @AppStorage("lab.pipeline.autoLoadOnLaunch") private var autoLoadOnLaunch: Bool = false
  @State private var showSystemPromptSheet = false
  @State private var showAudioSettings = false

  private var isAnyLoading: Bool {
    stt.isLoading || llm.isLoading || tts.isLoading || llm.isSwitchingCompute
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
      VStack(spacing: 10) {
        LiveBikeBarView(honda: honda, telemetry: telemetry, rideVoice: rideVoice)
        statusCards
        stackControlBar
        audioModeControlBar

        ScrollView {
          LazyVStack(alignment: .leading, spacing: 10) {
            if llm.pipelineTurns.isEmpty && !llm.isGenerating {
              Text(
                "Load STT (CPU) + LLM (Metal/CPU) + Phonon TTS (ANE).\nUse Always-On Gated or ENT On-Demand (CallKit HFP) with Auto-Switch GPU↔CPU and Ride Voice."
              )
              .font(.callout)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
              .padding(.top, 28)
              .padding(.horizontal)
            }

            if stt.isRecording && !stt.liveText.isEmpty {
              Text(stt.liveText)
                .font(.callout.italic())
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }

            if llm.isGenerating {
              VStack(alignment: .leading, spacing: 4) {
                Text(tts.isReady ? "Generating & speaking…" : "Generating…")
                  .font(.caption2)
                  .foregroundStyle(.secondary)
                Text(llm.streamingText.isEmpty ? "…" : llm.streamingText)
                  .font(.body)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(10)
              .background(.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }

            ForEach(llm.pipelineTurns.reversed()) { turn in
              VStack(alignment: .leading, spacing: 6) {
                Text(turn.query)
                  .font(.subheadline.bold())
                Text(turn.responseText)
                  .font(.body)
                HStack(spacing: 8) {
                  if let ttfa = turn.totalToFirstAudioMs {
                    Text(String(format: "TTFA %.0f ms", ttfa))
                      .bold()
                      .foregroundStyle(ttfa <= 600 ? .green : (ttfa <= 1000 ? .orange : .red))
                  } else {
                    Text(String(format: "E2E %.0f ms", turn.totalToFirstSentenceMs))
                      .bold()
                      .foregroundStyle(turn.totalToFirstSentenceMs <= 600 ? .green : .orange)
                  }
                  Text(turn.usedFastPath ? "Fast-Path" : String(format: "STT %.0f", turn.sttLatencyMs))
                  if !turn.usedFastPath {
                    Text(String(format: "TTFT %.0f", turn.llmTTFTMs))
                    Text(String(format: "%.1f tok/s", turn.tokPerSec))
                  }
                  Text(String(format: "%.0f MB", turn.combinedMemoryMB))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(12)
              .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            }
          }
          .padding(.vertical, 4)
        }

        bottomControls
      }
      .padding(.horizontal)
      .padding(.bottom, 8)
      .navigationTitle("NeuroTorq Voice")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button {
            llm.copyPipelineMarkdownReport(stt: stt, tts: tts)
          } label: {
            Image(systemName: "doc.on.doc")
          }
          .accessibilityLabel("Copy Markdown report")
          .disabled(llm.pipelineTurns.isEmpty)

          Button {
            showSystemPromptSheet = true
          } label: {
            Image(systemName: "text.bubble")
          }
          .accessibilityLabel("System prompt")

          Button {
            clearPipelineConversation()
          } label: {
            Image(systemName: "trash")
          }
          .accessibilityLabel("Clear conversation")
          .disabled(
            llm.isGenerating
              || isAnyLoading
              || (llm.pipelineTurns.isEmpty
                  && llm.streamingText.isEmpty
                  && stt.lines.isEmpty
                  && stt.liveText.isEmpty)
          )
        }
      }
      .sheet(isPresented: $showSystemPromptSheet) {
        SystemPromptSheet(llm: llm, stt: stt)
      }
    }
  }

  private var statusCards: some View {
    HStack(spacing: 6) {
      MetricTile(
        title: "STT (CPU)",
        value: stt.loadedModel?.shortName ?? "—",
        subtitle: stt.isLoading ? "loading…" : (stt.avgLatencyMs.map { String(format: "%.0f ms", $0) } ?? stt.selectedModel.shortName)
      )
      MetricTile(
        title: "LLM",
        value: llm.loadedBackend?.shortName ?? "—",
        subtitle: llm.isLoading || llm.isSwitchingCompute ? "loading…" : (llm.loadedBackend != nil ? llm.activeComputeTag : (llm.nGpuLayers == 0 ? "CPU" : "Metal"))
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
  }

  private var stackControlBar: some View {
    VStack(spacing: 6) {
      HStack(spacing: 6) {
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
          Task { await loadAllModels() }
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

      HStack(spacing: 10) {
        Toggle(isOn: $rideVoice.autoSwitchComputeOnBackground) {
          HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.2.circlepath")
              .font(.caption2)
            Text("Auto-Switch GPU↔CPU")
              .font(.caption2.bold())
          }
        }
        .toggleStyle(.switch)
        .controlSize(.mini)

        Spacer()

        Toggle("Auto-load", isOn: $autoLoadOnLaunch)
          .font(.caption2)
          .toggleStyle(.switch)
          .controlSize(.mini)
          .fixedSize()
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
  }

  private var audioModeControlBar: some View {
    VStack(spacing: 6) {
      HStack(spacing: 8) {
        Picker("Audio Mode", selection: Binding(
          get: { rideVoice.audioEngineMode },
          set: { rideVoice.setAudioEngineMode($0) }
        )) {
          ForEach(VoiceEngineMode.allCases) { mode in
            Text(mode.shortLabel).tag(mode)
          }
        }
        .pickerStyle(.segmented)

        Button {
          showAudioSettings.toggle()
        } label: {
          Image(systemName: showAudioSettings ? "chevron.up.circle" : "slider.horizontal.3")
            .font(.callout)
        }
        .buttonStyle(.borderless)
      }

      if rideVoice.audioEngineMode == .alwaysOnGated {
        if showAudioSettings || stt.isRecording {
          MicGateControlStrip(session: stt)
        }
        if stt.isRecording {
          MicMeterBarView(
            meter: stt.micMeter,
            isMicMuted: stt.isMicMuted,
            gateMode: stt.micGateMode
          )
        }
      } else {
        VStack(spacing: 6) {
          HStack(spacing: 8) {
            Text("Session:")
              .font(.caption2)
              .foregroundStyle(.secondary)
            Picker("Session Policy", selection: $rideVoice.onDemandAudioPolicy) {
              ForEach(VoiceAudioMode.allCases) { policy in
                Text(policy.label).tag(policy)
              }
            }
            .pickerStyle(.segmented)
          }
          if showAudioSettings {
            Toggle("8s follow-up window after reply", isOn: $rideVoice.followUpWindowEnabled)
              .font(.caption2)
              .toggleStyle(.switch)
              .controlSize(.mini)
            Toggle("Switch Direct mode to A2DP for TTS playback", isOn: $rideVoice.useA2DPForDockedTTS)
              .font(.caption2)
              .toggleStyle(.switch)
              .controlSize(.mini)
          }
        }
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
  }

  private var bottomControls: some View {
    VStack(spacing: 6) {
      VStack(spacing: 2) {
        Text("Ride: \(rideVoice.statusBanner) · LLM: \(llm.status)")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
        Text("STT: \(stt.status)\(tts.player.lastPlaybackDebug.isEmpty ? "" : " · Out: \(tts.player.lastPlaybackDebug)")")
          .font(.caption2)
          .foregroundStyle(.tertiary)
          .lineLimit(2)
      }

      HStack(spacing: 8) {
        // Attached Ride Voice primary button
        Button {
          rideVoice.toggleRideVoice()
        } label: {
          HStack(spacing: 6) {
            Image(systemName: rideVoice.isRideVoiceArmed ? "stop.circle.fill" : "figure.motorcycling")
              .font(.title3)
            Text(rideVoice.isRideVoiceArmed ? "Stop Ride Voice" : "Start Ride Voice")
              .font(.subheadline.bold())
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 11)
        }
        .buttonStyle(.borderedProminent)
        .tint(rideVoice.isRideVoiceArmed ? .red : .green)
        .disabled(isAnyLoading || (!rideVoice.isRideVoiceArmed && llm.selectedBackend.requiresDownload && !llm.downloader.isPresent(llm.selectedBackend)))

        // Secondary attached control: ENT Tap (when On-Demand armed) OR Voice Agent toggle (Always-On)
        if rideVoice.audioEngineMode == .entOnDemand && rideVoice.isRideVoiceArmed {
          Button {
            rideVoice.triggerEntTap()
          } label: {
            Label(
              rideVoice.ridePhase == .entReady ? "Ask (ENT)" : "Cancel",
              systemImage: rideVoice.ridePhase == .entReady ? "mic.badge.plus" : "xmark.circle.fill"
            )
            .font(.subheadline.bold())
            .padding(.vertical, 11)
            .padding(.horizontal, 12)
          }
          .buttonStyle(.borderedProminent)
          .tint(rideVoice.ridePhase == .entReady ? .blue : .orange)
        } else if !rideVoice.isRideVoiceArmed {
          Button {
            Task { await rideVoice.toggleForegroundVoiceAgent() }
          } label: {
            Label(
              stt.isRecording ? "Pause Mic" : "Mic Only",
              systemImage: stt.isRecording ? "pause.circle.fill" : "mic.circle.fill"
            )
            .font(.subheadline.bold())
            .padding(.vertical, 11)
            .padding(.horizontal, 12)
          }
          .buttonStyle(.borderedProminent)
          .tint(stt.isRecording ? .orange : .accentColor)
          .disabled(!stt.isReadyForMic || !llm.isReady || isAnyLoading)
        }

        if llm.isGenerating || tts.isSpeaking {
          Button(role: .destructive) {
            llm.cancelGeneration()
            Task { await tts.stopSpeaking() }
            stt.setMuted(false)
          } label: {
            Image(systemName: "speaker.slash.fill")
              .font(.headline)
              .padding(.vertical, 11)
              .padding(.horizontal, 12)
          }
          .buttonStyle(.borderedProminent)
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
    Task { await loadAllModels() }
  }

  private func loadAllModels() async {
    guard !isAnyLoading else { return }
    let layers = RideVoicePolicy.effectiveGpuLayers(
      savedGpuLayers: llm.nGpuLayers,
      isRideArmed: rideVoice.isRideVoiceArmed,
      autoSwitchOnBackground: rideVoice.autoSwitchComputeOnBackground,
      isAppActive: true)
    async let sttTask: Void = stt.loadSelectedModel()
    async let llmTask: Void = llm.loadSelectedBackend(runtimeGpuLayersOverride: layers)
    async let ttsTask: Void = tts.loadSelectedBackend()
    _ = await (sttTask, llmTask, ttsTask)
  }

  private func clearPipelineConversation() {
    stt.clearTranscript()
    stt.resetGateStats()
    Task { await llm.resetConversation() }
  }
}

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
    VStack(spacing: 4) {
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
