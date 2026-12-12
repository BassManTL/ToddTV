import SwiftUI
import ToddTVCore

/// The A/V Sync popup (`AudioSyncPopup` in `MainWindow.xaml`): the offset, the earlier and later steps, and
/// Reset and Apply, in a native popover.
struct AudioSyncPopover: View {
    let controller: PlayerController

    var body: some View {
        let display = controller.audioSyncDisplay
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("Audio Sync")
                    .font(.headline)
                Spacer(minLength: 0)
                Text(display.offsetText)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(Theme.accent)
            }
            Text("50 ms per step. Changes take effect only when you Apply.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 7)
                .padding(.bottom, 10)

            HStack(spacing: 8) {
                Button { controller.audioEarlier() } label: {
                    Text("Audio Earlier").frame(maxWidth: .infinity)
                }
                .disabled(!display.isEarlierEnabled)
                Button { controller.audioLater() } label: {
                    Text("Audio Later").frame(maxWidth: .infinity)
                }
                .disabled(!display.isLaterEnabled)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Reset") { controller.resetAudioSync() }
                    .disabled(!display.isResetEnabled)
                Button("Apply") { controller.applyAudioSync() }
                    .disabled(!display.isApplyEnabled)
            }
            .padding(.top, 9)

            Text(display.statusText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
        .buttonStyle(.bordered)
        // `Width="310"` includes the padding.
        .frame(width: 310 - 2 * 14, alignment: .leading)
        .padding(14)
    }
}
