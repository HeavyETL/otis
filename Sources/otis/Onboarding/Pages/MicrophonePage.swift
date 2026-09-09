import SwiftUI

struct MicrophonePage: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        OnboardingPage(
            page: .microphone,
            title: "Allow microphone access",
            subtitle: "Otis listens only while "
                + "your dictation key is held."
        ) {
            VStack(
                alignment: .leading,
                spacing: OtisTheme.spacingMedium
            ) {
                HStack(
                    spacing: OtisTheme.spacingMedium
                ) {
                    Image(systemName: "mic.fill")
                        .font(.title2)
                        .foregroundStyle(OtisTheme.accent)
                        .frame(width: 32)
                    VStack(
                        alignment: .leading,
                        spacing: 4
                    ) {
                        Text("Why Otis needs this")
                            .font(.headline)
                        Text(
                            "Audio is captured only while "
                                + "you hold the dictation key "
                                + "and is transcribed "
                                + "on your Mac."
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(
                            horizontal: false,
                            vertical: true
                        )
                    }
                }
                .padding(OtisTheme.spacingMedium)
                .background(
                    .background.secondary,
                    in: RoundedRectangle(
                        cornerRadius:
                            OtisTheme.cornerRadius
                    )
                )
                .accessibilityElement(children: .combine)

                PermissionStatusView(
                    check: model.microphoneStatus,
                    grantedText:
                        "Microphone access granted",
                    waitingText:
                        "Waiting for microphone access"
                )
            }
        } footer: {
            footer
        }
    }

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: OtisTheme.spacingMedium) {
            Button("Back") {
                model.goBack()
            }
            Spacer()
            Group {
                switch model.microphoneStatus.status {
                case .ok:
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(
                            "Microphone granted, continuing"
                        )
                case .fail(let message)
                    where message == "not yet requested":
                    Button("Allow Microphone") {
                        model.requestMicrophone()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityHint(
                        "Show the macOS microphone permission prompt"
                    )
                case .fail:
                    Button("Open System Settings") {
                        model.openSettings(pane: "Privacy_Microphone")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityHint(
                        "Open Privacy and Security settings "
                            + "for microphone access"
                    )
                case .warn:
                    Button("Check Again") {
                        model.requestMicrophone()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}
