import Foundation
import UIKit

struct CaptureFile: Identifiable, Equatable {
    var id: URL { url }
    let url: URL
    let bytes: Int64
    let date: Date
    let seconds: Double
    let sampleRate: Int
    let channels: Int
    var name: String { url.lastPathComponent }
}

/// Polls the status file and the capture folder that the broadcast extension writes to.
final class CaptureModel: ObservableObject {
    @Published var status = CaptureStatus()
    @Published var captures: [CaptureFile] = []
    @Published var containerOK = true
    private var timer: Timer?

    var isLive: Bool {
        status.state == "recording" && Date().timeIntervalSince1970 - status.updated < 4
    }

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func refresh() {
        containerOK = Shared.containerURL != nil
        let s = CaptureStatus.read() ?? CaptureStatus()
        if s != status { status = s }
        let list = listCaptures()
        if list != captures { captures = list }
    }

    private func listCaptures() -> [CaptureFile] {
        guard let dir = Shared.capturesURL,
              let urls = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return [] }
        return urls.filter { $0.pathExtension.lowercased() == "wav" }.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard let info = FloatWAVWriter.info(url: url) else { return nil }
            return CaptureFile(url: url,
                               bytes: Int64(values?.fileSize ?? 0),
                               date: values?.contentModificationDate ?? .distantPast,
                               seconds: Double(info.frames) / Double(info.sampleRate),
                               sampleRate: info.sampleRate,
                               channels: info.channels)
        }.sorted { $0.date > $1.date }
    }

    func delete(_ file: CaptureFile) {
        try? FileManager.default.removeItem(at: file.url)
        refresh()
    }

    /// Plain-text snapshot to paste back when reporting how a test went.
    func diagnostics() -> String {
        let s = status
        var lines = [
            "Audio Stream Lab \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))",
            "iOS \(UIDevice.current.systemVersion), \(UIDevice.current.model)",
            "App Group container available: \(containerOK)",
            "State: \(s.state)  live: \(isLive)",
            "Buffers  app audio: \(s.audioAppBuffers)  mic: \(s.audioMicBuffers)  video: \(s.videoBuffers)",
            "Frames written: \(s.frames)",
            "Format: \(s.format.isEmpty ? "none yet" : s.format)",
            "Message: \(s.message)",
            "Last error: \(s.lastError.isEmpty ? "none" : s.lastError)"
        ]
        for c in captures.prefix(5) {
            lines.append("File: \(c.name)  \(String(format: "%.1f", c.seconds)) s  \(c.sampleRate) Hz  \(c.channels) ch  \(c.bytes) bytes")
        }
        return lines.joined(separator: "\n")
    }
}
