import Foundation
import HuggingFace
import MLX
import MLXAudioSTT
import MLXAudioVAD

actor MLXTranscriber {
    let modelID: String
    private let model: ModelSpec
    private let cacheRoot: URL
    private var stt: (any STTGenerationModel)?
    private var vad: SileroVAD?
    private var primed = false
    private var primeTask: Task<Void, Never>?

    init(
        model: ModelSpec,
        cacheRoot: URL = HubCache.default.cacheDirectory
    ) {
        self.modelID = model.id
        self.model = model
        self.cacheRoot = cacheRoot
    }

    /// Loads the already-acquired model into memory.
    func warmUp() async throws {
        if stt == nil {
            FileHandle.standardError
                .write(Data("loading \(model.id)...\n".utf8))
            let modelDirectory = try MLXModelStore.requireDownloaded(
                model,
                cacheRoot: cacheRoot
            )
            switch model.engine {
            case .whisper:
                let tokenizer = ModelArtifacts.tokenizer(for: model)!
                let tokenizerCache = MLXModelStore.tokenizerCache(
                    for: tokenizer,
                    cacheRoot: cacheRoot
                )
                stt = try await WhisperModel.fromDirectory(
                    modelDirectory,
                    cache: tokenizerCache
                )
            case .cohereTranscribe:
                stt = try CohereTranscribeModel.fromDirectory(modelDirectory)
            case .parakeet:
                stt = try ParakeetModel.fromDirectory(modelDirectory)
            }
            FileHandle.standardError
                .write(Data("✓ \(model.id) ready\n".utf8))
        }
        if vad == nil {
            do {
                let artifact = ModelArtifacts.silero
                let directory = MLXModelStore.artifactDir(
                    for: artifact,
                    cacheRoot: cacheRoot
                )
                guard
                    ModelArtifactVerification.isVerified(
                        artifact,
                        at: directory
                    )
                else {
                    throw CocoaError(.fileNoSuchFile)
                }
                vad = try SileroVAD.fromModelDirectory(directory)
            } catch {
                let msg =
                    "vad unavailable (\(error));"
                    + " silence gate off\n"
                FileHandle.standardError
                    .write(Data(msg.utf8))
            }
        }
        schedulePrime()
    }

    /// First `generate` pays MLX lazy costs (Metal kernel JIT, weight
    /// upload), so run a throwaway pass on silence right after load. Runs
    /// as a cancellable task: a real transcription cancels a pass that
    /// hasn't started yet and pays the lazy costs itself, so the user
    /// never waits longer than without priming.
    private func schedulePrime() {
        guard !primed, primeTask == nil else { return }
        primeTask = Task { self.prime() }
    }

    private func prime() {
        guard !primed, !Task.isCancelled, let stt else { return }
        let silence = MLXArray(
            [Float](repeating: 0, count: Self.minSamples)
        )
        if let vad {
            _ = try? vad.getSpeechTimestamps(silence)
        }
        _ = stt.generate(audio: silence)
        primed = true
        FileHandle.standardError.write(Data("✓ engine primed\n".utf8))
    }
    /// Very short clips transcribe unreliably, so a quick single word
    /// ("send") can come back empty. Pad with trailing silence to this length.
    static let minSamples = Int(
        Fixed.minClipSeconds * Fixed.sampleRate
    )

    static func padded(_ audio: [Float]) -> [Float] {
        guard audio.count < minSamples else { return audio }
        return audio + [Float](repeating: 0, count: minSamples - audio.count)
    }

    func transcribe(_ audio: [Float]) async throws -> String {
        primeTask?.cancel()
        if stt == nil { try await warmUp() }
        guard let stt else { throw TranscriberError.notLoaded }

        let samples = MLXArray(Self.padded(audio))
        let vadStarted = Date()
        if let vad {
            // A VAD error falls through to transcription; only a clean
            // "no speech anywhere" verdict drops the capture.
            if let stamps =
                try? vad
                .getSpeechTimestamps(samples),
                stamps.isEmpty {
                return ""
            }
        }
        let generateStarted = Date()
        let output = stt.generate(audio: samples)
        let finished = Date()
        primed = true
        let message = String(
            format: "timing: audio %.2fs · vad %.0fms · generate %.0fms"
                + " · prompt %d tok · gen %d tok @ %.1f tok/s"
                + " · peak %.2f GB\n",
            Double(audio.count) / Fixed.sampleRate,
            generateStarted.timeIntervalSince(vadStarted) * 1000,
            finished.timeIntervalSince(generateStarted) * 1000,
            output.promptTokens, output.generationTokens,
            output.generationTps, output.peakMemoryUsage
        )
        FileHandle.standardError.write(Data(message.utf8))
        return Self.sanitize(output.text)
    }

    /// Strip the known non-speech markers emitted by supported models and
    /// collapse whitespace. Do not remove arbitrary bracketed transcript
    /// text: source code and prose can legitimately contain brackets.
    static func sanitize(_ text: String) -> String {
        let patterns = [
            #"(?i)\[(blank_audio|music|applause)\]"#,
            #"(?i)\((silence|music playing)\)"#,
            #"<\|[^|]*\|>"#,
            #"(?i)\*(background noise|music|applause)\*"#,
        ]
        var out = text
        for p in patterns {
            out = out.replacingOccurrences(
                of: p, with: " ",
                options: .regularExpression
            )
        }
        out = out.replacingOccurrences(
            of: #"\s+"#, with: " ",
            options: .regularExpression
        )
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum TranscriberError: Error {
    case notLoaded
}
