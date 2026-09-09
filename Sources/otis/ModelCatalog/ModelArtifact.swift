import Foundation

struct ModelArtifact: Codable, Equatable, Sendable {
    enum Checksum: Codable, Equatable, Sendable {
        case sha256(String)
        case gitBlobSHA1(String)
    }

    struct File: Codable, Equatable, Sendable {
        let path: String
        let size: Int64
        let checksum: Checksum
    }

    let repository: String
    let revision: String
    let files: [File]

    var id: String {
        "\(repository)@\(revision)"
    }

    var downloadBytes: Int64 {
        files.reduce(into: 0) { total, file in
            total += file.size
        }
    }
}
