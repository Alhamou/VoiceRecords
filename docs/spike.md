# Phase 0 capture spike

The host registers the embedded recorder through `SMAppService.agent(plistName:)`. The launch agent uses `BundleProgram`, `RunAtLoad`, and `KeepAlive`. The recorder requests microphone access and starts the tap. Prompt attribution and real audio from a launchd-started helper are the go/no-go checks. The login-item/watchdog fallback remains a decision for after those checks.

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

Each source uses `kAudioDevicePropertyStreams` (input scope) and `kAudioStreamPropertyVirtualFormat`. The mic uses the first input stream. The system path uses the final stereo stream, since a duplex main sub-device can contribute physical inputs before the tap. Check source isolation on the USB headset by speaking with playback paused. The spike expects Float32 HAL virtual streams and logs setup failures.

The `AudioDeviceCreateIOProcIDWithBlock` callbacks publish samples and input host time to ten-second SPSC rings. A serial writer drains every 100 ms, computes RMS, converts to 48 kHz and encodes AAC. Each track rolls at 960,000 frames and keeps 15 files including the open file. Default-device listeners on `kAudioHardwarePropertyDefaultOutputDevice` and `kAudioHardwarePropertyDefaultInputDevice` rebuild the affected capture path and drain its old ring. The current file stays open across a switch. A capture gap shortens recorded time.

The recorder Info.plist explicitly includes `NSAudioCaptureUsageDescription`. During the build check, Xcode omitted this key when it was supplied only as an `INFOPLIST_KEY_*` build setting.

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
