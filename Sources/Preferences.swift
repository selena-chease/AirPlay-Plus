import Foundation

enum Pref {
    static let volume = "volume", muted = "muted", loop = "loop", skipSeconds = "skipSeconds"
    static let autoplay = "autoplay", quality = "conversionQuality", cacheLimitGB = "cacheLimitGB"
    static let mode = "conversionMode"
    static let rememberPosition = "rememberPosition", continueInFolder = "continueInFolder"
    static let appIcon = "appIcon", accentColor = "accentColor"

    static func register() {
        UserDefaults.standard.register(defaults: [
            volume: 1.0, muted: false, loop: false, skipSeconds: 10,
            autoplay: true, quality: ConversionQuality.best.rawValue, cacheLimitGB: 20,
            mode: ConversionMode.standard.rawValue,
            rememberPosition: true, continueInFolder: false,
            appIcon: AppIcon.classic.rawValue,
        ])
    }

    static var conversionQuality: ConversionQuality {
        ConversionQuality(rawValue: UserDefaults.standard.string(forKey: quality) ?? "") ?? .best
    }
    static var selectedAppIcon: AppIcon {
        AppIcon(rawValue: UserDefaults.standard.string(forKey: appIcon) ?? "") ?? .classic
    }
    static var conversionMode: ConversionMode {
        ConversionMode(rawValue: UserDefaults.standard.string(forKey: mode) ?? "") ?? .standard
    }
    static var cacheLimit: Int64 { Int64(UserDefaults.standard.integer(forKey: cacheLimitGB)) * 1_000_000_000 }
}
