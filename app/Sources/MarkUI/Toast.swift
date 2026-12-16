import AppKit
import MarkCore

/// Non-interactive bottom-center feedback with native material.
public final class Toast {
    public init() {}

    private var window: NSPanel?
    private var timer: Timer?
    private let icon = NSImageView()
    private let label = MarkStyle.label("", weight: .medium)

    public func show(_ text: String, symbol: String = "checkmark.circle.fill", tint: NSColor = .systemGreen) {
        if window == nil { build() }
        timer?.invalidate()
        timer = nil
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = tint
        label.stringValue = text
        guard let window, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let width = min(screen.visibleFrame.width - 32,
                        max(160, ceil(label.attributedStringValue.size().width) + 66))
        window.setFrame(NSRect(x: screen.visibleFrame.midX - width / 2,
                               y: screen.visibleFrame.minY + 72,
                               width: width, height: 48),
                        display: true)
        window.title = text
        window.alphaValue = 1
        window.orderFrontRegardless()
        NSAccessibility.post(element: label, notification: .announcementRequested,
                             userInfo: [.announcement: text,
                                        .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        timer = Timer.scheduledTimer(withTimeInterval: 2.4, repeats: false) { [weak self] _ in
            self?.window?.orderOut(nil)
        }
    }

    private func build() {
        let panel = MarkStyle.panel(width: 240, height: 48)
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true

        let effect = MarkStyle.material(in: panel.contentView!)

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.detachesHiddenViews = true
        row.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: effect.centerYAnchor),
        ])

        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        row.addArrangedSubview(icon)

        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(label)

        window = panel
    }
}
