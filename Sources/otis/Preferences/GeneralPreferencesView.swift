import SwiftUI

struct GeneralPreferencesView: View {
    @ObservedObject var model: PreferencesModel

    @ObservedObject var loginItem: LoginItemState
    @ObservedObject private var microphones: MicrophoneSelection
    @AppStorage(ToggleIdleTimeout.enabledKey)
    private var idleTimeoutEnabled = true
    @AppStorage(ToggleIdleTimeout.secondsKey)
    private var idleTimeoutSeconds = ToggleIdleTimeout.defaultSeconds

    init(model: PreferencesModel, loginItem: LoginItemState) {
        self.model = model
        self.loginItem = loginItem
        _microphones = ObservedObject(wrappedValue: model.microphones)
    }

    var body: some View {
        PreferencesPage {
            VStack(alignment: .leading, spacing: OtisTheme.spacingSmall) {
                Text(SettingsCopy.General.dictationMode)
                    .font(.headline)
                VStack(spacing: OtisTheme.spacingSmall) {
                    ForEach(model.availableModes, id: \.self) { mode in
                        modeRow(mode)
                    }
                }
                if let name = model.verbatimBlockingModelName {
                    Text(SettingsCopy.General.verbatimUnavailable(name))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            microphoneSection

            PreferencesSection(title: SettingsCopy.General.toggleRecording) {
                Toggle(
                    SettingsCopy.General.idleTimeoutEnabled,
                    isOn: $idleTimeoutEnabled
                )
                HStack {
                    TextField(
                        SettingsCopy.General.idleTimeoutSeconds,
                        value: $idleTimeoutSeconds,
                        format: .number.grouping(.never)
                    )
                    .frame(width: 120)
                    .onChange(of: idleTimeoutSeconds) { _, seconds in
                        let clamped = ToggleIdleTimeout.clamped(seconds)
                        if clamped != seconds {
                            idleTimeoutSeconds = clamped
                        }
                    }
                    Text(SettingsCopy.General.idleTimeoutUnit)
                        .foregroundStyle(.secondary)
                }
                .disabled(!idleTimeoutEnabled)
                Text(SettingsCopy.General.idleTimeoutExplanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if loginItem.isAvailable {
                PreferencesSection(title: SettingsCopy.General.startup) {
                    if loginItem.isEnabled != nil {
                        Toggle(
                            SettingsCopy.General.launchAtLogin,
                            isOn: loginEnabledBinding
                        )
                        .disabled(loginItem.isEnabled == nil)
                    } else {
                        Text(SettingsCopy.General.launchAtLogin)
                            .foregroundStyle(.secondary)
                            .disabled(true)
                    }
                }
            }
        }
        .task(id: model.presentationRevision) {
            microphones.refresh()
        }
    }

    private func modeRow(_ mode: DictationMode) -> some View {
        Button {
            model.selectMode(mode)
        } label: {
            HStack(spacing: OtisTheme.spacingMedium) {
                LogoMark(size: 20, mode: mode)
                    .foregroundStyle(
                        model.mode == mode
                            ? OtisTheme.accent
                            : .secondary
                    )
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(mode.menuTitle)
                        .font(.headline)
                    Text(modeExplanation(mode))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: model.mode == mode
                    ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(
                        model.mode == mode ? OtisTheme.accent : .secondary
                    )
                    .accessibilityHidden(true)
            }
            .padding(OtisTheme.spacingMedium)
            .background(
                model.mode == mode
                    ? OtisTheme.accentSoft
                    : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: OtisTheme.cornerRadius)
            )
            .overlay {
                RoundedRectangle(cornerRadius: OtisTheme.cornerRadius)
                    .strokeBorder(
                        model.mode == mode
                            ? OtisTheme.accent.opacity(0.4)
                            : .clear,
                        lineWidth: 1
                    )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(
            model.mode == mode ? .isSelected : []
        )
    }

    private func modeExplanation(_ mode: DictationMode) -> String {
        switch mode {
        case .verbatim:
            return SettingsCopy.General.verbatim
        case .dictation:
            return SettingsCopy.General.dictation
        case .command:
            return SettingsCopy.General.command
        }
    }

    private var microphoneSection: some View {
        let snapshot = microphones.snapshot

        return PreferencesSection(title: SettingsCopy.General.microphone) {
            microphonePicker(snapshot: snapshot)
            if snapshot.isDisconnected {
                Label(
                    SettingsCopy.General.disconnectedMicrophone,
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func microphonePicker(
        snapshot: MicrophoneSelection.Snapshot
    ) -> some View {
        Picker(
            SettingsCopy.General.microphoneInput,
            selection: Binding(
                get: { microphones.snapshot.selectedUID },
                set: { uid in
                    guard microphones.isSelectionEnabled else { return }
                    guard let uid else {
                        model.selectMic(nil)
                        return
                    }
                    guard let device = microphones.snapshot.devices
                        .first(where: { $0.uid == uid })
                    else {
                        return
                    }
                    model.selectMic(device)
                }
            )
        ) {
            Text(SettingsCopy.General.systemDefault)
                .tag(String?.none)
            ForEach(snapshot.devices, id: \.uid) { device in
                Text(device.name)
                    .tag(Optional(device.uid))
            }
            if let uid = snapshot.selectedUID,
               snapshot.isDisconnected || !snapshot.hasLoaded {
                Text(
                    snapshot.displayName
                        + (snapshot.isDisconnected
                            ? SettingsCopy.General.disconnectedSuffix
                            : "")
                )
                .tag(Optional(uid))
                .disabled(true)
            }
        }
        .disabled(!microphones.isSelectionEnabled)
    }

    private var loginEnabledBinding: Binding<Bool> {
        Binding(
            get: { loginItem.isEnabled ?? false },
            set: { enabled in
                guard loginItem.isEnabled != nil else { return }
                loginItem.setEnabled(enabled)
            }
        )
    }
}
