<p align="center">
  <img src="Screenshots/app-icon.png" width="128" height="128" alt="AirPlay Plus Icon">
</p>

<h1 align="center">AirPlay Plus</h1>

<p align="center">
  A native macOS video player built with SwiftUI &amp; AVKit that sends almost any video file to an Apple TV or AirPlay display in high quality.
</p>

<p align="center">
  <a href="https://selena-chease.github.io/AirPlay-Plus/">Website &amp; Tour</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#requirements">Requirements</a> ·
  <a href="#build--run">Build &amp; Run</a> ·
  <a href="#how-files-are-handled">Format Handling</a> ·
  <a href="#controls--shortcuts">Shortcuts</a> ·
  <a href="#architecture">Architecture</a>
</p>

<p align="center">
  <a href="https://buymeacoffee.com/waikiki.com">☕ Support this project on Buy Me a Coffee</a>
</p>

---

## Overview

Apple's AirPlay protocol only accepts a strict subset of MP4/MOV containers and codecs. **AirPlay Plus** inspects every file you drop or open, plays compatible files immediately, and automatically prepares incompatible containers or codecs using **FFmpeg** and macOS **VideoToolbox** hardware acceleration—copying video streams bit-for-bit whenever possible.

- **Zero-loss remuxing** for H.264 and HEVC inside MKV, AVI, MTS, TS, and more
- **Hardware VideoToolbox encoding** (H.264 up to 1080p, HEVC above, 10-bit Main10 HEVC for 10-bit sources)
- **Surround & multi-track audio**: preserves AAC, AC-3, E-AC-3, and ALAC; transcodes DTS, TrueHD, FLAC, Opus, and MP3 to 256 kbps stereo AAC or 640 kbps 5.1 E-AC-3
- **Text subtitles**: keeps all embedded SRT, ASS, SSA, WebVTT, and `mov_text` tracks in both conversion modes, and adds external `.srt`, `.vtt`, `.ass` and `.ssa` files while a video plays
- **Instant replay cache**: SHA-256 keyed prepared cache with configurable size limit and LRU eviction
- **Clean floating UI**: auto-hiding glass control bar, AirPlay route picker, playback speed (`0.5×`–`2×`), playlists, and loop mode

## Screenshots

### Player
Playback controls with position, volume, skip, playback options, AirPlay and full screen.

![AirPlay Plus Player](Screenshots/player.png)

### Open a Video
Drop a video onto the window or choose **Open Video…**.

![AirPlay Plus Empty Window](Screenshots/empty.png)

### Automatic Conversion
Files that AirPlay devices can't play are converted first, with progress shown. In instant mode they start playing within seconds instead.

![AirPlay Plus Converting a Video](Screenshots/converting.png)

### Settings
Choose autoplay, skip length, one of six app icons, whether to convert first or play right away, re-encoding quality and how much space prepared videos may use.

![AirPlay Plus Settings](Screenshots/settings.png)

## Requirements

- **macOS 14+** (Sonoma or later)
- **Xcode Command Line Tools** (`swiftc`, `iconutil`, `codesign`) — no Xcode project required (`xcode-select --install`)
- **[FFmpeg](https://ffmpeg.org)** for anything other than AirPlay-ready MP4/MOV files:
  ```sh
  brew install ffmpeg
  ```
  AirPlay Plus automatically searches `/opt/homebrew/bin`, `/usr/local/bin`, and your `PATH`.

## Build & Run

```sh
./build.sh
open "AirPlay Plus.app"
```

`build.sh` compiles `Sources/*.swift` with `swiftc -O` (Swift 5 language mode, targeting macOS 14.0), generates `AppIcon.icns` from `Scripts/make_icon.swift`, bundles `Resources/Info.plist`, strips extended attributes, ad-hoc signs the app with hardened runtime in a clean staging directory, and copies `AirPlay Plus.app` into the project root.

The app is intentionally **not sandboxed** so it can locate and execute your Homebrew `ffmpeg` and `ffprobe` binaries.

### Running Tests

Run the full regression suite or a specific test group:

```sh
./Scripts/test_core.sh
./Scripts/test_core.sh formats   # groups: core, formats, workflow, player, instant, subtitles-prepared, subtitles-instant
```

## How Files Are Handled

AirPlay Plus inspects each file using `AVURLAsset` (and `ffprobe` when needed) before deciding how to play it:

| Source | What happens |
| --- | --- |
| MP4 / MOV / M4V / 3GP with `avc1`, `avc3`, `hvc1`, or `dvh1` and Apple-supported audio | **Direct Play** — passed straight to `AVPlayer` with zero conversion |
| H.264 (`yuv420p` / `yuvj420p`) or HEVC (8-bit or `yuv420p10le`) in MKV, AVI, MTS, TS… | **Repackaged as MP4** (`-c:v copy`). The picture is not re-encoded |
| VP9, AV1, Xvid, MPEG-2, WMV, ProRes, 10-bit H.264… | **Hardware re-encoded** via VideoToolbox: H.264 up to 1080p, HEVC above, 10-bit `p010le` HEVC for 10-bit sources |
| AAC, AC-3, E-AC-3, ALAC audio | **Copied** untouched across all audio tracks |
| DTS, TrueHD, FLAC, Opus, MP3… | **Transcoded**: 256 kbps AAC for stereo, 640 kbps 5.1 E-AC-3 for surround (`>2` channels) |
| SRT, ASS, SSA, WebVTT, `mov_text` subtitles | **Kept** as `mov_text` tracks, or as WebVTT tracks in instant mode. Styling such as ASS positions and colours is lost |
| External `.srt`, `.vtt`, `.ass`, `.ssa` files | **Added** as a track of the video, so AirPlay devices show them too. See [External subtitles](#external-subtitles) |
| PGS, VobSub (image subtitles) | Not supported (skipped) |

### Supported Extensions

`mp4`, `m4v`, `mov`, `qt`, `3gp`, `3g2`, `mkv`, `webm`, `avi`, `divx`, `ts`, `mts`, `m2ts`, `m2t`, `mpg`, `mpeg`, `mpe`, `vob`, `wmv`, `asf`, `flv`, `f4v`, `ogv`, `ogm`, `mxf`, `dv`, `rm`, `rmvb`.

## Conversion modes

Choose in **Settings → Conversion → When a video needs converting**.

| Mode | What happens |
| --- | --- |
| Convert first, then play (default) | Playback starts once the whole video has been converted. The prepared copy is kept, so the same video opens straight away next time |
| Play right away (instant) | Playback starts within seconds and the rest is converted while the video plays |

In instant mode you can skip ahead as far as the video has been converted; the player shows how far that is. The converted video is deleted when you close it. A video that already has a prepared copy plays from that copy in either mode.

Instant mode streams the video from a small server inside the app, on a random port and an unguessable address, which stops when the video is closed. Your AirPlay device fetches the stream from your Mac over the local network, so if the macOS firewall asks whether AirPlay Plus may accept incoming connections, allow it.

Prepared copies are kept in `~/Library/Caches/AirPlayPlus/Prepared`; the least recently played are removed when they exceed the limit in Settings (20 GB by default).

### Encoding & Quality Presets

In **Settings → Conversion → Quality when re-encoding**:

- **Best** *(default)*: `-q:v 70` on Apple Silicon; `8` bits-per-pixel bitrate (minimum 3 Mbps) on Intel
- **Balanced (smaller files)**: `-q:v 55` on Apple Silicon; `4` bits-per-pixel bitrate (minimum 3 Mbps) on Intel

All re-encodes apply `bwdif=deint=interlaced` (deinterlacing only interlaced frames) and `scale=trunc(iw/2)*2:trunc(ih/2)*2` for encoder compatibility, and write the source filename as `-metadata title=...` so AirPlay receivers display the movie title instead of a cache hash. If a damaged or unusual stream fails to repackage with `-c:v copy`, AirPlay Plus automatically retries with `forceEncode: true`.

If your Mac can decode the original file locally while FFmpeg is missing or while preparation is running, you can click **Play Original on This Mac** at any time.

## Cache & Storage

Prepared copies are stored in:

```text
~/Library/Caches/AirPlayPlus/Prepared
```

- Cache keys are a SHA-256 hash of `v1|<source path>|<file size>|<modification timestamp>|<quality>`.
- When the cache exceeds the limit configured in **Settings → Prepared videos** (`5 GB`, `20 GB` default, `50 GB`, or `100 GB`), the least recently played files are evicted automatically (never deleting the currently playing file).
- Interrupted `.partial` files from crashes or force-quits are cleaned up on launch.

## Settings

Open Settings with `⌘,` (`SettingsView.swift`):

- **Playback**:
  - *Start playing when a video opens* (default: on)
  - *Skip buttons and arrow keys*: `5`, `10` (default), `15`, or `30` seconds
- **Conversion**:
  - *Quality when re-encoding*: `Best` (default) or `Balanced (smaller files)`
  - *FFmpeg*: displays detected binary path or the `brew install ffmpeg` command
- **Prepared videos**:
  - *Keep up to*: `5 GB`, `20 GB` (default), `50 GB`, or `100 GB`
  - *Using …*: displays current cache size with a **Clear** button

## Controls & Shortcuts

| Key / Control | Action |
| --- | --- |
| `Space` | Play / Pause |
| `←` / `→` | Skip back / forward (5–30 seconds, configured in Settings) |
| `↑` / `↓` | Volume up / down (5% steps) |
| `M` | Mute / Unmute |
| `⌘←` / `⌘→` | Previous / next video in playlist |
| `⌘L` | Toggle loop |
| `⌘O` | Open one or more videos |
| `⇧⌘S` | Add subtitle files to the current video |
| `⇧⌘W` | Close current video |
| `Double-click` | Toggle full screen |

Speed (`0.5×`, `0.75×`, `1×`, `1.25×`, `1.5×`, `2×`), audio track, subtitles, and loop are in the **gear menu**. The **AirPlay** route picker is next to it.

## External subtitles

While a video is open, choose **Add Subtitle File…** in the gear menu or the **Playback** menu (<kbd>⇧⌘S</kbd>), or drop subtitle files onto the window. You can add several and switch between them in the gear menu. The original video and subtitle files are never changed.

- The text encoding is detected, so older files in Windows-1250, ISO-8859-2, Windows-1251 and similar encodings work.
- A language code at the end of the name, as in `Movie.en.srt`, sets the track's language.
- In an instant stream the subtitles are added without converting again. For any other video, the app makes a temporary copy that includes them, without re-encoding. That takes as much free disk space as the video, and the copy is deleted when you close the video.
- This needs FFmpeg, even for videos that otherwise play without it.

## Architecture

| File | Responsibility |
| --- | --- |
| `Sources/AirPlayPlusApp.swift` | App entry point, hidden-titlebar window scene, `AppDelegate` lifecycle & `.partial` cleanup |
| `Sources/PlayerModel.swift` | `AVPlayer` state machine, playlist, track selection, AirPlay detection, sleep assertion |
| `Sources/MediaPreparer.swift` | `AVURLAsset` compatibility inspection, disk space check, `FFmpeg` orchestration & fallback |
| `Sources/Subtitles.swift` | Reads external subtitle files, and turns WebVTT into the subtitle tracks of an instant stream |
| `Sources/ConversionPlan.swift` | `ffprobe` JSON decoding and per-stream copy vs. VideoToolbox/audio/subtitle argument builder |
| `Sources/ConversionCache.swift` | SHA-256 cache addressing, `.partial` management, and LRU eviction |
| `Sources/FFmpeg.swift` | Binary discovery, async `Process` wrapper, progress parsing, and termination on quit |
| `Sources/RootView.swift` | Drag-and-drop shell and Empty / Preparing / Ready / Failure states |
| `Sources/PlayerView.swift` | Video surface, AirPlay overlay, auto-hiding glass control bar, and options menu |
| `Sources/PlayerSurface.swift` | `AVPlayerView` and `AVRoutePickerView` AppKit wrappers |
| `Sources/PlayerCommands.swift` | Menu bar commands and keyboard shortcuts |
| `Sources/SettingsView.swift` | Preferences UI and cache management |
| `Sources/Preferences.swift` | `UserDefaults` keys and default registration |

## Security & Privacy

- **100% local**: No telemetry, accounts, or network requests.
- **Hardened FFmpeg invocation**: All `ffmpeg` and `ffprobe` calls pass `-nostdin`, `-protocol_whitelist file,pipe`, and explicit `file:` path prefixes.
- **Clean cancellation**: Canceling a video or quitting the app terminates any running `ffmpeg` child process immediately.
