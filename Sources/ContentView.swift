import SwiftUI
import ReplayKit

/// The system's broadcast button, pre-set to our extension so the picker lists it first.
struct BroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 56, height: 56))
        picker.preferredExtension = Shared.extensionBundleID
        picker.showsMicrophoneButton = false
        return picker
    }
    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var model = CaptureModel()
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Song name (optional)", text: $model.songName)
                        .submitLabel(.done)
                        .autocorrectionDisabled()
                } header: {
                    Text("Next recording")
                } footer: {
                    Text("Type it before you start. The field clears once the recording takes the name.")
                }

                Section("Capture") {
                    HStack(spacing: 14) {
                        BroadcastPicker().frame(width: 56, height: 56)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Start broadcast").font(.headline)
                            Text("Tap the icon, choose Audio Stream Lab Capture, then Start Broadcast. Switch to your player and press play. Stop from the red status pill or Control Center.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Live status") {
                    HStack {
                        Circle().fill(model.isLive ? Color.red : Color.gray).frame(width: 12, height: 12)
                        Text(model.isLive ? "Broadcast running" : "Not broadcasting").font(.headline)
                    }
                    if !model.containerOK {
                        Text("App Group container is not available. The App Group entitlement did not make it into this build.")
                            .font(.footnote).foregroundStyle(.red)
                    }
                    LabeledContent("App audio buffers", value: "\(model.status.audioAppBuffers)")
                    LabeledContent("Mic / video buffers", value: "\(model.status.audioMicBuffers) / \(model.status.videoBuffers)")
                    LabeledContent("Audio recorded", value: durationText(model.status))
                    LabeledContent("Level", value: levelText(model.status.peak))
                    if !model.status.format.isEmpty {
                        Text(model.status.format).font(.footnote.monospaced()).foregroundStyle(.secondary)
                    }
                    if !model.status.message.isEmpty {
                        Text(model.status.message).font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Section {
                    if model.captures.isEmpty {
                        Text("Nothing yet.").foregroundStyle(.secondary)
                    }
                    ForEach(model.captures) { file in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text((file.clean ?? file.url).lastPathComponent)
                                    .font(.subheadline).lineLimit(1).truncationMode(.middle)
                                Text(detailText(file)).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Menu {
                                if let mp3 = file.mp3 {
                                    ShareLink(item: mp3) { Label("Share MP3", systemImage: "music.note") }
                                }
                                if let clean = file.clean {
                                    ShareLink(item: clean) { Label("Share WAV (24-bit)", systemImage: "waveform") }
                                }
                                ShareLink(item: file.url) { Label("Share raw capture", systemImage: "doc") }
                            } label: {
                                Image(systemName: "square.and.arrow.up").padding(8)
                            }
                            .buttonStyle(.borderless)
                        }
                        .swipeActions {
                            Button(role: .destructive) { model.delete(file) } label: { Label("Delete", systemImage: "trash") }
                        }
                    }
                } header: {
                    Text("Captures")
                } footer: {
                    Text("Each capture is trimmed and saved as 24-bit WAV and 320 kbps MP3. Swipe to delete all copies.")
                }

                Section {
                    Button(copied ? "Copied" : "Copy diagnostics") {
                        UIPasteboard.general.string = model.diagnostics()
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    }
                } footer: {
                    Text("Paste the diagnostics into the chat after a test: it shows whether app audio arrived and in what format.")
                }
            }
            .navigationTitle("Audio Stream Lab")
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private func detailText(_ file: CaptureFile) -> String {
        if model.cleaning == file.name { return file.clean == nil ? "Cleaning up…" : "Making MP3…" }
        if let error = model.cleanupErrors[file.name] {
            return file.clean == nil ? "Raw only: \(error)" : "WAV only: \(error)"
        }
        if file.clean != nil {
            return "\(timeText(file.cleanSeconds)) · \(file.mp3 == nil ? "WAV" : "WAV + MP3") · trimmed"
        }
        return "\(timeText(file.seconds)) · raw"
    }

    private func timeText(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func durationText(_ s: CaptureStatus) -> String {
        guard s.sampleRate > 0 else { return "0:00" }
        return timeText(Double(s.frames) / s.sampleRate)
    }

    private func levelText(_ peak: Float) -> String {
        guard peak > 0 else { return "silent" }
        return String(format: "%.1f dBFS", 20 * log10(Double(peak)))
    }
}
