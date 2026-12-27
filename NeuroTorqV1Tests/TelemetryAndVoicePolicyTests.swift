import Foundation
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
}
