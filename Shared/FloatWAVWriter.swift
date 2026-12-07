import Foundation

/// Streams interleaved Float32 samples to a 32-bit float WAV file, the same raw format the
/// Windows app records. The header is rewritten every couple of seconds, so a file is still valid
/// if the extension is killed (iOS can do that to broadcast extensions that use too much memory).
final class FloatWAVWriter {
    let url: URL
    let sampleRate: Int
    let channels: Int
    private(set) var frames: Int64 = 0
    private let handle: FileHandle
    private var pending = Data()
    private var framesAtLastHeader: Int64 = 0

    init(url: URL, sampleRate: Int, channels: Int) throws {
        self.url = url
        self.sampleRate = sampleRate
        self.channels = channels
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: FloatWAVWriter.header(sampleRate: sampleRate, channels: channels, dataBytes: 0))
    }

    func append(_ samples: [Float]) throws {
        guard !samples.isEmpty else { return }
        samples.withUnsafeBytes { pending.append(contentsOf: $0) }
        frames += Int64(samples.count / channels)
        if pending.count >= 64 * 1024 { try flush() }
        if frames - framesAtLastHeader >= Int64(sampleRate) * 2 { try patchHeader() }
    }

    func finish() throws {
        try patchHeader()
        try handle.close()
    }

    private func flush() throws {
        guard !pending.isEmpty else { return }
        try handle.write(contentsOf: pending)
        pending.removeAll(keepingCapacity: true)
    }

    private func patchHeader() throws {
        try flush()
        let end = try handle.offset()
        try handle.seek(toOffset: 0)
        let bytes = UInt32(truncatingIfNeeded: frames * Int64(channels) * 4)
        try handle.write(contentsOf: FloatWAVWriter.header(sampleRate: sampleRate, channels: channels, dataBytes: bytes))
        try handle.seek(toOffset: end)
        framesAtLastHeader = frames
    }

    static func header(sampleRate: Int, channels: Int, dataBytes: UInt32) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 &+ dataBytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16)
        u16(3)                                          // IEEE float
        u16(UInt16(channels))
        u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * channels * 4))          // byte rate
        u16(UInt16(channels * 4))                       // block align
        u16(32)                                         // bits per sample
        d.append(contentsOf: Array("data".utf8)); u32(dataBytes)
        return d
    }

    /// Sample rate, channels and frame count of a float WAV written by this class. The frame count
    /// comes from the file size, so it is right even if the header was not finalized.
    static func info(url: URL) -> (sampleRate: Int, channels: Int, frames: Int64)? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 44), head.count == 44 else { return nil }
        let bytes = [UInt8](head)
        let channels = Int(bytes[22]) | Int(bytes[23]) << 8
        let rate = Int(bytes[24]) | Int(bytes[25]) << 8 | Int(bytes[26]) << 16 | Int(bytes[27]) << 24
        guard channels > 0, rate > 0 else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let total = (attrs?[.size] as? NSNumber)?.int64Value, total >= 44 else { return nil }
        return (rate, channels, (total - 44) / Int64(channels * 4))
    }
}
