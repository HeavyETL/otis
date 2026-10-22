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
    /// Derived output built on device after the pinned files verify.
    var unpack: Unpack? = nil

    enum Unpack: String, Codable, Equatable, Sendable {
        /// Underdog `model.bark` + `mlx/` into a 4-bit MLX folder.
        case bark4Bit

        /// Subdirectory of the artifact directory holding the output.
        var directory: String {
            switch self {
            case .bark4Bit: "mlx-4bit"
            }
        }

        var outputFiles: [String] {
            switch self {
            case .bark4Bit: BarkUnpacker.outputFiles
            }
        }
    }

    var id: String {
        "\(repository)@\(revision)"
    }

    var downloadBytes: Int64 {
        files.reduce(into: 0) { total, file in
            total += file.size
        }
    }
}
