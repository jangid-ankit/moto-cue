import Foundation

/// Fixed-capacity ring buffer for live ~5–7 Hz telemetry samples.
/// Zero disk I/O and O(1) push; window stats are computed only when queried.
final class TelemetryRingBuffer {
  static let defaultCapacity = 1500 // 5 min @ 5 Hz

  private var buffer: [TelemetrySample?]
  private let capacity: Int
  private var head = 0
  private(set) var count = 0

  init(capacity: Int = TelemetryRingBuffer.defaultCapacity) {
    self.capacity = max(1, capacity)
    self.buffer = Array(repeating: nil, count: max(1, capacity))
  }

  func push(_ sample: TelemetrySample) {
    buffer[head] = sample
    head = (head + 1) % capacity
    if count < capacity {
      count += 1
    }
  }

  func clear() {
    for i in buffer.indices { buffer[i] = nil }
    head = 0
    count = 0
  }

  func getLatest() -> TelemetrySample? {
    guard count > 0 else { return nil }
    let idx = (head - 1 + capacity) % capacity
    return buffer[idx]
  }

  func getSamplesSince(_ sinceMs: Int64) -> [TelemetrySample] {
    var out: [TelemetrySample] = []
    out.reserveCapacity(count)
    for i in 0..<count {
      let idx = (head - count + i + capacity) % capacity
      if let item = buffer[idx], item.timestampMs >= sinceMs {
        out.append(item)
      }
    }
    return out
  }

  func computeWindowStats(
    windowSeconds: Int,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) -> WindowStats {
    let samples = getSamplesSince(nowMs - Int64(windowSeconds) * 1000)
    var states: [OBDRidingState: Int] = [
      .acceleration: 0,
      .constant: 0,
      .deceleration: 0,
      .stopped: 0,
    ]
    guard !samples.isEmpty else {
      return WindowStats(
        windowSeconds: windowSeconds,
        sampleCount: 0,
        avgRpm: nil,
        maxRpm: nil,
        avgSpeedKmh: nil,
        maxSpeedKmh: nil,
        avgMapKpa: nil,
        avgFuelLh: nil,
        avgKmpl: nil,
        avgStftPct: nil,
        maxOilTempC: nil,
        latestOilTempC: nil,
        latestIatC: nil,
        stateBreakdownPct: states)
    }

    var rpmSum = 0.0, rpmN = 0, maxRpm = -Double.infinity
    var spdSum = 0.0, spdN = 0, maxSpd = -Double.infinity
    var mapSum = 0.0, mapN = 0
    var fuelSum = 0.0, fuelN = 0
    var kmplSum = 0.0, kmplN = 0
    var stftSum = 0.0, stftN = 0
    var maxOil = -Double.infinity
    var latestOil: Double?
    var latestIat: Double?

    for s in samples {
      states[s.ridingState, default: 0] += 1
      if let rpm = s.rpm {
        rpmSum += rpm
        rpmN += 1
        if rpm > maxRpm { maxRpm = rpm }
      }
      if let spd = s.speedKmh {
        spdSum += spd
        spdN += 1
        if spd > maxSpd { maxSpd = spd }
      }
      if let map = s.mapKpa {
        mapSum += map
        mapN += 1
      }
      if let fuel = s.fuelRateLh {
        fuelSum += fuel
        fuelN += 1
      }
      if let kmpl = s.kmpl, kmpl > 0 {
        kmplSum += kmpl
        kmplN += 1
      }
      if let stft = s.stftB1Pct {
        stftSum += stft
        stftN += 1
      }
      if let oil = s.oilTempC {
        latestOil = oil
        if oil > maxOil { maxOil = oil }
      }
      if let iat = s.iatC {
        latestIat = iat
      }
    }

    let total = Double(samples.count)
    func pct(_ state: OBDRidingState) -> Int {
      Int(((Double(states[state] ?? 0) / total) * 100.0).rounded())
    }

    return WindowStats(
      windowSeconds: windowSeconds,
      sampleCount: samples.count,
      avgRpm: rpmN > 0 ? Int((rpmSum / Double(rpmN)).rounded()) : nil,
      maxRpm: rpmN > 0 ? Int(maxRpm.rounded()) : nil,
      avgSpeedKmh: spdN > 0 ? ((spdSum / Double(spdN)) * 10).rounded() / 10 : nil,
      maxSpeedKmh: spdN > 0 ? Int(maxSpd.rounded()) : nil,
      avgMapKpa: mapN > 0 ? ((mapSum / Double(mapN)) * 10).rounded() / 10 : nil,
      avgFuelLh: fuelN > 0 ? ((fuelSum / Double(fuelN)) * 100).rounded() / 100 : nil,
      avgKmpl: kmplN > 0 ? ((kmplSum / Double(kmplN)) * 10).rounded() / 10 : nil,
      avgStftPct: stftN > 0 ? ((stftSum / Double(stftN)) * 10).rounded() / 10 : nil,
      maxOilTempC: maxOil > -Double.infinity ? maxOil : nil,
      latestOilTempC: latestOil,
      latestIatC: latestIat,
      stateBreakdownPct: [
        .acceleration: pct(.acceleration),
        .constant: pct(.constant),
        .deceleration: pct(.deceleration),
        .stopped: pct(.stopped),
      ])
  }
}

/// Formats compact plain-English telemetry facts appended ephemerally to the current
/// user turn so the static system prompt KV + short-conv prefix stays 100% cached.
enum BikePromptFormatter {
  static func formatLiveSnapshotForPrompt(_ snap: LiveContextSnapshot) -> String {
    if !snap.connected {
      let rangeStr = snap.estRangeKm.map { "\($0) km" } ?? "unavailable"
      return String(
        format: "LIVE BIKE STATUS: OBD2 disconnected, estimated fuel %.1f L of %.0f L, range %@.",
        snap.remainingFuelL, snap.tankCapacityL, rangeStr)
    }

    var parts: [String] = [
      "OBD2 connected (\(String(format: "%.1f", snap.sweepHz)) Hz)",
      snap.riding ? "recording ride" : "not recording",
    ]
    if let l = snap.latest {
      if let rpm = l.rpm { parts.append("\(Int(rpm.rounded())) RPM") }
      if let spd = l.speedKmh { parts.append("speed \(Int(spd.rounded())) km/h") }
      if let map = l.mapKpa { parts.append("manifold pressure \(Int(map.rounded())) kPa") }
      if let tps = l.throttlePct { parts.append(String(format: "throttle %.1f%%", tps)) }
      if let oil = l.oilTempC { parts.append(String(format: "oil temp %.0f C", oil)) }
      if let iat = l.iatC { parts.append(String(format: "intake air %.0f C", iat)) }
      if let stft = l.stftB1Pct {
        let sign = stft >= 0 ? "+" : ""
        parts.append(String(format: "fuel trim %@%.1f%%", sign, stft))
      }
      if let rate = l.fuelRateLh { parts.append(String(format: "fuel rate %.2f L/h", rate)) }
      if let kmpl = l.kmpl { parts.append(String(format: "instant economy %.1f km/L", kmpl)) }
      if l.ridingState == .stopped && (l.rpm ?? 0) > 0 {
        parts.append("engine idling")
      } else {
        parts.append("state \(l.ridingState.rawValue)")
      }
    }
    parts.append(String(format: "fuel remaining %.1f L of %.0f L", snap.remainingFuelL, snap.tankCapacityL))
    if let range = snap.estRangeKm {
      parts.append("estimated range \(range) km")
    }
    if snap.riding {
      let min = Int((snap.rideDurationSec / 60).rounded())
      var rideText = String(format: "current ride %.2f km in %d min", snap.rideDistanceKm, min)
      if let avgKmpl = snap.rideAvgKmpl {
        rideText += String(format: ", avg %.1f km/L", avgKmpl)
      }
      if let avgSpd = snap.rideAvgSpeedKmh {
        rideText += ", avg speed \(Int(avgSpd.rounded())) km/h"
      }
      if let maxSpd = snap.rideMaxSpeedKmh {
        rideText += ", max speed \(Int(maxSpd.rounded())) km/h"
      }
      if let avgRpm = snap.rideAvgRpm {
        rideText += ", avg \(Int(avgRpm.rounded())) RPM"
      }
      parts.append(rideText)
    }
    if let milOn = snap.milOn {
      parts.append("check engine light \(milOn ? "ON" : "OFF") with \(snap.dtcCount ?? 0) fault codes")
    }
    return "LIVE BIKE STATUS: " + parts.joined(separator: ", ") + "."
  }

  static func formatWindowStatsForPrompt(_ stats: WindowStats) -> String {
    guard stats.sampleCount > 0 else {
      return "LAST \(stats.windowSeconds)s STATS: no samples recorded in this window."
    }
    var parts: [String] = ["\(stats.sampleCount) samples"]
    if let avgRpm = stats.avgRpm { parts.append("avg \(avgRpm) RPM") }
    if let maxRpm = stats.maxRpm { parts.append("max \(maxRpm) RPM") }
    if let avgSpd = stats.avgSpeedKmh { parts.append(String(format: "avg speed %.1f km/h", avgSpd)) }
    if let maxSpd = stats.maxSpeedKmh { parts.append("max speed \(maxSpd) km/h") }
    if let avgMap = stats.avgMapKpa { parts.append(String(format: "avg MAP %.0f kPa", avgMap)) }
    if let avgKmpl = stats.avgKmpl { parts.append(String(format: "avg economy %.1f km/L", avgKmpl)) }
    if let avgFuel = stats.avgFuelLh { parts.append(String(format: "avg fuel rate %.2f L/h", avgFuel)) }
    if let maxOil = stats.maxOilTempC { parts.append(String(format: "max oil %.0f C", maxOil)) }
    if let latestOil = stats.latestOilTempC { parts.append(String(format: "latest oil %.0f C", latestOil)) }
    if let latestIat = stats.latestIatC { parts.append(String(format: "latest intake %.0f C", latestIat)) }
    if let avgStft = stats.avgStftPct {
      let sign = avgStft >= 0 ? "+" : ""
      parts.append(String(format: "avg fuel trim %@%.1f%%", sign, avgStft))
    }
    let accel = stats.stateBreakdownPct[.acceleration] ?? 0
    let cruise = stats.stateBreakdownPct[.constant] ?? 0
    let decel = stats.stateBreakdownPct[.deceleration] ?? 0
    let stop = stats.stateBreakdownPct[.stopped] ?? 0
    parts.append("riding states \(accel)% accel, \(cruise)% cruise, \(decel)% decel, \(stop)% stopped")
    return "LAST \(stats.windowSeconds)s STATS: " + parts.joined(separator: ", ") + "."
  }

  static func formatRecentRidesSummary(_ rides: [RideSummary]) -> String {
    guard !rides.isEmpty else {
      return "No saved rides recorded yet."
    }
    let lines = rides.enumerated().map { idx, ride in
      let durText: String
      if let ended = ride.endedAtMs {
        let mins = max(0, Int(((Double(ended - ride.startedAtMs)) / 60_000.0).rounded()))
        durText = "\(mins) min"
      } else {
        durText = "in progress"
      }
      let kmplText = ride.avgKmpl.map { String(format: ", %.1f km/L", $0) } ?? ""
      let oilText = ride.maxOilTempC.map { String(format: ", max oil %.0f C", $0) } ?? ""
      let dtcText: String
      if let milOn = ride.milOn {
        dtcText = milOn ? ", check engine ON (\(ride.dtcCount ?? 0) codes)" : ", no fault codes"
      } else {
        dtcText = ""
      }
      return String(format: "Ride %d: %.2f km in %@%@%@%@.", idx + 1, ride.distanceEstKm, durText, kmplText, oilText, dtcText)
    }
    return lines.joined(separator: " ")
  }

  static func formatRecentRidesForPrompt(_ rides: [RideSummary], requested: Int) -> String {
    guard !rides.isEmpty else {
      return "RECENT SAVED RIDES: none saved locally yet."
    }
    let subset = Array(rides.prefix(requested))
    return "RECENT SAVED RIDES (\(subset.count) of \(requested) requested): \(formatRecentRidesSummary(subset))"
  }

  static func formatNavigationSnapshotForPrompt(_ nav: NavigationSnapshot) -> String {
    "NAVIGATION_JSON: \(nav.toCompactJSON()) (units: nextDistM is meters, remKm and jamAheadKm are kilometers, etaMin is minutes)"
  }

  static func buildEphemeralTurnContext(
    query: String,
    snap: LiveContextSnapshot,
    ringBuffer: TelemetryRingBuffer,
    recentRides: [RideSummary],
    navSnapshot: NavigationSnapshot? = nil,
    poiContext: String? = nil,
    spotifyNowPlaying: SpotifyPlaybackState? = nil,
    priorQueries: [String] = [],
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) -> String? {
    let windowSec = DeterministicIntentRouter.parseRequestedWindowSeconds(query)
    let pastLimit = DeterministicIntentRouter.parseRequestedPastRidesLimit(query)
    let isBikeQuery = DeterministicIntentRouter.isBikeTelemetryQuery(query)
      || priorQueries.contains(where: { DeterministicIntentRouter.isBikeTelemetryQuery($0) })
    let isNavQuery = DeterministicIntentRouter.isNavigationQuery(query)
      || priorQueries.contains(where: { DeterministicIntentRouter.isNavigationQuery($0) })
    let isSpotifyQuery = DeterministicIntentRouter.isSpotifyQuery(query)
      || priorQueries.contains(where: { DeterministicIntentRouter.isSpotifyQuery($0) })
    let spotifyLine = isSpotifyQuery ? spotifyNowPlaying?.promptLine() : nil
    let hasNav = navSnapshot?.active == true
    let hasLiveOrRides = snap.connected || snap.riding || !recentRides.isEmpty

    guard (hasLiveOrRides && (isBikeQuery || windowSec != nil || pastLimit != nil))
      || (hasNav && (isNavQuery || isBikeQuery))
      || (!hasNav && isNavQuery)
      || (poiContext?.isEmpty == false && isNavQuery)
      || spotifyLine != nil
    else {
      return nil
    }

    var blocks: [String] = []
    let wantsBikeBlock = isBikeQuery || windowSec != nil || (!hasNav && snap.connected && !isSpotifyQuery)
    if hasLiveOrRides && wantsBikeBlock {
      blocks.append(formatLiveSnapshotForPrompt(snap))
      if isBikeQuery {
        blocks.append("BIKE SPEC: Honda CB350RS, air-cooled single (no liquid coolant sensor), 15 L tank (2 L reserve). Normal oil temp 60-115 C.")
      }
    } else if isBikeQuery {
      blocks.append("BIKE SPEC: Honda CB350RS, air-cooled single (no liquid coolant sensor), 15 L tank (2 L reserve). Normal oil temp 60-115 C.")
    }
    if let navSnapshot, navSnapshot.active {
      blocks.append(formatNavigationSnapshotForPrompt(navSnapshot))
    } else if isNavQuery {
      blocks.append("NAVIGATION: No active navigation route. Do not invent destinations, coordinates, distances, ETAs, or traffic.")
    }
    if let poiContext, !poiContext.isEmpty, (isNavQuery || isBikeQuery) {
      blocks.append(poiContext)
    }
    if let spotifyLine {
      blocks.append(spotifyLine)
    }
    if let windowSec {
      let stats = ringBuffer.computeWindowStats(windowSeconds: windowSec, nowMs: nowMs)
      blocks.append(formatWindowStatsForPrompt(stats))
    }
    if let pastLimit {
      blocks.append(formatRecentRidesForPrompt(recentRides, requested: pastLimit))
    }
    return blocks.isEmpty ? nil : blocks.joined(separator: "\n")
  }
}
