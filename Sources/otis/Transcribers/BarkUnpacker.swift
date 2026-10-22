import Compression
import Foundation

/// Converts Underdog's `model.bark` into a 4-bit MLX Parakeet folder.
/// Port of bench/runner/Sources/bark-unpack (byte-exact against Underdog's
/// bark_loader + bark_mlx.prepare, see bench/UNPACK.md); keep in sync.
/// Decodes and writes one tensor at a time to bound peak memory.
enum BarkUnpacker {
    struct Failure: Swift.Error, LocalizedError, Equatable {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? {
            "Could not unpack the Underdog model: \(message)."
        }
    }

    static let outputFiles = [
        "config.json", "model.safetensors", "tokenizer.model",
        "tokenizer.vocab", "vocab.txt",
    ]

    /// Writes `outputFiles` into `output`, which must not exist yet.
    /// `mlxDirectory` holds Underdog's `mlx/` config and tokenizer files.
    static func unpack(
        bark: URL,
        mlxDirectory: URL,
        output: URL
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        for name in outputFiles where name != "model.safetensors" {
            try fm.copyItem(
                at: mlxDirectory.appendingPathComponent(name),
                to: output.appendingPathComponent(name)
            )
        }
        let reader = try Reader(url: bark)
        let maps = try reader.entries.map {
            try mlxName($0.name, shape: $0.shape)
        }
        var remaining: [String: Int] = [:]
        for map in maps.compactMap({ $0 }) {
            remaining[map.out, default: 0] += 1
        }
        let order = try plan(
            entries: reader.entries,
            maps: maps,
            remaining: remaining
        )
        let writer = try SafetensorsWriter(
            url: output.appendingPathComponent("model.safetensors"),
            order: order
        )
        defer { writer.closeHandle() }
        var pending: [String: [Float]] = [:]
        for (entry, map) in zip(reader.entries, maps) {
            try Task.checkCancellation()
            let tensor = try reader.next(entry)
            guard let map else { continue }
            var values = tensor.asFloat32()
            if map.lstmBias {
                if let previous = pending.removeValue(forKey: map.out) {
                    for i in values.indices {
                        values[i] = previous[i] + values[i]
                    }
                } else {
                    // Python's `0 + v` turns -0.0 into +0.0.
                    values = values.map { 0 + $0 }
                    if remaining[map.out]! > 1 {
                        pending[map.out] = values
                        continue
                    }
                }
            }
            let data = transposed(values, tensor.shape, map.transpose)
            if matches(quantRe, map.out) != nil {
                let base = String(map.out.dropLast(".weight".count))
                let (w, s, b) = try quantize4(data.map { Float16($0) })
                try writer.write(map.out, w)
                try writer.write("\(base).scales", s)
                try writer.write("\(base).biases", b)
            } else {
                try writer.write(map.out, f16Data(data))
            }
        }
        guard pending.isEmpty else { throw Failure("unpaired LSTM bias") }
        try writer.finish()
        try appendQuantization(
            to: output.appendingPathComponent("config.json")
        )
    }

    private static func plan(
        entries: [Entry],
        maps: [Mapping?],
        remaining: [String: Int]
    ) throws -> [OutTensor] {
        var left = remaining
        var order: [OutTensor] = []
        for (entry, map) in zip(entries, maps) {
            guard let map else { continue }
            left[map.out]! -= 1
            guard left[map.out]! == 0 else { continue }
            let shape = transposedShape(entry.shape, map.transpose)
            guard matches(quantRe, map.out) != nil else {
                order.append(
                    OutTensor(name: map.out, dtype: "F16", shape: shape)
                )
                continue
            }
            let base = String(map.out.dropLast(".weight".count))
            let cols = shape.last!
            guard cols % 64 == 0 else {
                throw Failure("\(map.out): columns not a multiple of 64")
            }
            let lead = Array(shape.dropLast())
            order.append(
                OutTensor(name: map.out, dtype: "U32", shape: lead + [cols / 8])
            )
            for suffix in ["scales", "biases"] {
                order.append(
                    OutTensor(
                        name: "\(base).\(suffix)",
                        dtype: "F16",
                        shape: lead + [cols / 64]
                    )
                )
            }
        }
        return order
    }

    /// Python's json.dump of a config already in json.dumps default form
    /// equals a textual append before the closing brace.
    private static func appendQuantization(to url: URL) throws {
        var text = try String(contentsOf: url, encoding: .utf8)
        let object = try JSONSerialization.jsonObject(
            with: Data(text.utf8)
        ) as? [String: Any]
        guard text.last == "}", object?["quantization"] == nil else {
            throw Failure("config.json has an unexpected form")
        }
        text.removeLast()
        text += #", "quantization": {"bits": 4, "group_size": 64, "#
            + #""mode": "affine"}}"#
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - constriction 0.5.0 ContiguousCategoricalEntropyModel<u32, _, 24>
// (from_floating_point_probabilities_fast) decoded by AnsCoder<u32, u64>.

extension BarkUnpacker {
    private static let precision: UInt64 = 24

    /// Rust `f64 as u32`: truncate toward zero, saturate, NaN -> 0.
    @inline(__always)
    private static func rustF64ToU32(_ x: Double) -> UInt32 {
        if x.isNaN || x <= 0 { return 0 }
        if x >= 4_294_967_296.0 { return .max }
        return UInt32(x)
    }

    /// cdf for `Categorical(counts / counts.sum(), perfect=False)`.
    static func categoricalCDF(
        counts: UnsafeBufferPointer<UInt32>
    ) throws -> [UInt32] {
        let n = counts.count
        guard n >= 2, n < (1 << 24) - 1 else {
            throw Failure("bad categorical alphabet size \(n)")
        }
        // Integer counts < 2^53: the sum is exact in any order.
        var total = 0.0
        for c in counts { total += Double(c) }
        var p = [Double](repeating: 0, count: n)
        for i in 0..<n { p[i] = Double(counts[i]) / total }
        var norm = 0.0
        for x in p { norm += x }
        guard norm.isNormal, norm.sign == .plus else {
            throw Failure("categorical probabilities not normalizable")
        }
        let freeWeight = UInt32(1 << 24) &- UInt32(n)
        let scale = Double(freeWeight) / norm
        var cdf = [UInt32]()
        cdf.reserveCapacity(n + 1)
        var cum = 0.0
        for i in 0..<n {
            cdf.append(
                rustF64ToU32(cum * scale) &+ UInt32(truncatingIfNeeded: i)
            )
            cum += p[i]
        }
        cdf.append(1 << 24)
        return cdf
    }

    struct AnsDecoder {
        private let words: [UInt32]
        private var pos: Int
        private var state: UInt64

        /// AnsCoder::from_compressed(Vec<u32>): pops from the end.
        init(words: [UInt32]) throws {
            self.words = words
            pos = words.count
            state = 0
            guard pos > 0 else { return }
            pos -= 1
            let w0 = words[pos]
            guard w0 != 0 else {
                throw Failure("ANS data ends in a zero word")
            }
            state = UInt64(w0)
            if pos > 0 {
                pos -= 1
                state = state << 32 | UInt64(words[pos])
            }
        }

        /// decode_iid_symbols; calls `sink(i, symbol)`.
        mutating func decode(
            cdf: [UInt32],
            count amount: Int,
            _ sink: (Int, Int) -> Void
        ) {
            let n = cdf.count - 1
            cdf.withUnsafeBufferPointer { c in
                words.withUnsafeBufferPointer { w in
                    var st = state
                    var p = pos
                    for t in 0..<amount {
                        let q = UInt32(truncatingIfNeeded: st & 0xFF_FFFF)
                        var lo = 0
                        var hi = n
                        while lo < hi {
                            let mid = (lo + hi) >> 1
                            if c[mid] <= q { lo = mid + 1 } else { hi = mid }
                        }
                        let s = lo - 1
                        let left = c[s]
                        let prob = c[s + 1] - left
                        st = (st >> BarkUnpacker.precision) * UInt64(prob)
                            + UInt64(q - left)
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
}

// MARK: - LZMA (xz container) via Compression.framework

extension BarkUnpacker {
    private static let xzMagic: [UInt8] = [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]

    private static func unxz(_ src: Data, expected: Int) throws -> Data {
        guard src.starts(with: xzMagic) else {
            throw Failure("LZMA blob is not an xz stream")
        }
        var dst = Data(count: expected + 1)
        let n = dst.withUnsafeMutableBytes { d in
            src.withUnsafeBytes { s in
                compression_decode_buffer(
                    d.bindMemory(to: UInt8.self).baseAddress!,
                    expected + 1,
                    s.bindMemory(to: UInt8.self).baseAddress!,
                    src.count,
                    nil,
                    COMPRESSION_LZMA
                )
            }
        }
        guard n == expected else {
            throw Failure("LZMA produced \(n) bytes, expected \(expected)")
        }
        dst.removeLast()
        return dst
    }

    /// For ansint scales, whose count the header does not record.
    private static func unxzUnknown(_ src: Data) throws -> Data {
        guard src.starts(with: xzMagic) else {
            throw Failure("LZMA blob is not an xz stream")
        }
        var stream = compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!,
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
            src_size: 0,
            state: nil
        )
        guard
            compression_stream_init(
                &stream,
                COMPRESSION_STREAM_DECODE,
                COMPRESSION_LZMA
            ) == COMPRESSION_STATUS_OK
        else { throw Failure("LZMA stream init failed") }
        defer { compression_stream_destroy(&stream) }
        var out = Data()
        let chunk = 1 << 16
        var buffer = [UInt8](repeating: 0, count: chunk)
        try src.withUnsafeBytes { s in
            stream.src_ptr = s.bindMemory(to: UInt8.self).baseAddress!
            stream.src_size = src.count
            while true {
                let status = buffer.withUnsafeMutableBufferPointer {
                    b -> compression_status in
                    stream.dst_ptr = b.baseAddress!
                    stream.dst_size = chunk
                    return compression_stream_process(
                        &stream,
                        Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                    )
                }
                out.append(contentsOf: buffer[0..<(chunk - stream.dst_size)])
                if status == COMPRESSION_STATUS_END { break }
                guard status == COMPRESSION_STATUS_OK else {
                    throw Failure("LZMA stream error")
                }
            }
        }
        return out
    }
}

// MARK: - .bark reader (bark_loader.load_state_dict)

extension BarkUnpacker {
    enum DType: String {
        case f32 = "<f4", f16 = "<f2", i64 = "<i8", i32 = "<i4"

        var size: Int {
            switch self {
            case .f32, .i32: 4
            case .f16: 2
            case .i64: 8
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

        var rawBytes: Data {
            dtype == .f32 ? f32.withUnsafeBytes { Data($0) } : bytes
        }

        /// np.asarray(v, np.float32)
        func asFloat32() -> [Float] {
            switch dtype {
            case .f32:
                return f32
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

        func int(_ key: String) throws -> Int {
            guard let value = raw[key] as? Int else {
                throw Failure("\(name) is missing \(key)")
            }
            return value
        }

        func flag(_ key: String) -> Bool { (raw[key] as? Bool) ?? false }
    }

    final class Reader {
        let format: String
        let entries: [Entry]
        private let handle: FileHandle

        init(url: URL) throws {
            handle = try FileHandle(forReadingFrom: url)
            let lengthData = try handle.read(upToCount: 8) ?? Data()
            guard lengthData.count == 8 else {
                throw Failure("short header")
            }
            let length = lengthData.withUnsafeBytes {
                UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self))
            }
            guard length < 1 << 30 else { throw Failure("bad header length") }
            let head = try handle.read(upToCount: Int(length)) ?? Data()
            guard
                let object = try? JSONSerialization.jsonObject(with: head)
                    as? [String: Any],
                let format = object["format"] as? String,
                let index = object["index"] as? [[String: Any]]
            else { throw Failure("bad header JSON") }
            guard format == "bark-levels-v2" || format == "bark-levels-v3"
            else { throw Failure("unsupported format \(format)") }
            self.format = format
            entries = try index.map { e in
                guard let n = e["n"] as? String, let k = e["k"] as? String,
                    let s = e["shape"] as? [Int]
                else { throw Failure("bad index entry") }
                return Entry(name: n, kind: k, shape: s, raw: e)
            }
        }

        deinit { try? handle.close() }

        private func take(_ count: Int) throws -> Data {
            let data = try handle.read(upToCount: count) ?? Data()
            guard data.count == count else { throw Failure("truncated .bark") }
            return data
        }

        private func blob(_ count: Int, xz: Bool, expected: Int) throws -> Data {
            let data = try take(count)
            let out = xz ? try unxz(data, expected: expected) : data
            guard out.count == expected else {
                throw Failure("blob size \(out.count) != \(expected)")
            }
            return out
        }

        private static func u32s(_ data: Data) throws -> [UInt32] {
            guard data.count % 4 == 0 else { throw Failure("u32 blob size") }
            return data.withUnsafeBytes {
                Array($0.bindMemory(to: UInt32.self))
            }
        }

        /// Decodes the next entry; call once per entry, in order.
        func next(_ e: Entry) throws -> Tensor {
            let count = e.shape.reduce(1, *)
            switch e.kind {
            case "levels2":
                return try levels2(e)
            case let kind where kind.hasPrefix("ansint"):
                guard let bits = Int(kind.dropFirst(6)), (2...16) ~= bits
                else { throw Failure("bad kind \(kind)") }
                return try ansint(e, bits: bits, count: count)
            case "raw":
                let dtype: DType
                switch e.raw["dtype"] as? String {
                case "torch.int64": dtype = .i64
                case "torch.int32": dtype = .i32
                default: dtype = .f16
                }
                let data = try blob(
                    try e.int("b"),
                    xz: e.flag("zr"),
                    expected: count * dtype.size
                )
                return Tensor(
                    name: e.name,
                    shape: e.shape,
                    dtype: dtype,
                    bytes: data
                )
            default:
                throw Failure("unknown kind \(e.kind)")
            }
        }

        private func levels2(_ e: Entry) throws -> Tensor {
            let k = try e.int("K")
            guard let rows = e.shape.first, k > 0 else {
                throw Failure("\(e.name): bad levels2 shape")
            }
            let cols = e.shape.dropFirst().reduce(1, *)
            let levData = try blob(
                try e.int("lev"),
                xz: e.flag("zl"),
                expected: rows * k * 2
            )
            let lev: [Float] = levData.withUnsafeBytes { b in
                b.bindMemory(to: Float16.self).map { Float($0) }
            }
            let meta = try take(try e.int("meta"))
            let nb = (cols * 4 + 7) / 8
            let nsym = 2 * k + 1
            guard meta.count == nb + 16 * nsym * 4 else {
                throw Failure("\(e.name): meta size")
            }
            // np.unpackbits is MSB-first: high nibble is the even column.
            var cls = [UInt8](repeating: 0, count: cols)
            meta.withUnsafeBytes { m in
                for j in 0..<cols {
                    let byte = m[j >> 1]
                    cls[j] = j & 1 == 0 ? byte >> 4 : byte & 0xF
                }
            }
            let counts = try Self.u32s(
                meta.subdata(in: meta.startIndex + nb..<meta.endIndex)
            )
            var decoder = try AnsDecoder(
                words: try Self.u32s(try take(try e.int("b")))
            )
            var out = [Float](repeating: 0, count: rows * cols)
            try counts.withUnsafeBufferPointer { cp in
                try out.withUnsafeMutableBufferPointer { o in
                    for c in 0..<16 {
                        let idx = (0..<cols).filter { cls[$0] == c }
                        let cdf = try categoricalCDF(
                            counts: UnsafeBufferPointer(
                                rebasing: cp[(c * nsym)..<((c + 1) * nsym)]
                            )
                        )
                        var bad = false
                        decoder.decode(cdf: cdf, count: rows * idx.count) {
                            t, code in
                            let col = idx[t / rows]
                            let r = t % rows
                            let v: Float
                            if code == 0 {
                                v = 0
                            } else if code <= k {
                                v = lev[r * k + code - 1]
                            } else if code <= 2 * k {
                                v = -lev[r * k + code - k - 1]
                            } else {
                                bad = true
                                v = 0
                            }
                            o[r * cols + col] = v
                        }
                        if bad { throw Failure("\(e.name): code > 2K") }
                    }
                }
            }
            return Tensor(name: e.name, shape: e.shape, dtype: .f32, f32: out)
        }

        private func ansint(
            _ e: Entry,
            bits: Int,
            count: Int
        ) throws -> Tensor {
            let scaleBytes = try e.int("s")
            let scaleData = e.flag("zs")
                ? try unxzUnknown(try take(scaleBytes))
                : try take(scaleBytes)
            let scale: [Float] = scaleData.withUnsafeBytes { b in
                b.bindMemory(to: Float16.self).map { Float($0) }
            }
            let counts = try Self.u32s(try take(try e.int("meta")))
            var decoder = try AnsDecoder(
                words: try Self.u32s(try take(try e.int("b")))
            )
            let cdf = try counts.withUnsafeBufferPointer {
                try categoricalCDF(counts: $0)
            }
            guard !scale.isEmpty, count % scale.count == 0 else {
                throw Failure(
                    "\(e.name): \(count) values, \(scale.count) scales"
                )
            }
            let per = count / scale.count
            let offset = (1 << (bits - 1)) - 1
            var out = [Float](repeating: 0, count: count)
            out.withUnsafeMutableBufferPointer { o in
                decoder.decode(cdf: cdf, count: count) { t, s in
                    o[t] = Float(Int32(s - offset)) * scale[t / per]
                }
            }
            return Tensor(name: e.name, shape: e.shape, dtype: .f32, f32: out)
        }
    }
}

// MARK: - bark_mlx.to_mlx_names

extension BarkUnpacker {
    private struct Rule {
        let re: NSRegularExpression
        let template: String
    }

    private static let renames: [Rule] = [
        (#"encoder\.subsampling\.layers\."#, "encoder.pre_encode.conv."),
        (#"encoder\.subsampling\.linear\."#, "encoder.pre_encode.out."),
        (#"\.conv\.norm\."#, ".conv.batch_norm."),
        (#"\.q_proj\."#, ".linear_q."),
        (#"\.k_proj\."#, ".linear_k."),
        (#"\.v_proj\."#, ".linear_v."),
        (#"\.o_proj\."#, ".linear_out."),
        (#"\.relative_k_proj\."#, ".linear_pos."),
        (#"\.bias_u$"#, ".pos_bias_u"),
        (#"\.bias_v$"#, ".pos_bias_v"),
        (#"^decoder\.embedding\."#, "decoder.prediction.embed."),
        (#"^encoder_projector\."#, "joint.enc."),
        (#"^decoder\.decoder_projector\."#, "joint.pred."),
        (#"^joint\.head\."#, "joint.joint_net.2."),
    ].map { Rule(re: regex($0.0), template: $0.1) }

    /// Patterns are compile-time literals; a failure is a programming error.
    private static func regex(_ pattern: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern)
    }

    private static let lstmRe = regex(
        #"^decoder\.lstm\.(weight_ih|weight_hh|bias_ih|bias_hh)_l(\d)"#
    )
    private static let subsampRe = regex(
        #"encoder\.subsampling\.layers\.\d+\.weight$"#
    )
    private static let convRe = regex(
        #"conv\.(depthwise_conv|pointwise_conv[12])\.weight$"#
    )
    /// Modules nn.quantize converts in mlx-audio 0.5.3's Parakeet: every
    /// nn.Linear and nn.Embedding (bench/UNPACK.md).
    private static let quantRe = regex(
        #"^(decoder\.prediction\.embed|encoder\.pre_encode\.out|"#
            + #"encoder\.layers\.\d+\.(feed_forward[12]\.linear[12]|"#
            + #"self_attn\.linear_(q|k|v|out|pos))|"#
            + #"joint\.(enc|pred|joint_net\.2))\.weight$"#
    )

    private static func matches(
        _ re: NSRegularExpression,
        _ s: String
    ) -> NSTextCheckingResult? {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }

    private enum Transpose { case none, ohwi, oki }

    private struct Mapping {
        let out: String
        let transpose: Transpose
        let lstmBias: Bool
    }

    private static func mlxName(
        _ key: String,
        shape: [Int]
    ) throws -> Mapping? {
        if key.hasSuffix("num_batches_tracked") || key.hasPrefix("vad_head") {
            return nil
        }
        if let m = matches(lstmRe, key) {
            let kind = String(key[Range(m.range(at: 1), in: key)!])
            let i = String(key[Range(m.range(at: 2), in: key)!])
            let base = "decoder.prediction.dec_rnn.lstm.\(i)"
            switch kind {
            case "weight_ih":
                return Mapping(out: "\(base).Wx", transpose: .none, lstmBias: false)
            case "weight_hh":
                return Mapping(out: "\(base).Wh", transpose: .none, lstmBias: false)
            default:
                return Mapping(out: "\(base).bias", transpose: .none, lstmBias: true)
            }
        }
        var transpose = Transpose.none
        if matches(subsampRe, key) != nil {
            guard shape.count == 4 else { throw Failure("\(key): expected 4-D") }
            transpose = .ohwi
        }
        if matches(convRe, key) != nil {
            guard shape.count == 3 else { throw Failure("\(key): expected 3-D") }
            transpose = .oki
        }
        var name = key
        for rule in renames {
            name = rule.re.stringByReplacingMatches(
                in: name,
                range: NSRange(name.startIndex..., in: name),
                withTemplate: NSRegularExpression.escapedTemplate(
                    for: rule.template
                )
            )
        }
        return Mapping(out: name, transpose: transpose, lstmBias: false)
    }

    private static func transposed(
        _ v: [Float],
        _ shape: [Int],
        _ t: Transpose
    ) -> [Float] {
        switch t {
        case .none:
            return v
        case .ohwi:  // (O, I, H, W) -> (O, H, W, I)
            let (o, i, h, w) = (shape[0], shape[1], shape[2], shape[3])
            var out = [Float](repeating: 0, count: v.count)
            for a in 0..<o {
                for c in 0..<i {
                    for y in 0..<h {
                        for x in 0..<w {
                            out[((a * h + y) * w + x) * i + c] =
                                v[((a * i + c) * h + y) * w + x]
                        }
                    }
                }
            }
            return out
        case .oki:  // (O, I, K) -> (O, K, I)
            let (o, i, k) = (shape[0], shape[1], shape[2])
            var out = [Float](repeating: 0, count: v.count)
            for a in 0..<o {
                for c in 0..<i {
                    for z in 0..<k {
                        out[(a * k + z) * i + c] = v[(a * i + c) * k + z]
                    }
                }
            }
            return out
        }
    }

    private static func transposedShape(
        _ s: [Int],
        _ t: Transpose
    ) -> [Int] {
        switch t {
        case .none: s
        case .ohwi: [s[0], s[2], s[3], s[1]]
        case .oki: [s[0], s[2], s[1]]
        }
    }
}

// MARK: - mlx 0.32.2 affine_quantize (Metal kernel), group 64, 4 bits

extension BarkUnpacker {
    static func quantize4(
        _ w: [Float16],
        groupSize: Int = 64
    ) throws -> (Data, Data, Data) {
        guard w.count % groupSize == 0 else {
            throw Failure("quantize: size not a multiple of \(groupSize)")
        }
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
                        let q = min(
                            ((Float(w[base + i + j]) - bias) / scale)
                                .rounded(),
                            nBins
                        )
                        if q < 0 { negative = true }
                        byte |= UInt8(max(q, 0)) << (4 * j)
                    }
                    p[(base + i) / 2] = byte
                }
            }
        }
        // Metal's uint8 cast is undefined here; refuse rather than guess.
        if negative { throw Failure("quantize produced a negative code") }
        return (
            packed,
            scales.withUnsafeBytes { Data($0) },
            biases.withUnsafeBytes { Data($0) }
        )
    }

    private static func f16Data(_ v: [Float]) -> Data {
        v.map { Float16($0) }.withUnsafeBytes { Data($0) }
    }
}

// MARK: - safetensors streaming writer

extension BarkUnpacker {
    private struct OutTensor {
        let name: String
        let dtype: String
        let shape: [Int]
        var bytes: Int { shape.reduce(1, *) * (dtype == "F16" ? 2 : 4) }
    }

    /// Header keys sorted (as mlx writes them); data in decode order so
    /// tensors stream. Loaders address tensors by header offsets.
    private final class SafetensorsWriter {
        private let handle: FileHandle
        private let order: [OutTensor]
        private var next = 0

        init(url: URL, order: [OutTensor]) throws {
            guard
                FileManager.default.createFile(
                    atPath: url.path,
                    contents: nil
                )
            else { throw Failure("cannot create \(url.lastPathComponent)") }
            handle = try FileHandle(forWritingTo: url)
            self.order = order
            var offsets: [String: (Int, Int)] = [:]
            var offset = 0
            for t in order {
                offsets[t.name] = (offset, offset + t.bytes)
                offset += t.bytes
            }
            var json = #"{"__metadata__":null"#
            let sorted = order.sorted {
                Array($0.name.utf8).lexicographicallyPrecedes(
                    Array($1.name.utf8)
                )
            }
            for t in sorted {
                let (a, b) = offsets[t.name]!
                let shape = t.shape.map(String.init).joined(separator: ",")
                json += #","\#(t.name)":{"data_offsets":[\#(a),\#(b)],"#
                    + #""dtype":"\#(t.dtype)","shape":[\#(shape)]}"#
            }
            json += "}"
            let header = Data(json.utf8)
            var length = UInt64(header.count).littleEndian
            try handle.write(contentsOf: Data(bytes: &length, count: 8))
            try handle.write(contentsOf: header)
        }

        func write(_ name: String, _ data: Data) throws {
            guard next < order.count, order[next].name == name,
                order[next].bytes == data.count
            else {
                throw Failure("unexpected tensor \(name)")
            }
            try handle.write(contentsOf: data)
            next += 1
        }

        func finish() throws {
            guard next == order.count else {
                throw Failure("\(order.count - next) tensors missing")
            }
            try handle.synchronize()
        }

        func closeHandle() { try? handle.close() }
    }
}
