import CryptoKit
import Foundation

/// Where each video was left, so it can continue from there. Kept on this Mac only.
struct PlaybackPositions {
    private struct Entry: Codable {
        var seconds: Double
        var saved: Date
    }

    static let limit = 500

    var file: URL

    /// Tests point this at a folder of their own.
    @MainActor static var shared = PlaybackPositions(file: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AirPlayPlus/positions.json"))

    /// The first seconds and the closing credits aren't worth returning to.
    static func isWorthKeeping(_ seconds: Double, of duration: Double) -> Bool {
        guard seconds.isFinite, seconds >= 10 else { return false }
        return duration <= 0 || duration - seconds > max(15, duration * 0.03)
    }

    subscript(key: String) -> Double? { load()[key]?.seconds }

    /// Remembers the position, or forgets the video when there is nothing to return to.
    func save(_ seconds: Double, of duration: Double, for key: String) {
        var entries = load()
        if Self.isWorthKeeping(seconds, of: duration) {
            entries[key] = Entry(seconds: seconds, saved: Date())
        } else if entries.removeValue(forKey: key) == nil {
            return
        }
        if entries.count > Self.limit {
            for (old, _) in entries.sorted(by: { $0.value.saved < $1.value.saved }).prefix(entries.count - Self.limit) {
                entries[old] = nil
            }
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }

    func removeAll() { try? FileManager.default.removeItem(at: file) }

    private func load() -> [String: Entry] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    /// Changes when the video is edited. Hashed, so the file doesn't list what was watched.
    static func key(_ source: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: source.path) else { return nil }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return SHA256.hash(data: Data("\(source.path)|\(size)|\(modified)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
