import SwiftUI

struct SettingsView: View {
    @AppStorage(Pref.autoplay) private var autoplay = true
    @AppStorage(Pref.rememberPosition) private var rememberPosition = true
    @AppStorage(Pref.continueInFolder) private var continueInFolder = false
    @AppStorage(Pref.skipSeconds) private var skipSeconds = 10
    @AppStorage(Pref.quality) private var quality = ConversionQuality.best.rawValue
    @AppStorage(Pref.mode) private var mode = ConversionMode.standard.rawValue
    @AppStorage(Pref.cacheLimitGB) private var cacheLimitGB = 20
    @AppStorage(Pref.appIcon) private var appIcon = AppIcon.classic.rawValue
    @State private var cacheSize: Int64 = 0
    @State private var ffmpeg = FFmpeg.locate()

    var body: some View {
        Form {
            Section("Playback") {
                Toggle("Start playing when a video opens", isOn: $autoplay)
                Toggle(isOn: $rememberPosition) {
                    Text("Remember playback position")
                    Text("Videos continue where you left them. Turning this off forgets all positions.")
                }
                .onChange(of: rememberPosition) { if !rememberPosition { PlaybackPositions.shared.removeAll() } }
                Toggle(isOn: $continueInFolder) {
                    Text("Continue with the next video in the folder")
                    Text("When a video ends, the next one by name starts.")
                }
                Picker("Skip buttons and arrow keys", selection: $skipSeconds) {
                    ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                }
            }
            Section("App icon") {
                HStack(spacing: 0) {
                    ForEach(AppIcon.allCases) { iconButton($0) }
                }
            }
            Section {
                Picker("When a video needs converting", selection: $mode) {
                    ForEach(ConversionMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Quality when re-encoding", selection: $quality) {
                    ForEach(ConversionQuality.allCases) { Text($0.title).tag($0.rawValue) }
                }
                LabeledContent("FFmpeg", value: ffmpeg?.ffmpeg.path ?? "Not installed. Run “\(FFmpeg.installCommand)”.")
            } header: {
                Text("Conversion")
            } footer: {
                Text(mode == ConversionMode.instant.rawValue
                     ? "Playback starts within seconds and the video is converted while it plays. You can skip ahead as far as it has been converted. The result isn’t kept."
                     : "Playback starts when the whole video has been converted. The result is kept, so the same video opens straight away next time.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section("Prepared videos") {
                Picker("Keep up to", selection: $cacheLimitGB) {
                    ForEach([5, 20, 50, 100], id: \.self) { Text("\($0) GB").tag($0) }
                }
                LabeledContent("Using \(cacheSize.formatted(.byteCount(style: .file)))") {
                    Button("Clear") {
                        ConversionCache.shared.trim(to: 0, keeping: PlayerModel.shared.fileInUse)
                        refresh()
                    }
                    .disabled(cacheSize == 0)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: refresh)
    }

    private func iconButton(_ icon: AppIcon) -> some View {
        let isSelected = appIcon == icon.rawValue
        return Button {
            appIcon = icon.rawValue
            icon.apply()
        } label: {
            VStack(spacing: 4) {
                if let image = Self.thumbnails[icon] {
                    Image(nsImage: image).resizable().frame(width: 52, height: 52)
                }
                Text(icon.title).font(.caption)
            }
            .padding(4)
            .background(isSelected ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static let thumbnails: [AppIcon: NSImage] = Dictionary(
        uniqueKeysWithValues: AppIcon.allCases.compactMap { icon in icon.image(px: 128).map { (icon, $0) } })

    private func refresh() {
        cacheSize = ConversionCache.shared.totalSize
        ffmpeg = FFmpeg.locate()
    }
}
