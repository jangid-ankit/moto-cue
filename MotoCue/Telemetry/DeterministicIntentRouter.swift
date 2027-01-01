import Foundation

struct DeterministicAnswer: Equatable, Sendable {
  let intent: String
  let text: String
}

struct NavigationIntentResult: Equatable, Sendable {
  let answer: DeterministicAnswer
  let command: NavigationVoiceCommand?
}

struct SpotifyIntentResult: Equatable, Sendable {
  let command: SpotifyVoiceCommand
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
    pattern: "\\b(why|explain|compare|trend|analyze|analyse|advice|should|shall|problem|cause|wrong|weird|history|last ride|previous|recent|past|average|avg|over the last|last (?:\\d+|one|two|three|four|five))\\b"
  )

  private static let trendOrEvaluationRegex = try! NSRegularExpression(
    pattern: "\\b(growing|rising|falling|dropping|warming|heating|cooling|increasing|decreasing|spiking|climbing|getting hotter|getting colder|going up|going down|rate|change|changing|higher end|lower end|high side|low side|is it okay|is that okay|is it ok|is that ok|is it good|is that good|is it bad|is that bad|is it safe|is that safe|is it normal|is that normal|safe to|okay to|ok to|keep riding|keep going|overheat|overheating|lugging|too high|too low|too fast|too slow|too hot|too cold|within range|in range|healthy|normal|optimal|suboptimal|warning|critical|riding style|throttle behavior|throttle behaviour|riding hard|degrees?|celsius)\\b"
  )

  private static let explicitLiveQualifierRegex = try! NSRegularExpression(
    pattern: "\\b(right now|current|currently|instant|instantaneous|at the moment|live|this second)\\b"
  )

  private static let pastOrFutureMetricRegex = try! NSRegularExpression(
    pattern: "\\b(was|were|did|used to|earlier|before|will|would|gonna|going to)\\b"
  )

  private static let fuelConsumptionOrPlanningRegex = try! NSRegularExpression(
    pattern: "\\b(burn|burned|burnt|used|use|consume|consumed|spend|spent|need|needed|require|required|was|were|did|will|would|gonna|going to|enough|make it|reach|finish|refuel|fill|trip|route)\\b"
  )

  private static let bikeQueryRegex = try! NSRegularExpression(
    pattern: "\\b(rpm|revs?|speed|fast|slow|throttle|tps|gear|shift|oil|engine|temp|temperature|hot|cold|coolant|overheat|overheating|lugging|redline|iat|intake|map|manifold|pressure|stft|trim|fuel|tank|range|mileage|kmpl|km/l|economy|efficiency|fault|codes?|dtc|dtcs|mil|check engine|diagnostic|diagnostics|obd|ble|ride|riding|trip|distance|covered|ridden|traveled|travelled|cruise|cb350|bike|motorcycle|refuel|refueling|degrees?|celsius|throttle behavior|throttle behaviour|riding style)\\b"
  )

  private static let navigationQueryRegex = try! NSRegularExpression(
    pattern: "\\b(eta|etf|route|reroute|recalculate|navigation|nav|turn|next turn|left or (?:a )?right|right or (?:a )?left|what to take next|supposed to do next|distance left|time left|how far|how long|kilometers? remaining|km remaining|kilometers? away|km away|arrive|arrival|reach|destination|traffic|jam|flyover|toll|tolls|highway|highways|detour|alternate|make it|petrol|diesel|fuel stations?|gas stations?|pumps?|mechanics?|service centers?|puncture|hospitals?|clinics?|pharmacy|malls?|shopping|cafes?|coffee|restaurants?|food|dhabas?|bathrooms?|washrooms?|restrooms?|toilets?|loos?|garages?|nearest|along (?:my |the )?route|on (?:my |the )?way)\\b"
  )

  private static let spotifyQueryRegex = try! NSRegularExpression(
    pattern: "\\b(spotify|pause|unpause|resume|skip|previous|prev|louder|quieter|softer|volume|shuffle|playlist|repeat\\s+(?:song|track|this\\s+song|this\\s+track|one|all|playlist|album|on|off)|what'?s playing|what is playing|what song|what track|this song|this track|current song|current track|next song|next track|last song|last track|stop music|stop playing|play music|who sings|what album)\\b"
  )

  private static let fillerTokens: Set<String> = [
    "okay", "ok", "alright", "uh", "um", "er", "erm", "ah", "eh", "oh",
    "hmm", "hm", "and", "so", "then", "well", "can", "you", "the", "a", "an", "to",
  ]

  /// Returns `true` for standalone hesitation fragments / accidental gate opens such as
  /// "Okay.", "Okay, and", "Okay, and uh...", or "Okay and can you uh".
  static func isFillerOnlyUtterance(_ query: String) -> Bool {
    let q = normalizeQuery(query)
    guard !q.isEmpty else { return true }
    let tokens = q.split(separator: " ").map(String.init)
    guard tokens.count <= 5 else { return false }
    guard !isBikeTelemetryQuery(q), !isNavigationQuery(q), !isSpotifyQuery(q) else { return false }
    return tokens.allSatisfy { fillerTokens.contains($0) }
  }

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
    // Repair common STT misspellings of RPM, ETA, and engine/oil temp over helmet wind/exhaust.
    return collapsed
      .replacingOccurrences(of: "\\br\\s+p\\s+[mn]\\b", with: "rpm", options: .regularExpression)
      .replacingOccurrences(of: "\\brpms\\b", with: "rpm", options: .regularExpression)
      .replacingOccurrences(of: "\\be\\s+t\\s+[af]\\b", with: "eta", options: .regularExpression)
      .replacingOccurrences(of: "\\betf\\b", with: "eta", options: .regularExpression)
      .replacingOccurrences(of: "\\bwhat\\s+is\\s+why\\b", with: "what is my", options: .regularExpression)
      .replacingOccurrences(of: "\\bengine\\s+old\\s+(temp|temperature)\\b", with: "engine oil $1", options: .regularExpression)
      .replacingOccurrences(of: "\\bold\\s+(temp|temperature)\\b", with: "oil $1", options: .regularExpression)
      .replacingOccurrences(of: "\\bengineering\\s+(temp|temperature)\\b", with: "engine $1", options: .regularExpression)
  }

  static func isBikeTelemetryQuery(_ query: String) -> Bool {
    let q = normalizeQuery(query)
    guard !q.isEmpty else { return false }
    return matches(bikeQueryRegex, in: q)
  }

  static func isNavigationQuery(_ query: String) -> Bool {
    let q = normalizeQuery(query)
    guard !q.isEmpty else { return false }
    return matches(navigationQueryRegex, in: q)
  }

  static func isSpotifyQuery(_ query: String) -> Bool {
    let q = normalizeQuery(query)
    guard !q.isEmpty else { return false }
    return matches(spotifyQueryRegex, in: q)
  }

  /// Zero-LLM Spotify playback control fast-path (<1 ms).
  /// Call *after* `tryNavigationIntent` so phrases like "skip tolls", "stop nav alerts",
  /// or "next turn" always belong to Navigation.
  static func trySpotifyIntent(
    query: String,
    isConnected: Bool = true,
    playlists: [SpotifyPlaylist] = []
  ) -> SpotifyIntentResult? {
    let rawNormalized = normalizeQuery(query)
    let q = stripLeadingConversationalFiller(from: rawNormalized)
    guard !q.isEmpty, q.count <= 96 else { return nil }
    let words = q.split(separator: " ").count
    guard words <= 12 else { return nil }

    let hasNegation = matches("\\b(don'?t|do not|never)\\b", in: q)
    guard !hasNegation else { return nil }

    // List user playlists: "what are my playlists", "list my spotify playlists", "which playlists do I have".
    if !matches("\\b(nav|navigation|alerts?|cues?|tolls?|reroute|obd)\\b", in: q),
       matches("\\b(what(?:\\s+are|\\s*'s|\\s+is)|list|show|read|which|tell\\s+me)\\b.*\\bplaylists?\\b|\\bmy\\s+spotify\\s+playlists?\\b", in: q)
    {
      return SpotifyIntentResult(command: .listPlaylists)
    }

    // Switch playlist: "change/switch playlist to <name>", "play playlist <name>", "play my <name> playlist",
    // and (when `playlists` is supplied) bare "play my <saved playlist name>".
    // Checked before the generic bike/nav keyword guard so playlist names like "Road Trip" or "Highway Mix" match cleanly.
    if !matches("\\b(nav|navigation|alerts?|cues?|tolls?|reroute|obd)\\b", in: q),
       let playlistQuery = extractPlaylistQuery(from: q, playlists: playlists)
    {
      return SpotifyIntentResult(command: .playPlaylist(query: playlistQuery))
    }

    // Explicit collision guards against navigation and ride telemetry phrases.
    if matches("\\b(nav|navigation|alerts?|cues?|tolls?|highways?|route|reroute|ride|recording|csv|obd|trip|engine|speed|rpm|fuel)\\b", in: q)
      || matches("\\b(next|left|right|u|upcoming)\\s+turn\\b", in: q)
    {
      return nil
    }

    let isExplicitMedia = matches("\\b(spotify|music|song|track|audio|playback|volume|playlist|playlists|shuffle)\\b", in: q)
    // When disconnected, only match explicit media/Spotify queries so bare words
    // like "pause" or "next" don't hijack non-music prompts.
    guard isConnected || isExplicitMedia else { return nil }

    // Shuffle on / off.
    if words <= 6, matches("^(?:please\\s+)?(?:turn\\s+off|disable|stop)\\s+shuffle$|^shuffle\\s+off$", in: q) {
      return SpotifyIntentResult(command: .setShuffle(enabled: false))
    }
    if words <= 6, matches("^(?:please\\s+)?(?:turn\\s+on|enable)\\s+shuffle$|^shuffle(?:\\s+on)?$", in: q) {
      return SpotifyIntentResult(command: .setShuffle(enabled: true))
    }

    // Repeat mode (never steal bare "repeat" / "repeat that" / "repeat the turn" from nav).
    if words <= 6, matches("^(?:please\\s+)?(?:turn\\s+off|disable|no)\\s+repeat$|^repeat\\s+off$", in: q) {
      return SpotifyIntentResult(command: .setRepeat(mode: .off))
    }
    if words <= 6, matches("^repeat\\s+(?:this\\s+)?(?:song|track|one)$", in: q) {
      return SpotifyIntentResult(command: .setRepeat(mode: .track))
    }
    if words <= 6, matches("^(?:please\\s+)?(?:turn\\s+on|enable)\\s+repeat$|^repeat\\s+(?:on|all|playlist|album)$", in: q) {
      return SpotifyIntentResult(command: .setRepeat(mode: .context))
    }

    // Volume set to explicit percentage: "set volume to 60", "volume 45 percent", "volume 70".
    if matches("\\bvolume\\b", in: q) {
      let ns = q as NSString
      if let volRegex = try? NSRegularExpression(pattern: "\\b(?:set\\s+)?volume\\s+(?:to\\s+)?(\\d{1,3})(?:\\s*(?:%|percent))?\\b"),
         let match = volRegex.firstMatch(in: q, range: NSRange(location: 0, length: ns.length)),
         let pct = Int(ns.substring(with: match.range(at: 1))),
         (0...100).contains(pct)
      {
        return SpotifyIntentResult(command: .setVolume(percent: pct))
      }
      if matches("\\b(up|higher|increase|raise|louder)\\b", in: q) {
        return SpotifyIntentResult(command: .volumeUp(step: 15))
      }
      if matches("\\b(down|lower|decrease|reduce|quieter|softer)\\b", in: q) {
        return SpotifyIntentResult(command: .volumeDown(step: 15))
      }
    }

    if words <= 4, matches("^(turn\\s+it\\s+up|louder|volume\\s+up)$", in: q) {
      return SpotifyIntentResult(command: .volumeUp(step: 15))
    }
    if words <= 4, matches("^(turn\\s+it\\s+down|quieter|softer|volume\\s+down)$", in: q) {
      return SpotifyIntentResult(command: .volumeDown(step: 15))
    }

    // Now playing / track info.
    if matches("\\b(what'?s\\s+playing|what\\s+is\\s+playing|what\\s+song\\s+is\\s+(?:this|playing)|what\\s+track\\s+is\\s+(?:this|playing)|current\\s+(?:song|track)|who\\s+sings\\s+this|who\\s+is\\s+this\\s+artist|name\\s+of\\s+this\\s+song)\\b", in: q) {
      return SpotifyIntentResult(command: .nowPlaying)
    }

    // Pause / stop music.
    if matches("^(?:please\\s+)?(?:pause|stop)(?:\\s+(?:the\\s+)?(?:music|song|track|spotify|playing|playback))?$", in: q) {
      // Bare "stop" without media word is too ambiguous unless connected.
      if q == "stop" { return nil }
      return SpotifyIntentResult(command: .pause)
    }

    // Resume / play music.
    if matches("^(?:please\\s+)?(?:resume|unpause|continue|play)(?:\\s+(?:the\\s+)?(?:music|song|track|spotify|playback))?$", in: q) {
      if q == "continue" { return nil }
      return SpotifyIntentResult(command: .resume)
    }

    // Next / skip track.
    if matches("^(?:please\\s+)?(?:next|skip)(?:\\s+(?:this\\s+)?(?:song|track|music))?$", in: q) {
      return SpotifyIntentResult(command: .next)
    }

    // Previous track.
    if matches("^(?:please\\s+)?(?:previous|prev|last\\s+(?:song|track)|go\\s+back|play\\s+previous|previous\\s+(?:song|track)|prev\\s+(?:song|track))$", in: q) {
      return SpotifyIntentResult(command: .previous)
    }

    return nil
  }

  private static func stripLeadingConversationalFiller(from q: String) -> String {
    var current = q
    let prefixPattern = "^(?:uh|um|er|erm|ah|oh|hmm|okay|ok|alright|hey|well|so|then|and|actually|please|can\\s+you|could\\s+you|would\\s+you)\\s+"
    for _ in 0..<5 {
      let next = current.replacingOccurrences(of: prefixPattern, with: "", options: .regularExpression)
      if next == current { break }
      current = next
    }
    return current.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func extractPlaylistQuery(
    from q: String,
    playlists: [SpotifyPlaylist] = []
  ) -> String? {
    let ns = q as NSString
    let explicitPatterns = [
      "^(?:please\\s+)?(?:change|switch)(?:\\s+(?:the|my))?\\s+playlist\\s+to\\s+(.+?)(?:\\s+on\\s+spotify)?$",
      "^(?:please\\s+)?(?:change|switch|put\\s+on|play)\\s+(?:to\\s+)?(?:the\\s+|my\\s+)?playlist\\s+(.+?)(?:\\s+on\\s+spotify)?$",
      "^(?:please\\s+)?(?:change|switch|put\\s+on|play)\\s+(?:to\\s+)?(?:the\\s+|my\\s+)?(.+?)\\s+playlist(?:\\s+on\\s+spotify)?$",
    ]
    let reserved: Set<String> = ["to", "the", "my", "a", "next", "previous", "prev", "this", "that", "it", "music", "song", "track", "spotify", "playback"]
    for pattern in explicitPatterns {
      guard let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: q, range: NSRange(location: 0, length: ns.length)),
            match.numberOfRanges >= 2
      else { continue }
      let cleaned = ns.substring(with: match.range(at: 1))
        .replacingOccurrences(of: "\\s+(?:on\\s+spotify|please|thanks|thank\\s+you)$", with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if cleaned.count >= 2 && !reserved.contains(cleaned) {
        return cleaned
      }
    }

    // Without the word "playlist" (e.g. "Then play my Evening wrap up"), only match if
    // the candidate fuzzy-matches a real saved playlist in `playlists`.
    guard !playlists.isEmpty else { return nil }
    let implicitPatterns = [
      "^(?:please\\s+)?(?:change|switch|put\\s+on|play)\\s+(?:to\\s+)?(?:the\\s+|my\\s+)?(.+?)(?:\\s+on\\s+spotify)?$",
    ]
    for pattern in implicitPatterns {
      guard let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: q, range: NSRange(location: 0, length: ns.length)),
            match.numberOfRanges >= 2
      else { continue }
      let cleaned = ns.substring(with: match.range(at: 1))
        .replacingOccurrences(of: "\\s+(?:on\\s+spotify|please|thanks|thank\\s+you)$", with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard cleaned.count >= 2, !reserved.contains(cleaned) else { continue }
      if SpotifyPlaylistMatcher.bestMatch(query: cleaned, in: playlists) != nil {
        return cleaned
      }
    }
    return nil
  }

  /// Zero-LLM utility fast-path for queries that need neither OBD2 nor navigation (e.g. current time).
  static func tryUtilityAnswer(query: String, now: Date = Date()) -> DeterministicAnswer? {
    let q = normalizeQuery(query)
    guard !q.isEmpty, q.count <= 80 else { return nil }
    let words = q.split(separator: " ").count
    guard words <= 10 else { return nil }
    if matches("\\b(what time is it|what is the time|what'?s the time|current time|time right now|tell me the time)\\b", in: q) {
      let fmt = DateFormatter()
      fmt.timeStyle = .short
      fmt.dateStyle = .none
      return DeterministicAnswer(intent: "current_time", text: "It's \(fmt.string(from: now)).")
    }
    return nil
  }

  /// Zero-LLM navigation fast-path (<1 ms). Works even when OBD2 is offline so desk
  /// simulation and dongle-free rides get instant spoken answers and route commands.
  /// Open-ended/analytical queries (e.g. "Can I make it on current fuel?" or
  /// "How bad is traffic ahead?") return `nil` so they fall through to LFM3-1.7B.
  static func tryNavigationIntent(
    query: String,
    navSnapshot: NavigationSnapshot,
    etaDate: Date? = nil,
    lastSpokenCue: String? = nil,
    homeDestination: SavedDestination? = nil
  ) -> NavigationIntentResult? {
    let q = normalizeQuery(query)
    guard !q.isEmpty, q.count <= 96 else { return nil }
    let words = q.split(separator: " ").count

    let hasNegation = matches("\\b(don'?t|do not|never)\\b", in: q)

    // Saved Home destination voice requests (work whether or not a route is currently active).
    if words <= 10, !hasNegation,
       !matches("\\b(from\\s+home|home\\s+button|how\\s+far|should|why|if)\\b", in: q),
       matches("\\b(?:(?:set\\s+)?destination\\s+(?:as|to)\\s+home|(?:navigate|route|directions?|take\\s+me|go|head)\\s+(?:to\\s+)?home)\\b", in: q)
    {
      if let home = homeDestination {
        return NavigationIntentResult(
          answer: DeterministicAnswer(intent: "nav_home", text: "Starting navigation to \(home.name)."),
          command: .navigateHome
        )
      } else {
        return NavigationIntentResult(
          answer: DeterministicAnswer(intent: "nav_home_unset", text: "No home destination saved yet. Open Setup to set Home."),
          command: nil
        )
      }
    }

    // Always allow mute / unmute / avoid-preference commands even if phrasing is short.
    if words <= 6, !hasNegation, matches("\\b(unmute|resume)\\s+(nav|navigation|alerts?|cues?)\\b", in: q) {
      return NavigationIntentResult(
        answer: DeterministicAnswer(intent: "nav_unmute", text: "Navigation alerts unmuted."),
        command: .unmute
      )
    }
    if words <= 6, !hasNegation,
       matches("\\b(mute|silence)\\s+(nav|navigation|alerts?|cues?)\\b|\\bstop\\s+(nav|navigation)\\s+(alerts?|cues?)\\b|\\bstop\\s+(alerts?|cues?)\\b", in: q)
    {
      return NavigationIntentResult(
        answer: DeterministicAnswer(intent: "nav_mute", text: "Navigation alerts muted."),
        command: .mute
      )
    }
    if words <= 8,
       !hasNegation,
       !matches("\\b(should|why|if|worth|compare|bad|good)\\b", in: q)
    {
      if matches("\\b(avoid|no|skip)\\s+tolls?\\b", in: q) {
        return NavigationIntentResult(
          answer: DeterministicAnswer(intent: "nav_avoid_tolls", text: "Avoiding tolls and recalculating."),
          command: .setAvoidTolls(true)
        )
      }
      if matches("\\b(allow|include|use)\\s+tolls?\\b", in: q) {
        return NavigationIntentResult(
          answer: DeterministicAnswer(intent: "nav_allow_tolls", text: "Allowing tolls and recalculating."),
          command: .setAvoidTolls(false)
        )
      }
      if matches("\\b(avoid|no|skip)\\s+highways?\\b", in: q) {
        return NavigationIntentResult(
          answer: DeterministicAnswer(intent: "nav_avoid_highways", text: "Avoiding highways and recalculating."),
          command: .setAvoidHighways(true)
        )
      }
      if matches("\\b(allow|include|use)\\s+highways?\\b", in: q) {
        return NavigationIntentResult(
          answer: DeterministicAnswer(intent: "nav_allow_highways", text: "Allowing highways and recalculating."),
          command: .setAvoidHighways(false)
        )
      }
    }

    guard navSnapshot.active else { return nil }

    // Let reasoning / fuel-feasibility / traffic-severity questions hit LFM3 with both contexts.
    if matches("\\b(why|explain|compare|should|shall|bad|worst|heavy|make it|enough fuel|can i|refuel|fuel)\\b", in: q) {
      return nil
    }

    if words <= 7, matches("\\b(reroute|recalculate|recalculate route|new route|find another route)\\b", in: q) {
      return NavigationIntentResult(
        answer: DeterministicAnswer(intent: "nav_reroute", text: "Recalculating route."),
        command: .reroute
      )
    }

    if words <= 8,
       matches("\\b(repeat\\s+(?:the\\s+)?(?:turn|direction|cue|instruction|nav|navigation)|repeat that|say that again)\\b|^repeat$", in: q)
    {
      let text = lastSpokenCue.flatMap { $0.isEmpty ? nil : $0 }
        ?? "In \(NavigationEngine.roundMetersForSpeech(navSnapshot.nextDistM)) meters, \(navSnapshot.nextStep)."
      return NavigationIntentResult(
        answer: DeterministicAnswer(intent: "nav_repeat", text: text),
        command: nil
      )
    }

    let poiOrRideOrJamGuard = "\\b(petrol|diesel|fuel|gas|pumps?|cafes?|coffee|malls?|restaurants?|dhabas?|hospitals?|clinics?|mechanics?|garages?|bathrooms?|washrooms?|restrooms?|toilets?|loos?|ridden|covered|riding|last ride|previous ride|jam|traffic)\\b"
    let explicitPOISearchQualifier = "\\b(nearest|closest|find|where is|where'?s|any|open|along|on (?:my |the )?way)\\b"
    let isDestinationArrivalQuery = matches("\\b(eta|expected time of arrival|estimated time of arrival|time of arrival|when will i arrive|when do i arrive|when will i reach|when do i reach|arrive at|reach)\\b", in: q)
      && !matches(explicitPOISearchQualifier, in: q)
      && !matches("\\b(ridden|covered|riding|last ride|previous ride|jam|traffic)\\b", in: q)

    if words <= 14,
       !matches("\\b(time|minutes?|hours?|eta)\\b", in: q),
       (!matches(poiOrRideOrJamGuard, in: q) || isDestinationArrivalQuery),
       matches("\\b(distance left|how far|km left|kilometers? left|kilometres? left|remaining distance|how many km|how many kilometers?|how many kilometres?|km remaining|kilometers? remaining|kilometres? remaining|km away|kilometers? away|kilometres? away|away from (?:my |the )?destination)\\b", in: q)
    {
      return NavigationIntentResult(
        answer: DeterministicAnswer(
          intent: "nav_distance_left",
          text: String(format: "%.1f kilometers remaining.", navSnapshot.remKm)
        ),
        command: nil
      )
    }

    if words <= 14,
       !matches("\\b(kilometers?|kilometres?|km|distance|how far)\\b", in: q),
       (!matches(poiOrRideOrJamGuard, in: q) || isDestinationArrivalQuery),
       matches("\\b(eta|expected time of arrival|estimated time of arrival|time of arrival|time left|arrival time|when will i arrive|when do i arrive|when will i reach|when do i reach|reach (?:my |the )?destination|how long left|how long)\\b", in: q)
    {
      let arrivalPart: String
      if let etaDate {
        let fmt = DateFormatter()
        fmt.timeStyle = .short
        fmt.dateStyle = .none
        arrivalPart = ", arriving at \(fmt.string(from: etaDate))"
      } else {
        arrivalPart = ""
      }
      let minWord = navSnapshot.etaMin == 1 ? "minute" : "minutes"
      return NavigationIntentResult(
        answer: DeterministicAnswer(
          intent: "nav_eta",
          text: "\(navSnapshot.etaMin) \(minWord) remaining\(arrivalPart)."
        ),
        command: nil
      )
    }

    if words <= 16,
       !matches("\\b(petrol|fuel|cafe|coffee|mall|restaurant|dhaba|hospital|mechanic|bathroom|washroom|restroom|toilet)\\b", in: q),
       matches("\\b(next turn|next step|where next|upcoming turn|left or (?:a )?right|right or (?:a )?left|which way next|which turn next|what to take next|what am i supposed to do next)\\b", in: q)
    {
      let flyHint = navSnapshot.onFlyover ? " You are on the flyover." : ""
      let distText: String
      if navSnapshot.nextDistM >= 1000 {
        distText = String(format: "%.1f kilometers", Double(navSnapshot.nextDistM) / 1000.0)
      } else {
        distText = "\(NavigationEngine.roundMetersForSpeech(navSnapshot.nextDistM)) meters"
      }
      let cleanStep = navSnapshot.nextStep.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
      return NavigationIntentResult(
        answer: DeterministicAnswer(
          intent: "nav_next_turn",
          text: "In \(distText), \(cleanStep).\(flyHint)"
        ),
        command: nil
      )
    }

    if words <= 10,
       !matches("\\b(set|save|as home|change|new|cancel|stop|end)\\b", in: q),
       matches("\\b(?:what(?:'s| is)\\s+(?:my\\s+)?destination|(?:my\\s+)?destination|where\\s+am\\s+i\\s+going)\\b", in: q)
    {
      let dest = navSnapshot.dest.isEmpty ? "your destination" : navSnapshot.dest
      return NavigationIntentResult(
        answer: DeterministicAnswer(
          intent: "nav_destination",
          text: String(format: "Heading to %@, %.1f kilometers remaining.", dest, navSnapshot.remKm)
        ),
        command: nil
      )
    }

    return nil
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
       !matches("\\b(why|compare|trend|explain|should|last ride|previous|recent|past|last \\d+|rides)\\b", in: q)
    {
      let text: String
      if let avg = snap.rideAvgRpm ?? snap.rideAggregates?.avgRpm {
        let eval = BikeRangeEvaluator.evaluate(value: avg, band: snap.bikeProfile.ranges.rpm)
        let maxPart = snap.rideAggregates?.maxRpm.map { ", max \(Int($0.rounded()))" } ?? ""
        text = "Your average RPM for this ride is \(Int(avg.rounded()))\(maxPart), \(eval.label)."
      } else {
        text = "Not enough RPM samples recorded yet for this ride to compute an average."
      }
      return DeterministicAnswer(intent: "ride_avg_rpm", text: text)
    }

    if parseRequestedWindowSeconds(q) == nil,
       matches("\\b(avg|average)\\b", in: q),
       matches("\\b(speed)\\b", in: q),
       words <= 12,
       !matches("\\b(why|compare|trend|explain|should|last ride|previous|recent|past|last \\d+|rides)\\b", in: q)
    {
      let text: String
      if let moving = snap.rideAggregates?.movingAvgSpeedKmh {
        let maxPart = (snap.rideMaxSpeedKmh ?? snap.rideAggregates?.maxSpeedKmh).map { ", max \(Int($0.rounded())) km/h" } ?? ""
        text = "Your moving average speed is \(Int(moving.rounded())) km/h\(maxPart)."
      } else if let avg = snap.rideAvgSpeedKmh {
        text = "Your average speed for this ride is \(Int(avg.rounded())) km/h."
      } else {
        text = "Not enough live ride data yet to calculate average speed."
      }
      return DeterministicAnswer(intent: "ride_avg_speed", text: text)
    }

    if parseRequestedWindowSeconds(q) == nil,
       matches("\\b(max|maximum|top|peak|highest)\\b", in: q),
       matches("\\b(speed)\\b", in: q),
       words <= 12,
       !matches("\\b(why|compare|trend|explain|should|last ride|previous|recent|past|last \\d+|rides)\\b", in: q)
    {
      let text: String
      if let maxSpd = snap.rideMaxSpeedKmh {
        text = "Your max speed for this ride is \(Int(maxSpd.rounded())) km/h."
      } else {
        text = "No max speed recorded yet for this ride."
      }
      return DeterministicAnswer(intent: "ride_max_speed", text: text)
    }

    if parseRequestedWindowSeconds(q) == nil,
       matches("\\b(avg|average)\\b", in: q),
       matches("\\b(mileage|kmpl|km/l|fuel economy|efficiency)\\b", in: q),
       words <= 10,
       !matches("\\b(why|compare|trend|explain|should|last ride|previous|recent|past|last \\d+|rides)\\b", in: q)
    {
      let text: String
      if let avg = snap.rideAvgKmpl {
        text = String(format: "Your average fuel economy for this ride is %.1f km/L.", avg)
      } else {
        text = "Not enough live ride data yet to calculate average fuel economy."
      }
      return DeterministicAnswer(intent: "ride_avg_kmpl", text: text)
    }

    if parseRequestedWindowSeconds(q) == nil,
       words <= 14,
       !matches("\\b(why|compare|trend|explain|last ride|past|left|remaining|away|destination)\\b", in: q),
       matches("\\b(how many (?:km|kilometers?|kilometres?) have i (?:covered|ridden|traveled|travelled|done|gone)|how much distance (?:have i )?(?:covered|ridden|traveled|travelled|done|gone)|how far have i (?:covered|ridden|traveled|travelled|gone)|(?:ride|trip) distance|distance (?:covered|ridden|traveled|travelled)(?: so far| in this ride| this ride)?)\\b", in: q)
    {
      let text: String
      if snap.riding {
        text = String(format: "You've covered %.2f km in this ride.", snap.rideDistanceKm)
      } else {
        text = "No active ride recording right now."
      }
      return DeterministicAnswer(intent: "ride_distance", text: text)
    }

    if parseRequestedWindowSeconds(q) != nil {
      return nil
    }

    if matches(analyticalOrHistoricalRegex, in: q) {
      return nil
    }

    if matches("\\b(summari[sz]e|summary|stats|statistics|status)\\b", in: q),
       matches("\\b(ride|trip|bike|state|right)\\b", in: q),
       words <= 12
    {
      if !snap.connected && !snap.riding {
        return DeterministicAnswer(
          intent: "ride_summary",
          text: String(
            format: "No active ride. Fuel %.1f of %.0f L.",
            snap.remainingFuelL, snap.tankCapacityL))
      }
      let mins = max(0, Int((snap.rideDurationSec / 60).rounded()))
      let avgPart = snap.rideAvgKmpl.map { String(format: ", %.1f km/L", $0) } ?? ""
      let oilPart = l?.oilTempC.map { String(format: ", oil %.0f°C", $0) } ?? ""
      let rangePart = snap.estRangeKm.map { ", safe range ~\($0) km" } ?? ""
      let milPart: String
      if let milOn = snap.milOn, milOn {
        milPart = " Warning: \(snap.dtcCount ?? 0) fault codes."
      } else {
        milPart = ""
      }
      if snap.riding {
        let distFormat = snap.rideDistanceKm < 1.0 ? "%.2f km" : "%.1f km"
        let distText = String(format: distFormat, snap.rideDistanceKm)
        return DeterministicAnswer(
          intent: "ride_summary",
          text: "\(distText), \(mins) min\(avgPart)\(oilPart)\(rangePart).\(milPart)")
      }
      let livePart: String
      if let spd = l?.speedKmh, let rpm = l?.rpm {
        livePart = "\(Int(spd.rounded())) km/h, \(Int(rpm.rounded())) RPM"
      } else {
        livePart = "OBD2 connected, not recording"
      }
      return DeterministicAnswer(
        intent: "ride_summary",
        text: "\(livePart)\(oilPart)\(rangePart).\(milPart)")
    }

    let metricTopicCount = [
      matches("\\b(rpm|revs?)\\b", in: q),
      matches("\\b(speed|how fast)\\b", in: q),
      matches("\\b(throttle|tps)\\b", in: q),
      matches("\\b(oil temp|oil temperature|engine temp|engine temperature|how hot)\\b", in: q),
      matches("\\b(iat|intake air|intake temp|intake temperature)\\b", in: q),
      matches("\\b(manifold pressure|intake pressure|map (?:pressure|reading|kpa|sensor))\\b", in: q),
      matches("\\b(range|fuel left|fuel remaining|tank|how much fuel)\\b", in: q),
      matches("\\b(mileage|kmpl|km/l|fuel economy|efficiency)\\b", in: q),
      matches("\\b(faults?|codes?|dtcs?|errors?|mil|check engine|diagnostic|diagnostics)\\b", in: q),
    ].filter { $0 }.count

    guard metricTopicCount <= 1 else {
      return nil
    }

    if matches(trendOrEvaluationRegex, in: q) {
      return nil
    }

    if matches("\\b(rpm|revs?)\\b", in: q),
       words <= 14,
       !matches(pastOrFutureMetricRegex, in: q),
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
       !matches(pastOrFutureMetricRegex, in: q),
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

    if matches("\\b(throttle|tps)\\b", in: q),
       words <= 10,
       !matches(pastOrFutureMetricRegex, in: q)
    {
      let wantsLive = matches(explicitLiveQualifierRegex, in: q)
      let text: String
      if !wantsLive, let avgTps = snap.rideAggregates?.avgThrottlePct {
        let eval = BikeRangeEvaluator.evaluate(value: avgTps, band: snap.bikeProfile.ranges.avgThrottlePct)
        let maxPart = snap.rideAggregates?.maxThrottlePct.map { String(format: ", max %.0f%%", $0) } ?? ""
        text = String(format: "Average throttle is %.0f%%%@, %@.", avgTps, maxPart, eval.label)
      } else if snap.connected, let tps = l?.throttlePct {
        text = String(format: "Throttle position is %.1f%%.", tps)
      } else {
        text = "Throttle position is not available right now."
      }
      return DeterministicAnswer(intent: "throttle", text: text)
    }

    if matches("\\b(oil temp|oil temperature|engine temp|engine temperature|how hot)\\b", in: q),
       words <= 10,
       !matches(pastOrFutureMetricRegex, in: q),
       !matches("\\b(fast|slow)\\b", in: q)
    {
      let text: String
      if snap.connected, let oil = l?.oilTempC {
        let eval = BikeRangeEvaluator.evaluate(value: oil, band: snap.bikeProfile.ranges.oilTempC)
        text = String(format: "Engine oil temperature is %.0f°C, %@.", oil, eval.label)
      } else {
        text = "Oil temperature is not available right now."
      }
      return DeterministicAnswer(intent: "oil_temp", text: text)
    }

    if matches("\\b(iat|intake air|intake temp|intake temperature)\\b", in: q),
       words <= 10,
       !matches(pastOrFutureMetricRegex, in: q)
    {
      let text: String
      if snap.connected, let iat = l?.iatC {
        text = String(format: "Intake air temperature is %.0f°C.", iat)
      } else {
        text = "Intake air temperature is not available right now."
      }
      return DeterministicAnswer(intent: "iat", text: text)
    }

    if matches("\\b(manifold pressure|intake pressure|map (?:pressure|reading|kpa|sensor))\\b", in: q),
       words <= 10,
       !matches(pastOrFutureMetricRegex, in: q)
    {
      let text: String
      if snap.connected, let map = l?.mapKpa {
        text = "Intake manifold pressure is \(Int(map.rounded())) kPa."
      } else {
        text = "MAP reading is not available right now."
      }
      return DeterministicAnswer(intent: "map", text: text)
    }

    if matches("\\b(range|fuel left|fuel remaining|tank|how much fuel)\\b", in: q),
       words <= 10,
       !matches(fuelConsumptionOrPlanningRegex, in: q)
    {
      let rangePart = snap.estRangeKm.map { " Conservative range ~\($0) km (reserve excluded)." } ?? ""
      return DeterministicAnswer(
        intent: "fuel",
        text: String(
          format: "Fuel left: %.1f of %.0f L.%@",
          snap.remainingFuelL, snap.tankCapacityL, rangePart))
    }

    if matches("\\b(mileage|kmpl|km/l|fuel economy|efficiency)\\b", in: q),
       words <= 8,
       !matches(pastOrFutureMetricRegex, in: q)
    {
      let wantsLive = matches(explicitLiveQualifierRegex, in: q)
      if wantsLive, let kmpl = l?.kmpl {
        return DeterministicAnswer(
          intent: "efficiency",
          text: String(format: "Instant fuel economy is %.1f km/L.", kmpl))
      }
      var parts: [String] = []
      if let avg = snap.rideAvgKmpl ?? snap.rideAggregates?.avgKmpl {
        let eval = BikeRangeEvaluator.evaluate(value: avg, band: snap.bikeProfile.ranges.rideAvgKmpl)
        parts.append(String(format: "ride average %.1f km/L (%@)", avg, eval.label))
      }
      if let kmpl = l?.kmpl, parts.isEmpty {
        parts.append(String(format: "instant %.1f km/L", kmpl))
      }
      if !parts.isEmpty {
        return DeterministicAnswer(
          intent: "efficiency",
          text: "Fuel economy: \(parts.joined(separator: ", ")).")
      }
      return DeterministicAnswer(
        intent: "efficiency",
        text: "Not enough live data yet to calculate fuel economy.")
    }

    if matches("\\b(faults?|codes?|dtcs?|errors?|mil|check engine|diagnostic|diagnostics)\\b", in: q),
       words <= 12,
       !matches(pastOrFutureMetricRegex, in: q)
    {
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

  /// Extracts a Phase 2 Search Along Route POI intent (e.g. fuel station, HP petrol,
  /// mechanic, hospital, cafe, restaurant/dhaba, shopping mall).
  static func parsePOISearchIntent(_ query: String) -> POISearchIntent? {
    let q = normalizeQuery(query)
    guard !q.isEmpty, q.count <= 120 else { return nil }

    let isAnalytical = matches(
      "\\b(which|best|recommend|compare|should|shall|make it|enough fuel|can i reach|cheaper|better|worth)\\b",
      in: q
    )

    let category: POICategory
    if matches("\\b(petrol|diesel|fuel stations?|gas stations?|bpcl|hpcl|indian oil|iocl|shell)\\b", in: q)
      || matches("\\b(hp|bp)\\s+(petrol|fuel|pump|station)\\b", in: q)
      || (matches("\\bpumps?\\b", in: q) && !matches("\\b(oil|fuel|water|coolant)\\s+pump\\b", in: q))
    {
      category = .fuel
    } else if matches("\\b(mechanics?|puncture|repair shops?|service centers?|service stations?|bike service|closest service|nearest service|garages?)\\b", in: q),
              !matches("\\bservice road\\b", in: q)
    {
      category = .mechanic
    } else if matches("\\b(hospitals?|clinics?|medical|pharmacy|emergency)\\b", in: q) {
      category = .hospital
    } else if matches("\\b(cafes?|coffee|starbucks|tea shop)\\b", in: q) {
      category = .cafe
    } else if matches("\\b(restaurants?|dhabas?|darshini|lunch|dinner|breakfast)\\b", in: q)
      || (matches("\\bfood\\b", in: q) && matches("\\b(near|nearest|find|where|stop|along|way|ahead|open)\\b", in: q))
    {
      category = .food
    } else if matches("\\b(malls?|shopping malls?|shopping center)\\b", in: q) {
      category = .mall
    } else if matches("\\b(bathrooms?|washrooms?|restrooms?|toilets?|loos?)\\b", in: q) {
      category = .restroom
    } else {
      return nil
    }

    let brandFilter: String?
    if category == .fuel && matches("\\b(hpcl|hp)\\b", in: q) {
      brandFilter = "hp"
    } else if category == .fuel && matches("\\b(bpcl|bp)\\b", in: q) {
      brandFilter = "bp"
    } else if category == .fuel && matches("\\bshell\\b", in: q) {
      brandFilter = "shell"
    } else if category == .fuel && matches("\\b(indian oil|indianoil|iocl)\\b", in: q) {
      brandFilter = "indian oil"
    } else if category == .cafe && matches("\\bstarbucks\\b", in: q) {
      brandFilter = "starbucks"
    } else {
      brandFilter = nil
    }

    return POISearchIntent(
      category: category,
      queryText: category.textQuery,
      brandFilter: brandFilter,
      isAnalytical: isAnalytical
    )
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
