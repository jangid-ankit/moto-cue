import Foundation

enum HondaButton: UInt8, CaseIterable, Equatable, Sendable {
  case up = 1
  case down = 2
  case back = 3
  case ent = 4

  var label: String {
    switch self {
    case .up: return "UP"
    case .down: return "DOWN"
    case .back: return "BACK"
    case .ent: return "ENT"
    }
  }

  /// Auto-registration order: `ENT (4)` first (required), followed by optional `Up/Down/Back`.
  static let registrationOrder: [(requestID: UInt16, button: HondaButton)] = [
    (1, .ent),
    (2, .up),
    (3, .down),
    (4, .back),
  ]
}

struct HondaButtonEvent: Equatable, Sendable {
  let button: HondaButton
  let gesture: HondaENT.Gesture
}

/// Debounces all 4 CB350RS handlebar buttons.
/// `ENT (04)` keeps tap-vs-hold tracking (hardware hold can switch dash mode).
/// `Up (01)`, `Down (02)`, and `Back (03)` fire once per tap and ignore rapid repeats
/// within `releaseGap` until long-press behavior is verified on-bike.
struct HondaButtonTracker {
  private var ent = HondaENT()
  private var lastAuxButton: HondaButton?
  private var lastAuxAt: TimeInterval?

  mutating func receive(_ packet: Data, at now: TimeInterval) -> [HondaButtonEvent] {
    guard packet.count == 1, let byte = packet.first else {
      lastAuxButton = nil
      lastAuxAt = nil
      if let g = ent.release() {
        return [HondaButtonEvent(button: .ent, gesture: g)]
      }
      return []
    }

    if byte == HondaButton.ent.rawValue {
      lastAuxButton = nil
      lastAuxAt = nil
      if let g = ent.receive(packet, at: now) {
        return [HondaButtonEvent(button: .ent, gesture: g)]
      }
      return []
    }

    var events: [HondaButtonEvent] = []
    if let g = ent.release() {
      events.append(HondaButtonEvent(button: .ent, gesture: g))
    }

    if let button = HondaButton(rawValue: byte) {
      let isRepeat = (lastAuxButton == button)
        && (lastAuxAt.map { now - $0 < HondaENT.releaseGap } ?? false)
      lastAuxButton = button
      lastAuxAt = now
      if !isRepeat {
        events.append(HondaButtonEvent(button: button, gesture: .short))
      }
    } else {
      lastAuxButton = nil
      lastAuxAt = nil
    }
    return events
  }

  mutating func release() -> HondaButtonEvent? {
    lastAuxButton = nil
    lastAuxAt = nil
    return ent.release().map { HondaButtonEvent(button: .ent, gesture: $0) }
  }
}

/// The CB350RS sends 04 for a tap. A hardware hold can change dash mode.
/// Only observed repeats count toward a hold. Silence can only end a press.
struct HondaENT {
  enum Gesture: String {
    case short, long

    func requestsVoice(allowTap: Bool) -> Bool {
      self == .short && allowTap
    }
  }
  static let releaseGap: TimeInterval = 0.5
  var thresholdMS = 600
  private var start: TimeInterval?
  private var last: TimeInterval?
  private var fired = false

  mutating func receive(_ packet: Data, at now: TimeInterval) -> Gesture? {
    guard packet == Data([4]) else { return release() }
    if let last, now - last < Self.releaseGap, let start {
      self.last = now
      if !fired && now >= start + Double(thresholdMS) / 1000 {
        fired = true
        return .long
      }
      return nil
    }
    let previous = release()
    start = now
    last = now
    return previous
  }

  mutating func release() -> Gesture? {
    defer {
      start = nil
      last = nil
      fired = false
    }
    return start != nil && !fired ? .short : nil
  }
}

/// Retain only button notifications, never security or telemetry data.
struct HondaButtonTrace {
  let maxEntries: Int
  private(set) var count = 0
  private(set) var recent: [String] = []
  private var last: TimeInterval?

  init(maxEntries: Int = 10) {
    self.maxEntries = max(1, maxEntries)
  }

  mutating func record(_ hex: String, at now: TimeInterval) {
    let gap = last.map { "+\(Int(((now - $0) * 1000).rounded())) ms" } ?? "first"
    last = now
    count += 1
    recent.insert("#\(count)   \(hex)   \(gap)", at: 0)
    if recent.count > maxEntries { recent.removeLast() }
  }

  mutating func clear() {
    count = 0
    recent.removeAll()
    last = nil
  }
}
