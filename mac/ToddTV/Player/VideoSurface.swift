import AVFoundation
import AppKit
import SwiftUI

/// The video layer (`NativeVideoHost`): an `AVPlayerLayer` with no background of its own (the window's black
/// shows around the picture), scaled to fit (`CompositionStretch.Uniform` is `.resizeAspect`). It stays hidden until `isVisible`, which the controller
/// sets once the player is playing and reports a picture size (`ShowVideoWhenAvailable`).
struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer?
    let isVisible: Bool

    func makeNSView(context: Context) -> PlayerLayerView {
        PlayerLayerView()
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
        }
        view.isHidden = !isVisible
    }

    static func dismantleNSView(_ view: PlayerLayerView, coordinator: ()) {
        view.playerLayer.player = nil
    }
}

/// A view whose backing layer is the `AVPlayerLayer`, so AppKit keeps the layer the size of the view.
final class PlayerLayerView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    override func makeBackingLayer() -> CALayer {
        playerLayer
    }

    private func setUp() {
        playerLayer.videoGravity = .resizeAspect
        wantsLayer = true
    }
}
