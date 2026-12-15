import SwiftUI
import WidgetKit
import ProjectResumeWidgetSupport

struct ResumeLastProjectEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct ResumeLastProjectProvider: TimelineProvider {
    func placeholder(in context: Context) -> ResumeLastProjectEntry {
        ResumeLastProjectEntry(date: .now, snapshot: loadSnapshot() ?? .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (ResumeLastProjectEntry) -> Void) {
        completion(ResumeLastProjectEntry(date: .now, snapshot: loadSnapshot() ?? .preview))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ResumeLastProjectEntry>) -> Void) {
        let entry = ResumeLastProjectEntry(date: .now, snapshot: loadSnapshot() ?? .preview)
        let refreshDate = Calendar.current.date(byAdding: .minute, value: 15, to: .now) ?? .now.addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(refreshDate)))
    }

    private func loadSnapshot() -> WidgetSnapshot? {
        try? WidgetSnapshotStore().readSnapshot()
    }
}

struct ResumeLastProjectWidgetView: View {
    let entry: ResumeLastProjectProvider.Entry
    @Environment(\.widgetFamily) private var widgetFamily
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode

    private var project: WidgetProjectSnapshot {
        entry.snapshot.lastProject ?? .preview
    }

    private var noteText: String {
        if let note = project.notePreview, !note.isEmpty {
            return note
        }
        return "Ready to jump back in."
    }

    private var resourceText: String {
        var parts: [String] = []
        if project.appCount > 0 { parts.append("\(project.appCount) apps") }
        if project.linkCount > 0 { parts.append("\(project.linkCount) links") }
        if project.commandCount > 0 { parts.append("\(project.commandCount) commands") }
        return parts.isEmpty ? "No saved resources" : parts.joined(separator: " · ")
    }

    private var freshnessText: String {
        let referenceDate = project.lastLaunchedAt ?? project.updatedAt
        return referenceDate.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }

    private var isDimmedDesktopMode: Bool {
        widgetRenderingMode != .fullColor
    }

    private var labelStyle: some ShapeStyle {
        isDimmedDesktopMode ? AnyShapeStyle(.white.opacity(0.84)) : AnyShapeStyle(.secondary)
    }

    private var primaryStyle: some ShapeStyle {
        isDimmedDesktopMode ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)
    }

    private var secondaryStyle: some ShapeStyle {
        isDimmedDesktopMode ? AnyShapeStyle(.white.opacity(0.78)) : AnyShapeStyle(.secondary)
    }

    private var tertiaryStyle: some ShapeStyle {
        isDimmedDesktopMode ? AnyShapeStyle(.white.opacity(0.64)) : AnyShapeStyle(.tertiary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: widgetFamily == .systemSmall ? 10 : 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("RESUME")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(labelStyle)
                Spacer(minLength: 8)
                Text(freshnessText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tertiaryStyle)
            }

            VStack(alignment: .leading, spacing: widgetFamily == .systemSmall ? 6 : 8) {
                Text(project.name)
                    .font(widgetFamily == .systemSmall ? .headline : .title3.weight(.semibold))
                    .foregroundStyle(primaryStyle)
                    .lineLimit(widgetFamily == .systemSmall ? 3 : 2)

                if widgetFamily != .systemSmall {
                    Text(noteText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(primaryStyle)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 4) {
                Text(resourceText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(secondaryStyle)
                    .lineLimit(1)

                Text(widgetFamily == .systemSmall ? "Tap to reopen" : "Tap to reopen the last project")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tertiaryStyle)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding()
    }
}

struct ResumeLastProjectWidget: Widget {
    let kind = "ProjectResume.ResumeLastProjectWidget.v2"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ResumeLastProjectProvider()) { entry in
            ResumeLastProjectWidgetView(entry: entry)
                .widgetURL(entry.snapshot.lastProject.map { WidgetBridge.projectURL(for: $0.id) })
                .containerBackground(for: .widget) {
                    WidgetSurfaceBackground()
                }
        }
        .configurationDisplayName("Resume Last Project")
        .description("Quickly jump back into your most recently launched project.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct FavoriteProjectsWidget: Widget {
    let kind = "ProjectResume.FavoriteProjectsWidget.v2"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ResumeLastProjectProvider()) { entry in
            FavoriteProjectsWidgetView(entry: entry)
                .widgetURL(
                    entry.snapshot.favoriteProjects.first.map { WidgetBridge.projectURL(for: $0.id) }
                        ?? entry.snapshot.lastProject.map { WidgetBridge.projectURL(for: $0.id) }
                )
                .containerBackground(for: .widget) {
                    WidgetSurfaceBackground()
                }
        }
        .configurationDisplayName("Favorite Projects")
        .description("Keep your top projects one click away.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct FavoriteProjectsWidgetView: View {
    let entry: ResumeLastProjectProvider.Entry
    @Environment(\.widgetFamily) private var widgetFamily
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode

    private var projects: [WidgetProjectSnapshot] {
        let favorites = entry.snapshot.favoriteProjects
        if favorites.isEmpty, let last = entry.snapshot.lastProject {
            return [last]
        }
        return favorites
    }

    private func resourceText(for project: WidgetProjectSnapshot) -> String {
        var parts: [String] = []
        if project.appCount > 0 { parts.append("\(project.appCount) apps") }
        if project.linkCount > 0 { parts.append("\(project.linkCount) links") }
        if project.commandCount > 0 { parts.append("\(project.commandCount) commands") }
        return parts.isEmpty ? "No saved resources" : parts.joined(separator: " · ")
    }

    private func freshnessText(for project: WidgetProjectSnapshot) -> String {
        let referenceDate = project.lastLaunchedAt ?? project.updatedAt
        return referenceDate.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }

    private var isDimmedDesktopMode: Bool {
        widgetRenderingMode != .fullColor
    }

    private var labelStyle: some ShapeStyle {
        isDimmedDesktopMode ? AnyShapeStyle(.white.opacity(0.84)) : AnyShapeStyle(.secondary)
    }

    private var primaryStyle: some ShapeStyle {
        isDimmedDesktopMode ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)
    }

    private var secondaryStyle: some ShapeStyle {
        isDimmedDesktopMode ? AnyShapeStyle(.white.opacity(0.78)) : AnyShapeStyle(.secondary)
    }

    private var tertiaryStyle: some ShapeStyle {
        isDimmedDesktopMode ? AnyShapeStyle(.white.opacity(0.64)) : AnyShapeStyle(.tertiary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: widgetFamily == .systemSmall ? 10 : 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("FAVORITES")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(labelStyle)
                Spacer(minLength: 8)
                if !projects.isEmpty {
                    Text("\(projects.count)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tertiaryStyle)
                }
            }

            if projects.isEmpty {
                Spacer(minLength: 0)
                Text("No favorites yet")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(secondaryStyle)
                    .lineLimit(2)
                Text("Mark projects as favorites to keep them one tap away.")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(tertiaryStyle)
                    .lineLimit(2)
                Spacer(minLength: 0)
            } else if widgetFamily == .systemSmall {
                let project = projects[0]
                Spacer(minLength: 0)
                Text(project.name)
                    .font(.headline)
                    .foregroundStyle(primaryStyle)
                    .lineLimit(3)
                Text(resourceText(for: project))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(secondaryStyle)
                    .lineLimit(1)
                Text("Opened \(freshnessText(for: project))")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tertiaryStyle)
                    .lineLimit(1)
                if projects.count > 1 {
                    Text("+\(projects.count - 1) more favorite\(projects.count == 2 ? "" : "s")")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tertiaryStyle)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(projects.prefix(3), id: \.id) { project in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(project.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(primaryStyle)
                                    .lineLimit(1)

                                Text(resourceText(for: project))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(secondaryStyle)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text(freshnessText(for: project))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(tertiaryStyle)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
                Text("Open the app to reorder or edit favorites.")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tertiaryStyle)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding()
    }
}

private struct WidgetSurfaceBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode

    var body: some View {
        if widgetRenderingMode != .fullColor {
            if colorScheme == .dark {
                Color(red: 0.21, green: 0.20, blue: 0.19)
            } else {
                Color(red: 0.74, green: 0.69, blue: 0.56)
            }
        } else if colorScheme == .dark {
            Color(red: 0.12, green: 0.13, blue: 0.16)
        } else {
            Color(red: 0.96, green: 0.96, blue: 0.97)
        }
    }
}

#Preview(as: .systemSmall) {
    ResumeLastProjectWidget()
} timeline: {
    ResumeLastProjectEntry(date: .now, snapshot: .preview)
}

#Preview(as: .systemMedium) {
    ResumeLastProjectWidget()
} timeline: {
    ResumeLastProjectEntry(date: .now, snapshot: .preview)
}

#Preview("Favorites Small", as: .systemSmall) {
    FavoriteProjectsWidget()
} timeline: {
    ResumeLastProjectEntry(date: .now, snapshot: .preview)
}

#Preview("Favorites Medium", as: .systemMedium) {
    FavoriteProjectsWidget()
} timeline: {
    ResumeLastProjectEntry(date: .now, snapshot: .preview)
}
