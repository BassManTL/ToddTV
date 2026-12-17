import SwiftUI

/// The live picture, laid out (aspect-fit) in the area to the right of the panel, and the overlays that stand in
/// for it when there is none. The area grows when the panel shrinks, and fills the window in full screen.
struct VideoArea: View {
    let controller: PlayerController
    /// How far in from the window's left edge the area starts.
    let leadingInset: CGFloat

    var body: some View {
        ZStack {
            VideoSurface(player: controller.videoPlayer, isVisible: controller.screen.isVideoVisible)
            PlayerOverlay(controller: controller)
        }
        .padding(.leading, leadingInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Video")
    }
}
