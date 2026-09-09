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

@MainActor
private final class FakeRecordingSessionFactory {
    var nextSamples: [Float] = []
    var nextIsRunning = true
    var requestedUIDs: [String?] = []
    var sessions: [FakeRecordingSession] = []
    var failure: Recorder.CaptureError?

    func makeFactory() -> RecordingSessionFactory {
        { [weak self] uid, levelHandler, configurationChanged in
            guard let self else {
                throw Recorder.CaptureError.converterCreationFailed
            }
            self.requestedUIDs.append(uid)
            if let failure = self.failure {
                throw failure
            }
            let session = FakeRecordingSession()
            session.samplesOnBegin = self.nextSamples
            session.isRunning = self.nextIsRunning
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
        onRecordingLoss: (@MainActor ([Float]) -> Void)? = nil
    ) -> Recorder {
        Recorder(
            onLevel: onLevel,
            onRecordingLoss: onRecordingLoss,
            sessionFactory: factory.makeFactory()
        )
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
    func testDeviceChangeFromIdleOnlyChangesNextRequest() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)

        capture.setPreferredDevice(uid: "idle-mic")

        XCTAssertTrue(factory.sessions.isEmpty)
        try capture.start()
        XCTAssertEqual(factory.requestedUIDs, ["idle-mic"])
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
    func testMatchingWarmExpirationReleasesSession() throws {
        let factory = FakeRecordingSessionFactory()
        let capture = makeCapture(factory: factory)
        try capture.start()
        _ = capture.stop()
        let session = factory.sessions[0]
        let warmGeneration = capture.generation

        capture.handleWarmExpiration(generation: warmGeneration)

        XCTAssertEqual(session.shutdownCount, 1)
        XCTAssertTrue(capture.stop().isEmpty)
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

}
