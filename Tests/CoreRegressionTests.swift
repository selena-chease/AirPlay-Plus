import AVFoundation
import Combine
import Foundation

@main
struct CoreRegressionTests {
    /// The checks of a group run one after another.
    nonisolated(unsafe) static var checks = 0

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
        // Groups run side by side, so none may share files with another, or with the installed app.
        ConversionCache.shared = ConversionCache(directory: stage.appendingPathComponent("shared/Prepared"))
        PlaybackPositions.shared = PlaybackPositions(file: stage.appendingPathComponent("shared/positions.json"))
        if group == "core" {
            try testPlanning()
            try testCache(stage)
            try testPositions(stage)
            try testNextInFolder(stage)
            try await testReconnector()
            testHelpers()
        } else if let tools = FFmpeg.locate() {
            switch group {
            case "formats": try await testFormats(tools, stage)
            case "workflow": try await testWorkflow(tools, stage)
            case "player": try await testPlayer(tools, stage)
            case "resume": try await testResume(tools, stage)
            case "reconnect": try await testReconnect(tools, stage)
            case "failures": try await testFailures(tools, stage)
            case "instant": try await testInstant(tools, stage)
            case "subtitles-prepared": try await testSubtitles(tools, stage, mode: .standard)
            case "subtitles-instant": try await testSubtitles(tools, stage, mode: .instant)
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
        expect(copy.subtitles.map(\.index) == [5], "only text subtitles can go in an MP4")
        expect(copy.duration == 120.5, "duration")
        let encode = try plan(movie, forceEncode: true)
        expect(encode.video == .encodeHEVC10 && encode.subtitles.map(\.index) == [5], "fallback keeps 10-bit colour and subtitles")
        let attempts = try ConversionPlan.attempts(probe: JSONDecoder().decode(MediaProbe.self, from: Data(movie.utf8)), quality: .best)
        expect(attempts.map(\.video) == [.copyHEVC, .copyHEVC, .encodeHEVC10, .encodeHEVC10]
               && attempts.map(\.subtitles.count) == [1, 0, 1, 0], "damaged subtitles don't keep a video from playing")

        let tagged = try plan("""
        {"streams":[
          {"index":0,"codec_type":"video","codec_name":"mpeg2video","pix_fmt":"yuv420p","width":720,"height":576},
          {"index":1,"codec_type":"audio","codec_name":"mp2","channels":2,"tags":{"language":"eng"}},
          {"index":2,"codec_type":"audio","codec_name":"ac3","channels":6,"tags":{"LANGUAGE":"a,b"}},
          {"index":3,"codec_type":"subtitle","codec_name":"subrip"}]}
        """)
        let stream = tagged.streamArguments(source: URL(fileURLWithPath: "/a/b.mpg"))
        expect(stream.contains("v:0,agroup:audio a:0,agroup:audio,default:yes,language:eng a:1,agroup:audio,default:no"),
               "every audio track is a rendition, and odd language tags are dropped")
        expect(stream.contains("-force_key_frames") && !stream.contains("mov_text"), "a stream is cut at keyframes")
        expect(stream.suffix(9) == ["-map", "0:3", "-c:s", "webvtt", "-flush_packets", "1", "-f", "webvtt", "text_0.vtt"],
               "a stream's subtitles are written next to it")
        expect(tagged.streamTrackPlaylists == ["track_0.m3u8", "track_1.m3u8", "track_2.m3u8"], "stream playlists")
        expect(!tagged.arguments(source: URL(fileURLWithPath: "/a/b.mpg"), destination: URL(fileURLWithPath: "/c.mp4"))
            .contains("-force_key_frames"), "a prepared copy doesn't force keyframes")
        let silent = try plan(#"{"streams":[{"index":0,"codec_type":"video","codec_name":"h264","pix_fmt":"yuv420p"}]}"#)
        expect(!silent.streamArguments(source: URL(fileURLWithPath: "/a.mkv")).contains("-var_stream_map")
               && silent.streamPlaylist == "track_0.m3u8" && tagged.streamPlaylist == "stream.m3u8", "a silent stream has one playlist")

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
        expect(StreamServer.byteRange("Range: bytes=2-5", length: 10) == 2...5, "byte range")
        expect(StreamServer.byteRange("range: bytes=8-", length: 10) == 8...9, "open byte range")
        expect(StreamServer.byteRange("Range: bytes=-3", length: 10) == 7...9, "suffix byte range")
        expect(StreamServer.byteRange("Range: bytes=4-99", length: 10) == 4...9, "long byte range")
        expect(StreamServer.byteRange("Range: bytes=10-", length: 10) == nil, "byte range past the end")
        let playlist = String(decoding: StreamServer.startingAtBeginning(Data("#EXTM3U\n#EXT-X-VERSION:7\n".utf8)), as: UTF8.self)
        expect(playlist == "#EXTM3U\n#EXT-X-START:TIME-OFFSET=0\n#EXT-X-VERSION:7\n", "streams start at the beginning")
        let cues = WebVTT.cues(in: "WEBVTT\n\n00:01.500 --> 00:03.000\nA\nB\n\n1\n01:00:00.000 --> 01:00:01.000 align:start\nC\n\n00:09.000 --> 0")
        expect(cues.map(\.start) == [1.5, 3600] && cues.map(\.end) == [3, 3601], "cue times, and an unfinished cue is left out")
        expect(WebVTT.segment(cues, from: 2, to: 4).hasSuffix("\n\n00:01.500 --> 00:03.000\nA\nB\n"), "a cue is in every piece it touches")
        expect(!WebVTT.segment(cues, from: 3, to: 9).contains("-->"), "a piece without cues")
        let hungarian = "Őszintén tűnődött, hogy jól van-e. Hűha, óriási árvíztűrő tükörfúrógép!"
        for encoding in [String.Encoding.utf8, .windowsCP1250, .isoLatin2, .utf16] {
            expect(ExternalSubtitle.decode(hungarian.data(using: encoding)!) == hungarian, "subtitle encoding \(encoding)")
        }
        func language(_ name: String) -> String? { ExternalSubtitle.language(of: URL(fileURLWithPath: "/a/\(name)")) }
        expect(language("Movie.hu.srt") == "hun" && language("Movie.ENG.srt") == "eng", "language from the file name")
        expect(language("hu.srt") == nil && language("Movie.2019.srt") == nil && language("You.and.srt") == nil, "no language in the file name")
        let master = StreamSubtitles.adding([.init(title: "A \"B\"\n", language: "hun", file: stageless), .init(title: "A 'B'", language: "a,b", file: stageless)], to: nil)
        expect(master.contains(#"NAME="A 'B'",LANGUAGE="hun""#) && master.contains(#"NAME="A 'B' (2)",DEFAULT"#)
               && master.contains(#"BANDWIDTH=8000000,SUBTITLES="subtitles""#), "subtitles in the main playlist")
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
        var redraws = 0, ticks = 0
        let watching = [model.objectWillChange.sink { redraws += 1 }, model.clock.objectWillChange.sink { ticks += 1 }]
        try await wait("the clock runs") { ticks >= 4 }
        watching.forEach { $0.cancel() }
        expect(redraws == 0, "playing on must not redraw the whole window, got \(redraws)")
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

    static func testPositions(_ stage: URL) throws {
        let store = PlaybackPositions(file: stage.appendingPathComponent("positions/positions.json"))
        let video = stage.appendingPathComponent("Secret film.mkv")
        try Data("a".utf8).write(to: video)
        let key = PlaybackPositions.key(video)!
        expect(store[key] == nil, "nothing is remembered at first")
        store.save(600, of: 3600, for: key)
        expect(store[key] == 600, "a position is remembered")
        try expect(!String(contentsOf: store.file, encoding: .utf8).contains("Secret"), "names aren't stored")
        store.save(4, of: 3600, for: key)
        expect(store[key] == nil, "the beginning is forgotten")
        store.save(600, of: 3600, for: key)
        store.save(3550, of: 3600, for: key)
        expect(store[key] == nil, "a finished video is forgotten")
        expect(PlaybackPositions.isWorthKeeping(600, of: 0) && !PlaybackPositions.isWorthKeeping(.nan, of: 100), "odd lengths")
        try Data("ab".utf8).write(to: video)
        expect(PlaybackPositions.key(video) != key, "an edited video starts over")
        expect(PlaybackPositions.key(stage.appendingPathComponent("missing.mkv")) == nil, "a missing file has no key")
        for number in 0...PlaybackPositions.limit { store.save(100 + Double(number), of: 0, for: "\(number)") }
        expect(store["0"] == nil && store["1"] != nil && store["\(PlaybackPositions.limit)"] != nil, "the oldest is dropped")
        try Data("broken".utf8).write(to: store.file)
        expect(store["1"] == nil, "a damaged file is ignored")
        store.removeAll()
        expect(!FileManager.default.fileExists(atPath: store.file.path), "everything can be forgotten")
    }

    static func testNextInFolder(_ stage: URL) throws {
        let folder = stage.appendingPathComponent("series")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Episode 3.mkv"), withIntermediateDirectories: true)
        for name in ["Episode 10.mkv", "Episode 2.MP4", "Episode 1.mkv", "Episode 2.srt", ".Episode 4.mkv"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        func next(_ name: String) -> String? { VideoTypes.next(after: folder.appendingPathComponent(name))?.lastPathComponent }
        expect(next("Episode 1.mkv") == "Episode 2.MP4", "the next video")
        expect(next("Episode 2.MP4") == "Episode 10.mkv", "numbers sort naturally; folders and hidden files are skipped")
        expect(next("Episode 10.mkv") == nil, "the last video")
        expect(VideoTypes.next(after: stage.appendingPathComponent("missing/a.mkv")) == nil, "a missing folder")
    }

    @MainActor
    static func testReconnector() async throws {
        let reconnector = Reconnector()
        expect(reconnector.schedule == [5, 10, 15], "attempts 5, 10 and 15 seconds after the loss")
        reconnector.schedule = [0.3, 0.6, 0.9]
        reconnector.patience = 0.3
        var times: [Double] = [], result: Bool?, connected = false
        func run() {
            (times, result) = ([], nil)
            let began = Date()
            reconnector.start(isConnected: { connected }, attempt: { times.append(Date().timeIntervalSince(began)); expect($0 == times.count, "numbered") },
                              finished: { result = $0 })
        }
        run()
        try await wait("gives up") { result == false }
        expect(times.count == 3 && zip(times, reconnector.schedule).allSatisfy { $0 >= $1 - 0.01 && $0 < $1 + 0.25 }, "on schedule: \(times)")
        run()
        try await wait("second attempt") { times.count == 2 }
        connected = true
        try await wait("reports success") { result == true }
        expect(times.count == 2, "no attempts after success")
        connected = false
        run()
        reconnector.cancel()
        try await Task.sleep(for: .seconds(1.3))
        expect(times.isEmpty && result == nil, "cancelling stops everything")
    }

    /// Remembered positions, and going on with the next video in the folder.
    @MainActor
    static func testResume(_ tools: FFmpeg, _ stage: URL) async throws {
        let picture = ["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=25:duration=60", "-f", "lavfi", "-i", "sine=duration=60"]
        let h264 = ["-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac"]
        let folder = stage.appendingPathComponent("series")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let long = stage.appendingPathComponent("long.mp4"), old = stage.appendingPathComponent("old.mkv")
        let first = folder.appendingPathComponent("E1.mp4"), second = folder.appendingPathComponent("E2.mp4")
        try generate(tools, picture + h264, long)
        try generate(tools, picture + ["-c:v", "mpeg4", "-c:a", "libmp3lame"], old)
        try generate(tools, picture + ["-t", "3"] + h264, first)
        try FileManager.default.copyItem(at: first, to: second)

        use(.standard)
        let model = PlayerModel()
        let saved = (model.volume, model.isMuted, model.loops)
        defer { (model.volume, model.isMuted, model.loops) = saved }
        model.isMuted = true
        model.loops = false
        func position(_ url: URL) -> Double? { PlaybackPositions.shared[PlaybackPositions.key(url)!] }
        func leave(_ url: URL, at seconds: Double) async throws {
            model.open([url])
            try await wait("\(url.lastPathComponent) opens", seconds: 30) { model.phase == .ready && model.time > 0.2 && (model.convertedTime ?? 60) > 40 }
            model.seek(to: seconds)
            try await wait("seek") { abs(model.player.currentTime().seconds - seconds) < 1 }
            model.close()
        }

        try await leave(long, at: 30)
        expect(position(long).map { abs($0 - 30) < 2 } == true, "closing saves the position, got \(position(long) ?? -1)")
        model.open([long])
        try await wait("reopening continues") { model.isPlaying && model.player.currentTime().seconds > 29.5 }
        expect(model.time > 29 && model.time < 34, "continues at the saved position, at \(model.time)")
        try await wait("the position is saved while playing", seconds: 15) { position(long).map { $0 > 34 } == true }
        model.previous()
        model.close()
        expect(position(long) == nil, "going back to the start forgets the position")

        // Without the setting nothing is saved or used.
        PlaybackPositions.shared.save(30, of: 60, for: PlaybackPositions.key(long)!)
        use(.standard, [Pref.rememberPosition: false])
        model.open([long])
        try await wait("plays from the start") { model.phase == .ready && model.time > 0.3 }
        expect(model.time < 5, "the setting is respected, at \(model.time)")
        model.close()
        expect(position(long) == 30, "nothing is saved when it is off")

        // Opening without starting still shows the right position.
        use(.standard, [Pref.autoplay: false])
        model.open([long])
        try await wait("opens paused at the position") { model.phase == .ready && abs(model.player.currentTime().seconds - 30) < 0.5 }
        expect(!model.isPlaying, "stays paused")
        model.close()

        // An instant stream waits until that part has been converted.
        use(.instant)
        try await leave(old, at: 30)
        expect(position(old).map { abs($0 - 30) < 2 } == true, "an instant stream's position is saved")
        model.open([old])
        try await wait("an instant stream continues", seconds: 30) { model.isPlaying && model.player.currentTime().seconds > 29.5 }
        expect(model.resumeTime == nil && model.time < 36, "the wait is over, at \(model.time)")
        model.close()

        // The next video in the folder.
        use(.standard)
        model.open([first])
        try await wait("ends") { model.phase == .ready && model.time == model.duration && !model.isPlaying }
        try await Task.sleep(for: .seconds(1))
        expect(model.current == first, "stops when the setting is off")
        use(.standard, [Pref.continueInFolder: true, Pref.autoplay: false])
        model.togglePlay()
        try await wait("the next video starts, even without automatic start") { model.current == second && model.isPlaying && model.time > 0.2 }
        expect(model.playlist == [first, second] && model.hasPrevious, "it is possible to go back")
        try await wait("stops after the last one") { model.time == model.duration && !model.isPlaying }
        try await Task.sleep(for: .seconds(1))
        expect(model.current == second && model.phase == .ready, "the last video stays open")
        model.close()
    }

    /// Losing an AirPlay device, as far as that can be tested without one.
    @MainActor
    static func testReconnect(_ tools: FFmpeg, _ stage: URL) async throws {
        let video = stage.appendingPathComponent("video.mp4")
        try generate(tools, ["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=25:duration=60", "-f", "lavfi", "-i", "sine=duration=60",
                             "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac"], video)
        let model = PlayerModel()
        let saved = (model.volume, model.isMuted, model.loops)
        defer { (model.volume, model.isMuted, model.loops) = saved }
        model.isMuted = true
        model.loops = false
        model.lossDelay = 0.2
        model.reconnector.schedule = [0.4, 0.8, 1.2]
        model.reconnector.patience = 0.4
        model.open([video])
        try await wait("plays") { model.phase == .ready && model.time > 0.3 }
        model.seek(to: 20)
        try await wait("seek") { model.player.currentTime().seconds > 20.2 }

        model.airPlayChanged(true)
        model.airPlayChanged(false)
        try await wait("a loss is noticed") { model.reconnectAttempt == 0 && !model.isPlaying }
        try await wait("tries again") { model.reconnectAttempt == 2 }
        model.airPlayChanged(true)
        try await wait("continues when connected") { model.reconnectAttempt == nil && model.isPlaying }
        expect(!model.lostAirPlay && model.time > 19.5 && model.time < 24, "at the same position, at \(model.time)")

        model.airPlayChanged(false)
        try await wait("gives up") { model.lostAirPlay }
        expect(model.reconnectAttempt == nil && !model.isPlaying && model.phase == .ready, "stays paused")
        expect(model.player.allowsExternalPlayback, "AirPlay stays available")
        model.togglePlay()
        try await wait("plays here") { model.isPlaying && !model.lostAirPlay }

        model.airPlayChanged(true)
        model.airPlayChanged(false)
        try await wait("lost again") { model.reconnectAttempt != nil }
        model.playOnThisMac()
        try await wait("continues on this Mac") { model.isPlaying && model.reconnectAttempt == nil }

        // Only an unexpected loss counts.
        model.airPlayChanged(true)
        model.choosingDevice(true)
        model.airPlayChanged(false)
        try await Task.sleep(for: .milliseconds(500))
        expect(model.reconnectAttempt == nil && model.isPlaying, "choosing another device isn't a loss")
        model.choosingDevice(false)
        try await Task.sleep(for: .seconds(3.2))
        model.airPlayChanged(true)
        model.togglePlay()
        try await wait("pause") { !model.isPlaying }
        model.airPlayChanged(false)
        try await Task.sleep(for: .milliseconds(500))
        expect(model.reconnectAttempt == nil, "a paused video isn't reconnected")
        model.togglePlay()
        try await wait("play") { model.isPlaying }
        model.airPlayChanged(true)
        model.airPlayChanged(false)
        model.close()
        try await Task.sleep(for: .milliseconds(700))
        expect(model.reconnectAttempt == nil && model.phase == .empty, "closing isn't a loss")
    }

    /// Conversions and connections that break, a full disk, and quitting.
    @MainActor
    static func testFailures(_ tools: FFmpeg, _ stage: URL) async throws {
        let movie = stage.appendingPathComponent("movie.mov"), good = stage.appendingPathComponent("good.mp4")
        try generate(tools, ["-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30:duration=300", "-f", "lavfi", "-i", "sine=duration=300",
                             "-c:v", "mpeg4", "-q:v", "5", "-c:a", "aac"], movie)
        try generate(tools, ["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=25:duration=60", "-f", "lavfi", "-i", "sine=duration=60",
                             "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac"], good)
        let model = PlayerModel()
        let saved = (model.volume, model.isMuted, model.loops)
        defer { (model.volume, model.isMuted, model.loops) = saved }
        model.isMuted = true
        model.loops = false

        // An instant stream whose conversion breaks while it plays.
        use(.instant)
        model.open([movie])
        try await wait("plays while converting", seconds: 30) { model.phase == .ready && model.time > 0.3 && model.convertedTime.map { $0 > 10 } ?? true }
        if model.convertedTime == nil {
            print("  note: this Mac converted the sample before the failure could be tested")
        } else {
            let kill = Process()
            kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            kill.arguments = ["-KILL", "-P", "\(ProcessInfo.processInfo.processIdentifier)", "ffmpeg"]
            try kill.run()
            kill.waitUntilExit()
            try await wait("a broken conversion is reported") { if case .failed = model.phase { true } else { false } }
            try await wait("nothing plays behind the error") { model.player.rate == 0 && !model.isPlaying }
            expect(model.canPlayOriginal, "the original can be played instead")
            model.playOriginal()
            try await wait("the original opens") { model.phase == .ready && model.player.currentItem?.status == .readyToPlay }
            expect(model.convertedTime == nil, "the original isn't limited by the broken stream")
            model.seek(to: 250)
            try await wait("the whole original can be reached") { model.player.currentTime().seconds > 249 }
        }
        model.close()

        // "Play on This Mac" while a broken item is being opened again.
        use(.standard)
        model.lossDelay = 0.05
        model.reconnector.schedule = [0.3, 5, 10]
        model.open([good])
        try await wait("plays") { model.phase == .ready && model.time > 0.3 }
        model.seek(to: 20)
        try await wait("seek") { model.player.currentTime().seconds > 20.2 }
        model.airPlayChanged(true)
        model.airPlayChanged(false)
        try await wait("the loss is noticed") { model.reconnectAttempt == 0 }
        let file = stage.appendingPathComponent("broken.mp4")
        try Data(repeating: 7, count: 5000).write(to: file)
        let item = AVPlayerItem(url: file)
        model.player.replaceCurrentItem(with: item)
        for _ in 0..<200 where item.status != .failed { try await Task.sleep(for: .milliseconds(5)) }
        try FileManager.default.removeItem(at: file)
        try FileManager.default.copyItem(at: good, to: file)
        for _ in 0..<600 where model.player.currentItem === item { try await Task.sleep(for: .milliseconds(5)) }
        expect(model.player.currentItem !== item, "the video is opened again")
        model.playOnThisMac()
        try await wait("continues at the same position") { model.isPlaying && model.player.currentTime().seconds > 20 }
        model.seek(to: 40)
        try await wait("skipping still works") { model.player.currentTime().seconds > 40 && model.time > 40 }
        model.close()

        // Too little space is an error, not a reason to re-encode. The file claims 32 TB without using them.
        let cache = ConversionCache(directory: stage.appendingPathComponent("space/Prepared"))
        let huge = stage.appendingPathComponent("huge.mkv")
        try generate(tools, ["-i", good.path, "-c", "copy"], huge)
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: 1 << 45)
        try handle.close()
        func isNoSpace(_ error: Error) -> Bool { if case FFmpegError.noSpace = error { true } else { false } }
        do {
            _ = try await InstantStream.start(huge, quality: .best, cache: cache) { _ in }.stop()
            expect(false, "an instant stream needs space")
        } catch { expect(isNoSpace(error), "no space for a stream, got \(error)") }
        do {
            _ = try await MediaPreparer.convert(huge, quality: .best, cache: cache) { _, _ in }
            expect(false, "a prepared copy needs space")
        } catch { expect(isNoSpace(error), "no space for a copy, got \(error)") }

        // Connections kept open by a player end with the stream.
        let stream = try await InstantStream.start(movie, quality: .best, cache: cache) { _ in }
        let session = URLSession(configuration: .ephemeral)
        let status = (try await session.data(from: stream.url).1 as? HTTPURLResponse)?.statusCode
        expect(status == 200, "a stream is served")
        stream.stop()
        try await Task.sleep(for: .milliseconds(200))
        let late = try? await session.data(from: stream.url)
        expect(late == nil, "a stopped stream answers nobody")

        // Last, because nothing can be started afterwards.
        FFmpeg.terminateAll()
        do {
            _ = try await tools.probe(good)
            expect(false, "nothing starts while the app quits")
        } catch { expect(error is CancellationError, "quitting isn't a failure, got \(error)") }
    }

    /// Plays a video that is still being converted, through the app's own server.
    @MainActor
    static func testInstant(_ tools: FFmpeg, _ stage: URL) async throws {
        let cache = ConversionCache(directory: stage.appendingPathComponent("prepared"))
        let source = stage.appendingPathComponent("long.mkv")
        try generate(tools, ["-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=30:duration=150",
                             "-f", "lavfi", "-i", "sine=duration=150", "-f", "lavfi", "-i", "sine=frequency=880:duration=150",
                             "-map", "0", "-map", "1", "-map", "2", "-c:v", "mpeg4", "-q:v", "5", "-c:a:0", "libmp3lame", "-c:a:1", "ac3",
                             "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=hun"], source)

        // The server only hands out the stream's own files, and only under its secret address.
        let began = Date()
        let stream = try await InstantStream.start(source, quality: .best, cache: cache) { expect(false, "stream failed: \($0)") }
        expect(Date().timeIntervalSince(began) < 10, "a stream starts within seconds")
        expect(stream.duration.map { abs($0 - 150) < 1 } == true, "the stream knows the full length")
        func fetch(_ url: URL, range: String? = nil) async throws -> (Data, HTTPURLResponse) {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            if let range { request.setValue(range, forHTTPHeaderField: "Range") }
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, response as! HTTPURLResponse)
        }
        let (playlist, response) = try await fetch(stream.url)
        let text = String(decoding: playlist, as: UTF8.self)
        expect(response.statusCode == 200 && text.contains("#EXT-X-START:TIME-OFFSET=0"), "playlist is served")
        expect(text.contains(#"LANGUAGE="eng""#) && text.contains(#"LANGUAGE="hun""#), "both audio tracks are offered")
        let folder = stream.url.deletingLastPathComponent()
        let (part, partial) = try await fetch(folder.appendingPathComponent("init_0.mp4"), range: "bytes=0-7")
        expect(partial.statusCode == 206 && part.count == 8, "byte ranges are served")
        var status = 0
        var guess = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)!
        guess.path = "/" + UUID().uuidString.lowercased() + "/stream.m3u8"
        status = try await fetch(guess.url!).1.statusCode
        expect(status == 404, "the address can't be guessed")
        guess.percentEncodedPath = folder.path + "/..%2Fprepared"
        status = try await fetch(guess.url!).1.statusCode
        expect(status == 404, "nothing outside the stream is served")
        let streams = cache.streamsDirectory
        try expect(try FileManager.default.contentsOfDirectory(atPath: streams.path).count == 1, "one stream folder")
        stream.stop()
        try await wait("a stopped stream is deleted") {
            (try? FileManager.default.contentsOfDirectory(atPath: streams.path).isEmpty) == true
        }

        // A video without sound is a stream of its own kind.
        let silent = stage.appendingPathComponent("silent.avi")
        try generate(tools, ["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=25:duration=9", "-c:v", "mpeg4"], silent)
        let quiet = try await InstantStream.start(silent, quality: .best, cache: cache) { expect(false, "stream failed: \($0)") }
        let quietList = String(decoding: try await fetch(quiet.url).0, as: UTF8.self)
        expect(quietList.contains("#EXT-X-START:TIME-OFFSET=0") && quietList.contains("init_0.mp4"), "a silent stream is served")
        status = try await fetch(quiet.url.deletingLastPathComponent().appendingPathComponent("init_0.mp4")).1.statusCode
        expect(status == 200, "a silent stream's files are served")
        let playable = try await AVURLAsset(url: quiet.url).load(.isPlayable)
        expect(playable, "a silent stream is playable")
        quiet.stop()

        // The player starts long before the conversion is done, and behaves as usual afterwards.
        use(.instant)
        let model = PlayerModel()
        let saved = (model.volume, model.isMuted, model.loops)
        defer { (model.volume, model.isMuted, model.loops) = saved }
        model.isMuted = true
        model.loops = false
        func playing() -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: ConversionCache.shared.streamsDirectory.path)) ?? []
        }
        let before = playing()
        model.open([source])
        try await wait("instant playback starts") { model.phase == .ready && model.time > 0.3 }
        expect(model.time < 8, "playback starts at the beginning, at \(model.time)")
        expect(abs(model.duration - 150) < 1, "the full length is shown from the start")
        expect(playing().count == before.count + 1, "the stream is on disk while it plays")
        expect(model.audioOptions.count == 2, "audio tracks are selectable, got \(model.audioOptions)")
        if let converted = model.convertedTime {
            // Skipping past the converted part stops just short of it.
            model.seek(to: 149)
            expect(model.time <= max(converted, 8), "a skip stays inside the converted part: \(model.time) of \(converted)")
            try await wait("playback goes on after the skip") { model.isPlaying && model.player.currentTime().seconds > model.time }
        } else {
            print("  note: this Mac converted the sample before the skip could be tested")
        }
        try await wait("conversion finishes while playing", seconds: 90) { model.convertedTime == nil }
        expect(abs(model.duration - 150) < 1, "length after conversion is \(model.duration)")
        model.seek(to: 148)
        try await wait("the end can be reached") { abs(model.player.currentTime().seconds - 148) < 0.5 }
        try await wait("stops at end") { !model.isPlaying && model.time == model.duration }
        model.close()
        expect(model.phase == .empty, "close")
        try await wait("closing deletes the stream") { playing() == before }

        // A saved position that isn't converted yet is waited for, or skipped with Start Over.
        let key = PlaybackPositions.key(source)!
        for startsOver in [false, true] {
            PlaybackPositions.shared.save(125, of: 150, for: key)
            model.open([source])
            try await wait("opens", seconds: 30) { model.phase == .ready }
            if model.resumeTime == nil { print("  note: this Mac converted the sample before the wait could be tested") }
            if startsOver, model.resumeTime != nil {
                expect(!model.isPlaying && PlaybackPositions.shared[key] == 125, "waits without losing the position")
                model.startOver()
                try await wait("starts over") { model.isPlaying && model.time > 0.2 }
                expect(model.time < 10 && model.resumeTime == nil, "from the beginning, at \(model.time)")
            } else {
                try await wait("continues once converted", seconds: 90) { model.isPlaying && model.player.currentTime().seconds > 124.5 }
                expect(model.resumeTime == nil && model.time < 132, "at the saved position, at \(model.time)")
            }
            model.close()
        }
    }

    /// Chooses settings for this process only, leaving saved ones alone.
    static func use(_ mode: ConversionMode, _ settings: [String: Any] = [:]) {
        UserDefaults.standard.setVolatileDomain(settings.merging([Pref.mode: mode.rawValue]) { $1 }, forName: UserDefaults.argumentDomain)
    }

    static let stageless = URL(fileURLWithPath: "/dev/null")

    /// Records the subtitles a player really shows, on the main queue only.
    final class Captions: NSObject, AVPlayerItemLegibleOutputPushDelegate, @unchecked Sendable {
        private(set) var shown: [(time: Double, text: String)] = []
        private let output = AVPlayerItemLegibleOutput()
        init(_ item: AVPlayerItem) {
            super.init()
            output.setDelegate(self, queue: .main)
            item.add(output)
        }
        func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                           nativeSampleBuffers: [Any], forItemTime time: CMTime) {
            shown += strings.map { (time.seconds, $0.string) }
        }
        func shows(_ text: String, at time: Double) -> Bool { shown.contains { $0.text.contains(text) && abs($0.time - time) < 0.6 } }
    }

    /// Embedded and external subtitles, in a prepared copy, an instant stream, a silent stream and a file that plays as is.
    @MainActor
    static func testSubtitles(_ tools: FFmpeg, _ stage: URL, mode: ConversionMode) async throws {
        func write(_ name: String, _ text: String, _ encoding: String.Encoding = .utf8) throws -> URL {
            let url = stage.appendingPathComponent(name)
            try text.data(using: encoding)!.write(to: url)
            return url
        }
        func srt(_ word: String) -> String {
            (0..<10).map { "\($0 + 1)\n00:00:\(String(format: "%02d", $0 * 6 + 2)),000 --> 00:00:\(String(format: "%02d", $0 * 6 + 5)),000\n\(word) \($0)\n" }
                .joined(separator: "\n")
        }
        let first = try write("one.srt", srt("Első")), second = try write("two.srt", srt("Second"))
        let external = try write("Film.hu.srt", srt("Külső őrült tűzoltó"), .windowsCP1250)
        let another = try write("Other.srt", srt("Another"))
        let broken = try write("broken.srt", "this isn't a subtitle file")
        let picture = ["-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=25:duration=60"]
        let sound = ["-f", "lavfi", "-i", "sine=duration=60"]
        let tracks = ["-c:s:0", "srt", "-c:s:1", "ass", "-metadata:s:s:0", "language=hun", "-metadata:s:s:0", "title=Teljes",
                      "-metadata:s:s:1", "language=eng"]
        let xvid = stage.appendingPathComponent("xvid.mkv"), h264 = stage.appendingPathComponent("h264.mkv")
        let silent = stage.appendingPathComponent("silent.mkv"), direct = stage.appendingPathComponent("direct.mp4")
        let texts = ["-i", first.path, "-i", second.path]
        try generate(tools, picture + sound + texts + ["-map", "0", "-map", "1", "-map", "2", "-map", "3",
                     "-c:v", "mpeg4", "-q:v", "5", "-c:a", "libmp3lame"] + tracks, xvid)
        try generate(tools, picture + sound + texts + ["-map", "0", "-map", "1", "-map", "2", "-map", "3",
                     "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac"] + tracks, h264)
        try generate(tools, picture + ["-c:v", "mpeg4", "-q:v", "5"], silent)
        try generate(tools, picture + sound + ["-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac"], direct)

        let model = PlayerModel()
        let saved = (model.volume, model.isMuted, model.loops)
        defer { (model.volume, model.isMuted, model.loops) = saved }
        model.isMuted = true
        model.loops = false
        // Without sound, a player only starts a stream when something shows its picture, as the app's window does.
        let layer = AVPlayerLayer(player: model.player)
        defer { layer.player = nil }
        let streams = ConversionCache.shared.streamsDirectory
        func folders() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: streams.path)) ?? []) }
        let before = folders()

        use(mode)
        for (source, embedded) in [(xvid, 2), (h264, 2), (direct, 0), (silent, 0)] {
            let name = "\(source.lastPathComponent) \(mode.rawValue)"
            model.open([source])
            try await wait("\(name): playback starts", seconds: 30) { model.phase == .ready && model.time > 0.3 }
            // Skips stay inside the converted part.
            try await wait("\(name): enough is converted", seconds: 30) { (model.convertedTime ?? 60) > 30 }
            expect(model.subtitleOptions.count == embedded, "\(name): embedded tracks, got \(model.subtitleOptions)")
            if embedded > 0 {
                expect(model.subtitleOptions[0].title.contains("Teljes") && !model.subtitleOptions[1].title.contains("–"),
                       "\(name): titles are kept, got \(model.subtitleOptions)")
                for (option, word) in zip(model.subtitleOptions, ["Első", "Second"]) {
                    let captions = Captions(model.player.currentItem!)
                    model.selectSubtitle(option.id)
                    expect(model.selectedSubtitle == option.id, "\(name): \(word) is selected")
                    model.seek(to: 6)
                    try await wait("\(name): \(word) is shown") { captions.shows("\(word) 1", at: 8) }
                }
            }

            // A broken file changes nothing.
            let item = model.player.currentItem
            model.addSubtitles([broken])
            try await wait("\(name): a broken file is reported") { model.subtitleError != nil && !model.isAddingSubtitles }
            expect(model.player.currentItem === item && model.phase == .ready, "\(name): playback goes on after an error")

            for (count, (file, word)) in [(external, "Külső őrült tűzoltó"), (another, "Another")].enumerated() {
                model.seek(to: 12)
                try await wait("\(name): seek") { abs(model.player.currentTime().seconds - 12) < 1 }
                let item = model.player.currentItem
                model.addSubtitles([file])
                try await wait("\(name): \(word) is added") { !model.isAddingSubtitles }
                expect(model.subtitleError == nil && model.player.currentItem !== item, "\(name): \(model.subtitleError ?? "same item")")
                expect(model.subtitleOptions.count == embedded + count + 1, "\(name): one more track, got \(model.subtitleOptions)")
                expect(model.selectedSubtitle == model.subtitleOptions.last?.id, "\(name): the new track is selected")
                expect(model.time > 11 && model.time < 17, "\(name): the position is kept, at \(model.time)")
                expect(abs(model.duration - 60) < 1, "\(name): the length is kept")
                let captions = Captions(model.player.currentItem!)
                model.seek(to: 24)
                try await wait("\(name): \(word) is shown") { captions.shows("\(word) 4", at: 26) }
                try await wait("\(name): still playing") { model.isPlaying }
            }
            expect(model.subtitleOptions.contains { $0.title.contains("Film.hu") }, "\(name): named after the file, got \(model.subtitleOptions)")
            print("  ok  \(name): \(model.subtitleOptions.map(\.title))")
            model.close()
            try await wait("\(name): temporary files are deleted") { folders().subtracting(before).isEmpty }
        }
    }

    @MainActor
    static func wait(_ what: String, seconds: Int = 10, _ condition: () -> Bool) async throws {
        for _ in 0..<seconds * 20 {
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
