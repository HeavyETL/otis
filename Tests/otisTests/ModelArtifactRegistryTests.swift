import Foundation
import XCTest

@testable import otis

@MainActor
final class ModelArtifactRegistryTests: XCTestCase {
    func testEnglishPrimariesShareTokenizerAndSileroOperations() async throws {
        let base = try XCTUnwrap(Registry.find("whisper-base.en"))
        let small = try XCTUnwrap(Registry.find("whisper-small.en"))
        let recorder = ArtifactOperationRecorder(
            gatedIDs: [
                ModelArtifacts.englishTokenizer.id,
                ModelArtifacts.silero.id,
            ]
        )
        let registry = makeRegistry(recorder: recorder)

        async let first: Void = registry.ensureDownloaded(base)
        async let second: Void = registry.ensureDownloaded(small)
        guard
            await waitForStart(
                recorder,
                id: ModelArtifacts.englishTokenizer.id
            )
        else {
            await recorder.open(ModelArtifacts.englishTokenizer.id)
            await recorder.open(ModelArtifacts.silero.id)
            return
        }
        await recorder.open(ModelArtifacts.englishTokenizer.id)
        guard await waitForStart(recorder, id: ModelArtifacts.silero.id)
        else {
            await recorder.open(ModelArtifacts.silero.id)
            return
        }
        await recorder.open(ModelArtifacts.silero.id)
        try await first
        try await second

        let baseCount = await recorder.count(base.id)
        let smallCount = await recorder.count(small.id)
        let tokenizerCount = await recorder.count(
            ModelArtifacts.englishTokenizer.id
        )
        let sileroCount = await recorder.count(ModelArtifacts.silero.id)
        XCTAssertEqual(baseCount, 1)
        XCTAssertEqual(smallCount, 1)
        XCTAssertEqual(tokenizerCount, 1)
        XCTAssertEqual(sileroCount, 1)
    }

    func testRequiredTokenizerFailureCanRetry() async throws {
        let model = try XCTUnwrap(Registry.find("whisper-base.en"))
        let recorder = ArtifactOperationRecorder(
            failures: [ModelArtifacts.englishTokenizer.id: 1]
        )
        let registry = makeRegistry(recorder: recorder)

        do {
            try await registry.ensureDownloaded(model)
            XCTFail("expected tokenizer failure")
        } catch RegistryTestError.injectedFailure {
        }
        try await registry.ensureDownloaded(model)

        let tokenizerCount = await recorder.count(
            ModelArtifacts.englishTokenizer.id
        )
        let sileroCount = await recorder.count(ModelArtifacts.silero.id)
        XCTAssertEqual(tokenizerCount, 2)
        XCTAssertEqual(sileroCount, 1)
    }

    func testOptionalVADFailureDoesNotFailOrFabricateBytes() async throws {
        let model = try XCTUnwrap(Registry.find("whisper-base.en"))
        let recorder = ArtifactOperationRecorder(
            failures: [ModelArtifacts.silero.id: 1]
        )
        let progress = ProgressRecorder()
        let registry = makeRegistry(recorder: recorder)

        try await registry.ensureDownloaded(model) { id, done, total, _ in
            progress.append(id: id, done: done, total: total)
        }

        let sileroCount = await recorder.count(ModelArtifacts.silero.id)
        XCTAssertEqual(sileroCount, 1)
        XCTAssertEqual(progress.events.last?.done, 20)
        XCTAssertEqual(progress.events.last?.total, 20)
        XCTAssertFalse(
            progress.events.contains { $0.done > 20 || $0.total > 20 }
        )
    }

    func testTerminalProgressWaitsForRequiredAndOptionalAttempt() async throws {
        let model = try XCTUnwrap(Registry.find("whisper-base.en"))
        let recorder = ArtifactOperationRecorder(
            gatedIDs: [ModelArtifacts.silero.id]
        )
        let progress = ProgressRecorder()
        let registry = makeRegistry(recorder: recorder)

        let task = Task {
            try await registry.ensureDownloaded(model) { id, done, total, _ in
                progress.append(id: id, done: done, total: total)
            }
        }
        guard await waitForStart(recorder, id: ModelArtifacts.silero.id)
        else {
            await recorder.open(ModelArtifacts.silero.id)
            _ = try? await task.value
            return
        }

        XCTAssertFalse(
            progress.events.contains { $0.total > 0 && $0.done == $0.total }
        )
        XCTAssertEqual(progress.events.last?.done, 0)
        XCTAssertEqual(progress.events.last?.total, 0)
        await recorder.open(ModelArtifacts.silero.id)
        try await task.value

        XCTAssertEqual(progress.events.last?.done, 30)
        XCTAssertEqual(progress.events.last?.total, 30)
    }

    func testCachedStagesDoNotFabricateTransferredBytes() async throws {
        let model = try XCTUnwrap(Registry.find("whisper-base.en"))
        let recorder = ArtifactOperationRecorder(cached: true)
        let progress = ProgressRecorder()
        let registry = makeRegistry(recorder: recorder)

        try await registry.ensureDownloaded(model) { id, done, total, _ in
            progress.append(id: id, done: done, total: total)
        }

        XCTAssertEqual(progress.events.last?.done, 0)
        XCTAssertEqual(progress.events.last?.total, 0)
        XCTAssertFalse(progress.events.contains { $0.done > 0 || $0.total > 0 })
    }

    private func makeRegistry(
        recorder: ArtifactOperationRecorder
    ) -> ModelDownloadRegistry {
        ModelDownloadRegistry(
            artifactDownload: { artifact, progress in
                try await recorder.run(
                    id: artifact.id,
                    progress: progress
                )
            },
            download: { model, progress in
                try await recorder.run(id: model.id, progress: progress)
            }
        )
    }

    private func waitForStart(
        _ recorder: ArtifactOperationRecorder,
        id: String
    ) async -> Bool {
        let started = expectation(description: "\(id) started")
        await recorder.onStarted(id) { started.fulfill() }
        let result = await XCTWaiter().fulfillment(
            of: [started],
            timeout: 1
        )
        if result != .completed {
            XCTFail("timed out waiting for \(id)")
            return false
        }
        return true
    }
}

private enum RegistryTestError: Error {
    case injectedFailure
}

private struct ProgressEvent: Sendable {
    let id: String
    let done: Int64
    let total: Int64
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ProgressEvent] = []

    var events: [ProgressEvent] { lock.withLock { storage } }

    func append(id: String, done: Int64, total: Int64) {
        lock.withLock {
            storage.append(ProgressEvent(id: id, done: done, total: total))
        }
    }
}

private actor ArtifactOperationRecorder {
    private let gatedIDs: Set<String>
    private let cached: Bool
    private var failures: [String: Int]
    private var counts: [String: Int] = [:]
    private var opened: Set<String> = []
    private var startObservers: [String: [@Sendable () -> Void]] = [:]
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    init(
        gatedIDs: Set<String> = [],
        failures: [String: Int] = [:],
        cached: Bool = false
    ) {
        self.gatedIDs = gatedIDs
        self.failures = failures
        self.cached = cached
    }

    func run(
        id: String,
        progress: MLXModelStore.DownloadProgress?
    ) async throws {
        counts[id, default: 0] += 1
        notifyStartWaiters(id)
        if gatedIDs.contains(id), !opened.contains(id) {
            await withCheckedContinuation { continuation in
                waiters[id, default: []].append(continuation)
            }
        }
        if failures[id, default: 0] > 0 {
            failures[id, default: 0] -= 1
            throw RegistryTestError.injectedFailure
        }
        guard !cached else { return }
        progress?("artifact", 10, 10, .downloading)
    }

    func count(_ id: String) -> Int { counts[id, default: 0] }

    func onStarted(
        _ id: String,
        _ observer: @escaping @Sendable () -> Void
    ) {
        if counts[id, default: 0] > 0 {
            observer()
        } else {
            startObservers[id, default: []].append(observer)
        }
    }

    func open(_ id: String) {
        opened.insert(id)
        let current = waiters.removeValue(forKey: id) ?? []
        current.forEach { $0.resume() }
    }

    private func notifyStartWaiters(_ id: String) {
        let observers = startObservers.removeValue(forKey: id) ?? []
        observers.forEach { $0() }
    }
}
