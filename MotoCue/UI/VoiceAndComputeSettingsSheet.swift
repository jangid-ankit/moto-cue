import SwiftUI

struct VoiceAndComputeSettingsSheet: View {
  @ObservedObject var app: AppContainer
  @ObservedObject var stt: STTSession
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  @ObservedObject var rideVoice: RideVoiceCoordinator

  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @State private var pendingSwitchToMetal = false
  @AppStorage("lab.pipeline.autoLoadOnLaunch") private var autoLoadOnLaunch: Bool = false
  @AppStorage(TelemetryStore.autoRecordRideKey) private var autoRecordRideCSV: Bool = false
  @AppStorage("ui.showTimingDetails") private var showTimingDetails: Bool = false
  @AppStorage("ui.developerLabEnabled") private var developerLabEnabled: Bool = false
  @AppStorage(AppAppearance.storageKey) private var appearanceRaw: String = AppAppearance.system.rawValue
  @AppStorage(AppAppearance.consoleAlwaysDarkKey) private var consoleAlwaysDark: Bool = false

  private var theme: AppTheme { AppTheme.make(for: colorScheme) }
  private var selectedAppearance: AppAppearance { AppAppearance(rawValue: appearanceRaw) ?? .system }

  private var isAnyLoading: Bool {
    app.isAnyLoading
  }

  private var needsLoadOrSync: Bool {
    app.stackLoadPlan(forceReload: false).needsAnyAction
  }

  private var isLLMActuallyOnCPUWhilePreferringMetal: Bool {
    !isAnyLoading
      && !pendingSwitchToMetal
      && llm.selectedBackend == .llamaLFM3Q4_0
      && llm.nGpuLayers > 0
      && llm.loadedBackend != nil
      && llm.activeRuntimeGpuLayers == 0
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
      && !isLLMActuallyOnCPUWhilePreferringMetal
  }

  var body: some View {
    NavigationStack {
      Form {
        stackSection
        audioModeSection
        spotifySection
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
            : (isLLMActuallyOnCPUWhilePreferringMetal
              ? "CPU (pref: M)"
              : (llm.loadedBackend != nil ? llm.activeComputeTag : (llm.nGpuLayers == 0 ? "CPU" : "Metal")))
        )
        MetricTile(
          title: "TTS",
          value: tts.loadedBackend?.shortName ?? "Off",
          subtitle: tts.isLoading ? "loading…" : tts.activeComputeTag
        )
        SystemResourceTile()
      }
      .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))

      HStack(spacing: 8) {
        BalancedActionButton(
          title: "Zero-GPU",
          systemImage: "lock.shield",
          isPrimary: isZeroGPUPresetActive,
          tint: isZeroGPUPresetActive ? theme.success : theme.textPrimary
        ) {
          applyPreset(zeroGPU: true)
        }
        .disabled(isAnyLoading || llm.isGenerating)

        BalancedActionButton(
          title: "Fast Metal",
          systemImage: "bolt.fill",
          isPrimary: isFastMetalPresetActive,
          isPreferredOnly: isLLMActuallyOnCPUWhilePreferringMetal,
          tint: (isFastMetalPresetActive || isLLMActuallyOnCPUWhilePreferringMetal) ? theme.warning : theme.textPrimary
        ) {
          applyPreset(zeroGPU: false)
        }
        .disabled(isAnyLoading || llm.isGenerating)

        BalancedActionButton(
          title: isAnyLoading ? "Loading" : (needsLoadOrSync ? "Load All" : "Reload"),
          systemImage: "arrow.clockwise",
          unselectedBackground: theme.surface,
          isLoading: isAnyLoading
        ) {
          Task { await app.loadAllModels(forceReload: !needsLoadOrSync) }
        }
        .disabled(isAnyLoading || stt.isRecording || llm.isGenerating)
      }

      if isLLMActuallyOnCPUWhilePreferringMetal {
        Text("Running on CPU now (Metal preference saved). Tap Fast Metal to switch back.")
          .font(.caption2)
          .foregroundStyle(theme.warning)
          .fixedSize(horizontal: false, vertical: true)
      }

      Toggle(isOn: $rideVoice.autoSwitchComputeOnBackground) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Auto-Switch GPU↔CPU")
          Text("Drops to CPU on lock; 5s Metal prompt on unlock. Off keeps rides CPU-only.")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }

      Toggle("Auto-Load on Launch", isOn: $autoLoadOnLaunch)
      Toggle(isOn: $autoRecordRideCSV) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Auto-Record Ride CSV")
          Text("Starts automatically when real (non-Mock) OBD2 is polling, including when navigation starts.")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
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

  private var spotifySection: some View {
    SpotifySettingsSection(spotify: app.spotify, theme: theme)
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
            Text("Always uses OLED black, even when System is Light.")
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
      LabeledContent("Mic") {
        Text(stt.micDiagnosticSummary)
          .font(.caption2.monospaced())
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
    rideVoice.dismissMetalSwitchPrompt()
    let willHotSwitchLLMOnly =
      llm.loadedBackend == .llamaLFM3Q4_0
      && stt.isReadyForMic
      && tts.isReady
      && tts.loadedBackend == .phonon31mANE
      && tts.phononMimiMode == .fp16Fused
    let canHotSwitch = willHotSwitchLLMOnly || ((stt.isRecording || rideVoice.isRideVoiceArmed) && llm.loadedBackend == .llamaLFM3Q4_0)
    let isAppActive = UIApplication.shared.applicationState == .active
    let predictedLayers = RideVoicePolicy.effectiveGpuLayers(
      savedGpuLayers: zeroGPU ? 0 : 99,
      isRideArmed: rideVoice.isRideVoiceArmed,
      autoSwitchOnBackground: rideVoice.autoSwitchComputeOnBackground,
      isAppActive: isAppActive
    )
    let shouldHoldMetalFlag = !zeroGPU
      && canHotSwitch
      && predictedLayers > 0
      && llm.activeRuntimeGpuLayers == 0
    if shouldHoldMetalFlag {
      pendingSwitchToMetal = true
    } else if zeroGPU {
      pendingSwitchToMetal = false
    }

    llm.selectedBackend = .llamaLFM3Q4_0
    llm.nGpuLayers = zeroGPU ? 0 : 99
    llm.cpuThreads = 4
    tts.selectedBackend = .phonon31mANE
    tts.phononMimiMode = .fp16Fused

    if canHotSwitch {
      if !zeroGPU && rideVoice.isRideVoiceArmed && !rideVoice.autoSwitchComputeOnBackground {
        pendingSwitchToMetal = false
        llm.status = "Saved Metal preference · stays CPU while Ride Voice armed (enable Auto-Switch for foreground Metal)."
        return
      }
      let reason = zeroGPU ? "Manual Zero-GPU" : "Manual Fast Metal"
      Task {
        defer { pendingSwitchToMetal = false }
        await llm.switchRuntimeGpuLayers(predictedLayers, reason: reason)
      }
      return
    }

    pendingSwitchToMetal = false
    guard !stt.isRecording && !rideVoice.isRideVoiceArmed else { return }
    Task { await app.loadAllModels(forceReload: false) }
  }
}

private struct SpotifySettingsSection: View {
  @ObservedObject var spotify: SpotifyStore
  let theme: AppTheme
  @FocusState private var isClientIDFocused: Bool

  var body: some View {
    Section("Spotify Voice Control") {
      HStack {
        Text("Status")
        Spacer()
        Text(spotify.isConnected ? "Connected" : spotify.statusMessage)
          .font(.caption)
          .foregroundStyle(spotify.isConnected ? theme.success : .secondary)
          .multilineTextAlignment(.trailing)
      }

      VStack(alignment: .leading, spacing: 6) {
        Text("Client ID")
          .font(.caption)
          .foregroundStyle(.secondary)

        HStack(spacing: 8) {
          TextField("Paste Spotify Client ID", text: $spotify.clientID)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .font(.system(.callout, design: .monospaced))
            .focused($isClientIDFocused)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
              if !spotify.isConnected && !spotify.isAuthenticating {
                isClientIDFocused = true
              }
            }
            .disabled(spotify.isConnected || spotify.isAuthenticating)

          if !spotify.isConnected && !spotify.isAuthenticating {
            if !spotify.clientID.isEmpty {
              Button {
                spotify.clientID = ""
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .foregroundStyle(.secondary)
              }
              .buttonStyle(.borderless)
              .accessibilityLabel("Clear Spotify Client ID")
            }

            Button("Paste") {
              if let clip = UIPasteboard.general.string {
                spotify.clientID = clip.trimmingCharacters(in: .whitespacesAndNewlines)
              }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderless)
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
      }

      HStack(spacing: 8) {
        if spotify.isConnected {
          Button("Disconnect", role: .destructive) {
            spotify.disconnect()
          }
        } else {
          Button {
            isClientIDFocused = false
            Task { await spotify.connect() }
          } label: {
            if spotify.isAuthenticating {
              HStack(spacing: 6) {
                ProgressView()
                Text("Connecting…")
              }
            } else {
              Text("Connect Spotify")
            }
          }
          .disabled(
            spotify.isAuthenticating
              || spotify.clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          )
        }
      }

      if spotify.isConnected {
        SpotifyTestControlsRow(spotify: spotify, theme: theme)
      }

      Text("Redirect URI: motocue://spotify-callback. Transport and mode commands (pause, resume, skip, previous, shuffle, repeat) run silently and close the turn immediately. Say \"switch to <name> playlist\" or \"what's playing\". Reconnect once to grant playlist access. iPhone blocks remote Spotify volume.")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

private struct SpotifyTestControlsRow: View {
  @ObservedObject var spotify: SpotifyStore
  let theme: AppTheme
  @State private var isBusy = false
  @State private var feedback: String?
  @State private var isPlayingOverride: Bool?

  private var isPlaying: Bool {
    isPlayingOverride ?? (spotify.lastPlaybackState?.isPlaying == true)
  }

  private var isShuffleOn: Bool {
    spotify.lastPlaybackState?.shuffleState == true
  }

  private var repeatMode: SpotifyRepeatMode {
    spotify.lastPlaybackState?.repeatState ?? .off
  }

  private var nextRepeatMode: SpotifyRepeatMode {
    switch repeatMode {
    case .off: return .context
    case .context: return .track
    case .track: return .off
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Button {
          run(.previous, label: "Previous")
        } label: {
          Image(systemName: "backward.fill")
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .accessibilityLabel("Previous track")

        Button {
          let cmd: SpotifyVoiceCommand = isPlaying ? .pause : .resume
          run(cmd, label: cmd == .pause ? "Paused" : "Playing")
        } label: {
          Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .accessibilityLabel(isPlaying ? "Pause" : "Play")

        Button {
          run(.next, label: "Next")
        } label: {
          Image(systemName: "forward.fill")
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .accessibilityLabel("Next track")

        Button {
          run(.nowPlaying, label: nil)
        } label: {
          Image(systemName: "music.note")
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .accessibilityLabel("What's playing")
      }
      .buttonStyle(.bordered)
      .disabled(isBusy)

      HStack(spacing: 8) {
        Button {
          let target = !isShuffleOn
          run(.setShuffle(enabled: target), label: target ? "Shuffle on" : "Shuffle off")
        } label: {
          Label(isShuffleOn ? "Shuffle On" : "Shuffle", systemImage: "shuffle")
            .font(.caption)
            .frame(maxWidth: .infinity, minHeight: 28)
        }
        .tint(isShuffleOn ? theme.success : nil)
        .accessibilityLabel(isShuffleOn ? "Disable shuffle" : "Enable shuffle")

        Button {
          let next = nextRepeatMode
          run(.setRepeat(mode: next), label: next.spokenLabel)
        } label: {
          Label(
            repeatMode.spokenLabel,
            systemImage: repeatMode == .track ? "repeat.1" : "repeat"
          )
          .font(.caption)
          .frame(maxWidth: .infinity, minHeight: 28)
        }
        .tint(repeatMode != .off ? theme.success : nil)
        .accessibilityLabel("Cycle repeat mode")
      }
      .buttonStyle(.bordered)
      .disabled(isBusy)

      HStack(spacing: 8) {
        if spotify.playlists.isEmpty {
          Button {
            loadPlaylists()
          } label: {
            Label("Load Playlists", systemImage: "music.note.list")
              .font(.caption)
              .frame(maxWidth: .infinity, minHeight: 28)
          }
          .buttonStyle(.bordered)
          .disabled(isBusy)
        } else {
          Menu {
            ForEach(spotify.playlists) { playlist in
              Button(playlist.name) {
                playPlaylist(playlist)
              }
            }
          } label: {
            Label("Playlists (\(spotify.playlists.count))", systemImage: "music.note.list")
              .font(.caption)
              .frame(maxWidth: .infinity, minHeight: 28)
          }
          .buttonStyle(.bordered)
          .disabled(isBusy)
        }

        Button {
          loadPlaylists()
        } label: {
          Image(systemName: "arrow.clockwise")
            .frame(minWidth: 32, minHeight: 28)
        }
        .buttonStyle(.bordered)
        .disabled(isBusy)
        .accessibilityLabel("Refresh playlists")
      }

      if let text = feedback ?? spotify.lastPlaybackState?.spokenSummary() {
        Text(text)
          .font(.caption2)
          .foregroundStyle(theme.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .task {
      if spotify.isConnected && spotify.playlists.isEmpty {
        if let errorMessage = await spotify.refreshPlaylists() {
          feedback = errorMessage
        }
      }
    }
  }

  private func loadPlaylists() {
    isBusy = true
    Task {
      defer { isBusy = false }
      if let errorMessage = await spotify.refreshPlaylists() {
        feedback = errorMessage
      } else if spotify.playlists.isEmpty {
        feedback = "No playlists returned by Spotify."
      } else {
        feedback = "Loaded \(spotify.playlists.count) playlists."
      }
    }
  }

  private func playPlaylist(_ playlist: SpotifyPlaylist) {
    isBusy = true
    Task {
      defer { isBusy = false }
      let result = await spotify.playPlaylist(playlist)
      switch result {
      case .success(let outcome):
        isPlayingOverride = true
        feedback = outcome.spokenMessage ?? "Playing \(playlist.name)."
      case .failure(let error):
        feedback = error.localizedDescription
      }
    }
  }

  private func run(_ command: SpotifyVoiceCommand, label: String?) {
    isBusy = true
    Task {
      defer { isBusy = false }
      let result = await spotify.execute(command)
      switch result {
      case .success(let outcome):
        if let state = outcome.playbackState {
          isPlayingOverride = state.isPlaying
          feedback = outcome.spokenMessage ?? state.spokenSummary()
        } else if let msg = outcome.spokenMessage {
          feedback = msg
        } else {
          if command == .pause { isPlayingOverride = false }
          if command == .resume { isPlayingOverride = true }
          feedback = label ?? "OK"
        }
      case .failure(let error):
        feedback = error.localizedDescription
      }
    }
  }
}

private struct SystemResourceTile: View {
  @State private var ramMB: Double = MemorySampler.currentFootprintMB()
  @State private var thermal: String = ThermalHelper.label()

  var body: some View {
    MetricTile(
      title: "RAM",
      value: String(format: "%.0f MB", ramMB),
      subtitle: thermal
    )
    .task {
      while !Task.isCancelled {
        ramMB = MemorySampler.currentFootprintMB()
        thermal = ThermalHelper.label()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
      }
    }
  }
}
