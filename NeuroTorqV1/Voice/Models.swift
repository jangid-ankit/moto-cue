import Darwin
import Foundation
import MoonshineVoice

enum STTModelOption: String, CaseIterable, Identifiable, Sendable {
  case tinyStreaming
  case smallStreaming
  case mediumStreaming
  case tiny
  case base

  var id: String { rawValue }

  var arch: ModelArch {
    switch self {
    case .tinyStreaming: return .tinyStreaming
    case .smallStreaming: return .smallStreaming
    case .mediumStreaming: return .mediumStreaming
    case .tiny: return .tiny
    case .base: return .base
    }
  }

  var modelName: String {
    switch self {
    case .tinyStreaming: return "tiny-streaming-en"
    case .smallStreaming: return "small-streaming-en"
    case .mediumStreaming: return "medium-streaming-en"
    case .tiny: return "tiny-en"
    case .base: return "base-en"
    }
  }

  var displayName: String {
    switch self {
    case .tinyStreaming: return "Tiny Streaming"
    case .smallStreaming: return "Small Streaming"
    case .mediumStreaming: return "Medium Streaming"
    case .tiny: return "Tiny (Non-Streaming)"
    case .base: return "Base (Non-Streaming)"
    }
  }

  var shortName: String {
    switch self {
    case .tinyStreaming: return "Tiny-S"
    case .smallStreaming: return "Small-S"
    case .mediumStreaming: return "Med-S"
    case .tiny: return "Tiny"
    case .base: return "Base"
    }
  }

  var paramsLabel: String {
    switch self {
    case .tinyStreaming: return "34M"
    case .smallStreaming: return "123M"
    case .mediumStreaming: return "245M"
    case .tiny: return "26M"
    case .base: return "58M"
    }
  }

  var refWERLabel: String {
    switch self {
    case .tinyStreaming: return "12.0%"
    case .smallStreaming: return "7.8%"
    case .mediumStreaming: return "6.7%"
    case .tiny: return "12.7%"
    case .base: return "10.1%"
    }
  }

  var isStreaming: Bool {
    switch self {
    case .tinyStreaming, .smallStreaming, .mediumStreaming:
      return true
    case .tiny, .base:
      return false
    }
  }

  var spec: ModelSpec {
    .stt(language: "en", modelArch: arch)
  }

  static var streamingCases: [STTModelOption] {
    allCases.filter(\.isStreaming)
  }
}

struct CompletedLineRecord: Identifiable, Sendable {
  let id = UUID()
  let lineId: UInt64
  let text: String
  let latencyMs: UInt32
  let firstPartialMs: Double?
  let durationSec: Float
  let timestamp: Date
}

struct BenchmarkResult: Identifiable, Sendable {
  let id = UUID()
  let model: STTModelOption
  let timestamp: Date
  let loadMs: Double
  let avgLatencyMs: Double
  let minLatencyMs: UInt32
  let maxLatencyMs: UInt32
  let lineLatenciesMs: [UInt32]
  let wallSeconds: Double
  let audioSeconds: Double
  let memoryBeforeMB: Double
  let memoryAfterLoadMB: Double
  let memoryPeakMB: Double
  let keytermCount: Int
  let transcript: String

  var rtf: Double {
    guard audioSeconds > 0 else { return 0 }
    return wallSeconds / audioSeconds
  }

  var modelMemoryDeltaMB: Double {
    max(0, memoryAfterLoadMB - memoryBeforeMB)
  }
}

enum MemorySampler {
  /// Returns the process physical memory footprint in megabytes (matches Xcode's Memory gauge).
  static func currentFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
    let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) { infoPtr in
      infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
      }
    }
    guard kerr == KERN_SUCCESS else { return 0 }
    return Double(info.phys_footprint) / (1024.0 * 1024.0)
  }
}

enum VoiceEngineMode: String, CaseIterable, Identifiable, Sendable {
  case alwaysOnGated
  case entOnDemand

  var id: String { rawValue }

  var label: String {
    switch self {
    case .alwaysOnGated: return "Always-On Gated"
    case .entOnDemand: return "ENT On-Demand"
    }
  }

  var shortLabel: String {
    switch self {
    case .alwaysOnGated: return "Always-On"
    case .entOnDemand: return "On-Demand"
    }
  }

  var subtitle: String {
    switch self {
    case .alwaysOnGated:
      return "Continuous duplex mic with RMS silence gate (~0.1–0.6% idle CPU, instant voice)."
    case .entOnDemand:
      return "Mic off while waiting; activates CallKit HFP or Direct audio on each ENT tap (music plays between taps)."
    }
  }
}

enum RideVoicePhase: String, Equatable, Sendable {
  case off
  case arming
  case listeningGated
  case entReady
  case activatingAudio
  case listeningTurn
  case thinking
  case speaking
  case listeningFollowUp
  case waitingBikeReconnect

  var displayLabel: String {
    switch self {
    case .off: return "Off"
    case .arming: return "Loading stack…"
    case .listeningGated: return "Listening (Gated)"
    case .entReady: return "ENT Ready"
    case .activatingAudio: return "Opening Audio…"
    case .listeningTurn: return "Listening (ENT)"
    case .thinking: return "Thinking…"
    case .speaking: return "Speaking…"
    case .listeningFollowUp: return "Follow-Up (8s)"
    case .waitingBikeReconnect: return "Waiting Bike Reconnect"
    }
  }

  var isArmed: Bool {
    self != .off
  }

  var isInteractiveVoiceActive: Bool {
    switch self {
    case .activatingAudio, .listeningTurn, .listeningFollowUp, .thinking, .speaking:
      return true
    case .off, .arming, .listeningGated, .entReady, .waitingBikeReconnect:
      return false
    }
  }
}
