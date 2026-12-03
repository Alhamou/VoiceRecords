# VoiceRecords — Plan & Spec

## 1. Goal

A native macOS app that **continuously records**:

- **System output** — every sound any app plays (Safari, Zoom, WhatsApp, Music, games, system
  sounds…), regardless of which output device is selected (Mac mini Speakers, "Echo Dot-XW2"
  Bluetooth, "Addasound Epic serial" USB, or any future device).
- **Microphone input** — the current input device (today "Addasound Epic serial" USB; sometimes
  "iPhone 14 Pro Microphone" via Continuity). Default: follow the system default input device.

Recording must be **global and independent of the UI**: it starts at login, keeps running when
the VoiceRecords window is closed or the main app is quit, and is restarted automatically by
launchd if it crashes.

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
- The **main app** is only needed to browse/play/export recordings and change settings. It
  registers/unregisters the agent (`SMAppService`), which is the "Start at login / Recording on"
  switch.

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
      Recording/ RecordingEngine.swift  SessionRecorder.swift  VoiceActivityDetector.swift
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
8. Teardown in reverse order on stop. Every `OSStatus` is checked and logged with a readable
   four-char code.

### 4.2 `MicCapture`

- Device = system default input (`kAudioHardwarePropertyDefaultInputDevice`) or the UID chosen in
  Settings; if the chosen UID is not connected, fall back to default and report it in status.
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

### 4.4 Sessions, VAD and segments (`SessionRecorder`)

The writer thread drains both ring buffers every 100 ms and processes 100 ms blocks.

- **Level**: RMS + peak in dBFS per block, per source (also published for the menu-bar meters).
- **Active** block: system > `systemThresholdDb` (default −55 dBFS) or mic > `micThresholdDb`
  (default −45 dBFS).
- **Session** = a period where any source is active. Opens on the first active block, closes when
  **both** sources were inactive for `silenceTimeout` (default 30 s; trailing silence is trimmed to
  2 s). Keep a **2 s pre-roll** buffer so the start of speech/sound is not cut.
- Inside a session **both** sources are written (mic.m4a + system.m4a) starting at the **same host
  time**, padding/dropping samples at the start so the two files are sample-aligned (that makes
  mixing/export trivial).
- **Segment roll**: every `maxSegmentMinutes` (default 10) the session continues in a new segment
  pair without a gap (`part-001`, `part-002`, …). Limits loss on crash/power cut to ≤ 10 min.
- Setting `continuousMode` (default off): no VAD, record always (still segmented).
- Pause: `pause(until: Date?)` — closes the current session, captures keep running only for the
  level meters (or stop them entirely; simpler = stop).

### 4.5 Encoding (`SegmentWriter`)

`AVAudioFile(forWriting:settings:commonFormat:.pcmFormatFloat32, interleaved:false)` with
`AVFormatIDKey: kAudioFormatMPEG4AAC`, `AVSampleRateKey: 48000`,
system: 2 ch / 96 kbps, mic: 1 ch / 64 kbps (`AVEncoderBitRateKey`). Bitrates configurable.
Rough size: ~72 MB per hour of active audio for both together.

### 4.6 Storage (`RecordingStore`, `SessionMeta`)

```
~/Music/VoiceRecords/2026/12/03/2026-12-03_14-05-22_ab12cd/
    system-part-001.m4a   mic-part-001.m4a   meta.json
```

`meta.json` (Codable, written at open, updated at every segment roll and at close; atomic write):
`id, startedAt, endedAt?, state (recording|complete|interrupted), parts[{index, start, duration,
system{file, deviceName, deviceUID, sampleRate, channels, peakDb}, mic{...}}],
audibleApps[{bundleID, name}], starred, appVersion`.

- **audibleApps**: every few seconds during a session read `kAudioHardwarePropertyProcessObjectList`
  and collect processes with `kAudioProcessPropertyIsRunningOutput == true` → shows "Safari, Zoom"
  in the library. (`AudioProcessMonitor`)
- On recorder launch: any `meta.json` with `state == recording` → mark `interrupted`, set
  `endedAt` from the last finalized part.
- Storage root is configurable in Settings (default `~/Music/VoiceRecords`).

### 4.7 Retention (`RetentionManager`)

Runs at launch and hourly: delete sessions older than `retentionDays` (default 30) and, if total
size > `maxStorageGB` (default 20), delete oldest first. **Starred sessions are never deleted.**
Deletion = move to Trash (`FileManager.trashItem`). If free disk space < 2 GB → auto-pause and
show a warning in the status item.

### 4.8 Power / session events (`PowerMonitor`)

- `NSWorkspace.willSleepNotification` → close session cleanly, stop captures.
- `didWakeNotification` → restart captures after 2 s.
- `NSWorkspace.sessionDidResignActiveNotification` (fast user switching) → pause;
  `sessionDidBecomeActive` → resume.

### 4.9 Settings (`Settings`)

JSON file `~/Library/Application Support/VoiceRecords/settings.json`, shared by both apps
(no sandbox, so a plain file works). The main app writes it, then calls `reloadSettings()` over XPC.
Fields: `recordSystem, recordMic, micDeviceUID?(nil = follow default), excludedBundleIDs,
systemThresholdDb, micThresholdDb, silenceTimeoutSec, maxSegmentMinutes, continuousMode,
storageRoot, retentionDays, maxStorageGB, systemBitrate, micBitrate`.

### 4.10 Permission detection (`PermissionStatus`)

- Mic: AVCaptureDevice authorization status.
- System audio: there is no public preflight API. The prompt appears the first time the tap
  starts. Detect denial heuristically: tap delivers **exact zeros** for > 10 s while
  `AudioProcessMonitor` reports some process with `IsRunningOutput == true` →
  status `systemAudio = .probablyDenied`.
- The UI deep-links to System Settings → Privacy & Security
  (`x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture` and
  `…?Privacy_Microphone`).

### 4.11 XPC (`RecorderXPCProtocol`)

```swift
@objc protocol RecorderXPCProtocol {
  func status(reply: @escaping (Data) -> Void)          // JSON-encoded RecorderStatus
  func setPaused(_ paused: Bool, untilEpoch: Double, reply: @escaping (Bool) -> Void)
  func reloadSettings(reply: @escaping (Bool) -> Void)
  func closeCurrentSession(reply: @escaping (Bool) -> Void)
  func requestMicPermission(reply: @escaping (Bool) -> Void)
}
```

`RecorderStatus`: state (recording | idle-waiting-for-sound | paused | error), current session id,
session duration, levels (mic/system dBFS), mic device name, output device name, permission states,
ring-buffer overflow count, last error, free disk space.

Security: listener calls `setConnectionCodeSigningRequirement` with
`anchor apple generic and certificate leaf[subject.OU] = "9YQSNGHYX6"`.

## 5. UI

### 5.1 Recorder status item (always visible while the agent runs)

- Icon: waveform; red dot when a session is being written, grey when waiting for sound,
  slashed when paused, yellow triangle on error/permission problem.
- Popover/menu: live level bars (Mic / System) with device names, current session length,
  Pause ▸ 15 min / 1 hour / Until I resume, Resume, "Open Library…", "Settings…"
  (both launch the main app via `NSWorkspace.openApplication` with an argument/URL
  `voicerecords://library` / `voicerecords://settings`), "Stop recording service" (asks, then
  `SMAppService.agent(...).unregister()` via the main app).

### 5.2 Main app

- **Onboarding** (first launch): explain → register agent (`SMAppService.agent(plistName:).register()`;
  if `.requiresApproval` open `SMAppService.openSystemSettingsLoginItems()`) → request mic
  permission (via XPC so the *recorder* gets the grant) → play a short test tone and confirm
  the system tap hears it (proves system-audio permission) → done.
- **Library** (`NavigationSplitView`): sidebar = days (with total duration); list = sessions
  (start time, duration, audible apps, mic/system badges, star); detail = player.
  Search field filters by app name / date. Live-updates (FSEvents/`DispatchSource` on storage root).
- **Player**: plays mic + system together, aligned (two `AVAudioPlayerNode`s on one
  `AVAudioEngine`, or `AVPlayer` with an `AVMutableComposition`), per-track mute + volume,
  scrubber across all parts of the session, ±15 s, speed 1×/1.5×/2×.
- **Actions**: Export mixed `.m4a` (AVMutableComposition + `AVAssetExportSession`,
  preset AppleM4A), Show in Finder, Star (excluded from retention), Delete (Trash).
- **Settings** tabs: General (recording on/off = agent registered, start at login),
  Sources (system on/off, mic on/off, mic device picker incl. "Follow system default",
  excluded apps picker from running apps), Detection (thresholds with a live meter, silence
  timeout, continuous mode), Storage (folder, retention days, max GB, bitrates, current usage).

## 6. Phases

### Phase 0 — Spike (prove the risky parts first)

Minimal throwaway target(s), can be ugly:
1. A small helper that creates the global tap + mic IOProc and writes rolling 20 s files of each to
   `~/Library/Application Support/VoiceRecordsSpike/` (not Desktop: that folder has its own
   privacy prompt) and logs per-second RMS levels so results can be checked without listening.
2. Run it **as a launchd agent via SMAppService.agent** from a tiny host app installed in
   /Applications, and confirm: the microphone prompt and the system-audio prompt appear and are
   attributed to the helper; after granting, both files contain real audio.
3. While it records, switch output Echo Dot → Mac mini Speakers → Addasound; confirm the system
   file keeps capturing (rebuild works).

**Go/no-go**: if TCC prompts or grants do not work for the launchd-launched helper, switch to the
fallback: register the recorder app with `SMAppService.loginItem(identifier:)` (started at login
like a normal app, so TCC treats it as a normal app), plus a tiny audio-free watchdog agent
(`SMAppService.agent`, `KeepAlive`) whose only job is to relaunch the recorder with
`NSWorkspace.openApplication` (hidden) if it is not running. Report which path was taken.
Delete the spike code before Phase 1 (or keep notes in `docs/spike.md`).

### Phase 1 — Project skeleton

`project.yml`, both app targets, `Packages/RecorderCore` with empty modules + one test,
Info.plists, entitlements, launch-agent plist, `.gitignore` (`*.xcodeproj`, `build/`, `.DS_Store`),
`scripts/install-dev.sh` (build Debug → `launchctl bootout gui/$(id -u)/de.hamou.VoiceRecords.Recorder`
ignore errors → replace `/Applications/VoiceRecords.app` → `open` it), README.
**Accept**: app builds, installs, registers the agent, `launchctl print gui/$(id -u)/de.hamou.VoiceRecords.Recorder`
shows it running, status item appears, `kill -9` of the recorder → launchd restarts it.

### Phase 2 — Core engine

§4.1–4.8 in RecorderCore + wire into the recorder app (no UI beyond the status icon state).
Unit tests: RingBuffer, VAD/session open-close with synthetic signals (silence/tone/silence),
pre-roll, segment roll at exact frame count, alignment padding, meta.json round-trip,
interrupted-session recovery, retention (age, size, starred).
**Accept**: playing a YouTube video produces a session with system audio; speaking produces mic
audio; 30 s silence closes the session; output device switch mid-session keeps recording;
sleep/wake resumes; quitting the main app has no effect on recording.

### Phase 3 — Recorder app: status item + XPC + settings + permissions

§4.9–4.11, §5.1.
**Accept**: live meters move; pause/resume works and survives agent restart (persist pause-until);
denied mic / system permission shows the warning icon and the correct deep link.

### Phase 4 — Main app

§5.2 onboarding, library, player, export, settings, start/stop service.
**Accept**: full manual checklist in §7 passes.

### Phase 5 — Hardening & release

Crash-safety review, overflow/error reporting, Instruments check (CPU target < 3 % idle-waiting,
< 6 % while recording on Apple silicon; memory stable over 8 h), `scripts/release.sh`
(Release build with Developer ID, `notarytool submit --wait`, `stapler staple`, zip/DMG).
Notary credentials come from a keychain profile the user creates; never hard-code them.

### Later (not now)

On-device transcription per session (Speech framework `SpeechAnalyzer`), transcript search,
speaker split mic=me / system=them.

## 7. Manual acceptance checklist (end of Phase 4)

- [ ] Fresh install → onboarding → both permissions granted → recording starts.
- [ ] Safari YouTube on **Echo Dot-XW2** → captured in system file.
- [ ] Switch output to **Mac mini Speakers** mid-video → no session break, gap < 1 s.
- [ ] App playing to a non-default device is still captured (global tap).
- [ ] Speak into **Addasound Epic serial** → mic file; select **iPhone 14 Pro Microphone** in
      settings → mic follows it; disconnect iPhone → falls back to default with a notice.
- [ ] Zoom/WhatsApp call: both sides recorded, files aligned, mixed export sounds right.
- [ ] Library playback is **not** re-recorded into a new session.
- [ ] Quit main app → still recording. `kill -9` recorder → back within ~5 s.
- [ ] Log out / reboot → recording resumes at login without opening the app.
- [ ] Sleep 5 min → wake → recording resumes.
- [ ] 1 min of silence → no session/no file growth.
- [ ] Pause 15 min → nothing recorded → auto-resumes.
- [ ] Retention: set 0 days / small GB in debug → old sessions go to Trash, starred stay.
- [ ] Turn recording off in Settings → agent unregistered, status item gone, nothing recorded.
