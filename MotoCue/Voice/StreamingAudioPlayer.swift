@preconcurrency import AVFoundation
import Foundation

/// Shared single-engine audio hub for both low-latency TTS playback (24 kHz output tap)
/// and live microphone capture (16 kHz converted input tap).
///
/// Supports both:
/// - Always-On Gated mode (`configureAudioSession = true`, continuous duplex `.playAndRecord`)
/// - ENT On-Demand mode (`configureAudioSession = false`, VoiceSessionCoordinator owns CallKit/Direct AVAudioSession)
final class StreamingAudioPlayer: @unchecked Sendable {
  static let shared = StreamingAudioPlayer()

  private let lock = NSRecursiveLock()
  private let audioWorkQueue = DispatchQueue(label: "com.ankit.motocue.audiohub")
  private var engine: AVAudioEngine?
  private var playerNode: AVAudioPlayerNode?
  private var currentFormat: AVAudioFormat?
  private var currentRate: Double = 24000
  private var pendingBuffers: Int = 0
  private var playbackGeneration: UInt64 = 0
  private var drainWaitID: UUID?
  private var drainWaitWorkItem: DispatchWorkItem?
  private var finishContinuation: CheckedContinuation<Bool, Never>?
  private var isMicCapturing: Bool = false
  private var hasInputTap: Bool = false
  private var lastConfigureAudioSession: Bool = true
  private var tapInputSampleRate: Double = 0
  private var tapInputChannels: AVAudioChannelCount = 0
  private var micCallback: (@Sendable ([Float], Int32) -> Void)?
  private var onMicNeedsRestart: (@Sendable (String) -> Void)?
  private var configObserver: NSObjectProtocol?
  private var sessionObservers: [NSObjectProtocol] = []
  private var micChunkCount: Int = 0
  private var lastMicChunkAt: CFAbsoluteTime = 0
  private var micConfigChanges: Int = 0
  private var micInterruptions: Int = 0
  private var micRouteChanges: Int = 0
  private var micRestartRequests: Int = 0
  private var lastMicRestartRequestAt: CFAbsoluteTime = 0
  private var lastMicEventNote: String = ""

  static func overrideToSpeakerIfInternalRoute(for session: AVAudioSession) {
    let hasExternalOutput = session.currentRoute.outputs.contains { port in
      port.portType == .bluetoothA2DP
        || port.portType == .bluetoothHFP
        || port.portType == .bluetoothLE
        || port.portType == .headphones
        || port.portType == .carAudio
        || port.portType == .airPlay
    }
    if !hasExternalOutput {
      try? session.overrideOutputAudioPort(.speaker)
    }
  }

  static func configurePlayAndRecordSession() {
    let session = AVAudioSession.sharedInstance()
    let desiredCategory: AVAudioSession.Category = .playAndRecord
    let desiredMode: AVAudioSession.Mode = .default
    let desiredOptions: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothHFP]
    do {
      let needsCategory =
        session.category != desiredCategory
        || session.mode != desiredMode
        || !session.categoryOptions.isSuperset(of: desiredOptions)
      if needsCategory {
        try session.setCategory(desiredCategory, mode: desiredMode, options: desiredOptions)
      }
      try session.setActive(true)
      overrideToSpeakerIfInternalRoute(for: session)
    } catch {
      print("StreamingAudioPlayer: AVAudioSession error: \(error.localizedDescription)")
    }
  }

  static func deactivateAudioSession() {
    try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
  }

  static func currentOutputRouteLabel() -> String {
    let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
    guard let first = outputs.first else { return "none" }
    return first.portName
  }

  func prepare(sampleRate: Double = 24000, configureAudioSession: Bool = true) {
    lock.lock()
    defer { lock.unlock() }
    if configureAudioSession && (engine == nil || !(engine?.isRunning ?? false)) {
      Self.configurePlayAndRecordSession()
    }
    ensureEngineLocked(sampleRate: sampleRate)
  }

  private var _lastPlaybackDebug: String = ""
  var lastPlaybackDebug: String {
    lock.lock()
    defer { lock.unlock() }
    return _lastPlaybackDebug
  }
  private var uttMaxPeak: Float = 0
  private var uttScheduled: Int = 0
  private var uttCompleted: Int = 0

  private struct TeardownParts {
    let observer: NSObjectProtocol?
    let playerNode: AVAudioPlayerNode?
    let engine: AVAudioEngine?
    let hadInputTap: Bool
  }

  func startMicCapture(
    targetSampleRate: Double = 16000,
    bufferSize: AVAudioFrameCount = 1024,
    configureAudioSession: Bool = true,
    onNeedsRestart: (@Sendable (String) -> Void)? = nil,
    onSamples: @escaping @Sendable ([Float], Int32) -> Void
  ) throws {
    if configureAudioSession {
      Self.configurePlayAndRecordSession()
    }

    lock.lock()
    let oldParts = detachEngineLocked()
    let oldCont = resetDrainStateLocked()
    lock.unlock()
    Self.finishTeardown(oldParts)
    oldCont?.resume(returning: false)

    lock.lock()
    let staleParts = detachEngineLocked()
    let staleCont = (staleParts.engine != nil || staleParts.observer != nil) ? resetDrainStateLocked() : nil
    if staleParts.engine != nil || staleParts.observer != nil {
      lock.unlock()
      Self.finishTeardown(staleParts)
      staleCont?.resume(returning: false)
      lock.lock()
    }

    let newEngine = AVAudioEngine()
    let newNode = AVAudioPlayerNode()
    newNode.volume = 1.0
    guard let playFormat = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: currentRate,
      channels: 1,
      interleaved: false
    ) else {
      lock.unlock()
      throw NSError(
        domain: "StreamingAudioPlayer",
        code: -1,
        userInfo: [NSLocalizedDescriptionKey: "Failed to create 24 kHz playback format."]
      )
    }
    newEngine.attach(newNode)
    newEngine.connect(newNode, to: newEngine.mainMixerNode, format: playFormat)
    newEngine.mainMixerNode.outputVolume = 1.0

    let inputNode = newEngine.inputNode
    let inputFormat = inputNode.outputFormat(forBus: 0)
    guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
      lock.unlock()
      throw NSError(
        domain: "StreamingAudioPlayer",
        code: -2,
        userInfo: [NSLocalizedDescriptionKey: "Invalid mic input format (\(inputFormat.sampleRate) Hz, \(inputFormat.channelCount) ch)."]
      )
    }

    guard let targetFormat = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: targetSampleRate,
      channels: 1,
      interleaved: false
    ) else {
      lock.unlock()
      throw NSError(
        domain: "StreamingAudioPlayer",
        code: -3,
        userInfo: [NSLocalizedDescriptionKey: "Failed to create 16 kHz target format."]
      )
    }

    let needsConversion =
      inputFormat.sampleRate != targetFormat.sampleRate
      || inputFormat.channelCount != targetFormat.channelCount
      || inputFormat.commonFormat != targetFormat.commonFormat
    let converter = needsConversion ? AVAudioConverter(from: inputFormat, to: targetFormat) : nil

    micCallback = onSamples
    onMicNeedsRestart = onNeedsRestart
    lastConfigureAudioSession = configureAudioSession
    tapInputSampleRate = inputFormat.sampleRate
    tapInputChannels = inputFormat.channelCount
    micChunkCount = 0
    lastMicChunkAt = CFAbsoluteTimeGetCurrent()
    isMicCapturing = true
    hasInputTap = true

    inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: inputFormat) { [weak self] buffer, _ in
      guard let self else { return }
      let samples: [Float]
      let rate: Int32

      if let converter {
        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(max(1.0, ceil(Double(buffer.frameLength) * ratio)))
        guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
          return
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, outStatus in
          if supplied {
            outStatus.pointee = .noDataNow
            return nil
          }
          supplied = true
          outStatus.pointee = .haveData
          return buffer
        }
        if status == .error || error != nil {
          return
        }
        guard let ch = converted.floatChannelData?[0], converted.frameLength > 0 else { return }
        samples = Array(UnsafeBufferPointer(start: ch, count: Int(converted.frameLength)))
        rate = Int32(targetFormat.sampleRate)
      } else {
        guard let ch = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        samples = Array(UnsafeBufferPointer(start: ch, count: Int(buffer.frameLength)))
        rate = Int32(inputFormat.sampleRate)
      }

      if !samples.isEmpty {
        self.dispatchMicSamples(samples, sampleRate: rate)
      }
    }

    let oldConfigObs = attachConfigObserverLocked(to: newEngine)
    attachSessionObserversLocked()
    if let oldConfigObs { NotificationCenter.default.removeObserver(oldConfigObs) }

    do {
      newEngine.prepare()
      try newEngine.start()
      newNode.play()
    } catch {
      let failedObserver = configObserver
      let failedSessionObservers = sessionObservers
      configObserver = nil
      sessionObservers.removeAll()
      isMicCapturing = false
      micCallback = nil
      onMicNeedsRestart = nil
      hasInputTap = false
      lastMicEventNote = "start_err: \(error.localizedDescription)"
      lock.unlock()
      for obs in failedSessionObservers { NotificationCenter.default.removeObserver(obs) }
      Self.finishTeardown(
        TeardownParts(
          observer: failedObserver,
          playerNode: newNode,
          engine: newEngine,
          hadInputTap: true
        )
      )
      throw error
    }

    self.engine = newEngine
    self.playerNode = newNode
    self.currentFormat = playFormat
    let running = newEngine.isRunning
    lock.unlock()
    print(String(
      format: "AUDIO_HUB: fresh duplex engine started (in=%.0f Hz/%uch -> %.0f Hz, play=%.0f Hz, run=%d)",
      inputFormat.sampleRate, inputFormat.channelCount, targetSampleRate, currentRate, running ? 1 : 0
    ))
  }

  func stopMicCapture() {
    lock.lock()
    isMicCapturing = false
    micCallback = nil
    onMicNeedsRestart = nil
    let oldSessionObservers = sessionObservers
    sessionObservers.removeAll()
    let parts = detachEngineLocked()
    let cont = resetDrainStateLocked()
    lock.unlock()
    for obs in oldSessionObservers { NotificationCenter.default.removeObserver(obs) }
    Self.finishTeardown(parts)
    cont?.resume(returning: false)
    print("AUDIO_HUB: mic capture stopped & engine reset")
  }

  /// Checks whether Always-On duplex capture stalled across lock/unlock or route transitions.
  /// Returns a restart reason when `engine` stopped, input format drifted, or callbacks stalled.
  func micHealthIssue(staleThresholdSec: TimeInterval? = nil) -> String? {
    lock.lock()
    defer { lock.unlock() }
    guard isMicCapturing, lastConfigureAudioSession else { return nil }
    guard let engine else { return "engine_nil" }
    if !engine.isRunning { return "engine_stopped" }
    let currentFormat = engine.inputNode.outputFormat(forBus: 0)
    if currentFormat.sampleRate <= 0 || currentFormat.channelCount == 0 {
      return "invalid_format"
    }
    if tapInputSampleRate > 0,
       (abs(currentFormat.sampleRate - tapInputSampleRate) > 1.0 || currentFormat.channelCount != tapInputChannels)
    {
      return "format_changed"
    }
    if let staleThresholdSec, lastMicChunkAt > 0 {
      let age = CFAbsoluteTimeGetCurrent() - lastMicChunkAt
      if age > staleThresholdSec {
        return String(format: "stalled_%.1fs", age)
      }
    }
    return nil
  }

  var micDebugSummary: String {
    lock.lock()
    defer { lock.unlock() }
    let run = engine?.isRunning == true ? 1 : 0
    let age = lastMicChunkAt > 0 ? max(0, CFAbsoluteTimeGetCurrent() - lastMicChunkAt) : -1
    let note = lastMicEventNote.isEmpty ? "" : " \(lastMicEventNote)"
    return String(
      format: "run=%d ch=%d age=%.1fs cfg=%d int=%d rt=%d rst=%d%@",
      run, micChunkCount, age, micConfigChanges, micInterruptions, micRouteChanges, micRestartRequests, note
    )
  }

  var pendingBufferCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return pendingBuffers
  }

  func startNewUtteranceStats() {
    lock.lock()
    uttMaxPeak = 0
    uttScheduled = 0
    uttCompleted = 0
    lock.unlock()
  }

  func enqueue(_ samples: [Float], sampleRate: Double) {
    guard !samples.isEmpty else { return }

    lock.lock()
    ensureEngineLocked(sampleRate: sampleRate)
    guard let format = currentFormat, let node = playerNode, let engine else {
      lock.unlock()
      print("AUDIO_HUB: enqueue dropped — engine/node missing")
      return
    }
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
      lock.unlock()
      return
    }
    buffer.frameLength = AVAudioFrameCount(samples.count)
    if let channel = buffer.floatChannelData?[0] {
      samples.withUnsafeBufferPointer { src in
        guard let base = src.baseAddress else { return }
        channel.update(from: base, count: samples.count)
      }
    }
    let wasIdle = pendingBuffers == 0
    if wasIdle && uttScheduled == uttCompleted {
      uttMaxPeak = 0
      uttScheduled = 0
      uttCompleted = 0
    }
    var chunkPeak: Float = 0
    var i = 0
    while i < samples.count {
      let v = abs(samples[i])
      if v > chunkPeak { chunkPeak = v }
      i += 4
    }
    if chunkPeak > uttMaxPeak { uttMaxPeak = chunkPeak }
    uttScheduled += 1
    pendingBuffers += 1
    if !engine.isRunning {
      do {
        engine.prepare()
        try engine.start()
      } catch {
        uttScheduled = max(0, uttScheduled - 1)
        pendingBuffers = max(0, pendingBuffers - 1)
        _lastPlaybackDebug = "start_err: \(error.localizedDescription)"
        lock.unlock()
        print("AUDIO_HUB: enqueue start failed: \(error.localizedDescription)")
        return
      }
    }
    node.volume = 1.0
    engine.mainMixerNode.outputVolume = 1.0
    if !node.isPlaying {
      node.play()
    }
    let gen = playbackGeneration
    node.scheduleBuffer(buffer) { [weak self] in
      self?.bufferCompleted(generation: gen)
    }
    let running = engine.isRunning
    let playing = node.isPlaying
    let queued = pendingBuffers
    let route = Self.currentOutputRouteLabel()
    let vol = AVAudioSession.sharedInstance().outputVolume
    let msg = String(
      format: "%@ vol=%.0f%% pk=%.2f bufs=%d/%d mic=%d run=%d play=%d",
      route, vol * 100, uttMaxPeak, uttCompleted, uttScheduled,
      isMicCapturing ? 1 : 0, running ? 1 : 0, playing ? 1 : 0
    )
    _lastPlaybackDebug = msg
    if wasIdle {
      print("AUDIO_HUB: first buf \(msg) (\(samples.count) smp @ \(Int(sampleRate)) Hz, q=\(queued))")
    }
    lock.unlock()
  }

  @discardableResult
  func waitUntilDrained(timeoutSeconds: Double = 15.0) async -> Bool {
    await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      lock.lock()
      if pendingBuffers <= 0 {
        lock.unlock()
        continuation.resume(returning: true)
        return
      }
      drainWaitWorkItem?.cancel()
      let previous = finishContinuation
      let waitID = UUID()
      drainWaitID = waitID
      finishContinuation = continuation
      let workItem = DispatchWorkItem { [weak self] in
        guard let self else { return }
        self.lock.lock()
        guard self.drainWaitID == waitID, let cont = self.finishContinuation else {
          self.lock.unlock()
          return
        }
        let stuck = self.pendingBuffers
        self.drainWaitID = nil
        self.drainWaitWorkItem = nil
        self.finishContinuation = nil
        self.pendingBuffers = 0
        self.playbackGeneration &+= 1
        self.lock.unlock()
        print("AUDIO_HUB: waitUntilDrained timed out after \(timeoutSeconds)s with \(stuck) buffer(s) pending")
        cont.resume(returning: false)
      }
      drainWaitWorkItem = workItem
      lock.unlock()
      previous?.resume(returning: false)

      DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds, execute: workItem)
    }
  }

  func stop() {
    lock.lock()
    let cont = resetDrainStateLocked()
    let node = playerNode
    lock.unlock()

    node?.stop()
    cont?.resume(returning: false)
  }

  func resetEngine() {
    lock.lock()
    isMicCapturing = false
    micCallback = nil
    onMicNeedsRestart = nil
    let oldSessionObservers = sessionObservers
    sessionObservers.removeAll()
    let parts = detachEngineLocked()
    let cont = resetDrainStateLocked()
    lock.unlock()
    for obs in oldSessionObservers { NotificationCenter.default.removeObserver(obs) }
    Self.finishTeardown(parts)
    cont?.resume(returning: false)
  }

  private func resetDrainStateLocked() -> CheckedContinuation<Bool, Never>? {
    drainWaitWorkItem?.cancel()
    drainWaitWorkItem = nil
    drainWaitID = nil
    pendingBuffers = 0
    playbackGeneration &+= 1
    let cont = finishContinuation
    finishContinuation = nil
    return cont
  }

  private func dispatchMicSamples(_ samples: [Float], sampleRate: Int32) {
    lock.lock()
    if isMicCapturing {
      micChunkCount += 1
      lastMicChunkAt = CFAbsoluteTimeGetCurrent()
    }
    let cb = isMicCapturing ? micCallback : nil
    lock.unlock()
    cb?(samples, sampleRate)
  }

  private func bufferCompleted(generation: UInt64) {
    lock.lock()
    guard generation == playbackGeneration else {
      lock.unlock()
      return
    }
    pendingBuffers = max(0, pendingBuffers - 1)
    uttCompleted += 1
    let done = pendingBuffers == 0
    let cont = done ? finishContinuation : nil
    if done {
      drainWaitWorkItem?.cancel()
      drainWaitWorkItem = nil
      drainWaitID = nil
      finishContinuation = nil
      let route = Self.currentOutputRouteLabel()
      let vol = AVAudioSession.sharedInstance().outputVolume
      _lastPlaybackDebug = String(
        format: "%@ vol=%.0f%% pk=%.2f bufs=%d/%d mic=%d done",
        route, vol * 100, uttMaxPeak, uttCompleted, uttScheduled,
        isMicCapturing ? 1 : 0
      )
    }
    lock.unlock()
    cont?.resume(returning: true)
  }

  private func ensureEngineLocked(sampleRate: Double) {
    guard let format = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: sampleRate,
      channels: 1,
      interleaved: false
    ) else {
      return
    }

    if let engine, let playerNode {
      if currentRate != sampleRate {
        playerNode.stop()
        engine.disconnectNodeOutput(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        currentFormat = format
        currentRate = sampleRate
      }
      if !engine.isRunning {
        engine.prepare()
        try? engine.start()
      }
      if !playerNode.isPlaying {
        playerNode.play()
      }
      return
    }

    let newEngine = AVAudioEngine()
    let newNode = AVAudioPlayerNode()
    newNode.volume = 1.0
    newEngine.attach(newNode)
    newEngine.connect(newNode, to: newEngine.mainMixerNode, format: format)
    newEngine.mainMixerNode.outputVolume = 1.0
    let oldObs = attachConfigObserverLocked(to: newEngine)
    if let oldObs { NotificationCenter.default.removeObserver(oldObs) }

    do {
      newEngine.prepare()
      try newEngine.start()
      newNode.play()
    } catch {
      print("StreamingAudioPlayer: failed to start engine: \(error.localizedDescription)")
    }
    self.engine = newEngine
    self.playerNode = newNode
    self.currentFormat = format
    self.currentRate = sampleRate
  }

  private func attachConfigObserverLocked(to targetEngine: AVAudioEngine) -> NSObjectProtocol? {
    let old = configObserver
    configObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: targetEngine,
      queue: nil
    ) { [weak self] _ in
      self?.audioWorkQueue.async {
        self?.handleConfigurationChange()
      }
    }
    return old
  }

  private func detachEngineLocked() -> TeardownParts {
    let parts = TeardownParts(
      observer: configObserver,
      playerNode: playerNode,
      engine: engine,
      hadInputTap: hasInputTap
    )
    configObserver = nil
    hasInputTap = false
    playerNode = nil
    engine = nil
    currentFormat = nil
    return parts
  }

  private static func finishTeardown(_ parts: TeardownParts) {
    if let observer = parts.observer {
      NotificationCenter.default.removeObserver(observer)
    }
    parts.playerNode?.stop()
    if let engine = parts.engine {
      if parts.hadInputTap {
        engine.inputNode.removeTap(onBus: 0)
      }
      engine.stop()
    }
  }

  private func attachSessionObserversLocked() {
    for old in sessionObservers { NotificationCenter.default.removeObserver(old) }
    sessionObservers.removeAll()
    guard lastConfigureAudioSession else { return }

    let center = NotificationCenter.default
    let session = AVAudioSession.sharedInstance()
    sessionObservers = [
      center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { [weak self] note in
        self?.audioWorkQueue.async {
          self?.handleSessionInterruption(note)
        }
      },
      center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: nil) { [weak self] _ in
        self?.audioWorkQueue.async {
          self?.handleRouteChange()
        }
      },
      center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: nil) { [weak self] _ in
        self?.audioWorkQueue.async {
          self?.handleMediaServicesReset()
        }
      },
    ]
  }

  private func requestMicRestartIfAllowed(reason: String) {
    lock.lock()
    guard isMicCapturing, lastConfigureAudioSession, let cb = onMicNeedsRestart else {
      lock.unlock()
      return
    }
    let now = CFAbsoluteTimeGetCurrent()
    guard now - lastMicRestartRequestAt >= 0.4 else {
      lock.unlock()
      return
    }
    lastMicRestartRequestAt = now
    micRestartRequests += 1
    lastMicEventNote = reason
    lock.unlock()
    print("AUDIO_HUB: requesting mic restart (\(reason))")
    cb(reason)
  }

  private func handleSessionInterruption(_ note: Notification) {
    guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: raw)
    else { return }

    lock.lock()
    guard AudioSessionRecoveryPolicy.shouldHandleSessionEvent(
      ownsSession: lastConfigureAudioSession,
      isCapturing: isMicCapturing
    ) else {
      lock.unlock()
      return
    }
    micInterruptions += 1
    lastMicEventNote = type == .began ? "int_began" : "int_ended"
    lock.unlock()

    if type == .ended {
      Self.configurePlayAndRecordSession()
      requestMicRestartIfAllowed(reason: "interruption_ended")
    }
  }

  private func handleRouteChange() {
    lock.lock()
    guard AudioSessionRecoveryPolicy.shouldHandleSessionEvent(
      ownsSession: lastConfigureAudioSession,
      isCapturing: isMicCapturing
    ) else {
      lock.unlock()
      return
    }
    micRouteChanges += 1
    let needsRestart: String?
    if let engine {
      let fmt = engine.inputNode.outputFormat(forBus: 0)
      if !engine.isRunning {
        needsRestart = "route_engine_stopped"
      } else if fmt.sampleRate > 0, tapInputSampleRate > 0,
                (abs(fmt.sampleRate - tapInputSampleRate) > 1.0 || fmt.channelCount != tapInputChannels)
      {
        needsRestart = "route_format_changed"
      } else {
        needsRestart = nil
      }
    } else {
      needsRestart = "route_engine_nil"
    }
    lock.unlock()

    if let needsRestart {
      Self.configurePlayAndRecordSession()
      requestMicRestartIfAllowed(reason: needsRestart)
    }
  }

  private func handleMediaServicesReset() {
    requestMicRestartIfAllowed(reason: "media_services_reset")
  }

  private func handleConfigurationChange() {
    lock.lock()
    guard let engine else {
      lock.unlock()
      return
    }
    let capturing = isMicCapturing
    let ownsSession = lastConfigureAudioSession
    micConfigChanges += 1
    let fmt = engine.inputNode.outputFormat(forBus: 0)
    let formatDrifted = capturing && tapInputSampleRate > 0 && (
      fmt.sampleRate <= 0
        || fmt.channelCount == 0
        || abs(fmt.sampleRate - tapInputSampleRate) > 1.0
        || fmt.channelCount != tapInputChannels
    )
    let stopped = !engine.isRunning
    lock.unlock()

    let action = AudioSessionRecoveryPolicy.configurationChangeAction(
      ownsSession: ownsSession,
      isCapturing: capturing,
      formatDrifted: formatDrifted,
      isStopped: stopped
    )

    switch action {
    case .ignore:
      return
    case .requestRestart(let reason, let configureSession):
      if configureSession {
        Self.configurePlayAndRecordSession()
      }
      requestMicRestartIfAllowed(reason: reason)
    case .restartEngine(let configureSession):
      if configureSession {
        Self.configurePlayAndRecordSession()
      }
      lock.lock()
      let stillEngine = self.engine
      let stillNode = self.playerNode
      let shouldStart = (stillEngine != nil && !(stillEngine?.isRunning ?? true))
      lock.unlock()

      if let stillEngine, shouldStart {
        do {
          stillEngine.prepare()
          try stillEngine.start()
          stillNode?.play()
          lock.lock()
          if self.engine === stillEngine {
            lastMicEventNote = "cfg_restarted"
          }
          lock.unlock()
          print("AUDIO_HUB: restarted engine after configuration change (mic=\(capturing))")
          return
        } catch {
          lock.lock()
          if self.engine === stillEngine {
            lastMicEventNote = "cfg_err"
          }
          lock.unlock()
          print("AUDIO_HUB: failed to restart after configuration change: \(error.localizedDescription)")
        }
      }
      if capturing {
        requestMicRestartIfAllowed(reason: "cfg_restart_failed")
      }
    }
  }
}
