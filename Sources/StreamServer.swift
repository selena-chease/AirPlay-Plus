import Foundation
import Network
import SystemConfiguration

/// Serves one folder of stream files over HTTP, to this Mac's player and to the
/// AirPlay receiver, which fetches the stream itself.
final class StreamServer: @unchecked Sendable {
    private let directory: URL
    private let listener: NWListener
    private let queue = DispatchQueue(label: "AirPlayPlus.StreamServer")
    /// Part of every address, so other devices on the network can't guess it.
    private let token = UUID().uuidString.lowercased()
    /// The playlist players open first.
    private var entry = ""
    private static let types = ["m3u8": "application/vnd.apple.mpegurl", "mp4": "video/mp4", "m4s": "video/iso.segment",
                                "vtt": "text/vtt; charset=utf-8"]

    /// Open connections, used on the server's queue only.
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    /// Supplies files that aren't on disk, by name.
    private let generated: @Sendable (String) -> Data?

    init(directory: URL, generated: @escaping @Sendable (String) -> Data? = { _ in nil }) throws {
        self.directory = directory
        self.generated = generated
        listener = try NWListener(using: .tcp)
    }

    /// Starts listening and returns the address of `file`.
    func start(serving file: String) async throws -> URL {
        queue.sync { entry = file }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            // Runs on the server's queue, and only the first outcome counts.
            listener.stateUpdateHandler = { [listener] state in
                let outcome: Result<UInt16, Error>
                switch state {
                case .ready: outcome = .success(listener.port?.rawValue ?? 0)
                case .failed(let error): outcome = .failure(error)
                case .cancelled: outcome = .failure(CancellationError())
                default: return
                }
                listener.stateUpdateHandler = nil
                continuation.resume(with: outcome)
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return connection.cancel() }
                self.keep(connection)
                connection.start(queue: self.queue)
                self.read(connection, Data())
            }
            listener.start(queue: queue)
        }
        func address(_ host: String) -> URL { URL(string: "http://\(host):\(port)/\(token)/\(file)")! }
        // A receiver can't reach "localhost", so prefer the name this Mac has on the network.
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty {
            let named = address(name + ".local")
            if await Self.reaches(named) { return named }
        }
        return address("127.0.0.1")
    }

    /// Also ends the connections players keep open for their next request.
    func stop() {
        listener.cancel()
        queue.async { [self] in connections.values.forEach { $0.cancel() } }
    }

    private func keep(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .failed: connection?.cancel()
            case .cancelled: self?.connections[id] = nil
            default: break
            }
        }
    }

    private static func reaches(_ url: URL) async -> Bool {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.httpMethod = "HEAD"
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        return ((try? await session.data(for: request))?.1 as? HTTPURLResponse) != nil
    }

    // MARK: Requests

    private func read(_ connection: NWConnection, _ buffer: Data) {
        if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            let rest = Data(buffer[end.upperBound...])
            return respond(to: head, on: connection) { [weak self] in self?.read(connection, rest) }
        }
        guard buffer.count < 32_768 else { return connection.cancel() }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, finished, error in
            guard let self, let data, !data.isEmpty, error == nil else { return connection.cancel() }
            if finished { return connection.cancel() }
            self.read(connection, buffer + data)
        }
    }

    private func respond(to head: String, on connection: NWConnection, then next: @escaping @Sendable () -> Void) {
        let lines = head.components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ")
        var status = "404 Not Found", headers: [String] = [], body = Data()
        if request.count == 3, request[0] == "GET" || request[0] == "HEAD", let file = file(for: String(request[1])) {
            let range = lines.dropFirst().first { $0.lowercased().hasPrefix("range:") }
            (status, headers, body) = Self.response(for: file, contents: generated(file.lastPathComponent), range: range,
                                                      isEntry: [entry, StreamSubtitles.master].contains(file.lastPathComponent))
        }
        var text = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nAccept-Ranges: bytes\r\n"
        for header in headers { text += header + "\r\n" }
        let message = Data((text + "\r\n").utf8) + (request.first == "HEAD" ? Data() : body)
        connection.send(content: message, completion: .contentProcessed { error in
            if error == nil { next() } else { connection.cancel() }
        })
    }

    /// Only plain file names inside the stream's own folder are served.
    private func file(for target: String) -> URL? {
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0].isEmpty, parts[1] == token, !parts[2].hasPrefix("."),
              Self.types[(parts[2] as NSString).pathExtension] != nil else { return nil }
        return directory.appendingPathComponent(parts[2])
    }

    static func response(for file: URL, contents: Data?, range: String?, isEntry: Bool) -> (status: String, headers: [String], body: Data) {
        guard var data = contents ?? (try? Data(contentsOf: file, options: .mappedIfSafe)) else { return ("404 Not Found", [], Data()) }
        var headers = ["Content-Type: \(types[file.pathExtension] ?? "application/octet-stream")"]
        if file.pathExtension == "m3u8" {
            headers.append("Cache-Control: no-cache")
            if isEntry { data = startingAtBeginning(data) }
        }
        guard let range, let bytes = byteRange(range, length: data.count) else { return ("200 OK", headers, data) }
        headers.append("Content-Range: bytes \(bytes.lowerBound)-\(bytes.upperBound)/\(data.count)")
        return ("206 Partial Content", headers, data.subdata(in: bytes.lowerBound..<bytes.upperBound + 1))
    }

    /// A player joins an unfinished stream near its end unless it is told otherwise.
    static func startingAtBeginning(_ playlist: Data) -> Data {
        let text = String(decoding: playlist, as: UTF8.self)
        guard let firstLine = text.range(of: "\n"), !text.contains("#EXT-X-START") else { return playlist }
        return Data(text.replacingCharacters(in: firstLine, with: "\n#EXT-X-START:TIME-OFFSET=0\n").utf8)
    }

    /// Understands "Range: bytes=a-b", "a-" and "-n".
    static func byteRange(_ header: String, length: Int) -> ClosedRange<Int>? {
        guard let value = header.split(separator: "=").last, header.lowercased().contains("bytes="), length > 0 else { return nil }
        let ends = value.split(separator: "-", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard ends.count == 2 else { return nil }
        switch (ends[0], ends[1]) {
        case let (start?, end?) where start <= end && start < length: return start...min(end, length - 1)
        case let (start?, nil) where start < length: return start...(length - 1)
        case let (nil, count?) where count > 0: return max(0, length - count)...(length - 1)
        default: return nil
        }
    }
}
