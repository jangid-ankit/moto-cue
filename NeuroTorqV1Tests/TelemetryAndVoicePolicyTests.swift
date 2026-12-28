import Foundation
#if canImport(UIKit)
import UIKit
#endif
import XCTest
@testable import NeuroTorqV1

final class TelemetryAndVoicePolicyTests: XCTestCase {
  func testRingBufferWindowStatsAndLivePromptFormatting() {
    let buffer = TelemetryRingBuffer(capacity: 10)
    let baseMs: Int64 = 1_700_000_000_000
    buffer.push(TelemetrySample(
      timestampMs: baseMs,
      rpm: 4000, speedKmh: 60, mapKpa: 55, throttlePct: 24,
      stftB1Pct: 1.0, iatC: 30, oilTempC: 92, fuelRateLh: 2.0, kmpl: 30.0, ridingState: .constant))
    buffer.push(TelemetrySample(
      timestampMs: baseMs + 20_000,
      rpm: 5000, speedKmh: 80, mapKpa: 65, throttlePct: 40,
      stftB1Pct: 3.0, iatC: 31, oilTempC: 96, fuelRateLh: 2.5, kmpl: 32.0, ridingState: .acceleration))

    let stats = buffer.computeWindowStats(windowSeconds: 30, nowMs: baseMs + 25_000)
    XCTAssertEqual(stats.sampleCount, 2)
    XCTAssertEqual(stats.avgRpm, 4500)
    XCTAssertEqual(stats.maxRpm, 5000)
    XCTAssertEqual(stats.maxOilTempC, 96)
    XCTAssertEqual(stats.stateBreakdownPct[.constant], 50)
    XCTAssertEqual(stats.stateBreakdownPct[.acceleration], 50)

    let snap = LiveContextSnapshot(
      connected: true,
      riding: true,
      fuelModel: .ols,
      latest: buffer.getLatest(),
      remainingFuelL: 10.5,
      tankCapacityL: 15.0,
      estRangeKm: 240,
      rideDistanceKm: 12.4,
      rideFuelUsedL: 0.4,
      rideDurationSec: 900,
      rideAvgKmpl: 31.0,
      rideAvgRpm: 4500,
      milOn: false,
      dtcCount: 0,
      milDistanceKm: 0,
      sweepHz: 6.7)

    let livePrompt = BikePromptFormatter.formatLiveSnapshotForPrompt(snap)
    XCTAssertTrue(livePrompt.contains("5000 RPM"))
    XCTAssertTrue(livePrompt.contains("oil temp 96 C"))
    XCTAssertTrue(livePrompt.contains("estimated range 240 km"))
  }

  func testDeterministicIntentRouterAnswersAndDefersCorrectly() {
    let sample = TelemetrySample(
      timestampMs: 1_700_000_000_000,
      rpm: 4250, speedKmh: 68, mapKpa: 52, throttlePct: 22.5,
      stftB1Pct: 0, iatC: 30, oilTempC: 96, fuelRateLh: 1.9, kmpl: 35.8, ridingState: .constant)

    let connectedSnap = LiveContextSnapshot(
      connected: true, riding: false, fuelModel: .ols, latest: sample,
      remainingFuelL: 11.2, tankCapacityL: 15.0, estRangeKm: 260,
      rideDistanceKm: 0, rideFuelUsedL: 0, rideDurationSec: 0,
      rideAvgKmpl: nil, rideAvgRpm: nil, milOn: false, dtcCount: 0, milDistanceKm: 0, sweepHz: 6.6)

    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What’s my RPM?", snap: connectedSnap)?.text,
      "RPM is 4250.")
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "Hi, can you tell me what is my bikes RPM?", snap: connectedSnap)?.text,
      "RPM is 4250.")
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "Can you tell me my current R. P. N? please?", snap: connectedSnap)?.text,
      "RPM is 4250.")
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "Uh can you tell me about the the current speed of my bike", snap: connectedSnap)?.text,
      "Speed is 68 km/h.")
    XCTAssertNil(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What is my current engine oil temperature and RPM?", snap: connectedSnap))
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What is my current engine oil temperature?", snap: connectedSnap)?.text,
      "Engine oil temperature is 96°C.")
    XCTAssertNil(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "Why is my oil temperature rising compared to yesterday?", snap: connectedSnap))

    // Disconnected lab fallback defers to LLM so static Bike + Route prompt works when testing on desk.
    let offlineSnap = LiveContextSnapshot(
      connected: false, riding: false, fuelModel: .ols, latest: nil,
      remainingFuelL: 15.0, tankCapacityL: 15.0, estRangeKm: nil,
      rideDistanceKm: 0, rideFuelUsedL: 0, rideDurationSec: 0,
      rideAvgKmpl: nil, rideAvgRpm: nil, milOn: nil, dtcCount: nil, milDistanceKm: nil, sweepHz: 0)
    XCTAssertNil(
      DeterministicIntentRouter.tryDeterministicAnswer(
        query: "What is my RPM?",
        snap: offlineSnap,
        recentRides: [],
        deferToPromptWhenDisconnected: true))

    // Saved rides fast-path
    let pastRide = RideSummary(
      id: "ride_1", fileName: "ride_1.csv", filePath: "/tmp/ride_1.csv",
      startedAtMs: 1_700_000_000_000, endedAtMs: 1_700_003_060_000,
      rowCount: 100, errorCount: 0, estFuelUsedL: 1.68, distanceEstKm: 42.3,
      maxRpm: 8900, maxSpeedKmh: 92, maxOilTempC: 96, milOn: false, dtcCount: 0, milDistanceKm: 0)
    let rideSummaryAns = DeterministicIntentRouter.tryDeterministicAnswer(
      query: "Summarize my last ride.",
      snap: offlineSnap,
      recentRides: [pastRide],
      deferToPromptWhenDisconnected: true)
    XCTAssertEqual(rideSummaryAns?.intent, "past_rides_summary")
    XCTAssertTrue(rideSummaryAns?.text.contains("42.30 km") == true)
  }

  func testAudioModeResolutionAndAutoSwitchComputePolicy() {
    XCTAssertEqual(VoiceAudioMode.resolve(mode: .automatic, isAppActive: true), .directDocked)
    XCTAssertEqual(VoiceAudioMode.resolve(mode: .automatic, isAppActive: false), .callKitHFP)
    XCTAssertEqual(VoiceAudioMode.resolve(mode: .callKitHFP, isAppActive: true), .callKitHFP)
    XCTAssertEqual(VoiceAudioMode.resolve(mode: .directDocked, isAppActive: false), .directDocked)

    // Auto-Switch ON: Metal in foreground, CPU in background (both Ride armed and normal)
    XCTAssertEqual(
      RideVoicePolicy.effectiveGpuLayers(savedGpuLayers: 99, isRideArmed: true, autoSwitchOnBackground: true, isAppActive: true),
      99)
    XCTAssertEqual(
      RideVoicePolicy.effectiveGpuLayers(savedGpuLayers: 99, isRideArmed: true, autoSwitchOnBackground: true, isAppActive: false),
      0)

    // Auto-Switch OFF: Ride Voice enforces CPU-safe (0) so lock never hits Metal Error 6
    XCTAssertEqual(
      RideVoicePolicy.effectiveGpuLayers(savedGpuLayers: 99, isRideArmed: true, autoSwitchOnBackground: false, isAppActive: true),
      0)
    // Zero-GPU preference always stays 0
    XCTAssertEqual(
      RideVoicePolicy.effectiveGpuLayers(savedGpuLayers: 0, isRideArmed: true, autoSwitchOnBackground: true, isAppActive: true),
      0)

    // computeTag comes from actual generation metrics label, not post-TTS state
    XCTAssertEqual(
      LLMSession.normalizedComputeTag(from: "CPU (n_gpu=0, t=4)", fallback: "Metal GPU"),
      "CPU")
    XCTAssertEqual(
      LLMSession.normalizedComputeTag(from: "Metal GPU (ngl=99)", fallback: "CPU"),
      "Metal GPU")
    XCTAssertEqual(
      LLMSession.normalizedComputeTag(from: "Apple FM", fallback: "FM"),
      "FM")
  }

  func testHondaReconnectStateTransitionsWhileRideVoiceArmed() {
    let reconnectingSnap = HondaBTUSnapshot(
      canRequestMode: false, enabled: true, isConnected: false, isReady: false,
      state: "Disconnected · reconnecting", packet: "—", gesture: "—",
      allowTap: true, autoRequestPhoneMode: true, recent: [], count: 0, device: "HONDA BTU F7EB")
    let readySnap = HondaBTUSnapshot(
      canRequestMode: false, enabled: true, isConnected: true, isReady: true,
      state: "Ready", packet: "—", gesture: "—",
      allowTap: true, autoRequestPhoneMode: true, recent: [], count: 0, device: "HONDA BTU F7EB")
    let offSnap = HondaBTUSnapshot(
      canRequestMode: false, enabled: false, isConnected: false, isReady: false,
      state: "Off", packet: "—", gesture: "—",
      allowTap: true, autoRequestPhoneMode: false, recent: [], count: 0, device: "HONDA BTU F7EB")

    XCTAssertEqual(
      RideVoicePolicy.nextPhaseOnHondaTransition(
        currentPhase: .entReady,
        engineMode: .entOnDemand,
        hondaSnapshot: reconnectingSnap,
        bikeWasConnectedInSession: true),
      .waitingBikeReconnect)

    XCTAssertEqual(
      RideVoicePolicy.nextPhaseOnHondaTransition(
        currentPhase: .waitingBikeReconnect,
        engineMode: .entOnDemand,
        hondaSnapshot: readySnap,
        bikeWasConnectedInSession: true),
      .entReady)

    XCTAssertEqual(
      RideVoicePolicy.nextPhaseOnHondaTransition(
        currentPhase: .waitingBikeReconnect,
        engineMode: .alwaysOnGated,
        hondaSnapshot: readySnap,
        bikeWasConnectedInSession: true),
      .listeningGated)

    XCTAssertEqual(
      RideVoicePolicy.nextPhaseOnHondaTransition(
        currentPhase: .entReady,
        engineMode: .entOnDemand,
        hondaSnapshot: offSnap,
        bikeWasConnectedInSession: true),
      .off)
  }

  func testRideStorageRecoversOrphanRideFromCsvTail() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ride_storage_\(UUID().uuidString)", isDirectory: true)
    let ridesDir = tempDir.appendingPathComponent("rides", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    try FileManager.default.createDirectory(at: ridesDir, withIntermediateDirectories: true)

    let csvURL = ridesDir.appendingPathComponent("ride_orphan.csv")
    let csv = "\(OBD2RideLogger.csvHeader)\n1700000001000,,100,3000,40,,,,,,,,,,,,,,,,,\n1700000005000,4000,110,3500,50,,,,,,,,,,,,,,,,,\n"
    try csv.write(to: csvURL, atomically: true, encoding: .utf8)

    let storage = RideStorage(baseDirectoryURL: tempDir)
    let orphan = RideSummary(
      id: "ride_1", fileName: "ride_orphan.csv", filePath: "/old/container/ride_orphan.csv",
      startedAtMs: 1_700_000_000_000, endedAtMs: nil, rowCount: 0)
    await storage.upsertRideSummary(orphan)

    let recovered = await storage.loadAndRecoverRides()
    XCTAssertEqual(recovered.count, 1)
    XCTAssertEqual(recovered[0].endedAtMs, 1_700_000_005_000)
    XCTAssertEqual(recovered[0].rowCount, 2)
    XCTAssertEqual(recovered[0].filePath, csvURL.path)
  }

  func testThinkStreamFilterSuppressesReasoningAcrossSplitTokens() {
    var filter = ThinkStreamFilter()
    var streamed = ""
    for tok in ["<", "think", ">", "Internal reasoning...", "</", "think", ">", "Your bike ", "is fine."] {
      let res = filter.push(tok)
      streamed += res.delta
      XCTAssertFalse(res.shouldStop)
    }
    streamed += filter.finish()
    XCTAssertEqual(streamed, "Your bike is fine.")
    XCTAssertEqual(filter.visibleText, "Your bike is fine.")

    // Unclosed think block emits concise fallback instead of empty or reasoning
    var unclosed = ThinkStreamFilter()
    var streamedUnclosed = ""
    for tok in ["<think>", "Still reasoning without closing"] {
      streamedUnclosed += unclosed.push(tok).delta
    }
    XCTAssertEqual(streamedUnclosed, "")
    streamedUnclosed += unclosed.finish()
    XCTAssertFalse(streamedUnclosed.isEmpty)
    XCTAssertFalse(streamedUnclosed.contains("<think>"))

    // Normal '<' comparison passes cleanly
    var mathFilter = ThinkStreamFilter()
    var mathOut = ""
    for tok in ["Less ", "<", " 5 km"] {
      mathOut += mathFilter.push(tok).delta
    }
    mathOut += mathFilter.finish()
    XCTAssertEqual(mathOut, "Less < 5 km")
  }

  func testTripStatsAccumulatorAndReset() {
    var acc = TripStatsAccumulator()
    XCTAssertEqual(acc.display, .zero)

    // 10s sample gap (allowed boundary) + 1s sample
    acc.record(deltaMs: 1_000, distanceKm: 0.02, fuelUsedL: 0.001, rpm: 3000)
    XCTAssertNil(acc.display.avgSpeedKmh) // < 2s duration
    acc.record(deltaMs: 2_000, distanceKm: 0.04, fuelUsedL: 0.006, rpm: 4000)
    // Gap > 10s must be ignored
    acc.record(deltaMs: 15_000, distanceKm: 5.0, fuelUsedL: 0.5, rpm: 6000)

    let snap = acc.display
    XCTAssertEqual(snap.distanceKm, 0.06, accuracy: 0.0001)
    XCTAssertEqual(snap.fuelUsedL, 0.007, accuracy: 0.0001)
    XCTAssertEqual(snap.avgKmpl, 8.6)
    XCTAssertEqual(snap.avgSpeedKmh, 72)
    XCTAssertEqual(snap.avgRpm, 3500)

    acc.reset()
    XCTAssertEqual(acc.display, .zero)
  }

  func testConsoleClusterMathAndManeuverIcons() {
    XCTAssertEqual(ConsoleClusterMath.litRpmBars(for: nil), 0)
    XCTAssertEqual(ConsoleClusterMath.litRpmBars(for: 0), 0)
    XCTAssertEqual(ConsoleClusterMath.litRpmBars(for: 3250), 12)
    XCTAssertEqual(ConsoleClusterMath.litRpmBars(for: 7500), 24)

    XCTAssertEqual(ConsoleClusterMath.oilStatus(for: nil), "Oil")
    XCTAssertEqual(ConsoleClusterMath.oilStatus(for: 55), "Oil, cold")
    XCTAssertEqual(ConsoleClusterMath.oilStatus(for: 92), "Oil, ok")
    XCTAssertEqual(ConsoleClusterMath.oilStatus(for: 118), "Oil, hot")
    XCTAssertTrue(ConsoleClusterMath.isOilHot(116))
    XCTAssertFalse(ConsoleClusterMath.isOilHot(115))

    XCTAssertEqual(ConsoleClusterMath.fuelRiskLevel(estRangeKm: 80, remainingDistanceM: 100_000, isNavigating: false), .none)
    XCTAssertEqual(ConsoleClusterMath.fuelRiskLevel(estRangeKm: 80, remainingDistanceM: 100_000, isNavigating: true), .critical)
    XCTAssertEqual(ConsoleClusterMath.fuelRiskLevel(estRangeKm: 110, remainingDistanceM: 100_000, isNavigating: true), .warning)
    XCTAssertEqual(ConsoleClusterMath.fuelRiskLevel(estRangeKm: 150, remainingDistanceM: 100_000, isNavigating: true), .ok)

    let ecuSpeed = ConsoleClusterMath.resolveSpeed(
      ecuConnected: true, ecuSpeedKmh: 62.4, isNavigating: true, navSpeedKmh: 58.0, navSpeedSource: .gps)
    XCTAssertEqual(ecuSpeed, ConsoleSpeedReading(valueText: "62", sourceTag: "ECU"))
    let simSpeed = ConsoleClusterMath.resolveSpeed(
      ecuConnected: false, ecuSpeedKmh: nil, isNavigating: true, navSpeedKmh: 49.6, navSpeedSource: .simulated)
    XCTAssertEqual(simSpeed, ConsoleSpeedReading(valueText: "50", sourceTag: "SIM"))
    let emptySpeed = ConsoleClusterMath.resolveSpeed(
      ecuConnected: false, ecuSpeedKmh: nil, isNavigating: false, navSpeedKmh: 0, navSpeedSource: .none)
    XCTAssertEqual(emptySpeed, ConsoleSpeedReading(valueText: "--", sourceTag: nil))

    XCTAssertEqual(ConsoleClusterMath.formatDurationMinutes(208), "3h 28m")
    XCTAssertEqual(ConsoleClusterMath.formatDurationMinutes(28), "28m")
    XCTAssertEqual(ConsoleClusterMath.formatDistanceMeters(349.6), "350 m")
    XCTAssertEqual(ConsoleClusterMath.formatDistanceMeters(1250), "1.2 km")

    XCTAssertEqual(ConsoleNavManeuverIcon.symbolName(for: "Turn left"), "arrow.turn.up.left")
    XCTAssertEqual(ConsoleNavManeuverIcon.symbolName(for: "Turn right"), "arrow.turn.up.right")
    XCTAssertEqual(ConsoleNavManeuverIcon.symbolName(for: "Make a U-turn right"), "arrow.uturn.right")
    XCTAssertEqual(ConsoleNavManeuverIcon.symbolName(for: "Take roundabout left"), "arrow.triangle.2.circlepath")
    XCTAssertEqual(ConsoleNavManeuverIcon.symbolName(for: "Merge"), "arrow.triangle.merge")
    XCTAssertEqual(ConsoleNavManeuverIcon.symbolName(for: "Continue straight"), "arrow.up")
  }

  func testCriticalUISFSymbolsExistOnDeviceOS() {
    #if canImport(UIKit)
    let maneuverSamples = [
      "Turn left", "Turn right", "Make a U-turn left", "Make a U-turn right",
      "Take roundabout left", "Merge", "Take the fork right", "Slight left",
      "Sharp right", "Continue straight",
    ]
    let staticSymbols = [
      "play.circle.fill", "stop.circle.fill", "waveform.circle", "waveform.circle.fill",
      "waveform.path.ecg", "location.north.line", "antenna.radiowaves.left.and.right",
      "slider.horizontal.3", "gauge.with.dots.needle.67percent", "speedometer",
      "gearshape", "text.bubble", "ellipsis.circle", "record.circle.fill",
      "mic.fill", "mic.slash.fill", "mic.circle.fill", "pause.circle.fill",
      "mic.badge.plus", "xmark.circle.fill", "speaker.slash.fill", "speaker.wave.2.fill",
      "key.fill", "key.slash", "arrow.triangle.branch", "bolt.circle.fill",
      "lock.shield", "bolt.fill", "arrow.clockwise", "wrench.and.screwdriver",
      "square.and.arrow.up", "doc.on.doc", "trash", "magnifyingglass",
      "mappin.and.ellipse", "arrow.triangle.turn.up.right.diamond.fill",
    ]
    let allSymbols = Set(staticSymbols + maneuverSamples.map(ConsoleNavManeuverIcon.symbolName(for:)))
    let missing = allSymbols.filter { UIImage(systemName: $0) == nil }.sorted()
    XCTAssertTrue(missing.isEmpty, "Invalid SF Symbols on this iOS runtime: \(missing)")
    #endif
  }

  func testPhase2LiveLogRideIntentsAndFillerSuppression() {
    let sample = TelemetrySample(
      timestampMs: 1_700_000_000_000,
      rpm: 1533, speedKmh: 27, mapKpa: 45, throttlePct: 18,
      stftB1Pct: 0, iatC: 28, oilTempC: 75, fuelRateLh: 1.5, kmpl: 18.0, ridingState: .constant)

    let ridingSnap = LiveContextSnapshot(
      connected: true, riding: true, fuelModel: .ols, latest: sample,
      remainingFuelL: 12.0, tankCapacityL: 15.0, estRangeKm: 280,
      rideDistanceKm: 1.0, rideFuelUsedL: 0.15, rideDurationSec: 360,
      rideAvgKmpl: 6.5, rideAvgRpm: 1533, rideMaxSpeedKmh: 45, rideAvgSpeedKmh: 16,
      milOn: false, dtcCount: 0, milDistanceKm: 0, sweepHz: 6.0)

    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "Okay, how many kilometers have I covered in this ride?", snap: ridingSnap)?.text,
      "You've covered 1.00 km in this ride.")
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "My current what is my average speed in this range", snap: ridingSnap)?.text,
      "Your average speed for this ride is 16 km/h.")
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What was my max speed in this ride", snap: ridingSnap)?.text,
      "Your max speed for this ride is 45 km/h.")

    let promptText = BikePromptFormatter.formatLiveSnapshotForPrompt(ridingSnap)
    XCTAssertTrue(promptText.contains("avg speed 16 km/h"))
    XCTAssertTrue(promptText.contains("max speed 45 km/h"))

    // Standalone filler / accidental gate opens must be ignored
    for filler in ["Okay.", "Okay", "Okay, and", "Okay, and uh...", "Okay and can you uh", "Uh"] {
      XCTAssertTrue(DeterministicIntentRouter.isFillerOnlyUtterance(filler), "Expected filler: \(filler)")
    }
    for real in ["Yes", "No", "Hi", "What is my RPM?", "Okay, what is my current speed?", "ETA"] {
      XCTAssertFalse(DeterministicIntentRouter.isFillerOnlyUtterance(real), "Should not ignore: \(real)")
    }
  }

  func testAppAppearanceColorSchemeMapping() {
    XCTAssertNil(AppAppearance.system.colorScheme)
    XCTAssertEqual(AppAppearance.light.colorScheme, .light)
    XCTAssertEqual(AppAppearance.dark.colorScheme, .dark)
    XCTAssertFalse(AppTheme.make(for: .light).isDark)
    XCTAssertTrue(AppTheme.make(for: .dark).isDark)

    XCTAssertEqual(SystemPromptPreset.matching(LLMConfig.bikeNavigationSystemPrompt), .bikeRoute)
    XCTAssertEqual(SystemPromptPreset.matching(LLMConfig.defaultSystemPrompt), .telemetry)
    XCTAssertEqual(SystemPromptPreset.matching(SystemPromptPreset.generalAssistantPrompt), .general)
    XCTAssertEqual(SystemPromptPreset.matching("Custom prompt text"), .custom)
  }

  func testStackLoadPlanSelectiveReloadAndDrift() {
    // Only LFM3 loaded from Lab -> Load All skips LLM and loads only STT + TTS
    let llmAlreadyLoaded = StackLoadPlan.compute(
      forceReload: false,
      sttReady: false, sttLoadedModel: nil, sttSelectedModel: .smallStreaming,
      sttLoadedSingleThreadORT: false, sttSingleThreadORT: true,
      llmReady: true, llmLoadedBackend: .llamaLFM3Q4_0, llmSelectedBackend: .llamaLFM3Q4_0,
      llmActiveGpuLayers: 99, llmTargetGpuLayers: 99,
      llmLoadedCpuThreads: 4, llmCpuThreads: 4,
      ttsReady: false, ttsLoadedBackend: nil, ttsSelectedBackend: .phonon31mANE,
      ttsLoadedPhononMimiMode: nil, ttsPhononMimiMode: .fp16Fused
    )
    XCTAssertEqual(llmAlreadyLoaded, StackLoadPlan(stt: .load, llm: .skip, tts: .load))
    XCTAssertTrue(llmAlreadyLoaded.needsAnyAction)

    // Everything ready and matching -> no action needed (button reads Reload)
    let allReady = StackLoadPlan.compute(
      forceReload: false,
      sttReady: true, sttLoadedModel: .smallStreaming, sttSelectedModel: .smallStreaming,
      sttLoadedSingleThreadORT: true, sttSingleThreadORT: true,
      llmReady: true, llmLoadedBackend: .llamaLFM3Q4_0, llmSelectedBackend: .llamaLFM3Q4_0,
      llmActiveGpuLayers: 99, llmTargetGpuLayers: 99,
      llmLoadedCpuThreads: 4, llmCpuThreads: 4,
      ttsReady: true, ttsLoadedBackend: .phonon31mANE, ttsSelectedBackend: .phonon31mANE,
      ttsLoadedPhononMimiMode: .fp16Fused, ttsPhononMimiMode: .fp16Fused
    )
    XCTAssertEqual(allReady, StackLoadPlan(stt: .skip, llm: .skip, tts: .skip))
    XCTAssertFalse(allReady.needsAnyAction)

    // Only n_gpu differs -> hot-switch LLM without touching STT or TTS
    let gpuDrift = StackLoadPlan.compute(
      forceReload: false,
      sttReady: true, sttLoadedModel: .smallStreaming, sttSelectedModel: .smallStreaming,
      sttLoadedSingleThreadORT: true, sttSingleThreadORT: true,
      llmReady: true, llmLoadedBackend: .llamaLFM3Q4_0, llmSelectedBackend: .llamaLFM3Q4_0,
      llmActiveGpuLayers: 99, llmTargetGpuLayers: 0,
      llmLoadedCpuThreads: 4, llmCpuThreads: 4,
      ttsReady: true, ttsLoadedBackend: .phonon31mANE, ttsSelectedBackend: .phonon31mANE,
      ttsLoadedPhononMimiMode: .fp16Fused, ttsPhononMimiMode: .fp16Fused
    )
    XCTAssertEqual(gpuDrift, StackLoadPlan(stt: .skip, llm: .switchGpuLayers(0), tts: .skip))

    // Phonon mimi precision drift -> reload TTS only
    let mimiDrift = StackLoadPlan.compute(
      forceReload: false,
      sttReady: true, sttLoadedModel: .smallStreaming, sttSelectedModel: .smallStreaming,
      sttLoadedSingleThreadORT: true, sttSingleThreadORT: true,
      llmReady: true, llmLoadedBackend: .llamaLFM3Q4_0, llmSelectedBackend: .llamaLFM3Q4_0,
      llmActiveGpuLayers: 99, llmTargetGpuLayers: 99,
      llmLoadedCpuThreads: 4, llmCpuThreads: 4,
      ttsReady: true, ttsLoadedBackend: .phonon31mANE, ttsSelectedBackend: .phonon31mANE,
      ttsLoadedPhononMimiMode: .fp16Fused, ttsPhononMimiMode: .fp32
    )
    XCTAssertEqual(mimiDrift, StackLoadPlan(stt: .skip, llm: .skip, tts: .load))

    // cpuThreads drift -> reload LLM only; ORT drift -> reload STT only
    let threadAndOrtDrift = StackLoadPlan.compute(
      forceReload: false,
      sttReady: true, sttLoadedModel: .smallStreaming, sttSelectedModel: .smallStreaming,
      sttLoadedSingleThreadORT: true, sttSingleThreadORT: false,
      llmReady: true, llmLoadedBackend: .llamaLFM3Q4_0, llmSelectedBackend: .llamaLFM3Q4_0,
      llmActiveGpuLayers: 0, llmTargetGpuLayers: 0,
      llmLoadedCpuThreads: 4, llmCpuThreads: 6,
      ttsReady: true, ttsLoadedBackend: .phonon31mANE, ttsSelectedBackend: .phonon31mANE,
      ttsLoadedPhononMimiMode: .fp16Fused, ttsPhononMimiMode: .fp16Fused
    )
    XCTAssertEqual(threadAndOrtDrift, StackLoadPlan(stt: .load, llm: .load(0), tts: .skip))

    // forceReload -> reloads all 3
    let forced = StackLoadPlan.compute(
      forceReload: true,
      sttReady: true, sttLoadedModel: .smallStreaming, sttSelectedModel: .smallStreaming,
      sttLoadedSingleThreadORT: true, sttSingleThreadORT: true,
      llmReady: true, llmLoadedBackend: .llamaLFM3Q4_0, llmSelectedBackend: .llamaLFM3Q4_0,
      llmActiveGpuLayers: 99, llmTargetGpuLayers: 99,
      llmLoadedCpuThreads: 4, llmCpuThreads: 4,
      ttsReady: true, ttsLoadedBackend: .phonon31mANE, ttsSelectedBackend: .phonon31mANE,
      ttsLoadedPhononMimiMode: .fp16Fused, ttsPhononMimiMode: .fp16Fused
    )
    XCTAssertEqual(forced, StackLoadPlan(stt: .load, llm: .load(99), tts: .load))
  }

  func testBackgroundLLMActionAndUnlockMetalPromptPolicy() {
    // Idle background with Metal resident -> unload instead of reloading CPU
    XCTAssertEqual(
      RideVoicePolicy.backgroundLLMAction(
        hasOrLoadingGGUF: true, activeRuntimeGpuLayers: 99, savedGpuLayers: 99,
        isLoadingOrSwitching: false, isRideArmed: false, isMicRecording: false,
        autoSwitchOnBackground: true),
      .unloadIdle)

    // Idle background already on CPU (Zero-GPU user) -> do nothing
    XCTAssertEqual(
      RideVoicePolicy.backgroundLLMAction(
        hasOrLoadingGGUF: true, activeRuntimeGpuLayers: 0, savedGpuLayers: 0,
        isLoadingOrSwitching: false, isRideArmed: false, isMicRecording: false,
        autoSwitchOnBackground: true),
      .none)

    // Active ride or Mic Only with Metal resident -> switch to CPU
    XCTAssertEqual(
      RideVoicePolicy.backgroundLLMAction(
        hasOrLoadingGGUF: true, activeRuntimeGpuLayers: 99, savedGpuLayers: 99,
        isLoadingOrSwitching: false, isRideArmed: true, isMicRecording: false,
        autoSwitchOnBackground: true),
      .switchToCPU)
    XCTAssertEqual(
      RideVoicePolicy.backgroundLLMAction(
        hasOrLoadingGGUF: true, activeRuntimeGpuLayers: 99, savedGpuLayers: 99,
        isLoadingOrSwitching: false, isRideArmed: false, isMicRecording: true,
        autoSwitchOnBackground: true),
      .switchToCPU)

    // Mid-load while idle with Metal preference -> unloadIdle so Metal prewarm is skipped
    XCTAssertEqual(
      RideVoicePolicy.backgroundLLMAction(
        hasOrLoadingGGUF: true, activeRuntimeGpuLayers: 99, savedGpuLayers: 99,
        isLoadingOrSwitching: true, isRideArmed: false, isMicRecording: false,
        autoSwitchOnBackground: true),
      .unloadIdle)

    // Unlock prompt shown only when Auto-Switch ON, saved Metal, resident GGUF currently on CPU
    XCTAssertTrue(
      RideVoicePolicy.shouldOfferMetalSwitchOnUnlock(
        autoSwitchOnBackground: true, savedGpuLayers: 99, hasLoadedGGUF: true,
        activeRuntimeGpuLayers: 0, isLoadingOrSwitching: false, isGenerating: false))
    XCTAssertFalse(
      RideVoicePolicy.shouldOfferMetalSwitchOnUnlock(
        autoSwitchOnBackground: true, savedGpuLayers: 99, hasLoadedGGUF: false,
        activeRuntimeGpuLayers: 0, isLoadingOrSwitching: false, isGenerating: false))
    XCTAssertFalse(
      RideVoicePolicy.shouldOfferMetalSwitchOnUnlock(
        autoSwitchOnBackground: false, savedGpuLayers: 99, hasLoadedGGUF: true,
        activeRuntimeGpuLayers: 0, isLoadingOrSwitching: false, isGenerating: false))
    XCTAssertFalse(
      RideVoicePolicy.shouldOfferMetalSwitchOnUnlock(
        autoSwitchOnBackground: true, savedGpuLayers: 0, hasLoadedGGUF: true,
        activeRuntimeGpuLayers: 0, isLoadingOrSwitching: false, isGenerating: false))
    XCTAssertFalse(
      RideVoicePolicy.shouldOfferMetalSwitchOnUnlock(
        autoSwitchOnBackground: true, savedGpuLayers: 99, hasLoadedGGUF: true,
        activeRuntimeGpuLayers: 99, isLoadingOrSwitching: false, isGenerating: false))

    // Idle Metal MUST unload on background even when Auto-Switch is off (Error 6 safety).
    XCTAssertEqual(
      RideVoicePolicy.backgroundLLMAction(
        hasOrLoadingGGUF: true, activeRuntimeGpuLayers: 99, savedGpuLayers: 99,
        isLoadingOrSwitching: false, isRideArmed: false, isMicRecording: false,
        autoSwitchOnBackground: false),
      .unloadIdle)
  }

  func testAuditRegressionsIntentRouterAndOrphanRideScan() async throws {
    let sample = TelemetrySample(
      timestampMs: 1_700_000_000_000,
      rpm: 4000, speedKmh: 60, mapKpa: 50, throttlePct: 20,
      stftB1Pct: 0, iatC: 30, oilTempC: 90, fuelRateLh: 2.0, kmpl: 30.0, ridingState: .constant)
    let snap = LiveContextSnapshot(
      connected: true, riding: true, fuelModel: .ols, latest: sample,
      remainingFuelL: 10.0, tankCapacityL: 15.0, estRangeKm: 250,
      rideDistanceKm: 5.0, rideFuelUsedL: 0.2, rideDurationSec: 300,
      rideAvgKmpl: 25.0, rideAvgRpm: 4000, rideMaxSpeedKmh: 75, rideAvgSpeedKmh: 60,
      milOn: false, dtcCount: 0, milDistanceKm: 0, sweepHz: 5.0)
    let navSnap = NavigationSnapshot(
      active: true, dest: "Lonavala", etaMin: 45, remKm: 32.0,
      nextStep: "Turn left", nextDistM: 400, jamAheadKm: 0.5, onFlyover: false, altSaveMin: 0)

    // POI / ride-stat / jam questions must not be hijacked by nav_distance_left or nav_eta.
    XCTAssertNil(DeterministicIntentRouter.tryNavigationIntent(query: "How far is the nearest petrol pump?", navSnapshot: navSnap))
    XCTAssertNil(DeterministicIntentRouter.tryNavigationIntent(query: "How long to the nearest bathroom?", navSnapshot: navSnap))
    XCTAssertNil(DeterministicIntentRouter.tryNavigationIntent(query: "How far have I ridden?", navSnapshot: navSnap))
    XCTAssertNil(DeterministicIntentRouter.tryNavigationIntent(query: "How long is the traffic jam ahead?", navSnapshot: navSnap))
    // Negated commands & "stop navigation" must not mute or invert avoid flags.
    XCTAssertNil(DeterministicIntentRouter.tryNavigationIntent(query: "Stop navigation", navSnapshot: navSnap))
    XCTAssertNil(DeterministicIntentRouter.tryNavigationIntent(query: "Don't avoid tolls", navSnapshot: navSnap))
    XCTAssertNil(DeterministicIntentRouter.tryNavigationIntent(query: "Don't mute nav", navSnapshot: navSnap))
    XCTAssertEqual(DeterministicIntentRouter.tryNavigationIntent(query: "Stop nav alerts", navSnapshot: navSnap)?.command, .mute)
    // Utility time handles apostrophe.
    XCTAssertEqual(DeterministicIntentRouter.tryUtilityAnswer(query: "What's the time?")?.intent, "current_time")
    // "Show me the map" must not return manifold pressure; spelled-out windows bypass instant RPM.
    XCTAssertNil(DeterministicIntentRouter.tryDeterministicAnswer(query: "Show me the map", snap: snap))
    XCTAssertNil(DeterministicIntentRouter.tryDeterministicAnswer(query: "What was my RPM in the last two minutes?", snap: snap))
    XCTAssertNil(DeterministicIntentRouter.tryDeterministicAnswer(query: "Average speed in my last 3 rides", snap: snap))
    XCTAssertNil(DeterministicIntentRouter.tryNavigationIntent(query: "Repeat my RPM", navSnapshot: navSnap))
    XCTAssertEqual(DeterministicIntentRouter.tryDeterministicAnswer(query: "Repeat my RPM", snap: snap)?.intent, "rpm")
    // POI false-positive guards & plural nav query check.
    XCTAssertNil(DeterministicIntentRouter.parsePOISearchIntent("Check my oil pump"))
    XCTAssertNil(DeterministicIntentRouter.parsePOISearchIntent("I had bad food"))
    XCTAssertTrue(DeterministicIntentRouter.isNavigationQuery("Which malls are ahead?"))

    // RideStorage scans unregistered orphan CSVs and backs up corrupt JSON without wiping.
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ride_audit_\(UUID().uuidString)", isDirectory: true)
    let ridesDir = tempDir.appendingPathComponent("rides", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    try FileManager.default.createDirectory(at: ridesDir, withIntermediateDirectories: true)
    let csvURL = ridesDir.appendingPathComponent("ride_20261228_120000.csv")
    let csv = "\(OBD2RideLogger.csvHeader)\n1700000001000,,100,3000,40,,,,,,,,,,,,,,,,,\n"
    try csv.write(to: csvURL, atomically: true, encoding: .utf8)
    let storage = RideStorage(baseDirectoryURL: tempDir)
    let discovered = await storage.loadAndRecoverRides()
    XCTAssertEqual(discovered.count, 1)
    XCTAssertEqual(discovered[0].rowCount, 1)
    XCTAssertEqual(discovered[0].fileName, "ride_20261228_120000.csv")
  }

  func testOutboundRideTranscriptRegressions() {
    let idlingSample = TelemetrySample(
      timestampMs: 1_700_000_000_000,
      rpm: 1291, speedKmh: 0, mapKpa: 48, throttlePct: 9.8,
      stftB1Pct: 0, iatC: 28, oilTempC: 62, fuelRateLh: 0.65, kmpl: nil, ridingState: .stopped)
    let ridingSnap = LiveContextSnapshot(
      connected: true, riding: true, fuelModel: .ols, latest: idlingSample,
      remainingFuelL: 14.5, tankCapacityL: 15.0, estRangeKm: 212,
      rideDistanceKm: 5.19, rideFuelUsedL: 0.26, rideDurationSec: 840,
      rideAvgKmpl: 19.9, rideAvgRpm: 1685, rideMaxSpeedKmh: 64, rideAvgSpeedKmh: 21,
      milOn: false, dtcCount: 0, milDistanceKm: 0, sweepHz: 6.2)

    // Turn #10: "how much distance have I covered?" hits ride_distance AND is a bike query.
    XCTAssertTrue(DeterministicIntentRouter.isBikeTelemetryQuery("Hi, how much distance have I covered?"))
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "Hi, how much distance have I covered?", snap: ridingSnap)?.text,
      "You've covered 5.19 km in this ride.")
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "How far have I ridden so far?", snap: ridingSnap)?.intent,
      "ride_distance")

    // Turn #20: Oil temperature trend/rate question must NOT be hijacked by instant oil_temp.
    XCTAssertNil(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "Is my engine oil temperature growing fast?", snap: ridingSnap))
    XCTAssertNil(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "Is my oil temp rising?", snap: ridingSnap))
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What is my engine oil temperature?", snap: ridingSnap)?.text,
      "Engine oil temperature is 62°C.")

    // Turn #30: Shortened ride_summary (< 16 words) clarifies safe range.
    let summary = DeterministicIntentRouter.tryDeterministicAnswer(query: "Summarize my current ride.", snap: ridingSnap)
    XCTAssertEqual(summary?.intent, "ride_summary")
    XCTAssertEqual(summary?.text, "5.2 km, 14 min, 19.9 km/L, oil 62°C, safe range ~212 km.")
    let fuelAns = DeterministicIntentRouter.tryDeterministicAnswer(query: "What is my range?", snap: ridingSnap)
    XCTAssertEqual(fuelAns?.intent, "fuel")
    XCTAssertTrue(fuelAns?.text.contains("reserve excluded") == true)

    // Turn #3: Idling engine reports "engine idling" instead of "state stopped".
    let promptBlock = BikePromptFormatter.formatLiveSnapshotForPrompt(ridingSnap)
    XCTAssertTrue(promptBlock.contains("engine idling"))
    XCTAssertFalse(promptBlock.contains("state stopped"))
  }
}
