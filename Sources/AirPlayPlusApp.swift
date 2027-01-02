import AppKit
import SwiftUI

@main
struct AirPlayPlusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = PlayerModel.shared

    var body: some Scene {
        Window("AirPlay Plus", id: "main") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 640, minHeight: 400)
                .modifier(AccentTint())
        }
        .defaultSize(width: 1040, height: 640)
        .windowStyle(.hiddenTitleBar)
        .commands { PlayerCommands(model: model) }
        Settings { SettingsView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AccentColor.shared.custom = AccentColor.hex(from: UserDefaults.standard.string(forKey: Pref.accentColor))
        ConversionCache.shared.removePartialFiles()
        ConversionCache.shared.removeStreams()
        // A rebuilt or replaced bundle loses its custom icon, so put it back.
        if Pref.selectedAppIcon != .classic { Pref.selectedAppIcon.apply() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        PlayerModel.shared.open(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        PlayerModel.shared.savePosition()
        FFmpeg.terminateAll()
        ConversionCache.shared.removeStreams()
    }
}
