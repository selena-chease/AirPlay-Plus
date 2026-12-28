import Foundation

/// The parts of `ffprobe -of json` the app uses.
struct MediaProbe: Decodable {
    struct Stream: Decodable {
        var index: Int
        var codecType: String?
        var codecName: String?
        var pixelFormat: String?
        var width: Int?
        var height: Int?
        var channels: Int?
        var disposition: [String: Int]?
        var tags: [String: String]?

        /// Containers differ in how they capitalise tag names.
        func tag(_ name: String) -> String? { tags?.first { $0.key.lowercased() == name }?.value }

        enum CodingKeys: String, CodingKey {
            case index, width, height, channels, disposition, tags
            case codecType = "codec_type", codecName = "codec_name", pixelFormat = "pix_fmt"
        }
    }
    struct Format: Decodable { var duration: String? }

    var streams: [Stream]
    var format: Format?
}

enum ConversionQuality: String, CaseIterable, Identifiable {
    case best, balanced
    var id: String { rawValue }
    var title: String { self == .best ? "Best" : "Balanced (smaller files)" }
}

enum ConversionMode: String, CaseIterable, Identifiable {
    /// Convert the whole file, then play the prepared copy.
    case standard
    /// Start playing straight away and convert while the video plays.
    case instant
    var id: String { rawValue }
    var title: String { self == .standard ? "Convert first, then play" : "Play right away (instant)" }
}

/// Decides, stream by stream, what can be copied untouched into an MP4 that
/// Apple devices play, and what has to be re-encoded.
struct ConversionPlan {
    enum Video: Equatable { case copyH264, copyHEVC, encodeH264, encodeHEVC, encodeHEVC10 }
    enum Audio: Equatable { case copy, stereoAAC, surroundEAC3 }
    struct Subtitle: Equatable { var index: Int; var title: String?; var language: String? }

    var videoIndex: Int
    var video: Video
    var audio: [(index: Int, action: Audio, language: String?)]
    var subtitles: [Subtitle]
    var duration: Double?
    var quality: ConversionQuality
    var pixels: Int

    var copiesVideo: Bool { video == .copyH264 || video == .copyHEVC }

    private static let copyableAudio: Set<String> = ["aac", "ac3", "eac3", "alac"]
    private static let textCodecs: Set<String> = ["subrip", "srt", "ass", "ssa", "webvtt", "mov_text", "text"]

    /// `forceEncode` is the fallback for damaged or unusual streams that can't be copied.
    init(probe: MediaProbe, quality: ConversionQuality = .best, forceEncode: Bool = false) throws {
        // Cover art is reported as a video stream, so skip it.
        guard let stream = probe.streams.first(where: {
            $0.codecType == "video" && $0.disposition?["attached_pic"] != 1
        }) else { throw FFmpegError.failed("This file doesn’t contain a video track.") }

        let format = stream.pixelFormat ?? ""
        let highDepth = ["p10", "p12", "p14", "p16", "p010"].contains { format.contains($0) }
        let width = stream.width ?? 0, height = stream.height ?? 0

        if !forceEncode, stream.codecName == "h264", ["yuv420p", "yuvj420p"].contains(format) {
            video = .copyH264
        } else if !forceEncode, stream.codecName == "hevc", ["yuv420p", "yuvj420p", "yuv420p10le"].contains(format) {
            video = .copyHEVC
        } else if highDepth {
            video = .encodeHEVC10
        } else {
            video = max(width, height) > 1920 ? .encodeHEVC : .encodeH264
        }

        videoIndex = stream.index
        audio = probe.streams.filter { $0.codecType == "audio" }.map { track in
            let language = track.tag("language")
            if Self.copyableAudio.contains(track.codecName ?? "") { return (track.index, .copy, language) }
            return (track.index, (track.channels ?? 2) > 2 ? .surroundEAC3 : .stereoAAC, language)
        }
        subtitles = Self.textSubtitles(in: probe)
        duration = probe.format?.duration.flatMap(Double.init)
        pixels = width * height
        self.quality = quality
    }

    static func textSubtitles(in probe: MediaProbe) -> [Subtitle] {
        probe.streams.filter { $0.codecType == "subtitle" && textCodecs.contains($0.codecName ?? "") }
            .map { Subtitle(index: $0.index, title: $0.tag("title") ?? $0.tag("name"), language: $0.tag("language")) }
    }

    /// What to try, in order. Some streams (old AVIs, damaged recordings) can't be repackaged as is,
    /// and damaged subtitles must not keep the video from playing.
    static func attempts(probe: MediaProbe, quality: ConversionQuality) throws -> [ConversionPlan] {
        var plans = [try ConversionPlan(probe: probe, quality: quality)]
        if plans[0].copiesVideo { plans.append(try ConversionPlan(probe: probe, quality: quality, forceEncode: true)) }
        return plans.flatMap { plan -> [ConversionPlan] in
            guard !plan.subtitles.isEmpty else { return [plan] }
            var bare = plan
            bare.subtitles = []
            return [plan, bare]
        }
    }

    /// Seconds of video in each piece of an instant stream.
    static let segmentLength = 4

    func arguments(source: URL, destination: URL) -> [String] {
        var args = ["-nostdin", "-v", "error", "-nostats", "-progress", "pipe:1", "-y"] + streams(source, keyframes: nil)
        for track in subtitles { args += ["-map", "0:\(track.index)"] }
        if !subtitles.isEmpty { args += ["-c:s", "mov_text"] }
        // The receiver shows this instead of the cached file's name.
        args += ["-metadata", "title=" + source.deletingPathExtension().lastPathComponent]
        return args + ["-f", "mp4", "file:" + destination.path]
    }

    /// Writes a stream that can be played while it grows, into FFmpeg's working directory.
    /// Each audio track becomes its own rendition so it stays selectable. Subtitles go to
    /// WebVTT files of their own, which `StreamSubtitles` turns into renditions.
    func streamArguments(source: URL) -> [String] {
        var renditions = [audio.isEmpty ? "v:0" : "v:0,agroup:audio"]
        for (output, track) in audio.enumerated() {
            var rendition = "a:\(output),agroup:audio,default:\(output == 0 ? "yes" : "no")"
            // Anything but a plain language code would break the rendition list.
            if let language = track.language, (2...3).contains(language.count),
               language.allSatisfy({ $0.isASCII && $0.isLetter }) {
                rendition += ",language:\(language.lowercased())"
            }
            renditions.append(rendition)
        }
        let args = ["-nostdin", "-v", "error", "-nostats", "-y"] + streams(source, keyframes: Self.segmentLength) + [
            "-f", "hls", "-hls_time", "\(Self.segmentLength)", "-hls_playlist_type", "event",
            "-hls_segment_type", "fmp4", "-hls_flags", "independent_segments+temp_file",
        ]
        // FFmpeg only numbers the files and lists the tracks when there is more than the picture.
        // Each cue is written out at once, so it is there when its part of the video is.
        let text = subtitles.enumerated().flatMap { output, track in
            ["-map", "0:\(track.index)", "-c:s", "webvtt", "-flush_packets", "1", "-f", "webvtt", Self.streamSubtitleFile(output)]
        }
        if audio.isEmpty {
            return args + ["-hls_fmp4_init_filename", "init_0.mp4", "-hls_segment_filename", "part_0_%05d.m4s", "track_0.m3u8"] + text
        }
        return args + [
            "-hls_fmp4_init_filename", "init_%v.mp4", "-hls_segment_filename", "part_%v_%05d.m4s",
            "-master_pl_name", "stream.m3u8", "-var_stream_map", renditions.joined(separator: " "),
            "track_%v.m3u8",
        ] + text
    }

    static func streamSubtitleFile(_ output: Int) -> String { "text_\(output).vtt" }
    /// The playlist a player opens.
    var streamPlaylist: String { audio.isEmpty ? "track_0.m3u8" : "stream.m3u8" }
    /// The playlists FFmpeg writes: one for the picture and one for each audio track.
    var streamTrackPlaylists: [String] { (0...audio.count).map { "track_\($0).m3u8" } }

    /// The input, and the picture and sound to take from it. A stream needs a keyframe at the start of every piece.
    private func streams(_ source: URL, keyframes: Int?) -> [String] {
        var args = ["-protocol_whitelist", "file,pipe", "-fflags", "+genpts",
                    "-i", "file:" + source.path, "-map_chapters", "-1", "-dn",
                    "-map", "0:\(videoIndex)"]
        let forced = keyframes.map { ["-force_key_frames", "expr:gte(t,n_forced*\($0))"] } ?? []
        switch video {
        case .copyH264: args += ["-c:v", "copy"]
        case .copyHEVC: args += ["-c:v", "copy", "-tag:v", "hvc1"]
        case .encodeH264: args += encoder("h264_videotoolbox", ["-profile:v", "high", "-pix_fmt", "yuv420p"]) + forced
        case .encodeHEVC: args += encoder("hevc_videotoolbox", ["-tag:v", "hvc1", "-pix_fmt", "yuv420p"]) + forced
        case .encodeHEVC10:
            args += encoder("hevc_videotoolbox", ["-tag:v", "hvc1", "-profile:v", "main10", "-pix_fmt", "p010le"]) + forced
        }
        for (output, track) in audio.enumerated() {
            args += ["-map", "0:\(track.index)"]
            switch track.action {
            case .copy: args += ["-c:a:\(output)", "copy"]
            case .stereoAAC: args += ["-c:a:\(output)", "aac", "-b:a:\(output)", "256k"]
            case .surroundEAC3: args += ["-c:a:\(output)", "eac3", "-b:a:\(output)", "640k", "-ac:a:\(output)", "6"]
            }
        }
        return args
    }

    private func encoder(_ name: String, _ options: [String]) -> [String] {
        // Deinterlace only frames flagged as interlaced; encoders need even dimensions.
        let filter = "bwdif=deint=interlaced,scale=trunc(iw/2)*2:trunc(ih/2)*2"
        #if arch(arm64)
        let rate = ["-q:v", quality == .best ? "70" : "55"]
        #else
        // Constant quality is only available on Apple silicon.
        let bitsPerPixel = quality == .best ? 8 : 4
        let rate = ["-b:v", "\(max(3_000_000, pixels * bitsPerPixel))"]
        #endif
        return ["-vf", filter, "-c:v", name, "-allow_sw", "1"] + rate + options
    }
}
