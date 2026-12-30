import Foundation

/// Converts a video into a stream that starts playing while the rest is still being converted.
final class InstantStream: @unchecked Sendable {
    /// Where the player finds the stream. Changes when a silent stream gets its first subtitles.
    var url: URL {
        subtitles.isEmpty ? entry : entry.deletingLastPathComponent().appendingPathComponent(StreamSubtitles.master)
    }
    /// The length of the whole video, when the source declares it.
    let duration: Double?

    private let entry: URL
    private let subtitles: StreamSubtitles
    private let directory: URL
    private let server: StreamServer
    private let conversion: Task<Void, Error>

    private init(entry: URL, subtitles: StreamSubtitles, duration: Double?, directory: URL, server: StreamServer,
                 conversion: Task<Void, Error>) {
        (self.entry, self.subtitles, self.duration) = (entry, subtitles, duration)
        (self.directory, self.server, self.conversion) = (directory, server, conversion)
    }

    /// Offers another subtitle track to players that open the stream from now on.
    func add(_ subtitle: ExternalSubtitle) {
        subtitles.add(.init(title: subtitle.title, language: subtitle.language, file: subtitle.file))
    }

    /// Returns once the first seconds can be played. `onFailure` reports a conversion that breaks later on.
    static func start(_ source: URL, quality: ConversionQuality, cache: ConversionCache = .shared,
                      onFailure: @escaping @Sendable (Error) -> Void) async throws -> InstantStream {
        guard let tools = FFmpeg.locate() else { throw FFmpegError.notInstalled }
        let probe = try await tools.probe(source)
        var failure: Error?
        for plan in try ConversionPlan.attempts(probe: probe, quality: quality) {
            do {
                return try await begin(plan, tools, source, cache, onFailure)
            } catch where FFmpegError.isWorthRetrying(error) {
                failure = error
            }
        }
        throw failure ?? FFmpegError.failed("")
    }

    /// Stops converting and deletes what was converted.
    func stop() {
        conversion.cancel()
        server.stop()
        Task.detached { [conversion, directory] in
            _ = await conversion.result
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<Void, Error>?
        private var started = false
        /// Returns whether playback had already started.
        func finish(_ result: Result<Void, Error>) -> Bool { lock.withLock { self.result = result; return started } }
        func markStarted() -> Result<Void, Error>? { lock.withLock { started = true; return result } }
        var value: Result<Void, Error>? { lock.withLock { result } }
    }

    private static func begin(_ plan: ConversionPlan, _ tools: FFmpeg, _ source: URL, _ cache: ConversionCache,
                              _ onFailure: @escaping @Sendable (Error) -> Void) async throws -> InstantStream {
        // Free space can only be read for a folder that exists.
        let directory = try cache.newStreamDirectory()
        if plan.copiesVideo {
            do { try MediaPreparer.checkSpace(for: source, in: directory) } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }
        let outcome = Outcome()
        let conversion = Task {
            do {
                try await tools.run(plan.streamArguments(source: source), in: directory)
                _ = outcome.finish(.success(()))
            } catch {
                if outcome.finish(.failure(error)), !(error is CancellationError) { onFailure(error) }
                throw error
            }
        }
        func abandon() {
            conversion.cancel()
            Task.detached {
                _ = await conversion.result
                try? FileManager.default.removeItem(at: directory)
            }
        }
        do {
            // Wait for the first piece of the picture and of every audio track.
            while !plan.streamTrackPlaylists.allSatisfy({ hasMedia(directory.appendingPathComponent($0)) })
                    || !FileManager.default.fileExists(atPath: directory.appendingPathComponent(plan.streamPlaylist).path) {
                if case .failure(let error) = outcome.value { throw error }
                if case .success = outcome.value { throw FFmpegError.failed("The video couldn’t be converted.") }
                try await Task.sleep(for: .milliseconds(100))
            }
            let subtitles = StreamSubtitles(directory: directory, tracks: plan.subtitles.enumerated().map { output, track in
                .init(title: track.title, language: track.language,
                      file: directory.appendingPathComponent(ConversionPlan.streamSubtitleFile(output)))
            })
            let server = try StreamServer(directory: directory) { subtitles.contents(of: $0) }
            let url: URL
            do { url = try await server.start(serving: plan.streamPlaylist) } catch { server.stop(); throw error }
            if case .failure(let error) = outcome.markStarted() { server.stop(); throw error }
            try Task.checkCancellation()
            return InstantStream(entry: url, subtitles: subtitles, duration: plan.duration, directory: directory,
                                 server: server, conversion: conversion)
        } catch {
            abandon()
            throw error
        }
    }

    private static func hasMedia(_ playlist: URL) -> Bool {
        (try? String(contentsOf: playlist, encoding: .utf8))?.contains("#EXTINF") == true
    }
}
