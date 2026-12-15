import AppKit
import SwiftUI

struct MenuBarProjectsView: View {
    @ObservedObject var store: ProjectStore
    let launcher: ProjectLauncher
    let appController: AppController
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var sparkleUpdateService: SparkleUpdateService
    @ObservedObject var nowPlayingService: NowPlayingService

    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color {
        settingsStore.accentTheme.resolvedAccentColor(for: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if let project = store.lastLaunchedProject {
                currentWorkspace(project)
            } else {
                emptyState
            }

            actionRow
            footer
        }
        .padding(12)
        .frame(width: 300)
        .tint(accent)
        .background(popupBackground)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "rectangle.stack.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent)

            Text("Project Resume")
                .font(.system(size: 14, weight: .semibold))

            Spacer()

            Button {
                openWindow(id: "main")
            } label: {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Open Project Resume")
        }
    }

    private func currentWorkspace(_ project: Project) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(project.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)

                Text(projectSummary(for: project))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                launch(project)
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(accent))
            }
            .buttonStyle(.plain)
            .help("Resume \(project.name)")
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035))
        )
    }

    private var emptyState: some View {
        HStack {
            Text("No workspace selected")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)

            Spacer()

            Button("Capture") {
                captureSession()
            }
            .font(.system(size: 11, weight: .semibold))
            .buttonStyle(.plain)
            .foregroundStyle(accent)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035))
        )
    }

    private var actionRow: some View {
        HStack(spacing: 7) {
            menuAction("Quick Access", icon: "bolt.fill") {
                appController.toggleQuickAccess()
            }

            menuAction("Capture", icon: "camera.viewfinder") {
                captureSession()
            }

            if nowPlayingService.item != nil {
                menuAction("Audio", icon: "waveform") {
                    appController.toggleNowPlayingShelf()
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button {
                appController.showSettings()
            } label: {
                Image(systemName: "gearshape")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Settings")

            Spacer()

            Menu {
                if sparkleUpdateService.isRunningBetaBuild {
                    Button("Check for Updates") {
                        appController.presentMainWindow()
                        sparkleUpdateService.checkForUpdates(feedDirectoryPath: settingsStore.betaUpdateDirectoryPath)
                    }
                }

                Button("Quit Project Resume") {
                    NSApp.terminate(nil)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private func menuAction(
        _ title: String,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(accent)

                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
            )
        }
        .buttonStyle(.plain)
    }

    private func projectSummary(for project: Project) -> String {
        let apps = project.apps.normalizedEntries().count
        let links = project.urls.normalizedEntries().count
        return "\(apps) apps · \(links) links"
    }

    private func captureSession() {
        openWindow(id: "main")
        NotificationCenter.default.post(name: .projectResumeCaptureSessionRequested, object: nil)
    }

    private func launch(_ project: Project) {
        Task {
            _ = await launcher.launch(project)
            store.recordLaunch(of: project)
        }
    }

    private var popupBackground: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(colorScheme == .dark ? Color(white: 0.055).opacity(0.98) : Color.white.opacity(0.96))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), lineWidth: 0.8)
            )
    }
}
