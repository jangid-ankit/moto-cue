import Foundation
#if canImport(FluidAudio)
import FluidAudio
#endif

enum PhononTTSError: LocalizedError {
    case unsupportedOS
    case unavailable
    case notLoaded

    var errorDescription: String? {
        switch self {
        case .unsupportedOS: return "Phonon 31m requires iOS 18 or newer."
        case .unavailable: return "FluidAudio package is not linked."
        case .notLoaded: return "Phonon 31m is not loaded."
        }
    }
}

/// Gradium Phonon 31m (Apache-2.0) running on the Apple Neural Engine via FluidAudio v0.18.8.
final class PhononTTSBackend: TTSGenerating, @unchecked Sendable {
    let kind: TTSBackendKind = .phonon31mANE
    let mimiMode: PhononMimiMode

    private let lock = NSLock()
    private var _manager: Any?
    private var _activeSession: Any?

    init(mimiMode: PhononMimiMode = .fp16Fused) {
        self.mimiMode = mimiMode
    }

    func load(
        voice: String,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> (loadMs: Double, memDeltaMB: Double, totalMemMB: Double, voices: [String]) {
        #if canImport(FluidAudio)
        if #available(iOS 18.0, *) {
            let memBefore = MemorySampler.currentFootprintMB()
            let t0 = Date()

            let precision: PocketTtsSmallMimiPrecision = mimiMode == .fp16Fused ? .fp16Fused : .fp32
            let manager = PocketTtsSmallManager(
                model: .phonon31m,
                defaultVoice: voice,
                computeUnits: .cpuAndNeuralEngine,
                mimiPrecision: precision
            )
            try await manager.initialize { progress in
                onProgress(progress.fractionCompleted, "Downloading Phonon 31m…")
            }

            let voices = (try? await manager.availableVoices()) ?? TTSBackendKind.defaultPhononVoices
            // Warm up voice snapshot so first real utterance doesn't pay snapshot load overhead.
            let warmupSession = try await manager.makeSession(voice: voice)
            await warmupSession.cancel()

            lock.lock()
            _manager = manager
            lock.unlock()

            let loadMs = Date().timeIntervalSince(t0) * 1000.0
            let memAfter = MemorySampler.currentFootprintMB()
            let sortedVoices = Self.prioritizeVoices(voices)
            return (loadMs, max(0, memAfter - memBefore), memAfter, sortedVoices)
        }
        throw PhononTTSError.unsupportedOS
        #else
        throw PhononTTSError.unavailable
        #endif
    }

    func synthesizeStreaming(
        text: String,
        voice: String,
        onChunk: @escaping @Sendable ([Float], Double) -> Void
    ) async throws -> TTSTurnMetrics {
        #if canImport(FluidAudio)
        if #available(iOS 18.0, *) {
            guard let manager = currentManager() else { throw PhononTTSError.notLoaded }
            let start = Date()
            var ttfaMs: Double?
            var totalSamples = 0
            var peakMemMB = MemorySampler.currentFootprintMB()

            let stream = try await manager.synthesizeStreaming(text: text, voice: voice)
            for try await frame in stream {
                if Task.isCancelled { break }
                if !frame.samples.isEmpty {
                    if ttfaMs == nil {
                        ttfaMs = Date().timeIntervalSince(start) * 1000.0
                    }
                    totalSamples += frame.samples.count
                    onChunk(frame.samples, 24000.0)
                }
                peakMemMB = max(peakMemMB, MemorySampler.currentFootprintMB())
            }

            let totalMs = Date().timeIntervalSince(start) * 1000.0
            let audioSec = Double(totalSamples) / 24000.0
            let metrics = TTSTurnMetrics(
                backend: kind,
                computeLabel: mimiMode.computeTag,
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
                format: "TTS_BENCH backend=phonon31m mimi=%@ voice=%@ ttfa_ms=%.0f total_ms=%.0f audio_s=%.2f rtfx=%.2f mem_peak_mb=%.1f thermal=%@",
                mimiMode.rawValue, voice, metrics.ttfaMs, totalMs, audioSec, metrics.rtfx, peakMemMB, metrics.thermalState
            ))
            return metrics
        }
        throw PhononTTSError.unsupportedOS
        #else
        throw PhononTTSError.unavailable
        #endif
    }

    func openLiveSession(
        voice: String,
        onFirstChunk: @escaping @Sendable () -> Void,
        onChunk: @escaping @Sendable ([Float], Double) -> Void
    ) async throws -> any TTSLiveStream {
        #if canImport(FluidAudio)
        if #available(iOS 18.0, *) {
            guard let manager = currentManager() else { throw PhononTTSError.notLoaded }
            let session = try await manager.makeSession(voice: voice)
            lock.lock()
            _activeSession = session
            lock.unlock()
            return PhononLiveStream(
                session: session,
                onFirstChunk: onFirstChunk,
                onChunk: onChunk
            )
        }
        throw PhononTTSError.unsupportedOS
        #else
        throw PhononTTSError.unavailable
        #endif
    }

    func cancel() async {
        #if canImport(FluidAudio)
        if #available(iOS 18.0, *) {
            lock.lock()
            let session = _activeSession as? PocketTtsSmallSession
            _activeSession = nil
            lock.unlock()
            await session?.cancel()
        }
        #endif
    }

    func unload() async {
        await cancel()
        lock.lock()
        _manager = nil
        lock.unlock()
    }

    #if canImport(FluidAudio)
    @available(iOS 18.0, *)
    private func currentManager() -> PocketTtsSmallManager? {
        lock.lock()
        defer { lock.unlock() }
        return _manager as? PocketTtsSmallManager
    }
    #endif

    private static func prioritizeVoices(_ all: [String]) -> [String] {
        let preferred = TTSBackendKind.defaultPhononVoices
        let prefSet = Set(preferred)
        let head = preferred.filter { all.contains($0) }
        let rest = all.filter { !prefSet.contains($0) }.sorted()
        let combined = head + rest
        return combined.isEmpty ? preferred : combined
    }
}

#if canImport(FluidAudio)
@available(iOS 18.0, *)
private final class PhononLiveStream: TTSLiveStream, @unchecked Sendable {
    private let session: PocketTtsSmallSession
    private let lock = NSLock()
    private var firstEnqueueTime: Date?
    private var consumerTask: Task<(Double?, Double, Double), Never>?

    init(
        session: PocketTtsSmallSession,
        onFirstChunk: @escaping @Sendable () -> Void,
        onChunk: @escaping @Sendable ([Float], Double) -> Void
    ) {
        self.session = session
        self.consumerTask = Task { [weak self] in
            var ttfaMs: Double?
            var totalSamples = 0
            let loopStart = Date()
            do {
                for try await frame in session.frames {
                    if Task.isCancelled { break }
                    guard !frame.samples.isEmpty else { continue }
                    if ttfaMs == nil {
                        let refTime = self?.getFirstEnqueueTime() ?? loopStart
                        ttfaMs = Date().timeIntervalSince(refTime) * 1000.0
                        onFirstChunk()
                    }
                    totalSamples += frame.samples.count
                    onChunk(frame.samples, 24000.0)
                }
            } catch {
                print("PhononLiveStream error: \(error.localizedDescription)")
            }
            let totalMs = Date().timeIntervalSince(self?.getFirstEnqueueTime() ?? loopStart) * 1000.0
            return (ttfaMs, Double(totalSamples) / 24000.0, totalMs)
        }
    }

    func enqueue(_ phrase: String) {
        lock.lock()
        if firstEnqueueTime == nil {
            firstEnqueueTime = Date()
        }
        lock.unlock()
        session.enqueue(phrase)
    }

    func finish() async -> (ttfaFromFirstEnqueueMs: Double?, totalAudioSec: Double, totalSynthMs: Double) {
        session.finish()
        return await consumerTask?.value ?? (nil, 0, 0)
    }

    func cancel() async {
        consumerTask?.cancel()
        await session.cancel()
    }

    private func getFirstEnqueueTime() -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return firstEnqueueTime
    }
}
#endif
