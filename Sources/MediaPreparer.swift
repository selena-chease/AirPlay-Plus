import AVFoundation
import UniformTypeIdentifiers

enum VideoTypes {
    static let extensions: Set<String> = [
        "mp4", "m4v", "mov", "qt", "3gp", "3g2", "mkv", "webm", "avi", "divx", "ts", "mts", "m2ts", "m2t",
        "mpg", "mpeg", "mpe", "vob", "wmv", "asf", "flv", "f4v", "ogv", "ogm", "mxf", "dv", "rm", "rmvb",
    ]
    static func isVideo(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }
    /// The video that follows `url` in its folder, in the order Finder sorts names.
    static func next(after url: URL) -> URL? {
        let folder = url.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder,
                                                                  includingPropertiesForKeys: [.isRegularFileKey],
                                                                  options: .skipsHiddenFiles)) ?? []
        return files.filter { file in
            isVideo(file) && (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                && url.lastPathComponent.localizedStandardCompare(file.lastPathComponent) == .orderedAscending
        }
        .min { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        // The listing resolves links in the path, which would make it look like another file.
        .map { folder.appendingPathComponent($0.lastPathComponent) }
    }
    static var contentTypes: [UTType] {
        [.movie] + extensions.sorted().compactMap { UTType(filenameExtension: $0) }
    }
}

/// Turns any supported file into something AVPlayer can play *and* send over AirPlay.
enum MediaPreparer {
    struct Compatibility {
        /// Safe to hand to AVPlayer and an AirPlay receiver as is.
        var airPlayReady: Bool
        /// This Mac can play it, although an AirPlay receiver might not.
        var playableHere: Bool
    }

    private static let nativeContainers: Set<String> = ["mp4", "m4v", "mov", "qt", "3gp", "3g2"]
    private static let airPlayVideo: Set<String> = ["avc1", "avc3", "hvc1", "dvh1"]
    private static let unsupportedAudio: Set<String> = ["Opus", "fLaC", "dtsc", "dtsh", "dtsl", "dtse", "mlpa"]

    static func inspect(_ url: URL) async -> Compatibility {
        let asset = AVURLAsset(url: url)
        guard let playable = try? await asset.load(.isPlayable), playable,
              let tracks = try? await asset.load(.tracks) else {
            return Compatibility(airPlayReady: false, playableHere: false)
        }
        var hasVideo = false, hasAudio = false, videoPlayable = true
        var ready = nativeContainers.contains(url.pathExtension.lowercased())
        for track in tracks where track.mediaType == .video || track.mediaType == .audio {
            let formats = (try? await track.load(.formatDescriptions)) ?? []
            let codes = formats.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) }
            if track.mediaType == .video {
                hasVideo = true
                if (try? await track.load(.isPlayable)) != true { videoPlayable = false }
                if !codes.allSatisfy(airPlayVideo.contains) { ready = false }
            } else {
                hasAudio = true
                if codes.contains(where: unsupportedAudio.contains) { ready = false }
            }
        }
        // AVFoundation silently leaves out sound it can't read, such as MP3 in an MP4.
        if ready, !hasAudio, let probe = try? await FFmpeg.locate()?.probe(url),
           probe.streams.contains(where: { $0.codecType == "audio" }) {
            ready = false
        }
        let playableHere = hasVideo && videoPlayable
        return Compatibility(airPlayReady: ready && playableHere, playableHere: playableHere)
    }

    static func fourCC(_ code: FourCharCode) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, as: UTF8.self)
    }

    /// The copy prepared earlier, if it is still there.
    static func prepared(_ source: URL, quality: ConversionQuality, cache: ConversionCache = .shared) -> URL? {
        guard let destination = try? cache.destination(for: source, quality: quality),
              FileManager.default.fileExists(atPath: destination.path) else { return nil }
        cache.touch(destination)
        return destination
    }

    /// A repackaged copy is about as large as the original.
    static func checkSpace(for source: URL, in directory: URL) throws {
        let needed = Int64((try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        let volume = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // The first one includes what macOS can clear, but is 0 on some drives.
        let free = [volume?.volumeAvailableCapacityForImportantUsage, volume?.volumeAvailableCapacity.map(Int64.init)].compactMap { $0 }.max()
        if let free, free < needed { throw FFmpegError.noSpace }
    }

    /// Returns a playable MP4, reusing an earlier copy when there is one.
    static func convert(_ source: URL, quality: ConversionQuality, cache: ConversionCache = .shared,
                        update: @escaping @Sendable (_ copying: Bool, _ progress: Double?) -> Void) async throws -> URL {
        if let earlier = prepared(source, quality: quality, cache: cache) { return earlier }
        let destination = try cache.destination(for: source, quality: quality)
        guard let tools = FFmpeg.locate() else { throw FFmpegError.notInstalled }
        let probe = try await tools.probe(source)
        var failure: Error?
        for plan in try ConversionPlan.attempts(probe: probe, quality: quality) {
            do {
                try await attempt(plan, tools, source, destination, cache, update)
                return destination
            } catch where FFmpegError.isWorthRetrying(error) {
                failure = error
            }
        }
        throw failure ?? FFmpegError.failed("")
    }

    /// A copy of `source`, a file AVPlayer can play, with subtitle files added. Nothing is re-encoded.
    static func adding(_ subtitles: [ExternalSubtitle], to source: URL, title: String, in directory: URL) async throws -> URL {
        guard let tools = FFmpeg.locate() else { throw FFmpegError.notInstalled }
        try checkSpace(for: source, in: directory)
        let embedded = ConversionPlan.textSubtitles(in: try await tools.probe(source))
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Camera files can hold sound that only fits in a QuickTime movie.
        let type = ["mov", "qt"].contains(source.pathExtension.lowercased()) ? "mov" : "mp4"
        let result = folder.appendingPathComponent("video").appendingPathExtension(type)
        var args = ["-nostdin", "-v", "error", "-y", "-protocol_whitelist", "file,pipe", "-i", "file:" + source.path]
        for subtitle in subtitles { args += ["-i", "file:" + subtitle.file.path] }
        args += ["-dn", "-map", "0:V", "-map", "0:a?"]
        for track in embedded { args += ["-map", "0:\(track.index)"] }
        for input in subtitles.indices { args += ["-map", "\(input + 1):0"] }
        args += ["-c", "copy", "-c:s", "mov_text", "-strict", "unofficial"]
        let names = embedded.map { ($0.title, $0.language) } + subtitles.map { ($0.title, $0.language) }
        for (output, name) in names.enumerated() {
            if let title = name.0 { args += ["-metadata:s:s:\(output)", "title=" + title] }
            if let language = name.1 { args += ["-metadata:s:s:\(output)", "language=" + language] }
        }
        args += ["-metadata", "title=" + title, "-f", type, "file:" + result.path]
        do {
            try await tools.run(args, in: folder)
            guard await inspect(result).playableHere else { throw FFmpegError.failed("The subtitles couldn’t be added to this video.") }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return result
    }

    private static func attempt(_ plan: ConversionPlan, _ tools: FFmpeg, _ source: URL, _ destination: URL,
                                _ cache: ConversionCache,
                                _ update: @escaping @Sendable (Bool, Double?) -> Void) async throws {
        let partial = try cache.newPartialFile()
        defer { try? FileManager.default.removeItem(at: partial) }
        if plan.copiesVideo { try checkSpace(for: source, in: cache.directory) }
        update(plan.copiesVideo, plan.duration == nil ? nil : 0)
        try await tools.convert(source, to: partial, plan: plan) { update(plan.copiesVideo, $0) }
        // AVFoundation identifies files by extension, so check the result under its final name.
        try FileManager.default.moveItem(at: partial, to: destination)
        guard await inspect(destination).playableHere else {
            try? FileManager.default.removeItem(at: destination)
            throw FFmpegError.failed("The prepared video couldn’t be played.")
        }
    }
}
