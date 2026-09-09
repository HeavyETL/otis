import XCTest
@testable import otis

final class TextInjectorTests: XCTestCase {
    func testChunkBoundaryKeepsSurrogatePairTogether() {
        let units = Array((String(repeating: "a", count: 19) + "😀b").utf16)

        XCTAssertTrue(UTF16.isLeadSurrogate(units[19]))
        XCTAssertTrue(UTF16.isTrailSurrogate(units[20]))

        let end = TextInjector.chunkEnd(
            in: units,
            from: 0,
            chunkSize: Fixed.injectionChunkSize
        )

        XCTAssertEqual(end, 19)
        XCTAssertEqual(String(decoding: units[end...], as: UTF16.self), "😀b")
    }

    func testRetryChunkRetriesUntilSuccess() {
        var attempts = 0

        let posted = TextInjector.retryChunk {
            attempts += 1
            return attempts == 3
        }

        XCTAssertTrue(posted)
        XCTAssertEqual(attempts, 3)
    }

    func testRetryChunkStopsAfterThreeFailures() {
        var attempts = 0

        let posted = TextInjector.retryChunk {
            attempts += 1
            return false
        }

        XCTAssertFalse(posted)
        XCTAssertEqual(attempts, TextInjector.injectionAttempts)
    }
}
