# AirPlayPlus

A native macOS video player that sends almost any video file to an Apple TV or AirPlay display in high quality.

## Requirements

- macOS 14+
- Xcode Command Line Tools (`swiftc`, `iconutil`, `codesign`). No Xcode project needed
- [FFmpeg](https://ffmpeg.org) for anything other than AirPlay-ready MP4/MOV files: `brew install ffmpeg`

## Build & Run

```sh
./build.sh
open AirPlayPlus.app
```

`build.sh` compiles `Sources/` with `swiftc -O` (Swift 5 language mode), generates `AppIcon.icns` from `Scripts/make_icon.swift`, bundles `Resources/Info.plist`, ad-hoc signs the app with hardened runtime in a clean staging directory, then copies `AirPlayPlus.app` into the project root. The app isn't sandboxed, so it can run your FFmpeg.

Run the regression tests with `./Scripts/test_core.sh`, or one group with `./Scripts/test_core.sh formats` (`core`, `formats`, `workflow`, `player`).

## How files are handled

| Source | What happens |
| --- | --- |
| MP4/MOV with H.264 or HEVC and Apple-supported sound | Plays directly |
| H.264 or HEVC in MKV, AVI, MTS, TS… | Repackaged as MP4. The picture is copied, not re-encoded |
| VP9, AV1, Xvid, MPEG-2, WMV, ProRes, 10-bit H.264… | Re-encoded with the Mac's hardware encoder: H.264 up to 1080p, HEVC above, 10-bit HEVC for 10-bit sources |
| AAC, AC-3, E-AC-3, ALAC sound | Copied |
| DTS, TrueHD, FLAC, Opus, MP3… | AAC for stereo, 5.1 E-AC-3 for surround |

All audio tracks and text subtitles inside the file are kept. Image-based subtitles (PGS, VobSub) and separate `.srt` files aren't supported.

Playback starts once preparation has finished. Prepared copies are kept in `~/Library/Caches/AirPlayPlus/Prepared`; the least recently played are removed when they exceed the limit in Settings (20 GB by default).

## Controls

| Key | Action |
| --- | --- |
| Space | Play / pause |
| ← / → | Skip back / forward (5–30 seconds, in Settings) |
| ↑ / ↓ | Volume |
| M | Mute |
| ⌘← / ⌘→ | Previous / next video |
| ⌘L | Loop |
| ⌘O | Open one or more videos |
| Double-click | Full screen |

Speed, audio track, subtitles and loop are in the gear menu. The AirPlay button is next to it.
