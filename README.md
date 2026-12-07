# Audio Stream Lab (iOS) 0.4.0

Saves the audio another app is playing (for example Suno in Safari) as a WAV file. When you return to the app, each capture is trimmed of leading and trailing silence, faded, lowered if needed to keep the true peak under -1 dBTP, and saved as 24-bit WAV and 320 kbps MP3 (using [LAME](https://lame.sourceforge.io/), LGPL, in `Vendor/lame`). The raw capture is kept. Type a song name before recording to name the files; otherwise they are named by date and time.

## How it works
iOS has no "record what is playing" call. The one supported route is a ReplayKit **Broadcast Upload Extension** (the same mechanism as system screen recording). While a broadcast runs, the extension receives the audio of other apps as `.audioApp` buffers. This app's extension (`BroadcastExtension/SampleHandler.swift`) converts each buffer to 32-bit float and streams it straight to a WAV file (`capture-<timestamp>.raw.wav`, the same raw format the Windows app writes) in an App Group folder shared with the main app. The extension has a small memory limit, so it never accumulates audio in memory. The video frames and microphone are ignored.

The main app shows live status (are buffers arriving, in what format, at what level), lists the captures, and shares them (AirDrop, Files, ...). **Copy diagnostics** copies a short text report to paste back after a test.

## Layout
- `project.yml` — XcodeGen spec: app target, `BroadcastExtension` app-extension target (embedded in the app), App Group `group.si.mikegyverstudio.audiostreamlab` on both, one shared `MARKETING_VERSION`.
- `Sources/` — SwiftUI app (`ContentView`, `CaptureModel`), asset catalog with the icon.
- `BroadcastExtension/SampleHandler.swift` — the ReplayKit handler.
- `Shared/` — code compiled into both targets: `Shared.swift` (group constants, status file), `PCM.swift` (any PCM layout to Float32), `FloatWAVWriter.swift` (streaming WAV with a self-healing header).
- `.github/workflows/testflight.yml` — your workflow, same four secrets, same flow. The Christmas Moon `PlistBuddy` checks were replaced by checks that the extension is embedded, is the broadcast type, matches the app's version and build, and that both the app and the extension carry the App Group entitlement.

## One-time setup
1. Copy the project into a new GitHub repo (the `.gitignore` already skips `*.xcodeproj/`, like Christmas Moon), add the four existing secrets to it.
2. In App Store Connect create the app record with bundle ID `si.mikegyverstudio.audiostreamlab`. The extension's ID `si.mikegyverstudio.audiostreamlab.broadcast` and the App Group should be registered by automatic signing on the first run; the API key needs a role that can create identifiers (Admin is the safe choice). If the first run fails on the App Group or the extension's App ID, register them by hand at developer.apple.com > Identifiers (App Group `group.si.mikegyverstudio.audiostreamlab`, then tick App Groups on both App IDs) and re-run.
3. Run the workflow, wait for TestFlight processing, install on the iPhone.

## Test script (about two minutes)
1. Open the app. Check that "App Group container is not available" is **not** shown.
2. Tap the broadcast icon, choose **Audio Stream Lab Capture**, tap **Start Broadcast** and wait for the 3-2-1.
3. Switch to Safari, play a Suno track for 20+ seconds.
4. Come back to the app (or pull down Control Center): "App audio buffers" should be counting and "Audio recorded" should be growing. Stop the broadcast from the red status pill or Control Center.
5. Tap **Copy diagnostics** and paste it into the chat. Share the `.raw.wav` to your PC, or just listen to it in Files.

What the diagnostics tell us: whether app audio arrived at all, the real sample format (iOS has been known to send 16-bit big-endian), and whether the file plays cleanly. If the buffer count stays 0, the player's audio is being withheld and this approach will not work for that source.

## Known limits
- iOS shows the red recording indicator for the whole broadcast; you start and stop it from the system UI.
- Apps can mark their audio as protected, in which case it is not delivered.
- Silence is delivered as zeros, so the app trims it from both ends afterwards.
- If the audio format changes mid-broadcast (for example a route change), a new `-2.raw.wav` file is started.
- No Apple SDK was available where this was written: the Swift was read carefully but **never compiled**. Expect to fix a build error or two from the first CI run; send the log and it will be quick.
