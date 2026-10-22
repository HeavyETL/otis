import CryptoKit
import Foundation
import XCTest

@testable import otis

/// Fixture from Tests/Fixtures/bark/make_fixture.py (constriction 0.5.0 +
/// Underdog's bark_loader decode loop as reference).
final class BarkUnpackerTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        super.tearDown()
    }

    // MARK: - Decoder

    func testStateDictMatchesReferenceByteForByte() throws {
        let expected = try expectedState()
        let reader = try BarkUnpacker.Reader(url: fixture("tiny.bark"))
        XCTAssertEqual(reader.format, "bark-levels-v3")
        XCTAssertEqual(reader.entries.count, expected.count)
        var kinds = Set<String>()
        for entry in reader.entries {
            let tensor = try reader.next(entry)
            let reference = try XCTUnwrap(expected[entry.name], entry.name)
            XCTAssertEqual(tensor.dtype.rawValue, reference.dtype, entry.name)
            XCTAssertEqual(tensor.shape, reference.shape, entry.name)
            XCTAssertEqual(tensor.rawBytes, reference.data, entry.name)
            let compressed = ["zl", "zs", "zr"].contains { entry.flag($0) }
            kinds.insert("\(entry.kind) lzma=\(compressed)")
        }
        XCTAssertEqual(
            kinds,
            [
                "levels2 lzma=true", "levels2 lzma=false",
                "ansint6 lzma=true", "ansint5 lzma=false",
                "raw lzma=true", "raw lzma=false",
            ]
        )
    }

    func testUnpackWritesQuantizedFolderMatchingReference() throws {
        let output = try makeDirectory().appendingPathComponent("out")
        try BarkUnpacker.unpack(
            bark: fixture("tiny.bark"),
            mlxDirectory: fixture("mlx"),
            output: output
        )

        let names = try FileManager.default
            .contentsOfDirectory(atPath: output.path).sorted()
        XCTAssertEqual(names, BarkUnpacker.outputFiles.sorted())
        for name in ["tokenizer.model", "tokenizer.vocab", "vocab.txt"] {
            XCTAssertEqual(
                try Data(contentsOf: output.appendingPathComponent(name)),
                try Data(contentsOf: fixture("mlx/\(name)"))
            )
        }
        XCTAssertEqual(
            try String(
                contentsOf: output.appendingPathComponent("config.json"),
                encoding: .utf8
            ),
            #"{"model": "tiny", "n": 1, "quantization": "#
                + #"{"bits": 4, "group_size": 64, "mode": "affine"}}"#
        )

        let tensors = try safetensors(
            output.appendingPathComponent("model.safetensors")
        )
        for (name, reference) in try expectedUnpacked() {
            let tensor = try XCTUnwrap(tensors[name], name)
            XCTAssertEqual(tensor.dtype, "F16", name)
            XCTAssertEqual(tensor.shape, reference.shape, name)
            XCTAssertEqual(tensor.data, reference.data, name)
        }
        let quantized: [(String, [Int])] = [
            ("encoder.layers.0.feed_forward1.linear1", [8]),
            ("encoder.layers.0.self_attn.linear_q", [5]),
            ("joint.enc", [4]),
            ("joint.pred", [2]),
        ]
        for (base, lead) in quantized {
            XCTAssertEqual(tensors["\(base).weight"]?.dtype, "U32", base)
            XCTAssertEqual(tensors["\(base).weight"]?.shape, lead + [8])
            XCTAssertEqual(tensors["\(base).scales"]?.shape, lead + [1])
            XCTAssertEqual(tensors["\(base).biases"]?.shape, lead + [1])
        }
        XCTAssertNil(tensors["vad_head.weight"])
        XCTAssertNil(
            tensors["encoder.layers.0.conv.batch_norm.num_batches_tracked"]
        )
        XCTAssertEqual(tensors.count, 7 + 4 * 3)
    }

    func testQuantizeMatchesMLXAffineGroupLayout() throws {
        let values = (0..<64).map { Float16(Float($0) / 63) }
        let (packed, scales, biases) = try BarkUnpacker.quantize4(values)
        let scale = scales.withUnsafeBytes { $0.load(as: Float16.self) }
        let bias = biases.withUnsafeBytes { $0.load(as: Float16.self) }
        // The max side wins ties, so the scale is negative, bias the max.
        XCTAssertEqual(scale, Float16(Float(1) / -15))
        XCTAssertEqual(bias, 1)
        XCTAssertEqual(packed.count, 32)
        XCTAssertEqual(packed.first, 0xFF)
        XCTAssertEqual(packed.last, 0x00)
    }

    func testTruncatedBarkFails() throws {
        let data = try Data(contentsOf: fixture("tiny.bark"))
        let directory = try makeDirectory()
        let truncated = directory.appendingPathComponent("short.bark")
        try data.prefix(data.count - 3).write(to: truncated)
        XCTAssertThrowsError(
            try BarkUnpacker.unpack(
                bark: truncated,
                mlxDirectory: fixture("mlx"),
                output: directory.appendingPathComponent("out")
            )
        ) { error in
            XCTAssertEqual(
                error as? BarkUnpacker.Failure,
                BarkUnpacker.Failure("truncated .bark")
            )
        }
    }

    // MARK: - Acquisition

    func testDownloadUnpacksOnceAndReceiptCoversOutput() async throws {
        let root = try makeDirectory()
        let artifact = try barkArtifact()
        let progress = Messages()

        try await MLXModelStore.download(
            artifact,
            cacheRoot: root,
            onProgress: { message, completed, total, _ in
                progress.append(message, completed, total)
            },
            transport: fixtureTransport()
        )

        let directory = MLXModelStore.artifactDir(
            for: artifact,
            cacheRoot: root
        )
        let output = directory.appendingPathComponent("mlx-4bit")
        XCTAssertTrue(
            ModelArtifactVerification.isVerified(artifact, at: directory)
        )
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: output.path)
                .sorted(),
            BarkUnpacker.outputFiles.sorted()
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("model.bark").path
            )
        )
        XCTAssertEqual(try scratchDirectories(in: directory), [])
        let events = progress.snapshot()
        let unpacking = try XCTUnwrap(
            events.firstIndex { $0.message == "Unpacking…" }
        )
        XCTAssertEqual(events[unpacking].total, 0)
        let receipt = try XCTUnwrap(
            events.firstIndex { $0.message == "Saving verification receipt" }
        )
        XCTAssertLessThan(unpacking, receipt)

        let reuse = Messages()
        try await MLXModelStore.download(
            artifact,
            cacheRoot: root,
            onProgress: { message, completed, total, _ in
                reuse.append(message, completed, total)
            },
            transport: failingTransport()
        )
        XCTAssertTrue(reuse.snapshot().isEmpty)
    }

    func testMissingOrPartialOutputIsNotDownloadedAndRepairs() async throws {
        let root = try makeDirectory()
        let artifact = try barkArtifact()
        try await MLXModelStore.download(
            artifact,
            cacheRoot: root,
            transport: fixtureTransport()
        )
        let directory = MLXModelStore.artifactDir(
            for: artifact,
            cacheRoot: root
        )
        let output = directory.appendingPathComponent("mlx-4bit")
        let weights = output.appendingPathComponent("model.safetensors")
        let original = try Data(contentsOf: weights)

        try original.prefix(original.count - 1).write(to: weights)
        XCTAssertFalse(
            ModelArtifactVerification.isVerified(artifact, at: directory)
        )
        try FileManager.default.removeItem(at: weights)
        XCTAssertFalse(
            ModelArtifactVerification.isVerified(artifact, at: directory)
        )
        try FileManager.default.removeItem(at: output)
        XCTAssertFalse(
            ModelArtifactVerification.isVerified(artifact, at: directory)
        )
        XCTAssertThrowsError(
            try ModelArtifactVerification.writeRecord(artifact, at: directory)
        )

        // A leftover scratch folder from an interrupted unpack.
        let scratch = directory.appendingPathComponent(
            ".mlx-4bit.partial-stale"
        )
        try FileManager.default.createDirectory(
            at: scratch,
            withIntermediateDirectories: true
        )
        try await MLXModelStore.download(
            artifact,
            cacheRoot: root,
            transport: failingTransport()
        )
        XCTAssertTrue(
            ModelArtifactVerification.isVerified(artifact, at: directory)
        )
        XCTAssertEqual(try Data(contentsOf: weights), original)
        XCTAssertEqual(try scratchDirectories(in: directory), [])
    }

    func testReceiptWithoutUnpackedOutputIsRejected() throws {
        let root = try makeDirectory()
        let artifact = try barkArtifact()
        let directory = MLXModelStore.artifactDir(
            for: artifact,
            cacheRoot: root
        )
        for file in artifact.files {
            let url = directory.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(contentsOf: fixtureURL(for: file.path)).write(to: url)
        }
        let plain = ModelArtifact(
            repository: artifact.repository,
            revision: artifact.revision,
            files: artifact.files
        )
        try ModelArtifactVerification.writeRecord(plain, at: directory)

        XCTAssertTrue(
            ModelArtifactVerification.isVerified(plain, at: directory)
        )
        XCTAssertFalse(
            ModelArtifactVerification.isVerified(artifact, at: directory)
        )
    }

    func testUnpackFailureLeavesNoOutputOrReceipt() async throws {
        let root = try makeDirectory()
        let garbage = Data("not a bark file".utf8)
        let artifact = try barkArtifact(bark: garbage)

        do {
            try await MLXModelStore.download(
                artifact,
                cacheRoot: root,
                transport: fixtureTransport(bark: garbage)
            )
            XCTFail("unpack of an invalid .bark should fail")
        } catch {
            XCTAssertTrue(error is BarkUnpacker.Failure, "\(error)")
            XCTAssertNil(MLXModelStore.retryDelay(for: error, attempt: 0))
        }
        let directory = MLXModelStore.artifactDir(
            for: artifact,
            cacheRoot: root
        )
        XCTAssertFalse(
            ModelArtifactVerification.isVerified(artifact, at: directory)
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("mlx-4bit").path
            )
        )
        XCTAssertEqual(try scratchDirectories(in: directory), [])
    }

    func testRequireDownloadedReturnsUnpackedFolderForBarkClean() throws {
        let root = try makeDirectory()
        let model = try XCTUnwrap(Registry.find("bark-3.0-clean-4bit"))
        let artifact = try XCTUnwrap(ModelArtifacts.primary(for: model))
        let directory = MLXModelStore.artifactDir(
            for: artifact,
            cacheRoot: root
        )
        // Receipts are trusted without rehashing, so placeholders suffice.
        for file in artifact.files {
            let url = directory.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data().write(to: url)
        }
        XCTAssertThrowsError(
            try MLXModelStore.requireDownloaded(model, cacheRoot: root)
        )
        let output = directory.appendingPathComponent("mlx-4bit")
        try FileManager.default.createDirectory(
            at: output,
            withIntermediateDirectories: true
        )
        for name in BarkUnpacker.outputFiles {
            try Data("x".utf8).write(to: output.appendingPathComponent(name))
        }
        try ModelArtifactVerification.writeRecord(artifact, at: directory)

        XCTAssertTrue(MLXModelStore.isDownloaded(model, cacheRoot: root))
        XCTAssertEqual(
            try MLXModelStore.requireDownloaded(model, cacheRoot: root)
                .standardizedFileURL.path,
            output.standardizedFileURL.path
        )
    }

    // MARK: - Catalog

    func testBarkCleanCatalogEntry() throws {
        let model = try XCTUnwrap(Registry.find("bark-3.0-clean-4bit"))
        XCTAssertEqual(model.displayName, "Underdog Bark 3.0 Clean (4-bit)")
        XCTAssertEqual(model.engine, .parakeet)
        XCTAssertEqual(model.languages, ["en"])
        XCTAssertNil(model.curatedTier)
        XCTAssertFalse(model.supportsVerbatim)
        XCTAssertEqual(model.license.identifier, "CC-BY-4.0")
        XCTAssertTrue(model.license.attributionRequired)
        XCTAssertTrue(model.license.noticeRequired)
        XCTAssertEqual(
            model.license.sourceURL.absoluteString,
            "https://huggingface.co/ConwayResearch/Underdog-Bark-3.0-Clean"
        )
        XCTAssertTrue(
            model.license.notice?.contains("nvidia/parakeet-tdt-0.6b-v3")
                == true
        )
        let artifact = try XCTUnwrap(ModelArtifacts.primary(for: model))
        XCTAssertEqual(artifact.unpack, .bark4Bit)
        XCTAssertEqual(
            artifact.files.map(\.path),
            [
                "model.bark", "mlx/config.json", "mlx/tokenizer.model",
                "mlx/tokenizer.vocab", "mlx/vocab.txt", "NOTICE",
            ]
        )
        XCTAssertEqual(model.downloadBytes, artifact.downloadBytes)
        XCTAssertNil(ModelArtifacts.tokenizer(for: model))
        let others = Registry.all.filter { $0.id != model.id }
        XCTAssertTrue(others.allSatisfy(\.supportsVerbatim))
        XCTAssertTrue(
            others.allSatisfy {
                ModelArtifacts.primary(for: $0)?.unpack == nil
            }
        )
    }

    // MARK: - Helpers

    private struct Reference {
        let dtype: String
        let shape: [Int]
        let data: Data
    }

    private struct Event {
        let message: String
        let completed: Int64
        let total: Int64
    }

    private final class Messages: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [Event] = []

        func append(_ message: String, _ completed: Int64, _ total: Int64) {
            lock.withLock {
                events.append(
                    Event(message: message, completed: completed, total: total)
                )
            }
        }

        func snapshot() -> [Event] { lock.withLock { events } }
    }

    private static let fixtureRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/bark")

    private func fixture(_ path: String) -> URL {
        Self.fixtureRoot.appendingPathComponent(path)
    }

    private func fixtureURL(for artifactPath: String) -> URL {
        artifactPath == "model.bark"
            ? fixture("tiny.bark")
            : artifactPath == "NOTICE"
                ? fixture("make_fixture.py")
                : fixture(artifactPath)
    }

    private func barkArtifact(bark: Data? = nil) throws -> ModelArtifact {
        let paths = [
            "model.bark", "mlx/config.json", "mlx/tokenizer.model",
            "mlx/tokenizer.vocab", "mlx/vocab.txt", "NOTICE",
        ]
        let files = try paths.map { path in
            let data = path == "model.bark" && bark != nil
                ? bark!
                : try Data(contentsOf: fixtureURL(for: path))
            return ModelArtifact.File(
                path: path,
                size: Int64(data.count),
                checksum: .sha256(
                    SHA256.hash(data: data)
                        .map { String(format: "%02x", $0) }
                        .joined()
                )
            )
        }
        return ModelArtifact(
            repository: "tests/bark",
            revision: "0123456789abcdef",
            files: files,
            unpack: .bark4Bit
        )
    }

    private func fixtureTransport(
        bark: Data? = nil
    ) -> MLXModelStore.Transport {
        let root = Self.fixtureRoot
        let transfer: MLXModelStore.Transfer = {
            source, destination, size, onBytes in
            let marker = "/resolve/0123456789abcdef/"
            let path = source.absoluteString.components(
                separatedBy: marker
            )[1]
            let data: Data
            switch path {
            case "model.bark":
                data = try bark
                    ?? Data(contentsOf: root.appendingPathComponent("tiny.bark"))
            case "NOTICE":
                data = try Data(
                    contentsOf: root.appendingPathComponent("make_fixture.py")
                )
            default:
                data = try Data(contentsOf: root.appendingPathComponent(path))
            }
            try data.write(to: destination)
            onBytes?(size)
        }
        return MLXModelStore.Transport(xet: transfer, direct: transfer)
    }

    private func failingTransport() -> MLXModelStore.Transport {
        let fail: MLXModelStore.Transfer = { _, _, _, _ in
            XCTFail("unexpected transfer")
            throw CocoaError(.fileReadUnknown)
        }
        return MLXModelStore.Transport(xet: fail, direct: fail)
    }

    private func scratchDirectories(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.contains(".partial-") }
    }

    private func expectedJSON() throws -> [String: Any] {
        let data = try Data(contentsOf: fixture("expected.json"))
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
    }

    private func references(_ key: String) throws -> [String: Reference] {
        let section = try XCTUnwrap(
            try expectedJSON()[key] as? [String: [String: Any]]
        )
        return try section.mapValues { value in
            Reference(
                dtype: value["dtype"] as? String ?? "F16",
                shape: try XCTUnwrap(value["shape"] as? [Int]),
                data: try XCTUnwrap(
                    Data(base64Encoded: try XCTUnwrap(value["data"] as? String))
                )
            )
        }
    }

    private func expectedState() throws -> [String: Reference] {
        try references("state")
    }

    private func expectedUnpacked() throws -> [String: Reference] {
        try references("unpacked")
    }

    private func safetensors(_ url: URL) throws -> [String: Reference] {
        let data = try Data(contentsOf: url)
        let length = data.prefix(8).withUnsafeBytes {
            Int(UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)))
        }
        let header = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data.subdata(in: 8..<8 + length))
                as? [String: Any]
        )
        var result: [String: Reference] = [:]
        for (name, value) in header where name != "__metadata__" {
            let info = try XCTUnwrap(value as? [String: Any])
            let offsets = try XCTUnwrap(info["data_offsets"] as? [Int])
            let start = 8 + length + offsets[0]
            let end = 8 + length + offsets[1]
            result[name] = Reference(
                dtype: try XCTUnwrap(info["dtype"] as? String),
                shape: try XCTUnwrap(info["shape"] as? [Int]),
                data: data.subdata(in: start..<end)
            )
        }
        XCTAssertEqual(
            data.count,
            8 + length + result.values.reduce(0) { $0 + $1.data.count }
        )
        return result
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("otis-bark-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        temporaryDirectories.append(directory)
        return directory
    }
}
