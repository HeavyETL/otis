import AppKit
import Foundation

struct DictationGestureState {
    private(set) var hasActiveCapture = false
    private(set) var pressedAt: Date?
    private(set) var toggleActive = false
    private(set) var ignoredRelease = false

    enum ReleaseAction: Equatable {
        case ignored
        case stopToggle
        case toggleOn
        case finishHold
    }

    mutating func press(at date: Date) {
        ignoredRelease = false
        pressedAt = date
        hasActiveCapture = true
    }

    mutating func release(
        at date: Date,
        tapThreshold: TimeInterval
    ) -> ReleaseAction {
        if ignoredRelease {
            ignoredRelease = false
            return .ignored
        }
        if toggleActive {
            toggleActive = false
            self.pressedAt = nil
            hasActiveCapture = false
            return .stopToggle
        }
        guard let pressedAt else { return .ignored }
        let duration = date.timeIntervalSince(pressedAt)
        self.pressedAt = nil
        hasActiveCapture = false
        if duration < tapThreshold {
            toggleActive = true
            hasActiveCapture = true
            return .toggleOn
        }
        return .finishHold
    }
    mutating func recordingLost() {
        let wasHeld = pressedAt != nil
        toggleActive = false
        pressedAt = nil
        hasActiveCapture = false
        ignoredRelease = wasHeld
    }
    mutating func finalizedManually() {
        let wasHeld = pressedAt != nil
        toggleActive = false
        pressedAt = nil
        hasActiveCapture = false
        ignoredRelease = wasHeld
    }
}

/// Sole stateful component of the daemon. Owns the recording
/// lifecycle, transcription dispatch, text injection queue,
/// and settings. @MainActor isolation replaces the lock boxes;
/// hotkey callbacks already arrive on main so the hot path has
/// no actor hops.
@MainActor
final class DictationController {
    struct Dependencies {
        var defaults: UserDefaults = .standard
        var now: () -> Date = Date.init
        var makeCapture: @MainActor (
            @escaping @MainActor ([Float]) -> Void
        ) -> Recorder = { Recorder(onRecordingLoss: $0) }
        var transcribe: @Sendable (
            MLXTranscriber, [Float]
        ) async throws -> String = { transcriber, samples in
            try await transcriber.transcribe(samples)
        }
        var inject: (String) -> TextInjector.InjectionResult =
            TextInjector.inject
        var pressReturn: () -> Void = TextInjector.pressReturn
        var pressEscape: () -> Void = TextInjector.pressEscape
        var beep: () -> Void = NSSound.beep
        var notify: (SystemNotice) -> Void = SystemNotifier.post
        var observeSwitchToSystemDefault:
            (@escaping @MainActor () -> Void) -> Void =
            SystemNotifier.observeSwitchToSystemDefault
        var inputStatus: (String?) -> MicInputStatus? =
            AudioDevices.inputStatus(pinnedUID:)
        var waitForSilenceCheck: () async throws -> Void = {
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    private(set) var state: DaemonState = .idle {
        didSet { pushState() }
    }
    private var mode: DictationMode
    private let modelLifecycle: ModelLifecycle
    // MARK: - Toggle mode

    private var generation = 0

    private var gesture = DictationGestureState()
    private var detectionGeneration = 0
    private var speechDetector: StreamingSpeechDetector?
    private var silenceCheckTask: Task<Void, Never>?

    // MARK: - Components

    private let monitor: KeybindingListener
    private let capture: Recorder
    private let overlay: DictationOverlay?
    private let menuBar: MenuBar?
    private let dependencies: Dependencies
    private let microphones: MicrophoneSelection
    private let history: TranscriptHistory
    var preferencesModel: PreferencesModel?
    var onOpenPreferences: ((PreferencesDestination) -> Void)?
    private let onPermissionLost: (OnboardingModel.Page) -> Void

    // MARK: - Injection queue

    private struct InjectionJob {
        let generation: Int
        let mode: DictationMode
        let transcription: Task<String, Error>
        let started: Date
    }

    private var injectionContinuation:
        AsyncStream<InjectionJob>.Continuation?
    private var injectionConsumer: Task<Void, Never>?
    init(
        modelLifecycle: ModelLifecycle,
        menuBar: MenuBar?,
        source: KeybindingListener.KeyBinding,
        modeSwitch: KeybindingListener.KeyBinding,
        mode: DictationMode,
        microphones: MicrophoneSelection,
        history: TranscriptHistory,
        onPermissionLost: @escaping (OnboardingModel.Page) -> Void,
        makeOverlay: @MainActor () -> DictationOverlay? = {
            DictationOverlay()
        },
        dependencies: Dependencies = Dependencies()
    ) throws {
        self.modelLifecycle = modelLifecycle
        self.menuBar = menuBar
        self.microphones = microphones
        self.history = history
        self.onPermissionLost = onPermissionLost
        self.mode = mode
        self.dependencies = dependencies

        self.monitor = KeybindingListener(
            source: source,
            modeSwitch: modeSwitch
        )
        self.overlay = makeOverlay()
        var recordingLoss: (@MainActor ([Float]) -> Void)?
        self.capture = dependencies.makeCapture { samples in
            recordingLoss?(samples)
        }
        recordingLoss = { [weak self] samples in
            self?.handleUnexpectedRecordingLoss(samples)
        }
        capture.onDeadInput = { [weak self] in
            self?.handleDeadInput()
        }
        let overlayRef = self.overlay
        capture.onLevel = { level in
            overlayRef?.pushLevel(level)
        }
        capture.setPreferredDevice(uid: microphones.snapshot.selectedUID)

        startInjectionConsumer()
        monitor.onEvent = { [weak self] event in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.handleHotkeyEvent(event)
            }
        }
        monitor.onFailure = { [weak self] error in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.handleListenerFailure(error)
            }
        }
        self.overlay?.onDismiss = { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.stopToggleMode()
            }
        }
        menuBar?.onAction = { [weak self] action in
            self?.handle(action)
        }
        dependencies.observeSwitchToSystemDefault { [weak self] in
            self?.handle(.micChanged(uid: nil, name: nil))
        }
        modelLifecycle.onPhase = { [weak self] phase in
            self?.applyModelPhase(phase)
        }
        if let menuBar, menuBar.mode != mode {
            applyMode(menuBar.mode)
        }
        pushState()

        let modelID = modelLifecycle.snapshot.selectedModelID ?? "unknown"
        let msg = "listening on"
            + " \(source.menuTitle)"
            + " · model: \(modelID)"
        Log.notice(.startup, msg)
    }

    func stop() {
        microphones.isSelectionEnabled = false
        monitor.stop()
        _ = capture.stop()
        stopSilenceMonitoring()
        injectionContinuation?.finish()
        injectionContinuation = nil
        overlay?.hide()
        gesture.finalizedManually()
    }

    /// Waits for the finished insertion stream to drain during shutdown.
    func waitForPendingInjections() async {
        await injectionConsumer?.value
    }

    func handle(_ action: SettingsAction) {
        switch action {
        case .openSetup:
            onPermissionLost(.welcome)
        case .openPreferences(let destination):
            onOpenPreferences?(destination)
        case .sourceChanged(let source):
            monitor.setSource(source)
            menuBar?.setRecordingBinding(source)
            preferencesModel?.apply(
                recordingBinding: source
            )
            if let data = try? PropertyListEncoder()
                .encode(source) {
                dependencies.defaults.set(
                    data,
                    forKey: "recordingBinding"
                )
            }
        case .modeSwitchChanged(let ms):
            monitor.setModeSwitch(ms)
            menuBar?.setModeSwitch(ms)
            preferencesModel?.apply(
                modeSwitchBinding: ms
            )
            if let data = try? PropertyListEncoder()
                .encode(ms) {
                dependencies.defaults.set(
                    data,
                    forKey: "modeSwitchBinding"
                )
            }
        case .micChanged(let uid, let name):
            if gesture.hasActiveCapture {
                finishActiveCapture()
            }
            capture.setPreferredDevice(uid: uid)
            microphones.apply(uid: uid, name: name)
            if let uid {
                dependencies.defaults.set(
                    uid,
                    forKey: "micDeviceUID"
                )
                dependencies.defaults.set(
                    name,
                    forKey: "micDeviceName"
                )
            } else {
                dependencies.defaults
                    .removeObject(
                        forKey: "micDeviceUID"
                    )
                dependencies.defaults
                    .removeObject(
                        forKey: "micDeviceName"
                    )
            }
            Log.notice(.mic, "⇄ mic: " + (name ?? "system default"))
        case .modelChanged(let model):
            modelLifecycle.select(model)
        case .modeChanged(let mode):
            applyMode(mode)
        }
    }

    // MARK: - State adapter

    private func pushState() {
        switch state {
        case .idle:
            menuBar?.setRecording(false)
        case .recording:
            overlay?.show(.recording)
            menuBar?.setRecording(
                true, toggle: gesture.toggleActive
            )
        case .transcribing:
            overlay?.show(.transcribing)
            menuBar?.setTranscribing()
        case .loadingModel(let name):
            menuBar?.setLoadingModel(name)
        case .downloading(_, _, let done, let total, let stage):
            // The downloads card in the menu shows the name and progress;
            // the state row keeps reporting dictation availability.
            menuBar?.setDownloadBadge(done: done, total: total, stage: stage)
            menuBar?.setRecording(false)
        case .downloadFailed(let name):
            menuBar?.setDownloadFailed(name)
        case .permissionLost(let permission):
            menuBar?.setPermissionLost(permission)
        }
    }

    private func applyModelPhase(_ phase: ModelLifecycle.Phase) {
        switch phase {
        case .idle:
            enforceModeSupport()
            menuBar?.clearDownloadBadge()
            if case .permissionLost = state { return }
            guard !gesture.hasActiveCapture,
                  state != .transcribing else { return }
            state = .idle
        case .loading(let model):
            if case .permissionLost = state { return }
            guard !gesture.hasActiveCapture,
                  state != .transcribing else { return }
            state = .loadingModel(model.displayName)
            Log.notice(.model, "⇄ model: loading \(model.id)")
        case .downloading(let model, let file, let done, let total, let stage):
            menuBar?.setDownloadBadge(done: done, total: total, stage: stage)
            if case .permissionLost = state { return }
            guard !gesture.hasActiveCapture,
                  state != .transcribing else { return }
            state = .downloading(
                model.displayName,
                file: file,
                done: done,
                total: total,
                stage: stage
            )
        case .failed(let model, let message):
            Log.error(.model, "model load failed: \(message)")
            menuBar?.clearDownloadBadge()
            if case .permissionLost = state { return }
            guard !gesture.hasActiveCapture,
                  state != .transcribing else { return }
            state = .downloadFailed(model.displayName)
        }
    }

    private func applyMode(
        _ mode: DictationMode
    ) {
        self.mode = mode
        overlay?.setMode(mode)
        menuBar?.setMode(mode)
        preferencesModel?.apply(mode: mode)
        dependencies.defaults.set(
            mode.rawValue,
            forKey: "dictationMode"
        )
        Log.notice(.ui, "⇄ mode: \(mode.menuTitle)")
    }

    private func enforceModeSupport() {
        let resolved = mode.resolved(
            supportsVerbatim: activeSupportsVerbatim
        )
        guard resolved != mode else { return }
        Log.notice(
            .ui,
            "⇄ mode: Verbatim unavailable with active model"
        )
        switchMode(to: resolved)
    }

    // MARK: - Hotkey handling

    func start() {
        do {
            try monitor.start()
            if case .ok = Diagnostics.checkAccessibility().status,
               case .ok = Diagnostics.checkMicrophone().status {
                microphones.isSelectionEnabled = true
                if case .permissionLost = state {
                    state = .idle
                }
            } else {
                microphones.isSelectionEnabled = false
            }
        } catch let error as KeybindingListener.ListenerError {
            handleListenerFailure(error)
        } catch {
            handleListenerFailure(.tapCreateFailed)
        }
    }

    private func handleListenerFailure(
        _ error: KeybindingListener.ListenerError
    ) {
        switch error {
        case .tapCreateFailed:
            handlePermissionLoss(
                .accessibility,
                page: .accessibility
            )
        }
    }

    private func handlePermissionLoss(
        _ permission: DaemonState.Permission,
        page: OnboardingModel.Page
    ) {
        microphones.isSelectionEnabled = false
        let wasAlreadyLost = state == .permissionLost(permission)
        if gesture.hasActiveCapture {
            _ = capture.stop()
        }
        stopSilenceMonitoring()
        gesture.recordingLost()
        overlay?.hide()
        state = .permissionLost(permission)
        if !wasAlreadyLost {
            onPermissionLost(page)
        }
    }

    func handleHotkeyEvent(
        _ event: KeybindingListener.Event
    ) {
        switch event {
        case .pressed:
            gesture.press(at: dependencies.now())
            if gesture.toggleActive { return }
            stopSilenceMonitoring()
            if let input = dependencies.inputStatus(
                microphones.snapshot.selectedUID
            ), input.isLidBlocked {
                Log.notice(.mic, "◌ \(input.name) off, lid closed")
                dependencies.notify(.microphoneLidClosed(name: input.name))
                gesture.recordingLost()
                return
            }
            do {
                try capture.start()
                generation += 1
                Log.notice(.dictation, "● recording")
                overlay?.setMode(self.mode)
                state = .recording
            } catch Recorder.CaptureError.microphonePermissionDenied {
                handlePermissionLoss(
                    .microphone,
                    page: .microphone
                )
            } catch {
                if case Recorder.CaptureError.preferredDeviceUnavailable
                    = error {
                    microphones.refresh()
                    dependencies.notify(.microphoneDisconnected(
                        name: microphones.snapshot.displayName
                    ))
                }
                gesture.recordingLost()
                Log.error(.mic, "capture failed: \(error)")
            }
        case .released:
            switch gesture.release(
                at: dependencies.now(), tapThreshold: Fixed.tapThreshold
            ) {
            case .ignored:
                return
            case .stopToggle:
                stopToggleMode()
            case .toggleOn:
                overlay?.setToggle(true)
                startSilenceMonitoring()
                Log.notice(.dictation, "◉ toggle dictation on")
                pushState()
            case .finishHold:
                finishActiveCapture()
            }
        case .modeSwitch:
            switchMode(
                to: mode.next(supportsVerbatim: activeSupportsVerbatim)
            )
        }
    }

    private var activeSupportsVerbatim: Bool {
        guard let id = modelLifecycle.snapshot.activeModelID,
              let spec = Registry.find(id) else { return true }
        return spec.supportsVerbatim
    }

    /// Mid-recording, the current segment drains under the
    /// old mode before the new one applies.
    private func switchMode(to newMode: DictationMode) {
        if state == .recording {
            stopSilenceMonitoring()
            let samples = capture.drain()
            if !samples.isEmpty {
                enqueueTranscription(samples)
            }
            generation += 1
        }
        applyMode(newMode)
        if gesture.toggleActive {
            startSilenceMonitoring()
        }
    }

    // MARK: - Toggle mode

    private func requireSpeechDetector() throws -> StreamingSpeechDetector {
        if let speechDetector { return speechDetector }
        let artifact = ModelArtifacts.silero
        let directory = MLXModelStore.artifactDir(for: artifact)
        guard ModelArtifactVerification.isVerified(artifact, at: directory)
        else {
            throw CocoaError(.fileNoSuchFile)
        }
        let detector = StreamingSpeechDetector(modelDirectory: directory)
        speechDetector = detector
        return detector
    }

    private func startSilenceMonitoring() {
        stopSilenceMonitoring()
        let detectionGeneration = self.detectionGeneration
        let waitForSilenceCheck = dependencies.waitForSilenceCheck
        silenceCheckTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await waitForSilenceCheck()
                } catch {
                    return
                }
                guard !Task.isCancelled,
                      let self,
                      self.gesture.toggleActive,
                      self.detectionGeneration == detectionGeneration
                else { return }
                do {
                    let detector = try self.requireSpeechDetector()
                    let audio = self.capture.detectionAudio()
                    let boundaries = try await detector.process(
                        audio,
                        generation: detectionGeneration
                    )
                    guard !Task.isCancelled,
                          self.gesture.toggleActive,
                          self.detectionGeneration == detectionGeneration
                    else { return }
                    for boundary in boundaries {
                        self.handleSilenceSegment(through: boundary)
                    }
                    if let idleLimit = ToggleIdleTimeout.samples(
                        in: self.dependencies.defaults
                    ),
                       await detector.idleSampleCount >= idleLimit,
                       !Task.isCancelled,
                       self.gesture.toggleActive,
                       self.detectionGeneration == detectionGeneration {
                        Log.notice(.dictation, "◉ toggle idle timeout")
                        self.stopToggleMode()
                        return
                    }
                } catch {
                    guard !Task.isCancelled,
                          self.gesture.toggleActive,
                          self.detectionGeneration == detectionGeneration
                    else { return }
                    Log.error(.dictation, "speech detection failed: \(error)")
                    self.stopToggleMode()
                    return
                }
            }
        }
    }

    private func stopSilenceMonitoring() {
        silenceCheckTask?.cancel()
        silenceCheckTask = nil
        detectionGeneration += 1
    }

    private func handleSilenceSegment(through sample: Int) {
        let samples = capture.drain(through: sample)
        guard !samples.isEmpty else { return }
        let seconds = Double(samples.count)
            / Fixed.sampleRate
        Log.debug(.dictation, String(format: "◉ segment %.2fs", seconds))
        enqueueTranscription(samples)
    }
    private func stopToggleMode() {
        stopSilenceMonitoring()
        gesture.finalizedManually()
        let samples = capture.stop()
        generation += 1
        overlay?.setToggle(false)
        Log.notice(.dictation, "◉ toggle dictation off")
        logCapture(samples)
        if !samples.isEmpty {
            state = .transcribing
            enqueueTranscription(samples)
        } else {
            overlay?.hide()
            state = .idle
        }
    }
    private func handleUnexpectedRecordingLoss(_ samples: [Float]) {
        stopSilenceMonitoring()
        let hadCapture = gesture.hasActiveCapture
        gesture.recordingLost()
        overlay?.setToggle(false)
        generation += 1
        guard hadCapture, !samples.isEmpty else {
            overlay?.hide()
            state = .idle
            return
        }
        state = .transcribing
        enqueueTranscription(samples)
    }

    private func handleDeadInput() {
        handleUnexpectedRecordingLoss([])
        let input = dependencies.inputStatus(
            microphones.snapshot.selectedUID
        )
        let name = input?.name ?? microphones.snapshot.displayName
        dependencies.notify(input?.isLidBlocked == true
            ? .microphoneLidClosed(name: name)
            : .microphoneSilent(name: name))
    }

    private func finishActiveCapture() {
        stopSilenceMonitoring()
        gesture.finalizedManually()
        overlay?.setToggle(false)
        let samples = capture.stop()
        generation += 1
        logCapture(samples)
        guard !samples.isEmpty else {
            overlay?.hide()
            state = .idle
            return
        }
        state = .transcribing
        enqueueTranscription(samples)
    }

    /// Peak level tells a lost-audio capture (near zero) from speech the
    /// transcriber or VAD rejected; wall time on the `→` line cannot.
    private func logCapture(_ samples: [Float]) {
        let seconds = Double(samples.count) / Fixed.sampleRate
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        Log.notice(.dictation,
            String(format: "captured %.2fs · peak %.3f", seconds, peak))
    }

    private func enqueueTranscription(
        _ samples: [Float]
    ) {
        let gen = generation
        guard let transcriber = modelLifecycle.activeTranscriber else {
            Log.error(.model, "transcription unavailable: no active model")
            state = .idle
            return
        }
        let transcribe = dependencies.transcribe
        let transcription = Task.detached {
            try await transcribe(transcriber, samples)
        }
        injectionContinuation?.yield(
            InjectionJob(
                generation: gen,
                mode: self.mode,
                transcription: transcription,
                started: dependencies.now()
            )
        )
    }

    // MARK: - Injection queue

    private func startInjectionConsumer() {
        let (stream, continuation) =
            AsyncStream.makeStream(
                of: InjectionJob.self
            )
        self.injectionContinuation = continuation

        injectionConsumer = Task { @MainActor [weak self] in
            for await job in stream {
                guard let self else { break }
                await self.processInjection(job)
            }
        }
    }

    private func processInjection(
        _ job: InjectionJob
    ) async {
        do {
            let text =
                try await job.transcription.value
            let elapsed = dependencies.now()
                .timeIntervalSince(job.started)
            Log.userText(
                .dictation,
                String(format: "→ %.2fs · ", elapsed),
                text
            )

            let outcome = TextProcessor.process(
                text, mode: job.mode
            )
            history.record(
                raw: text, mode: job.mode,
                outcome: job.mode == .verbatim ? nil : outcome
            )

            switch outcome {
            case .escape:
                guard !gesture.toggleActive else { break }
                dependencies.pressEscape()
                if job.generation == generation {
                    overlay?.hide()
                    state = .idle
                }
            case .drop:
                guard !gesture.toggleActive else { break }
                if job.generation == generation {
                    overlay?.hide()
                    state = .idle
                }
            case .inject(let body, let send):
                logProcessed(body, raw: text)
                if gesture.toggleActive {
                    let result =
                        dependencies.inject(body)
                    switch result {
                    case .injected:
                        if send {
                            await yieldToRunLoop()
                            dependencies.pressReturn()
                        }
                    case .blocked, .failed:
                        dependencies.beep()
                        dependencies.notify(Self.notice(for: result))
                    }
                } else {
                    if job.generation == generation {
                        await overlay?
                            .waitForDot()
                    }
                    let result =
                        dependencies.inject(body)
                    if job.generation == generation {
                        overlay?.finish()
                        state = .idle
                    }
                    switch result {
                    case .injected:
                        if send {
                            await yieldToRunLoop()
                            dependencies
                                .pressReturn()
                        }
                    case .blocked, .failed:
                        dependencies.beep()
                        dependencies.notify(Self.notice(for: result))
                    }
                }
            }
        } catch {
            Log.error(.dictation, "transcription failed: \(error)")
            if job.generation == generation,
               !gesture.toggleActive {
                overlay?.hide()
                state = .idle
            }
        }
    }

    private static func notice(
        for result: TextInjector.InjectionResult
    ) -> SystemNotice {
        result == .blocked ? .injectionBlocked : .injectionFailed
    }

    private func logProcessed(
        _ body: String, raw text: String
    ) {
        let trimmed = text.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        if !body.isEmpty, body != trimmed {
            Log.userText(.input, "⌨ ", body)
        }
    }

    /// Yield to the main run loop so the target app can
    /// process any deferred text insertion from our chunks
    /// before we post the Return key.
    private func yieldToRunLoop() async {
        await withCheckedContinuation { c in
            DispatchQueue.main.async { c.resume() }
        }
    }
}
