import Darwin
import Foundation

struct FocusStatusSnapshot: Equatable, Sendable {
    let identifier: String
    let name: String
    let symbolName: String
    let tintColorName: String
    let endDate: Date?
}

/// Reads macOS' local Focus assertion database and sleeps on filesystem events
/// between changes. Project Resume already needs Full Disk Access for its
/// Messages integration; without that permission this service quietly disables
/// itself rather than polling or presenting incorrect state.
@MainActor
final class FocusStatusService: ObservableObject {
    @Published private(set) var activeStatus: FocusStatusSnapshot?

    private var monitor: FocusDatabaseMonitor?
    private var refreshTask: Task<Void, Never>?
    private var expirationTask: Task<Void, Never>?
    private var isEnabled: Bool

    init(enabled: Bool) {
        isEnabled = enabled
        activeStatus = enabled ? Self.readActiveStatus() : nil
        if enabled {
            startMonitoring()
            scheduleExpiration(for: activeStatus)
        }
    }

    deinit {
        refreshTask?.cancel()
        expirationTask?.cancel()
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled

        if enabled {
            activeStatus = Self.readActiveStatus()
            startMonitoring()
            scheduleExpiration(for: activeStatus)
        } else {
            refreshTask?.cancel()
            expirationTask?.cancel()
            monitor = nil
            activeStatus = nil
        }
    }

    private func startMonitoring() {
        guard isEnabled, monitor == nil else { return }
        let databaseURL = Self.databaseURL
        let assertionsURL = databaseURL.appendingPathComponent("Assertions.json")

        monitor = FocusDatabaseMonitor(
            assertionsURL: assertionsURL,
            changeHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleRefresh(reconnectMonitor: false)
                }
            },
            replacementHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleRefresh(reconnectMonitor: true)
                }
            }
        )
    }

    private func scheduleRefresh(reconnectMonitor: Bool) {
        guard isEnabled else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            // Focus files are replaced atomically. A short coalescing delay
            // avoids parsing an intermediate write and merges bursty events.
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let self, self.isEnabled else { return }

            if reconnectMonitor {
                self.monitor = nil
                self.startMonitoring()
            }

            let status = await Task.detached(priority: .utility) {
                Self.readActiveStatus()
            }.value
            guard !Task.isCancelled else { return }
            self.activeStatus = status
            self.scheduleExpiration(for: status)
        }
    }

    private func scheduleExpiration(for status: FocusStatusSnapshot?) {
        expirationTask?.cancel()
        guard let endDate = status?.endDate, endDate > Date() else { return }

        expirationTask = Task { [weak self] in
            let delay = max(0, endDate.timeIntervalSinceNow + 0.15)
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.scheduleRefresh(reconnectMonitor: false)
        }
    }

    nonisolated private static var databaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/DoNotDisturb/DB", isDirectory: true)
    }

    nonisolated private static func readActiveStatus() -> FocusStatusSnapshot? {
        let assertionsURL = databaseURL.appendingPathComponent("Assertions.json")
        let configurationsURL = databaseURL.appendingPathComponent("ModeConfigurations.json")

        guard let assertionsData = try? Data(contentsOf: assertionsURL),
              let assertionsRoot = try? JSONSerialization.jsonObject(with: assertionsData) as? [String: Any],
              let records = assertionRecords(in: assertionsRoot) else {
            return nil
        }

        let now = Date().timeIntervalSinceReferenceDate
        let activeRecord = records
            .compactMap { record -> (identifier: String, start: TimeInterval, end: TimeInterval?)? in
                guard let details = record["assertionDetails"] as? [String: Any],
                      let identifier = details["assertionDetailsModeIdentifier"] as? String,
                      let start = (record["assertionStartDateTimestamp"] as? NSNumber)?.doubleValue,
                      start <= now + 1 else {
                    return nil
                }

                let end = (details["assertionDetailsUserVisibleEndDate"] as? NSNumber)?.doubleValue
                guard end == nil || end! > now else { return nil }
                return (identifier, start, end)
            }
            .max { $0.start < $1.start }

        guard let activeRecord else { return nil }
        let configuration = modeConfigurations(at: configurationsURL)[activeRecord.identifier]
        let mode = configuration?["mode"] as? [String: Any]
        let fallbackName = activeRecord.identifier == "com.apple.donotdisturb.mode.default"
            ? "Do Not Disturb"
            : "Focus"

        return FocusStatusSnapshot(
            identifier: activeRecord.identifier,
            name: (mode?["name"] as? String)?.nilIfBlank ?? fallbackName,
            symbolName: (mode?["symbolImageName"] as? String)?.nilIfBlank
                ?? (mode?["symbolDescriptorImageName"] as? String)?.nilIfBlank
                ?? "moon.fill",
            tintColorName: (mode?["tintColorName"] as? String)?.nilIfBlank
                ?? "systemIndigoColor",
            endDate: activeRecord.end.map(Date.init(timeIntervalSinceReferenceDate:))
        )
    }

    nonisolated private static func assertionRecords(
        in root: [String: Any]
    ) -> [[String: Any]]? {
        guard let data = root["data"] as? [[String: Any]] else { return nil }
        let records = data.flatMap { entry in
            entry["storeAssertionRecords"] as? [[String: Any]] ?? []
        }
        return records
    }

    nonisolated private static func modeConfigurations(
        at url: URL
    ) -> [String: [String: Any]] {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else {
            return [:]
        }

        for entry in entries {
            if let configurations = entry["modeConfigurations"] as? [String: [String: Any]] {
                return configurations
            }
        }
        return [:]
    }
}

private final class FocusDatabaseMonitor: @unchecked Sendable {
    private let fileSource: DispatchSourceFileSystemObject
    private let directorySource: DispatchSourceFileSystemObject

    init?(
        assertionsURL: URL,
        changeHandler: @escaping @Sendable () -> Void,
        replacementHandler: @escaping @Sendable () -> Void
    ) {
        let fileDescriptor = open(assertionsURL.path, O_EVTONLY)
        guard fileDescriptor >= 0 else { return nil }

        let directoryDescriptor = open(assertionsURL.deletingLastPathComponent().path, O_EVTONLY)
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
        fileSource.setCancelHandler { close(fileDescriptor) }

        let directorySource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: directoryDescriptor,
            eventMask: [.write, .rename, .delete],
            queue: DispatchQueue.global(qos: .utility)
        )
        directorySource.setEventHandler(handler: replacementHandler)
        directorySource.setCancelHandler { close(directoryDescriptor) }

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
