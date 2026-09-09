import CryptoKit
import Foundation
import XCTest

@testable import otis

final class ModelArtifactVerificationTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        super.tearDown()
    }

    func testSHA256RejectsWrongContentWithMatchingSize() throws {
        let directory = try makeDirectory()
        let expected = Data("right".utf8)
        let wrong = Data("wr0ng".utf8)
        let artifact = artifact(
            revision: "revision-a",
            files: [
                file(
                    path: "weights.bin",
                    contents: expected,
                    checksum: .sha256(hex(SHA256.hash(data: expected)))
                )
            ]
        )
        try wrong.write(
            to: directory.appendingPathComponent("weights.bin")
        )

        XCTAssertThrowsError(
            try ModelArtifactVerification.verifyAndRecord(
                artifact,
                at: directory
            )
        )
        XCTAssertFalse(
            ModelArtifactVerification.isVerified(
                artifact,
                at: directory
            )
        )
    }

    func testGitBlobSHA1IncludesCanonicalPrefix() throws {
        let directory = try makeDirectory()
        let contents = Data("hello\n".utf8)
        let prefix = Data("blob \(contents.count)\u{0}".utf8)
        let digest = Insecure.SHA1.hash(data: prefix + contents)
        let artifact = artifact(
            revision: "revision-a",
            files: [
                file(
                    path: "config.json",
                    contents: contents,
                    checksum: .gitBlobSHA1(hex(digest))
                )
            ]
        )
        try contents.write(
            to: directory.appendingPathComponent("config.json")
        )

        try ModelArtifactVerification.verifyAndRecord(
            artifact,
            at: directory
        )

        XCTAssertTrue(
            ModelArtifactVerification.isVerified(
                artifact,
                at: directory
            )
        )
    }

    func testMissingRecordVerifiesEveryFileOnce() throws {
        let directory = try makeDirectory()
        let first = Data("first".utf8)
        let second = Data("second".utf8)
        let artifact = artifact(
            revision: "revision-a",
            files: [
                sha256File(path: "first.bin", contents: first),
                sha256File(path: "nested/second.bin", contents: second),
            ]
        )
        try writeFiles(artifact, contents: [first, second], at: directory)
        var hashedPaths: [String] = []

        try ModelArtifactVerification.verifyAndRecord(
            artifact,
            at: directory,
            onHash: { hashedPaths.append($0) }
        )

        XCTAssertEqual(
            hashedPaths,
            ["first.bin", "nested/second.bin"]
        )
        XCTAssertTrue(
            ModelArtifactVerification.isVerified(
                artifact,
                at: directory
            )
        )
    }

    func testRevisionMismatchRequiresVerification() throws {
        let directory = try makeDirectory()
        let contents = Data("weights".utf8)
        let original = artifact(
            revision: "revision-a",
            files: [sha256File(path: "weights.bin", contents: contents)]
        )
        let revised = artifact(
            revision: "revision-b",
            files: original.files
        )
        try writeFiles(original, contents: [contents], at: directory)
        try ModelArtifactVerification.verifyAndRecord(
            original,
            at: directory
        )
        var hashedPaths: [String] = []

        try ModelArtifactVerification.verifyAndRecord(
            revised,
            at: directory,
            onHash: { hashedPaths.append($0) }
        )

        XCTAssertEqual(hashedPaths, ["weights.bin"])
        XCTAssertTrue(
            ModelArtifactVerification.isVerified(
                revised,
                at: directory
            )
        )
    }

    func testFileInventoryMismatchRequiresVerification() throws {
        let directory = try makeDirectory()
        let first = Data("first".utf8)
        let second = Data("second".utf8)
        let original = artifact(
            revision: "revision-a",
            files: [sha256File(path: "first.bin", contents: first)]
        )
        let expanded = artifact(
            revision: "revision-a",
            files: [
                original.files[0],
                sha256File(path: "second.bin", contents: second),
            ]
        )
        try writeFiles(original, contents: [first], at: directory)
        try ModelArtifactVerification.verifyAndRecord(
            original,
            at: directory
        )
        try writeFiles(
            expanded,
            contents: [first, second],
            at: directory
        )
        var hashedPaths: [String] = []

        try ModelArtifactVerification.verifyAndRecord(
            expanded,
            at: directory,
            onHash: { hashedPaths.append($0) }
        )

        XCTAssertEqual(hashedPaths, ["first.bin", "second.bin"])
        XCTAssertTrue(
            ModelArtifactVerification.isVerified(
                expanded,
                at: directory
            )
        )
    }

    func testReceiptCannotHideMissingRequiredFile() throws {
        let directory = try makeDirectory()
        let contents = Data("weights".utf8)
        let artifact = artifact(
            revision: "revision-a",
            files: [sha256File(path: "weights.bin", contents: contents)]
        )
        try writeFiles(artifact, contents: [contents], at: directory)
        try ModelArtifactVerification.verifyAndRecord(
            artifact,
            at: directory
        )
        try FileManager.default.removeItem(
            at: directory.appendingPathComponent("weights.bin")
        )
        var hashedPaths: [String] = []

        XCTAssertFalse(
            ModelArtifactVerification.isVerified(
                artifact,
                at: directory
            )
        )
        XCTAssertThrowsError(
            try ModelArtifactVerification.verifyAndRecord(
                artifact,
                at: directory,
                onHash: { hashedPaths.append($0) }
            )
        )
        XCTAssertEqual(hashedPaths, ["weights.bin"])
        XCTAssertFalse(
            ModelArtifactVerification.isVerified(
                artifact,
                at: directory
            )
        )
    }

    func testVerificationFailureLeavesNoTrustedReceipt() throws {
        let directory = try makeDirectory()
        let good = Data("good".utf8)
        let expected = Data("right".utf8)
        let wrong = Data("wr0ng".utf8)
        let original = artifact(
            revision: "revision-a",
            files: [sha256File(path: "weights.bin", contents: good)]
        )
        let replacement = artifact(
            revision: "revision-b",
            files: [
                sha256File(path: "weights.bin", contents: expected)
            ]
        )
        try writeFiles(original, contents: [good], at: directory)
        try ModelArtifactVerification.verifyAndRecord(
            original,
            at: directory
        )
        try wrong.write(
            to: directory.appendingPathComponent("weights.bin")
        )

        XCTAssertThrowsError(
            try ModelArtifactVerification.verifyAndRecord(
                replacement,
                at: directory
            )
        )
        XCTAssertFalse(
            ModelArtifactVerification.isVerified(
                original,
                at: directory
            )
        )
        XCTAssertFalse(
            ModelArtifactVerification.isVerified(
                replacement,
                at: directory
            )
        )
    }

    func testValidReceiptReuseAcrossCallsDoesNotHash() throws {
        let directory = try makeDirectory()
        let contents = Data("weights".utf8)
        let artifact = artifact(
            revision: "revision-a",
            files: [sha256File(path: "weights.bin", contents: contents)]
        )
        try writeFiles(artifact, contents: [contents], at: directory)
        try ModelArtifactVerification.verifyAndRecord(
            artifact,
            at: directory
        )
        var hashedPaths: [String] = []

        try ModelArtifactVerification.verifyAndRecord(
            artifact,
            at: directory,
            onHash: { hashedPaths.append($0) }
        )
        try ModelArtifactVerification.verifyAndRecord(
            artifact,
            at: directory,
            onHash: { hashedPaths.append($0) }
        )

        XCTAssertTrue(hashedPaths.isEmpty)
        XCTAssertTrue(
            ModelArtifactVerification.isVerified(
                artifact,
                at: directory
            )
        )
    }

    private func artifact(
        revision: String,
        files: [ModelArtifact.File]
    ) -> ModelArtifact {
        ModelArtifact(
            repository: "test/repository",
            revision: revision,
            files: files
        )
    }

    private func sha256File(
        path: String,
        contents: Data
    ) -> ModelArtifact.File {
        file(
            path: path,
            contents: contents,
            checksum: .sha256(hex(SHA256.hash(data: contents)))
        )
    }

    private func file(
        path: String,
        contents: Data,
        checksum: ModelArtifact.Checksum
    ) -> ModelArtifact.File {
        ModelArtifact.File(
            path: path,
            size: Int64(contents.count),
            checksum: checksum
        )
    }

    private func writeFiles(
        _ artifact: ModelArtifact,
        contents: [Data],
        at directory: URL
    ) throws {
        XCTAssertEqual(artifact.files.count, contents.count)
        for (file, data) in zip(artifact.files, contents) {
            let url = directory.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url)
        }
    }

    private func hex<D: Sequence>(_ digest: D) -> String
    where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("otis-artifact-verification-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        temporaryDirectories.append(directory)
        return directory
    }
}
