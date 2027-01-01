import CallKit
import Foundation
#if canImport(UIKit)
import UIKit
#endif
import XCTest
@testable import MotoCue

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
      "Engine oil temperature is 96°C, optimal.")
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
      LLMComputeTag.normalized(from: "CPU (n_gpu=0, t=4)", fallback: "Metal GPU"),
      "CPU")
    XCTAssertEqual(
      LLMComputeTag.normalized(from: "Metal GPU (ngl=99)", fallback: "CPU"),
      "Metal GPU")
    XCTAssertEqual(
      LLMComputeTag.normalized(from: "Apple FM", fallback: "FM"),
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

    // Enabled-but-absent bike (off-bike / desk testing) must never trap Ride Voice in Wait Bike.
    let enabledScanningSnap = HondaBTUSnapshot(
      canRequestMode: false, enabled: true, isConnected: false, isReady: false,
      state: "Scanning…", packet: "—", gesture: "—",
      allowTap: true, autoRequestPhoneMode: true, recent: [], count: 0, device: "HONDA BTU F7EB")
    XCTAssertFalse(RideVoicePolicy.shouldTrackBikeConnection(hondaSnapshot: enabledScanningSnap))
    XCTAssertTrue(RideVoicePolicy.shouldTrackBikeConnection(hondaSnapshot: readySnap))
    XCTAssertEqual(
      RideVoicePolicy.nextPhaseOnHondaTransition(
        currentPhase: .entReady,
        engineMode: .entOnDemand,
        hondaSnapshot: enabledScanningSnap,
        bikeWasConnectedInSession: false),
      .entReady)
    XCTAssertEqual(
      RideVoicePolicy.nextPhaseOnHondaTransition(
        currentPhase: .entReady,
        engineMode: .entOnDemand,
        hondaSnapshot: reconnectingSnap,
        bikeWasConnectedInSession: false),
      .entReady)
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
    XCTAssertEqual(ConsoleClusterMath.oilStatus(for: 72), "Oil, warm")
    XCTAssertEqual(ConsoleClusterMath.oilStatus(for: 92), "Oil, ok")
    XCTAssertEqual(ConsoleClusterMath.oilStatus(for: 115), "Oil, hot")
    XCTAssertEqual(ConsoleClusterMath.oilStatus(for: 122), "Oil, hot")
    XCTAssertTrue(ConsoleClusterMath.isOilHot(110))
    XCTAssertTrue(ConsoleClusterMath.isOilHot(115))
    XCTAssertFalse(ConsoleClusterMath.isOilHot(109))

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
      "Engine oil temperature is 62°C, cold.")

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

  func testRideLogRedactorAndErrorRateLimiter() {
    let raw = "GET https://routes.googleapis.com/v2?key=AIzaFakeSecret123&foo=bar failed with Bearer eyJhbGciOiJIUzI1NiJ9.abc X-Goog-Api-Key: AIzaHeaderSecret key=another_secret"
    let redacted = RideLogRedactor.redact(raw)
    XCTAssertFalse(redacted.contains("AIzaFakeSecret123"))
    XCTAssertFalse(redacted.contains("eyJhbGciOiJIUzI1NiJ9"))
    XCTAssertFalse(redacted.contains("AIzaHeaderSecret"))
    XCTAssertFalse(redacted.contains("another_secret"))
    XCTAssertTrue(redacted.contains("https://routes.googleapis.com/v2?[REDACTED]"))
    XCTAssertTrue(redacted.contains("Bearer [REDACTED]"))
    XCTAssertTrue(redacted.contains("X-Goog-Api-Key: [REDACTED]"))

    var limiter = RideErrorRateLimiter(maxPerWindow: 3, windowMs: 60_000)
    XCTAssertTrue(limiter.evaluate(subsystem: "obd2", nowMs: 1_000).emit)
    XCTAssertTrue(limiter.evaluate(subsystem: "obd2", nowMs: 2_000).emit)
    XCTAssertTrue(limiter.evaluate(subsystem: "obd2", nowMs: 3_000).emit)
    XCTAssertFalse(limiter.evaluate(subsystem: "obd2", nowMs: 4_000).emit)
    XCTAssertFalse(limiter.evaluate(subsystem: "obd2", nowMs: 5_000).emit)

    let rollover = limiter.evaluate(subsystem: "obd2", nowMs: 62_000)
    XCTAssertTrue(rollover.emit)
    XCTAssertEqual(rollover.flushedSuppressed, 2)
  }

  func testRideSessionLoggerWriteThroughCsvBoundReconnectAndCap() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ride_jsonl_\(UUID().uuidString)", isDirectory: true)
    let ridesDir = tempDir.appendingPathComponent("rides", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    var fakeNow: Int64 = 1_700_000_000_000
    var fakeMono: Int64 = 10_000
    var fakeBattery = RideBatteryReading(batteryPct: 84, batteryState: "unplugged", lowPowerMode: false)

    #if canImport(UIKit)
    let priorBattery = await MainActor.run { UIDevice.current.isBatteryMonitoringEnabled }
    #endif
    let logger = RideSessionLogger(
      ridesDirectoryURL: ridesDir,
      nowMs: { fakeNow },
      uptimeMs: { fakeMono },
      batteryProvider: { fakeBattery },
      maxFileBytes: 100_000,
      healthIntervalSec: 3600,
      installObservers: false
    )

    let summariesBox = await MainActor.run { () -> [RideSummary] in [] }
    _ = summariesBox
    let lastSummary = await MainActor.run { () -> RideSummary? in nil }
    _ = lastSummary

    var latestSummary: RideSummary?
    logger.onSummaryUpdate = { summary in
      latestSummary = summary
    }

    await MainActor.run {
      logger.beginTrigger(.navigation)
    }
    let rideID = logger.activeRideID!
    let stem = logger.activeFileStem!

    // Simulate screen-lock gap advancing monotonic clock independently of wall clock.
    fakeNow += 5_000
    fakeMono += 120_000
    #if canImport(UIKit)
    fakeBattery = RideBatteryReading.from(level: -1.0, state: .unknown, lowPowerMode: true)
    #else
    fakeBattery = RideBatteryReading(batteryPct: nil, batteryState: "unknown", lowPowerMode: true)
    #endif
    await MainActor.run {
      logger.recordDeviceHealth(reason: "interval")
    }

    // Bind first OBD2 CSV and a reconnect _2.csv segment without overwriting.
    let obdLogger = OBD2RideLogger(ridesDirectoryURL: ridesDir)
    let firstCsv = await withCheckedContinuation { cont in
      obdLogger.startRide(
        startedAtMs: fakeNow,
        rideIdOverride: rideID,
        fileStemOverride: stem
      ) { cont.resume(returning: $0) }
    }
    XCTAssertEqual(firstCsv?.id, rideID)
    XCTAssertEqual(firstCsv?.fileName, "\(stem).csv")
    logger.bindCSV(fileName: firstCsv!.fileName)
    await withCheckedContinuation { cont in
      obdLogger.stopRide(endedAtMs: fakeNow + 1_000) { _ in cont.resume() }
    }

    let secondCsv = await withCheckedContinuation { cont in
      obdLogger.startRide(
        startedAtMs: fakeNow + 2_000,
        rideIdOverride: rideID,
        fileStemOverride: stem
      ) { cont.resume(returning: $0) }
    }
    XCTAssertEqual(secondCsv?.id, rideID)
    XCTAssertEqual(secondCsv?.fileName, "\(stem)_2.csv")
    logger.bindCSV(fileName: secondCsv!.fileName)
    await withCheckedContinuation { cont in
      obdLogger.stopRide(endedAtMs: fakeNow + 3_000) { _ in cont.resume() }
    }

    logger.recordComputeSwitch(RideComputeSwitchPayload(
      summary: "CPU (0) · Device locked",
      reason: "Device locked",
      fromGpuLayers: 99,
      toGpuLayers: 0,
      action: "switch",
      appState: "background",
      loadMs: 320
    ))
    logger.recordError(subsystem: "nav_routes", code: "403", message: "https://routes.googleapis.com/v2?key=SECRET123", recoverable: true)
    logger.recordVoiceTurn(RideVoiceTurnPayload(
      query: "What is my oil temp?",
      reply: "Engine oil temperature is 62°C.",
      route: "Fast-Path (oil_temp)",
      usedFastPath: true,
      cancelled: false,
      sttMs: 140,
      llmTtftMs: 0,
      llmFirstSentMs: 0,
      llmTotalMs: 0.4,
      ttsTtfaMs: 310,
      ttsAudioSec: 1.8,
      tokPerSec: 0,
      memFootprintMB: 210.5,
      thermalState: "Nominal",
      telemetrySnapshot: RideTelemetrySnapshotPayload(
        rpm: 3100, speedKmh: 45, mapKpa: 52, oilTempC: 62, iatC: 29,
        estFuelLh: 1.05, estKmpl: 42.9, fuelRemainingL: 13.8, obdConnected: true
      ),
      navSnapshot: RideNavSnapshotPayload(
        active: true, dest: "Work", etaMin: 18, remKm: 9.2,
        nextDistM: 400, jamAheadKm: 0, onFlyover: false
      )
    ))

    await MainActor.run {
      logger.endTrigger(.navigation, reason: "nav_stopped")
    }
    await withCheckedContinuation { cont in
      logger.flushNow(sync: true) { cont.resume() }
    }

    #if canImport(UIKit)
    // Battery monitoring state is restored to prior value on close.
    let restoredBattery = await MainActor.run { UIDevice.current.isBatteryMonitoringEnabled }
    XCTAssertEqual(restoredBattery, priorBattery)
    #endif

    // Verify JSONL write-through contents, monotonic ordering, redaction, and CSV bindings.
    let logURL = ridesDir.appendingPathComponent("\(stem).jsonl")
    let raw = try String(contentsOf: logURL, encoding: .utf8)
    let lines = raw.split(whereSeparator: \.isNewline).map(String.init)
    let decoder = JSONDecoder()
    let records = try lines.map { try decoder.decode(RideLogRecord.self, from: Data($0.utf8)) }

    XCTAssertTrue(records.allSatisfy { $0.rideID == rideID })
    XCTAssertEqual(records.map(\.seq), Array(1...records.count))
    XCTAssertEqual(records.first?.type, .sessionStart)
    XCTAssertNil(records.first?.sessionStart?.csvFile)
    XCTAssertNotNil(records.first?.sessionStart?.buildNumber)
    #if os(iOS)
    XCTAssertEqual(records.first?.sessionStart?.appVersion, "0.9.0")
    XCTAssertTrue(records.first?.sessionStart?.appBuild.hasPrefix("0.9.0 (") == true)
    #else
    XCTAssertFalse(records.first?.sessionStart?.appVersion?.isEmpty ?? true)
    XCTAssertFalse(records.first?.sessionStart?.appBuild.isEmpty ?? true)
    #endif
    let fullBuild = RideAppBuildInfo.from(infoDictionary: [
      "CFBundleShortVersionString": "0.9.0",
      "CFBundleVersion": "30",
      "GitCommitSHA": "f9f4cbd-dirty",
    ])
    XCTAssertEqual(fullBuild.label, "0.9.0 (30, f9f4cbd-dirty)")
    let unresolvedSHA = RideAppBuildInfo.from(infoDictionary: [
      "CFBundleShortVersionString": "0.9.0",
      "CFBundleVersion": "1",
      "GitCommitSHA": "$(GIT_COMMIT_SHA)",
    ])
    XCTAssertNil(unresolvedSHA.gitSHA)
    XCTAssertEqual(unresolvedSHA.label, "0.9.0 (1)")
    XCTAssertEqual(records.last?.type, .sessionEnd)
    XCTAssertTrue(records.contains { $0.type == .csvBound && $0.csvBound?.csvFile == "\(stem).csv" && $0.csvBound?.segmentIndex == 1 })
    XCTAssertTrue(records.contains { $0.type == .csvBound && $0.csvBound?.csvFile == "\(stem)_2.csv" && $0.csvBound?.segmentIndex == 2 })
    XCTAssertTrue(records.contains { $0.type == .deviceHealth && $0.deviceHealth?.batteryPct == 84 })
    XCTAssertTrue(records.contains { $0.type == .deviceHealth && $0.deviceHealth?.batteryPct == nil && $0.deviceHealth?.lowPowerMode == true })
    XCTAssertTrue(records.contains { $0.type == .deviceHealth && $0.monoMs == 120_000 })
    XCTAssertTrue(records.contains { $0.type == .voiceTurn && $0.voiceTurn?.telemetrySnapshot?.oilTempC == 62 })
    XCTAssertFalse(raw.contains("SECRET123"))

    // Verify RideStorage recovers CSV-less orphan JSONL and deletes ride + all CSV segments.
    let storage = RideStorage(baseDirectoryURL: tempDir)
    if let s = latestSummary {
      await storage.upsertRideSummary(s)
    }
    let loaded = await storage.loadAndRecoverRides()
    XCTAssertEqual(loaded.count, 1)
    XCTAssertEqual(loaded[0].allCsvFileNames, ["\(stem).csv", "\(stem)_2.csv"])
    XCTAssertEqual(loaded[0].eventLogFileName, "\(stem).jsonl")

    let remaining = await storage.deleteRide(loaded[0])
    XCTAssertEqual(remaining?.isEmpty, true)
    XCTAssertFalse(FileManager.default.fileExists(atPath: logURL.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: ridesDir.appendingPathComponent("\(stem).csv").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: ridesDir.appendingPathComponent("\(stem)_2.csv").path))

    // Verify maxFileBytes emits one log_capped marker and stops growing.
    let capLogger = RideSessionLogger(
      ridesDirectoryURL: ridesDir,
      nowMs: { fakeNow },
      uptimeMs: { fakeMono },
      batteryProvider: { fakeBattery },
      maxFileBytes: 400,
      healthIntervalSec: 3600,
      installObservers: false
    )
    await MainActor.run { capLogger.beginTrigger(.rideVoice) }
    for i in 0..<20 {
      capLogger.recordHondaEvent(state: "Ready", entAction: "tap_\(i)")
    }
    await MainActor.run { capLogger.endTrigger(.rideVoice, reason: "cap_test") }
    await withCheckedContinuation { cont in capLogger.flushNow(sync: true) { cont.resume() } }
    let capFiles = try FileManager.default.contentsOfDirectory(at: ridesDir, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "jsonl" }
    XCTAssertEqual(capFiles.count, 1)
    let capLines = try String(contentsOf: capFiles[0], encoding: .utf8)
      .split(whereSeparator: \.isNewline)
      .map { try decoder.decode(RideLogRecord.self, from: Data(String($0).utf8)) }
    XCTAssertEqual(capLines.filter { $0.type == .logCapped }.count, 1)
    XCTAssertEqual(capLines.last?.type, .sessionEnd)
  }

  func testRideStorageHandlesCsvLessVoiceRideAndOrphanJSONL() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ride_csvless_\(UUID().uuidString)", isDirectory: true)
    let ridesDir = tempDir.appendingPathComponent("rides", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    try FileManager.default.createDirectory(at: ridesDir, withIntermediateDirectories: true)

    let rec = RideLogRecord(
      schemaVersion: 1,
      rideID: "ride_1700000005000",
      seq: 1,
      tsMs: 1_700_000_005_000,
      monoMs: 0,
      type: .sessionStart
    )
    let data = try JSONEncoder().encode(rec) + Data("\n".utf8)
    let jsonlURL = ridesDir.appendingPathComponent("ride_20261229_100000.jsonl")
    try data.write(to: jsonlURL)

    let storage = RideStorage(baseDirectoryURL: tempDir)
    let recovered = await storage.loadAndRecoverRides()
    XCTAssertEqual(recovered.count, 1)
    XCTAssertFalse(recovered[0].hasCSV)
    XCTAssertTrue(recovered[0].hasEventLog)
    XCTAssertEqual(recovered[0].displayName, "ride_20261229_100000.jsonl")
    XCTAssertEqual(recovered[0].id, "ride_1700000005000")
    let csvURL = await storage.resolveRideFileURL(for: recovered[0])
    XCTAssertNil(csvURL)
    let logURL = await storage.resolveEventLogURL(for: recovered[0])
    XCTAssertEqual(logURL?.lastPathComponent, "ride_20261229_100000.jsonl")
  }

  func testLLMTurnMetricsDecodeTokPerSecAvoidsNearZeroSpike() {
    let flushedAtEnd = LLMTurnMetrics(
      backend: .llamaLFM3Q4_0,
      computeLabel: "Metal GPU (ngl=99)",
      query: "What is my ETA?",
      responseText: "38 minutes.",
      isWarmPrefix: true,
      sttLatencyMs: 170,
      prefillTokens: 120,
      prefillMs: 120,
      ttftMs: 2177.717,
      firstSentenceMs: nil,
      totalMs: 2177.740,
      outputTokens: 64,
      peakMemoryMB: 444.4,
      thermalStateLabel: "nominal",
      timestamp: Date()
    )
    XCTAssertLessThan(flushedAtEnd.decodeTokPerSec, 35.0)
    XCTAssertGreaterThan(flushedAtEnd.decodeTokPerSec, 25.0)

    let normalStream = LLMTurnMetrics(
      backend: .llamaLFM3Q4_0,
      computeLabel: "Metal GPU (ngl=99)",
      query: "Test",
      responseText: "Hello",
      isWarmPrefix: true,
      sttLatencyMs: 100,
      prefillTokens: 100,
      prefillMs: 100,
      ttftMs: 400,
      firstSentenceMs: 600,
      totalMs: 1400,
      outputTokens: 31,
      peakMemoryMB: 450,
      thermalStateLabel: "nominal",
      timestamp: Date()
    )
    XCTAssertEqual(normalStream.decodeTokPerSec, 30.0, accuracy: 0.1)
  }

  func testCallKitAndAudioSessionRetryPoliciesAndDefaultPrompt() {
    let cannotInterrupt = NSError(domain: NSOSStatusErrorDomain, code: 560557684, userInfo: nil)
    let otherAudioErr = NSError(domain: NSOSStatusErrorDomain, code: 12345, userInfo: nil)
    XCTAssertTrue(CallKitPolicy.isCannotInterruptOthers(cannotInterrupt))
    XCTAssertFalse(CallKitPolicy.isCannotInterruptOthers(otherAudioErr))

    let maxGroupsErr = NSError(
      domain: CallKitPolicy.requestTransactionErrorDomain,
      code: CallKitPolicy.maximumCallGroupsReachedCode,
      userInfo: nil
    )
    let otherCallKitErr = NSError(
      domain: CallKitPolicy.requestTransactionErrorDomain,
      code: 4, // CXErrorCodeRequestTransactionError.Code.unknownCallProvider
      userInfo: nil
    )
    XCTAssertTrue(CallKitPolicy.isMaximumCallGroupsError(maxGroupsErr))
    XCTAssertTrue(CallKitPolicy.shouldRetryStartAfterError(maxGroupsErr, alreadyRetried: false))
    XCTAssertFalse(CallKitPolicy.shouldRetryStartAfterError(maxGroupsErr, alreadyRetried: true))
    XCTAssertFalse(CallKitPolicy.shouldRetryStartAfterError(otherCallKitErr, alreadyRetried: false))

    XCTAssertEqual(CallKitPolicy.endTimeout, 2.0)
    XCTAssertEqual(CallKitPolicy.maxCallDuration, 90.0)
    let callID = UUID()
    XCTAssertFalse(CallKitPolicy.canRenewMaxCallTimer(state: .idle))
    XCTAssertFalse(CallKitPolicy.canRenewMaxCallTimer(state: .activating(callID)))
    XCTAssertTrue(CallKitPolicy.canRenewMaxCallTimer(state: .active(callID)))
    XCTAssertFalse(CallKitPolicy.canRenewMaxCallTimer(state: .ending(callID)))
    XCTAssertEqual(RideVoicePolicy.maxFollowUpTurns, 10)
    XCTAssertEqual(ConversationHistoryBuffer.defaultMaxTurns, 4)
    XCTAssertTrue(CallKitPolicy.shouldTerminateOrphanedCalls(localStateIsIdle: true, observedCallCount: 1, hasLastCallUUID: false))
    XCTAssertTrue(CallKitPolicy.shouldTerminateOrphanedCalls(localStateIsIdle: true, observedCallCount: 0, hasLastCallUUID: true))
    XCTAssertFalse(CallKitPolicy.shouldTerminateOrphanedCalls(localStateIsIdle: true, observedCallCount: 0, hasLastCallUUID: false))
    XCTAssertFalse(CallKitPolicy.shouldTerminateOrphanedCalls(localStateIsIdle: false, observedCallCount: 1, hasLastCallUUID: true))

    XCTAssertFalse(LLMConfig.defaultSystemPrompt.lowercased().contains("moto-cue"))
    XCTAssertFalse(LLMConfig.defaultSystemPrompt.lowercased().contains("motocue"))
    XCTAssertTrue(LLMConfig.defaultSystemPrompt.contains("meters"))
    XCTAssertTrue(LLMConfig.defaultSystemPrompt.contains("kilometers"))
  }

  func testConversationHistoryBufferFormattingContextAndJSONLField() throws {
    // 1. Default cap is 4 turns and oldest turns drop cleanly.
    var buffer = ConversationHistoryBuffer()
    XCTAssertEqual(buffer.maxTurns, 4)
    for i in 1...5 {
      buffer.append(user: "Question \(i)", assistant: "Answer \(i).")
    }
    XCTAssertEqual(buffer.count, 4)
    XCTAssertEqual(buffer.turns.first?.user, "Question 2")
    XCTAssertEqual(buffer.turns.last?.assistant, "Answer 5.")

    // 2. Native ChatML + FoundationModels plain-text prefixes emit expected roles.
    let chatML = ConversationHistoryBuffer.chatMLPrefix(for: buffer.turns)
    XCTAssertTrue(chatML.hasPrefix("<|im_start|>user\nQuestion 2<|im_end|>\n<|im_start|>assistant\nAnswer 2.<|im_end|>\n"))
    XCTAssertFalse(chatML.contains("Question 1"))
    let plain = ConversationHistoryBuffer.plainTextPrefix(for: buffer.turns)
    XCTAssertTrue(plain.hasPrefix("RECENT CONVERSATION:\nUser: Question 2\nAssistant: Answer 2."))
    XCTAssertEqual(ConversationHistoryBuffer.chatMLPrefix(for: []), "")
    XCTAssertEqual(ConversationHistoryBuffer.plainTextPrefix(for: []), "")

    // 3. Blank turns ignored & clear resets to empty.
    buffer.append(user: "   ", assistant: "Ignored")
    XCTAssertEqual(buffer.count, 4)
    buffer.clear()
    XCTAssertTrue(buffer.isEmpty)

    // 4. Truncation respects word boundaries.
    let longUser = String(repeating: "word ", count: 40)
    let truncated = ConversationHistoryBuffer.truncate(longUser, maxChars: ConversationHistoryBuffer.maxUserChars)
    XCTAssertLessThanOrEqual(truncated.count, ConversationHistoryBuffer.maxUserChars)
    XCTAssertTrue(truncated.hasSuffix("word"))

    // 5. Pronoun follow-up inherits fresh nav/bike context from priorQueries.
    let connectedSnap = LiveContextSnapshot(
      connected: true, riding: false, fuelModel: .ols, latest: nil,
      remainingFuelL: 11.5, tankCapacityL: 15.0, estRangeKm: 250,
      rideDistanceKm: 0, rideFuelUsedL: 0, rideDurationSec: 0,
      rideAvgKmpl: nil, rideAvgRpm: nil, milOn: false, dtcCount: 0, milDistanceKm: 0, sweepHz: 5.0
    )
    let navSnap = NavigationSnapshot(
      active: true, dest: "Pahadi Road", etaMin: 10, remKm: 4.5,
      nextStep: "Turn left", nextDistM: 120, jamAheadKm: 0, onFlyover: false, altSaveMin: 0
    )
    XCTAssertNil(BikePromptFormatter.buildEphemeralTurnContext(
      query: "Which one is closer?",
      snap: connectedSnap,
      ringBuffer: TelemetryRingBuffer(),
      recentRides: [],
      navSnapshot: navSnap,
      poiContext: "AHEAD ON ROUTE: BPCL Fuel 2.1 km"
    ))
    let followUpCtx = BikePromptFormatter.buildEphemeralTurnContext(
      query: "Which one is closer?",
      snap: connectedSnap,
      ringBuffer: TelemetryRingBuffer(),
      recentRides: [],
      navSnapshot: navSnap,
      poiContext: "AHEAD ON ROUTE: BPCL Fuel 2.1 km",
      priorQueries: ["Find a petrol pump ahead."]
    )
    XCTAssertNotNil(followUpCtx)
    XCTAssertTrue(followUpCtx!.contains("NAVIGATION_JSON:"))
    XCTAssertTrue(followUpCtx!.contains("BPCL Fuel"))

    // 6. RideVoiceTurnPayload encodes optional history_turns snake_case key.
    let payload = RideVoiceTurnPayload(
      query: "What about its detour?",
      reply: "0.2 km detour.",
      route: "CPU",
      usedFastPath: false,
      cancelled: false,
      sttMs: 120,
      llmTtftMs: 500,
      llmFirstSentMs: 800,
      llmTotalMs: 950,
      ttsTtfaMs: 1000,
      ttsAudioSec: 2.0,
      tokPerSec: 30.0,
      memFootprintMB: 620.0,
      thermalState: "nominal",
      telemetrySnapshot: nil,
      navSnapshot: nil,
      historyTurns: 2
    )
    let json = String(data: try JSONEncoder().encode(payload), encoding: .utf8)!
    XCTAssertTrue(json.contains("\"history_turns\":2"))
  }

  func testStressTestFastPathGuardsHallucinationBlocksAndTrailingCommaCleanup() {
    let sample = TelemetrySample(
      timestampMs: 1_700_000_000_000,
      rpm: 4200, speedKmh: 68, mapKpa: 62, throttlePct: 24,
      stftB1Pct: 1.2, iatC: 31, oilTempC: 91,
      fuelRateLh: 2.1, kmpl: 32.4, ridingState: .constant
    )
    let snap = LiveContextSnapshot(
      connected: true, riding: true, fuelModel: .ols, latest: sample,
      remainingFuelL: 11.2, tankCapacityL: 15.0, estRangeKm: 240,
      rideDistanceKm: 12.4, rideFuelUsedL: 0.4, rideDurationSec: 900,
      rideAvgKmpl: 31.0, rideAvgRpm: 3900, milOn: false, dtcCount: 0, milDistanceKm: 0, sweepHz: 5.0
    )

    // Past/future/analytical queries must defer to LLM instead of returning mismatched live readings.
    XCTAssertNil(DeterministicIntentRouter.tryDeterministicAnswer(query: "how much fuel did i burn", snap: snap))
    XCTAssertNil(DeterministicIntentRouter.tryDeterministicAnswer(query: "how much fuel will I use", snap: snap))
    XCTAssertNil(DeterministicIntentRouter.tryDeterministicAnswer(query: "what was my RPM", snap: snap))
    XCTAssertNil(DeterministicIntentRouter.tryDeterministicAnswer(query: "what is my speed is it towards the higher end or is it okay", snap: snap))
    XCTAssertNil(DeterministicIntentRouter.tryDeterministicAnswer(query: "is my oil temp normal", snap: snap))

    // Valid direct live queries still hit Fast-Path.
    XCTAssertEqual(DeterministicIntentRouter.tryDeterministicAnswer(query: "how much fuel is left", snap: snap)?.intent, "fuel")
    XCTAssertEqual(DeterministicIntentRouter.tryDeterministicAnswer(query: "what is my speed", snap: snap)?.intent, "speed")
    XCTAssertEqual(DeterministicIntentRouter.tryDeterministicAnswer(query: "what is my RPM", snap: snap)?.intent, "rpm")

    // Explicit no-navigation block prevents hallucinated destinations/coords.
    let noNavCtx = BikePromptFormatter.buildEphemeralTurnContext(
      query: "What is my ETA and traffic ahead?",
      snap: snap,
      ringBuffer: TelemetryRingBuffer(),
      recentRides: [],
      navSnapshot: .inactive
    )
    XCTAssertNotNil(noNavCtx)
    XCTAssertTrue(noNavCtx!.contains("No active navigation route"))

    // Bike queries include compact CB350RS air-cooled spec grounding.
    let bikeCtx = BikePromptFormatter.buildEphemeralTurnContext(
      query: "Is 91 C oil temp too high?",
      snap: snap,
      ringBuffer: TelemetryRingBuffer(),
      recentRides: [],
      navSnapshot: .inactive
    )
    XCTAssertNotNil(bikeCtx)
    XCTAssertTrue(bikeCtx!.contains("Honda CB350RS"))
    XCTAssertTrue(bikeCtx!.contains("air-cooled"))
    XCTAssertTrue(bikeCtx!.contains("optimal 80-100"))
    XCTAssertTrue(bikeCtx!.contains("warning 110-119"))
    XCTAssertTrue(bikeCtx!.contains("eco 1200-2500"))

    // ThinkStreamFilter strips trailing dangling comma/semicolon/colon cutoffs at finish().
    var filter = ThinkStreamFilter()
    _ = filter.push("Fuel economy is 32 km/L, oil 91 C, ")
    _ = filter.finish()
    XCTAssertEqual(filter.visibleText, "Fuel economy is 32 km/L, oil 91 C")
  }

  func testSpotifyIntentRoutingAndCollisionGuards() {
    // Silent execute & auto-close contracts.
    XCTAssertTrue(SpotifyVoiceCommand.pause.isSilentExecute)
    XCTAssertTrue(SpotifyVoiceCommand.pause.shouldAutoCloseTurn)
    XCTAssertTrue(SpotifyVoiceCommand.next.isSilentExecute)
    XCTAssertTrue(SpotifyVoiceCommand.next.shouldAutoCloseTurn)
    XCTAssertFalse(SpotifyVoiceCommand.nowPlaying.isSilentExecute)
    XCTAssertFalse(SpotifyVoiceCommand.nowPlaying.shouldAutoCloseTurn)

    // Transport & volume matches when connected.
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "pause")?.command, .pause)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "Pause the music")?.command, .pause)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "stop spotify")?.command, .pause)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "resume")?.command, .resume)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "play music")?.command, .resume)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "skip")?.command, .next)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "next track")?.command, .next)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "previous song")?.command, .previous)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "go back")?.command, .previous)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "what's playing?")?.command, .nowPlaying)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "what song is this")?.command, .nowPlaying)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "volume up")?.command, .volumeUp(step: 15))
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "turn it down")?.command, .volumeDown(step: 15))
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "set volume to 65")?.command, .setVolume(percent: 65))
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "volume 40 percent")?.command, .setVolume(percent: 40))

    // Disconnected: ignore bare ambiguous words, still catch explicit Spotify/music queries.
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "pause", isConnected: false))
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "next", isConnected: false))
    XCTAssertEqual(
      DeterministicIntentRouter.trySpotifyIntent(query: "pause music", isConnected: false)?.command,
      .pause
    )

    // Collision guards against navigation, telemetry, and negations.
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "next turn"))
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "skip tolls"))
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "stop nav alerts"))
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "resume navigation"))
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "stop"))
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "don't skip"))
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "last ride"))

    // Filler guard must never drop short Spotify commands.
    XCTAssertFalse(DeterministicIntentRouter.isFillerOnlyUtterance("pause"))
    XCTAssertFalse(DeterministicIntentRouter.isFillerOnlyUtterance("skip"))
    XCTAssertFalse(DeterministicIntentRouter.isFillerOnlyUtterance("resume"))
  }

  func testSpotifyPKCEAndCallbackExtraction() {
    let verifier = SpotifyPKCE.generateCodeVerifier()
    XCTAssertGreaterThanOrEqual(verifier.count, 43)
    XCTAssertFalse(verifier.contains("="))
    XCTAssertFalse(verifier.contains("+"))
    XCTAssertFalse(verifier.contains("/"))

    let challenge = SpotifyPKCE.codeChallenge(for: verifier)
    XCTAssertEqual(challenge, SpotifyPKCE.codeChallenge(for: verifier))
    XCTAssertNotEqual(challenge, verifier)

    let authURL = SpotifyPKCE.authorizeURL(
      clientID: "test-client-id",
      codeChallenge: challenge,
      state: "abc123"
    )
    XCTAssertNotNil(authURL)
    let comps = URLComponents(url: authURL!, resolvingAgainstBaseURL: false)
    XCTAssertEqual(comps?.queryItems?.first(where: { $0.name == "code_challenge_method" })?.value, "S256")
    XCTAssertEqual(comps?.queryItems?.first(where: { $0.name == "client_id" })?.value, "test-client-id")
    XCTAssertEqual(comps?.queryItems?.first(where: { $0.name == "redirect_uri" })?.value, SpotifyPKCE.redirectURI)

    let goodCallback = URL(string: "motocue://spotify-callback?code=AUTH_CODE&state=abc123")!
    XCTAssertEqual(SpotifyPKCE.extractAuthorizationCode(from: goodCallback, expectedState: "abc123"), .success("AUTH_CODE"))

    let badState = URL(string: "motocue://spotify-callback?code=AUTH_CODE&state=wrong")!
    XCTAssertEqual(SpotifyPKCE.extractAuthorizationCode(from: badState, expectedState: "abc123"), .failure(.authStateMismatch))

    let denied = URL(string: "motocue://spotify-callback?error=access_denied&state=abc123")!
    XCTAssertEqual(SpotifyPKCE.extractAuthorizationCode(from: denied, expectedState: "abc123"), .failure(.authCancelled))
  }

  func testSpotifyClientRefreshPlaybackAndErrorMapping() async throws {
    let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)

    @Sendable func makeResponse(_ url: URL, status: Int, body: String = "") -> (Data, URLResponse) {
      let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
      return (Data(body.utf8), http)
    }

    // Token refresh keeps existing refresh_token when Spotify omits a new one.
    let refreshClient = SpotifyClient(
      dataLoader: { req in
        XCTAssertEqual(req.httpMethod, "POST")
        return makeResponse(req.url!, status: 200, body: #"{"access_token":"new-tok","expires_in":3600}"#)
      },
      now: { fixedNow }
    )
    let refreshed = try await refreshClient.refreshTokens(clientID: "cid", refreshToken: "old-ref")
    XCTAssertEqual(refreshed.accessToken, "new-tok")
    XCTAssertEqual(refreshed.refreshToken, "old-ref")
    XCTAssertEqual(refreshed.expiresAt, fixedNow.addingTimeInterval(3600))
    XCTAssertTrue(refreshed.isExpiringSoon(now: fixedNow.addingTimeInterval(3550)))

    // Playback state 200 & 204 decoding.
    let playbackJSON = """
      {"is_playing":true,"progress_ms":42000,"device":{"name":"iPhone","volume_percent":60,"supports_volume":true},"item":{"name":"Nightcall","duration_ms":258000,"artists":[{"name":"Kavinsky"}],"album":{"name":"OutRun"}}}
      """
    let playbackClient = SpotifyClient(dataLoader: { req in
      makeResponse(req.url!, status: 200, body: playbackJSON)
    })
    let state = try await playbackClient.fetchPlaybackState(accessToken: "tok")
    XCTAssertEqual(state?.spokenSummary(), "Playing Nightcall by Kavinsky.")
    XCTAssertEqual(state?.volumePercent, 60)

    let emptyClient = SpotifyClient(dataLoader: { req in
      makeResponse(req.url!, status: 204)
    })
    let emptyState = try await emptyClient.fetchPlaybackState(accessToken: "tok")
    XCTAssertNil(emptyState)

    // Volume clamping to 0..100.
    final class Capture: @unchecked Sendable { var lastURL: String = "" }
    let capture = Capture()
    let volClient = SpotifyClient(dataLoader: { req in
      capture.lastURL = req.url?.absoluteString ?? ""
      return makeResponse(req.url!, status: 204)
    })
    try await volClient.setVolume(percent: 135, accessToken: "tok")
    XCTAssertTrue(capture.lastURL.contains("volume_percent=100"))

    // Error mapping: 404 NO_ACTIVE_DEVICE, 403 PREMIUM_REQUIRED, 401, invalid_grant.
    let noDeviceClient = SpotifyClient(dataLoader: { req in
      makeResponse(req.url!, status: 404, body: #"{"error":{"status":404,"message":"No active device","reason":"NO_ACTIVE_DEVICE"}}"#)
    })
    do {
      try await noDeviceClient.pause(accessToken: "tok")
      XCTFail("Expected noActiveDevice")
    } catch let err as SpotifyError {
      XCTAssertEqual(err, .noActiveDevice)
    }

    let premiumClient = SpotifyClient(dataLoader: { req in
      makeResponse(req.url!, status: 403, body: #"{"error":{"status":403,"message":"Premium required","reason":"PREMIUM_REQUIRED"}}"#)
    })
    do {
      try await premiumClient.next(accessToken: "tok")
      XCTFail("Expected premiumRequired")
    } catch let err as SpotifyError {
      XCTAssertEqual(err, .premiumRequired)
    }

    let invalidGrantClient = SpotifyClient(dataLoader: { req in
      makeResponse(req.url!, status: 400, body: #"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#)
    })
    do {
      _ = try await invalidGrantClient.refreshTokens(clientID: "cid", refreshToken: "revoked")
      XCTFail("Expected needsReconnect")
    } catch let err as SpotifyError {
      XCTAssertEqual(err, .needsReconnect)
    }
  }

  func testSpotifyPhase2IntentRouting() {
    // Silent transport/mode/playlist-switch commands auto-close; read queries speak.
    XCTAssertTrue(SpotifyVoiceCommand.setShuffle(enabled: true).isSilentExecute)
    XCTAssertTrue(SpotifyVoiceCommand.setShuffle(enabled: true).shouldAutoCloseTurn)
    XCTAssertTrue(SpotifyVoiceCommand.setRepeat(mode: .track).isSilentExecute)
    XCTAssertTrue(SpotifyVoiceCommand.setRepeat(mode: .track).shouldAutoCloseTurn)
    XCTAssertTrue(SpotifyVoiceCommand.playPlaylist(query: "road trip").isSilentExecute)
    XCTAssertTrue(SpotifyVoiceCommand.playPlaylist(query: "road trip").shouldAutoCloseTurn)
    XCTAssertFalse(SpotifyVoiceCommand.listPlaylists.isSilentExecute)
    XCTAssertFalse(SpotifyVoiceCommand.listPlaylists.shouldAutoCloseTurn)
    XCTAssertEqual(SpotifyVoiceCommand.playPlaylist(query: "Evening Wrap Up").defaultSuccessMessage, "Playing playlist Evening Wrap Up.")

    // List playlists & conversational leading fillers.
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "Uh what are my playlists on spotify")?.command, .listPlaylists)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "list my playlists")?.command, .listPlaylists)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "which playlists do I have")?.command, .listPlaylists)

    // Implicit playlist switch (without the word "playlist") matches only against saved playlists.
    let savedPlaylists = [
      SpotifyPlaylist(id: "p1", uri: "spotify:playlist:p1", name: "Evening Wrap Up", trackCount: 25),
      SpotifyPlaylist(id: "p2", uri: "spotify:playlist:p2", name: "Road Trip", trackCount: 40),
    ]
    XCTAssertEqual(
      DeterministicIntentRouter.trySpotifyIntent(query: "Then play my Evening wrap up", playlists: savedPlaylists)?.command,
      .playPlaylist(query: "evening wrap up")
    )
    XCTAssertEqual(
      DeterministicIntentRouter.trySpotifyIntent(query: "Change to my playlist Evening Wrap Up", playlists: savedPlaylists)?.command,
      .playPlaylist(query: "evening wrap up")
    )
    // Without saved playlists, bare non-"playlist" phrasing does not hijack arbitrary speech.
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "Then play my Evening wrap up"))

    // Shuffle & repeat commands.
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "shuffle")?.command, .setShuffle(enabled: true))
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "turn on shuffle")?.command, .setShuffle(enabled: true))
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "shuffle off")?.command, .setShuffle(enabled: false))
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "disable shuffle")?.command, .setShuffle(enabled: false))

    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "repeat off")?.command, .setRepeat(mode: .off))
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "repeat song")?.command, .setRepeat(mode: .track))
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "repeat this track")?.command, .setRepeat(mode: .track))
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "repeat one")?.command, .setRepeat(mode: .track))
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "repeat all")?.command, .setRepeat(mode: .context))
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "repeat playlist")?.command, .setRepeat(mode: .context))
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "turn on repeat")?.command, .setRepeat(mode: .context))

    // Bare "repeat" / nav repeat MUST NOT be hijacked by Spotify.
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "repeat"))
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "repeat that"))
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "repeat the turn"))

    // Playlist switch commands.
    XCTAssertEqual(
      DeterministicIntentRouter.trySpotifyIntent(query: "switch playlist to road trip")?.command,
      .playPlaylist(query: "road trip")
    )
    XCTAssertEqual(
      DeterministicIntentRouter.trySpotifyIntent(query: "change playlist to chill")?.command,
      .playPlaylist(query: "chill")
    )
    XCTAssertEqual(
      DeterministicIntentRouter.trySpotifyIntent(query: "play my workout playlist")?.command,
      .playPlaylist(query: "workout")
    )
    XCTAssertEqual(
      DeterministicIntentRouter.trySpotifyIntent(query: "play playlist highway mix on spotify")?.command,
      .playPlaylist(query: "highway mix")
    )
    XCTAssertEqual(
      DeterministicIntentRouter.trySpotifyIntent(query: "switch to chill playlist", isConnected: false)?.command,
      .playPlaylist(query: "chill")
    )

    // Free-form song search & queue intentionally removed (lean control).
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "play nightcall"))
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "queue midnight city"))

    // Reserved words & negations stay guarded.
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "play")?.command, .resume)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "play music")?.command, .resume)
    XCTAssertEqual(DeterministicIntentRouter.trySpotifyIntent(query: "play previous")?.command, .previous)
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "play next"))
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "don't play workout playlist"))
    XCTAssertNil(DeterministicIntentRouter.trySpotifyIntent(query: "change playlist"))

    // Scopes include playlist read access.
    XCTAssertTrue(SpotifyPKCE.scopes.contains("playlist-read-private"))
  }

  func testSpotifyPhase2ClientEndpointsAndModes() async throws {
    @Sendable func makeResponse(_ url: URL, status: Int, body: String = "") -> (Data, URLResponse) {
      let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
      return (Data(body.utf8), http)
    }

    final class RequestLog: @unchecked Sendable {
      var method: String = ""
      var url: String = ""
      var body: String = ""
    }
    let log = RequestLog()

    // Playback state decodes shuffle_state and repeat_state.
    let stateJSON = """
      {"is_playing":true,"shuffle_state":true,"repeat_state":"track","device":{"name":"iPhone","supports_volume":false},"item":{"name":"Nightcall","artists":[{"name":"Kavinsky"}],"album":{"name":"OutRun"}}}
      """
    let state = try SpotifyClient.decodePlaybackState(data: Data(stateJSON.utf8))
    XCTAssertEqual(state.shuffleState, true)
    XCTAssertEqual(state.repeatState, .track)
    XCTAssertEqual(state.promptLine(), "NOW PLAYING: Nightcall by Kavinsky — OutRun (playing)")

    // fetchPlaylists decodes playlists and matcher fuzzy-matches spoken names.
    let playlistsJSON = """
      {"items":[{"id":"p1","uri":"spotify:playlist:p1","name":"Road Trip Vibes","tracks":{"total":42}},{"id":"p2","uri":"spotify:playlist:p2","name":"Chill Mix","tracks":{"total":30}}]}
      """
    let playlistClient = SpotifyClient(dataLoader: { req in
      log.method = req.httpMethod ?? ""
      log.url = req.url?.absoluteString ?? ""
      return makeResponse(req.url!, status: 200, body: playlistsJSON)
    })
    let playlists = try await playlistClient.fetchPlaylists(accessToken: "tok")
    XCTAssertEqual(playlists.count, 2)
    XCTAssertEqual(log.method, "GET")
    XCTAssertTrue(log.url.contains("/v1/me/playlists"))
    XCTAssertEqual(SpotifyPlaylistMatcher.bestMatch(query: "road trip", in: playlists)?.id, "p1")
    XCTAssertEqual(SpotifyPlaylistMatcher.bestMatch(query: "chill", in: playlists)?.id, "p2")
    XCTAssertEqual(SpotifyPlaylistMatcher.bestMatch(query: "chill mix", in: playlists)?.id, "p2")
    XCTAssertNil(SpotifyPlaylistMatcher.bestMatch(query: "metalcore", in: playlists))

    // playPlaylist sends JSON {"context_uri":...}.
    let actionClient = SpotifyClient(dataLoader: { req in
      log.method = req.httpMethod ?? ""
      log.url = req.url?.absoluteString ?? ""
      log.body = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
      return makeResponse(req.url!, status: 204)
    })
    try await actionClient.playPlaylist(uri: "spotify:playlist:p1", accessToken: "tok")
    XCTAssertEqual(log.method, "PUT")
    XCTAssertTrue(log.url.contains("/v1/me/player/play"))
    XCTAssertTrue(log.body.contains("spotify:playlist:p1"))

    try await actionClient.setShuffle(enabled: true, accessToken: "tok")
    XCTAssertEqual(log.method, "PUT")
    XCTAssertTrue(log.url.contains("/v1/me/player/shuffle"))
    XCTAssertTrue(log.url.contains("state=true"))

    try await actionClient.setRepeat(mode: .context, accessToken: "tok")
    XCTAssertEqual(log.method, "PUT")
    XCTAssertTrue(log.url.contains("/v1/me/player/repeat"))
    XCTAssertTrue(log.url.contains("state=context"))

    // fetchPlaylists paginates across multiple pages.
    final class PageCounter: @unchecked Sendable { var offsets: [String] = [] }
    let pageCounter = PageCounter()
    let pagedClient = SpotifyClient(dataLoader: { req in
      let urlStr = req.url?.absoluteString ?? ""
      pageCounter.offsets.append(urlStr)
      if urlStr.contains("offset=0") {
        let p1 = #"{"items":[{"id":"1","uri":"spotify:playlist:1","name":"One","tracks":{"total":1}},{"id":"2","uri":"spotify:playlist:2","name":"Two","tracks":{"total":2}}]}"#
        return makeResponse(req.url!, status: 200, body: p1)
      }
      let p2 = #"{"items":[{"id":"3","uri":"spotify:playlist:3","name":"Three","tracks":{"total":3}}]}"#
      return makeResponse(req.url!, status: 200, body: p2)
    })
    let allPaged = try await pagedClient.fetchPlaylists(limit: 2, accessToken: "tok")
    XCTAssertEqual(allPaged.map(\.id), ["1", "2", "3"])
    XCTAssertEqual(pageCounter.offsets.count, 2)
    XCTAssertTrue(pageCounter.offsets[1].contains("offset=2"))
  }

  func testEphemeralNowPlayingContextScoping() {
    let snap = LiveContextSnapshot(
      connected: true, riding: false, fuelModel: .ols, latest: nil,
      remainingFuelL: 10.0, tankCapacityL: 15.0, estRangeKm: 300,
      rideDistanceKm: 0, rideFuelUsedL: 0, rideDurationSec: 0,
      rideAvgKmpl: nil, rideAvgRpm: nil, milOn: false, dtcCount: 0, milDistanceKm: 0, sweepHz: 0
    )
    let playing = SpotifyPlaybackState(
      isPlaying: true,
      trackName: "Nightcall",
      artistName: "Kavinsky",
      albumName: "OutRun",
      deviceName: "iPhone",
      volumePercent: nil,
      supportsVolume: false,
      progressMs: 12000,
      durationMs: 258000,
      shuffleState: true,
      repeatState: .off
    )

    // Included for open-ended music queries (without dumping live OBD2 telemetry).
    let musicCtx = BikePromptFormatter.buildEphemeralTurnContext(
      query: "what album is this song from",
      snap: snap,
      ringBuffer: TelemetryRingBuffer(),
      recentRides: [],
      spotifyNowPlaying: playing
    )
    XCTAssertNotNil(musicCtx)
    XCTAssertTrue(musicCtx?.contains("NOW PLAYING: Nightcall by Kavinsky — OutRun (playing)") == true)
    XCTAssertFalse(musicCtx?.contains("BIKE PROFILE:") == true)

    // Included for follow-ups after a Spotify turn.
    let followUpCtx = BikePromptFormatter.buildEphemeralTurnContext(
      query: "when did it come out",
      snap: snap,
      ringBuffer: TelemetryRingBuffer(),
      recentRides: [],
      spotifyNowPlaying: playing,
      priorQueries: ["what's playing"]
    )
    XCTAssertTrue(followUpCtx?.contains("NOW PLAYING: Nightcall") == true)

    // Omitted for pure bike telemetry queries.
    let bikeCtx = BikePromptFormatter.buildEphemeralTurnContext(
      query: "is my oil temp normal",
      snap: snap,
      ringBuffer: TelemetryRingBuffer(),
      recentRides: [],
      spotifyNowPlaying: playing
    )
    XCTAssertFalse(bikeCtx?.contains("NOW PLAYING:") == true)
    XCTAssertTrue(bikeCtx?.contains("BIKE PROFILE:") == true)
  }

  func testBikeProfileRangeBoundariesAndPersistenceCompat() throws {
    let profile = BikeProfile.cb350rs
    // Oil temperature zone boundaries (CB350RS)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 64, band: profile.ranges.oilTempC).zone, .cold)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 65, band: profile.ranges.oilTempC).zone, .suboptimalLow)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 79, band: profile.ranges.oilTempC).zone, .suboptimalLow)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 80, band: profile.ranges.oilTempC).zone, .optimal)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 100, band: profile.ranges.oilTempC).zone, .optimal)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 101, band: profile.ranges.oilTempC).zone, .normal)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 109, band: profile.ranges.oilTempC).zone, .normal)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 110, band: profile.ranges.oilTempC).zone, .warningHigh)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 115, band: profile.ranges.oilTempC).zone, .warningHigh)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 119, band: profile.ranges.oilTempC).zone, .warningHigh)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 120, band: profile.ranges.oilTempC).zone, .criticalHigh)

    // RPM eco range: 1200-2500 RPM
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 1100, band: profile.ranges.rpm).zone, .suboptimalLow)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 1200, band: profile.ranges.rpm).zone, .optimal)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 1200, band: profile.ranges.rpm).label, "eco")
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 2500, band: profile.ranges.rpm).zone, .optimal)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 2501, band: profile.ranges.rpm).zone, .normal)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 5499, band: profile.ranges.rpm).zone, .normal)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 5500, band: profile.ranges.rpm).zone, .warningHigh)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 5999, band: profile.ranges.rpm).zone, .warningHigh)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 6000, band: profile.ranges.rpm).zone, .criticalHigh)

    // Throttle, fuel economy (higher is better), and STFT (centered at 0)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 25, band: profile.ranges.avgThrottlePct).label, "eco")
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 45, band: profile.ranges.avgThrottlePct).zone, .normal)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 65, band: profile.ranges.avgThrottlePct).zone, .warningHigh)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 75, band: profile.ranges.avgThrottlePct).zone, .criticalHigh)

    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 20, band: profile.ranges.rideAvgKmpl).zone, .criticalLow)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 25, band: profile.ranges.rideAvgKmpl).zone, .warningLow)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 32, band: profile.ranges.rideAvgKmpl).zone, .normal)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 38, band: profile.ranges.rideAvgKmpl).zone, .optimal)

    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: -22, band: profile.ranges.stftPct).zone, .criticalLow)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: -12, band: profile.ranges.stftPct).zone, .warningLow)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 0, band: profile.ranges.stftPct).zone, .optimal)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 15, band: profile.ranges.stftPct).zone, .warningHigh)
    XCTAssertEqual(BikeRangeEvaluator.evaluate(value: 25, band: profile.ranges.stftPct).zone, .criticalHigh)

    // BikeProfile Codable round-trip + legacy PersistedAppState decode compatibility
    let encoded = try JSONEncoder().encode(profile)
    let decoded = try JSONDecoder().decode(BikeProfile.self, from: encoded)
    XCTAssertEqual(decoded, profile)

    let legacyAppStateJSON = #"{"fuelTank":{"capacityL":15,"remainingL":12,"reserveL":2,"lastRefillAtMs":1700000000000}}"#
    let legacyState = try JSONDecoder().decode(PersistedAppState.self, from: Data(legacyAppStateJSON.utf8))
    XCTAssertNil(legacyState.activeBikeProfileId)
    XCTAssertNil(legacyState.customBikeProfiles)
    XCTAssertEqual(legacyState.fuelTank.remainingL, 12)
  }

  func testRideTelemetryAccumulatorAggregatesAndCrossChecking() {
    var acc = RideTelemetryAccumulator()
    let base: Int64 = 1_700_000_000_000

    // Sample 1: idling at traffic light
    acc.record(
      sample: TelemetrySample(
        timestampMs: base, rpm: 1300, speedKmh: 0, mapKpa: 45, throttlePct: 5,
        stftB1Pct: 0, iatC: 30, oilTempC: 90, fuelRateLh: 0.6, kmpl: nil, ridingState: .stopped),
      deltaMs: 0, distanceKm: 0, fuelUsedL: 0)
    // Sample 2: cruising (2s delta)
    acc.record(
      sample: TelemetrySample(
        timestampMs: base + 2_000, rpm: 2200, speedKmh: 50, mapKpa: 55, throttlePct: 25,
        stftB1Pct: 2, iatC: 31, oilTempC: 112, fuelRateLh: 1.5, kmpl: 33.3, ridingState: .constant),
      deltaMs: 2_000, distanceKm: 0.02, fuelUsedL: 0.0008)
    // Sample 3: spirited acceleration (2s delta)
    acc.record(
      sample: TelemetrySample(
        timestampMs: base + 4_000, rpm: 5600, speedKmh: 70, mapKpa: 80, throttlePct: 75,
        stftB1Pct: 4, iatC: 33, oilTempC: 115, fuelRateLh: 3.0, kmpl: 23.3, ridingState: .acceleration),
      deltaMs: 2_000, distanceKm: 0.035, fuelUsedL: 0.0012)
    // Sample 4: BLE gap > 10s must be ignored for time/distance/hot duration/smoothness
    acc.record(
      sample: TelemetrySample(
        timestampMs: base + 24_000, rpm: 2000, speedKmh: 60, mapKpa: 50, throttlePct: 20,
        stftB1Pct: 0, iatC: 32, oilTempC: 115, fuelRateLh: 1.5, kmpl: 40.0, ridingState: .constant),
      deltaMs: 20_000, distanceKm: 5.0, fuelUsedL: 0.5)

    let agg = acc.snapshot()
    XCTAssertTrue(agg.hasData)
    XCTAssertEqual(agg.sampleCount, 4)
    XCTAssertEqual(agg.durationSec, 4.0, accuracy: 0.001)
    XCTAssertEqual(agg.distanceKm, 0.055, accuracy: 0.0001)
    XCTAssertEqual(agg.movingAvgSpeedKmh, 60.0)
    XCTAssertEqual(agg.maxSpeedKmh, 70.0)
    XCTAssertEqual(agg.avgThrottlePct, 31.3)
    XCTAssertEqual(agg.maxThrottlePct, 75.0)
    XCTAssertEqual(agg.pctHighThrottle, 25)
    XCTAssertEqual(agg.pctRpmNearRedline, 25)
    XCTAssertEqual(agg.oilHotDurationSec, 4.0, accuracy: 0.001)
    XCTAssertEqual(agg.minOilTempC, 90.0)
    XCTAssertEqual(agg.maxOilTempC, 115.0)
    XCTAssertNotNil(agg.avgThrottleDeltaPerSec)

    // WindowStats includes throttle & moving avg speed
    let buf = TelemetryRingBuffer(capacity: 10)
    buf.push(TelemetrySample(
      timestampMs: base, rpm: 1300, speedKmh: 0, mapKpa: 45, throttlePct: 10,
      stftB1Pct: 0, iatC: 30, oilTempC: 90, fuelRateLh: 0.6, kmpl: nil, ridingState: .stopped))
    buf.push(TelemetrySample(
      timestampMs: base + 2_000, rpm: 2200, speedKmh: 60, mapKpa: 55, throttlePct: 30,
      stftB1Pct: 1, iatC: 31, oilTempC: 115, fuelRateLh: 1.5, kmpl: 40, ridingState: .constant))
    let win = buf.computeWindowStats(windowSeconds: 30, nowMs: base + 5_000)
    XCTAssertEqual(win.avgThrottlePct, 20.0)
    XCTAssertEqual(win.maxThrottlePct, 30.0)
    XCTAssertEqual(win.movingAvgSpeedKmh, 60.0)
    XCTAssertEqual(win.avgSpeedKmh, 30.0)

    // Live vs aggregated Fast-Path routing & cross-check prompt formatting
    let snap = LiveContextSnapshot(
      connected: true, riding: false, fuelModel: .ols, latest: buf.getLatest(),
      remainingFuelL: 10.0, tankCapacityL: 15.0, estRangeKm: 220,
      rideDistanceKm: agg.distanceKm, rideFuelUsedL: agg.fuelUsedL, rideDurationSec: agg.durationSec,
      rideAvgKmpl: 34.0, rideAvgRpm: agg.avgRpm, rideMaxSpeedKmh: agg.maxSpeedKmh,
      rideAvgSpeedKmh: agg.movingAvgSpeedKmh, rideAggregates: agg,
      milOn: false, dtcCount: 0, milDistanceKm: 0, sweepHz: 5.0
    )

    // Oil temp includes zone verdict
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What is my oil temp?", snap: snap)?.text,
      "Engine oil temperature is 115°C, warning high.")
    // Bare speed & RPM remain live
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What is my speed?", snap: snap)?.text,
      "Speed is 60 km/h.")
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What is my RPM?", snap: snap)?.text,
      "RPM is 2200.")
    // Average speed uses moving average + max
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What is my average speed?", snap: snap)?.text,
      "Your moving average speed is 60 km/h, max 70 km/h.")
    // Throttle defaults to aggregated; "right now" returns live
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What is my throttle?", snap: snap)?.text,
      "Average throttle is 31%, max 75%, normal.")
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What is my throttle right now?", snap: snap)?.text,
      "Throttle position is 30.0%.")
    // Economy defaults to ride average; "instant" returns live
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What is my mileage?", snap: snap)?.text,
      "Fuel economy: ride average 34.0 km/L (normal).")
    XCTAssertEqual(
      DeterministicIntentRouter.tryDeterministicAnswer(query: "What is my instant mileage?", snap: snap)?.text,
      "Instant fuel economy is 40.0 km/L.")
    // Safety / hypothetical cross-check defers to LLM
    XCTAssertNil(DeterministicIntentRouter.tryDeterministicAnswer(query: "Is 115 degrees safe to keep riding?", snap: snap))

    let ctx = BikePromptFormatter.buildEphemeralTurnContext(
      query: "Is 115 degrees safe to keep riding?",
      snap: snap,
      ringBuffer: buf,
      recentRides: []
    ) ?? ""
    XCTAssertTrue(ctx.contains("LIVE BIKE STATUS:"))
    XCTAssertTrue(ctx.contains("oil temp 115 C [WARNING HIGH]"))
    XCTAssertTrue(ctx.contains("RIDE AGGREGATES:"))
    XCTAssertTrue(ctx.contains("moving avg speed 60 km/h"))
    XCTAssertTrue(ctx.contains("avg throttle 31% [NORMAL]"))
    XCTAssertTrue(ctx.contains("RANGES REFERENCE:"))
    XCTAssertTrue(ctx.contains("warning 110-119"))
    XCTAssertTrue(ctx.contains("eco 1200-2500"))

    acc.reset()
    XCTAssertFalse(acc.snapshot().hasData)
  }

  func testBikeProfileCatalogAndRideStoragePersistence() async throws {
    // Customizing a built-in profile stores an override; reverting drops it.
    var customList: [BikeProfile] = []
    var editedCB = BikeProfile.cb350rs
    editedCB.ranges.oilTempC.warningMax = 125
    editedCB.ranges.rpm.optimalMax = 2800
    customList = BikeProfileCatalog.upsert(editedCB, in: customList)
    XCTAssertTrue(BikeProfileCatalog.isCustomizedBuiltIn(BikeProfile.cb350rs.id, custom: customList))
    XCTAssertEqual(BikeProfileCatalog.resolveActive(id: BikeProfile.cb350rs.id, custom: customList).ranges.oilTempC.warningMax, 125)

    // Saving factory values removes the redundant override.
    customList = BikeProfileCatalog.upsert(.cb350rs, in: customList)
    XCTAssertFalse(BikeProfileCatalog.isCustomizedBuiltIn(BikeProfile.cb350rs.id, custom: customList))
    XCTAssertTrue(customList.isEmpty)

    // Duplicate generates unique id/name and sanitization fixes inverted bounds.
    let existing = Set(BikeProfileCatalog.allProfiles(custom: customList).map(\.id))
    var dup = BikeProfileCatalog.makeDuplicate(of: .cb350rs, existingIds: existing)
    dup.name = "  "
    dup.tankCapacityL = 12.0
    dup.reserveL = 18.0
    dup.ranges.oilTempC.coldBelow = 85
    dup.ranges.oilTempC.optimalMin = 70
    dup.ranges.oilTempC.optimalMax = 60
    dup.ranges.oilTempC.normalMax = 50
    dup.ranges.oilTempC.warningMax = 40
    dup.ranges.rpm.optimalMin = 3000
    dup.ranges.rpm.optimalMax = 2000
    dup.ranges.rpm.normalMax = 1800
    dup.ranges.rpm.warningMax = 1500
    dup.ranges.rpmRedline = 1200
    dup.ranges.rpmGaugeMax = 1000
    let clean = BikeProfileCatalog.sanitized(dup)
    XCTAssertEqual(clean.name, "My Motorcycle")
    XCTAssertEqual(clean.reserveL, 12.0)
    XCTAssertEqual(clean.ranges.oilTempC.optimalMin, 85)
    XCTAssertEqual(clean.ranges.oilTempC.optimalMax, 85)
    XCTAssertEqual(clean.ranges.oilTempC.normalMax, 85)
    XCTAssertEqual(clean.ranges.oilTempC.warningMax, 85)
    XCTAssertEqual(clean.ranges.rpm.optimalMax, 3000)
    XCTAssertGreaterThanOrEqual(clean.ranges.rpmRedline, 3001)
    XCTAssertGreaterThan(clean.ranges.rpmGaugeMax, clean.ranges.rpmRedline)

    var customBike = BikeProfileCatalog.makeDuplicate(of: .cb350rs, existingIds: existing)
    customBike.name = "Interceptor 650"
    customBike.cylinders = 2
    customBike.tankCapacityL = 13.7
    customBike.reserveL = 2.5
    customList = BikeProfileCatalog.upsert(customBike, in: customList)
    XCTAssertEqual(BikeProfileCatalog.allProfiles(custom: customList).count, 2)

    // Persist and reload through RideStorage (app_state.json).
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("bike_profile_storage_\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let storage = RideStorage(baseDirectoryURL: tempDir)
    let savedState = PersistedAppState(
      fuelTank: FuelTankState(capacityL: 13.7, remainingL: 10.5, reserveL: 2.5, lastRefillAtMs: 1_700_000_000_000),
      lastAdapter: nil,
      activeBikeProfileId: customBike.id,
      customBikeProfiles: customList
    )
    await storage.saveAppState(savedState)
    let reloaded = await storage.loadAppState()
    XCTAssertEqual(reloaded.activeBikeProfileId, customBike.id)
    XCTAssertEqual(reloaded.customBikeProfiles?.count, 1)
    let resolved = BikeProfileCatalog.resolveActive(id: reloaded.activeBikeProfileId, custom: reloaded.customBikeProfiles ?? [])
    XCTAssertEqual(resolved.name, "Interceptor 650")
    XCTAssertEqual(resolved.cylinders, 2)

    // Delete custom reverts resolution cleanly back to built-in default.
    customList = BikeProfileCatalog.deleteOrReset(id: customBike.id, from: reloaded.customBikeProfiles ?? [])
    XCTAssertEqual(BikeProfileCatalog.resolveActive(id: customBike.id, custom: customList).id, BikeProfile.cb350rs.id)
  }

  func testStreamingAudioPlayerOwnershipAndLockingInvariants() throws {
    // ADR-004: When ENT On-Demand owns the session (ownsSession == false),
    // StreamingAudioPlayer must NEVER perform local recovery.
    for isCapturing in [false, true] {
      for formatDrifted in [false, true] {
        for isStopped in [false, true] {
          XCTAssertEqual(
            AudioSessionRecoveryPolicy.configurationChangeAction(
              ownsSession: false,
              isCapturing: isCapturing,
              formatDrifted: formatDrifted,
              isStopped: isStopped
            ),
            .ignore
          )
        }
      }
      XCTAssertFalse(AudioSessionRecoveryPolicy.shouldHandleSessionEvent(ownsSession: false, isCapturing: isCapturing))
    }

    // Always-On (ownsSession == true): format drift prioritizes mic restart; stopped restarts engine.
    XCTAssertEqual(
      AudioSessionRecoveryPolicy.configurationChangeAction(
        ownsSession: true,
        isCapturing: true,
        formatDrifted: true,
        isStopped: true
      ),
      .requestRestart(reason: "cfg_format_changed", configureSession: true)
    )
    XCTAssertEqual(
      AudioSessionRecoveryPolicy.configurationChangeAction(
        ownsSession: true,
        isCapturing: true,
        formatDrifted: false,
        isStopped: true
      ),
      .restartEngine(configureSession: true)
    )
    XCTAssertEqual(
      AudioSessionRecoveryPolicy.configurationChangeAction(
        ownsSession: true,
        isCapturing: false,
        formatDrifted: false,
        isStopped: true
      ),
      .restartEngine(configureSession: true)
    )
    XCTAssertEqual(
      AudioSessionRecoveryPolicy.configurationChangeAction(
        ownsSession: true,
        isCapturing: true,
        formatDrifted: false,
        isStopped: false
      ),
      .ignore
    )
    XCTAssertTrue(AudioSessionRecoveryPolicy.shouldHandleSessionEvent(ownsSession: true, isCapturing: true))
    XCTAssertFalse(AudioSessionRecoveryPolicy.shouldHandleSessionEvent(ownsSession: true, isCapturing: false))

    // Guard StreamingAudioPlayer.swift source against lock-order regressions (ADR-004).
    let repoRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let sourceURL = repoRoot.appendingPathComponent("MotoCue/Voice/StreamingAudioPlayer.swift")
    let source = try String(contentsOf: sourceURL, encoding: .utf8)

    XCTAssertTrue(
      source.contains("AudioSessionRecoveryPolicy.configurationChangeAction("),
      "handleConfigurationChange must route decisions through AudioSessionRecoveryPolicy."
    )

    // Verify `removeTap(onBus: 0)` and `stillEngine.start()` never run while `lock` is held.
    var lockHeld = false
    for (idx, rawLine) in source.components(separatedBy: .newlines).enumerated() {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("func ") || line.hasPrefix("private func ") || line.hasPrefix("private static func ") {
        lockHeld = false
      }
      if line == "lock.lock()" { lockHeld = true }
      if line == "lock.unlock()" || line == "defer { lock.unlock() }" { lockHeld = false }
      if line.contains("removeTap(onBus: 0)") {
        XCTAssertFalse(lockHeld, "ADR-004 breach: removeTap(onBus: 0) called while lock held at line \(idx + 1)")
      }
      if line.contains("stillEngine.start()") {
        XCTAssertFalse(lockHeld, "ADR-004 breach: stillEngine.start() called while lock held at line \(idx + 1)")
      }
    }
  }

  func testLLMSessionRuntimeCoalescerInvariants() {
    var coalescer = LLMRuntimeCoalescer()

    // Lease may only release when not loading, not switching, and no pending action.
    XCTAssertTrue(coalescer.shouldReleaseBackgroundLease(isLoading: false, isSwitchingCompute: false))
    XCTAssertFalse(coalescer.shouldReleaseBackgroundLease(isLoading: true, isSwitchingCompute: false))
    XCTAssertFalse(coalescer.shouldReleaseBackgroundLease(isLoading: false, isSwitchingCompute: true))

    // Coalescing overlapping transitions: latest request wins without dropping.
    coalescer.enqueue(.switchGpuLayers(0, reason: "lock"))
    XCTAssertFalse(coalescer.shouldReleaseBackgroundLease(isLoading: false, isSwitchingCompute: false))
    coalescer.enqueue(.switchGpuLayers(99, reason: "unlock"))
    XCTAssertEqual(coalescer.pending, .switchGpuLayers(99, reason: "unlock"))
    coalescer.enqueue(.unloadIdle(reason: "idle_bg"))
    XCTAssertEqual(coalescer.pending, .unloadIdle(reason: "idle_bg"))

    // Pending action suppresses prewarm even in foreground.
    XCTAssertFalse(coalescer.shouldPrewarmAfterSwitch(usePrefixCache: true, targetLayers: 99, isAppActive: true))
    XCTAssertFalse(coalescer.shouldPrewarmAfterSwitch(usePrefixCache: true, targetLayers: 0, isAppActive: false))

    // Post-load: pending unloadIdle wins and clears pending.
    XCTAssertEqual(
      coalescer.resolveAfterLoad(loadedLayers: 99, usePrefixCache: true, isAppActive: true),
      .unloadForIdle(reason: "idle_bg")
    )
    XCTAssertNil(coalescer.pending)

    // Post-load: pending switch to different layers triggers reloadForSwitch and clears pending.
    coalescer.enqueue(.switchGpuLayers(0, reason: "entered_bg"))
    XCTAssertEqual(
      coalescer.resolveAfterLoad(loadedLayers: 99, usePrefixCache: true, isAppActive: false),
      .reloadForSwitch(.switchGpuLayers(0, reason: "entered_bg"))
    )
    XCTAssertNil(coalescer.pending)

    // Post-load: pending switch to same layers keeps instance loaded without prewarming yet.
    coalescer.enqueue(.switchGpuLayers(0, reason: "duplicate_bg"))
    XCTAssertEqual(
      coalescer.resolveAfterLoad(loadedLayers: 0, usePrefixCache: true, isAppActive: false),
      .keepLoaded(prewarm: false)
    )
    XCTAssertNotNil(coalescer.takePending())
    XCTAssertNil(coalescer.pending)

    // No pending action: Metal prewarm only in foreground; CPU prewarm allowed in background.
    XCTAssertEqual(
      coalescer.resolveAfterLoad(loadedLayers: 99, usePrefixCache: true, isAppActive: false),
      .keepLoaded(prewarm: false)
    )
    XCTAssertEqual(
      coalescer.resolveAfterLoad(loadedLayers: 99, usePrefixCache: true, isAppActive: true),
      .keepLoaded(prewarm: true)
    )
    XCTAssertEqual(
      coalescer.resolveAfterLoad(loadedLayers: 0, usePrefixCache: true, isAppActive: false),
      .keepLoaded(prewarm: true)
    )
    XCTAssertEqual(
      coalescer.resolveAfterLoad(loadedLayers: 0, usePrefixCache: false, isAppActive: true),
      .keepLoaded(prewarm: false)
    )
    XCTAssertTrue(coalescer.shouldReleaseBackgroundLease(isLoading: false, isSwitchingCompute: false))
  }

  func testSetupReadinessEvaluationAndAutoPresentGating() {
    let allReady = SetupReadiness.evaluate(SetupReadinessInput(
      micPermission: .granted,
      locationPermission: .always,
      bluetoothPermission: .granted,
      sttModelPresent: true,
      llmModelPresent: true,
      ttsModelPresent: true,
      hasGoogleAPIKey: true,
      hasHomeDestination: true,
      hondaConnected: true,
      hondaRegisteredButtons: [.ent, .up, .down, .back],
      hasSavedOBD2Adapter: true,
      obd2Connected: true,
      bikeProfileName: "Honda CB350RS",
      spotifyConnected: true
    ))
    XCTAssertEqual(allReady.permissionsStatus, .ready)
    XCTAssertEqual(allReady.voiceModelsStatus, .ready)
    XCTAssertEqual(allReady.navAndHomeStatus, .ready)
    XCTAssertEqual(allReady.bikeAndBLEStatus, .ready)
    XCTAssertEqual(allReady.spotifyAndControlsStatus, .ready)
    XCTAssertFalse(allReady.hasMissingCoreSetup)
    XCTAssertFalse(allReady.hasAnyIncomplete)
    XCTAssertEqual(allReady.incompleteCount, 0)

    // Core ready, optional items incomplete (Home unset, Bike/Spotify disconnected).
    let optionalOnly = SetupReadiness.evaluate(SetupReadinessInput(
      micPermission: .granted,
      locationPermission: .whenInUse,
      bluetoothPermission: .granted,
      sttModelPresent: true,
      llmModelPresent: true,
      ttsModelPresent: true,
      hasGoogleAPIKey: true,
      hasHomeDestination: false,
      hondaConnected: false,
      hondaRegisteredButtons: [],
      hasSavedOBD2Adapter: false,
      obd2Connected: false,
      bikeProfileName: "Honda CB350RS",
      spotifyConnected: false
    ))
    XCTAssertEqual(optionalOnly.permissionsStatus, .ready)
    XCTAssertEqual(optionalOnly.navAndHomeStatus, .optional)
    XCTAssertEqual(optionalOnly.bikeAndBLEStatus, .optional)
    XCTAssertEqual(optionalOnly.spotifyAndControlsStatus, .optional)
    XCTAssertFalse(optionalOnly.hasMissingCoreSetup)
    XCTAssertTrue(optionalOnly.hasAnyIncomplete)

    // Missing core setup (API key + models + mic).
    let missingCore = SetupReadiness.evaluate(SetupReadinessInput(
      micPermission: .denied,
      locationPermission: .notDetermined,
      bluetoothPermission: .notDetermined,
      sttModelPresent: false,
      llmModelPresent: false,
      ttsModelPresent: false,
      hasGoogleAPIKey: false,
      hasHomeDestination: false,
      hondaConnected: false,
      hondaRegisteredButtons: [],
      hasSavedOBD2Adapter: false,
      obd2Connected: false,
      bikeProfileName: "Honda CB350RS",
      spotifyConnected: false
    ))
    XCTAssertEqual(missingCore.permissionsStatus, .incomplete)
    XCTAssertEqual(missingCore.voiceModelsStatus, .incomplete)
    XCTAssertEqual(missingCore.navAndHomeStatus, .incomplete)
    XCTAssertTrue(missingCore.hasMissingCoreSetup)
    XCTAssertTrue(missingCore.hasAnyIncomplete)

    // Auto-presentation must NEVER fire unless sceneIsActive == true (no CB background wakes).
    XCTAssertFalse(SetupReadiness.shouldAutoPresent(
      dismissedVersion: 0,
      currentVersion: 1,
      sceneIsActive: false,
      hasMissingCoreSetup: true
    ))
    XCTAssertTrue(SetupReadiness.shouldAutoPresent(
      dismissedVersion: 0,
      currentVersion: 1,
      sceneIsActive: true,
      hasMissingCoreSetup: true
    ))
    XCTAssertFalse(SetupReadiness.shouldAutoPresent(
      dismissedVersion: 1,
      currentVersion: 1,
      sceneIsActive: true,
      hasMissingCoreSetup: true
    ))
    XCTAssertFalse(SetupReadiness.shouldAutoPresent(
      dismissedVersion: 0,
      currentVersion: 1,
      sceneIsActive: true,
      hasMissingCoreSetup: false
    ))
  }

  func testAppStateHomeDestinationRoundTripAndLegacyDecode() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("motocue-home-state-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    // 1. Legacy app_state.json without homeDestination decodes cleanly.
    let legacyJSON = """
    {
      "fuelTank": {
        "capacityL": 15.0,
        "lastRefillAtMs": 1700000000000,
        "remainingL": 11.5,
        "reserveL": 2.0
      }
    }
    """
    let stateURL = tempDir.appendingPathComponent("app_state.json")
    try legacyJSON.data(using: .utf8)!.write(to: stateURL)

    let storage = RideStorage(baseDirectoryURL: tempDir)
    let legacyLoaded = await storage.loadAppState()
    XCTAssertEqual(legacyLoaded.fuelTank.remainingL, 11.5, accuracy: 0.001)
    XCTAssertNil(legacyLoaded.homeDestination)

    // 2. Round-trip with homeDestination persists all fields.
    var updated = legacyLoaded
    updated.homeDestination = SavedDestination(
      name: "Home",
      address: "Bandra West, Mumbai",
      latitude: 19.0596,
      longitude: 72.8295,
      placeId: "ChIJhome456"
    )
    await storage.saveAppState(updated)
    let reloaded = await storage.loadAppState()
    XCTAssertEqual(reloaded.homeDestination, updated.homeDestination)
  }

  func testCallKitPolicyRetriesTransientHelperXPCErrorsOnce() {
    let xpcInvalid = NSError(domain: NSCocoaErrorDomain, code: NSXPCConnectionInvalid)
    let xpcInterrupted = NSError(domain: NSCocoaErrorDomain, code: NSXPCConnectionInterrupted)
    let unrelated = NSError(domain: "com.apple.CallKit.error.requesttransaction", code: 1)

    XCTAssertTrue(CallKitPolicy.shouldRetryStartAfterError(xpcInvalid, alreadyRetried: false))
    XCTAssertTrue(CallKitPolicy.shouldRetryStartAfterError(xpcInterrupted, alreadyRetried: false))
    XCTAssertFalse(CallKitPolicy.shouldRetryStartAfterError(xpcInvalid, alreadyRetried: true))
    XCTAssertFalse(CallKitPolicy.shouldRetryStartAfterError(unrelated, alreadyRetried: false))
  }

  func testRideLogFastPathAndSTTMishearingPhrases() {
    let sample = TelemetrySample(
      timestampMs: 1_700_000_000_000,
      rpm: 2400,
      speedKmh: 45,
      mapKpa: 60,
      throttlePct: 22,
      stftB1Pct: 1.5,
      iatC: 32,
      oilTempC: 87,
      fuelRateLh: 1.2,
      kmpl: 37.5,
      ridingState: .constant
    )
    let snap = LiveContextSnapshot(
      connected: true,
      riding: true,
      fuelModel: .ols,
      latest: sample,
      remainingFuelL: 14.0,
      tankCapacityL: 15.0,
      estRangeKm: 196,
      rideDistanceKm: 5.04,
      rideFuelUsedL: 0.14,
      rideDurationSec: 900,
      rideAvgKmpl: 36.0,
      rideAvgRpm: 2100,
      milOn: false,
      dtcCount: 0,
      milDistanceKm: 0,
      sweepHz: 4.5
    )

    for phrase in ["Ride stats", "Bike status please", "Now I am asking for the state statistics of my bike.", "Please get me the right statistics current"] {
      let ans = DeterministicIntentRouter.tryDeterministicAnswer(query: phrase, snap: snap)
      XCTAssertEqual(ans?.intent, "ride_summary", "Expected ride_summary for: \(phrase)")
    }

    for oilPhrase in ["Oil temp", "what's what's my engine old temperature", "Okay what is why engineering temperature"] {
      let ans = DeterministicIntentRouter.tryDeterministicAnswer(query: oilPhrase, snap: snap)
      XCTAssertEqual(ans?.intent, "oil_temp", "Expected oil_temp for: \(oilPhrase)")
    }

    let navSnap = NavigationSnapshot(
      active: true,
      dest: "Pahadi High School",
      etaMin: 8,
      remKm: 5.1,
      nextStep: "Turn right",
      nextDistM: 400,
      jamAheadKm: 0,
      onFlyover: false,
      altSaveMin: 0
    )
    let destAns = DeterministicIntentRouter.tryNavigationIntent(
      query: "Okay what is my destination",
      navSnapshot: navSnap
    )
    XCTAssertEqual(destAns?.answer.intent, "nav_destination")
    XCTAssertTrue(destAns?.answer.text.contains("Pahadi High School") == true)

    XCTAssertEqual(DeterministicIntentRouter.parsePOISearchIntent("next bike service")?.category, .mechanic)
    XCTAssertEqual(DeterministicIntentRouter.parsePOISearchIntent("closest service")?.category, .mechanic)
    XCTAssertNil(DeterministicIntentRouter.parsePOISearchIntent("Turn left onto service road"))

    let playlists = [SpotifyPlaylist(id: "1", uri: "spotify:playlist:1", name: "Stardust", trackCount: 20)]
    let spotifyRes = DeterministicIntentRouter.trySpotifyIntent(
      query: "Play Stardust, please.",
      isConnected: true,
      playlists: playlists
    )
    XCTAssertEqual(spotifyRes?.command, SpotifyVoiceCommand.playPlaylist(query: "stardust"))
  }
}
