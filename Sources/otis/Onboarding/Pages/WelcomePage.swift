import SwiftUI

struct WelcomePage: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        OnboardingPage(
            page: .welcome,
            title: "Welcome to Otis",
            subtitle:
                "Voice to text in any app, on your Mac."
        ) {
            VStack(spacing: OtisTheme.spacingLarge) {
                LogoMark(size: 96)
                    .foregroundStyle(.primary)

                HStack(
                    spacing: OtisTheme.spacingMedium
                ) {
                    stepTile(
                        icon: "keyboard",
                        step: "Hold",
                        detail:
                            "Press and hold your dictation key"
                    )
                    stepTile(
                        icon: "waveform",
                        step: "Speak",
                        detail:
                            "Say what you want to type"
                    )
                    stepTile(
                        icon: "text.cursor",
                        step: "Release",
                        detail:
                            "Text appears at your cursor"
                    )
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
        } footer: {
            Button("Get Started") {
                model.advance()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityHint(
                "Continue to microphone setup"
            )
        }
    }

    private func stepTile(
        icon: String,
        step: String,
        detail: String
    ) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(OtisTheme.accent)
            Text(step)
                .font(.headline)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(OtisTheme.spacingMedium)
        .background(
            .background.secondary,
            in: RoundedRectangle(
                cornerRadius:
                    OtisTheme.cornerRadius
            )
        )
    }
}
