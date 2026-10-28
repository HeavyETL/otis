import Combine
import Foundation

enum PreferencesDestination: CaseIterable, Hashable {
    case general
    case shortcuts
    case models
    case history
    case about
}

@MainActor
final class PreferencesModel: ObservableObject {
    @Published private(set) var selectedDestination:
        PreferencesDestination = .general
    @Published private(set) var presentationRevision = 0
    @Published private(set) var mode: DictationMode
    @Published private(set) var recordingBinding:
        KeybindingListener.KeyBinding
    @Published private(set) var modeSwitchBinding:
        KeybindingListener.KeyBinding
    @Published private(set) var modelSnapshot:
        ModelMenuSnapshot
    let loginItem: LoginItemState
    let microphones: MicrophoneSelection
    let history: TranscriptHistory

    var onAction: ((SettingsAction) -> Void)?
    var onRequestCapture:
        ((BindingCapture.Target) -> Void)?

    init(
        loginItem: LoginItemState,
        mode: DictationMode,
        recordingBinding: KeybindingListener.KeyBinding,
        modeSwitchBinding: KeybindingListener.KeyBinding,
        microphones: MicrophoneSelection,
        modelSnapshot: ModelMenuSnapshot,
        history: TranscriptHistory
    ) {
        self.loginItem = loginItem
        self.mode = mode
        self.recordingBinding = recordingBinding
        self.modeSwitchBinding = modeSwitchBinding
        self.microphones = microphones
        self.modelSnapshot = modelSnapshot
        self.history = history
    }

    // MARK: - Apply (controller -> model)

    func apply(mode: DictationMode) {
        self.mode = mode
    }

    func apply(
        recordingBinding: KeybindingListener.KeyBinding
    ) {
        self.recordingBinding = recordingBinding
    }

    func apply(
        modeSwitchBinding: KeybindingListener.KeyBinding
    ) {
        self.modeSwitchBinding = modeSwitchBinding
    }

    func apply(modelSnapshot: ModelMenuSnapshot) {
        self.modelSnapshot = modelSnapshot
    }

    var availableModes: [DictationMode] {
        DictationMode.available(
            supportsVerbatim: verbatimBlockingModelName == nil
        )
    }

    /// Display name of the active model when it rules out Verbatim.
    var verbatimBlockingModelName: String? {
        guard let id = modelSnapshot.activeModelID,
              let spec = Registry.find(id),
              !spec.supportsVerbatim else { return nil }
        return spec.displayName
    }

    // MARK: - User intents (view -> action)

    func selectDestination(
        _ destination: PreferencesDestination
    ) {
        selectedDestination = destination
    }

    func refreshForPresentation() {
        loginItem.refresh()
        presentationRevision &+= 1
    }

    func selectMode(_ mode: DictationMode) {
        onAction?(.modeChanged(mode))
    }

    func selectModel(_ model: ModelSpec) {
        onAction?(.modelChanged(model))
    }

    func selectRecordingPreset(
        _ binding: KeybindingListener.KeyBinding
    ) {
        guard !binding.hasSamePhysicalKey(
            as: modeSwitchBinding
        ) else { return }
        onAction?(.sourceChanged(binding))
    }

    func selectMic(_ device: AudioInputDevice?) {
        onAction?(
            .micChanged(
                uid: device?.uid,
                name: device?.name
            )
        )
    }

    func requestCapture(
        _ target: BindingCapture.Target
    ) {
        onRequestCapture?(target)
    }

    // MARK: - Model status

    static func modelStatus(
        for spec: ModelSpec,
        in snapshot: ModelMenuSnapshot
    ) -> String {
        if let download = snapshot.downloads[spec.id] {
            if download.stage == .unpacking {
                return SettingsCopy.Models.unpacking
            }
            let percent = download.totalBytes > 0
                ? Int(
                    Double(download.completedBytes)
                        / Double(download.totalBytes)
                        * 100
                )
                : 0
            return SettingsCopy.Models.downloading(percent)
        }
        if let failure = snapshot.failures[spec.id] {
            return SettingsCopy.Models.failedWithReason(failure)
        }
        if snapshot.activeModelID == spec.id {
            return SettingsCopy.Models.loaded
        }
        if snapshot.readyModelIDs.contains(spec.id) {
            return SettingsCopy.Models.ready
        }
        return ModelMenuSnapshot.formattedDownloadBytes(
            spec.downloadBytes
        )
    }
}
