import Foundation
import MLX
import MLXAudioVAD

actor StreamingSpeechDetector {
    private static let frameSize = 512
    private let modelDirectory: URL
    private var model: SileroVAD?
    private var state: SileroVADStreamingState?
    private var generation: Int?
    private var nextSample: Int?
    private var frameEndSample = 0
    private var pending: [Float] = []
    private var segmenter = SilenceSegmenter()

    init(modelDirectory: URL) {
        self.modelDirectory = modelDirectory
        pending.reserveCapacity(Self.frameSize)
    }

    var idleSampleCount: Int { segmenter.idleSampleCount }

    func process(
        _ audio: DetectionAudio,
        generation: Int
    ) throws -> [Int] {
        if self.generation != generation || nextSample != audio.startSample {
            self.generation = generation
            nextSample = audio.startSample
            frameEndSample = audio.startSample
            state = nil
            pending.removeAll(keepingCapacity: true)
            segmenter.reset()
        }
        guard !audio.samples.isEmpty else { return [] }

        return try Device.withDefaultDevice(.cpu) {
            let model: SileroVAD
            if let loadedModel = self.model {
                model = loadedModel
            } else {
                model = try withError {
                    try SileroVAD.fromModelDirectory(modelDirectory)
                }
                self.model = model
            }
            var boundaries: [Int] = []
            try audio.samples.withUnsafeBufferPointer { samples in
                var offset = 0
                if !pending.isEmpty {
                    let count = min(
                        Self.frameSize - pending.count,
                        samples.count
                    )
                    pending.append(contentsOf: samples.prefix(count))
                    offset = count
                    if pending.count == Self.frameSize {
                        let boundary = try pending.withUnsafeBufferPointer {
                            try processFrame($0, using: model)
                        }
                        if let boundary { boundaries.append(boundary) }
                        pending.removeAll(keepingCapacity: true)
                    }
                }
                while offset + Self.frameSize <= samples.count {
                    let end = offset + Self.frameSize
                    let frame = UnsafeBufferPointer(
                        rebasing: samples[offset..<end]
                    )
                    if let boundary = try processFrame(frame, using: model) {
                        boundaries.append(boundary)
                    }
                    offset = end
                }
                pending.append(contentsOf: samples[offset...])
            }
            nextSample = audio.startSample + audio.samples.count
            return boundaries
        }
    }

    private func processFrame(
        _ samples: UnsafeBufferPointer<Float>,
        using model: SileroVAD
    ) throws -> Int? {
        let (probability, nextState) = try withError { error in
            let chunk = MLXArray(samples)
            try error.check()
            let (output, nextState) = try model.feed(
                chunk: chunk,
                state: state,
                sampleRate: Int(Fixed.sampleRate)
            )
            try error.check()
            // Evaluation prevents the retained lazy graph growing each frame.
            eval(output, nextState.context)
            nextState.lstmState?.eval()
            try error.check()
            return (output.item(Float.self), nextState)
        }
        state = nextState
        frameEndSample += Self.frameSize
        return segmenter.observe(
            speechProbability: probability,
            endSample: frameEndSample
        )
    }
}
