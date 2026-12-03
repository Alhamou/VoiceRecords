# VoiceRecords — instructions for Codex

Native macOS app (Swift + SwiftUI) that **records everything the Mac plays (system output) and
everything the selected microphone hears (input), from manual Start until Pause or Stop**, no matter
which app produces the sound and whether the VoiceRecords window is open or not.

The full spec, architecture and phase list are in **[PLAN.md](PLAN.md)**. Read it fully before
writing code. Work **one phase at a time**, in order, and stop at the end of each phase with a
short report (what was built, what was tested, what is left).

## Hard rules

1. **Platform**: macOS only. Deployment target macOS 15.0. Swift 6 language mode, strict concurrency.
   Xcode 27 is installed. The user's Mac runs macOS 27.
2. **No third-party dependencies.** Apple frameworks only (CoreAudio, AudioToolbox, AVFAudio,
   AVFoundation, ServiceManagement, SwiftUI, AppKit, OSLog).
3. **No private APIs** (no TCC SPI, no `TCCAccessPreflight`, no undocumented selectors).
4. **Project is generated with XcodeGen** from `project.yml`. Never hand-edit `.xcodeproj`;
   it is git-ignored. After changing `project.yml` run `xcodegen generate`.
5. **Signing**: team `9YQSNGHYX6`, "Apple Development" for Debug, "Developer ID Application"
   for Release. Hardened Runtime ON. **App Sandbox OFF** for both apps. Do not change the team.
   Stable signing matters: macOS ties the microphone / system-audio permission to the signature.
6. **Realtime-safe audio callbacks**: inside Core Audio IOProc blocks do NOT allocate memory,
   take locks that can block, call `print`/`Logger`, touch Swift arrays that may grow, use
   `DispatchQueue.async`, or do file I/O. Only copy samples into a preallocated lock-free ring
   buffer (see PLAN.md §4.3). All encoding / file writing happens on a separate writer thread.
7. **Everything stays local.** No network code, no analytics, no uploads.
8. **Never try to hide or suppress** the macOS recording indicators (orange mic dot, purple
   system-audio indicator). They are expected.
9. Core logic (manual session state, segmenter, ring buffer, retention, storage/meta) lives in the local Swift
   package `Packages/RecorderCore` and must have unit tests runnable with `swift test`.
10. Logging: `os.Logger(subsystem: "de.hamou.VoiceRecords", category: ...)`.
11. Commit at the end of every phase with a clear message (`Phase N: ...`). Do not push.

## Commands

```bash
# core logic tests (fast, no Xcode project needed)
cd Packages/RecorderCore && swift test

# generate + build the apps
xcodegen generate
xcodebuild -project VoiceRecords.xcodeproj -scheme VoiceRecords -configuration Debug \
  -derivedDataPath build build

# install the dev build to /Applications and (re)start the recorder agent
./scripts/install-dev.sh

# watch logs live
log stream --level debug --predicate 'subsystem == "de.hamou.VoiceRecords"'
```

## Definition of done for every phase

- `swift test` passes, `xcodebuild` builds with **zero warnings** in our code.
- The phase's acceptance checks in PLAN.md are run (or, for checks that need a human — speaking
  into the mic, granting a permission prompt — listed clearly in the report as "needs manual check").
