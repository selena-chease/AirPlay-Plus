import Foundation

enum FFmpegError: LocalizedError {
    case notInstalled
    case noSpace
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "This video needs FFmpeg to be prepared for AirPlay, and FFmpeg isn’t installed."
        case .noSpace:
            return "There isn’t enough free disk space to prepare this video."
        case .failed(let detail):
            return detail.isEmpty ? "FFmpeg couldn’t process this file." : detail
        }
    }

    /// Whether converting the video in another way could still work.
    static func isWorthRetrying(_ error: Error) -> Bool {
        if case FFmpegError.noSpace = error { return false }
        return !(error is CancellationError)
    }
}

/// Finds and runs the user's own FFmpeg installation. Nothing is bundled.
struct FFmpeg {
    let ffmpeg: URL
    let ffprobe: URL

    static let installCommand = "brew install ffmpeg"

    static func locate() -> FFmpeg? {
        // Apps opened from Finder don't inherit the shell's PATH.
        for directory in ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"] {
            let base = URL(fileURLWithPath: directory)
            let tools = FFmpeg(ffmpeg: base.appendingPathComponent("ffmpeg"), ffprobe: base.appendingPathComponent("ffprobe"))
            if FileManager.default.isExecutableFile(atPath: tools.ffmpeg.path),
               FileManager.default.isExecutableFile(atPath: tools.ffprobe.path) {
                return tools
            }
        }
        return nil
    }

    func probe(_ url: URL) async throws -> MediaProbe {
        let output = Output()
        do {
            try await Self.run(ffprobe, [
                "-v", "error", "-protocol_whitelist", "file",
                "-show_streams", "-show_format", "-of", "json", "file:" + url.path,
            ]) { output.data.append($0) }
            return try JSONDecoder().decode(MediaProbe.self, from: output.data)
        } catch where !(error is CancellationError) {
            throw FFmpegError.failed("This file is damaged or isn’t really a video.")
        }
    }

    /// Reports progress as 0...1, or nil when the source doesn't declare its duration.
    func convert(_ source: URL, to destination: URL, plan: ConversionPlan,
                 progress: @escaping @Sendable (Double?) -> Void) async throws {
        let pending = Output()
        try await Self.run(ffmpeg, plan.arguments(source: source, destination: destination)) { chunk in
            pending.data.append(chunk)
            var lines = pending.data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            pending.data = Data(lines.removeLast())
            for line in lines.map({ String(decoding: $0, as: UTF8.self) }) {
                if let fraction = Self.progress(fromLine: line, duration: plan.duration) { progress(fraction) }
            }
        }
    }

    /// Runs FFmpeg in `directory` until it finishes or the task is cancelled.
    func run(_ arguments: [String], in directory: URL) async throws {
        try await Self.run(ffmpeg, arguments, in: directory) { _ in }
    }

    static func progress(fromLine line: String, duration: Double?) -> Double? {
        guard let duration, duration > 0, line.hasPrefix("out_time_us="),
              let micros = Double(line.dropFirst("out_time_us=".count)) else { return nil }
        return min(max(micros / 1_000_000 / duration, 0), 1)
    }

    /// Lets a cancelled task stop a process that is being launched on another thread.
    private final class Handle: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        let process = Process()

        func launch() throws {
            lock.lock(); defer { lock.unlock() }
            if cancelled { throw CancellationError() }
            try Self.running.launch(process)
        }

        func cancel() {
            lock.lock(); defer { lock.unlock() }
            cancelled = true
            if process.isRunning { process.terminate() }
        }

        func finished() { Self.running.remove(process) }

        static let running = RunningProcesses()
    }

    private final class RunningProcesses: @unchecked Sendable {
        private let lock = NSLock()
        private var processes: Set<Process> = []
        private var isQuitting = false
        func launch(_ process: Process) throws {
            try lock.withLock {
                // A terminated conversion looks like a failed one, and its next attempt must not outlive the app.
                if isQuitting { throw CancellationError() }
                try process.run()
                processes.insert(process)
            }
        }
        func remove(_ process: Process) { lock.withLock { _ = processes.remove(process) } }
        func terminateAll() {
            lock.withLock {
                isQuitting = true
                processes.filter(\.isRunning).forEach { $0.terminate() }
            }
        }
    }

    /// What a process wrote. Filled on one queue, and read by others only once that is done.
    private final class Output: @unchecked Sendable {
        var data = Data()
    }

    /// Called on quit so a conversion never outlives the app. Nothing can be started afterwards.
    static func terminateAll() { Handle.running.terminateAll() }

    private static func run(_ tool: URL, _ arguments: [String], in directory: URL? = nil,
                            onOutput: @escaping @Sendable (Data) -> Void) async throws {
        let handle = Handle()
        let result: Result<Void, Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<Void, Error>, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: Result { try runBlocking(handle, tool, arguments, directory, onOutput) })
                }
            }
        } onCancel: {
            handle.cancel()
        }
        // A terminated process also reports failure, so look at cancellation first.
        try Task.checkCancellation()
        try result.get()
    }

    private static func runBlocking(_ handle: Handle, _ tool: URL, _ arguments: [String], _ directory: URL?,
                                    _ onOutput: (Data) -> Void) throws {
        let process = handle.process
        let stdout = Pipe(), stderr = Pipe()
        process.executableURL = tool
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        try handle.launch()
        defer { handle.finished() }

        // Drain stderr separately: a full pipe would stall the process.
        let errors = Output()
        let drained = DispatchGroup()
        DispatchQueue.global(qos: .utility).async(group: drained) {
            while case let data = stderr.fileHandleForReading.availableData, !data.isEmpty {
                errors.data.append(data)
                if errors.data.count > 65_536 { errors.data = errors.data.suffix(16_384) }
            }
        }
        while case let data = stdout.fileHandleForReading.availableData, !data.isEmpty { onOutput(data) }
        process.waitUntilExit()
        drained.wait()

        guard process.terminationStatus == 0 else {
            let message = String(decoding: errors.data, as: UTF8.self)
                .split(separator: "\n").suffix(3).joined(separator: "\n")
            throw message.contains("No space left on device") ? FFmpegError.noSpace : FFmpegError.failed(message)
        }
    }
}
