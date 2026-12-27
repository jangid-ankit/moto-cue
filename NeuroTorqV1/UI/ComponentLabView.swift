import SwiftUI

struct ComponentLabView: View {
  @ObservedObject var stt: STTSession
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  @ObservedObject var telemetry: TelemetryStore

  @State private var selectedSection = 0

  var body: some View {
    NavigationStack {
      VStack(spacing: 8) {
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
      .navigationTitle("Component Lab")
      .navigationBarTitleDisplayMode(.inline)
    }
  }
}

private struct STTLabPane: View {
  @ObservedObject var session: STTSession

  var body: some View {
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

        HStack {
          Button(session.isLoading ? "Loading…" : (session.loadedModel == session.selectedModel ? "Reload" : "Load")) {
            Task { await session.loadSelectedModel() }
          }
          .buttonStyle(.borderedProminent)
          .disabled(session.isLoading || session.isRecording)

          Button("Apply Keyterms Live") {
            session.applyDynamicKeyterms(session.parsedKeyterms)
          }
          .buttonStyle(.bordered)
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
        Button(session.isRecording ? "Stop Mic" : "Start Mic") {
          session.toggleRecording()
        }
        .buttonStyle(.borderedProminent)
        .tint(session.isRecording ? .red : .accentColor)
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
  @ObservedObject var telemetry: TelemetryStore

  var body: some View {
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
                .controlSize(.small)
            } else if !present {
              Button("Download GGUF") {
                llm.downloader.download(llm.selectedBackend)
              }
              .buttonStyle(.borderedProminent)
            } else {
              Text(String(format: "Downloaded (%.0f MB)", llm.downloader.diskSizeMB(for: llm.selectedBackend) ?? 0))
                .font(.caption)
                .foregroundStyle(.green)
              Spacer()
              Button("Delete", role: .destructive) {
                llm.downloader.delete(llm.selectedBackend)
              }
              .font(.caption)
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

        HStack {
          Button(llm.isLoading ? "Loading…" : "Load LLM") {
            Task { await llm.loadSelectedBackend() }
          }
          .buttonStyle(.borderedProminent)
          .disabled(llm.isLoading || llm.isGenerating)

          Button("4 Bike Queries") {
            Task { await llm.runBikeQuerySweep(repeatCount: 1) }
          }
          .buttonStyle(.bordered)
          .disabled(!llm.isReady || llm.isGenerating)

          Button("Copy MD") {
            llm.copyMarkdownReport()
          }
          .buttonStyle(.bordered)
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
          .buttonStyle(.borderedProminent)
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

        HStack {
          Button(tts.isLoading ? "Loading…" : "Load TTS") {
            Task { await tts.loadSelectedBackend() }
          }
          .buttonStyle(.borderedProminent)
          .disabled(tts.isLoading || tts.isSpeaking)

          Button("4 Bike Replies") {
            Task { await tts.runBenchmarkSweep() }
          }
          .buttonStyle(.bordered)
          .disabled(!tts.isReady || tts.isSpeaking)

          Button("Copy MD") {
            tts.copyMarkdownReport()
          }
          .buttonStyle(.bordered)
          .disabled(tts.results.isEmpty)
        }
        Text(tts.status)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Section("Speak Custom Text") {
        TextField("Text to speak", text: $tts.customText, axis: .vertical)
        Button("Speak") {
          Task { await tts.speakCustomText() }
        }
        .buttonStyle(.borderedProminent)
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

  var body: some View {
    NavigationStack {
      List {
        Section("two_cities.wav Benchmark") {
          Toggle("Include Non-Streaming Models", isOn: $session.includeNonStreamingInSweep)
          HStack {
            Button("Bench Selected") {
              Task { await session.benchmarkSelectedModel() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(session.isBenchmarking || session.isLoading)

            Button("Sweep All") {
              Task { await session.benchmarkSweep() }
            }
            .buttonStyle(.bordered)
            .disabled(session.isBenchmarking || session.isLoading)

            Button("Copy MD") {
              session.copyMarkdownReport()
            }
            .buttonStyle(.bordered)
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
      .navigationTitle("STT Benchmark")
      .navigationBarTitleDisplayMode(.inline)
    }
  }
}
