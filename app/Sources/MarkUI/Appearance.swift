import AppKit

// Logo glyph for the menu bar: template-tinted so it adapts to
// light/dark bars. Resolves from the main bundle (Mark.app) first,
// then the SwiftPM resource bundle (bare-binary dev runs, where
// NSImage(named:) has no bundle to search).
public func markMenuIcon() -> NSImage? {
    var img: NSImage?
    if let named = NSImage(named: "MenuIcon") {
        img = named
    } else {
        // Never touch Bundle.module here: its missing-bundle path is a
        // fatalError that killed fresh installs at launch. Resolve both
        // app-bundle and SPM resource-bundle layouts manually instead.
        let execDir = Bundle.main.executableURL?.deletingLastPathComponent()
        let resourceDir = Bundle.main.resourceURL
        let candidates: [URL?] = [
            resourceDir?.appendingPathComponent("MenuIcon.icns"),
            resourceDir?.appendingPathComponent("mark_MarkUI.bundle/Contents/Resources/MenuIcon.icns"),
            resourceDir?.appendingPathComponent("mark_MarkUI.bundle/MenuIcon.icns"),
            execDir?.appendingPathComponent("mark_MarkUI.bundle/Contents/Resources/MenuIcon.icns"),
            execDir?.appendingPathComponent("mark_MarkUI.bundle/MenuIcon.icns"),
        ]
        for url in candidates.compactMap({ $0 }) {
            if FileManager.default.fileExists(atPath: url.path),
               let loaded = NSImage(contentsOf: url) {
                img = loaded
                break
            }
        }
    }
    if img == nil {
        img = NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: "Mark")
    }
    img?.isTemplate = true
    img?.size = NSSize(width: 18, height: 18)
    return img
}

/// Shared native building blocks. Semantic colors resolve again when appearance changes.
public enum MarkStyle {
    /// Brand accent — same as the docs site (`--accent: #c5f137`).
    public static let accent = NSColor(calibratedRed: 0xC5 / 255, green: 0xF1 / 255, blue: 0x37 / 255, alpha: 1)
    public static func label(_ text: String, size: CGFloat = 13,
                             weight: NSFont.Weight = .regular,
                             color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        return label
    }

    public static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    public static func button(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    public static func pin(_ child: NSView, in parent: NSView, inset: CGFloat = 0) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset),
        ])
    }

    /// Stretch arranged rows to their enclosing non-stack container, after insertion.
    /// Avoids both unsupported stack alignment attributes and stack/child width anchors.
    public static func stretchRows(_ stack: NSStackView, in container: NSView, inset: CGFloat = 0) {
        precondition(!(container is NSStackView))
        for row in stack.arrangedSubviews {
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: inset),
                row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -inset),
            ])
        }
    }

    /// Panel that can take key focus (text input) without activating the app.
    public final class KeyablePanel: NSPanel {
        override public var canBecomeKey: Bool { true }
    }

    public static func panel(width: CGFloat, height: CGFloat) -> NSPanel {
        let panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                                 styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary]
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        return panel
    }

    public static func material(in parent: NSView, radius: CGFloat = 20) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = radius
            let content = NSView()
            glass.contentView = content
            pin(glass, in: parent)
            return content
        }
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = radius
        effect.layer?.masksToBounds = true
        pin(effect, in: parent)
        return effect
    }
}
