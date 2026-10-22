import Foundation

/// Immutable presentation state for the model menu.
///
/// Lifecycle state is keyed only by model ID. Display metadata belongs to the
/// registry and may be resolved by the menu when it renders a snapshot.
struct ModelMenuSnapshot: Equatable, Sendable {
    struct Download: Equatable, Sendable {
        let file: String
        let completedBytes: Int64
        let totalBytes: Int64
        let stage: ModelDownloadStage

        init(
            file: String,
            completedBytes: Int64,
            totalBytes: Int64,
            stage: ModelDownloadStage = .downloading
        ) {
            self.file = file
            self.completedBytes = completedBytes
            self.totalBytes = totalBytes
            self.stage = stage
        }
    }
    let selectedModelID: String?
    let activeModelID: String?
    let downloads: [String: Download]
    let readyModelIDs: Set<String>
    let failures: [String: String]

    struct DownloadEntry: Equatable, Sendable {
        let modelID: String
        let download: Download
    }

    var orderedDownloads: [DownloadEntry] {
        downloads.keys.sorted().compactMap { id in
            guard let download = downloads[id] else { return nil }
            return DownloadEntry(modelID: id, download: download)
        }
    }

    static func formattedDownloadBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(
            fromByteCount: bytes,
            countStyle: .file
        )
    }

    init(
        selectedModelID: String?,
        activeModelID: String?,
        downloads: [String: Download] = [:],
        readyModelIDs: Set<String> = [],
        failures: [String: String] = [:]
    ) {
        self.selectedModelID = selectedModelID
        self.activeModelID = activeModelID
        self.downloads = downloads
        self.readyModelIDs = readyModelIDs
        self.failures = failures
    }

}
