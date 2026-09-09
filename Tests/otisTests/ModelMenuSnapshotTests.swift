import XCTest

@testable import otis

final class ModelMenuSnapshotTests: XCTestCase {
    func testOrderedDownloadsIsEmptyForEmptyInput() {
        let snapshot = ModelMenuSnapshot(
            selectedModelID: nil,
            activeModelID: nil
        )

        XCTAssertTrue(snapshot.orderedDownloads.isEmpty)
    }

    func testOrderedDownloadsPreservesSingleEntryAndPayload() {
        let download = ModelMenuSnapshot.Download(
            file: "model.bin",
            completedBytes: 12,
            totalBytes: 34
        )
        let snapshot = ModelMenuSnapshot(
            selectedModelID: nil,
            activeModelID: nil,
            downloads: ["whisper-small.en": download]
        )

        XCTAssertEqual(
            snapshot.orderedDownloads,
            [
                ModelMenuSnapshot.DownloadEntry(
                    modelID: "whisper-small.en",
                    download: download
                )
            ]
        )
    }

    func testOrderedDownloadsSortsMultipleIDsLexically() {
        let downloads = [
            "whisper-small.en": ModelMenuSnapshot.Download(
                file: "small.bin",
                completedBytes: 2,
                totalBytes: 20
            ),
            "whisper-base.en": ModelMenuSnapshot.Download(
                file: "base.bin",
                completedBytes: 1,
                totalBytes: 10
            ),
            "whisper-large": ModelMenuSnapshot.Download(
                file: "large.bin",
                completedBytes: 3,
                totalBytes: 30
            ),
        ]
        let snapshot = ModelMenuSnapshot(
            selectedModelID: nil,
            activeModelID: nil,
            downloads: downloads
        )

        XCTAssertEqual(
            snapshot.orderedDownloads.map(\.modelID),
            ["whisper-base.en", "whisper-large", "whisper-small.en"]
        )
        XCTAssertEqual(snapshot.orderedDownloads.count, downloads.count)
        for entry in snapshot.orderedDownloads {
            XCTAssertEqual(entry.download, downloads[entry.modelID])
        }
    }

}
