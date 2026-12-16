import AppKit
import MarkCore
import MarkUI

// MARK: - Overlay window (one per display)

/// Transparent, click-through full-display stage window. Draws the
/// Skydive-style target highlight, coordinate ring, click ripple, and
/// persistent cute pointy agent cursor with contextual live status tag.
/// Follows every AppKit landmine in AGENTS.md:
/// isReleasedWhenClosed = false, orderOut-only teardown, never close().
final class AgentStageOverlay: NSWindow {
    let stageView = AgentStageView()

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless,
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        contentView = stageView
        update(screen: screen)
        orderOut(nil)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func update(screen: NSScreen) {
        let f = screen.frame
        setFrame(f, display: false)
        // Quartz coords of this screen's top-left (origin top-left of main).
        let mainH = NSScreen.screens.first?.frame.height ?? f.maxY
        let origin = CGPoint(x: f.origin.x, y: mainH - f.maxY)
        stageView.quartzOrigin = origin
        stageView.frame = NSRect(origin: .zero, size: f.size)
        stageView.needsDisplay = true
    }
}

// MARK: - Drawing view

final class AgentStageView: NSView {
    /// Top-left of this display in Quartz global coordinates.
    var quartzOrigin: CGPoint = .zero

    // All geometry is stored in Quartz global points (top-left origin).
    var targetRect: CGRect? { didSet { needsDisplay = true } }
    var targetPoint: CGPoint? { didSet { needsDisplay = true } }
    var ripplePoint: CGPoint? { didSet { needsDisplay = true } }
    var rippleProgress: CGFloat? { didSet { needsDisplay = true } }
    var cursorPoint: CGPoint? { didSet { needsDisplay = true } }
    var cursorScale: CGFloat = 1.0 { didSet { needsDisplay = true } }
    var cursorAlpha: CGFloat = 1.0 { didSet { needsDisplay = true } }
    var cursorTag: String? { didSet { needsDisplay = true } }
    var isResting: Bool = false { didSet { needsDisplay = true } }
    var breathOffsetY: CGFloat = 0 { didSet { needsDisplay = true } }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func localPoint(_ q: CGPoint) -> CGPoint {
        CGPoint(x: q.x - quartzOrigin.x,
                y: bounds.height - (q.y - quartzOrigin.y))
    }

    private func localRect(_ q: CGRect) -> CGRect {
        let x = q.minX - quartzOrigin.x
        let fromTop = q.minY - quartzOrigin.y
        return CGRect(x: x, y: bounds.height - fromTop - q.height,
                      width: q.width, height: q.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)

        drawTarget(ctx)
        drawRipple(ctx)
        drawCursor(ctx)
    }

    // 1 + 2: crisp glowing target highlight box or coordinate target ring.
    private func drawTarget(_ ctx: CGContext) {
        if let q = targetRect, q.width > 0.5, q.height > 0.5 {
            let r = localRect(q)
            let box = r.insetBy(dx: -1.5, dy: -1.5)
            let radius = min(8, max(5, min(box.width, box.height) * 0.18))
            let path = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)

            // Soft outer glow halo
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 10,
                          color: MarkStyle.accent.withAlphaComponent(0.55).cgColor)
            ctx.addPath(path)
            ctx.setFillColor(MarkStyle.accent.withAlphaComponent(0.14).cgColor)
            ctx.fillPath()
            ctx.restoreGState()

            // Crisp lime outline
            ctx.addPath(path)
            ctx.setStrokeColor(MarkStyle.accent.cgColor)
            ctx.setLineWidth(2.25)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            return
        }
        guard let q = targetPoint else { return }
        let p = localPoint(q)
        let outer = CGRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32)
        ctx.setStrokeColor(MarkStyle.accent.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: outer)
        let inner = CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)
        ctx.setStrokeColor(MarkStyle.accent.withAlphaComponent(0.4).cgColor)
        ctx.setLineWidth(1.25)
        ctx.strokeEllipse(in: inner)
        ctx.setFillColor(MarkStyle.accent.withAlphaComponent(0.95).cgColor)
        ctx.fillEllipse(in: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6))
    }

    // 3: expanding fading lime click ripple (radius 6 -> 36, alpha 0.95 -> 0).
    private func drawRipple(_ ctx: CGContext) {
        guard let progress = rippleProgress, let q = ripplePoint else { return }
        let p = localPoint(q)
        let t = max(0, min(1, progress))
        let eased = 1 - pow(1 - t, 2)
        let radius = 6 + (36 - 6) * eased
        let alpha = 0.95 * (1 - t)
        ctx.setStrokeColor(MarkStyle.accent.withAlphaComponent(alpha).cgColor)
        ctx.setLineWidth(2.5 * (1 - t * 0.45))
        ctx.strokeEllipse(in: CGRect(x: p.x - radius, y: p.y - radius,
                                     width: radius * 2, height: radius * 2))
        let flash = 0.22 * (1 - t)
        if flash > 0.01 {
            ctx.setFillColor(MarkStyle.accent.withAlphaComponent(flash).cgColor)
            ctx.fillEllipse(in: CGRect(x: p.x - radius * 0.68, y: p.y - radius * 0.68,
                                       width: radius * 1.36, height: radius * 1.36))
        }
    }

    // 4: Cute, clean, Figma/macOS-inspired pointy arrow cursor + live contextual tag.
    private func drawCursor(_ ctx: CGContext) {
        guard let q = cursorPoint, cursorScale > 0.05, cursorAlpha > 0.02 else { return }
        let rawTip = localPoint(q)
        let tip = CGPoint(x: rawTip.x, y: rawTip.y + breathOffsetY)
        // Only the display that contains the tip draws the cursor & tag.
        guard bounds.insetBy(dx: -4, dy: -4).contains(tip) else { return }

        ctx.saveGState()
        ctx.setAlpha(cursorAlpha)

        // Cute, sleek pointy arrow defined y-down with the sharp tip at (0, 0).
        // Smooth curved inner notch and softly rounded outer corners — clean
        // multiplayer/Skydive pointer feel without a spiky tail.
        let s: CGFloat = 1.12 * cursorScale
        let raw = CGMutablePath()
        raw.move(to: CGPoint(x: 0, y: 0))
        raw.addLine(to: CGPoint(x: 3.1, y: 18.6))
        raw.addQuadCurve(to: CGPoint(x: 5.7, y: 18.8), control: CGPoint(x: 3.5, y: 20.4))
        raw.addLine(to: CGPoint(x: 8.8, y: 13.7))
        raw.addQuadCurve(to: CGPoint(x: 10.6, y: 12.6), control: CGPoint(x: 9.4, y: 12.8))
        raw.addLine(to: CGPoint(x: 16.4, y: 11.7))
        raw.addQuadCurve(to: CGPoint(x: 16.9, y: 9.1), control: CGPoint(x: 18.2, y: 11.3))
        raw.closeSubpath()

        var transform = CGAffineTransform(translationX: tip.x, y: tip.y)
            .scaledBy(x: s, y: -s)
        guard let path = raw.copy(using: &transform) else {
            ctx.restoreGState()
            return
        }

        // Soft ambient drop shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2.5), blur: 6,
                      color: NSColor.black.withAlphaComponent(0.38).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(MarkStyle.accent.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Subtle outer dark hairline so white rim stays crisp on bright white windows
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(3.1)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.strokePath()

        // Crisp white rim
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.96).cgColor)
        ctx.setLineWidth(1.65)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.strokePath()

        // Re-fill the interior cleanly over the inner half of the stroke
        ctx.addPath(path)
        ctx.setFillColor(MarkStyle.accent.cgColor)
        ctx.fillPath()

        // Subtle live tag next to the cursor (only when cursor is near full size)
        if cursorScale >= 0.72, let tag = cursorTag, !tag.isEmpty {
            drawTag(ctx, text: tag, tip: tip)
        }

        ctx.restoreGState()
    }

    private func drawTag(_ ctx: CGContext, text label: String, tip: CGPoint) {
        let clipped = label.count > 26 ? String(label.prefix(25)) + "…" : label
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(isResting ? 0.80 : 0.96),
        ]
        let attributed = NSAttributedString(string: clipped, attributes: attrs)
        let textSize = attributed.size()
        let dotSize: CGFloat = 5.5
        let padL: CGFloat = 8
        let padR: CGFloat = 9
        let dotGap: CGFloat = 5.5
        let pillW = padL + dotSize + dotGap + ceil(textSize.width) + padR
        let pillH: CGFloat = 21

        // Position neatly below-right of the pointer tip, clamped inside display.
        var x = tip.x + 15
        var y = tip.y - 24 - pillH
        let margin: CGFloat = 6
        if x + pillW + margin > bounds.width {
            x = max(margin, tip.x - pillW - 8)
        }
        if y < margin {
            y = min(bounds.height - pillH - margin, tip.y + 8)
        }
        x = min(max(margin, x), max(margin, bounds.width - pillW - margin))
        y = min(max(margin, y), max(margin, bounds.height - pillH - margin))

        let pillRect = CGRect(x: x, y: y, width: pillW, height: pillH)
        let pillPath = CGPath(roundedRect: pillRect,
                              cornerWidth: pillH / 2, cornerHeight: pillH / 2,
                              transform: nil)

        // Elevated dark-glass pill shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 6,
                      color: NSColor.black.withAlphaComponent(0.36).cgColor)
        ctx.addPath(pillPath)
        let bgAlpha: CGFloat = isResting ? 0.72 : 0.88
        ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: bgAlpha).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Crisp hairline border
        ctx.addPath(pillPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(isResting ? 0.14 : 0.22).cgColor)
        ctx.setLineWidth(0.75)
        ctx.strokePath()

        // Live lime status dot
        let dotRect = CGRect(x: pillRect.minX + padL,
                             y: pillRect.midY - dotSize / 2,
                             width: dotSize, height: dotSize)
        ctx.setFillColor(MarkStyle.accent.withAlphaComponent(isResting ? 0.72 : 1.0).cgColor)
        ctx.fillEllipse(in: dotRect)

        // Label text
        let textOrigin = CGPoint(x: dotRect.maxX + dotGap,
                                 y: pillRect.midY - textSize.height / 2 + 0.5)
        attributed.draw(at: textOrigin)
    }
}

// MARK: - Stage controller

/// Owns one AgentStageOverlay per NSScreen and animates Mark's persistent
/// Skydive stage: target highlight box/ring, smooth persistent cursor that
/// emerges from the floating orb, stays alive between tool calls, shows live
/// contextual tags, and glides gracefully back into the orb when done.
final class AgentStageController {
    /// Supplies the Quartz center point of Mark's floating orb so the cursor
    /// emerges from the orb at session start and docks back into it at session end.
    var orbAnchorProvider: (() -> CGPoint)?

    private var overlays: [AgentStageOverlay] = []
    private var hiddenForCapture = false
    private var isShown = false
    private var visibilityGeneration = 0

    private var targetRect: CGRect?
    private var targetPoint: CGPoint?
    private var cursorPoint: CGPoint?
    private var cursorScale: CGFloat = 1.0
    private var cursorAlpha: CGFloat = 1.0
    private var cursorTag: String?
    private var isResting: Bool = false
    private var breathOffsetY: CGFloat = 0
    private var ripplePoint: CGPoint?
    private var rippleProgress: CGFloat?

    private var glideTimer: Timer?
    private var glideCompletion: ((Bool) -> Void)?
    private var glideGeneration = 0
    private var rippleTimer: Timer?
    private var rippleCompletion: (() -> Void)?
    private var breathTimer: Timer?
    private var breathPhase: CGFloat = 0
    private var hideWorkItem: DispatchWorkItem?
    private var highlightClearItem: DispatchWorkItem?

    private var hasActiveContent: Bool {
        targetRect != nil || targetPoint != nil || cursorPoint != nil
            || ripplePoint != nil || rippleProgress != nil
    }

    init() {}

    deinit {
        glideTimer?.invalidate()
        rippleTimer?.invalidate()
        breathTimer?.invalidate()
        hideWorkItem?.cancel()
        highlightClearItem?.cancel()
    }

    // MARK: screens

    func screensChanged() {
        rebuildOverlays()
    }

    private func rebuildOverlays() {
        let screens = NSScreen.screens
        var next: [AgentStageOverlay] = []
        for (index, screen) in screens.enumerated() {
            if index < overlays.count {
                let overlay = overlays[index]
                overlay.update(screen: screen)
                next.append(overlay)
            } else {
                next.append(AgentStageOverlay(screen: screen))
            }
        }
        if overlays.count > screens.count {
            for overlay in overlays.dropFirst(screens.count) {
                overlay.orderOut(nil)
            }
        }
        overlays = next
        if isShown && !hiddenForCapture && hasActiveContent {
            for overlay in overlays {
                overlay.alphaValue = 1
                overlay.orderFrontRegardless()
            }
        }
        pushState()
    }

    private func syncOverlaysIfNeeded() {
        let screens = NSScreen.screens
        var needsRebuild = overlays.count != screens.count
        if !needsRebuild {
            for (index, screen) in screens.enumerated() where overlays[index].frame != screen.frame {
                needsRebuild = true
                break
            }
        }
        if needsRebuild { rebuildOverlays() }
    }

    // MARK: capture hiding

    func setHiddenForCapture(_ hidden: Bool) {
        hiddenForCapture = hidden
        if hidden {
            visibilityGeneration &+= 1
            for overlay in overlays {
                overlay.alphaValue = 1
                overlay.orderOut(nil)
            }
            isShown = false
        } else if hasActiveContent {
            activateIfNeeded()
        }
    }

    // MARK: target

    func showTarget(rect: CGRect?, point: CGPoint?) {
        cancelHide()
        highlightClearItem?.cancel()
        highlightClearItem = nil
        targetRect = rect
        targetPoint = point
        pushState()
        activateIfNeeded()
    }

    func setCursorTag(_ tag: String?) {
        cursorTag = tag
        pushState()
    }

    // MARK: cursor

    func moveCursor(to point: CGPoint, tag: String? = nil) {
        cancelHide()
        stopBreath()
        stopGlide(completed: false)
        isResting = false
        cursorScale = 1.0
        cursorAlpha = 1.0
        cursorPoint = point
        if let tag { cursorTag = tag }
        pushState()
        activateIfNeeded()
    }

    /// Smoothly glides the persistent agent cursor to `target`.
    /// - On the first action of a session (`cursorPoint == nil`), emerges smoothly
    ///   out of the floating orb (scaling 0.35 -> 1.0) rather than teleporting
    ///   from the user's physical mouse.
    /// - On subsequent actions, glides directly from where the cursor already rests.
    /// - Duration scales automatically with travel distance when `duration` is nil.
    func animateCursor(to target: CGPoint,
                       duration: TimeInterval? = nil,
                       tag: String? = nil,
                       safetyGate: SafetyGate,
                       completion: ((Bool) -> Void)? = nil) {
        cancelHide()
        stopBreath()
        stopGlide(completed: false)
        glideGeneration &+= 1
        let generation = glideGeneration

        if safetyGate.isInterrupted() != nil {
            DispatchQueue.main.async { completion?(false) }
            return
        }

        let emerging = (cursorPoint == nil)
        let start = cursorPoint ?? orbAnchorProvider?() ?? defaultHomePoint()
        isResting = false
        cursorAlpha = 1.0
        cursorScale = emerging ? 0.35 : 1.0
        if let tag { cursorTag = tag }
        cursorPoint = start
        pushState()
        activateIfNeeded()

        let dx = target.x - start.x
        let dy = target.y - start.y
        let distance = hypot(dx, dy)
        if distance < 0.5 || (duration != nil && duration! <= 0.001) {
            cursorPoint = target
            cursorScale = 1.0
            pushState()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.glideGeneration == generation else { return }
                completion?(true)
            }
            return
        }

        let autoDuration = min(0.46, max(0.18, 0.15 + Double(distance) / 2400.0))
        let glideDuration = max(0.08, duration ?? autoDuration)
        // Subtle natural curve perpendicular to the travel direction (flat for short hops).
        let arcHeight: CGFloat = distance < 90 ? 0 : min(36, max(6, distance * 0.085))
        let nx = -dy / distance
        let ny = dx / distance
        let started = Date()
        glideCompletion = completion

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self, self.glideGeneration == generation else {
                timer.invalidate()
                return
            }
            if safetyGate.isInterrupted() != nil {
                timer.invalidate()
                self.glideTimer = nil
                let cb = self.glideCompletion
                self.glideCompletion = nil
                self.glideGeneration &+= 1
                DispatchQueue.main.async { cb?(false) }
                return
            }
            let elapsed = Date().timeIntervalSince(started)
            let raw = min(1, max(0, elapsed / glideDuration))
            // Smooth ease-in-out cubic for natural organic acceleration & arrival.
            let eased: Double = raw < 0.5
                ? 4 * raw * raw * raw
                : 1 - pow(-2 * raw + 2, 3) / 2
            let bulge = sin(Double.pi * raw) * Double(arcHeight)
            let point = CGPoint(
                x: start.x + dx * CGFloat(eased) + nx * CGFloat(bulge),
                y: start.y + dy * CGFloat(eased) + ny * CGFloat(bulge))
            if emerging {
                let scaleRaw = min(1, raw * 1.8)
                let scaleEased = 1 - pow(1 - scaleRaw, 3)
                self.cursorScale = 0.35 + 0.65 * CGFloat(scaleEased)
            } else {
                self.cursorScale = 1.0
            }

            if raw >= 1 {
                self.cursorPoint = target
                self.cursorScale = 1.0
                self.pushState()
                timer.invalidate()
                self.glideTimer = nil
                let cb = self.glideCompletion
                self.glideCompletion = nil
                cb?(true)
            } else {
                self.cursorPoint = point
                self.pushState()
            }
        }
        glideTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Gently parks the cursor slightly aside from an active text field while
    /// typing so it never obscures the characters being entered.
    func parkBesideRect(_ rect: CGRect, tag: String = "Typing…", safetyGate: SafetyGate) {
        let park = CGPoint(x: rect.maxX + 14, y: rect.minY + min(28, rect.height * 0.35))
        animateCursor(to: park, duration: 0.20, tag: tag, safetyGate: safetyGate, completion: nil)
    }

    private func stopGlide(completed: Bool) {
        glideGeneration &+= 1
        glideTimer?.invalidate()
        glideTimer = nil
        guard let cb = glideCompletion else { return }
        glideCompletion = nil
        DispatchQueue.main.async { cb(completed) }
    }

    // MARK: click ripple + cute pointer press-dip

    func playClickRipple(at point: CGPoint, completion: (() -> Void)? = nil) {
        cancelHide()
        stopBreath()
        stopRipple(notify: false)
        ripplePoint = point
        rippleProgress = 0
        cursorScale = 1.0
        pushState()
        activateIfNeeded()

        let duration: TimeInterval = 0.32
        let started = Date()
        rippleCompletion = completion
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            let progress = min(1, Date().timeIntervalSince(started) / duration)
            self.rippleProgress = CGFloat(progress)
            // Snappy cute press-dip during the first half of the ripple (1.0 -> 0.84 -> 1.0)
            if progress < 0.45 {
                let dip = sin((progress / 0.45) * Double.pi)
                self.cursorScale = 1.0 - 0.16 * CGFloat(dip)
            } else {
                self.cursorScale = 1.0
            }
            self.pushState()
            if progress >= 1 {
                timer.invalidate()
                self.rippleTimer = nil
                self.ripplePoint = nil
                self.rippleProgress = nil
                self.cursorScale = 1.0
                self.pushState()
                let cb = self.rippleCompletion
                self.rippleCompletion = nil
                cb?()
            }
        }
        rippleTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopRipple(notify: Bool) {
        rippleTimer?.invalidate()
        rippleTimer = nil
        ripplePoint = nil
        rippleProgress = nil
        cursorScale = 1.0
        let cb = rippleCompletion
        rippleCompletion = nil
        if notify, let cb {
            DispatchQueue.main.async { cb() }
        }
    }

    // MARK: persistent resting state (stays alive between tool calls)

    /// Transitions the stage to a calm, persistent resting state between tool
    /// calls: keeps the cursor gently breathing where it last acted so it never
    /// pops in and out of existence, while fading the target box after a beat.
    func enterResting(tag: String? = "Thinking…", clearHighlightAfter: TimeInterval = 0.75) {
        cancelHide()
        highlightClearItem?.cancel()
        if cursorPoint == nil {
            targetRect = nil
            targetPoint = nil
            pushState()
            hideOverlays()
            return
        }
        isResting = true
        cursorAlpha = 0.90
        cursorScale = 1.0
        cursorTag = tag
        pushState()
        activateIfNeeded()
        startBreath()

        let clearItem = DispatchWorkItem { [weak self] in
            guard let self, self.isResting else { return }
            self.targetRect = nil
            self.targetPoint = nil
            self.pushState()
        }
        highlightClearItem = clearItem
        DispatchQueue.main.asyncAfter(deadline: .now() + clearHighlightAfter, execute: clearItem)
    }

    private func startBreath() {
        guard breathTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self, self.isResting, self.cursorPoint != nil else {
                self?.stopBreath()
                return
            }
            self.breathPhase = (self.breathPhase + 0.055).truncatingRemainder(dividingBy: .pi * 2)
            self.breathOffsetY = sin(self.breathPhase) * 2.0
            self.pushState()
        }
        breathTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopBreath() {
        breathTimer?.invalidate()
        breathTimer = nil
        breathOffsetY = 0
    }

    // MARK: graceful dock back to orb at session end

    /// Smoothly glides the cursor back into the floating orb (shrinking as it
    /// docks), then hides the stage overlays cleanly.
    func dockToOrb(completion: (() -> Void)? = nil) {
        cancelHide()
        highlightClearItem?.cancel()
        highlightClearItem = nil
        stopBreath()
        stopRipple(notify: true)
        stopGlide(completed: false)
        targetRect = nil
        targetPoint = nil
        cursorTag = nil

        guard let start = cursorPoint else {
            pushState()
            hideOverlays()
            completion?()
            return
        }

        let home = orbAnchorProvider?() ?? defaultHomePoint()
        let dx = home.x - start.x
        let dy = home.y - start.y
        let duration: TimeInterval = 0.34
        let started = Date()
        glideGeneration &+= 1
        let generation = glideGeneration

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self, self.glideGeneration == generation else {
                timer.invalidate()
                return
            }
            let raw = min(1, max(0, Date().timeIntervalSince(started) / duration))
            let eased = raw * raw * (3 - 2 * raw)
            self.cursorPoint = CGPoint(x: start.x + dx * CGFloat(eased),
                                       y: start.y + dy * CGFloat(eased))
            self.cursorScale = max(0.20, 1.0 - 0.80 * CGFloat(eased))
            self.cursorAlpha = max(0, 1.0 - CGFloat(raw))
            self.pushState()
            if raw >= 1 {
                timer.invalidate()
                self.glideTimer = nil
                self.cursorPoint = nil
                self.cursorScale = 1.0
                self.cursorAlpha = 1.0
                self.isResting = false
                self.pushState()
                self.hideOverlays()
                completion?()
            }
        }
        glideTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: immediate clear / hide (abort / stop / pause)

    func clear(keepCursorBriefly: Bool = false) {
        cancelHide()
        highlightClearItem?.cancel()
        highlightClearItem = nil
        stopBreath()
        stopRipple(notify: true)
        stopGlide(completed: false)
        targetRect = nil
        targetPoint = nil
        if keepCursorBriefly && cursorPoint != nil {
            isResting = true
            cursorAlpha = 0.65
            cursorTag = "Paused"
            pushState()
            scheduleHide(after: 1.2, clearCursor: true)
        } else {
            cursorPoint = nil
            cursorTag = nil
            cursorScale = 1.0
            cursorAlpha = 1.0
            isResting = false
            pushState()
            scheduleHide(after: 0.10, clearCursor: false)
        }
    }

    private func defaultHomePoint() -> CGPoint {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return CGPoint(x: 640, y: 700)
        }
        let mainH = NSScreen.screens.first?.frame.height ?? screen.frame.maxY
        return CGPoint(x: screen.visibleFrame.midX,
                       y: mainH - (screen.visibleFrame.minY + 46))
    }

    private func scheduleHide(after delay: TimeInterval, clearCursor: Bool) {
        cancelHide()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if clearCursor {
                self.cursorPoint = nil
                self.cursorTag = nil
                self.cursorScale = 1.0
                self.cursorAlpha = 1.0
                self.isResting = false
            }
            // A fresh action may have started while we waited.
            if self.targetRect != nil || self.targetPoint != nil
                || self.ripplePoint != nil || self.rippleProgress != nil {
                return
            }
            if !clearCursor && self.cursorPoint != nil { return }
            self.pushState()
            self.hideOverlays()
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelHide() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
    }

    // MARK: presentation

    private func activateIfNeeded() {
        guard !hiddenForCapture, hasActiveContent else { return }
        syncOverlaysIfNeeded()
        visibilityGeneration &+= 1
        if !isShown {
            isShown = true
            for overlay in overlays {
                overlay.alphaValue = 1
                overlay.orderFrontRegardless()
            }
        } else {
            for overlay in overlays where overlay.alphaValue != 1 {
                overlay.alphaValue = 1
            }
        }
    }

    private func hideOverlays() {
        guard isShown || overlays.contains(where: { $0.isVisible }) else { return }
        isShown = false
        visibilityGeneration &+= 1
        let token = visibilityGeneration
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            for overlay in self.overlays {
                overlay.animator().alphaValue = 0
            }
        }, completionHandler: { [weak self] in
            guard let self, self.visibilityGeneration == token, !self.isShown else { return }
            for overlay in self.overlays {
                overlay.orderOut(nil)
                overlay.alphaValue = 1
            }
        })
    }

    private func pushState() {
        for overlay in overlays {
            let view = overlay.stageView
            view.targetRect = targetRect
            view.targetPoint = targetPoint
            view.ripplePoint = ripplePoint
            view.rippleProgress = rippleProgress
            view.cursorPoint = cursorPoint
            view.cursorScale = cursorScale
            view.cursorAlpha = cursorAlpha
            view.cursorTag = cursorTag
            view.isResting = isResting
            view.breathOffsetY = breathOffsetY
        }
    }
}
