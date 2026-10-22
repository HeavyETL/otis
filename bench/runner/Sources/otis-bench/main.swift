import Foundation
import HuggingFace
import MLX
import MLXAudioSTT

// usage: otis-bench <engine> <modelDir> <manifest.json> <padSeconds>
//                   <out.jsonl> [tokenizerCacheDir]
// engine: parakeet | whisper | cohereTranscribe (Registry.swift names).
// Loads exactly as MLXTranscriber.warmUp does and calls generate(audio:)
// with default params. Not replicated from the app: Silero VAD gate,
// 1.2 s trailing min-clip pad, sanitize().
let args = CommandLine.arguments
guard args.count >= 6, let pad = Double(args[4]) else {
    FileHandle.standardError.write(Data(
        ("usage: otis-bench <engine> <modelDir> <manifest.json> <padSeconds>"
            + " <out.jsonl> [tokenizerCacheDir]\n").utf8))
    exit(64)
}
let engine = args[1]
let modelDir = URL(fileURLWithPath: args[2])
let manifest = try JSONSerialization.jsonObject(
    with: Data(contentsOf: URL(fileURLWithPath: args[3]))
) as! [[String: Any]]
let outURL = URL(fileURLWithPath: args[5])

func maxRSS() -> Double {
    var ru = rusage()
    getrusage(RUSAGE_SELF, &ru)
    return Double(ru.ru_maxrss) / 1e9  // bytes on macOS
}

func footprintPeak() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
        MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return Double(info.ledger_phys_footprint_peak) / 1e9
}

FileManager.default.createFile(atPath: outURL.path, contents: nil)
let out = try FileHandle(forWritingTo: outURL)
func emit(_ d: [String: Any]) {
    let data = try! JSONSerialization.data(
        withJSONObject: d, options: [.sortedKeys])
    out.write(data)
    out.write(Data("\n".utf8))
}
let t0 = Date()
let model: any STTGenerationModel
do {
    switch engine {
    case "whisper":
        guard args.count >= 7 else {
            throw NSError(domain: "otis-bench", code: 64, userInfo: [
                NSLocalizedDescriptionKey: "whisper needs tokenizerCacheDir",
            ])
        }
        model = try await WhisperModel.fromDirectory(
            modelDir,
            cache: HubCache(cacheDirectory: URL(fileURLWithPath: args[6]))
        )
    case "cohereTranscribe":
        model = try CohereTranscribeModel.fromDirectory(modelDir)
    case "parakeet":
        model = try ParakeetModel.fromDirectory(modelDir)
    default:
        throw NSError(domain: "otis-bench", code: 64, userInfo: [
            NSLocalizedDescriptionKey: "unknown engine \(engine)",
        ])
    }
} catch {
    emit(["event": "load_error", "error": "\(error)"])
    FileHandle.standardError.write(Data("load error: \(error)\n".utf8))
    exit(2)
}
let loadS = Date().timeIntervalSince(t0)
// Prime once with 1 s of silence, as MLXTranscriber does after load.
let tp = Date()
_ = model.generate(audio: MLXArray([Float](repeating: 0, count: 16000)))
let primeS = Date().timeIntervalSince(tp)
emit(["event": "load", "load_s": loadS, "prime_s": primeS, "pad_s": pad,
      "rss_gb": maxRSS(), "footprint_peak_gb": footprintPeak(),
      "mlx_peak_gb": Double(Memory.peakMemory) / 1e9])

let padSamples = [Float](repeating: 0, count: Int(pad * 16000))
for clip in manifest {
    let id = clip["id"] as! String
    let data = try Data(contentsOf: URL(fileURLWithPath: clip["path"] as! String))
    var samples = [Float](repeating: 0, count: data.count / 4)
    _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0) }
    let audio = MLXArray(padSamples + samples)
    Memory.peakMemory = 0
    let s = Date()
    let result = model.generate(audio: audio)
    let dt = Date().timeIntervalSince(s)
    emit(["event": "clip", "id": id, "text": result.text,
          "latency_s": dt, "audio_s": Double(samples.count) / 16000,
          "mlx_peak_gb": Double(Memory.peakMemory) / 1e9,
          "rss_gb": maxRSS(), "footprint_peak_gb": footprintPeak()])
    FileHandle.standardError.write(Data("\(id) \(Int(dt * 1000)) ms\n".utf8))
}
try out.close()
