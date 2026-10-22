import CryptoKit
import Foundation

enum ModelArtifactVerification {
    enum Error: Swift.Error, Equatable {
        case missingFile(String)
        case sizeMismatch(
            String,
            expected: Int64,
            actual: Int64
        )
        case checksumMismatch(String)
        case emptyInventory
    }

    private struct Record: Codable, Equatable {
        let repository: String
        let revision: String
        let files: [ModelArtifact.File]
        let unpack: ModelArtifact.Unpack?
        /// Sizes of the unpacked output, so a missing or truncated output
        /// directory fails readiness without rehashing it.
        var derived: [DerivedFile]?

        init(_ artifact: ModelArtifact) {
            repository = artifact.repository
            revision = artifact.revision
            files = artifact.files
            unpack = artifact.unpack
        }

        var pinned: Record {
            var copy = self
            copy.derived = nil
            return copy
        }
    }

    private struct DerivedFile: Codable, Equatable {
        let path: String
        let size: Int64
    }

    private static let recordName = ".otis-artifact-verification.json"
    private static let chunkSize = 1024 * 1024

    static func isVerified(
        _ artifact: ModelArtifact,
        at directory: URL
    ) -> Bool {
        guard let data = try? Data(contentsOf: recordURL(at: directory)),
            let record = try? JSONDecoder().decode(Record.self, from: data),
            record.pinned == Record(artifact)
        else {
            return false
        }

        let pinnedPresent = artifact.files.allSatisfy { file in
            isRegularFile(
                directory.appendingPathComponent(file.path)
            )
        }
        guard pinnedPresent, let unpack = artifact.unpack else {
            return pinnedPresent
        }
        guard let derived = record.derived,
            derived.map(\.path).sorted() == unpack.outputFiles.sorted()
        else {
            return false
        }
        let output = directory.appendingPathComponent(unpack.directory)
        return derived.allSatisfy { file in
            fileSize(output.appendingPathComponent(file.path)) == file.size
        }
    }

    static func verifyFile(
        _ file: ModelArtifact.File,
        at url: URL
    ) throws {
        try Task.checkCancellation()
        guard
            let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey]
            ), values.isRegularFile == true,
            let fileSize = values.fileSize,
            let actualSize = Int64(exactly: fileSize)
        else {
            throw Error.missingFile(file.path)
        }
        guard actualSize == file.size else {
            throw Error.sizeMismatch(
                file.path,
                expected: file.size,
                actual: actualSize
            )
        }

        let actual: String
        switch file.checksum {
        case .sha256:
            actual = try sha256(at: url)
        case .gitBlobSHA1:
            actual = try gitBlobSHA1(at: url, size: file.size)
        }
        guard actual.caseInsensitiveCompare(file.checksum.value) == .orderedSame
        else {
            throw Error.checksumMismatch(file.path)
        }
    }

    static func writeRecord(
        _ artifact: ModelArtifact,
        at directory: URL
    ) throws {
        try Task.checkCancellation()
        var record = Record(artifact)
        if let unpack = artifact.unpack {
            let output = directory.appendingPathComponent(unpack.directory)
            record.derived = try unpack.outputFiles.map { path in
                guard
                    let size = fileSize(output.appendingPathComponent(path))
                else {
                    throw Error.missingFile("\(unpack.directory)/\(path)")
                }
                return DerivedFile(path: path, size: size)
            }
        }
        let data = try JSONEncoder().encode(record)
        try data.write(to: recordURL(at: directory), options: .atomic)
    }

    static func verifyAndRecord(
        _ artifact: ModelArtifact,
        at directory: URL,
        onHash: ((String) -> Void)? = nil
    ) throws {
        if isVerified(artifact, at: directory) {
            return
        }
        guard !artifact.files.isEmpty else {
            throw Error.emptyInventory
        }

        try removeRecord(at: directory)
        for file in artifact.files {
            try Task.checkCancellation()
            onHash?(file.path)
            try verifyFile(
                file,
                at: directory.appendingPathComponent(file.path)
            )
        }
        try Task.checkCancellation()
        try writeRecord(artifact, at: directory)
    }

    static func removeRecord(at directory: URL) throws {
        let url = recordURL(at: directory)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        try FileManager.default.removeItem(at: url)
    }

    private static func recordURL(at directory: URL) -> URL {
        directory.appendingPathComponent(recordName)
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        guard
            let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey]
            )
        else {
            return false
        }
        return values.isRegularFile == true
    }

    private static func fileSize(_ url: URL) -> Int64? {
        guard
            let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey]
            ), values.isRegularFile == true,
            let size = values.fileSize
        else {
            return nil
        }
        return Int64(exactly: size)
    }

    private static func sha256(at url: URL) throws -> String {
        var hasher = SHA256()
        try update(&hasher, from: url)
        return hex(hasher.finalize())
    }

    private static func gitBlobSHA1(
        at url: URL,
        size: Int64
    ) throws -> String {
        var hasher = Insecure.SHA1()
        let prefix = Data("blob \(size)\0".utf8)
        hasher.update(data: prefix)
        try update(&hasher, from: url)
        return hex(hasher.finalize())
    }

    private static func update<H: HashFunction>(
        _ hasher: inout H,
        from url: URL
    ) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        while true {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty {
                return
            }
            hasher.update(data: data)
        }
    }

    private static func hex<D: Digest>(_ digest: D) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

extension ModelArtifact.Checksum {
    fileprivate var value: String {
        switch self {
        case .sha256(let value), .gitBlobSHA1(let value):
            return value
        }
    }
}
