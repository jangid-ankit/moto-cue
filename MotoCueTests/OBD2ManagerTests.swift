import Foundation
import XCTest
@testable import MotoCue

final class OBD2ManagerTests: XCTestCase {
  func testFrameBufferReassemblesFragmentedChunksAndFiltersNulls() {
    let buffer = ELMFrameBuffer()
    XCTAssertEqual(buffer.pushBytes(Data([0x34, 0x00, 0x31, 0x20, 0x30])), [])
    XCTAssertEqual(buffer.peek(), "41 0")
    XCTAssertEqual(buffer.pushText("C 1A F8\r>410D"), ["41 0C 1A F8\r"])
    XCTAssertEqual(buffer.peek(), "410D")
    XCTAssertEqual(buffer.pushText("3C>"), ["410D3C"])
    buffer.clear()
    XCTAssertEqual(buffer.peek(), "")
  }

  func testCleanResponseStripsEchoNoiseAndClassifiesErrors() {
    let ok = ELMPidParser.cleanResponse(raw: "010C\rSEARCHING...\r41 0C 1A F8\rOK\r", command: "010C")
    XCTAssertNil(ok.error)
    XCTAssertEqual(ok.cleaned, "41 0C 1A F8")

    XCTAssertEqual(ELMPidParser.cleanResponse(raw: "NO DATA\r", command: "010C").error, .noData)
    XCTAssertEqual(ELMPidParser.cleanResponse(raw: "UNABLE TO CONNECT\r", command: "0100").error, .unableToConnect)
    XCTAssertEqual(ELMPidParser.cleanResponse(raw: "CAN ERROR\r", command: "010C").error, .canError)
    XCTAssertEqual(ELMPidParser.cleanResponse(raw: "?\r", command: "ATFOO").error, .unknownCommand)
    XCTAssertEqual(ELMPidParser.cleanResponse(raw: "ERROR\r", command: "ATZ").error, .adapterError)
    XCTAssertNil(ELMPidParser.cleanResponse(raw: "ELM327 v1.5\r", command: "ATZ").error)
  }

  func testMultiPidSingleFrameAndIsoTpMultiFrameParsing() {
    let single = ELMPidParser.parseMultiPidMode01Response(
      requestedPids: [0x0C, 0x0D, 0x0B, 0x06, 0x11],
      rawText: "410C1AF80D3C0B3406801133")
    XCTAssertEqual(single?.count, 5)
    XCTAssertEqual(single?[0].numericValue, 1726)
    XCTAssertEqual(single?[1].numericValue, 60)
    XCTAssertEqual(single?[2].numericValue, 52)
    XCTAssertEqual(single?[3].numericValue, 0)
    XCTAssertEqual(single?[4].numericValue, 20)

    let multi = ELMPidParser.parseMultiPidMode01Response(
      requestedPids: [0x0C, 0x0D, 0x0B, 0x06],
      rawText: "00B\r0: 41 0C 00 00 0D 00\r1: 0B 64 06 80 00")
    XCTAssertEqual(multi?.count, 4)
    XCTAssertEqual(multi?[0].numericValue, 0)
    XCTAssertEqual(multi?[1].numericValue, 0)
    XCTAssertEqual(multi?[2].numericValue, 100)
    XCTAssertEqual(multi?[3].numericValue, 0)

    let reordered = ELMPidParser.parseMultiPidMode01Response(
      requestedPids: [0x0C, 0x0D],
      rawText: "410D3C0C1AF8")
    XCTAssertEqual(reordered?.count, 2)
    XCTAssertEqual(reordered?[0].pidNumber, 0x0D)
    XCTAssertEqual(reordered?[1].pidNumber, 0x0C)

    XCTAssertNil(ELMPidParser.parseMultiPidMode01Response(
      requestedPids: [0x0C, 0x0D],
      rawText: "410E3C0C1AF8"))
  }

  func testSortSupportedPidsMatchesOrder() {
    let sorted = ELM327Schedule.sortSupportedPids([0x01, 0x06, 0x0B, 0x0C, 0x0D, 0x11, 0x5C])
    XCTAssertEqual(sorted, [0x0C, 0x0D, 0x0B, 0x11, 0x01, 0x06, 0x5C])
    let fast = sorted.filter { ELM327Schedule.fastTierPids.contains($0) }
    XCTAssertEqual(ELMPidParser.formatMultiPidHex(fast), "010C0D0B1106")
  }

  func testNativeRideLoggerFlushesCsvEmitsRollupAndSerializesNewRide() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("obd2_logger_\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let logger = OBD2RideLogger(ridesDirectoryURL: tempDir)
    var updates: [[String: Any]] = []
    var rollups: [[String: Any]] = []
    logger.onRideUpdate = { updates.append($0) }
    logger.onRollup = { rollups.append($0) }

    let startExp = expectation(description: "startRide")
    var csvURL: URL?
    logger.startRide(startedAtMs: 1_700_000_000_000, fuelModelRaw: "ols", milOn: false, dtcCount: 0, milDistanceKm: 0) { summary in
      if let path = summary?.filePath { csvURL = URL(fileURLWithPath: path) }
      startExp.fulfill()
    }
    wait(for: [startExp], timeout: 2.0)
    XCTAssertNotNil(csvURL)

    logger.record(OBDRideCsvSample(
      timestampMs: 1_700_000_001_000, sweepMs: 120, rpm: 3000, speedKmh: 40,
      mapKpa: 50, throttlePct: 20, stftB1Pct: 0, iatC: 30, oilTempC: 80,
      fuelSys: "Closed (O2)", slowPidPolled: "", polledPids: "010C0D0B1106",
      sweepHz: 5.0, cmdRateHz: 5.0, interCmdDelayMs: 0, writeNoResp: false,
      appState: "background", screenAwake: false, sweepErrors: 0))
    logger.record(OBDRideCsvSample(
      timestampMs: 1_700_000_062_000, sweepMs: 125, rpm: 4000, speedKmh: 60,
      mapKpa: 60, throttlePct: 30, stftB1Pct: 1.5, iatC: 31, oilTempC: 82,
      fuelSys: "Closed (O2)", slowPidPolled: "015C", polledPids: "010C0D0B1106",
      sweepHz: 5.0, cmdRateHz: 5.0, interCmdDelayMs: 0, writeNoResp: false,
      appState: "background", screenAwake: false, sweepErrors: 0))

    let stopExp = expectation(description: "stopRide")
    logger.stopRide(endedAtMs: 1_700_000_063_000) { summary in
      XCTAssertEqual(summary?.endedAtMs, 1_700_000_063_000)
      XCTAssertEqual(summary?.rowCount, 2)
      XCTAssertEqual(summary?.maxRpm, 4000)
      XCTAssertEqual(summary?.maxSpeedKmh, 60)
      XCTAssertEqual(summary?.maxOilTempC, 82)
      stopExp.fulfill()
    }
    wait(for: [stopExp], timeout: 2.0)

    let contents = try String(contentsOf: XCTUnwrap(csvURL), encoding: .utf8)
    let lines = contents.split(separator: "\n")
    XCTAssertEqual(lines.count, 3)
    XCTAssertEqual(String(lines[0]), OBD2RideLogger.csvHeader)
    XCTAssertTrue(lines[1].contains("background"))
    XCTAssertFalse(rollups.isEmpty)
    XCTAssertEqual(rollups.first?["sampleCount"] as? Int, 2)

    let secondExp = expectation(description: "secondRide")
    var secondURL: URL?
    logger.startRide(startedAtMs: 1_700_000_070_000) { summary in
      if let path = summary?.filePath { secondURL = URL(fileURLWithPath: path) }
      secondExp.fulfill()
    }
    wait(for: [secondExp], timeout: 2.0)
    XCTAssertNotEqual(secondURL, csvURL)
    XCTAssertFalse(updates.isEmpty)
  }

  func testAutoReconnectRestorationAndBrownoutDebounce() {
    let id = UUID()
    let ours = [OBD2Manager.restorationID]
    XCTAssertFalse(OBD2Manager.shouldRestore(nil, wasEnabled: true, savedID: id))
    XCTAssertFalse(OBD2Manager.shouldRestore(["other"], wasEnabled: true, savedID: id))
    XCTAssertFalse(OBD2Manager.shouldRestore(ours, wasEnabled: false, savedID: id))
    XCTAssertFalse(OBD2Manager.shouldRestore(ours, wasEnabled: true, savedID: nil))
    XCTAssertTrue(OBD2Manager.shouldRestore(ours, wasEnabled: true, savedID: id))

    XCTAssertEqual(OBD2Manager.reconnectDelay(rapidDrop: false), 0)
    XCTAssertEqual(OBD2Manager.reconnectDelay(rapidDrop: true), 1.5)
  }

  func testSupportedPidBitmapAndMonitorStatusAndChunking() {
    let block0 = ELMPidParser.parseSupportedPidsBlock(rawText: "4100A43A8001", baseOffset: 0x00)
    XCTAssertEqual(block0, [0x01, 0x03, 0x06, 0x0B, 0x0C, 0x0D, 0x0F, 0x11, 0x20])

    let monitor = ELMPidParser.parseMonitorStatusHex("82 07 61 00")
    XCTAssertEqual(monitor?.milOn, true)
    XCTAssertEqual(monitor?.dtcCount, 2)

    XCTAssertEqual(ELMPidParser.chunkPids([1, 2, 3, 4, 5, 6, 7]), [[1, 2, 3, 4, 5, 6], [7]])
    XCTAssertEqual(ELMPidParser.formatMultiPidHex([0x0C, 0x0D, 0x0B, 0x06, 0x11]), "010C0D0B0611")
  }

  func testErrorBackoffAndSlowPidScheduling() {
    XCTAssertEqual(ELM327Schedule.backoffMs(forConsecutiveErrors: 0), 0)
    XCTAssertEqual(ELM327Schedule.backoffMs(forConsecutiveErrors: 1), 250)
    XCTAssertEqual(ELM327Schedule.backoffMs(forConsecutiveErrors: 2), 500)
    XCTAssertEqual(ELM327Schedule.backoffMs(forConsecutiveErrors: 3), 1000)
    XCTAssertEqual(ELM327Schedule.backoffMs(forConsecutiveErrors: 4), 2000)
    XCTAssertEqual(ELM327Schedule.backoffMs(forConsecutiveErrors: 10), 2000)

    let due = ELM327Schedule.pickNextSlowPid(
      availableSlowPids: [0x03, 0x5C, 0x0F],
      lastPolledAtMs: [0x03: 10_000, 0x5C: 5_000, 0x0F: 20_000],
      nowMs: 26_000)
    XCTAssertEqual(due, 0x03)
  }

  func testCommandQueueSerializesFramesTimesOutAndDrainsOnDisconnect() {
    let q = DispatchQueue(label: "test.elm.queue")
    var sent: [String] = []
    var queueRef: ELM327CommandQueue!

    queueRef = ELM327CommandQueue(queue: q) { data, done in
      let cmd = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      sent.append(cmd)
      done(nil)
      if cmd == "010C" {
        q.asyncAfter(deadline: .now() + .milliseconds(10)) {
          queueRef.receive(data: Data("41 0C ".utf8))
        }
        q.asyncAfter(deadline: .now() + .milliseconds(20)) {
          queueRef.receive(data: Data("1A F8>".utf8))
        }
      }
    }

    let okExp = expectation(description: "010C response")
    let timeoutExp = expectation(description: "timeout")
    let disconnectExp = expectation(description: "queued disconnect")

    q.async {
      queueRef.enqueue(command: "010C", timeoutMs: 500) { res in
        XCTAssertNil(res.error)
        XCTAssertEqual(res.cleaned, "41 0C 1A F8")
        okExp.fulfill()
      }
      queueRef.enqueue(command: "SILENT", timeoutMs: 60) { res in
        XCTAssertEqual(res.error, .timeout)
        timeoutExp.fulfill()
        queueRef.enqueue(command: "AFTER1", timeoutMs: 500) { r in
          XCTAssertEqual(r.error, .disconnected)
          disconnectExp.fulfill()
        }
        queueRef.disconnect()
      }
    }

    wait(for: [okExp, timeoutExp, disconnectExp], timeout: 2.0)
    XCTAssertEqual(sent.prefix(2), ["010C", "SILENT"])
  }

  func testReassembleIsoTpFiltersAllNoiseLines() {
    let raw = """
    SEARCHING...
    BUS INIT: OK
    0: 41 00 BE 3E
    OK
    1: A8 13
    """
    XCTAssertEqual(ELMPidParser.reassembleIsoTpHex(raw), "4100BE3EA813")
  }
}
