import CoreLocation
import Foundation

struct IndexedStep: Equatable, Sendable {
  let stepIndex: Int
  let distanceMeters: Double
  let staticDurationSec: TimeInterval
  let startRouteIndex: Int
  let endRouteIndex: Int
  let startAlongM: Double
  let endAlongM: Double
  let maneuver: String?
  let instruction: String
}

struct CurveAlert: Identifiable, Equatable, Sendable {
  let id: Int
  let alongM: Double
  let vertexIndex: Int
  let totalTurnDeg: Double
  let direction: String
  let isHairpin: Bool
}

struct RouteProjection: Equatable, Sendable {
  let matchedIndex: Int
  let alongRouteM: Double
  let perpendicularDistanceM: Double
  let segmentFraction: Double
}

/// Precomputed route-level geometry used off `@MainActor` for O(window) tracking,
/// monotonic step mapping, flyover/traffic-jam lookup, and curve clustering.
struct IndexedRoute: Sendable {
  let route: RouteResult
  let coordinates: [RouteLatLng]
  let cumulativeDistancesM: [Double]
  let totalDistanceM: Double
  let totalDurationSec: TimeInterval
  let steps: [IndexedStep]
  let flyoverSegments: [Range<Int>]
  let trafficJamSegments: [Range<Int>]
  let curves: [CurveAlert]

  private static let earthRadiusM = 6_371_000.0

  init?(route: RouteResult) {
    let decoded: [CLLocationCoordinate2D]
    if let encoded = route.polyline?.encodedPolyline, !encoded.isEmpty {
      decoded = PolylineDecoder.decode(encoded)
    } else {
      decoded = Self.fallbackCoordinatesFromSteps(route)
    }
    guard decoded.count >= 2 else { return nil }

    let coords = decoded.map(RouteLatLng.init)
    var cumulative = [Double](repeating: 0, count: coords.count)
    for i in 1..<coords.count {
      cumulative[i] = cumulative[i - 1] + Self.haversineMeters(coords[i - 1], coords[i])
    }

    let polyTotal = cumulative.last ?? 0
    let totalDistance = polyTotal > 0 ? polyTotal : Double(route.distanceMeters ?? 0)
    let totalDuration = route.durationSeconds > 0
      ? route.durationSeconds
      : max(1, route.staticDurationSeconds)

    self.route = route
    self.coordinates = coords
    self.cumulativeDistancesM = cumulative
    self.totalDistanceM = totalDistance
    self.totalDurationSec = totalDuration
    self.steps = Self.buildIndexedSteps(
      route: route,
      coordinates: coords,
      cumulativeDistancesM: cumulative
    )
    self.flyoverSegments = Self.buildFlyoverSegments(
      route.polylineDetails?.flyoverInfo,
      maxIndex: coords.count - 1
    )
    self.trafficJamSegments = Self.buildTrafficJamSegments(
      route.travelAdvisory?.speedReadingIntervals,
      maxIndex: coords.count - 1
    )
    self.curves = Self.detectCurves(
      coordinates: coords,
      cumulativeDistancesM: cumulative
    )
  }

  /// Projects a coordinate onto the route polyline using a local search window first,
  /// falling back to the full polyline if the rider jumps > 60 m away from the window.
  func project(
    _ coord: CLLocationCoordinate2D,
    hintIndex: Int? = nil,
    windowBack: Int = 10,
    windowAhead: Int = 40
  ) -> RouteProjection {
    let target = RouteLatLng(coord)
    let lastSegment = coordinates.count - 2

    if let hintIndex, lastSegment >= 0 {
      let lo = max(0, hintIndex - windowBack)
      let hi = min(lastSegment, hintIndex + windowAhead)
      if lo <= hi {
        let local = projectRange(target, from: lo, to: hi)
        if local.perpendicularDistanceM <= 60.0 {
          return local
        }
      }
    }
    return projectRange(target, from: 0, to: max(0, lastSegment))
  }

  /// Returns an interpolated coordinate and bearing (deg 0..<360) for a given distance along route.
  func interpolate(atAlongM rawAlongM: Double) -> (coordinate: CLLocationCoordinate2D, courseDeg: Double, segmentIndex: Int) {
    let alongM = max(0, min(totalDistanceM, rawAlongM))
    guard coordinates.count >= 2 else {
      return (coordinates[0].coordinate, 0, 0)
    }

    var lo = 0
    var hi = cumulativeDistancesM.count - 2
    while lo < hi {
      let mid = (lo + hi + 1) / 2
      if cumulativeDistancesM[mid] <= alongM {
        lo = mid
      } else {
        hi = mid - 1
      }
    }
    let idx = lo
    let segStartM = cumulativeDistancesM[idx]
    let segEndM = cumulativeDistancesM[idx + 1]
    let segLen = max(1e-6, segEndM - segStartM)
    let t = max(0, min(1, (alongM - segStartM) / segLen))

    let a = coordinates[idx]
    let b = coordinates[idx + 1]
    let lat = a.latitude + (b.latitude - a.latitude) * t
    let lng = Self.wrapLongitude(a.longitude + Self.wrapDeltaLongitude(b.longitude - a.longitude) * t)
    let course = Self.bearingDegrees(from: a, to: b)
    return (CLLocationCoordinate2D(latitude: lat, longitude: lng), course, idx)
  }

  /// Returns remaining duration scaled smoothly by static step durations when available.
  func remainingDurationSec(atAlongM alongM: Double) -> TimeInterval {
    guard totalDistanceM > 0 else { return 0 }
    let clamped = max(0, min(totalDistanceM, alongM))
    if clamped >= totalDistanceM { return 0 }

    let totalStepStatic = steps.reduce(0.0) { $0 + $1.staticDurationSec }
    guard totalStepStatic > 0 else {
      return totalDurationSec * ((totalDistanceM - clamped) / totalDistanceM)
    }

    var remainingStatic = 0.0
    for step in steps {
      if clamped <= step.startAlongM {
        remainingStatic += step.staticDurationSec
      } else if clamped < step.endAlongM {
        let stepSpan = max(1e-6, step.endAlongM - step.startAlongM)
        let fracLeft = max(0, min(1, (step.endAlongM - clamped) / stepSpan))
        remainingStatic += step.staticDurationSec * fracLeft
      }
    }
    let trafficScale = totalDurationSec / totalStepStatic
    return remainingStatic * trafficScale
  }

  /// Returns `(isCurrentlyOnFlyover, distanceToNextFlyoverM, nextFlyoverStartIndex)`.
  func flyoverStatus(
    atIndex index: Int,
    alongM: Double,
    lookaheadM: Double
  ) -> (onFlyover: Bool, upcomingMeters: Int?, upcomingSegmentIndex: Int?) {
    for seg in flyoverSegments {
      if seg.contains(index) {
        return (true, nil, seg.lowerBound)
      }
      if seg.lowerBound > index {
        let dist = cumulativeDistancesM[seg.lowerBound] - alongM
        if dist >= 0 && dist <= lookaheadM {
          return (false, Int(dist.rounded()), seg.lowerBound)
        }
        break
      }
    }
    return (false, nil, nil)
  }

  /// Sums `TRAFFIC_JAM` segment lengths overlapping `[alongM, alongM + lookaheadM]`.
  func jamAheadMeters(
    atAlongM alongM: Double,
    lookaheadM: Double = 5_000.0
  ) -> (totalJamM: Double, nearestStartIndex: Int?, nearestJamLengthM: Double, distanceToNearestM: Double?) {
    let windowEnd = alongM + lookaheadM
    var total = 0.0
    var nearestStart: Int?
    var nearestLen = 0.0
    var nearestDist: Double?

    for seg in trafficJamSegments {
      let sM = cumulativeDistancesM[seg.lowerBound]
      let eM = cumulativeDistancesM[min(seg.upperBound, cumulativeDistancesM.count - 1)]
      guard eM > alongM && sM < windowEnd else { continue }
      let overlapStart = max(sM, alongM)
      let overlapEnd = min(eM, windowEnd)
      let overlap = max(0, overlapEnd - overlapStart)
      total += overlap
      if nearestStart == nil {
        nearestStart = seg.lowerBound
        nearestLen = max(0, eM - sM)
        nearestDist = max(0, sM - alongM)
      }
    }
    return (total, nearestStart, nearestLen, nearestDist)
  }

  /// Returns the nearest upcoming curve cluster within `[alongM, alongM + lookaheadM]`.
  func upcomingCurve(atAlongM alongM: Double, lookaheadM: Double) -> CurveAlert? {
    for curve in curves {
      if curve.alongM < alongM { continue }
      if curve.alongM - alongM <= lookaheadM {
        return curve
      }
      break
    }
    return nil
  }

  // MARK: - Private Builders

  private func projectRange(_ target: RouteLatLng, from lo: Int, to hi: Int) -> RouteProjection {
    guard hi >= lo, coordinates.count >= 2 else {
      return RouteProjection(matchedIndex: 0, alongRouteM: 0, perpendicularDistanceM: .infinity, segmentFraction: 0)
    }

    var bestDistSq = Double.infinity
    var bestIdx = lo
    var bestFraction = 0.0
    var bestAlong = cumulativeDistancesM[lo]

    for i in lo...hi {
      let a = coordinates[i]
      let b = coordinates[i + 1]
      let proj = Self.projectPointOntoSegment(target, a: a, b: b)
      if proj.distSq < bestDistSq {
        bestDistSq = proj.distSq
        bestIdx = i
        bestFraction = proj.t
        let segLen = cumulativeDistancesM[i + 1] - cumulativeDistancesM[i]
        bestAlong = cumulativeDistancesM[i] + segLen * proj.t
      }
    }

    return RouteProjection(
      matchedIndex: bestIdx,
      alongRouteM: bestAlong,
      perpendicularDistanceM: sqrt(max(0, bestDistSq)),
      segmentFraction: bestFraction
    )
  }

  private static func buildIndexedSteps(
    route: RouteResult,
    coordinates: [RouteLatLng],
    cumulativeDistancesM: [Double]
  ) -> [IndexedStep] {
    let rawSteps = (route.legs ?? []).flatMap { $0.steps ?? [] }
    guard !rawSteps.isEmpty else {
      return [
        IndexedStep(
          stepIndex: 0,
          distanceMeters: cumulativeDistancesM.last ?? 0,
          staticDurationSec: route.staticDurationSeconds,
          startRouteIndex: 0,
          endRouteIndex: coordinates.count - 1,
          startAlongM: 0,
          endAlongM: cumulativeDistancesM.last ?? 0,
          maneuver: nil,
          instruction: route.summaryLabel
        ),
      ]
    }

    var result: [IndexedStep] = []
    result.reserveCapacity(rawSteps.count)
    var searchCursor = 0

    for (idx, step) in rawSteps.enumerated() {
      let startIdx: Int
      if let startLoc = step.startLocation?.latLng {
        startIdx = nearestVertexIndex(
          to: startLoc,
          in: coordinates,
          from: searchCursor
        )
      } else {
        startIdx = searchCursor
      }

      let endIdx: Int
      if let endLoc = step.endLocation?.latLng {
        endIdx = nearestVertexIndex(
          to: endLoc,
          in: coordinates,
          from: startIdx
        )
      } else {
        endIdx = (idx == rawSteps.count - 1) ? coordinates.count - 1 : startIdx
      }

      let safeEnd = max(startIdx, min(coordinates.count - 1, endIdx))
      searchCursor = safeEnd

      let startAlong = cumulativeDistancesM[startIdx]
      let endAlong = cumulativeDistancesM[safeEnd]
      let stepDist = Double(step.distanceMeters ?? Int((endAlong - startAlong).rounded()))
      let instruction = step.navigationInstruction?.conciseSpokenInstruction ?? "Continue ahead"

      result.append(IndexedStep(
        stepIndex: idx,
        distanceMeters: max(0, stepDist),
        staticDurationSec: step.staticDurationSeconds,
        startRouteIndex: startIdx,
        endRouteIndex: safeEnd,
        startAlongM: startAlong,
        endAlongM: max(startAlong, endAlong),
        maneuver: step.navigationInstruction?.maneuver,
        instruction: instruction
      ))
    }
    return result
  }

  private static func nearestVertexIndex(
    to target: RouteLatLng,
    in coordinates: [RouteLatLng],
    from startCursor: Int
  ) -> Int {
    guard startCursor < coordinates.count else { return max(0, coordinates.count - 1) }
    var bestIdx = startCursor
    var bestDist = Double.infinity
    for i in startCursor..<coordinates.count {
      let d = haversineMeters(target, coordinates[i])
      if d < bestDist {
        bestDist = d
        bestIdx = i
      } else if d > bestDist + 400.0 && bestDist < 50.0 {
        // Early stop once we've clearly passed a close match (protects loops/U-turns).
        break
      }
    }
    return bestIdx
  }

  private static func buildFlyoverSegments(_ infos: [FlyoverInfo]?, maxIndex: Int) -> [Range<Int>] {
    guard let infos, maxIndex >= 1 else { return [] }
    let ranges = infos.compactMap { info -> Range<Int>? in
      guard info.flyoverPresence == .exists, let idx = info.polylinePointIndex else { return nil }
      let lo = max(0, min(maxIndex, idx.startIndex))
      let hi = max(lo + 1, min(maxIndex + 1, max(idx.endIndex, idx.startIndex + 1)))
      return lo..<hi
    }
    return ranges.sorted { $0.lowerBound < $1.lowerBound }
  }

  private static func buildTrafficJamSegments(_ intervals: [SpeedReadingInterval]?, maxIndex: Int) -> [Range<Int>] {
    guard let intervals, maxIndex >= 1 else { return [] }
    let sorted = intervals.compactMap { interval -> Range<Int>? in
      guard interval.speed == .trafficJam else { return nil }
      let lo = max(0, min(maxIndex, interval.startPolylinePointIndex))
      let hi = max(lo + 1, min(maxIndex + 1, max(interval.endPolylinePointIndex, interval.startPolylinePointIndex + 1)))
      return lo..<hi
    }
    .sorted { $0.lowerBound < $1.lowerBound }
    var merged: [Range<Int>] = []
    for seg in sorted {
      if let last = merged.last, seg.lowerBound <= last.upperBound {
        merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, seg.upperBound)
      } else {
        merged.append(seg)
      }
    }
    return merged
  }

  /// Detects curves by measuring signed bearing delta over a chord window (~35 m) so
  /// dense GPS micro-jitter doesn't false-trigger, and clusters adjacent vertices so
  /// one hairpin emits a single alert.
  private static func detectCurves(
    coordinates: [RouteLatLng],
    cumulativeDistancesM: [Double],
    chordM: Double = 35.0,
    sharpThresholdDeg: Double = 45.0,
    hairpinThresholdDeg: Double = 90.0,
    clusterSeparationM: Double = 70.0
  ) -> [CurveAlert] {
    guard coordinates.count >= 3 else { return [] }
    var rawCandidates: [(vertex: Int, alongM: Double, signedDeg: Double)] = []

    for i in 1..<(coordinates.count - 1) {
      let centerM = cumulativeDistancesM[i]
      var back = i - 1
      while back > 0 && (centerM - cumulativeDistancesM[back]) < chordM {
        back -= 1
      }
      var ahead = i + 1
      while ahead < coordinates.count - 1 && (cumulativeDistancesM[ahead] - centerM) < chordM {
        ahead += 1
      }
      guard back < i, ahead > i else { continue }
      guard (centerM - cumulativeDistancesM[back]) >= 1.0,
            (cumulativeDistancesM[ahead] - centerM) >= 1.0
      else { continue }
      let bIn = bearingDegrees(from: coordinates[back], to: coordinates[i])
      let bOut = bearingDegrees(from: coordinates[i], to: coordinates[ahead])
      let delta = signedAngleDeltaDegrees(from: bIn, to: bOut)
      if abs(delta) >= sharpThresholdDeg {
        rawCandidates.append((i, centerM, delta))
      }
    }

    guard !rawCandidates.isEmpty else { return [] }
    var clusters: [CurveAlert] = []
    var currentPeak = rawCandidates[0]
    var clusterId = 0

    for item in rawCandidates.dropFirst() {
      if item.alongM - currentPeak.alongM <= clusterSeparationM {
        if abs(item.signedDeg) > abs(currentPeak.signedDeg) {
          currentPeak = item
        }
      } else {
        let mag = abs(currentPeak.signedDeg)
        clusters.append(CurveAlert(
          id: clusterId,
          alongM: currentPeak.alongM,
          vertexIndex: currentPeak.vertex,
          totalTurnDeg: mag,
          direction: currentPeak.signedDeg < 0 ? "left" : "right",
          isHairpin: mag >= hairpinThresholdDeg
        ))
        clusterId += 1
        currentPeak = item
      }
    }

    let lastMag = abs(currentPeak.signedDeg)
    clusters.append(CurveAlert(
      id: clusterId,
      alongM: currentPeak.alongM,
      vertexIndex: currentPeak.vertex,
      totalTurnDeg: lastMag,
      direction: currentPeak.signedDeg < 0 ? "left" : "right",
      isHairpin: lastMag >= hairpinThresholdDeg
    ))
    return clusters
  }

  private static func fallbackCoordinatesFromSteps(_ route: RouteResult) -> [CLLocationCoordinate2D] {
    var coords: [CLLocationCoordinate2D] = []
    for leg in route.legs ?? [] {
      for step in leg.steps ?? [] {
        if let poly = step.polyline?.encodedPolyline, !poly.isEmpty {
          coords.append(contentsOf: PolylineDecoder.decode(poly))
        } else {
          if let s = step.startLocation?.latLng.coordinate { coords.append(s) }
          if let e = step.endLocation?.latLng.coordinate { coords.append(e) }
        }
      }
    }
    return coords
  }

  // MARK: - Math Utilities

  static func haversineMeters(_ a: RouteLatLng, _ b: RouteLatLng) -> Double {
    let lat1 = a.latitude * .pi / 180
    let lat2 = b.latitude * .pi / 180
    let dLat = (b.latitude - a.latitude) * .pi / 180
    let dLng = (b.longitude - a.longitude) * .pi / 180
    let sinLat = sin(dLat / 2)
    let sinLng = sin(dLng / 2)
    let h = sinLat * sinLat + cos(lat1) * cos(lat2) * sinLng * sinLng
    return 2 * earthRadiusM * asin(min(1, sqrt(h)))
  }

  static func bearingDegrees(from a: RouteLatLng, to b: RouteLatLng) -> Double {
    let lat1 = a.latitude * .pi / 180
    let lat2 = b.latitude * .pi / 180
    let dLng = (b.longitude - a.longitude) * .pi / 180
    let y = sin(dLng) * cos(lat2)
    let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLng)
    let raw = atan2(y, x) * 180 / .pi
    return raw < 0 ? raw + 360 : raw
  }

  static func signedAngleDeltaDegrees(from b1: Double, to b2: Double) -> Double {
    var delta = (b2 - b1).truncatingRemainder(dividingBy: 360)
    if delta > 180 { delta -= 360 }
    if delta <= -180 { delta += 360 }
    return delta
  }

  /// Offsets a coordinate laterally by `offsetMeters` perpendicular to `courseDeg` (positive = right).
  static func offsetCoordinate(
    _ coord: CLLocationCoordinate2D,
    courseDeg: Double,
    offsetMeters: Double
  ) -> CLLocationCoordinate2D {
    let perpRad = (courseDeg + 90.0) * .pi / 180.0
    let dNorth = cos(perpRad) * offsetMeters
    let dEast = sin(perpRad) * offsetMeters
    let dLat = (dNorth / earthRadiusM) * (180.0 / .pi)
    let latRad = coord.latitude * .pi / 180.0
    let dLng = (dEast / (earthRadiusM * max(0.01, cos(latRad)))) * (180.0 / .pi)
    return CLLocationCoordinate2D(latitude: coord.latitude + dLat, longitude: coord.longitude + dLng)
  }

  private static func projectPointOntoSegment(
    _ p: RouteLatLng,
    a: RouteLatLng,
    b: RouteLatLng
  ) -> (t: Double, distSq: Double) {
    let refLatRad = ((a.latitude + b.latitude) * 0.5) * .pi / 180.0
    let metersPerDegLat = earthRadiusM * (.pi / 180.0)
    let metersPerDegLng = metersPerDegLat * max(0.01, cos(refLatRad))

    let ax = 0.0, ay = 0.0
    let bx = wrapDeltaLongitude(b.longitude - a.longitude) * metersPerDegLng
    let by = (b.latitude - a.latitude) * metersPerDegLat
    let px = wrapDeltaLongitude(p.longitude - a.longitude) * metersPerDegLng
    let py = (p.latitude - a.latitude) * metersPerDegLat

    let abx = bx - ax
    let aby = by - ay
    let abLenSq = abx * abx + aby * aby
    if abLenSq < 1e-6 {
      return (0, px * px + py * py)
    }
    let t = max(0, min(1, ((px - ax) * abx + (py - ay) * aby) / abLenSq))
    let cx = ax + t * abx
    let cy = ay + t * aby
    let dx = px - cx
    let dy = py - cy
    return (t, dx * dx + dy * dy)
  }

  private static func wrapDeltaLongitude(_ delta: Double) -> Double {
    var d = delta.truncatingRemainder(dividingBy: 360.0)
    if d > 180.0 { d -= 360.0 }
    if d <= -180.0 { d += 360.0 }
    return d
  }

  private static func wrapLongitude(_ lng: Double) -> Double {
    var v = lng
    while v > 180.0 { v -= 360.0 }
    while v < -180.0 { v += 360.0 }
    return v
  }
}
