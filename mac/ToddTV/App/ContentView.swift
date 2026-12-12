import AppKit
import SwiftUI
import ToddTVCore

/// The window: the live picture on black, with the floating glass panel, the pill of controls and the
/// now-playing card laid over it (`Mashup.dc.html`). In full screen the picture fills the window, the panel goes,
/// and the pill and card show only while the pointer moves.
struct ContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        GeometryReader { proxy in
            let inset = ShellLayout.videoLeadingInset(
                mode: model.mode, showsSidebar: model.showsSidebar, isFullscreen: model.isFullscreen)

            ZStack(alignment: .topLeading) {
                Theme.window

                VideoArea(controller: model.player, leadingInset: inset)

                // While the Guide is open the picture is behind the whole window, so it is dimmed to a faint glow
                // around the panel and behind its glass.
                Color.black
                    .opacity(model.mode == .guide && !model.isFullscreen ? 0.86 : 0)
                    .allowsHitTesting(false)
                    .animation(Theme.Layout.panelAnimation, value: model.mode)
                    .animation(Theme.Layout.panelAnimation, value: model.isFullscreen)

                GlassGroup {
                    ZStack(alignment: .topLeading) {
                        if !model.isFullscreen {
                            FloatingPanel(model: model, windowWidth: proxy.size.width)
                            SidebarToggleButton(model: model)
                        }
                        if model.isChromeVisible {
                            ControlPill(model: model)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                .padding(.top, 8)
                                .padding(.trailing, 16)
                                .transition(.opacity)
                            if model.mode == .channels || model.isFullscreen, let channel = model.player.activeChannel {
                                CardStack(model: model, channel: channel)
                                    .padding(.leading, inset + Theme.Layout.cardGap)
                                    .padding(.trailing, Theme.Layout.cardGap)
                                    .padding(.bottom, Theme.Layout.cardGap)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                                    .transition(.opacity)
                            }
                        }
                        if let toast = model.toast {
                            Toast(text: toast)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                .padding(.top, 48)
                                .padding(.trailing, 16)
                                .transition(.opacity)
                        }
                    }
                }
            }
        }
        .ignoresSafeArea()
        .foregroundStyle(Theme.text)
        .font(.system(size: 13))
        .background(WindowHost(model: model))
        .animation(.easeInOut(duration: 0.2), value: model.toast)
        .animation(.easeInOut(duration: 0.2), value: model.player.activeChannel?.id)
    }
}

/// The encoding readout over the now-playing card, both at the bottom of the picture's area.
private struct CardStack: View {
    let model: AppModel
    let channel: Channel

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            EncodingReadout(controller: model.player)
                .padding(.trailing, 6)
            NowPlayingCard(model: model, channel: channel)
        }
    }
}

/// The floating glass panel: the sidebar and the channel list, or the sidebar and the guide.
private struct FloatingPanel: View {
    @Bindable var model: AppModel
    let windowWidth: CGFloat

    var body: some View {
        let width = ShellLayout.panelWidth(mode: model.mode, showsSidebar: model.showsSidebar, windowWidth: windowWidth)
        let shape = RoundedRectangle(cornerRadius: Theme.Layout.panelRadius, style: .continuous)

        HStack(spacing: 0) {
            // The sidebar slides away by shrinking its slot; its content keeps its own width and is clipped.
            HStack(spacing: 0) {
                Sidebar(model: model.library)
                Theme.hairline.frame(width: CGFloat(ShellLayout.dividerWidth))
            }
            .frame(width: model.showsSidebar ? Theme.Layout.sidebarWidth + CGFloat(ShellLayout.dividerWidth) : 0, alignment: .leading)
            .clipped()
            .opacity(model.showsSidebar ? 1 : 0)
            .allowsHitTesting(model.showsSidebar)
            .accessibilityHidden(!model.showsSidebar)

            switch model.mode {
            case .channels:
                ChannelColumn(model: model)
                    .transition(.opacity)
            case .guide:
                GuideView(model: model)
                    .transition(.opacity)
            }
        }
        .frame(width: width, alignment: .leading)
        .frame(maxHeight: .infinity)
        .clipShape(shape)
        .floatingGlass(in: shape, tint: Theme.panelTint)
        .padding(.leading, Theme.Layout.panelMargin)
        .padding(.top, Theme.Layout.panelTop)
        .padding(.bottom, Theme.Layout.panelMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The sidebar button right after the traffic lights (x ≈ 84, top ≈ 9).
private struct SidebarToggleButton: View {
    let model: AppModel

    var body: some View {
        let label = model.showsSidebar ? "Hide Sidebar" : "Show Sidebar"
        Button { model.toggleSidebar() } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 14, weight: .regular))
                .frame(width: 34, height: 26)
                .background(
                    Color.white.opacity(model.showsSidebar ? 0.16 : 0.07),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.borderless)
        .hoverHighlight(cornerRadius: 7)
        .help("\(label) (⌃⌘S)")
        .accessibilityLabel(label)
        .padding(.leading, 84)
        .padding(.top, 9)
    }
}

/// A short message under the pill.
private struct Toast: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .floatingGlass(in: Capsule(), tint: Theme.cardTint)
            .accessibilityAddTraits(.updatesFrequently)
    }
}
