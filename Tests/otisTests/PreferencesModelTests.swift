import XCTest
@testable import otis

@MainActor
final class PreferencesModelTests: XCTestCase {

    // MARK: - Helpers

    private func makeModel(
        mode: DictationMode = .dictation,
        recording: KeybindingListener.KeyBinding = .fn,
        modeSwitch: KeybindingListener.KeyBinding = .key23,
        snapshot: ModelMenuSnapshot? = nil
    ) -> PreferencesModel {
        PreferencesModel(
            loginItem: LoginItemState(
                isAvailable: true,
                readEnabled: { false },
                applyEnabled: { _ in
                    XCTFail("Unexpected login item write")
                    return .init(enabled: false)
                }
            ),
            mode: mode,
            recordingBinding: recording,
            modeSwitchBinding: modeSwitch,
            microphones: MicrophoneSelection(
                uid: nil,
                name: nil,
                loadDevices: { [] },
                observeDeviceChanges: false
            ),
            modelSnapshot: snapshot ?? ModelMenuSnapshot(
                selectedModelID: nil,
                activeModelID: nil
            ),
            history: TranscriptHistory(
                fileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathComponent("history.json")
            )
        )
    }

    // MARK: - Destination selection

    func testFreshModelBeginsOnGeneralDestination() {
        let model = makeModel()

        XCTAssertEqual(model.selectedDestination, .general)
    }

    func testSelectDestinationUpdatesSelection() {
        let model = makeModel()

        model.selectDestination(.models)

        XCTAssertEqual(model.selectedDestination, .models)
    }

    func testApplyOperationsPreserveSelectedDestination() {
        let model = makeModel()
        model.selectDestination(.shortcuts)

        model.apply(mode: .command)
        model.apply(recordingBinding: .mic)
        model.apply(modeSwitchBinding: .key23)
        model.apply(
            modelSnapshot: ModelMenuSnapshot(
                selectedModelID: Registry.all[0].id,
                activeModelID: Registry.all[0].id
            )
        )

        XCTAssertEqual(model.selectedDestination, .shortcuts)
    }

    // MARK: - Mode availability

    func testCleanModelHidesVerbatimWithReason() {
        let model = makeModel(snapshot: ModelMenuSnapshot(
            selectedModelID: "bark-3.0-clean-4bit",
            activeModelID: "bark-3.0-clean-4bit"
        ))

        XCTAssertEqual(model.availableModes, [.dictation, .command])
        XCTAssertEqual(
            model.verbatimBlockingModelName,
            "Underdog Bark 3.0 Clean (4-bit)"
        )
    }

    func testSupportedModelsOfferAllModes() {
        for spec in Registry.all where spec.supportsVerbatim {
            let model = makeModel(snapshot: ModelMenuSnapshot(
                selectedModelID: spec.id,
                activeModelID: spec.id
            ))
            XCTAssertEqual(model.availableModes, DictationMode.allCases)
            XCTAssertNil(model.verbatimBlockingModelName)
        }
    }

    // MARK: - modelStatus

    func testModelStatusDownloading() {
        let spec = Registry.all[0]
        let snapshot = ModelMenuSnapshot(
            selectedModelID: nil,
            activeModelID: nil,
            downloads: [
                spec.id: .init(
                    file: "f",
                    completedBytes: 50,
                    totalBytes: 100
                )
            ]
        )
        XCTAssertEqual(
            PreferencesModel.modelStatus(
                for: spec, in: snapshot
            ),
            "Downloading 50%"
        )
    }

    func testModelStatusDownloadingZeroTotal() {
        let spec = Registry.all[0]
        let snapshot = ModelMenuSnapshot(
            selectedModelID: nil,
            activeModelID: nil,
            downloads: [
                spec.id: .init(
                    file: "f",
                    completedBytes: 0,
                    totalBytes: 0
                )
            ]
        )
        XCTAssertEqual(
            PreferencesModel.modelStatus(
                for: spec, in: snapshot
            ),
            "Downloading 0%"
        )
    }

    func testModelStatusFailed() {
        let spec = Registry.all[0]
        let snapshot = ModelMenuSnapshot(
            selectedModelID: nil,
            activeModelID: nil,
            failures: [spec.id: "network"]
        )
        XCTAssertEqual(
            PreferencesModel.modelStatus(
                for: spec, in: snapshot
            ),
            "Failed \u{00b7} network"
        )
    }

    func testModelStatusLoaded() {
        let spec = Registry.all[0]
        let snapshot = ModelMenuSnapshot(
            selectedModelID: spec.id,
            activeModelID: spec.id
        )
        XCTAssertEqual(
            PreferencesModel.modelStatus(
                for: spec, in: snapshot
            ),
            "Loaded"
        )
    }

    func testModelStatusReady() {
        let spec = Registry.all[0]
        let snapshot = ModelMenuSnapshot(
            selectedModelID: nil,
            activeModelID: nil,
            readyModelIDs: [spec.id]
        )
        XCTAssertEqual(
            PreferencesModel.modelStatus(
                for: spec, in: snapshot
            ),
            "Ready"
        )
    }

    func testModelStatusDownloadingTakesPrecedence() {
        let spec = Registry.all[0]
        let snapshot = ModelMenuSnapshot(
            selectedModelID: spec.id,
            activeModelID: spec.id,
            downloads: [
                spec.id: .init(
                    file: "model.bin",
                    completedBytes: 25,
                    totalBytes: 100
                )
            ],
            readyModelIDs: [spec.id],
            failures: [spec.id: "network"]
        )

        XCTAssertEqual(
            PreferencesModel.modelStatus(
                for: spec, in: snapshot
            ),
            "Downloading 25%"
        )
    }

    func testModelStatusFailureTakesPrecedenceOverLoadedAndReady() {
        let spec = Registry.all[0]
        let snapshot = ModelMenuSnapshot(
            selectedModelID: spec.id,
            activeModelID: spec.id,
            readyModelIDs: [spec.id],
            failures: [spec.id: "network"]
        )

        XCTAssertEqual(
            PreferencesModel.modelStatus(
                for: spec, in: snapshot
            ),
            "Failed \u{00b7} network"
        )
    }

    func testModelStatusLoadedTakesPrecedenceOverReady() {
        let spec = Registry.all[0]
        let snapshot = ModelMenuSnapshot(
            selectedModelID: spec.id,
            activeModelID: spec.id,
            readyModelIDs: [spec.id]
        )

        XCTAssertEqual(
            PreferencesModel.modelStatus(
                for: spec, in: snapshot
            ),
            "Loaded"
        )
    }

    func testModelStatusFormattedSize() {
        let spec = Registry.all[0]
        let snapshot = ModelMenuSnapshot(
            selectedModelID: nil,
            activeModelID: nil
        )
        XCTAssertEqual(
            PreferencesModel.modelStatus(
                for: spec, in: snapshot
            ),
            ModelMenuSnapshot.formattedDownloadBytes(
                spec.downloadBytes
            )
        )
    }

    // MARK: - selectRecordingPreset

    func testSelectRecordingPresetEmitsAction() {
        let model = makeModel(
            recording: .fn,
            modeSwitch: .key23
        )
        var emitted: [SettingsAction] = []
        model.onAction = { emitted.append($0) }

        model.selectRecordingPreset(.mic)

        XCTAssertEqual(emitted.count, 1)
        if case .sourceChanged(let b) = emitted.first {
            XCTAssertEqual(b, .mic)
        } else {
            XCTFail("Expected sourceChanged")
        }
    }

    func testSelectRecordingPresetIgnoresConflict() {
        let conflicting = KeybindingListener.KeyBinding(
            keycode: 23, label: "5"
        )
        let model = makeModel(
            recording: .fn,
            modeSwitch: conflicting
        )
        var emitted: [SettingsAction] = []
        model.onAction = { emitted.append($0) }

        model.selectRecordingPreset(conflicting)

        XCTAssertTrue(emitted.isEmpty)
    }

    // MARK: - Intents do not mutate state

    func testSelectModeDoesNotMutate() {
        let model = makeModel(mode: .dictation)
        model.onAction = { _ in }

        model.selectMode(.command)

        XCTAssertEqual(model.mode, .dictation)
    }

    func testSelectModelDoesNotMutate() {
        let snapshot = ModelMenuSnapshot(
            selectedModelID: Registry.all[0].id,
            activeModelID: nil
        )
        let model = makeModel(snapshot: snapshot)
        model.onAction = { _ in }

        model.selectModel(Registry.all[1])

        XCTAssertEqual(
            model.modelSnapshot.selectedModelID,
            Registry.all[0].id
        )
    }

    // MARK: - Apply setters mutate state

    func testApplyMode() {
        let model = makeModel(mode: .dictation)
        model.apply(mode: .command)
        XCTAssertEqual(model.mode, .command)
    }

    func testApplyRecordingBinding() {
        let model = makeModel(recording: .fn)
        model.apply(recordingBinding: .mic)
        XCTAssertEqual(model.recordingBinding, .mic)
    }

    func testApplyModeSwitchBinding() {
        let model = makeModel(modeSwitch: .key23)
        let newBinding = KeybindingListener.KeyBinding(
            keycode: 99, label: "F3"
        )
        model.apply(modeSwitchBinding: newBinding)
        XCTAssertEqual(
            model.modeSwitchBinding, newBinding
        )
    }

    func testApplyModelSnapshot() {
        let model = makeModel()
        let newSnapshot = ModelMenuSnapshot(
            selectedModelID: Registry.all[1].id,
            activeModelID: Registry.all[1].id
        )
        model.apply(modelSnapshot: newSnapshot)
        XCTAssertEqual(
            model.modelSnapshot.selectedModelID,
            Registry.all[1].id
        )
    }

    // MARK: - requestCapture

    func testRequestCaptureCallsCallback() {
        let model = makeModel()
        var captured: [BindingCapture.Target] = []
        model.onRequestCapture = {
            captured.append($0)
        }

        model.requestCapture(.hotkey)
        model.requestCapture(.modeSwitch)

        XCTAssertEqual(captured.count, 2)
    }
}
