import AppKit
import Carbon
import Combine
import Foundation
import SwiftUI

enum AppAccentTheme: String, CaseIterable, Identifiable, Codable {
    case angelicWhite
    case rose
    case sky
    case emerald
    case amber
    case violet
    case graphite

    var id: String { rawValue }

    var title: String {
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

    var accentColor: Color {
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

    var darkModeAccentColor: Color {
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

    var darkModeCanvasColor: Color {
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

    var darkModeSurfaceColor: Color {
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

    func resolvedAccentColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? darkModeAccentColor : accentColor
    }

    func railTint(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            return darkModeAccentColor.opacity(0.18)
        default:
            return accentColor.opacity(0.13)
        }
    }
}

enum AppPerformanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case batterySaver
    case balanced
    case smooth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .batterySaver: return "Battery Saver"
        case .balanced: return "Balanced"
        case .smooth: return "Smooth"
        }
    }

    var detail: String {
        switch self {
        case .batterySaver:
            return "Fewer background checks and shorter, calmer motion."
        case .balanced:
            return "Smooth notch motion with restrained battery and CPU use."
        case .smooth:
            return "More responsive media updates and the most fluid motion."
        }
    }

    var motionDurationScale: Double {
        switch self {
        case .batterySaver: return 0.82
        case .balanced: return 1.0
        case .smooth: return 1.08
        }
    }

    var dampingAdjustment: Double {
        switch self {
        case .batterySaver: return 0.055
        case .balanced: return 0
        case .smooth: return -0.015
        }
    }

    var equalizerDurationScale: Double {
        switch self {
        case .batterySaver: return 1.45
        case .balanced: return 1.0
        case .smooth: return 0.82
        }
    }

    func mediaPollingInterval(hasItem: Bool, isPlaying: Bool, sourcesEnabled: Bool) -> TimeInterval {
        guard sourcesEnabled else { return self == .batterySaver ? 24 : 12 }

        switch self {
        case .batterySaver:
            return isPlaying ? 8 : (hasItem ? 16 : 14)
        case .balanced:
            return isPlaying ? 4 : (hasItem ? 8 : 6)
        case .smooth:
            return isPlaying ? 2.5 : (hasItem ? 6 : 5)
        }
    }
}

struct ShortcutConfiguration: Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    static let `default` = ShortcutConfiguration(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(cmdKey | optionKey)
    )

    init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    init?(event: NSEvent) {
        let relevantFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let carbonModifiers = Self.carbonModifiers(from: relevantFlags)

        guard carbonModifiers != 0,
              Self.isSupported(carbonModifiers: carbonModifiers) else {
            return nil
        }

        self.init(keyCode: UInt32(event.keyCode), carbonModifiers: carbonModifiers)
    }

    var displayString: String {
        modifierSymbols + keyDisplayName
    }

    private var modifierSymbols: String {
        var parts: [String] = []

        if carbonModifiers & UInt32(controlKey) != 0 {
            parts.append("^")
        }

        if carbonModifiers & UInt32(optionKey) != 0 {
            parts.append("⌥")
        }

        if carbonModifiers & UInt32(shiftKey) != 0 {
            parts.append("⇧")
        }

        if carbonModifiers & UInt32(cmdKey) != 0 {
            parts.append("⌘")
        }

        return parts.joined()
    }

    private var keyDisplayName: String {
        switch keyCode {
        case UInt32(kVK_Space):
            return "Space"
        case UInt32(kVK_Return):
            return "Return"
        case UInt32(kVK_Escape):
            return "Escape"
        case 0:
            return "A"
        case 1:
            return "S"
        case 2:
            return "D"
        case 3:
            return "F"
        case 5:
            return "G"
        case 4:
            return "H"
        case 38:
            return "J"
        case 40:
            return "K"
        case 37:
            return "L"
        case 46:
            return "M"
        case 45:
            return "N"
        case 31:
            return "O"
        case 35:
            return "P"
        case 12:
            return "Q"
        case 15:
            return "R"
        case 17:
            return "T"
        case 32:
            return "U"
        case 9:
            return "V"
        case 13:
            return "W"
        case 7:
            return "X"
        case 16:
            return "Y"
        case 6:
            return "Z"
        case 18:
            return "1"
        case 19:
            return "2"
        case 20:
            return "3"
        case 21:
            return "4"
        case 23:
            return "5"
        case 22:
            return "6"
        case 26:
            return "7"
        case 28:
            return "8"
        case 25:
            return "9"
        case 29:
            return "0"
        default:
            return "Key \(keyCode)"
        }
    }

    private static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var modifiers: UInt32 = 0

        if flags.contains(.control) {
            modifiers |= UInt32(controlKey)
        }

        if flags.contains(.option) {
            modifiers |= UInt32(optionKey)
        }

        if flags.contains(.shift) {
            modifiers |= UInt32(shiftKey)
        }

        if flags.contains(.command) {
            modifiers |= UInt32(cmdKey)
        }

        return modifiers
    }

    private static func isSupported(carbonModifiers: UInt32) -> Bool {
        let hasCommand = carbonModifiers & UInt32(cmdKey) != 0
        let hasControl = carbonModifiers & UInt32(controlKey) != 0

        // Avoid option-only or shift-only shortcuts. They collide with normal typing
        // and are unreliable as app-wide/global shortcuts on macOS.
        return hasCommand || hasControl
    }
}

@MainActor
final class AppSettingsStore: ObservableObject {
    @Published var accentTheme: AppAccentTheme {
        didSet {
            UserDefaults.standard.set(accentTheme.rawValue, forKey: Keys.accentTheme)
        }
    }

    @Published var quickAccessShortcut: ShortcutConfiguration {
        didSet {
            UserDefaults.standard.set(Int(quickAccessShortcut.keyCode), forKey: Keys.quickAccessKeyCode)
            UserDefaults.standard.set(Int(quickAccessShortcut.carbonModifiers), forKey: Keys.quickAccessModifiers)
        }
    }

    @Published var closeQuickAccessAfterLaunch: Bool {
        didSet {
            UserDefaults.standard.set(closeQuickAccessAfterLaunch, forKey: Keys.closeQuickAccessAfterLaunch)
        }
    }

    @Published var showSessionCaptureAlert: Bool {
        didSet {
            UserDefaults.standard.set(showSessionCaptureAlert, forKey: Keys.showSessionCaptureAlert)
        }
    }

    @Published var automaticallyDeleteCapturedSessions: Bool {
        didSet {
            UserDefaults.standard.set(automaticallyDeleteCapturedSessions, forKey: Keys.automaticallyDeleteCapturedSessions)
        }
    }

    @Published var capturedSessionRetentionDays: Int {
        didSet {
            if capturedSessionRetentionDays < 1 {
                capturedSessionRetentionDays = 1
                return
            }
            UserDefaults.standard.set(capturedSessionRetentionDays, forKey: Keys.capturedSessionRetentionDays)
        }
    }

    @Published var betaUpdateDirectoryPath: String {
        didSet {
            UserDefaults.standard.set(betaUpdateDirectoryPath, forKey: Keys.betaUpdateDirectoryPath)
        }
    }

    @Published var hasCompletedOnboarding: Bool {
        didSet {
            UserDefaults.standard.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding)
        }
    }

    @Published var playOnboardingSound: Bool {
        didSet {
            UserDefaults.standard.set(playOnboardingSound, forKey: Keys.playOnboardingSound)
        }
    }

    @Published var showAppleMusicInNotch: Bool {
        didSet {
            UserDefaults.standard.set(showAppleMusicInNotch, forKey: Keys.showAppleMusicInNotch)
        }
    }

    @Published var showSpotifyInNotch: Bool {
        didSet {
            UserDefaults.standard.set(showSpotifyInNotch, forKey: Keys.showSpotifyInNotch)
        }
    }

    @Published var showQuranInNotch: Bool {
        didSet {
            UserDefaults.standard.set(showQuranInNotch, forKey: Keys.showQuranInNotch)
        }
    }

    @Published var showFocusStatusInNotch: Bool {
        didSet {
            UserDefaults.standard.set(showFocusStatusInNotch, forKey: Keys.showFocusStatusInNotch)
        }
    }

    @Published var performanceMode: AppPerformanceMode {
        didSet {
            UserDefaults.standard.set(performanceMode.rawValue, forKey: Keys.performanceMode)
        }
    }

    var sessionRetentionDays: Int? {
        automaticallyDeleteCapturedSessions ? capturedSessionRetentionDays : nil
    }

    init() {
        let defaults = UserDefaults.standard

        if let storedTheme = defaults.string(forKey: Keys.accentTheme),
           let parsedTheme = AppAccentTheme(rawValue: storedTheme) {
            accentTheme = parsedTheme
        } else {
            accentTheme = .angelicWhite
        }

        let storedKeyCode = defaults.object(forKey: Keys.quickAccessKeyCode) as? Int
        let storedModifiers = defaults.object(forKey: Keys.quickAccessModifiers) as? Int

        if let storedKeyCode, let storedModifiers {
            quickAccessShortcut = ShortcutConfiguration(
                keyCode: UInt32(storedKeyCode),
                carbonModifiers: UInt32(storedModifiers)
            )
        } else {
            quickAccessShortcut = .default
        }

        if defaults.object(forKey: Keys.closeQuickAccessAfterLaunch) == nil {
            closeQuickAccessAfterLaunch = true
        } else {
            closeQuickAccessAfterLaunch = defaults.bool(forKey: Keys.closeQuickAccessAfterLaunch)
        }

        if defaults.object(forKey: Keys.showSessionCaptureAlert) == nil {
            showSessionCaptureAlert = true
        } else {
            showSessionCaptureAlert = defaults.bool(forKey: Keys.showSessionCaptureAlert)
        }

        if defaults.object(forKey: Keys.automaticallyDeleteCapturedSessions) == nil {
            automaticallyDeleteCapturedSessions = true
        } else {
            automaticallyDeleteCapturedSessions = defaults.bool(forKey: Keys.automaticallyDeleteCapturedSessions)
        }

        if let storedRetentionDays = defaults.object(forKey: Keys.capturedSessionRetentionDays) as? Int,
           storedRetentionDays > 0 {
            capturedSessionRetentionDays = storedRetentionDays
        } else {
            capturedSessionRetentionDays = 3
        }

        if let storedDirectoryPath = defaults.string(forKey: Keys.betaUpdateDirectoryPath),
           !storedDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            betaUpdateDirectoryPath = Self.resolveBetaUpdateDirectoryPath(from: storedDirectoryPath)
        } else {
            betaUpdateDirectoryPath = Self.defaultBetaUpdateDirectoryPath()
        }

        if defaults.object(forKey: Keys.hasCompletedOnboarding) == nil {
            hasCompletedOnboarding = false
        } else {
            hasCompletedOnboarding = defaults.bool(forKey: Keys.hasCompletedOnboarding)
        }

        if defaults.object(forKey: Keys.playOnboardingSound) == nil {
            playOnboardingSound = true
        } else {
            playOnboardingSound = defaults.bool(forKey: Keys.playOnboardingSound)
        }

        if defaults.object(forKey: Keys.showAppleMusicInNotch) == nil {
            showAppleMusicInNotch = true
        } else {
            showAppleMusicInNotch = defaults.bool(forKey: Keys.showAppleMusicInNotch)
        }

        if defaults.object(forKey: Keys.showSpotifyInNotch) == nil {
            showSpotifyInNotch = true
        } else {
            showSpotifyInNotch = defaults.bool(forKey: Keys.showSpotifyInNotch)
        }

        if defaults.object(forKey: Keys.showQuranInNotch) == nil {
            showQuranInNotch = true
        } else {
            showQuranInNotch = defaults.bool(forKey: Keys.showQuranInNotch)
        }

        if defaults.object(forKey: Keys.showFocusStatusInNotch) == nil {
            showFocusStatusInNotch = true
        } else {
            showFocusStatusInNotch = defaults.bool(forKey: Keys.showFocusStatusInNotch)
        }

        if let storedMode = defaults.string(forKey: Keys.performanceMode),
           let parsedMode = AppPerformanceMode(rawValue: storedMode) {
            performanceMode = parsedMode
        } else {
            performanceMode = .balanced
        }
    }

    var shouldShowOnboarding: Bool {
        !hasCompletedOnboarding
    }

    func completeOnboarding() {
        hasCompletedOnboarding = true
    }

    private static func defaultBetaUpdateDirectoryPath() -> String {
        let fileManager = FileManager.default
        let candidates = [
            fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Documents/NewProject/dist", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Documents/New project/dist", isDirectory: true)
        ]

        for candidate in candidates where fileManager.fileExists(atPath: candidate.path) {
            return candidate.path
        }

        return candidates[0].path
    }

    private static func resolveBetaUpdateDirectoryPath(from storedPath: String) -> String {
        let trimmedPath = storedPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            return defaultBetaUpdateDirectoryPath()
        }

        let fileManager = FileManager.default
        let standardizedStoredPath = URL(fileURLWithPath: trimmedPath).standardizedFileURL.path
        let legacyPath = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/New project/dist", isDirectory: true)
            .standardizedFileURL.path
        let mergedPath = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/NewProject/dist", isDirectory: true)
            .standardizedFileURL.path

        if standardizedStoredPath == legacyPath,
           fileManager.fileExists(atPath: mergedPath) {
            return mergedPath
        }

        return standardizedStoredPath
    }
}

private enum Keys {
    static let accentTheme = "accentTheme"
    static let quickAccessKeyCode = "quickAccessKeyCode"
    static let quickAccessModifiers = "quickAccessModifiers"
    static let closeQuickAccessAfterLaunch = "closeQuickAccessAfterLaunch"
    static let showSessionCaptureAlert = "showSessionCaptureAlert"
    static let automaticallyDeleteCapturedSessions = "automaticallyDeleteCapturedSessions"
    static let capturedSessionRetentionDays = "capturedSessionRetentionDays"
    static let betaUpdateDirectoryPath = "betaUpdateDirectoryPath"
    static let hasCompletedOnboarding = "hasCompletedOnboarding"
    static let playOnboardingSound = "playOnboardingSound"
    static let showAppleMusicInNotch = "showAppleMusicInNotch"
    static let showSpotifyInNotch = "showSpotifyInNotch"
    static let showQuranInNotch = "showQuranInNotch"
    static let showFocusStatusInNotch = "showFocusStatusInNotch"
    static let performanceMode = "performanceMode"
}
