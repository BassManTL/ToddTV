import SwiftUI
import ToddTVCore

/// Under the grid: a small live picture of what is playing, then the selected show (its channel's tile, the
/// title, "<channel> · <time> · <status>") and the button that watches its channel.
struct GuideDetailStrip: View {
    let model: AppModel

    var body: some View {
        let guide = model.guide

        HStack(spacing: 14) {
            LivePreview(controller: model.player)

            if let selection = guide.selection, let details = guide.selectionDetails {
                ChannelTile(name: selection.channel.name, logo: selection.channel.logo, size: 40, cornerRadius: 10, fontSize: 14)
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(details.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    (Text("\(details.channelName) \u{B7} \(details.timeSpan) \u{B7} ").foregroundStyle(Theme.secondaryText)
                        + Text(details.status).fontWeight(.semibold).foregroundStyle(Theme.accent))
                        .font(.system(size: 12))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Selected show")
                .accessibilityValue(details.accessibilityLabel)

                Button { model.watch(selection.channel, selection.listing) } label: {
                    Text("Watch \(selection.channel.name)")
                        .lineLimit(1)
                        .frame(maxWidth: 260)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(WatchButtonStyle())
                .help("Play \(selection.channel.name) and go back to the channel list")
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Pick a show")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Select a show in the grid to see when it is on.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.top, 12)
        .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
        .padding(.top, 8)
    }
}

/// The accent-filled button: dark text on the teal (white would be 2:1), a little lighter under the pointer.
private struct WatchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Hovering { isHovering in
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(GuideStyle.onAccent)
                .padding(.horizontal, 16)
                .frame(height: 32)
                .background(
                    Theme.accent.opacity(configuration.isPressed ? 0.8 : isHovering ? 0.92 : 1),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    private struct Hovering<Content: View>: View {
        @State private var isHovering = false
        @ViewBuilder let content: (Bool) -> Content

        var body: some View {
            content(isHovering).onHover { isHovering = $0 }
        }
    }
}

/// The playing channel's picture, 112 × 63: the same player as the window's picture, in a second layer. It
/// carries the LIVE badge and the channel's name, or says that nothing is playing.
private struct LivePreview: View {
    let controller: PlayerController

    var body: some View {
        ZStack {
            Color(hex: 0x050506)
            VideoSurface(player: controller.videoPlayer, isVisible: controller.screen.isVideoVisible)
            if let channel = controller.activeChannel {
                VStack(alignment: .leading, spacing: 0) {
                    Text("LIVE")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Theme.live, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                    Spacer(minLength: 0)
                    // "Playing", so the name reads as what is on the picture, not as the selected show's channel.
                    // It sits on black at 70%: over a white picture that is still 5.5:1.
                    Text("Playing · \(channel.name)")
                        .font(.system(size: 11))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Text("Nothing playing")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiaryText)
            }
        }
        .frame(width: GuideStyle.previewSize.width, height: GuideStyle.previewSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(controller.activeChannel.map { "Live preview, playing \($0.name)" } ?? "Nothing is playing")
    }
}
