import Foundation
import XCTest
@testable import otis

private enum ControllerTestError: Error {
    case transcription
}

private final class ControllerRecordingSession: RecordingSession {
    var isRunning = true
    var samples: [Float] = []
    var beginCount = 0
    var isCurrent = true
    var isBluetooth = false
    var hasDeliveredAudio = true
    var isStale = false
    var firstBufferDeadline = Fixed.micFirstBufferTimeout
    var startFailure: Error?

    func start() throws {
        if let startFailure { throw startFailure }
        isRunning = true
    }

    func pause() {
        isRunning = false
    }

    func beginCapture() {
        beginCount += 1
    }

    func finishCapture() -> [Float] {
        let captured = samples
        samples = []
        return captured
    }

    func discardCapture() {
        samples = []
    }

    func detectionAudio() -> DetectionAudio {
        DetectionAudio(startSample: 0, samples: samples)
    }

    func drainCapture(through sample: Int?) -> [Float] {
        finishCapture()
    }

    func shutdown() {
        isRunning = false
    }
}

@MainActor
private final class ControllerCapture {
    var failure: Recorder.CaptureError?
    var requestedUIDs: [String?] = []
    var sessions: [ControllerRecordingSession] = []
    var recorder: Recorder?
    private var recordingLoss: (@MainActor ([Float]) -> Void)?

    var session: ControllerRecordingSession? { sessions.last }

    func makeRecorder(
        onLoss: @escaping @MainActor ([Float]) -> Void
    ) -> Recorder {
        recordingLoss = onLoss
        let recorder = Recorder(
            onRecordingLoss: onLoss,
            sessionFactory: { [self] uid, _, _ in
                try MainActor.assumeIsolated {
                    requestedUIDs.append(uid)
                    if let failure { throw failure }
                    let session = ControllerRecordingSession()
                    sessions.append(session)
                    return session
                }
            },
            buildExecutor: { $0() },
            buildSync: { try $0() }
        )
        self.recorder = recorder
        return recorder
    }

    func loseRecording() {
        let samples = recorder?.stop() ?? []
        recorder?.setPreferredDevice(uid: nil)
        recordingLoss?(samples)
    }
}

private actor ControllerTranscripts {
    private var results: [Int: Result<String, Error>] = [:]
    private var waiters: [Int: CheckedContinuation<String, Error>] = [:]
    private var completions: [Int: XCTestExpectation] = [:]
    private(set) var calls: [[Float]] = []
    private var closed = false

    func observe(
        _ id: Int,
        completed: XCTestExpectation
    ) {
        completions[id] = completed
    }

    func transcribe(_ samples: [Float]) async throws -> String {
        calls.append(samples)
        let id = Int(samples[0])
        defer { completions[id]?.fulfill() }
        if closed { throw CancellationError() }
        if let result = results[id] { return try result.get() }
        return try await withCheckedThrowingContinuation { continuation in
            waiters[id] = continuation
        }
    }

    func answer(_ id: Int, _ result: Result<String, Error>) {
        results[id] = result
        waiters.removeValue(forKey: id)?.resume(with: result)
    }

    func close() {
        closed = true
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(throwing: CancellationError())
        }
    }
}

private actor ControllerSilenceGate {
    private var closed = false
    private var waiters: [CheckedContinuation<Void, Error>] = []

    func wait() async throws {
        if closed { throw CancellationError() }
        try await withCheckedThrowingContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func close() {
        closed = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(throwing: CancellationError())
        }
    }
}

@MainActor
private final class ControllerHarness {
    enum Event: Equatable {
        case insert(String)
        case returnKey
        case escapeKey
        case beep
        case notice(SystemNotice)
    }

    let capture = ControllerCapture()
    let transcripts = ControllerTranscripts()
    let silence = ControllerSilenceGate()
    let lifecycle: ModelLifecycle
    let defaults: UserDefaults
    let suite: String
    var now = Date(timeIntervalSince1970: 1_000)
    var events: [Event] = []
    var eventObserved: ((Event) -> Void)?
    var injectionResult = TextInjector.InjectionResult.injected
    var permissionPages: [OnboardingModel.Page] = []
    var controller: DictationController!
    var microphones: MicrophoneSelection!
    var history: TranscriptHistory!
    var switchToSystemDefault: (@MainActor () -> Void)?
    var inputStatus: MicInputStatus?

    init(lifecycle: ModelLifecycle) {
        self.lifecycle = lifecycle
        suite = "DictationControllerTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }

    func record(_ event: Event) {
        events.append(event)
        eventObserved?(event)
    }

    func press(samples: [Float]) {
        controller.handleHotkeyEvent(.pressed)
        capture.session?.samples = samples
    }

    func release(after interval: TimeInterval) {
        now.addTimeInterval(interval)
        controller.handleHotkeyEvent(.released)
    }

    func hold(samples: [Float]) {
        press(samples: samples)
        release(after: Fixed.tapThreshold + 1)
    }

    func drain() async {
        controller.stop()
        await controller.waitForPendingInjections()
    }

    func close() async {
        controller.stop()
        await silence.close()
        await transcripts.close()
        await controller.waitForPendingInjections()
        capture.recorder?.setPreferredDevice(uid: nil)
        try? await lifecycle.prepareInitialActivation()
        defaults.removePersistentDomain(forName: suite)
        controller = nil
        capture.recorder = nil
    }
}

@MainActor
final class DictationControllerTests: XCTestCase {
    private func makeHarness(
        activeModel: Bool = true,
        mode: DictationMode = .command,
        modelID: String = "whisper-base.en",
        micUID: String? = nil,
        micName: String? = nil
    ) async throws -> ControllerHarness {
        let model = try XCTUnwrap(Registry.find(modelID))
        let lifecycle = ModelLifecycle(
            launchModel: model,
            launchTranscriber: MLXTranscriber(model: model),
            readyModelIDs: [],
            downloadRegistry: ModelDownloadRegistry(download: { _, _ in }),
            warmUp: { _ in },
            persistActivation: { _ in }
        )
        if activeModel {
            try await lifecycle.prepareInitialActivation()
        }
        let harness = ControllerHarness(lifecycle: lifecycle)
        var dependencies = DictationController.Dependencies()
        dependencies.defaults = harness.defaults
        dependencies.now = { harness.now }
        dependencies.makeCapture = { harness.capture.makeRecorder(onLoss: $0) }
        let transcripts = harness.transcripts
        dependencies.transcribe = { _, samples in
            try await transcripts.transcribe(samples)
        }
        dependencies.inject = { text in
            harness.record(.insert(text))
            return harness.injectionResult
        }
        dependencies.pressReturn = { harness.record(.returnKey) }
        dependencies.pressEscape = { harness.record(.escapeKey) }
        dependencies.beep = { harness.record(.beep) }
        dependencies.notify = { harness.record(.notice($0)) }
        dependencies.observeSwitchToSystemDefault = {
            harness.switchToSystemDefault = $0
        }
        let silence = harness.silence
        dependencies.waitForSilenceCheck = { try await silence.wait() }
        dependencies.inputStatus = { _ in harness.inputStatus }
        harness.microphones = MicrophoneSelection(
            uid: micUID,
            name: micName,
            loadDevices: { [] },
            observeDeviceChanges: false
        )
        let historyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        harness.history = TranscriptHistory(
            fileURL: historyDir.appendingPathComponent("history.json"),
            defaults: harness.defaults
        )
        addTeardownBlock {
            try? FileManager.default.removeItem(at: historyDir)
        }
        harness.controller = try DictationController(
            modelLifecycle: lifecycle,
            menuBar: nil,
            source: .fn,
            modeSwitch: .shift,
            mode: mode,
            microphones: harness.microphones,
            history: harness.history,
            onPermissionLost: { harness.permissionPages.append($0) },
            makeOverlay: { nil },
            dependencies: dependencies
        )
        addTeardownBlock { @MainActor in
            await harness.close()
        }
        return harness
    }

    private func storedMode(_ harness: ControllerHarness) -> String? {
        harness.defaults.string(forKey: "dictationMode")
    }

    func testLaunchWithCleanModelSwitchesVerbatimToDictation()
        async throws {
        let harness = try await makeHarness(
            mode: .verbatim,
            modelID: "bark-3.0-clean-4bit"
        )

        XCTAssertEqual(storedMode(harness), "dictation")
    }

    func testModeCycleSkipsVerbatimWithCleanModel() async throws {
        let harness = try await makeHarness(
            mode: .dictation,
            modelID: "bark-3.0-clean-4bit"
        )

        harness.controller.handleHotkeyEvent(.modeSwitch)
        XCTAssertEqual(storedMode(harness), "command")
        harness.controller.handleHotkeyEvent(.modeSwitch)
        XCTAssertEqual(storedMode(harness), "dictation")
    }

    func testSupportedModelKeepsVerbatimInCycle() async throws {
        let harness = try await makeHarness(mode: .verbatim)

        XCTAssertNil(storedMode(harness))
        var seen: [String?] = []
        for _ in 0..<3 {
            harness.controller.handleHotkeyEvent(.modeSwitch)
            seen.append(storedMode(harness))
        }
        XCTAssertEqual(seen, ["dictation", "command", "verbatim"])
    }

    func testRuntimeActivationOfCleanModelLeavesVerbatim() async throws {
        let harness = try await makeHarness(mode: .verbatim)
        let clean = try XCTUnwrap(Registry.find("bark-3.0-clean-4bit"))

        harness.lifecycle.enableRuntimeActivation()
        harness.lifecycle.select(clean)
        for _ in 0..<200 where storedMode(harness) == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(storedMode(harness), "dictation")
    }

    func testFinalizationWithoutActiveModelDoesNotTranscribe() async throws {
        let harness = try await makeHarness(activeModel: false)

        harness.hold(samples: [1, 0.5])
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        let calls = await harness.transcripts.calls
        XCTAssertEqual(calls, [])
        XCTAssertEqual(harness.events, [])
    }

    func testHoldProcessesTextBeforeSendingAndReturnsIdle() async throws {
        let harness = try await makeHarness()
        await harness.transcripts.answer(1, .success("Hello world send"))

        harness.press(samples: [1, 0.5])
        XCTAssertEqual(harness.controller.state, .recording)
        harness.release(after: Fixed.tapThreshold + 1)
        XCTAssertEqual(harness.controller.state, .transcribing)
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        XCTAssertEqual(harness.events, [.insert("hello world"), .returnKey])
        let calls = await harness.transcripts.calls
        XCTAssertEqual(calls, [[1, 0.5]])
    }

    func testEmptyHoldReturnsIdleWithoutTranscription() async throws {
        let harness = try await makeHarness()

        harness.hold(samples: [])
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        let calls = await harness.transcripts.calls
        XCTAssertEqual(calls, [])
        XCTAssertEqual(harness.events, [])
    }

    func testTapKeepsCaptureUntilSecondRelease() async throws {
        let harness = try await makeHarness()
        await harness.transcripts.answer(1, .success("Toggle text"))

        harness.press(samples: [1, 0.5])
        harness.release(after: 0)
        XCTAssertEqual(harness.controller.state, .recording)
        let callsBeforeStop = await harness.transcripts.calls
        XCTAssertEqual(callsBeforeStop, [])
        harness.controller.handleHotkeyEvent(.pressed)
        XCTAssertEqual(harness.capture.session?.beginCount, 1)
        harness.release(after: 0)
        XCTAssertEqual(harness.controller.state, .transcribing)
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        let calls = await harness.transcripts.calls
        XCTAssertEqual(calls, [[1, 0.5]])
        XCTAssertEqual(harness.events, [.insert("toggle text")])
    }

    func testMicChangeFinalizesHoldAndIgnoresTrailingRelease() async throws {
        let harness = try await makeHarness()
        await harness.transcripts.answer(1, .success("First capture"))
        await harness.transcripts.answer(2, .success("Second capture"))

        harness.press(samples: [1, 0.25])
        harness.controller.handle(.micChanged(
            uid: "external", name: "External"
        ))
        XCTAssertEqual(harness.controller.state, .transcribing)
        harness.release(after: 0)
        XCTAssertEqual(harness.controller.state, .transcribing)
        harness.hold(samples: [2, 0.5])
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        XCTAssertEqual(
            harness.events,
            [.insert("first capture"), .insert("second capture")]
        )
        let calls = await harness.transcripts.calls
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(calls.contains([1, 0.25]))
        XCTAssertTrue(calls.contains([2, 0.5]))
        XCTAssertEqual(harness.capture.requestedUIDs, [nil, "external"])
        XCTAssertEqual(
            harness.defaults.string(forKey: "micDeviceUID"), "external"
        )
    }

    func testRecordingLossPreservesAudioAndIgnoresRelease() async throws {
        let harness = try await makeHarness()
        await harness.transcripts.answer(1, .success("Recovered speech"))

        harness.press(samples: [1, 0.75])
        harness.capture.loseRecording()
        XCTAssertEqual(harness.controller.state, .transcribing)
        harness.release(after: 0)
        XCTAssertEqual(harness.controller.state, .transcribing)
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        let calls = await harness.transcripts.calls
        XCTAssertEqual(calls, [[1, 0.75]])
        XCTAssertEqual(harness.events, [.insert("recovered speech")])
    }

    func testPermissionDeniedIgnoresReleaseAndReportsLossOnce() async throws {
        let harness = try await makeHarness()
        harness.capture.failure = .microphonePermissionDenied
        harness.capture.session?.startFailure =
            Recorder.CaptureError.microphonePermissionDenied

        harness.controller.handleHotkeyEvent(.pressed)
        harness.release(after: 0)
        harness.controller.handleHotkeyEvent(.pressed)
        harness.release(after: 0)
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .permissionLost(.microphone))
        XCTAssertEqual(harness.permissionPages, [.microphone])
        let calls = await harness.transcripts.calls
        XCTAssertEqual(calls, [])
        XCTAssertEqual(harness.events, [])
    }

    func testCaptureFailureDoesNotLatchToggleAndCanRetry() async throws {
        let harness = try await makeHarness()
        harness.capture.failure = .converterCreationFailed
        harness.capture.session?.startFailure =
            Recorder.CaptureError.converterCreationFailed

        harness.controller.handleHotkeyEvent(.pressed)
        harness.release(after: 0)
        XCTAssertEqual(harness.controller.state, .idle)
        harness.capture.failure = nil
        await harness.transcripts.answer(1, .success("Retry succeeded"))
        harness.hold(samples: [1])
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        XCTAssertEqual(harness.permissionPages, [])
        XCTAssertEqual(harness.events, [.insert("retry succeeded")])
    }

    func testModeSwitchKeepsQueueOrderAndOriginalSegmentMode() async throws {
        let harness = try await makeHarness()
        let secondCompleted = expectation(description: "second decoded first")
        await harness.transcripts.observe(2, completed: secondCompleted)

        harness.press(samples: [1, 0.25])
        harness.controller.handleHotkeyEvent(.modeSwitch)
        XCTAssertEqual(harness.controller.state, .recording)
        harness.capture.session?.samples = [2, 0.5]
        harness.release(after: Fixed.tapThreshold + 1)
        await harness.transcripts.answer(2, .success("SECOND send"))
        await fulfillment(of: [secondCompleted], timeout: 1)
        XCTAssertEqual(harness.events, [])
        XCTAssertEqual(harness.controller.state, .transcribing)

        await harness.transcripts.answer(1, .success("First send"))
        await harness.drain()

        XCTAssertEqual(
            harness.events,
            [.insert("first"), .returnKey, .insert("SECOND send")]
        )
        XCTAssertEqual(harness.controller.state, .idle)
    }

    func testLateSuccessCannotResetNewerRecording() async throws {
        let harness = try await makeHarness()
        let inserted = expectation(description: "earlier text inserted")
        harness.eventObserved = { event in
            if event == .insert("earlier text") { inserted.fulfill() }
        }

        harness.hold(samples: [1])
        harness.press(samples: [2])
        await harness.transcripts.answer(1, .success("Earlier text"))
        await fulfillment(of: [inserted], timeout: 1)

        XCTAssertEqual(harness.controller.state, .recording)
        XCTAssertEqual(harness.events, [.insert("earlier text")])
        XCTAssertEqual(harness.capture.session?.samples, [2])
    }

    func testTranscriptionFailureReturnsIdleWithoutInjection() async throws {
        let harness = try await makeHarness()
        await harness.transcripts.answer(1, .failure(
            ControllerTestError.transcription
        ))
        harness.hold(samples: [1])
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        XCTAssertEqual(harness.events, [])
    }

    func testBlockedInsertionNeverSendsReturn() async throws {
        let harness = try await makeHarness()
        harness.injectionResult = .blocked
        await harness.transcripts.answer(1, .success("Hello send"))

        harness.hold(samples: [1])
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        XCTAssertEqual(
            harness.events,
            [.insert("hello"), .beep, .notice(.injectionBlocked)]
        )
        let entry = try XCTUnwrap(harness.history.last)
        XCTAssertEqual(harness.history.entries.count, 1)
        XCTAssertEqual(entry.raw, "Hello send")
        XCTAssertEqual(entry.mode, .command)
        XCTAssertEqual(entry.outcome, .inject(body: "hello", send: true))
    }

    func testVerbatimTranscriptRecordedWithoutOutcome() async throws {
        let harness = try await makeHarness(mode: .verbatim)
        await harness.transcripts.answer(1, .success("Hello send"))

        harness.hold(samples: [1])
        await harness.drain()

        let entry = try XCTUnwrap(harness.history.last)
        XCTAssertEqual(entry.raw, "Hello send")
        XCTAssertEqual(entry.mode, .verbatim)
        XCTAssertNil(entry.outcome)
        XCTAssertEqual(entry.copyText, "Hello send")
    }

    func testPressWithDisconnectedMicNotifiesWithoutRecording()
        async throws {
        let harness = try await makeHarness(
            micUID: "buds",
            micName: "AirPods"
        )
        // The mic was prepared while connected, then disappeared.
        harness.capture.session?.isCurrent = false
        harness.capture.failure = .preferredDeviceUnavailable
        let prepared = harness.capture.sessions.count

        harness.press(samples: [1])

        XCTAssertEqual(harness.capture.sessions.count, prepared)
        XCTAssertNotEqual(harness.controller.state, .recording)
        XCTAssertEqual(
            harness.events,
            [.notice(.microphoneDisconnected(name: "AirPods"))]
        )
    }

    func testPressWithLidClosedBuiltInMicNotifiesWithoutRecording()
        async throws {
        let harness = try await makeHarness()
        harness.inputStatus = MicInputStatus(
            name: "MacBook Pro Microphone",
            isInternalMic: true,
            lidClosed: true
        )
        let prepared = harness.capture.sessions.count

        harness.press(samples: [1])
        harness.release(after: Fixed.tapThreshold + 1)

        XCTAssertEqual(harness.capture.sessions.count, prepared)
        XCTAssertEqual(harness.capture.session?.beginCount ?? 0, 0)
        XCTAssertEqual(harness.controller.state, .idle)
        XCTAssertEqual(harness.events, [.notice(.microphoneLidClosed(
            name: "MacBook Pro Microphone"
        ))])
    }

    func testLidClosedWithExternalMicStillRecords() async throws {
        let harness = try await makeHarness()
        harness.inputStatus = MicInputStatus(
            name: "External Microphone",
            isInternalMic: false,
            lidClosed: true
        )

        harness.press(samples: [1])

        XCTAssertEqual(harness.controller.state, .recording)
        XCTAssertTrue(harness.events.isEmpty)
    }

    func testDeadInputEndsRecordingWithSilenceNotice() async throws {
        let harness = try await makeHarness()
        harness.inputStatus = MicInputStatus(
            name: "USB Mic",
            isInternalMic: false,
            lidClosed: false
        )

        harness.press(samples: [1])
        harness.capture.recorder?.onDeadInput?()
        harness.release(after: Fixed.tapThreshold + 1)
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        XCTAssertEqual(
            harness.events,
            [.notice(.microphoneSilent(name: "USB Mic"))]
        )
        let calls = await harness.transcripts.calls
        XCTAssertTrue(calls.isEmpty)
    }

    func testDeadInputWithLidClosedUsesLidNotice() async throws {
        let harness = try await makeHarness()
        harness.press(samples: [1])
        harness.inputStatus = MicInputStatus(
            name: "MacBook Pro Microphone",
            isInternalMic: true,
            lidClosed: true
        )
        harness.capture.recorder?.onDeadInput?()

        XCTAssertEqual(harness.events, [.notice(.microphoneLidClosed(
            name: "MacBook Pro Microphone"
        ))])
    }

    func testSwitchToSystemDefaultActionUnpinsMicrophone() async throws {
        let harness = try await makeHarness(
            micUID: "buds",
            micName: "AirPods"
        )
        harness.defaults.set("buds", forKey: "micDeviceUID")

        let action = try XCTUnwrap(harness.switchToSystemDefault)
        action()

        XCTAssertNil(harness.capture.requestedUIDs.last ?? nil)
        XCTAssertNil(harness.defaults.string(forKey: "micDeviceUID"))
        XCTAssertNil(harness.microphones.snapshot.selectedUID)
    }

    func testStopCommandEscapesWithoutInserting() async throws {
        let harness = try await makeHarness()
        await harness.transcripts.answer(1, .success("Stop."))

        harness.hold(samples: [1])
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        XCTAssertEqual(harness.events, [.escapeKey])
    }

    func testEmptyTranscriptDoesNotInjectOrPressKeys() async throws {
        let harness = try await makeHarness()
        await harness.transcripts.answer(1, .success(" \n "))

        harness.hold(samples: [1])
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        XCTAssertEqual(harness.events, [])
    }

    func testToggleIgnoresStopAndEmptySegmentsButSendsText() async throws {
        let harness = try await makeHarness()
        let sent = expectation(description: "third segment sent")
        harness.eventObserved = { event in
            if event == .returnKey { sent.fulfill() }
        }
        await harness.transcripts.answer(1, .success("Stop."))
        await harness.transcripts.answer(2, .success(" \n "))
        await harness.transcripts.answer(3, .success("Continuing send"))

        harness.press(samples: [1])
        harness.release(after: 0)
        harness.controller.handleHotkeyEvent(.modeSwitch)
        harness.controller.handle(.modeChanged(.command))
        harness.capture.session?.samples = [2]
        harness.controller.handleHotkeyEvent(.modeSwitch)
        harness.controller.handle(.modeChanged(.command))
        harness.capture.session?.samples = [3]
        harness.controller.handleHotkeyEvent(.modeSwitch)
        await fulfillment(of: [sent], timeout: 1)

        XCTAssertEqual(harness.controller.state, .recording)
        XCTAssertEqual(
            harness.events, [.insert("continuing"), .returnKey]
        )
    }

    func testFailedToggleInsertionNeverSendsAndCanFinish() async throws {
        let harness = try await makeHarness(mode: .dictation)
        let failure = expectation(description: "insertion failure reported")
        harness.eventObserved = { event in
            if event == .beep { failure.fulfill() }
        }
        harness.injectionResult = .failed
        await harness.transcripts.answer(1, .success("First send"))
        harness.press(samples: [1])
        harness.release(after: 0)
        harness.controller.handleHotkeyEvent(.modeSwitch)
        await fulfillment(of: [failure], timeout: 1)

        XCTAssertEqual(harness.controller.state, .recording)
        XCTAssertEqual(
            harness.events,
            [.insert("First"), .beep, .notice(.injectionFailed)]
        )
        harness.injectionResult = .injected
        await harness.transcripts.answer(2, .success("Next send"))
        harness.capture.session?.samples = [2]
        harness.controller.handleHotkeyEvent(.pressed)
        harness.release(after: 0)
        await harness.drain()

        XCTAssertEqual(harness.controller.state, .idle)
        XCTAssertEqual(
            harness.events,
            [.insert("First"), .beep, .notice(.injectionFailed),
             .insert("next"), .returnKey]
        )
    }

    func testFailedOldJobDoesNotBlockQueueOrResetRecording() async throws {
        let harness = try await makeHarness()
        let inserted = expectation(description: "next segment inserted")
        harness.eventObserved = { event in
            if event == .insert("still recording") { inserted.fulfill() }
        }
        harness.hold(samples: [1])
        harness.press(samples: [2])
        harness.controller.handleHotkeyEvent(.modeSwitch)
        await harness.transcripts.answer(2, .success("Still recording"))
        await harness.transcripts.answer(1, .failure(
            ControllerTestError.transcription
        ))
        await fulfillment(of: [inserted], timeout: 1)

        XCTAssertEqual(harness.controller.state, .recording)
        XCTAssertEqual(harness.events, [.insert("still recording")])
    }
}
