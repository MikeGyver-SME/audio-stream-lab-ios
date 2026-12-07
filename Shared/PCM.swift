import Foundation

/// Description of an incoming linear-PCM buffer.
struct PCMFormat: Equatable {
    var sampleRate: Double
    var channels: Int
    var bitsPerChannel: Int
    var isFloat: Bool
    var isBigEndian: Bool
    var isNonInterleaved: Bool

    var summary: String {
        let kind = isFloat ? "float" : "int"
        let endian = isBigEndian ? "big-endian" : "little-endian"
        let layout = isNonInterleaved ? "planar" : "interleaved"
        return "\(Int(sampleRate)) Hz, \(channels) ch, \(bitsPerChannel)-bit \(kind), \(endian), \(layout)"
    }
}

enum PCM {
    /// Convert raw PCM buffers (one interleaved buffer, or one buffer per channel when planar)
    /// to interleaved Float32 in the range -1...1. Handles 16/24/32-bit integer and 32/64-bit
    /// float samples in either byte order. Returns nil for layouts it cannot read.
    static func interleavedFloat(buffers: [UnsafeRawBufferPointer], format f: PCMFormat) -> [Float]? {
        let ch = f.channels
        let bytesPerSample = f.bitsPerChannel / 8
        guard ch > 0, bytesPerSample > 0, !buffers.isEmpty else { return nil }
        let planar = f.isNonInterleaved
        if planar && buffers.count < ch { return nil }
        let frames = planar ? buffers[0].count / bytesPerSample : buffers[0].count / (bytesPerSample * ch)
        if frames <= 0 { return [] }
        var out = [Float](repeating: 0, count: frames * ch)
        for c in 0..<ch {
            let src = planar ? buffers[c] : buffers[0]
            let stride = planar ? 1 : ch
            let offset = planar ? 0 : c
            for i in 0..<frames {
                guard let v = sample(src, index: i * stride + offset, format: f) else { return nil }
                out[i * ch + c] = v
            }
        }
        return out
    }

    private static func sample(_ p: UnsafeRawBufferPointer, index: Int, format f: PCMFormat) -> Float? {
        let bytes = f.bitsPerChannel / 8
        let at = index * bytes
        guard at + bytes <= p.count else { return nil }
        var v: Float
        switch (f.isFloat, f.bitsPerChannel) {
        case (true, 32):
            let raw = p.loadUnaligned(fromByteOffset: at, as: UInt32.self)
            v = Float(bitPattern: f.isBigEndian ? UInt32(bigEndian: raw) : UInt32(littleEndian: raw))
        case (true, 64):
            let raw = p.loadUnaligned(fromByteOffset: at, as: UInt64.self)
            v = Float(Double(bitPattern: f.isBigEndian ? UInt64(bigEndian: raw) : UInt64(littleEndian: raw)))
        case (false, 16):
            let raw = p.loadUnaligned(fromByteOffset: at, as: UInt16.self)
            v = Float(Int16(bitPattern: f.isBigEndian ? UInt16(bigEndian: raw) : UInt16(littleEndian: raw))) / 32768.0
        case (false, 24):
            let b0 = Int32(p[at]), b1 = Int32(p[at + 1]), b2 = Int32(p[at + 2])
            var n = f.isBigEndian ? (b0 << 16) | (b1 << 8) | b2 : (b2 << 16) | (b1 << 8) | b0
            if n & 0x0080_0000 != 0 { n -= 0x0100_0000 }
            v = Float(n) / 8_388_608.0
        case (false, 32):
            let raw = p.loadUnaligned(fromByteOffset: at, as: UInt32.self)
            v = Float(Int32(bitPattern: f.isBigEndian ? UInt32(bigEndian: raw) : UInt32(littleEndian: raw))) / 2_147_483_648.0
        default:
            return nil
        }
        if !v.isFinite { v = 0 }
        return v
    }
}
