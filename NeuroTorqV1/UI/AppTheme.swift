import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
  case system
  case light
  case dark

  static let storageKey = "ui.appearance"
  static let consoleAlwaysDarkKey = "ui.consoleAlwaysDark"

  var id: String { rawValue }

  var label: String {
    switch self {
    case .system: return "System"
    case .light: return "Light"
    case .dark: return "Dark"
    }
  }

  var colorScheme: ColorScheme? {
    switch self {
    case .system: return nil
    case .light: return .light
    case .dark: return .dark
    }
  }
}

/// Shared adaptive palette tuned for bright daylight Light Mode contrast and crisp Dark Mode.
/// Matches the hex conventions already used in `LiveConsoleView`.
struct AppTheme: Equatable {
  let isDark: Bool
  let canvasBackground: Color
  let surface: Color
  let surfaceSubtle: Color
  let border: Color
  let textPrimary: Color
  let textSecondary: Color
  let textTertiary: Color
  let accentBlue: Color
  let success: Color
  let warning: Color
  let danger: Color
  let flyover: Color
  let liveDraftBg: Color
  let assistantTurnBg: Color
  let userTurnBg: Color
  let disabledBackground: Color
  let disabledBorder: Color
  let disabledForeground: Color

  static func make(for colorScheme: ColorScheme) -> AppTheme {
    if colorScheme == .dark {
      return AppTheme(
        isDark: true,
        canvasBackground: Color(red: 0, green: 0, blue: 0),
        surface: Color(red: 0x11 / 255, green: 0x14 / 255, blue: 0x18 / 255),
        surfaceSubtle: Color(red: 0x1C / 255, green: 0x21 / 255, blue: 0x28 / 255),
        border: Color(red: 0x2E / 255, green: 0x34 / 255, blue: 0x3D / 255),
        textPrimary: Color.white,
        textSecondary: Color(red: 0x9A / 255, green: 0xA3 / 255, blue: 0xAF / 255),
        textTertiary: Color(red: 0x83 / 255, green: 0x8C / 255, blue: 0x98 / 255),
        accentBlue: Color(red: 0x29 / 255, green: 0xB6 / 255, blue: 0xF6 / 255),
        success: Color(red: 0x2C / 255, green: 0xE0 / 255, blue: 0x7F / 255),
        warning: Color(red: 0xF5 / 255, green: 0xB7 / 255, blue: 0x00 / 255),
        danger: Color(red: 0xEF / 255, green: 0x44 / 255, blue: 0x44 / 255),
        flyover: Color(red: 0xA8 / 255, green: 0x55 / 255, blue: 0xF7 / 255),
        liveDraftBg: Color(red: 0x29 / 255, green: 0xB6 / 255, blue: 0xF6 / 255).opacity(0.14),
        assistantTurnBg: Color(red: 0x2C / 255, green: 0xE0 / 255, blue: 0x7F / 255).opacity(0.13),
        userTurnBg: Color(red: 0x1C / 255, green: 0x21 / 255, blue: 0x28 / 255),
        disabledBackground: Color(red: 0x1E / 255, green: 0x24 / 255, blue: 0x2C / 255),
        disabledBorder: Color(red: 0x3E / 255, green: 0x48 / 255, blue: 0x54 / 255),
        disabledForeground: Color(red: 0x95 / 255, green: 0xA0 / 255, blue: 0xAC / 255)
      )
    }

    // Light Mode: cool anti-glare canvas, pure white cards, WCAG-AA daylight accents.
    return AppTheme(
      isDark: false,
      canvasBackground: Color(red: 0xF3 / 255, green: 0xF6 / 255, blue: 0xF9 / 255),
      surface: Color.white,
      surfaceSubtle: Color(red: 0xE9 / 255, green: 0xEE / 255, blue: 0xF4 / 255),
      border: Color(red: 0xD0 / 255, green: 0xD7 / 255, blue: 0xDE / 255),
      textPrimary: Color(red: 0x0E / 255, green: 0x14 / 255, blue: 0x1B / 255),
      textSecondary: Color(red: 0x47 / 255, green: 0x54 / 255, blue: 0x67 / 255),
      textTertiary: Color(red: 0x5E / 255, green: 0x69 / 255, blue: 0x77 / 255),
      accentBlue: Color(red: 0x00 / 255, green: 0x66 / 255, blue: 0xB8 / 255),
      success: Color(red: 0x0B / 255, green: 0x7A / 255, blue: 0x43 / 255),
      warning: Color(red: 0x9A / 255, green: 0x43 / 255, blue: 0x06 / 255),
      danger: Color(red: 0xC6 / 255, green: 0x28 / 255, blue: 0x28 / 255),
      flyover: Color(red: 0x6D / 255, green: 0x28 / 255, blue: 0xD9 / 255),
      liveDraftBg: Color(red: 0xE6 / 255, green: 0xF2 / 255, blue: 0xFC / 255),
      assistantTurnBg: Color(red: 0xE6 / 255, green: 0xF6 / 255, blue: 0xEE / 255),
      userTurnBg: Color.white,
      disabledBackground: Color(red: 0xDD / 255, green: 0xE4 / 255, blue: 0xEC / 255),
      disabledBorder: Color(red: 0xAE / 255, green: 0xB9 / 255, blue: 0xC6 / 255),
      disabledForeground: Color(red: 0x4E / 255, green: 0x5A / 255, blue: 0x6A / 255)
    )
  }

  /// Foreground text color with reliable contrast over filled semantic action buttons.
  var filledActionForeground: Color {
    isDark ? Color.black : Color.white
  }
}

private struct AppAppearanceModifier: ViewModifier {
  @AppStorage(AppAppearance.storageKey) private var appearanceRaw: String = AppAppearance.system.rawValue

  func body(content: Content) -> some View {
    content.preferredColorScheme((AppAppearance(rawValue: appearanceRaw) ?? .system).colorScheme)
  }
}

extension View {
  func applyAppAppearance() -> some View {
    modifier(AppAppearanceModifier())
  }
}
