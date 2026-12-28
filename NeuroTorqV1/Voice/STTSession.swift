import Accelerate
import AVFoundation
import Foundation
import MoonshineVoice
import UIKit

enum MicGateMode: String, CaseIterable, Identifiable, Sendable {
  case alwaysOn
  case rmsGate

  var id: String { rawValue }

  var label: String {
    switch self {
    case .alwaysOn: return "Always On"
    case .rmsGate: return "RMS Gate"
    }
  }
}

@MainActor
final class MicMeterState: ObservableObject {
  @Published fileprivate(set) var level: Float = 0
  @Published fileprivate(set) var rmsDB: Float = -90
  @Published fileprivate(set) var isGateOpen: Bool = true
  @Published fileprivate(set) var gateOpenCount: Int = 0
  @Published fileprivate(set) var engineBoostActive: Bool = false

  fileprivate func update(level newLevel: Float?, rmsDB newDB: Float?, gateOpen newOpen: Bool?, didOpen: Bool) {
    if let newLevel, abs(level - newLevel) >= 0.015 || (newLevel == 0 && level != 0) {
      level = newLevel
    }
    if let newDB, abs(rmsDB - newDB) >= 1.0 {
      rmsDB = newDB
    }
    if let newOpen, isGateOpen != newOpen {
      isGateOpen = newOpen
    }
    if didOpen {
      gateOpenCount += 1
    }
  }

  fileprivate func reset(gateOpen open: Bool, resetCount: Bool = false) {
    if level != 0 { level = 0 }
    if rmsDB != -90 { rmsDB = -90 }
    if isGateOpen != open { isGateOpen = open }
    if resetCount && gateOpenCount != 0 { gateOpenCount = 0 }
  }
}

@MainActor
final class STTSession: ObservableObject {
  @Published var selectedModel: STTModelOption = .smallStreaming {
    didSet { UserDefaults.standard.set(selectedModel.rawValue, forKey: Self.keySelectedModel) }
  }
  @Published var updateInterval: TimeInterval = 0.2 {
    didSet { UserDefaults.standard.set(updateInterval, forKey: Self.keyUpdateInterval) }
  }
  @Published var keytermsText: String = STTSession.bikeKeytermsPreset {
    didSet { UserDefaults.standard.set(keytermsText, forKey: Self.keyKeytermsText) }
  }
  @Published var keytermBoost: String = "" {
    didSet { UserDefaults.standard.set(keytermBoost, forKey: Self.keyKeytermBoost) }
  }
  @Published var includeNonStreamingInSweep: Bool = false

  @Published var micGateMode: MicGateMode = .rmsGate {
    didSet {
      UserDefaults.standard.set(micGateMode.rawValue, forKey: Self.keyMicGateMode)
      syncGateConfig()
    }
  }
  @Published var gateThresholdDB: Float = -38.0 {
    didSet {
      UserDefaults.standard.set(gateThresholdDB, forKey: Self.keyGateThresholdDB)
      syncGateConfig()
    }
  }
  @Published var singleThreadORT: Bool = true {
    didSet { UserDefaults.standard.set(singleThreadORT, forKey: Self.keySingleThreadORT) }
  }
  @Published var engineNoiseCompensation: Bool = true {
    didSet {
      UserDefaults.standard.set(engineNoiseCompensation, forKey: Self.keyEngineNoiseComp)
      syncGateConfig()
    }
  }

  private static let legacyBikeKeytermsPreset =
    "RPM, oil temperature, coolant, fuel economy, range, last ride, toll, BP, HP, BPCL, Highway Dhaba, Nandi Hills, Sadahalli, mechanic, Starbucks, Rani Cross"

  static let bikeKeytermsPreset =
    "RPM, speed, throttle, throttle position, oil temperature, engine, running, distance, current ride, summarize, fuel economy, range, last ride, toll, BP, HP, petrol, mechanic"

  /// Appended dynamically via `setKeyterms` ONLY while navigation is active.
  static let navigationKeyterms: [String] = [
    "ETA", "flyover", "reroute", "traffic", "destination",
    "mute nav", "avoid tolls", "avoid highways",
    "petrol", "fuel station", "hospital", "cafe",
  ]

  @Published private(set) var loadedSingleThreadORT: Bool = false
  @Published private(set) var loadedKeytermCount: Int = 0
  let gatePreRollMs: Int = 400
  let gateHoldoverSec: TimeInterval = 1.2
  private let foregroundFlag = ForegroundFlag()
  private var appStateObservers: [NSObjectProtocol] = []
  private var runningEngineActive = false

  private static let keySelectedModel = "lab.stt.selectedModel"
  private static let keyUpdateInterval = "lab.stt.updateInterval"
  private static let keyKeytermsText = "lab.stt.keytermsText"
  private static let keyKeytermBoost = "lab.stt.keytermBoost"
  private static let keyMicGateMode = "lab.stt.micGateMode"
  private static let keyGateThresholdDB = "lab.stt.gateThresholdDB"
  private static let keySingleThreadORT = "lab.stt.singleThreadORT"
  private static let keyEngineNoiseComp = "lab.stt.engineNoiseComp"

  init() {
    let d = UserDefaults.standard
    if let raw = d.string(forKey: Self.keySelectedModel), let model = STTModelOption(rawValue: raw) {
      selectedModel = model
    }
    if d.object(forKey: Self.keyUpdateInterval) != nil {
      let interval = d.double(forKey: Self.keyUpdateInterval)
      if interval > 0 { updateInterval = interval }
    }
    if let terms = d.string(forKey: Self.keyKeytermsText) {
      if terms == Self.legacyBikeKeytermsPreset {
        keytermsText = Self.bikeKeytermsPreset
        d.set(Self.bikeKeytermsPreset, forKey: Self.keyKeytermsText)
      } else {
        keytermsText = terms
      }
    }
    if let boost = d.string(forKey: Self.keyKeytermBoost) {
      keytermBoost = boost
    }
    if let rawGate = d.string(forKey: Self.keyMicGateMode), let mode = MicGateMode(rawValue: rawGate) {
      micGateMode = mode
    }
    if d.object(forKey: Self.keyGateThresholdDB) != nil {
      gateThresholdDB = d.float(forKey: Self.keyGateThresholdDB)
    }
    if d.object(forKey: Self.keySingleThreadORT) != nil {
      singleThreadORT = d.bool(forKey: Self.keySingleThreadORT)
    }
    if d.object(forKey: Self.keyEngineNoiseComp) != nil {
      engineNoiseCompensation = d.bool(forKey: Self.keyEngineNoiseComp)
    }
    syncGateConfig()
    foregroundFlag.set(UIApplication.shared.applicationState == .active)
    let center = NotificationCenter.default
    let flag = foregroundFlag
    appStateObservers = [
      center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
        flag.set(true)
      },
      center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
        flag.set(false)
      },
    ]
  }

  deinit {
    for obs in appStateObservers { NotificationCenter.default.removeObserver(obs) }
  }

  @Published private(set) var cachedModels: Set<STTModelOption> = []
  @Published private(set) var loadedModel: STTModelOption?
  @Published private(set) var isLoading: Bool = false
  @Published private(set) var isRecording: Bool = false
  @Published private(set) var isBenchmarking: Bool = false
  @Published var status: String = "Select a model and tap Load, or run a Benchmark."
  @Published private(set) var downloadProgress: Double?
  @Published private(set) var lastLoadMs: Double?
  @Published private(set) var modelMemoryDeltaMB: Double?
  @Published private(set) var currentMemoryMB: Double = MemorySampler.currentFootprintMB()

  @Published private(set) var lines: [CompletedLineRecord] = []
  @Published private(set) var liveText: String = ""
  @Published private(set) var lastLatencyMs: UInt32?
  @Published private(set) var lastFirstPartialMs: Double?

  @Published private(set) var benchmarkResults: [BenchmarkResult] = []
  @Published private(set) var benchmarkStatus: String = ""

  var onLineStarted: ((UInt64) -> Void)?
  var onLineCompleted: ((CompletedLineRecord) -> Void)?

  @Published private(set) var isMicMuted: Bool = false
  @Published private(set) var isUserSpeaking: Bool = false
  let micMeter = MicMeterState()

  private var transcriber: Transcriber?
  private var micStream: MoonshineVoice.Stream?
  private let audioPump = MicAudioPump()
  private var lineStartTimes: [UInt64: Date] = [:]
  private var lineFirstPartialMs: [UInt64: Double] = [:]
  private var lastConfigureAudioSession: Bool = true
  private var lastBypassGate: Bool = false

  private static let twoCitiesRemoteURL = URL(
    string: "https://github.com/moonshine-ai/moonshine/raw/main/test-assets/two_cities.wav")!

  var avgLatencyMs: Double? {
    guard !lines.isEmpty else { return nil }
    let sum = lines.reduce(0) { $0 + Int($1.latencyMs) }
    return Double(sum) / Double(lines.count)
  }

  var minLatencyMs: UInt32? { lines.map(\.latencyMs).min() }
  var maxLatencyMs: UInt32? { lines.map(\.latencyMs).max() }

  var avgFirstPartialMs: Double? {
    let vals = lines.compactMap(\.firstPartialMs)
    guard !vals.isEmpty else { return nil }
    return vals.reduce(0, +) / Double(vals.count)
  }

  var isReadyForMic: Bool {
    loadedModel != nil && transcriber != nil && !isLoading && !isBenchmarking
  }

  var effectiveThresholdDB: Float {
    (runningEngineActive && engineNoiseCompensation) ? min(-14.0, gateThresholdDB + 6.0) : gateThresholdDB
  }

  var parsedKeyterms: [String] {
    keytermsText
      .split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  func setRunningEngineBoost(_ running: Bool) {
    guard runningEngineActive != running else { return }
    runningEngineActive = running
    micMeter.engineBoostActive = running && engineNoiseCompensation
    syncGateConfig()
  }

  func applyDynamicKeyterms(_ terms: [String]) {
    guard let transcriber, let loadedModel, loadedModel.isStreaming else { return }
    var seen = Set<String>()
    let clean = terms
      .map { $0.replacingOccurrences(of: ",", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { term in
        guard !term.isEmpty else { return false }
        let key = term.lowercased()
        guard !seen.contains(key) else { return false }
        seen.insert(key)
        return true
      }
    do {
      try transcriber.setKeyterms(clean)
      loadedKeytermCount = clean.count
    } catch {
      print("STT setKeyterms error: \(error.localizedDescription)")
    }
  }

  func refreshCacheStatus() {
    let downloader = AssetDownloader()
    var cached: Set<STTModelOption> = []
    for option in STTModelOption.allCases {
      if let dir = try? ModelCache.directory(for: option.spec),
         downloader.isModelPresent(root: dir, spec: option.spec)
      {
        cached.insert(option)
      }
    }
    cachedModels = cached
    currentMemoryMB = MemorySampler.currentFootprintMB()
  }

  func loadSelectedModel() async {
    guard !isLoading && !isBenchmarking else { return }
    unloadCurrentModel()

    let model = selectedModel
    let interval = updateInterval
    let options = buildTranscriberOptions(for: model)

    isLoading = true
    downloadProgress = nil
    status = cachedModels.contains(model)
      ? "Loading \(model.displayName)…"
      : "Downloading \(model.displayName)…"

    let memBefore = MemorySampler.currentFootprintMB()

    do {
      let directory = try ModelCache.directory(for: model.spec)
      let downloader = AssetDownloader()
      if !downloader.isModelPresent(root: directory, spec: model.spec) {
        _ = try await downloader.ensureModelPresent(root: directory, spec: model.spec) { [weak self] progress in
          let pct = progress.bytesTotal > 0 ? Double(progress.bytesDownloaded) / Double(progress.bytesTotal) : 0
          let overall = progress.totalFiles > 0 ? (Double(progress.fileIndex - 1) + pct) / Double(progress.totalFiles) : pct
          let fileName = (progress.relativePath as NSString).lastPathComponent
          Task { @MainActor in
            self?.downloadProgress = min(1, max(0, overall))
            self?.status = "Downloading \(fileName) \(Int(overall * 100))% (\(progress.fileIndex)/\(progress.totalFiles))…"
          }
        }
      }
      refreshCacheStatus()
      downloadProgress = nil
      status = "Initializing \(model.displayName)…"

      let loadStart = Date()
      let useSingleThreadORT = singleThreadORT
      // Apply ORT threading env on main thread before spawning detached work (setenv is not thread-safe).
      Self.applyORTThreadingEnv(singleThread: useSingleThreadORT)
      let loadedBox = try await Task.detached(priority: .userInitiated) {
        SendableTranscriberBox(
          value: try Transcriber(
            modelPath: directory.path,
            modelArch: model.arch,
            options: options.isEmpty ? nil : options
          )
        )
      }.value
      let loadedTranscriber = loadedBox.value
      let stream = try createAttachedStream(transcriber: loadedTranscriber, interval: interval)
      let loadMs = Date().timeIntervalSince(loadStart) * 1000.0
      let memAfter = MemorySampler.currentFootprintMB()

      transcriber = loadedTranscriber
      micStream = stream
      loadedModel = model
      loadedSingleThreadORT = useSingleThreadORT
      loadedKeytermCount = model.isStreaming ? parsedKeyterms.count : 0
      lastLoadMs = loadMs
      modelMemoryDeltaMB = max(0, memAfter - memBefore)
      currentMemoryMB = memAfter
      let threadTag = useSingleThreadORT ? ", 1T ORT" : ""
      let ktTag = loadedKeytermCount > 0 ? ", \(loadedKeytermCount) kt" : ""
      status = String(
        format: "Ready: %@ (load %.0f ms, +%.0f MB%@%@)",
        model.displayName, loadMs, modelMemoryDeltaMB ?? 0, threadTag, ktTag)
    } catch {
      status = "Failed to load \(model.displayName): \(error.localizedDescription)"
      downloadProgress = nil
    }

    isLoading = false
  }

  private func createAttachedStream(transcriber: Transcriber, interval: TimeInterval) throws -> MoonshineVoice.Stream {
    let stream = try transcriber.createStream(updateInterval: interval)
    stream.addListener { [weak self] event in
      let receivedAt = Date()
      Task { @MainActor in
        self?.handleEvent(event, receivedAt: receivedAt)
      }
    }
    return stream
  }

  func unloadCurrentModel() {
    if isRecording {
      stopRecording()
    }
    micStream?.close()
    micStream = nil
    transcriber?.close()
    transcriber = nil
    loadedModel = nil
    loadedKeytermCount = 0
    liveText = ""
    micMeter.reset(gateOpen: micGateMode == .alwaysOn)
    lineStartTimes.removeAll()
    lineFirstPartialMs.removeAll()
    currentMemoryMB = MemorySampler.currentFootprintMB()
  }

  func toggleRecording() {
    if isRecording {
      stopRecording()
      status = "Paused. Tap mic to resume."
    } else {
      Task { _ = await startRecording(configureAudioSession: true) }
    }
  }

  @discardableResult
  func startRecording(configureAudioSession: Bool = true, bypassGate: Bool = false) async -> Bool {
    guard let transcriber, !isRecording else { return false }
    status = "Starting mic…"

    let granted = await Self.requestMicPermission()
    guard granted else {
      status = "Microphone permission denied."
      return false
    }

    do {
      // Fresh Stream per capture cycle resets streamTime/lastPass cleanly for ENT On-Demand turns.
      micStream?.close()
      let freshStream = try createAttachedStream(transcriber: transcriber, interval: updateInterval)
      micStream = freshStream

      let pump = audioPump
      pump.reset(stream: freshStream)
      lastConfigureAudioSession = configureAudioSession
      lastBypassGate = bypassGate
      syncGateConfig(forceAlwaysOpen: bypassGate)
      isMicMuted = false
      micMeter.reset(gateOpen: bypassGate || micGateMode == .alwaysOn, resetCount: true)

      try freshStream.start()
      let fgFlag = foregroundFlag
      try StreamingAudioPlayer.shared.startMicCapture(
        targetSampleRate: 16000,
        configureAudioSession: configureAudioSession,
        onNeedsRestart: { [weak self] reason in
          Task { @MainActor [weak self] in
            self?.restartMicCapturePreservingStream(reason: reason)
          }
        }
      ) { [weak self] samples, sr in
        if let telemetry = pump.enqueue(samples, sampleRate: sr), fgFlag.isActive {
          Task { @MainActor [weak self] in
            self?.micMeter.update(
              level: telemetry.level,
              rmsDB: telemetry.rmsDB,
              gateOpen: telemetry.gateOpen,
              didOpen: telemetry.didOpenGate
            )
          }
        }
      }
      isRecording = true
      status = "Listening (\(loadedModel?.displayName ?? ""))…"
      currentMemoryMB = MemorySampler.currentFootprintMB()
      return true
    } catch {
      try? micStream?.stop()
      StreamingAudioPlayer.shared.stopMicCapture()
      audioPump.stopAndFlush()
      isRecording = false
      status = "Microphone error: \(error.localizedDescription)"
      currentMemoryMB = MemorySampler.currentFootprintMB()
      return false
    }
  }

  func stopRecording() {
    guard isRecording || audioPump.hasActiveStream else {
      isRecording = false
      return
    }
    isRecording = false
    micMeter.reset(gateOpen: micGateMode == .alwaysOn)
    liveText = ""
    StreamingAudioPlayer.shared.stopMicCapture()
    audioPump.stopAndFlush()
    lineStartTimes.removeAll()
    lineFirstPartialMs.removeAll()
    isMicMuted = false
    isUserSpeaking = false
    currentMemoryMB = MemorySampler.currentFootprintMB()
  }

  func setMuted(_ muted: Bool) {
    audioPump.setMuted(muted)
    isMicMuted = muted
    if muted && micGateMode == .rmsGate {
      micMeter.update(level: 0, rmsDB: nil, gateOpen: false, didOpen: false)
    }
  }

  /// Checks Always-On duplex mic health on lock/unlock transitions and rebuilds capture
  /// while preserving the active Moonshine stream & `onLineCompleted` callback if stalled.
  func verifyMicCaptureAliveAfterLifecycleChange(staleThresholdSec: TimeInterval? = 2.5) {
    guard isRecording, lastConfigureAudioSession else { return }
    if let issue = StreamingAudioPlayer.shared.micHealthIssue(staleThresholdSec: staleThresholdSec) {
      restartMicCapturePreservingStream(reason: issue)
    }
  }

  func restartMicCapturePreservingStream(reason: String) {
    guard isRecording, let transcriber, lastConfigureAudioSession else { return }
    let pump = audioPump
    let fgFlag = foregroundFlag
    let diag = pump.diagnosticSnapshot()
    let shouldRebuildStream = !diag.lastStreamError.isEmpty || micStream == nil
    if shouldRebuildStream {
      // Stop audio capture & flush the serial audio queue before closing the old native stream
      // so `addAudio` can never race with `close()`.
      StreamingAudioPlayer.shared.stopMicCapture()
      pump.stopAndFlush()
      micStream?.close()
      micStream = nil
      lineStartTimes.removeAll()
      lineFirstPartialMs.removeAll()
      isUserSpeaking = false
      guard let freshStream = try? createAttachedStream(transcriber: transcriber, interval: updateInterval) else {
        isRecording = false
        status = "Mic recovery failed (stream init)."
        return
      }
      micStream = freshStream
      pump.reset(stream: freshStream)
      syncGateConfig(forceAlwaysOpen: lastBypassGate)
      do {
        try freshStream.start()
      } catch {
        isRecording = false
        status = "Mic recovery failed (stream start): \(error.localizedDescription)"
        return
      }
    }

    do {
      try StreamingAudioPlayer.shared.startMicCapture(
        targetSampleRate: 16000,
        configureAudioSession: true,
        onNeedsRestart: { [weak self] nextReason in
          Task { @MainActor [weak self] in
            self?.restartMicCapturePreservingStream(reason: nextReason)
          }
        }
      ) { [weak self] samples, sr in
        if let telemetry = pump.enqueue(samples, sampleRate: sr), fgFlag.isActive {
          Task { @MainActor [weak self] in
            self?.micMeter.update(
              level: telemetry.level,
              rmsDB: telemetry.rmsDB,
              gateOpen: telemetry.gateOpen,
              didOpen: telemetry.didOpenGate
            )
          }
        }
      }
      print("STT: recovered mic capture (\(reason), rebuiltStream=\(shouldRebuildStream))")
    } catch {
      status = "Mic recovery error (\(reason)): \(error.localizedDescription)"
    }
  }

  var micDiagnosticSummary: String {
    let hub = StreamingAudioPlayer.shared.micDebugSummary
    let pump = audioPump.diagnosticSnapshot()
    let errPart = pump.lastStreamError.isEmpty ? "" : " err=\(pump.lastStreamError)"
    return String(
      format: "rec=%d mute=%d gate=%d db=%.0f sent=%d lines=%d %@%@",
      isRecording ? 1 : 0, isMicMuted ? 1 : 0, pump.gateOpen ? 1 : 0, pump.lastRMSDB,
      pump.deliveredChunks, lines.count, hub, errPart
    )
  }

  func resetGateStats() {
    micMeter.reset(gateOpen: micMeter.isGateOpen, resetCount: true)
  }

  nonisolated private static func applyORTThreadingEnv(singleThread: Bool) {
    if singleThread {
      setenv("MOONSHINE_ORT_SINGLE_THREAD", "1", 1)
    } else {
      unsetenv("MOONSHINE_ORT_SINGLE_THREAD")
    }
  }

  private func syncGateConfig(forceAlwaysOpen: Bool = false) {
    let enabled = !forceAlwaysOpen && (micGateMode == .rmsGate)
    let effDB = effectiveThresholdDB
    let thresholdRMS = powf(10.0, effDB / 20.0)
    audioPump.setGateConfig(
      enabled: enabled,
      thresholdRMS: thresholdRMS,
      thresholdDB: effDB,
      preRollMs: gatePreRollMs,
      holdoverSec: gateHoldoverSec
    )
    if !enabled {
      micMeter.update(level: nil, rmsDB: nil, gateOpen: true, didOpen: false)
    } else if !isRecording {
      micMeter.update(level: nil, rmsDB: nil, gateOpen: false, didOpen: false)
    }
  }

  private static func requestMicPermission() async -> Bool {
    switch AVAudioApplication.shared.recordPermission {
    case .granted:
      return true
    case .denied:
      return false
    case .undetermined:
      return await withCheckedContinuation { cont in
        AVAudioApplication.requestRecordPermission { allowed in
          cont.resume(returning: allowed)
        }
      }
    @unknown default:
      return false
    }
  }

  func clearTranscript() {
    lines.removeAll()
    liveText = ""
    lastLatencyMs = nil
    lastFirstPartialMs = nil
    lineStartTimes.removeAll()
    lineFirstPartialMs.removeAll()
  }

  private func handleEvent(_ event: TranscriptEvent, receivedAt: Date) {
    if let started = event as? LineStarted {
      isUserSpeaking = true
      lineStartTimes[started.line.lineId] = receivedAt
      lineFirstPartialMs.removeValue(forKey: started.line.lineId)
      audioPump.noteLineStarted(started.line.lineId)
      onLineStarted?(started.line.lineId)
    } else if let changed = event as? LineTextChanged {
      let text = changed.line.text
      if foregroundFlag.isActive {
        liveText = text
      }
      let id = changed.line.lineId
      if !text.isEmpty, lineFirstPartialMs[id] == nil, let start = lineStartTimes[id] {
        let elapsedMs = receivedAt.timeIntervalSince(start) * 1000.0
        lineFirstPartialMs[id] = elapsedMs
        lastFirstPartialMs = elapsedMs
      }
    } else if let completed = event as? LineCompleted {
      let id = completed.line.lineId
      let partialMs = lineFirstPartialMs.removeValue(forKey: id)
      lineStartTimes.removeValue(forKey: id)
      isUserSpeaking = !lineStartTimes.isEmpty
      audioPump.noteLineCompleted(id)
      if !liveText.isEmpty {
        liveText = ""
      }
      if !completed.line.text.isEmpty {
        let record = CompletedLineRecord(
          lineId: id,
          text: completed.line.text,
          latencyMs: completed.line.lastTranscriptionLatencyMs,
          firstPartialMs: partialMs,
          durationSec: completed.line.duration,
          timestamp: receivedAt
        )
        lines.append(record)
        lastLatencyMs = completed.line.lastTranscriptionLatencyMs
        currentMemoryMB = MemorySampler.currentFootprintMB()
        print(String(
          format: "STT_LINE id=%llu latency_ms=%u text=%@",
          id, completed.line.lastTranscriptionLatencyMs, completed.line.text
        ))
        onLineCompleted?(record)
      }
    } else if let err = event as? TranscriptError {
      status = "Transcription error: \(err.error.localizedDescription)"
    }
  }

  private func buildTranscriberOptions(for model: STTModelOption) -> [TranscriberOption] {
    guard model.isStreaming else { return [] }
    var opts: [TranscriberOption] = []
    let terms = parsedKeyterms
    if !terms.isEmpty {
      opts.append(TranscriberOption(name: "keyterms", value: terms.joined(separator: ",")))
      let boost = keytermBoost.trimmingCharacters(in: .whitespacesAndNewlines)
      if !boost.isEmpty {
        opts.append(TranscriberOption(name: "keyterm_boost", value: boost))
      }
    }
    return opts
  }

  // MARK: - Deterministic WAV Benchmark

  func benchmarkSelectedModel() async {
    await runBenchmark(for: [selectedModel])
  }

  func benchmarkSweep() async {
    let targets = includeNonStreamingInSweep ? STTModelOption.allCases : STTModelOption.streamingCases
    await runBenchmark(for: targets)
  }

  private func runBenchmark(for models: [STTModelOption]) async {
    guard !isBenchmarking && !isLoading else { return }
    unloadCurrentModel()

    isBenchmarking = true
    downloadProgress = nil
    defer {
      isBenchmarking = false
      downloadProgress = nil
      currentMemoryMB = MemorySampler.currentFootprintMB()
    }

    do {
      benchmarkStatus = "Preparing two_cities.wav…"
      let wavURL = try await Self.ensureTwoCitiesWav()
      let wavData = try loadWAVFile(wavURL.path)
      let audioSeconds = Double(wavData.audioData.count) / Double(wavData.sampleRate)
      let keytermsSnapshot = parsedKeyterms
      let boostSnapshot = keytermBoost.trimmingCharacters(in: .whitespacesAndNewlines)
      let device = UIDevice.current.model.replacingOccurrences(of: " ", with: "_")

      for model in models {
        benchmarkStatus = "Checking \(model.displayName)…"
        let dir = try ModelCache.directory(for: model.spec)
        let downloader = AssetDownloader()
        if !downloader.isModelPresent(root: dir, spec: model.spec) {
          _ = try await downloader.ensureModelPresent(root: dir, spec: model.spec) { [weak self] progress in
            let pct = progress.bytesTotal > 0 ? Double(progress.bytesDownloaded) / Double(progress.bytesTotal) : 0
            let overall = progress.totalFiles > 0 ? (Double(progress.fileIndex - 1) + pct) / Double(progress.totalFiles) : pct
            let fileName = (progress.relativePath as NSString).lastPathComponent
            Task { @MainActor in
              self?.downloadProgress = min(1, max(0, overall))
              self?.benchmarkStatus = "Downloading \(model.shortName): \(fileName) \(Int(overall * 100))%"
            }
          }
        }
        refreshCacheStatus()
        downloadProgress = nil

        benchmarkStatus = "Benchmarking \(model.displayName)…"
        let use1T = singleThreadORT
        Self.applyORTThreadingEnv(singleThread: use1T)
        let result = try await Task.detached(priority: .userInitiated) {
          try Self.executeWavBenchmark(
            model: model,
            modelDir: dir,
            wavSamples: wavData.audioData,
            sampleRate: Int32(wavData.sampleRate),
            audioSeconds: audioSeconds,
            keyterms: model.isStreaming ? keytermsSnapshot : [],
            keytermBoost: boostSnapshot
          )
        }.value

        benchmarkResults.removeAll { $0.model == model && $0.keytermCount == result.keytermCount }
        benchmarkResults.append(result)
        benchmarkResults.sort { lhs, rhs in
          let li = STTModelOption.allCases.firstIndex(of: lhs.model) ?? 0
          let ri = STTModelOption.allCases.firstIndex(of: rhs.model) ?? 0
          if li != ri { return li < ri }
          return lhs.keytermCount < rhs.keytermCount
        }

        let logLine = String(
          format: "MOONSHINE_LATENCY platform=ios device=%@ model=%@ avg_ms=%.0f min_ms=%u max_ms=%u load_ms=%.0f lines=%d wall_s=%.2f rtf=%.3f mem_delta_mb=%.1f mem_peak_mb=%.1f keyterms=%d",
          device, model.modelName, result.avgLatencyMs, result.minLatencyMs,
          result.maxLatencyMs, result.loadMs, result.lineLatenciesMs.count,
          result.wallSeconds, result.rtf, result.modelMemoryDeltaMB,
          result.memoryPeakMB, result.keytermCount
        )
        print(logLine)
      }

      benchmarkStatus = "Done! \(models.count) model(s) benchmarked."
    } catch {
      benchmarkStatus = "Benchmark failed: \(error.localizedDescription)"
    }
  }

  nonisolated private static func executeWavBenchmark(
    model: STTModelOption,
    modelDir: URL,
    wavSamples: [Float],
    sampleRate: Int32,
    audioSeconds: Double,
    keyterms: [String],
    keytermBoost: String
  ) throws -> BenchmarkResult {
    var options: [TranscriberOption] = []
    if !keyterms.isEmpty {
      options.append(TranscriberOption(name: "keyterms", value: keyterms.joined(separator: ",")))
      if !keytermBoost.isEmpty {
        options.append(TranscriberOption(name: "keyterm_boost", value: keytermBoost))
      }
    }

    let memBefore = MemorySampler.currentFootprintMB()
    let loadStart = Date()
    let transcriber = try Transcriber(
      modelPath: modelDir.path,
      modelArch: model.arch,
      options: options.isEmpty ? nil : options
    )
    let loadMs = Date().timeIntervalSince(loadStart) * 1000.0
    let memAfterLoad = MemorySampler.currentFootprintMB()
    var memPeak = memAfterLoad
    defer { transcriber.close() }

    let listenerLock = NSLock()
    var latencies: [UInt32] = []
    var linesText: [String] = []
    var heardError: Error?

    try transcriber.addListener { event in
      listenerLock.lock()
      defer { listenerLock.unlock() }
      if let completed = event as? LineCompleted {
        latencies.append(completed.line.lastTranscriptionLatencyMs)
        if !completed.line.text.isEmpty {
          linesText.append(completed.line.text)
        }
      } else if let err = event as? TranscriptError {
        heardError = err.error
      }
    }

    try transcriber.start()
    let chunkSize = max(1, Int(0.0214 * Double(sampleRate)))
    let wallStart = Date()
    var offset = 0
    var chunkIndex = 0
    while offset < wavSamples.count {
      let end = min(offset + chunkSize, wavSamples.count)
      try transcriber.addAudio(Array(wavSamples[offset..<end]), sampleRate: sampleRate)
      offset = end
      chunkIndex += 1
      if chunkIndex % 25 == 0 {
        memPeak = max(memPeak, MemorySampler.currentFootprintMB())
      }
    }
    try transcriber.stop()
    let wallSeconds = Date().timeIntervalSince(wallStart)
    memPeak = max(memPeak, MemorySampler.currentFootprintMB())

    if let heardError { throw heardError }

    let sum = latencies.reduce(0) { $0 + Int($1) }
    let avgMs = latencies.isEmpty ? 0 : Double(sum) / Double(latencies.count)

    return BenchmarkResult(
      model: model,
      timestamp: Date(),
      loadMs: loadMs,
      avgLatencyMs: avgMs,
      minLatencyMs: latencies.min() ?? 0,
      maxLatencyMs: latencies.max() ?? 0,
      lineLatenciesMs: latencies,
      wallSeconds: wallSeconds,
      audioSeconds: audioSeconds,
      memoryBeforeMB: memBefore,
      memoryAfterLoadMB: memAfterLoad,
      memoryPeakMB: memPeak,
      keytermCount: keyterms.count,
      transcript: linesText.joined(separator: "\n")
    )
  }

  private static func ensureTwoCitiesWav() async throws -> URL {
    if let url = Bundle.main.url(forResource: "two_cities", withExtension: "wav") {
      return url
    }
    let dest = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("moonshine-two_cities.wav")
    if FileManager.default.fileExists(atPath: dest.path) {
      return dest
    }
    let (tmpURL, response) = try await URLSession.shared.download(from: twoCitiesRemoteURL)
    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
      throw URLError(.badServerResponse)
    }
    try? FileManager.default.removeItem(at: dest)
    try FileManager.default.moveItem(at: tmpURL, to: dest)
    return dest
  }

  func copyMarkdownReport() {
    UIPasteboard.general.string = markdownReport()
    benchmarkStatus = "Copied Markdown table to clipboard."
  }

  func markdownReport() -> String {
    let device = UIDevice.current.model
    let os = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    var lines: [String] = [
      "### Moonshine STT Benchmark (\(device), \(os))",
      "",
      "| Model | Params | Load (ms) | Avg Latency (ms) | Min–Max (ms) | Wall (s) | RTF | RAM Δ (MB) | Peak (MB) | Keyterms |",
      "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for r in benchmarkResults {
      lines.append(
        String(
          format: "| `%@` | %@ | %.0f | %.0f | %u–%u | %.2f | %.3f | %.1f | %.1f | %d |",
          r.model.modelName, r.model.paramsLabel, r.loadMs, r.avgLatencyMs,
          r.minLatencyMs, r.maxLatencyMs, r.wallSeconds, r.rtf,
          r.modelMemoryDeltaMB, r.memoryPeakMB, r.keytermCount
        )
      )
    }
    return lines.joined(separator: "\n")
  }
}

private final class ForegroundFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var active: Bool = true

  var isActive: Bool {
    lock.lock()
    defer { lock.unlock() }
    return active
  }

  func set(_ newValue: Bool) {
    lock.lock()
    active = newValue
    lock.unlock()
  }
}

private struct MicPumpTelemetry: Sendable {
  let level: Float?
  let rmsDB: Float?
  let gateOpen: Bool?
  let didOpenGate: Bool
}

private final class MicAudioPump: @unchecked Sendable {
  private let audioQueue = DispatchQueue(label: "com.ankit.neurotorq.stt.audio")
  private let lock = NSLock()
  private var pendingChunks: [(audio: [Float], sampleRate: Int32)] = []
  private var preRollChunks: [(audio: [Float], sampleRate: Int32)] = []
  private var preRollSampleCount: Int = 0
  private var activeStream: MoonshineVoice.Stream?
  private var openLineIDs: Set<UInt64> = []
  private var isMuted: Bool = false
  private var lastLevelReportTime: TimeInterval = 0

  private static let silenceFlushSamples = [Float](repeating: 0, count: 6400)

  private var gateEnabled: Bool = false
  private var gateThresholdRMS: Float = powf(10.0, -38.0 / 20.0)
  private var gateThresholdDB: Float = -38.0
  private var preRollMs: Int = 400
  private var holdoverSec: TimeInterval = 1.2
  private var gateOpen: Bool = true
  private var gateOpenedAt: TimeInterval = 0
  private var lastSpeechTime: TimeInterval = 0
  private var lastRMSDB: Float = -90
  private var deliveredChunks: Int = 0
  private var lastStreamError: String = ""

  var hasActiveStream: Bool {
    lock.lock()
    defer { lock.unlock() }
    return activeStream != nil
  }

  func setGateConfig(
    enabled: Bool,
    thresholdRMS: Float,
    thresholdDB: Float,
    preRollMs: Int,
    holdoverSec: TimeInterval
  ) {
    lock.lock()
    let wasEnabled = gateEnabled
    gateEnabled = enabled
    gateThresholdRMS = thresholdRMS
    gateThresholdDB = thresholdDB
    self.preRollMs = preRollMs
    self.holdoverSec = holdoverSec
    if !enabled {
      gateOpen = true
      preRollChunks.removeAll(keepingCapacity: true)
      preRollSampleCount = 0
    } else if !wasEnabled {
      gateOpen = false
      preRollChunks.removeAll(keepingCapacity: true)
      preRollSampleCount = 0
    }
    lock.unlock()
  }

  func noteLineStarted(_ id: UInt64) {
    lock.lock()
    openLineIDs.insert(id)
    lock.unlock()
  }

  func noteLineCompleted(_ id: UInt64) {
    lock.lock()
    openLineIDs.remove(id)
    lock.unlock()
  }

  func reset(stream: MoonshineVoice.Stream) {
    lock.lock()
    pendingChunks.removeAll(keepingCapacity: true)
    preRollChunks.removeAll(keepingCapacity: true)
    preRollSampleCount = 0
    openLineIDs.removeAll(keepingCapacity: true)
    activeStream = stream
    isMuted = false
    gateOpen = !gateEnabled
    gateOpenedAt = 0
    lastSpeechTime = 0
    lastLevelReportTime = 0
    lastRMSDB = -90
    deliveredChunks = 0
    lastStreamError = ""
    lock.unlock()
  }

  func diagnosticSnapshot() -> (gateOpen: Bool, lastRMSDB: Float, deliveredChunks: Int, lastStreamError: String) {
    lock.lock()
    defer { lock.unlock() }
    return (gateOpen, lastRMSDB, deliveredChunks, lastStreamError)
  }

  func setMuted(_ muted: Bool) {
    lock.lock()
    isMuted = muted
    if muted {
      pendingChunks.removeAll(keepingCapacity: true)
      preRollChunks.removeAll(keepingCapacity: true)
      preRollSampleCount = 0
      openLineIDs.removeAll(keepingCapacity: true)
      if gateEnabled {
        gateOpen = false
      }
    }
    lock.unlock()
  }

  func enqueue(_ samples: [Float], sampleRate: Int32) -> MicPumpTelemetry? {
    guard !samples.isEmpty else { return nil }
    let now = CFAbsoluteTimeGetCurrent()

    var rms: Float = 0
    samples.withUnsafeBufferPointer { buf in
      if let base = buf.baseAddress {
        vDSP_rmsqv(base, 1, &rms, vDSP_Length(buf.count))
      }
    }
    let rmsDB = 20.0 * log10f(max(rms, 1e-5))

    var shouldDrain = false
    var shouldFlushSilence = false
    var didOpenGate = false
    var gateOpenReport: Bool?

    lock.lock()
    lastRMSDB = rmsDB
    let muted = isMuted
    if !muted {
      if !gateEnabled {
        pendingChunks.append((samples, sampleRate))
        shouldDrain = true
        if !gateOpen {
          gateOpen = true
          gateOpenReport = true
        }
      } else {
        let isSpeech = rms >= gateThresholdRMS
        if isSpeech {
          lastSpeechTime = now
          if !gateOpen {
            gateOpen = true
            gateOpenedAt = now
            didOpenGate = true
            gateOpenReport = true
            if !preRollChunks.isEmpty {
              pendingChunks.append(contentsOf: preRollChunks)
              preRollChunks.removeAll(keepingCapacity: true)
              preRollSampleCount = 0
            }
          }
          pendingChunks.append((samples, sampleRate))
          shouldDrain = true
        } else if gateOpen {
          if now - lastSpeechTime < holdoverSec {
            pendingChunks.append((samples, sampleRate))
            shouldDrain = true
          } else {
            gateOpen = false
            gateOpenReport = false
            shouldFlushSilence = !openLineIDs.isEmpty
            appendToPreRollLocked(samples, sampleRate: sampleRate)
          }
        } else {
          appendToPreRollLocked(samples, sampleRate: sampleRate)
        }
      }
    }
    let shouldReportLevel = !muted && (now - lastLevelReportTime > 0.15)
    if shouldReportLevel {
      lastLevelReportTime = now
    }
    lock.unlock()

    if shouldDrain || shouldFlushSilence {
      let flush = shouldFlushSilence
      audioQueue.async { [weak self] in
        guard let self else { return }
        self.drainPendingAudio()
        if flush {
          self.flushTrailingSilenceToCloseVAD()
        }
      }
    }

    if shouldReportLevel || gateOpenReport != nil || didOpenGate {
      let level = min(1, rms * 10.0)
      return MicPumpTelemetry(
        level: shouldReportLevel ? level : nil,
        rmsDB: shouldReportLevel ? rmsDB : nil,
        gateOpen: gateOpenReport,
        didOpenGate: didOpenGate
      )
    }
    return nil
  }

  private func appendToPreRollLocked(_ samples: [Float], sampleRate: Int32) {
    let maxSamples = max(1, Int((Double(sampleRate) * Double(preRollMs)) / 1000.0))
    preRollChunks.append((samples, sampleRate))
    preRollSampleCount += samples.count
    while preRollSampleCount > maxSamples && !preRollChunks.isEmpty {
      let removed = preRollChunks.removeFirst()
      preRollSampleCount -= removed.audio.count
    }
  }

  func stopAndFlush() {
    audioQueue.sync {
      self.drainPendingAudio()
      self.lock.lock()
      let stream = self.activeStream
      self.activeStream = nil
      self.pendingChunks.removeAll(keepingCapacity: true)
      self.preRollChunks.removeAll(keepingCapacity: true)
      self.preRollSampleCount = 0
      self.openLineIDs.removeAll(keepingCapacity: true)
      self.isMuted = false
      self.gateOpen = !self.gateEnabled
      self.lock.unlock()
      try? stream?.stop()
    }
  }

  private func flushTrailingSilenceToCloseVAD() {
    lock.lock()
    let muted = isMuted
    let stream = activeStream
    let openCount = openLineIDs.count
    lock.unlock()

    guard !muted, openCount > 0, let stream else { return }
    try? stream.addAudio(Self.silenceFlushSamples, sampleRate: 16000)
    try? stream.addAudio(Self.silenceFlushSamples, sampleRate: 16000)
  }

  private func drainPendingAudio() {
    lock.lock()
    let muted = isMuted
    let stream = activeStream
    let batch = pendingChunks
    pendingChunks.removeAll(keepingCapacity: true)
    lock.unlock()

    guard !muted, !batch.isEmpty, let stream else { return }

    var runAudio: [Float] = []
    var runRate: Int32?
    for chunk in batch {
      if let rate = runRate, rate != chunk.sampleRate {
        do {
          try stream.addAudio(runAudio, sampleRate: rate)
          recordStreamSuccess()
        } catch {
          recordStreamError(error.localizedDescription)
        }
        runAudio.removeAll(keepingCapacity: true)
      }
      runAudio.append(contentsOf: chunk.audio)
      runRate = chunk.sampleRate
    }
    if let rate = runRate, !runAudio.isEmpty {
      do {
        try stream.addAudio(runAudio, sampleRate: rate)
        recordStreamSuccess()
      } catch {
        recordStreamError(error.localizedDescription)
      }
    }
  }

  private func recordStreamSuccess() {
    lock.lock()
    deliveredChunks += 1
    if !lastStreamError.isEmpty {
      lastStreamError = ""
    }
    lock.unlock()
  }

  private func recordStreamError(_ message: String) {
    lock.lock()
    lastStreamError = message
    lock.unlock()
  }
}

private struct SendableTranscriberBox: @unchecked Sendable {
  let value: Transcriber
}
