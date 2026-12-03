# Phase 0 capture spike

The host registers the embedded recorder through `SMAppService.agent(plistName:)`. The launch agent uses `BundleProgram`, `RunAtLoad`, and `KeepAlive`. The recorder requests microphone access and starts the tap. In the installed-agent test, both prompts appeared under the host app, both tracks captured audio, the output switch rebuilt the tap with about a one-second gap, and the Music write succeeded. The spike retained the launch-agent design.

## TCC attribution

For the launchd agent registered through `SMAppService`, tccd identified `de.hamou.VoiceRecords.Spike.Recorder` as the requester and the host `de.hamou.VoiceRecords.Spike` as the authorization subject. It denied both requests before prompting and reported a missing audio-input entitlement and a missing audio capture usage description. Both bundles now declare `NSMicrophoneUsageDescription` and `NSAudioCaptureUsageDescription` and carry the signed `com.apple.security.device.audio-input` entitlement.

## Capture path

The recorder translates its PID with `kAudioHardwarePropertyTranslatePIDToProcessObject` and passes that object to `CATapDescription(stereoGlobalTapButExcludeProcesses:)`. It sets a fresh UUID, a name, `isPrivate = true`, and `muteBehavior = .unmuted`. After `AudioHardwareCreateProcessTap`, it reads `kAudioTapPropertyFormat` and creates the aggregate using these keys.

| Aggregate key | Value |
| --- | --- |
| `kAudioAggregateDeviceNameKey`, `kAudioAggregateDeviceUIDKey` | Spike name and fresh UUID string |
| `kAudioAggregateDeviceMainSubDeviceKey` | Default output's `kAudioDevicePropertyDeviceUID` |
| `kAudioAggregateDeviceIsPrivateKey`, `kAudioAggregateDeviceIsStackedKey`, `kAudioAggregateDeviceTapAutoStartKey` | true, false, true |
| `kAudioAggregateDeviceSubDeviceListKey` | One dictionary with `kAudioSubDeviceUIDKey` set to the output UID |
| `kAudioAggregateDeviceTapListKey` | One dictionary with `kAudioSubTapUIDKey` set to the tap UUID string and `kAudioSubTapDriftCompensationKey` set to true |

The aggregate contains one main device and one stereo tap. The recorder counts the main device’s input channels, checks that the aggregate adds exactly two, and selects the stream whose HAL starting channel begins that stereo pair. It locates the pair by summing channel widths in the actual IOProc buffer list. A pair can occupy one interleaved buffer or two mono planes. The mic starts at input channel one. Setup logs include the tap format, aggregate nominal rate, selected stream’s virtual and physical formats, input-stream and callback-buffer counts, first buffer index, and each callback buffer’s channel and byte counts.

The `AudioDeviceCreateIOProcIDWithBlock` callbacks publish samples and input host time to ten-second SPSC rings. A serial writer drains every 100 ms, computes RMS, converts to 48 kHz and encodes AAC. Each track rolls at 960,000 frames and keeps 15 files including the open file. Default-device listeners on `kAudioHardwarePropertyDefaultOutputDevice` and `kAudioHardwarePropertyDefaultInputDevice` rebuild the affected capture path and drain its old ring. The current file stays open across a switch. A capture gap shortens recorded time.

The recorder Info.plist explicitly includes `NSAudioCaptureUsageDescription`. During the build check, Xcode omitted this key when it was supplied only as an `INFOPLIST_KEY_*` build setting.

## Sample rate and rollover

The installed build logged a 48,000 Hz virtual system stream on Echo Dot, Mac mini Speakers and Addasound. Its 960,000-frame system files took about 21.7 seconds to fill while mic files took 20 seconds and ring overflows stayed at zero. That timing is consistent with about 44,100 incoming frames/s. The old recorder used the tap format only to check stereo and passed the virtual stream rate straight to the converter. Its logs cannot identify which other HAL properties agreed with the observed cadence.

On each system start, the writer holds the first frames in the ring and compares the pushed frame count with elapsed callback host time over half a second. It uses the closest reported rate (tap, aggregate, virtual or physical) or 44,100/48,000 Hz if within 1% of the measurement. Otherwise it uses the aggregate nominal rate, including when capture stops before measurement or a measurement is unavailable after two seconds. A nominal-rate change rebuilds the aggregate, repeats the measurement and continues the open file. The writer resamples to 48 kHz before counting frames for rollover.

Every levels sample includes `sysFps` and `micFps`, measured from frames actually published to each ring and elapsed monotonic time. After ten seconds per source and per rebuild, `EVENT rate-check system fps=… expected=… ok|MISMATCH` (and likewise for mic) compares sustained throughput with the converter input rate using a 2% tolerance.

An offline writer check fed 20 seconds of stereo PCM at 44,100 and 48,000 Hz separately. For each input, `afinfo` reported one 48 kHz stereo AAC file with 960,000 valid frames. **Needs manual check:** on each output, leave playback running for at least 65 seconds. Check the format and buffer events, both rate checks, and successive system-file starts about 20 wall-clock seconds apart. Use closed files to check duration and pitch. On Addasound, pause playback and speak to check that the system buffer excludes headset mic input.

## Crash behaviour

The installed-agent test confirmed that launchd restarts the recorder within five seconds after `kill -9`. The open M4A can be unreadable (`AudioFileOpenURL failed`) because the writer could not finalize it. Phase 2 must recover interrupted sessions using finalized parts and handle the unfinished file.

## Run from the repository root

```sh
swift test --package-path Spike/Ring
swift Spike/tools/audio-switch.swift list
./Spike/scripts/install.sh
host=/Applications/VRSpikeHost.app/Contents/MacOS/VRSpikeHost
"$host" --status
recordings="$HOME/Library/Application Support/VoiceRecordsSpike"
tail -F "$recordings/levels.log"
```

1. Approve the background item if requested. Confirm which app macOS names in each privacy prompt, grant access, and check for the recording indicators. Check the startup PID/parent, mic authorization, and `EVENT music-folder-write`. Record whether the Music write prompted.
2. Play sound in another app and speak into the mic for at least 25 seconds. Check that each source responds independently. `sysAllZero=true` means the recorder received frames and every system sample in that interval was zero. With no frames the system reports `systemRMS=-inf sysAllZero=false`. Confirm playback of a **closed** file from each source.
3. While playback continues, run these commands one at a time in another terminal. Wait for the matching rebuild event, running event and responsive levels after each command.

```sh
swift Spike/tools/audio-switch.swift set-output 'Echo Dot'
swift Spike/tools/audio-switch.swift set-output 'Mac mini Speakers'
swift Spike/tools/audio-switch.swift set-output 'Addasound'
swift Spike/tools/audio-switch.swift set-input 'iPhone 14 Pro'
swift Spike/tools/audio-switch.swift set-input 'Addasound'
swift Spike/tools/audio-switch.swift set-output 'Echo Dot'
```

4. After at least six minutes of continuous capture, check that each source has 15 files. Unregister to finalize the current pair, then inspect and play the latest files.

```sh
host=/Applications/VRSpikeHost.app/Contents/MacOS/VRSpikeHost
recordings="$HOME/Library/Application Support/VoiceRecordsSpike"
"$host" --unregister
"$host" --status
for source in system mic; do
  find "$recordings" -name "$source-*.m4a" | wc -l
  clip=$(find "$recordings" -name "$source-*.m4a" | sort | tail -1)
  afinfo "$clip"
  afplay "$clip"
done
```

## Where the spike went (end of Phase 2)

The spike was removed after Phase 2. Its logic now lives in `Packages/RecorderCore`:
tap + aggregate + buffer location → `Audio/SystemAudioTap.swift`, capture tracks and rate checks →
`Audio/CaptureTrack.swift`, ring buffer → `Audio/RingBuffer.swift`. The device switch tool moved to
`scripts/tools/audio-switch.swift`. Phase 2 live test also confirmed the fixed-clock experiment:
`tapClock = builtInOutput` (Mac mini Speakers clock) captures audio played on AirPods, Echo Dot and
Mac mini Speakers at 48 kHz without rebuilding the tap on output switches, so it is the default.
