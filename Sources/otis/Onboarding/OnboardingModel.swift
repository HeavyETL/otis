import Combine
import Foundation
import Security

struct OnboardingProbes {
    var microphone: () -> Check
    var accessibility: () -> Check
    var fnKey: () -> Check
    var dictationShortcut: () -> Check

    static let live = OnboardingProbes(
        microphone: Diagnostics.checkMicrophone,
        accessibility: Diagnostics.checkAccessibility,
        fnKey: Diagnostics.checkFnKeyMapping,
        dictationShortcut:
            Diagnostics.checkDictationShortcut
    )
}

struct OnboardingSigningIdentity {
    var currentRequirement: () -> String?

    static let live = OnboardingSigningIdentity {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        var text: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess,
              let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
              let staticCode,
              SecCodeCopyDesignatedRequirement(
                  staticCode,
                  [],
                  &requirement
              ) == errSecSuccess,
              let requirement,
              SecRequirementCopyString(
                  requirement,
                  [],
                  &text
              ) == errSecSuccess,
              let text
        else { return nil }
        return text as String
    }
}

protocol OnboardingTimerToken: AnyObject {
    func cancel()
}

extension Timer: OnboardingTimerToken {
    func cancel() {
        invalidate()
    }
}

struct OnboardingTimerScheduler {
    var schedule: @MainActor (
        _ interval: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> OnboardingTimerToken

    static let live = OnboardingTimerScheduler { interval, action in
        Timer.scheduledTimer(
            withTimeInterval: interval,
            repeats: true
        ) { _ in
            MainActor.assumeIsolated {
                action()
            }
        }
    }
}

@MainActor
final class OnboardingModel: ObservableObject {
    enum Page: Equatable {
        case welcome
        case microphone
        case accessibility
        case dictationKey
        case model
        case done
    }

    enum DictationKeyChoice: Equatable {
        case fn, mic, custom
    }

    static let completedKey = "onboardingCompleted"
    static let signingRequirementKey =
        "onboardingSigningRequirement"

    @Published private(set) var page: Page
    @Published private(set) var microphoneStatus: Check
    @Published private(set) var accessibilityStatus: Check
    @Published private(set) var fnKeyStatus: Check
    @Published private(set) var dictationShortcutStatus: Check
    @Published private(set) var staleAccessibilityRow: Bool
    @Published private(set) var dictationKey: DictationKeyChoice
    @Published private(set) var currentBinding:
        KeybindingListener.KeyBinding
    @Published private(set) var selectedModelID: String?
    @Published private(set) var modelPhase:
        ModelLifecycle.Phase
    let loginItem: LoginItemState
    var loginItemAvailable: Bool { loginItem.isAvailable }
    var loginItemEnabled: Bool? { loginItem.isEnabled }
    var loginItemError: String? { loginItem.error }

    let physicalMemoryBytes: UInt64
    let recommendedModelID: String?

    var physicalMemoryText: String {
        let bytesPerGigabyte: UInt64 = 1 << 30
        let (wholeGigabytes, remainder) =
            physicalMemoryBytes.quotientAndRemainder(
                dividingBy: bytesPerGigabyte
            )
        let gigabytes =
            wholeGigabytes + (remainder >= bytesPerGigabyte / 2 ? 1 : 0)
        return "\(gigabytes) GB"
    }

    var dictationKeyStatus: Check {
        Self.dictationKeyStatus(
            choice: dictationKey,
            fnKey: fnKeyStatus,
            dictationShortcut: dictationShortcutStatus
        )
    }

    private static func dictationKeyStatus(
        choice: DictationKeyChoice,
        fnKey: Check,
        dictationShortcut: Check
    ) -> Check {
        let ok = Check(
            name: "dictation key", status: .ok, remediation: nil
        )
        switch choice {
        case .fn:
            if !isOK(fnKey) { return fnKey }
            if !isOK(dictationShortcut) { return dictationShortcut }
            return ok
        case .mic:
            return dictationShortcut
        case .custom:
            return ok
        }
    }

    var onRequestMicrophone: (() -> Void)?
    var onOpenSettings: ((String) -> Void)?
    var onSelectModel: ((ModelSpec) -> Void)?
    var onSelectBinding:
        ((KeybindingListener.KeyBinding) -> Void)?
    var onUseAlternateBinding: (() -> Void)?
    var onCancelAlternateBinding: (() -> Void)?
    var onFinished: (() -> Void)?
    var onPermissionsChanged: ((Bool) -> Void)?

    private let probes: OnboardingProbes
    private let defaults: UserDefaults
    private let signingIdentity: OnboardingSigningIdentity
    private let timerScheduler: OnboardingTimerScheduler
    private let pollingInterval: TimeInterval
    private weak var modelLifecycle: ModelLifecycle?
    private var pollingTimer: OnboardingTimerToken?
    private var isRefreshingPermissions = false

    init(
        probes: OnboardingProbes = .live,
        defaults: UserDefaults = .standard,
        signingIdentity: OnboardingSigningIdentity = .live,
        timerScheduler: OnboardingTimerScheduler = .live,
        pollingInterval: TimeInterval = 1,
        modelLifecycle: ModelLifecycle? = nil,
        currentBinding: KeybindingListener.KeyBinding = .fn,
        selectedModelID: String? =
            Registry.defaultSelection.id,
        loginItem: LoginItemState,
        physicalMemoryBytes: UInt64 =
            ProcessInfo.processInfo.physicalMemory
    ) {
        self.probes = probes
        self.defaults = defaults
        self.signingIdentity = signingIdentity
        self.timerScheduler = timerScheduler
        self.pollingInterval = pollingInterval
        self.modelLifecycle = modelLifecycle
        self.currentBinding = currentBinding
        self.dictationKey = Self.choice(for: currentBinding)
        self.selectedModelID = selectedModelID
        self.loginItem = loginItem
        self.physicalMemoryBytes = physicalMemoryBytes
        recommendedModelID = Registry.defaultSelection(
            physicalMemoryBytes: physicalMemoryBytes
        ).id

        let microphone = probes.microphone()
        let accessibility = probes.accessibility()
        let fnKey = probes.fnKey()
        let dictShortcut = probes.dictationShortcut()
        microphoneStatus = microphone
        accessibilityStatus = accessibility
        fnKeyStatus = fnKey
        dictationShortcutStatus = dictShortcut
        modelPhase = modelLifecycle?.phase ?? .idle

        let savedRequirement = defaults.string(
            forKey: Self.signingRequirementKey
        )
        let currentRequirement =
            signingIdentity.currentRequirement()
        staleAccessibilityRow = savedRequirement != nil
            && currentRequirement != nil
            && savedRequirement != currentRequirement

        if defaults.bool(forKey: Self.completedKey) {
            page = Self.firstFailingPage(
                microphone: microphone,
                accessibility: accessibility,
                dictationKeyStatus: Self.dictationKeyStatus(
                    choice: Self.choice(for: currentBinding),
                    fnKey: fnKey,
                    dictationShortcut: dictShortcut
                )
            ) ?? .done
        } else {
            page = .welcome
        }

        modelLifecycle?.onPhase = { [weak self] phase in
            self?.modelPhase = phase
        }
        startPollingIfNeeded()
    }

    deinit {
        pollingTimer?.cancel()
    }

    func advance() {
        switch page {
        case .welcome:
            transition(to: .microphone)
        case .microphone
            where Self.isOK(microphoneStatus):
            transition(to: .accessibility)
        case .accessibility
            where Self.isOK(accessibilityStatus):
            transition(to: .dictationKey)
        case .dictationKey
            where Self.isOK(dictationKeyStatus):
            transition(to: .model)
        case .model:
            transition(to: .done)
        case .done:
            finish()
        default:
            refreshCurrentPage()
        }
    }

    func goBack() {
        switch page {
        case .welcome:
            return
        case .microphone:
            transitionBackward(to: .welcome)
        case .accessibility:
            transitionBackward(to: .microphone)
        case .dictationKey:
            transitionBackward(to: .accessibility)
        case .model:
            transitionBackward(to: .dictationKey)
        case .done:
            transitionBackward(to: .model)
        }
    }


    func requestMicrophone() {
        onRequestMicrophone?()
        refreshCurrentPage()
    }

    func openSettings(pane: String) {
        onOpenSettings?(pane)
        startPollingIfNeeded()
    }

    func selectDictationKey(_ choice: DictationKeyChoice) {
        dictationKey = choice
        switch choice {
        case .fn:
            onCancelAlternateBinding?()
            currentBinding = .fn
            onSelectBinding?(.fn)
        case .mic:
            onCancelAlternateBinding?()
            currentBinding = .mic
            onSelectBinding?(.mic)
        case .custom:
            onUseAlternateBinding?()
        }
        refreshCurrentPage()
    }

    func bindingChanged(
        _ binding: KeybindingListener.KeyBinding
    ) {
        currentBinding = binding
        dictationKey = Self.choice(for: binding)
    }

    func skipDictationKey() {
        transition(to: .model)
    }

    func selectModel(_ model: ModelSpec) {
        selectedModelID = model.id
        onSelectModel?(model)
    }

    func setLoginItem(_ enabled: Bool) {
        loginItem.setEnabled(enabled)
    }

    func finish() {
        defaults.set(true, forKey: Self.completedKey)
        if let requirement =
            signingIdentity.currentRequirement()
        {
            defaults.set(
                requirement,
                forKey: Self.signingRequirementKey
            )
        }
        refreshPermissions()
        onFinished?()
    }

    func refreshPermissions() {
        guard !isRefreshingPermissions else { return }
        isRefreshingPermissions = true
        defer { isRefreshingPermissions = false }

        let wasReady = permissionsReady
        let microphone = probes.microphone()
        let accessibility = probes.accessibility()
        microphoneStatus = microphone
        accessibilityStatus = accessibility
        updateStaleAccessibilityState()
        startPollingIfNeeded()

        let isReady = permissionsReady
        if wasReady != isReady {
            onPermissionsChanged?(isReady)
        }
    }

    private var permissionsReady: Bool {
        Self.isOK(microphoneStatus)
            && Self.isOK(accessibilityStatus)
    }

    func reopenForRevokedPermissions() {
        refreshAllStatuses()
        guard let failingPage = Self.firstFailingPage(
            microphone: microphoneStatus,
            accessibility: accessibilityStatus,
            dictationKeyStatus: dictationKeyStatus
        ) else { return }
        transition(to: failingPage)
    }

    func show(page: Page) {
        transition(to: page)
    }

    private static func choice(
        for binding: KeybindingListener.KeyBinding
    ) -> DictationKeyChoice {
        if binding.hasSamePhysicalKey(as: .fn) {
            return .fn
        }
        if binding.hasSamePhysicalKey(as: .mic) {
            return .mic
        }
        return .custom
    }

    private func transition(to newPage: Page) {
        if newPage == .done { loginItem.refresh() }
        guard page != newPage else {
            refreshCurrentPage()
            return
        }
        page = newPage
        refreshCurrentPage()
    }

    private func transitionBackward(to newPage: Page) {
        page = newPage
        refreshStatusesForDisplay()
    }

    private func refreshStatusesForDisplay() {
        refreshPermissions()
        if page == .dictationKey {
            fnKeyStatus = probes.fnKey()
            dictationShortcutStatus =
                probes.dictationShortcut()
        }
    }

    private func refreshCurrentPage() {
        refreshPermissions()
        if page == .microphone, Self.isOK(microphoneStatus) {
            page = .accessibility
        }
        if page == .accessibility, Self.isOK(accessibilityStatus) {
            page = .dictationKey
        }
        if page == .dictationKey {
            // The user must see and confirm the key choice; polling only
            // refreshes the requirement rows.
            fnKeyStatus = probes.fnKey()
            dictationShortcutStatus =
                probes.dictationShortcut()
        }
        startPollingIfNeeded()
    }

    private func refreshAllStatuses() {
        refreshPermissions()
        fnKeyStatus = probes.fnKey()
        dictationShortcutStatus =
            probes.dictationShortcut()
    }

    private func updateStaleAccessibilityState() {
        guard let saved = defaults.string(
            forKey: Self.signingRequirementKey
        ),
            let current =
                signingIdentity.currentRequirement()
        else {
            staleAccessibilityRow = false
            return
        }
        staleAccessibilityRow = saved != current
    }

    private func startPollingIfNeeded() {
        guard Self.isPermissionPage(page) || !permissionsReady else {
            stopPolling()
            return
        }
        guard pollingTimer == nil else { return }
        pollingTimer = timerScheduler.schedule(
            pollingInterval
        ) { [weak self] in
            self?.refreshCurrentPage()
        }
    }

    private func stopPolling() {
        pollingTimer?.cancel()
        pollingTimer = nil
    }

    private static func firstFailingPage(
        microphone: Check,
        accessibility: Check,
        dictationKeyStatus: Check
    ) -> Page? {
        if isFailing(microphone) { return .microphone }
        if isFailing(accessibility) {
            return .accessibility
        }
        if isFailing(dictationKeyStatus) {
            return .dictationKey
        }
        return nil
    }

    private static func isPermissionPage(
        _ page: Page
    ) -> Bool {
        switch page {
        case .microphone, .accessibility, .dictationKey:
            return true
        case .welcome, .model, .done:
            return false
        }
    }

    private static func isOK(_ check: Check) -> Bool {
        if case .ok = check.status { return true }
        return false
    }

    private static func isFailing(
        _ check: Check
    ) -> Bool {
        if case .fail = check.status { return true }
        return false
    }
}

extension OnboardingModel.Page {
    var stepIndex: Int {
        switch self {
        case .welcome: 0
        case .microphone: 1
        case .accessibility: 2
        case .dictationKey: 3
        case .model: 4
        case .done: 5
        }
    }

    static let stepCount = 6
}
