@preconcurrency import Contacts
import AppKit
import Darwin
import Foundation
import SQLite3

struct IncomingMessagePreview: Equatable, Sendable {
    let rowID: Int64
    let sender: String
    let senderHandle: String
    let chatGUID: String
    let body: String
    let avatarData: Data?
}

private struct ResolvedMessageContact: Sendable {
    let name: String
    let thumbnailData: Data?
}

private enum IncomingMessageReadResult: Sendable {
    case success(IncomingMessagePreview?)
    case unchanged
    case failure(String)
}

/// Reads only the newest incoming Messages row. The service deliberately keeps
/// no message history and owns a single cancellable, low-frequency task.
@MainActor
final class IncomingMessageService: ObservableObject {
    @Published private(set) var latestMessage: IncomingMessagePreview?

    private var databaseMonitor: MessagesDatabaseMonitor?
    private var monitoringTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var contactAuthorizationTask: Task<Void, Never>?
    private var contactLookupTask: Task<Void, Never>?
    private var lastSeenRowID: Int64?
    private var lastAccessError: String?
    private var hasConfirmedAccess = false

    init() {
        NSLog("[Messages watcher] service started")
        scheduleContactAccessRequest()
        startMonitoring()
    }

    deinit {
        monitoringTask?.cancel()
        refreshTask?.cancel()
        contactAuthorizationTask?.cancel()
        contactLookupTask?.cancel()
    }

    private func startMonitoring() {
        installDatabaseMonitor()
        scheduleDatabaseRead(after: 0)

        // Filesystem events are the normal path. This sparse checkpoint only
        // covers database/WAL replacement and permission changes, avoiding the
        // former chat.db open and query every 2.5 seconds while idle.
        monitoringTask?.cancel()
        monitoringTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.scheduleDatabaseRead(after: 0)
            }
        }
    }

    private func installDatabaseMonitor() {
        let databaseURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Messages/chat.db", isDirectory: false)
        databaseMonitor = MessagesDatabaseMonitor(
            databaseURL: databaseURL,
            changeHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleDatabaseRead(after: 0.16)
                }
            },
            replacementHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleDatabaseRead(after: 0.22, reconnectMonitor: true)
                }
            }
        )
    }

    private func scheduleDatabaseRead(
        after delay: TimeInterval,
        reconnectMonitor: Bool = false
    ) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            if delay > 0 {
                do {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self else { return }

            if reconnectMonitor {
                self.databaseMonitor = nil
                self.installDatabaseMonitor()
            }

            let lastSeenRowID = self.lastSeenRowID
            let result = await Task.detached(priority: .utility) {
                autoreleasepool {
                    Self.readLatestIncomingMessage(after: lastSeenRowID)
                }
            }.value
            guard !Task.isCancelled else { return }
            self.publish(result)
        }
    }

    private func publish(_ result: IncomingMessageReadResult) {
        let preview: IncomingMessagePreview?
        switch result {
        case .unchanged:
            return
        case .failure(let error):
            if lastAccessError != error {
                NSLog("[Messages watcher] unavailable: %@", error)
                lastAccessError = error
            }
            return
        case .success(let value):
            preview = value
            if !hasConfirmedAccess {
                NSLog(
                    "[Messages watcher] read-only access confirmed; latest row: %lld",
                    value?.rowID ?? -1
                )
                hasConfirmedAccess = true
            }
            lastAccessError = nil
        }

        guard let preview else { return }

        guard let lastSeenRowID else {
            // Establish a baseline without resurfacing an old conversation
            // every time the app starts.
            self.lastSeenRowID = preview.rowID
            return
        }

        guard preview.rowID > lastSeenRowID else { return }
        self.lastSeenRowID = preview.rowID
        NSLog("[Messages watcher] detected incoming row: %lld", preview.rowID)
        latestMessage = preview
        resolveContactName(for: preview)
    }

    private func scheduleContactAccessRequest() {
        contactAuthorizationTask?.cancel()
        contactAuthorizationTask = Task { [weak self] in
            // TCC prompts are unreliable while an app is still constructing
            // its first window. Wait until AppKit has finished launching before
            // asking. Do not require `isActive`: Xcode remains the active app
            // while it attaches the debugger.
            while !Task.isCancelled, !NSApplication.shared.isRunning {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard !Task.isCancelled else { return }

            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }

            let status = CNContactStore.authorizationStatus(for: .contacts)
            NSLog("[Contacts access] status: %ld", status.rawValue)
            guard status == .notDetermined else {
                if let preview = self?.latestMessage {
                    self?.resolveContactName(for: preview)
                }
                return
            }

            let granted: Bool
            do {
                granted = try await CNContactStore().requestAccess(for: .contacts)
            } catch {
                NSLog("[Contacts access] request failed: %@", String(describing: error))
                return
            }
            NSLog("[Contacts access] request completed; granted: %@", granted ? "yes" : "no")
            guard !Task.isCancelled, granted,
                  let preview = self?.latestMessage else { return }
            self?.resolveContactName(for: preview)
        }
    }

    private func resolveContactName(for preview: IncomingMessagePreview) {
        let authorization = CNContactStore.authorizationStatus(for: .contacts)
        // Newer macOS releases can report a limited-contact state. Its raw
        // value follows the original four authorization states.
        guard authorization == .authorized || authorization.rawValue == 4 else {
            NSLog("[Contacts lookup] skipped; authorization status: %ld", authorization.rawValue)
            return
        }

        contactLookupTask?.cancel()
        contactLookupTask = Task { [weak self] in
            let resolvedContact = await Task.detached(priority: .utility) {
                autoreleasepool {
                    Self.contactDetails(for: preview.senderHandle)
                }
            }.value

            guard !Task.isCancelled,
                  let resolvedContact,
                  let self,
                  self.latestMessage?.rowID == preview.rowID else { return }

            self.latestMessage = IncomingMessagePreview(
                rowID: preview.rowID,
                sender: resolvedContact.name,
                senderHandle: preview.senderHandle,
                chatGUID: preview.chatGUID,
                body: preview.body,
                avatarData: resolvedContact.thumbnailData
            )
        }
    }

    func sendReply(_ text: String, to preview: IncomingMessagePreview) async -> Bool {
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty else { return false }

        return await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                Self.sendMessage(
                    reply,
                    to: preview.senderHandle,
                    chatGUID: preview.chatGUID
                )
            }
        }.value
    }

    nonisolated private static func readLatestIncomingMessage(
        after lastSeenRowID: Int64?
    ) -> IncomingMessageReadResult {
        let databaseURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Messages/chat.db", isDirectory: false)

        var database: OpaquePointer?
        let openResult = sqlite3_open_v2(
            databaseURL.path,
            &database,
            SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard openResult == SQLITE_OK, let database else {
            let error = database.map { String(cString: sqlite3_errmsg($0)) }
                ?? "database open failed (\(openResult))"
            if let database { sqlite3_close(database) }
            return .failure(error)
        }
        defer { sqlite3_close(database) }

        sqlite3_busy_timeout(database, 250)

        // The common path reads one integer only. Avoid joining chat tables or
        // decoding attributed-body blobs until a genuinely new row exists.
        let newestRowQuery = """
        SELECT MAX(ROWID)
        FROM message
        WHERE is_from_me = 0
        """
        var newestRowStatement: OpaquePointer?
        guard sqlite3_prepare_v2(
            database,
            newestRowQuery,
            -1,
            &newestRowStatement,
            nil
        ) == SQLITE_OK,
        let newestRowStatement else {
            let error = String(cString: sqlite3_errmsg(database))
            if let newestRowStatement { sqlite3_finalize(newestRowStatement) }
            return .failure(error)
        }
        defer { sqlite3_finalize(newestRowStatement) }

        let newestStep = sqlite3_step(newestRowStatement)
        guard newestStep == SQLITE_ROW else {
            return newestStep == SQLITE_DONE
                ? .success(nil)
                : .failure(String(cString: sqlite3_errmsg(database)))
        }
        guard sqlite3_column_type(newestRowStatement, 0) != SQLITE_NULL else {
            return .success(nil)
        }

        let newestRowID = sqlite3_column_int64(newestRowStatement, 0)
        if let lastSeenRowID, newestRowID <= lastSeenRowID {
            return .unchanged
        }

        let query = """
        SELECT message.ROWID,
               COALESCE(NULLIF(chat.display_name, ''), NULLIF(handle.id, ''), 'Messages'),
               COALESCE(NULLIF(handle.id, ''), NULLIF(chat.chat_identifier, ''), 'Messages'),
               COALESCE(chat.guid, ''),
               message.text,
               message.attributedBody,
               message.cache_has_attachments
        FROM message
        LEFT JOIN handle ON handle.ROWID = message.handle_id
        LEFT JOIN chat_message_join ON chat_message_join.message_id = message.ROWID
        LEFT JOIN chat ON chat.ROWID = chat_message_join.chat_id
        WHERE message.is_from_me = 0 AND message.ROWID = ?
        LIMIT 1
        """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            let error = String(cString: sqlite3_errmsg(database))
            if let statement { sqlite3_finalize(statement) }
            return .failure(error)
        }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_int64(statement, 1, newestRowID)

        let stepResult = sqlite3_step(statement)
        guard stepResult == SQLITE_ROW else {
            return stepResult == SQLITE_DONE
                ? .success(nil)
                : .failure(String(cString: sqlite3_errmsg(database)))
        }

        let rowID = sqlite3_column_int64(statement, 0)
        let displayValue = columnText(statement, index: 1) ?? "Messages"
        let senderHandle = columnText(statement, index: 2) ?? displayValue
        let chatGUID = columnText(statement, index: 3) ?? ""
        let sender = displayValue == senderHandle
            ? formattedSender(senderHandle)
            : displayValue
        let plainText = columnText(statement, index: 4)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let attributedText = attributedBodyText(statement, index: 5)
        let hasAttachment = sqlite3_column_int(statement, 6) != 0

        let body: String
        if let plainText, !plainText.isEmpty {
            body = plainText
        } else if let attributedText, !attributedText.isEmpty {
            body = attributedText
        } else if hasAttachment {
            body = "Sent an attachment"
        } else {
            body = "New message"
        }

        return .success(
            IncomingMessagePreview(
                rowID: rowID,
                sender: sender,
                senderHandle: senderHandle,
                chatGUID: chatGUID,
                body: body,
                avatarData: nil
            )
        )
    }

    nonisolated private static func contactDetails(
        for senderHandle: String
    ) -> ResolvedMessageContact? {
        let store = CNContactStore()
        let predicate: NSPredicate
        if senderHandle.contains("@") {
            predicate = CNContact.predicateForContacts(matchingEmailAddress: senderHandle)
        } else {
            predicate = CNContact.predicateForContacts(
                matching: CNPhoneNumber(stringValue: senderHandle)
            )
        }

        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactThumbnailImageDataKey as CNKeyDescriptor
        ]
        let contacts: [CNContact]
        do {
            contacts = try store.unifiedContacts(matching: predicate, keysToFetch: keys)
        } catch {
            NSLog("[Contacts lookup] failed: %@", String(describing: error))
            return nil
        }

        for contact in contacts {
            if let details = resolvedContact(from: contact) { return details }
        }

        // Contacts' optimized phone predicate can miss differently formatted
        // international numbers. Fall back to a normalized comparison so a
        // saved "+1 ..." contact still matches Messages' canonical handle.
        let targetEmail = senderHandle.contains("@")
            ? senderHandle.lowercased()
            : nil
        let targetPhone = senderHandle.contains("@")
            ? nil
            : normalizedPhone(senderHandle)
        var fallbackContact: ResolvedMessageContact?
        let request = CNContactFetchRequest(keysToFetch: keys)
        do {
            try store.enumerateContacts(with: request) { contact, stop in
                let emailMatches = targetEmail.map { target in
                    contact.emailAddresses.contains {
                        ($0.value as String).lowercased() == target
                    }
                } ?? false
                let phoneMatches = targetPhone.map { target in
                    contact.phoneNumbers.contains {
                        phoneNumbersMatch(normalizedPhone($0.value.stringValue), target)
                    }
                } ?? false

                if emailMatches || phoneMatches {
                    fallbackContact = resolvedContact(from: contact)
                    stop.pointee = true
                }
            }
        } catch {
            NSLog("[Contacts lookup] fallback failed: %@", String(describing: error))
        }
        if let fallbackContact { return fallbackContact }

        NSLog("[Contacts lookup] no saved contact matched the incoming handle")
        return nil
    }

    nonisolated private static func displayName(for contact: CNContact) -> String? {
        let fullName = CNContactFormatter.string(from: contact, style: .fullName)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let fullName, !fullName.isEmpty { return fullName }

        let nickname = contact.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if !nickname.isEmpty { return nickname }

        let organization = contact.organizationName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return organization.isEmpty ? nil : organization
    }

    nonisolated private static func resolvedContact(
        from contact: CNContact
    ) -> ResolvedMessageContact? {
        guard let name = displayName(for: contact) else { return nil }
        return ResolvedMessageContact(
            name: name,
            thumbnailData: contact.thumbnailImageData
        )
    }

    nonisolated private static func normalizedPhone(_ value: String) -> String {
        value.filter(\.isNumber)
    }

    nonisolated private static func phoneNumbersMatch(_ lhs: String, _ rhs: String) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        if lhs == rhs { return true }
        guard lhs.count >= 10, rhs.count >= 10 else { return false }
        return lhs.suffix(10) == rhs.suffix(10)
    }

    nonisolated private static func sendMessage(
        _ message: String,
        to handle: String,
        chatGUID: String
    ) -> Bool {
        let safeMessage = appleScriptLiteral(message)
        let safeHandle = appleScriptLiteral(handle)
        let safeChatGUID = appleScriptLiteral(chatGUID)
        let source = """
        tell application "Messages"
            set targetHandle to "\(safeHandle)"
            set targetChatID to "\(safeChatGUID)"
            set replyText to "\(safeMessage)"

            if targetChatID is not "" then
                try
                    set targetChat to first chat whose id is targetChatID
                    send replyText to targetChat
                    return "sent"
                end try
            end if

            repeat with accountService in every service
                try
                    set targetBuddy to buddy targetHandle of accountService
                    send replyText to targetBuddy
                    return "sent"
                end try
            end repeat
            return "failed"
        end tell
        """

        guard let script = NSAppleScript(source: source) else { return false }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error).stringValue
        if let error {
            NSLog("[Messages reply] failed: %@", error)
        } else if result != "sent" {
            NSLog("[Messages reply] no matching conversation or service was found")
        }
        return error == nil && result == "sent"
    }

    nonisolated private static func appleScriptLiteral(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    nonisolated private static func columnText(
        _ statement: OpaquePointer,
        index: Int32
    ) -> String? {
        guard let bytes = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: bytes)
    }

    nonisolated private static func formattedSender(_ rawValue: String) -> String {
        let digits = rawValue.filter(\.isNumber)
        guard digits.count >= 10,
              rawValue.allSatisfy({ $0.isNumber || "+-() .".contains($0) }) else {
            return rawValue
        }

        let localDigits = String(digits.suffix(10))
        let area = localDigits.prefix(3)
        let exchangeStart = localDigits.index(localDigits.startIndex, offsetBy: 3)
        let exchangeEnd = localDigits.index(exchangeStart, offsetBy: 3)
        let exchange = localDigits[exchangeStart..<exchangeEnd]
        let line = localDigits[exchangeEnd...]
        return "(\(area)) \(exchange)-\(line)"
    }

    /// Modern Messages versions may store the visible text in attributedBody.
    /// Prefer the longest human-readable segment and reject archive metadata.
    nonisolated private static func attributedBodyText(
        _ statement: OpaquePointer,
        index: Int32
    ) -> String? {
        guard let bytes = sqlite3_column_blob(statement, index) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, index))
        guard count > 0 else { return nil }

        let data = Data(bytes: bytes, count: count)

        // Messages stores rich text as an Apple typed archive. Decode that
        // object first so archive class names can never become the preview.
        if let unarchiver = NSUnarchiver(forReadingWith: data),
           let attributedString = unarchiver.decodeObject() as? NSAttributedString {
            let message = attributedString.string
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            if !message.isEmpty {
                return message
            }
        }

        let decoded = String(decoding: data, as: UTF8.self)
        let candidates = decoded
            .components(separatedBy: CharacterSet.controlCharacters.union(.illegalCharacters))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { candidate in
                guard candidate.count >= 2 else { return false }
                let metadata = [
                    "streamtyped", "NSString", "NSObject", "NSNumber",
                    "NSData", "NSValue", "NSDictionary", "NSFont",
                    "NSColor", "NSAttributedString", "__kIM", "NSMutable"
                ]
                return !candidate.hasPrefix("NS")
                    && !candidate.hasPrefix("$")
                    && !metadata.contains(where: candidate.contains)
            }

        return candidates.max(by: { $0.count < $1.count })
    }
}

/// Wakes the Messages integration only when SQLite's database or WAL changes.
/// All descriptors are owned by dispatch sources and are closed on cancellation.
private final class MessagesDatabaseMonitor: @unchecked Sendable {
    private let fileSources: [DispatchSourceFileSystemObject]
    private let directorySource: DispatchSourceFileSystemObject

    init?(
        databaseURL: URL,
        changeHandler: @escaping @Sendable () -> Void,
        replacementHandler: @escaping @Sendable () -> Void
    ) {
        var sources: [DispatchSourceFileSystemObject] = []
        for url in [databaseURL, URL(fileURLWithPath: databaseURL.path + "-wal")] {
            let descriptor = open(url.path, O_EVTONLY)
            guard descriptor >= 0 else { continue }

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .extend, .rename, .delete],
                queue: DispatchQueue.global(qos: .utility)
            )
            source.setEventHandler(handler: changeHandler)
            source.setCancelHandler { close(descriptor) }
            sources.append(source)
        }

        guard !sources.isEmpty else { return nil }

        let directoryDescriptor = open(databaseURL.deletingLastPathComponent().path, O_EVTONLY)
        guard directoryDescriptor >= 0 else {
            // A dispatch source must be activated before cancellation so its
            // cancel handler can release the descriptor safely.
            sources.forEach {
                $0.resume()
                $0.cancel()
            }
            return nil
        }

        let directorySource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: directoryDescriptor,
            eventMask: [.write, .rename, .delete],
            queue: DispatchQueue.global(qos: .utility)
        )
        directorySource.setEventHandler(handler: replacementHandler)
        directorySource.setCancelHandler { close(directoryDescriptor) }

        self.fileSources = sources
        self.directorySource = directorySource
        sources.forEach { $0.resume() }
        directorySource.resume()
    }

    deinit {
        fileSources.forEach { $0.cancel() }
        directorySource.cancel()
    }
}
