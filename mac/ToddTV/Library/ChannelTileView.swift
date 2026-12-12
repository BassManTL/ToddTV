import AppKit
import SwiftUI
import ToddTVCore

/// A channel's tile: its logo, or its initials on a colour picked from its name. Drawn with AppKit so a list of
/// 30,000 rows can reuse it without a SwiftUI view per row.
final class ChannelTileView: NSView {
    private let initialsField = NSTextField(labelWithString: "")
    private let logoLayer = CALayer()
    private let cornerRadius: CGFloat
    private var logoTask: Task<Void, Never>?
    private var logoURL: URL?

    /// - Parameters:
    ///   - cornerRadius: 7 for the list's 28 pt tile, 11 for the card's 46 pt one.
    ///   - fontSize: the initials' size.
    init(cornerRadius: CGFloat, fontSize: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        initialsField.font = .systemFont(ofSize: fontSize, weight: .bold)
        initialsField.textColor = .white
        initialsField.alignment = .center
        initialsField.drawsBackground = false
        initialsField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(initialsField)
        NSLayoutConstraint.activate([
            initialsField.centerXAnchor.constraint(equalTo: centerXAnchor),
            initialsField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        logoLayer.contentsGravity = .resizeAspect
        logoLayer.isHidden = true
        layer?.addSublayer(logoLayer)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { logoTask?.cancel() }

    override func layout() {
        super.layout()
        // A little air around the logo, so a wide one does not touch the corners.
        let inset = max(bounds.width * 0.1, 2)
        logoLayer.frame = bounds.insetBy(dx: inset, dy: inset)
        logoLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    /// Shows the channel's initials at once, then its logo if it has one that loads.
    @MainActor
    func configure(name: String, logo: String?) {
        let url = LogoLoader.url(from: logo)
        if url != logoURL || url == nil {
            logoTask?.cancel()
            logoTask = nil
        }
        logoURL = url
        showInitials(for: name)
        guard let url else { return }

        if let image = LogoLoader.shared.cachedImage(for: url) {
            showLogo(image)
            return
        }
        logoTask = Task { [weak self] in
            guard let image = await LogoLoader.shared.image(for: url), !Task.isCancelled,
                  let self, self.logoURL == url
            else { return }
            self.showLogo(image)
        }
    }

    private func showInitials(for name: String) {
        initialsField.stringValue = ChannelTileStyle.initials(for: name)
        initialsField.isHidden = false
        logoLayer.isHidden = true
        layer?.backgroundColor = NSColor(hex: ChannelTileStyle.color(for: name)).cgColor
    }

    private func showLogo(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        logoLayer.contents = image
        logoLayer.isHidden = false
        CATransaction.commit()
        initialsField.isHidden = true
        // A logo is drawn for some unknown background: a neutral grey tile shows most of them.
        layer?.backgroundColor = NSColor(hex: 0x3A3A40).cgColor
    }
}

/// The tile in a SwiftUI view (the now-playing card).
struct ChannelTile: NSViewRepresentable {
    let name: String
    let logo: String?
    let size: CGFloat
    let cornerRadius: CGFloat
    let fontSize: CGFloat

    func makeNSView(context: Context) -> ChannelTileView {
        ChannelTileView(cornerRadius: cornerRadius, fontSize: fontSize)
    }

    func updateNSView(_ view: ChannelTileView, context: Context) {
        view.configure(name: name, logo: logo)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ChannelTileView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}
