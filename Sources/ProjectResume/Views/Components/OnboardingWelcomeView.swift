import AppKit
import SwiftUI

struct OnboardingWelcomeView: View {
    @Environment(\.colorScheme) private var colorScheme

    let accentColor: Color
    let darkCanvasColor: Color
    let playSound: Bool
    let onCreateProject: () -> Void
    let onCaptureSession: () -> Void
    let onSkip: () -> Void

    @State private var hasPlayedSound = false
    @State private var revealPrimary = false
    @State private var revealSecondary = false

    var body: some View {
        ZStack {
            Color.black.opacity(colorScheme == .dark ? 0.28 : 0.16)
                .ignoresSafeArea()

            ZStack {
                flowingBackdrop

                VStack(alignment: .leading, spacing: 26) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Welcome to Project Resume")
                            .font(.system(size: 38, weight: .semibold, design: .rounded))
                            .foregroundStyle(primaryText)

                        Text("Save the exact setup you want to reopen later. Start with a project, or capture the work already open on your Mac.")
                            .font(.system(size: 17, weight: .medium, design: .rounded))
                            .foregroundStyle(secondaryText)
                            .frame(maxWidth: 540, alignment: .leading)
                    }
                    .offset(y: revealPrimary ? 0 : 12)
                    .opacity(revealPrimary ? 1 : 0)

                    HStack(spacing: 14) {
                        actionCard(
                            eyebrow: "Quick Start",
                            title: "Create your first project",
                            subtitle: "Start with a name now. Add apps, links, and notes only if they help.",
                            actionTitle: "New Project",
                            action: onCreateProject
                        )

                        actionCard(
                            eyebrow: "Instant Import",
                            title: "Capture what is already open",
                            subtitle: "Pull in your active apps and browser links instead of rebuilding the project by hand.",
                            actionTitle: "Capture Session",
                            action: onCaptureSession
                        )
                    }
                    .offset(y: revealSecondary ? 0 : 18)
                    .opacity(revealSecondary ? 1 : 0)

                    HStack {
                        Text("A one-time welcome. You’ll go straight into the app after this.")
                            .font(.subheadline)
                            .foregroundStyle(tertiaryText)

                        Spacer()

                        Button("Skip") {
                            onSkip()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(secondaryText)
                    }
                    .offset(y: revealSecondary ? 0 : 18)
                    .opacity(revealSecondary ? 1 : 0)
                }
                .padding(34)
            }
            .frame(width: 760, height: 470)
            .background(
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .fill(shellBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 34, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.3 : 0.12), radius: 34, y: 22)
            )
            .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.55)) {
                revealPrimary = true
            }

            withAnimation(.easeOut(duration: 0.72).delay(0.12)) {
                revealSecondary = true
            }

            guard playSound, !hasPlayedSound else { return }
            hasPlayedSound = true
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
    }

    private var flowingBackdrop: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate

            Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size)
                context.fill(Path(rect), with: .color(baseFlowColor))

                var upper = Path()
                upper.move(to: CGPoint(x: 0, y: size.height * 0.24))
                for step in stride(from: 0.0, through: size.width + 16, by: 16) {
                    let normalized = step / max(size.width, 1)
                    let y = size.height * 0.22
                        + sin(normalized * .pi * 3.2 + time * 0.9) * 18
                        + cos(normalized * .pi * 6.0 + time * 0.55) * 8
                    upper.addLine(to: CGPoint(x: step, y: y))
                }
                upper.addLine(to: CGPoint(x: size.width, y: -40))
                upper.addLine(to: CGPoint(x: 0, y: -40))
                upper.closeSubpath()
                context.fill(
                    upper,
                    with: .linearGradient(
                        Gradient(colors: [
                            accentColor.opacity(colorScheme == .dark ? 0.24 : 0.18),
                            accentColor.opacity(0.05),
                            .clear
                        ]),
                        startPoint: CGPoint(x: size.width * 0.15, y: 0),
                        endPoint: CGPoint(x: size.width * 0.85, y: size.height * 0.5)
                    )
                )

                var lower = Path()
                lower.move(to: CGPoint(x: 0, y: size.height * 0.64))
                for step in stride(from: 0.0, through: size.width + 20, by: 20) {
                    let normalized = step / max(size.width, 1)
                    let y = size.height * 0.64
                        + sin(normalized * .pi * 2.8 - time * 0.72) * 24
                        + cos(normalized * .pi * 5.4 - time * 0.44) * 10
                    lower.addLine(to: CGPoint(x: step, y: y))
                }
                lower.addLine(to: CGPoint(x: size.width, y: size.height + 40))
                lower.addLine(to: CGPoint(x: 0, y: size.height + 40))
                lower.closeSubpath()
                context.fill(
                    lower,
                    with: .linearGradient(
                        Gradient(colors: [
                            accentColor.opacity(colorScheme == .dark ? 0.18 : 0.12),
                            accentColor.opacity(0.04),
                            .clear
                        ]),
                        startPoint: CGPoint(x: size.width * 0.2, y: size.height * 0.4),
                        endPoint: CGPoint(x: size.width * 0.9, y: size.height)
                    )
                )
            }
        }
        .overlay(alignment: .topLeading) {
            LinearGradient(
                colors: [
                    .white.opacity(colorScheme == .dark ? 0.05 : 0.24),
                    .clear
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .allowsHitTesting(false)
    }

    private func actionCard(
        eyebrow: String,
        title: String,
        subtitle: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(eyebrow.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(tertiaryText)

            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(primaryText)

                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            Button(actionTitle) {
                action()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(accentColor)
        }
        .frame(maxWidth: .infinity, minHeight: 198, alignment: .topLeading)
        .padding(22)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(borderColor.opacity(0.75), lineWidth: 1)
                )
        )
    }

    private var shellBackground: Color {
        colorScheme == .dark
            ? darkCanvasColor.opacity(0.97)
            : Color(red: 0.985, green: 0.982, blue: 0.972)
    }

    private var cardBackground: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.045)
            : Color.white.opacity(0.72)
    }

    private var borderColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.08)
            : Color.black.opacity(0.06)
    }

    private var baseFlowColor: Color {
        colorScheme == .dark
            ? darkCanvasColor.opacity(0.9)
            : Color(red: 0.972, green: 0.965, blue: 0.948)
    }

    private var primaryText: Color {
        colorScheme == .dark ? .white : Color(red: 0.12, green: 0.11, blue: 0.10)
    }

    private var secondaryText: Color {
        colorScheme == .dark ? Color.white.opacity(0.78) : Color.black.opacity(0.62)
    }

    private var tertiaryText: Color {
        colorScheme == .dark ? Color.white.opacity(0.56) : Color.black.opacity(0.44)
    }
}
