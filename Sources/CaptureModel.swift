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
    /// The trimmed 24-bit copy, once it has been made.
    var clean: URL?
    var cleanSeconds: Double = 0
    var mp3: URL?
    var name: String { url.lastPathComponent }
}

/// Polls the status file and the capture folder that the broadcast extension writes to.
final class CaptureModel: ObservableObject {
    @Published var status = CaptureStatus()
    @Published var captures: [CaptureFile] = []
    @Published var containerOK = true
    @Published var cleaning: String?
    /// Raw file name to the reason it could not be cleaned.
    @Published var cleanupErrors: [String: String] = [:]
    private var lastCleanup = "none yet"
    /// Saved as it is typed, so it is ready whenever the broadcast starts.
    @Published var songName: String = CaptureModel.savedSongName() {
        didSet { saveSongName() }
    }

    private static func savedSongName() -> String {
        guard let url = Shared.songNameURL else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private func saveSongName() {
        guard let url = Shared.songNameURL else { return }
        if Shared.fileName(from: songName).isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            try? songName.write(to: url, atomically: true, encoding: .utf8)
        }
    }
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
        // The extension removes the saved name when it takes it; empty the field to match.
        if let url = Shared.songNameURL, !Shared.fileName(from: songName).isEmpty,
           !FileManager.default.fileExists(atPath: url.path) {
            songName = ""
        }
        let list = listCaptures()
        if list != captures { captures = list }
        cleanNext()
    }

    /// Cleans one finished capture at a time in the background.
    private func cleanNext() {
        guard cleaning == nil,
              let file = captures.first(where: { needsCleanup($0) }) else { return }
        cleaning = file.name
        DispatchQueue.global(qos: .userInitiated).async {
            // Gain is nil when the WAV was already made and only the MP3 is missing.
            let result = Result { () throws -> Double? in
                let gain: Double? = file.clean == nil ? try Cleanup.process(raw: file.url) : nil
                try Mp3.encode(wav: Cleanup.outputURL(for: file.url))
                return gain
            }
            DispatchQueue.main.async {
                self.cleaning = nil
                switch result {
                case .success(let gain):
                    let note = gain.map { "gain \(String(format: "%.2f", $0)) dB, " } ?? ""
                    self.lastCleanup = "\(file.name), \(note)MP3 made"
                    // The capture may have been deleted while we were working on it.
                    if !FileManager.default.fileExists(atPath: file.url.path) {
                        self.removeCopies(of: file.url)
                    }
                case .failure(let error):
                    self.cleanupErrors[file.name] = error.localizedDescription
                    self.lastCleanup = "\(file.name) failed: \(error.localizedDescription)"
                }
                self.refresh()
            }
        }
    }

    private func needsCleanup(_ file: CaptureFile) -> Bool {
        if (file.clean != nil && file.mp3 != nil) || cleanupErrors[file.name] != nil { return false }
        // Leave files alone while the extension may still be writing them.
        let now = Date()
        if now.timeIntervalSince(file.date) < 5 { return false }
        return !(status.state == "recording" && status.file == file.name
                 && now.timeIntervalSince1970 - status.updated < 30)
    }

    private func listCaptures() -> [CaptureFile] {
        guard let dir = Shared.capturesURL,
              let urls = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return [] }
        return urls.filter { $0.lastPathComponent.hasSuffix(".raw.wav") }.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard let info = FloatWAVWriter.info(url: url) else { return nil }
            var file = CaptureFile(url: url,
                               bytes: Int64(values?.fileSize ?? 0),
                               date: values?.contentModificationDate ?? .distantPast,
                               seconds: Double(info.frames) / Double(info.sampleRate),
                               sampleRate: info.sampleRate,
                               channels: info.channels)
            // A cleaned copy older than its raw file is out of date and gets rebuilt.
            let clean = Cleanup.outputURL(for: url)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: clean.path),
               let made = attrs[.modificationDate] as? Date, made >= file.date,
               let size = (attrs[.size] as? NSNumber)?.int64Value, size >= 44 {
                file.clean = clean
                file.cleanSeconds = Double((size - 44) / Int64(info.channels * 3)) / Double(info.sampleRate)
                let mp3 = Mp3.outputURL(for: clean)
                if let mp3Made = (try? FileManager.default.attributesOfItem(atPath: mp3.path))?[.modificationDate] as? Date,
                   mp3Made >= made {
                    file.mp3 = mp3
                }
            }
            return file
        }.sorted { $0.date > $1.date }
    }

    func delete(_ file: CaptureFile) {
        try? FileManager.default.removeItem(at: file.url)
        removeCopies(of: file.url)
        cleanupErrors[file.name] = nil
        refresh()
    }

    private func removeCopies(of raw: URL) {
        let wav = Cleanup.outputURL(for: raw)
        try? FileManager.default.removeItem(at: wav)
        try? FileManager.default.removeItem(at: Mp3.outputURL(for: wav))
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
        lines.append("Last cleanup: \(lastCleanup)")
        for c in captures.prefix(5) {
            lines.append("File: \(c.name)  \(String(format: "%.1f", c.seconds)) s  \(c.sampleRate) Hz  \(c.channels) ch  \(c.bytes) bytes")
        }
        return lines.joined(separator: "\n")
    }
}
