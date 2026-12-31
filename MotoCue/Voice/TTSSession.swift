import Foundation
import UIKit

@MainActor
final class TTSSession: ObservableObject {
  @Published var selectedBackend: TTSBackendKind = .phonon31mANE {
    didSet { UserDefaults.standard.set(selectedBackend.rawValue, forKey: Self.keySelectedBackend) }
  }
  @Published var phononMimiMode: PhononMimiMode = .fp16Fused {
    didSet { UserDefaults.standard.set(phononMimiMode.rawValue, forKey: Self.keyPhononMimiMode) }
  }
  @Published var selectedVoice: String = "en_us_Easton" {
    didSet { UserDefaults.standard.set(selectedVoice, forKey: Self.keySelectedVoice) }
  }
  @Published private(set) var availableVoices: [String] = TTSBackendKind.defaultPhononVoices
  @Published var customText: String = "Your RPM is 4250 and oil temperature is 96 degrees Celsius."

  private static let keySelectedBackend = "lab.tts.selectedBackend"
  private static let keyPhononMimiMode = "lab.tts.phononMimiMode"
  private static let keySelectedVoice = "lab.tts.selectedVoice"

  init() {
    let d = UserDefaults.standard
    if let raw = d.string(forKey: Self.keySelectedBackend), let backend = TTSBackendKind(rawValue: raw) {
      selectedBackend = backend
    }
    if let rawMode = d.string(forKey: Self.keyPhononMimiMode), let mode = PhononMimiMode(rawValue: rawMode) {
      phononMimiMode = mode
    }
    if let voice = d.string(forKey: Self.keySelectedVoice), !voice.isEmpty {
      selectedVoice = voice
    }
  }

  @Published private(set) var loadedBackend: TTSBackendKind?
  @Published private(set) var loadedPhononMimiMode: PhononMimiMode?
  @Published private(set) var isLoading: Bool = false
  @Published private(set) var isSpeaking: Bool = false
  @Published private(set) var isSweeping: Bool = false
  @Published private(set) var downloadProgress: Double?
  @Published var status: String = "Choose Phonon 31m (ANE) or Moonshine TTS (CPU) and tap Load."
  @Published private(set) var lastLoadMs: Double?
  @Published private(set) var modelMemoryDeltaMB: Double?
  @Published private(set) var currentMemoryMB: Double = MemorySampler.currentFootprintMB()
  @Published private(set) var results: [TTSTurnMetrics] = []

  let player = StreamingAudioPlayer.shared
  private var backend: (any TTSGenerating)?

  var isReady: Bool {
    loadedBackend != nil && backend != nil && !isLoading
  }

  var activeComputeTag: String {
    guard let loadedBackend else { return "optional" }
    if loadedBackend == .phonon31mANE {
      let mode = loadedPhononMimiMode ?? phononMimiMode
      return mode == .fp16Fused ? "ANE fp16" : "ANE fp32"
    }
    return loadedBackend.computeTag
  }

  var lastMetrics: TTSTurnMetrics? { results.last }

  func loadSelectedBackend() async {
    guard !isLoading && !isSpeaking && !isSweeping else { return }
    let kind = selectedBackend
    let requestedMode = phononMimiMode
    isLoading = true
    await unloadCurrent()

    downloadProgress = nil
    status = "Loading \(kind.shortName) (\(kind.computeTag))…"

    let instance: any TTSGenerating =
      kind == .phonon31mANE ? PhononTTSBackend(mimiMode: requestedMode) : MoonshineTTSBackend()

    do {
      let loaded = try await instance.load(voice: selectedVoice) { [weak self] frac, msg in
        Task { @MainActor in
          self?.downloadProgress = frac
          self?.status = "\(msg) \(Int(frac * 100))%"
        }
      }
      backend = instance
      loadedBackend = kind
      loadedPhononMimiMode = kind == .phonon31mANE ? requestedMode : nil
      availableVoices = loaded.voices
      if !loaded.voices.contains(selectedVoice), let first = loaded.voices.first {
        selectedVoice = first
      }
      lastLoadMs = loaded.loadMs
      modelMemoryDeltaMB = loaded.memDeltaMB
      currentMemoryMB = loaded.totalMemMB
      downloadProgress = nil
      // Do NOT start AVAudioEngine eagerly at model load: `engine.start()` implicitly activates
      // the default `.soloAmbient` AVAudioSession and pauses background music (e.g. Spotify).
      // `openLiveStream` and `speakSingle` call `player.prepare(...)` only when audio is needed.
      status = String(
        format: "Ready: %@ (load %.0f ms, +%.0f MB)",
        kind.shortName, loaded.loadMs, loaded.memDeltaMB
      )
    } catch {
      downloadProgress = nil
      status = "Load failed: \(error.localizedDescription)"
    }
    isLoading = false
  }

  func unloadCurrent() async {
    player.stop()
    if let backend {
      await backend.unload()
    }
    backend = nil
    loadedBackend = nil
    loadedPhononMimiMode = nil
    currentMemoryMB = MemorySampler.currentFootprintMB()
  }

  func speakCustomText() async {
    let text = customText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    await speakSingle(text: text, playAudio: true)
  }

  func runBenchmarkSweep() async {
    guard isReady && !isSpeaking && !isSweeping else { return }
    isSweeping = true
    defer { isSweeping = false }

    for phrase in TTSBackendKind.benchmarkPhrases {
      status = "Synthesizing: \(phrase)"
      await speakSingle(text: phrase, playAudio: true)
    }
    status = "Benchmark sweep done (\(TTSBackendKind.benchmarkPhrases.count) phrases)."
  }

  func openLiveStream(
    configureAudioSession: Bool = true,
    onFirstAudioChunk: @escaping @Sendable () -> Void
  ) async throws -> (any TTSLiveStream)? {
    guard let backend, isReady else { return nil }
    let player = self.player
    player.prepare(sampleRate: 24000, configureAudioSession: configureAudioSession)
    player.startNewUtteranceStats()
    isSpeaking = true
    do {
      return try await backend.openLiveSession(
        voice: selectedVoice,
        onFirstChunk: onFirstAudioChunk,
        onChunk: { samples, sr in
          player.enqueue(samples, sampleRate: sr)
        }
      )
    } catch {
      isSpeaking = false
      throw error
    }
  }

  func finishLiveSpeakingState() {
    isSpeaking = false
    currentMemoryMB = MemorySampler.currentFootprintMB()
  }

  func stopSpeaking() async {
    await backend?.cancel()
    player.stop()
    isSpeaking = false
  }

  func clearResults() {
    results.removeAll()
  }

  func copyMarkdownReport() {
    let device = UIDevice.current.model
    let os = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    var lines: [String] = [
      "### Streaming TTS Benchmark (\(device), \(os))",
      "",
      "| Backend | Compute | Voice | **TTFA (ms)** | Total (ms) | Audio (s) | RTFx | Peak RAM (MB) | Thermal | Text |",
      "| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | --- | --- |",
    ]
    for r in results {
      lines.append(
        String(
          format: "| `%@` | %@ | `%@` | **%.0f** | %.0f | %.2f | %.1fx | %.1f | %@ | %@ |",
          r.backend.shortName,
          r.computeLabel,
          r.voice,
          r.ttfaMs,
          r.totalMs,
          r.audioDurationSec,
          r.rtfx,
          r.peakMemoryMB,
          r.thermalState,
          r.text
        )
      )
    }
    UIPasteboard.general.string = lines.joined(separator: "\n")
    status = "Copied TTS Markdown table to clipboard."
  }

  private func speakSingle(text: String, playAudio: Bool) async {
    guard let backend, isReady, !isSpeaking else { return }
    isSpeaking = true
    if playAudio {
      player.prepare(sampleRate: 24000, configureAudioSession: true)
    }
    defer {
      isSpeaking = false
      currentMemoryMB = MemorySampler.currentFootprintMB()
    }

    let player = self.player
    do {
      let metrics = try await backend.synthesizeStreaming(
        text: text,
        voice: selectedVoice,
        onChunk: { samples, sr in
          if playAudio {
            player.enqueue(samples, sampleRate: sr)
          }
        }
      )
      results.append(metrics)
      status = String(
        format: "TTFA %.0f ms · %.1fx RTFx · %.2fs audio · %@",
        metrics.ttfaMs, metrics.rtfx, metrics.audioDurationSec, metrics.thermalState
      )
      if playAudio {
        await player.waitUntilDrained()
      }
    } catch {
      status = "TTS error: \(error.localizedDescription)"
    }
  }
}
