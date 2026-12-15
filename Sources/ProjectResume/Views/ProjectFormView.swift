import SwiftUI

struct ProjectFormView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ProjectDraft
    @State private var isShowingApplicationPicker = false
    @State private var availableApplications: [DiscoveredApplication] = []
    @State private var isShowingFolderOpenerPicker = false
    @State private var availableIDEApplications: [DiscoveredApplication] = []
    @State private var workspaceDetailsExpanded = false

    @ObservedObject var settingsStore: AppSettingsStore
    let isVSCodeInstalled: Bool
    let onSave: (ProjectDraft) -> Void

    init(
        initialProject: Project?,
        initialDraft: ProjectDraft? = nil,
        settingsStore: AppSettingsStore,
        isVSCodeInstalled: Bool,
        onSave: @escaping (ProjectDraft) -> Void
    ) {
        _draft = State(initialValue: initialDraft ?? ProjectDraft(project: initialProject))
        self.settingsStore = settingsStore
        self.isVSCodeInstalled = isVSCodeInstalled
        self.onSave = onSave
    }

    private var title: String {
        draft.sourceProjectID == nil ? "New Project" : "Edit Project"
    }

    private var subtitle: String {
        draft.sourceProjectID == nil
            ? "Start with a name. Everything else is optional."
            : "Update what should reopen with this project."
    }

    private var surfaceFill: Color {
        colorScheme == .dark ? darkSurfaceColor.opacity(0.92) : Color(nsColor: .textBackgroundColor)
    }

    private var appAccentColor: Color {
        settingsStore.accentTheme.resolvedAccentColor(for: colorScheme)
    }

    private var darkCanvasColor: Color {
        Color(white: 0.055)
    }

    private var darkSurfaceColor: Color {
        Color(white: 0.09)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 38) {
                    headerBlock

                    VStack(alignment: .leading, spacing: 18) {
                        labeledField(
                            title: "Name",
                            placeholder: "What are you working on?",
                            text: $draft.name
                        )
                        labeledField(
                            title: "A little context",
                            placeholder: "Optional. What is this project for?",
                            text: $draft.projectDescription
                        )
                    }

                    if let sessionCapturedAt = draft.sessionCapturedAt {
                        Text("Captured from your current session on \(sessionCapturedAt.formatted(date: .abbreviated, time: .shortened)).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Divider()
                        .overlay(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))

                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Workspace context")
                                    .font(.system(size: 15, weight: .semibold, design: .rounded))

                                Text(workspaceContextSummary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button(workspaceDetailsExpanded ? "Hide details" : "Add details") {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    workspaceDetailsExpanded.toggle()
                                }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(appAccentColor)
                        }

                        if workspaceDetailsExpanded {
                            workspaceDetails
                        }
                    }
                }
                .frame(maxWidth: 620, alignment: .leading)
                .padding(.horizontal, 48)
                .padding(.vertical, 46)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background(colorScheme == .dark ? darkCanvasColor : Color(nsColor: .windowBackgroundColor))
            .tint(appAccentColor)
            .onAppear {
                if availableApplications.isEmpty {
                    DispatchQueue.global(qos: .userInitiated).async {
                        let apps = ApplicationCatalog.discoverInstalledApplications()
                        let ides = ApplicationCatalog.discoverIDEApplications()
                        DispatchQueue.main.async {
                            self.availableApplications = apps
                            self.availableIDEApplications = ides
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $isShowingApplicationPicker) {
            ApplicationPickerSheet(applications: availableApplications) { app in
                if !draft.apps.contains(app.path) {
                    draft.apps.append(app.path)
                }
            }
        }
        .sheet(isPresented: $isShowingFolderOpenerPicker) {
            ApplicationPickerSheet(applications: availableIDEApplications) { app in
                draft.folderLaunchMode = .application(app.path)
            }
        }
        .frame(
            minWidth: 700,
            idealWidth: 760,
            maxWidth: 820,
            minHeight: 540,
            idealHeight: 650,
            maxHeight: 760
        )
    }

    private var headerBlock: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.system(size: 31, weight: .semibold, design: .rounded))

                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 16)

            HStack(spacing: 12) {
                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                Button("Save") {
                    onSave(draft)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!draft.isValid)
            }
        }
    }

    private var workspaceDetails: some View {
        VStack(alignment: .leading, spacing: 28) {
            formSection(
                title: "Folder",
                subtitle: "Optional. Add the main folder you want to reopen."
            ) {
                labeledField(
                    title: "Folder path",
                    placeholder: "Choose a folder to reopen later",
                    text: $draft.folderPath
                )

                HStack(spacing: 8) {
                    Button("Choose Folder") {
                        if let path = OpenPanelService.chooseFolder(initialPath: draft.folderPath) {
                            draft.folderPath = path
                        }
                    }
                    .buttonStyle(.bordered)

                    if !draft.folderPath.trimmed.isEmpty {
                        Button("Clear") {
                            draft.folderPath = ""
                            draft.folderLaunchMode = .finder
                        }
                        .buttonStyle(.bordered)
                    }

                    Spacer()
                }

                if !draft.folderPath.trimmed.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Open folder with")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        folderOpenerChooser

                        HStack(spacing: 8) {
                            Button("Choose another app") {
                                availableIDEApplications = ApplicationCatalog.discoverInstalledApplications()
                                isShowingFolderOpenerPicker = true
                            }
                            .buttonStyle(.bordered)

                            Button("Use Finder") {
                                draft.folderLaunchMode = .finder
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }

            EditableStringListSection(
                title: "Apps to Reopen",
                subtitle: "Only add the apps you want to restore with this workspace.",
                prompt: "App name or path",
                emptyMessage: "Keep this lightweight. Add only the apps you actually want to reopen.",
                addLabel: "Add App",
                browseLabel: "Choose App",
                rowStyle: .application,
                accentColor: appAccentColor,
                darkSurfaceColor: darkSurfaceColor,
                quickActionLabel: runningAppsToAdd.isEmpty ? nil : "Add Running Apps",
                items: $draft.apps,
                onBrowse: OpenPanelService.chooseApplication,
                onBrowseAction: {
                    availableApplications = ApplicationCatalog.discoverInstalledApplications()
                    isShowingApplicationPicker = true
                },
                onQuickAction: appendRunningApps
            )

            EditableStringListSection(
                title: "Web Links",
                subtitle: "Add only the pages you want to reopen automatically.",
                prompt: "https://example.com",
                emptyMessage: "Docs, dashboards, tickets, or other returning context.",
                addLabel: "Add Link",
                browseLabel: nil,
                rowStyle: .plain,
                accentColor: appAccentColor,
                darkSurfaceColor: darkSurfaceColor,
                quickActionLabel: nil,
                items: $draft.urls
            )

            EditableStringListSection(
                title: "Terminal Commands",
                subtitle: "Commands that should run when you resume this workspace.",
                prompt: "npm run dev",
                emptyMessage: "Examples: npm run dev, swift build, or git status.",
                addLabel: "Add Command",
                browseLabel: nil,
                rowStyle: .plain,
                accentColor: appAccentColor,
                darkSurfaceColor: darkSurfaceColor,
                quickActionLabel: nil,
                items: $draft.terminalCommands
            )

            formSection(
                title: "Next Cue",
                subtitle: "One useful sentence for future-you."
            ) {
                textEditorWithPlaceholder(
                    text: $draft.lastNote,
                    placeholder: "What should you remember before you return?"
                )
            }

            Toggle("Keep this project in Favorites", isOn: $draft.isFavorite)
                .toggleStyle(.switch)
                .font(.subheadline)
        }
        .padding(.top, 8)
    }

    private var workspaceContextSummary: String {
        var items: [String] = []
        if !draft.folderPath.trimmed.isEmpty { items.append("folder") }
        if !draft.apps.normalizedEntries().isEmpty { items.append("\(draft.apps.normalizedEntries().count) apps") }
        if !draft.urls.normalizedEntries().isEmpty { items.append("\(draft.urls.normalizedEntries().count) links") }
        if !draft.terminalCommands.normalizedEntries().isEmpty { items.append("\(draft.terminalCommands.normalizedEntries().count) commands") }
        if !draft.lastNote.trimmed.isEmpty { items.append("next cue") }

        return items.isEmpty ? "Optional. Add only what helps you return to this work." : items.joined(separator: " · ")
    }

    private func labeledField(title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(surfaceFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.05), lineWidth: 1)
                        )
                )
        }
    }

    private func formSection<Content: View>(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var runningAppsToAdd: [String] {
        availableApplications
            .filter(\.isRunning)
            .map(\.path)
            .filter { !draft.apps.contains($0) }
    }

    private func appendRunningApps() {
        let newApps = runningAppsToAdd
        guard !newApps.isEmpty else { return }
        draft.apps.append(contentsOf: newApps)
    }

    private func subtleCallout(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colorScheme == .dark ? darkSurfaceColor.opacity(0.72) : Color.primary.opacity(0.035))
            )
    }

    private func textEditorWithPlaceholder(text: Binding<String>, placeholder: String) -> some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: text)
                .font(.body)
                .padding(10)
                .frame(minHeight: 132)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(surfaceFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.05), lineWidth: 1)
                        )
                )

            if text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(placeholder)
                    .font(.body)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 16)
                    .allowsHitTesting(false)
            }
        }
    }

    private var folderOpenerChooser: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                folderOpenerChip(
                    title: "Finder",
                    subtitle: "Default Mac folder view",
                    icon: Image(systemName: "folder"),
                    isSelected: draft.folderLaunchMode.isFinder
                ) {
                    draft.folderLaunchMode = .finder
                }

                ForEach(availableIDEChoices, id: \.id) { app in
                    folderOpenerChip(
                        title: app.title,
                        subtitle: app.isRunning ? "Running now" : "Open folder here",
                        icon: Image(nsImage: ApplicationCatalog.icon(for: app.path, size: 28)),
                        isSelected: isFolderOpenerSelected(app),
                    ) {
                        draft.folderLaunchMode = .application(app.path)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var availableIDEChoices: [DiscoveredApplication] {
        let ideas = availableIDEApplications
        if ideas.isEmpty {
            return []
        }
        return Array(ideas.prefix(8))
    }

    private func isFolderOpenerSelected(_ app: DiscoveredApplication) -> Bool {
        guard draft.folderLaunchMode.kind == .application,
              let selectedEntry = draft.folderLaunchMode.applicationEntry else {
            return false
        }

        if selectedEntry == app.path {
            return true
        }

        if let bundleIdentifier = app.bundleIdentifier {
            return selectedEntry == bundleIdentifier
        }

        return false
    }

    private func folderOpenerChip(
        title: String,
        subtitle: String,
        icon: Image,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                icon
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .foregroundStyle(.primary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 138, alignment: .leading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        isSelected
                            ? appAccentColor.opacity(colorScheme == .dark ? 0.22 : 0.16)
                            : (colorScheme == .dark ? darkSurfaceColor : Color(nsColor: .textBackgroundColor))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(isSelected ? appAccentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
