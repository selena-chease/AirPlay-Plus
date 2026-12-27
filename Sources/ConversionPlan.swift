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

        enum CodingKeys: String, CodingKey {
            case index, width, height, channels, disposition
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

/// Decides, stream by stream, what can be copied untouched into an MP4 that
/// Apple devices play, and what has to be re-encoded.
struct ConversionPlan {
    enum Video: Equatable { case copyH264, copyHEVC, encodeH264, encodeHEVC, encodeHEVC10 }
    enum Audio: Equatable { case copy, stereoAAC, surroundEAC3 }

    var videoIndex: Int
    var video: Video
    var audio: [(index: Int, action: Audio)]
    var subtitles: [Int]
    var duration: Double?
    var quality: ConversionQuality
    var pixels: Int

    var copiesVideo: Bool { video == .copyH264 || video == .copyHEVC }

    private static let copyableAudio: Set<String> = ["aac", "ac3", "eac3", "alac"]
    private static let textSubtitles: Set<String> = ["subrip", "srt", "ass", "ssa", "webvtt", "mov_text", "text"]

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
            if Self.copyableAudio.contains(track.codecName ?? "") { return (track.index, .copy) }
            return (track.index, (track.channels ?? 2) > 2 ? .surroundEAC3 : .stereoAAC)
        }
        subtitles = forceEncode ? [] : probe.streams.filter {
            $0.codecType == "subtitle" && Self.textSubtitles.contains($0.codecName ?? "")
        }.map(\.index)
        duration = probe.format?.duration.flatMap(Double.init)
        pixels = width * height
        self.quality = quality
    }

    func arguments(source: URL, destination: URL) -> [String] {
        var args = ["-nostdin", "-v", "error", "-nostats", "-progress", "pipe:1", "-y",
                    "-protocol_whitelist", "file,pipe", "-fflags", "+genpts",
                    "-i", "file:" + source.path, "-map_chapters", "-1", "-dn",
                    "-map", "0:\(videoIndex)"]
        switch video {
        case .copyH264: args += ["-c:v", "copy"]
        case .copyHEVC: args += ["-c:v", "copy", "-tag:v", "hvc1"]
        case .encodeH264: args += encoder("h264_videotoolbox", ["-profile:v", "high", "-pix_fmt", "yuv420p"])
        case .encodeHEVC: args += encoder("hevc_videotoolbox", ["-tag:v", "hvc1", "-pix_fmt", "yuv420p"])
        case .encodeHEVC10: args += encoder("hevc_videotoolbox", ["-tag:v", "hvc1", "-profile:v", "main10", "-pix_fmt", "p010le"])
        }
        for (output, track) in audio.enumerated() {
            args += ["-map", "0:\(track.index)"]
            switch track.action {
            case .copy: args += ["-c:a:\(output)", "copy"]
            case .stereoAAC: args += ["-c:a:\(output)", "aac", "-b:a:\(output)", "256k"]
            case .surroundEAC3: args += ["-c:a:\(output)", "eac3", "-b:a:\(output)", "640k", "-ac:a:\(output)", "6"]
            }
        }
        for index in subtitles { args += ["-map", "0:\(index)"] }
        if !subtitles.isEmpty { args += ["-c:s", "mov_text"] }
        // The receiver shows this instead of the cached file's name.
        args += ["-metadata", "title=" + source.deletingPathExtension().lastPathComponent]
        return args + ["-f", "mp4", "file:" + destination.path]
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
