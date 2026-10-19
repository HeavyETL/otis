import XCTest
@testable import otis

final class SilenceSegmenterTests: XCTestCase {
    func testImmediateSpeechFlushesAtFirstCompleteSilenceWindow() {
        var segmenter = SilenceSegmenter(silenceDuration: 1)

        XCTAssertNil(segmenter.observe(speechProbability: 0.5, endSample: 512))
        XCTAssertEqual(
            observe(0, frames: 2...32, segmenter: &segmenter),
            []
        )
        XCTAssertEqual(
            segmenter.observe(speechProbability: 0, endSample: 33 * 512),
            16_896
        )
        XCTAssertEqual(
            observe(0, frames: 34...96, segmenter: &segmenter),
            []
        )
    }

    func testSilenceWindowIncludesExactSampleThreshold() {
        var segmenter = SilenceSegmenter(
            silenceDuration: 1024.0 / 16_000
        )

        XCTAssertNil(segmenter.observe(speechProbability: 0.8, endSample: 512))
        XCTAssertNil(segmenter.observe(speechProbability: 0, endSample: 1024))
        XCTAssertEqual(
            segmenter.observe(speechProbability: 0, endSample: 1536),
            1536
        )
    }

    func testLowerConfidenceSpeechContinuesAtReleaseThreshold() {
        var segmenter = SilenceSegmenter(silenceDuration: 1)

        XCTAssertNil(segmenter.observe(speechProbability: 0.99, endSample: 512))
        XCTAssertEqual(
            observe(0.35, frames: 2...65, segmenter: &segmenter),
            []
        )
        XCTAssertEqual(
            observe(0.34, frames: 66...96, segmenter: &segmenter),
            []
        )
        XCTAssertEqual(
            segmenter.observe(speechProbability: 0.34, endSample: 97 * 512),
            49_664
        )
    }

    func testSubOnsetConfidenceOnlyContinuesExistingSpeech() {
        var segmenter = SilenceSegmenter(silenceDuration: 1)

        XCTAssertEqual(
            observe(0.4, frames: 1...64, segmenter: &segmenter),
            []
        )
        XCTAssertEqual(
            observe(0, frames: 65...96, segmenter: &segmenter),
            []
        )
        XCTAssertNil(
            segmenter.observe(speechProbability: 0.5, endSample: 97 * 512)
        )
        XCTAssertEqual(
            observe(0.4, frames: 98...129, segmenter: &segmenter),
            []
        )
        XCTAssertEqual(
            observe(0, frames: 130...161, segmenter: &segmenter),
            [82_432]
        )
    }

    func testSilenceAndSubOnsetNoiseNeverEmitBoundary() {
        var segmenter = SilenceSegmenter(silenceDuration: 1)
        let probabilities: [Float] = [0, 0.12, 0.34, 0.49]

        for frame in 1...128 {
            XCTAssertNil(
                segmenter.observe(
                    speechProbability: probabilities[(frame - 1) % 4],
                    endSample: frame * 512
                ),
                "Unexpected boundary at frame \(frame)"
            )
        }
    }

    func testSubsequentSpeechFlushesAfterEarlierSegmentAndNoise() {
        var segmenter = SilenceSegmenter(silenceDuration: 1)

        XCTAssertNil(segmenter.observe(speechProbability: 0.99, endSample: 512))
        XCTAssertEqual(
            observe(0, frames: 2...33, segmenter: &segmenter),
            [16_896]
        )
        XCTAssertEqual(
            observe(0.49, frames: 34...80, segmenter: &segmenter),
            []
        )
        XCTAssertNil(
            segmenter.observe(speechProbability: 0.5, endSample: 81 * 512)
        )
        XCTAssertEqual(
            observe(0.34, frames: 82...113, segmenter: &segmenter),
            [57_856]
        )
    }

    func testShortPauseDoesNotSplitContinuingSpeech() {
        var segmenter = SilenceSegmenter(silenceDuration: 1)

        XCTAssertNil(segmenter.observe(speechProbability: 0.8, endSample: 512))
        XCTAssertEqual(
            observe(0, frames: 2...32, segmenter: &segmenter),
            []
        )
        XCTAssertNil(
            segmenter.observe(speechProbability: 0.4, endSample: 33 * 512)
        )
        XCTAssertEqual(
            observe(0, frames: 34...64, segmenter: &segmenter),
            []
        )
        XCTAssertEqual(
            segmenter.observe(speechProbability: 0, endSample: 65 * 512),
            33_280
        )
    }

    func testResetDropsPendingSpeechAndRestartsSampleClock() {
        var segmenter = SilenceSegmenter(silenceDuration: 1)

        XCTAssertEqual(
            observe(0, frames: 1...39, segmenter: &segmenter),
            []
        )
        XCTAssertNil(
            segmenter.observe(speechProbability: 0.8, endSample: 40 * 512)
        )
        XCTAssertEqual(
            observe(0, frames: 41...71, segmenter: &segmenter),
            []
        )

        segmenter.reset()

        XCTAssertEqual(
            observe(0, frames: 1...40, segmenter: &segmenter),
            []
        )
        XCTAssertNil(
            segmenter.observe(speechProbability: 0.8, endSample: 41 * 512)
        )
        XCTAssertEqual(
            observe(0, frames: 42...73, segmenter: &segmenter),
            [37_376]
        )
    }

    func testStaleFramesCannotDelayFlushOrRearmCompletedSpeech() {
        var segmenter = SilenceSegmenter(silenceDuration: 1)

        XCTAssertNil(segmenter.observe(speechProbability: 0.8, endSample: 512))
        XCTAssertEqual(
            observe(0, frames: 2...32, segmenter: &segmenter),
            []
        )
        XCTAssertNil(
            segmenter.observe(speechProbability: 0.9, endSample: 32 * 512)
        )
        XCTAssertNil(
            segmenter.observe(speechProbability: 0.9, endSample: 16 * 512)
        )
        XCTAssertEqual(
            segmenter.observe(speechProbability: 0, endSample: 33 * 512),
            16_896
        )
        XCTAssertNil(
            segmenter.observe(speechProbability: 0.9, endSample: 33 * 512)
        )
        XCTAssertNil(
            segmenter.observe(speechProbability: 0.9, endSample: 32 * 512)
        )
        XCTAssertEqual(
            observe(0, frames: 34...80, segmenter: &segmenter),
            []
        )
    }

    func testIdleAfterTimeoutWithoutSpeech() {
        var segmenter = SilenceSegmenter(silenceDuration: 0.5, idleTimeout: 1)

        XCTAssertFalse(segmenter.isIdle)
        _ = observe(0, frames: 1...32, segmenter: &segmenter)
        XCTAssertFalse(segmenter.isIdle)
        _ = observe(0, frames: 33...33, segmenter: &segmenter)
        XCTAssertTrue(segmenter.isIdle)

        segmenter.reset()
        XCTAssertFalse(segmenter.isIdle)
    }

    func testSpeechRestartsIdleTimeout() {
        var segmenter = SilenceSegmenter(silenceDuration: 0.5, idleTimeout: 1)

        _ = observe(0, frames: 1...19, segmenter: &segmenter)
        _ = observe(0.8, frames: 20...20, segmenter: &segmenter)
        _ = observe(0, frames: 21...51, segmenter: &segmenter)
        XCTAssertFalse(segmenter.isIdle)
        _ = observe(0, frames: 52...52, segmenter: &segmenter)
        XCTAssertTrue(segmenter.isIdle)
    }

    private func observe(
        _ probability: Float,
        frames: ClosedRange<Int>,
        segmenter: inout SilenceSegmenter
    ) -> [Int] {
        var boundaries: [Int] = []
        for frame in frames {
            if let boundary = segmenter.observe(
                speechProbability: probability,
                endSample: frame * 512
            ) {
                boundaries.append(boundary)
            }
        }
        return boundaries
    }
}
