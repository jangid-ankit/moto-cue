import Foundation

struct DeterministicAnswer: Equatable, Sendable {
  let intent: String
  let text: String
}

/// Zero-LLM fast-path for high-frequency riding telemetry questions (<1 ms).
/// Keeps LFM3-1.7B idle until conversational reasoning, route Q&A, windowed
/// diagnostics, or comparisons are needed.
enum DeterministicIntentRouter {
  private static let wordNumbers: [String: Int] = [
    "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
    "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
  ]

  private static let analyticalOrHistoricalRegex = try! NSRegularExpression(
    pattern: "\\b(why|explain|compare|trend|analyze|analyse|advice|should|shall|problem|cause|wrong|weird|history|last ride|past|average|avg|over the last|last \\d+)\\b"
  )

  private static let bikeQueryRegex = try! NSRegularExpression(
    pattern: "\\b(rpm|revs?|speed|fast|slow|throttle|tps|gear|shift|oil|engine|temp|temperature|hot|cold|coolant|iat|intake|map|manifold|pressure|stft|trim|fuel|tank|range|mileage|kmpl|km/l|economy|efficiency|fault|codes?|dtc|dtcs|mil|check engine|diagnostic|diagnostics|obd|ble|ride|riding|trip|cruise|cb350|bike|motorcycle|refuel|refueling)\\b"
  )

  private static let windowRegex = try! NSRegularExpression(
    pattern: "\\b(?:last|past)\\s+(\\d+|one|two|three|four|five)\\s*(s|sec|secs|second|seconds|m|min|mins|minute|minutes)\\b"
  )

  private static let numberedRidesRegex = try! NSRegularExpression(
    pattern: "\\b(?:last|past|recent|previous)\\s+(\\d+|one|two|three|four|five|six|seven|eight|nine|ten)\\s+rides?\\b"
  )

  static func normalizeQuery(_ query: String) -> String {
    let folded = query
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
      .replacingOccurrences(of: "\u{2018}", with: "'")
      .replacingOccurrences(of: "\u{2019}", with: "'")
    let stripped = folded.replacingOccurrences(
      of: "[?.!,;:]+",
      with: " ",
      options: .regularExpression)
    let collapsed = stripped
      .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    // Repair common STT misspellings of RPM (e.g. "R. P. N" / "r p m" / "rpms").
    return collapsed
      .replacingOccurrences(of: "\\br\\s+p\\s+[mn]\\b", with: "rpm", options: .regularExpression)
      .replacingOccurrences(of: "\\brpms\\b", with: "rpm", options: .regularExpression)
  }

  static func isBikeTelemetryQuery(_ query: String) -> Bool {
    let q = normalizeQuery(query)
    guard !q.isEmpty else { return false }
    return matches(bikeQueryRegex, in: q)
  }

  static func parseRequestedWindowSeconds(_ query: String) -> Int? {
    let q = normalizeQuery(query)
    let ns = q as NSString
    guard let match = windowRegex.firstMatch(in: q, range: NSRange(location: 0, length: ns.length)),
          match.numberOfRanges >= 3
    else { return nil }
    let countTok = ns.substring(with: match.range(at: 1))
    let unitTok = ns.substring(with: match.range(at: 2))
    guard let count = parseCountToken(countTok) else { return nil }
    let isMinutes = unitTok.hasPrefix("m")
    let rawSec = isMinutes ? count * 60 : count
    return max(5, min(300, rawSec))
  }

  static func parseRequestedPastRidesLimit(_ query: String) -> Int? {
    let q = normalizeQuery(query)
    let ns = q as NSString
    if let match = numberedRidesRegex.firstMatch(in: q, range: NSRange(location: 0, length: ns.length)),
       match.numberOfRanges >= 2
    {
      if let n = parseCountToken(ns.substring(with: match.range(at: 1))) {
        return max(1, min(10, n))
      }
    }
    if matches("\\b(last|previous)\\s+ride\\b", in: q) {
      return 1
    }
    if matches("\\b(past|recent|previous|older)\\s+rides\\b|\\bride history\\b", in: q) {
      return 5
    }
    return nil
  }

  static func isSimplePastRidesSummaryQuery(_ query: String) -> Bool {
    let q = normalizeQuery(query)
    if matches("\\b(why|compare|trend|analyze|analyse|advice|should|explain|better|worse)\\b", in: q) {
      return false
    }
    return parseRequestedPastRidesLimit(q) != nil
      && matches("\\b(summari[sz]e|summary|list|show|what were|tell me)\\b", in: q)
  }

  /// Attempts to answer a rider query deterministically from live telemetry or saved rides.
  /// When `deferToPromptWhenDisconnected` is true and neither live OBD2 nor saved rides exist,
  /// returns nil so lab presets (e.g. `Bike + Route` simulated context) continue hitting LFM3.
  static func tryDeterministicAnswer(
    query: String,
    snap: LiveContextSnapshot,
    recentRides: [RideSummary] = [],
    deferToPromptWhenDisconnected: Bool = true
  ) -> DeterministicAnswer? {
    let q = normalizeQuery(query)
    guard !q.isEmpty, q.count <= 96 else { return nil }

    let hasRealContext = snap.connected || snap.riding || !recentRides.isEmpty
    if deferToPromptWhenDisconnected && !hasRealContext {
      return nil
    }

    if isSimplePastRidesSummaryQuery(q), let limit = parseRequestedPastRidesLimit(q) {
      if !recentRides.isEmpty {
        let subset = Array(recentRides.prefix(limit))
        return DeterministicAnswer(
          intent: "past_rides_summary",
          text: BikePromptFormatter.formatRecentRidesSummary(subset))
      }
      if !deferToPromptWhenDisconnected {
        return DeterministicAnswer(
          intent: "past_rides_summary",
          text: "No saved rides found locally yet.")
      }
      return nil
    }

    let words = q.split(separator: " ").count
    let l = snap.latest

    if parseRequestedWindowSeconds(q) == nil,
       matches("\\b(avg|average)\\b", in: q),
       matches("\\b(rpm|revs?)\\b", in: q),
       words <= 10,
       !matches("\\b(why|compare|trend|explain|last ride|past)\\b", in: q)
    {
      let text: String
      if let avg = snap.rideAvgRpm {
        text = "Your average RPM for this ride is \(Int(avg.rounded()))."
      } else {
        text = "Not enough RPM samples recorded yet for this ride to compute an average."
      }
      return DeterministicAnswer(intent: "ride_avg_rpm", text: text)
    }

    if parseRequestedWindowSeconds(q) == nil,
       matches("\\b(avg|average)\\b", in: q),
       matches("\\b(mileage|kmpl|km/l|fuel economy|efficiency)\\b", in: q),
       words <= 10,
       !matches("\\b(why|compare|trend|explain|last ride|past)\\b", in: q)
    {
      let text: String
      if let avg = snap.rideAvgKmpl {
        text = String(format: "Your average fuel economy for this ride is %.1f km/L.", avg)
      } else {
        text = "Not enough live ride data yet to calculate average fuel economy."
      }
      return DeterministicAnswer(intent: "ride_avg_kmpl", text: text)
    }

    if matches(analyticalOrHistoricalRegex, in: q) {
      return nil
    }

    if matches("\\b(summari[sz]e|summary|stats|status)\\b", in: q),
       matches("\\b(ride|trip)\\b", in: q),
       words <= 10
    {
      if !snap.connected && !snap.riding {
        return DeterministicAnswer(
          intent: "ride_summary",
          text: String(
            format: "No active ride recording right now. Estimated fuel remaining is %.1f L of %.0f L.",
            snap.remainingFuelL, snap.tankCapacityL))
      }
      let min = max(0, Int((snap.rideDurationSec / 60).rounded()))
      let avgPart = snap.rideAvgKmpl.map { String(format: ", averaging %.1f km/L", $0) } ?? ""
      let oilPart = l?.oilTempC.map { String(format: " Oil is %.0f°C.", $0) } ?? ""
      let rangePart = snap.estRangeKm.map { " (~\($0) km range)" } ?? ""
      let fuelPart = String(
        format: " Fuel remaining is %.1f L of %.0f L%@.",
        snap.remainingFuelL, snap.tankCapacityL, rangePart)
      let milPart: String
      if let milOn = snap.milOn {
        milPart = milOn ? " Check engine light is on (\(snap.dtcCount ?? 0) codes)." : " No fault codes."
      } else {
        milPart = ""
      }
      if snap.riding {
        return DeterministicAnswer(
          intent: "ride_summary",
          text: String(
            format: "Ride so far: %.2f km in %d min%@.%@%@%@",
            snap.rideDistanceKm, min, avgPart, oilPart, fuelPart, milPart))
      }
      let livePart: String
      if let spd = l?.speedKmh, let rpm = l?.rpm {
        livePart = "Currently \(Int(spd.rounded())) km/h at \(Int(rpm.rounded())) RPM."
      } else {
        livePart = "Connected to OBD2, not currently recording."
      }
      return DeterministicAnswer(intent: "ride_summary", text: "\(livePart)\(oilPart)\(fuelPart)\(milPart)")
    }

    let metricTopicCount = [
      matches("\\b(rpm|revs?)\\b", in: q),
      matches("\\b(speed|how fast)\\b", in: q),
      matches("\\b(throttle|tps)\\b", in: q),
      matches("\\b(oil temp|oil temperature|engine temp|engine temperature|how hot)\\b", in: q),
      matches("\\b(iat|intake air|intake temp|intake temperature)\\b", in: q),
      matches("\\b(map|manifold pressure|intake pressure)\\b", in: q),
      matches("\\b(range|fuel left|fuel remaining|tank|how much fuel)\\b", in: q),
      matches("\\b(mileage|kmpl|km/l|fuel economy|efficiency)\\b", in: q),
      matches("\\b(faults?|codes?|dtcs?|errors?|mil|check engine|diagnostic|diagnostics)\\b", in: q),
    ].filter { $0 }.count

    guard metricTopicCount <= 1 else {
      return nil
    }

    if matches("\\b(rpm|revs?)\\b", in: q),
       words <= 14,
       !matches("\\b(max|maximum|peak|highest|limit|redline|idle)\\b", in: q)
    {
      let text: String
      if snap.connected, let rpm = l?.rpm {
        text = "RPM is \(Int(rpm.rounded()))."
      } else {
        text = "OBD2 is disconnected, so I cannot read live RPM."
      }
      return DeterministicAnswer(intent: "rpm", text: text)
    }

    if matches("\\b(speed|how fast)\\b", in: q),
       words <= 14,
       !matches("\\b(max|maximum|top|peak|highest|limit|avg|average)\\b", in: q)
    {
      let text: String
      if snap.connected, let spd = l?.speedKmh {
        text = "Speed is \(Int(spd.rounded())) km/h."
      } else {
        text = "OBD2 is disconnected, so I cannot read live speed."
      }
      return DeterministicAnswer(intent: "speed", text: text)
    }

    if matches("\\b(throttle|tps)\\b", in: q) && words <= 10 {
      let text: String
      if snap.connected, let tps = l?.throttlePct {
        text = String(format: "Throttle position is %.1f%%.", tps)
      } else {
        text = "Throttle position is not available right now."
      }
      return DeterministicAnswer(intent: "throttle", text: text)
    }

    if matches("\\b(oil temp|oil temperature|engine temp|engine temperature|how hot)\\b", in: q) && words <= 10 {
      let text: String
      if snap.connected, let oil = l?.oilTempC {
        text = String(format: "Engine oil temperature is %.0f°C.", oil)
      } else {
        text = "Oil temperature is not available right now."
      }
      return DeterministicAnswer(intent: "oil_temp", text: text)
    }

    if matches("\\b(iat|intake air|intake temp|intake temperature)\\b", in: q) && words <= 10 {
      let text: String
      if snap.connected, let iat = l?.iatC {
        text = String(format: "Intake air temperature is %.0f°C.", iat)
      } else {
        text = "Intake air temperature is not available right now."
      }
      return DeterministicAnswer(intent: "iat", text: text)
    }

    if matches("\\b(map|manifold pressure|intake pressure)\\b", in: q) && words <= 10 {
      let text: String
      if snap.connected, let map = l?.mapKpa {
        text = "Intake manifold pressure is \(Int(map.rounded())) kPa."
      } else {
        text = "MAP reading is not available right now."
      }
      return DeterministicAnswer(intent: "map", text: text)
    }

    if matches("\\b(range|fuel left|fuel remaining|tank|how much fuel)\\b", in: q) && words <= 10 {
      let rangePart = snap.estRangeKm.map { " Estimated safe range is \($0) km." } ?? ""
      return DeterministicAnswer(
        intent: "fuel",
        text: String(
          format: "Estimated fuel remaining is %.1f L of %.0f L.%@",
          snap.remainingFuelL, snap.tankCapacityL, rangePart))
    }

    if matches("\\b(mileage|kmpl|km/l|fuel economy|efficiency)\\b", in: q) && words <= 8 {
      var parts: [String] = []
      if let kmpl = l?.kmpl {
        parts.append(String(format: "instant %.1f km/L", kmpl))
      }
      if let avg = snap.rideAvgKmpl {
        parts.append(String(format: "ride average %.1f km/L", avg))
      }
      if !parts.isEmpty {
        return DeterministicAnswer(
          intent: "efficiency",
          text: "Fuel economy (\(snap.fuelModel.rawValue)): \(parts.joined(separator: ", ")).")
      }
      return DeterministicAnswer(
        intent: "efficiency",
        text: "Not enough live data yet to calculate fuel economy.")
    }

    if matches("\\b(faults?|codes?|dtcs?|errors?|mil|check engine|diagnostic|diagnostics)\\b", in: q) && words <= 12 {
      guard let milOn = snap.milOn else {
        return DeterministicAnswer(
          intent: "diagnostics",
          text: "Health check has not run yet. Connect to the OBD2 adapter first.")
      }
      let status = milOn ? "Check engine light is ON" : "No check engine light"
      return DeterministicAnswer(
        intent: "diagnostics",
        text: "\(status). Stored DTC count: \(snap.dtcCount ?? 0).")
    }

    return nil
  }

  private static func parseCountToken(_ token: String) -> Int? {
    let lower = token.lowercased()
    if let word = wordNumbers[lower] { return word }
    if let num = Int(lower), num > 0 { return num }
    return nil
  }

  private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
    let range = NSRange(location: 0, length: (text as NSString).length)
    return regex.firstMatch(in: text, range: range) != nil
  }

  private static func matches(_ pattern: String, in text: String) -> Bool {
    text.range(of: pattern, options: .regularExpression) != nil
  }
}
