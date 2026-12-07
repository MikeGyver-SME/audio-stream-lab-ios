import Foundation

/// Encodes the cleaned 24-bit WAV as a 320 kbps MP3 using the bundled LAME library.
enum Mp3 {
    static let kbps: Int32 = 320
    private static let chunkFrames = 8_192

    struct Failed: LocalizedError {
        let step: String
        var errorDescription: String? { "MP3 encoding failed (\(step))." }
    }

    /// `capture-x.wav` becomes `capture-x.mp3`.
    static func outputURL(for wav: URL) -> URL {
        wav.deletingPathExtension().appendingPathExtension("mp3")
    }

    static func encode(wav: URL) throws {
        let input = try FileHandle(forReadingFrom: wav)
        defer { try? input.close() }
        // The header layout is the fixed 44 bytes that Cleanup writes.
        guard let head = try input.read(upToCount: 44), head.count == 44 else { throw Failed(step: "header") }
        let h = [UInt8](head)
        let channels = Int(h[22])
        let rate = Int32(h[24]) | Int32(h[25]) << 8 | Int32(h[26]) << 16 | Int32(h[27]) << 24
        guard (1...2).contains(channels), h[34] == 24, rate > 0 else { throw Failed(step: "format") }

        guard let lame = lame_init() else { throw Failed(step: "init") }
        defer { lame_close(lame) }
        lame_set_in_samplerate(lame, rate)
        lame_set_num_channels(lame, Int32(channels))
        lame_set_VBR(lame, vbr_off)
        lame_set_brate(lame, kbps)
        lame_set_quality(lame, 2)
        guard lame_init_params(lame) >= 0 else { throw Failed(step: "settings") }

        let output = outputURL(for: wav)
        let partial = output.appendingPathExtension("partial")
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let out = try FileHandle(forWritingTo: partial)
        defer {
            try? out.close()
            try? FileManager.default.removeItem(at: partial)          // no-op after a successful move
        }

        var mp3 = [UInt8](repeating: 0, count: chunkFrames * 5 / 4 + 7_200)
        let frameBytes = channels * 3
        var more = true
        while more {
            try autoreleasepool {
                let data = try input.read(upToCount: chunkFrames * frameBytes) ?? Data()
                let frames = data.count / frameBytes
                guard frames > 0 else { more = false; return }
                let bytes = [UInt8](data)
                var left = [Int32](repeating: 0, count: frames)
                var right = left
                // LAME's int input is full 32-bit scale, so put the 24 bits at the top.
                func sample(_ at: Int) -> Int32 {
                    let low = UInt32(bytes[at]) << 8
                    let mid = UInt32(bytes[at + 1]) << 16
                    let high = UInt32(bytes[at + 2]) << 24
                    return Int32(bitPattern: low | mid | high)
                }
                for i in 0..<frames {
                    left[i] = sample(i * frameBytes)
                    right[i] = channels == 2 ? sample(i * frameBytes + 3) : left[i]
                }
                let n = lame_encode_buffer_int(lame, left, right, Int32(frames), &mp3, Int32(mp3.count))
                guard n >= 0 else { throw Failed(step: "encode \(n)") }
                try out.write(contentsOf: Data(mp3[0..<Int(n)]))
            }
        }
        let n = lame_encode_flush(lame, &mp3, Int32(mp3.count))
        guard n >= 0 else { throw Failed(step: "flush \(n)") }
        try out.write(contentsOf: Data(mp3[0..<Int(n)]))

        // Fill in the info frame at the start, so players get the exact length.
        let tag = Int(lame_get_lametag_frame(lame, &mp3, mp3.count))
        if tag > 0 && tag <= mp3.count {
            try out.seek(toOffset: 0)
            try out.write(contentsOf: Data(mp3[0..<tag]))
        }
        try out.close()
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: partial, to: output)
    }
}
