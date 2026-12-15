import AppKit
import SwiftUI

struct QuickAccessPanelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var store: ProjectStore
    let launcher: ProjectLauncher
    @ObservedObject var settingsStore: AppSettingsStore
    let sessionTracker: SessionTracker
    let onClose: () -> Void

    @State private var query = ""
    @State private var statusMessage: String?

    private var accent: Color {
        settingsStore.accentTheme.resolvedAccentColor(for: colorScheme)
    }

    private var feedbackAnimation: Animation {
        .easeInOut(duration: 0.16 * settingsStore.performanceMode.motionDurationScale)
    }

    private var filteredProjects: [Project] {
        let normalizedQuery = query.trimmed
        guard !normalizedQuery.isEmpty else {
            return Array(store.projects.prefix(10))
        }

        return store.projects.filter { project in
            project.name.localizedCaseInsensitiveContains(normalizedQuery)
                || project.projectDescription.localizedCaseInsensitiveContains(normalizedQuery)
                || project.lastNote.localizedCaseInsensitiveContains(normalizedQuery)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            searchField

            if query.isEmpty, let project = store.lastLaunchedProject {
                resumeCard(project)
            }

            projectList
            bottomBar
        }
        .padding(16)
        .frame(width: 440, height: 480, alignment: .topLeading)
        .tint(accent)
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), lineWidth: 0.7)
        )
        .onAppear {
            query = ""
            statusMessage = nil
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accent)

            Text("Quick Access")
                .font(.system(size: 18, weight: .semibold))

            Spacer()

            Text(settingsStore.quickAccessShortcut.displayString)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            TextField("Search projects", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(controlFill)
        )
    }

    private func resumeCard(_ project: Project) -> some View {
        Button {
            launch(project)
        } label: {
            HStack(spacing: 11) {
                Image(systemName: "play.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(accent))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Resume last")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)

                    Text(project.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(accent.opacity(colorScheme == .dark ? 0.12 : 0.09))
            )
        }
        .buttonStyle(.plain)
    }

    private var projectList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(query.isEmpty ? "Projects" : "Results")
                    .font(.system(size: 11, weight: .semibold))

                Spacer()

                Text("\(filteredProjects.count)")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 2)

            if filteredProjects.isEmpty {
                VStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.tertiary)

                    Text("No matching projects")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(filteredProjects) { project in
                            projectRow(project)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func projectRow(_ project: Project) -> some View {
        Button {
            launch(project)
        } label: {
            HStack(spacing: 10) {
                ProjectBadgeView(project: project, accentColor: accent, size: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(project.projectDescription.nilIfBlank ?? project.folderPath.nilIfBlank ?? "Project workspace")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "play.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.028))
            )
        }
        .buttonStyle(.plain)
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            bottomAction("Capture", icon: "camera.viewfinder") {
                saveCurrentSession()
            }

            bottomAction("New", icon: "plus") {
                showNewProjectEditor()
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .transition(.opacity)
            }

            Spacer(minLength: 8)

            Button {
                showEmbeddedSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Settings")
        }
    }

    private func bottomAction(
        _ title: String,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 10.5, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Capsule().fill(controlFill))
        }
        .buttonStyle(.plain)
    }

    private func launch(_ project: Project) {
        Task {
            let result = await launcher.launch(project)
            store.recordLaunch(of: project)

            if result.hasWarnings {
                withAnimation(feedbackAnimation) {
                    statusMessage = result.warnings.first ?? "Launched with warnings"
                }
            } else if settingsStore.closeQuickAccessAfterLaunch {
                onClose()
            }
        }
    }

    private func saveCurrentSession() {
        let generator = SessionProjectGenerator(sessionTracker: sessionTracker)
        let generated = generator.generateDraft()
        var project = generated.draft.buildProject()

        if store.projects.contains(where: { $0.name == project.name }) {
            let suffix = Date().formatted(date: .omitted, time: .shortened)
            project.name = "\(project.name) \(suffix)"
        }

        store.add(project)
        withAnimation(feedbackAnimation) {
            statusMessage = "Session saved"
        }
    }

    private func showEmbeddedSettings() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first(where: { $0.identifier?.rawValue == "ProjectResumeMainWindow" })?.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: .projectResumeShowSettingsRequested, object: nil)
        onClose()
    }

    private func showNewProjectEditor() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first(where: { $0.identifier?.rawValue == "ProjectResumeMainWindow" })?.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: .projectResumeNewProjectRequested, object: nil)
        onClose()
    }

    private var panelBackground: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Rectangle().fill(colorScheme == .dark ? Color(white: 0.055).opacity(0.93) : Color.white.opacity(0.72))
        }
    }

    private var controlFill: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045)
    }
}
