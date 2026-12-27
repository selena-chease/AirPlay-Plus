import SwiftUI

struct SettingsView: View {
    @AppStorage(Pref.autoplay) private var autoplay = true
    @AppStorage(Pref.skipSeconds) private var skipSeconds = 10
    @AppStorage(Pref.quality) private var quality = ConversionQuality.best.rawValue
    @AppStorage(Pref.cacheLimitGB) private var cacheLimitGB = 20
    @State private var cacheSize: Int64 = 0
    @State private var ffmpeg = FFmpeg.locate()

    var body: some View {
        Form {
            Section("Playback") {
                Toggle("Start playing when a video opens", isOn: $autoplay)
                Picker("Skip buttons and arrow keys", selection: $skipSeconds) {
                    ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                }
            }
            Section("Conversion") {
                Picker("Quality when re-encoding", selection: $quality) {
                    ForEach(ConversionQuality.allCases) { Text($0.title).tag($0.rawValue) }
                }
                LabeledContent("FFmpeg", value: ffmpeg?.ffmpeg.path ?? "Not installed. Run “\(FFmpeg.installCommand)”.")
            }
            Section("Prepared videos") {
                Picker("Keep up to", selection: $cacheLimitGB) {
                    ForEach([5, 20, 50, 100], id: \.self) { Text("\($0) GB").tag($0) }
                }
                LabeledContent("Using \(cacheSize.formatted(.byteCount(style: .file)))") {
                    Button("Clear") {
                        ConversionCache.shared.trim(to: 0, keeping: PlayerModel.shared.playingFile)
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

    private func refresh() {
        cacheSize = ConversionCache.shared.totalSize
        ffmpeg = FFmpeg.locate()
    }
}
