# VoiceRecords — Plan & Spec

## 1. Goal

VoiceRecords records system output and the selected microphone from an explicit Start until Stop. Its launch agent stays available when the main window closes. Idle and paused states release both capture devices. Recording includes silence.

## 2. Technical approach (decided — do not swap without asking)

| Need | API |
|---|---|
| Capture all system output | **Core Audio process tap**: `CATapDescription(stereoGlobalTapButExcludeProcesses:)` + `AudioHardwareCreateProcessTap` + private aggregate device + `AudioDeviceCreateIOProcIDWithBlock` |
| Capture microphone | Core Audio HAL IOProc on the input device (`AudioDeviceCreateIOProcIDWithBlock`) — same pattern as the tap, easy device switching |
| Run in background, always | Helper app `VoiceRecordsRecorder.app` embedded in the main app, registered as a **launchd agent** with `SMAppService.agent(plistName:)`, `KeepAlive` + `RunAtLoad` |
| UI ↔ recorder | XPC Mach service exposed by the agent (`NSXPCConnection(machServiceName:)`) |
| Encoding | `AVAudioFile` writing AAC `.m4a` |
| Permissions | `NSMicrophoneUsageDescription` + `NSAudioCaptureUsageDescription` in the helper's Info.plist; entitlement `com.apple.security.device.audio-input` |

Why not ScreenCaptureKit: needs the broader Screen Recording permission and a display/content
filter; process taps are the purpose-built API for system audio (macOS 14.2+).

References to study first:
- Apple sample: "Capturing system audio with Core Audio taps"
  (developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)
- github.com/insidegui/AudioCap (reference implementation of process taps; do **not** copy its
  TCC SPI part — rule 3)

## 3. Architecture

```
VoiceRecords.app                         (main UI app: Library + Settings, LSUIElement = NO)
└── Contents/
    ├── MacOS/VoiceRecords
    ├── Library/LaunchAgents/de.hamou.VoiceRecords.Recorder.plist
    └── Library/LoginItems/VoiceRecordsRecorder.app   (headless recorder, LSUIElement = YES)
                                                       owns the menu-bar status item
Packages/RecorderCore                    (Swift package, statically linked into both apps)
```

- **Bundle IDs**: `de.hamou.VoiceRecords`, `de.hamou.VoiceRecords.Recorder`
- **Mach service**: `de.hamou.VoiceRecords.Recorder.xpc`
- The **Recorder** does all capture/encoding and shows the menu-bar icon (so the recording state
  is always visible even when the main app is not running).
- The main app controls sessions, browses and exports recordings, and manages the agent and settings.

### 3.1 LaunchAgent plist (`Resources/LaunchAgents/de.hamou.VoiceRecords.Recorder.plist`)

```xml
Label                     de.hamou.VoiceRecords.Recorder
BundleProgram             Contents/Library/LoginItems/VoiceRecordsRecorder.app/Contents/MacOS/VoiceRecordsRecorder
AssociatedBundleIdentifiers  [de.hamou.VoiceRecords]
RunAtLoad                 true
KeepAlive                 true
ProcessType               Interactive
LimitLoadToSessionType    Aqua
MachServices              { de.hamou.VoiceRecords.Recorder.xpc = true }
```

### 3.2 Repository layout

```
VoiceRecords/
  AGENTS.md  PLAN.md  README.md  project.yml  .gitignore
  scripts/install-dev.sh  scripts/release.sh
  Apps/
    VoiceRecords/            # main app (SwiftUI)
      App/  Library/  Player/  Settings/  Onboarding/  Info.plist  VoiceRecords.entitlements
    VoiceRecordsRecorder/    # agent app (AppKit + SwiftUI popover)
      main.swift  RecorderAppDelegate.swift  StatusItemController.swift
      XPCListener.swift  Info.plist  VoiceRecordsRecorder.entitlements
  Resources/LaunchAgents/de.hamou.VoiceRecords.Recorder.plist
  Packages/RecorderCore/
    Package.swift
    Sources/RecorderCore/
      Audio/   SystemAudioTap.swift  MicCapture.swift  RingBuffer.swift
               AudioDeviceMonitor.swift  AudioProcessMonitor.swift  CoreAudioHelpers.swift
      Recording/ RecordingEngine.swift  SessionRecorder.swift  SessionCompression.swift
                 SegmentWriter.swift  LevelMeter.swift
      Storage/ RecordingStore.swift  SessionMeta.swift  RetentionManager.swift
      System/  PowerMonitor.swift  Settings.swift  PermissionStatus.swift
      XPC/     RecorderXPCProtocol.swift  RecorderStatus.swift
    Tests/RecorderCoreTests/ ...
```

### 3.3 `project.yml` (XcodeGen) essentials

- `options.deploymentTarget.macOS: "15.0"`, `settings.base.SWIFT_VERSION: 6.0`,
  `DEVELOPMENT_TEAM: 9YQSNGHYX6`, `ENABLE_HARDENED_RUNTIME: YES`, `CODE_SIGN_STYLE: Automatic`.
- `packages: RecorderCore: { path: Packages/RecorderCore }`
- Target `VoiceRecordsRecorder` (application) → depends on package `RecorderCore`.
- Target `VoiceRecords` (application) → depends on `RecorderCore` and on target
  `VoiceRecordsRecorder` with `embed: true, codeSign: true,
  copy: { destination: wrapper, subpath: Contents/Library/LoginItems }`.
- The launch-agent plist is copied with a copy-files phase:
  `buildPhase: { copyFiles: { destination: wrapper, subpath: Contents/Library/LaunchAgents } }`.
- Scheme `VoiceRecords` builds both.

### 3.4 Info.plist / entitlements

Recorder Info.plist:
- `LSUIElement = YES`
- `NSMicrophoneUsageDescription` = "VoiceRecords records your microphone so you can listen to it later. Recordings stay on this Mac."
- `NSAudioCaptureUsageDescription` = "VoiceRecords records the sound your Mac plays so you can listen to it later. Recordings stay on this Mac."

Both entitlements files: `com.apple.security.device.audio-input = true`. No sandbox keys.

**Proven in Phase 0:** TCC attributes the agent's requests to the *parent* app
(`AUTHREQ_SUBJECT = de.hamou.VoiceRecords`, via `AssociatedBundleIdentifiers` / SMAppService), and
checks the **parent's** Info.plist and entitlements. So the **main app's** Info.plist must also
contain `NSMicrophoneUsageDescription` + `NSAudioCaptureUsageDescription`, and the main app must
also carry `com.apple.security.device.audio-input`. The permission shows up in System Settings
under "VoiceRecords". Keep the keys in the recorder's Info.plist as well.

## 4. Recording engine (RecorderCore)

### 4.1 `SystemAudioTap`

1. Get own process object: `kAudioHardwarePropertyTranslatePIDToProcessObject` with `getpid()`.
2. Build exclusion list = own process + every running process whose
   `kAudioProcessPropertyBundleID` is `de.hamou.VoiceRecords` (the main app plays recordings back —
   **must not be re-recorded**) + user-excluded bundle IDs from Settings.
3. `let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)`;
   `desc.uuid = UUID()`, `desc.isPrivate = true`, `desc.muteBehavior = .unmuted`,
   `desc.name = "VoiceRecords System Tap"`.
4. `AudioHardwareCreateProcessTap(desc, &tapID)`; read format with `kAudioTapPropertyFormat`.
5. Create private aggregate device (`AudioHardwareCreateAggregateDevice`) with:
   `kAudioAggregateDeviceNameKey`, a fresh `kAudioAggregateDeviceUIDKey`,
   `kAudioAggregateDeviceMainSubDeviceKey` = current default output device UID,
   `kAudioAggregateDeviceIsPrivateKey: true`, `kAudioAggregateDeviceIsStackedKey: false`,
   `kAudioAggregateDeviceTapAutoStartKey: true`,
   `kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]]`,
   `kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]`.
6. `AudioDeviceCreateIOProcIDWithBlock` on the aggregate device; in the block copy
   `inInputData` frames + `inInputTime.mHostTime` into the ring buffer. `AudioDeviceStart`.
7. **Rebuild** (stop → destroy IOProc → destroy aggregate → destroy tap → recreate) when:
   default output device changes, the main sub-device dies (`kAudioDevicePropertyDeviceIsAlive`),
   the exclusion list changes (or update via `kAudioTapPropertyDescription`), and after wake.
   A rebuild must not close the current session — the writer just gets a short gap (< 1 s).
8. **Sample rate (proven in Phase 0):** the tap delivers audio at the *aggregate's clock* (its main
   sub-device), not at the rate the stream's virtual format reports. Seen: virtual format 48 kHz
   while ~44.1k frames/s arrived; AirPods in HFP clock the tap at 24 kHz. Rule: read the
   aggregate's `kAudioDevicePropertyActualSampleRate` (fall back to nominal) after creation, feed the
   converter that rate, rebuild on `kAudioDevicePropertyNominalSampleRate` changes, and keep the
   spike's 10 s `rate-check` (measured frames/s vs expected, 2 % tolerance) as a runtime guard that
   logs and rebuilds on mismatch. Locate the tap's buffer in `inInputData` by channel layout, not by
   assuming buffer index == stream index (port the spike's `Capture.swift` logic).
9. **Experiment in Phase 2 (keep whichever works):** use a *fixed* clock device for the aggregate —
   the built-in "Mac mini Speakers" output (always present, 48 kHz) — instead of the default output.
   The global tap captures process output independent of the device, so this may (a) keep the
   system track at 48 kHz even when AirPods drop to HFP and (b) avoid rebuilding (and the ~1 s gap)
   on every output switch. Verify with the audio-switch tool across all outputs; if capture breaks
   or drifts, fall back to "main sub-device = default output + rebuild on change".
10. Teardown in reverse order on stop. Every `OSStatus` is checked and logged with a readable
   four-char code.

### 4.2 `MicCapture`

- Device = system default input (`kAudioHardwarePropertyDefaultInputDevice`) or the UID chosen in
  Settings; if the chosen UID is not connected, fall back to default and report it in status.
- **Mic selection policy (user decisions 2026-12-03).** Background: opening a Bluetooth input
  (`kAudioDevicePropertyTransportType` = `Bluetooth` / `BluetoothLE`) forces AirPods/headsets into
  HFP call mode (seen in Phase 0: AirPods mic at 24 kHz) and degrades what the user hears. But during
  a call (Teams, Zoom, WhatsApp, FaceTime…) the call app has *already* switched the headset to HFP,
  so recording it then costs nothing — and the user wants the whole call recorded (their voice from
  the AirPods mic + the other side from the system tap).

  Pick the mic in this order, re-evaluated on every change of: device list, default input, and
  which processes are using input:
  1. **Call in progress → record the mic the call uses.** Use `AudioProcessMonitor`: any process
     other than our own with `kAudioProcessPropertyIsRunningInput == true`; read its
     `kAudioProcessPropertyDevices` (input scope) to get the device it is capturing from. If that
     device is not a virtual/aggregate device, record exactly that device (Bluetooth allowed here).
     If the call app uses a virtual device (e.g. "Microsoft Teams Audio"), record the physical
     system default input instead (Bluetooth allowed here too, because the call is live).
  2. Otherwise the **system default input, unless it is Bluetooth**.
  3. Otherwise `preferredMicUID` from Settings (default: first connected USB input, e.g.
     "Addasound Epic serial"), else the built-in mic, else no mic + status warning.
  - When the call app stops using input, switch back to rule 2/3 within ~2 s so the headset can
    leave HFP. Our own use must never count as "in use" (exclude our process objects).
  - Setting `bluetoothMic`: `.duringCallsOnly` (**default**) / `.always` / `.never`.
  - Switching the mic device mid-session must not end the session: the mic track continues
    (resampled to 48 kHz) with a gap < 1 s, and `meta.json` records each device used with times.
  - System output during a call is always captured by the global tap regardless of device
    (Teams → AirPods included), so a call = system track (other side) + mic track (user).
- IOProc on that device, first input stream, convert to **mono Float32 48 kHz** on the writer side
  (`AVAudioConverter`), not in the callback.
- Restart on default-input change, device removal, sample-rate change, wake.
- Microphone permission: `AVCaptureDevice.authorizationStatus(for: .audio)` /
  `requestAccess(for: .audio)` before starting.

### 4.3 `RingBuffer`

- Single-producer / single-consumer lock-free ring buffer of Float32 frames per channel,
  preallocated for **10 s** of audio, using `Atomic<Int>` (Synchronization module) for
  read/write indices. Stores the host time of each write chunk so the writer can align sources.
- Overflow → drop oldest + increment an atomic overflow counter (reported in status/log).
- Unit tests: wrap-around, overflow, concurrent producer/consumer stress test.

### 4.4 Manual sessions

Start creates the manifest and anchors a shared 48 kHz timeline. The writer drains both rings every 100 ms, aligns tracks with silence padding and computes live RMS and peak levels. Silence is recorded. Each maxSegmentMinutes interval closes a numbered pair for crash safety. Pause closes both captures and finalizes the part. Resume opens a new pair in the same session. Recorded duration counts written frames. Paused duration tracks the user's paused intervals.

The agent stores its state, session ID, folder, pause timing and boot UUID in Application Support/VoiceRecords/state.json. A same-boot relaunch resumes the saved state. A reboot ends the prior session as interrupted. Recovery indexes readable, aligned orphan pairs and preserves incomplete nonempty parts for salvage.

### 4.5 Encoding and storage

Each session lives under ~/Music/VoiceRecords/yyyy/MM/dd by default. During recording it contains meta.json and 48 kHz mic and stereo system AAC parts. Stop writes enabled AAC-LC tracks to recording.m4a in system, microphone order and omits a source that was off throughout. Small and Balanced encode each source in mono at 32 and 48 kbps respectively. High encodes stereo system audio at 96 kbps and mono microphone audio at 64 kbps. Verification checks format, duration and readability on each track before publishing the file and deleting indexed raw parts. Failed jobs keep the source and retry on launch.

The manifest retains title, time, part durations, device history, audible apps, star, final file, byte count, final quality and ordered finalTracks roles. The player caches 600 peaks from the combined audio for the overview. Zoom reads 1,200 peaks from just the visible interval without replacing the overview. Retention and the library use the configured root.

### 4.7 Retention (`RetentionManager`)

Runs at launch and hourly: delete sessions older than `retentionDays` (default 30) and, if total
size > `maxStorageGB` (default 20), delete oldest first. **Starred sessions are never deleted.**
Deletion = move to Trash (`FileManager.trashItem`). If free disk space < 2 GB → auto-pause and
show a warning in the status item.

### 4.8 Power and permissions

System sleep and inactive user sessions suspend capture. A wake delay allows devices to settle. An idle or manually paused session stays idle or paused. The recorder uses public microphone authorization APIs. While recording, sustained exact zeros when other processes produce output can indicate denied system audio permission. Privacy settings are accessible from the menu and Settings.

### 4.9 Settings and XPC

Settings are stored in ~/Library/Application Support/VoiceRecords/settings.json. Core settings include microphone override, preferred wired device, Bluetooth policy, exclusions, tap clock, segment length, quality, storage root and retention. Explicit mic selection takes priority over the automatic policy described above.

The agent exposes status, start, pause, resume, stop, rename, reloadSettings and requestMicPermission. Session controls return a JSON RecorderStatus with session identity, title, recorded and paused times, levels and permission information. Both sides validate the peer's signing team.

## 5. Interface

Now opens by default. During capture it shows a recorded timer, separate paused time, device names, live meters and manual controls. The menu item stays available when the library closes. The searchable sidebar groups recordings by day. The player supports waveform seeking, speed, ±15 seconds, title editing, export, Finder, starring and confirmed deletion. Two-track playback has independent on/off and volume controls. Export renders both tracks at −3 dB each with soft limiting, or either source alone, into a single 48 kHz AAC track. Small and Balanced export at 64 kbps mono and High at 128 kbps stereo. Older mixed recordings retain direct copy export. Onboarding sets up the agent and explains manual start.

## 6. Delivery phases

- Phase 0 verified the HAL tap, clocks and permissions.
- Phase 1 established the signed app, launch agent and local package.
- Phase 2 implemented capture, conversion, segmentation, storage and retention.
- Phase 3 added recorder controls, permissions and XPC.
- Phase 4 delivered the library, player, settings and onboarding.
- Phase 5a introduced manual sessions and boot-aware recovery.
- Phase 5b added verified mixed AAC files and copy export.
- Phase 5c redesigned Now, library, player and settings.
- Phase 5d added launch cleanup and Developer ID release packaging.
- Phase 6 added selection, preview and verified removal across all tracks.
- Phase 7 added waveform zoom, panning and 0.01-second selection adjustments.
- Phase 8 added in-memory playback of the edited timeline before confirming removal.
- Phase 9 redesigned Now, search, playback, edit controls, onboarding and settings. It added custom menu and toolbar artwork, a red recording indicator and a selectable menu bar icon.
- Phase 10 added pointer-centered waveform zoom, horizontal panning and Smart Zoom, and prepared the 1.1 release with a distinct icon resource name.

## 7. Live acceptance

- Start from a fresh login. Check idle CPU, privacy indicators and AirPods playback quality before pressing Start.
- Record speech and system audio. Verify device names, meters, silence recording and the recording indicator with the window closed.
- Pause, wait, resume, then stop. Compare the frozen recorded timer and separate paused time against final playback. Check that a renamed title survives.
- Switch output devices and test the explicit microphone override and automatic wired/Bluetooth call policy. Check sync through the switch and sleep/wake.
- Force-quit the agent while recording and while paused. Verify same-session recovery in the respective state. Reboot while recording and verify idle startup and an interrupted library entry.
- Listen to both sides of a call and check the mixed export at each quality setting. Test seek, speed, keyboard and VoiceOver controls, and appearance in both color schemes.
- Check the blue, red and paused menu bar states with the window open and closed. Verify each style in Settings → Menu Bar.
- Check search with the sidebar hidden, favorite filtering, waveform handles at the edges and playback previews at narrow window sizes.
- With a selection active, scroll or pinch over a waveform and verify the time at the pointer stays fixed. Swipe sideways, check both endpoints, then return to the full recording using Smart Zoom. The selection times should stay unchanged.
- Check starred retention, Show all, denied permissions, low disk behavior and a long recording across multiple rolls.
- For release, run the documented keychain setup and release script, then verify the stapled archive on a separate Mac.
