import Foundation
import UniformTypeIdentifiers

enum SubtitleTypes {
    static let extensions: Set<String> = ["srt", "vtt", "ass", "ssa"]
    static func isSubtitle(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }
    static var contentTypes: [UTType] { extensions.sorted().compactMap { UTType(filenameExtension: $0) } }
}

/// A subtitle file the user picked, converted to WebVTT.
struct ExternalSubtitle {
    var title: String
    var language: String?
    /// The WebVTT copy.
    var file: URL

    /// Reads `source` in whatever text encoding it uses and writes a WebVTT copy into `directory`.
    static func load(_ source: URL, into directory: URL) async throws -> ExternalSubtitle {
        guard let tools = FFmpeg.locate() else { throw FFmpegError.notInstalled }
        let name = source.lastPathComponent
        guard let data = try? Data(contentsOf: source) else { throw FFmpegError.failed("“\(name)” can’t be read.") }
        let id = UUID().uuidString
        let plain = directory.appendingPathComponent(id).appendingPathExtension(source.pathExtension.lowercased())
        let file = directory.appendingPathComponent("\(id)-converted.vtt")
        defer { try? FileManager.default.removeItem(at: plain) }
        do {
            guard let text = decode(data) else { throw FFmpegError.failed("") }
            try Data(text.utf8).write(to: plain)
            try await tools.run(["-nostdin", "-v", "error", "-y", "-protocol_whitelist", "file,pipe",
                                 "-i", "file:" + plain.path, "-map", "0:s:0", "-f", "webvtt", "file:" + file.path], in: directory)
            guard try !WebVTT.cues(in: String(contentsOf: file, encoding: .utf8)).isEmpty else { throw FFmpegError.failed("") }
        } catch where !(error is CancellationError) {
            try? FileManager.default.removeItem(at: file)
            throw FFmpegError.failed("“\(name)” doesn’t contain subtitles that can be read.")
        }
        return ExternalSubtitle(title: source.deletingPathExtension().lastPathComponent, language: language(of: source), file: file)
    }

    /// Older subtitle files are often in a regional encoding such as Windows-1250.
    static func decode(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) {
            return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        }
        var text: NSString?
        let found = NSString.stringEncoding(for: data, encodingOptions: [.allowLossyKey: false],
                                            convertedString: &text, usedLossyConversion: nil)
        return found == 0 ? nil : text as String?
    }

    /// "Movie.hu.srt" and "Movie.hun.srt" are Hungarian. Returns a three-letter code, which MP4 needs.
    static func language(of url: URL) -> String? {
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: ".")
        guard parts.count > 1, let last = parts.last?.lowercased(), (2...3).contains(last.count) else { return nil }
        let code = Locale.LanguageCode(last)
        // Every language with a two-letter code; other three-letter codes are too often plain words.
        guard code.isISOLanguage, code.identifier(.alpha2) != nil else { return nil }
        return code.identifier(.alpha3)
    }
}

enum WebVTT {
    struct Cue: Equatable {
        var start: Double
        var end: Double
        /// The cue as written, starting with its timing line.
        var text: String
    }

    static func cues(in text: String) -> [Cue] {
        text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n").compactMap { block in
            let lines = block.split(separator: "\n")
            guard let timing = lines.firstIndex(where: { $0.contains("-->") }), timing + 1 < lines.count else { return nil }
            let ends = lines[timing].components(separatedBy: "-->")
            guard ends.count == 2, let start = seconds(ends[0]),
                  let end = seconds(ends[1].trimmingCharacters(in: .whitespaces).prefix { $0 != " " }) else { return nil }
            return Cue(start: start, end: end, text: lines[timing...].joined(separator: "\n"))
        }
    }

    /// "01:02:03.500" or "02:03.500".
    static func seconds(_ time: some StringProtocol) -> Double? {
        let parts = time.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Double($0) }
        guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
        return parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
    }

    /// One piece of a stream. A cue that crosses into the next piece belongs to both.
    static func segment(_ cues: [Cue], from start: Double, to end: Double) -> String {
        (["WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:0"]
            + cues.filter { $0.start < end && $0.end > start }.map(\.text)).joined(separator: "\n\n") + "\n"
    }
}

/// The subtitles of an instant stream. FFmpeg writes the embedded ones as plain WebVTT files that grow
/// during the conversion; players get them cut into the same pieces as the picture.
final class StreamSubtitles: @unchecked Sendable {
    struct Track {
        var title: String?
        var language: String?
        var file: URL
    }

    static let master = "stream.m3u8"

    private let directory: URL
    private let lock = NSLock()
    private var tracks: [Track]
    /// Players ask for one piece at a time, and reading a whole film's subtitles for each is slow.
    private var parsed: [URL: (size: Int, cues: [WebVTT.Cue])] = [:]

    init(directory: URL, tracks: [Track]) { (self.directory, self.tracks) = (directory, tracks) }

    var isEmpty: Bool { lock.withLock { tracks.isEmpty } }
    func add(_ track: Track) { lock.withLock { tracks.append(track) } }

    /// The contents of a file that only exists on request, or nil for any other name.
    func contents(of name: String) -> Data? {
        let tracks = lock.withLock { self.tracks }
        guard !tracks.isEmpty else { return nil }
        if name == Self.master {
            return Data(Self.adding(tracks, to: read(Self.master)).utf8)
        }
        let parts = (name as NSString).deletingPathExtension.split(separator: "_")
        guard parts.first == "text", parts.count > 1, let index = Int(parts[1]), tracks.indices.contains(index),
              let picture = read("track_0.m3u8") else { return nil }
        if parts.count == 2, name.hasSuffix(".m3u8") { return Data(Self.playlist(index, picture: picture).utf8) }
        guard parts.count == 3, name.hasSuffix(".vtt"), let piece = Int(parts[2]) else { return nil }
        let lengths = Self.lengths(picture)
        guard lengths.indices.contains(piece) else { return nil }
        let start = lengths[..<piece].reduce(0, +)
        return Data(WebVTT.segment(cues(in: tracks[index].file), from: start, to: start + lengths[piece]).utf8)
    }

    /// The file only ever grows, so the same size means the same cues.
    private func cues(in file: URL) -> [WebVTT.Cue] {
        // FFmpeg creates the file with the first cue, so there may be none yet.
        guard let data = try? Data(contentsOf: file) else { return [] }
        if let known = lock.withLock({ parsed[file] }), known.size == data.count { return known.cues }
        let cues = WebVTT.cues(in: String(decoding: data, as: UTF8.self))
        lock.withLock { parsed[file] = (data.count, cues) }
        return cues
    }

    private func read(_ name: String) -> String? {
        try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }

    private static func lengths(_ playlist: String) -> [Double] {
        playlist.split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }
            .map { Double($0.dropFirst("#EXTINF:".count).prefix { $0 != "," }) ?? 0 }
    }

    /// Mirrors the picture's playlist, so both always cover the same time.
    static func playlist(_ index: Int, picture: String) -> String {
        var piece = 0
        return picture.split(separator: "\n").compactMap { line -> String? in
            if line.hasPrefix("#EXT-X-MAP") { return nil }
            if line.hasPrefix("#") { return String(line) }
            defer { piece += 1 }
            return "text_\(index)_\(piece).vtt"
        }.joined(separator: "\n") + "\n"
    }

    /// Lists the subtitles in the main playlist. A silent stream has none of its own, so it gets one.
    static func adding(_ tracks: [Track], to master: String?) -> String {
        var names: Set<String> = []
        let media = tracks.enumerated().map { index, track -> String in
            let language = track.language.flatMap { plainLanguage($0) }
            var title = (track.title ?? "").components(separatedBy: .controlCharacters).joined(separator: " ")
                .replacingOccurrences(of: "\"", with: "'").trimmingCharacters(in: .whitespaces)
            if title.isEmpty { title = language.flatMap(languageName) ?? "Subtitles" }
            // Names have to be unique.
            var name = title, copy = 2
            while !names.insert(name).inserted { name = "\(title) (\(copy))"; copy += 1 }
            return "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subtitles\",NAME=\"\(name)\","
                + (language.map { "LANGUAGE=\"\($0)\"," } ?? "")
                + "DEFAULT=NO,AUTOSELECT=YES,FORCED=NO,URI=\"text_\(index).m3u8\""
        }
        let master = master ?? "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-STREAM-INF:BANDWIDTH=8000000\ntrack_0.m3u8\n"
        var lines = master.components(separatedBy: "\n")
        let first = lines.firstIndex { $0.hasPrefix("#EXT-X-STREAM-INF:") } ?? lines.endIndex
        for index in lines.indices where lines[index].hasPrefix("#EXT-X-STREAM-INF:") { lines[index] += ",SUBTITLES=\"subtitles\"" }
        lines.insert(contentsOf: media, at: first)
        return lines.joined(separator: "\n")
    }

    /// What an untitled track is called in a playlist, which needs a name for every track.
    static func languageName(_ code: String) -> String? { Locale(identifier: "en").localizedString(forLanguageCode: code) }

    /// Anything but a plain language code would break a playlist.
    static func plainLanguage(_ code: String) -> String? {
        (2...3).contains(code.count) && code.allSatisfy { $0.isASCII && $0.isLetter } && code.lowercased() != "und"
            ? code.lowercased() : nil
    }
}
