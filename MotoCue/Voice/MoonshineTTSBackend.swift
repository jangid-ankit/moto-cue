import Foundation
import MoonshineVoice

enum MoonshineTTSError: LocalizedError {
    case notLoaded

    var errorDescription: String? {
        "Moonshine TTS is not loaded."
    }
}

/// Moonshine Voice streaming TTS running on CPU (zero extra dependency, MIT).
final class MoonshineTTSBackend: TTSGenerating, @unchecked Sendable {
    let kind: TTSBackendKind = .moonshineCPU

    private let lock = NSLock()
    private var _tts: TextToSpeech?

    func load(
        voice: String,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> (loadMs: Double, memDeltaMB: Double, totalMemMB: Double, voices: [String]) {
        let memBefore = MemorySampler.currentFootprintMB()
        let t0 = Date()

        let tts = TextToSpeech()
            .language("en-us")
            .onProgress { fraction, file in
                let name = (file as NSString).lastPathComponent
                onProgress(fraction, "Downloading \(name)…")
            }
        try await tts.load()

        lock.lock()
        _tts = tts
        lock.unlock()

        let loadMs = Date().timeIntervalSince(t0) * 1000.0
        let memAfter = MemorySampler.currentFootprintMB()
        return (loadMs, max(0, memAfter - memBefore), memAfter, ["default"])
    }

    func synthesizeStreaming(
        text: String,
        voice: String,
        onChunk: @escaping @Sendable ([Float], Double) -> Void
    ) async throws -> TTSTurnMetrics {
        guard let tts = currentTTS() else { throw MoonshineTTSError.notLoaded }
        let start = Date()
        var ttfaMs: Double?
        var totalSamples = 0
        var sampleRate = 24000.0
        var peakMemMB = MemorySampler.currentFootprintMB()

        for try await chunk in tts.stream(text) {
            if Task.isCancelled { break }
            guard !chunk.samples.isEmpty else { continue }
            if ttfaMs == nil {
                ttfaMs = Date().timeIntervalSince(start) * 1000.0
            }
            sampleRate = chunk.sampleRateHz > 0 ? Double(chunk.sampleRateHz) : 24000.0
            totalSamples += chunk.samples.count
            onChunk(chunk.samples, sampleRate)
            peakMemMB = max(peakMemMB, MemorySampler.currentFootprintMB())
        }

        let totalMs = Date().timeIntervalSince(start) * 1000.0
        let audioSec = Double(totalSamples) / sampleRate
        let metrics = TTSTurnMetrics(
            backend: kind,
            computeLabel: kind.computeTag,
            voice: voice,
            text: text,
            ttfaMs: ttfaMs ?? totalMs,
            totalMs: totalMs,
            audioDurationSec: audioSec,
            peakMemoryMB: peakMemMB,
            thermalState: ThermalHelper.label(),
            timestamp: Date()
        )
        print(String(
            format: "TTS_BENCH backend=moonshine_tts ttfa_ms=%.0f total_ms=%.0f audio_s=%.2f rtfx=%.2f mem_peak_mb=%.1f thermal=%@",
            metrics.ttfaMs, totalMs, audioSec, metrics.rtfx, peakMemMB, metrics.thermalState
        ))
        return metrics
    }

    func openLiveSession(
        voice: String,
        onFirstChunk: @escaping @Sendable () -> Void,
        onChunk: @escaping @Sendable ([Float], Double) -> Void
    ) async throws -> any TTSLiveStream {
        guard let tts = currentTTS() else { throw MoonshineTTSError.notLoaded }
        return MoonshineLiveStream(tts: tts, onFirstChunk: onFirstChunk, onChunk: onChunk)
    }

    func cancel() async {
        try? currentTTS()?.cancelStream()
    }

    func unload() async {
        lock.lock()
        let tts = _tts
        _tts = nil
        lock.unlock()
        try? tts?.cancelStream()
        tts?.close()
    }

    private func currentTTS() -> TextToSpeech? {
        lock.lock()
        defer { lock.unlock() }
        return _tts
    }
}

private final class MoonshineLiveStream: TTSLiveStream, @unchecked Sendable {
    private let tts: TextToSpeech
    private let lock = NSLock()
    private var firstEnqueueTime: Date?
    private var consumerTask: Task<(Double?, Double, Double), Never>?

    init(
        tts: TextToSpeech,
        onFirstChunk: @escaping @Sendable () -> Void,
        onChunk: @escaping @Sendable ([Float], Double) -> Void
    ) {
        self.tts = tts
        self.consumerTask = Task { [weak self] in
            var ttfaMs: Double?
            var totalSamples = 0
            var sampleRate = 24000.0
            let loopStart = Date()
            do {
                for try await chunk in tts.chunks {
                    if Task.isCancelled { break }
                    guard !chunk.samples.isEmpty else { continue }
                    if ttfaMs == nil {
                        let ref = self?.getFirstEnqueueTime() ?? loopStart
                        ttfaMs = Date().timeIntervalSince(ref) * 1000.0
                        onFirstChunk()
                    }
                    sampleRate = chunk.sampleRateHz > 0 ? Double(chunk.sampleRateHz) : 24000.0
                    totalSamples += chunk.samples.count
                    onChunk(chunk.samples, sampleRate)
                }
            } catch {
                print("MoonshineLiveStream error: \(error.localizedDescription)")
            }
            let totalMs = Date().timeIntervalSince(self?.getFirstEnqueueTime() ?? loopStart) * 1000.0
            return (ttfaMs, Double(totalSamples) / sampleRate, totalMs)
        }
    }

    func enqueue(_ phrase: String) {
        lock.lock()
        if firstEnqueueTime == nil {
            firstEnqueueTime = Date()
        }
        lock.unlock()
        try? tts.pushText(phrase + " ")
        try? tts.flush()
    }

    func finish() async -> (ttfaFromFirstEnqueueMs: Double?, totalAudioSec: Double, totalSynthMs: Double) {
        try? tts.endInput()
        return await consumerTask?.value ?? (nil, 0, 0)
    }

    func cancel() async {
        consumerTask?.cancel()
        try? tts.cancelStream()
    }

    private func getFirstEnqueueTime() -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return firstEnqueueTime
    }
}
