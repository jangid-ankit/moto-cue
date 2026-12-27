import Foundation

enum LLMBackendKind: String, CaseIterable, Identifiable, Sendable {
  case llamaLFM3Q4_0
  case llamaLFM3Q4_K_M
  case appleFoundationModels

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .llamaLFM3Q4_0: return "LFM3-1.7B QAD-Q4_0"
    case .llamaLFM3Q4_K_M: return "LFM3-1.7B Q4_K_M"
    case .appleFoundationModels: return "Apple FoundationModels"
    }
  }

  var shortName: String {
    switch self {
    case .llamaLFM3Q4_0: return "LFM3 Q4_0"
    case .llamaLFM3Q4_K_M: return "LFM3 Q4_K_M"
    case .appleFoundationModels: return "Apple FM"
    }
  }

  var computeTag: String {
    switch self {
    case .llamaLFM3Q4_0, .llamaLFM3Q4_K_M: return "Metal GPU"
    case .appleFoundationModels: return "ANE / System"
    }
  }

  var sizeLabel: String {
    switch self {
    case .llamaLFM3Q4_0: return "1.05 GB"
    case .llamaLFM3Q4_K_M: return "1.10 GB"
    case .appleFoundationModels: return "0 MB (built-in)"
    }
  }

  var modelFilename: String? {
    switch self {
    case .llamaLFM3Q4_0: return "LFM3-1.7B-QAD-Q4_0.gguf"
    case .llamaLFM3Q4_K_M: return "LFM3-1.7B-Q4_K_M.gguf"
    case .appleFoundationModels: return nil
    }
  }

  var downloadURL: URL? {
    guard let name = modelFilename else { return nil }
    return URL(string: "https://huggingface.co/LiquidAI/LFM3-1.7B-GGUF/resolve/main/\(name)")
  }

  var requiresDownload: Bool {
    modelFilename != nil
  }
}

struct LLMConfig: Sendable {
  var systemPrompt: String
  var maxTokens: Int
  var temperature: Float
  var topK: Int32
  var nGpuLayers: Int32
  var cpuThreads: Int32
  var usePrefixCache: Bool

  static let defaultSystemPrompt = """
    You are NeuroTorq, an ultra-concise motorcycle riding voice assistant. Answer in one short spoken sentence (under 22 words), plain text only, no markdown or bullet points. Answer ONLY from provided bike telemetry, saved rides, or context facts; never invent numbers.
    """

  static let bikeNavigationSystemPrompt = """
    You are a motorcycle voice assistant. Reply with ONLY the final answer in one short spoken sentence (under 20 words). No thinking, no field names, no markdown. Answer ONLY from the facts below; never invent places or distances.

    CURRENT BIKE: 4250 RPM, speed 68 km/h, gear 4, coolant 89 C, oil temp 96 C, fuel 38%, economy 24.6 km/L, fuel range 84 km.
    LAST RIDE (completed earlier): distance 42.3 km, duration 51 min, avg speed 49.8 km/h, max RPM 8900, economy 25.1 km/L.
    NAVIGATION: On NH-44 North (13.1986, 77.7066). Destination: Nandi Hills Viewpoint, 28.4 km ahead, ETA 34 min. Next turn: in 6.2 km, exit left onto Rani Cross Rd.
    RANGE CHECK: Yes, 84 km fuel range is enough to reach Nandi Hills Viewpoint (28.4 km) without refueling.
    ALREADY PASSED (behind rider, NOT ahead):
    - HP Petrol Yelahanka (HP fuel station): passed 3.1 km ago. No HP station is ahead.
    AHEAD ON ROUTE (open):
    - BPCL Highway Fuel (BP fuel): 4.8 km ahead, open, 0.1 km detour.
    - Indian Darshini (South Indian restaurant, 4.3 stars): 5.4 km ahead, open, 0.2 km detour.
    - MotoFix Service (mechanic): 7.3 km ahead, open, 0.5 km detour.
    - Sadahalli Toll (toll): 8.0 km ahead. FREE for two-wheelers (do NOT pay).
    - Ramaiah Clinic (hospital): 9.1 km ahead, open, 0.6 km detour.
    - Shell Chikkajala (Shell fuel): 11.5 km ahead, open, 0.4 km detour.
    - BPCL Devanahalli (BP fuel): 16.2 km ahead, open, 0.0 km detour.
    - Cafe Hilltop (cafe, 4.6 stars): 22.6 km ahead, open, 0.3 km detour.
    CLOSED (ahead, do NOT recommend):
    - Highway Dhaba 44 (North Indian restaurant, 4.5 stars): 13.0 km ahead, CLOSED right now.
    """

  static let benchmarkQueries: [String] = [
    "What is my RPM?",
    "What is my current engine oil temperature?",
    "Summarize my last ride.",
    "What is my current fuel economy?",
  ]
}

struct LLMTurnMetrics: Identifiable, Sendable {
  let id = UUID()
  let backend: LLMBackendKind
  let computeLabel: String
  let query: String
  let responseText: String
  let isWarmPrefix: Bool
  let sttLatencyMs: Double?
  let prefillTokens: Int
  let prefillMs: Double
  let ttftMs: Double
  let firstSentenceMs: Double?
  let totalMs: Double
  let outputTokens: Int
  let peakMemoryMB: Double
  let thermalStateLabel: String
  let timestamp: Date

  var decodeTokPerSec: Double {
    let decodeMs = max(1.0, totalMs - ttftMs)
    guard outputTokens > 1 else {
      return totalMs > 0 ? Double(outputTokens) / (totalMs / 1000.0) : 0
    }
    return Double(outputTokens - 1) / (decodeMs / 1000.0)
  }

  var endToFirstPhraseMs: Double? {
    guard let stt = sttLatencyMs else { return nil }
    return stt + (firstSentenceMs ?? ttftMs)
  }
}

protocol LLMGenerating: AnyObject, Sendable {
  var kind: LLMBackendKind { get }
  func load(modelPath: String?, config: LLMConfig) async throws -> (loadMs: Double, memDeltaMB: Double, totalMemMB: Double)
  func prewarm(systemPrompt: String) async throws -> (prefillTokens: Int, prefillMs: Double)
  func generate(
    query: String,
    turnContext: String?,
    config: LLMConfig,
    onDelta: @escaping @Sendable (String) -> Void
  ) async throws -> LLMTurnMetrics
  func requestCancel()
  func resetPrefix() async
  func unload() async
}

enum SentenceBoundary {
  static func isReadyToSpeak(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    let words = trimmed.split(whereSeparator: \.isWhitespace)
    if let last = trimmed.last {
      if ".!?".contains(last) && words.count >= 2 {
        return true
      }
      if ",;:".contains(last) && words.count >= 5 {
        return true
      }
    }
    return false
  }
}

enum ThermalHelper {
  static func label(for state: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState) -> String {
    switch state {
    case .nominal: return "nominal"
    case .fair: return "fair"
    case .serious: return "serious"
    case .critical: return "critical"
    @unknown default: return "unknown"
    }
  }
}

/// Strips spontaneous `<think>...</think>` blocks and `<|im_end|>` tokens during streaming
/// without adding latency to normal replies, even if tags split across multiple tokens.
struct ThinkStreamFilter {
  private static let monitoredTags = ["<think>", "</think>", "<|im_end|>"]
  private static let unclosedThinkFallback = "I don't have that information in my current bike data."

  private(set) var visibleText = ""
  private(set) var inThinkBlock = false
  private var buffer = ""

  mutating func push(_ piece: String) -> (delta: String, shouldStop: Bool) {
    guard !piece.isEmpty else { return ("", false) }
    buffer += piece
    var emitted = ""
    var shouldStop = false

    while !buffer.isEmpty {
      if inThinkBlock {
        if let closeRange = buffer.range(of: "</think>") {
          inThinkBlock = false
          buffer.removeSubrange(..<closeRange.upperBound)
          continue
        }
        // Keep only a potential trailing `</think>` prefix so buffer doesn't grow unbounded.
        buffer = Self.trailingTagPrefix(in: buffer, tags: ["</think>"])
        break
      }

      if let endRange = buffer.range(of: "<|im_end|>") {
        let before = String(buffer[..<endRange.lowerBound])
        emitted += before
        visibleText += before
        buffer.removeAll()
        shouldStop = true
        break
      }

      if let openRange = buffer.range(of: "<think>") {
        let before = String(buffer[..<openRange.lowerBound])
        emitted += before
        visibleText += before
        buffer.removeSubrange(..<openRange.upperBound)
        inThinkBlock = true
        continue
      }

      if let strayClose = buffer.range(of: "</think>") {
        let before = String(buffer[..<strayClose.lowerBound])
        emitted += before
        visibleText += before
        buffer.removeAll()
        shouldStop = true
        break
      }

      let safeEnd = Self.safeFlushEnd(in: buffer, tags: Self.monitoredTags)
      let safePrefix = String(buffer[..<safeEnd])
      if !safePrefix.isEmpty {
        emitted += safePrefix
        visibleText += safePrefix
        buffer.removeSubrange(..<safeEnd)
      }
      break
    }

    return (emitted, shouldStop)
  }

  mutating func finish() -> String {
    var finalDelta = ""
    if !inThinkBlock && !buffer.isEmpty {
      finalDelta = buffer
      visibleText += buffer
    }
    buffer.removeAll()
    if visibleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && inThinkBlock {
      visibleText = Self.unclosedThinkFallback
      finalDelta = Self.unclosedThinkFallback
    }
    return finalDelta
  }

  private static func safeFlushEnd(in text: String, tags: [String]) -> String.Index {
    guard let ltIndex = text.lastIndex(of: "<") else { return text.endIndex }
    let tail = String(text[ltIndex...])
    if tags.contains(where: { $0.hasPrefix(tail) }) {
      return ltIndex
    }
    return text.endIndex
  }

  private static func trailingTagPrefix(in text: String, tags: [String]) -> String {
    guard let ltIndex = text.lastIndex(of: "<") else { return "" }
    let tail = String(text[ltIndex...])
    return tags.contains(where: { $0.hasPrefix(tail) }) ? tail : ""
  }
}
