import AVFoundation
import Foundation

@main
struct CoreRegressionTests {
    static var checks = 0

    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String, line: Int = #line) rethrows {
        checks += 1
        guard try condition() else {
            fputs("FAILED (line \(line)): \(message)\n", stderr)
            exit(1)
        }
    }

    static func main() async throws {
        let stage = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let group = CommandLine.arguments[2]
        if group == "core" {
            try testPlanning()
            try testCache(stage)
            testHelpers()
        } else if let tools = FFmpeg.locate() {
            switch group {
            case "formats": try await testFormats(tools, stage)
            case "workflow": try await testWorkflow(tools, stage)
            case "player": try await testPlayer(tools, stage)
            default: expect(false, "unknown test group \(group)")
            }
        } else {
            print("SKIPPED \(group): FFmpeg isn't installed.")
            return
        }
        print("Passed \(group): \(checks) checks.")
    }

    static func plan(_ json: String, forceEncode: Bool = false) throws -> ConversionPlan {
        try ConversionPlan(probe: JSONDecoder().decode(MediaProbe.self, from: Data(json.utf8)), forceEncode: forceEncode)
    }

    static func testPlanning() throws {
        let movie = """
        {"streams":[
          {"index":0,"codec_type":"video","codec_name":"mjpeg","pix_fmt":"yuvj420p","disposition":{"attached_pic":1}},
          {"index":1,"codec_type":"video","codec_name":"hevc","pix_fmt":"yuv420p10le","width":3840,"height":2160},
          {"index":2,"codec_type":"audio","codec_name":"dts","channels":6},
          {"index":3,"codec_type":"audio","codec_name":"aac","channels":2},
          {"index":4,"codec_type":"audio","codec_name":"opus","channels":2},
          {"index":5,"codec_type":"subtitle","codec_name":"subrip"},
          {"index":6,"codec_type":"subtitle","codec_name":"hdmv_pgs_subtitle"}],
         "format":{"duration":"120.5"}}
        """
        let copy = try plan(movie)
        expect(copy.videoIndex == 1, "cover art must not be chosen as the video")
        expect(copy.video == .copyHEVC, "4K HDR HEVC must be copied")
        expect(copy.audio.map(\.action) == [.surroundEAC3, .copy, .stereoAAC], "audio actions")
        expect(copy.subtitles == [5], "only text subtitles can go in an MP4")
        expect(copy.duration == 120.5, "duration")
        let encode = try plan(movie, forceEncode: true)
        expect(encode.video == .encodeHEVC10 && encode.subtitles.isEmpty, "fallback keeps 10-bit colour")

        func video(_ codec: String, _ format: String, _ width: Int) throws -> ConversionPlan.Video {
            try plan(#"{"streams":[{"index":0,"codec_type":"video","codec_name":"\#(codec)","pix_fmt":"\#(format)","width":\#(width),"height":800}]}"#).video
        }
        try expect(try video("h264", "yuv420p", 1920) == .copyH264, "H.264 copy")
        try expect(try video("h264", "yuv420p10le", 1920) == .encodeHEVC10, "10-bit H.264 isn't supported by receivers")
        try expect(try video("mpeg4", "yuv420p", 720) == .encodeH264, "Xvid")
        try expect(try video("vp9", "yuv420p", 3840) == .encodeHEVC, "4K VP9")
        do {
            _ = try plan(#"{"streams":[{"index":0,"codec_type":"audio","codec_name":"aac"}]}"#)
            expect(false, "audio-only files must be rejected")
        } catch {}
    }

    static func testCache(_ stage: URL) throws {
        let cache = ConversionCache(directory: stage.appendingPathComponent("cache-test"))
        let source = stage.appendingPathComponent("source.mkv")
        try Data(count: 10).write(to: source)
        let first = try cache.destination(for: source, quality: .best)
        try expect(try cache.destination(for: source, quality: .best) == first, "stable name")
        try expect(try cache.destination(for: source, quality: .balanced) != first, "quality changes the name")
        try Data(count: 20).write(to: source)
        try expect(try cache.destination(for: source, quality: .best) != first, "edited source changes the name")

        let partial = try cache.newPartialFile()
        try Data(count: 5).write(to: partial)
        cache.removePartialFiles()
        expect(!FileManager.default.fileExists(atPath: partial.path), "partial files are removed")

        let files = (0..<3).map { cache.directory.appendingPathComponent("\($0).mp4") }
        for (age, file) in files.enumerated() {
            try Data(count: 100).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1000 + age))], ofItemAtPath: file.path)
        }
        cache.trim(to: 200, keeping: files[0])
        expect(files.map { FileManager.default.fileExists(atPath: $0.path) } == [true, false, true], "oldest unprotected copy goes first")
    }

    static func testHelpers() {
        expect(FFmpeg.progress(fromLine: "out_time_us=5000000", duration: 10) == 0.5, "progress")
        expect(FFmpeg.progress(fromLine: "out_time_us=N/A", duration: 10) == nil, "unknown progress")
        expect(timeLabel(3725) == "1:02:05" && timeLabel(65) == "1:05" && timeLabel(.nan) == "0:00", "time labels")
        expect(VideoTypes.isVideo(URL(fileURLWithPath: "/a/B.MKV")) && !VideoTypes.isVideo(URL(fileURLWithPath: "/a/b.txt")), "extensions")
    }

    /// Makes small real files and checks that AVFoundation can play what comes out.
    static func testFormats(_ tools: FFmpeg, _ stage: URL) async throws {
        let cache = ConversionCache(directory: stage.appendingPathComponent("prepared"))
        let surround = ["-ac", "6"]
        let samples: [(name: String, options: [String], direct: Bool, video: String, audio: String)] = [
            ("h264.mp4", ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac"], true, "avc1", "aac "),
            ("hev1.mp4", ["-c:v", "libx265", "-pix_fmt", "yuv420p", "-tag:v", "hev1", "-c:a", "aac"], false, "hvc1", "aac "),
            ("mp3.mp4", ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "libmp3lame"], false, "avc1", "aac "),
            ("h264 & ünï'code.mkv", ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "ac3"] + surround, false, "avc1", "ac-3"),
            ("hdr.mkv", ["-c:v", "libx265", "-pix_fmt", "yuv420p10le", "-c:a", "flac"] + surround, false, "hvc1", "ec-3"),
            ("dts.mkv", ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "dca", "-strict", "-2"] + surround, false, "avc1", "ec-3"),
            ("xvid.avi", ["-c:v", "mpeg4", "-c:a", "libmp3lame"], false, "avc1", "aac "),
            ("h264.avi", ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "libmp3lame"], false, "avc1", "aac "),
            ("vp9.webm", ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-c:a", "libopus"], false, "avc1", "aac "),
            ("av1.mp4", ["-c:v", "libsvtav1", "-preset", "12", "-pix_fmt", "yuv420p10le", "-c:a", "aac"], false, "hvc1", "aac "),
            ("camera.mts", ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "ac3", "-f", "mpegts"], false, "avc1", "ac-3"),
            ("dvd.mpg", ["-c:v", "mpeg2video", "-c:a", "mp2"], false, "avc1", "aac "),
            ("windows.wmv", ["-c:v", "wmv2", "-c:a", "wmav2"], false, "avc1", "aac "),
            ("flash.flv", ["-c:v", "flv1", "-ar", "44100", "-c:a", "libmp3lame"], false, "avc1", "aac "),
        ]
        for sample in samples {
            let source = stage.appendingPathComponent(sample.name)
            try generate(tools, ["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=25:duration=3",
                                 "-f", "lavfi", "-i", "sine=frequency=440:duration=3", "-shortest"] + sample.options, source)
            let ready = await MediaPreparer.inspect(source).airPlayReady
            expect(ready == sample.direct, "\(sample.name): direct playback should be \(sample.direct)")
            let result = sample.direct ? source : try await MediaPreparer.convert(source, quality: .best, cache: cache) { _, _ in }
            try await verify(result, sample.name, sample.video, sample.audio)
            print("  ok  \(sample.name)")
        }
    }

    static func testWorkflow(_ tools: FFmpeg, _ stage: URL) async throws {
        let cache = ConversionCache(directory: stage.appendingPathComponent("prepared"))
        let subtitles = stage.appendingPathComponent("s.srt")
        try "1\n00:00:00,500 --> 00:00:02,000\nHello\n".write(to: subtitles, atomically: true, encoding: .utf8)

        // Two languages and subtitles survive, and a second open reuses the copy.
        let tracks = stage.appendingPathComponent("tracks.mkv")
        try generate(tools, ["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=25:duration=3",
                             "-f", "lavfi", "-i", "sine=duration=3", "-f", "lavfi", "-i", "sine=frequency=880:duration=3",
                             "-i", subtitles.path, "-map", "0", "-map", "1", "-map", "2", "-map", "3",
                             "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-c:s", "srt",
                             "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=hun",
                             "-metadata:s:s:0", "language=hun"], tracks)
        let prepared = try await MediaPreparer.convert(tracks, quality: .best, cache: cache) { _, _ in }
        let asset = AVURLAsset(url: prepared)
        let audible = try await asset.loadMediaSelectionGroup(for: .audible)
        let legible = try await asset.loadMediaSelectionGroup(for: .legible)
        expect(audible?.options.map(\.extendedLanguageTag) == ["en", "hu"], "both audio languages are selectable")
        expect(legible?.options.contains { $0.extendedLanguageTag == "hu" } == true, "subtitles are selectable")
        let first = try modified(prepared)
        _ = try await MediaPreparer.convert(tracks, quality: .best, cache: cache) { _, _ in expect(false, "must not convert again") }
        try expect(try modified(prepared) >= first, "a prepared copy is reused")

        // Cancelling stops quickly and leaves nothing behind.
        let long = stage.appendingPathComponent("long.avi")
        try generate(tools, ["-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=30:duration=120", "-c:v", "mpeg4"], long)
        let before = try FileManager.default.contentsOfDirectory(atPath: cache.directory.path).count
        let task = Task { try await MediaPreparer.convert(long, quality: .best, cache: cache) { _, _ in } }
        try await Task.sleep(for: .milliseconds(700))
        let started = Date()
        task.cancel()
        let outcome = await task.result
        if case .failure(let error) = outcome { expect(error is CancellationError, "cancel error, got \(error)") } else { expect(false, "cancelled conversion must not finish") }
        expect(Date().timeIntervalSince(started) < 3, "cancel is prompt")
        try expect(try FileManager.default.contentsOfDirectory(atPath: cache.directory.path).count == before, "cancel cleans up")

        let broken = stage.appendingPathComponent("broken.mkv")
        try Data(repeating: 7, count: 5000).write(to: broken)
        do {
            _ = try await MediaPreparer.convert(broken, quality: .best, cache: cache) { _, _ in }
            expect(false, "a broken file must fail")
        } catch {}
    }

    static func modified(_ url: URL) throws -> Date {
        try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date ?? .distantPast
    }

    static func verify(_ url: URL, _ name: String, _ video: String, _ audio: String) async throws {
        let asset = AVURLAsset(url: url)
        func code(_ type: AVMediaType) async throws -> String? {
            guard let track = try await asset.loadTracks(withMediaType: type).first,
                  let format = try await track.load(.formatDescriptions).first else { return nil }
            return MediaPreparer.fourCC(CMFormatDescriptionGetMediaSubType(format))
        }
        let (videoCode, audioCode) = (try await code(.video), try await code(.audio))
        expect(videoCode == video, "\(name): video is \(videoCode ?? "none")")
        expect(audioCode == audio, "\(name): audio is \(audioCode ?? "none")")
        let duration = try await asset.load(.duration).seconds
        expect(abs(duration - 3) < 0.4, "\(name): duration is \(duration)")
        let image = try await AVAssetImageGenerator(asset: asset).image(at: CMTime(value: 1, timescale: 1)).image
        expect(image.width == 640 && image.height == 360, "\(name): decodes a frame")
        // Decode the sound too, and make sure it isn't silence.
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try await asset.loadTracks(withMediaType: .audio)[0], outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        reader.startReading()
        var loud = false
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            var data = Data(count: CMBlockBufferGetDataLength(block))
            data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            loud = loud || data.withUnsafeBytes { $0.bindMemory(to: Int16.self).contains { abs(Int32($0)) > 1000 } }
        }
        expect(loud, "\(name): sound decodes")
    }

    @MainActor
    static func testPlayer(_ tools: FFmpeg, _ stage: URL) async throws {
        try generate(tools, ["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=25:duration=3", "-f", "lavfi", "-i", "sine=duration=3",
                             "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac"], stage.appendingPathComponent("h264.mp4"))
        let model = PlayerModel()
        let saved = (model.volume, model.isMuted, model.loops)
        defer { (model.volume, model.isMuted, model.loops) = saved }
        model.isMuted = true
        model.loops = false
        model.open([stage.appendingPathComponent("h264.mp4"), stage.appendingPathComponent("s.srt")])
        expect(model.playlist.count == 1, "non-video files are ignored")
        try await wait("playback starts") { model.phase == .ready && model.time > 0.3 }
        expect(abs(model.duration - 3) < 0.4, "duration")
        model.togglePlay()
        try await wait("pause") { !model.isPlaying }
        model.speed = 2
        expect(model.player.rate == 0, "changing speed must not resume a paused video")
        model.seek(to: 1)
        model.seek(to: 2)
        try await wait("latest seek wins") { abs(model.player.currentTime().seconds - 2) < 0.05 }
        model.togglePlay()
        try await wait("resumes at chosen speed") { model.isPlaying && model.player.rate == 2 }
        try await wait("stops at end") { !model.isPlaying && model.time == model.duration }
        model.speed = 1
        model.togglePlay()
        try await wait("play restarts from the beginning") { model.isPlaying && model.time > 0.1 && model.time < 2 }
        model.loops = true
        model.seek(to: 2.5)
        try await wait("loops") { model.isPlaying && model.time > 0.1 && model.time < 2 }
        model.close()
        expect(model.phase == .empty && model.player.currentItem == nil, "close")
    }

    @MainActor
    static func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { checks += 1; return }
            try await Task.sleep(for: .milliseconds(50))
        }
        expect(false, "timed out: \(what)")
    }
}

private func generate(_ tools: FFmpeg, _ arguments: [String], _ output: URL) throws {
    let process = Process()
    process.executableURL = tools.ffmpeg
    process.arguments = ["-nostdin", "-v", "error", "-y"] + arguments + [output.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw FFmpegError.failed("Couldn't generate \(output.lastPathComponent)") }
}
