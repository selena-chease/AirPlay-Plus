import SwiftUI

struct PlayerCommands: Commands {
    @ObservedObject var model: PlayerModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open…") { model.showOpenPanel() }.keyboardShortcut("o")
            Button("Close Video") { model.close() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(model.phase == .empty)
        }
        CommandMenu("Playback") {
            Group {
                Button(model.isPlaying ? "Pause" : "Play") { model.togglePlay() }.keyboardShortcut(.space, modifiers: [])
                Button("Skip Forward") { model.skip(model.skipSeconds) }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("Skip Back") { model.skip(-model.skipSeconds) }.keyboardShortcut(.leftArrow, modifiers: [])
            }
            .disabled(model.phase != .ready)
            Divider()
            Button("Next Video") { model.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command).disabled(!model.hasNext)
            Button("Previous Video") { model.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command).disabled(model.phase == .empty)
            Divider()
            Picker("Speed", selection: $model.speed) {
                ForEach(PlayerModel.speeds, id: \.self) { Text(speedLabel($0)).tag($0) }
            }
            Toggle("Loop", isOn: $model.loops).keyboardShortcut("l")
            Divider()
            Button("Add Subtitle File…") { model.showSubtitlePanel() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(model.phase != .ready || model.isAddingSubtitles)
            Divider()
            Button("Volume Up") { model.changeVolume(by: 0.05) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("Volume Down") { model.changeVolume(by: -0.05) }.keyboardShortcut(.downArrow, modifiers: [])
            Toggle("Mute", isOn: $model.isMuted).keyboardShortcut("m", modifiers: [])
        }
    }
}

func speedLabel(_ speed: Float) -> String { "\(speed.formatted(.number.precision(.fractionLength(0...2))))×" }
