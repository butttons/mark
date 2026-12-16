import AppKit
import MarkCore

/// Luminous breathing orb glyph used as the leading core of Mark's floating
/// Skydive presence. Draws a glowing lime/amber/red sphere with a soft animated
/// halo ring so the user can tell at a glance that Mark is alive and working.
private final class OrbIndicatorView: NSView {
    var color: NSColor = MarkStyle.accent { didSet { needsDisplay = true } }
    var pulsing: Bool = true {
        didSet {
            if pulsing { startPulse() } else { stopPulse() }
            needsDisplay = true
        }
    }

    private var phase: CGFloat = 0
    private var pulseTimer: Timer?

    override var isOpaque: Bool { false }

    deinit {
        pulseTimer?.invalidate()
    }

    func setAnimating(_ active: Bool) {
        if active && pulsing {
            startPulse()
        } else {
            stopPulse()
        }
    }

    private func startPulse() {
        guard pulseTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.phase = (self.phase + 0.045).truncatingRemainder(dividingBy: .pi * 2)
            self.needsDisplay = true
        }
        pulseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopPulse() {
        pulseTimer?.invalidate()
        pulseTimer = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setShouldAntialias(true)

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let wave = pulsing ? (0.5 + 0.5 * sin(phase)) : 0.35

        // Soft ambient outer glow
        let haloR = 7.5 + 3.2 * wave
        let haloAlpha = 0.16 + 0.20 * (1 - wave * 0.5)
        ctx.setFillColor(color.withAlphaComponent(haloAlpha).cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - haloR, y: center.y - haloR,
                                   width: haloR * 2, height: haloR * 2))

        // Expanding breathing ring
        if pulsing {
            let ringR = 6.2 + 4.4 * wave
            let ringAlpha = 0.42 * (1 - wave * 0.7)
            ctx.setStrokeColor(color.withAlphaComponent(ringAlpha).cgColor)
            ctx.setLineWidth(1.25)
            ctx.strokeEllipse(in: CGRect(x: center.x - ringR, y: center.y - ringR,
                                         width: ringR * 2, height: ringR * 2))
        }

        // Core glowing sphere
        let coreR: CGFloat = 5.6 + (pulsing ? 0.5 * sin(phase) : 0)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 5,
                      color: color.withAlphaComponent(0.65).cgColor)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - coreR, y: center.y - coreR,
                                   width: coreR * 2, height: coreR * 2))
        ctx.restoreGState()

        // Cute specular glint on top-left of the orb
        let glintR: CGFloat = 1.9
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.75).cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - coreR * 0.48 - glintR / 2,
                                   y: center.y + coreR * 0.36 - glintR / 2,
                                   width: glintR, height: glintR))
    }
}

/// Persistent Skydive-style floating presence at bottom-center of the screen.
/// Morphs cleanly between:
/// - a compact 44x44 glowing glass orb ("ball of UI") while thinking/waiting
///   between actions, and
/// - an expanded glass capsule showing live narration ("Clicking 4",
///   "Looking at Calculator", "Paused — mouse moved", etc.).
/// Click-through so it never steals focus or intercepts input.
public final class ActionPill {
    private enum Metrics {
        static let height: CGFloat = 44
        static let orbWidth: CGFloat = 44
        static let horizontalInset: CGFloat = 14
        static let spacing: CGFloat = 9
        static let orbViewSize: CGFloat = 22
        static let minCapsuleWidth: CGFloat = 148
        static let maxWidth: CGFloat = 520
        static let screenMargin: CGFloat = 48
        static let bottomInset: CGFloat = 24
        static let widthSlack: CGFloat = 6
    }

    private var window: NSPanel?
    private var timer: Timer?
    private var hiddenForCapture = false
    private var captureWasVisible = false
    private var isCompactOrb = false

    private let orbView = OrbIndicatorView()
    private let primaryLabel = MarkStyle.label("", size: 13, weight: .semibold)
    private let hintLabel = MarkStyle.label("", size: 11, weight: .regular, color: .secondaryLabelColor)
    private let row = NSStackView()
    private var leadingConstraint: NSLayoutConstraint?
    private var trailingConstraint: NSLayoutConstraint?

    public init() {}

    public var isVisible: Bool { window?.isVisible == true }

    /// Quartz global screen coordinates of the floating orb's center.
    /// Used by AgentStageController so the cursor emerges out of the orb
    /// on session start and glides smoothly back into it on session end.
    public var anchorQuartzPoint: CGPoint {
        if let panel = window, panel.isVisible {
            let mainH = NSScreen.screens.first?.frame.height ?? panel.frame.maxY
            return CGPoint(x: panel.frame.midX, y: mainH - panel.frame.midY)
        }
        guard let screen = targetScreen() else { return CGPoint(x: 640, y: 700) }
        let mainH = NSScreen.screens.first?.frame.height ?? screen.frame.maxY
        let cocoaCenterX = screen.visibleFrame.midX
        let cocoaCenterY = screen.visibleFrame.minY + Metrics.bottomInset + Metrics.height / 2
        return CGPoint(x: cocoaCenterX, y: mainH - cocoaCenterY)
    }

    /// Shows the expanded narration capsule for an active state, pause, or abort.
    public func show(state: ControlState, text: String, hint: String? = "Esc×2 to stop",
                     autoHideAfter: TimeInterval? = nil) {
        timer?.invalidate()
        timer = nil
        hiddenForCapture = false
        captureWasVisible = false

        if window == nil { build() }
        guard let panel = window else { return }

        let wasVisible = panel.isVisible
        isCompactOrb = false
        apply(state: state)

        primaryLabel.stringValue = text
        primaryLabel.isHidden = false
        if let hint, !hint.isEmpty {
            hintLabel.stringValue = hint
            hintLabel.isHidden = false
        } else {
            hintLabel.stringValue = ""
            hintLabel.isHidden = true
        }
        leadingConstraint?.constant = Metrics.horizontalInset
        trailingConstraint?.constant = -Metrics.horizontalInset
        row.spacing = Metrics.spacing

        panel.title = text
        positionPanel(panel, animated: wasVisible)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        orbView.setAnimating(true)

        if let autoHideAfter {
            timer = Timer.scheduledTimer(withTimeInterval: max(0, autoHideAfter), repeats: false) { [weak self] _ in
                self?.hide()
            }
        }
    }

    /// Morphs smoothly into the compact persistent breathing orb ("ball of UI")
    /// between steps so Mark stays visibly present without cluttering the screen.
    public func showOrb(autoHideAfter: TimeInterval? = nil) {
        timer?.invalidate()
        timer = nil
        hiddenForCapture = false
        captureWasVisible = false

        if window == nil { build() }
        guard let panel = window else { return }

        let wasVisible = panel.isVisible
        isCompactOrb = true
        orbView.color = MarkStyle.accent
        orbView.pulsing = true

        primaryLabel.stringValue = ""
        primaryLabel.isHidden = true
        hintLabel.stringValue = ""
        hintLabel.isHidden = true
        let orbInset = (Metrics.orbWidth - Metrics.orbViewSize) / 2
        leadingConstraint?.constant = orbInset
        trailingConstraint?.constant = -orbInset
        row.spacing = 0

        panel.title = "Mark"
        positionPanel(panel, animated: wasVisible)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        orbView.setAnimating(true)

        if let autoHideAfter {
            timer = Timer.scheduledTimer(withTimeInterval: max(0, autoHideAfter), repeats: false) { [weak self] _ in
                self?.hide()
            }
        }
    }

    public func hide() {
        timer?.invalidate()
        timer = nil
        if hiddenForCapture { captureWasVisible = false }
        orbView.setAnimating(false)
        window?.orderOut(nil)
    }

    /// Temporarily removes the pill/orb for screenshot capture, restoring it
    /// afterwards only if it was on screen when capture began.
    public func setHiddenForCapture(_ hidden: Bool) {
        if hidden {
            guard !hiddenForCapture, let panel = window, panel.isVisible else { return }
            hiddenForCapture = true
            captureWasVisible = true
            orbView.setAnimating(false)
            panel.orderOut(nil)
        } else {
            guard hiddenForCapture else { return }
            hiddenForCapture = false
            let shouldRestore = captureWasVisible
            captureWasVisible = false
            if shouldRestore, let panel = window {
                panel.orderFrontRegardless()
                orbView.setAnimating(true)
            }
        }
    }

    /// Re-centers the pill/orb on the current screen after a display change.
    public func reposition() {
        guard let panel = window, panel.isVisible else { return }
        positionPanel(panel, animated: false)
    }

    private func positionPanel(_ panel: NSPanel, animated: Bool) {
        guard let screen = targetScreen() else { return }
        let width = isCompactOrb ? Metrics.orbWidth : fittedWidth(for: screen)
        let origin = NSPoint(x: round(screen.visibleFrame.midX - width / 2),
                             y: round(screen.visibleFrame.minY + Metrics.bottomInset))
        let targetFrame = NSRect(origin: origin, size: NSSize(width: width, height: Metrics.height))
        if animated && panel.frame != targetFrame {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: true)
        }
    }

    private func targetScreen() -> NSScreen? {
        NSScreen.main ?? NSScreen.screens.first
    }

    private func fittedWidth(for screen: NSScreen) -> CGFloat {
        let textWidth = ceil(primaryLabel.intrinsicContentSize.width)
        let hintWidth = hintLabel.isHidden
            ? 0
            : Metrics.spacing + ceil(hintLabel.intrinsicContentSize.width)
        let raw = Metrics.horizontalInset * 2
            + Metrics.orbViewSize
            + Metrics.spacing + textWidth
            + hintWidth
            + Metrics.widthSlack
        let maxWidth = max(Metrics.minCapsuleWidth,
                           min(Metrics.maxWidth, screen.visibleFrame.width - Metrics.screenMargin))
        return min(max(Metrics.minCapsuleWidth, raw), maxWidth)
    }

    private func apply(state: ControlState) {
        switch state {
        case .acting:
            orbView.color = MarkStyle.accent
            orbView.pulsing = true
        case .paused:
            orbView.color = .systemOrange
            orbView.pulsing = true
        case .aborted:
            orbView.color = .systemRed
            orbView.pulsing = false
        case .idle:
            orbView.color = MarkStyle.accent
            orbView.pulsing = true
        }
    }

    private func build() {
        let panel = MarkStyle.panel(width: Metrics.orbWidth, height: Metrics.height)
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true

        let content = MarkStyle.material(in: panel.contentView!, radius: Metrics.height / 2)

        orbView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            orbView.widthAnchor.constraint(equalToConstant: Metrics.orbViewSize),
            orbView.heightAnchor.constraint(equalToConstant: Metrics.orbViewSize),
        ])

        primaryLabel.lineBreakMode = .byTruncatingTail
        primaryLabel.maximumNumberOfLines = 1
        primaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        primaryLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.maximumNumberOfLines = 1
        hintLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        hintLabel.setContentHuggingPriority(.required, for: .horizontal)
        hintLabel.isHidden = true

        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Metrics.spacing
        row.detachesHiddenViews = true
        row.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(row)

        let leading = row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Metrics.horizontalInset)
        let trailing = row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Metrics.horizontalInset)
        leadingConstraint = leading
        trailingConstraint = trailing
        NSLayoutConstraint.activate([
            leading,
            trailing,
            row.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
        row.addArrangedSubview(orbView)
        row.addArrangedSubview(primaryLabel)
        row.addArrangedSubview(hintLabel)

        window = panel
    }
}
