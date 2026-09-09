import CryptoKit
import Foundation
import XCTest

@testable import otis

@MainActor final class PinnedModelStartupTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    func testFreshLifecycleReacquiresMissingExplicitLaunchModel() async throws {
        let launchModel = try XCTUnwrap(Registry.find("whisper-base.en"))
        let root = try makeRoot()
        let artifacts = try syntheticArtifacts(for: launchModel)

        let firstRegistry = makeRegistry(root: root, artifacts: artifacts)
        let first = makeLifecycle(
            model: launchModel, root: root, registry: firstRegistry,
            artifacts: artifacts)
        try await first.prepareInitialActivation()
        XCTAssertEqual(first.snapshot.selectedModelID, launchModel.id)
        XCTAssertEqual(first.snapshot.activeModelID, launchModel.id)
        try assertReceipts(artifacts, root: root)

        try FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true)
        let freshRegistry = makeRegistry(root: root, artifacts: artifacts)
        let freshLifecycle = makeLifecycle(
            model: launchModel, root: root, registry: freshRegistry,
            artifacts: artifacts)
        try await freshLifecycle.prepareInitialActivation()

        XCTAssertEqual(freshLifecycle.snapshot.selectedModelID, launchModel.id)
        XCTAssertEqual(freshLifecycle.snapshot.activeModelID, launchModel.id)
        try assertReceipts(artifacts, root: root)
    }

    func testInitialAcquisitionFailurePreventsWarmUp() async throws {
        let model = try XCTUnwrap(Registry.find("whisper-base.en"))
        let warmUps = StartupCounter()
        let registry = ModelDownloadRegistry(
            artifactDownload: { _, _ in },
            download: { _, _ in throw StartupTestError.acquisitionFailed })
        let lifecycle = ModelLifecycle(
            launchModel: model, launchTranscriber: MLXTranscriber(model: model),
            readyModelIDs: [], downloadRegistry: registry,
            warmUp: { _ in warmUps.increment() }, persistActivation: { _ in })

        do {
            try await lifecycle.prepareInitialActivation()
            XCTFail("expected acquisition failure")
        } catch {
            XCTAssertTrue(
                error.localizedDescription.contains("acquisitionFailed"))
        }
        XCTAssertEqual(warmUps.value, 0)
        XCTAssertNil(lifecycle.snapshot.activeModelID)
        XCTAssertNotNil(lifecycle.snapshot.failures[model.id])
    }

    private func makeLifecycle(
        model: ModelSpec, root: URL, registry: ModelDownloadRegistry,
        artifacts: [String: ModelArtifact]
    ) -> ModelLifecycle {
        ModelLifecycle(
            launchModel: model,
            launchTranscriber: MLXTranscriber(model: model, cacheRoot: root),
            readyModelIDs: [], downloadRegistry: registry,
            warmUp: { _ in
                guard let primary = artifacts[model.id] else {
                    throw StartupTestError.missingArtifact
                }
                let tokenizer = ModelArtifacts.englishTokenizer
                guard
                    ModelArtifactVerification.isVerified(
                        primary,
                        at: MLXModelStore.artifactDir(
                            for: primary, cacheRoot: root)),
                    let syntheticTokenizer = artifacts[tokenizer.id],
                    ModelArtifactVerification.isVerified(
                        syntheticTokenizer,
                        at: MLXModelStore.artifactDir(
                            for: syntheticTokenizer, cacheRoot: root))
                else { throw StartupTestError.receiptMissing }
            }, persistActivation: { _ in })
    }

    private func makeRegistry(root: URL, artifacts: [String: ModelArtifact])
        -> ModelDownloadRegistry {
        let transport = MLXModelStore.Transport(
            xet: syntheticTransfer(artifacts: artifacts),
            direct: syntheticTransfer(artifacts: artifacts))
        return ModelDownloadRegistry(
            artifactDownload: { artifact, callback in
                guard let mapped = artifacts[artifact.id] else {
                    throw StartupTestError.missingArtifact
                }
                try await MLXModelStore.download(
                    mapped, cacheRoot: root, onProgress: callback,
                    transport: transport)
            },
            download: { model, callback in
                guard let artifact = artifacts[model.id] else {
                    throw StartupTestError.missingArtifact
                }
                try await MLXModelStore.download(
                    artifact, cacheRoot: root, onProgress: callback,
                    transport: transport)
            })
    }

    private func syntheticTransfer(artifacts: [String: ModelArtifact])
        -> MLXModelStore.Transfer {
        let payloads = Dictionary(
            artifacts.values.flatMap(\.files).map {
                ($0.path, Data("synthetic:\($0.path)".utf8))
            }, uniquingKeysWith: { first, _ in first })
        return { source, destination, expectedSize, onBytes in
            guard let payload = payloads[source.lastPathComponent],
                payload.count == expectedSize
            else { throw StartupTestError.missingPayload }
            try payload.write(to: destination)
            onBytes?(Int64(payload.count))
        }
    }

    private func syntheticArtifacts(for model: ModelSpec) throws -> [String:
        ModelArtifact] {
        let primary = try XCTUnwrap(ModelArtifacts.primary(for: model))
        let tokenizer = ModelArtifacts.englishTokenizer
        let silero = ModelArtifacts.silero
        return [
            model.id: synthetic(primary), tokenizer.id: synthetic(tokenizer),
            silero.id: synthetic(silero),
        ]
    }

    private func synthetic(_ artifact: ModelArtifact) -> ModelArtifact {
        ModelArtifact(
            repository: artifact.repository, revision: artifact.revision,
            files: artifact.files.map { file in
                let payload = Data("synthetic:\(file.path)".utf8)
                return ModelArtifact.File(
                    path: file.path, size: Int64(payload.count),
                    checksum: .sha256(
                        SHA256.hash(data: payload).map {
                            String(format: "%02x", $0)
                        }.joined()))
            })
    }

    private func assertReceipts(_ artifacts: [String: ModelArtifact], root: URL)
        throws {
        for artifact in artifacts.values {
            XCTAssertTrue(
                ModelArtifactVerification.isVerified(
                    artifact,
                    at: MLXModelStore.artifactDir(
                        for: artifact, cacheRoot: root)), artifact.id)
        }
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pinned-startup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true)
        roots.append(root)
        return root
    }
}

private enum StartupTestError: LocalizedError {
    case acquisitionFailed
    case missingArtifact
    case missingPayload
    case receiptMissing

    var errorDescription: String? { String(describing: self) }
}

private final class StartupCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int { lock.withLock { storage } }

    func increment() { lock.withLock { storage += 1 } }
}
