import SwiftUI

/// What the video area says when there is no picture: "Choose a channel to watch", "Connecting…", or
/// "Playback unavailable". Centered in the area, over the window's black.
struct PlayerOverlay: View {
    let controller: PlayerController

    var body: some View {
        Group {
            switch controller.screen.panel {
            case .idle:
                IdleOverlay(status: controller.screen.statusText)
            case .loading:
                LoadingOverlay(status: controller.screen.statusText)
            case .error:
                ErrorOverlay(channelName: controller.screen.errorChannelName)
            case .video:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// "Choose a channel to watch" (`IdlePanel`), with the status line the player leaves ("Playback ended.").
struct IdleOverlay: View {
    let status: String?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "play.tv")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Theme.tertiaryText)
                .accessibilityHidden(true)
            Text("Choose a channel to watch")
                .font(.system(size: 23, weight: .semibold))
            Text("Select a channel in the library to start playback.")
                .foregroundStyle(Theme.secondaryText)
            if let status {
                Text(status)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.top, 2)
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .accessibilityElement(children: .combine)
    }
}

/// "Connecting…" (`LoadingPanel`), with the status line a resync or an A/V sync change leaves.
struct LoadingOverlay: View {
    let status: String?

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            Text("Connecting…")
                .font(.system(size: 23, weight: .semibold))
            Text(status ?? "Starting the channel…")
                .foregroundStyle(Theme.secondaryText)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .accessibilityElement(children: .combine)
    }
}

/// "Playback unavailable" (`PlaybackErrorPanel`).
struct ErrorOverlay: View {
    let channelName: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Theme.errorText)
                .accessibilityHidden(true)
            Text("Playback unavailable")
                .font(.system(size: 23, weight: .semibold))
            Text(channelName)
                .fontWeight(.semibold)
            Text("Select this channel again to retry, or choose another channel.")
                .foregroundStyle(Theme.errorText)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 420)
        .padding(24)
        .accessibilityElement(children: .combine)
    }
}
