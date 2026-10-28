import AVFoundation
import AppKit
import Darwin
import Foundation
import Sparkle

@MainActor enum StartupTiming {
    private static var origin: ContinuousClock.Instant?
    private static var baselineOffset = Duration.zero

    static func begin() {
        guard origin == nil else { return }
        let wallTime = Date()
        origin = .now
        if let processAge = processAge(at: wallTime) {
            baselineOffset = processAge
            mark("baseline is process birth (includes pre-main time)")
        } else {
            mark("baseline is main entry (process birth unavailable)")
        }
    }

    static func mark(_ event: String) {
        guard let origin else { return }
        let elapsed = baselineOffset + origin.duration(to: .now)
        let components = elapsed.components
        let milliseconds =
            Double(components.seconds) * 1_000
            + Double(components.attoseconds) / 1_000_000_000_000_000
        let line = String(
            format: "startup: +%.1fms %@", milliseconds, event)
        Log.notice(.startup, line)
    }

    private static func processAge(at wallTime: Date) -> Duration? {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        guard proc_pidinfo(
            getpid(), PROC_PIDTBSDINFO, 0, &info, Int32(size)) == Int32(size)
        else { return nil }

        let startMicroseconds =
            Int64(info.pbi_start_tvsec) * 1_000_000
            + Int64(info.pbi_start_tvusec)
        let nowMicroseconds = Int64(
            wallTime.timeIntervalSince1970 * 1_000_000)
        guard nowMicroseconds >= startMicroseconds else { return nil }
        return .microseconds(nowMicroseconds - startMicroseconds)
    }
}

// Sync entry point on purpose: an async @main runs everything as blocks on
// the main dispatch queue, and app.run() inside a block wedges the queue
// forever. Async work goes in a Task that drains once app.run() owns the raw
// main thread.
@main struct Otis {
    static func main() {
        StartupTiming.begin()
        StartupTiming.mark("main entered")
        let coordinator = AppCoordinator()
        coordinator.start()
        StartupTiming.mark(
            "synchronous coordinator setup complete; entering app run loop")
        NSApplication.shared.run()
        withExtendedLifetime(coordinator) {}
    }
}

@MainActor private final class AppCoordinator {
    private var menuBar: MenuBar?
    private lazy var microphones = MicrophoneSelection(
        uid: UserDefaults.standard.string(forKey: "micDeviceUID"),
        name: UserDefaults.standard.string(forKey: "micDeviceName")
    )
    private lazy var history = TranscriptHistory(
        fileURL: TranscriptHistory.defaultFileURL())
    private var modelLifecycle: ModelLifecycle?
    private var onboardingModel: OnboardingModel?
    private var onboardingPanel: OnboardingPanel?
    private var preferencesModel: PreferencesModel?
    private var preferencesPanel: PreferencesPanel?
    private var prefsCapture: BindingCapture?
    private var controller: DictationController?
    private var updaterController: SPUStandardUpdaterController?
    private var warmUpReady = false
    private var isStartingController = false
    private var isTerminating = false
    private var didFinishLaunchingObserver: NSObjectProtocol?
    private var applicationObservers: [NSObjectProtocol] = []
    private var deferredWindowTimer: Timer?
    private var pendingOnboardingPresentation = false
    private var pendingPreferencesDestination: PreferencesDestination?

    deinit {
        deferredWindowTimer?.invalidate()
        if let didFinishLaunchingObserver {
            NotificationCenter.default.removeObserver(
                didFinishLaunchingObserver)
        }
        for observer in applicationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func start() {
        didFinishLaunchingObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didFinishLaunchingNotification,
            object: NSApplication.shared, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                StartupTiming.mark("AppKit didFinishLaunching")
                if let observer = self?.didFinishLaunchingObserver {
                    NotificationCenter.default.removeObserver(observer)
                    self?.didFinishLaunchingObserver = nil
                }
                self?.deferWindowConstruction {
                    $0.constructOnboardingPanel()
                }
            }
        }
        applicationObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: NSApplication.shared, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.startDaemonIfReady()
                }
            }
        )
        applicationObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: NSApplication.shared, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isTerminating = true
                    self?.controller?.stop()
                }
            }
        )
        NSApplication.shared.setActivationPolicy(.accessory)
        StartupTiming.mark("NSApplication configuration complete")
        updaterController = makeUpdaterController()
        guard let chosenModel = launchModel() else {
            showStartupFailure("No transcription models are registered.")
            return
        }

        let transcriber = MLXTranscriber(model: chosenModel)
        let downloadRegistry = ModelDownloadRegistry(
            artifactDownload: { artifact, progress in
                try await MLXModelStore.download(artifact, onProgress: progress)
            },
            download: { model, progress in
                try await MLXModelStore.download(model, onProgress: progress)
            })
        let savedSource = loadBinding(
            key: "recordingBinding", legacyKey: "hotkeySource", fallback: .mic)
        let savedMode =
            UserDefaults.standard.string(forKey: "dictationMode").flatMap(
                DictationMode.init(rawValue:)) ?? .command
        let savedModeSwitch = loadBinding(
            key: "modeSwitchBinding", legacyKey: "modeSwitch", fallback: .key23)
        let loginItem = LoginItemState()
        StartupTiming.mark("MenuBar initialization started")
        let menuBar = MenuBar(
            loginItem: loginItem,
            model: chosenModel, source: savedSource,
            modeSwitch: savedModeSwitch, mode: savedMode,
            microphones: microphones, history: history,
            updater: updaterController?.updater)
        StartupTiming.mark("MenuBar initialization complete")
        let readyModelIDs = Set(
            Registry.all.filter(MLXModelStore.isDownloaded).map(\.id))
        StartupTiming.mark("model cache readiness scan complete")
        let modelLifecycle = ModelLifecycle(
            launchModel: chosenModel, launchTranscriber: transcriber,
            readyModelIDs: readyModelIDs, downloadRegistry: downloadRegistry)
        let onboardingModel = OnboardingModel(
            modelLifecycle: modelLifecycle, currentBinding: savedSource,
            selectedModelID: chosenModel.id, loginItem: loginItem)
        StartupTiming.mark("onboarding model setup complete")

        let initialSnapshot = ModelMenuSnapshot(
            selectedModelID: chosenModel.id, activeModelID: nil,
            readyModelIDs: readyModelIDs)
        let preferencesModel = PreferencesModel(
            loginItem: loginItem,
            mode: savedMode, recordingBinding: savedSource,
            modeSwitchBinding: savedModeSwitch,
            microphones: microphones,
            modelSnapshot: initialSnapshot, history: history)
        StartupTiming.mark("preferences model setup complete")

        self.menuBar = menuBar
        self.modelLifecycle = modelLifecycle
        self.onboardingModel = onboardingModel
        self.preferencesModel = preferencesModel

        modelLifecycle.onSnapshot =
            { [weak menuBar, weak preferencesModel] snapshot in
                menuBar?.applyModelSnapshot(snapshot)
                preferencesModel?.apply(modelSnapshot: snapshot)
            }
        wireOnboarding(
            onboardingModel, menuBar: menuBar,
            modelLifecycle: modelLifecycle)
        wireMenu(
            menuBar, onboardingModel: onboardingModel,
            modelLifecycle: modelLifecycle)

        if onboardingModel.page != .done { presentOnboarding() }
        menuBar.setLoadingModel(chosenModel.displayName)
        Task { @MainActor [weak self] in
            await self?.prepareInitialModel(
                chosenModel, modelLifecycle: modelLifecycle,
                onboardingModel: onboardingModel)
        }
    }

    private func deferWindowConstruction(
        _ construct: @escaping @MainActor (AppCoordinator) -> Void
    ) {
        // Leave time for initial events and never build during menu tracking.
        let timer = Timer(timeInterval: 0.1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.deferredWindowTimer = nil
                construct(self)
            }
        }
        deferredWindowTimer = timer
        RunLoop.main.add(timer, forMode: .default)
    }

    private func constructOnboardingPanel() {
        guard let onboardingModel else { return }
        StartupTiming.mark("deferred onboarding panel construction started")
        onboardingPanel = OnboardingPanel(model: onboardingModel)
        StartupTiming.mark("deferred onboarding panel construction complete")
        if pendingOnboardingPresentation { presentOnboarding() }
        deferWindowConstruction { $0.constructPreferencesPanel() }
    }

    private func constructPreferencesPanel() {
        guard let preferencesModel else { return }
        StartupTiming.mark("deferred preferences panel construction started")
        preferencesPanel = PreferencesPanel(model: preferencesModel)
        StartupTiming.mark("deferred preferences panel construction complete")
        if let destination = pendingPreferencesDestination {
            presentPreferences(destination: destination)
        }
    }

    private func presentOnboarding() {
        guard let onboardingPanel else {
            pendingOnboardingPresentation = true
            return
        }
        pendingOnboardingPresentation = false
        onboardingPanel.present()
    }

    private func dismissOnboarding() {
        pendingOnboardingPresentation = false
        onboardingPanel?.orderOut(nil)
    }

    private func presentPreferences(destination: PreferencesDestination) {
        startDaemonIfReady()
        guard let preferencesPanel else {
            pendingPreferencesDestination = destination
            return
        }
        pendingPreferencesDestination = nil
        preferencesPanel.present(destination: destination)
    }

    private func makeUpdaterController() -> SPUStandardUpdaterController? {
        guard let feedURL = Bundle.main.object(
            forInfoDictionaryKey: "SUFeedURL"
        ) as? String,
            !feedURL.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
        else { return nil }

        return SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
    }

    private func launchModel() -> ModelSpec? {
        if let saved = UserDefaults.standard.string(forKey: "modelID"),
            let model = Registry.find(saved) {
            return model
        }
        return Registry.defaultSelection
    }

    private func wireOnboarding(
        _ model: OnboardingModel, menuBar: MenuBar,
        modelLifecycle: ModelLifecycle
    ) {
        model.onRequestMicrophone = {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        }
        model.onOpenSettings = { pane in
            let base = "x-apple.systempreferences:"
            let value: String
            switch pane {
            case "Keyboard":
                value = base + "com.apple.Keyboard-Settings.extension"
            case "Dictation":
                value = base + "com.apple.Keyboard-Settings.extension?Dictation"
            default: value = base + "com.apple.preference.security?\(pane)"
            }
            guard let url = URL(string: value) else { return }
            NSWorkspace.shared.open(url)
        }
        model.onSelectModel = { selected in modelLifecycle.select(selected) }
        model.onSelectBinding = { binding in
            menuBar.selectRecordingBinding(binding)
        }
        model.onUseAlternateBinding = { menuBar.captureRecordingBinding() }
        model.onCancelAlternateBinding = {
            menuBar.cancelRecordingBindingCapture()
        }
        model.onPermissionsChanged = { [weak self] ready in
            guard let self, !self.isTerminating else { return }
            if ready {
                self.startDaemonIfReady()
            } else {
                self.microphones.isSelectionEnabled = false
            }
        }
        model.onFinished = { [weak self] in
            self?.dismissOnboarding()
        }
    }

    private func wireMenu(
        _ menuBar: MenuBar, onboardingModel: OnboardingModel,
        modelLifecycle: ModelLifecycle
    ) {
        menuBar.onRefreshPermissions = { [weak self] in
            self?.startDaemonIfReady()
        }
        menuBar.onAction = { [weak self] action in
            switch action {
            case .openSetup:
                onboardingModel.show(page: .welcome)
                self?.presentOnboarding()
            case .openPreferences(let destination):
                self?.presentPreferences(destination: destination)
            case .modelChanged(let selected): modelLifecycle.select(selected)
            case .sourceChanged(let binding):
                if let data = try? PropertyListEncoder().encode(binding) {
                    UserDefaults.standard.set(data, forKey: "recordingBinding")
                }
                onboardingModel.bindingChanged(binding)
            default: break
            }
        }
    }

    private func prepareInitialModel(
        _ chosenModel: ModelSpec, modelLifecycle: ModelLifecycle,
        onboardingModel: OnboardingModel
    ) async {
        let warmStart = ContinuousClock.now
        Log.notice(.startup, "warm-up: started")
        StartupTiming.mark("warm-up started")
        do {
            try await modelLifecycle.prepareInitialActivation()
            guard !isTerminating else { return }
            let elapsed = warmStart.duration(to: .now)
            let milliseconds =
                elapsed.components.seconds * 1_000 + elapsed.components
                .attoseconds / 1_000_000_000_000_000
            Log.notice(.startup, "warm-up: completed in \(milliseconds)ms")
            StartupTiming.mark("warm-up completed")
            warmUpReady = true
            startDaemonIfReady()
            if controller == nil {
                if onboardingModel.page == .done {
                    onboardingModel.reopenForRevokedPermissions()
                }
                presentOnboarding()
            } else if onboardingModel.page == .done {
                dismissOnboarding()
            }
        } catch {
            guard !isTerminating else { return }
            let message =
                "Loading \(chosenModel.id) failed:\n"
                + error.localizedDescription
            showStartupFailure(message)
        }
    }

    private func startDaemonIfReady() {
        guard !isTerminating, !isStartingController,
            let onboardingModel
        else { return }
        isStartingController = true
        defer { isStartingController = false }

        onboardingModel.refreshPermissions()
        guard warmUpReady, !microphones.isSelectionEnabled,
            isPassing(onboardingModel.accessibilityStatus),
            isPassing(onboardingModel.microphoneStatus),
            let modelLifecycle, let menuBar
        else { return }

        if let controller {
            controller.start()
            return
        }

        let settings = DaemonSettings(
            source: loadBinding(
                key: "recordingBinding", legacyKey: "hotkeySource",
                fallback: .mic),
            modeSwitch: loadBinding(
                key: "modeSwitchBinding", legacyKey: "modeSwitch",
                fallback: .key23),
            mode: UserDefaults.standard.string(forKey: "dictationMode").flatMap(
                DictationMode.init(rawValue:)) ?? .command)

        do {
            controller = try makeController(
                modelLifecycle: modelLifecycle, menuBar: menuBar,
                settings: settings, onboardingModel: onboardingModel)
            modelLifecycle.enableRuntimeActivation()
            StartupTiming.mark("controller listening setup complete")
        } catch { showStartupFailure(error.localizedDescription) }
    }

    private func makeController(
        modelLifecycle: ModelLifecycle, menuBar: MenuBar,
        settings: DaemonSettings, onboardingModel: OnboardingModel
    ) throws -> DictationController {
        let created = try DictationController(
            modelLifecycle: modelLifecycle, menuBar: menuBar,
            source: settings.source, modeSwitch: settings.modeSwitch,
            mode: settings.mode, microphones: microphones,
            history: history,
            onPermissionLost: { [weak self] page in
                onboardingModel.show(page: page)
                self?.presentOnboarding()
            })
        created.preferencesModel = preferencesModel
        created.onOpenPreferences = { [weak self] destination in
            self?.presentPreferences(destination: destination)
        }

        let capture = BindingCapture()
        self.prefsCapture = capture
        preferencesModel?.onAction = { [weak created] action in
            created?.handle(action)
        }
        preferencesModel?.onRequestCapture =
            { [weak self, weak created] target in
                guard let created, let pm = self?.preferencesModel else {
                    return
                }
                let conflict: KeybindingListener.KeyBinding
                switch target {
                case .hotkey: conflict = pm.modeSwitchBinding
                case .modeSwitch: conflict = pm.recordingBinding
                }
                capture.begin(
                    target: target, conflict: conflict,
                    in: self?.preferencesPanel
                ) { binding in
                    switch target {
                    case .hotkey:
                        created.handle(.sourceChanged(binding))
                    case .modeSwitch:
                        created.handle(.modeSwitchChanged(binding))
                    }
                }
            }

        created.start()
        return created
    }

    private func showStartupFailure(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "otis couldn't start"
        alert.informativeText = message
        alert.runModal()
    }

    private struct DaemonSettings {
        let source: KeybindingListener.KeyBinding
        let modeSwitch: KeybindingListener.KeyBinding
        let mode: DictationMode
    }
}

private func isPassing(_ check: Check) -> Bool {
    if case .ok = check.status { return true }
    return false
}

private func loadBinding(
    key: String, legacyKey: String, fallback: KeybindingListener.KeyBinding
) -> KeybindingListener.KeyBinding {
    let defaults = UserDefaults.standard
    if let data = defaults.data(forKey: key),
        let binding = try? PropertyListDecoder().decode(
            KeybindingListener.KeyBinding.self, from: data) {
        return binding
    }
    if let legacy = defaults.string(forKey: legacyKey) {
        if legacy == "fn" { return .fn }
        if legacy == "shift" { return .shift }
        if legacy == "mic" { return .mic }
        if legacy == "key23" { return .key23 }
    }
    return fallback
}
