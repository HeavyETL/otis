import AVFoundation
import XCTest
@testable import otis

private final class FakeRecordingSession: RecordingSession {
    nonisolated var isRunning = true
    var samples: [Float] = []
    var samplesOnBegin: [Float] = []
    private var baseSample = 0
    private var detectionSample = 0
    private var isCapturing = false
    var beginCount = 0
    var finishCount = 0
    var discardCount = 0
    var shutdownCount = 0
    var drainCount = 0
    var levelHandler: ((Float) -> Void)?
    var configurationChanged: (() -> Void)?
    nonisolated var isCurrent = true
    nonisolated var isBluetooth = false
    nonisolated var hasDeliveredAudio = true
    nonisolated var isStale = false
    nonisolated var firstBufferDeadline = Fixed.micFirstBufferTimeout
    nonisolated var zeroInputSeconds: Double?
    nonisolated var deadSignalWindow = Fixed.micDeadSignalWindow
    var startCount = 0
    var pauseCount = 0
    var startFailure: Error?

    nonisolated func start() throws {
        startCount += 1
        if let startFailure { throw startFailure }
    }

    nonisolated func pause() {
        pauseCount += 1
        isRunning = false
    }

    nonisolated func beginCapture() {
        beginCount += 1
        samples = samplesOnBegin
        samplesOnBegin = []
        baseSample = 0
        detectionSample = 0
        isCapturing = true
    }

    nonisolated func finishCapture() -> [Float] {
        finishCount += 1
        guard isCapturing else { return [] }
        isCapturing = false
        let captured = samples
        baseSample += samples.count
        detectionSample = baseSample
        samples.removeAll(keepingCapacity: true)
        return captured
    }

    nonisolated func discardCapture() {
        discardCount += 1
        isCapturing = false
        baseSample += samples.count
        detectionSample = baseSample
        samples.removeAll(keepingCapacity: true)
    }

    nonisolated func detectionAudio() -> DetectionAudio {
        let startSample = detectionSample
        guard isCapturing else {
            return DetectionAudio(startSample: startSample, samples: [])
        }
        let detected = Array(samples[(startSample - baseSample)...])
        detectionSample = baseSample + samples.count
        return DetectionAudio(startSample: startSample, samples: detected)
    }

    nonisolated func drainCapture(through sample: Int?) -> [Float] {
        drainCount += 1
        guard isCapturing else { return [] }
        let count: Int
        if let sample {
            guard sample > baseSample else { return [] }
            count = min(sample, baseSample + samples.count) - baseSample
        } else {
            count = samples.count
        }
        guard count > 0 else { return [] }
        let drained: [Float]
        if count == samples.count {
            drained = samples
            samples.removeAll(keepingCapacity: true)
        } else {
            drained = Array(samples.prefix(count))
            samples.removeFirst(count)
        }
        baseSample += count
        detectionSample = max(detectionSample, baseSample)
        return drained
    }

    nonisolated func shutdown() {
        shutdownCount += 1
    }
}

/// Not main-actor isolated: the recorder calls the factory from its build
/// executor, which tests run on the main thread.
private final class FakeRecordingSessionFactory {
    var nextSamples: [Float] = []
    var nextIsRunning = true
    var nextHasDeliveredAudio = true
    var requestedUIDs: [String?] = []
    var sessions: [FakeRecordingSession] = []
    var failure: Recorder.CaptureError?
    /// Thrown one per build, before `failure`.
    var failures: [Recorder.CaptureError] = []
    var nextIsStale = false
    var onMake: (() -> Void)?

    func makeFactory() -> RecordingSessionFactory {
        { [weak self] uid, levelHandler, configurationChanged in
            guard let self else {
                throw Recorder.CaptureError.converterCreationFailed
            }
            self.requestedUIDs.append(uid)
            self.onMake?()
            if !self.failures.isEmpty {
                throw self.failures.removeFirst()
            }
            if let failure = self.failure {
                throw failure
            }
            let session = FakeRecordingSession()
            session.samplesOnBegin = self.nextSamples
            session.isRunning = self.nextIsRunning
            session.hasDeliveredAudio = self.nextHasDeliveredAudio
            session.isStale = self.nextIsStale
            session.levelHandler = levelHandler
            session.configurationChanged = configurationChanged
            self.sessions.append(session)
            return session
        }
    }
}

private enum TestFailure: Error {
    case startup
}

private final class WeakReference<Object: AnyObject> {
    weak var value: Object?

    init(_ value: Object) {
        self.value = value
    }
}

final class RecorderTests: XCTestCase {
    @MainActor
    private func makeCapture(
        factory: FakeRecordingSessionFactory,
        onLevel: ((Float) -> Void)? = nil,
        onRecordingLoss: (@MainActor ([Float]) -> Void)? = nil,
        buildExecutor: @escaping RecordingBuildExecutor = { $0() },
        buildSync: @escaping RecordingBuildSync = { try $0() },
        scheduleCheck: @escaping RecordingCheckScheduler = { _, _ in },
        deviceWatcher: RecordingDeviceWatcher = RecordingDeviceWatcher(
            install: { _ in nil },
            isAvailable: { _ in false }
        )
    ) -> Recorder {
        Recorder(
            onLevel: onLevel,
            onRecordingLoss: onRecordingLoss,
            sessionFactory: factory.makeFactory(),
            buildExecutor: buildExecutor,
            buildSync: buildSync,
            scheduleCheck: scheduleCheck,
            deviceWatcher: deviceWatcher
        )
    }

    @MainActor
    private final class FakeDeviceWatcher {
        var handlers: [@Sendable () -> Void] = []
        var removeCount = 0
        var available = false

        var watcher: RecordingDeviceWatcher {
            RecordingDeviceWatcher(
                install: { [self] handler in
                    handlers.append(handler)
                    return { [self] in
                        MainActor.assumeIsolated { removeCount += 1 }
                    }
                },
                isAvailable: { [self] _ in available }
            )
        }

        var activeCount: Int { handlers.count - removeCount }
    }

    @MainActor
    func testUnavailablePreferredDeviceInstallsOneWatcher() {
        let factory = FakeRecordingSessionFactory()
        factory.failure = .preferredDeviceUnavailable
        let devices = FakeDeviceWatcher()
        let capture = makeCapture(
            factory: factory,
            deviceWatcher: devices.watcher
        )
        capture.setPreferredDevice(uid: "buds")
        capture.prepare()
        XCTAssertEqual(devices.handlers.count, 1)
        XCTAssertEqual(devices.activeCount, 1)

        devices.handlers[0]()
        XCTAssertEqual(factory.requestedUIDs.count, 2)
        XCTAssertEqual(devices.handlers.count, 1)
    }

    @MainActor
    func testWatcherRebuildsWhenDeviceReturnsAndRemovesOnAdoption() throws {
        let factory = FakeRecordingSessionFactory()
        factory.failure = .preferredDeviceUnavailable
        let devices = FakeDeviceWatcher()
        let capture = makeCapture(
            factory: factory,
            deviceWatcher: devices.watcher
        )
        capture.setPreferredDevice(uid: "buds")
        XCTAssertEqual(devices.activeCount, 1)

        factory.failure = nil
        devices.available = true
        devices.handlers[0]()

        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.requestedUIDs.last, "buds")
        XCTAssertEqual(devices.activeCount, 0)
        try capture.start()
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.sessions[0].startCount, 1)
    }

    @MainActor
    func testSetPreferredDeviceRemovesOldWatcher() {
        let factory = FakeRecordingSessionFactory()
        factory.failure = .preferredDeviceUnavailable
        let devices = FakeDeviceWatcher()
        let capture = makeCapture(
            factory: factory,
            deviceWatcher: devices.watcher
        )
        capture.setPreferredDevice(uid: "buds")
        XCTAssertEqual(devices.activeCount, 1)

        factory.failure = nil
        capture.setPreferredDevice(uid: nil)
        XCTAssertEqual(devices.removeCount, 1)
        XCTAssertEqual(devices.activeCount, 0)
        XCTAssertEqual(factory.sessions.count, 1)
    }

    @MainActor
    func testOtherPrepareFailuresDoNotInstallWatcher() {
        let factory = FakeRecordingSessionFactory()
        factory.failure = .converterCreationFailed
        let devices = FakeDeviceWatcher()
        let capture = makeCapture(
            factory: factory,
            deviceWatcher: devices.watcher
        )
        capture.setPreferredDevice(uid: "buds")
        XCTAssertTrue(devices.handlers.isEmpty)
    }

    @MainActor
    func testPressWithMissingPinnedMicFailsWithoutBuilding() {
        let factory = FakeRecordingSessionFactory()
        let devices = FakeDeviceWatcher()
        devices.available = true
        let capture = makeCapture(
            factory: factory,
            deviceWatcher: devices.watcher
        )
        capture.setPreferredDevice(uid: "buds")
        factory.sessions[0].isCurrent = false
        devices.available = false
        let builds = factory.requestedUIDs.count

        XCTAssertThrowsError(try capture.start()) { error in
            guard case Recorder.CaptureError.preferredDeviceUnavailable
                = error
            else { return XCTFail("unexpected \(error)") }
        }
        XCTAssertEqual(factory.requestedUIDs.count, builds)
        XCTAssertEqual(devices.activeCount, 1)
    }

    @MainActor
    func testPinnedMicAppearingAfterListChangeIsPreparedOnRecheck() throws {
        let factory = FakeRecordingSessionFactory()
        factory.failure = .preferredDeviceUnavailable
        let checks = CheckQueue()
        let devices = FakeDeviceWatcher()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler,
            deviceWatcher: devices.watcher
        )
        capture.setPreferredDevice(uid: "buds")
        factory.failure = nil

        // Listed without an input stream yet: the list change misses it.
        devices.handlers[0]()
        XCTAssertTrue(factory.sessions.isEmpty)
        XCTAssertEqual(checks.pending.count, 1)
        checks.runAll()
        XCTAssertTrue(factory.sessions.isEmpty)

        // The input stream appears; no further list change is posted.
        devices.available = true
        checks.runAll()
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.requestedUIDs.last, "buds")
        XCTAssertEqual(devices.activeCount, 0)
        XCTAssertTrue(checks.pending.isEmpty)
        try capture.start()
        XCTAssertEqual(factory.sessions[0].startCount, 1)
    }

    @MainActor
    func testPinnedMicRechecksStopAtLimitAndOnNewListChange() {
        let factory = FakeRecordingSessionFactory()
        factory.failure = .preferredDeviceUnavailable
        let checks = CheckQueue()
        let devices = FakeDeviceWatcher()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler,
            deviceWatcher: devices.watcher
        )
        capture.setPreferredDevice(uid: "buds")

        devices.handlers[0]()
        devices.handlers[0]()
        // The first chain's pending check is superseded.
        checks.runAll()
        XCTAssertEqual(checks.pending.count, 1)
        for _ in 1..<Fixed.micDeviceRecheckLimit {
            checks.runAll()
        }
        XCTAssertTrue(checks.pending.isEmpty)
        XCTAssertEqual(factory.requestedUIDs.count, 1)
    }

    @MainActor
    private final class CheckQueue {
        var pending: [(TimeInterval, @MainActor () -> Void)] = []

        var scheduler: RecordingCheckScheduler {
            { [self] delay, check in pending.append((delay, check)) }
        }

        func runAll() {
            let due = pending
            pending = []
            for (_, check) in due { check() }
        }
    }

    @MainActor
    func testSilentPreparedStartRebuildsOnceAndKeepsRecording() throws {
        let factory = FakeRecordingSessionFactory()
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        capture.prepare()
        let prepared = factory.sessions[0]
        prepared.hasDeliveredAudio = false
        factory.nextSamples = [0.5, 0.25]

        try capture.start()
        XCTAssertEqual(checks.pending.count, 1)
        XCTAssertEqual(checks.pending[0].0, Fixed.micFirstBufferTimeout)
        checks.runAll()

        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertEqual(prepared.shutdownCount, 1)
        let rebuilt = factory.sessions[1]
        XCTAssertEqual(rebuilt.startCount, 1)
        XCTAssertEqual(rebuilt.beginCount, 1)
        XCTAssertEqual(capture.stop(), [0.5, 0.25])
    }

    @MainActor
    func testDeliveringStartDoesNotRebuild() throws {
        let factory = FakeRecordingSessionFactory()
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        capture.prepare()

        try capture.start()
        checks.runAll()

        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.sessions[0].shutdownCount, 0)
    }

    @MainActor
    func testStopBeforeSilenceCheckCancelsIt() throws {
        let factory = FakeRecordingSessionFactory()
        factory.nextHasDeliveredAudio = false
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        try capture.start()
        _ = capture.stop()
        // The next press must not let the old check fire on its session.
        try capture.start()
        let staleCheck = checks.pending.removeFirst()
        staleCheck.1()

        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertEqual(factory.sessions[1].shutdownCount, 0)
    }

    @MainActor
    func testSecondSilentStartInSamePressDoesNotLoop() throws {
        let factory = FakeRecordingSessionFactory()
        factory.nextHasDeliveredAudio = false
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        try capture.start()
        checks.runAll()
        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertEqual(checks.pending.count, 1)
        checks.runAll()

        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertTrue(checks.pending.isEmpty)
        XCTAssertEqual(factory.sessions[1].shutdownCount, 0)
        XCTAssertEqual(factory.sessions[1].beginCount, 1)
    }

    @MainActor
    func testBluetoothWarmExpiryRebuildsPreparedSession() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        capture.prepare()
        let first = factory.sessions[0]
        first.isBluetooth = true
        try capture.start()
        _ = capture.stop()

        capture.handleWarmExpiration(generation: capture.generation)

        XCTAssertEqual(first.shutdownCount, 1)
        XCTAssertEqual(first.pauseCount, 0)
        XCTAssertEqual(factory.sessions.count, 2)
        try capture.start()
        XCTAssertEqual(factory.sessions[1].startCount, 1)
        XCTAssertEqual(factory.sessions.count, 2)
    }

    @MainActor
    func testWiredWarmExpiryPausesWithoutRebuild() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        capture.prepare()
        try capture.start()
        _ = capture.stop()

        capture.handleWarmExpiration(generation: capture.generation)

        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.sessions[0].pauseCount, 1)
        XCTAssertEqual(factory.sessions[0].shutdownCount, 0)
    }

    func testTapFormatUsesHardwareFormatWhenDeviceAgrees() throws {
        let hardware24 = try XCTUnwrap(AVAudioFormat(
            standardFormatWithSampleRate: 24_000, channels: 1
        ))

        XCTAssertEqual(
            Recorder.tapFormat(hardware: hardware24, deviceRate: 24_000),
            hardware24
        )
        XCTAssertEqual(
            Recorder.tapFormat(hardware: hardware24, deviceRate: nil),
            hardware24
        )
    }

    func testTapFormatRejectsRateTheDeviceNoLongerRuns() throws {
        let stale = try XCTUnwrap(AVAudioFormat(
            standardFormatWithSampleRate: 48_000, channels: 1
        ))

        XCTAssertNil(Recorder.tapFormat(hardware: stale, deviceRate: 24_000))
    }

    private func makeInputBuffer(
        frameCount: Int,
        amplitude: Float = 0.5,
        phase: Int = 0
    ) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: false
        )!
        let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(frameCount)
        )!
        buffer.frameLength = AVAudioFrameCount(frameCount)
        let channel = buffer.floatChannelData![0]
        for index in 0..<frameCount {
            let angle = Float(index + phase) * 2 * .pi / 64
            channel[index] = amplitude * sin(angle)
        }
        return buffer
    }

    private func makeConverter() -> AVAudioConverter {
        let input = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: false
        )!
        let output = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )!
        return AVAudioConverter(from: input, to: output)!
    }

    private func makePipeline(
        onLevel: ((Float) -> Void)? = nil
    ) -> RecordingPipeline {
        RecordingPipeline(
            converter: makeConverter(),
            levelHandler: onLevel
        )
    }

    @MainActor
    func testColdStartAndRepeatedStartUseOneSession() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)

        try capture.start()
        try capture.start()

        XCTAssertEqual(factory.requestedUIDs.count, 1)
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.sessions[0].beginCount, 1)
    }

    @MainActor
    func testTypedColdStartFailureLeavesCaptureReusable() throws {
        let factory = FakeRecordingSessionFactory()
        factory.failure = .engineStartFailed(TestFailure.startup)
        let capture = makeCapture(factory: factory)

        XCTAssertThrowsError(try capture.start()) { error in
            guard let captureError = error as? Recorder.CaptureError
            else {
                return XCTFail("unexpected error: \(error)")
            }
            guard case let .engineStartFailed(underlying) = captureError
            else {
                return XCTFail("unexpected capture error: \(captureError)")
            }
            XCTAssertTrue(underlying is TestFailure)
        }
        XCTAssertTrue(capture.stop().isEmpty)
        XCTAssertTrue(factory.sessions.isEmpty)

        factory.failure = nil
        try capture.start()
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.sessions[0].beginCount, 1)
    }

    @MainActor
    func testRecordingStopReturnsSamplesOnlyOnce() throws {
        let factory = FakeRecordingSessionFactory()
        factory.nextSamples = [0.1, -0.2, 0.3]
        let capture = makeCapture(factory: factory)
        try capture.start()

        XCTAssertEqual(capture.stop(), factory.nextSamples)
        XCTAssertTrue(capture.stop().isEmpty)
        XCTAssertTrue(capture.stop().isEmpty)
        XCTAssertEqual(factory.sessions[0].finishCount, 1)
        XCTAssertEqual(factory.sessions[0].shutdownCount, 0)
    }

    @MainActor
    func testRunningWarmSessionIsReused() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        try capture.start()
        _ = capture.stop()

        try capture.start()

        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.sessions[0].beginCount, 2)
        XCTAssertEqual(factory.sessions[0].shutdownCount, 0)
    }

    @MainActor
    func testSessionThatNeverDeliveredAudioIsNotReusedWarm() throws {
        let factory = FakeRecordingSessionFactory()
        factory.nextHasDeliveredAudio = false
        let capture = makeCapture(factory: factory)
        try capture.start()
        let dead = factory.sessions[0]
        // Released before the first-buffer check could fire.
        _ = capture.stop()

        XCTAssertEqual(dead.shutdownCount, 1)
        XCTAssertEqual(factory.sessions.count, 2)
        factory.sessions[1].hasDeliveredAudio = true
        try capture.start()
        XCTAssertEqual(dead.beginCount, 1)
        XCTAssertEqual(factory.sessions[1].beginCount, 1)
    }

    @MainActor
    func testStoppedWarmSessionIsReplaced() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        try capture.start()
        _ = capture.stop()
        let prior = factory.sessions[0]
        prior.isRunning = false

        try capture.start()

        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertEqual(prior.shutdownCount, 1)
        XCTAssertEqual(factory.sessions[1].beginCount, 1)
    }

    func testPermissionDenialPrecedesPreferredDeviceResolution() {
        XCTAssertThrowsError(
            try RecordingInputSelection(
                preferredDeviceUID: "missing-input",
                authorizationStatus: .denied,
                resolveDeviceID: { _ in
                    XCTFail("Denied capture must not resolve a device")
                    return nil
                }
            )
        ) { error in
            guard let captureError = error as? Recorder.CaptureError,
                  case .microphonePermissionDenied = captureError
            else {
                return XCTFail("unexpected capture error: \(error)")
            }
        }
    }

    func testAuthorizedMissingPreferredDeviceDoesNotUseDefault() {
        XCTAssertThrowsError(
            try RecordingInputSelection(
                preferredDeviceUID: "missing-input",
                authorizationStatus: .authorized,
                resolveDeviceID: { _ in nil }
            )
        ) { error in
            guard let captureError = error as? Recorder.CaptureError,
                  case .preferredDeviceUnavailable = captureError
            else {
                return XCTFail("unexpected capture error: \(error)")
            }
        }
    }

    func testRepluggedPreferredDeviceInvalidatesExistingSelection()
        throws {
        var devices: [String: AudioDeviceID] = ["pinned-input": 41]
        let selection = try RecordingInputSelection(
            preferredDeviceUID: "pinned-input",
            authorizationStatus: .authorized,
            resolveDeviceID: { devices[$0] }
        )
        XCTAssertTrue(selection.isCurrent { devices[$0] })

        devices["pinned-input"] = 52

        XCTAssertFalse(selection.isCurrent { devices[$0] })
        let replacement = try RecordingInputSelection(
            preferredDeviceUID: "pinned-input",
            authorizationStatus: .authorized,
            resolveDeviceID: { devices[$0] }
        )
        XCTAssertTrue(replacement.isCurrent { devices[$0] })

        devices.removeValue(forKey: "pinned-input")

        XCTAssertFalse(replacement.isCurrent { devices[$0] })
    }

    func testExplicitDefaultDoesNotRequirePreferredDeviceResolution()
        throws {
        let selection = try RecordingInputSelection(
            preferredDeviceUID: nil,
            authorizationStatus: .authorized,
            resolveDeviceID: { _ in
                XCTFail("Explicit default must not resolve a pinned device")
                return nil
            }
        )

        XCTAssertTrue(selection.isCurrent { _ in
            XCTFail("Explicit default must not depend on a pinned device")
            return nil
        })
    }

    @MainActor
    func testDeviceChangePreparesStoppedSessionForNextPress() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)

        capture.setPreferredDevice(uid: "idle-mic")

        XCTAssertEqual(factory.requestedUIDs, ["idle-mic"])
        XCTAssertEqual(factory.sessions[0].startCount, 0)
        try capture.start()
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.sessions[0].startCount, 1)
        XCTAssertEqual(factory.sessions[0].beginCount, 1)
    }

    @MainActor
    func testPreparedStartFailureFallsBackToColdBuild() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        capture.prepare()
        let prepared = factory.sessions[0]
        prepared.startFailure = TestFailure.startup

        try capture.start()

        XCTAssertEqual(prepared.shutdownCount, 1)
        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertEqual(factory.sessions[1].beginCount, 1)
    }

    @MainActor
    func testStalePreparedSessionIsReplacedOnPress() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        capture.prepare()
        let prepared = factory.sessions[0]
        prepared.isCurrent = false

        try capture.start()

        XCTAssertEqual(prepared.startCount, 0)
        XCTAssertEqual(prepared.shutdownCount, 1)
        XCTAssertEqual(factory.sessions[1].beginCount, 1)
    }

    @MainActor
    func testPreparedFailureLeavesColdStartAvailable() throws {
        let factory = FakeRecordingSessionFactory()
        factory.failure = .microphonePermissionDenied
        let capture = makeCapture(factory: factory)
        capture.prepare()
        XCTAssertTrue(factory.sessions.isEmpty)

        factory.failure = nil
        try capture.start()

        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.sessions[0].beginCount, 1)
    }

    @MainActor
    func testDeviceChangeWhileRecordingDiscardsAndShutsDown() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        try capture.start()
        let session = factory.sessions[0]

        capture.setPreferredDevice(uid: "replacement")

        XCTAssertEqual(session.discardCount, 1)
        XCTAssertEqual(session.finishCount, 0)
        XCTAssertEqual(session.shutdownCount, 1)
        XCTAssertTrue(capture.stop().isEmpty)
    }

    @MainActor
    func testDeviceChangeWhileWarmShutsDownWithoutRediscard() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        try capture.start()
        _ = capture.stop()
        let session = factory.sessions[0]

        capture.setPreferredDevice(uid: nil)

        XCTAssertEqual(session.finishCount, 1)
        XCTAssertEqual(session.discardCount, 0)
        XCTAssertEqual(session.shutdownCount, 1)
    }
    @MainActor
    func testMatchingConfigurationCallbackNotifiesWithFinalizedSamples()
        throws {
        let factory = FakeRecordingSessionFactory()
        let expectedSamples: [Float] = [0.1, -0.2, 0.3]
        factory.nextSamples = expectedSamples
        var callbackSamples: [Float]?
        var callbackCount = 0
        weak var weakCapture: Recorder?
        let capture = makeCapture(
            factory: factory,
            onRecordingLoss: { samples in
                callbackCount += 1
                callbackSamples = samples
                XCTAssertTrue(weakCapture?.stop().isEmpty ?? false)
            }
        )
        weakCapture = capture
        try capture.start()
        let session = factory.sessions[0]
        session.configurationChanged?()
        XCTAssertEqual(callbackCount, 1)
        XCTAssertEqual(callbackSamples, expectedSamples)
        XCTAssertEqual(session.finishCount, 1)
        XCTAssertEqual(session.discardCount, 0)
        XCTAssertEqual(session.shutdownCount, 1)
    }
    @MainActor
    func testRecordingLossCanReplaceSessionReentrantly() throws {
        let factory = FakeRecordingSessionFactory()
        factory.nextSamples = [0.25, -0.5]
        var callbackCount = 0
        var oldSession: FakeRecordingSession?
        var replacementStartError: Error?
        weak var weakCapture: Recorder?
        let capture = makeCapture(
            factory: factory,
            onRecordingLoss: { _ in
                callbackCount += 1
                XCTAssertEqual(oldSession?.finishCount, 1)
                XCTAssertEqual(oldSession?.discardCount, 0)
                XCTAssertEqual(oldSession?.shutdownCount, 1)
                guard let capture = weakCapture else {
                    return XCTFail("capture released before recording loss")
                }
                capture.setPreferredDevice(uid: "replacement")
                do {
                    try capture.start()
                } catch {
                    replacementStartError = error
                }
            }
        )
        weakCapture = capture
        try capture.start()
        oldSession = factory.sessions[0]
        let staleCallback = oldSession?.configurationChanged

        staleCallback?()

        XCTAssertNil(replacementStartError)
        XCTAssertEqual(callbackCount, 1)
        XCTAssertEqual(oldSession?.discardCount, 0)
        XCTAssertEqual(oldSession?.shutdownCount, 1)
        XCTAssertEqual(factory.requestedUIDs, [nil, "replacement"])
        XCTAssertEqual(factory.sessions.count, 2)
        let replacement = factory.sessions[1]
        XCTAssertTrue(replacement.isRunning)

        staleCallback?()

        XCTAssertEqual(callbackCount, 1)
        XCTAssertEqual(replacement.discardCount, 0)
        XCTAssertEqual(replacement.shutdownCount, 0)
        let replacementSamples = replacement.samples
        XCTAssertEqual(capture.stop(), replacementSamples)
    }

    @MainActor
    func testWarmConfigurationCallbackDoesNotNotify() throws {
        let factory = FakeRecordingSessionFactory()
        var callbackCount = 0
        let capture = makeCapture(
            factory: factory,
            onRecordingLoss: { _ in callbackCount += 1 }
        )
        try capture.start()
        _ = capture.stop()

        factory.sessions[0].configurationChanged?()

        XCTAssertEqual(callbackCount, 0)
    }
    @MainActor
    func testMatchingConfigurationCallbackFinalizesRecording() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        try capture.start()
        let session = factory.sessions[0]

        session.configurationChanged?()

        XCTAssertEqual(session.finishCount, 1)
        XCTAssertEqual(session.discardCount, 0)
        XCTAssertEqual(session.shutdownCount, 1)
        XCTAssertTrue(capture.stop().isEmpty)
    }

    @MainActor
    func testMatchingConfigurationCallbackShutsDownWarmSession() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        try capture.start()
        _ = capture.stop()
        let session = factory.sessions[0]

        session.configurationChanged?()

        XCTAssertEqual(session.discardCount, 1)
        XCTAssertEqual(session.shutdownCount, 1)
    }

    @MainActor
    func testStaleConfigurationCallbackCannotAffectReplacement() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        try capture.start()
        let staleCallback = factory.sessions[0].configurationChanged
        capture.setPreferredDevice(uid: "new")
        try capture.start()
        let replacement = factory.sessions[1]

        staleCallback?()

        XCTAssertEqual(replacement.discardCount, 0)
        XCTAssertEqual(replacement.shutdownCount, 0)
        let replacementSamples = replacement.samples
        XCTAssertEqual(capture.stop(), replacementSamples)
    }

    @MainActor
    func testMatchingWarmExpirationStopsButKeepsSession() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        try capture.start()
        _ = capture.stop()
        let session = factory.sessions[0]

        capture.handleWarmExpiration(generation: capture.generation)

        XCTAssertEqual(session.pauseCount, 1)
        XCTAssertEqual(session.shutdownCount, 0)
        XCTAssertTrue(capture.stop().isEmpty)
        try capture.start()
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(session.startCount, 2)
    }

    @MainActor
    func testStaleWarmExpirationCannotAffectCurrentWarmSession() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        try capture.start()
        _ = capture.stop()
        let staleGeneration = capture.generation
        capture.setPreferredDevice(uid: "new")
        try capture.start()
        _ = capture.stop()
        let replacement = factory.sessions[1]

        capture.handleWarmExpiration(generation: staleGeneration)

        XCTAssertEqual(replacement.shutdownCount, 0)
        try capture.start()
        XCTAssertEqual(replacement.beginCount, 2)
    }

    @MainActor
    func testMatchingGenerationExpirationDoesNotStopRecording() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        try capture.start()
        _ = capture.stop()
        let warmGeneration = capture.generation
        let session = factory.sessions[0]
        try capture.start()

        capture.handleWarmExpiration(generation: warmGeneration)

        XCTAssertEqual(session.shutdownCount, 0)
        XCTAssertEqual(session.beginCount, 2)
        _ = capture.stop()
        XCTAssertEqual(session.finishCount, 2)
    }
    @MainActor
    func testConfigurationTeardownIsIdempotent() throws {
        let factory = FakeRecordingSessionFactory()
        var callbackCount = 0
        let capture = makeCapture(
            factory: factory,
            onRecordingLoss: { _ in callbackCount += 1 }
        )
        try capture.start()
        let session = factory.sessions[0]

        session.configurationChanged?()
        session.configurationChanged?()
        capture.setPreferredDevice(uid: nil)

        XCTAssertEqual(callbackCount, 1)
        XCTAssertEqual(session.finishCount, 1)
        XCTAssertEqual(session.discardCount, 0)
        XCTAssertEqual(session.shutdownCount, 1)
    }

    @MainActor
    func testPriorSessionIsReleasedAfterTeardown() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        try capture.start()
        weak let prior = factory.sessions[0]
        factory.sessions.removeAll()

        capture.setPreferredDevice(uid: "replacement")

        XCTAssertNil(prior)
    }

    func testPipelineRejectsClosedGateAndReportsAcceptedBuffers() {
        var levels: [Float] = []
        let pipeline = makePipeline { levels.append($0) }
        let first = makeInputBuffer(frameCount: 4_096)
        let second = makeInputBuffer(frameCount: 4_096, phase: 17)

        pipeline.consume(first)
        pipeline.beginCapture()
        pipeline.consume(first)
        pipeline.consume(second)
        let samples = pipeline.finishCapture()
        pipeline.consume(first)

        XCTAssertFalse(samples.isEmpty)
        guard levels.count == 2 else {
            return XCTFail("expected two level callbacks, got \(levels.count)")
        }
        XCTAssertEqual(levels[0], 0.3535, accuracy: 0.01)
        XCTAssertEqual(levels[1], 0.3535, accuracy: 0.01)
        XCTAssertTrue(samples.contains { abs($0) > 0.01 })
        XCTAssertTrue(pipeline.finishCapture().isEmpty)
    }

    func testPipelineConvertsMultiBufferStreamAtExpectedDuration() {
        let converter = makeConverter()
        let pipeline = RecordingPipeline(
            converter: converter,
            levelHandler: nil
        )
        let frameCount = 4_096
        let bufferCount = 3
        pipeline.beginCapture()

        for index in 0..<bufferCount {
            pipeline.consume(
                makeInputBuffer(
                    frameCount: frameCount,
                    phase: index * frameCount
                )
            )
        }
        let samples = pipeline.finishCapture()
        let expectedFrames = frameCount * bufferCount / 3

        XCTAssertFalse(samples.isEmpty)
        XCTAssertLessThanOrEqual(
            abs(samples.count - expectedFrames),
            256
        )
        XCTAssertTrue(samples.allSatisfy { $0.isFinite })
        XCTAssertTrue(samples.contains { abs($0) > 0.01 })
    }

    func testPipelineDetectionSnapshotsDoNotConsumeRawAudio() {
        let pipeline = makePipeline()
        let reference = makePipeline()
        let firstBuffer = makeInputBuffer(frameCount: 4_096)
        let secondBuffer = makeInputBuffer(frameCount: 4_096, phase: 17)
        pipeline.beginCapture()
        reference.beginCapture()
        pipeline.consume(firstBuffer)
        reference.consume(firstBuffer)

        let first = pipeline.detectionAudio()
        let repeated = pipeline.detectionAudio()
        pipeline.consume(secondBuffer)
        reference.consume(secondBuffer)
        let second = pipeline.detectionAudio()
        let stopped = pipeline.finishCapture()
        let detected = first.samples + second.samples

        XCTAssertGreaterThan(first.samples.count, 0)
        XCTAssertGreaterThan(second.samples.count, 0)
        XCTAssertEqual(first.startSample, 0)
        XCTAssertEqual(repeated.startSample, first.samples.count)
        XCTAssertTrue(repeated.samples.isEmpty)
        XCTAssertEqual(second.startSample, first.samples.count)
        XCTAssertEqual(Array(stopped.prefix(detected.count)), detected)
        XCTAssertEqual(stopped, reference.finishCapture())
        XCTAssertTrue(pipeline.finishCapture().isEmpty)
    }

    func testPipelinePrefixDrainPreservesNewerUnclassifiedAudio() {
        let pipeline = makePipeline()
        let reference = makePipeline()
        let firstBuffer = makeInputBuffer(frameCount: 4_096)
        let secondBuffer = makeInputBuffer(frameCount: 4_096, phase: 17)
        pipeline.beginCapture()
        reference.beginCapture()
        pipeline.consume(firstBuffer)
        reference.consume(firstBuffer)
        let classified = pipeline.detectionAudio()
        _ = reference.detectionAudio()
        let boundary = classified.samples.count / 2
        pipeline.consume(secondBuffer)
        reference.consume(secondBuffer)

        let first = pipeline.drainCapture(through: boundary)
        XCTAssertTrue(pipeline.drainCapture(through: boundary).isEmpty)
        let newer = pipeline.detectionAudio()
        let second = pipeline.drainCapture(
            through: classified.samples.count
        )
        let stopped = pipeline.finishCapture()

        XCTAssertGreaterThan(boundary, 0)
        XCTAssertEqual(
            first,
            Array(classified.samples.prefix(boundary))
        )
        XCTAssertEqual(
            second,
            Array(classified.samples.dropFirst(boundary))
        )
        XCTAssertEqual(newer.startSample, classified.samples.count)
        XCTAssertEqual(newer.samples, reference.detectionAudio().samples)
        XCTAssertEqual(
            Array(stopped.prefix(newer.samples.count)),
            newer.samples
        )
        XCTAssertEqual(first + second + stopped, reference.finishCapture())
    }

    func testPipelineFullDrainSkipsUnreadDetectionWithoutReplay() {
        let pipeline = makePipeline()
        let reference = makePipeline()
        let firstBuffer = makeInputBuffer(frameCount: 4_096)
        let secondBuffer = makeInputBuffer(frameCount: 4_096, phase: 17)
        let thirdBuffer = makeInputBuffer(frameCount: 4_096, phase: 31)
        pipeline.beginCapture()
        reference.beginCapture()
        pipeline.consume(firstBuffer)
        reference.consume(firstBuffer)
        _ = pipeline.detectionAudio()
        pipeline.consume(secondBuffer)
        reference.consume(secondBuffer)

        let drained = pipeline.drainCapture()
        XCTAssertEqual(drained, reference.detectionAudio().samples)
        let afterDrain = pipeline.detectionAudio()
        pipeline.consume(thirdBuffer)
        reference.consume(thirdBuffer)
        let newer = pipeline.detectionAudio()
        let stopped = pipeline.finishCapture()

        XCTAssertEqual(afterDrain.startSample, drained.count)
        XCTAssertTrue(afterDrain.samples.isEmpty)
        XCTAssertEqual(newer.startSample, drained.count)
        XCTAssertEqual(newer.samples, reference.detectionAudio().samples)
        XCTAssertEqual(
            Array(stopped.prefix(newer.samples.count)),
            newer.samples
        )
        XCTAssertEqual(drained + stopped, reference.finishCapture())
    }

    func testPipelineUnreadPrefixDrainAdvancesDetectionToRetainedAudio() {
        let pipeline = makePipeline()
        let reference = makePipeline()
        let buffer = makeInputBuffer(frameCount: 4_096)
        pipeline.beginCapture()
        reference.beginCapture()
        pipeline.consume(buffer)
        reference.consume(buffer)
        let expected = reference.detectionAudio().samples
        let boundary = expected.count / 2

        let drained = pipeline.drainCapture(through: boundary)
        let retained = pipeline.detectionAudio()
        let stopped = pipeline.finishCapture()

        XCTAssertGreaterThan(boundary, 0)
        XCTAssertEqual(drained, Array(expected.prefix(boundary)))
        XCTAssertEqual(retained.startSample, boundary)
        XCTAssertEqual(retained.samples, Array(expected.dropFirst(boundary)))
        XCTAssertEqual(drained + stopped, reference.finishCapture())
    }

    func testPipelineDiscardRestartsDetectionAtZero() {
        let pipeline = makePipeline()
        pipeline.beginCapture()
        pipeline.consume(makeInputBuffer(frameCount: 4_096))
        let discarded = pipeline.detectionAudio()
        _ = pipeline.drainCapture(through: discarded.samples.count / 2)
        pipeline.discardCapture()
        pipeline.beginCapture()
        pipeline.consume(
            makeInputBuffer(frameCount: 4_096, amplitude: 0.1)
        )

        let restarted = pipeline.detectionAudio()
        let stopped = pipeline.finishCapture()

        XCTAssertEqual(restarted.startSample, 0)
        XCTAssertGreaterThan(restarted.samples.count, 0)
        XCTAssertEqual(
            Array(stopped.prefix(restarted.samples.count)),
            restarted.samples
        )
        XCTAssertLessThan(stopped.map(abs).max() ?? 1, 0.2)
    }

    @MainActor
    func testDetectionAndPrefixDrainResetAcrossWarmRestart() throws {
        let factory = FakeRecordingSessionFactory()
        factory.nextSamples = [0.1, -0.2, 0.3]
        let capture = makeCapture(factory: factory)
        try capture.start()
        let session = factory.sessions[0]
        let first = capture.detectionAudio()
        session.samples.append(contentsOf: [0.4, -0.5])

        XCTAssertEqual(capture.drain(through: 2), [0.1, -0.2])
        let newer = capture.detectionAudio()
        XCTAssertEqual(first.startSample, 0)
        XCTAssertEqual(first.samples, factory.nextSamples)
        XCTAssertEqual(newer.startSample, 3)
        XCTAssertEqual(newer.samples, [0.4, -0.5])
        XCTAssertEqual(capture.stop(), [0.3, 0.4, -0.5])
        XCTAssertTrue(capture.stop().isEmpty)

        try capture.start()
        session.samples.append(contentsOf: [0.6, -0.7])
        let restarted = capture.detectionAudio()
        XCTAssertEqual(restarted.startSample, 0)
        XCTAssertEqual(restarted.samples, [0.6, -0.7])
        XCTAssertEqual(capture.drain(through: 1), [0.6])
        XCTAssertEqual(capture.stop(), [-0.7])
    }

    func testPipelineFinishClearsDrainsAndResetsForWarmCycle() {
        var levelCount = 0
        let pipeline = makePipeline { _ in levelCount += 1 }
        pipeline.beginCapture()
        pipeline.consume(makeInputBuffer(frameCount: 4_096))

        let firstCycle = pipeline.finishCapture()
        let cleared = pipeline.finishCapture()
        pipeline.beginCapture()
        pipeline.consume(
            makeInputBuffer(frameCount: 4_096, amplitude: 0.25)
        )
        let secondCycle = pipeline.finishCapture()

        XCTAssertFalse(firstCycle.isEmpty)
        XCTAssertTrue(cleared.isEmpty)
        XCTAssertFalse(secondCycle.isEmpty)
        XCTAssertEqual(levelCount, 2)
    }

    func testPipelineDiscardMakesNextCycleClean() {
        let pipeline = makePipeline()
        pipeline.beginCapture()
        pipeline.consume(makeInputBuffer(frameCount: 4_096))
        pipeline.discardCapture()

        XCTAssertTrue(pipeline.finishCapture().isEmpty)

        pipeline.beginCapture()
        pipeline.consume(
            makeInputBuffer(frameCount: 4_096, amplitude: 0.1)
        )
        let cleanCycle = pipeline.finishCapture()

        XCTAssertFalse(cleanCycle.isEmpty)
        XCTAssertLessThan(cleanCycle.map(abs).max() ?? 1, 0.2)
    }

    func testPipelineLevelHandlerCanReenterAfterUnlock() {
        var pipeline: RecordingPipeline!
        var callbackSamples: [Float] = []
        pipeline = makePipeline { _ in
            callbackSamples = pipeline.finishCapture()
        }
        pipeline.beginCapture()

        pipeline.consume(makeInputBuffer(frameCount: 4_096))

        XCTAssertFalse(callbackSamples.isEmpty)
        XCTAssertTrue(pipeline.finishCapture().isEmpty)
    }

    @MainActor
    func testDrainWhileRecording() throws {
        let factory = FakeRecordingSessionFactory()
        factory.nextSamples = [0.1, -0.2, 0.3]
        let capture = makeCapture(factory: factory)
        try capture.start()

        let drained = capture.drain()

        XCTAssertEqual(drained, factory.nextSamples)
        XCTAssertTrue(drained.contains { abs($0) > 0.01 })
        XCTAssertEqual(factory.sessions[0].drainCount, 1)
        // Draining transfers accumulated samples without ending capture.
        XCTAssertTrue(capture.stop().isEmpty)
        XCTAssertEqual(factory.sessions[0].finishCount, 1)
    }

    @MainActor
    func testDrainWhileIdle() {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)

        let drained = capture.drain()

        XCTAssertTrue(drained.isEmpty)
        XCTAssertTrue(factory.sessions.isEmpty)
    }

    @MainActor
    func testDrainWhileWarm() throws {
        let factory = FakeRecordingSessionFactory()
        factory.nextSamples = [0.5, -0.5]
        let capture = makeCapture(factory: factory)
        try capture.start()
        _ = capture.stop()

        let drained = capture.drain()

        XCTAssertTrue(drained.isEmpty)
        XCTAssertEqual(
            factory.sessions[0].drainCount, 0
        )
    }

    @MainActor
    func testOnLevelCanBeSetAfterInit() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = Recorder(
            onLevel: nil,
            sessionFactory: factory.makeFactory()
        )
        var receivedLevels: [Float] = []
        capture.onLevel = { receivedLevels.append($0) }
        try capture.start()

        factory.sessions[0].levelHandler?(0.42)

        XCTAssertEqual(receivedLevels, [0.42])
    }

    @MainActor
    func testPrepareBuildsThroughExecutor() {
        let factory = FakeRecordingSessionFactory()
        let executor = DeferredExecutor()
        let capture = makeCapture(
            factory: factory,
            buildExecutor: executor.executor
        )

        capture.prepare()
        capture.prepare()
        XCTAssertEqual(factory.sessions.count, 0)
        XCTAssertEqual(executor.pending.count, 1)

        executor.runAll()
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.sessions[0].shutdownCount, 0)
    }

    @MainActor
    func testDeinitRetiresSessionThroughExecutor() {
        let factory = FakeRecordingSessionFactory()
        let executor = DeferredExecutor()
        var capture: Recorder? = makeCapture(
            factory: factory,
            buildExecutor: executor.executor
        )
        capture?.prepare()
        executor.runAll()
        let prepared = factory.sessions[0]

        capture = nil
        XCTAssertEqual(prepared.shutdownCount, 0)
        executor.runAll()
        XCTAssertEqual(prepared.shutdownCount, 1)
    }

    @MainActor
    func testBuildDeliveredAfterDeinitShutsSessionDown() {
        let factory = FakeRecordingSessionFactory()
        let executor = DeferredExecutor()
        var capture: Recorder? = makeCapture(
            factory: factory,
            buildExecutor: executor.executor
        )
        capture?.prepare()
        capture = nil

        executor.runAll()
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.sessions[0].shutdownCount, 1)
    }

    @MainActor
    func testPressDuringPendingBuildBuildsColdAndShutsDownLateResult()
        throws {
        let factory = FakeRecordingSessionFactory()
        let executor = DeferredExecutor()
        let capture = makeCapture(
            factory: factory,
            buildExecutor: executor.executor
        )

        capture.prepare()
        try capture.start()
        XCTAssertEqual(factory.sessions.count, 1)
        let cold = factory.sessions[0]
        XCTAssertEqual(cold.beginCount, 1)

        executor.runAll()
        XCTAssertEqual(factory.sessions.count, 2)
        let late = factory.sessions[1]
        XCTAssertEqual(late.shutdownCount, 1)
        XCTAssertEqual(late.startCount, 0)
        XCTAssertEqual(cold.shutdownCount, 0)

        capture.stop()
        try capture.start()
        XCTAssertEqual(cold.beginCount, 2)
        XCTAssertEqual(factory.sessions.count, 2)
    }

    @MainActor
    func testRapidDeviceChangesAdoptOnlyNewestBuild() throws {
        let factory = FakeRecordingSessionFactory()
        let executor = DeferredExecutor()
        let capture = makeCapture(
            factory: factory,
            buildExecutor: executor.executor
        )

        capture.setPreferredDevice(uid: "a")
        capture.setPreferredDevice(uid: "b")
        executor.runAll()

        XCTAssertEqual(factory.requestedUIDs, ["a", "b"])
        XCTAssertEqual(factory.sessions[0].shutdownCount, 1)
        XCTAssertEqual(factory.sessions[1].shutdownCount, 0)

        try capture.start()
        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertEqual(factory.sessions[1].startCount, 1)
        XCTAssertEqual(factory.sessions[1].beginCount, 1)
    }

    @MainActor
    func testRetiredSessionShutsDownOnExecutor() throws {
        let factory = FakeRecordingSessionFactory()
        let executor = DeferredExecutor()
        let capture = makeCapture(
            factory: factory,
            buildExecutor: executor.executor
        )
        capture.prepare()
        executor.runAll()
        let prepared = factory.sessions[0]

        capture.setPreferredDevice(uid: "b")
        XCTAssertEqual(prepared.shutdownCount, 0)
        executor.runAll()
        XCTAssertEqual(prepared.shutdownCount, 1)
        XCTAssertEqual(factory.sessions.count, 2)
    }

    @MainActor
    func testLevelHandlerSetAfterPrepareReachesPreparedSession() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        capture.prepare()
        var received: [Float] = []
        capture.onLevel = { received.append($0) }
        try capture.start()

        XCTAssertEqual(factory.sessions.count, 1)
        factory.sessions[0].levelHandler?(0.3)
        XCTAssertEqual(received, [0.3])
    }

    @MainActor
    func testColdBuildRunsAfterQueuedRetireShutdown() throws {
        let factory = FakeRecordingSessionFactory()
        let executor = DeferredExecutor()
        let capture = makeCapture(
            factory: factory,
            buildExecutor: executor.executor,
            buildSync: { work in
                executor.runAll()
                return try work()
            }
        )
        capture.prepare()
        executor.runAll()
        let prepared = factory.sessions[0]
        prepared.isCurrent = false
        var shutdownsAtColdBuild: [Int] = []
        factory.onMake = { shutdownsAtColdBuild.append(prepared.shutdownCount) }

        try capture.start()

        XCTAssertEqual(shutdownsAtColdBuild, [1])
        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertEqual(factory.sessions[1].beginCount, 1)
    }

    @MainActor
    func testStalePreparedSessionIsRebuiltOnceAtAdoption() throws {
        let factory = FakeRecordingSessionFactory()
        factory.nextIsStale = true
        let capture = makeCapture(factory: factory)
        capture.prepare()

        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertEqual(factory.sessions[0].shutdownCount, 1)
        // Still stale after the retry: adopted, the press goes cold.
        XCTAssertEqual(factory.sessions[1].shutdownCount, 0)
        factory.nextIsStale = false
        try capture.start()
        XCTAssertEqual(factory.sessions.count, 3)
        XCTAssertEqual(factory.sessions[1].startCount, 0)
        XCTAssertEqual(factory.sessions[1].shutdownCount, 1)
        XCTAssertEqual(factory.sessions[2].beginCount, 1)
    }

    @MainActor
    func testStaleAtAdoptionRetriesAndAdoptsFreshBuild() throws {
        let factory = FakeRecordingSessionFactory()
        factory.nextIsStale = true
        factory.onMake = {
            if factory.requestedUIDs.count == 2 { factory.nextIsStale = false }
        }
        let capture = makeCapture(factory: factory)
        capture.prepare()
        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertEqual(factory.sessions[0].shutdownCount, 1)
        try capture.start()
        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertEqual(factory.sessions[1].startCount, 1)
    }

    @MainActor
    func testFirstBufferDeadlineCoversTwoLowRateBuffers() {
        XCTAssertEqual(
            Recorder.firstBufferDeadline(tapFrames: 4096, sampleRate: 48_000),
            Fixed.micFirstBufferTimeout
        )
        XCTAssertEqual(
            Recorder.firstBufferDeadline(tapFrames: 4096, sampleRate: 8_000),
            1.024,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            Recorder.firstBufferDeadline(tapFrames: 4096, sampleRate: 0),
            Fixed.micFirstBufferTimeout
        )
    }

    @MainActor
    func testSilenceCheckUsesSessionDeadline() throws {
        let factory = FakeRecordingSessionFactory()
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        capture.prepare()
        factory.sessions[0].firstBufferDeadline = 1.024
        try capture.start()
        XCTAssertEqual(checks.pending.map(\.0), [1.024])
    }

    @MainActor
    func testUnstableFormatKeepsWatcherAndOtherErrorsRemoveIt() {
        let factory = FakeRecordingSessionFactory()
        factory.failure = .inputFormatUnstable
        let devices = FakeDeviceWatcher()
        let capture = makeCapture(
            factory: factory,
            deviceWatcher: devices.watcher
        )
        capture.prepare()
        XCTAssertEqual(devices.activeCount, 1)

        factory.failure = .converterCreationFailed
        devices.handlers[0]()
        XCTAssertEqual(factory.requestedUIDs.count, 2)
        XCTAssertEqual(devices.activeCount, 0)
    }

    @MainActor
    func testUnstableFormatPrepareRetriesAfterDelayBoundedToLimit() {
        let factory = FakeRecordingSessionFactory()
        factory.failure = .inputFormatUnstable
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        capture.prepare()
        XCTAssertEqual(factory.requestedUIDs.count, 1)
        for retry in 1...Fixed.micPrepareRetryLimit {
            XCTAssertEqual(checks.pending.count, 1)
            XCTAssertGreaterThanOrEqual(checks.pending[0].0, 0.3)
            checks.runAll()
            XCTAssertEqual(factory.requestedUIDs.count, 1 + retry)
        }
        XCTAssertTrue(checks.pending.isEmpty)
    }

    @MainActor
    func testSuccessfulPrepareResetsUnstableRetryCount() throws {
        let factory = FakeRecordingSessionFactory()
        factory.failures = [.inputFormatUnstable, .inputFormatUnstable]
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        capture.prepare()
        checks.runAll()
        checks.runAll()
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertTrue(checks.pending.isEmpty)

        // A device change drops the prepared session; the full budget is
        // available again.
        factory.failure = .inputFormatUnstable
        factory.sessions[0].configurationChanged?()
        let before = factory.requestedUIDs.count
        for _ in 0..<Fixed.micPrepareRetryLimit {
            XCTAssertEqual(checks.pending.count, 1)
            checks.runAll()
        }
        XCTAssertTrue(checks.pending.isEmpty)
        XCTAssertEqual(
            factory.requestedUIDs.count,
            before + Fixed.micPrepareRetryLimit
        )
    }

    @MainActor
    func testPendingPrepareRetryIsNoOpAfterGenerationChange() {
        let factory = FakeRecordingSessionFactory()
        factory.failure = .inputFormatUnstable
        let checks = CheckQueue()
        let devices = FakeDeviceWatcher()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler,
            deviceWatcher: devices.watcher
        )
        capture.prepare()
        XCTAssertEqual(checks.pending.count, 1)

        factory.failure = nil
        devices.handlers[0]()
        XCTAssertEqual(factory.sessions.count, 1)
        let builds = factory.requestedUIDs.count

        checks.runAll()
        XCTAssertEqual(factory.requestedUIDs.count, builds)
        XCTAssertEqual(factory.sessions[0].shutdownCount, 0)
    }

    @MainActor
    func testPressDuringPendingRetryRebuildsColdOnceOnUnstableFormat()
        throws {
        let factory = FakeRecordingSessionFactory()
        factory.failures = [.inputFormatUnstable, .inputFormatUnstable]
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        capture.prepare()
        XCTAssertEqual(checks.pending.count, 1)

        try capture.start()
        XCTAssertEqual(factory.requestedUIDs.count, 3)
        XCTAssertEqual(factory.sessions.count, 1)
        XCTAssertEqual(factory.sessions[0].beginCount, 1)

        // The stale retry must not rebuild under the recording.
        let retry = checks.pending.removeFirst()
        retry.1()
        XCTAssertEqual(factory.requestedUIDs.count, 3)
    }

    @MainActor
    func testSecondUnstableColdBuildSurfacesError() {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        factory.failure = .inputFormatUnstable
        XCTAssertThrowsError(try capture.start()) { error in
            guard case Recorder.CaptureError.inputFormatUnstable = error
            else { return XCTFail("unexpected \(error)") }
        }
        XCTAssertEqual(factory.requestedUIDs.count, 2)
        XCTAssertTrue(factory.sessions.isEmpty)
    }

    func testWarmWindowUsesBluetoothWindowForBluetoothSessions() {
        let bluetooth = FakeRecordingSession()
        bluetooth.isBluetooth = true
        let wired = FakeRecordingSession()

        XCTAssertEqual(
            Recorder.warmWindow(for: bluetooth),
            Fixed.micWarmWindowBluetooth
        )
        XCTAssertEqual(Recorder.warmWindow(for: wired), Fixed.micWarmWindow)
        XCTAssertEqual(Recorder.warmWindow(for: nil), Fixed.micWarmWindow)
    }


    private func signature(
        device: AudioDeviceID = 106,
        rate: Double
    ) -> MicInputSignature {
        MicInputSignature(device: device, sampleRate: rate, channels: 1)
    }

    func testStoppedEngineRateOnlyFlipDoesNotRebuild() {
        XCTAssertFalse(MicRebuildPolicy.shouldRebuild(
            built: signature(rate: 48000),
            current: signature(rate: 24000),
            engineRunning: false
        ))
        XCTAssertFalse(MicRebuildPolicy.shouldRebuild(
            built: signature(rate: 48000),
            current: signature(rate: 48000),
            engineRunning: false
        ))
    }

    func testStoppedEngineDeviceChangeRebuilds() {
        XCTAssertTrue(MicRebuildPolicy.shouldRebuild(
            built: signature(device: 106, rate: 48000),
            current: signature(device: 42, rate: 48000),
            engineRunning: false
        ))
        XCTAssertTrue(MicRebuildPolicy.shouldRebuild(
            built: nil,
            current: signature(rate: 48000),
            engineRunning: false
        ))
    }

    func testRunningEngineRateChangeRebuilds() {
        XCTAssertTrue(MicRebuildPolicy.shouldRebuild(
            built: signature(rate: 48000),
            current: signature(rate: 24000),
            engineRunning: true
        ))
    }

    func testRateFlipSequenceRebuildsAtMostLimit() {
        var limiter = MicRebuildLimiter(limit: 3, window: 10)
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var rebuilds = 0
        // The logged storm: a config change every 170ms for one window.
        for step in 0..<58 {
            let rate: Double = step.isMultiple(of: 2) ? 24000 : 48000
            let now = start.addingTimeInterval(Double(step) * 0.17)
            let wanted = MicRebuildPolicy.shouldRebuild(
                built: signature(rate: 48000),
                current: signature(rate: rate),
                engineRunning: true
            )
            if wanted, limiter.allow(now: now) { rebuilds += 1 }
        }
        XCTAssertEqual(rebuilds, 3)
    }

    func testRebuildLimiterResetsAfterWindowAndOnReset() {
        var limiter = MicRebuildLimiter(limit: 3, window: 10)
        let start = Date(timeIntervalSinceReferenceDate: 0)
        for _ in 0..<3 { XCTAssertTrue(limiter.allow(now: start)) }
        XCTAssertFalse(limiter.allow(now: start.addingTimeInterval(9.9)))
        XCTAssertTrue(limiter.allow(now: start.addingTimeInterval(10)))
        limiter.reset()
        let later = start.addingTimeInterval(10)
        XCTAssertTrue(limiter.allow(now: later))
        XCTAssertTrue(limiter.allow(now: later))
    }

    @MainActor
    func testRepeatedConfigChangesStopRebuildingUntilPress() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        capture.prepare()
        for _ in 0..<10 {
            factory.sessions.last?.configurationChanged?()
        }
        XCTAssertEqual(factory.sessions.count, 1 + Fixed.micAutoRebuildLimit)

        try capture.start()
        XCTAssertEqual(factory.sessions.count, 2 + Fixed.micAutoRebuildLimit)
        XCTAssertEqual(factory.sessions.last?.startCount, 1)
    }

    @MainActor
    func testExactZeroInputDropsRecordingAndInvalidatesSession() throws {
        let factory = FakeRecordingSessionFactory()
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        var deadCount = 0
        capture.onDeadInput = { deadCount += 1 }
        capture.prepare()
        let session = factory.sessions[0]
        factory.nextSamples = [0.5]

        try capture.start()
        session.zeroInputSeconds = Fixed.micDeadSignalWindow
        checks.runAll()

        XCTAssertEqual(deadCount, 1)
        XCTAssertEqual(session.discardCount, 1)
        XCTAssertEqual(session.shutdownCount, 1)
        XCTAssertEqual(capture.stop(), [])
        try capture.start()
        XCTAssertEqual(factory.sessions.count, 2)
        XCTAssertEqual(factory.sessions[1].startCount, 1)
    }

    @MainActor
    func testShortZeroRunRechecksUntilWindowFills() throws {
        let factory = FakeRecordingSessionFactory()
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        var deadCount = 0
        capture.onDeadInput = { deadCount += 1 }
        capture.prepare()
        let session = factory.sessions[0]

        try capture.start()
        session.zeroInputSeconds = 0.2
        checks.runAll()
        XCTAssertEqual(deadCount, 0)
        XCTAssertEqual(checks.pending.count, 1)
        XCTAssertEqual(checks.pending[0].0, Fixed.micDeadSignalWindow)

        session.zeroInputSeconds = 0.7
        checks.runAll()
        XCTAssertEqual(deadCount, 1)
    }

    @MainActor
    func testQuietButNonzeroInputKeepsRecording() throws {
        let factory = FakeRecordingSessionFactory()
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        var deadCount = 0
        capture.onDeadInput = { deadCount += 1 }
        capture.prepare()
        factory.sessions[0].samplesOnBegin = [0.0001]

        try capture.start()
        factory.sessions[0].zeroInputSeconds = nil
        checks.runAll()

        XCTAssertEqual(deadCount, 0)
        XCTAssertTrue(checks.pending.isEmpty)
        XCTAssertEqual(capture.stop(), [0.0001])
    }

    @MainActor
    func testStalledZeroInputStopsRecheckingAtLimit() throws {
        let factory = FakeRecordingSessionFactory()
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        capture.prepare()

        try capture.start()
        factory.sessions[0].zeroInputSeconds = 0.1
        var runs = 0
        while !checks.pending.isEmpty, runs < 100 {
            checks.runAll()
            runs += 1
        }
        XCTAssertEqual(runs, 1 + Fixed.micDeadSignalChecks)
    }

    @MainActor
    func testReleaseBeforeCheckDropsDeadRecording() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        var deadCount = 0
        capture.onDeadInput = { deadCount += 1 }
        capture.prepare()
        let session = factory.sessions[0]
        session.samplesOnBegin = [0, 0]

        try capture.start()
        session.zeroInputSeconds = Fixed.micDeadSignalWindow

        XCTAssertEqual(capture.stop(), [])
        XCTAssertEqual(deadCount, 1)
        XCTAssertEqual(session.shutdownCount, 1)
        try capture.start()
        XCTAssertEqual(factory.sessions.count, 2)
    }

    @MainActor
    func testShortZeroReleaseStaysWarm() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        var deadCount = 0
        capture.onDeadInput = { deadCount += 1 }
        capture.prepare()
        let session = factory.sessions[0]

        try capture.start()
        session.zeroInputSeconds = Fixed.micDeadSignalWindow / 2
        _ = capture.stop()

        XCTAssertEqual(deadCount, 0)
        XCTAssertEqual(session.shutdownCount, 0)
    }

    @MainActor
    func testBluetoothStartupSilenceUsesLongerWindow() throws {
        let factory = FakeRecordingSessionFactory()
        let checks = CheckQueue()
        let capture = makeCapture(
            factory: factory,
            scheduleCheck: checks.scheduler
        )
        var deadCount = 0
        capture.onDeadInput = { deadCount += 1 }
        capture.prepare()
        let session = factory.sessions[0]
        session.deadSignalWindow = Fixed.micDeadSignalWindowBluetooth

        try capture.start()
        session.zeroInputSeconds = 0.9
        checks.runAll()
        XCTAssertEqual(deadCount, 0)
        XCTAssertEqual(
            checks.pending.first?.0,
            Fixed.micDeadSignalWindowBluetooth
        )

        session.zeroInputSeconds = nil
        checks.runAll()
        XCTAssertEqual(deadCount, 0)
        XCTAssertEqual(session.shutdownCount, 0)
    }

    func testPipelineTracksZerosUntilFirstNonzeroSample() throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Fixed.sampleRate,
            channels: 1,
            interleaved: false
        ))
        let converter = try XCTUnwrap(
            AVAudioConverter(from: format, to: format)
        )
        let pipeline = RecordingPipeline(
            converter: converter,
            levelHandler: nil
        )
        func buffer(_ value: Float) throws -> AVAudioPCMBuffer {
            let frames = AVAudioFrameCount(Fixed.sampleRate / 10)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: frames
            ))
            buffer.frameLength = frames
            let channel = try XCTUnwrap(buffer.floatChannelData?[0])
            for index in 0..<Int(frames) { channel[index] = value }
            return buffer
        }
        pipeline.beginCapture()
        pipeline.consume(try buffer(0))
        pipeline.consume(try buffer(0))
        XCTAssertEqual(
            try XCTUnwrap(pipeline.zeroInputSeconds), 0.2, accuracy: 1e-9
        )
        pipeline.consume(try buffer(0.00001))
        XCTAssertNil(pipeline.zeroInputSeconds)
        pipeline.consume(try buffer(0))
        XCTAssertNil(pipeline.zeroInputSeconds)
        pipeline.beginCapture()
        XCTAssertEqual(pipeline.zeroInputSeconds, 0)
    }
}

/// Holds build work until the test runs it, simulating a slow build.
private final class DeferredExecutor {
    var pending: [@Sendable () -> Void] = []

    var executor: RecordingBuildExecutor {
        { [self] work in pending.append(work) }
    }

    func runAll() {
        while !pending.isEmpty {
            pending.removeFirst()()
        }
    }
}
