import SwiftUI
import ToddTVCore

/// The glass card at the bottom of the picture: the channel, what is on now with a progress bar, what is next,
/// "Full schedule →" when the channel has a guide, and the sound (`playing` in the mockup).
struct NowPlayingCard: View {
    let model: AppModel
    let channel: Channel

    var body: some View {
        let controller = model.player
        let content = controller.nowPlayingCard ?? .none

        HStack(spacing: 18) {
            ChannelTile(name: channel.name, logo: channel.logo, size: 46, cornerRadius: 11, fontSize: 15)
                .frame(width: 46, height: 46)
                .accessibilityHidden(true)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) {
                    NowColumn(channelName: channel.name, content: content)
                    NextColumn(content: content, hasGuide: channel.guide != nil) { model.showGuide() }
                        .frame(width: 190, alignment: .leading)
                }
                NowColumn(channelName: channel.name, content: content)
            }

            SoundControls(controller: controller)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .floatingGlass(
            in: RoundedRectangle(cornerRadius: Theme.Layout.cardRadius, style: .continuous),
            tint: Theme.cardTint)
        .onHover { model.isPointerOverChrome = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now playing")
    }
}

/// The channel's name with the LIVE badge, what is on now, and how far through it is.
private struct NowColumn: View {
    let channelName: String
    let content: NowPlayingCardContent

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(channelName)
                    .font(.system(size: 17, weight: .bold))
                    .lineLimit(1)
                Text("LIVE")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Theme.live, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .fixedSize()
            }
            HStack(spacing: 0) {
                if content.hasNow {
                    Text(NowPlayingCardContent.nowLabel)
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.accent)
                        .fixedSize()
                }
                Text(content.nowRest)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
            .font(.system(size: 12))
            .padding(.top, 3)

            ProgramProgressBar(progress: content.progress)
                .padding(.top, 8)
        }
        .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// "Next · 3:05 PM", its title, and the link to the guide. A channel without a guide has no link: its schedule
/// would only say "No guide info for this channel" again.
private struct NextColumn: View {
    let content: NowPlayingCardContent
    let hasGuide: Bool
    let showGuide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(content.nextHeading)
                .fontWeight(.semibold)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
            Text(content.nextLine)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .padding(.top, 3)
            if hasGuide {
                Button(action: showGuide) {
                    Text("Full schedule →").foregroundStyle(Theme.accent)
                }
                .buttonStyle(.link)
                .padding(.top, 4)
                .help("Show the TV guide")
            }
        }
        .font(.system(size: 12))
        .accessibilityElement(children: .contain)
    }
}

/// The mute button and the volume slider.
private struct SoundControls: View {
    @Bindable var controller: PlayerController

    var body: some View {
        HStack(spacing: 8) {
            Button { controller.toggleMute() } label: {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(controller.volume.muteButtonLabel)
            .help(controller.volume.muteButtonLabel)

            Slider(
                value: Binding(get: { controller.volume.level }, set: { controller.setVolume($0) }),
                in: 0...VolumeState.maximumLevel
            )
            .controlSize(.small)
            .tint(Theme.text)
            .frame(width: 84)
            .accessibilityLabel("Volume")
        }
    }

    private var icon: String {
        if controller.volume.isMuted || controller.volume.level == 0 { return "speaker.slash.fill" }
        return controller.volume.level < 40 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"
    }
}

/// "H.264 1216×684 · AAC 48 kHz": just above the card, on a dark capsule so it reads over any picture.
struct EncodingReadout: View {
    let controller: PlayerController

    var body: some View {
        let readout = controller.encoding
        Text(readout.isVisible ? readout.text : " ")
            .font(.system(size: 11))
            .foregroundStyle(Theme.overlayText)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(.black.opacity(0.72), in: Capsule())
            .opacity(readout.isVisible ? 1 : 0)
            .help(readout.tooltip ?? "")
            .accessibilityLabel("Playback encoding")
            .accessibilityValue(readout.text)
            .accessibilityHidden(!readout.isVisible)
    }
}

/// How far through the programme on now it is: a 4 pt bar with the accent filling it. Hidden when there is no
/// programme on now.
private struct ProgramProgressBar: View {
    let progress: Double?

    var body: some View {
        Capsule()
            .fill(Color.white.opacity(0.12))
            .frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: proxy.size.width * (progress ?? 0))
                }
            }
            .opacity(progress == nil ? 0 : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Programme progress")
            .accessibilityValue("\(Int(((progress ?? 0) * 100).rounded())) percent")
            .accessibilityHidden(progress == nil)
    }
}
