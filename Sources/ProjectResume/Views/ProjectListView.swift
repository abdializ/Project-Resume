import AppKit
import SwiftUI

@MainActor
private final class ApplicationIconCache {
    static let shared = ApplicationIconCache()

    private let images = NSCache<NSString, NSImage>()

    private init() {
        // Icons are small, but cap both dimensions so a long session cannot
        // turn the cache into a memory leak when many applications are seen.
        images.countLimit = 64
        images.totalCostLimit = 6 * 1_024 * 1_024
    }

    func image(forPath path: String, pointSize: CGFloat) -> NSImage {
        let pixelSize = max(Int((pointSize * 2).rounded()), 1)
        let key = "\(path)|\(pixelSize)" as NSString
        if let cached = images.object(forKey: key) {
            return cached
        }

        let workspaceIcon = NSWorkspace.shared.icon(forFile: path)
        let icon = (workspaceIcon.copy() as? NSImage) ?? workspaceIcon
        icon.size = NSSize(width: pixelSize, height: pixelSize)
        images.setObject(icon, forKey: key, cost: pixelSize * pixelSize * 4)
        return icon
    }
}

struct ProjectListView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var store: ProjectStore
    let launcher: ProjectLauncher
    let sessionTracker: SessionTracker
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var sparkleUpdateService: SparkleUpdateService

    @State private var selection: Project.ID?
    @State private var editorContext: ProjectEditorContext?
    @State private var projectPendingDeletion: Project?
    @State private var userAlert: UserAlert?
    @State private var contentMode: ContentMode = .projects
    @State private var selectedSettingsSection: InAppSettingsSection = .general
    @State private var sidebarWidthOverride: CGFloat?
    @State private var sidebarCollapsed = false
    @State private var dragStartSidebarWidth: CGFloat?
    @State private var notePanelPresented = false
    @State private var noteDraft = ""
    @State private var noteSaveTask: Task<Void, Never>?
    @State private var workspaceDetailsExpanded = false
    @State private var sidebarScrollOffset: CGFloat = 0
    @State private var detailScrollOffset: CGFloat = 0
    
    private class HoverStateTracker {
        var lastX: CGFloat = .infinity
    }
    
    @State private var hoverStateTracker = HoverStateTracker()
    @State private var sidebarHoverRevealTask: Task<Void, Never>?
    @State private var sidebarHoverCollapseTask: Task<Void, Never>?
    @State private var sidebarHoverActivated = false
    @State private var timerSetupPresented = false

    private var appAccentColor: Color {
        settingsStore.accentTheme.resolvedAccentColor(for: colorScheme)
    }

    private var activeStatusColor: Color {
        Color.secondary.opacity(0.7)
    }

    private var themedDarkSurfaceColor: Color {
        Color(white: 0.09)
    }

    private var deleteConfirmationPresented: Binding<Bool> {
        Binding(
            get: { projectPendingDeletion != nil },
            set: { isPresented in
                if !isPresented {
                    projectPendingDeletion = nil
                }
            }
        )
    }

    private var selectedProject: Project? {
        store.projects.first { $0.id == selection }
    }

    private var totalSavedLinks: Int {
        store.projects.reduce(0) { $0 + $1.urls.count }
    }

    private var totalSavedApps: Int {
        store.projects.reduce(0) { $0 + $1.apps.count }
    }

    private var favoriteProjects: [Project] {
        store.favoriteProjects
    }

    private var recentProjects: [Project] {
        store.recentProjects.filter { !$0.isFavorite }
    }

    private var historyProjects: [Project] {
        let featuredIDs = Set(favoriteProjects.map(\.id) + recentProjects.map(\.id))
        return store.projects.filter { !featuredIDs.contains($0.id) }
    }

    private var sessionUptime: String {
        let elapsed = max(0, Int(sessionTracker.trackedApplications.map(\.accumulatedFocusTime).reduce(0, +)))
        let hours = elapsed / 3600
        let minutes = (elapsed % 3600) / 60

        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }

        return "\(max(1, minutes))m"
    }

    private var trackedApps: [TrackedApplicationUsage] {
        Array(sessionTracker.trackedApplications.prefix(6))
    }

    private var titlebarBlurActive: Bool {
        // detailScrollOffset starts at ~40-44 due to chromeTopInset.
        // Trigger the blur instantly as soon as they scroll down.
        detailScrollOffset < 38
    }

    var body: some View {
        GeometryReader { proxy in
            let compactLayout = proxy.size.width < 980
            let defaultSidebarWidth = compactLayout ? 240.0 : 280.0
            let minSidebarWidth = compactLayout ? 200.0 : 220.0
            let maxSidebarWidth = max(minSidebarWidth, min(460.0, proxy.size.width - 480.0))
            let resolvedSidebarWidth = min(max(sidebarWidthOverride ?? defaultSidebarWidth, minSidebarWidth), maxSidebarWidth)
            let visibleSidebarWidth = sidebarCollapsed ? 0.0 : resolvedSidebarWidth
            let chromeTopInset = compactLayout ? 40.0 : 44.0
            let contentOuterInset = compactLayout ? 6.0 : 6.0
            let contentVerticalInset = compactLayout ? 6.0 : 6.0
            let rawContentWidth = max(560.0, proxy.size.width - visibleSidebarWidth - 56.0)
            let contentMaxWidth = notePanelPresented
                ? rawContentWidth
                : max(920.0, min(sidebarCollapsed ? 1400.0 : 1220.0, rawContentWidth))

            ZStack {
                sidebarSurfaceBackground
                    .frame(width: visibleSidebarWidth > 0 ? visibleSidebarWidth + 28 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
                    .opacity(visibleSidebarWidth > 0 ? 1 : 0)

                HStack(spacing: 0) {
                    sidebar(compactLayout: compactLayout, chromeTopInset: chromeTopInset)
                        .frame(width: resolvedSidebarWidth)
                        .frame(width: visibleSidebarWidth, alignment: .trailing)
                        .clipped()
                        .contentShape(Rectangle())
                        .overlay(alignment: .trailing) {
                            sidebarResizeHandle(maxSidebarWidth: maxSidebarWidth, minSidebarWidth: minSidebarWidth)
                        }

                    ZStack {
                        sidebarSurfaceBackground

                        contentPane(
                            chromeTopInset: chromeTopInset,
                            sidebarCollapsed: sidebarCollapsed,
                            contentMaxWidth: contentMaxWidth
                        )
                            .padding(.top, contentVerticalInset)
                            .padding(.bottom, contentVerticalInset)
                            .padding(.trailing, contentOuterInset)
                            .padding(.leading, sidebarCollapsed ? contentOuterInset : 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(Rectangle())
                }
            }
            .ignoresSafeArea(.container, edges: .top)
            .onContinuousHover(coordinateSpace: .local) { phase in
                handleContinuousHover(phase: phase, hoverWidth: resolvedSidebarWidth)
            }
            .onAppear {
                postSidebarChromeLayout(sidebarWidth: visibleSidebarWidth, sidebarCollapsed: sidebarCollapsed)
            }
            .onChange(of: compactLayout) { isCompact in
                let updatedDefault = isCompact ? 240.0 : 280.0
                if sidebarWidthOverride == nil {
                    sidebarWidthOverride = updatedDefault
                }
            }
            .onChange(of: visibleSidebarWidth) { updatedWidth in
                postSidebarChromeLayout(sidebarWidth: updatedWidth, sidebarCollapsed: sidebarCollapsed)
            }
            .onChange(of: sidebarCollapsed) { isCollapsed in
                postSidebarChromeLayout(sidebarWidth: visibleSidebarWidth, sidebarCollapsed: isCollapsed)
            }
        }
        .tint(appAccentColor)
        .background(MainWindowConfigurator())
        .sheet(item: $editorContext) { context in
            ProjectFormView(
                initialProject: context.project,
                initialDraft: context.draft,
                settingsStore: settingsStore,
                isVSCodeInstalled: launcher.isVSCodeInstalled
            ) { draft in
                save(draft.buildProject())
            }
        }
        .sheet(isPresented: $timerSetupPresented) {
            TimerSetupSheet(accentColor: appAccentColor) { minutes in
                NotificationCenter.default.post(
                    name: .projectResumeStartNotchTimerRequested,
                    object: nil,
                    userInfo: ["minutes": minutes]
                )
                timerSetupPresented = false
            }
        }
        .confirmationDialog(
            projectPendingDeletion.map { "Delete \"\($0.name)\"?" } ?? "Delete Project?",
            isPresented: deleteConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Delete Project", role: .destructive) {
                if let projectPendingDeletion {
                    delete(projectPendingDeletion)
                }

                projectPendingDeletion = nil
            }

            Button("Cancel", role: .cancel) {
                projectPendingDeletion = nil
            }
        } message: {
            Text("This removes the saved profile only. It does not delete files or applications.")
        }
        .alert(item: $userAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("OK"))
            )
        }
        .onAppear {
            syncSelection()
            syncNoteDraft()
            presentStoreErrorIfNeeded()
            if sparkleUpdateService.isRunningBetaBuild {
                sparkleUpdateService.configure(feedDirectoryPath: settingsStore.betaUpdateDirectoryPath)
            }
        }
        .onChange(of: store.projects) { _ in
            syncSelection()
            syncNoteDraft()
        }
        .onChange(of: selection) { _ in
            syncNoteDraft()
        }
        .onReceive(NotificationCenter.default.publisher(for: .projectResumeCaptureSessionRequested)) { _ in
            captureSession()
        }
        .onReceive(NotificationCenter.default.publisher(for: .projectResumeNewProjectRequested)) { _ in
            contentMode = .projects
            editorContext = .create
        }
        .onReceive(NotificationCenter.default.publisher(for: .projectResumeShowSettingsRequested)) { _ in
            selectedSettingsSection = .general
            contentMode = .settings
        }
        .onReceive(NotificationCenter.default.publisher(for: .projectResumeShowGuideRequested)) { _ in
            openWindow(id: "guide")
        }
        .onReceive(NotificationCenter.default.publisher(for: .projectResumeRefreshProjectRequested)) { _ in
            refreshSelectedProjectFromSession()
        }
        .onReceive(NotificationCenter.default.publisher(for: .projectResumeOpenProjectRequested)) { notification in
            handleOpenProjectRequest(notification)
        }
        .overlay {
            if settingsStore.shouldShowOnboarding {
                OnboardingWelcomeView(
                    accentColor: appAccentColor,
                    darkCanvasColor: Color(white: 0.055),
                    playSound: settingsStore.playOnboardingSound,
                    onCreateProject: {
                        settingsStore.completeOnboarding()
                        contentMode = .projects
                        editorContext = .create
                    },
                    onCaptureSession: {
                        settingsStore.completeOnboarding()
                        captureSession()
                    },
                    onSkip: {
                        settingsStore.completeOnboarding()
                    }
                )
                .transition(.opacity)
                .zIndex(50)
            }
        }
    }

    private func sidebar(compactLayout: Bool, chromeTopInset: CGFloat) -> some View {
        ZStack {
            sidebarSurfaceBackground
            Group {
                switch contentMode {
                case .projects:
                    projectsRail(compactLayout: compactLayout, chromeTopInset: chromeTopInset)
                case .settings:
                    settingsRail(chromeTopInset: chromeTopInset)
                }
            }
        }
    }

    private var sidebarSurfaceBackground: some View {
        ZStack {
            Rectangle()
                .fill(colorScheme == .dark ? themedDarkSurfaceColor : Color(white: 0.978))

            Rectangle()
                .fill(sidebarToneOverlay.opacity(colorScheme == .dark ? 0.55 : 0.7))
        }
    }

    private func projectsRail(compactLayout: Bool, chromeTopInset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "rectangle.stack.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(appAccentColor)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(appAccentColor.opacity(colorScheme == .dark ? 0.14 : 0.10))
                        )

                    Text("Project Resume")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(sidebarPrimaryText)

                    Spacer()

                    Button {
                        editorContext = .create
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.04))
                            )
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(sidebarSecondaryText)
                    .help("New Project")
                }

                HStack(spacing: 7) {
                    Button {
                        if let lastProject = store.lastLaunchedProject {
                            launch(lastProject)
                        }
                    } label: {
                        Label("Resume", systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(appAccentColor.opacity(store.lastLaunchedProject == nil ? 0.045 : 0.12))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(store.lastLaunchedProject == nil)
                    .foregroundStyle(store.lastLaunchedProject == nil ? sidebarTertiaryText : sidebarPrimaryText)

                    sidebarToolbarButton(icon: "viewfinder", tooltip: "Capture Session") {
                        captureSession()
                    }

                    sidebarToolbarButton(icon: "timer", tooltip: "Start Timer") {
                        timerSetupPresented = true
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, chromeTopInset)
            .padding(.bottom, 16)

            // MARK: – Project list
            if store.projects.isEmpty {
                EmptyStateView(
                    title: "No Projects Yet",
                    systemImage: "folder.badge.plus",
                    message: "Create a project or capture your current session."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        scrollOffsetProbe(in: "sidebarScroll")

                        if !favoriteProjects.isEmpty {
                            railProjectSection(title: "Favorites", projects: favoriteProjects)
                        }

                        let regularProjects = store.projects.filter { !$0.isFavorite }
                        if !regularProjects.isEmpty {
                            railProjectSection(title: "Workspaces", projects: regularProjects)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .coordinateSpace(name: "sidebarScroll")
                .onPreferenceChange(ScrollOffsetKey.self) { offset in
                    sidebarScrollOffset = offset
                }
            }

            Spacer(minLength: 0)

            Button {
                selectedSettingsSection = .general
                contentMode = .settings
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(sidebarSecondaryText)

                    Text("Settings")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(sidebarSecondaryText)
                }
                .padding(.horizontal, 4)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func settingsRail(chromeTopInset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                Button {
                    contentMode = .projects
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.left")
                        Text("Back to app")
                    }
                    .font(.headline.weight(.medium))
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(InAppSettingsSection.allCases) { section in
                        Button {
                            selectedSettingsSection = section
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: section.systemImage)
                                    .frame(width: 18)

                                Text(section.title)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.headline.weight(.medium))
                            .foregroundStyle(sidebarPrimaryText)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(selectedSettingsSection == section ? Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06) : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, chromeTopInset)

            Spacer()
        }
    }

    // statsStrip replaced by inline sidebarStatChip in the header

    @ViewBuilder
    private func contentPane(chromeTopInset: CGFloat, sidebarCollapsed: Bool, contentMaxWidth: CGFloat) -> some View {
        Group {
            switch contentMode {
            case .projects:
                detailCanvas(
                    chromeTopInset: chromeTopInset,
                    sidebarCollapsed: sidebarCollapsed,
                    contentMaxWidth: contentMaxWidth
                )
            case .settings:
                EmbeddedSettingsDetailView(
                    selectedSection: selectedSettingsSection,
                    settingsStore: settingsStore,
                    sparkleUpdateService: sparkleUpdateService
                )
            }
        }
        .background(detailCanvasBackground)
        .clipShape(contentPaneShape(sidebarCollapsed: sidebarCollapsed))
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.12 : 0.04),
            radius: colorScheme == .dark ? 8 : 12,
            x: 0,
            y: 3
        )
        .overlay(alignment: .leading) {
            if !sidebarCollapsed {
                contentPaneSeam
            }
        }
    }

    private func detailCanvas(chromeTopInset: CGFloat, sidebarCollapsed: Bool, contentMaxWidth: CGFloat) -> some View {
        return GeometryReader { proxy in
            let canvasWidth = max(0, proxy.size.width)
            let documentWidth = min(1_080, max(680, contentMaxWidth))
            let minimumPrimaryWidth = min(420, max(320, canvasWidth * 0.55))
            let paneOverlap = notePanelPresented ? 8.0 : 0.0
            let maximumSidebarWidth = max(220, canvasWidth - minimumPrimaryWidth - 1)
            let preferredSidebarWidth = max(240, canvasWidth * (canvasWidth < 980 ? 0.32 : 0.26))
            let noteSidebarWidth = notePanelPresented
                ? min(preferredSidebarWidth, maximumSidebarWidth)
                : 0
            let primaryColumnWidth = notePanelPresented
                ? max(minimumPrimaryWidth, canvasWidth - noteSidebarWidth + paneOverlap - 1)
                : canvasWidth

            HStack(spacing: notePanelPresented ? -paneOverlap : 0) {
                ZStack(alignment: .topLeading) {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 18) {
                            scrollOffsetProbe(in: "detailScroll")
                            selectedProjectPanel(compactActions: primaryColumnWidth < 860)
                            liveSessionPanel
                        }
                        .padding(.top, chromeTopInset + 24)
                        .padding(.horizontal, 40)
                        .padding(.bottom, 48)
                        .frame(maxWidth: documentWidth, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                    .coordinateSpace(name: "detailScroll")
                    .onPreferenceChange(ScrollOffsetKey.self) { offset in
                        detailScrollOffset = offset
                    }

                    if titlebarBlurActive {
                        detailTopGlassStrip
                            .frame(height: 68)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }

                    titlebarSidebarToggle(isCollapsed: sidebarCollapsed)
                        .padding(.top, 14)
                        .padding(.leading, 18)
                }
                .frame(width: primaryColumnWidth, alignment: .topLeading)
                .background(detailCanvasFill)
                .clipShape(primaryDetailPaneShape(notesPresented: notePanelPresented))
                .zIndex(1)
                .clipped()

                if notePanelPresented, let project = selectedProject {
                    ZStack(alignment: .topLeading) {
                        notesSidebarBackground

                        projectNotesPanel(project)
                            .padding(.top, chromeTopInset)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 24)
                    }
                    .clipShape(notesRailShape)
                    .frame(width: noteSidebarWidth, alignment: .topLeading)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
            .animation(.easeInOut(duration: 0.22), value: notePanelPresented)
        }
    }

    private var contentPaneSeam: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 1)
            .allowsHitTesting(false)
    }

    private func contentPaneShape(sidebarCollapsed: Bool) -> some Shape {
        UnevenRoundedRectangle(
            cornerRadii: .init(
                topLeading: sidebarCollapsed ? 14 : 12,
                bottomLeading: sidebarCollapsed ? 14 : 12,
                bottomTrailing: 14,
                topTrailing: 14
            ),
            style: .continuous
        )
    }

    private func primaryDetailPaneShape(notesPresented: Bool) -> some Shape {
        UnevenRoundedRectangle(
            cornerRadii: .init(
                topLeading: 0,
                bottomLeading: 0,
                bottomTrailing: 14,
                topTrailing: 14
            ),
            style: .continuous
        )
    }

    private var notesRailShape: some Shape {
        UnevenRoundedRectangle(
            cornerRadii: .init(
                topLeading: 0,
                bottomLeading: 0,
                bottomTrailing: 0,
                topTrailing: 0
            ),
            style: .continuous
        )
    }

    private func sidebarResizeHandle(maxSidebarWidth: CGFloat, minSidebarWidth: CGFloat) -> some View {
        ZStack {
            ResizeCursorRegion()
            Rectangle()
                .fill(Color.clear)
        }
            .frame(width: 10)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if dragStartSidebarWidth == nil {
                            dragStartSidebarWidth = sidebarWidthOverride ?? (sidebarCollapsed ? 0 : minSidebarWidth)
                        }

                        let delta = value.location.x - value.startLocation.x
                        let start = dragStartSidebarWidth ?? minSidebarWidth
                        let nextWidth = min(max(start + delta, minSidebarWidth), maxSidebarWidth)
                        sidebarWidthOverride = nextWidth
                    }
                    .onEnded { value in
                        let delta = value.location.x - value.startLocation.x
                        let finalWidth = (dragStartSidebarWidth ?? minSidebarWidth) + delta
                        dragStartSidebarWidth = nil

                        if finalWidth < minSidebarWidth * 0.82 {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                sidebarCollapsed = true
                            }
                            postSidebarChromeLayout(sidebarWidth: 0, sidebarCollapsed: true)
                        } else {
                            sidebarWidthOverride = min(max(finalWidth, minSidebarWidth), maxSidebarWidth)
                            postSidebarChromeLayout(
                                sidebarWidth: sidebarWidthOverride ?? minSidebarWidth,
                                sidebarCollapsed: false
                            )
                        }
                    }
            )
    }

    private func titlebarSidebarToggle(isCollapsed: Bool) -> some View {
        Button {
            sidebarHoverActivated = false
            cancelSidebarHoverReveal()
            cancelSidebarHoverCollapse()
            withAnimation(.easeInOut(duration: 0.18)) {
                sidebarCollapsed.toggle()
                if !sidebarCollapsed && sidebarWidthOverride == nil {
                    sidebarWidthOverride = 300
                }
            }
            postSidebarChromeLayout(
                sidebarWidth: sidebarCollapsed ? 0 : (sidebarWidthOverride ?? 300),
                sidebarCollapsed: sidebarCollapsed
            )
        } label: {
            Image(systemName: isCollapsed ? "sidebar.squares.left" : "sidebar.squares.leading")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(.primary.opacity(colorScheme == .dark ? 0.65 : 0.50))
                .frame(width: 26, height: 26)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentTransition(.interpolate)
        }
        .buttonStyle(.plain)
        .keyboardShortcut("s", modifiers: [.command])
    }

    private func postSidebarChromeLayout(sidebarWidth: CGFloat, sidebarCollapsed: Bool) {
        NotificationCenter.default.post(
            name: .projectResumeSidebarChromeLayoutChanged,
            object: nil,
            userInfo: [
                "sidebarWidth": sidebarWidth,
                "sidebarCollapsed": sidebarCollapsed
            ]
        )
    }

    private func handleContinuousHover(phase: HoverPhase, hoverWidth: CGFloat) {
        let activeZoneWidth = sidebarCollapsed ? 16.0 : hoverWidth
        
        switch phase {
        case .active(let location):
            hoverStateTracker.lastX = location.x
            
            if location.x <= activeZoneWidth {
                if sidebarCollapsed {
                    scheduleSidebarHoverReveal(sidebarWidth: hoverWidth)
                } else {
                    cancelSidebarHoverCollapse()
                }
            } else {
                if !sidebarCollapsed && sidebarHoverActivated {
                    scheduleSidebarHoverCollapse()
                } else {
                    cancelSidebarHoverReveal()
                }
            }
        case .ended:
            // If the user slung their mouse off the left edge (past the app window), 
            // keep it open! The intent is still targeting the left edge.
            if hoverStateTracker.lastX <= activeZoneWidth {
                // Do nothing, let the 50ms open timer fire or let the 
                // sidebar stay pinned open.
            } else {
                if !sidebarCollapsed && sidebarHoverActivated {
                    scheduleSidebarHoverCollapse()
                } else {
                    cancelSidebarHoverReveal()
                }
            }
            
            // Reset state
            hoverStateTracker.lastX = .infinity
        }
    }

    private func scheduleSidebarHoverReveal(sidebarWidth: CGFloat) {
        guard sidebarCollapsed else { return }

        cancelSidebarHoverReveal()
        sidebarHoverRevealTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000) // 20ms trigger, lightning fast
            guard !Task.isCancelled, sidebarCollapsed else { return }

            sidebarHoverActivated = true
            withAnimation(.easeInOut(duration: 0.18)) {
                sidebarCollapsed = false
                if sidebarWidthOverride == nil {
                    sidebarWidthOverride = sidebarWidth
                }
            }
            postSidebarChromeLayout(
                sidebarWidth: sidebarWidthOverride ?? sidebarWidth,
                sidebarCollapsed: false
            )
        }
    }

    private func scheduleSidebarHoverCollapse() {
        guard sidebarHoverActivated else { return }

        cancelSidebarHoverCollapse()
        sidebarHoverCollapseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000) // 1ms fast dismiss
            guard !Task.isCancelled, !sidebarCollapsed else { return }

            sidebarHoverActivated = false
            withAnimation(.easeInOut(duration: 0.18)) {
                sidebarCollapsed = true
            }
            postSidebarChromeLayout(sidebarWidth: 0, sidebarCollapsed: true)
        }
    }

    private func cancelSidebarHoverReveal() {
        sidebarHoverRevealTask?.cancel()
        sidebarHoverRevealTask = nil
    }

    private func cancelSidebarHoverCollapse() {
        sidebarHoverCollapseTask?.cancel()
        sidebarHoverCollapseTask = nil
    }

    private func selectedProjectPanel(compactActions: Bool) -> some View {
        Group {
            if let project = selectedProject {
                VStack(alignment: .leading, spacing: 30) {
                    projectHero(project, compactActions: compactActions)
                    projectOverviewSection(project)

                    launchSetupSection(project)
                }
            } else {
                EmptyStateView(
                    title: "Select a Project",
                    systemImage: "rectangle.stack.person.crop",
                    message: "Choose a project on the left to view details and relaunch it."
                )
                .frame(minHeight: 240)
            }
        }
    }

    private var liveSessionPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            Divider()
                .overlay(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))

            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Current session")
                        .font(.system(size: 20, weight: .semibold))

                    Text(trackedApps.isEmpty ? "Activity will appear here as you work." : sessionSummaryText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                captureSessionButton
            }

            if trackedApps.isEmpty {
                EmptyStateView(
                    title: "No Session Activity Yet",
                    systemImage: "clock.arrow.circlepath",
                    message: "Keep the app open while you work, then capture the session into a project draft."
                )
                .frame(minHeight: 140)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 190, maximum: 280), spacing: 10)],
                    alignment: .leading,
                    spacing: 10
                ) {
                    ForEach(trackedApps) { app in
                        sessionAppTile(app)
                    }
                }

                Text("Local only. No screen contents or keystrokes are recorded.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.top, 8)
    }

    private func sessionAppTile(_ app: TrackedApplicationUsage) -> some View {
        HStack(spacing: 11) {
            circularAppIcon(forPath: app.appPath, size: 30)
                .grayscale(app.isRunning ? 0 : 0.75)
                .opacity(app.isRunning ? 1 : 0.62)

            VStack(alignment: .leading, spacing: 3) {
                Text(app.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Circle()
                        .fill(app.isRunning ? appAccentColor : Color.secondary.opacity(0.35))
                        .frame(width: 5, height: 5)

                    Text(app.isRunning ? "Active" : "Recent")
                    Text("·")
                    Text(format(duration: app.accumulatedFocusTime))
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 58)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(detailCardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.04), lineWidth: 0.7)
        )
    }

    private func projectRow(_ project: Project) -> some View {
        let isSelected = project.id == selection
        let appCount = project.apps.normalizedEntries().count
        let linkCount = project.urls.normalizedEntries().count
        let retentionInfo = retentionStatus(for: project)

        return Button {
            selection = project.id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: project.resolvedIconSymbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isSelected ? appAccentColor : sidebarSecondaryText)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035))
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(project.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(sidebarPrimaryText)
                        .lineLimit(1)

                    Text("\(appCount) apps · \(linkCount) links")
                        .font(.system(size: 10))
                        .foregroundStyle(sidebarTertiaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if project.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(appAccentColor)
                        .help("Favorite")
                }

                if let retentionInfo {
                    Image(systemName: "hourglass")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(retentionTextColor(isSelected: isSelected))
                        .help(retentionInfo.label)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 50)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        isSelected
                            ? selectedSidebarRowFill
                            : (project.isFavorite ? appAccentColor.opacity(0.035) : Color.clear)
                    )
            }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05), lineWidth: 0.6)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Launch") {
                launch(project)
            }

            Menu("Selective Launch") {
                ForEach(ProjectLaunchMode.allCases) { mode in
                    Button {
                        launch(project, mode: mode)
                    } label: {
                        Label(mode.title, systemImage: mode.systemImage)
                    }
                }
            }

            Button(project.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                store.toggleFavorite(project)
            }

            Button("Edit") {
                editorContext = .edit(project)
            }

            Divider()

            Button("Delete", role: .destructive) {
                projectPendingDeletion = project
            }
        }
    }

    private var selectedSidebarRowFill: Color {
        appAccentColor.opacity(colorScheme == .dark ? 0.11 : 0.10)
    }

    private func retentionTextColor(isSelected: Bool) -> Color {
        isSelected
            ? (colorScheme == .dark ? Color.white.opacity(0.76) : Color.black.opacity(0.78))
            : sidebarSecondaryText.opacity(0.9)
    }

    private func retentionStatus(for project: Project) -> (label: String, progress: CGFloat)? {
        guard let retentionDays = settingsStore.sessionRetentionDays,
              let sessionCapturedAt = project.sessionCapturedAt else {
            return nil
        }

        let totalInterval = max(1, Double(retentionDays) * 86_400)
        let elapsed = max(0, Date().timeIntervalSince(sessionCapturedAt))
        let progress = min(1, max(0, elapsed / totalInterval))
        let remaining = max(0, totalInterval - elapsed)
        let remainingDays = Int(ceil(remaining / 86_400))

        let label: String
        switch remainingDays {
        case 0:
            label = "Expires today"
        case 1:
            label = "1 day left"
        default:
            label = "\(remainingDays) days left"
        }

        return (label, CGFloat(progress))
    }

    private func railProjectSection(title: String, projects: [Project]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if title == "Favorites" {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(appAccentColor)
                }

                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.65)
                    .foregroundStyle(sidebarTertiaryText)
            }
            .padding(.horizontal, 10)

            VStack(spacing: 2) {
                ForEach(projects) { project in
                    projectRow(project)
                }
            }
        }
    }

    private func activeAppCard(_ app: TrackedApplicationUsage) -> some View {
        HStack(spacing: 12) {
            circularAppIcon(forPath: app.appPath, size: 34)

            VStack(alignment: .leading, spacing: 4) {
                Text(app.displayName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Text(format(duration: app.accumulatedFocusTime))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Circle()
                        .fill(app.isRunning ? activeStatusColor : Color.secondary.opacity(0.35))
                        .frame(width: 6, height: 6)

                    Text(app.isRunning ? "Running" : "Idle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
        }
        .frame(width: 176, alignment: .leading)
        .padding(.vertical, 4)
    }

    private var captureSessionButton: some View {
        Button {
            captureSession()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "viewfinder")
                    .font(.system(size: 11, weight: .semibold))
                Text("Capture")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.05), lineWidth: 0.7)
            )
        }
        .buttonStyle(.plain)
    }

    private func activeAppRow(_ app: TrackedApplicationUsage) -> some View {
        HStack(spacing: 16) {
            circularAppIcon(forPath: app.appPath, size: 28)
                .grayscale(app.isRunning ? 0 : 0.8)
                .opacity(app.isRunning ? 1.0 : 0.6)

            Text(app.displayName)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(app.isRunning ? .primary : .secondary)

            if app.isRunning {
                Circle()
                    .fill(activeStatusColor)
                    .frame(width: 5, height: 5)
            }

            Spacer()

            Text(format(duration: app.accumulatedFocusTime))
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 8)
    }

    private var sessionSummaryText: String {
        let runningCount = trackedApps.filter(\.isRunning).count
        if let focus = trackedApps.first?.displayName {
            return "\(runningCount) active • \(sessionUptime) tracked • Focus on \(focus)"
        }
        return "\(runningCount) active • \(sessionUptime) tracked"
    }

    private func workspaceSurface<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(22)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(primarySurfaceFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), lineWidth: 1)
        )
    }

    private var detailCanvasFill: Color {
        colorScheme == .dark
            ? Color(white: 0.072)
            : Color(white: 0.985)
    }

    private var detailCanvasBackground: some View {
        detailCanvasFill
    }

    private var detailTopGlassStrip: some View {
        ZStack(alignment: .bottom) {
            if #available(macOS 26.0, *) {
                Rectangle()
                    .fill(.clear)
                    .glassEffect(.regular, in: .rect(cornerRadius: 0))
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
            }

            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                .frame(height: 0.8)
        }
        .mask(
            LinearGradient(
                colors: [.black, Color.black.opacity(0.92), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private func projectHero(_ project: Project, compactActions: Bool) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 11, weight: .medium))
                Text("Workspace")
                    .font(.system(size: 12, weight: .medium))
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                Text(project.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)

                Spacer(minLength: 16)

                HStack(spacing: 8) {
                    Button {
                        launch(project)
                    } label: {
                        Label(compactActions ? "Open" : "Resume", systemImage: "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, compactActions ? 11 : 14)
                            .frame(height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(appAccentColor)
                            )
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.defaultAction)

                    Menu {
                        Button(notePanelPresented ? "Close Next Cue" : "Edit Next Cue") {
                            if notePanelPresented {
                                toggleNotesPanel()
                            } else {
                                revealNextCueEditor()
                            }
                        }

                        Button("Update from Current Session") {
                            refreshSelectedProjectFromSession()
                        }

                        Divider()

                        Menu("Resume Selectively") {
                            ForEach(ProjectLaunchMode.allCases) { mode in
                                Button {
                                    launch(project, mode: mode)
                                } label: {
                                    Label(mode.title, systemImage: mode.systemImage)
                                }
                            }
                        }

                        Button(project.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                            store.toggleFavorite(project)
                        }

                        Button("Edit Project") {
                            editorContext = .edit(project)
                        }

                        Divider()

                        Button("Delete Project", role: .destructive) {
                            projectPendingDeletion = project
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.04))
                            )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                }
            }
            .foregroundStyle(.tertiary)

            HStack(alignment: .center, spacing: 16) {
                Image(systemName: project.resolvedIconSymbol)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(appAccentColor)
                    .frame(width: 52, height: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(appAccentColor.opacity(colorScheme == .dark ? 0.15 : 0.10))
                    )

                VStack(alignment: .leading, spacing: 5) {
                    Text(project.name)
                        .font(.system(size: 34, weight: .bold))
                        .tracking(-0.7)
                        .lineLimit(2)

                    Text(projectHeroSubtitle(for: project))
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }

            HStack(spacing: 14) {
                if project.isFavorite {
                    Label("Favorite", systemImage: "star.fill")
                        .foregroundStyle(appAccentColor)
                }

                Label(
                    project.lastLaunchedAt?.formatted(date: .abbreviated, time: .shortened)
                        ?? project.updatedAt.formatted(date: .abbreviated, time: .omitted),
                    systemImage: "clock"
                )

                Label(
                    "\(project.apps.normalizedEntries().count) apps · \(project.urls.normalizedEntries().count) links",
                    systemImage: "square.grid.2x2"
                )

                if let folderPath = project.folderPath.nilIfBlank {
                    Label(
                        URL(fileURLWithPath: folderPath.expandedPath).lastPathComponent,
                        systemImage: "folder"
                    )
                    .lineLimit(1)
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.tertiary)

            Divider()
                .overlay(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))
        }
    }

    private func projectHeroSubtitle(for project: Project) -> String {
        if let description = project.projectDescription.nilIfBlank {
            return description
        }

        if let lastLaunchedAt = project.lastLaunchedAt {
            return "Opened \(lastLaunchedAt.formatted(date: .abbreviated, time: .shortened))"
        }

        return "Updated \(project.updatedAt.formatted(date: .abbreviated, time: .omitted))"
    }

    private func projectMetricStrip(_ project: Project) -> some View {
        HStack(spacing: 0) {
            compactMetric(value: "\(project.apps.normalizedEntries().count)", subtitle: "Apps")
            compactMetric(value: "\(project.urls.normalizedEntries().count)", subtitle: "Links")
            if !project.terminalCommands.normalizedEntries().isEmpty {
                compactMetric(value: "\(project.terminalCommands.normalizedEntries().count)", subtitle: "Commands")
            }
            if project.hasFolder {
                compactMetric(value: project.folderLaunchMode.title, subtitle: "Opens in")
            }
            Spacer()
        }
        .padding(.vertical, 6)
    }

    private func compactMetric(value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 72, alignment: .leading)
        .padding(.trailing, 22)
    }

    private var favoriteAccentColor: Color {
        colorScheme == .dark
            ? appAccentColor.opacity(0.96)
            : appAccentColor.opacity(0.88)
    }

    private func projectOverviewSection(_ project: Project) -> some View {
        focusBrief(project)
    }

    private func focusBrief(_ project: Project) -> some View {
        let savedCue = project.lastNote.nilIfBlank
        let hasWorkspaceContext = !project.apps.normalizedEntries().isEmpty
            || !project.urls.normalizedEntries().isEmpty
            || !project.terminalCommands.normalizedEntries().isEmpty
            || project.hasFolder

        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(appAccentColor)
                .frame(width: 28, height: 28)
                .background(Circle().fill(appAccentColor.opacity(0.10)))

            VStack(alignment: .leading, spacing: 7) {
                Text("Next up")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text(focusBriefHeadline(savedCue: savedCue, hasWorkspaceContext: hasWorkspaceContext))
                    .font(.system(size: 17, weight: .semibold))

                Text(focusBriefDetail(for: project, savedCue: savedCue, hasWorkspaceContext: hasWorkspaceContext))
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)

                Text(projectContextSummary(for: project))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)

                HStack(spacing: 14) {
                    if savedCue != nil {
                        Button("Resume workspace") {
                            launch(project)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(appAccentColor)
                    } else if hasWorkspaceContext {
                        Button("Set next cue") {
                            revealNextCueEditor()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(appAccentColor)
                    } else {
                        Button("Update context") {
                            refreshSelectedProjectFromSession()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(appAccentColor)
                    }

                    Button("Refresh from current session") {
                        refreshSelectedProjectFromSession()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(appAccentColor)
                }
                .padding(.top, 5)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.035) : appAccentColor.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.05), lineWidth: 0.8)
        )
    }

    private func launchSetupSection(_ project: Project) -> some View {
        let hasApps = !project.apps.normalizedEntries().isEmpty
        let hasLinks = !project.urls.normalizedEntries().isEmpty
        let hasCommands = !project.terminalCommands.normalizedEntries().isEmpty

        return VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.20 * settingsStore.performanceMode.motionDurationScale)) {
                    workspaceDetailsExpanded.toggle()
                }
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(workspaceDetailsExpanded ? 90 : 0))

                VStack(alignment: .leading, spacing: 3) {
                    Text("Workspace")
                        .font(.system(size: 15, weight: .semibold))

                    Text(projectContextSummary(for: project))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                    Text(workspaceDetailsExpanded ? "Hide" : "Show")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            Divider()
                .overlay(Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.05))

            if workspaceDetailsExpanded {
                VStack(alignment: .leading, spacing: 24) {
                if hasApps {
                    VStack(alignment: .leading, spacing: 10) {
                        sectionEyebrow("Apps to Reopen")
                        showcaseLane(items: project.apps.normalizedEntries(), cardWidth: notePanelPresented ? 184 : 208) { appEntry in
                            projectAppCard(entry: appEntry)
                        } empty: {
                            EmptyView()
                        }
                    }
                }

                if hasLinks || hasCommands {
                    Group {
                        if notePanelPresented {
                            VStack(alignment: .leading, spacing: 24) {
                                if hasLinks { linkColumn(project) }
                                if hasCommands { commandColumn(project) }
                            }
                        } else {
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .top, spacing: 40) {
                                    if hasLinks { linkColumn(project) }
                                    if hasCommands { commandColumn(project) }
                                }

                                VStack(alignment: .leading, spacing: 24) {
                                    if hasLinks { linkColumn(project) }
                                    if hasCommands { commandColumn(project) }
                                }
                            }
                        }
                    }
                }
                }
                .padding(.top, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func projectNotesPanel(_ project: Project) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Next Cue")
                        .font(.title3.weight(.semibold))

                    Text("Leave the one thing future-you should see before reopening this work.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button(action: toggleNotesPanel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(
                            Circle()
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                        )
                }
                .buttonStyle(.plain)
            }

            Text(project.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(appAccentColor)
                .textCase(.uppercase)

            notionNoteEditor
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack {
                Text("Autosaves as you type")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                if !noteDraft.trimmed.isEmpty {
                    Text("Updated just now")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var notionNoteEditor: some View {
        ProjectNotesEditor(
            text: Binding(
                get: { noteDraft },
                set: { newValue in
                    noteDraft = newValue
                    scheduleNoteAutosave()
                }
            ),
            placeholder: "What should future-you do next?\n\nKeep it short, specific, and useful."
        )
        .frame(minHeight: 420, maxHeight: .infinity)
    }

    private var notesSidebarBackground: some View {
        ZStack {
            Rectangle()
                .fill(colorScheme == .dark ? themedDarkSurfaceColor : Color(white: 0.978))
            Rectangle()
                .fill(sidebarToneOverlay.opacity(colorScheme == .dark ? 0.55 : 0.7))
        }
    }

    private func linkColumn(_ project: Project) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionEyebrow("Web Links")

            ForEach(project.urls.normalizedEntries().prefix(3), id: \.self) { url in
                compactReferenceRow(symbol: "link", text: url)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func commandColumn(_ project: Project) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionEyebrow("Terminal")

            ForEach(project.terminalCommands.normalizedEntries().prefix(3), id: \.self) { command in
                compactReferenceRow(symbol: "terminal", text: command, monospaced: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailSection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))

            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionEyebrow(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }

    private func detailLine(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            Text(value)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func compactReferenceRow(symbol: String, text: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)

            Group {
                if monospaced {
                    Text(text)
                        .font(.system(.subheadline, design: .monospaced))
                } else {
                    Text(text)
                        .font(.subheadline)
                }
            }
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(detailCardFill)
        )
    }

    private func detailPlaceholder(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }

    private func minimalLiveStat(value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
                .lineLimit(1)
            
            Text(subtitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
                .tracking(0.5)
        }
    }

    @ViewBuilder
    private func showcaseStrip<Item: Identifiable, Content: View>(
        items: [Item],
        cardWidth: CGFloat,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        DraggableShowcaseStrip(
            items: items,
            cardWidth: cardWidth,
            spacing: 12,
            content: content
        )
        .frame(height: 92)
    }

    @ViewBuilder
    private func showcaseLane<Item: Identifiable, Content: View, EmptyContent: View>(
        items: [Item],
        cardWidth: CGFloat,
        @ViewBuilder content: @escaping (Item) -> Content,
        @ViewBuilder empty: @escaping () -> EmptyContent
    ) -> some View {
        if items.isEmpty {
            empty()
        } else {
            showcaseStrip(items: items, cardWidth: cardWidth, content: content)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.04) : Color(white: 0.975))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    @ViewBuilder
    private func showcaseLane<EmptyContent: View>(
        items: [String],
        cardWidth: CGFloat,
        @ViewBuilder content: @escaping (String) -> some View,
        @ViewBuilder empty: @escaping () -> EmptyContent
    ) -> some View {
        let wrapped = items.enumerated().map { IndexedShowcaseItem(index: $0.offset, value: $0.element) }
        showcaseLane(items: wrapped, cardWidth: cardWidth) { item in
            content(item.value)
        } empty: {
            empty()
        }
    }

    @ViewBuilder
    private func showcaseStrip(
        items: [String],
        cardWidth: CGFloat,
        @ViewBuilder content: @escaping (String) -> some View
    ) -> some View {
        let wrapped = items.enumerated().map { IndexedShowcaseItem(index: $0.offset, value: $0.element) }
        showcaseStrip(items: wrapped, cardWidth: cardWidth) { item in
            content(item.value)
        }
    }

    private func projectAppCard(entry: String) -> some View {
        HStack(spacing: 12) {
            circularApplicationIcon(for: entry, size: 38)

            VStack(alignment: .leading, spacing: 3) {
                Text(projectAppDisplayName(for: entry))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)

                Text("Reopens with this project")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    private var primarySurfaceFill: Color {
        colorScheme == .dark
            ? themedDarkSurfaceColor
            : Color.white
    }

    private var detailCardFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.04) : Color.white.opacity(0.82)
    }

    private var sidebarToneOverlay: Color {
        settingsStore.accentTheme.railTint(for: colorScheme)
    }

    private var sidebarPrimaryText: Color {
        colorScheme == .dark ? .white : .black
    }

    private var sidebarSecondaryText: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.74)
            : Color.black.opacity(0.88)
    }

    private var sidebarTertiaryText: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.48)
            : Color.black.opacity(0.62)
    }

    private func sidebarIconButton(icon: String, tooltip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(sidebarSecondaryText)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    private func sidebarToolbarButton(
        icon: String,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(sidebarSecondaryText)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.04))
                )
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    private func sidebarStatChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(sidebarTertiaryText)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
            )
    }

    private func scrollOffsetProbe(in coordinateSpace: String) -> some View {
        GeometryReader { proxy in
            Color.clear
                .preference(
                    key: ScrollOffsetKey.self,
                    value: proxy.frame(in: .named(coordinateSpace)).minY
                )
        }
        .frame(height: 0)
    }

    private func infoChip(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
    }

    private func compactMeta(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    private func appIcon(forPath appPath: String, size: CGFloat) -> some View {
        let icon = ApplicationIconCache.shared.image(forPath: appPath, pointSize: size)

        return Image(nsImage: icon)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: max(7, size * 0.22), style: .continuous))
    }

    private func applicationIcon(for entry: String?, size: CGFloat) -> AnyView? {
        guard let appURL = resolveApplicationURL(from: entry) else {
            return nil
        }

        let icon = ApplicationIconCache.shared.image(forPath: appURL.path, pointSize: size)

        return AnyView(
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: max(6, size * 0.2), style: .continuous))
        )
    }

    private func resolveApplicationURL(from entry: String?) -> URL? {
        guard let entry else {
            return nil
        }

        let trimmedEntry = entry.trimmed
        guard !trimmedEntry.isEmpty else {
            return nil
        }

        if trimmedEntry.hasPrefix("/") || trimmedEntry.hasPrefix("~") {
            let fileURL = URL(fileURLWithPath: trimmedEntry.expandedPath)
            return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
        }

        if trimmedEntry.contains("."),
           let bundleURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmedEntry) {
            return bundleURL
        }

        let candidateNames = trimmedEntry.hasSuffix(".app") ? [trimmedEntry] : [trimmedEntry, "\(trimmedEntry).app"]
        let searchRoots = [
            "/Applications",
            "/Applications/Utilities",
            "/System/Applications",
            "/System/Applications/Utilities",
            "~/Applications"
        ]

        for root in searchRoots {
            let rootURL = URL(fileURLWithPath: root.expandedPath, isDirectory: true)

            for candidateName in candidateNames {
                let candidateURL = rootURL.appendingPathComponent(candidateName, isDirectory: true)
                if FileManager.default.fileExists(atPath: candidateURL.path) {
                    return candidateURL
                }
            }
        }

        return nil
    }

    private func projectAppDisplayName(for entry: String) -> String {
        let trimmedEntry = entry.trimmed

        if trimmedEntry.hasPrefix("/") || trimmedEntry.hasPrefix("~") {
            return URL(fileURLWithPath: trimmedEntry.expandedPath)
                .deletingPathExtension()
                .lastPathComponent
        }

        if trimmedEntry.contains("."),
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmedEntry) {
            return appURL.deletingPathExtension().lastPathComponent
        }

        return trimmedEntry.replacingOccurrences(of: ".app", with: "")
    }

    private func circularAppIcon(forPath appPath: String, size: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(detailCardFill)

            appIcon(forPath: appPath, size: size * 0.68)
        }
        .frame(width: size, height: size)
    }

    private func circularApplicationIcon(for entry: String, size: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(detailCardFill)

            if let icon = applicationIcon(for: entry, size: size * 0.68) {
                icon
            } else {
                Image(systemName: "app")
                    .font(.system(size: size * 0.42, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }

    private func save(_ project: Project) {
        let isExistingProject = store.projects.contains(where: { $0.id == project.id })
        let projectToPersist: Project

        if isExistingProject {
            projectToPersist = project
        } else {
            var newProject = project
            // A newly created project is effectively the active session the user just committed,
            // so make it the current "resume" target for widgets immediately.
            if newProject.lastLaunchedAt == nil {
                newProject.lastLaunchedAt = .now
            }
            projectToPersist = newProject
        }

        if isExistingProject {
            store.update(projectToPersist)
        } else {
            store.add(projectToPersist)
        }

        selection = projectToPersist.id
        presentStoreErrorIfNeeded()
    }

    private func delete(_ project: Project) {
        store.delete(project)
        if selection == project.id {
            selection = nil
        }

        syncSelection()
        presentStoreErrorIfNeeded()
    }

    private func syncSelection() {
        guard !store.projects.isEmpty else {
            selection = nil
            return
        }

        if let selection,
           store.projects.contains(where: { $0.id == selection }) {
            return
        }

        selection = store.projects.first?.id
    }

    private func handleOpenProjectRequest(_ notification: Notification) {
        guard let projectID = notification.userInfo?["projectID"] as? UUID,
              let project = store.projects.first(where: { $0.id == projectID }) else {
            return
        }

        contentMode = .projects
        selection = project.id
        notePanelPresented = false
        launch(project)
    }

    private func launch(_ project: Project, mode: ProjectLaunchMode = .everything) {
        Task {
            let result = await launcher.launch(project, mode: mode)
            store.recordLaunch(of: project)
            if result.hasWarnings {
                userAlert = UserAlert(
                    title: mode == .everything ? "Launched with Warnings" : "\(mode.title) Launched with Warnings",
                    message: result.warnings.joined(separator: "\n\n")
                )
            }
        }
    }

    private func captureSession() {
        let generator = SessionProjectGenerator(sessionTracker: sessionTracker)
        let generated = generator.generateDraft()
        editorContext = .generated(generated.draft)

        if settingsStore.showSessionCaptureAlert {
            userAlert = UserAlert(
                title: "Session Captured",
                message: "Generated a draft from \(generated.sourceSummary). Review it before saving."
            )
        }
    }

    private func refreshSelectedProjectFromSession() {
        guard let project = selectedProject else {
            return
        }

        let generator = SessionProjectGenerator(sessionTracker: sessionTracker)
        let refreshed = generator.refresh(project: project)

        store.update(refreshed.project)
        selection = refreshed.project.id
        syncNoteDraft()
        presentStoreErrorIfNeeded()

        userAlert = UserAlert(
            title: "Project Updated",
            message: "Updated from \(refreshed.sourceSummary). Existing name, folder, commands, favorites, and notes were kept."
        )
    }

    private func presentStoreErrorIfNeeded() {
        guard let error = store.persistenceError else {
            return
        }

        userAlert = UserAlert(
            title: error.errorDescription ?? "Persistence Error",
            message: error.recoverySuggestion ?? "An unknown storage error occurred."
        )
        store.clearError()
    }

    private func syncNoteDraft() {
        guard let project = selectedProject else {
            noteDraft = ""
            notePanelPresented = false
            noteSaveTask?.cancel()
            noteSaveTask = nil
            return
        }

        if noteDraft != project.lastNote {
            noteDraft = project.lastNote
        }
    }

    private func scheduleNoteAutosave() {
        noteSaveTask?.cancel()

        guard let project = selectedProject else {
            return
        }

        let noteToSave = noteDraft
        noteSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else {
                return
            }

            store.updateNote(for: project.id, note: noteToSave)
        }
    }

    private func toggleNotesPanel() {
        guard selectedProject != nil else { return }
        withAnimation(.easeInOut(duration: 0.22)) {
            notePanelPresented.toggle()
        }
    }

    private func revealNextCueEditor() {
        guard selectedProject != nil else { return }
        guard !notePanelPresented else { return }

        withAnimation(.easeInOut(duration: 0.22)) {
            notePanelPresented = true
        }
    }

    private func notePreviewText(for project: Project) -> String {
        guard let note = project.lastNote.nilIfBlank else {
            return "No note saved yet. Add a short note so future-you knows exactly where to pick back up."
        }

        return note
            .components(separatedBy: .newlines)
            .map { $0.trimmed }
            .filter { !$0.isEmpty }
            .prefix(4)
            .joined(separator: "\n")
    }

    private func focusBriefHeadline(savedCue: String?, hasWorkspaceContext: Bool) -> String {
        if savedCue != nil {
            return "Pick up where you left off."
        }

        if hasWorkspaceContext {
            return "Your workspace is ready."
        }

        return "Create a fresh checkpoint."
    }

    private func focusBriefDetail(for project: Project, savedCue: String?, hasWorkspaceContext: Bool) -> String {
        if let savedCue {
            return savedCue
                .components(separatedBy: .newlines)
                .map { $0.trimmed }
                .first(where: { !$0.isEmpty }) ?? "Resume the saved workspace when you are ready."
        }

        if hasWorkspaceContext {
            return "Your apps, links, commands, and folder are saved. Add a one-line handoff so returning to this work is effortless."
        }

        return "Project Resume has no saved working context for this project yet. Refresh it from what is open on your Mac."
    }

    private func projectContextSummary(for project: Project) -> String {
        var items: [String] = []
        let appCount = project.apps.normalizedEntries().count
        let linkCount = project.urls.normalizedEntries().count
        let commandCount = project.terminalCommands.normalizedEntries().count

        if appCount > 0 { items.append("\(appCount) apps") }
        if linkCount > 0 { items.append("\(linkCount) links") }
        if commandCount > 0 { items.append("\(commandCount) commands") }
        if project.hasFolder { items.append("folder") }

        return items.isEmpty ? "No saved context" : items.joined(separator: " · ")
    }

    private func format(duration: TimeInterval) -> String {
        let totalMinutes = max(1, Int(duration / 60))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60

        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }

        return "\(minutes)m"
    }
}

private enum ProjectEditorContext: Identifiable {
    case create
    case edit(Project)
    case generated(ProjectDraft)

    var id: String {
        switch self {
        case .create:
            return "create"
        case .edit(let project):
            return "edit-\(project.id.uuidString)"
        case .generated:
            return "generated"
        }
    }

    var project: Project? {
        switch self {
        case .create:
            return nil
        case .edit(let project):
            return project
        case .generated:
            return nil
        }
    }

    var draft: ProjectDraft? {
        switch self {
        case .generated(let draft):
            return draft
        case .create, .edit:
            return nil
        }
    }
}

private enum ContentMode {
    case projects
    case settings
}

private struct UserAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

extension Notification.Name {
    static let projectResumeCaptureSessionRequested = Notification.Name("projectResumeCaptureSessionRequested")
    static let projectResumeNewProjectRequested = Notification.Name("projectResumeNewProjectRequested")
    static let projectResumeShowSettingsRequested = Notification.Name("projectResumeShowSettingsRequested")
    static let projectResumeShowGuideRequested = Notification.Name("projectResumeShowGuideRequested")
    static let projectResumeRefreshProjectRequested = Notification.Name("projectResumeRefreshProjectRequested")
    static let projectResumeOpenProjectRequested = Notification.Name("projectResumeOpenProjectRequested")
    static let projectResumeStartNotchTimerRequested = Notification.Name("projectResumeStartNotchTimerRequested")
    static let projectResumeSidebarChromeLayoutChanged = Notification.Name("projectResumeSidebarChromeLayoutChanged")
}

private struct TimerSetupSheet: View {
    let accentColor: Color
    let onStart: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var minutes = 25

    private let presets = [5, 15, 25, 45, 60]

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)

            RadialGradient(
                colors: [accentColor.opacity(0.20), .clear],
                center: .top,
                startRadius: 20,
                endRadius: 330
            )

            VStack(spacing: 22) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Focus timer")
                            .font(.system(size: 24, weight: .bold, design: .rounded))

                        Text("Choose a rhythm, then let the notch stay out of your way.")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                }

                timerDial

                HStack(spacing: 8) {
                    ForEach(presets, id: \.self) { value in
                        Button("\(value)m") {
                            select(value)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(minutes == value ? .black : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            Capsule(style: .continuous)
                                .fill(minutes == value ? accentColor : Color.primary.opacity(0.06))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(
                                    minutes == value ? accentColor.opacity(0.9) : Color.primary.opacity(0.06),
                                    lineWidth: 0.75
                                )
                        )
                    }
                }

                VStack(spacing: 8) {
                    Slider(
                        value: minuteSlider,
                        in: 1...120,
                        step: 1,
                        onEditingChanged: { isEditing in
                            if !isEditing {
                                performHaptic(.alignment)
                            }
                        }
                    )
                    .tint(accentColor)

                    HStack {
                        Text("1 minute")
                        Spacer()
                        Text("2 hours")
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                }

                HStack(spacing: 10) {
                    adjustmentButton(icon: "minus", delta: -5)
                    adjustmentButton(icon: "plus", delta: 5)
                }

                Button {
                    performHaptic(.levelChange)
                    onStart(minutes)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "timer")
                        Text("Start focus timer")
                    }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(accentColor)
                    )
                    .shadow(color: accentColor.opacity(0.25), radius: 12, y: 5)
                }
                .buttonStyle(.plain)
            }
            .padding(30)
        }
        .frame(width: 460, height: 540)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var timerDial: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.07), lineWidth: 12)

            Circle()
                .trim(from: 0, to: max(0.012, CGFloat(minutes) / 120))
                .stroke(
                    accentColor,
                    style: StrokeStyle(lineWidth: 12, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .shadow(color: accentColor.opacity(0.30), radius: 10)

            VStack(spacing: 0) {
                Text("\(minutes)")
                    .font(.system(size: 54, weight: .bold, design: .rounded))
                    .monospacedDigit()

                Text(minutes == 1 ? "minute" : "minutes")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 190, height: 190)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: minutes)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Timer duration")
        .accessibilityValue("\(minutes) minutes")
    }

    private var minuteSlider: Binding<Double> {
        Binding(
            get: { Double(minutes) },
            set: { minutes = min(max(Int($0.rounded()), 1), 120) }
        )
    }

    private func adjustmentButton(icon: String, delta: Int) -> some View {
        Button {
            select(min(max(minutes + delta, 1), 120))
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )
        }
        .buttonStyle(.plain)
    }

    private func select(_ value: Int) {
        guard value != minutes else { return }
        minutes = value
        performHaptic(.alignment)
    }

    private func performHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

private struct IndexedShowcaseItem: Identifiable {
    let index: Int
    let value: String

    var id: Int { index }
}

private struct AutoShowcaseStrip<Item: Identifiable, Content: View>: View {
    let items: [Item]
    let cardWidth: CGFloat
    let spacing: CGFloat
    let content: (Item) -> Content

    var body: some View {
        GeometryReader { proxy in
            let step = cardWidth + spacing
            let contentWidth = CGFloat(items.count) * step

            TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { context in
                let elapsed = context.date.timeIntervalSinceReferenceDate
                let travel = contentWidth > proxy.size.width ? CGFloat(elapsed) * 24 : 0
                let offset = contentWidth > 0 ? -(travel.truncatingRemainder(dividingBy: contentWidth)) : 0

                HStack(spacing: spacing) {
                    ForEach(items) { item in
                        content(item)
                            .frame(width: cardWidth, alignment: .leading)
                    }

                    if contentWidth > proxy.size.width {
                        ForEach(items) { item in
                            content(item)
                                .frame(width: cardWidth, alignment: .leading)
                        }
                    }
                }
                .offset(x: offset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .clipped()
            }
        }
    }
}

private struct DraggableShowcaseStrip<Item: Identifiable, Content: View>: View {
    let items: [Item]
    let cardWidth: CGFloat
    let spacing: CGFloat
    let content: (Item) -> Content

    @State private var settledOffset: CGFloat = 0
    @GestureState private var dragTranslation: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let contentWidth = CGFloat(items.count) * cardWidth + CGFloat(max(items.count - 1, 0)) * spacing
            let viewportWidth = proxy.size.width
            let minimumOffset = min(0, viewportWidth - contentWidth)
            let liveOffset = clampedOffset(settledOffset + dragTranslation, minimumOffset: minimumOffset)

            HStack(spacing: spacing) {
                ForEach(items) { item in
                    content(item)
                        .frame(width: cardWidth, alignment: .leading)
                }
            }
            .padding(.vertical, 2)
            .offset(x: liveOffset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .updating($dragTranslation) { value, state, _ in
                        state = value.translation.width
                    }
                    .onEnded { value in
                        settledOffset = clampedOffset(settledOffset + value.translation.width, minimumOffset: minimumOffset)
                    }
            )
            .onChange(of: items.count) { _ in
                settledOffset = clampedOffset(settledOffset, minimumOffset: minimumOffset)
            }
            .clipped()
        }
    }

    private func clampedOffset(_ proposed: CGFloat, minimumOffset: CGFloat) -> CGFloat {
        min(0, max(minimumOffset, proposed))
    }
}

private struct ScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
