import Foundation

enum TTSBackendKind: String, CaseIterable, Identifiable, Sendable {
    case phonon31mANE
    case moonshineCPU

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .phonon31mANE: return "Phonon 31m (Gradium)"
        case .moonshineCPU: return "Moonshine TTS"
        }
    }

    var shortName: String {
        switch self {
        case .phonon31mANE: return "Phonon 31m"
        case .moonshineCPU: return "Moonshine TTS"
        }
    }

    var computeTag: String {
        switch self {
        case .phonon31mANE: return "ANE"
        case .moonshineCPU: return "CPU"
        }
    }

    var licenseTag: String {
        switch self {
        case .phonon31mANE: return "Apache-2.0"
        case .moonshineCPU: return "MIT"
        }
    }

    static let defaultPhononVoices: [String] = [
        "en_us_Easton",
        "en_us_Zoey",
        "en_gb_Maeve",
        "default",
    ]

    static let benchmarkPhrases: [String] = [
        "4250 rpm.",
        "Oil temperature is 96 degrees Celsius.",
        "Your current fuel economy is 24.6 kilometers per liter.",
        "Last ride: 42.3 km in 51 minutes, averaging 49.8 km/h, max 8900 rpm.",
    ]
}

enum PhononMimiMode: String, CaseIterable, Identifiable, Sendable {
    case fp32
    case fp16Fused

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fp32: return "fp32 (CPU)"
        case .fp16Fused: return "fp16 (ANE)"
        }
    }

    var computeTag: String {
        switch self {
        case .fp32: return "ANE+CPU fp32"
        case .fp16Fused: return "ANE fp16-fused"
        }
    }
}

struct TTSTurnMetrics: Identifiable, Sendable {
    let id = UUID()
    let backend: TTSBackendKind
    let computeLabel: String
    let voice: String
    let text: String
    let ttfaMs: Double
    let totalMs: Double
    let audioDurationSec: Double
    let peakMemoryMB: Double
    let thermalState: String
    let timestamp: Date

    var rtfx: Double {
        guard totalMs > 0 else { return 0 }
        return audioDurationSec / (totalMs / 1000.0)
    }
}

protocol TTSGenerating: AnyObject, Sendable {
    var kind: TTSBackendKind { get }
    func load(voice: String, onProgress: @escaping @Sendable (Double, String) -> Void) async throws -> (loadMs: Double, memDeltaMB: Double, totalMemMB: Double, voices: [String])
    func synthesizeStreaming(
        text: String,
        voice: String,
        onChunk: @escaping @Sendable ([Float], Double) -> Void
    ) async throws -> TTSTurnMetrics
    func openLiveSession(
        voice: String,
        onFirstChunk: @escaping @Sendable () -> Void,
        onChunk: @escaping @Sendable ([Float], Double) -> Void
    ) async throws -> any TTSLiveStream
    func cancel() async
    func unload() async
}

protocol TTSLiveStream: AnyObject, Sendable {
    func enqueue(_ phrase: String)
    func finish() async -> (ttfaFromFirstEnqueueMs: Double?, totalAudioSec: Double, totalSynthMs: Double)
    func cancel() async
}

/// Splits an incoming LLM token stream into clean speakable phrases for immediate TTS flushing.
struct StreamingPhraseChunker {
    private var emittedCount: Int = 0

    mutating func consume(fullText: String) -> String? {
        guard fullText.count > emittedCount else { return nil }
        let startIdx = fullText.index(fullText.startIndex, offsetBy: emittedCount)
        let pending = String(fullText[startIdx...])
        if SentenceBoundary.isReadyToSpeak(pending) {
            emittedCount = fullText.count
            return pending.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    mutating func flushRemainder(fullText: String) -> String? {
        guard fullText.count > emittedCount else { return nil }
        let startIdx = fullText.index(fullText.startIndex, offsetBy: emittedCount)
        let remainder = String(fullText[startIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
        emittedCount = fullText.count
        return remainder.isEmpty ? nil : remainder
    }
}
