import AppKit
import Combine
import IOKit.ps
import QuartzCore
import SwiftUI

private final class InteractiveNotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct NotchBatteryStatus: Equatable, Sendable {
    let isConnectedToPower: Bool
    let percentage: Int
}

private struct FocusBannerState: Equatable, Sendable {
    let name: String
    let symbolName: String
    let tintColorName: String
    let isEnabled: Bool
}

private func projectResumePowerSourceDidChange(
    _ context: UnsafeMutableRawPointer?
) {
    guard let context else { return }
    let controller = Unmanaged<NowPlayingShelfController>
        .fromOpaque(context)
        .takeUnretainedValue()
    Task { @MainActor in
        controller.refreshBatteryStatus()
    }
}

@MainActor
private final class NowPlayingShelfPresentation: ObservableObject {
    @Published var isExpanded = false
    @Published private(set) var timerEndDate: Date?
    @Published private(set) var timerDuration: TimeInterval = 0
    @Published private(set) var timerFinished = false
    @Published var chargingStatus: NotchBatteryStatus?
    @Published var isChargingBannerVisible = false
    @Published var focusBanner: FocusBannerState?
    @Published var isFocusBannerVisible = false
    @Published var isTrackChangeBannerVisible = false
    @Published var messagePreview: IncomingMessagePreview?
    @Published var isMessageBannerVisible = false

    var hasTimer: Bool {
        timerEndDate != nil
    }

    func startTimer(minutes: Int) {
        timerDuration = TimeInterval(max(minutes, 1) * 60)
        timerEndDate = Date().addingTimeInterval(timerDuration)
        timerFinished = false
    }

    func finishTimer() {
        guard hasTimer else { return }
        timerFinished = true
    }

    func stopTimer() {
        timerEndDate = nil
        timerDuration = 0
        timerFinished = false
    }

    func remainingTime(at date: Date) -> TimeInterval {
        guard let timerEndDate else { return 0 }
        return max(0, timerEndDate.timeIntervalSince(date))
    }
}

@MainActor
final class NowPlayingShelfController {
    private struct NotchGeometry {
        let collapsedFrame: NSRect
        let timedMediaCollapsedFrame: NSRect
        let panelFrame: NSRect
        let playerExpandedSize: NSSize
        let timerExpandedSize: NSSize
        let messageExpandedSize: NSSize
        let hardwareRestSize: NSSize
        let collapsedSize: NSSize
        let timedMediaCollapsedSize: NSSize
        let chargingCollapsedSize: NSSize
        let focusCollapsedSize: NSSize
        let trackChangeCollapsedSize: NSSize
        let notchDepth: CGFloat
    }

    private let panel: NSPanel
    private let service: NowPlayingService
    private let messageService: IncomingMessageService
    private let focusStatusService: FocusStatusService
    private let settingsStore: AppSettingsStore
    private let presentation = NowPlayingShelfPresentation()
    private var itemCancellable: AnyCancellable?
    private var messageCancellable: AnyCancellable?
    private var focusStatusCancellable: AnyCancellable?
    private var focusSettingCancellable: AnyCancellable?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var screenChangeObserver: NSObjectProtocol?
    private var collapseTask: Task<Void, Never>?
    private var timerCompletionTask: Task<Void, Never>?
    private var batteryRunLoopSource: CFRunLoopSource?
    private var chargingBannerTask: Task<Void, Never>?
    private var focusBannerTask: Task<Void, Never>?
    private var trackChangeBannerTask: Task<Void, Never>?
    private var messageBannerTask: Task<Void, Never>?
    private var messageReplyTask: Task<Void, Never>?
    private var lastTrackIdentity: String?
    private var dismissedTrackIdentity: String?
    private var pointerIsInsideNotchZone = false
    private var lastBatteryStatus: NotchBatteryStatus?
    private var lastFocusStatus: FocusStatusSnapshot?
    private var hasReceivedInitialFocusStatus = false

    init(service: NowPlayingService, settingsStore: AppSettingsStore) {
        self.service = service
        self.messageService = IncomingMessageService()
        self.focusStatusService = FocusStatusService(
            enabled: settingsStore.showFocusStatusInNotch
        )
        self.settingsStore = settingsStore

        let panel = InteractiveNotchPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true

        self.panel = panel
        refreshPanelGeometry()
        startBatteryMonitoring()
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPanelGeometry()
            }
        }

        itemCancellable = service.$item
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] item in
                self?.handlePlaybackChange(item)
            }

        messageCancellable = messageService.$latestMessage
            .compactMap { $0 }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] preview in
                self?.showMessageBanner(preview)
            }

        focusStatusCancellable = focusStatusService.$activeStatus
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                self?.handleFocusStatusChange(status)
            }

        focusSettingCancellable = settingsStore.$showFocusStatusInNotch
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] isEnabled in
                guard let self else { return }
                if !isEnabled {
                    self.focusBannerTask?.cancel()
                    self.presentation.isFocusBannerVisible = false
                    self.presentation.focusBanner = nil
                    self.lastFocusStatus = nil
                }
                self.focusStatusService.setEnabled(isEnabled)
            }
    }

    isolated deinit {
        itemCancellable?.cancel()
        messageCancellable?.cancel()
        focusStatusCancellable?.cancel()
        focusSettingCancellable?.cancel()
        collapseTask?.cancel()
        timerCompletionTask?.cancel()
        if let batteryRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), batteryRunLoopSource, .commonModes)
            CFRunLoopSourceInvalidate(batteryRunLoopSource)
        }
        chargingBannerTask?.cancel()
        focusBannerTask?.cancel()
        trackChangeBannerTask?.cancel()
        messageBannerTask?.cancel()
        messageReplyTask?.cancel()

        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
        }
        if let screenChangeObserver {
            NotificationCenter.default.removeObserver(screenChangeObserver)
        }
    }

    func toggle() {
        guard lastTrackIdentity != nil || presentation.hasTimer else { return }

        if presentation.isExpanded {
            if lastTrackIdentity != nil {
                dismissCurrentTrack()
            } else {
                collapse()
            }
        } else {
            dismissedTrackIdentity = nil
            show()
        }
    }

    func startTimer(minutes: Int) {
        presentation.startTimer(minutes: minutes)
        updatePointerMonitoring()
        if let deadline = presentation.timerEndDate {
            scheduleTimerCompletion(at: deadline)
        }
        // Begin in the hardware-integrated compact state. Hovering the notch
        // still opens the detailed timer surface.
        showCollapsedActivity()
    }

    func stopTimer() {
        timerCompletionTask?.cancel()
        presentation.stopTimer()
        updatePointerMonitoring()

        if lastTrackIdentity == nil {
            hide()
        } else {
            collapse()
        }
    }

    private func handlePlaybackChange(_ item: NowPlayingItem?) {
        guard let item else {
            trackChangeBannerTask?.cancel()
            presentation.isTrackChangeBannerVisible = false
            lastTrackIdentity = nil
            dismissedTrackIdentity = nil
            updatePointerMonitoring()
            if presentation.hasTimer {
                showCollapsedActivity()
            } else {
                hide()
            }
            return
        }

        let identity = trackIdentity(for: item)
        guard identity != lastTrackIdentity else { return }

        lastTrackIdentity = identity
        updatePointerMonitoring()
        guard dismissedTrackIdentity != identity else { return }

        // A track change gets the same compact horizontal pulse as charging.
        // Hover remains the only path that opens the full player shelf.
        if !presentation.isExpanded,
           !presentation.isChargingBannerVisible,
           !presentation.isFocusBannerVisible,
           !presentation.isMessageBannerVisible {
            showTrackChangeBanner()
        }
    }

    private func installPointerMonitoring() {
        guard globalMouseMonitor == nil, localMouseMonitor == nil else { return }

        let mask: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown
        ]
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handlePointerEvent(event.type)
            }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handlePointerEvent(event.type)
            }
            return event
        }
    }

    private func updatePointerMonitoring() {
        let shouldMonitor = lastTrackIdentity != nil
            || presentation.hasTimer
            || presentation.isMessageBannerVisible

        if shouldMonitor {
            installPointerMonitoring()
        } else {
            if let globalMouseMonitor {
                NSEvent.removeMonitor(globalMouseMonitor)
                self.globalMouseMonitor = nil
            }
            if let localMouseMonitor {
                NSEvent.removeMonitor(localMouseMonitor)
                self.localMouseMonitor = nil
            }
        }
    }

    private func handlePointerEvent(_ eventType: NSEvent.EventType) {
        if presentation.isMessageBannerVisible {
            // Preserve all interaction inside the message card, but treat any
            // mouse click outside its visible body as an immediate dismissal.
            // Mouse movement alone never shortens the 20-second reading time.
            guard eventType == .leftMouseDown
                    || eventType == .rightMouseDown
                    || eventType == .otherMouseDown,
                  let geometry = notchGeometry() else { return }

            let messageFrame = NSRect(
                x: geometry.panelFrame.midX - geometry.messageExpandedSize.width / 2,
                y: geometry.panelFrame.maxY - geometry.messageExpandedSize.height,
                width: geometry.messageExpandedSize.width,
                height: geometry.messageExpandedSize.height
            )
            if !messageFrame.contains(NSEvent.mouseLocation) {
                dismissMessageBanner()
            }
            return
        }

        guard lastTrackIdentity != nil || presentation.hasTimer,
              let geometry = notchGeometry() else { return }

        let location = NSEvent.mouseLocation
        let interactionFrame = presentation.isExpanded
            ? expandedActivityFrame(for: geometry).insetBy(dx: -10, dy: -10)
            : (presentation.hasTimer
                ? geometry.timedMediaCollapsedFrame
                : geometry.collapsedFrame).insetBy(dx: -8, dy: -5)
        let isInsideNotchZone = interactionFrame.contains(location)

        if isInsideNotchZone {
            pointerIsInsideNotchZone = true
            collapseTask?.cancel()
            show()
        } else if pointerIsInsideNotchZone {
            pointerIsInsideNotchZone = false
            if presentation.isExpanded {
                scheduleCollapse(after: 0.14)
            }
        }
    }

    private func dismissCurrentTrack() {
        dismissedTrackIdentity = lastTrackIdentity
        collapse()
    }

    private func notchSpring(
        response: Double,
        dampingFraction: Double,
        blendDuration: Double
    ) -> Animation {
        let mode = settingsStore.performanceMode
        return .spring(
            response: response * mode.motionDurationScale,
            dampingFraction: min(1, max(0.68, dampingFraction + mode.dampingAdjustment)),
            blendDuration: blendDuration * mode.motionDurationScale
        )
    }

    private func show(
        haptic: NSHapticFeedbackManager.FeedbackPattern = .alignment
    ) {
        focusBannerTask?.cancel()
        presentation.isFocusBannerVisible = false
        presentation.focusBanner = nil
        trackChangeBannerTask?.cancel()
        presentation.isTrackChangeBannerVisible = false
        messageBannerTask?.cancel()
        presentation.isMessageBannerVisible = false
        presentation.messagePreview = nil

        let wasVisible = panel.isVisible
        if !wasVisible {
            refreshPanelGeometry()
            presentation.isExpanded = false
        }
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()

        guard !presentation.isExpanded else { return }

        if wasVisible {
            NSHapticFeedbackManager.defaultPerformer.perform(haptic, performanceTime: .now)
            withAnimation(notchSpring(response: 0.46, dampingFraction: 0.88, blendDuration: 0.12)) {
                presentation.isExpanded = true
            }
        } else {
            // Render the compact state first, then spring into the player.
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, self.panel.isVisible else { return }
                NSHapticFeedbackManager.defaultPerformer.perform(haptic, performanceTime: .now)
                withAnimation(self.notchSpring(response: 0.46, dampingFraction: 0.88, blendDuration: 0.12)) {
                    self.presentation.isExpanded = true
                }
            }
        }
    }

    private func collapse() {
        collapseTask?.cancel()
        panel.ignoresMouseEvents = true
        guard presentation.isExpanded else { return }
        withAnimation(notchSpring(response: 0.38, dampingFraction: 0.92, blendDuration: 0.10)) {
            presentation.isExpanded = false
        }
    }

    private func hide() {
        collapseTask?.cancel()
        pointerIsInsideNotchZone = false
        presentation.isExpanded = false
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
    }

    private func showCollapsedActivity() {
        refreshPanelGeometry()
        presentation.isExpanded = false
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
    }

    private func showTrackChangeBanner() {
        trackChangeBannerTask?.cancel()
        collapseTask?.cancel()

        if !panel.isVisible {
            refreshPanelGeometry()
            presentation.isExpanded = false
            presentation.isTrackChangeBannerVisible = false
        }

        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()

        trackChangeBannerTask = Task { [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }

            withAnimation(self.notchSpring(response: 0.62, dampingFraction: 0.90, blendDuration: 0.18)) {
                self.presentation.isExpanded = false
                self.presentation.isTrackChangeBannerVisible = true
            }

            do {
                try await Task.sleep(nanoseconds: 3_400_000_000)
            } catch {
                return
            }

            guard !Task.isCancelled else { return }
            withAnimation(self.notchSpring(response: 0.54, dampingFraction: 0.92, blendDuration: 0.16)) {
                self.presentation.isTrackChangeBannerVisible = false
            }
        }
    }

    private func showMessageBanner(_ preview: IncomingMessagePreview) {
        messageBannerTask?.cancel()
        chargingBannerTask?.cancel()
        focusBannerTask?.cancel()
        trackChangeBannerTask?.cancel()
        collapseTask?.cancel()

        presentation.isChargingBannerVisible = false
        presentation.chargingStatus = nil
        presentation.isFocusBannerVisible = false
        presentation.focusBanner = nil
        presentation.isTrackChangeBannerVisible = false

        if !panel.isVisible {
            refreshPanelGeometry()
            presentation.isExpanded = false
            presentation.isMessageBannerVisible = false
        }

        presentation.messagePreview = preview
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()

        messageBannerTask = Task { [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }

            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            withAnimation(self.notchSpring(response: 0.62, dampingFraction: 0.90, blendDuration: 0.18)) {
                self.presentation.isExpanded = false
                self.presentation.isMessageBannerVisible = true
            }
            self.updatePointerMonitoring()

            do {
                // Keep the card available long enough to read and type a
                // reply; it still owns only one cancellable sleep task.
                try await Task.sleep(nanoseconds: 20_000_000_000)
            } catch {
                return
            }

            guard !Task.isCancelled else { return }
            self.dismissMessageBanner(clearTask: false)
        }
    }

    private func dismissMessageBanner(clearTask: Bool = true) {
        if clearTask {
            messageBannerTask?.cancel()
        }

        panel.ignoresMouseEvents = true
        withAnimation(notchSpring(response: 0.54, dampingFraction: 0.92, blendDuration: 0.16)) {
            presentation.isMessageBannerVisible = false
        }
        updatePointerMonitoring()

        messageBannerTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 950_000_000)
            } catch {
                return
            }

            guard !Task.isCancelled, let self else { return }
            self.presentation.messagePreview = nil
            if self.lastTrackIdentity == nil && !self.presentation.hasTimer {
                self.hide()
            }
        }
    }

    private func sendQuickReply(_ text: String, to preview: IncomingMessagePreview) {
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty else { return }

        messageBannerTask?.cancel()
        messageReplyTask?.cancel()
        messageReplyTask = Task { [weak self] in
            guard let self else { return }
            let sent = await self.messageService.sendReply(reply, to: preview)
            guard !Task.isCancelled else { return }

            if sent {
                NSHapticFeedbackManager.defaultPerformer.perform(
                    .alignment,
                    performanceTime: .now
                )
                self.dismissMessageBanner()
            } else {
                NSSound.beep()
                self.showMessageBanner(preview)
            }
        }
    }

    private func startBatteryMonitoring() {
        guard batteryRunLoopSource == nil else { return }

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource(
            projectResumePowerSourceDidChange,
            context
        )?.takeRetainedValue() {
            batteryRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        refreshBatteryStatus()
    }

    fileprivate func refreshBatteryStatus() {
        handleBatteryStatus(Self.readBatteryStatus())
    }

    private func handleBatteryStatus(_ status: NotchBatteryStatus?) {
        defer { lastBatteryStatus = status }
        guard let status else { return }

        if presentation.isChargingBannerVisible {
            presentation.chargingStatus = status
        }

        guard let previous = lastBatteryStatus else {
            // Also surface the state when the app launches while already on AC.
            if status.isConnectedToPower {
                showChargingBanner(status)
            }
            return
        }
        if !previous.isConnectedToPower, status.isConnectedToPower {
            showChargingBanner(status)
        } else if previous.isConnectedToPower, !status.isConnectedToPower,
                  presentation.isChargingBannerVisible {
            dismissChargingBanner()
        }
    }

    private func showChargingBanner(_ status: NotchBatteryStatus) {
        guard !presentation.isMessageBannerVisible else { return }
        chargingBannerTask?.cancel()
        focusBannerTask?.cancel()
        trackChangeBannerTask?.cancel()
        collapseTask?.cancel()
        presentation.isFocusBannerVisible = false
        presentation.focusBanner = nil
        presentation.isTrackChangeBannerVisible = false

        if !panel.isVisible {
            refreshPanelGeometry()
            presentation.isExpanded = false
            presentation.isChargingBannerVisible = false
        }

        presentation.chargingStatus = status
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()

        chargingBannerTask = Task { [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }

            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            withAnimation(self.notchSpring(response: 0.62, dampingFraction: 0.90, blendDuration: 0.18)) {
                self.presentation.isExpanded = false
                self.presentation.isChargingBannerVisible = true
            }

            do {
                try await Task.sleep(nanoseconds: 3_800_000_000)
            } catch {
                return
            }

            guard !Task.isCancelled else { return }
            self.dismissChargingBanner(clearTask: false)
        }
    }

    private func dismissChargingBanner(clearTask: Bool = true) {
        if clearTask {
            chargingBannerTask?.cancel()
        }

        withAnimation(notchSpring(response: 0.54, dampingFraction: 0.92, blendDuration: 0.16)) {
            presentation.isChargingBannerVisible = false
        }

        chargingBannerTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 950_000_000)
            } catch {
                return
            }

            guard !Task.isCancelled, let self else { return }
            self.presentation.chargingStatus = nil
            if self.lastTrackIdentity == nil && !self.presentation.hasTimer {
                self.hide()
            }
        }
    }

    private func handleFocusStatusChange(_ status: FocusStatusSnapshot?) {
        if !hasReceivedInitialFocusStatus {
            hasReceivedInitialFocusStatus = true
            lastFocusStatus = status
            return
        }

        guard status != lastFocusStatus else { return }
        let previous = lastFocusStatus
        lastFocusStatus = status

        if let status {
            showFocusBanner(
                FocusBannerState(
                    name: status.name,
                    symbolName: status.symbolName,
                    tintColorName: status.tintColorName,
                    isEnabled: true
                )
            )
        } else if let previous {
            showFocusBanner(
                FocusBannerState(
                    name: previous.name,
                    symbolName: previous.symbolName,
                    tintColorName: previous.tintColorName,
                    isEnabled: false
                )
            )
        }
    }

    private func showFocusBanner(_ banner: FocusBannerState) {
        guard !presentation.isMessageBannerVisible else { return }
        focusBannerTask?.cancel()
        chargingBannerTask?.cancel()
        trackChangeBannerTask?.cancel()
        collapseTask?.cancel()
        presentation.isChargingBannerVisible = false
        presentation.chargingStatus = nil
        presentation.isTrackChangeBannerVisible = false

        if !panel.isVisible {
            refreshPanelGeometry()
            presentation.isExpanded = false
            presentation.isFocusBannerVisible = false
        }

        presentation.focusBanner = banner
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()

        focusBannerTask = Task { [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }

            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            withAnimation(self.notchSpring(response: 0.62, dampingFraction: 0.90, blendDuration: 0.18)) {
                self.presentation.isExpanded = false
                self.presentation.isFocusBannerVisible = true
            }

            do {
                try await Task.sleep(nanoseconds: 2_250_000_000)
            } catch {
                return
            }

            guard !Task.isCancelled else { return }
            self.dismissFocusBanner(clearTask: false)
        }
    }

    private func dismissFocusBanner(clearTask: Bool = true) {
        if clearTask {
            focusBannerTask?.cancel()
        }

        withAnimation(notchSpring(response: 0.54, dampingFraction: 0.92, blendDuration: 0.16)) {
            presentation.isFocusBannerVisible = false
        }

        focusBannerTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 950_000_000)
            } catch {
                return
            }

            guard !Task.isCancelled, let self else { return }
            self.presentation.focusBanner = nil
            if self.lastTrackIdentity == nil && !self.presentation.hasTimer {
                self.hide()
            }
        }
    }

    nonisolated private static func readBatteryStatus() -> NotchBatteryStatus? {
        guard let snapshotReference = IOPSCopyPowerSourcesInfo() else { return nil }
        let snapshot = snapshotReference.takeRetainedValue()
        guard let sourceListReference = IOPSCopyPowerSourcesList(snapshot) else { return nil }
        let sources = sourceListReference.takeRetainedValue() as NSArray

        for case let source as CFTypeRef in sources {
            guard let descriptionReference = IOPSGetPowerSourceDescription(snapshot, source) else {
                continue
            }
            let description = descriptionReference.takeUnretainedValue() as NSDictionary

            guard let current = description[kIOPSCurrentCapacityKey] as? NSNumber,
                  let maximum = description[kIOPSMaxCapacityKey] as? NSNumber,
                  maximum.intValue > 0 else {
                continue
            }

            let percentage = Int(
                (Double(current.intValue) / Double(maximum.intValue) * 100).rounded()
            )
            // `kIOPSIsChargingKey` can be false when optimized charging is
            // paused or the battery is full. The island represents plugging
            // in the adapter, so use the actual power-source state instead.
            let sourceState = description[kIOPSPowerSourceStateKey] as? String
            let isConnectedToPower = sourceState == (kIOPSACPowerValue as String)
            return NotchBatteryStatus(
                isConnectedToPower: isConnectedToPower,
                percentage: min(max(percentage, 0), 100)
            )
        }

        return nil
    }

    private func scheduleTimerCompletion(at deadline: Date) {
        timerCompletionTask?.cancel()
        timerCompletionTask = Task { [weak self] in
            // Re-check the wall-clock deadline at a low frequency. This keeps
            // the timer accurate across sleep/wake and prevents a displayed
            // 0:00 from waiting on an outdated one-shot delay.
            while !Task.isCancelled {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { break }

                do {
                    try await Task.sleep(
                        nanoseconds: UInt64(min(remaining, 1) * 1_000_000_000)
                    )
                } catch {
                    return
                }
            }

            guard !Task.isCancelled,
                  let self,
                  self.presentation.timerEndDate == deadline,
                  !self.presentation.timerFinished else { return }

            self.presentation.finishTimer()
            self.show(haptic: .levelChange)
        }
    }

    private func scheduleCollapse(after delay: TimeInterval) {
        collapseTask?.cancel()
        collapseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.collapse()
        }
    }

    private func refreshPanelGeometry() {
        guard let geometry = notchGeometry() else {
            panel.orderOut(nil)
            return
        }

        panel.setFrame(geometry.panelFrame, display: false)
        panel.contentView = NSHostingView(
            rootView: NowPlayingShelfView(
                service: service,
                settingsStore: settingsStore,
                presentation: presentation,
                canvasSize: geometry.panelFrame.size,
                playerExpandedSize: geometry.playerExpandedSize,
                timerExpandedSize: geometry.timerExpandedSize,
                messageExpandedSize: geometry.messageExpandedSize,
                hardwareRestSize: geometry.hardwareRestSize,
                collapsedSize: geometry.collapsedSize,
                timedMediaCollapsedSize: geometry.timedMediaCollapsedSize,
                chargingCollapsedSize: geometry.chargingCollapsedSize,
                focusCollapsedSize: geometry.focusCollapsedSize,
                trackChangeCollapsedSize: geometry.trackChangeCollapsedSize,
                notchDepth: geometry.notchDepth
            ) { [weak self] in
                self?.dismissCurrentTrack()
            } onStopTimer: { [weak self] in
                self?.stopTimer()
            } onReply: { [weak self] preview, text in
                self?.sendQuickReply(text, to: preview)
            } onOpenMessage: { [weak self] preview in
                self?.openMessageConversation(preview)
            }
        )
    }

    private func openMessageConversation(_ preview: IncomingMessagePreview) {
        guard let recipient = preview.senderHandle.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed
        ),
        let url = URL(string: "sms:\(recipient)") else {
            NSSound.beep()
            return
        }

        if NSWorkspace.shared.open(url) {
            dismissMessageBanner()
        } else {
            NSSound.beep()
        }
    }

    private func notchGeometry() -> NotchGeometry? {
        guard let screen = preferredScreen() else { return nil }

        let screenFrame = screen.frame
        let notchDepth = screen.safeAreaInsets.top
        let fallbackNotchWidth: CGFloat = 160
        let notchBounds: NSRect
        let hasHardwareNotch: Bool

        if notchDepth > 0,
           let leftArea = screen.auxiliaryTopLeftArea,
           let rightArea = screen.auxiliaryTopRightArea {
            hasHardwareNotch = true
            let minX = leftArea.maxX
            let maxX = rightArea.minX
            notchBounds = NSRect(
                x: minX,
                y: screenFrame.maxY - notchDepth,
                width: max(1, maxX - minX),
                height: notchDepth
            )
        } else {
            hasHardwareNotch = false
            notchBounds = NSRect(
                x: screenFrame.midX - fallbackNotchWidth / 2,
                y: screenFrame.maxY - 12,
                width: fallbackNotchWidth,
                height: 12
            )
        }

        let playerExpandedSize = NSSize(
            width: 470,
            height: max(156, notchDepth + 124)
        )
        let timerExpandedSize = NSSize(
            width: 480,
            height: max(148, notchDepth + 116)
        )
        let messageExpandedSize = NSSize(
            width: 552,
            height: max(174, notchDepth + 140)
        )
        // Leave a narrow wing beside each edge of the hardware cutout. The
        // camera housing masks the middle of this surface, while the wings keep
        // the compact artwork and activity marks visible in the menu bar.
        let compactWingWidth: CGFloat = 38
        let hardwareRestSize = hasHardwareNotch
            ? notchBounds.size
            : NSSize(width: fallbackNotchWidth, height: notchBounds.height)
        let collapsedSize = hasHardwareNotch
            ? NSSize(
                width: notchBounds.width + compactWingWidth * 2,
                height: notchBounds.height
            )
            : NSSize(width: fallbackNotchWidth, height: notchBounds.height)
        let timedMediaCollapsedSize = NSSize(
            width: min(455, max(440, notchBounds.width + 250)),
            height: collapsedSize.height
        )
        let chargingCollapsedSize = NSSize(
            width: min(456, max(432, notchBounds.width + 228)),
            // Charging is a menu-bar treatment, not a hanging shelf. Keep its
            // lower edge exactly aligned with the hardware notch/menu bar.
            height: collapsedSize.height
        )
        // Focus names live entirely in the left wing beside the camera
        // housing. Give longer names such as “Do Not Disturb” enough safe
        // space without making the menu-bar banner feel oversized.
        let focusCollapsedSize = NSSize(
            width: min(536, max(510, notchBounds.width + 306)),
            height: collapsedSize.height
        )
        // Track metadata needs a wider safe wing than charging so title and
        // artist never enter the physical camera housing in the center.
        let trackChangeCollapsedSize = NSSize(
            width: min(640, max(600, notchBounds.width + 410)),
            height: collapsedSize.height
        )
        let collapsedFrame = NSRect(
            x: screenFrame.midX - collapsedSize.width / 2,
            y: screenFrame.maxY - collapsedSize.height,
            width: collapsedSize.width,
            height: collapsedSize.height
        )
        let timedMediaCollapsedFrame = NSRect(
            x: screenFrame.midX - timedMediaCollapsedSize.width / 2,
            y: screenFrame.maxY - timedMediaCollapsedSize.height,
            width: timedMediaCollapsedSize.width,
            height: timedMediaCollapsedSize.height
        )
        let panelSize = NSSize(
            width: max(
                max(
                    max(playerExpandedSize.width, timerExpandedSize.width),
                    messageExpandedSize.width
                ),
                max(trackChangeCollapsedSize.width, focusCollapsedSize.width)
            ),
            height: max(
                max(playerExpandedSize.height, timerExpandedSize.height),
                messageExpandedSize.height
            )
        )
        let panelFrame = NSRect(
            x: screenFrame.midX - panelSize.width / 2,
            y: screenFrame.maxY - panelSize.height,
            width: panelSize.width,
            height: panelSize.height
        )
        return NotchGeometry(
            collapsedFrame: collapsedFrame,
            timedMediaCollapsedFrame: timedMediaCollapsedFrame,
            panelFrame: panelFrame,
            playerExpandedSize: playerExpandedSize,
            timerExpandedSize: timerExpandedSize,
            messageExpandedSize: messageExpandedSize,
            hardwareRestSize: hardwareRestSize,
            collapsedSize: collapsedSize,
            timedMediaCollapsedSize: timedMediaCollapsedSize,
            chargingCollapsedSize: chargingCollapsedSize,
            focusCollapsedSize: focusCollapsedSize,
            trackChangeCollapsedSize: trackChangeCollapsedSize,
            notchDepth: notchDepth
        )
    }

    private func preferredScreen() -> NSScreen? {
        NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main
    }

    private func expandedActivityFrame(for geometry: NotchGeometry) -> NSRect {
        let size = lastTrackIdentity == nil && presentation.hasTimer
            ? geometry.timerExpandedSize
            : geometry.playerExpandedSize
        return NSRect(
            x: geometry.panelFrame.midX - size.width / 2,
            y: geometry.panelFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    private func trackIdentity(for item: NowPlayingItem) -> String {
        if item.source == .quran {
            // Quran advances its ayah metadata every few seconds. Keep those
            // updates quiet and pulse the island only for an actual surah
            // title change.
            return "\(item.source.rawValue)|\(item.title)"
        }
        return "\(item.source.rawValue)|\(item.title)|\(item.artist)|\(item.album)"
    }
}

private struct NowPlayingShelfView: View {
    @ObservedObject var service: NowPlayingService
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var presentation: NowPlayingShelfPresentation
    let canvasSize: NSSize
    let playerExpandedSize: NSSize
    let timerExpandedSize: NSSize
    let messageExpandedSize: NSSize
    let hardwareRestSize: NSSize
    let collapsedSize: NSSize
    let timedMediaCollapsedSize: NSSize
    let chargingCollapsedSize: NSSize
    let focusCollapsedSize: NSSize
    let trackChangeCollapsedSize: NSSize
    let notchDepth: CGFloat
    let dismiss: () -> Void
    let onStopTimer: () -> Void
    let onReply: (IncomingMessagePreview, String) -> Void
    let onOpenMessage: (IncomingMessagePreview) -> Void

    @State private var scrubProgress: Double?
    @State private var quickReplyText = ""
    @FocusState private var isQuickReplyFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var timerAccent: Color {
        appearanceAccent
    }

    private var appearanceAccent: Color {
        settingsStore.accentTheme.resolvedAccentColor(for: colorScheme)
    }

    private func motionDuration(_ duration: Double) -> Double {
        duration * settingsStore.performanceMode.motionDurationScale
    }

    private func motionSpring(
        response: Double,
        dampingFraction: Double,
        blendDuration: Double
    ) -> Animation {
        let mode = settingsStore.performanceMode
        return .spring(
            response: response * mode.motionDurationScale,
            dampingFraction: min(1, max(0.68, dampingFraction + mode.dampingAdjustment)),
            blendDuration: blendDuration * mode.motionDurationScale
        )
    }

    private var messagesGreen: Color {
        Color(red: 0.18, green: 0.82, blue: 0.35)
    }

    private var iMessageBlue: Color {
        Color(red: 0.04, green: 0.52, blue: 1.0)
    }

    private var compactSize: NSSize {
        if presentation.isTrackChangeBannerVisible {
            return trackChangeCollapsedSize
        }
        if presentation.isFocusBannerVisible {
            return focusCollapsedSize
        }
        if presentation.isChargingBannerVisible {
            return chargingCollapsedSize
        }
        if presentation.hasTimer {
            return timedMediaCollapsedSize
        }

        // A transient-only banner must finish inside the physical camera
        // housing. Returning to the normal winged resting size leaves a black
        // sliver that pops away when the panel is removed.
        if service.item == nil,
           presentation.chargingStatus != nil
                || presentation.focusBanner != nil
                || presentation.messagePreview != nil {
            return hardwareRestSize
        }
        return collapsedSize
    }

    var body: some View {
        ZStack(alignment: .top) {
            if service.item != nil
                || presentation.hasTimer
                || presentation.isExpanded
                || presentation.chargingStatus != nil
                || presentation.focusBanner != nil
                || presentation.messagePreview != nil {
                notchSurface(size: currentSurfaceSize)
                    .frame(
                        width: currentSurfaceSize.width,
                        height: currentSurfaceSize.height
                    )
                    .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
            }

            ZStack(alignment: .top) {
                if presentation.isMessageBannerVisible,
                   let message = presentation.messagePreview {
                    messageActivity(message)
                        .transition(
                            .asymmetric(
                                insertion: .opacity.animation(
                                    .easeOut(duration: motionDuration(0.26))
                                        .delay(motionDuration(0.10))
                                ),
                                removal: .opacity.animation(.easeIn(duration: motionDuration(0.13)))
                            )
                        )
                        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
                } else if presentation.isFocusBannerVisible,
                          let focusBanner = presentation.focusBanner {
                    focusActivity(focusBanner)
                        .transition(
                            .asymmetric(
                                insertion: .opacity.animation(
                                    .easeOut(duration: motionDuration(0.24))
                                        .delay(motionDuration(0.10))
                                ),
                                removal: .opacity.animation(.easeIn(duration: motionDuration(0.12)))
                            )
                        )
                        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
                } else if presentation.isChargingBannerVisible,
                   let chargingStatus = presentation.chargingStatus {
                    chargingActivity(chargingStatus)
                        .transition(
                            .asymmetric(
                                insertion: .opacity.animation(
                                    .easeOut(duration: motionDuration(0.24))
                                        .delay(motionDuration(0.10))
                                ),
                                removal: .opacity.animation(.easeIn(duration: motionDuration(0.12)))
                            )
                        )
                        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
                } else if presentation.isTrackChangeBannerVisible,
                          let item = service.item {
                    trackChangeActivity(for: item)
                        .transition(
                            .asymmetric(
                                insertion: .opacity.animation(
                                    .easeOut(duration: motionDuration(0.24))
                                        .delay(motionDuration(0.10))
                                ),
                                removal: .opacity.animation(.easeIn(duration: motionDuration(0.12)))
                            )
                        )
                        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
                } else if let item = service.item {
                    collapsedActivity(for: item)
                        .opacity(presentation.isExpanded ? 0 : 1)
                        .scaleEffect(presentation.isExpanded ? 0.985 : 1, anchor: .top)
                        .animation(.easeOut(duration: motionDuration(0.11)), value: presentation.isExpanded)
                        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)

                    expandedPlayer(for: item)
                        .opacity(presentation.isExpanded ? 1 : 0)
                        .scaleEffect(presentation.isExpanded ? 1 : 0.985, anchor: .top)
                        .offset(y: presentation.isExpanded ? 0 : -1)
                        .animation(.easeOut(duration: motionDuration(0.13)), value: presentation.isExpanded)
                        .allowsHitTesting(presentation.isExpanded)
                        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
                } else if presentation.hasTimer {
                    collapsedTimerActivity
                        .opacity(presentation.isExpanded ? 0 : 1)
                        .scaleEffect(presentation.isExpanded ? 0.985 : 1, anchor: .top)
                        .animation(.easeOut(duration: motionDuration(0.11)), value: presentation.isExpanded)
                        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)

                    expandedTimerActivity
                        .opacity(presentation.isExpanded ? 1 : 0)
                        .scaleEffect(presentation.isExpanded ? 1 : 0.985, anchor: .top)
                        .offset(y: presentation.isExpanded ? 0 : -1)
                        .animation(.easeOut(duration: motionDuration(0.13)), value: presentation.isExpanded)
                        .allowsHitTesting(presentation.isExpanded)
                        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
                }
            }
            .mask(
                notchShape(size: currentSurfaceSize)
                    .fill(.white)
                    .frame(width: currentSurfaceSize.width, height: currentSurfaceSize.height)
                    .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
            )
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .animation(
            motionSpring(response: 0.46, dampingFraction: 0.88, blendDuration: 0.12),
            value: presentation.isExpanded
        )
        .animation(.easeInOut(duration: motionDuration(0.22)), value: presentation.hasTimer)
        .animation(
            motionSpring(response: 0.62, dampingFraction: 0.90, blendDuration: 0.18),
            value: presentation.isChargingBannerVisible
        )
        .animation(
            motionSpring(response: 0.62, dampingFraction: 0.90, blendDuration: 0.18),
            value: presentation.isFocusBannerVisible
        )
        .animation(
            motionSpring(response: 0.62, dampingFraction: 0.90, blendDuration: 0.18),
            value: presentation.isTrackChangeBannerVisible
        )
        .animation(
            motionSpring(response: 0.62, dampingFraction: 0.90, blendDuration: 0.18),
            value: presentation.isMessageBannerVisible
        )
    }

    private var visibleSurfaceSize: NSSize {
        if presentation.isExpanded, service.item == nil, presentation.hasTimer {
            return timerExpandedSize
        }
        return playerExpandedSize
    }

    private var currentSurfaceSize: NSSize {
        if presentation.isMessageBannerVisible {
            return messageExpandedSize
        }
        return presentation.isExpanded ? visibleSurfaceSize : compactSize
    }

    private func messageActivity(_ message: IncomingMessagePreview) -> some View {
        VStack(spacing: 10) {
            Button {
                onOpenMessage(message)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    messageAvatar(for: message)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Messages")
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .foregroundStyle(messagesGreen)

                            Spacer(minLength: 8)

                            HStack(spacing: 4) {
                                Text("now")
                                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8, weight: .bold))
                            }
                            .foregroundStyle(.white.opacity(0.42))
                        }

                        Text(message.sender)
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(message.body)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open conversation with \(message.sender) in Messages")

            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    if quickReplyText.isEmpty {
                        Text("iMessage")
                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.48))
                    }

                    TextField("", text: $quickReplyText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.96))
                        .focused($isQuickReplyFocused)
                        .onSubmit {
                            submitQuickReply(to: message)
                        }
                }

                Button {
                    submitQuickReply(to: message)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(
                            Circle().fill(iMessageBlue)
                        )
                }
                .buttonStyle(.plain)
                .disabled(quickReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(
                    quickReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? 0.42
                        : 1
                )
            }
            .padding(.leading, 13)
            .padding(.trailing, 6)
            .frame(height: 38)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.08))
                    .overlay(
                        Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1)
                    )
            )
        }
        .padding(.horizontal, 38)
        .padding(.top, max(11, notchDepth + 8))
        .padding(.bottom, 12)
        .frame(width: messageExpandedSize.width, height: messageExpandedSize.height)
        .onChange(of: message.rowID) { _ in
            quickReplyText = ""
        }
    }

    private func messageAvatar(for message: IncomingMessagePreview) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let avatarData = message.avatarData,
                   let image = NSImage(data: avatarData) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.28), Color.white.opacity(0.12)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay {
                            Text(messageInitials(message.sender))
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.9))
                        }
                }
            }
            .frame(width: 46, height: 46)
            .clipShape(Circle())

            ZStack {
                Circle().fill(messagesGreen)
                Image(systemName: "message.fill")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 18, height: 18)
            .overlay(Circle().stroke(Color.black, lineWidth: 2))
            .offset(x: 2, y: 2)
        }
        .frame(width: 48, height: 48)
        .accessibilityLabel("Messages from \(message.sender)")
    }

    private func messageInitials(_ name: String) -> String {
        let parts = name.split(separator: " ").prefix(2)
        let initials = parts.reduce(into: "") { result, part in
            if let first = part.first { result.append(first) }
        }
        return initials.isEmpty ? "M" : initials.uppercased()
    }

    private func submitQuickReply(to message: IncomingMessagePreview) {
        let reply = quickReplyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty else { return }
        quickReplyText = ""
        isQuickReplyFocused = false
        onReply(message, reply)
    }

    private func chargingActivity(_ status: NotchBatteryStatus) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 9.5, weight: .bold))

                Text("Charging")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
            }
            .foregroundStyle(Color.green)

            Spacer(minLength: 0)

            HStack(spacing: 7) {
                Text("\(status.percentage)%")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.92))

                Image(systemName: batterySymbol(for: status.percentage))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.green)
            }
        }
        // The body narrows below its top edge. This extra inset keeps both
        // content groups comfortably inside the tapered shoulders.
        .padding(.horizontal, 38)
        .frame(width: chargingCollapsedSize.width, height: chargingCollapsedSize.height)
    }

    private func focusActivity(_ banner: FocusBannerState) -> some View {
        let tint = focusTintColor(named: banner.tintColorName)

        return HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: banner.symbolName)
                    .font(.system(size: 10.5, weight: .bold))

                Text(banner.name)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
            }
            .foregroundStyle(tint)

            Spacer(minLength: 0)

            Text(banner.isEnabled ? "On" : "Off")
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .foregroundStyle(banner.isEnabled ? tint : Color.white.opacity(0.62))
        }
        .padding(.horizontal, 34)
        .frame(width: focusCollapsedSize.width, height: focusCollapsedSize.height)
    }

    private func focusTintColor(named name: String) -> Color {
        switch name.lowercased() {
        case let value where value.contains("purple"): return .purple
        case let value where value.contains("mint"): return .mint
        case let value where value.contains("teal"): return .teal
        case let value where value.contains("blue"): return .blue
        case let value where value.contains("orange"): return .orange
        case let value where value.contains("red"): return .red
        case let value where value.contains("pink"): return .pink
        case let value where value.contains("green"): return .green
        default: return .indigo
        }
    }

    private func batterySymbol(for percentage: Int) -> String {
        switch percentage {
        case 76...: return "battery.100"
        case 51...: return "battery.75"
        case 26...: return "battery.50"
        case 1...: return "battery.25"
        default: return "battery.0"
        }
    }

    private func trackChangeActivity(for item: NowPlayingItem) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                artworkMark(for: item.source, size: 20)

                VStack(alignment: .leading, spacing: 0) {
                    Text(item.title)
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.94))

                    Text(item.artist.nilIfBlank ?? item.source.displayName)
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.54))
                }
                .lineLimit(1)
                .frame(width: 136, alignment: .leading)
            }

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                Text(item.source.displayName)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.58))

                if item.isPlaying {
                    EqualizerMark(
                        isAnimating: true,
                        durationScale: settingsStore.performanceMode.equalizerDurationScale
                    )
                        .frame(width: 18, height: 16)
                } else {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.68))
                }
            }
        }
        .padding(.horizontal, 38)
        .frame(width: trackChangeCollapsedSize.width, height: trackChangeCollapsedSize.height)
    }

    private var expandedTimerActivity: some View {
        Group {
            if presentation.timerFinished {
                BreakCelebrationView(accent: timerAccent, onDone: onStopTimer)
                    .padding(.horizontal, 24)
                    .padding(.top, max(10, notchDepth + 3))
                    .padding(.bottom, 7)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    HStack(spacing: 15) {
                        timerProgressRing(at: context.date)

                        VStack(alignment: .leading, spacing: 1) {
                            Text("Focus session")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.62))

                            Text(timerTimeText(presentation.remainingTime(at: context.date)))
                                .font(.system(size: 24, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(timerAccent)

                            Text(timerEndDescription)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.46))
                        }

                        Spacer(minLength: 0)

                        Button(action: onStopTimer) {
                            HStack(spacing: 6) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text("End")
                                    .font(.system(size: 11, weight: .bold))
                            }
                            .foregroundStyle(.white.opacity(0.86))
                            .padding(.horizontal, 13)
                            .frame(height: 32)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(.white.opacity(0.065))
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(.white.opacity(0.10), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("End timer")
                    }
                    .padding(.horizontal, 42)
                    .padding(.top, max(18, notchDepth + 10))
                    .padding(.bottom, 14)
                }
            }
        }
        .frame(width: timerExpandedSize.width, height: timerExpandedSize.height)
    }

    private var collapsedTimerActivity: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 0) {
                compactTimerProgressRing(at: context.date)

                Spacer(minLength: 0)

                Text(timerTimeText(presentation.remainingTime(at: context.date)))
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(timerAccent)
            }
            .padding(.horizontal, 24)
            .frame(width: compactSize.width, height: compactSize.height)
        }
    }

    private func compactTimerProgressRing(at date: Date) -> some View {
        ZStack {
            Circle()
                .stroke(timerAccent.opacity(0.28), lineWidth: 2.4)

            Circle()
                .trim(from: 0, to: timerProgress(at: date))
                .stroke(
                    timerAccent,
                    style: StrokeStyle(lineWidth: 2.4, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            Capsule(style: .continuous)
                .fill(timerAccent)
                .frame(width: 2, height: 5)
                .offset(y: -2)
        }
        .frame(width: 17, height: 17)
    }

    private func collapsedActivity(for item: NowPlayingItem) -> some View {
        HStack(spacing: 8) {
            artworkMark(for: item.source, size: 20)

            Spacer(minLength: 0)

            if presentation.hasTimer {
                compactTimerIndicator
            }

            if item.isPlaying {
                EqualizerMark(
                    isAnimating: true,
                    durationScale: settingsStore.performanceMode.equalizerDurationScale
                )
                    .frame(width: 18, height: 16)
                    .accessibilityLabel("Audio playing")
            } else {
                Image(systemName: "play.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.74))
                    .frame(width: 18, height: 16)
            }
        }
        // Keep both marks centered in the small wings beside the physical
        // camera housing. An explicit equalizer frame prevents AppKit's
        // representable from collapsing to zero during compact transitions.
        .padding(.horizontal, 12)
        .frame(width: compactSize.width, height: compactSize.height)
    }

    private var compactTimerIndicator: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(timerTimeText(presentation.remainingTime(at: context.date)))
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(timerAccent)
        }
    }

    private func expandedPlayer(for item: NowPlayingItem) -> some View {
        let displayedPosition = scrubProgress.map { $0 * item.duration } ?? item.position

        return HStack(spacing: 16) {
            expandedArtwork(for: item)

            VStack(spacing: 5) {
                Text(item.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .center)

                Text(trackSubtitle(for: item))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 29, alignment: .top)

                HStack(spacing: 8) {
                    Text(item.source == .quran
                         ? "Ayah \(max(1, Int(displayedPosition.rounded())))"
                         : timeText(displayedPosition))

                    MediaProgressScrubber(
                        value: seekBinding(for: item),
                        accentColor: appearanceAccent,
                        onCommit: { progress in
                            service.seek(to: progress * item.duration)
                            scrubProgress = nil
                        }
                    )

                    Text(item.source == .quran
                         ? "\(Int(item.duration)) total"
                         : "−\(timeText(max(0, item.duration - displayedPosition)))")
                }
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.92))

                HStack(spacing: 31) {
                    ExpandedMediaButton(icon: "backward.end.fill", action: service.previousTrack)
                    ExpandedMediaButton(
                    icon: item.isPlaying ? "pause.fill" : "play.fill",
                    isPrimary: true,
                    action: service.togglePlayback
                )
                    ExpandedMediaButton(icon: "forward.end.fill", action: service.nextTrack)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity)

            if presentation.hasTimer {
                activeTimerBadge
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, max(18, notchDepth + 7))
        .padding(.bottom, 11)
        .frame(width: playerExpandedSize.width, height: playerExpandedSize.height)
    }

    private func expandedArtwork(for item: NowPlayingItem) -> some View {
        ZStack {
            if let artwork = service.artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.white.opacity(0.96))

                Image(systemName: "music.note")
                    .font(.system(size: 43, weight: .medium))
                    .foregroundStyle(.black.opacity(0.18))

                Button("Get Cover") {
                    service.retryArtwork()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule(style: .continuous).fill(appearanceAccent))
            }
        }
        .frame(width: 96, height: 96)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func trackSubtitle(for item: NowPlayingItem) -> String {
        let artist = item.artist.nilIfBlank ?? item.source.displayName
        guard let album = item.album.nilIfBlank else { return artist }
        return "\(artist) — \(album)"
    }

    private var activeTimerBadge: some View {
        Button(action: onStopTimer) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 4) {
                    Text(timerTimeText(presentation.remainingTime(at: context.date)))
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .monospacedDigit()

                    Image(systemName: "xmark")
                        .font(.system(size: 7.5, weight: .bold))
                }
                .foregroundStyle(timerAccent)
                .frame(height: 27)
                .padding(.horizontal, 4)
            }
        }
        .buttonStyle(.plain)
        .help("Cancel timer")
    }

    private func timerProgressRing(at date: Date) -> some View {
        ZStack {
            Circle()
                .stroke(.white.opacity(0.10), lineWidth: 5)

            Circle()
                .trim(from: 0, to: timerProgress(at: date))
                .stroke(
                    timerAccent,
                    style: StrokeStyle(lineWidth: 5, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .shadow(color: timerAccent.opacity(0.45), radius: 3)

            Image(systemName: "timer")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(timerAccent)
        }
        .frame(width: 58, height: 58)
    }

    private var timerEndDescription: String {
        guard let timerEndDate = presentation.timerEndDate else {
            return "Counting down"
        }

        return "Ends \(timerEndDate.formatted(date: .omitted, time: .shortened))"
    }

    @ViewBuilder
    private func artworkMark(for source: NowPlayingItem.Source, size: CGFloat) -> some View {
        if let artwork = service.artwork {
            Image(nsImage: artwork)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
        } else {
            Image(systemName: source == .music ? "music.note" : "waveform")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
                        .fill(.white.opacity(0.12))
                )
        }
    }

    private func seekBinding(for item: NowPlayingItem) -> Binding<Double> {
        Binding(
            get: { scrubProgress ?? item.progress },
            set: { scrubProgress = $0 }
        )
    }

    private func timeText(_ seconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    private func timerTimeText(_ seconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(seconds.rounded()))
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    private func timerProgress(at date: Date) -> CGFloat {
        guard presentation.timerDuration > 0 else { return 0 }
        return CGFloat(presentation.remainingTime(at: date) / presentation.timerDuration)
    }

    private func notchSurface(size: NSSize) -> some View {
        let isHangingSurface = presentation.isExpanded || presentation.isMessageBannerVisible

        return notchShape(size: size)
            .fill(Color(red: 0, green: 0, blue: 0, opacity: 1))
            .shadow(
                color: .black.opacity(isHangingSurface ? 0.28 : 0.08),
                radius: isHangingSurface ? 9 : 2,
                y: isHangingSurface ? 4 : 1
            )
    }

    private func notchShape(size: NSSize) -> HangingNotchExpansionShape {
        if presentation.isMessageBannerVisible {
            return HangingNotchExpansionShape(
                lowerInset: min(21, size.width * 0.05),
                shoulderDepth: min(34, size.height * 0.31),
                bottomRadius: 25
            )
        }

        if !presentation.isExpanded {
            return HangingNotchExpansionShape(
                lowerInset: min(11, size.width * 0.03),
                shoulderDepth: min(13, size.height * 0.40),
                bottomRadius: min(10, size.height * 0.31)
            )
        }

        return HangingNotchExpansionShape(
            lowerInset: min(22, size.width * 0.06),
            shoulderDepth: min(38, size.height * 0.34),
            bottomRadius: 28
        )
    }
}

/// A hardware-attached shelf: its top edge is the widest point and the sides
/// ease inward as they descend. This is intentionally the inverse of a popup
/// whose narrow top grows wider toward the bottom.
private struct HangingNotchExpansionShape: Shape {
    var lowerInset: CGFloat
    var shoulderDepth: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get {
            AnimatablePair(
                lowerInset,
                AnimatablePair(shoulderDepth, bottomRadius)
            )
        }
        set {
            lowerInset = newValue.first
            shoulderDepth = newValue.second.first
            bottomRadius = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let inset = min(max(lowerInset, 0), rect.width * 0.22)
        let shoulder = min(max(shoulderDepth, 1), rect.height * 0.55)
        let radius = min(
            max(bottomRadius, 0),
            (rect.width - inset * 2) / 2,
            max(0, rect.height - shoulder)
        )

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addCurve(
            to: CGPoint(x: rect.maxX - inset, y: rect.minY + shoulder),
            control1: CGPoint(x: rect.maxX - inset * 0.12, y: rect.minY),
            control2: CGPoint(x: rect.maxX - inset, y: rect.minY + shoulder * 0.48)
        )
        path.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.maxY - radius))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - inset - radius, y: rect.maxY),
            control: CGPoint(x: rect.maxX - inset, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX + inset + radius, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + inset, y: rect.maxY - radius),
            control: CGPoint(x: rect.minX + inset, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX + inset, y: rect.minY + shoulder))
        path.addCurve(
            to: CGPoint(x: rect.minX, y: rect.minY),
            control1: CGPoint(x: rect.minX + inset, y: rect.minY + shoulder * 0.48),
            control2: CGPoint(x: rect.minX + inset * 0.12, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

private struct MediaProgressScrubber: View {
    @Binding var value: Double
    var accentColor: Color = .white
    let onCommit: (Double) -> Void

    @State private var isDragging = false
    @State private var isHovering = false

    var body: some View {
        GeometryReader { proxy in
            let boundedValue = min(max(value, 0), 1)
            let trackWidth = max(proxy.size.width, 1)
            let thumbSize: CGFloat = isDragging ? 10 : 8

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(.white.opacity(isHovering || isDragging ? 0.18 : 0.12))
                    .frame(height: 3)

                Capsule(style: .continuous)
                    .fill(accentColor.opacity(0.92))
                    .frame(width: max(3, trackWidth * boundedValue), height: 3)

                Circle()
                    .fill(accentColor)
                    .frame(width: thumbSize, height: thumbSize)
                    .offset(x: min(
                        max(0, trackWidth * boundedValue - thumbSize / 2),
                        trackWidth - thumbSize
                    ))
                    .opacity(isDragging ? 1 : 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        isDragging = true
                        value = min(max(gesture.location.x / trackWidth, 0), 1)
                    }
                    .onEnded { gesture in
                        let committedValue = min(max(gesture.location.x / trackWidth, 0), 1)
                        value = committedValue
                        isDragging = false
                        onCommit(committedValue)
                    }
            )
        }
        .frame(height: 14)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .animation(.easeOut(duration: 0.14), value: isDragging)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(Int(min(max(value, 0), 1) * 100)) percent")
        .accessibilityAdjustableAction { direction in
            let step = 0.05
            switch direction {
            case .increment:
                value = min(value + step, 1)
            case .decrement:
                value = max(value - step, 0)
            @unknown default:
                return
            }
            onCommit(value)
        }
    }
}

private struct NotchTransportButton: View {
    let icon: String
    var isPrimary = false
    var isDismiss = false
    var tint: Color = .white
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: isPrimary ? 10.5 : 9.5, weight: .semibold))
                .foregroundStyle(foregroundColor)
                .frame(width: isPrimary ? 24 : 21, height: isPrimary ? 24 : 21)
                .background(buttonBackground)
                .clipShape(Circle())
                .scaleEffect(isHovering ? 1.08 : 1)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.spring(response: 0.20, dampingFraction: 0.72), value: isHovering)
    }

    private var foregroundColor: Color {
        if isPrimary { return .black.opacity(0.86) }
        if isDismiss { return .white.opacity(isHovering ? 0.82 : 0.42) }
        return .white.opacity(isHovering ? 0.98 : 0.78)
    }

    @ViewBuilder
    private var buttonBackground: some View {
        if isPrimary {
            Circle().fill(tint.opacity(isHovering ? 1 : 0.90))
        } else if isHovering {
            Circle().fill(.white.opacity(0.14))
        } else {
            Color.clear
        }
    }
}

private struct ExpandedMediaButton: View {
    let icon: String
    var isPrimary = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: isPrimary ? 21 : 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 32)
                .background(
                    Circle()
                        .fill(.white.opacity(isHovering ? 0.12 : 0))
                )
                .scaleEffect(isHovering ? 1.07 : 1)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.spring(response: 0.20, dampingFraction: 0.76), value: isHovering)
    }
}

private struct BreakCelebrationView: View {
    let accent: Color
    let onDone: () -> Void

    @State private var contentIsVisible = false
    @State private var burstIsExpanded = false

    var body: some View {
        ZStack {
            ForEach(0..<10, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(accent.opacity(burstIsExpanded ? 0 : 0.88))
                    .frame(width: 3, height: 8)
                    .offset(y: burstIsExpanded ? -42 : -17)
                    .rotationEffect(.degrees(Double(index) * 36))
            }

            HStack(spacing: 13) {
                Image(systemName: "cup.and.saucer.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(accent)
                    .symbolRenderingMode(.monochrome)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Break!")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)

                    Text("Time to recharge")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(accent)
                }

                Spacer(minLength: 8)

                Button("Done", action: onDone)
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(Capsule(style: .continuous).fill(accent))
            }
            .opacity(contentIsVisible ? 1 : 0)
            .scaleEffect(contentIsVisible ? 1 : 0.76)
            .offset(y: contentIsVisible ? 0 : -7)
        }
        .onAppear {
            withAnimation(.spring(response: 0.48, dampingFraction: 0.70)) {
                contentIsVisible = true
            }
            withAnimation(.easeOut(duration: 0.72).delay(0.08)) {
                burstIsExpanded = true
            }
        }
    }
}

private struct EqualizerMark: NSViewRepresentable {
    let isAnimating: Bool
    let durationScale: Double

    func makeNSView(context: Context) -> EqualizerAnimationView {
        let view = EqualizerAnimationView()
        view.setDurationScale(durationScale)
        view.setAnimating(isAnimating)
        return view
    }

    func updateNSView(_ nsView: EqualizerAnimationView, context: Context) {
        nsView.setDurationScale(durationScale)
        nsView.setAnimating(isAnimating)
    }

    static func dismantleNSView(_ nsView: EqualizerAnimationView, coordinator: ()) {
        nsView.stopAnimations()
    }
}

private final class EqualizerAnimationView: NSView {
    private let bars: [CALayer]
    private var isAnimating = false
    private var durationScale = 1.0

    override init(frame frameRect: NSRect) {
        bars = (0..<3).map { _ in
            let layer = CALayer()
            layer.backgroundColor = NSColor.white.withAlphaComponent(0.74).cgColor
            layer.cornerRadius = 1
            return layer
        }

        super.init(frame: frameRect)
        wantsLayer = true
        bars.forEach { layer?.addSublayer($0) }
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 18, height: 16)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()

        if window != nil, isAnimating {
            startAnimationsIfNeeded()
        } else if window == nil {
            stopAnimations()
        }
    }

    override func layout() {
        super.layout()

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let staticHeights: [CGFloat] = [7, 11, 7]
        for (index, bar) in bars.enumerated() {
            let height = isAnimating ? 12 : staticHeights[index]
            bar.frame = CGRect(
                x: 2 + CGFloat(index) * 5,
                y: (bounds.height - height) / 2,
                width: 2,
                height: height
            )
            bar.cornerRadius = 1
        }

        CATransaction.commit()

        startAnimationsIfNeeded()
    }

    func setAnimating(_ shouldAnimate: Bool) {
        guard shouldAnimate != isAnimating else { return }
        isAnimating = shouldAnimate

        if shouldAnimate {
            needsLayout = true
        } else {
            stopAnimations()
            needsLayout = true
        }
    }

    func setDurationScale(_ newScale: Double) {
        let boundedScale = min(2, max(0.65, newScale))
        guard abs(boundedScale - durationScale) > 0.001 else { return }
        durationScale = boundedScale
        stopAnimations()
        startAnimationsIfNeeded()
    }

    func stopAnimations() {
        bars.forEach { $0.removeAnimation(forKey: "equalizer") }
    }

    private func startAnimationsIfNeeded() {
        guard isAnimating,
              window != nil,
              bars.first?.animation(forKey: "equalizer") == nil else { return }
        startAnimations()
    }

    private func startAnimations() {
        let values: [[CGFloat]] = [
            [0.42, 0.95, 0.58, 0.82, 0.42],
            [0.72, 0.46, 1.00, 0.62, 0.72],
            [0.50, 0.78, 0.44, 0.96, 0.50]
        ]
        let durations: [CFTimeInterval] = [0.92, 1.08, 0.98]

        for (index, bar) in bars.enumerated() {
            let animation = CAKeyframeAnimation(keyPath: "transform.scale.y")
            animation.values = values[index]
            animation.keyTimes = [0, 0.25, 0.5, 0.75, 1]
            animation.duration = durations[index] * durationScale
            animation.beginTime = CACurrentMediaTime() + Double(index) * 0.08
            animation.repeatCount = .infinity
            animation.calculationMode = .cubic
            animation.isRemovedOnCompletion = true
            bar.add(animation, forKey: "equalizer")
        }
    }
}
