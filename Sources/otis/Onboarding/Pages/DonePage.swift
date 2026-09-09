import SwiftUI

struct DonePage: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var loginItem: LoginItemState

    var body: some View {
        OnboardingPage(
            page: .done,
            title: "Otis is ready",
            subtitle:
                "Hold \(model.currentBinding.label), speak,"
                + " then release to insert your transcript."
        ) {
            VStack(
                spacing: OtisTheme.spacingMedium
            ) {
                LogoMark(size: 64)
                    .foregroundStyle(OtisTheme.accent)

                dictateCard
                loginCard
            }
            .frame(maxWidth: .infinity)
        } footer: {
            HStack(spacing: OtisTheme.spacingMedium) {
                Button("Back") {
                    model.goBack()
                }
                Spacer()
                Button("Start Using Otis") {
                    model.finish()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityHint(
                    "Finish setup and close this window"
                )
            }
        }
    }

    private var dictateCard: some View {
        HStack {
            Image(systemName: keySymbol)
                .foregroundStyle(OtisTheme.accent)
            Text("Hold")
            Text(model.currentBinding.label)
                .font(
                    .body.monospaced()
                        .weight(.semibold)
                )
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    .quaternary,
                    in: RoundedRectangle(
                        cornerRadius: 6
                    )
                )
            Text("to dictate")
            Spacer()
        }
        .padding(OtisTheme.spacingMedium)
        .background(
            .background.secondary,
            in: RoundedRectangle(
                cornerRadius:
                    OtisTheme.cornerRadius
            )
        )
    }

    private var keySymbol: String {
        switch model.dictationKey {
        case .fn: "globe"
        case .mic: "mic"
        case .custom: "keyboard"
        }
    }

    private var loginCard: some View {
        VStack(
            alignment: .leading,
            spacing: OtisTheme.spacingSmall
        ) {
            HStack {
                Text("Launch Otis at login")
                    .foregroundStyle(
                        loginItem.isAvailable && loginItem.isEnabled != nil
                            ? .primary : .secondary
                    )
                Spacer()
                if loginItem.isEnabled != nil {
                    Toggle(
                        "Launch Otis at login",
                        isOn: Binding(
                            get: {
                                loginItem.isEnabled ?? false
                            },
                            set: {
                                guard loginItem.isEnabled != nil
                                else { return }
                                model.setLoginItem($0)
                            }
                        )
                    )
                    .toggleStyle(.switch)
                    .labelsHidden()
                }
            }
            .disabled(
                !loginItem.isAvailable || loginItem.isEnabled == nil
            )
            .accessibilityHint(loginItemHint)

            if !loginItem.isAvailable {
                Label(
                    "Launch at login is available"
                        + " from the installed app.",
                    systemImage: "info.circle"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            if let error = model.loginItemError {
                Label(
                    error,
                    systemImage:
                        "exclamationmark.triangle.fill"
                )
                .font(.callout)
                .foregroundStyle(.red)
                .accessibilityLabel(
                    "Could not update launch"
                        + " at login: \(error)"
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
    }

    private var loginItemHint: String {
        loginItem.isAvailable
            ? "Start Otis automatically"
                + " after you sign in"
            : "Unavailable because Otis is not"
                + " running from an app bundle"
    }
}
