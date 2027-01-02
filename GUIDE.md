# AirPlay Plus Guide

How videos are inspected, converted, cached and streamed. For an introduction, see the [README](README.md).

- [How files are handled](#how-files-are-handled)
- [Conversion modes](#conversion-modes)
- [Cache and storage](#cache-and-storage)
- [Settings](#settings)
- [Continuing where you left off](#continuing-where-you-left-off)
- [AirPlay connection](#airplay-connection)
- [External subtitles](#external-subtitles)
- [Architecture](#architecture)

## How files are handled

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

### Supported extensions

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

### Encoding and quality presets

In **Settings → Conversion → Quality when re-encoding**:

- **Best** *(default)*: `-q:v 70` on Apple Silicon; `8` bits-per-pixel bitrate (minimum 3 Mbps) on Intel
- **Balanced (smaller files)**: `-q:v 55` on Apple Silicon; `4` bits-per-pixel bitrate (minimum 3 Mbps) on Intel

All re-encodes apply `bwdif=deint=interlaced` (deinterlacing only interlaced frames) and `scale=trunc(iw/2)*2:trunc(ih/2)*2` for encoder compatibility, and write the source filename as `-metadata title=...` so AirPlay receivers display the movie title instead of a cache hash. If a damaged or unusual stream fails to repackage with `-c:v copy`, AirPlay Plus automatically retries with `forceEncode: true`. Too little disk space is reported instead of being retried: a repackaged copy needs about as much free space as the original.

If your Mac can decode the original file locally while FFmpeg is missing or while preparation is running, you can click **Play Original on This Mac** at any time. The same button is offered when a conversion fails.

## Cache and storage

Prepared copies are stored in:

```text
~/Library/Caches/AirPlayPlus/Prepared
```

- Cache keys are a SHA-256 hash of `v1|<source path>|<file size>|<modification timestamp>|<quality>`.
- When the cache exceeds the limit configured in **Settings → Conversion → Prepared videos** (`5 GB`, `20 GB` default, `50 GB`, or `100 GB`), the least recently played files are evicted automatically (never deleting the currently playing file).
- Interrupted `.partial` files from crashes or force-quits are cleaned up on launch.

## Settings

Open Settings with `⌘,` (`SettingsView.swift`):

- **Playback**:
  - *Start playing when a video opens* (default: on)
  - *Remember playback position* (default: on). Turning it off forgets all saved positions
  - *Continue with the next video in the folder* (default: off)
  - *Skip buttons and arrow keys*: `5`, `10` (default), `15`, or `30` seconds
- **Conversion**:
  - *When a video needs converting*: see [Conversion modes](#conversion-modes)
  - *Quality when re-encoding*: `Best` (default) or `Balanced (smaller files)`
  - *FFmpeg*: displays detected binary path or the `brew install ffmpeg` command
- **Conversion → Prepared videos**:
  - *Keep up to*: `5 GB`, `20 GB` (default), `50 GB`, or `100 GB`
  - *Using …*: displays current cache size with a **Clear** button
- **Appearance**:
  - *Accent color*: the system color (default), a ready-made color or one of your own
  - *App icon*: six icons
- **Support**: links to GitHub and Buy Me a Coffee

## Continuing where you left off

With *Remember playback position* on, a video you open again continues where you left it.

- The position is saved every few seconds, on pause, and when you close the video or quit. The first 10 seconds aren't remembered, and a video is forgotten near its end (the last 3%, at least 15 seconds).
- To start again from the beginning, press <kbd>⌘←</kbd>.
- In instant mode the saved position may not be converted yet. The player then waits until it is, and shows how far the conversion has come. **Start Over** plays from the beginning instead.
- Positions are kept for the 500 most recent videos in `~/Library/Application Support/AirPlayPlus/positions.json`. Videos are identified by a hash of their path, size and modification date, so the file contains no names, and an edited or moved video starts from the beginning.

With *Continue with the next video in the folder* on, the next video starts when the last one in the playlist ends. Files are taken in the order Finder sorts names, so episode 2 comes before episode 10, and playback stops after the last one. A video that needs converting is converted first, according to the conversion mode. Loop takes precedence. macOS may ask once whether the app may access the folder.

## AirPlay connection

If the connection to the AirPlay device is lost while a video plays, the player pauses and tries to return to the same device 5, 10 and 15 seconds after the loss. When it succeeds, the video continues where it was. If it doesn't, the video stays paused: choose the device again, or press Play to watch on the Mac. **Play on This Mac** stops waiting at any time.

Choosing another device in the player's AirPlay menu, pausing, or closing the video doesn't count as a loss. macOS doesn't say why a connection ended, so turning the device off, or switching away from it outside the app, looks like a loss too.

The app asks macOS to use the device you chose again. It can't choose one itself, because macOS has no public way for apps to do that. For the same reason the app can't remember the device after you quit, so choose it again the next time.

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
| `Sources/PlayerModel.swift` | `AVPlayer` state machine, playlist, playback clock, track selection, AirPlay detection and reconnection, sleep assertion |
| `Sources/MediaPreparer.swift` | `AVURLAsset` compatibility inspection, disk space check, `FFmpeg` orchestration & fallback |
| `Sources/Subtitles.swift` | Reads external subtitle files, and turns WebVTT into the subtitle tracks of an instant stream |
| `Sources/InstantStream.swift` | Converts a video into a stream that plays while it grows, and deletes it afterwards |
| `Sources/StreamServer.swift` | Local HTTP server for instant streams |
| `Sources/ConversionPlan.swift` | `ffprobe` JSON decoding and per-stream copy vs. VideoToolbox/audio/subtitle argument builder |
| `Sources/ConversionCache.swift` | SHA-256 cache addressing, `.partial` management, and LRU eviction |
| `Sources/FFmpeg.swift` | Binary discovery, async `Process` wrapper, progress parsing, and termination on quit |
| `Sources/RootView.swift` | Drag-and-drop shell and Empty / Preparing / Ready / Failure states |
| `Sources/PlayerView.swift` | Video surface, AirPlay overlay, auto-hiding glass control bar, and options menu |
| `Sources/PlayerSurface.swift` | `AVPlayerView` and `AVRoutePickerView` AppKit wrappers |
| `Sources/PlayerCommands.swift` | Menu bar commands and keyboard shortcuts |
| `Sources/SettingsView.swift` | Preferences UI and cache management |
| `Sources/SettingsKit.swift` | Look of the Settings window, the same file in Launchpad Plus and Clipboard Plus |
| `Sources/PlaybackPositions.swift` | Saved positions of videos |
| `Sources/Reconnector.swift` | Timing of the attempts to restore a lost AirPlay connection |
| `Sources/Preferences.swift` | `UserDefaults` keys and default registration |
