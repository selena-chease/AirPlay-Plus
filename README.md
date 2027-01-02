<p align="center">
  <img src="Screenshots/app-icon.png" width="128" height="128" alt="AirPlay Plus icon">
</p>

<h1 align="center">AirPlay Plus</h1>

<p align="center">A native video player for macOS that sends almost any video file to an Apple TV or AirPlay display in high quality.</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-1f1f24" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/Swift-6-f05138" alt="Written in Swift">
  <a href="https://buymeacoffee.com/waikiki.com"><img src="https://img.shields.io/badge/Support-Buy%20Me%20a%20Coffee-ffdd00" alt="Support this project on Buy Me a Coffee"></a>
</p>

<p align="center">
  <a href="https://selena-chease.github.io/AirPlay-Plus/">Website</a> ·
  <a href="https://github.com/selena-chease/AirPlay-Plus/releases/latest">Download</a> ·
  <a href="GUIDE.md">Guide</a>
</p>

## Overview

AirPlay accepts only a few video formats. AirPlay Plus checks every file you open, plays compatible ones right away and prepares the rest with FFmpeg and your Mac’s hardware encoder. Whenever possible the picture is copied without re-encoding, so nothing is lost.

## Features

- **Lossless repackaging:** H.264 and HEVC video in MKV, AVI, MTS, TS and more is copied, not re-encoded
- **Hardware encoding:** other formats are converted with VideoToolbox, including 10-bit HEVC
- **Surround sound:** keeps AAC, AC-3, E-AC-3 and ALAC, and converts DTS, TrueHD, FLAC, Opus and MP3
- **Subtitles:** keeps embedded text subtitles and adds external `.srt`, `.vtt`, `.ass` and `.ssa` files
- **Instant mode:** starts within seconds and converts the rest while the video plays
- **Prepared copies:** a video you have watched before opens straight away, within a storage limit you set
- **Picks up where you left off:** remembers the position in each video, and can go on with the next video in the folder
- **Reconnects:** if the AirPlay connection drops while a video plays, tries to get it back after 5, 10 and 15 seconds
- **Player:** playlists, loop, speeds from 0.5× to 2×, audio track selection and an AirPlay picker

## Screenshots

### Player

![Video playing with the control bar](Screenshots/player.png)

### Open a video

![Empty window waiting for a video](Screenshots/empty.png)

### Automatic conversion

![Conversion progress for an incompatible video](Screenshots/converting.png)

### Settings

![Playback and conversion settings](Screenshots/settings.png)

## Requirements

- macOS 15 or later
- [FFmpeg](https://ffmpeg.org) for anything other than AirPlay-ready MP4 and MOV files (`brew install ffmpeg`)
- Xcode Command Line Tools, only to build from source (`xcode-select --install`)

## Installation

### Download

1. Download the app from the [latest release](https://github.com/selena-chease/AirPlay-Plus/releases/latest) and unzip it.
2. Move AirPlay Plus to your Applications folder and open it.

If macOS blocks the app, open **System Settings → Privacy & Security** and choose **Open Anyway**. Only do this if you trust the download. Packaged releases can be older than the source.

### Build from source

```sh
git clone https://github.com/selena-chease/AirPlay-Plus.git
cd AirPlay-Plus
./build.sh
open "AirPlay Plus.app"
```

## Supported formats

| Source | What happens |
| --- | --- |
| MP4, MOV, M4V and 3GP with compatible video and audio | Plays directly |
| H.264 or HEVC in MKV, AVI, MTS, TS and others | Repackaged without re-encoding |
| VP9, AV1, Xvid, MPEG-2, WMV, ProRes and others | Converted with the hardware encoder |
| Text subtitles | Kept, without their styling |
| Image subtitles (PGS, VobSub) | Not supported |

The [guide](GUIDE.md#how-files-are-handled) has the full list of formats and conversion rules.

## Keyboard shortcuts

| Keys | Action |
| --- | --- |
| `Space` | Play or pause |
| `←` `→` | Skip back or forward |
| `↑` `↓` | Volume |
| `M` | Mute |
| `⌘←` `⌘→` | Previous or next video |
| `⌘L` | Loop |
| `⌘O` | Open videos |
| `⇧⌘S` | Add subtitle files |
| `⇧⌘W` | Close the video |
| Double-click | Full screen |

## Privacy and security

- No accounts, no telemetry and no requests to the internet.
- Instant mode streams to your AirPlay device over the local network from a small server inside the app. It uses an unguessable address and stops when you close the video.
- FFmpeg is limited to local files, and quitting the app or canceling a video stops it immediately.
- Playback positions stay on your Mac, without file names, and can be turned off in Settings.
- Your original videos and subtitle files are never changed.
- The app is not sandboxed, so that it can run your copy of FFmpeg.

## Development

`build.sh` compiles the sources in `Sources/`, generates the icon, adds `Resources/Info.plist`, signs the app ad-hoc and copies `AirPlay Plus.app` into the project folder.

Run all tests, or one group:

```sh
./Scripts/test_core.sh
./Scripts/test_core.sh formats   # core, formats, workflow, player, resume, reconnect, failures, instant, subtitles-prepared, subtitles-instant
```

The source files are described under [Architecture](GUIDE.md#architecture).

## Documentation

- [Guide](GUIDE.md): formats, conversion modes, cache, settings, AirPlay reconnection and architecture
- [Changelog](CHANGELOG.md): what changed in each version

## Pricing and support

AirPlay Plus costs **$5**, one time. The **Plus bundle** has all five apps for **$15**.

**[Buy or support on Buy Me a Coffee](https://buymeacoffee.com/waikiki.com)**

Found a problem or have an idea? [Open an issue](https://github.com/selena-chease/AirPlay-Plus/issues).

## More Plus apps

| App | Description |
| --- | --- |
| [Launchpad Plus](https://selena-chease.github.io/Launchpad-Plus/) | A customizable replacement for Launchpad |
| [Finder Plus](https://selena-chease.github.io/Finder-Plus/) | A file manager with tabs, panes and disk cleanup |
| [Clipboard Plus](https://selena-chease.github.io/Clipboard-Plus/) | A clipboard history with search, boards and sync |
| [Finance Plus](https://selena-chease.github.io/Finance-Plus/) | Investments, savings and spending in one place |

## License

Development and testing are free; personal and commercial use needs a purchased license. See [LICENSE.md](LICENSE.md).

---

AirPlay Plus is an independent project, not affiliated with or endorsed by Apple.
