import Darwin
import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Monotonic Clock (keeps ticking during iOS sleep/screen lock)

enum RideMonotonicClock {
  private static let timebase: mach_timebase_info_data_t = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return info
  }()

  static func nowMs() -> Int64 {
    let ticks = mach_continuous_time()
    let numer = UInt64(timebase.numer)
    let denom = UInt64(timebase.denom)
    guard denom > 0 else { return 0 }
    if numer == denom {
      return Int64(ticks / 1_000_000)
    }
    let q = ticks / denom
    let r = ticks % denom
    let nanos = q &* numer &+ (r &* numer) / denom
    return Int64(nanos / 1_000_000)
  }
}

// MARK: - Redaction & Error Burst Cap (pure, offline-testable)

enum RideLogRedactor {
  private static let maxMessageLength = 500
  private static let urlQueryRegex = try? NSRegularExpression(
    pattern: #"(https?://[^\s?#]+)\?[^\s#]+"#,
    options: [.caseInsensitive]
  )
  private static let bearerRegex = try? NSRegularExpression(
    pattern: #"bearer\s+[A-Za-z0-9\-._~+/]+=*"#,
    options: [.caseInsensitive]
  )
  private static let apiKeyHeaderRegex = try? NSRegularExpression(
    pattern: #"(x-goog-api-key\s*[:=]\s*)[^\s,;]+"#,
    options: [.caseInsensitive]
  )
  private static let keyParamRegex = try? NSRegularExpression(
    pattern: #"((?:api[_-]?key|key|access_token|token)\s*=\s*)[^&\s,;]+"#,
    options: [.caseInsensitive]
  )

  static func redact(_ raw: String) -> String {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return "" }

    if let regex = urlQueryRegex {
      let range = NSRange(text.startIndex..., in: text)
      text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1?[REDACTED]")
    }
    if let regex = bearerRegex {
      let range = NSRange(text.startIndex..., in: text)
      text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "Bearer [REDACTED]")
    }
    if let regex = apiKeyHeaderRegex {
      let range = NSRange(text.startIndex..., in: text)
      text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1[REDACTED]")
    }
    if let regex = keyParamRegex {
      let range = NSRange(text.startIndex..., in: text)
      text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1[REDACTED]")
    }
    if text.count > maxMessageLength {
      text = String(text.prefix(maxMessageLength)) + "…"
    }
    return text
  }
}

struct RideErrorRateLimiter: Sendable {
  let maxPerWindow: Int
  let windowMs: Int64

  private struct Bucket: Sendable {
    var windowStartMs: Int64
    var emittedCount: Int
    var suppressedCount: Int
  }

  private var buckets: [String: Bucket] = [:]

  init(maxPerWindow: Int = 10, windowMs: Int64 = 60_000) {
    self.maxPerWindow = maxPerWindow
    self.windowMs = windowMs
  }

  /// Returns whether the error should be emitted, and any suppressed count from a rolled-over window.
  mutating func evaluate(subsystem: String, nowMs: Int64) -> (emit: Bool, flushedSuppressed: Int) {
    guard var bucket = buckets[subsystem] else {
      buckets[subsystem] = Bucket(windowStartMs: nowMs, emittedCount: 1, suppressedCount: 0)
      return (true, 0)
    }

    if nowMs - bucket.windowStartMs >= windowMs {
      let suppressed = bucket.suppressedCount
      buckets[subsystem] = Bucket(windowStartMs: nowMs, emittedCount: 1, suppressedCount: 0)
      return (true, suppressed)
    }

    if bucket.emittedCount < maxPerWindow {
      bucket.emittedCount += 1
      buckets[subsystem] = bucket
      return (true, 0)
    }

    bucket.suppressedCount += 1
    buckets[subsystem] = bucket
    return (false, 0)
  }

  mutating func drainSuppressedCounts() -> [(subsystem: String, count: Int)] {
    var out: [(subsystem: String, count: Int)] = []
    for (sub, bucket) in buckets where bucket.suppressedCount > 0 {
      out.append((sub, bucket.suppressedCount))
    }
    buckets.removeAll()
    return out.sorted { $0.subsystem < $1.subsystem }
  }
}

// MARK: - Unified JSONL Schema (v1)

enum RideSessionTrigger: String, CaseIterable, Hashable, Codable, Sendable {
  case obd2CSV = "obd2_csv"
  case navigation
  case rideVoice = "ride_voice"
}

enum RideLogEventType: String, Codable, Sendable {
  case sessionStart = "session_start"
  case sessionEnd = "session_end"
  case csvBound = "csv_bound"
  case deviceHealth = "device_health"
  case telemetryRollup = "telemetry_rollup"
  case voiceTurn = "voice_turn"
  case navEvent = "nav_event"
  case navCue = "nav_cue"
  case computeSwitch = "compute_switch"
  case hondaEvent = "honda_event"
  case error
  case logCapped = "log_capped"
}

struct RideBatteryReading: Codable, Equatable, Sendable {
  let batteryPct: Int?
  let batteryState: String
  let lowPowerMode: Bool

  enum CodingKeys: String, CodingKey {
    case batteryPct = "battery_pct"
    case batteryState = "battery_state"
    case lowPowerMode = "low_power_mode"
  }

  #if canImport(UIKit)
  static func from(level: Float, state: UIDevice.BatteryState, lowPowerMode: Bool) -> RideBatteryReading {
    let pct: Int? = (level >= 0 && level.isFinite) ? Int((min(1.0, max(0.0, level)) * 100.0).rounded()) : nil
    let stateLabel: String
    switch state {
    case .unplugged: stateLabel = "unplugged"
    case .charging: stateLabel = "charging"
    case .full: stateLabel = "full"
    case .unknown: stateLabel = "unknown"
    @unknown default: stateLabel = "unknown"
    }
    return RideBatteryReading(batteryPct: pct, batteryState: stateLabel, lowPowerMode: lowPowerMode)
  }
  #endif
}

struct RideAppBuildInfo: Equatable, Sendable {
  let version: String
  let build: String
  let gitSHA: String?

  var label: String {
    if let gitSHA {
      return "\(version) (\(build), \(gitSHA))"
    }
    return "\(version) (\(build))"
  }

  static func from(infoDictionary: [String: Any]?) -> RideAppBuildInfo {
    let rawVersion = (infoDictionary?["CFBundleShortVersionString"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let rawBuild = (infoDictionary?["CFBundleVersion"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let rawSHA = (infoDictionary?["GitCommitSHA"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)

    let version = (rawVersion?.isEmpty == false) ? rawVersion! : "0"
    let build = (rawBuild?.isEmpty == false) ? rawBuild! : "0"
    let gitSHA: String? = {
      guard let sha = rawSHA, !sha.isEmpty, !sha.hasPrefix("$(") else { return nil }
      return sha
    }()
    return RideAppBuildInfo(version: version, build: build, gitSHA: gitSHA)
  }
}

struct RideSessionStartPayload: Codable, Equatable, Sendable {
  let csvFile: String?
  let trigger: String
  let deviceModel: String
  let osVersion: String
  let appVersion: String?
  let buildNumber: String?
  let gitSHA: String?
  let appBuild: String
  let voiceMode: String
  let sttModel: String
  let llmBackend: String
  let llmNGpuSaved: Int
  let llmNGpuRuntime: Int
  let ttsBackend: String
  let fuelModel: String
  let batteryPct: Int?
  let batteryState: String
  let thermalState: String

  enum CodingKeys: String, CodingKey {
    case csvFile = "csv_file"
    case trigger
    case deviceModel = "device_model"
    case osVersion = "os_version"
    case appVersion = "app_version"
    case buildNumber = "build_number"
    case gitSHA = "git_sha"
    case appBuild = "app_build"
    case voiceMode = "voice_mode"
    case sttModel = "stt_model"
    case llmBackend = "llm_backend"
    case llmNGpuSaved = "llm_n_gpu_saved"
    case llmNGpuRuntime = "llm_n_gpu_runtime"
    case ttsBackend = "tts_backend"
    case fuelModel = "fuel_model"
    case batteryPct = "battery_pct"
    case batteryState = "battery_state"
    case thermalState = "thermal_state"
  }
}

struct RideSessionEndPayload: Codable, Equatable, Sendable {
  let reason: String
  let durationSec: Double
  let eventCount: Int
  let csvRowCount: Int?
  let batteryPct: Int?
  let batteryState: String

  enum CodingKeys: String, CodingKey {
    case reason
    case durationSec = "duration_s"
    case eventCount = "event_count"
    case csvRowCount = "csv_row_count"
    case batteryPct = "battery_pct"
    case batteryState = "battery_state"
  }
}

struct RideCsvBoundPayload: Codable, Equatable, Sendable {
  let csvFile: String
  let segmentIndex: Int

  enum CodingKeys: String, CodingKey {
    case csvFile = "csv_file"
    case segmentIndex = "segment_index"
  }
}

struct RideDeviceHealthPayload: Codable, Equatable, Sendable {
  let reason: String
  let batteryPct: Int?
  let batteryState: String
  let lowPowerMode: Bool
  let thermalState: String
  let memFootprintMB: Double
  let appState: String

  enum CodingKeys: String, CodingKey {
    case reason
    case batteryPct = "battery_pct"
    case batteryState = "battery_state"
    case lowPowerMode = "low_power_mode"
    case thermalState = "thermal_state"
    case memFootprintMB = "mem_footprint_mb"
    case appState = "app_state"
  }
}

struct RideTelemetrySnapshotPayload: Codable, Equatable, Sendable {
  let rpm: Double?
  let speedKmh: Double?
  let mapKpa: Double?
  let oilTempC: Double?
  let iatC: Double?
  let estFuelLh: Double?
  let estKmpl: Double?
  let fuelRemainingL: Double?
  let obdConnected: Bool

  enum CodingKeys: String, CodingKey {
    case rpm
    case speedKmh = "speed_kmh"
    case mapKpa = "map_kpa"
    case oilTempC = "oil_temp_c"
    case iatC = "iat_c"
    case estFuelLh = "est_fuel_lh"
    case estKmpl = "est_kmpl"
    case fuelRemainingL = "fuel_rem_l"
    case obdConnected = "obd_connected"
  }
}

struct RideNavSnapshotPayload: Codable, Equatable, Sendable {
  let active: Bool
  let dest: String?
  let etaMin: Int?
  let remKm: Double?
  let nextDistM: Int?
  let jamAheadKm: Double?
  let onFlyover: Bool?

  enum CodingKeys: String, CodingKey {
    case active
    case dest
    case etaMin = "eta_min"
    case remKm = "rem_km"
    case nextDistM = "next_dist_m"
    case jamAheadKm = "jam_ahead_km"
    case onFlyover = "on_flyover"
  }
}

struct RideTelemetryRollupPayload: Codable, Equatable, Sendable {
  let windowSec: Double
  let sampleCount: Int
  let avgRpm: Double?
  let maxRpm: Double?
  let avgSpeedKmh: Double?
  let maxSpeedKmh: Double?
  let avgMapKpa: Double?
  let avgFuelLh: Double?
  let avgKmpl: Double?
  let avgStftPct: Double?
  let maxOilTempC: Double?
  let latestOilTempC: Double?
  let latestIatC: Double?
  let stateBreakdownPct: [String: Double]?

  enum CodingKeys: String, CodingKey {
    case windowSec = "window_s"
    case sampleCount = "sample_count"
    case avgRpm = "avg_rpm"
    case maxRpm = "max_rpm"
    case avgSpeedKmh = "avg_speed_kmh"
    case maxSpeedKmh = "max_speed_kmh"
    case avgMapKpa = "avg_map_kpa"
    case avgFuelLh = "avg_fuel_lh"
    case avgKmpl = "avg_kmpl"
    case avgStftPct = "avg_stft_pct"
    case maxOilTempC = "max_oil_temp_c"
    case latestOilTempC = "latest_oil_temp_c"
    case latestIatC = "latest_iat_c"
    case stateBreakdownPct = "state_breakdown_pct"
  }

  init(dictionary dict: [String: Any]) {
    self.windowSec = (dict["windowSec"] as? NSNumber)?.doubleValue ?? 60.0
    self.sampleCount = (dict["sampleCount"] as? NSNumber)?.intValue ?? 0
    self.avgRpm = (dict["avgRpm"] as? NSNumber)?.doubleValue
    self.maxRpm = (dict["maxRpm"] as? NSNumber)?.doubleValue
    self.avgSpeedKmh = (dict["avgSpeedKmh"] as? NSNumber)?.doubleValue
    self.maxSpeedKmh = (dict["maxSpeedKmh"] as? NSNumber)?.doubleValue
    self.avgMapKpa = (dict["avgMapKpa"] as? NSNumber)?.doubleValue
    self.avgFuelLh = (dict["avgFuelLh"] as? NSNumber)?.doubleValue
    self.avgKmpl = (dict["avgKmpl"] as? NSNumber)?.doubleValue
    self.avgStftPct = (dict["avgStftPct"] as? NSNumber)?.doubleValue
    self.maxOilTempC = (dict["maxOilTempC"] as? NSNumber)?.doubleValue
    self.latestOilTempC = (dict["latestOilTempC"] as? NSNumber)?.doubleValue
    self.latestIatC = (dict["latestIatC"] as? NSNumber)?.doubleValue
    if let rawStates = dict["stateBreakdownPct"] as? [String: NSNumber] {
      self.stateBreakdownPct = rawStates.mapValues(\.doubleValue)
    } else if let rawStates = dict["stateBreakdownPct"] as? [String: Double] {
      self.stateBreakdownPct = rawStates
    } else {
      self.stateBreakdownPct = nil
    }
  }
}

struct RideVoiceTurnPayload: Codable, Equatable, Sendable {
  let query: String
  let reply: String
  let route: String
  let usedFastPath: Bool
  let cancelled: Bool
  let sttMs: Double
  let llmTtftMs: Double?
  let llmFirstSentMs: Double?
  let llmTotalMs: Double?
  let ttsTtfaMs: Double?
  let ttsAudioSec: Double?
  let tokPerSec: Double?
  let memFootprintMB: Double
  let thermalState: String
  let telemetrySnapshot: RideTelemetrySnapshotPayload?
  let navSnapshot: RideNavSnapshotPayload?
  let historyTurns: Int?

  init(
    query: String,
    reply: String,
    route: String,
    usedFastPath: Bool,
    cancelled: Bool,
    sttMs: Double,
    llmTtftMs: Double?,
    llmFirstSentMs: Double?,
    llmTotalMs: Double?,
    ttsTtfaMs: Double?,
    ttsAudioSec: Double?,
    tokPerSec: Double?,
    memFootprintMB: Double,
    thermalState: String,
    telemetrySnapshot: RideTelemetrySnapshotPayload?,
    navSnapshot: RideNavSnapshotPayload?,
    historyTurns: Int? = nil
  ) {
    self.query = query
    self.reply = reply
    self.route = route
    self.usedFastPath = usedFastPath
    self.cancelled = cancelled
    self.sttMs = sttMs
    self.llmTtftMs = llmTtftMs
    self.llmFirstSentMs = llmFirstSentMs
    self.llmTotalMs = llmTotalMs
    self.ttsTtfaMs = ttsTtfaMs
    self.ttsAudioSec = ttsAudioSec
    self.tokPerSec = tokPerSec
    self.memFootprintMB = memFootprintMB
    self.thermalState = thermalState
    self.telemetrySnapshot = telemetrySnapshot
    self.navSnapshot = navSnapshot
    self.historyTurns = historyTurns
  }

  enum CodingKeys: String, CodingKey {
    case query, reply, route, cancelled
    case usedFastPath = "used_fast_path"
    case sttMs = "stt_ms"
    case llmTtftMs = "llm_ttft_ms"
    case llmFirstSentMs = "llm_first_sent_ms"
    case llmTotalMs = "llm_total_ms"
    case ttsTtfaMs = "tts_ttfa_ms"
    case ttsAudioSec = "tts_audio_s"
    case tokPerSec = "tok_per_s"
    case memFootprintMB = "mem_footprint_mb"
    case thermalState = "thermal_state"
    case telemetrySnapshot = "telemetry_snapshot"
    case navSnapshot = "nav_snapshot"
    case historyTurns = "history_turns"
  }
}

struct RideNavEventPayload: Codable, Equatable, Sendable {
  let eventKind: String
  let routeID: String?
  let destLabel: String?
  let reason: String?
  let etaMin: Int?
  let remKm: Double?
  let poiCategory: String?
  let poiCount: Int?
  let isMuted: Bool?

  enum CodingKeys: String, CodingKey {
    case eventKind = "event_kind"
    case routeID = "route_id"
    case destLabel = "dest_label"
    case reason
    case etaMin = "eta_min"
    case remKm = "rem_km"
    case poiCategory = "poi_category"
    case poiCount = "poi_count"
    case isMuted = "is_muted"
  }
}

struct RideNavCuePayload: Codable, Equatable, Sendable {
  let cueID: String
  let cueKind: String
  let text: String
  let decision: String
  let staleReason: String?
  let targetStepIndex: Int?
  let targetAlongM: Double?
  let currentAlongM: Double?
  let speedKmh: Double?
  let routeID: String?

  enum CodingKeys: String, CodingKey {
    case cueID = "cue_id"
    case cueKind = "cue_kind"
    case text, decision
    case staleReason = "stale_reason"
    case targetStepIndex = "target_step_index"
    case targetAlongM = "target_along_m"
    case currentAlongM = "current_along_m"
    case speedKmh = "speed_kmh"
    case routeID = "route_id"
  }
}

struct RideComputeSwitchPayload: Codable, Equatable, Sendable {
  let summary: String
  let reason: String
  let fromGpuLayers: Int?
  let toGpuLayers: Int?
  let action: String
  let appState: String
  let loadMs: Double?

  enum CodingKeys: String, CodingKey {
    case summary, reason, action
    case fromGpuLayers = "from_gpu_layers"
    case toGpuLayers = "to_gpu_layers"
    case appState = "app_state"
    case loadMs = "load_ms"
  }
}

struct RideHondaEventPayload: Codable, Equatable, Sendable {
  let state: String
  let entAction: String?

  enum CodingKeys: String, CodingKey {
    case state
    case entAction = "ent_action"
  }
}

struct RideErrorPayload: Codable, Equatable, Sendable {
  let subsystem: String
  let code: String?
  let message: String
  let recoverable: Bool
  let suppressedCount: Int?

  enum CodingKeys: String, CodingKey {
    case subsystem, code, message, recoverable
    case suppressedCount = "suppressed_count"
  }
}

struct RideLogRecord: Codable, Equatable, Sendable {
  static let currentSchemaVersion = 1

  let schemaVersion: Int
  let rideID: String
  let seq: Int
  let tsMs: Int64
  let monoMs: Int64
  let type: RideLogEventType

  var sessionStart: RideSessionStartPayload?
  var sessionEnd: RideSessionEndPayload?
  var csvBound: RideCsvBoundPayload?
  var deviceHealth: RideDeviceHealthPayload?
  var telemetryRollup: RideTelemetryRollupPayload?
  var voiceTurn: RideVoiceTurnPayload?
  var navEvent: RideNavEventPayload?
  var navCue: RideNavCuePayload?
  var computeSwitch: RideComputeSwitchPayload?
  var hondaEvent: RideHondaEventPayload?
  var error: RideErrorPayload?

  enum CodingKeys: String, CodingKey {
    case schemaVersion = "schema_version"
    case rideID = "ride_id"
    case seq
    case tsMs = "ts_ms"
    case monoMs = "mono_ms"
    case type
    case sessionStart = "session_start"
    case sessionEnd = "session_end"
    case csvBound = "csv_bound"
    case deviceHealth = "device_health"
    case telemetryRollup = "telemetry_rollup"
    case voiceTurn = "voice_turn"
    case navEvent = "nav_event"
    case navCue = "nav_cue"
    case computeSwitch = "compute_switch"
    case hondaEvent = "honda_event"
    case error
  }
}

// MARK: - Unified Append-Only Ride Event Logger

/// Writes synchronized, append-only NDJSON (`ride_*.jsonl`) event logs on a dedicated `.utility`
/// serial queue with write-through appends so Jetsam/OOM kills never drop the triggering
/// `compute_switch`, `voice_turn`, or `error`.
///
/// Privacy note: raw `lat`/`lon` coordinates are intentionally omitted, but `nav_cue.text`,
/// `dest_label`, and `voice_turn` transcripts can still reveal rider location. Treat `.jsonl`
/// logs as personal ride data (never commit them to Git).
final class RideSessionLogger: @unchecked Sendable {
  static let defaultMaxFileBytes = 10 * 1024 * 1024 // 10 MB per ride
  static let defaultHealthIntervalSec: TimeInterval = 60.0

  let ioQueue = DispatchQueue(label: "MotoCue.RideLog.io", qos: .utility)

  private let ridesDirectoryURL: URL
  private let nowMs: () -> Int64
  private let uptimeMs: () -> Int64
  private let batteryProvider: () -> RideBatteryReading
  private let maxFileBytes: Int
  private let healthIntervalSec: TimeInterval
  private let installObservers: Bool

  private let stateLock = NSLock()
  private var _activeRideID: String?
  private var _activeFileStem: String?
  private var _activeFileURL: URL?
  private var _activeTriggers: Set<RideSessionTrigger> = []
  private var _boundCsvSegments: [String] = []
  private var _startedAtMs: Int64 = 0
  private var _startMonoMs: Int64 = 0
  private var _nextSeq: Int = 0

  // Exclusively accessed on ioQueue
  private var fileHandle: FileHandle?
  private var activeIOFileURL: URL?
  private var bytesWritten: Int = 0
  private var didEmitCapMarker: Bool = false
  private var errorRateLimiter = RideErrorRateLimiter()

  // MainActor-only UIKit state
  private var priorBatteryMonitoringEnabled: Bool?
  private var healthTimer: Timer?
  private var observers: [NSObjectProtocol] = []
  private var sessionContextProvider: (() -> RideSessionStartContext)?
  private var csvRowCountProvider: (() -> Int?)?

  var onSummaryUpdate: ((RideSummary) -> Void)?

  struct RideSessionStartContext: Sendable {
    var voiceMode: String = "unknown"
    var sttModel: String = "unknown"
    var llmBackend: String = "unknown"
    var llmNGpuSaved: Int = 0
    var llmNGpuRuntime: Int = 0
    var ttsBackend: String = "unknown"
    var fuelModel: String = "ols"
  }

  var activeRideID: String? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return _activeRideID
  }

  var activeFileStem: String? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return _activeFileStem
  }

  var isActive: Bool {
    activeRideID != nil
  }

  init(
    ridesDirectoryURL: URL? = nil,
    nowMs: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
    uptimeMs: @escaping () -> Int64 = { RideMonotonicClock.nowMs() },
    batteryProvider: (() -> RideBatteryReading)? = nil,
    maxFileBytes: Int = RideSessionLogger.defaultMaxFileBytes,
    healthIntervalSec: TimeInterval = RideSessionLogger.defaultHealthIntervalSec,
    installObservers: Bool = true
  ) {
    if let ridesDirectoryURL {
      self.ridesDirectoryURL = ridesDirectoryURL
    } else {
      let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      self.ridesDirectoryURL = docs.appendingPathComponent("motocue/rides", isDirectory: true)
    }
    self.nowMs = nowMs
    self.uptimeMs = uptimeMs
    self.batteryProvider = batteryProvider ?? Self.defaultBatteryReading
    self.maxFileBytes = maxFileBytes
    self.healthIntervalSec = healthIntervalSec
    self.installObservers = installObservers
  }

  @MainActor
  func configureProviders(
    context: @escaping () -> RideSessionStartContext,
    csvRowCount: @escaping () -> Int?
  ) {
    sessionContextProvider = context
    csvRowCountProvider = csvRowCount
  }

  @MainActor
  func beginTrigger(
    _ trigger: RideSessionTrigger,
    preferredRideID: String? = nil,
    preferredFileStem: String? = nil,
    initialCsvFileName: String? = nil
  ) {
    stateLock.lock()
    let alreadyActive = _activeRideID != nil
    _activeTriggers.insert(trigger)
    if alreadyActive {
      stateLock.unlock()
      if let initialCsvFileName {
        bindCSV(fileName: initialCsvFileName)
      }
      return
    }

    let ts = nowMs()
    let mono = uptimeMs()
    let rideID = preferredRideID ?? "ride_\(ts)"
    let baseStem = preferredFileStem ?? Self.formatStem(startedAtMs: ts)
    let fileName = uniqueJSONLFileName(baseStem: baseStem)
    let actualStem = String(fileName.dropLast(6)) // strip ".jsonl"
    let fileURL = ridesDirectoryURL.appendingPathComponent(fileName)

    _activeRideID = rideID
    _activeFileStem = actualStem
    _activeFileURL = fileURL
    _startedAtMs = ts
    _startMonoMs = mono
    _nextSeq = 0
    _boundCsvSegments = initialCsvFileName.map { [$0] } ?? []
    stateLock.unlock()

    enableBatteryMonitoringIfNeeded()
    if installObservers {
      installSystemObservers()
    }
    startHealthTimer()

    let battery = batteryProvider()
    let ctx = sessionContextProvider?() ?? RideSessionStartContext()
    let buildInfo = RideAppBuildInfo.from(infoDictionary: Bundle.main.infoDictionary)
    #if canImport(UIKit)
    let deviceModel = UIDevice.current.model
    let osVersion = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    #else
    let deviceModel = "macOS"
    let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
    #endif
    let startPayload = RideSessionStartPayload(
      csvFile: initialCsvFileName,
      trigger: trigger.rawValue,
      deviceModel: deviceModel,
      osVersion: osVersion,
      appVersion: buildInfo.version,
      buildNumber: buildInfo.build,
      gitSHA: buildInfo.gitSHA,
      appBuild: buildInfo.label,
      voiceMode: ctx.voiceMode,
      sttModel: ctx.sttModel,
      llmBackend: ctx.llmBackend,
      llmNGpuSaved: ctx.llmNGpuSaved,
      llmNGpuRuntime: ctx.llmNGpuRuntime,
      ttsBackend: ctx.ttsBackend,
      fuelModel: ctx.fuelModel,
      batteryPct: battery.batteryPct,
      batteryState: battery.batteryState,
      thermalState: ThermalHelper.label()
    )

    ioQueue.async { [weak self] in
      self?.openFileUnlocked(at: fileURL)
    }
    appendEvent(type: .sessionStart, syncAfterWrite: true) { $0.sessionStart = startPayload }
    if let initialCsvFileName {
      appendEvent(type: .csvBound, syncAfterWrite: true) {
        $0.csvBound = RideCsvBoundPayload(csvFile: initialCsvFileName, segmentIndex: 1)
      }
    }
    recordDeviceHealth(reason: "session_start")

    let csvPath = initialCsvFileName.map { ridesDirectoryURL.appendingPathComponent($0).path } ?? ""
    let summary = RideSummary(
      id: rideID,
      fileName: initialCsvFileName ?? "",
      filePath: csvPath,
      startedAtMs: ts,
      endedAtMs: nil,
      eventLogFileName: fileName,
      eventLogFilePath: fileURL.path,
      csvSegments: initialCsvFileName.map { [$0] }
    )
    onSummaryUpdate?(summary)
  }

  @MainActor
  func endTrigger(_ trigger: RideSessionTrigger, reason: String) {
    stateLock.lock()
    _activeTriggers.remove(trigger)
    let shouldClose = _activeTriggers.isEmpty && _activeRideID != nil
    stateLock.unlock()

    guard shouldClose else { return }
    closeActiveSession(reason: reason, synchronous: false)
  }

  /// Attaches a newly opened CSV segment (initial or reconnect `_2.csv`, `_3.csv`, ...)
  /// to the currently active unified ride session.
  func bindCSV(fileName: String) {
    stateLock.lock()
    guard let rideID = _activeRideID,
          let fileURL = _activeFileURL,
          let startedAtMs = Optional(_startedAtMs)
    else {
      stateLock.unlock()
      return
    }
    if _boundCsvSegments.contains(fileName) {
      stateLock.unlock()
      return
    }
    _boundCsvSegments.append(fileName)
    let segIndex = _boundCsvSegments.count
    let primaryCsv = _boundCsvSegments.first ?? fileName
    let allSegments = _boundCsvSegments
    stateLock.unlock()

    appendEvent(type: .csvBound, syncAfterWrite: true) {
      $0.csvBound = RideCsvBoundPayload(csvFile: fileName, segmentIndex: segIndex)
    }

    let primaryPath = ridesDirectoryURL.appendingPathComponent(primaryCsv).path
    let summary = RideSummary(
      id: rideID,
      fileName: primaryCsv,
      filePath: primaryPath,
      startedAtMs: startedAtMs,
      endedAtMs: nil,
      eventLogFileName: fileURL.lastPathComponent,
      eventLogFilePath: fileURL.path,
      csvSegments: allSegments
    )
    onSummaryUpdate?(summary)
  }

  @MainActor
  func recordDeviceHealth(reason: String) {
    guard isActive else { return }
    let battery = batteryProvider()
    #if canImport(UIKit)
    let appState: String
    switch UIApplication.shared.applicationState {
    case .active: appState = "active"
    case .inactive: appState = "inactive"
    case .background: appState = "background"
    @unknown default: appState = "unknown"
    }
    #else
    let appState = "active"
    #endif
    let payload = RideDeviceHealthPayload(
      reason: reason,
      batteryPct: battery.batteryPct,
      batteryState: battery.batteryState,
      lowPowerMode: battery.lowPowerMode,
      thermalState: ThermalHelper.label(),
      memFootprintMB: (MemorySampler.currentFootprintMB() * 10.0).rounded() / 10.0,
      appState: appState
    )
    appendEvent(type: .deviceHealth, syncAfterWrite: false) { $0.deviceHealth = payload }
  }

  func recordTelemetryRollup(dictionary: [String: Any]) {
    guard isActive else { return }
    let payload = RideTelemetryRollupPayload(dictionary: dictionary)
    appendEvent(type: .telemetryRollup, syncAfterWrite: false) { $0.telemetryRollup = payload }
  }

  func recordVoiceTurn(_ payload: RideVoiceTurnPayload) {
    guard isActive else { return }
    appendEvent(type: .voiceTurn, syncAfterWrite: false) { $0.voiceTurn = payload }
  }

  func recordNavEvent(_ payload: RideNavEventPayload) {
    guard isActive else { return }
    let redacted = RideNavEventPayload(
      eventKind: payload.eventKind,
      routeID: payload.routeID,
      destLabel: payload.destLabel.map { String($0.prefix(64)) },
      reason: payload.reason.map { RideLogRedactor.redact($0) },
      etaMin: payload.etaMin,
      remKm: payload.remKm,
      poiCategory: payload.poiCategory,
      poiCount: payload.poiCount,
      isMuted: payload.isMuted
    )
    appendEvent(type: .navEvent, syncAfterWrite: false) { $0.navEvent = redacted }
  }

  func recordNavCue(_ payload: RideNavCuePayload) {
    guard isActive else { return }
    appendEvent(type: .navCue, syncAfterWrite: false) { $0.navCue = payload }
  }

  func recordComputeSwitch(_ payload: RideComputeSwitchPayload) {
    guard isActive else { return }
    appendEvent(type: .computeSwitch, syncAfterWrite: true) { $0.computeSwitch = payload }
  }

  func recordHondaEvent(state: String, entAction: String? = nil) {
    guard isActive else { return }
    let payload = RideHondaEventPayload(state: state, entAction: entAction)
    appendEvent(type: .hondaEvent, syncAfterWrite: false) { $0.hondaEvent = payload }
  }

  func recordError(
    subsystem: String,
    code: String? = nil,
    message: String,
    recoverable: Bool = true
  ) {
    guard isActive else { return }
    let redactedMessage = RideLogRedactor.redact(message)
    guard !redactedMessage.isEmpty else { return }

    let ts = nowMs()
    let mono = uptimeMs()

    ioQueue.async { [weak self] in
      guard let self else { return }
      let check = self.errorRateLimiter.evaluate(subsystem: subsystem, nowMs: ts)
      if check.flushedSuppressed > 0 {
        let summaryPayload = RideErrorPayload(
          subsystem: subsystem,
          code: "rate_limit_summary",
          message: "Suppressed \(check.flushedSuppressed) repeated error(s) in prior window.",
          recoverable: true,
          suppressedCount: check.flushedSuppressed
        )
        if let extra = self.nextEventMetadata(tsMs: ts, monoMs: mono) {
          var rec = Self.makeRecord(meta: extra, type: .error)
          rec.error = summaryPayload
          self.writeRecordUnlocked(rec, syncAfterWrite: false)
        }
      }
      guard check.emit, let meta = self.nextEventMetadata(tsMs: ts, monoMs: mono) else { return }
      var rec = Self.makeRecord(meta: meta, type: .error)
      rec.error = RideErrorPayload(
        subsystem: subsystem,
        code: code,
        message: redactedMessage,
        recoverable: recoverable,
        suppressedCount: nil
      )
      self.writeRecordUnlocked(rec, syncAfterWrite: true)
    }
  }

  func flushNow(sync: Bool = true, completion: (() -> Void)? = nil) {
    ioQueue.async { [weak self] in
      guard let self else { completion?(); return }
      if sync {
        try? self.fileHandle?.synchronize()
      }
      completion?()
    }
  }

  @MainActor
  func closeActiveSession(reason: String, synchronous: Bool) {
    stateLock.lock()
    guard let rideID = _activeRideID,
          let fileURL = _activeFileURL
    else {
      stateLock.unlock()
      return
    }
    let startedAtMs = _startedAtMs
    let startMonoMs = _startMonoMs
    let eventCount = _nextSeq
    let segments = _boundCsvSegments
    _activeRideID = nil
    _activeFileStem = nil
    _activeFileURL = nil
    _activeTriggers.removeAll()
    _boundCsvSegments.removeAll()
    _startedAtMs = 0
    _startMonoMs = 0
    _nextSeq = 0
    stateLock.unlock()

    stopHealthTimer()
    removeSystemObservers()

    let endTs = nowMs()
    let endMono = uptimeMs()
    let durationSec = max(0, Double(endMono - startMonoMs) / 1000.0)
    let battery = batteryProvider()
    let csvRows = csvRowCountProvider?()
    let primaryCsv = segments.first ?? ""
    let primaryPath = primaryCsv.isEmpty ? "" : ridesDirectoryURL.appendingPathComponent(primaryCsv).path

    let finalizeWork: () -> Void = { [weak self] in
      guard let self else { return }
      // Emit any suppressed error counts before closing.
      let drained = self.errorRateLimiter.drainSuppressedCounts()
      var totalSeq = eventCount
      for item in drained {
        totalSeq += 1
        var errRec = RideLogRecord(
          schemaVersion: RideLogRecord.currentSchemaVersion,
          rideID: rideID,
          seq: totalSeq,
          tsMs: endTs,
          monoMs: max(0, endMono - startMonoMs),
          type: .error
        )
        errRec.error = RideErrorPayload(
          subsystem: item.subsystem,
          code: "rate_limit_summary",
          message: "Suppressed \(item.count) repeated error(s) before session end.",
          recoverable: true,
          suppressedCount: item.count
        )
        self.writeRecordUnlocked(errRec, syncAfterWrite: false, bypassCap: false)
      }

      totalSeq += 1
      var endRec = RideLogRecord(
        schemaVersion: RideLogRecord.currentSchemaVersion,
        rideID: rideID,
        seq: totalSeq,
        tsMs: endTs,
        monoMs: max(0, endMono - startMonoMs),
        type: .sessionEnd
      )
      endRec.sessionEnd = RideSessionEndPayload(
        reason: reason,
        durationSec: (durationSec * 10.0).rounded() / 10.0,
        eventCount: totalSeq,
        csvRowCount: csvRows,
        batteryPct: battery.batteryPct,
        batteryState: battery.batteryState
      )
      self.writeRecordUnlocked(endRec, syncAfterWrite: true, bypassCap: true)
      self.closeFileUnlocked()
    }

    if synchronous {
      ioQueue.sync(execute: finalizeWork)
    } else {
      ioQueue.async(execute: finalizeWork)
    }

    restoreBatteryMonitoringIfNeeded()

    let summary = RideSummary(
      id: rideID,
      fileName: primaryCsv,
      filePath: primaryPath,
      startedAtMs: startedAtMs,
      endedAtMs: endTs,
      rowCount: csvRows ?? 0,
      eventLogFileName: fileURL.lastPathComponent,
      eventLogFilePath: fileURL.path,
      csvSegments: segments.isEmpty ? nil : segments
    )
    onSummaryUpdate?(summary)
  }

  // MARK: - Helpers

  private struct EventMeta {
    let rideID: String
    let seq: Int
    let tsMs: Int64
    let monoMs: Int64
  }

  private func nextEventMetadata(tsMs: Int64, monoMs: Int64) -> EventMeta? {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard let rideID = _activeRideID else { return nil }
    _nextSeq += 1
    return EventMeta(
      rideID: rideID,
      seq: _nextSeq,
      tsMs: tsMs,
      monoMs: max(0, monoMs - _startMonoMs)
    )
  }

  private static func makeRecord(meta: EventMeta, type: RideLogEventType) -> RideLogRecord {
    RideLogRecord(
      schemaVersion: RideLogRecord.currentSchemaVersion,
      rideID: meta.rideID,
      seq: meta.seq,
      tsMs: meta.tsMs,
      monoMs: meta.monoMs,
      type: type
    )
  }

  private func appendEvent(
    type: RideLogEventType,
    syncAfterWrite: Bool,
    configure: (inout RideLogRecord) -> Void
  ) {
    let ts = nowMs()
    let mono = uptimeMs()
    guard let meta = nextEventMetadata(tsMs: ts, monoMs: mono) else { return }
    var record = Self.makeRecord(meta: meta, type: type)
    configure(&record)
    ioQueue.async { [weak self] in
      self?.writeRecordUnlocked(record, syncAfterWrite: syncAfterWrite)
    }
  }

  private func openFileUnlocked(at url: URL) {
    closeFileUnlocked()
    let fm = FileManager.default
    do {
      try fm.createDirectory(at: ridesDirectoryURL, withIntermediateDirectories: true)
      if !fm.fileExists(atPath: url.path) {
        fm.createFile(
          atPath: url.path,
          contents: nil,
          attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
      }
      let handle = try FileHandle(forWritingTo: url)
      handle.seekToEndOfFile()
      fileHandle = handle
      activeIOFileURL = url
      bytesWritten = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
      didEmitCapMarker = false
      errorRateLimiter = RideErrorRateLimiter()
    } catch {
      NSLog("[RideSessionLogger] Failed to open %@: %@", url.lastPathComponent, error.localizedDescription)
    }
  }

  private func writeRecordUnlocked(
    _ record: RideLogRecord,
    syncAfterWrite: Bool,
    bypassCap: Bool = false
  ) {
    guard let handle = fileHandle else { return }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard var data = try? encoder.encode(record) else { return }
    data.append(0x0A) // newline

    if !bypassCap && bytesWritten + data.count > maxFileBytes {
      if !didEmitCapMarker {
        didEmitCapMarker = true
        let marker = RideLogRecord(
          schemaVersion: RideLogRecord.currentSchemaVersion,
          rideID: record.rideID,
          seq: record.seq,
          tsMs: record.tsMs,
          monoMs: record.monoMs,
          type: .logCapped
        )
        if var markerData = try? encoder.encode(marker) {
          markerData.append(0x0A)
          try? handle.write(contentsOf: markerData)
          try? handle.synchronize()
          bytesWritten += markerData.count
        }
      }
      return
    }

    do {
      try handle.write(contentsOf: data)
      bytesWritten += data.count
      if syncAfterWrite {
        try? handle.synchronize()
      }
    } catch {
      NSLog("[RideSessionLogger] write failed: %@", error.localizedDescription)
    }
  }

  private func closeFileUnlocked() {
    if let fileHandle {
      try? fileHandle.synchronize()
      try? fileHandle.close()
    }
    fileHandle = nil
    activeIOFileURL = nil
    bytesWritten = 0
    didEmitCapMarker = false
  }

  private func uniqueJSONLFileName(baseStem: String) -> String {
    let fm = FileManager.default
    let first = "\(baseStem).jsonl"
    if !fm.fileExists(atPath: ridesDirectoryURL.appendingPathComponent(first).path) {
      return first
    }
    var suffix = 2
    while fm.fileExists(atPath: ridesDirectoryURL.appendingPathComponent("\(baseStem)_\(suffix).jsonl").path) {
      suffix += 1
    }
    return "\(baseStem)_\(suffix).jsonl"
  }

  static func formatStem(startedAtMs: Int64) -> String {
    let date = Date(timeIntervalSince1970: Double(startedAtMs) / 1000.0)
    let fmt = DateFormatter()
    fmt.locale = Locale(identifier: "en_US_POSIX")
    fmt.dateFormat = "yyyyMMdd_HHmmss"
    return "ride_\(fmt.string(from: date))"
  }

  @MainActor
  private func enableBatteryMonitoringIfNeeded() {
    #if canImport(UIKit)
    guard priorBatteryMonitoringEnabled == nil else { return }
    priorBatteryMonitoringEnabled = UIDevice.current.isBatteryMonitoringEnabled
    UIDevice.current.isBatteryMonitoringEnabled = true
    #endif
  }

  @MainActor
  private func restoreBatteryMonitoringIfNeeded() {
    #if canImport(UIKit)
    guard let prior = priorBatteryMonitoringEnabled else { return }
    UIDevice.current.isBatteryMonitoringEnabled = prior
    priorBatteryMonitoringEnabled = nil
    #endif
  }

  @MainActor
  private func startHealthTimer() {
    healthTimer?.invalidate()
    let timer = Timer.scheduledTimer(withTimeInterval: healthIntervalSec, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.recordDeviceHealth(reason: "interval")
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    healthTimer = timer
  }

  @MainActor
  private func stopHealthTimer() {
    healthTimer?.invalidate()
    healthTimer = nil
  }

  @MainActor
  private func installSystemObservers() {
    guard observers.isEmpty else { return }
    let center = NotificationCenter.default
    var nextObservers: [NSObjectProtocol] = [
      center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self, self.isActive else { return }
          self.recordDeviceHealth(reason: "thermal_state")
        }
      },
    ]
    #if canImport(UIKit)
    nextObservers.append(contentsOf: [
      center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self, self.isActive else { return }
          self.recordDeviceHealth(reason: "background")
          self.flushNow(sync: true)
        }
      },
      center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self, self.isActive else { return }
          self.recordDeviceHealth(reason: "memory_warning")
          self.recordError(subsystem: "system", code: "memory_warning", message: "iOS low memory warning received.", recoverable: true)
          self.flushNow(sync: true)
        }
      },
      center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.isActive else { return }
          self.closeActiveSession(reason: "app_terminate", synchronous: true)
        }
      },
      center.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self, self.isActive else { return }
          self.recordDeviceHealth(reason: "battery_state")
        }
      },
    ])
    #endif
    observers = nextObservers
  }

  @MainActor
  private func removeSystemObservers() {
    let center = NotificationCenter.default
    for obs in observers {
      center.removeObserver(obs)
    }
    observers.removeAll()
  }

  private static func defaultBatteryReading() -> RideBatteryReading {
    #if canImport(UIKit)
    return RideBatteryReading.from(
      level: UIDevice.current.batteryLevel,
      state: UIDevice.current.batteryState,
      lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
    )
    #else
    return RideBatteryReading(
      batteryPct: nil,
      batteryState: "unknown",
      lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
    )
    #endif
  }
}
