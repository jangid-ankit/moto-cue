import CoreLocation
import Foundation
import XCTest
@testable import MotoCue

final class NavigationTests: XCTestCase {
  // MARK: - Polyline Decoder

  func testPolylineDecoderReferenceAndRoundTrip() throws {
    // Official Google Encoded Polyline example
    let decoded = try PolylineDecoder.decodeStrict("_p~iF~ps|U_ulLnnqC_mqNvxq`@")
    XCTAssertEqual(decoded.count, 3)
    XCTAssertEqual(decoded[0].latitude, 38.5, accuracy: 1e-5)
    XCTAssertEqual(decoded[0].longitude, -120.2, accuracy: 1e-5)
    XCTAssertEqual(decoded[1].latitude, 40.7, accuracy: 1e-5)
    XCTAssertEqual(decoded[1].longitude, -120.95, accuracy: 1e-5)
    XCTAssertEqual(decoded[2].latitude, 43.252, accuracy: 1e-5)
    XCTAssertEqual(decoded[2].longitude, -126.453, accuracy: 1e-5)

    // Empty & truncated inputs do not crash
    XCTAssertTrue(PolylineDecoder.decode("").isEmpty)
    XCTAssertThrowsError(try PolylineDecoder.decodeStrict("_p~iF~ps|U_ul"))
    XCTAssertEqual(PolylineDecoder.decode("_p~iF~ps|U_ul").count, 1)

    // Round-trip Mumbai coordinates
    let mumbai = [
      CLLocationCoordinate2D(latitude: 19.0596, longitude: 72.8295),
      CLLocationCoordinate2D(latitude: 19.0176, longitude: 72.8562),
      CLLocationCoordinate2D(latitude: 18.9438, longitude: 72.8235),
    ]
    let encoded = PolylineDecoder.encode(mumbai)
    let roundTrip = try PolylineDecoder.decodeStrict(encoded)
    XCTAssertEqual(roundTrip.count, mumbai.count)
    for (a, b) in zip(mumbai, roundTrip) {
      XCTAssertEqual(a.latitude, b.latitude, accuracy: 1e-5)
      XCTAssertEqual(a.longitude, b.longitude, accuracy: 1e-5)
    }
  }

  // MARK: - Fixture Decoding & Request Guardrails

  func testFixtureDecodingAndProto3DefaultZeroIndices() throws {
    let url = try XCTUnwrap(
      Bundle(for: NavigationTests.self).url(forResource: "compute_routes_two_wheeler", withExtension: "json")
    )
    let data = try Data(contentsOf: url)
    let response = try JSONDecoder().decode(ComputeRoutesResponse.self, from: data)
    let routes = try XCTUnwrap(response.routes)
    XCTAssertEqual(routes.count, 2)

    let primary = routes[0]
    XCTAssertEqual(primary.distanceMeters, 12450)
    XCTAssertEqual(primary.durationSeconds, 1245.0, accuracy: 0.01)
    XCTAssertEqual(primary.staticDurationSeconds, 980.0, accuracy: 0.01)
    XCTAssertTrue(primary.isDefaultRoute)
    XCTAssertEqual(primary.polylineDetails?.flyoverInfo?.count, 2)
    // Omitted startIndex in proto3 JSON defaults to 0.
    XCTAssertEqual(primary.polylineDetails?.flyoverInfo?[0].polylinePointIndex?.startIndex, 0)
    XCTAssertEqual(primary.polylineDetails?.flyoverInfo?[0].polylinePointIndex?.endIndex, 1)
    XCTAssertEqual(primary.polylineDetails?.flyoverInfo?[0].flyoverPresence, .exists)
    XCTAssertEqual(primary.travelAdvisory?.speedReadingIntervals?[0].startPolylinePointIndex, 0)
    XCTAssertEqual(primary.travelAdvisory?.speedReadingIntervals?[0].endPolylinePointIndex, 1)
    XCTAssertEqual(primary.travelAdvisory?.speedReadingIntervals?[0].speed, .trafficJam)
    XCTAssertEqual(
      primary.legs?[0].steps?[0].navigationInstruction?.conciseSpokenInstruction,
      "Head north on Western Express Hwy"
    )
    XCTAssertTrue(routes[1].isAlternateRoute)
    XCTAssertEqual(GoogleDurationParser.parse("1245.5s"), 1245.5)
    XCTAssertNil(GoogleDurationParser.parse("bad"))
  }

  func testGoogleRoutesRequestGuardrailsAndHeaders() throws {
    let origin = RouteWaypoint.coordinate(CLLocationCoordinate2D(latitude: 19.0596, longitude: 72.8295))
    let dest = RouteWaypoint.coordinate(CLLocationCoordinate2D(latitude: 18.9438, longitude: 72.8235))
    let via = RouteWaypoint.coordinate(CLLocationCoordinate2D(latitude: 19.0176, longitude: 72.8562))

    // Guardrail: strip NARROW_ROAD_INFO_ON_POLYLINE and optimizeWaypointOrder when FLYOVER is present.
    let guarded = ComputeRoutesRequest.make(
      origin: origin,
      destination: dest,
      intermediates: [via],
      options: NavigationOptions(avoidTolls: true, avoidHighways: true, avoidTunnels: true, highQualityPolyline: true),
      extraComputations: [
        ComputeRoutesRequest.extraTrafficOnPolyline,
        ComputeRoutesRequest.extraFlyoverOnPolyline,
        ComputeRoutesRequest.extraNarrowRoadInfo,
      ],
      optimizeWaypointOrder: true
    )
    XCTAssertEqual(guarded.travelMode, "TWO_WHEELER")
    XCTAssertEqual(guarded.routingPreference, "TRAFFIC_AWARE_OPTIMAL")
    XCTAssertEqual(guarded.polylineQuality, "HIGH_QUALITY")
    XCTAssertEqual(guarded.languageCode, "en-IN")
    XCTAssertEqual(guarded.units, "METRIC")
    XCTAssertNil(guarded.computeAlternativeRoutes) // omitted with intermediates
    XCTAssertNil(guarded.optimizeWaypointOrder) // forbidden with FLYOVER_INFO_ON_POLYLINE
    XCTAssertFalse(guarded.extraComputations.contains("NARROW_ROAD_INFO_ON_POLYLINE"))
    XCTAssertEqual(guarded.routeModifiers?.avoidTolls, true)
    XCTAssertEqual(guarded.routeModifiers?.avoidHighways, true)

    let jsonData = try JSONEncoder().encode(guarded)
    let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: jsonData) as? [String: Any])
    let mods = try XCTUnwrap(jsonObj["routeModifiers"] as? [String: Any])
    XCTAssertNil(mods["avoidTunnels"]) // REST v2 has no avoidTunnels field

    let client = GoogleRoutesClient(apiKeyLoader: { "test-key" }, bundleIdentifier: "com.ankit.motocue") { request in
      XCTAssertEqual(request.httpMethod, "POST")
      XCTAssertEqual(request.url, GoogleRoutesClient.endpoint)
      XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-Api-Key"), "test-key")
      XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ios-Bundle-Identifier"), "com.ankit.motocue")
      let mask = request.value(forHTTPHeaderField: "X-Goog-FieldMask") ?? ""
      XCTAssertEqual(mask, GoogleRoutesClient.fieldMask)
      XCTAssertFalse(mask.contains(" "))
      XCTAssertFalse(mask.contains("*"))
      let body = try XCTUnwrap(Data("{\"routes\":[]}".utf8))
      let resp = HTTPURLResponse(url: GoogleRoutesClient.endpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!
      return (body, resp)
    }

    let simpleReq = ComputeRoutesRequest.make(origin: origin, destination: dest)
    XCTAssertEqual(simpleReq.computeAlternativeRoutes, true)
    XCTAssertEqual(simpleReq.polylineQuality, "OVERVIEW")
    let built = try client.buildURLRequest(for: simpleReq, apiKey: "test-key")
    XCTAssertEqual(built.value(forHTTPHeaderField: "X-Ios-Bundle-Identifier"), "com.ankit.motocue")
  }

  func testGoogleRoutesClientMapsHTTPErrorAndEmptyRoutes() async {
    let url = Bundle(for: NavigationTests.self).url(forResource: "compute_routes_two_wheeler", withExtension: "json")!
    let fixtureData = try! Data(contentsOf: url)

    let okClient = GoogleRoutesClient(apiKeyLoader: { "k" }) { _ in
      let resp = HTTPURLResponse(url: GoogleRoutesClient.endpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!
      return (fixtureData, resp)
    }
    do {
      let routes = try await okClient.computeRoutes(
        origin: .coordinate(CLLocationCoordinate2D(latitude: 19.0, longitude: 72.8)),
        destination: .coordinate(CLLocationCoordinate2D(latitude: 18.9, longitude: 72.8))
      )
      XCTAssertEqual(routes.count, 2)
    } catch {
      XCTFail("Expected fixture decode success, got \(error)")
    }

    let errClient = GoogleRoutesClient(apiKeyLoader: { "k" }) { _ in
      let errJson = Data("{\"error\":{\"code\":403,\"message\":\"API key restricted\"}}".utf8)
      let resp = HTTPURLResponse(url: GoogleRoutesClient.endpoint, statusCode: 403, httpVersion: nil, headerFields: nil)!
      return (errJson, resp)
    }
    do {
      _ = try await errClient.computeRoutes(
        origin: .address("A"),
        destination: .address("B")
      )
      XCTFail("Expected HTTP error")
    } catch let error as GoogleRoutesError {
      XCTAssertEqual(error, .httpError(statusCode: 403, message: "API key restricted"))
    } catch {
      XCTFail("Unexpected error \(error)")
    }
  }

  // MARK: - Geometry, Curves, Cues, Dead-Reckoning, Off-Route & ENT Prompt

  func testEngineTimeToManeuverFlyoverJamCurveAndDeduplication() {
    // Build a straight north path (~1 km) with a 95° right hairpin bend near the end.
    let p0 = CLLocationCoordinate2D(latitude: 19.0000, longitude: 72.8000)
    let p1 = CLLocationCoordinate2D(latitude: 19.0030, longitude: 72.8000) // ~333 m
    let p2 = CLLocationCoordinate2D(latitude: 19.0060, longitude: 72.8000) // ~666 m
    let p3 = CLLocationCoordinate2D(latitude: 19.0060, longitude: 72.8020) // ~210 m east (~90° turn)
    let p4 = CLLocationCoordinate2D(latitude: 19.0059, longitude: 72.8040)

    let route = RouteResult(
      distanceMeters: 1100,
      duration: "90s",
      staticDuration: "90s",
      description: "Test Loop",
      routeLabels: ["DEFAULT_ROUTE"],
      polyline: EncodedPolyline(encodedPolyline: PolylineDecoder.encode([p0, p1, p2, p3, p4])),
      polylineDetails: RoutePolylineDetails(flyoverInfo: [
        FlyoverInfo(flyoverPresence: .exists, polylinePointIndex: PolylinePointIndex(startIndex: 1, endIndex: 2)),
      ]),
      travelAdvisory: RouteTravelAdvisory(speedReadingIntervals: [
        SpeedReadingInterval(startPolylinePointIndex: 1, endPolylinePointIndex: 3, speed: .trafficJam),
      ]),
      legs: [
        RouteLeg(distanceMeters: 1100, duration: "90s", steps: [
          RouteStep(
            distanceMeters: 666, staticDuration: "55s",
            startLocation: RouteLocation(latLng: RouteLatLng(p0)),
            endLocation: RouteLocation(latLng: RouteLatLng(p2)),
            polyline: nil,
            navigationInstruction: NavigationInstruction(maneuver: "DEPART", instructions: "Head north")
          ),
          RouteStep(
            distanceMeters: 420, staticDuration: "35s",
            startLocation: RouteLocation(latLng: RouteLatLng(p2)),
            endLocation: RouteLocation(latLng: RouteLatLng(p4)),
            polyline: nil,
            navigationInstruction: NavigationInstruction(maneuver: "TURN_RIGHT", instructions: "Turn right onto Coastal Rd")
          ),
        ]),
      ]
    )

    var engine = NavigationEngine()
    let indexed = engine.loadRoute(route, highQualityPolyline: true)!
    XCTAssertFalse(indexed.curves.isEmpty)
    XCTAssertEqual(indexed.curves[0].direction, "right")

    var driver = SimulatedGPSDriver(route: indexed, speedKmh: 72.0) // 20 m/s
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    var spokenKinds: [NavigationCueKind] = []
    var emittedCues: [NavigationCue] = []

    for tick in 0..<60 {
      let fix = driver.step(dt: 1.0, timestamp: t0.addingTimeInterval(Double(tick)))
      if let res = engine.processFix(NavigationLocationInput(
        coordinate: fix.coordinate,
        speedMps: fix.speedMps,
        horizontalAccuracyM: fix.horizontalAccuracyM,
        timestamp: fix.timestamp,
        isSimulated: true
      )) {
        for action in res.actions {
          if case .speak(let cue) = action {
            spokenKinds.append(cue.kind)
            emittedCues.append(cue)
          }
        }
      }
      if driver.isFinished { break }
    }

    XCTAssertTrue(spokenKinds.contains(.turnWarning))
    XCTAssertTrue(spokenKinds.contains(.turnNow))
    XCTAssertTrue(spokenKinds.contains(.flyover))
    XCTAssertTrue(spokenKinds.contains(.trafficJam))
    XCTAssertTrue(spokenKinds.contains(.curve) || spokenKinds.contains(.hairpin))
    XCTAssertTrue(spokenKinds.contains(.arrived))
    // Emitted maneuver/hazard cues carry target geometry for stale-cue suppression.
    let turnCue = emittedCues.first { $0.kind == .turnNow }
    XCTAssertNotNil(turnCue?.targetStepIndex)
    XCTAssertNotNil(turnCue?.targetAlongM)
    XCTAssertNotNil(emittedCues.first { $0.kind == .flyover }?.targetAlongM)
    XCTAssertNotNil(emittedCues.first { $0.kind == .curve || $0.kind == .hairpin }?.targetAlongM)
    // Deduplication check: each tier fires at most once for this step
    XCTAssertEqual(spokenKinds.filter { $0 == .turnNow }.count, 1)
    XCTAssertEqual(spokenKinds.filter { $0 == .flyover }.count, 1)
    XCTAssertEqual(spokenKinds.filter { $0 == .arrived }.count, 1)
  }

  func testOffRouteDebounceRerouteCooldownDeadReckoningAndAlternateExpiry() {
    let p0 = CLLocationCoordinate2D(latitude: 19.0000, longitude: 72.8000)
    let p1 = CLLocationCoordinate2D(latitude: 19.0100, longitude: 72.8000)
    let route = RouteResult(
      distanceMeters: 1112, duration: "600s", staticDuration: "600s",
      description: "Main", routeLabels: ["DEFAULT_ROUTE"],
      polyline: EncodedPolyline(encodedPolyline: PolylineDecoder.encode([p0, p1])),
      polylineDetails: nil, travelAdvisory: nil, legs: nil
    )

    var engine = NavigationEngine()
    let indexed = engine.loadRoute(route, now: Date(timeIntervalSince1970: 1000))!
    let t0 = Date(timeIntervalSince1970: 1000)

    // Initial on-route fix
    _ = engine.processFix(NavigationLocationInput(
      coordinate: p0, speedMps: 10, horizontalAccuracyM: 5, timestamp: t0, isSimulated: false))

    // Dead-reckoning advances position smoothly without triggering off-route.
    let dr = engine.advanceDeadReckoning(
      now: t0.addingTimeInterval(4.0),
      ecuSpeedKmh: 54.0,
      ecuTimestamp: t0.addingTimeInterval(3.5)
    )
    XCTAssertEqual(dr?.isDeadReckoning, true)
    XCTAssertEqual(dr?.speedSource, .ecu)
    XCTAssertEqual(dr?.isOffRoute, false)
    XCTAssertGreaterThan(dr?.progressFraction ?? 0, 0)

    // Inject +80 m off-route fixes: must wait >= 8 s before requesting reroute.
    let offCoord = IndexedRoute.offsetCoordinate(
      indexed.interpolate(atAlongM: 200).coordinate,
      courseDeg: 0,
      offsetMeters: 80
    )
    let r1 = engine.processFix(NavigationLocationInput(
      coordinate: offCoord, speedMps: 10, horizontalAccuracyM: 5, timestamp: t0.addingTimeInterval(10), isSimulated: false))
    XCTAssertEqual(r1?.isOffRoute, true)
    XCTAssertFalse(r1?.actions.contains(where: { if case .requestReroute = $0 { return true }; return false }) ?? true)

    let rEarly = engine.processFix(NavigationLocationInput(
      coordinate: offCoord, speedMps: 10, horizontalAccuracyM: 5, timestamp: t0.addingTimeInterval(16), isSimulated: false))
    XCTAssertFalse(rEarly?.actions.contains(where: { if case .requestReroute = $0 { return true }; return false }) ?? true)

    let r2 = engine.processFix(NavigationLocationInput(
      coordinate: offCoord, speedMps: 10, horizontalAccuracyM: 5, timestamp: t0.addingTimeInterval(19), isSimulated: false))
    XCTAssertTrue(r2?.actions.contains(where: { if case .requestReroute = $0 { return true }; return false }) == true)
    XCTAssertEqual(engine.consecutiveAutoReroutes, 1)

    // Immediate repeated off-route inside 30 s cooldown must NOT fire another reroute.
    let r3 = engine.processFix(NavigationLocationInput(
      coordinate: offCoord, speedMps: 10, horizontalAccuracyM: 5, timestamp: t0.addingTimeInterval(25), isSimulated: false))
    XCTAssertFalse(r3?.actions.contains(where: { if case .requestReroute = $0 { return true }; return false }) ?? true)

    // A single fix inside hysteresis must NOT immediately clear consecutiveAutoReroutes.
    _ = engine.processFix(NavigationLocationInput(
      coordinate: indexed.interpolate(atAlongM: 200).coordinate, speedMps: 10, horizontalAccuracyM: 5, timestamp: t0.addingTimeInterval(26), isSimulated: false))
    XCTAssertEqual(engine.consecutiveAutoReroutes, 1)
    _ = engine.processFix(NavigationLocationInput(
      coordinate: indexed.interpolate(atAlongM: 260).coordinate, speedMps: 10, horizontalAccuracyM: 5, timestamp: t0.addingTimeInterval(42), isSimulated: false))
    XCTAssertEqual(engine.consecutiveAutoReroutes, 0)

    // Alternate route 10 s ENT prompt window & expiry
    let faster = RouteResult(
      distanceMeters: 1100, duration: "240s", staticDuration: "240s",
      description: "Faster", routeLabels: ["DEFAULT_ROUTE_ALTERNATE"],
      polyline: EncodedPolyline(encodedPolyline: PolylineDecoder.encode([p0, p1])),
      polylineDetails: nil, travelAdvisory: nil, legs: nil
    )
    let offered = engine.considerAlternateRoute(faster, now: t0.addingTimeInterval(30))
    XCTAssertNotNil(offered)
    XCTAssertNil(engine.consumePendingAlternate(now: t0.addingTimeInterval(45))) // expired after 10s
  }

  // MARK: - Deterministic Router & Compact Snapshot Budget

  func testNavigationIntentsAndCompactSnapshotPrompt() {
    let navSnap = NavigationSnapshot(
      active: true,
      etaMin: 34,
      remKm: 28.4,
      nextStep: "Left onto Rani Cross Rd",
      nextDistM: 420,
      jamAheadKm: 1.2,
      onFlyover: true,
      altSaveMin: 6
    )
    let json = navSnap.toCompactJSON()
    XCTAssertLessThan(json.count, 220) // ~40–60 tokens budget
    XCTAssertTrue(json.contains("\"etaMin\":34"))

    // Fast-path answers work even with zero OBD2 connection
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "What's my ETA?", navSnapshot: navSnap)?.answer.intent,
      "nav_eta"
    )
    XCTAssertTrue(
      DeterministicIntentRouter.tryNavigationIntent(query: "next turn", navSnapshot: navSnap)?.answer.text.contains("flyover") == true
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "distance left", navSnapshot: navSnap)?.answer.text,
      "28.4 kilometers remaining."
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "mute nav", navSnapshot: navSnap)?.command,
      .mute
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "unmute nav", navSnapshot: .inactive)?.command,
      .unmute
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "avoid tolls", navSnapshot: navSnap)?.command,
      .setAvoidTolls(true)
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "avoid highways", navSnapshot: navSnap)?.command,
      .setAvoidHighways(true)
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "reroute", navSnapshot: navSnap)?.command,
      .reroute
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "repeat", navSnapshot: navSnap, lastSpokenCue: "Turn left in 100 meters.")?.answer.text,
      "Turn left in 100 meters."
    )

    // Open-ended / reasoning queries MUST fall through to LFM3
    XCTAssertNil(DeterministicIntentRouter.tryNavigationIntent(query: "Can I make it on current fuel?", navSnapshot: navSnap))
    XCTAssertNil(DeterministicIntentRouter.tryNavigationIntent(query: "How bad is traffic ahead?", navSnapshot: navSnap))

    // Ephemeral turn context includes both bike telemetry and compact NAVIGATION_JSON
    let offlineBike = LiveContextSnapshot(
      connected: false, riding: false, fuelModel: .ols, latest: nil,
      remainingFuelL: 6.0, tankCapacityL: 15.0, estRangeKm: 120,
      rideDistanceKm: 0, rideFuelUsedL: 0, rideDurationSec: 0,
      rideAvgKmpl: nil, rideAvgRpm: nil, milOn: nil, dtcCount: nil, milDistanceKm: nil, sweepHz: 0
    )
    let ctx = BikePromptFormatter.buildEphemeralTurnContext(
      query: "Can I make it on current fuel?",
      snap: offlineBike,
      ringBuffer: TelemetryRingBuffer(),
      recentRides: [],
      navSnapshot: navSnap
    )
    XCTAssertNotNil(ctx)
    XCTAssertTrue(ctx!.contains("NAVIGATION_JSON:"))
    XCTAssertTrue(ctx!.contains("\"remKm\":28.4"))
    // Pure nav query must NOT attach verbose LIVE BIKE STATUS when OBD2 isn't asked about
    let connectedBike = LiveContextSnapshot(
      connected: true, riding: false, fuelModel: .ols, latest: nil,
      remainingFuelL: 12.0, tankCapacityL: 15.0, estRangeKm: 280,
      rideDistanceKm: 0, rideFuelUsedL: 0, rideDurationSec: 0,
      rideAvgKmpl: nil, rideAvgRpm: nil, milOn: false, dtcCount: 0, milDistanceKm: 0, sweepHz: 5.0
    )
    let pureNavCtx = BikePromptFormatter.buildEphemeralTurnContext(
      query: "Okay, am I supposed to stay on this flyover?",
      snap: connectedBike,
      ringBuffer: TelemetryRingBuffer(),
      recentRides: [],
      navSnapshot: navSnap
    )
    XCTAssertNotNil(pureNavCtx)
    XCTAssertTrue(pureNavCtx!.contains("NAVIGATION_JSON:"))
    XCTAssertFalse(pureNavCtx!.contains("LIVE BIKE STATUS:"))
  }

  @MainActor
  func testLogDrivenPatchesETARepairTimeFastPathAndDestField() {
    let navSnap = NavigationSnapshot(
      active: true,
      dest: "Marine Drive",
      etaMin: 46,
      remKm: 16.6,
      nextStep: "Join Senapati Bapat Marg",
      nextDistM: 250,
      jamAheadKm: 0,
      onFlyover: true,
      altSaveMin: 0
    )
    XCTAssertTrue(navSnap.toCompactJSON().contains("\"dest\":\"Marine Drive\""))

    // STT "E. T. A" and "etf" repair + filler tolerance
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "What is my E. T. A?", navSnapshot: navSnap)?.answer.intent,
      "nav_eta"
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "Okay what is my etf when will i reach the destination", navSnapshot: navSnap)?.answer.intent,
      "nav_eta"
    )

    // Current time Fast-Path
    let timeAns = DeterministicIntentRouter.tryUtilityAnswer(query: "Okay, what is the time right now?")
    XCTAssertEqual(timeAns?.intent, "current_time")
    XCTAssertTrue(timeAns?.text.hasPrefix("It's ") == true)

    // Dynamic nav keyterms remain separate from default 16 bike keyterms
    XCTAssertFalse(STTKeyterms.bikePreset.contains("ETA"))
    XCTAssertTrue(STTKeyterms.navigation.contains("ETA"))
    XCTAssertTrue(STTKeyterms.navigation.contains("flyover"))
  }

  // MARK: - Phase 2: Google Places Search Along Route & Classification

  func testPlacesSearchAlongRouteParsingDetourClassificationAndPOIIntents() async throws {
    let p0 = CLLocationCoordinate2D(latitude: 19.0000, longitude: 72.8000)
    let p1 = CLLocationCoordinate2D(latitude: 19.0100, longitude: 72.8000) // ~1.11 km north
    let route = RouteResult(
      distanceMeters: 1112,
      duration: "300s",
      staticDuration: "300s",
      description: "Main",
      routeLabels: ["DEFAULT_ROUTE"],
      polyline: EncodedPolyline(encodedPolyline: PolylineDecoder.encode([p0, p1])),
      polylineDetails: nil,
      travelAdvisory: nil,
      legs: nil
    )
    let indexed = try XCTUnwrap(IndexedRoute(route: route))
    let fixtureURL = try XCTUnwrap(
      Bundle(for: NavigationTests.self).url(forResource: "places_along_route", withExtension: "json")
    )
    let fixtureData = try Data(contentsOf: fixtureURL)

    let client = GooglePlacesClient(
      apiKeyLoader: { "test-key" },
      bundleIdentifier: "com.ankit.motocue"
    ) { request in
      XCTAssertEqual(request.url, GooglePlacesClient.endpoint)
      XCTAssertEqual(request.httpMethod, "POST")
      XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-Api-Key"), "test-key")
      XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ios-Bundle-Identifier"), "com.ankit.motocue")
      let mask = request.value(forHTTPHeaderField: "X-Goog-FieldMask") ?? ""
      XCTAssertEqual(mask, GooglePlacesClient.enterpriseFieldMask)
      XCTAssertFalse(mask.contains(" "))
      XCTAssertFalse(mask.contains("*"))
      let bodyData = try XCTUnwrap(request.httpBody)
      let bodyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
      let routingParams = try XCTUnwrap(bodyJSON["routingParameters"] as? [String: Any])
      XCTAssertEqual(routingParams["travelMode"] as? String, "DRIVE")
      let resp = HTTPURLResponse(url: GooglePlacesClient.endpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!
      return (fixtureData, resp)
    }

    let pois = try await client.searchAlongRoute(
      category: .fuel,
      indexedRoute: indexed,
      origin: RouteLatLng(p0),
      baselineRemainingDistanceM: 1112,
      baselineRemainingDurationSec: 300,
      includeRatingAndOpenStatus: true
    )
    XCTAssertEqual(pois.count, 3)

    // Rider at ~400 m north: HP (~111 m) is PASSED, BPCL (~667 m) is OPEN AHEAD, Shell (~890 m) is CLOSED AHEAD
    let set = RoutePOIClassifier.classify(pois, category: .fuel, currentAlongM: 400)
    XCTAssertEqual(set.aheadOpen.map(\.poi.name), ["BPCL Highway Fuel"])
    XCTAssertEqual(set.aheadClosed.map(\.poi.name), ["Shell Express"])
    XCTAssertEqual(set.passed.map(\.poi.name), ["HP Petrol Yelahanka"])
    // Detour computed from two-leg routingSummaries: (650+700) - 1112 = 238 m
    XCTAssertEqual(set.aheadOpen[0].poi.detourDistanceM ?? 0, 238, accuracy: 1.0)

    let spoken = RoutePOIClassifier.formatSpokenAnswer(set)
    XCTAssertTrue(spoken.contains("BPCL Highway Fuel"))
    XCTAssertTrue(spoken.contains("open"))

    // Brand filter for already-passed HP reports honestly
    let hpSet = RoutePOIClassifier.classify(pois, category: .fuel, currentAlongM: 400, brandFilter: "hp")
    let hpSpoken = RoutePOIClassifier.formatSpokenAnswer(hpSet, brandFilter: "hp")
    XCTAssertTrue(hpSpoken.contains("No hp fuel station ahead"))
    XCTAssertTrue(hpSpoken.contains("HP Petrol Yelahanka"))

    // Prompt formatter includes all 3 groups cleanly
    let promptBlock = try XCTUnwrap(RoutePOIClassifier.formatForPrompt(set))
    XCTAssertTrue(promptBlock.contains("POIS_AHEAD"))
    XCTAssertTrue(promptBlock.contains("POIS_CLOSED"))
    XCTAssertTrue(promptBlock.contains("POIS_PASSED"))

    // POI intent parser distinguishes lookup vs analytical queries
    let lookup = try XCTUnwrap(DeterministicIntentRouter.parsePOISearchIntent("Okay can you tell me if there is any fuel station on my way"))
    XCTAssertEqual(lookup.category, .fuel)
    XCTAssertFalse(lookup.isAnalytical)

    let brandLookup = try XCTUnwrap(DeterministicIntentRouter.parsePOISearchIntent("Nearest HP petrol pump"))
    XCTAssertEqual(brandLookup.brandFilter, "hp")

    let analytical = try XCTUnwrap(DeterministicIntentRouter.parsePOISearchIntent("Which cafe should I stop at on my route?"))
    XCTAssertEqual(analytical.category, .cafe)
    XCTAssertTrue(analytical.isAnalytical)

    // Phase 2 live 39-turn run regressions: restroom POI + distance-vs-ETA + next-turn routing
    let restroom = try XCTUnwrap(DeterministicIntentRouter.parsePOISearchIntent("Can you tell me if there is any bathroom on my way?"))
    XCTAssertEqual(restroom.category, .restroom)
    XCTAssertFalse(restroom.isAnalytical)

    let navSnap = NavigationSnapshot(
      active: true, dest: "Lonavala", etaMin: 202, remKm: 117.3,
      nextStep: "Turn left onto Rd Number 2", nextDistM: 180,
      jamAheadKm: 0, onFlyover: false, altSaveMin: 0
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "How many kilometers remaining to reach the destination", navSnapshot: navSnap)?.answer.intent,
      "nav_distance_left"
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "Kilometers, how many kilometers am I away from the destination?", navSnapshot: navSnap)?.answer.intent,
      "nav_distance_left"
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "Uh what am i supposed to do next left or right", navSnapshot: navSnap)?.answer.intent,
      "nav_next_turn"
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "Okay can you tell me uh what to take next am i on the right track", navSnapshot: navSnap)?.answer.intent,
      "nav_next_turn"
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "Am I supposed to take a left or a right next?", navSnapshot: navSnap)?.answer.intent,
      "nav_next_turn"
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "Okay, and what is my expected time of arrival?", navSnapshot: navSnap)?.answer.intent,
      "nav_eta"
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "What's my estimated time of arrival?", navSnapshot: navSnap)?.answer.intent,
      "nav_eta"
    )
  }

  func testDeferredCueExpiryAndSpeechArbitrationPolicy() {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    var slot = DeferredNavigationCueSlot()

    // Time-critical maneuver cues are dropped instead of deferred stale.
    let turnNow = NavigationCue(kind: .turnNow, text: "Turn left now.", timestamp: t0, isTimeCritical: true)
    slot.enqueueIfEligible(turnNow, now: t0)
    XCTAssertNil(slot.cue)

    // Non-critical cues queue with 20 s TTL and return when valid.
    let alt = NavigationCue(kind: .alternateAvailable, text: "Faster route available.", timestamp: t0, isTimeCritical: false)
    slot.enqueueIfEligible(alt, now: t0, ttlSec: 20.0)
    XCTAssertEqual(slot.dequeueIfValid(now: t0.addingTimeInterval(10.0))?.kind, .alternateAvailable)
    XCTAssertNil(slot.cue) // cleared on dequeue

    // Expired deferred cue is pruned / dropped without playing.
    let rerouted = NavigationCue(kind: .rerouted, text: "Rerouted.", timestamp: t0, isTimeCritical: false)
    slot.enqueueIfEligible(rerouted, now: t0, ttlSec: 20.0)
    XCTAssertNil(slot.dequeueIfValid(now: t0.addingTimeInterval(20.0)))

    // Explicit clear (stop Ride Voice / mute / stop nav) drops queued cue immediately.
    slot.enqueueIfEligible(rerouted, now: t0, ttlSec: 20.0)
    slot.clear()
    XCTAssertNil(slot.dequeueIfValid(now: t0.addingTimeInterval(1.0)))

    // Speech policy: Voice Off / ENT Ready / Always-On Idle allow nav audio when unmuted.
    XCTAssertTrue(NavigationSpeechPolicy.canSpeakProactiveCue(
      isNavMuted: false, isUserSpeaking: false, isLLMGenerating: false,
      isTTSSpeaking: false, isTTSSweeping: false, ridePhase: .off, hasActiveNavCue: false))
    XCTAssertTrue(NavigationSpeechPolicy.canSpeakProactiveCue(
      isNavMuted: false, isUserSpeaking: false, isLLMGenerating: false,
      isTTSSpeaking: false, isTTSSweeping: false, ridePhase: .entReady, hasActiveNavCue: false))
    XCTAssertTrue(NavigationSpeechPolicy.canSpeakProactiveCue(
      isNavMuted: false, isUserSpeaking: false, isLLMGenerating: false,
      isTTSSpeaking: false, isTTSSweeping: false, ridePhase: .listeningGated, hasActiveNavCue: false))

    // Blocked when muted, sweeping, user speaking, LLM generating, TTS speaking, interactive voice, or cue active.
    XCTAssertFalse(NavigationSpeechPolicy.canSpeakProactiveCue(
      isNavMuted: true, isUserSpeaking: false, isLLMGenerating: false,
      isTTSSpeaking: false, isTTSSweeping: false, ridePhase: .off, hasActiveNavCue: false))
    XCTAssertFalse(NavigationSpeechPolicy.canSpeakProactiveCue(
      isNavMuted: false, isUserSpeaking: false, isLLMGenerating: false,
      isTTSSpeaking: false, isTTSSweeping: true, ridePhase: .off, hasActiveNavCue: false))
    XCTAssertFalse(NavigationSpeechPolicy.canSpeakProactiveCue(
      isNavMuted: false, isUserSpeaking: false, isLLMGenerating: false,
      isTTSSpeaking: false, isTTSSweeping: false, ridePhase: .listeningFollowUp, hasActiveNavCue: false))
    XCTAssertFalse(NavigationSpeechPolicy.canSpeakProactiveCue(
      isNavMuted: false, isUserSpeaking: false, isLLMGenerating: false,
      isTTSSpeaking: false, isTTSSweeping: false, ridePhase: .entReady, hasActiveNavCue: true))
  }

  func testImminentCueInterruptionAndStaleSuppression() {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let routeA = UUID()
    let routeB = UUID()

    let turnNow = NavigationCue(
      kind: .turnNow,
      text: "Turn left now.",
      timestamp: t0,
      isTimeCritical: true,
      targetStepIndex: 2,
      targetAlongM: 500.0,
      routeID: routeA
    )
    let turnWarning = NavigationCue(
      kind: .turnWarning,
      text: "Turn left in 150 meters.",
      timestamp: t0,
      isTimeCritical: true,
      targetStepIndex: 2,
      targetAlongM: 500.0,
      routeID: routeA
    )
    let turnPreview = NavigationCue(
      kind: .turnPreview,
      text: "In 700 meters, turn left.",
      timestamp: t0,
      isTimeCritical: true,
      targetStepIndex: 2,
      targetAlongM: 1200.0,
      routeID: routeA
    )
    let hairpin = NavigationCue(
      kind: .hairpin,
      text: "Hairpin right in 100 meters.",
      timestamp: t0,
      isTimeCritical: true,
      targetAlongM: 600.0,
      routeID: routeA
    )
    let flyover = NavigationCue(
      kind: .flyover,
      text: "Flyover in 250 meters.",
      timestamp: t0,
      isTimeCritical: true,
      targetAlongM: 750.0,
      routeID: routeA
    )
    let jam = NavigationCue(
      kind: .trafficJam,
      text: "Traffic jam in 400 meters.",
      timestamp: t0,
      isTimeCritical: false,
      targetAlongM: 900.0,
      routeID: routeA
    )
    let ack = NavigationCue(kind: .commandAck, text: "Navigation muted.", timestamp: t0, isTimeCritical: false)

    // Freshness checks: age, route mismatch, nav stopped, step passed, overshoot tolerance.
    XCTAssertTrue(NavigationCueFreshness.isFresh(
      turnNow, isNavigating: true, activeRouteID: routeA, currentStepIndex: 1, currentAlongM: 480, now: t0.addingTimeInterval(2.0)))
    XCTAssertFalse(NavigationCueFreshness.isFresh(
      turnNow, isNavigating: true, activeRouteID: routeA, currentStepIndex: 1, currentAlongM: 480, now: t0.addingTimeInterval(4.0)))
    XCTAssertFalse(NavigationCueFreshness.isFresh(
      turnNow, isNavigating: true, activeRouteID: routeB, currentStepIndex: 1, currentAlongM: 480, now: t0.addingTimeInterval(0.5)))
    XCTAssertFalse(NavigationCueFreshness.isFresh(
      turnNow, isNavigating: false, activeRouteID: routeA, currentStepIndex: 1, currentAlongM: 480, now: t0.addingTimeInterval(0.5)))
    XCTAssertFalse(NavigationCueFreshness.isFresh(
      turnNow, isNavigating: true, activeRouteID: routeA, currentStepIndex: 2, currentAlongM: 495, now: t0.addingTimeInterval(0.5)))
    XCTAssertTrue(NavigationCueFreshness.isFresh(
      turnNow, isNavigating: true, activeRouteID: routeA, currentStepIndex: 1, currentAlongM: 514, now: t0.addingTimeInterval(0.5)))
    XCTAssertFalse(NavigationCueFreshness.isFresh(
      turnNow, isNavigating: true, activeRouteID: routeA, currentStepIndex: 1, currentAlongM: 516, now: t0.addingTimeInterval(0.5)))
    XCTAssertFalse(NavigationCueFreshness.isFresh(
      hairpin, isNavigating: true, activeRouteID: routeA, currentStepIndex: 1, currentAlongM: 611, now: t0.addingTimeInterval(1.0)))
    XCTAssertFalse(NavigationCueFreshness.isFresh(
      turnWarning, isNavigating: true, activeRouteID: routeA, currentStepIndex: 1, currentAlongM: 400, now: t0.addingTimeInterval(8.0)))
    XCTAssertFalse(NavigationCueFreshness.isFresh(
      flyover, isNavigating: true, activeRouteID: routeA, currentStepIndex: 1, currentAlongM: 500, now: t0.addingTimeInterval(10.0)))
    XCTAssertTrue(NavigationCueFreshness.isFresh(
      ack, isNavigating: false, activeRouteID: nil, currentStepIndex: 0, currentAlongM: 0, now: t0.addingTimeInterval(1.0)))

    // Imminent cues interrupt assistant responses (LLM generating, TTS speaking, thinking, speaking).
    for cue in [turnNow, turnWarning, hairpin, flyover] {
      XCTAssertEqual(
        NavigationSpeechPolicy.decision(
          for: cue, isFresh: true, isNavMuted: false, isTTSReady: true,
          isUserSpeaking: false, isLLMGenerating: true, isTTSSpeaking: false,
          isTTSSweeping: false, ridePhase: .thinking, activeNavCuePriority: nil),
        .interruptAssistantAndSpeak
      )
      XCTAssertEqual(
        NavigationSpeechPolicy.decision(
          for: cue, isFresh: true, isNavMuted: false, isTTSReady: true,
          isUserSpeaking: false, isLLMGenerating: false, isTTSSpeaking: true,
          isTTSSweeping: false, ridePhase: .speaking, activeNavCuePriority: nil),
        .interruptAssistantAndSpeak
      )
    }

    // Distant preview drops during assistant response; non-critical defers.
    XCTAssertEqual(
      NavigationSpeechPolicy.decision(
        for: turnPreview, isFresh: true, isNavMuted: false, isTTSReady: true,
        isUserSpeaking: false, isLLMGenerating: true, isTTSSpeaking: true,
        isTTSSweeping: false, ridePhase: .speaking, activeNavCuePriority: nil),
      .drop
    )
    XCTAssertEqual(
      NavigationSpeechPolicy.decision(
        for: jam, isFresh: true, isNavMuted: false, isTTSReady: true,
        isUserSpeaking: false, isLLMGenerating: true, isTTSSpeaking: true,
        isTTSSweeping: false, ridePhase: .speaking, activeNavCuePriority: nil),
      .deferNonCritical
    )

    // Rider speaking / listening holds the floor (never interrupted).
    for phase in [RideVoicePhase.activatingAudio, .listeningTurn, .listeningFollowUp] {
      XCTAssertEqual(
        NavigationSpeechPolicy.decision(
          for: turnNow, isFresh: true, isNavMuted: false, isTTSReady: true,
          isUserSpeaking: false, isLLMGenerating: false, isTTSSpeaking: false,
          isTTSSweeping: false, ridePhase: phase, activeNavCuePriority: nil),
        .drop
      )
      XCTAssertEqual(
        NavigationSpeechPolicy.decision(
          for: jam, isFresh: true, isNavMuted: false, isTTSReady: true,
          isUserSpeaking: false, isLLMGenerating: false, isTTSSpeaking: false,
          isTTSSweeping: false, ridePhase: phase, activeNavCuePriority: nil),
        .deferNonCritical
      )
    }
    XCTAssertEqual(
      NavigationSpeechPolicy.decision(
        for: turnNow, isFresh: true, isNavMuted: false, isTTSReady: true,
        isUserSpeaking: true, isLLMGenerating: false, isTTSSpeaking: false,
        isTTSSweeping: false, ridePhase: .listeningGated, activeNavCuePriority: nil),
      .drop
    )

    // Higher-priority imminent cue preempts lower-priority active nav cue only.
    XCTAssertEqual(
      NavigationSpeechPolicy.decision(
        for: turnNow, isFresh: true, isNavMuted: false, isTTSReady: true,
        isUserSpeaking: false, isLLMGenerating: false, isTTSSpeaking: true,
        isTTSSweeping: false, ridePhase: .off, activeNavCuePriority: jam.kind.speechPriority),
      .preemptActiveNavCue
    )
    XCTAssertEqual(
      NavigationSpeechPolicy.decision(
        for: turnNow, isFresh: true, isNavMuted: false, isTTSReady: true,
        isUserSpeaking: false, isLLMGenerating: false, isTTSSpeaking: true,
        isTTSSweeping: false, ridePhase: .off, activeNavCuePriority: turnWarning.kind.speechPriority),
      .preemptActiveNavCue
    )
    XCTAssertEqual(
      NavigationSpeechPolicy.decision(
        for: turnWarning, isFresh: true, isNavMuted: false, isTTSReady: true,
        isUserSpeaking: false, isLLMGenerating: false, isTTSSpeaking: true,
        isTTSSweeping: false, ridePhase: .off, activeNavCuePriority: hairpin.kind.speechPriority),
      .drop
    )

    // Stale cues always suppress; mute/unready TTS/sweep never interrupt.
    XCTAssertEqual(
      NavigationSpeechPolicy.decision(
        for: turnNow, isFresh: false, isNavMuted: false, isTTSReady: true,
        isUserSpeaking: false, isLLMGenerating: true, isTTSSpeaking: true,
        isTTSSweeping: false, ridePhase: .speaking, activeNavCuePriority: nil),
      .dropStale
    )
    XCTAssertEqual(
      NavigationSpeechPolicy.decision(
        for: turnNow, isFresh: true, isNavMuted: true, isTTSReady: true,
        isUserSpeaking: false, isLLMGenerating: true, isTTSSpeaking: true,
        isTTSSweeping: false, ridePhase: .speaking, activeNavCuePriority: nil),
      .drop
    )
    XCTAssertEqual(
      NavigationSpeechPolicy.decision(
        for: turnNow, isFresh: true, isNavMuted: false, isTTSReady: false,
        isUserSpeaking: false, isLLMGenerating: true, isTTSSpeaking: true,
        isTTSSweeping: false, ridePhase: .speaking, activeNavCuePriority: nil),
      .drop
    )
    XCTAssertEqual(
      NavigationSpeechPolicy.decision(
        for: turnNow, isFresh: true, isNavMuted: false, isTTSReady: true,
        isUserSpeaking: false, isLLMGenerating: true, isTTSSpeaking: true,
        isTTSSweeping: true, ridePhase: .speaking, activeNavCuePriority: nil),
      .drop
    )
    XCTAssertEqual(
      NavigationSpeechPolicy.decision(
        for: ack, isFresh: true, isNavMuted: true, isTTSReady: true,
        isUserSpeaking: false, isLLMGenerating: false, isTTSSpeaking: false,
        isTTSSweeping: false, ridePhase: .off, activeNavCuePriority: nil),
      .speakNow
    )
  }

  func testAuditRegressionsBrandMatchingJamMergeAndSpeechRounding() {
    // Word-boundary brand matching prevents "hp"/"bp" false positives and supports "IOC".
    let pois = [
      RoutePOI(id: "1", name: "Pushpak Petroleum", category: .fuel, primaryType: "gas_station",
               coordinate: RouteLatLng(latitude: 19.0, longitude: 72.8), alongRouteM: 1000,
               offRouteMeters: 10, isOpenNow: true, businessStatus: "OPERATIONAL",
               rating: 4.0, detourDistanceM: 20, detourDurationSec: 10),
      RoutePOI(id: "2", name: "HP Auto Care Fuel", category: .fuel, primaryType: "gas_station",
               coordinate: RouteLatLng(latitude: 19.01, longitude: 72.8), alongRouteM: 2000,
               offRouteMeters: 10, isOpenNow: true, businessStatus: "OPERATIONAL",
               rating: 4.2, detourDistanceM: 20, detourDurationSec: 10),
      RoutePOI(id: "3", name: "IOC Fuel Station", category: .fuel, primaryType: "gas_station",
               coordinate: RouteLatLng(latitude: 19.02, longitude: 72.8), alongRouteM: 3000,
               offRouteMeters: 10, isOpenNow: true, businessStatus: "OPERATIONAL",
               rating: 4.1, detourDistanceM: 20, detourDurationSec: 10),
      RoutePOI(id: "4", name: "Subpath Services", category: .fuel, primaryType: "gas_station",
               coordinate: RouteLatLng(latitude: 19.03, longitude: 72.8), alongRouteM: 4000,
               offRouteMeters: 10, isOpenNow: true, businessStatus: "OPERATIONAL",
               rating: 3.9, detourDistanceM: 20, detourDurationSec: 10),
    ]
    let hpSet = RoutePOIClassifier.classify(pois, category: .fuel, currentAlongM: 0, brandFilter: "hp")
    XCTAssertEqual(hpSet.aheadOpen.map(\.poi.name), ["HP Auto Care Fuel"])
    let iocSet = RoutePOIClassifier.classify(pois, category: .fuel, currentAlongM: 0, brandFilter: "ioc")
    XCTAssertEqual(iocSet.aheadOpen.map(\.poi.name), ["IOC Fuel Station"])
    let bpSet = RoutePOIClassifier.classify(pois, category: .fuel, currentAlongM: 0, brandFilter: "bp")
    XCTAssertTrue(bpSet.isEmpty)

    // Adjacent TRAFFIC_JAM segments merge into one contiguous jam.
    let coords = (0...4).map { CLLocationCoordinate2D(latitude: 19.0 + Double($0) * 0.002, longitude: 72.8) }
    let route = RouteResult(
      distanceMeters: 900, duration: "90s", staticDuration: "90s",
      description: "Jam Test", routeLabels: ["DEFAULT_ROUTE"],
      polyline: EncodedPolyline(encodedPolyline: PolylineDecoder.encode(coords)),
      polylineDetails: nil,
      travelAdvisory: RouteTravelAdvisory(speedReadingIntervals: [
        SpeedReadingInterval(startPolylinePointIndex: 0, endPolylinePointIndex: 2, speed: .trafficJam),
        SpeedReadingInterval(startPolylinePointIndex: 2, endPolylinePointIndex: 4, speed: .trafficJam),
      ]),
      legs: nil
    )
    let indexed = IndexedRoute(route: route)!
    XCTAssertEqual(indexed.trafficJamSegments.count, 1)
    XCTAssertEqual(indexed.trafficJamSegments[0], 0..<4)

    // Out-of-range hintIndex falls back to full polyline instead of returning (0, 0).
    let farProj = indexed.project(coords[4], hintIndex: 999)
    XCTAssertEqual(farProj.matchedIndex, 3)

    // Speech rounding avoids "0 -> 10" and "999 -> 1000".
    XCTAssertEqual(NavigationEngine.roundMetersForSpeech(0), 0)
    XCTAssertEqual(NavigationEngine.roundMetersForSpeech(999), 950)
  }

  func testGooglePlacesAutocompleteAndPlaceDetailsRequestsAndParsing() async throws {
    let seenURLs = LockBox<[URL]>([])
    let client = GooglePlacesClient(
      apiKeyLoader: { "test-places-key" },
      bundleIdentifier: "com.ankit.motocue",
      dataLoader: { request in
        guard let url = request.url else { throw URLError(.badURL) }
        seenURLs.withLock { $0.append(url) }
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-Api-Key"), "test-places-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ios-Bundle-Identifier"), "com.ankit.motocue")

        if url == GooglePlacesClient.autocompleteEndpoint {
          XCTAssertEqual(request.httpMethod, "POST")
          XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-FieldMask"), GooglePlacesClient.autocompleteFieldMask)
          let body = try JSONDecoder().decode(PlacesAutocompleteRequest.self, from: request.httpBody!)
          XCTAssertEqual(body.input, "Nandi Hills")
          XCTAssertEqual(body.languageCode, "en-IN")
          XCTAssertEqual(body.includedRegionCodes, ["IN"])
          XCTAssertEqual(body.sessionToken, "sess-123")
          XCTAssertEqual(body.locationBias?.circle.center.latitude, 13.0)

          let json = """
          {
            "suggestions": [
              {
                "placePrediction": {
                  "placeId": "ChIJNandi123",
                  "text": { "text": "Nandi Hills, Karnataka, India" },
                  "structuredFormat": {
                    "mainText": { "text": "Nandi Hills" },
                    "secondaryText": { "text": "Karnataka, India" }
                  }
                }
              },
              {
                "placePrediction": {
                  "placeId": "",
                  "text": { "text": "Invalid empty id" }
                }
              }
            ]
          }
          """
          let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
          return (Data(json.utf8), resp)
        } else {
          XCTAssertEqual(request.httpMethod, "GET")
          XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-FieldMask"), GooglePlacesClient.placeDetailsFieldMask)
          XCTAssertTrue(url.absoluteString.contains("ChIJNandi123"))
          XCTAssertTrue(url.absoluteString.contains("sessionToken=sess-123"))
          XCTAssertTrue(url.absoluteString.contains("languageCode=en-IN"))

          let json = """
          {
            "id": "ChIJNandi123",
            "displayName": { "text": "Nandi Hills" },
            "location": { "latitude": 13.3702, "longitude": 77.6835 }
          }
          """
          let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
          return (Data(json.utf8), resp)
        }
      }
    )

    let suggestions = try await client.autocompletePlaces(
      query: "Nandi Hills",
      locationBias: RouteLatLng(latitude: 13.0, longitude: 77.6),
      sessionToken: "sess-123"
    )
    XCTAssertEqual(suggestions.count, 1)
    XCTAssertEqual(suggestions[0].placeId, "ChIJNandi123")
    XCTAssertEqual(suggestions[0].primaryText, "Nandi Hills")
    XCTAssertEqual(suggestions[0].secondaryText, "Karnataka, India")

    let details = try await client.fetchPlaceDetails(
      placeId: "ChIJNandi123",
      sessionToken: "sess-123"
    )
    XCTAssertEqual(details.name, "Nandi Hills")
    XCTAssertEqual(details.coordinate.latitude, 13.3702, accuracy: 0.0001)
    XCTAssertEqual(details.coordinate.longitude, 77.6835, accuracy: 0.0001)
    XCTAssertEqual(seenURLs.value.count, 2)
  }

  func testRide2NavFormattingUnitsNameChangeAndClinicETA() {
    // 1. NAME_CHANGE humanized cleanly and suppressed from spoken turn alerts.
    XCTAssertEqual(NavigationInstruction.humanizeManeuver("NAME_CHANGE"), "Continue ahead")

    let p0 = CLLocationCoordinate2D(latitude: 19.0000, longitude: 72.8000)
    let p1 = CLLocationCoordinate2D(latitude: 19.0020, longitude: 72.8000)
    let p2 = CLLocationCoordinate2D(latitude: 19.0040, longitude: 72.8000)
    let step0 = RouteStep(
      distanceMeters: 222, staticDuration: "20s",
      startLocation: RouteLocation(latLng: RouteLatLng(p0)),
      endLocation: RouteLocation(latLng: RouteLatLng(p1)),
      polyline: EncodedPolyline(encodedPolyline: PolylineDecoder.encode([p0, p1])),
      navigationInstruction: NavigationInstruction(maneuver: "DEPART", instructions: "Head north")
    )
    let step1 = RouteStep(
      distanceMeters: 222, staticDuration: "20s",
      startLocation: RouteLocation(latLng: RouteLatLng(p1)),
      endLocation: RouteLocation(latLng: RouteLatLng(p2)),
      polyline: EncodedPolyline(encodedPolyline: PolylineDecoder.encode([p1, p2])),
      navigationInstruction: NavigationInstruction(maneuver: "NAME_CHANGE", instructions: "Continue onto New Rd")
    )
    let route = RouteResult(
      distanceMeters: 444, duration: "40s", staticDuration: "40s",
      description: "Test", routeLabels: ["DEFAULT_ROUTE"],
      polyline: EncodedPolyline(encodedPolyline: PolylineDecoder.encode([p0, p1, p2])),
      polylineDetails: nil, travelAdvisory: nil,
      legs: [RouteLeg(distanceMeters: 444, duration: "40s", steps: [step0, step1])]
    )
    var engine = NavigationEngine()
    _ = engine.loadRoute(route, destinationLabel: "Dest", now: Date(timeIntervalSince1970: 1000))
    let nearNameChange = engine.processFix(NavigationLocationInput(
      coordinate: p1, speedMps: 10, horizontalAccuracyM: 5, timestamp: Date(timeIntervalSince1970: 1001), isSimulated: false))
    let emittedTurnCue = nearNameChange?.actions.contains(where: {
      if case .speak(let cue) = $0 { return cue.kind == .turnNow || cue.kind == .turnWarning }
      return false
    }) ?? false
    XCTAssertFalse(emittedTurnCue)

    // 2. Singular/plural minutes remaining.
    XCTAssertEqual(NavigationInstruction.formatMinutesRemaining(1), "1 minute")
    XCTAssertEqual(NavigationInstruction.formatMinutesRemaining(0), "0 minutes")
    XCTAssertEqual(NavigationInstruction.formatMinutesRemaining(3), "3 minutes")

    // 3. Word-boundary truncation + Pass by stripping.
    XCTAssertEqual(
      NavigationInstruction.truncateCleanly("Barfiwala School Rd Pass by Ridiculously Long Shop Name (on the left)", maxChars: 40),
      "Barfiwala School Rd"
    )
    let slashTruncated = NavigationInstruction.truncateCleanly("Bhaktivedanta Swami Rd/Gulmohar Road Extension West", maxChars: 34)
    XCTAssertFalse(slashTruncated.hasSuffix("R"))
    XCTAssertLessThanOrEqual(slashTruncated.count, 34)

    // 4. Destination ETA containing "Clinic" / "Hospital" routes to nav_eta, while "nearest clinic" does not.
    let navSnap = NavigationSnapshot(
      active: true, dest: "Sharma Clinic", etaMin: 7, remKm: 2.1,
      nextStep: "Turn left", nextDistM: 151, jamAheadKm: 0, onFlyover: false, altSaveMin: 0
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "What is my ETA to Sharma Clinic?", navSnapshot: navSnap)?.answer.intent,
      "nav_eta"
    )
    XCTAssertEqual(
      DeterministicIntentRouter.tryNavigationIntent(query: "When will I reach City Hospital?", navSnapshot: navSnap)?.answer.intent,
      "nav_eta"
    )
    XCTAssertNil(
      DeterministicIntentRouter.tryNavigationIntent(query: "Find the nearest clinic", navSnapshot: navSnap)
    )
    XCTAssertNil(
      DeterministicIntentRouter.tryNavigationIntent(query: "ETA to nearest clinic", navSnapshot: navSnap)
    )

    // 5. Explicit unit legend accompanies NAVIGATION_JSON to prevent m->km hallucination.
    let formatted = BikePromptFormatter.formatNavigationSnapshotForPrompt(navSnap)
    XCTAssertTrue(formatted.contains("nextDistM is meters"))
    XCTAssertTrue(formatted.contains("remKm and jamAheadKm are kilometers"))
  }

  func testStripLandmarkClausesAndPlaceDetailsPathEncoding() throws {
    // Strips short "Pass by ..." suffixes unconditionally, including comma/period variants.
    XCTAssertEqual(
      NavigationInstruction.stripLandmarkClauses("Turn left onto MG Rd Pass by Empire Restaurant"),
      "Turn left onto MG Rd"
    )
    XCTAssertEqual(
      NavigationInstruction.stripLandmarkClauses("Continue straight, pass by HDFC Bank ATM (on the right)."),
      "Continue straight"
    )
    XCTAssertEqual(
      NavigationInstruction.stripLandmarkClauses("Take the ramp onto Western Express Hwy"),
      "Take the ramp onto Western Express Hwy"
    )

    // Strict path-segment percent encoding escapes '/', '?', '#', and '%'.
    let client = GooglePlacesClient(apiKeyLoader: { "TEST_KEY" }, bundleIdentifier: "com.ankit.motocue")
    let req = try client.buildPlaceDetailsURLRequest(
      placeId: "ChIJ/test?a=1#frag%20",
      sessionToken: "tok",
      apiKey: "TEST_KEY"
    )
    let rawURL = try XCTUnwrap(req.url?.absoluteString)
    XCTAssertTrue(rawURL.contains("ChIJ%2Ftest%3Fa=1%23frag%2520"))
    XCTAssertFalse(rawURL.contains("ChIJ/test"))
  }

  func testHomeDestinationVoiceResolution() {
    let home = SavedDestination(
      name: "Home Bandra",
      address: "Bandra West, Mumbai",
      latitude: 19.0596,
      longitude: 72.8295,
      placeId: "ChIJhome123"
    )

    // With saved home: works even when navigation is inactive.
    for phrase in [
      "navigate home",
      "destination as home",
      "set destination to home",
      "take me home",
      "route to home",
    ] {
      let res = DeterministicIntentRouter.tryNavigationIntent(
        query: phrase,
        navSnapshot: .inactive,
        homeDestination: home
      )
      XCTAssertEqual(res?.command, .navigateHome, "Failed for phrase: \(phrase)")
      XCTAssertEqual(res?.answer.intent, "nav_home")
      XCTAssertTrue(res?.answer.text.contains("Home Bandra") == true)
    }

    // Without saved home: returns clear prompt to set Home, no command.
    let unset = DeterministicIntentRouter.tryNavigationIntent(
      query: "navigate home",
      navSnapshot: .inactive,
      homeDestination: nil
    )
    XCTAssertNil(unset?.command)
    XCTAssertEqual(unset?.answer.intent, "nav_home_unset")
    XCTAssertTrue(unset?.answer.text.contains("Setup") == true)

    // Negation and unrelated phrases do not trigger home navigation.
    XCTAssertNil(DeterministicIntentRouter.tryNavigationIntent(
      query: "don't navigate home",
      navSnapshot: .inactive,
      homeDestination: home
    ))
    XCTAssertNil(DeterministicIntentRouter.tryNavigationIntent(
      query: "how far from home",
      navSnapshot: .inactive,
      homeDestination: home
    ))
  }

  func testTruncateCleanlyStripsDanglingContinueToAndPostArrivalSkipsOffRoute() {
    let longStep = "Turn right onto Senapati Bapat Marg/Swami Vivekanand Rd Continue to follow Senapati Bapat Marg"
    let truncated = NavigationInstruction.truncateCleanly(longStep, maxChars: 72)
    XCTAssertFalse(truncated.hasSuffix("Continue to"))
    XCTAssertFalse(truncated.hasSuffix("Continue"))
    XCTAssertTrue(truncated.hasSuffix("Swami Vivekanand Rd"))

    let p0 = CLLocationCoordinate2D(latitude: 19.0000, longitude: 72.8000)
    let p1 = CLLocationCoordinate2D(latitude: 19.0010, longitude: 72.8000)
    let route = RouteResult(
      distanceMeters: 111,
      duration: "20s",
      staticDuration: "20s",
      description: "Test",
      routeLabels: ["DEFAULT_ROUTE"],
      polyline: EncodedPolyline(encodedPolyline: PolylineDecoder.encode([p0, p1])),
      polylineDetails: nil,
      travelAdvisory: nil,
      legs: nil
    )
    var engine = NavigationEngine()
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    _ = engine.loadRoute(route, now: t0)

    // Arrive at destination (coordinate at end of polyline).
    let arrivalRes = engine.processFix(NavigationLocationInput(
      coordinate: p1,
      speedMps: 4.0,
      horizontalAccuracyM: 5,
      timestamp: t0.addingTimeInterval(1),
      isSimulated: true
    ))
    XCTAssertTrue(arrivalRes?.actions.contains {
      if case .speak(let cue) = $0 { return cue.kind == .arrived }
      return false
    } == true)

    // Move >65m away for >8s after arrival: must NOT trigger offRoute or requestReroute.
    let farPastPin = CLLocationCoordinate2D(latitude: 19.0010, longitude: 72.8015)
    for offset in [5.0, 16.0] {
      let postRes = engine.processFix(NavigationLocationInput(
        coordinate: farPastPin,
        speedMps: 5.0,
        horizontalAccuracyM: 5,
        timestamp: t0.addingTimeInterval(offset),
        isSimulated: true
      ))
      XCTAssertEqual(postRes?.isOffRoute, false)
      XCTAssertFalse(postRes?.actions.contains {
        if case .requestReroute = $0 { return true }
        return false
      } == true)
    }
  }
}

private final class LockBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: Value
  init(_ value: Value) { self.storage = value }
  func withLock<R>(_ body: (inout Value) -> R) -> R {
    lock.lock()
    defer { lock.unlock() }
    return body(&storage)
  }
  var value: Value {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }
}
