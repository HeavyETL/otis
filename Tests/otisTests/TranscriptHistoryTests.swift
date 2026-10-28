import Foundation
import XCTest

@testable import otis

@MainActor
final class TranscriptHistoryTests: XCTestCase {
    private var directory: URL!
    private var fileURL: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        fileURL = directory.appendingPathComponent("history.json")
        suite = "TranscriptHistoryTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeHistory(byteLimit: Int = 1_000_000)
        -> TranscriptHistory {
        TranscriptHistory(
            fileURL: fileURL, byteLimit: byteLimit, defaults: defaults
        )
    }

    private func entry(_ raw: String, at seconds: TimeInterval)
        -> TranscriptEntry {
        TranscriptEntry(
            id: UUID(), date: Date(timeIntervalSince1970: seconds),
            mode: .command, raw: raw, outcome: .drop
        )
    }

    private func writeFile(_ entries: [TranscriptEntry]) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        try encoder.encode(entries).write(to: fileURL)
    }

    func testCopyTextPerOutcome() {
        func make(_ outcome: TextProcessor.Outcome?) -> TranscriptEntry {
            TranscriptEntry(
                id: UUID(), date: Date(), mode: .command,
                raw: "Raw send", outcome: outcome
            )
        }
        XCTAssertEqual(
            make(.inject(body: "raw", send: true)).copyText, "raw"
        )
        XCTAssertEqual(
            make(.inject(body: "raw", send: false)).copyText, "raw"
        )
        XCTAssertNil(make(.escape).copyText)
        XCTAssertEqual(make(.drop).copyText, "Raw send")
        XCTAssertEqual(make(nil).copyText, "Raw send")
    }

    func testBlankRawIsNotRecorded() async {
        let history = makeHistory()
        await history.waitUntilLoaded()
        history.record(raw: "", mode: .command, outcome: .drop)
        history.record(raw: " \n", mode: .dictation, outcome: .drop)
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testNewestFirst() async {
        let history = makeHistory()
        await history.waitUntilLoaded()
        history.record(raw: "one", mode: .command, outcome: .drop)
        history.record(raw: "two", mode: .dictation, outcome: .escape)
        XCTAssertEqual(history.entries.map(\.raw), ["two", "one"])
        XCTAssertEqual(history.last?.raw, "two")
    }

    func testByteCapEvictsOldest() async throws {
        let history = makeHistory(byteLimit: 1_000)
        await history.waitUntilLoaded()
        for index in 0..<50 {
            history.record(
                raw: "entry \(index) " + String(repeating: "x", count: 40),
                mode: .command, outcome: nil
            )
        }
        let encoder = JSONEncoder()
        let size = try encoder.encode(history.entries).count
        XCTAssertLessThanOrEqual(size, 1_000)
        XCTAssertFalse(history.entries.isEmpty)
        XCTAssertTrue(history.entries[0].raw.hasPrefix("entry 49 "))
        let kept = history.entries.count
        XCTAssertTrue(
            history.entries.last!.raw.hasPrefix("entry \(50 - kept) ")
        )
    }

    func testRoundTripAndPermissions() async throws {
        let history = makeHistory()
        await history.waitUntilLoaded()
        history.record(
            raw: "Hi send", mode: .command,
            outcome: .inject(body: "hi", send: true)
        )
        history.record(raw: "stop", mode: .dictation, outcome: .escape)
        history.record(raw: "Verbatim", mode: .verbatim, outcome: nil)
        await history.flush()

        let attributes = try FileManager.default.attributesOfItem(
            atPath: fileURL.path
        )
        let perms = (attributes[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        let reloaded = makeHistory()
        await reloaded.waitUntilLoaded()
        XCTAssertEqual(reloaded.entries, history.entries)
    }

    func testCorruptFileLoadsEmpty() async throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        try Data("not json".utf8).write(to: fileURL)
        let history = makeHistory()
        await history.waitUntilLoaded()
        XCTAssertEqual(history.entries, [])
    }

    func testRecordBeforeLoadMerges() async throws {
        try writeFile([entry("old2", at: 200), entry("old1", at: 100)])
        let history = makeHistory()
        history.record(raw: "new", mode: .command, outcome: .drop)
        await history.flush()
        XCTAssertEqual(
            history.entries.map(\.raw), ["new", "old2", "old1"]
        )
        let reloaded = makeHistory()
        await reloaded.waitUntilLoaded()
        XCTAssertEqual(reloaded.entries, history.entries)
    }

    func testClearPersists() async {
        let history = makeHistory()
        await history.waitUntilLoaded()
        history.record(raw: "one", mode: .command, outcome: .drop)
        history.clear()
        await history.flush()
        let reloaded = makeHistory()
        await reloaded.waitUntilLoaded()
        XCTAssertEqual(reloaded.entries, [])
    }

    func testEntryLimitClampsAndPersists() {
        let history = makeHistory()
        XCTAssertEqual(history.entryLimit, 3000)
        history.entryLimit = 5
        XCTAssertEqual(history.entryLimit, 10)
        history.entryLimit = 9999
        XCTAssertEqual(history.entryLimit, 3000)
        history.entryLimit = 42
        XCTAssertEqual(
            defaults.integer(forKey: TranscriptHistory.entryLimitKey), 42
        )
        XCTAssertEqual(makeHistory().entryLimit, 42)
    }

    func testLoweringEntryLimitEvictsOldest() async {
        let history = makeHistory()
        await history.waitUntilLoaded()
        for index in 0..<15 {
            history.record(raw: "\(index)", mode: .command, outcome: nil)
        }
        history.entryLimit = 10
        XCTAssertEqual(
            history.entries.map(\.raw), (5..<15).reversed().map(String.init)
        )
        await history.flush()
        let reloaded = makeHistory()
        await reloaded.waitUntilLoaded()
        XCTAssertEqual(reloaded.entries.count, 10)
    }

    func testBothLimitsEnforced() async throws {
        let history = makeHistory(byteLimit: 2_000)
        await history.waitUntilLoaded()
        history.entryLimit = 10
        for index in 0..<12 {
            history.record(raw: "\(index)", mode: .command, outcome: nil)
        }
        XCTAssertEqual(history.entries.count, 10)
        history.record(
            raw: String(repeating: "y", count: 1_500),
            mode: .command, outcome: nil
        )
        let encoder = JSONEncoder()
        let size = try encoder.encode(history.entries).count
        XCTAssertLessThanOrEqual(size, 2_000)
        XCTAssertLessThan(history.entries.count, 10)
        XCTAssertEqual(history.entries[0].raw.count, 1_500)
    }
}
