import SwiftUI
import ToddTVCore

/// The row of controls at the top right (the "pill"): A/V Sync, Resync, the favorite star and full screen.
struct ControlPill: View {
    @Bindable var model: AppModel

    var body: some View {
        let controller = model.player
        let playing = controller.activeChannel
        let isFavorite = playing.map { model.library.isFavorite($0) } ?? false
        let favoriteLabel = isFavorite ? "Remove from Favorites" : "Add to Favorites"

        HStack(spacing: 2) {
            AudioSyncButton(controller: controller)

            PillIconButton(
                systemImage: "arrow.clockwise", label: "Resync", help: "Reconnects the current channel",
                isEnabled: controller.canResync
            ) { controller.resync() }

            PillIconButton(
                systemImage: isFavorite ? "star.fill" : "star", label: favoriteLabel,
                help: favoriteLabel, isEnabled: playing != nil,
                iconStyle: isFavorite ? Theme.accent : Theme.text
            ) { model.toggleFavoriteOfPlayingChannel() }

            PillIconButton(
                systemImage: model.isFullscreen
                    ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                label: model.isFullscreen ? "Exit Full Screen" : "Enter Full Screen",
                help: model.isFullscreen ? "Exit Full Screen" : "Enter Full Screen", isEnabled: true
            ) { FullscreenControl.toggle() }
        }
        .padding(.horizontal, 5)
        .frame(height: 32)
        .floatingGlass(in: Capsule(), tint: Theme.cardTint)
        .onHover { model.isPointerOverChrome = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playback controls")
    }
}

/// "A/V Sync" with its icon, or "Sync +200 ms" once an offset is applied; it opens the audio sync popover.
private struct AudioSyncButton: View {
    @Bindable var controller: PlayerController

    var body: some View {
        let display = controller.audioSyncDisplay
        Button {
            controller.isAudioSyncPopoverPresented = true
        } label: {
            Label(display.buttonLabel, systemImage: "waveform")
                .labelStyle(.titleAndIcon)
                .font(.system(size: 12))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .contentShape(Capsule())
        }
        .buttonStyle(.borderless)
        .hoverHighlight(cornerRadius: 13, isActive: display.isButtonEnabled)
        .disabled(!display.isButtonEnabled)
        .help("Pilot timing correction for compatible HLS MPEG-TS streams")
        .popover(isPresented: $controller.isAudioSyncPopoverPresented, arrowEdge: .bottom) {
            AudioSyncPopover(controller: controller)
        }
    }
}

/// A 30 × 26 icon button with an accessibility label and a tooltip.
private struct PillIconButton: View {
    let systemImage: String
    let label: String
    let help: String
    let isEnabled: Bool
    var iconStyle: Color = Theme.text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(iconStyle)
                .frame(width: 30, height: 26)
                .contentShape(Capsule())
        }
        .buttonStyle(.borderless)
        .hoverHighlight(cornerRadius: 13, isActive: isEnabled)
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(label)
    }
}
