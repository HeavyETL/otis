// bark-unpack: pure-Swift port of Underdog's bark_loader.load_state_dict +
// bark_mlx.prepare (fp16 or 4-bit affine MLX folder). No Python, no
// constriction, no liblzma: ANS decoding is reimplemented from constriction
// 0.5.0 and LZMA (xz) goes through Apple's Compression framework. Decodes one
// tensor at a time and streams it to disk. See bench/UNPACK.md.
//
//   bark-unpack <model.bark> <out_dir> [--bits 16|4] [--mlx-dir DIR]
//   bark-unpack --dump-sd <model.bark> <dir>   # pre-rename state dict, raw
import Compression
import Foundation

struct UnpackError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

// MARK: - constriction 0.5.0: ContiguousCategoricalEntropyModel<u32, _, 24>
// built by from_floating_point_probabilities_fast, decoded by AnsCoder<u32, u64>.

let precision: UInt64 = 24

/// Rust `f64 as u32`: truncate toward zero, saturate, NaN -> 0.
@inline(__always)
func rustF64ToU32(_ x: Double) -> UInt32 {
    if x.isNaN || x <= 0 { return 0 }
    if x >= 4_294_967_296.0 { return .max }
    return UInt32(x)
}

/// cdf for `Categorical(counts / counts.sum(), perfect=False)`; n + 1 entries.
func categoricalCDF(counts: UnsafeBufferPointer<UInt32>) throws -> [UInt32] {
    let n = counts.count
    guard n >= 2, n < (1 << 24) - 1 else {
        throw UnpackError("categorical: bad alphabet size \(n)")
    }
    // numpy: counts.astype(f64); counts / counts.sum(). Integer-valued, sum
    // exact (< 2^53) whatever the summation order.
    var total = 0.0
    for c in counts { total += Double(c) }
    var p = [Double](repeating: 0, count: n)
    for i in 0..<n { p[i] = Double(counts[i]) / total }
    // fast_quantized_cdf: sequential f64 sum.
    var norm = 0.0
    for x in p { norm += x }
    guard norm.isNormal, norm.sign == .plus else {
        throw UnpackError("categorical: probabilities not normalizable")
    }
    let freeWeight = UInt32(1 << 24) &- UInt32(n)
    let scale = Double(freeWeight) / norm
    var cdf = [UInt32]()
    cdf.reserveCapacity(n + 1)
    var cum = 0.0
    for i in 0..<n {
        cdf.append(rustF64ToU32(cum * scale) &+ UInt32(truncatingIfNeeded: i))
        cum += p[i]
    }
    cdf.append(1 << 24)
    return cdf
}

struct AnsDecoder {
    private let words: [UInt32]
    private var pos: Int  // words[0..<pos] still on the stack
    private var state: UInt64

    /// AnsCoder::from_compressed(Vec<u32>): pop from the end.
    init(words: [UInt32]) throws {
        self.words = words
        pos = words.count
        state = 0
        if pos > 0 {
            pos -= 1
            let w0 = words[pos]
            guard w0 != 0 else {
                throw UnpackError("ANS data ends in a zero word")
            }
            state = UInt64(w0)
            if pos > 0 {
                pos -= 1
                state = state << 32 | UInt64(words[pos])
            }
        }
    }

    /// decode_iid_symbols(amt, model); calls `sink(i, symbol)`.
    mutating func decode(
        cdf: [UInt32], count amt: Int, _ sink: (Int, Int) -> Void
    ) {
        let n = cdf.count - 1
        cdf.withUnsafeBufferPointer { c in
            words.withUnsafeBufferPointer { w in
                var st = state
                var p = pos
                for t in 0..<amt {
                    let q = UInt32(truncatingIfNeeded: st & 0xFF_FFFF)
                    // last i in 0..<n with c[i] <= q
                    var lo = 0
                    var hi = n
                    while lo < hi {
                        let mid = (lo + hi) >> 1
                        if c[mid] <= q { lo = mid + 1 } else { hi = mid }
                    }
                    let s = lo - 1
                    let left = c[s]
                    let prob = c[s + 1] - left
                    st = (st >> precision) * UInt64(prob) + UInt64(q - left)
                    if st < 1 << 32, p > 0 {
                        p -= 1
                        st = st << 32 | UInt64(w[p])
                    }
                    sink(t, s)
                }
                state = st
                pos = p
            }
        }
    }
}

// MARK: - LZMA (xz container) via Compression.framework

func unxz(_ src: Data, expected: Int) throws -> Data {
    guard src.starts(with: [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) else {
        throw UnpackError("LZMA blob is not an xz stream")
    }
    var dst = Data(count: expected + 1)
    let n = dst.withUnsafeMutableBytes { d in
        src.withUnsafeBytes { s in
            compression_decode_buffer(
                d.bindMemory(to: UInt8.self).baseAddress!, expected + 1,
                s.bindMemory(to: UInt8.self).baseAddress!, src.count,
                nil, COMPRESSION_LZMA)
        }
    }
    guard n == expected else {
        throw UnpackError("LZMA: got \(n) bytes, expected \(expected)")
    }
    dst.removeLast()
    return dst
}

// MARK: - .bark reader (bark_loader.load_state_dict)

enum DType: String {
    case f32 = "<f4", f16 = "<f2", i64 = "<i8", i32 = "<i4"
    var size: Int {
        switch self {
        case .f32: 4
        case .f16: 2
        case .i64: 8
        case .i32: 4
        }
    }
}

struct Tensor {
    let name: String
    let shape: [Int]
    let dtype: DType
    /// f32 payload for levels2/ansint; raw bytes otherwise.
    var f32: [Float] = []
    var bytes = Data()

    var count: Int { shape.reduce(1, *) }

    var rawBytes: Data {
        dtype == .f32 ? f32.withUnsafeBytes { Data($0) } : bytes
    }

    /// np.asarray(v, np.float32)
    func asFloat32() -> [Float] {
        switch dtype {
        case .f32: return f32
        case .f16:
            return bytes.withUnsafeBytes { b in
                b.bindMemory(to: Float16.self).map { Float($0) }
            }
        case .i64:
            return bytes.withUnsafeBytes { b in
                b.bindMemory(to: Int64.self).map { Float($0) }
            }
        case .i32:
            return bytes.withUnsafeBytes { b in
                b.bindMemory(to: Int32.self).map { Float($0) }
            }
        }
    }
}

struct Entry {
    let name: String
    let kind: String
    let shape: [Int]
    let raw: [String: Any]

    func int(_ k: String) throws -> Int {
        guard let v = raw[k] as? Int else {
            throw UnpackError("\(name): missing \(k)")
        }
        return v
    }

    func flag(_ k: String) -> Bool { (raw[k] as? Bool) ?? false }
}

final class BarkReader {
    let format: String
    let entries: [Entry]
    private let fh: FileHandle

    init(path: String) throws {
        guard let fh = FileHandle(forReadingAtPath: path) else {
            throw UnpackError("cannot open \(path)")
        }
        self.fh = fh
        let lenData = try fh.read(upToCount: 8) ?? Data()
        guard lenData.count == 8 else { throw UnpackError("short header") }
        let n = lenData.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
        let head = try fh.read(upToCount: Int(n)) ?? Data()
        guard let obj = try JSONSerialization.jsonObject(with: head) as? [String: Any],
              let format = obj["format"] as? String,
              let index = obj["index"] as? [[String: Any]]
        else { throw UnpackError("bad header JSON") }
        guard format == "bark-levels-v2" || format == "bark-levels-v3" else {
            throw UnpackError("unsupported format \(format)")
        }
        self.format = format
        entries = try index.map { e in
            guard let n = e["n"] as? String, let k = e["k"] as? String,
                  let s = e["shape"] as? [Int]
            else { throw UnpackError("bad index entry") }
            return Entry(name: n, kind: k, shape: s, raw: e)
        }
    }

    private func take(_ n: Int) throws -> Data {
        let d = try fh.read(upToCount: n) ?? Data()
        guard d.count == n else { throw UnpackError("truncated .bark") }
        return d
    }

    private func blob(_ n: Int, xz: Bool, expected: Int) throws -> Data {
        let d = try take(n)
        let out = xz ? try unxz(d, expected: expected) : d
        guard out.count == expected else {
            throw UnpackError("blob size \(out.count) != \(expected)")
        }
        return out
    }

    private static func u32s(_ d: Data) throws -> [UInt32] {
        guard d.count % 4 == 0 else { throw UnpackError("u32 blob size") }
        return d.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
    }

    /// Decodes the next entry; call once per entry, in order.
    func next(_ e: Entry) throws -> Tensor {
        let count = e.shape.reduce(1, *)
        switch e.kind {
        case "levels2":
            return try levels2(e, count: count)
        case let k where k.hasPrefix("ansint"):
            guard let bits = Int(k.dropFirst(6)) else {
                throw UnpackError("bad kind \(k)")
            }
            return try ansint(e, bits: bits, count: count)
        case "raw":
            let dt: DType = switch e.raw["dtype"] as? String {
            case "torch.int64": .i64
            case "torch.int32": .i32
            default: .f16
            }
            let d = try blob(try e.int("b"), xz: e.flag("zr"), expected: count * dt.size)
            return Tensor(name: e.name, shape: e.shape, dtype: dt, bytes: d)
        default:
            throw UnpackError("unknown kind \(e.kind)")
        }
    }

    private func levels2(_ e: Entry, count: Int) throws -> Tensor {
        let K = try e.int("K")
        let rows = e.shape[0]
        let cols = e.shape.dropFirst().reduce(1, *)
        let levData = try blob(try e.int("lev"), xz: e.flag("zl"), expected: rows * K * 2)
        let lev: [Float] = levData.withUnsafeBytes { b in
            b.bindMemory(to: Float16.self).map { Float($0) }
        }
        let meta = try take(try e.int("meta"))
        let nb = (cols * 4 + 7) / 8
        let nsym = 2 * K + 1
        guard meta.count == nb + 16 * nsym * 4 else {
            throw UnpackError("\(e.name): meta size")
        }
        // np.unpackbits is MSB-first: column j = nibble j, high nibble first.
        var cls = [UInt8](repeating: 0, count: cols)
        meta.withUnsafeBytes { m in
            for j in 0..<cols {
                let byte = m[j >> 1]
                cls[j] = j & 1 == 0 ? byte >> 4 : byte & 0xF
            }
        }
        let counts = try Self.u32s(meta.subdata(in: meta.startIndex + nb ..< meta.endIndex))
        var dec = try AnsDecoder(words: try Self.u32s(try take(try e.int("b"))))
        var out = [Float](repeating: 0, count: rows * cols)
        try counts.withUnsafeBufferPointer { cp in
            try out.withUnsafeMutableBufferPointer { o in
                for c in 0..<16 {
                    let idx = (0..<cols).filter { cls[$0] == c }
                    let cdf = try categoricalCDF(
                        counts: UnsafeBufferPointer(rebasing: cp[(c * nsym)..<((c + 1) * nsym)]))
                    var bad = false
                    dec.decode(cdf: cdf, count: rows * idx.count) { t, code in
                        let col = idx[t / rows]
                        let r = t % rows
                        let v: Float
                        if code == 0 {
                            v = 0
                        } else if code <= K {
                            v = lev[r * K + code - 1]
                        } else if code <= 2 * K {
                            v = -lev[r * K + code - K - 1]
                        } else {
                            bad = true
                            v = 0
                        }
                        o[r * cols + col] = v
                    }
                    if bad { throw UnpackError("\(e.name): code > 2K") }
                }
            }
        }
        return Tensor(name: e.name, shape: e.shape, dtype: .f32, f32: out)
    }

    private func ansint(_ e: Entry, bits: Int, count: Int) throws -> Tensor {
        let sBytes = try e.int("s")
        // Scale count is not in the header; the decompressed size defines it.
        let sData: Data
        if e.flag("zs") {
            sData = try unxzUnknown(try take(sBytes))
        } else {
            sData = try take(sBytes)
        }
        let scale: [Float] = sData.withUnsafeBytes { b in
            b.bindMemory(to: Float16.self).map { Float($0) }
        }
        let counts = try Self.u32s(try take(try e.int("meta")))
        var dec = try AnsDecoder(words: try Self.u32s(try take(try e.int("b"))))
        let cdf = try counts.withUnsafeBufferPointer { try categoricalCDF(counts: $0) }
        guard !scale.isEmpty, count % scale.count == 0 else {
            throw UnpackError("\(e.name): \(count) values, \(scale.count) scales")
        }
        let per = count / scale.count
        let offset = (1 << (bits - 1)) - 1
        var out = [Float](repeating: 0, count: count)
        out.withUnsafeMutableBufferPointer { o in
            dec.decode(cdf: cdf, count: count) { t, s in
                o[t] = Float(Int32(s - offset)) * scale[t / per]
            }
        }
        return Tensor(name: e.name, shape: e.shape, dtype: .f32, f32: out)
    }

    /// LZMA with unknown output size (ansint scales: one f16 per row, but
    /// the row count is not in the header); streaming decoder.
    private func unxzUnknown(_ src: Data) throws -> Data {
        guard src.starts(with: [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) else {
            throw UnpackError("LZMA blob is not an xz stream")
        }
        var stream = compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA)
            == COMPRESSION_STATUS_OK
        else { throw UnpackError("compression_stream_init failed") }
        defer { compression_stream_destroy(&stream) }
        var out = Data()
        let chunk = 1 << 16
        var buf = [UInt8](repeating: 0, count: chunk)
        try src.withUnsafeBytes { s in
            stream.src_ptr = s.bindMemory(to: UInt8.self).baseAddress!
            stream.src_size = src.count
            while true {
                let status = buf.withUnsafeMutableBufferPointer { b -> compression_status in
                    stream.dst_ptr = b.baseAddress!
                    stream.dst_size = chunk
                    return compression_stream_process(
                        &stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }
                out.append(contentsOf: buf[0..<(chunk - stream.dst_size)])
                if status == COMPRESSION_STATUS_END { break }
                guard status == COMPRESSION_STATUS_OK else {
                    throw UnpackError("LZMA stream error")
                }
            }
        }
        return out
    }
}

// MARK: - bark_mlx.to_mlx_names

struct Rule {
    let re: NSRegularExpression
    let template: String
}

let renames: [Rule] = [
    (#"encoder\.subsampling\.layers\."#, "encoder.pre_encode.conv."),
    (#"encoder\.subsampling\.linear\."#, "encoder.pre_encode.out."),
    (#"\.conv\.norm\."#, ".conv.batch_norm."), (#"\.q_proj\."#, ".linear_q."),
    (#"\.k_proj\."#, ".linear_k."), (#"\.v_proj\."#, ".linear_v."),
    (#"\.o_proj\."#, ".linear_out."), (#"\.relative_k_proj\."#, ".linear_pos."),
    (#"\.bias_u$"#, ".pos_bias_u"), (#"\.bias_v$"#, ".pos_bias_v"),
    (#"^decoder\.embedding\."#, "decoder.prediction.embed."),
    (#"^encoder_projector\."#, "joint.enc."),
    (#"^decoder\.decoder_projector\."#, "joint.pred."),
    (#"^joint\.head\."#, "joint.joint_net.2."),
].map { Rule(re: try! NSRegularExpression(pattern: $0.0), template: $0.1) }

func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
let lstmRe = regex(#"^decoder\.lstm\.(weight_ih|weight_hh|bias_ih|bias_hh)_l(\d)"#)
let subsampRe = regex(#"encoder\.subsampling\.layers\.\d+\.weight$"#)
let convRe = regex(#"conv\.(depthwise_conv|pointwise_conv[12])\.weight$"#)
/// Modules nn.quantize converts in mlx-audio 0.5.3's Parakeet (every
/// nn.Linear and nn.Embedding; see UNPACK.md).
let quantRe = regex(
    #"^(decoder\.prediction\.embed|encoder\.pre_encode\.out|encoder\.layers\.\d+\.(feed_forward[12]\.linear[12]|self_attn\.linear_(q|k|v|out|pos))|joint\.(enc|pred|joint_net\.2))\.weight$"#)

func matches(_ re: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
    re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
}

enum Transpose { case none, ohwi, oki }

struct Mapping {
    let out: String
    let transpose: Transpose
    let lstmBias: Bool
}

func mlxName(_ k: String, shape: [Int]) throws -> Mapping? {
    if k.hasSuffix("num_batches_tracked") || k.hasPrefix("vad_head") { return nil }
    if let m = matches(lstmRe, k) {
        let kind = String(k[Range(m.range(at: 1), in: k)!])
        let i = String(k[Range(m.range(at: 2), in: k)!])
        let base = "decoder.prediction.dec_rnn.lstm.\(i)"
        switch kind {
        case "weight_ih": return Mapping(out: "\(base).Wx", transpose: .none, lstmBias: false)
        case "weight_hh": return Mapping(out: "\(base).Wh", transpose: .none, lstmBias: false)
        default: return Mapping(out: "\(base).bias", transpose: .none, lstmBias: true)
        }
    }
    var t = Transpose.none
    if matches(subsampRe, k) != nil {
        guard shape.count == 4 else { throw UnpackError("\(k): expected 4-D") }
        t = .ohwi
    }
    if matches(convRe, k) != nil {
        guard shape.count == 3 else { throw UnpackError("\(k): expected 3-D") }
        t = .oki
    }
    var name = k
    for r in renames {
        name = r.re.stringByReplacingMatches(
            in: name, range: NSRange(name.startIndex..., in: name),
            withTemplate: NSRegularExpression.escapedTemplate(for: r.template))
    }
    return Mapping(out: name, transpose: t, lstmBias: false)
}

func transposed(_ v: [Float], _ shape: [Int], _ t: Transpose) -> ([Float], [Int]) {
    switch t {
    case .none:
        return (v, shape)
    case .ohwi:  // (O, I, H, W) -> (O, H, W, I)
        let (O, I, H, W) = (shape[0], shape[1], shape[2], shape[3])
        var o = [Float](repeating: 0, count: v.count)
        for a in 0..<O { for i in 0..<I { for h in 0..<H { for w in 0..<W {
            o[((a * H + h) * W + w) * I + i] = v[((a * I + i) * H + h) * W + w]
        } } } }
        return (o, [O, H, W, I])
    case .oki:  // (O, I, K) -> (O, K, I)
        let (O, I, K) = (shape[0], shape[1], shape[2])
        var o = [Float](repeating: 0, count: v.count)
        for a in 0..<O { for i in 0..<I { for k in 0..<K {
            o[(a * K + k) * I + i] = v[(a * I + i) * K + k]
        } } }
        return (o, [O, K, I])
    }
}

func transposedShape(_ s: [Int], _ t: Transpose) -> [Int] {
    switch t {
    case .none: s
    case .ohwi: [s[0], s[2], s[3], s[1]]
    case .oki: [s[0], s[2], s[1]]
    }
}

// MARK: - mlx 0.32.2 affine_quantize (Metal kernel), f16 in, group 64, 4 bits

func quantize4(_ w: [Float16], groupSize: Int = 64) throws -> (Data, Data, Data) {
    precondition(w.count % groupSize == 0)
    let groups = w.count / groupSize
    let nBins: Float = 15
    let eps: Float = 1e-7
    var packed = Data(count: w.count / 2)
    var scales = [Float16](repeating: 0, count: groups)
    var biases = [Float16](repeating: 0, count: groups)
    var negative = false
    packed.withUnsafeMutableBytes { pb in
        let p = pb.bindMemory(to: UInt8.self)
        for g in 0..<groups {
            let base = g * groupSize
            var wMin = Float(Float16.greatestFiniteMagnitude)
            var wMax: Float = 0
            for i in 0..<groupSize {
                let v = Float(w[base + i])
                wMin = min(wMin, v)
                wMax = max(wMax, v)
            }
            var scale = max((wMax - wMin) / nBins, eps)
            let side = abs(wMin) > abs(wMax)
            scale = side ? scale : -scale
            let edge = side ? wMin : wMax
            let q0 = (edge / scale).rounded()
            let atZero = q0 == 0
            scale = atZero ? scale : edge / q0
            let bias: Float = atZero ? 0 : edge
            scales[g] = Float16(scale)
            biases[g] = Float16(bias)
            for i in stride(from: 0, to: groupSize, by: 2) {
                var byte: UInt8 = 0
                for j in 0..<2 {
                    let q = min(((Float(w[base + i + j]) - bias) / scale).rounded(), nBins)
                    if q < 0 { negative = true }
                    byte |= UInt8(max(q, 0)) << (4 * j)
                }
                p[(base + i) / 2] = byte
            }
        }
    }
    if negative { throw UnpackError("quantize: negative code (uint8 cast UB in Metal)") }
    return (packed, scales.withUnsafeBytes { Data($0) }, biases.withUnsafeBytes { Data($0) })
}

// MARK: - safetensors streaming writer

struct OutTensor {
    let name: String
    let dtype: String  // F16 / U32
    let shape: [Int]
    var bytes: Int { shape.reduce(1, *) * (dtype == "F16" ? 2 : 4) }
}

final class SafetensorsWriter {
    private let fh: FileHandle
    private let order: [OutTensor]
    private var next = 0

    /// Header lists keys sorted (as mlx's std::map JSON does); data follows
    /// in `order` (decode order) so tensors can be streamed.
    init(path: String, order: [OutTensor]) throws {
        FileManager.default.createFile(atPath: path, contents: nil)
        guard let fh = FileHandle(forWritingAtPath: path) else {
            throw UnpackError("cannot write \(path)")
        }
        self.fh = fh
        self.order = order
        var offsets: [String: (Int, Int)] = [:]
        var off = 0
        for t in order {
            offsets[t.name] = (off, off + t.bytes)
            off += t.bytes
        }
        var json = #"{"__metadata__":null"#
        for t in order.sorted(by: { Array($0.name.utf8).lexicographicallyPrecedes(Array($1.name.utf8)) }) {
            let (a, b) = offsets[t.name]!
            json += #","\#(t.name)":{"data_offsets":[\#(a),\#(b)],"dtype":"\#(t.dtype)","shape":[\#(t.shape.map(String.init).joined(separator: ","))]}"#
        }
        json += "}"
        let hj = Data(json.utf8)
        var n = UInt64(hj.count).littleEndian
        try fh.write(contentsOf: Data(bytes: &n, count: 8))
        try fh.write(contentsOf: hj)
    }

    func write(_ name: String, _ data: Data) throws {
        guard next < order.count, order[next].name == name, order[next].bytes == data.count else {
            throw UnpackError("writer: unexpected tensor \(name) (\(data.count) bytes)")
        }
        try fh.write(contentsOf: data)
        next += 1
    }

    func close() throws {
        guard next == order.count else { throw UnpackError("writer: \(order.count - next) tensors missing") }
        try fh.close()
    }
}

// MARK: - prepare

func f16Data(_ v: [Float]) -> Data {
    let h = v.map { Float16($0) }
    return h.withUnsafeBytes { Data($0) }
}

func prepare(bark: String, outDir: String, bits: Int, mlxDir: String) throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: "\(outDir)/model.safetensors") { return }
    try fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    for f in ["config.json", "tokenizer.model", "tokenizer.vocab", "vocab.txt"] {
        let dst = "\(outDir)/\(f)"
        if fm.fileExists(atPath: dst) { try fm.removeItem(atPath: dst) }
        try fm.copyItem(atPath: "\(mlxDir)/\(f)", toPath: dst)
    }
    let reader = try BarkReader(path: bark)
    FileHandle.standardError.write(Data("format \(reader.format), \(reader.entries.count) entries\n".utf8))

    // Plan: output tensors in the order they complete.
    let maps = try reader.entries.map { try mlxName($0.name, shape: $0.shape) }
    var remaining: [String: Int] = [:]
    for m in maps.compactMap({ $0 }) { remaining[m.out, default: 0] += 1 }
    var left = remaining
    var order: [OutTensor] = []
    for (e, m) in zip(reader.entries, maps) {
        guard let m else { continue }
        left[m.out]! -= 1
        guard left[m.out]! == 0 else { continue }
        let shape = transposedShape(e.shape, m.transpose)
        let q = bits == 4 && matches(quantRe, m.out) != nil
        if q {
            let base = String(m.out.dropLast(".weight".count))
            let rows = shape.dropLast().reduce(1, *)
            let cols = shape.last!
            guard cols % 64 == 0 else { throw UnpackError("\(m.out): cols % 64") }
            let lead = Array(shape.dropLast())
            order.append(OutTensor(name: m.out, dtype: "U32", shape: lead + [cols / 8]))
            order.append(OutTensor(name: "\(base).scales", dtype: "F16", shape: lead + [cols / 64]))
            order.append(OutTensor(name: "\(base).biases", dtype: "F16", shape: lead + [cols / 64]))
            _ = rows
        } else {
            order.append(OutTensor(name: m.out, dtype: "F16", shape: shape))
        }
    }
    let tmp = "\(outDir)/model.safetensors.tmp"
    let writer = try SafetensorsWriter(path: tmp, order: order)
    var pending: [String: [Float]] = [:]
    for (e, m) in zip(reader.entries, maps) {
        let t = try reader.next(e)
        guard let m else { continue }
        var v = t.asFloat32()
        if m.lstmBias {
            if let prev = pending.removeValue(forKey: m.out) {
                // out.get(base.bias, 0) + v, f32
                for i in v.indices { v[i] = prev[i] + v[i] }
            } else {
                v = v.map { 0 + $0 }  // 0 + v: turns -0.0 into +0.0
                if remaining[m.out]! > 1 {
                    pending[m.out] = v
                    continue
                }
            }
        }
        let (tv, _) = transposed(v, t.shape, m.transpose)
        if bits == 4 && matches(quantRe, m.out) != nil {
            let base = String(m.out.dropLast(".weight".count))
            let (w, s, b) = try quantize4(tv.map { Float16($0) })
            try writer.write(m.out, w)
            try writer.write("\(base).scales", s)
            try writer.write("\(base).biases", b)
        } else {
            try writer.write(m.out, f16Data(tv))
        }
    }
    guard pending.isEmpty else { throw UnpackError("unpaired LSTM bias") }
    try writer.close()
    if bits == 4 {
        // json.dump(cfg) of a config already in json.dumps default form:
        // textual append before the closing brace.
        let path = "\(outDir)/config.json"
        var s = try String(contentsOfFile: path, encoding: .utf8)
        let obj = try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any]
        guard s.last == "}", obj?["quantization"] == nil else {
            throw UnpackError("config.json: unexpected form")
        }
        s.removeLast()
        s += #", "quantization": {"bits": 4, "group_size": 64, "mode": "affine"}}"#
        try s.write(toFile: path, atomically: true, encoding: .utf8)
    }
    try fm.moveItem(atPath: tmp, toPath: "\(outDir)/model.safetensors")
}

func dumpStateDict(bark: String, dir: String) throws {
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let reader = try BarkReader(path: bark)
    FileHandle.standardError.write(Data("format \(reader.format), \(reader.entries.count) entries\n".utf8))
    var index: [String: Any] = [:]
    for e in reader.entries {
        let t = try reader.next(e)
        try t.rawBytes.write(to: URL(fileURLWithPath: "\(dir)/\(t.name).bin"))
        index[t.name] = [t.dtype.rawValue, t.shape] as [Any]
    }
    try JSONSerialization.data(withJSONObject: index, options: [.sortedKeys])
        .write(to: URL(fileURLWithPath: "\(dir)/index.json"))
}

// MARK: - main

var args = Array(CommandLine.arguments.dropFirst())
do {
    if args.first == "--dump-sd", args.count == 3 {
        try dumpStateDict(bark: args[1], dir: args[2])
    } else if args.count >= 2 {
        let bark = args[0]
        let out = args[1]
        var bits = 16
        var mlxDir = (URL(fileURLWithPath: bark).deletingLastPathComponent().path) + "/mlx"
        var i = 2
        while i < args.count {
            switch args[i] {
            case "--bits" where i + 1 < args.count: bits = Int(args[i + 1]) ?? 0; i += 2
            case "--mlx-dir" where i + 1 < args.count: mlxDir = args[i + 1]; i += 2
            default: throw UnpackError("unknown argument \(args[i])")
            }
        }
        guard bits == 16 || bits == 4 else { throw UnpackError("--bits must be 16 or 4") }
        try prepare(bark: bark, outDir: out, bits: bits, mlxDir: mlxDir)
    } else {
        throw UnpackError("usage: bark-unpack <model.bark> <out_dir> [--bits 16|4] [--mlx-dir DIR]\n       bark-unpack --dump-sd <model.bark> <dir>")
    }
} catch {
    FileHandle.standardError.write(Data("bark-unpack: \(error)\n".utf8))
    exit(1)
}
