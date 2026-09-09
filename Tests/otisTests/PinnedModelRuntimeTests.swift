import AVFoundation
import Foundation
import XCTest

@testable import otis

final class PinnedModelRuntimeTests: XCTestCase {
    func testPinnedModelLoadsAndTranscribesWithoutNetwork() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let modelID = environment["OTIS_PINNED_RUNTIME_MODEL"],
            !modelID.isEmpty,
            let cachePath = environment["OTIS_PINNED_RUNTIME_CACHE"],
            !cachePath.isEmpty,
            let audioPath = environment["OTIS_PINNED_RUNTIME_AUDIO"],
            !audioPath.isEmpty
        else {
            throw XCTSkip(
                "Set OTIS_PINNED_RUNTIME_MODEL, "
                    + "OTIS_PINNED_RUNTIME_CACHE, and "
                    + "OTIS_PINNED_RUNTIME_AUDIO to run this test."
            )
        }

        let model = try XCTUnwrap(
            Registry.find(modelID),
            "OTIS_PINNED_RUNTIME_MODEL must be a registered model ID"
        )
        let cacheRoot = URL(fileURLWithPath: cachePath)
        let audioURL = URL(fileURLWithPath: audioPath)
        var cacheIsDirectory: ObjCBool = false
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: cacheRoot.path,
                isDirectory: &cacheIsDirectory
            ) && cacheIsDirectory.boolValue,
            "runtime cache does not exist: \(cacheRoot.path)"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: audioURL.path),
            "runtime WAV does not exist: \(audioURL.path)"
        )

        let samples = try Self.readMono16kWAV(at: audioURL)
        XCTAssertFalse(samples.isEmpty, "runtime WAV contains no samples")
        let trap = DenyingURLProtocolTrap()
        let transcript = try await trap.installed {
            let transcriber = MLXTranscriber(
                model: model,
                cacheRoot: cacheRoot
            )
            try await transcriber.warmUp()
            return try await transcriber.transcribe(samples)
        }

        print("OTIS pinned runtime model: \(model.id)")
        print("OTIS pinned runtime transcript: \(transcript)")
        XCTAssertEqual(
            trap.requestCount,
            0,
            "the local-only runtime attempted a URL request"
        )
        let words = Set(
            transcript.lowercased()
                .split { !$0.isLetter }
                .map(String.init)
        )
        for expected in ["quick", "brown", "fox"] {
            XCTAssertTrue(
                words.contains(expected),
                "transcript is missing expected word '\(expected)': "
                    + transcript
            )
        }
    }

    private static func readMono16kWAV(at url: URL) throws -> [Float] {
        let file = try AVAudioFile(
            forReading: url,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        guard file.length > 0,
            file.length <= AVAudioFramePosition(UInt32.max),
            let input = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat,
                frameCapacity: AVAudioFrameCount(file.length)
            )
        else {
            throw RuntimeAudioError.invalidFrameCount(file.length)
        }
        try file.read(into: input)

        guard
            let mono16k = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16_000,
                channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(
                from: input.format,
                to: mono16k
            )
        else {
            throw RuntimeAudioError.cannotCreateConverter
        }
        let ratio = mono16k.sampleRate / input.format.sampleRate
        let capacity =
            AVAudioFrameCount(
                ceil(Double(input.frameLength) * ratio)
            ) + 64
        guard
            let output = AVAudioPCMBuffer(
                pcmFormat: mono16k,
                frameCapacity: capacity
            )
        else {
            throw RuntimeAudioError.cannotCreateBuffer
        }

        var suppliedInput = false
        let inputBlock: AVAudioConverterInputBlock = { _, status in
            if suppliedInput {
                status.pointee = .endOfStream
                return nil
            }
            suppliedInput = true
            status.pointee = .haveData
            return input
        }
        var conversionError: NSError?
        let status = converter.convert(
            to: output,
            error: &conversionError,
            withInputFrom: inputBlock
        )
        if let conversionError {
            throw conversionError
        }
        guard status != .error,
            let channel = output.floatChannelData?.pointee
        else {
            throw RuntimeAudioError.conversionFailed
        }
        return Array(
            UnsafeBufferPointer(
                start: channel,
                count: Int(output.frameLength)
            )
        )
    }
}

private enum RuntimeAudioError: Error {
    case invalidFrameCount(AVAudioFramePosition)
    case cannotCreateConverter
    case cannotCreateBuffer
    case conversionFailed
}
