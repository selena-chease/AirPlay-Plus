import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: PlayerModel
    @State private var isDropTarget = false

    var body: some View {
        ZStack {
            Color.black
            switch model.phase {
            case .empty: EmptyStateView()
            case .preparing(let copying, let progress): PreparingView(copying: copying, progress: progress)
            case .ready: PlayerView()
            case .failed(let message, let needsFFmpeg): FailureView(message: message, needsFFmpeg: needsFFmpeg)
            }
            if isDropTarget {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(SettingsStyle.accent, lineWidth: 4)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .navigationTitle(model.title)
        .dropDestination(for: URL.self) { urls, _ in model.open(urls) } isTargeted: { isDropTarget = $0 }
        .alert("Can’t add subtitles", isPresented: Binding(get: { model.subtitleError != nil },
                                                            set: { if !$0 { model.subtitleError = nil } })) {
        } message: { Text(model.subtitleError ?? "") }
    }
}

private struct EmptyStateView: View {
    @EnvironmentObject var model: PlayerModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "airplay.video").font(.system(size: 56, weight: .light)).foregroundStyle(.secondary)
            Text("Drop a video here").font(.title2.weight(.semibold))
            Text("MP4, MOV, MKV, AVI, WebM, MTS and more").foregroundStyle(.secondary)
            Button("Open Video…") { model.showOpenPanel() }
                .controlSize(.large).buttonStyle(.borderedProminent).padding(.top, 6)
        }
    }
}

private struct PreparingView: View {
    @EnvironmentObject var model: PlayerModel
    let copying: Bool?
    let progress: Double?

    var body: some View {
        VStack(spacing: 14) {
            Text(model.title).font(.title3.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
            if let copying {
                Group {
                    if let progress {
                        ProgressView(value: progress)
                        Text("\(Int(progress * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                Text(copying ? "Repackaging for AirPlay. The picture isn’t re-encoded."
                             : "Converting to a format AirPlay devices can play. The result is kept for next time.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else {
                ProgressView()
            }
            HStack {
                Button("Cancel") { model.close() }
                if model.canPlayOriginal {
                    Button("Play Original on This Mac") { model.playOriginal() }
                }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: 380)
        .padding(24)
    }
}

private struct FailureView: View {
    @EnvironmentObject var model: PlayerModel
    let message: String
    let needsFFmpeg: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 40, weight: .light)).foregroundStyle(.secondary)
            Text("Can’t play this video").font(.title3.weight(.semibold))
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(8).textSelection(.enabled)
            if needsFFmpeg {
                HStack {
                    Text(FFmpeg.installCommand).font(.body.monospaced()).textSelection(.enabled)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(FFmpeg.installCommand, forType: .string)
                    }
                }
                Text("Run this in Terminal (requires Homebrew), then try again.").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if model.canPlayOriginal { Button("Play Original on This Mac") { model.playOriginal() } }
                if model.current != nil { Button("Try Again") { model.retry() } }
                if model.hasNext { Button("Next Video") { model.next() } }
                Button("Open Another…") { model.showOpenPanel() }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: 480)
        .padding(24)
    }
}
