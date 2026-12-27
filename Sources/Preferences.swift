import Foundation

enum Pref {
    static let volume = "volume", muted = "muted", loop = "loop", skipSeconds = "skipSeconds"
    static let autoplay = "autoplay", quality = "conversionQuality", cacheLimitGB = "cacheLimitGB"

    static func register() {
        UserDefaults.standard.register(defaults: [
            volume: 1.0, muted: false, loop: false, skipSeconds: 10,
            autoplay: true, quality: ConversionQuality.best.rawValue, cacheLimitGB: 20,
        ])
    }

    static var conversionQuality: ConversionQuality {
        ConversionQuality(rawValue: UserDefaults.standard.string(forKey: quality) ?? "") ?? .best
    }
    static var cacheLimit: Int64 { Int64(UserDefaults.standard.integer(forKey: cacheLimitGB)) * 1_000_000_000 }
}
