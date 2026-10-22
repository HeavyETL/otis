import Foundation
import XCTest
@testable import otis

@MainActor
final class ModelSelectionLifecycleTests: XCTestCase {
    func testSelectionCommitsSynchronouslyWhileStartupIsPinned() throws {
        let a = try XCTUnwrap(Registry.find("whisper-base.en"))
        let b = try XCTUnwrap(Registry.find("whisper-small.en"))
        let lifecycle = makeLifecycle(launch: a)

        lifecycle.select(b)

        XCTAssertEqual(lifecycle.snapshot.selectedModelID, b.id)
        XCTAssertNil(lifecycle.snapshot.activeModelID)
        XCTAssertNotNil(lifecycle.snapshot.downloads[b.id])
    }

    func testRapidABASelectionRejectsStaleWarmUpCompletion() async throws {
        let a = try XCTUnwrap(Registry.find("whisper-base.en"))
        let b = try XCTUnwrap(Registry.find("whisper-small.en"))
        let warmUps = WarmUpCoordinator(gatedID: b.id)
        let persisted = ActivationRecorder()
        let admissions = AdmissionRecorder()
        let lifecycle = makeLifecycle(
            launch: a,
            warmUp: { try await warmUps.warm($0) },
            persist: { persisted.append($0) },
            admissionCompleted: { admissions.append($0) }
        )
        try await activateLaunch(lifecycle, expected: a)
        let initial = try XCTUnwrap(lifecycle.activeTranscriber)

        lifecycle.select(b)
        await waitForGate(warmUps.gate)
        lifecycle.select(a)
        await warmUps.open()
        await waitForAdmission(admissions, modelID: b.id)

        XCTAssertEqual(lifecycle.snapshot.selectedModelID, a.id)
        XCTAssertEqual(lifecycle.snapshot.activeModelID, a.id)
        XCTAssertTrue(lifecycle.activeTranscriber === initial)
        XCTAssertEqual(persisted.values, [])
    }

    func testLateDownloadCannotActivateStaleSelection() async throws {
        let a = try XCTUnwrap(Registry.find("whisper-base.en"))
        let b = try XCTUnwrap(Registry.find("whisper-small.en"))
        let bDownload = AsyncGate()
        let persisted = ActivationRecorder()
        let admissions = AdmissionRecorder()
        let lifecycle = makeLifecycle(
            launch: a,
            download: { model, _ in
                guard model.id == b.id else { return }
                await bDownload.reached()
            },
            persist: { persisted.append($0) },
            admissionCompleted: { admissions.append($0) }
        )
        try await activateLaunch(lifecycle, expected: a)
        let initial = lifecycle.activeTranscriber
        lifecycle.select(b)
        await waitForGate(bDownload)
        lifecycle.select(a)
        await bDownload.open()
        await waitForAdmission(admissions, modelID: b.id)

        XCTAssertEqual(lifecycle.snapshot.selectedModelID, a.id)
        XCTAssertEqual(lifecycle.snapshot.activeModelID, a.id)
        XCTAssertTrue(lifecycle.activeTranscriber === initial)
        XCTAssertEqual(persisted.values, [])
    }

    func testStaleReadySelectionSurfacesDownloadProgress() async throws {
        let a = try XCTUnwrap(Registry.find("whisper-base.en"))
        let b = try XCTUnwrap(Registry.find("whisper-small.en"))
        let bDownload = AsyncGate()
        let lifecycle = makeLifecycle(
            launch: a,
            ready: [b.id],
            download: { model, progress in
                guard model.id == b.id else { return }
                progress?("model.safetensors", 50, 100, .downloading)
                await bDownload.reached()
            }
        )
        try await activateLaunch(lifecycle, expected: a)
        XCTAssertTrue(lifecycle.snapshot.readyModelIDs.contains(b.id))

        lifecycle.select(b)
        await waitForGate(bDownload)
        await waitForDownloadProgress(
            lifecycle,
            modelID: b.id
        )

        XCTAssertFalse(lifecycle.snapshot.readyModelIDs.contains(b.id))
        XCTAssertEqual(
            lifecycle.snapshot.downloads[b.id]?.completedBytes, 50
        )

        await bDownload.open()
        await waitForActive(lifecycle, modelID: b.id)
        XCTAssertTrue(lifecycle.snapshot.readyModelIDs.contains(b.id))
        XCTAssertNil(lifecycle.snapshot.downloads[b.id])
    }

    func testUnpackingProgressSurfacesUnpackingStage() async throws {
        let a = try XCTUnwrap(Registry.find("whisper-base.en"))
        let b = try XCTUnwrap(Registry.find("whisper-small.en"))
        let bDownload = AsyncGate()
        let lifecycle = makeLifecycle(
            launch: a,
            download: { model, progress in
                guard model.id == b.id else { return }
                progress?("Unpacking…", 0, 0, .unpacking)
                await bDownload.reached()
            }
        )
        try await activateLaunch(lifecycle, expected: a)
        var phases: [ModelLifecycle.Phase] = []
        lifecycle.onPhase = { phases.append($0) }

        lifecycle.select(b)
        await waitForGate(bDownload)
        await waitForStage(.unpacking, in: lifecycle, modelID: b.id)

        let download = try XCTUnwrap(lifecycle.snapshot.downloads[b.id])
        XCTAssertEqual(download.stage, .unpacking)
        XCTAssertEqual(MenuBar.downloadStatus(download), "Unpacking…")
        XCTAssertEqual(
            PreferencesModel.modelStatus(for: b, in: lifecycle.snapshot),
            "Unpacking…"
        )
        guard case .downloading(_, _, _, _, let stage)? = phases.last else {
            return XCTFail("expected downloading phase, got \(phases)")
        }
        XCTAssertEqual(stage, .unpacking)

        await bDownload.open()
        await waitForActive(lifecycle, modelID: b.id)
        XCTAssertNil(lifecycle.snapshot.downloads[b.id])
    }

    func testCurrentWarmUpFailurePreservesActiveTranscriber() async throws {
        let a = try XCTUnwrap(Registry.find("whisper-base.en"))
        let b = try XCTUnwrap(Registry.find("whisper-small.en"))
        let failureObserved = expectation(
            description: "warm-up failure surfaced"
        )
        let warmUps = WarmUpCoordinator(failingID: b.id)
        let persisted = ActivationRecorder()
        let lifecycle = makeLifecycle(
            launch: a,
            warmUp: { try await warmUps.warm($0) },
            persist: { persisted.append($0) }
        )
        try await activateLaunch(lifecycle, expected: a)
        let initial = try XCTUnwrap(lifecycle.activeTranscriber)
        lifecycle.onSnapshot = { snapshot in
            if snapshot.failures[b.id] != nil {
                failureObserved.fulfill()
            }
        }

        lifecycle.select(b)
        await fulfillment(of: [failureObserved], timeout: 1)

        XCTAssertEqual(lifecycle.snapshot.selectedModelID, b.id)
        XCTAssertEqual(lifecycle.snapshot.activeModelID, a.id)
        XCTAssertTrue(lifecycle.activeTranscriber === initial)
        XCTAssertNotNil(lifecycle.snapshot.failures[b.id])
        XCTAssertEqual(persisted.values, [])
    }

    func testSnapshotObserverImmediatelyReceivesCurrentState() throws {
        let a = try XCTUnwrap(Registry.find("whisper-base.en"))
        let b = try XCTUnwrap(Registry.find("whisper-small.en"))
        let lifecycle = makeLifecycle(launch: a)
        lifecycle.select(b)
        var snapshots: [ModelMenuSnapshot] = []

        lifecycle.onSnapshot = { snapshots.append($0) }

        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots[0].selectedModelID, b.id)
    }

    func testPhaseObserverImmediatelyReceivesCurrentPhase() throws {
        let a = try XCTUnwrap(Registry.find("whisper-base.en"))
        let lifecycle = makeLifecycle(launch: a)
        var phases: [ModelLifecycle.Phase] = []

        lifecycle.onPhase = { phases.append($0) }

        XCTAssertEqual(phases.count, 1)
        guard case .idle = phases[0] else {
            XCTFail("expected idle phase")
            return
        }
    }

    private func makeLifecycle(
        launch: ModelSpec,
        ready: Set<String> = [],
        download: @escaping ModelDownloadRegistry.Download = { _, _ in },
        warmUp: @escaping ModelLifecycle.WarmUp = { _ in },
        persist: @escaping ModelLifecycle.PersistActivation = { _ in },
        admissionCompleted: @escaping ModelLifecycle.AdmissionCompleted = { _ in
        }
    ) -> ModelLifecycle {
        ModelLifecycle(
            launchModel: launch,
            launchTranscriber: MLXTranscriber(model: launch),
            readyModelIDs: ready,
            downloadRegistry: ModelDownloadRegistry(download: download),
            makeTranscriber: { MLXTranscriber(model: $0) },
            warmUp: warmUp,
            persistActivation: persist,
            admissionCompleted: admissionCompleted
        )
    }

    private func activateLaunch(
        _ lifecycle: ModelLifecycle,
        expected model: ModelSpec
    ) async throws {
        try await lifecycle.prepareInitialActivation()
        XCTAssertEqual(lifecycle.snapshot.activeModelID, model.id)
        lifecycle.enableRuntimeActivation()
    }

    private func waitForActive(
        _ lifecycle: ModelLifecycle,
        modelID: String
    ) async {
        if lifecycle.snapshot.activeModelID == modelID { return }
        let activated = expectation(description: "\(modelID) activated")
        lifecycle.onSnapshot = { snapshot in
            if snapshot.activeModelID == modelID {
                activated.fulfill()
            }
        }
        if lifecycle.snapshot.activeModelID == modelID {
            activated.fulfill()
        }
        await fulfillment(of: [activated], timeout: 1)
        lifecycle.onSnapshot = nil
    }

    private func waitForReady(
        _ lifecycle: ModelLifecycle,
        modelID: String
    ) async {
        if lifecycle.snapshot.readyModelIDs.contains(modelID) { return }
        let ready = expectation(description: "\(modelID) became ready")
        lifecycle.onSnapshot = { snapshot in
            if snapshot.readyModelIDs.contains(modelID) {
                ready.fulfill()
            }
        }
        if lifecycle.snapshot.readyModelIDs.contains(modelID) {
            ready.fulfill()
        }
        await fulfillment(of: [ready], timeout: 1)
        lifecycle.onSnapshot = nil
    }

    private func waitForDownloadProgress(
        _ lifecycle: ModelLifecycle,
        modelID: String
    ) async {
        if lifecycle.snapshot.downloads[modelID]?.completedBytes == 50 {
            return
        }
        let progressObserved = expectation(description: "download progressed")
        lifecycle.onSnapshot = { snapshot in
            if snapshot.downloads[modelID]?.completedBytes == 50 {
                progressObserved.fulfill()
            }
        }
        if lifecycle.snapshot.downloads[modelID]?.completedBytes == 50 {
            progressObserved.fulfill()
        }
        await fulfillment(of: [progressObserved], timeout: 1)
        lifecycle.onSnapshot = nil
    }

    private func waitForStage(
        _ stage: ModelDownloadStage,
        in lifecycle: ModelLifecycle,
        modelID: String
    ) async {
        let observed = expectation(description: "stage \(stage)")
        observed.assertForOverFulfill = false
        lifecycle.onSnapshot = { snapshot in
            if snapshot.downloads[modelID]?.stage == stage {
                observed.fulfill()
            }
        }
        await fulfillment(of: [observed], timeout: 1)
        lifecycle.onSnapshot = nil
    }

    private func waitForGate(_ gate: AsyncGate) async {
        let reached = expectation(description: "gate reached")
        await gate.onReached { reached.fulfill() }
        await fulfillment(of: [reached], timeout: 1)
    }

    private func waitForAdmission(
        _ admissions: AdmissionRecorder,
        modelID: String
    ) async {
        let completed = expectation(
            description: "\(modelID) admission completed"
        )
        admissions.onCompletion(for: modelID) { completed.fulfill() }
        await fulfillment(of: [completed], timeout: 1)
    }
}

private enum LifecycleTestError: Error {
    case warmUpFailed
}

private final class AdmissionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var completed: Set<String> = []
    private var observers: [String: @Sendable () -> Void] = [:]

    func append(_ id: String) {
        let observer = lock.withLock {
            completed.insert(id)
            return observers.removeValue(forKey: id)
        }
        observer?()
    }

    func onCompletion(
        for id: String,
        _ observer: @escaping @Sendable () -> Void
    ) {
        let shouldNotify = lock.withLock {
            if completed.contains(id) { return true }
            observers[id] = observer
            return false
        }
        if shouldNotify { observer() }
    }
}
private final class ActivationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var values: [String] { lock.withLock { storage } }

    func append(_ id: String) {
        lock.withLock { storage.append(id) }
    }
}

private final class WarmUpCoordinator: @unchecked Sendable {
    private let failingID: String?
    private let gatedID: String?
    let gate = AsyncGate()

    init(failingID: String? = nil, gatedID: String? = nil) {
        self.failingID = failingID
        self.gatedID = gatedID
    }

    func warm(_ transcriber: MLXTranscriber) async throws {
        let id = await transcriber.modelID
        if id == failingID { throw LifecycleTestError.warmUpFailed }
        guard id == gatedID else { return }
        await gate.reached()
    }

    func open() async {
        await gate.open()
    }

}

private actor AsyncGate {
    private var reachedState = false
    private var opened = false
    private var reachedObservers: [@Sendable () -> Void] = []
    private var openWaiter: CheckedContinuation<Void, Never>?

    func reached() async {
        reachedState = true
        let observers = reachedObservers
        reachedObservers.removeAll()
        observers.forEach { $0() }
        guard !opened else { return }
        await withCheckedContinuation { continuation in
            if opened {
                continuation.resume()
            } else {
                openWaiter = continuation
            }
        }
    }

    func onReached(_ observer: @escaping @Sendable () -> Void) {
        if reachedState {
            observer()
        } else {
            reachedObservers.append(observer)
        }
    }

    func open() {
        opened = true
        openWaiter?.resume()
        openWaiter = nil
    }
}
