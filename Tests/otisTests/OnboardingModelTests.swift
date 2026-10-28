import Combine
import XCTest
@testable import otis

@MainActor
final class OnboardingModelTests: XCTestCase {
    private final class ProbeState {
        var microphone = true
        var accessibility = true
        var fnKey = true
        var dictationShortcut = true

        var probes: OnboardingProbes {
            OnboardingProbes(
                microphone: {
                    Self.check(
                        "microphone",
                        self.microphone
                    )
                },
                accessibility: {
                    Self.check(
                        "accessibility",
                        self.accessibility
                    )
                },
                fnKey: {
                    Self.check(
                        "fn key",
                        self.fnKey
                    )
                },
                dictationShortcut: {
                    Self.check(
                        "dictation shortcut",
                        self.dictationShortcut
                    )
                }
            )
        }

        private static func check(
            _ name: String, _ passes: Bool
        ) -> Check {
            Check(
                name: name,
                status: passes ? .ok : .fail("blocked"),
                remediation: passes ? nil : "grant it"
            )
        }
    }

    private final class ManualTimer: OnboardingTimerToken {
        private(set) var isCancelled = false
        private let action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        func fire() {
            guard !isCancelled else { return }
            action()
        }

        func cancel() {
            isCancelled = true
        }
    }

    private final class ManualScheduler {
        private(set) var intervals: [TimeInterval] = []
        private(set) var timers: [ManualTimer] = []

        var scheduler: OnboardingTimerScheduler {
            OnboardingTimerScheduler { interval, action in
                self.intervals.append(interval)
                let timer = ManualTimer(action: action)
                self.timers.append(timer)
                return timer
            }
        }

        var current: ManualTimer? {
            timers.last
        }
    }

    private var suites: [String] = []

    override func tearDown() {
        for suite in suites {
            UserDefaults.standard
                .removePersistentDomain(forName: suite)
        }
        suites.removeAll()
        super.tearDown()
    }

    func testHardwareRecommendationChangesAtRAMBoundaries() {
        let gibibyte: UInt64 = 1_024 * 1_024 * 1_024
        let cases: [(UInt64, String)] = [
            (0, "whisper-base.en"),
            (16 * gibibyte - 1, "whisper-base.en"),
            (16 * gibibyte, "parakeet-tdt-0.6b-v3-bf16"),
            (32 * gibibyte - 1, "parakeet-tdt-0.6b-v3-bf16"),
            (32 * gibibyte, "cohere-transcribe-8bit"),
        ]

        for (physicalMemoryBytes, expectedID) in cases {
            let model = OnboardingModel(
                probes: ProbeState().probes,
                defaults: makeDefaults(),
                signingIdentity: noSigningIdentity,
                timerScheduler: ManualScheduler().scheduler,
                loginItem: makeLoginItem(),
                physicalMemoryBytes: physicalMemoryBytes
            )
            let presentation = ModelSelectionPresentation(
                selectedID: model.selectedModelID,
                isExpanded: true
            )
            let presentedModels = presentation.curated
                + presentation.other
            let recommended = presentedModels.filter {
                $0.id == model.recommendedModelID
            }

            XCTAssertEqual(model.recommendedModelID, expectedID)
            XCTAssertEqual(recommended.map(\.id), [expectedID])
        }
    }

    func testCollapsedPresentationRetainsSelectedOtherModel() {
        let selected = Registry.other[1]

        let expanded = ModelSelectionPresentation(
            selectedID: selected.id,
            isExpanded: true
        )
        let collapsed = ModelSelectionPresentation(
            selectedID: selected.id,
            isExpanded: false
        )

        XCTAssertEqual(expanded.selectedOther, selected)
        XCTAssertEqual(collapsed.selectedOther, selected)
    }

    func testPresentationExcludesCuratedDuplicatesFromOtherModels() {
        let duplicate = Registry.curated[0]
        let other = Registry.other[0]
        let presentation = ModelSelectionPresentation(
            selectedID: duplicate.id,
            isExpanded: true,
            curated: [duplicate],
            other: [duplicate, other]
        )

        XCTAssertEqual(presentation.curated, [duplicate])
        XCTAssertEqual(presentation.other, [other])
        XCTAssertNil(presentation.selectedOther)
    }

    // swiftlint:disable function_body_length
    func testCompletedOnboardingOpensFirstFailingProbeForEveryCombination() {
        struct Combination {
            let microphone: Bool
            let accessibility: Bool
            let fnKey: Bool
            let dictationShortcut: Bool
            let expected: OnboardingModel.Page
        }
        let combinations: [Combination] = [
            .init(
                microphone: true,
                accessibility: true,
                fnKey: true,
                dictationShortcut: true,
                expected: .done
            ),
            .init(
                microphone: false,
                accessibility: true,
                fnKey: true,
                dictationShortcut: true,
                expected: .microphone
            ),
            .init(
                microphone: true,
                accessibility: false,
                fnKey: true,
                dictationShortcut: true,
                expected: .accessibility
            ),
            .init(
                microphone: true,
                accessibility: true,
                fnKey: false,
                dictationShortcut: true,
                expected: .dictationKey
            ),
            .init(
                microphone: true,
                accessibility: true,
                fnKey: true,
                dictationShortcut: false,
                expected: .dictationKey
            ),
            .init(
                microphone: true,
                accessibility: true,
                fnKey: false,
                dictationShortcut: false,
                expected: .dictationKey
            ),
            .init(
                microphone: false,
                accessibility: false,
                fnKey: true,
                dictationShortcut: true,
                expected: .microphone
            ),
            .init(
                microphone: false,
                accessibility: true,
                fnKey: false,
                dictationShortcut: true,
                expected: .microphone
            ),
            .init(
                microphone: true,
                accessibility: false,
                fnKey: false,
                dictationShortcut: true,
                expected: .accessibility
            ),
            .init(
                microphone: false,
                accessibility: false,
                fnKey: false,
                dictationShortcut: true,
                expected: .microphone
            ),
            .init(
                microphone: false,
                accessibility: true,
                fnKey: true,
                dictationShortcut: false,
                expected: .microphone
            ),
            .init(
                microphone: false,
                accessibility: true,
                fnKey: false,
                dictationShortcut: false,
                expected: .microphone
            ),
            .init(
                microphone: true,
                accessibility: false,
                fnKey: true,
                dictationShortcut: false,
                expected: .accessibility
            ),
            .init(
                microphone: true,
                accessibility: false,
                fnKey: false,
                dictationShortcut: false,
                expected: .accessibility
            ),
            .init(
                microphone: false,
                accessibility: false,
                fnKey: true,
                dictationShortcut: false,
                expected: .microphone
            ),
            .init(
                microphone: false,
                accessibility: false,
                fnKey: false,
                dictationShortcut: false,
                expected: .microphone
            ),
        ]

        for combination in combinations {
            let state = ProbeState()
            state.microphone = combination.microphone
            state.accessibility = combination.accessibility
            state.fnKey = combination.fnKey
            state.dictationShortcut =
                combination.dictationShortcut
            let defaults = makeDefaults()
            defaults.set(
                true,
                forKey: OnboardingModel.completedKey
            )

            let model = OnboardingModel(
                probes: state.probes,
                defaults: defaults,
                signingIdentity: noSigningIdentity,
                timerScheduler:
                    ManualScheduler().scheduler,
                loginItem: makeLoginItem()
            )

            XCTAssertEqual(
                model.page,
                combination.expected,
                "Unexpected page for \(combination)"
            )
        }
    }
    // swiftlint:enable function_body_length

    func testIncompleteOnboardingAlwaysStartsAtWelcome() {
        let state = ProbeState()
        state.microphone = false
        state.accessibility = false
        state.fnKey = false

        let model = OnboardingModel(
            probes: state.probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )

        XCTAssertEqual(model.page, .welcome)
    }

    func testGrantedPagesAutoAdvanceAndKeepDictationKeyPolling() {
        let state = ProbeState()
        state.microphone = false
        state.accessibility = false
        state.fnKey = false
        let scheduler = ManualScheduler()
        let model = OnboardingModel(
            probes: state.probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: scheduler.scheduler,
            loginItem: makeLoginItem()
        )

        model.advance()
        XCTAssertEqual(model.page, .microphone)

        state.microphone = true
        scheduler.current?.fire()
        XCTAssertEqual(model.page, .accessibility)

        state.accessibility = true
        scheduler.current?.fire()
        XCTAssertEqual(model.page, .dictationKey)
        let dictationTimer = scheduler.current

        state.fnKey = true
        dictationTimer?.fire()
        XCTAssertEqual(model.page, .dictationKey)
        XCTAssertTrue(dictationTimer?.isCancelled == false)
        model.advance()
        XCTAssertEqual(model.page, .model)
        XCTAssertTrue(dictationTimer?.isCancelled == true)
    }

    func testLeavingPermissionPageStopsPolling() {
        let state = ProbeState()
        state.fnKey = false
        let scheduler = ManualScheduler()
        let defaults = makeDefaults()
        defaults.set(
            true,
            forKey: OnboardingModel.completedKey
        )
        let model = OnboardingModel(
            probes: state.probes,
            defaults: defaults,
            signingIdentity: noSigningIdentity,
            timerScheduler: scheduler.scheduler,
            loginItem: makeLoginItem()
        )
        let timer = scheduler.current

        model.skipDictationKey()

        XCTAssertEqual(model.page, .model)
        XCTAssertTrue(timer?.isCancelled == true)
    }

    func testGoBackDefinesEveryPageTransition() {
        let state = ProbeState()
        state.microphone = false
        state.accessibility = false
        state.fnKey = false
        let transitions: [
            (from: OnboardingModel.Page, to: OnboardingModel.Page)
        ] = [
            (.welcome, .welcome),
            (.microphone, .welcome),
            (.accessibility, .microphone),
            (.dictationKey, .accessibility),
            (.model, .dictationKey),
            (.done, .model),
        ]

        for transition in transitions {
            let model = OnboardingModel(
                probes: state.probes,
                defaults: makeDefaults(),
                signingIdentity: noSigningIdentity,
                timerScheduler: ManualScheduler().scheduler,
                loginItem: makeLoginItem()
            )
            model.show(page: transition.from)

            model.goBack()

            XCTAssertEqual(
                model.page,
                transition.to,
                "\(transition.from) should return to "
                    + "\(transition.to)"
            )
        }
    }

    func testGoBackDoesNotSkipGrantedPermissionPages() {
        let microphoneState = ProbeState()
        microphoneState.microphone = false
        microphoneState.accessibility = false
        let microphoneModel = OnboardingModel(
            probes: microphoneState.probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )
        microphoneModel.show(page: .accessibility)
        microphoneState.microphone = true

        microphoneModel.goBack()

        XCTAssertEqual(microphoneModel.page, .microphone)

        let accessibilityState = ProbeState()
        accessibilityState.accessibility = false
        let accessibilityModel = OnboardingModel(
            probes: accessibilityState.probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )
        accessibilityModel.show(page: .dictationKey)
        accessibilityState.accessibility = true

        accessibilityModel.goBack()

        XCTAssertEqual(accessibilityModel.page, .accessibility)
    }

    func testGoBackPreservesSelectionsAndLoginItemState() {
        let state = ProbeState()
        state.fnKey = false
        let model = OnboardingModel(
            probes: state.probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )
        let selected = Registry.find("whisper-small.en")!
        model.selectDictationKey(.mic)
        model.selectModel(selected)
        model.setLoginItem(true)
        model.show(page: .done)

        model.goBack()

        XCTAssertEqual(model.page, .model)
        XCTAssertEqual(model.dictationKey, .mic)
        XCTAssertTrue(
            model.currentBinding.hasSamePhysicalKey(as: .mic)
        )
        XCTAssertEqual(model.selectedModelID, selected.id)
        XCTAssertEqual(model.loginItemEnabled, true)
    }

    func testGoBackKeepsPollingTheCurrentPermissionPage() {
        let state = ProbeState()
        state.microphone = false
        state.accessibility = false
        state.fnKey = false
        let scheduler = ManualScheduler()
        let model = OnboardingModel(
            probes: state.probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: scheduler.scheduler,
            loginItem: makeLoginItem()
        )
        model.show(page: .accessibility)

        model.goBack()

        XCTAssertEqual(model.page, .microphone)

        state.microphone = true
        scheduler.current?.fire()
        XCTAssertEqual(model.page, .accessibility)

        state.accessibility = true
        scheduler.current?.fire()
        XCTAssertEqual(model.page, .dictationKey)
    }

    func testGoBackStartsPollingWhenReturningToDictationKey() {
        let state = ProbeState()
        state.fnKey = false
        let scheduler = ManualScheduler()
        let model = OnboardingModel(
            probes: state.probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: scheduler.scheduler,
            loginItem: makeLoginItem()
        )
        model.show(page: .model)
        XCTAssertTrue(scheduler.timers.isEmpty)

        model.goBack()

        XCTAssertEqual(model.page, .dictationKey)
        XCTAssertEqual(scheduler.timers.count, 1)
        XCTAssertTrue(scheduler.current?.isCancelled == false)
    }

    func testTimerIsCancelledWhenModelIsDeallocated() {
        let state = ProbeState()
        state.microphone = false
        let scheduler = ManualScheduler()
        weak var weakModel: OnboardingModel?

        autoreleasepool {
            let model = OnboardingModel(
                probes: state.probes,
                defaults: makeDefaults(),
                signingIdentity: noSigningIdentity,
                timerScheduler: scheduler.scheduler,
                loginItem: makeLoginItem()
            )
            model.advance()
            weakModel = model
            XCTAssertNotNil(weakModel)
        }

        XCTAssertNil(weakModel)
        XCTAssertTrue(
            scheduler.current?.isCancelled == true
        )
    }

    func testFinishPersistsCompletionAndCurrentSigningRequirement() {
        let defaults = makeDefaults()
        let model = OnboardingModel(
            probes: ProbeState().probes,
            defaults: defaults,
            signingIdentity: OnboardingSigningIdentity {
                "anchor apple generic"
                    + " and identifier otis"
            },
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )
        var finishCount = 0
        model.onFinished = { finishCount += 1 }

        model.finish()

        XCTAssertTrue(
            defaults.bool(
                forKey: OnboardingModel.completedKey
            )
        )
        XCTAssertEqual(
            defaults.string(
                forKey:
                    OnboardingModel.signingRequirementKey
            ),
            "anchor apple generic"
                + " and identifier otis"
        )
        XCTAssertEqual(finishCount, 1)
    }

    func testFinishDoesNotEraseRequirementWhenIdentityIsUnavailable() {
        let defaults = makeDefaults()
        defaults.set(
            "saved requirement",
            forKey: OnboardingModel.signingRequirementKey
        )
        let model = OnboardingModel(
            probes: ProbeState().probes,
            defaults: defaults,
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )

        model.finish()

        XCTAssertEqual(
            defaults.string(
                forKey:
                    OnboardingModel.signingRequirementKey
            ),
            "saved requirement"
        )
    }

    func testChangedSigningRequirementMarksAccessibilityRowStale() {
        let defaults = makeDefaults()
        defaults.set(
            "old requirement",
            forKey: OnboardingModel.signingRequirementKey
        )

        let model = OnboardingModel(
            probes: ProbeState().probes,
            defaults: defaults,
            signingIdentity: OnboardingSigningIdentity {
                "new requirement"
            },
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )

        XCTAssertTrue(model.staleAccessibilityRow)
    }

    func testMatchingOrUnavailableSigningIdentityIsNotStale() {
        let defaults = makeDefaults()
        defaults.set(
            "same requirement",
            forKey: OnboardingModel.signingRequirementKey
        )

        let matching = OnboardingModel(
            probes: ProbeState().probes,
            defaults: defaults,
            signingIdentity: OnboardingSigningIdentity {
                "same requirement"
            },
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )
        let unavailable = OnboardingModel(
            probes: ProbeState().probes,
            defaults: defaults,
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )

        XCTAssertFalse(matching.staleAccessibilityRow)
        XCTAssertFalse(
            unavailable.staleAccessibilityRow
        )
    }

    func testWelcomePublishesRestoredBasePermissionsBeforeFinish() {
        let state = ProbeState()
        state.microphone = false
        state.accessibility = false
        state.fnKey = false
        let scheduler = ManualScheduler()
        let model = OnboardingModel(
            probes: state.probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: scheduler.scheduler,
            loginItem: makeLoginItem()
        )
        var readiness: [Bool] = []
        var finished = false
        model.onPermissionsChanged = { readiness.append($0) }
        model.onFinished = { finished = true }

        state.microphone = true
        scheduler.current?.fire()

        XCTAssertFalse(readiness.contains(true))
        XCTAssertEqual(model.page, .welcome)
        XCTAssertFalse(finished)

        state.accessibility = true
        scheduler.current?.fire()

        XCTAssertEqual(readiness.last, true)
        XCTAssertEqual(model.page, .welcome)
        XCTAssertFalse(finished)
        XCTAssertTrue(scheduler.current?.isCancelled == true)
    }

    func testDoneRefreshDetectsRevocationAndPollsUntilRecovery() {
        let state = ProbeState()
        let defaults = makeDefaults()
        defaults.set(
            true,
            forKey: OnboardingModel.completedKey
        )
        let scheduler = ManualScheduler()
        let model = OnboardingModel(
            probes: state.probes,
            defaults: defaults,
            signingIdentity: noSigningIdentity,
            timerScheduler: scheduler.scheduler,
            loginItem: makeLoginItem()
        )
        var readiness: [Bool] = []
        model.onPermissionsChanged = { readiness.append($0) }

        state.accessibility = false
        model.refreshPermissions()

        XCTAssertEqual(readiness.last, false)
        XCTAssertEqual(model.page, .done)

        state.accessibility = true
        scheduler.current?.fire()

        XCTAssertEqual(readiness.last, true)
        XCTAssertEqual(model.page, .done)
        XCTAssertTrue(scheduler.current?.isCancelled == true)
    }

    func testPermissionRefreshNeverPublishesReadyForSwappedGrants() {
        let state = ProbeState()
        state.microphone = false
        let model = OnboardingModel(
            probes: state.probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )
        var readiness: [Bool] = []
        model.onPermissionsChanged = { readiness.append($0) }

        state.microphone = true
        state.accessibility = false
        model.refreshPermissions()
        XCTAssertFalse(readiness.contains(true))

        state.microphone = false
        state.accessibility = true
        model.refreshPermissions()
        XCTAssertFalse(readiness.contains(true))

        state.microphone = true
        model.refreshPermissions()
        XCTAssertEqual(readiness.last, true)
    }

    func testRevokedPermissionReopensOnlyFirstFailingPage() {
        let state = ProbeState()
        let defaults = makeDefaults()
        defaults.set(
            true,
            forKey: OnboardingModel.completedKey
        )
        let scheduler = ManualScheduler()
        let model = OnboardingModel(
            probes: state.probes,
            defaults: defaults,
            signingIdentity: noSigningIdentity,
            timerScheduler: scheduler.scheduler,
            loginItem: makeLoginItem()
        )
        XCTAssertEqual(model.page, .done)

        state.accessibility = false
        state.fnKey = false
        model.reopenForRevokedPermissions()

        XCTAssertEqual(model.page, .accessibility)
        XCTAssertNotNil(scheduler.current)
    }

    func testReopenDoesNothingWhenPermissionsRemainGranted() {
        let defaults = makeDefaults()
        defaults.set(
            true,
            forKey: OnboardingModel.completedKey
        )
        let model = OnboardingModel(
            probes: ProbeState().probes,
            defaults: defaults,
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )

        model.reopenForRevokedPermissions()

        XCTAssertEqual(model.page, .done)
    }

    func testPermissionActionsForwardAndPollingObservesGrant() {
        let state = ProbeState()
        state.microphone = false
        let scheduler = ManualScheduler()
        let model = OnboardingModel(
            probes: state.probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: scheduler.scheduler,
            loginItem: makeLoginItem()
        )
        var microphoneRequests = 0
        var openedPane: String?
        model.onRequestMicrophone = {
            microphoneRequests += 1
        }
        model.onOpenSettings = { openedPane = $0 }

        model.advance()
        model.requestMicrophone()
        model.openSettings(pane: "Privacy_Microphone")
        state.microphone = true
        scheduler.current?.fire()

        XCTAssertEqual(microphoneRequests, 1)
        XCTAssertEqual(
            openedPane, "Privacy_Microphone"
        )
        XCTAssertEqual(model.page, .dictationKey)
    }

    func testSelectCustomFiresAlternateBindingAndStays() {
        let state = ProbeState()
        state.fnKey = false
        let defaults = makeDefaults()
        defaults.set(
            true,
            forKey: OnboardingModel.completedKey
        )
        let model = OnboardingModel(
            probes: state.probes,
            defaults: defaults,
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )
        var captureRequests = 0
        model.onUseAlternateBinding = {
            captureRequests += 1
        }
        var cancellationRequests = 0
        model.onCancelAlternateBinding = {
            cancellationRequests += 1
        }

        model.selectDictationKey(.custom)

        XCTAssertEqual(model.page, .dictationKey)
        XCTAssertEqual(model.dictationKey, .custom)
        XCTAssertEqual(captureRequests, 1)
        XCTAssertEqual(cancellationRequests, 0)
        if case .ok = model.dictationKeyStatus.status {
        } else {
            XCTFail(
                "custom choice should have ok status"
            )
        }
    }

    func testSelectMicFiresBindingAndWaitsForContinue() {
        let state = ProbeState()
        state.fnKey = false
        state.dictationShortcut = true
        let defaults = makeDefaults()
        defaults.set(
            true,
            forKey: OnboardingModel.completedKey
        )
        let model = OnboardingModel(
            probes: state.probes,
            defaults: defaults,
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )
        var selectedBinding:
            KeybindingListener.KeyBinding?
        model.onSelectBinding = {
            selectedBinding = $0
        }
        var cancellationRequests = 0
        model.onCancelAlternateBinding = {
            cancellationRequests += 1
        }

        model.selectDictationKey(.mic)

        XCTAssertTrue(
            selectedBinding?.hasSamePhysicalKey(
                as: .mic
            ) == true
        )
        XCTAssertEqual(cancellationRequests, 1)
        XCTAssertEqual(model.page, .dictationKey)
        model.advance()
        XCTAssertEqual(model.page, .model)
    }

    func testSelectFnCancelsCaptureBeforeApplyingBinding() {
        let model = OnboardingModel(
            probes: ProbeState().probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )
        var events: [String] = []
        model.onCancelAlternateBinding = {
            events.append("cancel")
        }
        model.onSelectBinding = { binding in
            XCTAssertTrue(binding.hasSamePhysicalKey(as: .fn))
            events.append("apply")
        }

        model.selectDictationKey(.custom)
        model.selectDictationKey(.fn)

        XCTAssertEqual(events, ["cancel", "apply"])
    }

    func testDictationShortcutFailBlocksFnChoice() {
        let state = ProbeState()
        state.fnKey = true
        state.dictationShortcut = false
        let defaults = makeDefaults()
        defaults.set(
            true,
            forKey: OnboardingModel.completedKey
        )
        let model = OnboardingModel(
            probes: state.probes,
            defaults: defaults,
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )

        XCTAssertEqual(model.page, .dictationKey)
        XCTAssertEqual(model.dictationKey, .fn)
        if case .fail = model.dictationKeyStatus.status {
        } else {
            XCTFail(
                "fn + shortcut fail should fail"
            )
        }
    }

    func testBindingChangedUpdatesDictationKey() {
        let model = OnboardingModel(
            probes: ProbeState().probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )
        XCTAssertEqual(model.dictationKey, .fn)

        model.bindingChanged(.mic)

        XCTAssertEqual(model.dictationKey, .mic)
        XCTAssertTrue(
            model.currentBinding.hasSamePhysicalKey(
                as: .mic
            )
        )
    }

    func testSkipDictationKeyReachesModelPage() {
        let state = ProbeState()
        state.fnKey = false
        let defaults = makeDefaults()
        defaults.set(
            true,
            forKey: OnboardingModel.completedKey
        )
        let model = OnboardingModel(
            probes: state.probes,
            defaults: defaults,
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )

        model.skipDictationKey()

        XCTAssertEqual(model.page, .model)
    }

    func testFirstFailingPageWithFnOkDictationShortcutFail() {
        let state = ProbeState()
        state.fnKey = true
        state.dictationShortcut = false
        let defaults = makeDefaults()
        defaults.set(
            true,
            forKey: OnboardingModel.completedKey
        )
        let model = OnboardingModel(
            probes: state.probes,
            defaults: defaults,
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: makeLoginItem()
        )

        XCTAssertEqual(model.page, .dictationKey)
    }

    func testModelAndLoginItemSelectionsUpdateConsumerState() {
        let loginItem = makeLoginItem()
        let model = OnboardingModel(
            probes: ProbeState().probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: loginItem
        )
        let selected = Registry.find("cohere-transcribe-4bit")!
        var selectedID: String?
        model.onSelectModel = { selectedID = $0.id }

        model.selectModel(selected)
        model.setLoginItem(true)

        XCTAssertEqual(
            model.selectedModelID, selected.id
        )
        XCTAssertEqual(selectedID, selected.id)
        XCTAssertEqual(model.loginItemEnabled, true)
        XCTAssertEqual(loginItem.isEnabled, true)

        loginItem.setEnabled(false)

        XCTAssertEqual(model.loginItemEnabled, false)
    }

    func testSharedLoginItemPublishesAndCoalescesAsyncReads() async {
        let initial = LoginItemRead()
        let refreshed = LoginItemRead()
        var actualEnabled = false
        let loginItem = makeLoginItem(
            reads: [initial, refreshed],
            applyEnabled: { _ in
                XCTFail("Unexpected login item write")
                return .init(enabled: actualEnabled)
            }
        )
        let first = makeModel(loginItem: loginItem)
        let second = PreferencesModel(
            loginItem: loginItem,
            mode: .dictation,
            recordingBinding: .fn,
            modeSwitchBinding: .key23,
            microphones: MicrophoneSelection(
                uid: nil,
                name: nil,
                loadDevices: { [] },
                observeDeviceChanges: false
            ),
            modelSnapshot: ModelMenuSnapshot(
                selectedModelID: nil, activeModelID: nil
            ),
            history: TranscriptHistory(
                fileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathComponent("history.json")
            )
        )

        XCTAssertNil(first.loginItemEnabled)
        XCTAssertNil(second.loginItem.isEnabled)
        loginItem.refresh()
        loginItem.refresh()
        await fulfillment(of: [initial.started], timeout: 1)

        loginItem.refresh()
        XCTAssertNil(first.loginItemEnabled)
        initial.resume(returning: actualEnabled)
        await waitForLoginItem(loginItem, enabled: false)
        XCTAssertEqual(first.loginItemEnabled, false)
        XCTAssertEqual(second.loginItem.isEnabled, false)

        actualEnabled = true
        first.show(page: .done)
        second.refreshForPresentation()
        await fulfillment(of: [refreshed.started], timeout: 1)
        XCTAssertEqual(first.loginItemEnabled, false)
        XCTAssertEqual(second.loginItem.isEnabled, false)

        refreshed.resume(returning: actualEnabled)
        await waitForLoginItem(loginItem, enabled: true)
        XCTAssertEqual(first.loginItemEnabled, true)
        XCTAssertEqual(second.loginItem.isEnabled, true)
    }

    func testShowingDoneRefreshesExternalLoginChangesEveryTime() async {
        var actualEnabled = false
        let loginItem = LoginItemState(
            isAvailable: true,
            readEnabled: { actualEnabled },
            applyEnabled: { enabled in
                actualEnabled = enabled
                return .init(enabled: actualEnabled)
            }
        )
        let model = makeModel(loginItem: loginItem)
        let other = makeModel(loginItem: loginItem)
        await waitForLoginItem(loginItem, enabled: false)

        actualEnabled = true
        model.show(page: .done)
        await waitForLoginItem(loginItem, enabled: true)

        XCTAssertEqual(model.page, .done)
        XCTAssertEqual(model.loginItemEnabled, true)
        XCTAssertEqual(other.loginItemEnabled, true)

        actualEnabled = false
        model.show(page: .done)
        await waitForLoginItem(loginItem, enabled: false)

        XCTAssertEqual(model.page, .done)
        XCTAssertEqual(model.loginItemEnabled, false)
        XCTAssertEqual(other.loginItemEnabled, false)
    }

    func testLoginItemWriteKeepsMainActorResponsive() async {
        let write = LoginItemWrite()
        let service = LoginItemService(writes: [write])
        let loginItem = makeLoginItem(service: service)
        let model = makeModel(loginItem: loginItem)
        let other = makeModel(loginItem: loginItem)
        await waitForLoginItem(loginItem, enabled: false)

        model.setLoginItem(true)

        XCTAssertEqual(model.loginItemEnabled, true)
        XCTAssertEqual(other.loginItemEnabled, true)
        XCTAssertFalse(service.enabled)
        XCTAssertNil(model.loginItemError)
        await fulfillment(of: [write.started], timeout: 1)

        let mainActorProgress = expectation(description: "main actor ran")
        Task { @MainActor in
            mainActorProgress.fulfill()
        }
        await fulfillment(of: [mainActorProgress], timeout: 1)

        XCTAssertFalse(service.enabled)
        XCTAssertEqual(loginItem.isEnabled, true)
        write.resume(enabled: true)
        await fulfillment(of: [write.returned], timeout: 1)
        XCTAssertTrue(service.enabled)
        XCTAssertEqual(model.loginItemEnabled, true)
        XCTAssertEqual(other.loginItemEnabled, true)
    }

    func testLateStartupReadCannotClearPresentationRefresh() async {
        let stale = LoginItemRead()
        let refreshed = LoginItemRead()
        let write = LoginItemWrite()
        let service = LoginItemService(writes: [write])
        let loginItem = makeLoginItem(
            reads: [stale, refreshed],
            applyEnabled: { await service.apply($0) }
        )
        let model = makeModel(loginItem: loginItem)
        await fulfillment(of: [stale.started], timeout: 1)

        model.setLoginItem(true)
        XCTAssertEqual(model.loginItemEnabled, true)
        await fulfillment(of: [write.started], timeout: 1)
        write.resume(enabled: true)
        await fulfillment(of: [write.returned], timeout: 1)

        model.show(page: .done)
        await fulfillment(of: [refreshed.started], timeout: 1)
        // Deliberately return a stale response despite cancellation.
        stale.resume(returning: false)
        await fulfillment(of: [stale.returned], timeout: 1)
        XCTAssertEqual(model.loginItemEnabled, true)

        // The stale response must not clear the newer refresh's handle.
        model.show(page: .done)
        refreshed.resume(returning: false)
        await waitForLoginItem(loginItem, enabled: false)
        XCTAssertEqual(model.loginItemEnabled, false)
    }

    func testPresentationReadCannotReplaceOptimisticLoginState() async {
        let initial = LoginItemRead()
        let stale = LoginItemRead()
        let write = LoginItemWrite()
        let service = LoginItemService(writes: [write])
        let loginItem = makeLoginItem(
            reads: [initial, stale],
            applyEnabled: { await service.apply($0) }
        )
        let model = makeModel(loginItem: loginItem)
        await fulfillment(of: [initial.started], timeout: 1)
        initial.resume(returning: false)
        await waitForLoginItem(loginItem, enabled: false)
        model.show(page: .done)
        await fulfillment(of: [stale.started], timeout: 1)

        model.setLoginItem(true)
        await fulfillment(of: [write.started], timeout: 1)
        model.show(page: .done)
        stale.resume(returning: false)
        await fulfillment(of: [stale.returned], timeout: 1)

        XCTAssertEqual(model.loginItemEnabled, true)
        XCTAssertFalse(service.enabled)
        write.resume(enabled: true)
        await fulfillment(of: [write.returned], timeout: 1)
        XCTAssertEqual(model.loginItemEnabled, true)
        XCTAssertTrue(service.enabled)
    }

    func testFailedLoginItemWriteRollsBackSharedStateAndRecovers() async {
        let failure = NSError(
            domain: "LoginItemTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Registration failed"]
        )
        let failed = LoginItemWrite()
        let recovery = LoginItemWrite()
        let service = LoginItemService(
            enabled: true, writes: [failed, recovery]
        )
        let loginItem = makeLoginItem(service: service)
        let model = makeModel(loginItem: loginItem)
        let other = makeModel(loginItem: loginItem)
        await waitForLoginItem(loginItem, enabled: true)

        model.setLoginItem(false)

        XCTAssertEqual(model.loginItemEnabled, false)
        XCTAssertEqual(other.loginItemEnabled, false)
        XCTAssertNil(model.loginItemError)
        await fulfillment(of: [failed.started], timeout: 1)
        failed.resume(enabled: true, error: failure)
        await fulfillment(of: [failed.returned], timeout: 1)
        await waitForLoginItem(loginItem, enabled: true)

        XCTAssertEqual(model.loginItemEnabled, true)
        XCTAssertEqual(other.loginItemEnabled, true)
        XCTAssertEqual(model.loginItemError, failure.localizedDescription)
        XCTAssertEqual(other.loginItemError, failure.localizedDescription)

        // Recovery may originate from any surface using the shared state.
        loginItem.setEnabled(false)
        XCTAssertEqual(model.loginItemEnabled, false)
        XCTAssertEqual(other.loginItemEnabled, false)
        XCTAssertNil(model.loginItemError)
        XCTAssertNil(other.loginItemError)
        await fulfillment(of: [recovery.started], timeout: 1)
        recovery.resume(enabled: false)
        await fulfillment(of: [recovery.returned], timeout: 1)

        XCTAssertFalse(service.enabled)
        XCTAssertEqual(model.loginItemEnabled, false)
        XCTAssertEqual(other.loginItemEnabled, false)
        XCTAssertNil(model.loginItemError)
        XCTAssertNil(other.loginItemError)
    }

    func testLatestToggleSerializesWritesAndIgnoresObsoleteFailure() async {
        let first = LoginItemWrite()
        let latest = LoginItemWrite()
        let service = LoginItemService(writes: [first, latest])
        let loginItem = makeLoginItem(service: service)
        let model = makeModel(loginItem: loginItem)
        let other = makeModel(loginItem: loginItem)
        await waitForLoginItem(loginItem, enabled: false)

        model.setLoginItem(!(model.loginItemEnabled ?? false))
        await fulfillment(of: [first.started], timeout: 1)
        model.setLoginItem(!(model.loginItemEnabled ?? false))
        XCTAssertEqual(model.loginItemEnabled, false)
        XCTAssertEqual(other.loginItemEnabled, false)

        let observation = loginItem.$isEnabled.sink { enabled in
            XCTAssertEqual(enabled, false, "An obsolete result must not flash")
        }
        let errorObservation = loginItem.$error.sink { error in
            XCTAssertNil(error, "An obsolete failure must not be presented")
        }
        first.resume(
            enabled: true,
            error: NSError(domain: "ObsoleteLoginItemWrite", code: 1)
        )
        await fulfillment(of: [latest.started], timeout: 1)

        XCTAssertEqual(service.requests, [true, false])
        XCTAssertTrue(service.enabled)
        XCTAssertEqual(model.loginItemEnabled, false)
        XCTAssertEqual(other.loginItemEnabled, false)
        latest.resume(enabled: false)
        await fulfillment(of: [latest.returned], timeout: 1)
        XCTAssertFalse(service.enabled)
        XCTAssertNil(model.loginItemError)
        withExtendedLifetime((observation, errorObservation)) {}
    }

    func testFastTogglesCoalesceWhenActualStateMatchesLatestIntent() async {
        let first = LoginItemWrite()
        let service = LoginItemService(writes: [first])
        let loginItem = makeLoginItem(service: service)
        let model = makeModel(loginItem: loginItem)
        await waitForLoginItem(loginItem, enabled: false)

        model.setLoginItem(!(model.loginItemEnabled ?? false))
        await fulfillment(of: [first.started], timeout: 1)
        model.setLoginItem(!(model.loginItemEnabled ?? false))
        XCTAssertEqual(model.loginItemEnabled, false)
        model.setLoginItem(!(model.loginItemEnabled ?? false))
        XCTAssertEqual(model.loginItemEnabled, true)

        first.resume(enabled: true)
        await fulfillment(of: [first.returned], timeout: 1)

        XCTAssertEqual(service.requests, [true])
        XCTAssertTrue(service.enabled)
        XCTAssertEqual(model.loginItemEnabled, true)
        XCTAssertNil(model.loginItemError)
    }

    func testLoginItemWriteReconcilesSuccessAwaitingApproval() async {
        let write = LoginItemWrite()
        let service = LoginItemService(writes: [write])
        let loginItem = makeLoginItem(service: service)
        let model = makeModel(loginItem: loginItem)
        await waitForLoginItem(loginItem, enabled: false)

        loginItem.setEnabled(true)

        XCTAssertEqual(loginItem.isEnabled, true)
        XCTAssertEqual(model.loginItemEnabled, true)
        await fulfillment(of: [write.started], timeout: 1)
        // Registration can succeed while system approval is pending.
        write.resume(enabled: false)
        await waitForLoginItem(loginItem, enabled: false)

        XCTAssertEqual(model.loginItemEnabled, false)
        XCTAssertNil(model.loginItemError)
        XCTAssertEqual(service.requests, [true])
    }

    func testUnavailableLoginItemRejectsOnboardingChange() async {
        let loginItem = LoginItemState(
            isAvailable: false,
            readEnabled: { false },
            applyEnabled: { _ in
                XCTFail("Unavailable login item must not be changed")
                return .init(enabled: false)
            }
        )
        let model = makeModel(loginItem: loginItem)

        model.setLoginItem(true)
        await waitForLoginItem(loginItem, enabled: false)

        XCTAssertEqual(model.loginItemEnabled, false)
        XCTAssertNil(model.loginItemError)
    }

    private final class LoginItemRead {
        let started = XCTestExpectation(description: "login read started")
        let returned = XCTestExpectation(description: "login read returned")
        private var continuation: CheckedContinuation<Bool, Never>?

        @MainActor
        func value() async -> Bool {
            let enabled = await withCheckedContinuation { continuation in
                self.continuation = continuation
                started.fulfill()
            }
            // The injected read and publication run on MainActor, with no
            // intervening suspension after this return.
            returned.fulfill()
            return enabled
        }

        func resume(returning enabled: Bool) {
            continuation?.resume(returning: enabled)
            continuation = nil
        }
    }

    private func makeLoginItem(
        reads: [LoginItemRead],
        applyEnabled:
            @escaping @MainActor (Bool) async -> LoginItemState.WriteResult
    ) -> LoginItemState {
        var nextRead = 0
        return LoginItemState(
            isAvailable: true,
            readEnabled: {
                guard nextRead < reads.count else {
                    XCTFail("Unexpected overlapping login item read")
                    return false
                }
                let read = reads[nextRead]
                nextRead += 1
                return await read.value()
            },
            applyEnabled: applyEnabled
        )
    }

    @MainActor
    private final class LoginItemWrite {
        let started = XCTestExpectation(description: "login write started")
        let returned = XCTestExpectation(description: "login write returned")
        private var continuation:
            CheckedContinuation<LoginItemState.WriteResult, Never>?

        func value() async -> LoginItemState.WriteResult {
            let result = await withCheckedContinuation { continuation in
                self.continuation = continuation
                started.fulfill()
            }
            returned.fulfill()
            return result
        }

        func resume(enabled: Bool, error: Error? = nil) {
            continuation?.resume(
                returning: .init(enabled: enabled, error: error)
            )
            continuation = nil
        }
    }

    @MainActor
    private final class LoginItemService {
        private(set) var enabled: Bool
        private(set) var requests: [Bool] = []
        private let writes: [LoginItemWrite]
        private var isApplying = false

        init(enabled: Bool = false, writes: [LoginItemWrite]) {
            self.enabled = enabled
            self.writes = writes
        }

        func apply(_ requested: Bool) async -> LoginItemState.WriteResult {
            guard !isApplying else {
                XCTFail("Login item service operations must not overlap")
                return .init(enabled: enabled)
            }
            guard requests.count < writes.count else {
                XCTFail("Unexpected or duplicate login item operation")
                return .init(enabled: enabled)
            }
            let write = writes[requests.count]
            requests.append(requested)
            isApplying = true
            let result = await write.value()
            enabled = result.enabled
            isApplying = false
            return result
        }
    }

    private func makeLoginItem(
        service: LoginItemService
    ) -> LoginItemState {
        LoginItemState(
            isAvailable: true,
            readEnabled: { service.enabled },
            applyEnabled: { await service.apply($0) }
        )
    }

    private func waitForLoginItem(
        _ loginItem: LoginItemState,
        enabled: Bool
    ) async {
        let updated = expectation(description: "login status published")
        let observation = loginItem.$isEnabled
            .filter { $0 == enabled }
            .prefix(1)
            .sink { _ in updated.fulfill() }
        await fulfillment(of: [updated], timeout: 1)
        withExtendedLifetime(observation) {}
    }

    private func makeModel(
        loginItem: LoginItemState
    ) -> OnboardingModel {
        OnboardingModel(
            probes: ProbeState().probes,
            defaults: makeDefaults(),
            signingIdentity: noSigningIdentity,
            timerScheduler: ManualScheduler().scheduler,
            loginItem: loginItem
        )
    }

    private func makeLoginItem() -> LoginItemState {
        var enabled = false
        return LoginItemState(
            isAvailable: true,
            readEnabled: { enabled },
            applyEnabled: { requested in
                enabled = requested
                return .init(enabled: enabled)
            }
        )
    }

    private var noSigningIdentity:
        OnboardingSigningIdentity {
        OnboardingSigningIdentity { nil }
    }

    private func makeDefaults() -> UserDefaults {
        let suite =
            "OnboardingModelTests.\(UUID().uuidString)"
        suites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(
            forName: suite
        )
        return defaults
    }

}
