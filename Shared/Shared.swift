import Foundation

/// Constants and helpers shared by the app and the broadcast extension.
/// Foundation only, so it compiles in both targets.
enum Shared {
    static let appGroup = "group.si.mikegyverstudio.audiostreamlab"
    static let extensionBundleID = "si.mikegyverstudio.audiostreamlab.broadcast"

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    /// Folder both processes use for finished and in-progress capture files.
    static var capturesURL: URL? {
        guard let base = containerURL else { return nil }
        let dir = base.appendingPathComponent("Captures", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Name typed in the app for the next capture. The extension reads it once, then removes it.
    static var songNameURL: URL? {
        containerURL?.appendingPathComponent("songname.txt")
    }

    /// A typed title made safe to use as a file name here and on Windows.
    static func fileName(from title: String) -> String {
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var name = title.components(separatedBy: banned).joined(separator: " ")
        while name.utf8.count > 150 { name.removeLast() }
        return name.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    }

    static var statusURL: URL? {
        containerURL?.appendingPathComponent("status.json")
    }
}

/// Live status written by the extension (about twice a second) and read by the app.
struct CaptureStatus: Codable, Equatable {
    var state: String = "idle"          // idle | recording | finished | error
    var updated: Double = 0             // seconds since 1970
    var started: Double = 0
    var audioAppBuffers: Int = 0        // audio from other apps (what we want)
    var audioMicBuffers: Int = 0
    var videoBuffers: Int = 0
    var frames: Int64 = 0               // audio frames written
    var sampleRate: Double = 0
    var channels: Int = 0
    var format: String = ""             // description of the incoming PCM
    var peak: Float = 0                 // linear peak since the previous status write
    var file: String = ""
    var message: String = ""
    var lastError: String = ""          // last skipped-buffer reason; survives "Broadcast finished"

    static func read() -> CaptureStatus? {
        guard let url = Shared.statusURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CaptureStatus.self, from: data)
    }

    func write() {
        guard let url = Shared.statusURL, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
