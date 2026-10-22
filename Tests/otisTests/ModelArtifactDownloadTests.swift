import CryptoKit
import Foundation
import XCTest

@testable import otis

final class ModelArtifactDownloadTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        super.tearDown()
    }

    func testDirectDownloadUsesPinnedEscapedURLAndTrustsBeforeCompletion()
        async throws {
        let root = try makeDirectory()
        let contents = Data("pinned payload".utf8)
        let artifact = artifact(
            revision: "0123456789abcdef",
            files: [
                sha256File(
                    path: "nested/model weights#1.bin", contents: contents)
            ])
        let calls = TransferRecorder()
        let progress = ProgressRecorder()
        let transport = transport(direct: {
            source, destination, size, onBytes in
            calls.record(source: source, size: size)
            try contents.write(to: destination)
            onBytes?(size / 2)
            onBytes?(size)
        })

        try await MLXModelStore.download(
            artifact, cacheRoot: root,
            onProgress: { message, completed, total, _ in
                let directory = MLXModelStore.artifactDir(
                    for: artifact, cacheRoot: root)
                progress.record(
                    message: message, completed: completed, total: total,
                    trusted: ModelArtifactVerification.isVerified(
                        artifact, at: directory))
            }, transport: transport)

        let request = try XCTUnwrap(calls.snapshot().only)
        XCTAssertEqual(
            request.source.absoluteString,
            "https://huggingface.co/tests/pinned-repository/resolve/"
                + "0123456789abcdef/nested/model%20weights%231.bin")
        XCTAssertEqual(request.size, Int64(contents.count))
        let halfway = progress.snapshot().filter {
            $0.completed * 2 == $0.total && $0.total > 0
        }
        XCTAssertEqual(halfway.count, 1)
        let halfwayEvent = try XCTUnwrap(halfway.first)
        XCTAssertFalse(halfwayEvent.trusted)
        XCTAssertTrue(isVerified(artifact, cacheRoot: root))
        assertTerminalCompletionOnlyAfterTrust(progress.snapshot())
    }

    func testValidLegacyFilesCreateReceiptWithoutTransfer() async throws {
        let root = try makeDirectory()
        let first = Data("existing-one".utf8)
        let second = Data("existing-two".utf8)
        let artifact = artifact(files: [
            sha256File(path: "first.bin", contents: first),
            sha256File(path: "nested/second.bin", contents: second),
        ])
        try writeFiles(artifact, contents: [first, second], cacheRoot: root)
        let calls = TransferRecorder()
        let progress = ProgressRecorder()

        try await MLXModelStore.download(
            artifact, cacheRoot: root, onProgress: progress.callback,
            transport: recordingTransport(calls))

        XCTAssertTrue(calls.snapshot().isEmpty)
        XCTAssertTrue(isVerified(artifact, cacheRoot: root))
        XCTAssertEqual(progress.snapshot().filter { $0.total > 0 }, [])
        XCTAssertEqual(progress.snapshot().last?.completed, 0)
        XCTAssertEqual(progress.snapshot().last?.total, 0)
    }

    func testSameSizeWrongDownloadIsRepairedWithinRetryBound() async throws {
        let root = try makeDirectory()
        let expected = Data("correct".utf8)
        let wrong = Data("wr0ng!!".utf8)
        XCTAssertEqual(wrong.count, expected.count)
        let artifact = artifact(files: [
            sha256File(path: "weights.bin", contents: expected)
        ])
        let attempts = AttemptCounter()
        let transport = transport(direct: { _, destination, size, onBytes in
            let attempt = attempts.next()
            try (attempt == 1 ? wrong : expected).write(to: destination)
            onBytes?(size)
        })

        try await MLXModelStore.download(
            artifact, cacheRoot: root, transport: transport)

        XCTAssertEqual(attempts.value, 2)
        XCTAssertEqual(
            try Data(contentsOf: artifactURL(artifact, root, "weights.bin")),
            expected)
        XCTAssertTrue(isVerified(artifact, cacheRoot: root))
    }

    func testReceiptReuseSkipsWorkAndMissingFileReacquires() async throws {
        let root = try makeDirectory()
        let contents = Data("receipt payload".utf8)
        let artifact = artifact(files: [
            sha256File(path: "weights.bin", contents: contents)
        ])
        let initialCalls = TransferRecorder()
        let initialTransport = transport(direct: {
            source, destination, size, onBytes in
            initialCalls.record(kind: .direct, source: source, size: size)
            try contents.write(to: destination)
            onBytes?(size)
        })
        try await MLXModelStore.download(
            artifact, cacheRoot: root, transport: initialTransport)
        XCTAssertEqual(initialCalls.snapshot().count, 1)

        let reuseCalls = TransferRecorder()
        let reuseProgress = ProgressRecorder()
        try await MLXModelStore.download(
            artifact, cacheRoot: root, onProgress: reuseProgress.callback,
            transport: recordingTransport(reuseCalls))
        XCTAssertTrue(reuseCalls.snapshot().isEmpty)
        XCTAssertTrue(reuseProgress.snapshot().isEmpty)

        try FileManager.default.removeItem(
            at: artifactURL(artifact, root, "weights.bin"))
        let repairCalls = TransferRecorder()
        let repairTransport = transport(direct: {
            source, destination, size, onBytes in
            repairCalls.record(kind: .direct, source: source, size: size)
            try contents.write(to: destination)
            onBytes?(size)
        })
        try await MLXModelStore.download(
            artifact, cacheRoot: root, transport: repairTransport)

        XCTAssertEqual(repairCalls.snapshot().count, 1)
        XCTAssertTrue(isVerified(artifact, cacheRoot: root))
    }

    func testProgressCountsOnlyPendingNetworkBytes() async throws {
        let root = try makeDirectory()
        let retained = Data(repeating: 0x41, count: 23)
        let pending = Data(repeating: 0x42, count: 7)
        let artifact = artifact(files: [
            sha256File(path: "retained.bin", contents: retained),
            sha256File(path: "pending.bin", contents: pending),
        ])
        let retainedURL = artifactURL(artifact, root, "retained.bin")
        try FileManager.default.createDirectory(
            at: retainedURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try retained.write(to: retainedURL)
        let progress = ProgressRecorder()
        let transport = transport(direct: { _, destination, size, onBytes in
            try pending.write(to: destination)
            onBytes?(3)
            onBytes?(size)
        })

        try await MLXModelStore.download(
            artifact, cacheRoot: root, onProgress: progress.callback,
            transport: transport)

        let numeric = progress.snapshot().filter { $0.total > 0 }
        XCTAssertFalse(numeric.isEmpty)
        XCTAssertTrue(numeric.allSatisfy { $0.total == Int64(pending.count) })
        XCTAssertEqual(numeric.last?.completed, Int64(pending.count))
        XCTAssertNotEqual(
            numeric.last?.total, Int64(retained.count + pending.count))
    }

    func testLargeFileFallsBackFromXetToDirect() async throws {
        let root = try makeDirectory()
        let contents = Data(repeating: 0x5a, count: 16 * 1024 * 1024)
        let artifact = artifact(files: [
            sha256File(path: "large.bin", contents: contents)
        ])
        let calls = TransferRecorder()
        let transport = transport(
            xet: { source, _, size, _ in
                calls.record(kind: .xet, source: source, size: size)
                throw TestTransferError.unavailable
            },
            direct: { source, destination, size, onBytes in
                calls.record(kind: .direct, source: source, size: size)
                try contents.write(to: destination)
                onBytes?(size)
            })

        try await MLXModelStore.download(
            artifact, cacheRoot: root, transport: transport)

        XCTAssertEqual(calls.snapshot().map(\.kind), [.xet, .direct])
        XCTAssertTrue(isVerified(artifact, cacheRoot: root))
    }

    func testCancellationDuringXetBlocksDirectFallback() async throws {
        let root = try makeDirectory()
        let contents = Data(repeating: 0x33, count: 16 * 1024 * 1024)
        let artifact = artifact(files: [
            sha256File(path: "large.bin", contents: contents)
        ])
        let xetStarted = expectation(description: "Xet transfer started")
        let calls = TransferRecorder()
        let transport = transport(
            xet: { source, _, size, _ in
                calls.record(kind: .xet, source: source, size: size)
                xetStarted.fulfill()
                try await Task.sleep(for: .seconds(60))
            },
            direct: { source, _, size, _ in
                calls.record(kind: .direct, source: source, size: size)
            })
        let task = Task {
            try await MLXModelStore.download(
                artifact, cacheRoot: root, transport: transport)
        }
        let startResult = await XCTWaiter().fulfillment(
            of: [xetStarted], timeout: 1)
        guard startResult == .completed else {
            task.cancel()
            _ = try? await task.value
            XCTFail("Xet transfer did not start: \(startResult)")
            return
        }

        task.cancel()
        do {
            try await task.value
            XCTFail("Cancelled Xet transfer unexpectedly succeeded")
        } catch is CancellationError {} catch {
            XCTFail("Expected cancellation, got \(error)")
        }

        XCTAssertEqual(calls.snapshot().map(\.kind), [.xet])
        XCTAssertFalse(isVerified(artifact, cacheRoot: root))
    }

    private func artifact(
        revision: String = "cafebabedeadbeef", files: [ModelArtifact.File]
    ) -> ModelArtifact {
        ModelArtifact(
            repository: "tests/pinned-repository", revision: revision,
            files: files)
    }

    private func sha256File(path: String, contents: Data) -> ModelArtifact.File {
        ModelArtifact.File(
            path: path, size: Int64(contents.count),
            checksum: .sha256(
                SHA256.hash(data: contents).map { String(format: "%02x", $0) }
                    .joined()))
    }

    private func artifactURL(
        _ artifact: ModelArtifact, _ root: URL, _ path: String
    ) -> URL {
        MLXModelStore.artifactDir(for: artifact, cacheRoot: root)
            .appendingPathComponent(path)
    }

    private func isVerified(_ artifact: ModelArtifact, cacheRoot: URL) -> Bool {
        ModelArtifactVerification.isVerified(
            artifact,
            at: MLXModelStore.artifactDir(for: artifact, cacheRoot: cacheRoot))
    }

    private func writeFiles(
        _ artifact: ModelArtifact, contents: [Data], cacheRoot: URL
    ) throws {
        XCTAssertEqual(artifact.files.count, contents.count)
        for (file, data) in zip(artifact.files, contents) {
            let url = artifactURL(artifact, cacheRoot, file.path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try data.write(to: url)
        }
    }

    private func transport(
        xet: @escaping MLXModelStore.Transfer = { _, _, _, _ in
            throw TestTransferError.unexpected
        }, direct: @escaping MLXModelStore.Transfer
    ) -> MLXModelStore.Transport {
        MLXModelStore.Transport(xet: xet, direct: direct)
    }

    private func recordingTransport(_ recorder: TransferRecorder)
        -> MLXModelStore.Transport {
        transport(
            xet: { source, _, size, _ in
                recorder.record(kind: .xet, source: source, size: size)
                throw TestTransferError.unexpected
            },
            direct: { source, _, size, _ in
                recorder.record(kind: .direct, source: source, size: size)
                throw TestTransferError.unexpected
            })
    }

    private func assertTerminalCompletionOnlyAfterTrust(
        _ events: [ProgressEvent], file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let terminal = events.filter {
            guard $0.total > 0 else { return false }
            let percent = Double($0.completed) / Double($0.total) * 100
            return percent.rounded() >= 100
        }
        XCTAssertEqual(terminal.count, 1, file: file, line: line)
        XCTAssertTrue(
            terminal.allSatisfy(\.trusted),
            "Numeric completion was reported before receipt trust", file: file,
            line: line)
        XCTAssertFalse(
            events.contains {
                guard $0.message.hasPrefix("Verifying "), $0.total > 0 else {
                    return false
                }
                let percent = Double($0.completed) / Double($0.total) * 100
                return percent.rounded() >= 100
            }, file: file, line: line)
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("otis-artifact-download-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        return directory
    }
}

private enum TransferKind: Equatable {
    case xet
    case direct
}

private struct TransferRequest {
    let kind: TransferKind
    let source: URL
    let size: Int64
}

private final class TransferRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [TransferRequest] = []

    func record(kind: TransferKind = .direct, source: URL, size: Int64) {
        lock.lock()
        requests.append(TransferRequest(kind: kind, source: source, size: size))
        lock.unlock()
    }

    func snapshot() -> [TransferRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

private struct ProgressEvent: Equatable {
    let message: String
    let completed: Int64
    let total: Int64
    let trusted: Bool
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [ProgressEvent] = []

    var callback: MLXModelStore.DownloadProgress {
        { [self] message, completed, total, _ in
            record(
                message: message, completed: completed, total: total,
                trusted: false)
        }
    }

    func record(message: String, completed: Int64, total: Int64, trusted: Bool) {
        lock.lock()
        events.append(
            ProgressEvent(
                message: message, completed: completed, total: total,
                trusted: trusted))
        lock.unlock()
    }

    func snapshot() -> [ProgressEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

private final class AttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private enum TestTransferError: Error {
    case unavailable
    case unexpected
}

extension Array {
    fileprivate var only: Element? { count == 1 ? self[0] : nil }
}
