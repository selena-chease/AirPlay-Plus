import SwiftUI

struct PlayerView: View {
    @EnvironmentObject var model: PlayerModel
    @State private var controlsVisible = true
    @State private var overControls = false
    @State private var pointerInside = false
    @State private var hideTask: Task<Void, Never>?

    /// Controls stay up whenever there's no moving picture to cover.
    private var showsControls: Bool { controlsVisible || !model.isPlaying || model.isAirPlaying }

    var body: some View {
        ZStack(alignment: .bottom) {
            PlayerSurface(player: model.player)
            if let attempt = model.reconnectAttempt {
                VStack(spacing: 12) {
                    Image(systemName: "airplay.video").font(.system(size: 56, weight: .light)).foregroundStyle(.secondary)
                    Text("AirPlay connection lost").font(.title3.weight(.semibold))
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(attempt == 0 ? "Reconnecting soon…"
                             : "Reconnecting… (attempt \(attempt) of \(model.reconnector.schedule.count))")
                            .foregroundStyle(.secondary)
                    }
                    Button("Play on This Mac") { model.playOnThisMac() }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
            } else if model.isAirPlaying {
                VStack(spacing: 12) {
                    Image(systemName: "airplay.video").font(.system(size: 56, weight: .light))
                    Text(model.title).font(.title3.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                    Text("Playing over AirPlay").foregroundStyle(.secondary)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .allowsHitTesting(false)
            }
            ControlBar()
                .onHover { over in
                    overControls = over
                    // The pointer may have left the window as well, and then nothing else would hide them.
                    if !over { revealControls() }
                }
                .padding(16)
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(showsControls)
        }
        .animation(.easeInOut(duration: 0.2), value: showsControls)
        .onContinuousHover { phase in
            if case .active = phase {
                pointerInside = true
                revealControls()
            } else {
                pointerInside = false
            }
        }
        .onChange(of: model.isPlaying) { revealControls() }
        .onAppear(perform: revealControls)
        .onDisappear { hideTask?.cancel() }
    }

    private func revealControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, !overControls else { return }
            controlsVisible = false
            if pointerInside, model.isPlaying, !model.isAirPlaying { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }
}

private struct ControlBar: View {
    @EnvironmentObject var model: PlayerModel
    @AppStorage(Pref.skipSeconds) private var skipSeconds = 10

    var body: some View {
        VStack(spacing: 10) {
            if model.airPlayMayFail {
                Text("Playing the original file. Your AirPlay device may not support it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if model.lostAirPlay {
                Text("The AirPlay device couldn’t be reached. Choose it again, or press Play to watch here.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if model.isAddingSubtitles {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Adding subtitles…").font(.callout).foregroundStyle(.secondary)
                }
            }
            PositionBar(clock: model.clock)
            HStack(spacing: 14) {
                HStack(spacing: 8) {
                    button(model.isMuted || model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                           model.isMuted ? "Unmute" : "Mute") { model.isMuted.toggle() }
                        .frame(width: 24)
                    Slider(value: Binding(get: { model.isMuted ? 0 : model.volume },
                                          set: { model.volume = $0; model.isMuted = false }), in: 0...1)
                        .controlSize(.small).frame(width: 90).accessibilityLabel("Volume")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 18) {
                    if model.playlist.count > 1 {
                        button("backward.end.fill", "Previous video") { model.previous() }
                    }
                    button("gobackward", "Back \(skipSeconds) seconds") { model.skip(-model.skipSeconds) }
                    button(model.isPlaying ? "pause.fill" : "play.fill", model.isPlaying ? "Pause" : "Play") { model.togglePlay() }
                        .font(.system(size: 26)).frame(width: 32)
                    button("goforward", "Forward \(skipSeconds) seconds") { model.skip(model.skipSeconds) }
                    if model.playlist.count > 1 {
                        button("forward.end.fill", "Next video") { model.next() }.disabled(!model.hasNext)
                    }
                }

                HStack(spacing: 14) {
                    OptionsMenu()
                    RoutePicker(player: model.player, onChoosing: model.choosingDevice).frame(width: 26, height: 26).accessibilityLabel("AirPlay")
                    button("arrow.up.left.and.arrow.down.right", "Full screen") {
                        NSApp.keyWindow?.toggleFullScreen(nil)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.system(size: 16))
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: 680)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

/// The only part of the controls that follows the clock.
private struct PositionBar: View {
    @EnvironmentObject var model: PlayerModel
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        VStack(spacing: 10) {
            if let resume = model.resumeTime {
                HStack(spacing: 10) {
                    Text("Continues at \(timeLabel(resume)) once that part is converted (\(timeLabel(clock.convertedTime ?? 0)) so far).")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Start Over") { model.startOver() }.controlSize(.small)
                }
            } else if let converted = clock.convertedTime {
                Text("Still converting. You can skip ahead to \(timeLabel(max(converted - 2, 0))).")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Text(timeLabel(clock.time))
                Slider(value: Binding(get: { min(clock.time, max(clock.duration, 0.1)) }, set: { model.scrub(to: $0) }),
                       in: 0...max(clock.duration, 0.1)) { editing in
                    if !editing { model.endScrubbing() }
                }
                .accessibilityLabel("Position")
                .accessibilityValue(timeLabel(clock.time))
                Text(timeLabel(clock.duration))
            }
            .font(.callout.monospacedDigit())
        }
    }
}

private struct OptionsMenu: View {
    @EnvironmentObject var model: PlayerModel

    var body: some View {
        Menu {
            Picker("Speed", selection: $model.speed) {
                ForEach(PlayerModel.speeds, id: \.self) { Text(speedLabel($0)).tag($0) }
            }
            if model.audioOptions.count > 1 {
                Picker("Audio", selection: Binding(get: { model.selectedAudio ?? -1 }, set: { model.selectAudio($0) })) {
                    ForEach(model.audioOptions) { Text($0.title).tag($0.id) }
                }
            }
            if !model.subtitleOptions.isEmpty {
                Picker("Subtitles", selection: Binding(get: { model.selectedSubtitle ?? -1 },
                                                       set: { model.selectSubtitle($0 < 0 ? nil : $0) })) {
                    Text("Off").tag(-1)
                    ForEach(model.subtitleOptions) { Text($0.title).tag($0.id) }
                }
            }
            Button("Add Subtitle File…") { model.showSubtitlePanel() }.disabled(model.isAddingSubtitles)
            Divider()
            Toggle("Loop", isOn: $model.loops)
        } label: {
            Image(systemName: "gearshape.fill")
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Playback options").accessibilityLabel("Playback options")
    }
}

func timeLabel(_ seconds: Double) -> String {
    let total = seconds.isFinite ? max(0, Int(seconds)) : 0
    let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}
