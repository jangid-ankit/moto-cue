import CoreLocation
import SwiftUI
import UIKit

struct NavigationLabView: View {
  @ObservedObject var navigation: NavigationStore
  let tts: TTSSession
  var onOpenLiveConsole: (() -> Void)? = nil

  private static let shortTimeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.timeStyle = .medium
    f.dateStyle = .none
    return f
  }()

  @Environment(\.colorScheme) private var colorScheme
  @State private var destinationInput: String = ""
  @State private var suppressAutocompleteOnce: Bool = false
  @FocusState private var isDestinationFocused: Bool
  @State private var showKeySheet = false
  @State private var draftAPIKey: String = ""

  private var theme: AppTheme { AppTheme.make(for: colorScheme) }

  var body: some View {
    NavigationStack {
      Form {
        if navigation.isNavigating {
          liveHudSection
        }
        if needsLocationPermissionBanner {
          locationPermissionSection
        }
        if let err = navigation.lastError {
          Section {
            Label(err, systemImage: "exclamationmark.triangle.fill")
              .font(.caption)
              .foregroundStyle(theme.danger)
          }
        }
        routeInputSection
        mumbaiPresetsSection
        modifiersSection
        if navigation.isNavigating {
          simulationSection
          placesAlongRouteSection
        }
        setupSection
        cueLogSection
      }
      .scrollDismissesKeyboard(.interactively)
      .navigationTitle("Navigation")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItemGroup(placement: .keyboard) {
          Spacer()
          Button("Done") {
            isDestinationFocused = false
          }
          .bold()
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          if let onOpenLiveConsole {
            Button {
              onOpenLiveConsole()
            } label: {
              Image(systemName: "speedometer")
            }
            .accessibilityLabel("Open landscape live console")
          }
          Button {
            draftAPIKey = ""
            showKeySheet = true
          } label: {
            Image(systemName: navigation.apiKeySource == .missing ? "key.slash" : "key.fill")
              .foregroundStyle(navigation.apiKeySource == .missing ? theme.warning : theme.success)
          }
          .accessibilityLabel("Google Routes API Key")
        }
      }
      .sheet(isPresented: $showKeySheet) {
        NavigationAPIKeySheet(
          apiKeySource: navigation.apiKeySource,
          draftAPIKey: $draftAPIKey,
          onSave: { navigation.saveAPIKeyToKeychain($0) },
          onDelete: { navigation.deleteAPIKeyFromKeychain() }
        )
        .applyAppAppearance()
      }
    }
  }

  // MARK: - Live Step & ETA HUD

  private var liveHudSection: some View {
    Section("Active Route · \(navigation.destinationLabel)") {
      if let alt = navigation.pendingAlternate {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text("Faster route saves \(alt.saveMinutes) min")
              .font(.subheadline.bold())
            Text("Tap Accept or press Honda ENT (10 s window)")
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
          Spacer()
          Button("Accept") {
            _ = navigation.consumePendingEntConfirmation()
          }
          .font(.caption.weight(.semibold))
          .buttonStyle(CrispProminentButtonStyle(tint: theme.success, compact: true, cornerRadius: 8))
        }
      }

      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .firstTextBaseline) {
          Text(ConsoleClusterMath.formatDistanceMeters(navigation.distanceToNextStepM))
            .font(.title2.bold().monospacedDigit())
          Text(navigation.nextManeuverLabel)
            .font(.headline)
            .lineLimit(1)
          Spacer()
          if let ttm = navigation.timeToNextStepSec {
            Text(String(format: "%.0fs", ttm))
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
        Text(navigation.currentStepInstruction)
          .font(.callout)
          .foregroundStyle(.secondary)
      }

      HStack(spacing: 6) {
        MetricTile(
          title: "ETA",
          value: ConsoleClusterMath.formatDurationMinutes(navigation.snapshot.etaMin),
          subtitle: navigation.etaDate.map { Self.shortTimeFormatter.string(from: $0) } ?? "—"
        )
        MetricTile(
          title: "Rem",
          value: String(format: "%.1f km", navigation.snapshot.remKm),
          subtitle: "Step \(navigation.currentStepIndex + 1)/\(max(1, navigation.totalSteps))"
        )
        MetricTile(
          title: "Speed",
          value: String(format: "%.0f", navigation.effectiveSpeedKmh),
          subtitle: navigation.speedSource.rawValue.uppercased()
        )
        MetricTile(
          title: "Jam",
          value: String(format: "%.1f km", navigation.jamAheadKm),
          subtitle: navigation.onFlyover ? "FLYOVER" : (navigation.upcomingFlyoverM.map { "Fly \($0)m" } ?? "Clear")
        )
      }
      .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))

      if hasVisibleHudBadge {
        HStack(spacing: 6) {
          if navigation.onFlyover {
            statusBadge("ON FLYOVER", color: theme.flyover)
          }
          if navigation.isOffRoute {
            statusBadge("OFF ROUTE (\(Int(navigation.distanceFromRouteM))m)", color: theme.danger)
          }
          if navigation.isDeadReckoning {
            statusBadge("DEAD RECKONING", color: theme.warning)
          }
          if navigation.options.isMuted {
            statusBadge("MUTED", color: theme.textSecondary)
          }
          if let deg = navigation.upcomingCurveDeg {
            statusBadge(String(format: "CURVE %.0f°", deg), color: theme.warning)
          }
          Spacer()
          TTSReadinessHint(tts: tts)
        }
      }

      VStack(spacing: 8) {
        HStack(spacing: 8) {
          BalancedActionButton(title: "Reroute", minHeight: 34) {
            navigation.triggerReroute(reason: "lab_manual")
          }
          BalancedActionButton(title: navigation.options.isMuted ? "Unmute" : "Mute", minHeight: 34) {
            navigation.options.isMuted.toggle()
          }
        }
        HStack(spacing: 8) {
          BalancedActionButton(title: "Test Alt", minHeight: 34) {
            navigation.offerMockAlternateForTesting(saveMinutes: 6)
          }
          BalancedActionButton(title: "Stop", isPrimary: true, tint: theme.danger, minHeight: 34) {
            navigation.stopNavigation()
          }
        }
      }
    }
  }

  // MARK: - Location Permission Banner

  private var needsLocationPermissionBanner: Bool {
    switch navigation.locationAuthStatus {
    case .notDetermined, .denied, .restricted:
      return true
    case .authorizedWhenInUse, .authorizedAlways:
      return false
    @unknown default:
      return false
    }
  }

  private var locationPermissionSection: some View {
    let isDenied = navigation.locationAuthStatus == .denied || navigation.locationAuthStatus == .restricted
    return Section {
      VStack(alignment: .leading, spacing: 8) {
        Label(
          isDenied ? "Location Access Off" : "Location Needed for Routing",
          systemImage: "location.slash.fill"
        )
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(theme.warning)

        Text(
          isDenied
            ? "Turn on Location in iOS Settings to route from your current position with the destination search bar."
            : "Enable Location access so NeuroTorq can route from your current position when you pick a destination."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        Button(isDenied ? "Open Settings" : "Enable Location") {
          isDestinationFocused = false
          if isDenied, let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
          } else {
            navigation.requestLocationPermission()
          }
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(CrispProminentButtonStyle(tint: theme.warning, compact: true, cornerRadius: 8))
      }
      .padding(.vertical, 2)
    }
  }

  // MARK: - Destination Input & Presets

  private var routeInputSection: some View {
    Section("Destination") {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
          .font(.callout)
        TextField("Search place or address", text: $destinationInput)
          .font(.callout)
          .textInputAutocapitalization(.words)
          .autocorrectionDisabled()
          .submitLabel(.search)
          .focused($isDestinationFocused)
          .onChange(of: destinationInput) { _, next in
            if suppressAutocompleteOnce {
              suppressAutocompleteOnce = false
              return
            }
            navigation.searchPlaces(query: next)
          }
          .onSubmit {
            isDestinationFocused = false
            Task { await computeCustomDestination() }
          }
        if navigation.isSearchingPlaces {
          ProgressView()
            .controlSize(.mini)
        } else if !destinationInput.isEmpty {
          Button {
            destinationInput = ""
            navigation.clearPlaceSuggestions()
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.tertiary)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Clear destination")
        }
      }

      if let err = navigation.placeSearchError {
        Text(err)
          .font(.caption2)
          .foregroundStyle(theme.danger)
      }

      if !navigation.placeSuggestions.isEmpty {
        ForEach(navigation.placeSuggestions.prefix(6)) { item in
          Button {
            suppressAutocompleteOnce = true
            isDestinationFocused = false
            destinationInput = item.primaryText
            Task { await navigation.startNavigationToPlace(item) }
          } label: {
            HStack(alignment: .center, spacing: 8) {
              Image(systemName: "mappin.and.ellipse")
                .font(.caption)
                .foregroundStyle(theme.accentBlue)
              VStack(alignment: .leading, spacing: 1) {
                Text(item.primaryText)
                  .font(.subheadline.weight(.medium))
                  .foregroundStyle(.primary)
                  .lineLimit(1)
                if !item.secondaryText.isEmpty {
                  Text(item.secondaryText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
              }
              Spacer()
              Image(systemName: "arrow.up.left")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
          }
          .disabled(navigation.isFetchingRoute)
        }
      }

      HStack {
        Button {
          Task { await computeCustomDestination() }
        } label: {
          HStack(spacing: 6) {
            if navigation.isFetchingRoute {
              ProgressView()
                .controlSize(.mini)
                .tint(theme.disabledForeground)
            } else {
              Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
            }
            Text("Compute Route")
              .lineLimit(1)
          }
          .font(.subheadline.weight(.semibold))
        }
        .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 10))
        .disabled(destinationInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || navigation.isFetchingRoute)

        Spacer()

        Text("Calls: \(navigation.routeFetchCount)")
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      if navigation.lastFetchAt != nil {
        Text("Last fetch: \(navigation.lastFetchReason) · \(navigation.activeRouteSummary)")
          .font(.caption2)
          .foregroundStyle(.tertiary)
      }
    }
  }

  private var mumbaiPresetsSection: some View {
    Section("Mumbai Ride Presets") {
      ForEach(NavigationPresetRoute.mumbaiPresets) { preset in
        Button {
          isDestinationFocused = false
          Task { await navigation.startPreset(preset) }
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(preset.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
              Text(preset.subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "play.circle.fill")
              .foregroundStyle(theme.accentBlue)
          }
        }
        .disabled(navigation.isFetchingRoute)
      }
    }
  }

  // MARK: - Route Modifiers

  private var modifiersSection: some View {
    Section("Two-Wheeler Options") {
      Toggle("Avoid Tolls", isOn: $navigation.options.avoidTolls)
      Toggle("Avoid Highways", isOn: $navigation.options.avoidHighways)
      Toggle(isOn: $navigation.options.avoidTunnels) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Avoid Tunnels (Optimal Traffic)")
          Text("Switches routingPreference to TRAFFIC_AWARE_OPTIMAL.")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      Toggle(isOn: $navigation.options.highQualityPolyline) {
        VStack(alignment: .leading, spacing: 2) {
          Text("HIGH_QUALITY Polyline")
          Text("Enables sharp curve & hairpin alerts along route.")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      Toggle("12-min Traffic Refresh (while moving)", isOn: $navigation.options.trafficRefreshEnabled)
    }
  }

  // MARK: - Desk Simulation Controls

  private var simulationSection: some View {
    Section("Simulated GPS Playback") {
      HStack(spacing: 8) {
        Button {
          if navigation.simPlaying {
            navigation.pauseSimulation()
          } else {
            navigation.startSimulation()
          }
        } label: {
          Label(navigation.simPlaying ? "Pause" : "Simulate", systemImage: navigation.simPlaying ? "pause.fill" : "play.fill")
            .font(.caption.weight(.semibold))
            .lineLimit(1)
        }
        .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))

        Button("Reset") {
          navigation.scrubSimulation(to: 0)
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))

        Spacer()

        Text(String(format: "%.0f%%", navigation.simProgress * 100))
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }

      VStack(alignment: .leading, spacing: 4) {
        Text(String(format: "Sim Speed: %.0f km/h", navigation.simSpeedKmh))
          .font(.caption)
        Slider(value: $navigation.simSpeedKmh, in: 15...120, step: 5)
      }

      VStack(alignment: .leading, spacing: 4) {
        Text("Progress Scrub")
          .font(.caption)
        Slider(
          value: Binding(
            get: { navigation.simProgress },
            set: { navigation.scrubSimulation(to: $0) }
          ),
          in: 0...1
        )
      }

      Toggle("Inject +80 m Off-Route Offset", isOn: $navigation.simInjectOffRoute)
    }
  }

  // MARK: - Phase 2: Places Along Route

  private var placesAlongRouteSection: some View {
    Section("Along-Route Places (Search Along Route)") {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach(POICategory.quickPresets) { category in
            let selected = navigation.activePOICategory == category && navigation.classifiedPOIs != nil
            Button(category.label) {
              Task { _ = await navigation.fetchAndClassifyPOIs(category: category) }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(CrispProminentButtonStyle(
              tint: selected ? theme.accentBlue : theme.surfaceSubtle,
              foreground: selected ? theme.filledActionForeground : theme.textPrimary,
              borderColor: selected ? nil : theme.border,
              compact: true,
              cornerRadius: 8
            ))
            .disabled(navigation.isSearchingPOIs)
          }
        }
        .padding(.vertical, 2)
      }

      Toggle("Include Rating & Live Open Status", isOn: $navigation.includePOIRatingAndOpenStatus)
        .font(.caption)

      HStack {
        if navigation.isSearchingPOIs {
          ProgressView()
            .controlSize(.small)
          Text("Searching along route…")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
          Text("Places calls: \(navigation.placesFetchCount) (10-min route cache)")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        Spacer()
        if navigation.classifiedPOIs != nil {
          Button("Refresh") {
            Task { _ = await navigation.fetchAndClassifyPOIs(category: navigation.activePOICategory, forceRefresh: true) }
          }
          .font(.caption2.weight(.semibold))
          .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
          .disabled(navigation.isSearchingPOIs)
        }
      }

      if let poiErr = navigation.poiError {
        Text(poiErr)
          .font(.caption)
          .foregroundStyle(theme.danger)
      }

      if let set = navigation.classifiedPOIs {
        if set.isEmpty {
          Text("No \(set.category.spokenSingular) found along this route.")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
          ForEach(set.aheadOpen.prefix(5)) { item in
            poiRow(item)
          }
          ForEach(set.aheadClosed.prefix(3)) { item in
            poiRow(item)
          }
          ForEach(set.passed.prefix(3)) { item in
            poiRow(item)
          }
        }
      }
    }
  }

  private func poiRow(_ item: ClassifiedRoutePOI) -> some View {
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(item.poi.name)
          .font(.caption.weight(.semibold))
          .lineLimit(1)
        let distText = item.status == .passed
          ? String(format: "Passed %.1f km ago", item.distancePassedKm)
          : String(format: "%.1f km ahead · %.1f km detour", item.distanceAheadKm, item.detourKm)
        let ratingText = item.poi.rating.map { String(format: " · %.1f★", $0) } ?? ""
        Text(distText + ratingText)
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      Spacer()
      switch item.status {
      case .openAhead:
        statusBadge("OPEN", color: theme.success)
      case .unknownAhead:
        statusBadge("AHEAD", color: theme.accentBlue)
      case .closedAhead:
        statusBadge("CLOSED", color: theme.danger)
      case .passed:
        statusBadge("PASSED", color: theme.textSecondary)
      }
    }
  }

  // MARK: - Setup & Diagnostics

  private var setupSection: some View {
    Section("Config & Permissions") {
      LabeledContent("Routes API Key") {
        Button(apiKeySourceLabel) {
          draftAPIKey = ""
          showKeySheet = true
        }
        .font(.caption.bold())
        .foregroundStyle(navigation.apiKeySource == .missing ? theme.warning : theme.success)
      }
      LabeledContent("Location Auth") {
        HStack(spacing: 8) {
          Text(authStatusLabel)
            .font(.caption)
            .foregroundStyle(.secondary)
          if navigation.locationAuthStatus == .notDetermined
            || navigation.locationAuthStatus == .authorizedWhenInUse
          {
            Button("Request") {
              navigation.requestLocationPermission()
            }
            .font(.caption2.weight(.semibold))
            .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
          }
        }
      }
    }
  }

  // MARK: - Cue Log

  private var cueLogSection: some View {
    Section("Spoken Cue Log (\(navigation.cueLog.count))") {
      if navigation.cueLog.isEmpty {
        Text("No cues emitted yet. Start a route or simulation to test turn, flyover, traffic, and curve announcements.")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        ForEach(navigation.cueLog) { cue in
          VStack(alignment: .leading, spacing: 2) {
            HStack {
              Text(cue.kind.rawValue.uppercased())
                .font(.caption2.bold())
                .foregroundStyle(theme.accentBlue)
              Spacer()
              Text(Self.shortTimeFormatter.string(from: cue.timestamp))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
            }
            Text(cue.text)
              .font(.caption)
          }
          .padding(.vertical, 2)
        }
      }
    }
  }

  // MARK: - Helpers

  private func computeCustomDestination() async {
    isDestinationFocused = false
    let raw = destinationInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else { return }
    navigation.clearPlaceSuggestions()
    let waypoint: RouteWaypoint
    let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    if parts.count == 2, let lat = Double(parts[0]), let lng = Double(parts[1]),
       (-90...90).contains(lat), (-180...180).contains(lng)
    {
      waypoint = .coordinate(CLLocationCoordinate2D(latitude: lat, longitude: lng))
    } else {
      waypoint = .address(raw)
    }
    await navigation.startNavigation(origin: nil, destination: waypoint, label: raw)
  }

  private var apiKeySourceLabel: String {
    switch navigation.apiKeySource {
    case .keychain: return "Keychain"
    case .buildConfig: return "Build Config"
    case .missing: return "Missing (Tap)"
    }
  }

  private var authStatusLabel: String {
    switch navigation.locationAuthStatus {
    case .notDetermined: return "Not Set"
    case .restricted: return "Restricted"
    case .denied: return "Denied"
    case .authorizedWhenInUse: return "When In Use"
    case .authorizedAlways: return "Always"
    @unknown default: return "Unknown"
    }
  }

  private func statusBadge(_ title: String, color: Color) -> some View {
    Text(title)
      .font(.caption2.bold())
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(color.opacity(0.18), in: Capsule())
      .foregroundStyle(color)
  }

  private var hasVisibleHudBadge: Bool {
    navigation.onFlyover
      || navigation.isOffRoute
      || navigation.isDeadReckoning
      || navigation.options.isMuted
      || navigation.upcomingCurveDeg != nil
      || !tts.isReady
  }
}

private struct TTSReadinessHint: View {
  @ObservedObject var tts: TTSSession
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    if !tts.isReady {
      let theme = AppTheme.make(for: colorScheme)
      Text("Load TTS for audio")
        .font(.caption2)
        .foregroundStyle(theme.warning)
    }
  }
}

private struct NavigationAPIKeySheet: View {
  let apiKeySource: NavigationAPIKeySource
  @Binding var draftAPIKey: String
  let onSave: (String) -> Void
  let onDelete: () -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Form {
        Section("Google Routes API Key") {
          SecureField("Paste restricted API key", text: $draftAPIKey)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          Text("Stored in iOS Keychain under service `NeuroTorq.Navigation` (separate from Honda BTU pairing). Alternatively add `Config/Local.xcconfig`.")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        Section {
          Button("Save to Keychain") {
            onSave(draftAPIKey)
            dismiss()
          }
          .font(.subheadline.weight(.semibold))
          .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))
          .frame(maxWidth: .infinity, alignment: .center)
          .disabled(draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

          if apiKeySource == .keychain {
            Button("Remove Keychain Key", role: .destructive) {
              onDelete()
              dismiss()
            }
          }
        }
      }
      .navigationTitle("Routes API Key")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("Done") { dismiss() }
            .bold()
        }
      }
    }
  }
}
