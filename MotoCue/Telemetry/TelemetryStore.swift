import Foundation
import UIKit

/// Separate observable clock for 5 Hz live telemetry UI refreshes so root tab views
/// (e.g. `BluetoothTelemetryView` and its `ridesHistorySection`) never re-evaluate on ticks.
@MainActor
final class TelemetryDisplayClock: ObservableObject {
  @Published fileprivate(set) var tick = 0
}

@MainActor
final class TelemetryStore: ObservableObject {
  @Published private(set) var bleState: String = "unknown"
  @Published private(set) var phase: String = "idle"
  @Published private(set) var isScanning = false
  @Published private(set) var isPolling = false
  @Published private(set) var isRecording = false
  @Published private(set) var isMockMode = false
  @Published private(set) var reconnecting = false
  @Published private(set) var reconnectAttempt = 0
  @Published private(set) var devices: [OBD2DiscoveredDevice] = []
  @Published private(set) var connectedDeviceId: String?
  @Published private(set) var connectedDeviceName: String?
  @Published private(set) var connectingDeviceId: String?
  @Published private(set) var selectedEndpoints: OBD2UartEndpoints?
  @Published private(set) var writeWithoutResponse = false
  @Published private(set) var initReport: ELMInitReport?
  @Published private(set) var healthCheck: ELMHealthCheck?
  @Published private(set) var supportedPids: [Int] = []
  @Published private(set) var pidModes: [Int: String] = [:]
  private(set) var metrics: [Int: PidMetricSnapshot] = [:]
  @Published private(set) var statusMessage = "Ready to scan"
  @Published private(set) var errorMessage: String?

  private(set) var sweepHz: Double = 0
  private(set) var cmdRateHz: Double = 0
  private(set) var avgLatencyMs: Int?
  private(set) var minLatencyMs: Int?
  private(set) var maxLatencyMs: Int?
  private(set) var totalCommands = 0
  private(set) var totalErrors = 0

  @Published var fuelModelMode: OBDFuelModelMode = .ols {
    didSet {
      UserDefaults.standard.set(fuelModelMode.rawValue, forKey: Self.fuelModelKey)
      manager.setFuelModel(fuelModelMode.rawValue)
    }
  }
  private(set) var fuelTank: FuelTankState = .makeDefault()
  @Published private(set) var activeBikeProfile: BikeProfile = .cb350rs
  @Published private(set) var customBikeProfiles: [BikeProfile] = []
  @Published private(set) var homeDestination: SavedDestination?
  @Published private(set) var lastAdapter: SavedAdapterInfo?
  @Published private(set) var rides: [RideSummary] = []
  @Published private(set) var activeRide: RideSummary?
  @Published var keepScreenAwake = false {
    didSet {
      UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
      manager.setAppContext(appState: appStateString, screenAwake: keepScreenAwake)
    }
  }

  /// Throttled UI refresh clock (~5 Hz) observed only by live telemetry leaf views.
  let displayClock = TelemetryDisplayClock()
  var isTelemetryScreenVisible = false
  private var telemetryVisibilityCount = 0

  func beginTelemetryDisplay() {
    telemetryVisibilityCount += 1
    isTelemetryScreenVisible = true
  }

  func endTelemetryDisplay() {
    telemetryVisibilityCount = max(0, telemetryVisibilityCount - 1)
    isTelemetryScreenVisible = telemetryVisibilityCount > 0
  }

  let ringBuffer = TelemetryRingBuffer()
  private let manager: OBD2Manager
  private let storage = RideStorage()

  static let autoRecordRideKey = "motocue.autoRecordRideCSV"
  private static let fuelModelKey = "motocue.fuelModelMode"
  private static let uiThrottleMs: Int64 = 200

  private var lastUiEmitMs: Int64 = 0
  private var lastSampleAtMs: Int64 = 0
  private var lastSpeedKmh: Double?
  private var lastFuelRateLh: Double?
  private var activeRideRpmSum = 0.0
  private var activeRideRpmCount = 0
  private var tripStats = TripStatsAccumulator()
  private var rideAccumulator = RideTelemetryAccumulator()
  private var activeSessionDeviceId: String?
  private var mockTimer: Timer?
  private var mockTick = 0
  private var appStateString = "active"
  private var didMutateFuelTank = false
  private var didMutateLastAdapter = false
  private var didMutateBikeProfiles = false
  private var didMutateHomeDestination = false
  private var observers: [NSObjectProtocol] = []
  private weak var rideLogger: RideSessionLogger?

  func attachRideLogger(_ logger: RideSessionLogger) {
    rideLogger = logger
  }

  var eventLogSnapshot: RideTelemetrySnapshotPayload {
    let latest = ringBuffer.getLatest()
    let est = latest.flatMap {
      OBDFuelEstimator.estimate(
        rpm: $0.rpm,
        mapKpa: $0.mapKpa,
        speedKmh: $0.speedKmh,
        iatC: $0.iatC,
        stftPct: $0.stftB1Pct,
        mode: fuelModelMode,
        params: activeBikeProfile.fuelModel
      )
    }
    return RideTelemetrySnapshotPayload(
      rpm: latest?.rpm,
      speedKmh: latest?.speedKmh,
      mapKpa: latest?.mapKpa,
      oilTempC: latest?.oilTempC,
      iatC: latest?.iatC,
      estFuelLh: est?.fuelRateLh,
      estKmpl: est?.kmpl,
      fuelRemainingL: (fuelTank.remainingL * 100.0).rounded() / 100.0,
      obdConnected: connectedDeviceId != nil
    )
  }

  init(manager: OBD2Manager = .shared) {
    self.manager = manager
    if let rawFuel = UserDefaults.standard.string(forKey: Self.fuelModelKey),
       let parsed = OBDFuelModelMode(rawValue: rawFuel)
    {
      self.fuelModelMode = parsed
    }

    appStateString = UIApplication.shared.applicationState == .active ? "active" : "background"
    manager.setFuelModel(fuelModelMode.rawValue)
    manager.setAppContext(appState: appStateString, screenAwake: keepScreenAwake)

    bindManagerCallbacks()
    installLifecycleObservers()

    Task {
      await loadPersistedState()
    }
  }

  deinit {
    mockTimer?.invalidate()
    for obs in observers {
      NotificationCenter.default.removeObserver(obs)
    }
  }

  // MARK: - Running Engine Acoustic Check (parity with useVoiceMode.ts)

  /// PID 0C is polled ~6.7 Hz; require freshness <= 3s, no error, and > 0 RPM.
  func hasRunningEngine(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Bool {
    guard connectedDeviceId != nil, isPolling, !isMockMode else { return false }
    guard let rpm = metrics[0x0C], let at = rpm.lastTimestampMs else { return false }
    return nowMs >= at && (nowMs - at) <= 3_000 && rpm.lastError == nil && (rpm.numericValue ?? 0) > 0
  }

  var tripDisplay: TripStatsDisplay {
    tripStats.display
  }

  func resetTripStats() {
    tripStats.reset()
    rideAccumulator.reset()
    displayClock.tick &+= 1
  }

  var rideAggregates: RideAggregatesSnapshot {
    rideAccumulator.snapshot()
  }

  var liveSnapshot: LiveContextSnapshot {
    let ride = activeRide
    let agg = rideAccumulator.snapshot()
    let rideAvgKmpl = ride?.avgKmpl ?? agg.avgKmpl
    let rideAvgRpm = (ride != nil && activeRideRpmCount > 0)
      ? (activeRideRpmSum / Double(activeRideRpmCount)).rounded()
      : agg.avgRpm
    let estRangeKm = LiveContextSnapshot.estimateConservativeRangeKm(
      remainingL: fuelTank.remainingL,
      avgKmpl: rideAvgKmpl ?? activeBikeProfile.fuelModel.fallbackKmpl,
      reserveL: fuelTank.reserveL)
    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
    let durationSec = ride.map { max(0, Double(nowMs - $0.startedAtMs) / 1000.0) } ?? agg.durationSec
    let rideAvgSpeedKmh: Double?
    if let ride, durationSec >= 2.0 {
      rideAvgSpeedKmh = (ride.distanceEstKm / (durationSec / 3_600.0)).rounded()
    } else {
      rideAvgSpeedKmh = agg.movingAvgSpeedKmh ?? agg.overallAvgSpeedKmh
    }
    let rideMaxSpeedKmh: Double? = ride.flatMap { $0.maxSpeedKmh > 0 ? $0.maxSpeedKmh : nil } ?? agg.maxSpeedKmh
    let rideDistanceKm = ride?.distanceEstKm ?? agg.distanceKm
    let rideFuelUsedL = ride?.estFuelUsedL ?? agg.fuelUsedL

    return LiveContextSnapshot(
      connected: connectedDeviceId != nil,
      riding: isRecording,
      fuelModel: fuelModelMode,
      latest: ringBuffer.getLatest(),
      remainingFuelL: fuelTank.remainingL,
      tankCapacityL: fuelTank.capacityL,
      estRangeKm: estRangeKm,
      rideDistanceKm: rideDistanceKm,
      rideFuelUsedL: rideFuelUsedL,
      rideDurationSec: durationSec,
      rideAvgKmpl: rideAvgKmpl,
      rideAvgRpm: rideAvgRpm,
      rideMaxSpeedKmh: rideMaxSpeedKmh,
      rideAvgSpeedKmh: rideAvgSpeedKmh,
      rideAggregates: agg.hasData ? agg : nil,
      bikeProfile: activeBikeProfile,
      milOn: healthCheck?.milOn,
      dtcCount: healthCheck?.dtcCount,
      milDistanceKm: healthCheck?.milDistanceKm,
      sweepHz: sweepHz)
  }

  // MARK: - BLE & Ride Actions

  func startScan() {
    manager.startScan(durationSeconds: 8.0)
  }

  func stopScan() {
    manager.stopScan()
  }

  func connectDevice(_ device: OBD2DiscoveredDevice, savedEndpoints: OBD2UartEndpoints? = nil) {
    if isMockMode { stopMockSession() }
    manager.connect(deviceId: device.id, name: device.name, endpoints: savedEndpoints)
  }

  func reconnectLastAdapter() {
    guard let lastAdapter else { return }
    if isMockMode { stopMockSession() }
    manager.connect(deviceId: lastAdapter.deviceId, name: lastAdapter.name, endpoints: lastAdapter.endpoints)
  }

  func cancelConnect() {
    activeSessionDeviceId = nil
    manager.disconnect()
  }

  func clearError() {
    errorMessage = nil
    manager.clearError()
  }

  func disconnect() {
    activeSessionDeviceId = nil
    rideAccumulator.reset()
    if isMockMode {
      stopMockSession()
      return
    }
    manager.disconnect()
  }

  func setPidMode(pid: Int, mode: String) {
    pidModes[pid] = mode
    if !isMockMode {
      manager.setPidMode(pid: pid, mode: mode)
    }
  }

  func startRideRecording() {
    guard !isRecording, connectedDeviceId != nil else { return }
    lastSampleAtMs = 0
    lastSpeedKmh = nil
    lastFuelRateLh = nil
    activeRideRpmSum = 0
    activeRideRpmCount = 0
    if !reconnecting {
      rideAccumulator.reset()
    }
    manager.startRide(
      fuelModel: fuelModelMode.rawValue,
      milOn: healthCheck?.milOn,
      dtcCount: healthCheck?.dtcCount,
      milDistanceKm: healthCheck?.milDistanceKm,
      rideIdOverride: rideLogger?.activeRideID,
      fileStemOverride: rideLogger?.activeFileStem)
  }

  func autoStartRideRecordingIfEnabled(trigger: String) {
    guard UserDefaults.standard.bool(forKey: Self.autoRecordRideKey),
          connectedDeviceId != nil,
          isPolling,
          !isMockMode,
          !isRecording
    else { return }
    print("TELEMETRY: auto-starting CSV ride recording (\(trigger))")
    startRideRecording()
  }

  func stopRideRecording() {
    guard isRecording else { return }
    manager.stopRide()
    lastSampleAtMs = 0
    lastSpeedKmh = nil
    lastFuelRateLh = nil
  }

  var availableBikeProfiles: [BikeProfile] {
    BikeProfileCatalog.allProfiles(custom: customBikeProfiles)
  }

  func isCustomizedBuiltInProfile(_ id: String) -> Bool {
    BikeProfileCatalog.isCustomizedBuiltIn(id, custom: customBikeProfiles)
  }

  func selectBikeProfile(id: String) {
    didMutateBikeProfiles = true
    let resolved = BikeProfileCatalog.resolveActive(id: id, custom: customBikeProfiles)
    applyActiveProfile(resolved, syncTank: true)
    persistAppState()
  }

  func saveBikeProfile(_ profile: BikeProfile) {
    didMutateBikeProfiles = true
    let clean = BikeProfileCatalog.sanitized(profile)
    customBikeProfiles = BikeProfileCatalog.upsert(clean, in: customBikeProfiles)
    let resolved = BikeProfileCatalog.resolveActive(id: clean.id, custom: customBikeProfiles)
    applyActiveProfile(resolved, syncTank: true)
    persistAppState()
  }

  func duplicateActiveBikeProfile() -> BikeProfile {
    didMutateBikeProfiles = true
    let existing = Set(availableBikeProfiles.map(\.id))
    let duplicate = BikeProfileCatalog.makeDuplicate(of: activeBikeProfile, existingIds: existing)
    customBikeProfiles = BikeProfileCatalog.upsert(duplicate, in: customBikeProfiles)
    applyActiveProfile(duplicate, syncTank: false)
    persistAppState()
    return duplicate
  }

  func resetOrDeleteBikeProfile(id: String) {
    didMutateBikeProfiles = true
    customBikeProfiles = BikeProfileCatalog.deleteOrReset(id: id, from: customBikeProfiles)
    let nextId = BikeProfileCatalog.isBuiltIn(id) ? id : BikeProfile.cb350rs.id
    let resolved = BikeProfileCatalog.resolveActive(id: nextId, custom: customBikeProfiles)
    applyActiveProfile(resolved, syncTank: true)
    persistAppState()
  }

  private func applyActiveProfile(_ profile: BikeProfile, syncTank: Bool) {
    activeBikeProfile = profile
    if syncTank {
      didMutateFuelTank = true
      fuelTank.capacityL = profile.tankCapacityL
      fuelTank.reserveL = min(profile.reserveL, profile.tankCapacityL)
      fuelTank.remainingL = min(fuelTank.remainingL, profile.tankCapacityL)
    }
    displayClock.tick &+= 1
  }

  func setHomeDestination(_ destination: SavedDestination?) {
    didMutateHomeDestination = true
    homeDestination = destination
    persistAppState()
  }

  private func persistedAppStateSnapshot() -> PersistedAppState {
    PersistedAppState(
      fuelTank: fuelTank,
      lastAdapter: lastAdapter,
      activeBikeProfileId: activeBikeProfile.id,
      customBikeProfiles: customBikeProfiles.isEmpty ? nil : customBikeProfiles,
      homeDestination: homeDestination
    )
  }

  private func persistAppState() {
    let state = persistedAppStateSnapshot()
    Task { await storage.saveAppState(state) }
  }

  func refillTank() {
    didMutateFuelTank = true
    fuelTank.remainingL = fuelTank.capacityL
    fuelTank.lastRefillAtMs = Int64(Date().timeIntervalSince1970 * 1000)
    displayClock.tick &+= 1
    persistAppState()
  }

  func deleteRide(_ ride: RideSummary) {
    Task {
      if let updated = await storage.deleteRide(ride) {
        rides = updated
      }
    }
  }

  func shareURL(for ride: RideSummary) async -> URL? {
    await storage.resolveRideFileURL(for: ride)
  }

  func shareEventLogURL(for ride: RideSummary) async -> URL? {
    await storage.resolveEventLogURL(for: ride)
  }

  func sendRawCommand(_ command: String) async -> ELMRawCommandResult {
    await withCheckedContinuation { continuation in
      manager.sendRawCommand(command) { result in
        continuation.resume(returning: result)
      }
    }
  }

  // MARK: - Mock OBD2 Session (for desk testing without hardware)

  func startMockSession() {
    disconnect()
    let sorted = ELM327Schedule.sortSupportedPids([0x0C, 0x0D, 0x0B, 0x11, 0x06, 0x03, 0x5C, 0x0F])
    isMockMode = true
    connectedDeviceId = "MOCK-ELM327"
    connectedDeviceName = "Mock CB350RS OBD2"
    supportedPids = sorted
    pidModes = ELM327Schedule.defaultPidModes(supportedPids: sorted)
    initMetrics(for: sorted)
    isPolling = true
    statusMessage = "Mock OBD2 connected (~5 Hz)"
    errorMessage = nil
    mockTick = 0

    mockTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.stepMockTick()
      }
    }
  }

  func stopMockSession() {
    mockTimer?.invalidate()
    mockTimer = nil
    if isRecording {
      manager.stopRide()
    }
    isMockMode = false
    clearLiveState("Disconnected")
  }

  private func stepMockTick() {
    mockTick += 1
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    let t = Double(mockTick)
    let rpm = (3200.0 + sin(t / 10.0) * 1200.0).rounded()
    let speed = (55.0 + sin(t / 12.0) * 20.0).rounded()
    let map = (52.0 + sin(t / 10.0) * 15.0).rounded()
    let tps = (25.0 + sin(t / 10.0) * 15.0).rounded()
    let oil = min(105.0, (72.0 + t * 0.05).rounded())

    let fakeSamples: [ELMDecodedPidValue] = [
      ELMDecodedPidValue(pidNumber: 0x0C, command: "010C", name: "Engine RPM", unit: "rpm", numericValue: rpm, formatted: "\(Int(rpm))", rawHex: "", known: true),
      ELMDecodedPidValue(pidNumber: 0x0D, command: "010D", name: "Vehicle Speed", unit: "km/h", numericValue: speed, formatted: "\(Int(speed)) km/h", rawHex: "", known: true),
      ELMDecodedPidValue(pidNumber: 0x0B, command: "010B", name: "Intake MAP", unit: "kPa", numericValue: map, formatted: "\(Int(map)) kPa", rawHex: "", known: true),
      ELMDecodedPidValue(pidNumber: 0x11, command: "0111", name: "Throttle Position", unit: "%", numericValue: tps, formatted: "\(Int(tps))%", rawHex: "", known: true),
      ELMDecodedPidValue(pidNumber: 0x06, command: "0106", name: "Short-Term Fuel Trim B1", unit: "%", numericValue: 0, formatted: "0%", rawHex: "", known: true),
      ELMDecodedPidValue(pidNumber: 0x5C, command: "015C", name: "Engine Oil Temp", unit: "°C", numericValue: oil, formatted: "\(Int(oil)) °C", rawHex: "", known: true),
    ]
    for item in fakeSamples {
      updateMetric(item, timestampMs: now)
    }
    sweepHz = 5.0
    cmdRateHz = 5.0
    ingestLiveSample(nowMs: now)
    if isRecording {
      manager.recordExternalSample(OBDRideCsvSample(
        timestampMs: now,
        sweepMs: 200,
        rpm: rpm,
        speedKmh: speed,
        mapKpa: map,
        throttlePct: tps,
        stftB1Pct: 0,
        iatC: 29,
        oilTempC: oil,
        fuelSys: "CL",
        slowPidPolled: "",
        polledPids: "0C,0D,0B,11,06,5C",
        sweepHz: 5.0,
        cmdRateHz: 5.0,
        interCmdDelayMs: 0,
        writeNoResp: false,
        appState: appStateString,
        screenAwake: keepScreenAwake,
        sweepErrors: 0
      ))
    }
    if appStateString == "active" {
      maybeBumpUiTick(nowMs: now)
    }
  }

  // MARK: - Private

  private func loadPersistedState() async {
    let appState = await storage.loadAppState()
    let recoveredRides = await storage.loadAndRecoverRides()
    if !didMutateBikeProfiles {
      let savedCustom = appState.customBikeProfiles ?? []
      customBikeProfiles = savedCustom
      activeBikeProfile = BikeProfileCatalog.resolveActive(id: appState.activeBikeProfileId, custom: savedCustom)
    }
    if !didMutateFuelTank {
      fuelTank = appState.fuelTank
    }
    if !didMutateLastAdapter {
      lastAdapter = appState.lastAdapter
    }
    if !didMutateHomeDestination {
      homeDestination = appState.homeDestination
    }
    var mergedById: [String: RideSummary] = [:]
    for r in recoveredRides { mergedById[r.id] = r }
    for r in rides { mergedById[r.id] = r }
    rides = mergedById.values.sorted { $0.startedAtMs > $1.startedAtMs }
    displayClock.tick &+= 1
    manager.refresh()
  }

  private func bindManagerCallbacks() {
    manager.onStateChange = { [weak self] state in
      Task { @MainActor [weak self] in
        self?.handleNativeState(state)
      }
    }
    manager.onSamples = { [weak self] batch in
      Task { @MainActor [weak self] in
        self?.handleNativeSamples(batch)
      }
    }
    manager.onRideUpdate = { [weak self] dict in
      guard let summary = RideSummary(dictionary: dict) else { return }
      Task { @MainActor [weak self] in
        self?.handleNativeRideUpdate(summary)
      }
    }
    manager.onRollup = { [weak self] payload in
      // RideSessionLogger is lock/queue thread-safe; log directly so rollups never stall behind MainActor.
      self?.rideLogger?.recordTelemetryRollup(dictionary: payload)
    }
  }

  private func installLifecycleObservers() {
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.appStateString = "active"
          self.manager.setAppContext(appState: "active", screenAwake: self.keepScreenAwake)
          if self.isTelemetryScreenVisible {
            self.displayClock.tick &+= 1
          }
        }
      },
      center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.appStateString = "background"
          self.manager.setAppContext(appState: "background", screenAwake: self.keepScreenAwake)
          if self.didMutateFuelTank || self.didMutateBikeProfiles || self.didMutateHomeDestination {
            let persisted = self.persistedAppStateSnapshot()
            await self.storage.saveAppState(persisted)
          }
        }
      },
    ]
  }

  private func handleNativeState(_ state: OBD2StateSnapshot) {
    guard !isMockMode else { return }
    let prevConnected = connectedDeviceId
    let wasPolling = isPolling
    let becameConnected = prevConnected == nil && state.connectedDeviceId != nil
    let becameDisconnected = prevConnected != nil && state.connectedDeviceId == nil

    if becameDisconnected {
      clearLiveState(state.statusMessage, preserveRideAggregates: state.reconnecting)
    }

    bleState = state.bleState
    phase = state.phase
    isScanning = state.isScanning
    isPolling = state.isPolling
    reconnecting = state.reconnecting
    reconnectAttempt = state.reconnectAttempt
    devices = state.devices
    connectedDeviceId = state.connectedDeviceId
    connectedDeviceName = state.connectedDeviceName
    connectingDeviceId = state.connectingDeviceId
    selectedEndpoints = state.endpoints
    writeWithoutResponse = state.writeWithoutResponse
    initReport = state.initReport
    if let hc = state.healthCheck { healthCheck = hc }
    supportedPids = state.supportedPids
    pidModes = state.pidModes
    statusMessage = state.statusMessage
    if let err = state.errorMessage, !err.isEmpty, err != errorMessage {
      rideLogger?.recordError(subsystem: "obd2", message: err, recoverable: true)
    }
    errorMessage = state.errorMessage
    sweepHz = state.sweepHz
    cmdRateHz = state.cmdRateHz
    avgLatencyMs = state.avgLatencyMs
    minLatencyMs = state.minLatencyMs
    maxLatencyMs = state.maxLatencyMs
    totalCommands = state.totalCommands
    totalErrors = state.totalErrors

    if becameConnected {
      initMetrics(for: state.supportedPids)
      if activeSessionDeviceId != state.connectedDeviceId {
        rideAccumulator.reset()
        activeSessionDeviceId = state.connectedDeviceId
      }
      if let ep = state.endpoints, let devId = state.connectedDeviceId {
        let saved = SavedAdapterInfo(deviceId: devId, name: state.connectedDeviceName, endpoints: ep)
        didMutateLastAdapter = true
        lastAdapter = saved
        persistAppState()
      }
    }
    if !wasPolling && state.isPolling {
      autoStartRideRecordingIfEnabled(trigger: "obd2_polling")
    }
    if becameConnected || becameDisconnected {
      displayClock.tick &+= 1
    }
  }

  private func handleNativeSamples(_ batch: OBD2SampleBatch) {
    guard !isMockMode, connectedDeviceId != nil else { return }
    sweepHz = batch.sweepHz
    cmdRateHz = batch.cmdRateHz
    avgLatencyMs = batch.avgLatencyMs
    minLatencyMs = batch.minLatencyMs
    maxLatencyMs = batch.maxLatencyMs
    totalCommands = batch.totalCommands
    totalErrors = batch.totalErrors
    writeWithoutResponse = batch.writeWithoutResponse

    for item in batch.decoded {
      updateMetric(item, timestampMs: batch.timestampMs)
    }
    ingestLiveSample(nowMs: batch.timestampMs)
    maybeBumpUiTick(nowMs: batch.timestampMs)
  }

  private func handleNativeRideUpdate(_ summary: RideSummary) {
    let isEnded = summary.endedAtMs != nil
    if !isEnded && summary.hasCSV {
      if rideLogger?.isActive == true {
        rideLogger?.bindCSV(fileName: summary.fileName)
      } else {
        let stem = summary.fileName.lowercased().hasSuffix(".csv")
          ? String(summary.fileName.dropLast(4))
          : nil
        rideLogger?.beginTrigger(
          .obd2CSV,
          preferredRideID: summary.id,
          preferredFileStem: stem,
          initialCsvFileName: summary.fileName
        )
      }
    }

    var merged = summary
    if let idx = rides.firstIndex(where: { $0.id == summary.id }) {
      rides[idx].merge(with: summary)
      merged = rides[idx]
    } else {
      rides.insert(summary, at: 0)
    }
    if isEnded {
      if activeRide?.id == summary.id {
        activeRide = nil
        isRecording = false
      }
      rideLogger?.endTrigger(.obd2CSV, reason: "obd2_stopped")
      persistAppState()
    } else {
      activeRide = merged
      isRecording = true
    }
    Task { await storage.upsertRideSummary(merged) }
  }

  func handleEventLogSummaryUpdate(_ summary: RideSummary) {
    var merged = summary
    if let idx = rides.firstIndex(where: { $0.id == summary.id }) {
      rides[idx].merge(with: summary)
      merged = rides[idx]
    } else {
      rides.insert(summary, at: 0)
    }
    if activeRide?.id == summary.id {
      activeRide = merged
    }
    Task { await storage.upsertRideSummary(merged) }
  }

  private func initMetrics(for pids: [Int]) {
    var map: [Int: PidMetricSnapshot] = [:]
    for pid in pids {
      let entry = ELMPidCatalog.entries[pid]
      map[pid] = PidMetricSnapshot(
        pidNumber: pid,
        name: entry?.name ?? String(format: "PID 0x%02X", pid),
        unit: entry?.unit ?? "",
        numericValue: nil,
        formatted: "—",
        lastTimestampMs: nil,
        lastError: nil)
    }
    metrics = map
  }

  private func updateMetric(_ decoded: ELMDecodedPidValue, timestampMs: Int64) {
    var snap = metrics[decoded.pidNumber] ?? PidMetricSnapshot(
      pidNumber: decoded.pidNumber,
      name: decoded.name,
      unit: decoded.unit,
      numericValue: nil,
      formatted: "—",
      lastTimestampMs: nil,
      lastError: nil)
    snap.numericValue = decoded.numericValue
    snap.formatted = decoded.formatted
    snap.lastTimestampMs = timestampMs
    snap.lastError = nil
    metrics[decoded.pidNumber] = snap
  }

  private func ingestLiveSample(nowMs: Int64) {
    let rpm = metrics[0x0C]?.numericValue
    let speedKmh = metrics[0x0D]?.numericValue
    let mapKpa = metrics[0x0B]?.numericValue
    let throttlePct = metrics[0x11]?.numericValue
    let stftB1Pct = metrics[0x06]?.numericValue
    let iatC = metrics[0x0F]?.numericValue
    let oilTempC = metrics[0x5C]?.numericValue

    let ridingState = OBDFuelEstimator.classifyRidingState(prevSpeedKmh: lastSpeedKmh, nextSpeedKmh: speedKmh)
    let est = OBDFuelEstimator.estimate(
      rpm: rpm,
      mapKpa: mapKpa,
      speedKmh: speedKmh,
      iatC: iatC,
      stftPct: stftB1Pct,
      mode: fuelModelMode,
      params: activeBikeProfile.fuelModel)

    let sample = TelemetrySample(
      timestampMs: nowMs,
      rpm: rpm,
      speedKmh: speedKmh,
      mapKpa: mapKpa,
      throttlePct: throttlePct,
      stftB1Pct: stftB1Pct,
      iatC: iatC,
      oilTempC: oilTempC,
      fuelRateLh: est.fuelRateLh,
      kmpl: est.kmpl,
      ridingState: ridingState)

    let dtMs = lastSampleAtMs > 0 ? (nowMs - lastSampleAtMs) : 0
    let distKm = dtMs > 0
      ? OBDFuelEstimator.integrateDistanceKm(prevSpeedKmh: lastSpeedKmh, nextSpeedKmh: speedKmh, deltaMs: dtMs)
      : 0
    let usedL = dtMs > 0
      ? OBDFuelEstimator.integrateFuelUsedL(prevRateLh: lastFuelRateLh, nextRateLh: est.fuelRateLh, deltaMs: dtMs)
      : 0
    if dtMs > 0 {
      if usedL > 0 {
        didMutateFuelTank = true
        fuelTank.remainingL = max(0, fuelTank.remainingL - usedL)
      }
      tripStats.record(
        deltaMs: dtMs,
        distanceKm: distKm,
        fuelUsedL: usedL,
        rpm: rpm
      )
      if activeRide != nil, let rpm {
        activeRideRpmSum += rpm
        activeRideRpmCount += 1
      }
    }
    rideAccumulator.record(
      sample: sample,
      deltaMs: dtMs,
      distanceKm: distKm,
      fuelUsedL: usedL,
      profile: activeBikeProfile
    )

    lastSampleAtMs = nowMs
    lastSpeedKmh = speedKmh
    lastFuelRateLh = est.fuelRateLh

    ringBuffer.push(sample)
  }

  private func clearLiveState(_ reason: String, preserveRideAggregates: Bool = false) {
    connectedDeviceId = nil
    connectedDeviceName = nil
    connectingDeviceId = nil
    isPolling = false
    selectedEndpoints = nil
    initReport = nil
    healthCheck = nil
    supportedPids = []
    pidModes = [:]
    metrics = [:]
    sweepHz = 0
    cmdRateHz = 0
    avgLatencyMs = nil
    minLatencyMs = nil
    maxLatencyMs = nil
    totalCommands = 0
    totalErrors = 0
    ringBuffer.clear()
    statusMessage = reason
    lastSampleAtMs = 0
    lastSpeedKmh = nil
    lastFuelRateLh = nil
    activeRideRpmSum = 0
    activeRideRpmCount = 0
    if !preserveRideAggregates {
      rideAccumulator.reset()
      activeSessionDeviceId = nil
    }
    displayClock.tick &+= 1
  }

  private func maybeBumpUiTick(nowMs: Int64) {
    guard appStateString == "active", isTelemetryScreenVisible, (nowMs - lastUiEmitMs) >= Self.uiThrottleMs else { return }
    lastUiEmitMs = nowMs
    displayClock.tick &+= 1
  }
}
