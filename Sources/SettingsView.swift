import SwiftUI

enum AirPlaySettingsPage: SettingsPage {
    case playback, conversion, appearance, support

    var title: String {
        switch self {
        case .playback: "Playback"
        case .conversion: "Conversion"
        case .appearance: "Appearance"
        case .support: "Support"
        }
    }

    var symbol: String {
        switch self {
        case .playback: "play.fill"
        case .conversion: "arrow.triangle.2.circlepath"
        case .appearance: "paintbrush.fill"
        case .support: "heart.fill"
        }
    }

    var tint: Color {
        switch self {
        case .playback: SettingsStyle.accent
        case .conversion: SettingsStyle.teal
        case .appearance: SettingsStyle.pink
        case .support: SettingsStyle.red
        }
    }
}

extension AppIcon: AppIconChoice {}

struct SettingsView: View {
    @State var page = AirPlaySettingsPage.playback
    @AppStorage(Pref.autoplay) private var autoplay = true
    @AppStorage(Pref.rememberPosition) private var rememberPosition = true
    @AppStorage(Pref.continueInFolder) private var continueInFolder = false
    @AppStorage(Pref.skipSeconds) private var skipSeconds = 10
    @AppStorage(Pref.quality) private var quality = ConversionQuality.best.rawValue
    @AppStorage(Pref.mode) private var mode = ConversionMode.standard.rawValue
    @AppStorage(Pref.cacheLimitGB) private var cacheLimitGB = 20
    @AppStorage(Pref.appIcon) private var appIcon = AppIcon.classic.rawValue
    @AppStorage(Pref.accentColor) private var accentColor = ""
    @State private var cacheSize: Int64 = 0
    @State private var ffmpeg = FFmpeg.locate()

    var body: some View {
        SettingsShell(appName: "AirPlay Plus", subtitle: "Settings", icon: Self.thumbnails[AppIcon(rawValue: appIcon) ?? .classic] ?? NSApp.applicationIconImage,
                      selection: $page) { page in
            switch page {
            case .playback: playback
            case .conversion: conversion
            case .appearance: appearance
            case .support: support
            }
        }
        .modifier(SettingsWindowStyle())
        .onAppear(perform: refresh)
        .onChange(of: page) { refresh() }
    }

    @ViewBuilder private var playback: some View {
        SettingsCard("Opening videos") {
            SettingsToggle("Start playing when a video opens", isOn: $autoplay)
            SettingsToggle("Remember playback position", subtitle: "Videos continue where you left them. Turning this off forgets all positions.", isOn: $rememberPosition)
                .onChange(of: rememberPosition) { if !rememberPosition { PlaybackPositions.shared.removeAll() } }
            SettingsToggle("Continue with the next video in the folder", subtitle: "When a video ends, the next one by name starts", isOn: $continueInFolder)
        }
        SettingsCard("Controls") {
            SettingsPicker("Skip buttons and arrow keys", subtitle: "How far one press skips back or forward", selection: $skipSeconds) {
                ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) seconds").tag($0) }
            }
        }
    }

    @ViewBuilder private var conversion: some View {
        SettingsCard("Converting") {
            SettingsPicker("When a video needs converting", subtitle: mode == ConversionMode.instant.rawValue
                           ? "Playback starts within seconds and the video is converted while it plays. You can skip ahead as far as it has been converted. The result isn’t kept."
                           : "Playback starts when the whole video has been converted. The result is kept, so the same video opens straight away next time.",
                           selection: $mode) {
                ForEach(ConversionMode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            SettingsPicker("Quality when re-encoding", subtitle: "Used when the picture can’t be copied as it is", selection: $quality) {
                ForEach(ConversionQuality.allCases) { Text($0.title).tag($0.rawValue) }
            }
            SettingsRow("FFmpeg", subtitle: ffmpeg?.ffmpeg.path ?? "Converts videos that AirPlay can’t play. Install it with “\(FFmpeg.installCommand)”.") {
                Text(ffmpeg == nil ? "Not installed" : "Installed")
                    .font(.system(size: 12))
                    .foregroundStyle(ffmpeg == nil ? SettingsStyle.orangeText : SettingsStyle.greenText)
                    .fixedSize()
            }
            .textSelection(.enabled)
        }
        SettingsCard("Prepared videos") {
            SettingsPicker("Keep up to", subtitle: "The least recently played videos are removed first", selection: $cacheLimitGB) {
                ForEach([5, 20, 50, 100], id: \.self) { Text("\($0) GB").tag($0) }
            }
            SettingsRow("Using \(cacheSize.formatted(.byteCount(style: .file)))", subtitle: "Your original videos are never changed") {
                SettingsButton("Clear") {
                    ConversionCache.shared.trim(to: 0, keeping: PlayerModel.shared.fileInUse)
                    refresh()
                }
                .disabled(cacheSize == 0)
            }
        }
    }

    @ViewBuilder private var appearance: some View {
        SettingsCard("Color") {
            SettingsAccentPicker(title: "Accent color", subtitle: accentColor.isEmpty ? "Follows the accent color of macOS" : "Highlights buttons, sliders and selections",
                                 systemName: "System color", selection: Binding(
                get: { AccentColor.hex(from: accentColor) },
                set: { accentColor = AccentColor.text($0); AccentColor.shared.custom = $0 }
            ))
        }
        SettingsCard("App icon") {
            SettingsIconPicker(selection: Binding(
                get: { AppIcon(rawValue: appIcon) ?? .classic },
                set: { appIcon = $0.rawValue; $0.apply() }
            ))
        }
    }

    private var support: some View {
        SettingsCard("AirPlay Plus") {
            linkRow("GitHub", subtitle: "Source code, new versions and issue reports", url: "https://github.com/selena-chease/AirPlay-Plus")
            linkRow("Buy Me a Coffee", subtitle: "Support the development of AirPlay Plus", url: "https://buymeacoffee.com/waikiki.com")
        }
    }

    private func linkRow(_ title: String, subtitle: String, url: String) -> some View {
        SettingsRow(title, subtitle: subtitle) {
            SettingsButton("Open") { if let url = URL(string: url) { NSWorkspace.shared.open(url) } }
                .help(url)
                .accessibilityLabel("Open: \(title)")
        }
    }

    private static let thumbnails: [AppIcon: NSImage] = Dictionary(
        uniqueKeysWithValues: AppIcon.allCases.compactMap { icon in icon.image(px: 128).map { (icon, $0) } })

    private func refresh() {
        cacheSize = ConversionCache.shared.totalSize
        ffmpeg = FFmpeg.locate()
    }
}
