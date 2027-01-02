import AVFoundation
import AVKit
import SwiftUI

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    final class LayerView: NSView {
        let playerLayer = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            layer = playerLayer
            wantsLayer = true
            playerLayer.videoGravity = .resizeAspect
        }
        required init?(coder: NSCoder) { nil }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.toggleFullScreen(nil) } else { super.mouseDown(with: event) }
        }
    }

    func makeNSView(context: Context) -> LayerView {
        let view = LayerView()
        view.playerLayer.player = player
        return view
    }
    func updateNSView(_ view: LayerView, context: Context) {}
}

/// The system AirPlay button and device list.
struct RoutePicker: NSViewRepresentable {
    let player: AVPlayer
    /// Called when the device list opens and closes.
    let onChoosing: (Bool) -> Void

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var onChoosing: (Bool) -> Void
        init(_ onChoosing: @escaping (Bool) -> Void) { self.onChoosing = onChoosing }
        func routePickerViewWillBeginPresentingRoutes(_ view: AVRoutePickerView) { onChoosing(true) }
        func routePickerViewDidEndPresentingRoutes(_ view: AVRoutePickerView) { onChoosing(false) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onChoosing) }

    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.player = player
        view.delegate = context.coordinator
        view.isRoutePickerButtonBordered = false
        view.setRoutePickerButtonColor(.white, for: .normal)
        view.toolTip = "AirPlay"
        return view
    }
    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        view.setRoutePickerButtonColor(NSColor(SettingsStyle.accent), for: .active)
    }
}
