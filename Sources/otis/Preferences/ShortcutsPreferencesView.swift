import SwiftUI

struct ShortcutsPreferencesView: View {
    @ObservedObject var model: PreferencesModel

    var body: some View {
        PreferencesPage {
            VStack(alignment: .leading, spacing: OtisTheme.spacingMedium) {
                shortcutRow(
                    title: SettingsCopy.Shortcuts.recordTitle,
                    effect: SettingsCopy.Shortcuts.recordEffect,
                    binding: model.recordingBinding,
                    systemImage: "waveform"
                ) {
                    recordingControls
                }

                shortcutRow(
                    title: SettingsCopy.Shortcuts.switchTitle,
                    effect: SettingsCopy.Shortcuts.switchEffect,
                    binding: model.modeSwitchBinding,
                    systemImage: "arrow.triangle.2.circlepath"
                ) {
                    Button(SettingsCopy.Shortcuts.changeShortcut) {
                        model.requestCapture(.modeSwitch)
                    }
                }

                if bindingsConflict {
                    conflictFeedback
                }
            }
        }
    }

    private var recordingControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                presetButton(
                    .fn,
                    title: SettingsCopy.Shortcuts.fn,
                    systemImage: "globe"
                )
                presetButton(
                    .mic,
                    title: SettingsCopy.Shortcuts.microphone,
                    systemImage: "mic"
                )
                Button(SettingsCopy.Shortcuts.setCustom) {
                    model.requestCapture(.hotkey)
                }
            }
            if let unavailablePreset {
                Text(
                    unavailablePreset
                        + SettingsCopy.Shortcuts.presetConflictSuffix
                )
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func presetButton(
        _ binding: KeybindingListener.KeyBinding,
        title: String,
        systemImage: String
    ) -> some View {
        let selected = model.recordingBinding
            .hasSamePhysicalKey(as: binding)
        let conflicting = model.modeSwitchBinding
            .hasSamePhysicalKey(as: binding)

        return Button {
            model.selectRecordingPreset(binding)
        } label: {
            Label(
                selected
                    ? title + SettingsCopy.Shortcuts.selectedSuffix
                    : title,
                systemImage: selected
                    ? "checkmark.circle.fill"
                    : systemImage
            )
        }
        .disabled(conflicting)
        .accessibilityHint(
            conflicting
                ? SettingsCopy.Shortcuts.conflictHint
                : SettingsCopy.Shortcuts.recordingHint(binding.menuTitle)
        )
    }

    private var unavailablePreset: String? {
        if model.modeSwitchBinding.hasSamePhysicalKey(as: .fn) {
            return SettingsCopy.Shortcuts.fn
        }
        if model.modeSwitchBinding.hasSamePhysicalKey(as: .mic) {
            return SettingsCopy.Shortcuts.microphone
        }
        return nil
    }

    private func shortcutRow<Controls: View>(
        title: String,
        effect: String,
        binding: KeybindingListener.KeyBinding,
        systemImage: String,
        @ViewBuilder controls: () -> Controls
    ) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(OtisTheme.accent)
                .frame(width: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(title)
                        .font(.headline)
                    Text(binding.menuTitle)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(OtisTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            OtisTheme.accentSoft,
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                }
                Text(effect)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                controls()
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(OtisTheme.spacingMedium)
        .background(
            .background.secondary,
            in: RoundedRectangle(cornerRadius: OtisTheme.cornerRadius)
        )
        .accessibilityElement(children: .contain)
    }

    private var bindingsConflict: Bool {
        model.recordingBinding.hasSamePhysicalKey(
            as: model.modeSwitchBinding
        )
    }

    private var conflictFeedback: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(SettingsCopy.Shortcuts.conflictTitle)
                    .fontWeight(.semibold)
                Text(SettingsCopy.Shortcuts.conflictDescription)
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }
}
