import Foundation

/// Serializes all reads/writes to `rides_index.json` and `app_state.json` via Swift actor isolation
/// so background CSV flushes, orphan ride recovery, and adapter updates never race.
actor RideStorage {
  private let baseDirectory: URL
  private let ridesDirectory: URL
  private let indexURL: URL
  private let stateURL: URL
  private let fileManager = FileManager.default
  private let encoder: JSONEncoder
  private let decoder = JSONDecoder()

  init(baseDirectoryURL: URL? = nil) {
    if let baseDirectoryURL {
      self.baseDirectory = baseDirectoryURL
    } else {
      let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      self.baseDirectory = docs.appendingPathComponent("neurotorq", isDirectory: true)
    }
    self.ridesDirectory = self.baseDirectory.appendingPathComponent("rides", isDirectory: true)
    self.indexURL = self.baseDirectory.appendingPathComponent("rides_index.json")
    self.stateURL = self.baseDirectory.appendingPathComponent("app_state.json")
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    self.encoder = enc
  }

  private func ensureDirectories() throws {
    try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: ridesDirectory, withIntermediateDirectories: true)
  }

  func loadAppState() -> PersistedAppState {
    do {
      try ensureDirectories()
      guard fileManager.fileExists(atPath: stateURL.path) else {
        return PersistedAppState(fuelTank: .makeDefault(), lastAdapter: nil)
      }
      let data = try Data(contentsOf: stateURL)
      return try decoder.decode(PersistedAppState.self, from: data)
    } catch {
      NSLog("[RideStorage] loadAppState failed: %@", error.localizedDescription)
      backupCorruptFileIfPresent(stateURL)
      return PersistedAppState(fuelTank: .makeDefault(), lastAdapter: nil)
    }
  }

  func saveAppState(_ state: PersistedAppState) {
    do {
      try ensureDirectories()
      let data = try encoder.encode(state)
      try data.write(to: stateURL, options: .atomic)
    } catch {
      NSLog("[RideStorage] saveAppState failed: %@", error.localizedDescription)
    }
  }

  func loadAndRecoverRides() -> [RideSummary] {
    do {
      try ensureDirectories()
      var loaded: [RideSummary] = []
      var repairedAny = false
      if fileManager.fileExists(atPath: indexURL.path) {
        let data = try Data(contentsOf: indexURL)
        do {
          loaded = try decoder.decode([RideSummary].self, from: data)
        } catch {
          NSLog("[RideStorage] rides_index decode failed: %@", error.localizedDescription)
          backupCorruptFileIfPresent(indexURL)
          repairedAny = true
        }
      }

      var recovered: [RideSummary] = loaded.map { ride in
        let resolvedPath = resolveRideFilePath(fileName: ride.fileName, storedPath: ride.filePath)
        var updated = ride
        if let resolvedPath, resolvedPath != ride.filePath {
          updated.filePath = resolvedPath
          repairedAny = true
        }
        if updated.endedAtMs == nil {
          repairedAny = true
          let tail = inspectRideCsvTail(filePath: updated.filePath)
          updated.endedAtMs = tail.lastTimestampMs ?? updated.startedAtMs
          updated.rowCount = max(updated.rowCount, tail.rowCount)
        }
        return updated
      }

      // Scan rides/ for any orphan CSV files not yet registered in rides_index.json.
      let knownFiles = Set(recovered.map(\.fileName))
      if let entries = try? fileManager.contentsOfDirectory(
        at: ridesDirectory,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
      ) {
        for url in entries where url.pathExtension.lowercased() == "csv" && url.lastPathComponent.hasPrefix("ride_") {
          let fileName = url.lastPathComponent
          guard !knownFiles.contains(fileName) else { continue }
          let tail = inspectRideCsvTail(filePath: url.path)
          guard tail.rowCount > 0 else { continue }
          let stem = url.deletingPathExtension().lastPathComponent
          let ts = tail.lastTimestampMs ?? Int64(Date().timeIntervalSince1970 * 1000)
          recovered.insert(
            RideSummary(
              id: stem,
              fileName: fileName,
              filePath: url.path,
              startedAtMs: tail.firstTimestampMs ?? ts,
              endedAtMs: ts,
              rowCount: tail.rowCount
            ),
            at: 0
          )
          repairedAny = true
        }
      }

      if repairedAny {
        saveRidesIndexUnlocked(recovered)
      }
      return recovered
    } catch {
      NSLog("[RideStorage] loadAndRecoverRides failed: %@", error.localizedDescription)
      return []
    }
  }

  func upsertRideSummary(_ summary: RideSummary) {
    do {
      try ensureDirectories()
      guard var list = loadRidesIndexUnlocked() else {
        NSLog("[RideStorage] upsertRideSummary refused to overwrite unreadable rides_index.json")
        return
      }
      if let idx = list.firstIndex(where: { $0.id == summary.id }) {
        list[idx] = summary
      } else {
        list.insert(summary, at: 0)
      }
      saveRidesIndexUnlocked(list)
    } catch {
      NSLog("[RideStorage] upsertRideSummary failed: %@", error.localizedDescription)
    }
  }

  func deleteRide(_ summary: RideSummary) -> [RideSummary] {
    if let path = resolveRideFilePath(fileName: summary.fileName, storedPath: summary.filePath) {
      do {
        try fileManager.removeItem(atPath: path)
      } catch {
        NSLog("[RideStorage] removeItem failed for %@: %@", path, error.localizedDescription)
      }
    }
    var list = loadRidesIndexUnlocked() ?? []
    list.removeAll { $0.id == summary.id }
    saveRidesIndexUnlocked(list)
    return list
  }

  func resolveRideFileURL(for summary: RideSummary) -> URL? {
    guard let path = resolveRideFilePath(fileName: summary.fileName, storedPath: summary.filePath) else {
      return nil
    }
    return URL(fileURLWithPath: path)
  }

  private func loadRidesIndexUnlocked() -> [RideSummary]? {
    guard fileManager.fileExists(atPath: indexURL.path) else { return [] }
    do {
      let data = try Data(contentsOf: indexURL)
      return try decoder.decode([RideSummary].self, from: data)
    } catch {
      NSLog("[RideStorage] loadRidesIndexUnlocked failed: %@", error.localizedDescription)
      return nil
    }
  }

  private func backupCorruptFileIfPresent(_ url: URL) {
    guard fileManager.fileExists(atPath: url.path) else { return }
    let stamp = Int64(Date().timeIntervalSince1970)
    let backup = url.appendingPathExtension("corrupt.\(stamp)")
    do {
      try fileManager.copyItem(at: url, to: backup)
    } catch {
      NSLog("[RideStorage] backupCorruptFile failed: %@", error.localizedDescription)
    }
  }

  private func saveRidesIndexUnlocked(_ rides: [RideSummary]) {
    do {
      try ensureDirectories()
      let data = try encoder.encode(rides)
      try data.write(to: indexURL, options: .atomic)
    } catch {
      NSLog("[RideStorage] saveRidesIndex failed: %@", error.localizedDescription)
    }
  }

  private func resolveRideFilePath(fileName: String, storedPath: String) -> String? {
    let current = ridesDirectory.appendingPathComponent(fileName).path
    if fileManager.fileExists(atPath: current) { return current }
    let cleanStored = storedPath.replacingOccurrences(of: "file://", with: "")
    if cleanStored != current && fileManager.fileExists(atPath: cleanStored) { return cleanStored }
    return nil
  }

  private func inspectRideCsvTail(filePath: String) -> (rowCount: Int, firstTimestampMs: Int64?, lastTimestampMs: Int64?) {
    guard fileManager.fileExists(atPath: filePath),
          let raw = try? String(contentsOfFile: filePath, encoding: .utf8)
    else { return (0, nil, nil) }
    let lines = raw
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard lines.count > 1, let first = lines.dropFirst().first, let last = lines.last else { return (0, nil, nil) }
    let firstTs = Int64(first.split(separator: ",", maxSplits: 1).first.map(String.init) ?? "")
    let lastTs = Int64(last.split(separator: ",", maxSplits: 1).first.map(String.init) ?? "")
    return (
      lines.count - 1,
      (firstTs ?? 0) > 0 ? firstTs : nil,
      (lastTs ?? 0) > 0 ? lastTs : nil
    )
  }
}
