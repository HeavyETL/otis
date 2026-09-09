import SwiftUI

struct DictationKeyPage: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        OnboardingPage(
            page: .dictationKey,
            title: "Choose your dictation key",
            subtitle: "Hold this key to dictate."
                + " macOS may already use it, so"
                + " Otis shows what to turn off."
        ) {
            VStack(
                alignment: .leading,
                spacing: OtisTheme.spacingMedium
            ) {
                choiceCards
                requirements
            }
            .frame(
                maxWidth: .infinity,
                alignment: .leading
            )
        } footer: {
            footer
        }
    }

    // MARK: - Choice cards

    private var choiceCards: some View {
        HStack(spacing: OtisTheme.spacingMedium) {
            choiceCard(
                .fn,
                icon: "globe",
                title: "Fn",
                caption: "Default"
            )
            choiceCard(
                .mic,
                icon: "mic",
                title: "F5",
                caption: "Mic key"
            )
            choiceCard(
                .custom,
                icon: "keyboard",
                title: "Custom",
                caption: customCaption
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var customCaption: String {
        model.dictationKey == .custom
            ? model.currentBinding.label
            : "Pick any key"
    }

    private func choiceCard(
        _ choice: OnboardingModel.DictationKeyChoice,
        icon: String,
        title: String,
        caption: String
    ) -> some View {
        let selected = model.dictationKey == choice
        return Button {
            model.selectDictationKey(choice)
        } label: {
            VStack(spacing: OtisTheme.spacingSmall) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(
                        selected
                            ? OtisTheme.accent
                            : .secondary
                    )
                Text(title).font(.headline)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(OtisTheme.spacingMedium)
            .background(
                .background.secondary,
                in: RoundedRectangle(
                    cornerRadius:
                        OtisTheme.cornerRadius
                )
            )
            .overlay(
                RoundedRectangle(
                    cornerRadius:
                        OtisTheme.cornerRadius
                )
                .stroke(
                    selected
                        ? OtisTheme.accent
                        : Color.secondary.opacity(0.3),
                    lineWidth: selected ? 2 : 1
                )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) \(caption)")
        .accessibilityAddTraits(
            selected ? .isSelected : []
        )
    }

    // MARK: - Requirements

    @ViewBuilder
    private var requirements: some View {
        switch model.dictationKey {
        case .fn:
            PermissionStatusView(
                check: model.fnKeyStatus,
                grantedText:
                    "Press 🌐 key to: Do Nothing",
                waitingText:
                    "Set Press 🌐 key to: Do Nothing"
            )
            PermissionStatusView(
                check: model.dictationShortcutStatus,
                grantedText:
                    "Apple Dictation shortcut: Off",
                waitingText: "Turn off the Apple"
                    + " Dictation shortcut"
            )
        case .mic:
            PermissionStatusView(
                check: model.dictationShortcutStatus,
                grantedText:
                    "Apple Dictation shortcut: Off",
                waitingText: "Turn off the Apple"
                    + " Dictation shortcut"
            )
        case .custom:
            customBindingRow
        }
    }

    private var customBindingRow: some View {
        HStack(spacing: OtisTheme.spacingMedium) {
            Image(systemName: "keyboard")
                .font(.title2)
                .foregroundStyle(OtisTheme.accent)
            VStack(alignment: .leading) {
                Text("Current key")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(model.currentBinding.label)
                    .font(.headline)
            }
            Spacer()
            Button("Change Key") {
                model.selectDictationKey(.custom)
            }
            .buttonStyle(.link)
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

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: OtisTheme.spacingMedium) {
            Button("Back") {
                model.goBack()
            }
            Button("Skip") {
                model.skipDictationKey()
            }
            .keyboardShortcut(.cancelAction)
            Spacer()
            if case .ok = model.dictationKeyStatus.status {
                Button("Continue") {
                    model.advance()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            } else {
                Button("Open Keyboard Settings") {
                    model.openSettings(
                        pane: settingsPane
                    )
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var settingsPane: String {
        if case .ok = model
            .dictationShortcutStatus.status {
            return "Keyboard"
        }
        return "Dictation"
    }
}
