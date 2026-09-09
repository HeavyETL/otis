import AVFoundation
import Accelerate
import Foundation

struct DetectionAudio: Sendable {
    let startSample: Int
    let samples: [Float]
}

protocol RecordingSession: AnyObject {
    var isRunning: Bool { get }

    func beginCapture()
    func finishCapture() -> [Float]
    func discardCapture()
    func detectionAudio() -> DetectionAudio
    func drainCapture(through sample: Int?) -> [Float]
    func shutdown()
}

typealias RecordingSessionFactory = @MainActor (
    _ preferredDeviceUID: String?,
    _ levelHandler: ((Float) -> Void)?,
    _ onConfigurationChange: @escaping @MainActor () -> Void
) throws -> any RecordingSession

/// NSLock guard: the audio render thread writes samples
/// concurrently.
final class RecordingPipeline: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let levelHandler: ((Float) -> Void)?
    private var samples: [Float] = []
    private var baseSample = 0
    private var detectionSample = 0
    private var isCapturing = false
    private let lock = NSLock()

    init(
        converter: AVAudioConverter,
        levelHandler: ((Float) -> Void)?
    ) {
        self.converter = converter
        self.levelHandler = levelHandler
    }

    func beginCapture() {
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        baseSample = 0
        detectionSample = 0
        converter.reset()
        isCapturing = true
        lock.unlock()
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        guard isCapturing else {
            lock.unlock()
            return
        }

        let level = Self.level(in: buffer)
        let outputFormat = converter.outputFormat
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(
            Double(buffer.frameLength) * ratio
        ) + 64

        guard let output = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: capacity
        ) else {
            lock.unlock()
            levelHandler?(level)
            return
        }

        var suppliedInput = false
        let input: AVAudioConverterInputBlock = { _, status in
            if suppliedInput {
                status.pointee = .noDataNow
                return nil
            }
            suppliedInput = true
            status.pointee = .haveData
            return buffer
        }

        var error: NSError?
        let status = converter.convert(
            to: output,
            error: &error,
            withInputFrom: input
        )
        if status != .error {
            append(output)
        }
        lock.unlock()

        levelHandler?(level)
    }

    func finishCapture() -> [Float] {
        lock.lock()
        guard isCapturing else {
            lock.unlock()
            return []
        }
        isCapturing = false
        drainConverter()
        let captured = samples
        baseSample += samples.count
        detectionSample = baseSample
        samples.removeAll(keepingCapacity: true)
        converter.reset()
        lock.unlock()
        return captured
    }

    func detectionAudio() -> DetectionAudio {
        lock.lock()
        defer { lock.unlock() }
        let startSample = detectionSample
        guard isCapturing else {
            return DetectionAudio(startSample: startSample, samples: [])
        }
        let offset = startSample - baseSample
        let detected = Array(samples[offset...])
        detectionSample = baseSample + samples.count
        return DetectionAudio(startSample: startSample, samples: detected)
    }

    func drainCapture(through sample: Int? = nil) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        guard isCapturing else { return [] }
        let count: Int
        if let sample {
            guard sample > baseSample else { return [] }
            count = min(sample, baseSample + samples.count) - baseSample
        } else {
            count = samples.count
        }
        guard count > 0 else { return [] }
        let captured: [Float]
        if count == samples.count {
            captured = samples
            samples.removeAll(keepingCapacity: true)
        } else {
            captured = Array(samples.prefix(count))
            samples.removeFirst(count)
        }
        baseSample += count
        detectionSample = max(detectionSample, baseSample)
        return captured
    }

    func discardCapture() {
        lock.lock()
        isCapturing = false
        baseSample += samples.count
        detectionSample = baseSample
        samples.removeAll(keepingCapacity: true)
        converter.reset()
        lock.unlock()
    }

    private func drainConverter() {
        let format = converter.outputFormat
        let input: AVAudioConverterInputBlock = { _, status in
            status.pointee = .endOfStream
            return nil
        }

        while true {
            guard let output = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: 4096
            ) else { return }
            var error: NSError?
            let status = converter.convert(
                to: output,
                error: &error,
                withInputFrom: input
            )
            if status == .error { return }
            append(output)
            if status == .endOfStream { return }
        }
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let frames = UnsafeBufferPointer(
            start: channel,
            count: Int(buffer.frameLength)
        )
        samples.append(contentsOf: frames)
    }

    private static func level(
        in buffer: AVAudioPCMBuffer
    ) -> Float {
        guard let channel = buffer.floatChannelData?[0],
              buffer.frameLength > 0
        else { return 0 }
        var rms: Float = 0
        vDSP_rmsqv(
            channel,
            1,
            &rms,
            vDSP_Length(buffer.frameLength)
        )
        return rms
    }
}

@MainActor
final class Recorder {
    enum CaptureError: Error {
        case microphonePermissionDenied
        case engineStartFailed(Error)
        case converterCreationFailed
        case preferredDeviceUnavailable
        case preferredDeviceSelectionFailed(OSStatus)
    }

    private enum State {
        case idle
        case recording
        case warm
    }

    var onLevel: ((Float) -> Void)?
    private let onRecordingLoss: (@MainActor ([Float]) -> Void)?
    private let sessionFactory: RecordingSessionFactory
    private var state = State.idle
    private var session: (any RecordingSession)?
    private var preferredDeviceUID: String?
    private var warmTask: Task<Void, Never>?
    private(set) var generation = 0

    init(
        onLevel: ((Float) -> Void)? = nil,
        onRecordingLoss: (@MainActor ([Float]) -> Void)? = nil,
        // swiftlint:disable closure_parameter_position
        sessionFactory: @escaping RecordingSessionFactory = {
            preferredDeviceUID,
            levelHandler,
            onConfigurationChange in
            // swiftlint:enable closure_parameter_position
            try LiveRecordingSession(
                preferredDeviceUID: preferredDeviceUID,
                levelHandler: levelHandler,
                onConfigurationChange: onConfigurationChange
            )
        }
    ) {
        self.onLevel = onLevel
        self.onRecordingLoss = onRecordingLoss
        self.sessionFactory = sessionFactory
    }

    func start() throws {
        switch state {
        case .recording:
            return
        case .warm:
            if let session, session.isRunning {
                cancelWarmTask()
                session.beginCapture()
                state = .recording
                return
            }
            invalidateSession(discard: true)
        case .idle:
            cancelWarmTask()
        }

        generation += 1
        let sessionGeneration = generation
        do {
            let newSession = try sessionFactory(
                preferredDeviceUID,
                onLevel
            ) { [weak self] in
                self?.handleConfigurationChange(
                    generation: sessionGeneration
                )
            }
            session = newSession
            newSession.beginCapture()
            state = .recording
        } catch {
            session = nil
            state = .idle
            throw error
        }
    }

    @discardableResult
    func stop() -> [Float] {
        guard state == .recording, let session else { return [] }
        let captured = session.finishCapture()
        state = .warm
        scheduleWarmExpiration(generation: generation)
        return captured
    }

    func detectionAudio() -> DetectionAudio {
        guard state == .recording, let session else {
            return DetectionAudio(startSample: 0, samples: [])
        }
        return session.detectionAudio()
    }

    func drain(through sample: Int? = nil) -> [Float] {
        guard state == .recording, let session
        else { return [] }
        return session.drainCapture(through: sample)
    }

    func setPreferredDevice(uid: String?) {
        preferredDeviceUID = uid
        if state == .recording {
            let message = "◌ mic changed mid-recording, capture dropped\n"
            FileHandle.standardError.write(Data(message.utf8))
        }
        invalidateSession(discard: state == .recording)
    }

    func handleWarmExpiration(generation expectedGeneration: Int) {
        // Warm restart reuses the session without incrementing
        // generation, so generation alone cannot distinguish
        // "still warm" from "recording again."
        guard generation == expectedGeneration, state == .warm else {
            return
        }
        generation += 1
        cancelWarmTask()
        session?.shutdown()
        session = nil
        state = .idle
    }

    private func handleConfigurationChange(generation expected: Int) {
        guard generation == expected, state != .idle else { return }

        let wasRecording = state == .recording
        let deviceName = AVCaptureDevice.default(for: .audio)?
            .localizedName ?? "unknown"
        if wasRecording {
            let message = "◌ audio device changed to \(deviceName),"
                + " capture dropped\n"
            FileHandle.standardError.write(Data(message.utf8))
        } else {
            let message = "◌ audio device changed to \(deviceName)\n"
            FileHandle.standardError.write(Data(message.utf8))
        }

        let captured: [Float]
        if wasRecording, let session {
            generation += 1
            cancelWarmTask()
            captured = session.finishCapture()
            session.shutdown()
            self.session = nil
            state = .idle
        } else {
            invalidateSession(discard: true)
            captured = []
        }
        if wasRecording {
            onRecordingLoss?(captured)
        }
    }

    private func invalidateSession(discard: Bool) {
        generation += 1
        cancelWarmTask()
        if discard {
            session?.discardCapture()
        }
        session?.shutdown()
        session = nil
        state = .idle
    }

    private func scheduleWarmExpiration(generation: Int) {
        cancelWarmTask()
        warmTask = Task { [weak self] in
            let nanoseconds = UInt64(
                Fixed.micWarmWindow * 1_000_000_000
            )
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.handleWarmExpiration(generation: generation)
        }
    }

    private func cancelWarmTask() {
        warmTask?.cancel()
        warmTask = nil
    }
}

struct RecordingInputSelection {
    private let preferredDeviceUID: String?
    let preferredDeviceID: AudioDeviceID?

    init(
        preferredDeviceUID: String?,
        authorizationStatus: AVAuthorizationStatus = AVCaptureDevice
            .authorizationStatus(for: .audio),
        resolveDeviceID: (String) -> AudioDeviceID? = AudioDevices
            .deviceID(forUID:)
    ) throws {
        guard authorizationStatus == .authorized else {
            throw Recorder.CaptureError.microphonePermissionDenied
        }
        self.preferredDeviceUID = preferredDeviceUID
        if let preferredDeviceUID {
            guard let deviceID = resolveDeviceID(preferredDeviceUID) else {
                throw Recorder.CaptureError.preferredDeviceUnavailable
            }
            preferredDeviceID = deviceID
        } else {
            preferredDeviceID = nil
        }
    }

    func isCurrent(
        resolveDeviceID: (String) -> AudioDeviceID? = AudioDevices
            .deviceID(forUID:)
    ) -> Bool {
        guard let preferredDeviceUID else { return true }
        return resolveDeviceID(preferredDeviceUID) == preferredDeviceID
    }
}

private final class LiveRecordingSession: RecordingSession {
    private let engine: AVAudioEngine
    private let input: AVAudioInputNode
    private let pipeline: RecordingPipeline
    private var configurationObserver: NSObjectProtocol?
    private var deviceListObserver: AudioObjectPropertyListenerBlock?
    private let deviceListQueue = DispatchQueue(
        label: "otis.recording.device-list"
    )
    private let inputSelection: RecordingInputSelection
    private let onConfigurationChange: @MainActor () -> Void
    private var tapInstalled = false
    private var isShutdown = false
    private let settledLock = NSLock()
    private var _settled = false
    private var _lossSent = false

    var isRunning: Bool {
        engine.isRunning && inputSelection.isCurrent()
    }

    init(
        preferredDeviceUID: String?,
        levelHandler: ((Float) -> Void)?,
        onConfigurationChange: @escaping @MainActor () -> Void
    ) throws {
        let inputSelection = try RecordingInputSelection(
            preferredDeviceUID: preferredDeviceUID
        )
        self.inputSelection = inputSelection
        self.onConfigurationChange = onConfigurationChange
        let engine = AVAudioEngine()
        let input = engine.inputNode
        self.engine = engine
        self.input = input

        if let preferredDeviceID = inputSelection.preferredDeviceID {
            try Self.applyPreferredDevice(
                id: preferredDeviceID,
                to: input
            )
        }
        engine.prepare()
        let inputFormat = input.outputFormat(forBus: 0)
        let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Fixed.sampleRate,
            channels: 1,
            interleaved: false
        )!
        guard let converter = AVAudioConverter(
            from: inputFormat,
            to: outputFormat
        ) else {
            throw Recorder.CaptureError.converterCreationFailed
        }
        let pipeline = RecordingPipeline(
            converter: converter,
            levelHandler: levelHandler
        )
        self.pipeline = pipeline

        let startedAt = Date()
        var firstBufferLogged = false
        input.installTap(
            onBus: 0,
            bufferSize: 4096,
            format: inputFormat
        ) { [weak self] buffer, _ in
            if !firstBufferLogged {
                firstBufferLogged = true
                self?.settledLock.withLock { self?._settled = true }
                let milliseconds = Date()
                    .timeIntervalSince(startedAt) * 1000
                let message = String(
                    format: "◌ mic ready in %.0fms\n",
                    milliseconds
                )
                FileHandle.standardError.write(Data(message.utf8))
            }
            pipeline.consume(buffer)
        }
        tapInstalled = true

        do {
            try engine.start()
        } catch {
            tearDown(logRelease: false)
            throw Recorder.CaptureError.engineStartFailed(error)
        }
        if let preferredDeviceUID,
           AudioDevices.containsDevice(uid: preferredDeviceUID) {
            deviceListObserver = AudioDevices.addDeviceListListener(
                queue: deviceListQueue
            ) { [weak self] in
                self?.checkSelectedDevice()
            }
        }

        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let settled = self.settledLock.withLock { self._settled }
            guard settled else { return }
            Task { @MainActor in
                onConfigurationChange()
            }
        }
    }

    deinit {
        tearDown(logRelease: true)
    }
    func beginCapture() {
        pipeline.beginCapture()
    }

    private func checkSelectedDevice() {
        guard !isShutdown, !inputSelection.isCurrent()
        else { return }
        settledLock.withLock {
            guard !_lossSent else { return }
            _lossSent = true
            Task { @MainActor [onConfigurationChange] in
                onConfigurationChange()
            }
        }
    }
    func finishCapture() -> [Float] {
        pipeline.finishCapture()
    }

    func detectionAudio() -> DetectionAudio {
        pipeline.detectionAudio()
    }

    func drainCapture(through sample: Int?) -> [Float] {
        pipeline.drainCapture(through: sample)
    }

    func discardCapture() {
        pipeline.discardCapture()
    }

    func shutdown() {
        tearDown(logRelease: true)
    }

    private func tearDown(logRelease: Bool) {
        guard !isShutdown else { return }
        isShutdown = true
        if let deviceListObserver {
            AudioDevices.removeDeviceListListener(
                deviceListObserver,
                queue: deviceListQueue
            )
            self.deviceListObserver = nil
        }
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        if tapInstalled {
            input.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
        pipeline.discardCapture()
        if logRelease {
            FileHandle.standardError.write(
                Data("◌ mic released\n".utf8)
            )
        }
    }
    private static func applyPreferredDevice(
        id: AudioDeviceID,
        to input: AVAudioInputNode
    ) throws {
        guard let unit = input.audioUnit else {
            throw Recorder.CaptureError.preferredDeviceSelectionFailed(
                kAudioUnitErr_Uninitialized
            )
        }
        var deviceID = id
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw Recorder.CaptureError.preferredDeviceSelectionFailed(
                status
            )
        }
    }
}
