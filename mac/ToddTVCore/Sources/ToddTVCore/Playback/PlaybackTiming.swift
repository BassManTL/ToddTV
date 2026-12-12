import Foundation

/// The waits in `MainWindow.xaml.cs`.
public enum PlaybackTiming {
    /// How long a stream must play with no picture before the readout says so
    /// (`Task.Delay(TimeSpan.FromSeconds(5))` in `ShowDelayedVideoNoticeAsync`).
    public static let videoNoticeDelay: Duration = .seconds(5)
    /// The pause between tearing a channel down and starting it again on a resync, reset or apply
    /// (`Task.Delay(TimeSpan.FromMilliseconds(250))` in `ReconnectCurrentChannelAsync`).
    public static let reconnectDelay: Duration = .milliseconds(250)
}
