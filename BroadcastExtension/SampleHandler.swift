import ReplayKit
import CoreMedia
import AudioToolbox

extension PCMFormat {
    /// Returns nil unless the buffer is linear PCM.
    init?(asbd a: AudioStreamBasicDescription) {
        guard a.mFormatID == kAudioFormatLinearPCM else { return nil }
        self.init(sampleRate: a.mSampleRate,
                  channels: Int(a.mChannelsPerFrame),
                  bitsPerChannel: Int(a.mBitsPerChannel),
                  isFloat: a.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  isBigEndian: a.mFormatFlags & kAudioFormatFlagIsBigEndian != 0,
                  isNonInterleaved: a.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0)
    }
}

/// Receives system screen-broadcast buffers. We ignore video and microphone audio and write the
/// audio of other apps (`.audioApp`) to a 32-bit float WAV in the shared App Group folder.
/// The extension has a small memory budget, so nothing is accumulated: every buffer is converted
/// and streamed straight to disk.
class SampleHandler: RPBroadcastSampleHandler {
    private var writer: FloatWAVWriter?
    private var currentFormat: PCMFormat?
    private var status = CaptureStatus()
    private var lastStatusWrite = Date.distantPast
    private var peakSinceWrite: Float = 0
    private var segment = 0
    private var readError = ""
    private var songName = ""
    private let stamp: String = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        songName = ""
        if let url = Shared.songNameURL, let typed = try? String(contentsOf: url, encoding: .utf8) {
            songName = Shared.fileName(from: typed)
            try? FileManager.default.removeItem(at: url)
        }
        status = CaptureStatus()
        status.state = "recording"
        status.started = Date().timeIntervalSince1970
        status.message = "Broadcast started. Waiting for audio from other apps."
        writeStatus(force: true)
    }

    override func broadcastPaused() {}
    override func broadcastResumed() {}

    override func broadcastFinished() {
        closeWriter()
        status.state = "finished"
        status.message = "Broadcast finished."
        writeStatus(force: true)
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        switch sampleBufferType {
        case .audioApp:
            handleAppAudio(sampleBuffer)
        case .audioMic:
            status.audioMicBuffers += 1
        case .video:
            status.videoBuffers += 1
        @unknown default:
            break
        }
        writeStatus(force: false)
    }

    // MARK: - Audio

    private func handleAppAudio(_ sb: CMSampleBuffer) {
        status.audioAppBuffers += 1
        guard CMSampleBufferDataIsReady(sb),
              let desc = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else {
            status.lastError = "Audio buffer not ready or has no format description."
            return
        }
        guard let format = PCMFormat(asbd: asbd) else {
            status.lastError = "Not linear PCM (format ID \(asbd.mFormatID), flags \(asbd.mFormatFlags))."
            return
        }
        // Report the format even if reading the samples fails.
        status.format = format.summary
        guard let samples = interleavedSamples(from: sb, format: format)
                ?? blockBufferSamples(from: sb, format: format), !samples.isEmpty else {
            status.lastError = "Could not read samples: \(readError), flags \(asbd.mFormatFlags), "
                + "\(CMSampleBufferGetNumSamples(sb)) frames."
            return
        }
        do {
            if writer == nil || currentFormat != format { try startFile(format) }
            try writer?.append(samples)
        } catch {
            status.state = "error"
            status.message = "Write failed: \(error.localizedDescription)"
            writeStatus(force: true)
            finishBroadcastWithError(NSError(domain: "AudioStreamLab", code: 1,
                                             userInfo: [NSLocalizedDescriptionKey: status.message]))
            return
        }
        status.frames += Int64(samples.count / format.channels)
        var peak: Float = 0
        for s in samples { let a = abs(s); if a > peak { peak = a } }
        peakSinceWrite = max(peakSinceWrite, peak)
    }

    private func interleavedSamples(from sb: CMSampleBuffer, format: PCMFormat) -> [Float]? {
        let maxBuffers = 8
        let list = AudioBufferList.allocate(maximumBuffers: maxBuffers)
        defer { free(list.unsafeMutablePointer) }
        var needed = 0
        var block: CMBlockBuffer?
        let result = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sb,
            bufferListSizeNeededOut: &needed,
            bufferListOut: list.unsafeMutablePointer,
            bufferListSize: AudioBufferList.sizeInBytes(maximumBuffers: maxBuffers),
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &block)
        guard result == noErr else {
            readError = "buffer list OSStatus \(result), needed \(needed) bytes"
            return nil
        }
        var buffers: [UnsafeRawBufferPointer] = []
        for b in list {
            guard let data = b.mData else {
                readError = "buffer list had no data"
                return nil
            }
            buffers.append(UnsafeRawBufferPointer(start: data, count: Int(b.mDataByteSize)))
        }
        // `block` keeps the sample memory alive until we have converted it.
        return withExtendedLifetime(block) { PCM.interleavedFloat(buffers: buffers, format: format) }
    }

    /// Fallback: copy the raw bytes straight out of the sample's block buffer.
    private func blockBufferSamples(from sb: CMSampleBuffer, format: PCMFormat) -> [Float]? {
        guard let block = CMSampleBufferGetDataBuffer(sb) else {
            readError += "; no block buffer"
            return nil
        }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0, format.channels > 0 else {
            readError += "; empty block buffer"
            return nil
        }
        var bytes = [UInt8](repeating: 0, count: length)
        let result = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes)
        guard result == kCMBlockBufferNoErr else {
            readError += "; block copy OSStatus \(result)"
            return nil
        }
        return bytes.withUnsafeBytes { raw -> [Float]? in
            // Planar audio stores one equal-sized run per channel.
            let parts = format.isNonInterleaved ? format.channels : 1
            let size = raw.count / parts
            let buffers = (0..<parts).map { UnsafeRawBufferPointer(rebasing: raw[$0 * size ..< ($0 + 1) * size]) }
            return PCM.interleavedFloat(buffers: buffers, format: format)
        }
    }

    // MARK: - Files

    private func startFile(_ format: PCMFormat) throws {
        closeWriter()
        guard let dir = Shared.capturesURL else {
            throw NSError(domain: "AudioStreamLab", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "App Group container is not available. Check the App Group entitlement."])
        }
        segment += 1
        let name = unusedName(in: dir)
        writer = try FloatWAVWriter(url: dir.appendingPathComponent(name),
                                    sampleRate: Int(format.sampleRate), channels: format.channels)
        currentFormat = format
        status.sampleRate = format.sampleRate
        status.channels = format.channels
        status.format = format.summary
        status.file = name
        status.message = "Recording app audio."
    }

    /// The typed song name, or a time stamp. Adds a number rather than overwrite an earlier take.
    private func unusedName(in dir: URL) -> String {
        let base = songName.isEmpty ? "capture-\(stamp)" : songName
        var candidate = base
        var number = 1
        while [".raw.wav", ".wav", ".mp3"].contains(where: {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent(candidate + $0).path)
        }) {
            number += 1
            candidate = "\(base) \(number)"
        }
        return candidate + ".raw.wav"
    }

    private func closeWriter() {
        try? writer?.finish()
        writer = nil
        currentFormat = nil
    }

    // MARK: - Status

    private func writeStatus(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastStatusWrite) >= 0.5 else { return }
        status.updated = now.timeIntervalSince1970
        status.peak = peakSinceWrite
        peakSinceWrite = 0
        lastStatusWrite = now
        status.write()
    }
}
