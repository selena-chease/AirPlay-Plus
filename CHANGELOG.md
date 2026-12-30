# Changelog

## Unreleased

### Fixed

- **Broken instant conversion:** if a conversion failed while the video played, sound and picture went on behind the error message. Playback now stops.
- **Play Original on This Mac:** after a failed instant conversion, the original could only be played as far as the conversion had come. The whole video is now available. A conversion that fails just before playback starts is also reported now.
- **Play on This Mac:** pressing it while a broken AirPlay connection was being reopened could restart the video from the beginning and leave the position slider and skip buttons without effect.
- **Too little disk space:** a video that should be copied without re-encoding was silently re-encoded, losing quality and filling the disk further. The app now says that there isn't enough space, also when the disk fills up during a conversion and on the first instant stream after installation.
- **Quitting during a conversion:** the next conversion attempt could start while the app was quitting, and go on without it.
- **Closing an instant stream:** connections that a player had left open now end with the stream.
- **Previous Video** did nothing after an error if more than 3 seconds had been played.
- **Controls** stayed visible when the pointer left the window straight from the control bar, and the pointer could be hidden while outside the window.
- **App icon:** with any icon but Classic, macOS logged an error report for the app at launch.

### Performance

- The window and the menu bar were updated four times a second during playback, and more often while converting. Now only the position bar is.
- Subtitles of instant streams are read once instead of for every 4-second piece. In a two-hour sample this took a piece from 16 ms to 2 ms.
- Opening a video on a sleeping or disconnected drive no longer blocks the window during the first check of the file.
- Applying a chosen app icon, which happens at every launch, takes about a quarter of the time.

### Development

- New test group `failures` covers failed conversions, reopening a broken connection, a full disk and quitting.

## 1.1.0

- Remember the playback position of each video
- Continue with the next video in the folder
- Try to restore a lost AirPlay connection after 5, 10 and 15 seconds
- Require macOS 15 or later
