import Foundation

/// Turns a raw 32-bit float capture into a finished 24-bit WAV: trims the silence at both ends,
/// adds short fades and lowers the level if needed so the true peak stays at or under -1 dBTP.
/// Runs in the app (not the memory-limited extension) and reads the file in chunks.
enum Cleanup {
    static let silenceThreshold: Float = 0.001      // -60 dBFS
    static let ceilingDB = -1.05
    static let chunkFrames = 65_536

    struct Silent: LocalizedError {
        var errorDescription: String? { "Nothing but silence in this capture." }
    }

    /// `capture-x.raw.wav` becomes `capture-x.wav`.
    static func outputURL(for raw: URL) -> URL {
        let name = raw.lastPathComponent.replacingOccurrences(of: ".raw.wav", with: ".wav")
        return raw.deletingLastPathComponent().appendingPathComponent(name)
    }

    /// Writes the cleaned file next to the raw one and returns the gain applied in dB (0 or less).
    static func process(raw: URL) throws -> Double {
        guard let info = FloatWAVWriter.info(url: raw), info.frames > 0 else { throw Silent() }
        let ch = info.channels
        let rate = info.sampleRate
        let input = try FileHandle(forReadingFrom: raw)
        defer { try? input.close() }

        // Pass 1: find the first and last frame that are not silent.
        var first: Int64 = -1
        var last: Int64 = -1
        try forEachChunk(input, channels: ch, from: 0, to: info.frames) { start, samples in
            for i in 0..<(samples.count / ch) {
                for c in 0..<ch where abs(samples[i * ch + c]) > silenceThreshold {
                    let frame = start + Int64(i)
                    if first < 0 { first = frame }
                    last = frame
                }
            }
        }
        guard first >= 0 else { throw Silent() }
        let begin = max(0, first - Int64(rate / 20))                  // keep 50 ms before
        let end = min(info.frames, last + 1 + Int64(rate / 4))        // keep 250 ms after
        let length = end - begin
        let fadeIn = Int64(rate / 100)                                // 10 ms
        let fadeOut = Int64(rate / 10)                                // 100 ms

        func fade(_ samples: inout [Float], at start: Int64) {
            for i in 0..<(samples.count / ch) {
                let n = start + Int64(i) - begin
                var g: Float = 1
                if n < fadeIn { g = Float(n) / Float(fadeIn) }
                let left = length - 1 - n
                if left < fadeOut { g = min(g, Float(left) / Float(fadeOut)) }
                if g < 1 { for c in 0..<ch { samples[i * ch + c] *= g } }
            }
        }

        // Pass 2: measure the true peak (4x oversampled) of the trimmed, faded audio.
        var meter = TruePeak(channels: ch)
        try forEachChunk(input, channels: ch, from: begin, to: end) { start, samples in
            fade(&samples, at: start)
            meter.add(samples)
        }
        meter.add([Float](repeating: 0, count: TruePeak.taps * ch))
        let ceiling = pow(10, ceilingDB / 20)
        let gain = meter.peak > ceiling ? ceiling / meter.peak : 1

        // Pass 3: write 24-bit PCM, then move it into place so a half-written file never shows.
        let output = outputURL(for: raw)
        let partial = output.appendingPathExtension("partial")
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let out = try FileHandle(forWritingTo: partial)
        defer {
            try? out.close()
            try? FileManager.default.removeItem(at: partial)          // no-op after a successful move
        }
        try out.write(contentsOf: header(sampleRate: rate, channels: ch,
                                         dataBytes: UInt32(truncatingIfNeeded: length * Int64(ch * 3))))
        try forEachChunk(input, channels: ch, from: begin, to: end) { start, samples in
            fade(&samples, at: start)
            var bytes = [UInt8]()
            bytes.reserveCapacity(samples.count * 3)
            for s in samples {
                let v = (Double(s) * gain * 8_388_607).rounded()
                let n = Int32(max(-8_388_608, min(8_388_607, v)))
                bytes.append(UInt8(truncatingIfNeeded: n))
                bytes.append(UInt8(truncatingIfNeeded: n >> 8))
                bytes.append(UInt8(truncatingIfNeeded: n >> 16))
            }
            try out.write(contentsOf: Data(bytes))
        }
        try out.close()
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: partial, to: output)
        return 20 * log10(gain)
    }

    /// Calls `body` with the first frame number and the interleaved samples of each chunk.
    private static func forEachChunk(_ file: FileHandle, channels: Int, from: Int64, to: Int64,
                                     _ body: (Int64, inout [Float]) throws -> Void) throws {
        let frameBytes = channels * 4
        try file.seek(toOffset: UInt64(44 + from * Int64(frameBytes)))
        var frame = from
        while frame < to {
            let count = Int(min(Int64(chunkFrames), to - frame))
            try autoreleasepool {
                guard let data = try file.read(upToCount: count * frameBytes),
                      data.count == count * frameBytes else { throw CocoaError(.fileReadCorruptFile) }
                var samples = [Float](repeating: 0, count: count * channels)
                _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0) }
                for i in samples.indices where !samples[i].isFinite { samples[i] = 0 }
                try body(frame, &samples)
            }
            frame += Int64(count)
        }
    }

    private static func header(sampleRate: Int, channels: Int, dataBytes: UInt32) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 &+ dataBytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16)
        u16(1)                                          // integer PCM
        u16(UInt16(channels))
        u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * channels * 3))          // byte rate
        u16(UInt16(channels * 3))                       // block align
        u16(24)                                         // bits per sample
        d.append(contentsOf: Array("data".utf8)); u32(dataBytes)
        return d
    }
}

/// Peak of the signal including the points between samples (windowed-sinc, 4x).
struct TruePeak {
    static let taps = 24
    private static let phases: [[Float]] = (1...3).map { p in
        let center = Double(taps / 2 - 1) + Double(p) / 4
        let h = (0..<taps).map { k -> Double in
            let t = Double(k) - center
            return sin(Double.pi * t) / (Double.pi * t) * (0.5 + 0.5 * cos(Double.pi * t / Double(taps / 2)))
        }
        let sum = h.reduce(0, +)
        return h.map { Float($0 / sum) }
    }

    private let channels: Int
    private var history: [[Float]]
    private(set) var peak: Double = 0

    init(channels: Int) {
        self.channels = channels
        history = Array(repeating: [Float](repeating: 0, count: TruePeak.taps - 1), count: channels)
    }

    mutating func add(_ samples: [Float]) {
        let frames = samples.count / channels
        var top: Float = 0
        for c in 0..<channels {
            var line = history[c]
            line.reserveCapacity(line.count + frames)
            for i in 0..<frames { line.append(samples[i * channels + c]) }
            line.withUnsafeBufferPointer { x in
                for i in 0..<frames {
                    top = max(top, abs(x[i + TruePeak.taps - 1]))
                    for h in TruePeak.phases {
                        var v: Float = 0
                        for k in 0..<TruePeak.taps { v += h[k] * x[i + k] }
                        top = max(top, abs(v))
                    }
                }
            }
            history[c] = Array(line.suffix(TruePeak.taps - 1))
        }
        peak = max(peak, Double(top))
    }
}
