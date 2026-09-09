import Foundation

struct SilenceSegmenter {
    private let silenceSamples: Int
    private var latestEndSample: Int?
    private var lastSpeechEndSample: Int?

    init(silenceDuration: TimeInterval = Fixed.silenceDuration) {
        silenceSamples = Int(ceil(silenceDuration * Fixed.sampleRate))
    }

    mutating func reset() {
        latestEndSample = nil
        lastSpeechEndSample = nil
    }

    @discardableResult
    mutating func observe(
        speechProbability: Float,
        endSample: Int
    ) -> Int? {
        if let latestEndSample, endSample <= latestEndSample {
            return nil
        }
        latestEndSample = endSample
        let threshold: Float = lastSpeechEndSample == nil ? 0.5 : 0.35
        if speechProbability >= threshold {
            lastSpeechEndSample = endSample
            return nil
        }
        guard let lastSpeechEndSample,
              endSample - lastSpeechEndSample >= silenceSamples
        else {
            return nil
        }
        self.lastSpeechEndSample = nil
        return endSample
    }
}
