import Foundation
import SwiftUI

public enum AppAccentTheme: String, CaseIterable, Identifiable, Codable {
    case angelicWhite
    case rose
    case sky
    case emerald
    case amber
    case violet
    case graphite

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .angelicWhite: return "Porcelain"
        case .rose: return "Rosewater"
        case .sky: return "Lapis"
        case .emerald: return "Oasis"
        case .amber: return "Saffron"
        case .violet: return "Amethyst"
        case .graphite: return "Ink"
        }
    }

    public var accentColor: Color {
        switch self {
        case .angelicWhite:
            return Color(red: 0.38, green: 0.38, blue: 0.36)
        case .rose:
            return Color(red: 0.72, green: 0.38, blue: 0.42)
        case .sky:
            return Color(red: 0.18, green: 0.40, blue: 0.60)
        case .emerald:
            return Color(red: 0.12, green: 0.42, blue: 0.33)
        case .amber:
            return Color(red: 0.68, green: 0.44, blue: 0.12)
        case .violet:
            return Color(red: 0.35, green: 0.27, blue: 0.52)
        case .graphite:
            return Color(red: 0.18, green: 0.20, blue: 0.23)
        }
    }

    public var darkModeAccentColor: Color {
        switch self {
        case .angelicWhite:
            return Color(red: 0.78, green: 0.77, blue: 0.72)
        case .rose:
            return Color(red: 0.82, green: 0.52, blue: 0.55)
        case .sky:
            return Color(red: 0.38, green: 0.62, blue: 0.80)
        case .emerald:
            return Color(red: 0.34, green: 0.66, blue: 0.54)
        case .amber:
            return Color(red: 0.85, green: 0.63, blue: 0.31)
        case .violet:
            return Color(red: 0.58, green: 0.48, blue: 0.77)
        case .graphite:
            return Color(red: 0.60, green: 0.62, blue: 0.65)
        }
    }

    public var darkModeCanvasColor: Color {
        switch self {
        case .angelicWhite:
            return Color(red: 0.055, green: 0.07, blue: 0.095)
        case .rose:
            return Color(red: 0.11, green: 0.055, blue: 0.065)
        case .sky:
            return Color(red: 0.045, green: 0.075, blue: 0.11)
        case .emerald:
            return Color(red: 0.045, green: 0.085, blue: 0.07)
        case .amber:
            return Color(red: 0.10, green: 0.075, blue: 0.04)
        case .violet:
            return Color(red: 0.075, green: 0.06, blue: 0.115)
        case .graphite:
            return Color(red: 0.06, green: 0.065, blue: 0.075)
        }
    }

    public var darkModeSurfaceColor: Color {
        switch self {
        case .angelicWhite:
            return Color(red: 0.085, green: 0.105, blue: 0.14)
        case .rose:
            return Color(red: 0.14, green: 0.075, blue: 0.085)
        case .sky:
            return Color(red: 0.06, green: 0.095, blue: 0.135)
        case .emerald:
            return Color(red: 0.055, green: 0.105, blue: 0.085)
        case .amber:
            return Color(red: 0.125, green: 0.09, blue: 0.055)
        case .violet:
            return Color(red: 0.095, green: 0.075, blue: 0.145)
        case .graphite:
            return Color(red: 0.085, green: 0.09, blue: 0.105)
        }
    }

    public func resolvedAccentColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? darkModeAccentColor : accentColor
    }

    public func railTint(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            return darkModeAccentColor.opacity(0.16)
        default:
            return accentColor.opacity(0.08)
        }
    }
}
