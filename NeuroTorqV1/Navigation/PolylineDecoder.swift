import CoreLocation
import Foundation

enum PolylineDecoderError: LocalizedError, Equatable {
  case truncatedSequence
  case invalidCharacter(UInt8)

  var errorDescription: String? {
    switch self {
    case .truncatedSequence: return "Encoded polyline ended unexpectedly."
    case .invalidCharacter(let byte): return "Invalid polyline byte \(byte)."
    }
  }
}

/// Pure-Swift Google Encoded Polyline decoder (`1e-5` degree precision).
enum PolylineDecoder {
  private static let scale = 1e5

  /// Decodes a Google Encoded Polyline string into coordinates, stopping cleanly
  /// if input is empty or truncated at the end.
  static func decode(_ encoded: String) -> [CLLocationCoordinate2D] {
    (try? decodeStrict(encoded)) ?? decodeBestEffort(encoded)
  }

  /// Strict variant that throws on malformed or truncated polyline bytes.
  static func decodeStrict(_ encoded: String) throws -> [CLLocationCoordinate2D] {
    guard !encoded.isEmpty else { return [] }
    let bytes = Array(encoded.utf8)
    var index = 0
    var lat = 0
    var lng = 0
    var coordinates: [CLLocationCoordinate2D] = []
    coordinates.reserveCapacity(max(4, bytes.count / 4))

    while index < bytes.count {
      let dLat = try decodeSignedValue(bytes: bytes, index: &index)
      let dLng = try decodeSignedValue(bytes: bytes, index: &index)
      lat += dLat
      lng += dLng
      coordinates.append(CLLocationCoordinate2D(
        latitude: Double(lat) / scale,
        longitude: Double(lng) / scale
      ))
    }
    return coordinates
  }

  private static func decodeBestEffort(_ encoded: String) -> [CLLocationCoordinate2D] {
    guard !encoded.isEmpty else { return [] }
    let bytes = Array(encoded.utf8)
    var index = 0
    var lat = 0
    var lng = 0
    var coordinates: [CLLocationCoordinate2D] = []
    coordinates.reserveCapacity(max(4, bytes.count / 4))

    while index < bytes.count {
      guard let dLat = try? decodeSignedValue(bytes: bytes, index: &index),
            let dLng = try? decodeSignedValue(bytes: bytes, index: &index)
      else { break }
      lat += dLat
      lng += dLng
      coordinates.append(CLLocationCoordinate2D(
        latitude: Double(lat) / scale,
        longitude: Double(lng) / scale
      ))
    }
    return coordinates
  }

  /// Encodes coordinates back into a Google Encoded Polyline (used by unit tests & tooling).
  static func encode(_ coordinates: [CLLocationCoordinate2D]) -> String {
    var output = ""
    var prevLat = 0
    var prevLng = 0
    for coord in coordinates {
      guard coord.latitude.isFinite, coord.longitude.isFinite else { continue }
      let lat = Int((coord.latitude * scale).rounded())
      let lng = Int((coord.longitude * scale).rounded())
      encodeSignedValue(lat - prevLat, into: &output)
      encodeSignedValue(lng - prevLng, into: &output)
      prevLat = lat
      prevLng = lng
    }
    return output
  }

  private static func decodeSignedValue(bytes: [UInt8], index: inout Int) throws -> Int {
    var result = 0
    var shift = 0
    while true {
      guard index < bytes.count else { throw PolylineDecoderError.truncatedSequence }
      let raw = bytes[index]
      index += 1
      guard (63...126).contains(raw) else { throw PolylineDecoderError.invalidCharacter(raw) }
      let chunk = Int(raw - 63)
      result |= (chunk & 0x1f) << shift
      shift += 5
      if chunk < 0x20 {
        break
      }
      if shift >= 35 {
        throw PolylineDecoderError.invalidCharacter(raw)
      }
    }
    return (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
  }

  private static func encodeSignedValue(_ value: Int, into output: inout String) {
    var v = value < 0 ? ~(value << 1) : (value << 1)
    while v >= 0x20 {
      let charCode = (0x20 | (v & 0x1f)) + 63
      if let scalar = UnicodeScalar(charCode) {
        output.unicodeScalars.append(scalar)
      }
      v >>= 5
    }
    if let scalar = UnicodeScalar(v + 63) {
      output.unicodeScalars.append(scalar)
    }
  }
}
