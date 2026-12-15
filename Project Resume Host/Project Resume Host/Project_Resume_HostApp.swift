import SwiftUI
import ProjectResumeKit

@main
struct Project_Resume_HostApp: App {
    @NSApplicationDelegateAdaptor(ProjectResumeAppDelegate.self) private var appDelegate

    var body: some Scene {
        ProjectResumeScenes()
    }
}
