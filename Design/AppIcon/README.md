# VoiceRecords app icon

**Signal** is the current Dock icon. The selected red tile has five white capsules with a separated dot above the fourth. [AppIcon-master.png](AppIcon-master.png) is the 1024 px master. The app and the agent both use [the production catalog](../../Resources/Assets.xcassets/VoiceRecordsIcon.appiconset). The icon concepts were rendered with the built-in image generation tool using [these prompts](prompts.txt). The third was selected.

[RecorderIcon.swift](../../Apps/Shared/RecorderIcon.swift) draws the small non-template status, menu and toolbar symbols with Core Graphics. [The menu bar preview](MenuBar.png) shows Signal, Microphone and Disc from top to bottom in the three main states.

## Earlier concepts

- **A · Joined signal** — An ivory microphone cradle curves into a speaker on indigo and teal glass, with a red recording light.
- **B · Two streams** — Orange microphone audio and blue system audio cross once and meet at a red record button on graphite.
- **C · Twin reels** — Lilac and amber reels share a single tape inside a persimmon cassette on opal glass.

[Preview](preview.png) shows A, B and C from left to right on light and dark backgrounds. Each column shows a 256 px icon above 64 px and 32 px versions. View at actual size to judge the smaller silhouettes.

## Export a macOS app icon set

From the repository root, run this in Bash or Zsh. Set `master` to the chosen 1024 px PNG. The snippet creates a fresh standalone asset set alongside the masters.

```sh
(
  set -eu
  master="Design/AppIcon/AppIcon-master.png"
  out="build/ExportedIcon.appiconset"
  test -f "$master"
  mkdir "$out"

  {
    printf '{\n  "images": [\n'
    separator=''
    for points in 16 32 128 256 512; do
      for scale in 1 2; do
        pixels=$((points * scale))
        suffix=''
        if [ "$scale" -eq 2 ]; then suffix='@2x'; fi
        name="icon_${points}x${points}${suffix}.png"
        sips -z "$pixels" "$pixels" "$master" --out "$out/$name" >/dev/null
        printf '%s    {"idiom":"mac","size":"%sx%s","scale":"%sx","filename":"%s"}' \
          "$separator" "$points" "$points" "$scale" "$name"
        separator=',
'
      done
    done
    printf '\n  ],\n  "info": {"version":1,"author":"xcode"}\n}\n'
  } > "$out/Contents.json"
  plutil -convert xml1 -o /dev/null "$out/Contents.json"
)
```
