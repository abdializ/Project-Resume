import AppKit
import ApplicationServices
import CoreAudio
import Darwin
import Foundation
import ImageIO
import OSLog
import SQLite3
import UniformTypeIdentifiers

struct NowPlayingItem: Equatable, Sendable {
    enum Source: String, Sendable, Hashable {
        case music
        case spotify
        case quran
        case quranPro

        var displayName: String {
            switch self {
            case .music: return "Music"
            case .spotify: return "Spotify"
            case .quran: return "Quran"
            case .quranPro: return "Quran Pro"
            }
        }
    }

    enum ArtworkSource: Equatable, Sendable {
        case music
        case remote(URL)
        case embedded(Data)
    }

    let source: Source
    let title: String
    let artist: String
    let album: String
    let position: TimeInterval
    let duration: TimeInterval
    let isPlaying: Bool
    let artworkSource: ArtworkSource?

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }
}

@MainActor
final class NowPlayingService: ObservableObject {
    nonisolated private static let logger = Logger(
        subsystem: "app-practice.Project-Resume",
        category: "NowPlaying"
    )

    @Published private(set) var item: NowPlayingItem?
    @Published private(set) var artwork: NSImage?

    private var pollingTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var artworkIdentity: String?
    private var quranActivityMonitor: QuranPlaybackActivityMonitor?
    private var enabledSources: Set<NowPlayingItem.Source> = [
        .music,
        .spotify,
        .quran,
        .quranPro
    ]
    private var performanceMode: AppPerformanceMode = .balanced

    init() {
        startPolling()
        startQuranActivityMonitoring()
    }

    deinit {
        pollingTask?.cancel()
        refreshTask?.cancel()
        artworkTask?.cancel()
    }

    func refresh() {
        let enabledSources = enabledSources
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            let item = await Task.detached(priority: .utility) {
                autoreleasepool {
                    Self.readNowPlayingItem(enabledSources: enabledSources)
                }
            }.value
            guard !Task.isCancelled else { return }
            self?.publish(item)
        }
    }

    func updateSourcePreferences(
        includeAppleMusic: Bool,
        includeSpotify: Bool,
        includeQuran: Bool
    ) {
        var sources = Set<NowPlayingItem.Source>()
        if includeAppleMusic { sources.insert(.music) }
        if includeSpotify { sources.insert(.spotify) }
        if includeQuran {
            sources.insert(.quran)
            sources.insert(.quranPro)
        }

        guard sources != enabledSources else { return }
        enabledSources = sources
        if includeQuran {
            startQuranActivityMonitoring()
        } else {
            quranActivityMonitor = nil
        }
        refresh()
    }

    /// Quran's verses can be shorter than the energy-saving media polling
    /// interval. Watch its existing local playback log so play/stop and ayah
    /// updates reach the notch immediately without adding a fast timer.
    private func startQuranActivityMonitoring() {
        guard enabledSources.contains(.quran), quranActivityMonitor == nil,
              let logURL = QuranPlaybackLogReader.shared.logURLForMonitoring() else {
            return
        }

        quranActivityMonitor = QuranPlaybackActivityMonitor(
            logURL: logURL,
            changeHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.enabledSources.contains(.quran) else { return }
                    self.refresh()
                }
            },
            rotationHandler: { [weak self] in
                QuranPlaybackLogReader.shared.refreshLogSelection()
                Task { @MainActor [weak self] in
                    guard let self, self.enabledSources.contains(.quran) else { return }
                    // Reattach the file watcher to Quran's newly-created log.
                    self.quranActivityMonitor = nil
                    self.startQuranActivityMonitoring()
                    self.refresh()
                }
            }
        )
    }

    func updatePerformanceMode(_ mode: AppPerformanceMode) {
        guard performanceMode != mode else { return }
        performanceMode = mode
        startPolling()
    }

    func togglePlayback() {
        runCommand("playpause")
    }

    func nextTrack() {
        runCommand("next track")
    }

    func previousTrack() {
        runCommand("previous track")
    }

    func retryArtwork() {
        guard let item else { return }
        artworkIdentity = nil
        publish(item)
    }

    func seek(to position: TimeInterval) {
        guard let item else { return }

        let boundedPosition = min(max(position, 0), item.duration)
        let formattedPosition = String(
            format: "%.3f",
            locale: Locale(identifier: "en_US_POSIX"),
            boundedPosition
        )

        Task.detached(priority: .userInitiated) {
            switch item.source {
            case .music, .spotify:
                let application = item.source == .music ? "Music" : "Spotify"
                _ = Self.runAppleScript(
                    "tell application \"\(application)\" to set player position to \(formattedPosition)"
                )
            case .quran, .quranPro:
                MediaRemoteBridge.shared.setElapsedTime(boundedPosition)
            }
        }

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            self?.refresh()
        }
    }

    private func startPolling() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                let enabledSources = self?.enabledSources ?? []
                let item = await Task.detached(priority: .utility) {
                    autoreleasepool {
                        Self.readNowPlayingItem(enabledSources: enabledSources)
                    }
                }.value

                guard !Task.isCancelled else { return }
                self?.publish(item)

                // AppleScript wakes both this app and the target music app.
                // Poll responsively while audio is moving, then back off when
                // paused, stopped, or all sources are disabled.
                let interval = self?.performanceMode.mediaPollingInterval(
                    hasItem: item != nil,
                    isPlaying: item?.isPlaying == true,
                    sourcesEnabled: !enabledSources.isEmpty
                ) ?? 8
                try? await Task.sleep(
                    nanoseconds: UInt64(interval * 1_000_000_000)
                )
            }
        }
    }

    private func runCommand(_ command: String) {
        guard let source = item?.source else { return }

        Task.detached(priority: .userInitiated) {
            switch source {
            case .music, .spotify:
                let application = source == .music ? "Music" : "Spotify"
                _ = Self.runAppleScript("tell application \"\(application)\" to \(command)")
            case .quran:
                let mediaRemoteCommand: Int32
                switch command {
                case "playpause": mediaRemoteCommand = 2
                case "next track": mediaRemoteCommand = 4
                case "previous track": mediaRemoteCommand = 5
                default: return
                }
                MediaRemoteBridge.shared.send(command: mediaRemoteCommand)
            case .quranPro:
                guard let control = QuranProRemoteController.Control(command: command) else {
                    return
                }
                QuranProRemoteController.press(control)
            }
        }

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            self?.refresh()
        }
    }

    nonisolated private static func readNowPlayingItem(
        enabledSources: Set<NowPlayingItem.Source>
    ) -> NowPlayingItem? {
        let quranEnabled = enabledSources.contains(.quran) || enabledSources.contains(.quranPro)
        let quranSnapshot = quranEnabled ? MediaRemoteBridge.shared.quranSnapshot() : nil
        if let quranSnapshot,
           enabledSources.contains(quranSnapshot.source),
           quranSnapshot.isPlaying {
            return item(from: quranSnapshot)
        }

        let shouldQueryMusic = enabledSources.contains(.music)
            && !NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.Music"
            ).isEmpty
        let shouldQuerySpotify = enabledSources.contains(.spotify)
            && !NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.spotify.client"
            ).isEmpty

        // Compiling and executing AppleScript has measurable cost even when
        // its target is closed. Skip it entirely unless a supported player is
        // actually running.
        guard shouldQueryMusic || shouldQuerySpotify else {
            guard let snapshot = quranSnapshot,
                  enabledSources.contains(snapshot.source) else {
                return nil
            }
            return item(from: snapshot)
        }

        let script = """
        set AppleScript's text item delimiters to "|||"

        if \(shouldQueryMusic ? "true" : "false") and application "Music" is running then
            try
                tell application "Music"
                    set currentState to player state
                    if currentState is playing or currentState is paused then
                        return "music|||" & name of current track & "|||" & artist of current track & "|||" & album of current track & "|||" & player position & "|||" & duration of current track & "|||" & (currentState as text)
                    end if
                end tell
            end try
        end if

        if \(shouldQuerySpotify ? "true" : "false") and application "Spotify" is running then
            try
                tell application "Spotify"
                    set currentState to player state
                    if currentState is playing or currentState is paused then
                        return "spotify|||" & name of current track & "|||" & artist of current track & "|||" & album of current track & "|||" & player position & "|||" & duration of current track & "|||" & (currentState as text) & "|||" & artwork url of current track
                    end if
                end tell
            end try
        end if

        return ""
        """

        if let result = runAppleScript(script), !result.isEmpty,
           let item = parseScriptResult(result) {
            return item
        }

        guard let snapshot = quranSnapshot,
              enabledSources.contains(snapshot.source) else {
            return nil
        }

        return item(from: snapshot)
    }

    nonisolated private static func item(from snapshot: MediaRemoteSnapshot) -> NowPlayingItem {
        return NowPlayingItem(
            source: snapshot.source,
            title: snapshot.title,
            artist: snapshot.artist,
            album: snapshot.album,
            position: snapshot.position,
            duration: snapshot.duration,
            isPlaying: snapshot.isPlaying,
            artworkSource: snapshot.artworkData.map(NowPlayingItem.ArtworkSource.embedded)
        )
    }

    nonisolated private static func parseScriptResult(_ result: String) -> NowPlayingItem? {
        let values = result.components(separatedBy: "|||")
        guard values.count >= 7,
              let source = NowPlayingItem.Source(rawValue: values[0]),
              let position = Double(values[4]),
              let duration = Double(values[5]) else {
            return nil
        }

        let artworkSource: NowPlayingItem.ArtworkSource?
        switch source {
        case .music:
            artworkSource = .music
        case .spotify:
            artworkSource = values.count > 7
                ? URL(string: values[7]).map(NowPlayingItem.ArtworkSource.remote)
                : nil
        case .quran, .quranPro:
            artworkSource = nil
        }

        return NowPlayingItem(
            source: source,
            title: values[1],
            artist: values[2],
            album: values[3],
            position: position,
            duration: source == .spotify ? duration / 1_000 : duration,
            isPlaying: values[6].lowercased() == "playing",
            artworkSource: artworkSource
        )
    }

    private func publish(_ newItem: NowPlayingItem?) {
        if enabledSources.contains(.quran), quranActivityMonitor == nil {
            startQuranActivityMonitoring()
        }
        let newArtworkIdentity = newItem.map(artworkIdentity(for:))
        let shouldLoadArtwork = newArtworkIdentity != artworkIdentity

        item = newItem
        guard shouldLoadArtwork else { return }

        artworkIdentity = newArtworkIdentity
        artworkTask?.cancel()
        artwork = nil

        guard let source = newItem?.artworkSource,
              let newArtworkIdentity else {
            return
        }

        artworkTask = Task { [weak self] in
            let data = await Task.detached(priority: .utility) {
                autoreleasepool {
                    Self.loadArtworkData(for: source).flatMap(Self.thumbnailData(from:))
                }
            }.value

            guard !Task.isCancelled,
                  self?.artworkIdentity == newArtworkIdentity else {
                return
            }

            guard let image = data.flatMap(NSImage.init(data:)) else {
                // Music can briefly report a new track before its artwork bytes
                // are ready. Clear the request identity so the next poll retries.
                Self.logger.error("Now Playing artwork could not be decoded; retrying")
                self?.artworkIdentity = nil
                return
            }

            self?.artwork = image
            Self.logger.notice("Now Playing artwork published")
        }
    }

    private func artworkIdentity(for item: NowPlayingItem) -> String {
        "\(item.source.rawValue)|\(item.title)|\(item.artist)|\(item.album)|\(item.artworkSource != nil)"
    }

    nonisolated private static func loadArtworkData(
        for source: NowPlayingItem.ArtworkSource
    ) -> Data? {
        switch source {
        case .music:
            return loadMusicArtworkData()
        case .remote(let url):
            return try? Data(contentsOf: url)
        case .embedded(let data):
            return data
        }
    }

    nonisolated private static func loadMusicArtworkData() -> Data? {
        let script = """
        try
            tell application "Music"
                if (count of artworks of current track) is 0 then return ""
                return raw data of artwork 1 of current track
            end tell
        on error
            return ""
        end try
        """

        guard let appleScript = NSAppleScript(source: script) else {
            return nil
        }

        var error: NSDictionary?
        let data = appleScript.executeAndReturnError(&error).data
        if let error {
            logger.error("Music artwork read failed: \(String(describing: error), privacy: .public)")
        }
        return error == nil && !data.isEmpty ? data : nil
    }

    /// Re-encodes oversized cover art at a display-appropriate resolution so a
    /// single high-resolution track image cannot consume tens of megabytes.
    nonisolated private static func thumbnailData(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            // The largest in-app rendering is 96pt. A 256px thumbnail covers
            // Retina output without retaining a multi-megabyte decoded image.
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) else {
            return nil
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        CGImageDestinationAddImage(destination, thumbnail, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    @discardableResult
    nonisolated private static func runAppleScript(_ source: String) -> String? {
        guard let script = NSAppleScript(source: source) else {
            return nil
        }

        var error: NSDictionary?
        return script.executeAndReturnError(&error).stringValue
    }
}

/// Quran Pro exposes playback buttons through its Catalyst accessibility tree,
/// but it does not register a macOS Now Playing session. Pressing those native
/// controls on demand keeps the notch buttons reliable without another timer,
/// background observer, or retained reference to Quran Pro's UI.
private enum QuranProRemoteController {
    enum Control {
        case playPause
        case next
        case previous

        init?(command: String) {
            switch command {
            case "playpause": self = .playPause
            case "next track": self = .next
            case "previous track": self = .previous
            default: return nil
            }
        }

        var accessibilityDescriptions: [String] {
            switch self {
            case .playPause:
                return ["Play Pause Button"]
            case .next:
                return ["Next Button", "Skip Forward Button"]
            case .previous:
                return ["Back Button", "Skip Backward Button"]
            }
        }
    }

    private static let bundleIdentifier = "QuanticApps.Quran"
    private static let maximumElementsToInspect = 600

    @discardableResult
    static func press(_ control: Control) -> Bool {
        let promptOptions = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(promptOptions),
              let processIdentifier = NSRunningApplication.runningApplications(
                  withBundleIdentifier: bundleIdentifier
              ).first?.processIdentifier else {
            return false
        }

        var elements = [AXUIElementCreateApplication(processIdentifier)]
        var currentIndex = 0

        while currentIndex < elements.count,
              currentIndex < maximumElementsToInspect {
            let element = elements[currentIndex]
            currentIndex += 1

            if let description = stringAttribute(kAXDescriptionAttribute, of: element),
               control.accessibilityDescriptions.contains(description),
               AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
                return true
            }

            elements.append(contentsOf: children(of: element))
        }
        return false
    }

    private static func stringAttribute(
        _ attribute: String,
        of element: AXUIElement
    ) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute as CFString,
            &value
        ) == .success else {
            return nil
        }
        return value as? String
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXChildrenAttribute as CFString,
            &value
        ) == .success else {
            return []
        }
        return value as? [AXUIElement] ?? []
    }
}

private struct MediaRemoteSnapshot: Sendable {
    let source: NowPlayingItem.Source
    let title: String
    let artist: String
    let album: String
    let position: TimeInterval
    let duration: TimeInterval
    let isPlaying: Bool
    let artworkData: Data?
}

/// Reads the system-wide Now Playing session used by macOS media keys. Quran is
/// a Mac-distributed iPad app and publishes through MPNowPlayingInfoCenter rather
/// than an AppleScript dictionary, so this bridge is intentionally isolated and
/// loaded dynamically. If the private system service changes or is unavailable,
/// it simply returns no item instead of affecting the rest of the app.
private final class MediaRemoteBridge: @unchecked Sendable {
    static let shared = MediaRemoteBridge()

    private static let supportedQuranBundleIdentifiers: Set<String> = [
        "com.quran.ios"
    ]

    private typealias InfoCompletion = @convention(block) (CFDictionary?) -> Void
    private typealias InfoFunction = @convention(c) (
        DispatchQueue,
        @escaping InfoCompletion
    ) -> Void
    private typealias StringCompletion = @convention(block) (CFString?) -> Void
    private typealias StringFunction = @convention(c) (
        DispatchQueue,
        @escaping StringCompletion
    ) -> Void
    private typealias SendCommandFunction = @convention(c) (Int32, CFDictionary?) -> Bool
    private typealias SetElapsedTimeFunction = @convention(c) (Double) -> Void

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var info: [String: Any]?
        private var bundleIdentifier: String?

        func setInfo(_ value: CFDictionary?) {
            lock.lock()
            info = value as? [String: Any]
            lock.unlock()
        }

        func setBundleIdentifier(_ value: CFString?) {
            lock.lock()
            bundleIdentifier = value as String?
            lock.unlock()
        }

        func values() -> ([String: Any]?, String?) {
            lock.lock()
            defer { lock.unlock() }
            return (info, bundleIdentifier)
        }
    }

    private let handle: UnsafeMutableRawPointer?
    private let getInfo: InfoFunction?
    private let getDisplayID: StringFunction?
    private let sendCommandFunction: SendCommandFunction?
    private let setElapsedTimeFunction: SetElapsedTimeFunction?

    private init() {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL)
        getInfo = Self.function(named: "MRMediaRemoteGetNowPlayingInfo", in: handle)
        getDisplayID = Self.function(
            named: "MRMediaRemoteGetNowPlayingApplicationDisplayID",
            in: handle
        )
        sendCommandFunction = Self.function(named: "MRMediaRemoteSendCommand", in: handle)
        setElapsedTimeFunction = Self.function(named: "MRMediaRemoteSetElapsedTime", in: handle)
    }

    deinit {
        if let handle {
            dlclose(handle)
        }
    }

    func quranSnapshot() -> MediaRemoteSnapshot? {
        // Quran Pro does not register with MediaRemote. Check its native audio
        // process first so active Quran Pro playback avoids two private-
        // framework callbacks and their half-second timeout on every poll.
        let quranProSnapshot = QuranProPlaybackReader.shared.snapshot()
        if quranProSnapshot?.isPlaying == true {
            return quranProSnapshot
        }

        if let snapshot = systemQuranSnapshot() {
            return snapshot
        }
        return quranProSnapshot ?? QuranPlaybackLogReader.shared.snapshot()
    }

    private func systemQuranSnapshot() -> MediaRemoteSnapshot? {
        guard let getInfo, let getDisplayID else { return nil }
        guard Self.supportedQuranBundleIdentifiers.contains(where: { bundleIdentifier in
            !NSRunningApplication.runningApplications(
                withBundleIdentifier: bundleIdentifier
            ).isEmpty
        }) else {
            return nil
        }

        let result = ResultBox()
        let group = DispatchGroup()
        let callbackQueue = DispatchQueue.global(qos: .utility)

        group.enter()
        getInfo(callbackQueue) { value in
            result.setInfo(value)
            group.leave()
        }

        group.enter()
        getDisplayID(callbackQueue) { value in
            result.setBundleIdentifier(value)
            group.leave()
        }

        guard group.wait(timeout: .now() + 0.5) == .success else { return nil }
        let (possibleInfo, bundleIdentifier) = result.values()
        guard let bundleIdentifier,
              Self.supportedQuranBundleIdentifiers.contains(bundleIdentifier),
              let info = possibleInfo,
              !info.isEmpty else {
            return nil
        }

        let title = stringValue("kMRMediaRemoteNowPlayingInfoTitle", in: info) ?? "Quran"
        let artist = stringValue("kMRMediaRemoteNowPlayingInfoArtist", in: info) ?? "Quran"
        let album = stringValue("kMRMediaRemoteNowPlayingInfoAlbum", in: info) ?? ""
        let duration = numberValue("kMRMediaRemoteNowPlayingInfoDuration", in: info)
        let position = numberValue("kMRMediaRemoteNowPlayingInfoElapsedTime", in: info)
        let playbackRate = numberValue("kMRMediaRemoteNowPlayingInfoPlaybackRate", in: info)
        let artwork = info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data

        return MediaRemoteSnapshot(
            source: bundleIdentifier == "QuanticApps.Quran" ? .quranPro : .quran,
            title: title,
            artist: artist,
            album: album,
            position: position,
            duration: duration,
            isPlaying: playbackRate > 0,
            artworkData: artwork
        )
    }

    func send(command: Int32) {
        _ = sendCommandFunction?(command, nil)
    }

    func setElapsedTime(_ value: TimeInterval) {
        setElapsedTimeFunction?(value)
    }

    private func stringValue(_ key: String, in info: [String: Any]) -> String? {
        (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
    }

    private func numberValue(_ key: String, in info: [String: Any]) -> Double {
        (info[key] as? NSNumber)?.doubleValue ?? 0
    }

    private static func function<T>(
        named symbol: String,
        in handle: UnsafeMutableRawPointer?
    ) -> T? {
        guard let handle, let pointer = dlsym(handle, symbol) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}

/// Quran Pro keeps its own audio player instead of registering a macOS Now
/// Playing session. Read the process's one open recitation file and Core Audio
/// output state during the service's existing low-frequency poll. This avoids
/// screen capture, Accessibility polling, and additional repeating timers.
private final class QuranProPlaybackReader: @unchecked Sendable {
    static let shared = QuranProPlaybackReader()

    private struct OpenAudioFile {
        let path: String
        let size: Int64
    }

    private struct Track {
        let surahNumber: Int
        let reciterIdentifier: String
        let reciter: String
    }

    private struct ReciterDetails {
        let name: String
        let portraitData: Data?
    }

    private struct PlaybackClock {
        var path: String?
        var elapsed: TimeInterval = 0
        var resumedAt: Date?
        var isPlaying = false
    }

    private let lock = NSLock()
    private var playbackClock = PlaybackClock()
    private var surahNames: [Int: String] = [:]
    private var repositoryByLocalPath: [String: String] = [:]
    private var repositoryModificationDate: Date?
    // Only the current reciter is needed. Keeping every portrait encountered
    // made memory grow throughout long listening sessions.
    private var cachedReciterDetails: (identifiers: Set<String>, details: ReciterDetails)?

    private init() {}

    func snapshot() -> MediaRemoteSnapshot? {
        lock.lock()
        defer { lock.unlock() }

        guard let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: "QuanticApps.Quran"
        ).first,
        let audioFile = Self.openAudioFile(for: app.processIdentifier),
        let track = resolveTrack(for: audioFile.path) else {
            playbackClock = PlaybackClock()
            return nil
        }

        if surahNames.isEmpty {
            loadSurahNames(from: app.bundleURL)
        }

        let isPlaying = Self.isProducingAudio(processIdentifier: app.processIdentifier)
        let now = Date()
        updateClock(path: audioFile.path, isPlaying: isPlaying, at: now)

        // Quran Pro's recitation downloads are 80 kbps MP3 files. The vnode
        // size remains available even when its temporary cache path has been
        // unlinked, so this gives a stable duration without opening the media.
        let duration = max(1, TimeInterval(audioFile.size) / 10_000)
        let movingElapsed = playbackClock.resumedAt.map { now.timeIntervalSince($0) } ?? 0
        let position = min(duration, max(0, playbackClock.elapsed + movingElapsed))
        let title = surahNames[track.surahNumber] ?? "Surah \(track.surahNumber)"
        let reciterDetails = loadReciterDetails(for: track.reciterIdentifier)

        return MediaRemoteSnapshot(
            source: .quranPro,
            title: title,
            artist: reciterDetails?.name ?? track.reciter,
            album: "Quran Pro",
            position: position,
            duration: duration,
            isPlaying: isPlaying,
            artworkData: reciterDetails?.portraitData
        )
    }

    private func updateClock(path: String, isPlaying: Bool, at date: Date) {
        guard playbackClock.path == path else {
            playbackClock = PlaybackClock(
                path: path,
                elapsed: 0,
                resumedAt: isPlaying ? date : nil,
                isPlaying: isPlaying
            )
            return
        }

        if playbackClock.isPlaying, !isPlaying, let resumedAt = playbackClock.resumedAt {
            playbackClock.elapsed += date.timeIntervalSince(resumedAt)
            playbackClock.resumedAt = nil
        } else if !playbackClock.isPlaying, isPlaying {
            playbackClock.resumedAt = date
        }
        playbackClock.isPlaying = isPlaying
    }

    private func resolveTrack(for localPath: String) -> Track? {
        let localURL = URL(fileURLWithPath: localPath)
        if localURL.pathExtension.lowercased() == "mp3",
           let surah = Int(localURL.deletingPathExtension().lastPathComponent) {
            return Track(
                surahNumber: surah,
                reciterIdentifier: localURL.deletingLastPathComponent().lastPathComponent,
                reciter: Self.reciterName(from: localURL.deletingLastPathComponent().lastPathComponent)
            )
        }

        refreshRepositoryMappingIfNeeded()
        guard let remotePath = repositoryByLocalPath[localPath],
              let remoteURL = URL(string: remotePath),
              let surah = Int(remoteURL.deletingPathExtension().lastPathComponent) else {
            return nil
        }
        return Track(
            surahNumber: surah,
            reciterIdentifier: remoteURL.deletingLastPathComponent().lastPathComponent,
            reciter: Self.reciterName(from: remoteURL.deletingLastPathComponent().lastPathComponent)
        )
    }

    private func loadReciterDetails(for identifier: String) -> ReciterDetails? {
        let normalizedIdentifier = identifier.lowercased()
        if let cachedReciterDetails,
           cachedReciterDetails.identifiers.contains(normalizedIdentifier) {
            return cachedReciterDetails.details
        }

        let cacheDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/QuanticApps.Quran/Data/Library/Caches/QuanticApps.Quran")
        let databaseURL = cacheDirectory.appendingPathComponent("Cache.db")
        var database: OpaquePointer?
        guard sqlite3_open_v2(
            databaseURL.path,
            &database,
            SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX,
            nil
        ) == SQLITE_OK,
        let database else {
            if let database { sqlite3_close(database) }
            return nil
        }
        defer { sqlite3_close(database) }

        let responseFiles = Self.cachedResponseFiles(in: database)
        for (requestURL, cacheKey) in responseFiles
            where requestURL.localizedCaseInsensitiveContains("/reciters/") {
            let metadataURL = cacheDirectory
                .appendingPathComponent("fsCachedData")
                .appendingPathComponent(cacheKey)
            guard let data = try? Data(contentsOf: metadataURL),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let reciter = root["reciter"] as? [String: Any] else {
                continue
            }

            let guid = (reciter["Guid"] as? String)?.lowercased()
            let label = (reciter["RecitorLabel"] as? String)?.lowercased()
            guard guid == normalizedIdentifier || label == normalizedIdentifier else {
                continue
            }

            let name = (reciter["TitleEN"] as? String)?.nilIfBlank
                ?? Self.reciterName(from: identifier)
            let portraitData: Data?
            if let imagePath = (reciter["image_url"] as? String)?.nilIfBlank,
               let imageCacheKey = responseFiles.first(where: { requestURL, _ in
                   requestURL.hasSuffix(imagePath)
               })?.value {
                portraitData = try? Data(
                    contentsOf: cacheDirectory
                        .appendingPathComponent("fsCachedData")
                        .appendingPathComponent(imageCacheKey)
                )
            } else {
                portraitData = nil
            }

            let details = ReciterDetails(name: name, portraitData: portraitData)
            cachedReciterDetails = (
                identifiers: Set([normalizedIdentifier, guid, label].compactMap { $0 }),
                details: details
            )
            return details
        }
        return nil
    }

    private static func cachedResponseFiles(in database: OpaquePointer) -> [String: String] {
        let query = """
        SELECT response.request_key, CAST(data.receiver_data AS TEXT)
        FROM cfurl_cache_response AS response
        JOIN cfurl_cache_receiver_data AS data ON data.entry_ID = response.entry_ID
        WHERE data.isDataOnFS = 1
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            if let statement { sqlite3_finalize(statement) }
            return [:]
        }
        defer { sqlite3_finalize(statement) }

        var result: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let requestBytes = sqlite3_column_text(statement, 0),
                  let cacheBytes = sqlite3_column_text(statement, 1) else {
                continue
            }
            result[String(cString: requestBytes)] = String(cString: cacheBytes)
        }
        return result
    }

    private func refreshRepositoryMappingIfNeeded() {
        let repositoryURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/QuanticApps.Quran/Data/tmp/MediaCache/diskcacherepository.plist")
        let modificationDate = (try? repositoryURL.resourceValues(
            forKeys: [.contentModificationDateKey]
        ).contentModificationDate) ?? nil

        guard repositoryByLocalPath.isEmpty || modificationDate != repositoryModificationDate else {
            return
        }
        repositoryModificationDate = modificationDate

        guard let repository = NSDictionary(contentsOf: repositoryURL) as? [String: Any],
              let remoteToLocal = repository["checkedinlist"] as? [String: String] else {
            repositoryByLocalPath = [:]
            return
        }
        repositoryByLocalPath = Dictionary(
            uniqueKeysWithValues: remoteToLocal.map { remote, local in (local, remote) }
        )
    }

    private func loadSurahNames(from bundleURL: URL?) {
        guard let catalogURL = bundleURL?
            .appendingPathComponent("Contents/Resources/reader-suras.json"),
        let data = try? Data(contentsOf: catalogURL),
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let suras = root["suras"] as? [[String: Any]] else {
            return
        }

        for surah in suras {
            guard let indexText = surah["index"] as? String,
                  let index = Int(indexText),
                  let names = surah["names"] as? [String: Any],
                  let name = names["transliteration"] as? String else {
                continue
            }
            surahNames[index] = name
        }
    }

    private static func reciterName(from identifier: String) -> String {
        guard UUID(uuidString: identifier) == nil else {
            return "Quran Pro Recitation"
        }
        let decoded = identifier.removingPercentEncoding ?? identifier
        let words = decoded
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        return words.isEmpty ? "Quran Pro Recitation" : words.joined(separator: " ").capitalized
    }

    private static func isProducingAudio(processIdentifier: pid_t) -> Bool {
        var listAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var byteCount: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddress,
            0,
            nil,
            &byteCount
        ) == noErr else {
            return false
        }

        var processObjects = [AudioObjectID](
            repeating: 0,
            count: Int(byteCount) / MemoryLayout<AudioObjectID>.size
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddress,
            0,
            nil,
            &byteCount,
            &processObjects
        ) == noErr else {
            return false
        }

        for object in processObjects {
            var pidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var objectPID: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(
                object,
                &pidAddress,
                0,
                nil,
                &pidSize,
                &objectPID
            ) == noErr,
            objectPID == processIdentifier else {
                continue
            }

            var runningAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var isRunning: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(
                object,
                &runningAddress,
                0,
                nil,
                &runningSize,
                &isRunning
            ) == noErr else {
                return false
            }
            return isRunning != 0
        }
        return false
    }

    private static func openAudioFile(for processIdentifier: pid_t) -> OpenAudioFile? {
        let requiredBytes = proc_pidinfo(
            processIdentifier,
            PROC_PIDLISTFDS,
            0,
            nil,
            0
        )
        guard requiredBytes > 0 else { return nil }

        var descriptors = [proc_fdinfo](
            repeating: proc_fdinfo(),
            count: Int(requiredBytes) / MemoryLayout<proc_fdinfo>.size
        )
        let bytesRead = descriptors.withUnsafeMutableBytes { buffer in
            proc_pidinfo(
                processIdentifier,
                PROC_PIDLISTFDS,
                0,
                buffer.baseAddress,
                Int32(buffer.count)
            )
        }
        guard bytesRead > 0 else { return nil }
        let descriptorCount = Int(bytesRead) / MemoryLayout<proc_fdinfo>.size

        var audioFiles: [OpenAudioFile] = []
        for descriptor in descriptors.prefix(descriptorCount) {
            guard descriptor.proc_fdtype == PROX_FDTYPE_VNODE else { continue }
            var pathInfo = vnode_fdinfowithpath()
            let pathInfoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(
                processIdentifier,
                descriptor.proc_fd,
                PROC_PIDFDVNODEPATHINFO,
                &pathInfo,
                pathInfoSize
            ) == pathInfoSize else {
                continue
            }

            let path = withUnsafePointer(to: &pathInfo.pvip.vip_path) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                    String(cString: $0)
                }
            }
            guard path.contains("/QuanticApps.Quran/Data/"),
                  path.contains("/MediaCache/CachedMedia-") || path.hasSuffix(".mp3") else {
                continue
            }
            audioFiles.append(
                OpenAudioFile(path: path, size: pathInfo.pvip.vip_vi.vi_stat.vst_size)
            )
        }
        return audioFiles.last
    }
}

/// Listens for Quran playback-log writes instead of burning CPU on a rapid
/// polling timer. The log contains playback metadata only; its contents are
/// still parsed incrementally by `QuranPlaybackLogReader`.
private final class QuranPlaybackActivityMonitor: @unchecked Sendable {
    private let fileSource: DispatchSourceFileSystemObject
    private let directorySource: DispatchSourceFileSystemObject

    init?(
        logURL: URL,
        changeHandler: @escaping @Sendable () -> Void,
        rotationHandler: @escaping @Sendable () -> Void
    ) {
        let fileDescriptor = open(logURL.path, O_EVTONLY)
        guard fileDescriptor >= 0 else { return nil }

        let directoryDescriptor = open(logURL.deletingLastPathComponent().path, O_EVTONLY)
        guard directoryDescriptor >= 0 else {
            close(fileDescriptor)
            return nil
        }

        let fileSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileDescriptor,
            eventMask: [.write, .extend, .rename, .delete],
            queue: DispatchQueue.global(qos: .utility)
        )
        fileSource.setEventHandler(handler: changeHandler)
        fileSource.setCancelHandler {
            close(fileDescriptor)
        }

        // Quran rotates its log around 1 MB without deleting the old file.
        // Directory writes let us notice the new file and move the watcher.
        let directorySource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: directoryDescriptor,
            eventMask: [.write, .rename, .delete],
            queue: DispatchQueue.global(qos: .utility)
        )
        directorySource.setEventHandler(handler: rotationHandler)
        directorySource.setCancelHandler {
            close(directoryDescriptor)
        }

        self.fileSource = fileSource
        self.directorySource = directorySource
        fileSource.resume()
        directorySource.resume()
    }

    deinit {
        fileSource.cancel()
        directorySource.cancel()
    }
}

/// Quran's iPad-on-Mac build writes compact playback lifecycle events to its
/// own rotating log even on macOS releases where the global MediaRemote session
/// is blank. This reader opens only the newest log, consumes newly appended
/// bytes, and caches the parsed state; it does not repeatedly scan or reread the
/// file while playback is unchanged.
private final class QuranPlaybackLogReader: @unchecked Sendable {
    static let shared = QuranPlaybackLogReader()

    private struct PlaybackState {
        var surah = 0
        var ayah = 0
        var reciterID: Int?
        var isPlaying = false
        var isStopped = true
    }

    private let lock = NSLock()
    private let fileManager = FileManager.default
    private var logURL: URL?
    private var lastFileSize: UInt64 = 0
    private var state = PlaybackState()
    private var surahNames: [Int: String] = [:]
    private var reciterNames: [Int: String] = [:]
    private var iconData: Data?
    private var catalogsLoaded = false

    private init() {}

    func logURLForMonitoring() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return resolveLogURL(forceSearch: true)
    }

    func refreshLogSelection() {
        lock.lock()
        defer { lock.unlock() }
        _ = resolveLogURL(forceSearch: true)
    }

    func snapshot() -> MediaRemoteSnapshot? {
        lock.lock()
        defer { lock.unlock() }

        guard let quranApp = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.quran.ios"
        ).first else {
            state = PlaybackState()
            return nil
        }

        if !catalogsLoaded {
            loadCatalogs(from: quranApp.bundleURL)
            catalogsLoaded = true
        }

        guard let currentLogURL = resolveLogURL(),
              updateState(from: currentLogURL),
              !state.isStopped,
              state.surah > 0,
              state.ayah > 0 else {
            return nil
        }

        let surahName = surahNames[state.surah] ?? "Surah \(state.surah)"
        let reciter = state.reciterID.flatMap { reciterNames[$0] } ?? "Quran Recitation"
        let ayahCount = Self.ayahCounts[safe: state.surah - 1] ?? state.ayah

        return MediaRemoteSnapshot(
            source: .quran,
            title: surahName,
            artist: reciter,
            album: "Ayah \(state.ayah) of \(ayahCount)",
            position: TimeInterval(state.ayah),
            duration: TimeInterval(max(ayahCount, state.ayah)),
            isPlaying: state.isPlaying,
            artworkData: iconData
        )
    }

    private func resolveLogURL(forceSearch: Bool = false) -> URL? {
        if !forceSearch, let logURL, fileManager.fileExists(atPath: logURL.path) {
            return logURL
        }

        let cachedPath = UserDefaults.standard.string(forKey: "quranPlaybackLogPath")
        if !forceSearch, let cachedPath, fileManager.fileExists(atPath: cachedPath) {
            let cachedURL = URL(fileURLWithPath: cachedPath)
            logURL = cachedURL
            return cachedURL
        }

        let containers = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers", isDirectory: true)
        guard let containerURLs = try? fileManager.contentsOfDirectory(
            at: containers,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var candidates: [URL] = []
        for containerURL in containerURLs {
            let logsURL = containerURL.appendingPathComponent(
                "Data/Library/Caches/Logs",
                isDirectory: true
            )
            guard let contents = try? fileManager.contentsOfDirectory(
                at: logsURL,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            candidates.append(contentsOf: contents.filter {
                $0.lastPathComponent.hasPrefix("com.quran.ios ") &&
                    $0.pathExtension == "log"
            })
        }

        let newest = candidates.max { lhs, rhs in
            let leftDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            let rightDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            return leftDate < rightDate
        }
        guard let newest else { return nil }

        if newest != logURL {
            lastFileSize = 0
            state = PlaybackState()
        }
        logURL = newest
        UserDefaults.standard.set(newest.path, forKey: "quranPlaybackLogPath")
        return newest
    }

    private func updateState(from url: URL) -> Bool {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let fileSize = (attributes[.size] as? NSNumber)?.uint64Value else {
            return false
        }

        guard fileSize != lastFileSize else { return true }
        let maximumInitialRead: UInt64 = 256 * 1_024
        let startOffset: UInt64
        if lastFileSize > 0, fileSize >= lastFileSize {
            startOffset = lastFileSize
        } else {
            startOffset = fileSize > maximumInitialRead ? fileSize - maximumInitialRead : 0
            state = PlaybackState()
        }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: startOffset)
            guard let data = try handle.readToEnd(),
                  let text = String(data: data, encoding: .utf8) else {
                return false
            }
            parse(text)
            lastFileSize = fileSize
            return true
        } catch {
            return false
        }
    }

    private func parse(_ text: String) {
        for line in text.split(separator: "\n") {
            let value = String(line)
            if let range = value.range(
                of: #"playing verse <AyahNumber sura=(\d+) ayah=(\d+)>"#,
                options: .regularExpression
            ) {
                let match = String(value[range])
                let numbers = match.split { !$0.isNumber }.compactMap { Int($0) }
                if numbers.count >= 2 {
                    state.surah = numbers[0]
                    state.ayah = numbers[1]
                    state.isStopped = false
                }
            }

            if let range = value.range(
                of: #"playingState updated to (playing|paused|stopped) - reciter: Optional\((\d+)\)"#,
                options: .regularExpression
            ) {
                let match = String(value[range])
                state.isPlaying = match.contains("updated to playing")
                state.isStopped = match.contains("updated to stopped")
                if let reciterID = match.split { !$0.isNumber }.compactMap({ Int($0) }).last {
                    state.reciterID = reciterID
                }
            }
        }
    }

    private func loadCatalogs(from runningBundleURL: URL?) {
        let installedBundleURL = URL(
            fileURLWithPath: "/Applications/Quran.app/Wrapper/Quran.app",
            isDirectory: true
        )
        let bundleURL = runningBundleURL ?? installedBundleURL

        let localizationURL = bundleURL.appendingPathComponent(
            "QuranEngine_Localization.bundle/en.lproj",
            isDirectory: true
        )
        if let names = NSDictionary(
            contentsOf: localizationURL.appendingPathComponent("Suras.strings")
        ) as? [String: String] {
            for surah in 1...114 {
                surahNames[surah] = names["sura_names[\(surah - 1)]"]
            }
        }

        let readerStrings = NSDictionary(
            contentsOf: localizationURL.appendingPathComponent("Readers.strings")
        ) as? [String: String] ?? [:]
        if let reciters = NSArray(
            contentsOf: bundleURL.appendingPathComponent("reciters.plist")
        ) as? [[String: Any]] {
            for reciter in reciters {
                guard let id = reciter["id"] as? Int,
                      let key = reciter["name"] as? String else { continue }
                reciterNames[id] = readerStrings[key] ?? Self.readableReciterName(from: key)
            }
        }

        let iconURL = bundleURL.appendingPathComponent("AppIcon76x76@2x~ipad.png")
        iconData = try? Data(contentsOf: iconURL)
    }

    private static func readableReciterName(from key: String) -> String {
        key.replacingOccurrences(of: "qari_", with: "")
            .replacingOccurrences(of: "_gapless", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
    }

    private static let ayahCounts = [
        7, 286, 200, 176, 120, 165, 206, 75, 129, 109, 123, 111, 43, 52, 99,
        128, 111, 110, 98, 135, 112, 78, 118, 64, 77, 227, 93, 88, 69, 60, 34,
        30, 73, 54, 45, 83, 182, 88, 75, 85, 54, 53, 89, 59, 37, 35, 38, 29,
        18, 45, 60, 49, 62, 55, 78, 96, 29, 22, 24, 13, 14, 11, 11, 18, 12,
        12, 30, 52, 52, 44, 28, 28, 20, 56, 40, 31, 50, 40, 46, 42, 29, 19,
        36, 25, 22, 17, 19, 26, 30, 20, 15, 21, 11, 8, 8, 19, 5, 8, 8, 11,
        11, 8, 3, 9, 5, 4, 7, 3, 6, 3, 5, 4, 5, 6
    ]
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
