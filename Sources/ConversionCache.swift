import CryptoKit
import Foundation

/// Prepared copies of videos, so opening the same file again is instant.
struct ConversionCache {
    var directory: URL

    /// Tests point this at a folder of their own, once, before anything reads it.
    nonisolated(unsafe) static var shared = ConversionCache(directory: FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AirPlayPlus/Prepared", isDirectory: true))

    /// The name changes when the source is edited or a different quality is chosen.
    func destination(for source: URL, quality: ConversionQuality) throws -> URL {
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "v1|\(source.path)|\(size)|\(modified)|\(quality.rawValue)"
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hash).appendingPathExtension("mp4")
    }

    func newPartialFile() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("\(UUID().uuidString).partial")
    }

    /// Leftovers from a crash or a forced quit.
    func removePartialFiles() {
        for file in files() where file.url.pathExtension == "partial" { try? FileManager.default.removeItem(at: file.url) }
    }

    /// Where instant streams live while they play. They are never kept.
    var streamsDirectory: URL { directory.deletingLastPathComponent().appendingPathComponent("Streams", isDirectory: true) }

    func newStreamDirectory() throws -> URL {
        let url = streamsDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func removeStreams() { try? FileManager.default.removeItem(at: streamsDirectory) }

    func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    var totalSize: Int64 { files().reduce(0) { $0 + $1.size } }

    /// Removes the least recently played copies until the cache fits, sparing `keeping`.
    func trim(to limit: Int64, keeping: URL?) {
        var total = totalSize
        for file in files().sorted(by: { $0.used < $1.used }) where total > limit {
            guard file.url.pathExtension == "mp4", file.url.lastPathComponent != keeping?.lastPathComponent else { continue }
            if (try? FileManager.default.removeItem(at: file.url)) != nil { total -= file.size }
        }
    }

    private func files() -> [(url: URL, size: Int64, used: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return (url, Int64(values?.fileSize ?? 0), values?.contentModificationDate ?? .distantPast)
        }
    }
}
