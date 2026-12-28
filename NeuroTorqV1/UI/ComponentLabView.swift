import SwiftUI

struct ComponentLabView: View {
  @ObservedObject var stt: STTSession
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  let telemetry: TelemetryStore
  var embedInNavigationStack: Bool = true

  @State private var selectedSection = 0

  var body: some View {
    let content = VStack(spacing: 8) {
      Picker("Component", selection: $selectedSection) {
        Text("STT").tag(0)
        Text("LLM").tag(1)
        Text("TTS").tag(2)
      }
      .pickerStyle(.segmented)
      .padding(.horizontal)

      if selectedSection == 0 {
        STTLabPane(session: stt)
      } else if selectedSection == 1 {
        LLMLabPane(llm: llm, telemetry: telemetry)
      } else {
        TTSLabPane(tts: tts)
      }
    }

    if embedInNavigationStack {
      NavigationStack {
        content
          .navigationTitle("Component Lab")
          .navigationBarTitleDisplayMode(.inline)
      }
    } else {
      content
    }
  }
}

private struct STTLabPane: View {
  @ObservedObject var session: STTSession
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    Form {
      Section("Model & Tuning") {
        Picker("Model", selection: $session.selectedModel) {
          ForEach(STTModelOption.allCases) { option in
            Text("\(option.shortName) (\(option.paramsLabel))").tag(option)
          }
        }
        .disabled(session.isRecording || session.isLoading)

        Picker("Update Interval", selection: $session.updateInterval) {
          Text("0.1s").tag(0.1 as TimeInterval)
          Text("0.2s").tag(0.2 as TimeInterval)
          Text("0.5s").tag(0.5 as TimeInterval)
        }
        .pickerStyle(.segmented)
        .disabled(session.isRecording || session.isLoading)

        Toggle("Single-Thread ORT (1T)", isOn: $session.singleThreadORT)
          .disabled(session.isRecording || session.isLoading)

        TextField("Keyterms (comma-separated)", text: $session.keytermsText, axis: .vertical)
          .font(.caption)
          .lineLimit(2...4)

        HStack(spacing: 8) {
          BalancedActionButton(
            title: session.isLoading ? "Loading…" : (session.loadedModel == session.selectedModel ? "Reload" : "Load"),
            systemImage: session.loadedModel == session.selectedModel ? "arrow.clockwise" : "arrow.down.circle",
            isPrimary: true,
            isLoading: session.isLoading
          ) {
            Task { await session.loadSelectedModel() }
          }
          .disabled(session.isLoading || session.isRecording)

          BalancedActionButton(
            title: "Apply Keyterms",
            systemImage: "text.badge.checkmark"
          ) {
            session.applyDynamicKeyterms(session.parsedKeyterms)
          }
          .disabled(!session.isReadyForMic || !session.selectedModel.isStreaming)
        }
        Text(session.status)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Section("Live Mic") {
        MicGateControlStrip(session: session)
        if session.isRecording {
          MicMeterBarView(meter: session.micMeter, isMicMuted: session.isMicMuted, gateMode: session.micGateMode)
        }
        BalancedActionButton(
          title: session.isRecording ? "Stop Mic" : "Start Mic",
          systemImage: session.isRecording ? "stop.fill" : "mic.fill",
          isPrimary: true,
          tint: session.isRecording ? theme.danger : theme.accentBlue
        ) {
          session.toggleRecording()
        }
        .disabled(!session.isReadyForMic)

        if !session.liveText.isEmpty {
          Text(session.liveText)
            .font(.callout.italic())
            .foregroundStyle(.secondary)
        }
        ForEach(session.lines.reversed()) { line in
          VStack(alignment: .leading, spacing: 2) {
            Text(line.text)
            Text("\(line.latencyMs) ms · \(String(format: "%.1fs", line.durationSec))")
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
      }
    }
  }
}

private struct LLMLabPane: View {
  @ObservedObject var llm: LLMSession
  let telemetry: TelemetryStore
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let theme = AppTheme.make(for: colorScheme)
    Form {
      Section("Backend & Compute") {
        Picker("Backend", selection: $llm.selectedBackend) {
          ForEach(LLMBackendKind.allCases) { kind in
            Text("\(kind.shortName) (\(kind.sizeLabel))").tag(kind)
          }
        }
        .disabled(llm.isLoading || llm.isGenerating)

        if llm.selectedBackend.requiresDownload {
          let present = llm.downloader.isPresent(llm.selectedBackend)
          HStack {
            if llm.downloader.isDownloading {
              ProgressView(value: llm.downloader.progress)
              Button("Cancel") { llm.downloader.cancel() }
                .font(.caption.weight(.semibold))
                .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
            } else if !present {
              Button("Download GGUF") {
                llm.downloader.download(llm.selectedBackend)
              }
              .font(.caption.weight(.semibold))
              .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))
            } else {
              Text(String(format: "Downloaded (%.0f MB)", llm.downloader.diskSizeMB(for: llm.selectedBackend) ?? 0))
                .font(.caption)
                .foregroundStyle(theme.success)
              Spacer()
              Button("Delete", role: .destructive) {
                llm.downloader.delete(llm.selectedBackend)
              }
              .font(.caption.weight(.semibold))
              .buttonStyle(CrispBorderedButtonStyle(tint: theme.danger, compact: true, cornerRadius: 8))
            }
          }
          Picker("Compute", selection: $llm.nGpuLayers) {
            Text("Metal GPU (99)").tag(Int32(99))
            Text("CPU Only (0)").tag(Int32(0))
          }
          .pickerStyle(.segmented)

          Stepper("CPU Threads: \(llm.cpuThreads)", value: $llm.cpuThreads, in: 2...6)
        }

        Stepper("Max Tokens: \(llm.maxTokens)", value: $llm.maxTokens, in: 24...256, step: 16)
        Toggle("Hybrid Prefix Cache", isOn: $llm.usePrefixCache)

        HStack(spacing: 8) {
          BalancedActionButton(
            title: llm.isLoading ? "Loading…" : "Load LLM",
            systemImage: "arrow.clockwise",
            isPrimary: true,
            isLoading: llm.isLoading
          ) {
            Task { await llm.loadSelectedBackend() }
          }
          .disabled(llm.isLoading || llm.isGenerating)

          BalancedActionButton(
            title: "4 Queries",
            systemImage: "play.fill"
          ) {
            Task { await llm.runBikeQuerySweep(repeatCount: 1) }
          }
          .disabled(!llm.isReady || llm.isGenerating)

          BalancedActionButton(
            title: "Copy MD",
            systemImage: "doc.on.doc"
          ) {
            llm.copyMarkdownReport()
          }
          .disabled(llm.results.isEmpty)
        }
        Text(llm.status)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Section("Prompt Test") {
        HStack {
          TextField("Ask a question…", text: $llm.customPrompt)
          Button("Send") {
            Task { await llm.sendCustomPrompt(telemetry: telemetry) }
          }
          .font(.subheadline.weight(.semibold))
          .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))
          .disabled(!llm.isReady || llm.isGenerating)
        }
        if !llm.streamingText.isEmpty {
          Text(llm.streamingText)
            .font(.callout)
        }
        ForEach(llm.results.reversed()) { r in
          VStack(alignment: .leading, spacing: 2) {
            Text(r.query).font(.caption.bold())
            Text(r.responseText).font(.caption)
            Text(String(format: "TTFT %.0f ms · 1st Sent %.0f ms · %.1f tok/s · %@",
                        r.ttftMs, r.firstSentenceMs ?? -1, r.decodeTokPerSec, r.computeLabel))
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
      }
    }
  }
}

private struct TTSLabPane: View {
  @ObservedObject var tts: TTSSession

  var body: some View {
    Form {
      Section("Engine & Voice") {
        Picker("Backend", selection: $tts.selectedBackend) {
          ForEach(TTSBackendKind.allCases) { kind in
            Text("\(kind.shortName) (\(kind.computeTag))").tag(kind)
          }
        }
        .disabled(tts.isLoading || tts.isSpeaking)

        if tts.selectedBackend == .phonon31mANE {
          Picker("Mimi Precision", selection: $tts.phononMimiMode) {
            ForEach(PhononMimiMode.allCases) { mode in
              Text(mode.label).tag(mode)
            }
          }
          .pickerStyle(.segmented)
        }

        Picker("Voice", selection: $tts.selectedVoice) {
          ForEach(tts.availableVoices, id: \.self) { voice in
            Text(voice).tag(voice)
          }
        }

        HStack(spacing: 8) {
          BalancedActionButton(
            title: tts.isLoading ? "Loading…" : "Load TTS",
            systemImage: "arrow.clockwise",
            isPrimary: true,
            isLoading: tts.isLoading
          ) {
            Task { await tts.loadSelectedBackend() }
          }
          .disabled(tts.isLoading || tts.isSpeaking)

          BalancedActionButton(
            title: "4 Replies",
            systemImage: "play.fill"
          ) {
            Task { await tts.runBenchmarkSweep() }
          }
          .disabled(!tts.isReady || tts.isSpeaking)

          BalancedActionButton(
            title: "Copy MD",
            systemImage: "doc.on.doc"
          ) {
            tts.copyMarkdownReport()
          }
          .disabled(tts.results.isEmpty)
        }
        Text(tts.status)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Section("Speak Custom Text") {
        TextField("Text to speak", text: $tts.customText, axis: .vertical)
        BalancedActionButton(
          title: "Speak",
          systemImage: "waveform",
          isPrimary: true
        ) {
          Task { await tts.speakCustomText() }
        }
        .disabled(!tts.isReady || tts.isSpeaking)

        ForEach(tts.results.reversed()) { r in
          VStack(alignment: .leading, spacing: 2) {
            Text(r.text).font(.caption)
            Text(String(format: "TTFA %.0f ms · %.1fx RTFx · %.2fs audio",
                        r.ttfaMs, r.rtfx, r.audioDurationSec))
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
      }
    }
  }
}

struct STTBenchmarkView: View {
  @ObservedObject var session: STTSession
  var embedInNavigationStack: Bool = true

  var body: some View {
    let list = List {
      Section("two_cities.wav Benchmark") {
        Toggle("Include Non-Streaming Models", isOn: $session.includeNonStreamingInSweep)
        HStack(spacing: 8) {
          BalancedActionButton(
            title: "Bench",
            systemImage: "gauge.with.dots.needle.67percent",
            isPrimary: true
          ) {
            Task { await session.benchmarkSelectedModel() }
          }
          .disabled(session.isBenchmarking || session.isLoading)

          BalancedActionButton(
            title: "Sweep All",
            systemImage: "play.fill"
          ) {
            Task { await session.benchmarkSweep() }
          }
          .disabled(session.isBenchmarking || session.isLoading)

          BalancedActionButton(
            title: "Copy MD",
            systemImage: "doc.on.doc"
          ) {
            session.copyMarkdownReport()
          }
          .disabled(session.benchmarkResults.isEmpty)
        }
        if !session.benchmarkStatus.isEmpty {
          Text(session.benchmarkStatus)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      Section("Results") {
        ForEach(session.benchmarkResults) { res in
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              Text(res.model.displayName).font(.subheadline.bold())
              Spacer()
              Text(String(format: "Avg %.0f ms", res.avgLatencyMs))
                .font(.subheadline.monospacedDigit().bold())
            }
            Text(String(
              format: "Load %.0f ms · Min/Max %u–%u ms · RTF %.3f · +%.1f MB (Peak %.1f MB) · %d kt",
              res.loadMs, res.minLatencyMs, res.maxLatencyMs, res.rtf,
              res.modelMemoryDeltaMB, res.memoryPeakMB, res.keytermCount
            ))
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
          }
        }
      }
    }

    if embedInNavigationStack {
      NavigationStack {
        list
          .navigationTitle("STT Benchmark")
          .navigationBarTitleDisplayMode(.inline)
      }
    } else {
      list
    }
  }
}
