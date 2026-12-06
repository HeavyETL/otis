import AVFoundation
import AppKit
import Accelerate
import Foundation
import OtisObjC

struct DetectionAudio: Sendable {
    let startSample: Int
    let samples: [Float]
}

protocol RecordingSession: AnyObject {
    var isRunning: Bool { get }
    /// False once the pinned device no longer resolves to the device the
    /// session was built for.
    var isCurrent: Bool { get }
    /// Bluetooth inputs get a longer warm window; see
    /// `Fixed.micWarmWindowBluetooth`.
    var isBluetooth: Bool { get }
    /// True once the tap has received a buffer since the last `start()`.
    var hasDeliveredAudio: Bool { get }
    /// The bound input changed since the build (e.g. a Bluetooth rate
    /// flip). Its configuration notice may have fired before the recorder
    /// adopted the session, so the recorder asks instead of waiting.
    var isStale: Bool { get }
    var staleDescription: String { get }
    /// How long a healthy start may take to deliver its first buffer.
    var firstBufferDeadline: TimeInterval { get }
    /// Seconds of exact-zero input since `beginCapture()`, or nil once any
    /// nonzero sample arrived. Hardware-muted inputs such as a MacBook mic
    /// with the lid closed deliver zeros; real microphones carry noise.
    var zeroInputSeconds: Double? { get }
    /// Exact-zero input this long means the device is dead.
    var deadSignalWindow: TimeInterval { get }

    func start() throws
    func pause()
    func beginCapture()
    func finishCapture() -> [Float]
    func discardCapture()
    func detectionAudio() -> DetectionAudio
    func drainCapture(through sample: Int?) -> [Float]
    func shutdown()
}

extension RecordingSession {
    var staleDescription: String { "" }
    var zeroInputSeconds: Double? { nil }
    var deadSignalWindow: TimeInterval { Fixed.micDeadSignalWindow }
}

/// Not main-actor isolated: `Recorder.prepare()` builds on its build
/// executor so engine setup never blocks the menu bar or overlay.
typealias RecordingSessionFactory = (
    _ preferredDeviceUID: String?,
    _ levelHandler: ((Float) -> Void)?,
    _ onConfigurationChange: @escaping @MainActor () -> Void
) throws -> any RecordingSession

typealias RecordingBuildExecutor = (
    @escaping @Sendable () -> Void
) -> Void

/// Runs a cold build on the build queue and waits for it, so the build
/// starts only after pending teardowns and prepares release the device.
typealias RecordingBuildSync = (
    () throws -> any RecordingSession
) throws -> any RecordingSession

/// The audio thread reads the level handler while main may replace it;
/// sessions hold this forwarder so `onLevel` can be set after a build.
private final class LevelForwarder: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((Float) -> Void)?

    func set(_ handler: ((Float) -> Void)?) {
        lock.withLock { self.handler = handler }
    }

    func forward(_ level: Float) {
        lock.withLock { handler }?(level)
    }
}

/// Injectable so tests drive the first-buffer watchdog without sleeping.
typealias RecordingCheckScheduler = (
    _ delay: TimeInterval,
    _ check: @escaping @MainActor () -> Void
) -> Void

/// Hands sessions and factories across the build executor boundary. The
/// serial build queue plus generation checks keep each value on one
/// thread at a time.
private final class UncheckedBox<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// Serial so a retired session's teardown always finishes before the next
/// build binds the same device.
private let recordingBuildQueue = DispatchQueue(
    label: "otis.recording.build",
    qos: .userInitiated
)

/// Watches for the pinned mic to reappear after a failed prepare. The
/// install closure returns a cancel closure, or nil if installation failed.
struct RecordingDeviceWatcher {
    var install: (
        _ onChange: @escaping @Sendable () -> Void
    ) -> (() -> Void)?
    var isAvailable: (_ uid: String) -> Bool
    /// Every CoreAudio device, for logs when the pinned mic is missing.
    var describeDevices: () -> String = { "" }

    static let live = RecordingDeviceWatcher(
        install: { onChange in
            guard let block = AudioDevices.addDeviceListListener(
                queue: deviceWatchQueue,
                handler: onChange
            ) else { return nil }
            return {
                AudioDevices.removeDeviceListListener(
                    block,
                    queue: deviceWatchQueue
                )
            }
        },
        isAvailable: { AudioDevices.containsDevice(uid: $0) },
        describeDevices: { AudioDevices.describeAll() }
    )
}

private let deviceWatchQueue = DispatchQueue(
    label: "otis.recording.device-watch"
)

/// NSLock guard: the audio render thread writes samples
/// concurrently.
final class RecordingPipeline: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let levelHandler: ((Float) -> Void)?
    private var samples: [Float] = []
    private var baseSample = 0
    private var detectionSample = 0
    private var isCapturing = false
    private var heardSignal = false
    private var zeroSeconds = 0.0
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
        heardSignal = false
        zeroSeconds = 0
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
        if !heardSignal {
            if level > 0 {
                heardSignal = true
            } else {
                zeroSeconds += Double(buffer.frameLength)
                    / buffer.format.sampleRate
            }
        }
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

    var zeroInputSeconds: Double? {
        lock.withLock { heardSignal ? nil : zeroSeconds }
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
        case inputFormatUnstable
    }

    private enum State {
        case idle
        case prepared
        case recording
        case warm
    }

    var onLevel: ((Float) -> Void)? {
        didSet { levelForwarder.set(onLevel) }
    }
    /// Called after a recording is dropped because the input sent only
    /// exact zeros.
    var onDeadInput: (@MainActor () -> Void)?
    private let levelForwarder = LevelForwarder()
    private let buildSync: RecordingBuildSync
    private let onRecordingLoss: (@MainActor ([Float]) -> Void)?
    private let sessionFactory: RecordingSessionFactory
    private let buildExecutor: RecordingBuildExecutor
    private var pendingBuildGeneration: Int?
    private var state = State.idle
    private var session: (any RecordingSession)?
    private var preferredDeviceUID: String?
    private var warmTask: Task<Void, Never>?
    private let scheduleCheck: RecordingCheckScheduler
    /// Bumped on every schedule and stop, so a pending silence check
    /// belonging to an earlier press or session is a no-op.
    private var silenceCheckID = 0
    private(set) var generation = 0
    /// Re-prepares scheduled since the last successful prepare.
    private var prepareRetries = 0
    private var rebuildLimiter = MicRebuildLimiter(
        limit: Fixed.micAutoRebuildLimit,
        window: Fixed.micAutoRebuildWindow
    )
    private var rebuildsSuspendedLogged = false
    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?
    private let deviceWatcher: RecordingDeviceWatcher
    nonisolated(unsafe) private var cancelDeviceWatch: (() -> Void)?
    /// Bumped on every device-list change and watch stop, so only the
    /// latest recheck chain runs.
    private var deviceRecheckID = 0
    /// Last device dump logged for a missing pinned mic.
    private var lastMissingDevices: String?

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
        },
        buildExecutor: @escaping RecordingBuildExecutor = {
            recordingBuildQueue.async(execute: $0)
        },
        buildSync: @escaping RecordingBuildSync = {
            try recordingBuildQueue.sync(execute: $0)
        },
        scheduleCheck: @escaping RecordingCheckScheduler = { delay, check in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated { check() }
            }
        },
        deviceWatcher: RecordingDeviceWatcher = .live
    ) {
        self.onLevel = onLevel
        levelForwarder.set(onLevel)
        self.buildSync = buildSync
        self.onRecordingLoss = onRecordingLoss
        self.sessionFactory = sessionFactory
        self.buildExecutor = buildExecutor
        self.scheduleCheck = scheduleCheck
        self.deviceWatcher = deviceWatcher
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.rebuildPrepared(reason: "wake")
            }
        }
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter
                .removeObserver(wakeObserver)
        }
        cancelDeviceWatch?()
        // Dropping the last reference elsewhere could run session deinit on
        // an audio callback thread, where engine teardown can deadlock.
        if let session {
            let box = UncheckedBox(session)
            buildExecutor { box.value.shutdown() }
        }
    }

    /// Bluetooth mics are often not reconnected yet after wake, and nothing
    /// else retries, so the first press would pay a cold build.
    private func watchForPreferredDevice() {
        guard cancelDeviceWatch == nil else { return }
        cancelDeviceWatch = deviceWatcher.install { [weak self] in
            let deliver: @Sendable () -> Void = { [weak self] in
                MainActor.assumeIsolated {
                    self?.preferredDeviceListChanged()
                }
            }
            if Thread.isMainThread {
                deliver()
            } else {
                DispatchQueue.main.async(execute: deliver)
            }
        }
    }

    private func preferredDeviceListChanged() {
        deviceRecheckID += 1
        checkPreferredDevice(recheck: 0, id: deviceRecheckID)
    }

    private func checkPreferredDevice(recheck: Int, id: Int) {
        guard id == deviceRecheckID, cancelDeviceWatch != nil else { return }
        guard state == .idle else {
            Log.notice(.mic, "◌ mic device check skipped · state \(state)")
            return
        }
        if let uid = preferredDeviceUID, !deviceWatcher.isAvailable(uid) {
            if recheck == 0 {
                logMissingDevice(uid, context: "after device change")
            }
            guard recheck < Fixed.micDeviceRecheckLimit else {
                Log.notice(.mic, "◌ pinned mic still missing, rechecks done")
                return
            }
            scheduleCheck(Fixed.micDeviceRecheckDelay) { [weak self] in
                self?.checkPreferredDevice(recheck: recheck + 1, id: id)
            }
            return
        }
        // Already-building repeats are no-ops in prepare(); log only once.
        if pendingBuildGeneration == nil {
            Log.notice(.mic,
                "◌ pinned mic available, preparing (recheck \(recheck))")
        }
        prepare()
    }

    /// One reconnect posts several list changes with the same devices.
    private func logMissingDevice(_ uid: String, context: String) {
        let devices = deviceWatcher.describeDevices()
        guard devices != lastMissingDevices else { return }
        lastMissingDevices = devices
        Log.userText(.mic, "◌ pinned mic missing \(context) · ",
            "want \(uid) · have \(devices)")
    }

    private func stopDeviceWatch() {
        cancelDeviceWatch?()
        cancelDeviceWatch = nil
        deviceRecheckID += 1
        lastMissingDevices = nil
    }

    /// Builds the engine without starting it, off the main thread: a build
    /// takes 25 to 1850 ms and would freeze the menu bar and overlay.
    /// Building and tearing down interrupt Bluetooth playback, so pay that
    /// once here instead of on every key press. A stopped engine keeps the
    /// mic off.
    func prepare() {
        prepare(staleRetried: false)
    }

    private func prepare(staleRetried: Bool) {
        guard state == .idle, pendingBuildGeneration == nil else { return }
        generation += 1
        let buildGeneration = generation
        pendingBuildGeneration = buildGeneration
        let request = UncheckedBox((
            factory: sessionFactory,
            uid: preferredDeviceUID,
            level: levelHandler,
            onChange: configurationHandler(generation: buildGeneration)
        ))
        let started = Date()
        let executor = buildExecutor
        buildExecutor { [weak self] in
            let result: Result<any RecordingSession, Error> = Result {
                try request.value.factory(
                    request.value.uid,
                    request.value.level,
                    request.value.onChange
                )
            }
            let built = UncheckedBox(result)
            let deliver: @Sendable () -> Void = { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else {
                        // No owner will retire it; shut down off main so
                        // the last release never lands on a tap thread.
                        if case .success(let orphan) = built.value {
                            let box = UncheckedBox(orphan)
                            executor { box.value.shutdown() }
                        }
                        return
                    }
                    self.finishPrepare(
                        built.value,
                        generation: buildGeneration,
                        started: started,
                        staleRetried: staleRetried
                    )
                }
            }
            if Thread.isMainThread {
                deliver()
            } else {
                DispatchQueue.main.async(execute: deliver)
            }
        }
    }

    private func finishPrepare(
        _ result: Result<any RecordingSession, Error>,
        generation buildGeneration: Int,
        started: Date,
        staleRetried: Bool
    ) {
        if pendingBuildGeneration == buildGeneration {
            pendingBuildGeneration = nil
        }
        guard generation == buildGeneration, state == .idle else {
            if case .success(let stale) = result {
                retire(stale)
            }
            return
        }
        switch result {
        case .success(let built):
            // Its configuration notice was dropped while state was idle.
            // Rebuild once; a device still flapping after that is left to
            // the press, which goes cold on a stale session.
            if built.isStale, !staleRetried {
                Log.notice(.mic, "◌ mic changed during prepare, rebuilding")
                retire(built)
                prepare(staleRetried: true)
                return
            }
            session = built
            state = .prepared
            prepareRetries = 0
            stopDeviceWatch()
            let message = String(
                format: "◌ mic prepared in %.0fms (off-main)",
                Date().timeIntervalSince(started) * 1000
            )
            Log.notice(.mic, message)
        case .failure(let error):
            Log.error(.mic, "◌ mic prepare failed: \(error)")
            // Both clear up when the device list settles (a reconnecting
            // Bluetooth mic flaps its rate); other errors will not.
            switch error {
            case CaptureError.inputFormatUnstable:
                watchForPreferredDevice()
                schedulePrepareRetry()
            case CaptureError.preferredDeviceUnavailable:
                logMissingDevice(preferredDeviceUID ?? "default",
                    context: "on prepare")
                watchForPreferredDevice()
            default:
                stopDeviceWatch()
            }
        }
    }

    /// A flapping Bluetooth rate may never post a device-list change, so
    /// the watch alone could leave the next press to build cold.
    private func schedulePrepareRetry() {
        guard prepareRetries < Fixed.micPrepareRetryLimit else {
            Log.notice(.mic, "◌ mic prepare retries exhausted")
            return
        }
        prepareRetries += 1
        let expected = generation
        scheduleCheck(Fixed.micPrepareRetryDelay) { [weak self] in
            guard let self, self.generation == expected,
                  self.state == .idle, self.pendingBuildGeneration == nil
            else { return }
            Log.notice(.mic, "◌ mic prepare retry \(self.prepareRetries)")
            self.prepare()
        }
    }

    /// The rate can flip between the format read and installTap; one
    /// immediate rebuild usually lands on the settled rate.
    private func makeSessionRetryingUnstableFormat() throws
        -> any RecordingSession {
        do {
            return try makeSession()
        } catch CaptureError.inputFormatUnstable {
            Log.notice(.mic, "◌ mic format unstable, rebuilding cold once")
            return try makeSession()
        }
    }

    func start() throws {
        // A press is the user asking for audio; it may build once even
        // when automatic rebuilds are suspended, and re-arms them.
        resetAutoRebuilds()
        switch state {
        case .recording:
            return
        case .warm:
            if let session, session.isRunning {
                cancelWarmTask()
                session.beginCapture()
                state = .recording
                Log.notice(.mic, "timing: mic warm start")
                // The lid can close during the warm window.
                scheduleSilenceCheck(retried: false)
                return
            }
            invalidateSession(discard: true)
        case .prepared:
            if let session, session.isCurrent, !session.isStale {
                let started = Date()
                do {
                    try session.start()
                    session.beginCapture()
                    state = .recording
                    let message = String(
                        format: "timing: mic prepared start in %.0fms",
                        Date().timeIntervalSince(started) * 1000
                    )
                    Log.notice(.mic, message)
                    scheduleSilenceCheck(retried: false)
                    return
                } catch {
                    Log.error(.mic, "◌ prepared mic failed to start: \(error)")
                }
            } else if let session {
                Log.notice(.mic,
                    "◌ prepared mic rejected · current \(session.isCurrent)"
                        + " · stale \(session.isStale)"
                        + " · \(session.staleDescription)"
                )
            }
            invalidateSession(discard: true)
        case .idle:
            cancelWarmTask()
            if pendingBuildGeneration != nil {
                // Waiting would stall the press for an unknown time; the
                // cold build below bumps generation, so the late result
                // is shut down instead of adopted.
                pendingBuildGeneration = nil
                Log.notice(.mic, "◌ mic prepare still pending, building cold")
            }
        }

        // A cold build waits behind queued teardowns and prepares on main;
        // with the device gone it can block for seconds only to fail.
        if let uid = preferredDeviceUID, !deviceWatcher.isAvailable(uid) {
            Log.notice(.mic, "◌ pinned mic missing, press skipped build")
            watchForPreferredDevice()
            throw CaptureError.preferredDeviceUnavailable
        }

        let createStarted = Date()
        do {
            let newSession = try makeSessionRetryingUnstableFormat()
            session = newSession
            stopDeviceWatch()
            try newSession.start()
            let message = String(
                format: "timing: mic cold start in %.0fms",
                Date().timeIntervalSince(createStarted) * 1000
            )
            Log.notice(.mic, message)
            newSession.beginCapture()
            state = .recording
            scheduleSilenceCheck(retried: false)
        } catch {
            session?.shutdown()
            session = nil
            state = .idle
            throw error
        }
    }

    /// An engine prepared before a Bluetooth input flipped to its call-mode
    /// rate can start without error yet never deliver a buffer or post a
    /// configuration change. Nothing else would notice, so the press
    /// would silently record nothing.
    private func scheduleSilenceCheck(retried: Bool) {
        silenceCheckID += 1
        let checkID = silenceCheckID
        let delay = session?.firstBufferDeadline
            ?? Fixed.micFirstBufferTimeout
        scheduleCheck(delay) { [weak self] in
            self?.handleSilenceCheck(id: checkID, retried: retried)
        }
    }

    /// Low-rate Bluetooth taps fill a buffer slowly (4096 frames take
    /// 512 ms at 8 kHz), so allow two buffers before calling it silent.
    nonisolated static func firstBufferDeadline(
        tapFrames: AVAudioFrameCount,
        sampleRate: Double
    ) -> TimeInterval {
        guard sampleRate > 0 else { return Fixed.micFirstBufferTimeout }
        return max(
            Fixed.micFirstBufferTimeout,
            2 * Double(tapFrames) / sampleRate
        )
    }

    private func handleSilenceCheck(id: Int, retried: Bool) {
        guard id == silenceCheckID, state == .recording, let session
        else { return }
        if session.hasDeliveredAudio {
            checkForDeadSignal(session, attempt: 0)
            return
        }
        // One rebuild per press: a device that stays silent after a fresh
        // build will not be fixed by looping, and each build glitches
        // Bluetooth playback.
        guard !retried else {
            Log.error(.mic, "◌ mic still silent after rebuild")
            return
        }
        Log.notice(.mic, "◌ mic silent after start, rebuilding")
        session.discardCapture()
        self.session = nil
        retire(session)
        // Cold build while the press is live: waiting for an async prepare
        // would lose more audio than the build stall costs.
        do {
            let newSession = try makeSession()
            self.session = newSession
            try newSession.start()
            newSession.beginCapture()
            scheduleSilenceCheck(retried: true)
        } catch {
            self.session?.shutdown()
            self.session = nil
            state = .idle
            Log.error(.mic, "◌ mic rebuild after silence failed: \(error)")
            // Without this the controller stays in recording with no mic.
            onRecordingLoss?([])
            prepare()
        }
    }

    private func checkForDeadSignal(
        _ session: any RecordingSession,
        attempt: Int
    ) {
        guard let zeros = session.zeroInputSeconds else { return }
        if zeros >= session.deadSignalWindow {
            Log.error(.mic, String(
                format: "◌ mic sent %.2fs of exact zeros, recording dropped",
                zeros
            ))
            // A fresh build reads the same zeros; the next press builds
            // cold instead of reusing this session warm.
            invalidateSession(discard: true)
            onDeadInput?()
            return
        }
        // Buffers that stop arriving would otherwise recheck forever.
        guard attempt < Fixed.micDeadSignalChecks else { return }
        silenceCheckID += 1
        let checkID = silenceCheckID
        scheduleCheck(session.deadSignalWindow) { [weak self] in
            guard let self, checkID == self.silenceCheckID,
                  self.state == .recording, let current = self.session
            else { return }
            self.checkForDeadSignal(current, attempt: attempt + 1)
        }
    }

    /// Builds through `buildSync`, which blocks main behind any queued
    /// teardown or in-flight prepare. Accepted: the press is already cold,
    /// and binding the device twice can flip a Bluetooth rate mid-build
    /// and crash in installTap.
    private func makeSession() throws -> any RecordingSession {
        generation += 1
        let factory = sessionFactory
        let uid = preferredDeviceUID
        let level = levelHandler
        let onChange = configurationHandler(generation: generation)
        return try buildSync { try factory(uid, level, onChange) }
    }

    private var levelHandler: (Float) -> Void {
        { [levelForwarder] level in levelForwarder.forward(level) }
    }

    private func configurationHandler(
        generation sessionGeneration: Int
    ) -> @MainActor () -> Void {
        { [weak self] in
            self?.handleConfigurationChange(generation: sessionGeneration)
        }
    }

    /// Teardown costs as much as a build, so it runs on the build
    /// executor; serial ordering finishes it before the next build.
    private func retire(_ retired: any RecordingSession) {
        let box = UncheckedBox(retired)
        buildExecutor { box.value.shutdown() }
    }

    @discardableResult
    func stop() -> [Float] {
        guard state == .recording, let session else { return [] }
        let captured = session.finishCapture()
        silenceCheckID += 1
        // A press shorter than the first-buffer deadline cancels the
        // silence check, so a dead engine would otherwise be reused warm
        // and record nothing on every press until the warm window ends.
        guard session.hasDeliveredAudio else {
            Log.notice(.mic, "◌ mic never delivered audio, rebuilding")
            invalidateSession(discard: false)
            prepare()
            return captured
        }
        // A release before the timed check would otherwise keep a dead
        // session warm and transcribe its zeros on every short press.
        if let zeros = session.zeroInputSeconds,
           zeros >= session.deadSignalWindow {
            Log.error(.mic, String(
                format: "◌ mic sent %.2fs of exact zeros, recording dropped",
                zeros
            ))
            invalidateSession(discard: false)
            onDeadInput?()
            return []
        }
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
        resetAutoRebuilds()
        stopDeviceWatch()
        if state == .recording {
            Log.notice(.mic, "◌ mic changed mid-recording, capture dropped")
        }
        invalidateSession(discard: state == .recording)
        prepare()
    }

    func handleWarmExpiration(generation expectedGeneration: Int) {
        // Warm restart reuses the session without incrementing
        // generation, so generation alone cannot distinguish
        // "still warm" from "recording again."
        guard generation == expectedGeneration, state == .warm else {
            return
        }
        cancelWarmTask()
        // Once a Bluetooth mic has started, the device sits at its call-mode
        // rate; an engine prepared at the idle rate can start silent. Paying
        // one rebuild and playback glitch per warm expiry beats a dead press.
        if session?.isBluetooth == true {
            rebuildPrepared(reason: "bluetooth warm expired")
            return
        }
        session?.pause()
        state = .prepared
    }

    /// A stopped engine can go stale across sleep without a configuration
    /// notification; rebuilding keeps the next press on the fast path.
    private func rebuildPrepared(reason: String) {
        guard state == .prepared || state == .idle || state == .warm
        else { return }
        Log.notice(.mic, "◌ mic rebuild: \(reason)")
        invalidateSession(discard: false)
        prepareIfRebuildAllowed()
    }

    /// A device that changes state whenever an engine opens it (Bluetooth
    /// switching to call mode) can turn every automatic rebuild into the
    /// trigger for the next one, which once wedged coreaudiod. Past the
    /// limit the mic stays unbuilt and the next press builds it cold.
    private func prepareIfRebuildAllowed() {
        guard rebuildLimiter.allow(now: Date()) else {
            if !rebuildsSuspendedLogged {
                rebuildsSuspendedLogged = true
                Log.error(.mic, "◌ mic rebuilds suspended after"
                    + " \(Fixed.micAutoRebuildLimit) in"
                    + " \(Int(Fixed.micAutoRebuildWindow))s,"
                    + " next press builds cold")
            }
            return
        }
        prepare()
    }

    private func resetAutoRebuilds() {
        rebuildLimiter.reset()
        rebuildsSuspendedLogged = false
    }

    private func handleConfigurationChange(generation expected: Int) {
        guard generation == expected, state != .idle else { return }

        let wasRecording = state == .recording
        let deviceName = AVCaptureDevice.default(for: .audio)?
            .localizedName ?? "unknown"
        if wasRecording {
            Log.notice(.mic, "◌ audio device changed to \(deviceName),"
                + " capture dropped")
        } else {
            Log.notice(.mic, "◌ audio device changed to \(deviceName)")
        }

        let captured: [Float]
        if wasRecording, let session {
            generation += 1
            cancelWarmTask()
            captured = session.finishCapture()
            self.session = nil
            retire(session)
            state = .idle
        } else {
            invalidateSession(discard: true)
            captured = []
        }
        if wasRecording {
            onRecordingLoss?(captured)
        }
        prepareIfRebuildAllowed()
    }

    private func invalidateSession(discard: Bool) {
        generation += 1
        pendingBuildGeneration = nil
        cancelWarmTask()
        silenceCheckID += 1
        if let session {
            if discard {
                session.discardCapture()
            }
            self.session = nil
            retire(session)
        }
        state = .idle
    }

    nonisolated static func warmWindow(
        for session: (any RecordingSession)?
    ) -> TimeInterval {
        session?.isBluetooth == true
            ? Fixed.micWarmWindowBluetooth
            : Fixed.micWarmWindow
    }

    /// The tap must use the hardware rate; AVAudioEngine raises an
    /// uncatchable ObjC exception otherwise. After a Bluetooth input
    /// enters call mode the node's output format can stay at the idle rate
    /// for the engine's lifetime and the hardware format lags the device,
    /// so tap at the hardware format once it agrees with the device's own
    /// rate; a tap at a stale rate starts cleanly and receives nothing.
    nonisolated static func tapFormat(
        hardware: AVAudioFormat,
        deviceRate: Double?
    ) -> AVAudioFormat? {
        guard hardware.sampleRate > 0, hardware.channelCount > 0
        else { return nil }
        if let deviceRate, deviceRate != hardware.sampleRate { return nil }
        return hardware
    }

    private func scheduleWarmExpiration(generation: Int) {
        cancelWarmTask()
        let window = Self.warmWindow(for: session)
        warmTask = Task { [weak self] in
            let nanoseconds = UInt64(window * 1_000_000_000)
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
    /// Guarded by settledLock: written from build queue, main and deinit,
    /// read on main and deviceListQueue.
    private var _isShutdown = false
    private var isShutdown: Bool { settledLock.withLock { _isShutdown } }
    private let settledLock = NSLock()
    private var _settled = false
    private var _lossSent = false
    private var startedAt = Date()
    private var startedHostTime: UInt64 = 0
    private var readyPending = false
    private static let tapFrames: AVAudioFrameCount = 4096
    private var builtSignature: InputSignature?
    let isBluetooth: Bool
    let firstBufferDeadline: TimeInterval
    let deadSignalWindow: TimeInterval

    var isStale: Bool {
        !isShutdown && Self.signature(of: input) != builtSignature
    }

    var staleDescription: String {
        let now = Self.signature(of: input)
        let built = builtSignature.map(Self.describe) ?? "none"
        return "built \(built) now \(Self.describe(now))"
    }

    var hasDeliveredAudio: Bool {
        settledLock.withLock { !readyPending }
    }

    var zeroInputSeconds: Double? {
        pipeline.zeroInputSeconds
    }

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
            Self.probeBluetooth("before bind", preferredDeviceID)
            try Self.applyPreferredDevice(
                id: preferredDeviceID,
                to: input
            )
        }
        Self.probeBluetooth("bound", input)
        engine.prepare()
        Self.probeBluetooth("engine.prepare", input)
        // Bluetooth inputs flip between idle and call-mode rates while we
        // build; installTap with a stale rate throws an ObjC exception
        // Swift cannot catch. Re-reading right before the tap narrows the
        // window but cannot close it. Sleeping is fine: every build, cold
        // ones included, runs on the serial build queue, never main.
        var tapFormat: AVAudioFormat?
        for attempt in 0..<4 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.02) }
            tapFormat = Recorder.tapFormat(
                hardware: input.inputFormat(forBus: 0),
                deviceRate: AudioDevices.nominalSampleRate(
                    Self.signature(of: input).device
                )
            )
            if tapFormat != nil { break }
        }
        let pinnedID = inputSelection.preferredDeviceID
        guard let inputFormat = tapFormat else {
            Log.error(.mic, "◌ mic format unstable · "
                + Self.describeBuild(input, pinned: pinnedID))
            throw Recorder.CaptureError.inputFormatUnstable
        }
        Log.notice(.mic, "◌ mic build · "
            + Self.describeBuild(input, pinned: pinnedID))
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
        // Read after the stable format so the signature matches what the
        // tap binds; the tap closure captures self, so set lets first.
        let signature = Self.signature(of: input)
        isBluetooth = Self.isBluetooth(device: signature.device)
        firstBufferDeadline = isBluetooth
            ? Fixed.micFirstBufferTimeoutBluetooth
            : Recorder.firstBufferDeadline(
                tapFrames: Self.tapFrames,
                sampleRate: inputFormat.sampleRate
            )
        // System Default binds a per-process aggregate that hides the
        // transport, so check the real default for Bluetooth startup
        // silence before trusting a short zero run.
        let carriesBluetooth = isBluetooth
            || (pinnedID == nil && AudioDevices.defaultInputIsBluetooth())
        deadSignalWindow = carriesBluetooth
            ? Fixed.micDeadSignalWindowBluetooth
            : Fixed.micDeadSignalWindow
        builtSignature = signature
        if let pinnedID, signature.device != pinnedID {
            Log.error(.mic, "◌ pinned mic not bound · "
                + Self.describeBuild(input, pinned: pinnedID))
        }

        // Only the call goes in the block: an ObjC exception unwinds Swift
        // frames without their ARC releases, so keep the leak bounded.
        do {
            try OTSObjC.catchException {
                input.installTap(
                    onBus: 0,
                    bufferSize: Self.tapFrames,
                    format: inputFormat
                ) { [weak self] buffer, when in
                    self?.logReady(buffer, when)
                    pipeline.consume(buffer)
                }
            }
        } catch {
            let info = (error as NSError).userInfo
            let name = info["OTSExceptionName"] as? String ?? "?"
            let reason = info["OTSExceptionReason"] as? String ?? "?"
            Log.error(.mic, "◌ installTap raised \(name): \(reason)")
            // The rate moved under us; never reuse this engine.
            tearDown(logRelease: false)
            throw Recorder.CaptureError.inputFormatUnstable
        }
        tapInstalled = true
        Self.probeBluetooth("tap installed", input)
        // A rate flip can land after the build returns; sample it later too.
        let probedDevice = Self.signature(of: input).device
        for delay in [0.3, 1.0] {
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + delay
            ) {
                Self.probeBluetooth("built +\(delay)s", probedDevice)
            }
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
            let signature = Self.signature(of: self.input)
            let message = String(
                format: "◌ engine config change · settled %d · running %d"
                    + " · %@",
                settled ? 1 : 0, self.engine.isRunning ? 1 : 0,
                Self.describe(signature)
            )
            Log.notice(.mic, message)
            if let pinned = self.inputSelection.preferredDeviceID,
               signature.device != pinned {
                Log.error(.mic, "◌ pinned mic not bound · "
                    + Self.describeBuild(self.input, pinned: pinned))
            }
            guard settled else { return }
            // Opening a Bluetooth input flips it to its call-mode rate and
            // releasing it flips it back, so a stopped engine sees rate
            // changes caused by its own build; rebuilding on those loops.
            // A press rejects the stale-rate session and builds once.
            if !MicRebuildPolicy.shouldRebuild(
                built: self.builtSignature,
                current: Self.signature(of: self.input),
                engineRunning: self.engine.isRunning
            ) {
                return
            }
            Task { @MainActor in
                onConfigurationChange()
            }
        }
        settledLock.withLock { _settled = true }
    }

    private typealias InputSignature = MicInputSignature

    private static func describe(_ signature: InputSignature) -> String {
        String(
            format: "device %u %@ @ %.0f Hz x%u",
            signature.device, AudioDevices.label(signature.device),
            signature.sampleRate, signature.channels
        )
    }

    /// The engine's output format can differ from the hardware format and
    /// AVAudioEngine can rebind a pinned input to the default device, so
    /// both formats and the requested device are logged for every input.
    private static func describeBuild(
        _ input: AVAudioInputNode,
        pinned: AudioDeviceID?
    ) -> String {
        let device = signature(of: input).device
        let hardware = input.inputFormat(forBus: 0)
        let output = input.outputFormat(forBus: 0)
        return String(
            format: "device %u %@ · %@ · hw %.0f Hz x%u · out %.0f Hz x%u"
                + " · pinned %@",
            device, AudioDevices.label(device), AudioDevices.probe(device),
            hardware.sampleRate, hardware.channelCount,
            output.sampleRate, output.channelCount,
            pinned.map { "\($0) \(AudioDevices.label($0))" } ?? "none"
        )
    }

    private static func signature(of input: AVAudioInputNode) -> InputSignature {
        var device = AudioDeviceID(0)
        if let unit = input.audioUnit {
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            AudioUnitGetProperty(
                unit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &device,
                &size
            )
        }
        let format = input.inputFormat(forBus: 0)
        return InputSignature(
            device: device,
            sampleRate: format.sampleRate,
            channels: format.channelCount
        )
    }

    private static func isBluetooth(device: AudioDeviceID) -> Bool {
        guard device != 0 else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(
            device, &address, 0, nil, &size, &transport
        )
        return status == noErr
            && (transport == kAudioDeviceTransportTypeBluetooth
                || transport == kAudioDeviceTransportTypeBluetoothLE)
    }

    var isCurrent: Bool {
        !isShutdown && inputSelection.isCurrent()
    }

    /// Starting the engine posts its own configuration notification, which
    /// must not be mistaken for a device change until audio flows.
    func start() throws {
        settledLock.withLock {
            _settled = false
            startedAt = Date()
            startedHostTime = mach_absolute_time()
            readyPending = true
        }
        do {
            try engine.start()
            Self.probeBluetooth("engine.start", input)
        } catch {
            settledLock.withLock { _settled = true }
            throw Recorder.CaptureError.engineStartFailed(error)
        }
    }

    func pause() {
        engine.stop()
        Self.probeBluetooth("engine.stop", input)
    }

    /// Diagnostic: hardware timestamp of the first buffer relative to
    /// `start()` shows how long the device took to deliver audio.
    private func logReady(_ buffer: AVAudioPCMBuffer, _ when: AVAudioTime) {
        let snapshot: (Date, UInt64)? = settledLock.withLock {
            guard readyPending else { return nil }
            readyPending = false
            _settled = true
            return (startedAt, startedHostTime)
        }
        guard let (startedAt, startedHostTime) = snapshot else { return }
        let captureMs = when.isHostTimeValid
            ? (AVAudioTime.seconds(forHostTime: when.hostTime)
                - AVAudioTime.seconds(forHostTime: startedHostTime)) * 1000
            : .nan
        let message = String(
            format: "◌ mic ready in %.0fms · audio starts %.0fms"
                + " · %d frames @ %.0f Hz",
            Date().timeIntervalSince(startedAt) * 1000,
            captureMs, Int(buffer.frameLength), buffer.format.sampleRate
        )
        Log.notice(.mic, message)
    }

    deinit {
        // Deinit can run on a tap or CoreAudio thread after a weak-self
        // promotion; removing the tap or stopping the engine there can
        // deadlock, so hand the parts to the build queue instead.
        guard settledLock.withLock({
            let first = !_isShutdown
            _isShutdown = true
            return first
        }) else { return }
        let parts = UncheckedBox((
            engine: engine,
            input: input,
            pipeline: pipeline,
            configurationObserver: configurationObserver,
            deviceListObserver: deviceListObserver,
            deviceListQueue: deviceListQueue,
            tapInstalled: tapInstalled
        ))
        recordingBuildQueue.async {
            let p = parts.value
            Self.release(
                engine: p.engine,
                input: p.input,
                pipeline: p.pipeline,
                configurationObserver: p.configurationObserver,
                deviceListObserver: p.deviceListObserver,
                deviceListQueue: p.deviceListQueue,
                tapInstalled: p.tapInstalled,
                logRelease: true
            )
        }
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
        let device = Self.signature(of: input).device
        Self.probeBluetooth("before teardown", device)
        tearDown(logRelease: true)
        Self.probeBluetooth("after teardown", device)
    }

    /// Experiment: which build stage flips a Bluetooth input into its
    /// call-mode rate. Logs only for Bluetooth devices.
    private static func probeBluetooth(
        _ stage: String,
        _ input: AVAudioInputNode
    ) {
        probeBluetooth(stage, signature(of: input).device)
    }

    private static func probeBluetooth(
        _ stage: String,
        _ device: AudioDeviceID
    ) {
        guard isBluetooth(device: device) else { return }
        Log.notice(.mic, "◌ bt probe · \(stage) · device \(device) · "
            + AudioDevices.probe(device))
    }

    private func tearDown(logRelease: Bool) {
        // Check-and-set under the lock so concurrent callers tear down once.
        guard settledLock.withLock({
            let first = !_isShutdown
            _isShutdown = true
            return first
        }) else { return }
        let deviceListObserver = self.deviceListObserver
        let configurationObserver = self.configurationObserver
        let tapInstalled = self.tapInstalled
        self.deviceListObserver = nil
        self.configurationObserver = nil
        self.tapInstalled = false
        Self.release(
            engine: engine,
            input: input,
            pipeline: pipeline,
            configurationObserver: configurationObserver,
            deviceListObserver: deviceListObserver,
            deviceListQueue: deviceListQueue,
            tapInstalled: tapInstalled,
            logRelease: logRelease
        )
    }

    private static func release(
        engine: AVAudioEngine,
        input: AVAudioInputNode,
        pipeline: RecordingPipeline,
        configurationObserver: NSObjectProtocol?,
        deviceListObserver: AudioObjectPropertyListenerBlock?,
        deviceListQueue: DispatchQueue,
        tapInstalled: Bool,
        logRelease: Bool
    ) {
        if let deviceListObserver {
            AudioDevices.removeDeviceListListener(
                deviceListObserver,
                queue: deviceListQueue
            )
        }
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        if tapInstalled {
            input.removeTap(onBus: 0)
        }
        engine.stop()
        pipeline.discardCapture()
        if logRelease {
            Log.notice(.mic, "◌ mic released")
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

struct MicInputSignature: Equatable {
    let device: AudioDeviceID
    let sampleRate: Double
    let channels: AVAudioChannelCount
}

enum MicRebuildPolicy {
    /// A running engine must follow any change or capture breaks. A
    /// stopped engine changing only its rate is usually its own doing
    /// (Bluetooth entering call mode on open), and the press-time stale
    /// check already rebuilds it, so rebuilding here would only loop.
    static func shouldRebuild(
        built: MicInputSignature?,
        current: MicInputSignature,
        engineRunning: Bool
    ) -> Bool {
        guard !engineRunning, let built else { return true }
        return built.device != current.device
            || built.channels != current.channels
    }
}

/// Each automatic rebuild glitches Bluetooth playback and churns
/// coreaudiod, so a device that keeps triggering them gets cut off.
struct MicRebuildLimiter {
    let limit: Int
    let window: TimeInterval
    private var recent: [Date] = []

    init(limit: Int, window: TimeInterval) {
        self.limit = limit
        self.window = window
    }

    mutating func allow(now: Date) -> Bool {
        recent.removeAll { now.timeIntervalSince($0) >= window }
        guard recent.count < limit else { return false }
        recent.append(now)
        return true
    }

    mutating func reset() {
        recent.removeAll()
    }
}
