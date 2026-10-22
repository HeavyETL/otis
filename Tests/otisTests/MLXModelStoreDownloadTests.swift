import XCTest

@testable import otis

enum TestError: Error { case failed }

final class MLXModelStoreDownloadTests: XCTestCase {
    func testRepeatedSameIDRequestsShareOneOperation() async throws {
        let model = try XCTUnwrap(
            Registry.find("whisper-base.en")
        )
        let reached = expectation(description: "download started")
        let secondCompleted = expectation(
            description: "second caller completed"
        )
        secondCompleted.isInverted = true
        let subscriberAdded = expectation(
            description: "second subscriber added"
        )
        let release = ReleaseGate()
        let calls = LockedInt()
        let registry = ModelDownloadRegistry(
            download: { _, _ in
                calls.increment()
                reached.fulfill()
                await release.wait()
            },
            onSubscriberAdded: { _ in
                subscriberAdded.fulfill()
            }
        )
        let first = Task { try await registry.ensureDownloaded(model) }
        defer { cleanup(first, opening: release) }
        guard await observe(reached) else { return }
        let second = Task {
            try await registry.ensureDownloaded(
                model,
                onProgress: { _, _, _, _ in }
            )
            secondCompleted.fulfill()
        }
        defer { cleanup(second) }
        guard await observe(subscriberAdded) else { return }
        let invertedResult = await XCTWaiter().fulfillment(
            of: [secondCompleted],
            timeout: 0.05
        )
        XCTAssertEqual(invertedResult, .completed)
        XCTAssertEqual(calls.value, 1)
        release.open()
        try await values(of: first, second)
        XCTAssertEqual(calls.value, 1)
    }

    func testSameIDAndRevisionSharesCompletedOperation() async throws {
        let model = try XCTUnwrap(
            Registry.find("whisper-base.en")
        )
        let calls = LockedInt()
        let registry = ModelDownloadRegistry { _, _ in
            calls.increment()
        }

        try await registry.ensureDownloaded(model)
        try await registry.ensureDownloaded(model)

        XCTAssertEqual(calls.value, 1)
    }

    func testSameIDWithConflictingRevisionIsRejected() async throws {
        let model = try XCTUnwrap(
            Registry.find("whisper-base.en")
        )
        let conflicting = modelWithRevision(
            model,
            revision: String(repeating: "f", count: 40)
        )
        let started = expectation(description: "download started")
        let release = ReleaseGate()
        let calls = LockedInt()
        let registry = ModelDownloadRegistry { _, _ in
            calls.increment()
            started.fulfill()
            await release.wait()
        }
        let first = Task {
            try await registry.ensureDownloaded(model)
        }
        defer { cleanup(first, opening: release) }
        guard await observe(started) else { return }

        do {
            try await registry.ensureDownloaded(conflicting)
            XCTFail("conflicting revision should be rejected")
        } catch {
        }
        XCTAssertEqual(calls.value, 1)

        release.open()
        try await first.value
    }

    func testProgressFansOutToLaterSameIDWaiter() async throws {
        let model = try XCTUnwrap(
            Registry.find("whisper-base.en")
        )
        let reached = expectation(description: "initial progress sent")
        let subscriberAdded = expectation(
            description: "second subscriber added"
        )
        let release = ReleaseGate()
        let firstProgress = LockedInt()
        let secondProgress = LockedInt()
        let registry = ModelDownloadRegistry(
            download: { model, progress in
                progress?(model.id, 1, 2, .downloading)
                reached.fulfill()
                await release.wait()
                progress?(model.id, 2, 2, .downloading)
            },
            onSubscriberAdded: { _ in subscriberAdded.fulfill() }
        )
        let first = Task {
            try await registry.ensureDownloaded(
                model
            ) { _, _, _, _ in
                firstProgress.increment()
            }
        }
        defer { cleanup(first, opening: release) }
        guard await observe(reached) else { return }
        let second = Task {
            try await registry.ensureDownloaded(
                model
            ) { _, _, _, _ in
                secondProgress.increment()
            }
        }
        defer { cleanup(second) }
        guard await observe(subscriberAdded) else { return }
        release.open()
        try await values(of: first, second)
        XCTAssertEqual(firstProgress.value, 2)
        XCTAssertEqual(secondProgress.value, 1)
    }

    func testSuccessfulOperationIsRetainedForLaterRequest() async throws {
        let model = try XCTUnwrap(
            Registry.find("whisper-base.en")
        )
        let calls = LockedInt()
        let registry = ModelDownloadRegistry { _, _ in
            calls.increment()
        }
        try await registry.ensureDownloaded(model)
        try await registry.ensureDownloaded(model)
        XCTAssertEqual(calls.value, 1)
    }

    func testDifferentIDsRunConcurrently() async throws {
        let firstModel = try XCTUnwrap(
            Registry.find("whisper-base.en")
        )
        let secondModel = try XCTUnwrap(
            Registry.find("whisper-small.en")
        )
        let firstStarted = expectation(
            description: "first download started"
        )
        let secondStarted = expectation(
            description: "second download started"
        )
        let firstRelease = ReleaseGate()
        let secondRelease = ReleaseGate()
        let registry = ModelDownloadRegistry { model, _ in
            if model.id == firstModel.id {
                firstStarted.fulfill()
                await firstRelease.wait()
            } else {
                secondStarted.fulfill()
                await secondRelease.wait()
            }
        }
        let first = Task {
            try await registry.ensureDownloaded(firstModel)
        }
        let second = Task {
            try await registry.ensureDownloaded(secondModel)
        }
        defer {
            cleanup(first, opening: firstRelease)
            cleanup(second, opening: secondRelease)
        }
        guard await observe([firstStarted, secondStarted]) else {
            return
        }
        firstRelease.open()
        secondRelease.open()
        try await values(of: first, second)
    }

    func testFailedOperationCanBeRetried() async throws {
        let model = try XCTUnwrap(
            Registry.find("whisper-base.en")
        )
        let firstStarted = expectation(
            description: "first attempt started"
        )
        let secondStarted = expectation(
            description: "retry started"
        )
        let firstRelease = ReleaseGate()
        let secondRelease = ReleaseGate()
        let calls = LockedInt()
        let registry = ModelDownloadRegistry { _, _ in
            let attempt = calls.incrementAndGet()
            if attempt == 1 {
                firstStarted.fulfill()
                await firstRelease.wait()
                throw TestError.failed
            }
            secondStarted.fulfill()
            await secondRelease.wait()
        }
        let first = Task {
            try await registry.ensureDownloaded(model)
        }
        defer { cleanup(first, opening: firstRelease) }
        guard await observe(firstStarted) else { return }
        firstRelease.open()
        do {
            try await first.value
            XCTFail("first operation should fail")
        } catch TestError.failed {
        } catch {
            XCTFail("unexpected first-operation error: \(error)")
        }
        let second = Task {
            try await registry.ensureDownloaded(model)
        }
        defer { cleanup(second, opening: secondRelease) }
        guard await observe(secondStarted) else { return }
        secondRelease.open()
        try await second.value
        XCTAssertEqual(calls.value, 2)
    }

    func testStaleProgressFromFailedAttemptCannotReachRetryWaiter()
        async throws {
        let model = try XCTUnwrap(
            Registry.find("whisper-base.en")
        )
        let firstStarted = expectation(description: "first attempt started")
        let secondStarted = expectation(description: "retry started")
        let firstRelease = ReleaseGate()
        let secondRelease = ReleaseGate()
        let calls = LockedInt()
        let firstProgress = LockedInt()
        let secondProgress = LockedInt()
        let closures = LockedProgressClosures()
        let registry = ModelDownloadRegistry { _, progress in
            let attempt = calls.incrementAndGet()
            closures.store(progress, for: attempt)
            if attempt == 1 {
                progress?(model.id, 1, 2, .downloading)
                firstStarted.fulfill()
                await firstRelease.wait()
                throw TestError.failed
            }
            secondStarted.fulfill()
            await secondRelease.wait()
            progress?(model.id, 2, 2, .downloading)
        }

        let first = Task {
            try await registry.ensureDownloaded(
                model
            ) { _, _, _, _ in
                firstProgress.increment()
            }
        }
        defer { cleanup(first, opening: firstRelease) }
        guard await observe(firstStarted) else { return }
        firstRelease.open()
        do {
            try await first.value
            XCTFail("first operation should fail")
        } catch TestError.failed {
        } catch {
            XCTFail("unexpected first-operation error: \(error)")
        }

        let second = Task {
            try await registry.ensureDownloaded(
                model
            ) { _, _, _, _ in
                secondProgress.increment()
            }
        }
        defer { cleanup(second, opening: secondRelease) }
        guard await observe(secondStarted) else { return }
        closures.invoke(attempt: 1, modelID: model.id)
        XCTAssertEqual(firstProgress.value, 2)
        XCTAssertEqual(secondProgress.value, 0)
        closures.invoke(attempt: 2, modelID: model.id)
        XCTAssertEqual(firstProgress.value, 2)
        XCTAssertEqual(secondProgress.value, 1)
        secondRelease.open()
        try await second.value
        XCTAssertEqual(calls.value, 2)
        XCTAssertEqual(secondProgress.value, 2)
    }

    func testCompletedOperationDoesNotDeliverProgressToLaterWaiter()
        async throws {
        let model = try XCTUnwrap(
            Registry.find("whisper-base.en")
        )
        let started = expectation(description: "download started")
        let release = ReleaseGate()
        let registry = ModelDownloadRegistry { model, progress in
            progress?(model.id, 1, 2, .downloading)
            started.fulfill()
            await release.wait()
            progress?(model.id, 2, 2, .downloading)
        }
        let progress = LockedInt()
        let operation = Task {
            try await registry.ensureDownloaded(
                model
            ) { _, _, _, _ in
                progress.increment()
            }
        }
        defer { cleanup(operation, opening: release) }
        guard await observe(started) else { return }
        release.open()
        try await operation.value
        XCTAssertEqual(progress.value, 2)

        let laterProgress = LockedInt()
        try await registry.ensureDownloaded(
            model
        ) { _, _, _, _ in
            laterProgress.increment()
        }
        XCTAssertEqual(laterProgress.value, 0)
    }

    private func modelWithRevision(
        _ model: ModelSpec,
        revision: String
    ) -> ModelSpec {
        ModelSpec(
            id: model.id,
            displayName: model.displayName,
            description: model.description,
            engine: model.engine,
            engineID: model.engineID,
            revision: revision,
            downloadBytes: model.downloadBytes,
            parameterCount: model.parameterCount,
            estimatedMemoryBytes: model.estimatedMemoryBytes,
            languages: model.languages,
            curatedTier: model.curatedTier,
            license: model.license,
            validation: model.validation,
            supportsVerbatim: model.supportsVerbatim
        )
    }

    private func makeCacheDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "mlx-download-tests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
    }

    private func observe(
        _ expectations: [XCTestExpectation],
        timeout: TimeInterval = 1,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async -> Bool {
        let result = await XCTWaiter().fulfillment(
            of: expectations,
            timeout: timeout
        )
        guard result == .completed else {
            XCTFail(
                "Expectation observation failed: \(result)",
                file: file,
                line: line
            )
            return false
        }
        return true
    }

    private func observe(
        _ expectation: XCTestExpectation,
        timeout: TimeInterval = 1,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async -> Bool {
        await observe(
            [expectation],
            timeout: timeout,
            file: file,
            line: line
        )
    }

    private func values(
        of first: Task<Void, Error>,
        _ second: Task<Void, Error>
    ) async throws {
        let firstResult = await first.result
        let secondResult = await second.result
        try firstResult.get()
        try secondResult.get()
    }

    private func cleanup(
        _ task: Task<Void, Error>,
        opening gate: ReleaseGate? = nil
    ) {
        task.cancel()
        gate?.open()
    }

}

private final class ReleaseGate: @unchecked Sendable {
    private let lock = NSLock()
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    private var isOpen = false

    init() {
        var stored: AsyncStream<Void>.Continuation?
        stream = AsyncStream { stored = $0 }
        continuation = stored!
    }

    func wait() async {
        guard !Task.isCancelled else { return }
        for await _ in stream {
            return
        }
    }

    func open() {
        lock.withLock {
            guard !isOpen else { return }
            isOpen = true
            continuation.finish()
        }
    }
}

private final class LockedInt: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0
    var value: Int { lock.withLock { storage } }
    func increment() { _ = incrementAndGet() }
    func incrementAndGet() -> Int {
        lock.withLock {
            storage += 1
            return storage
        }
    }
}

private final class LockedProgressClosures: @unchecked Sendable {
    typealias Progress = MLXModelStore.DownloadProgress

    private let lock = NSLock()
    private var storage: [Int: Progress] = [:]

    func store(_ progress: Progress?, for attempt: Int) {
        lock.withLock {
            storage[attempt] = progress
        }
    }

    func invoke(attempt: Int, modelID: String) {
        let progress = lock.withLock { storage[attempt] }
        progress?(modelID, 99, 100, .downloading)
    }
}
