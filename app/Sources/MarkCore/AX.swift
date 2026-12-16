import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// Accessibility lookup. Everything lives in Quartz space (points,
// origin top-left of main display, y down) — CGEvent.location,
// AXUIElementCopyElementAtPosition, AXPosition/AXSize all agree,
// so no coordinate conversion is needed here.

public struct LiveElement {
    public let item: UIElementItem
    public let element: AXUIElement

    public init(item: UIElementItem, element: AXUIElement) {
        self.item = item
        self.element = element
    }
}

public struct AXSnapshot {
    public let app: AppInfo
    public let windowTitle: String
    public let windowFrame: Frame?
    public let focusedId: String?
    public let elements: [LiveElement]

    public init(app: AppInfo, windowTitle: String, windowFrame: Frame?,
                focusedId: String?, elements: [LiveElement]) {
        self.app = app
        self.windowTitle = windowTitle
        self.windowFrame = windowFrame
        self.focusedId = focusedId
        self.elements = elements
    }
}

public enum AX {
    public static func isTrusted() -> Bool { AXIsProcessTrusted() }

    public static func promptForTrust() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    public static func mouseQuartzPoint() -> CGPoint {
        if let e = CGEvent(source: nil) { return e.location }
        return NSEvent.mouseLocation // rare fallback
    }

    public static func element(at point: CGPoint) -> AXUIElement? {
        let wide = AXUIElementCreateSystemWide()
        var raw: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(
            wide, Float(point.x), Float(point.y), &raw)
        return err == .success ? raw : nil
    }

    public static func copyAttribute(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    public static func string(_ el: AXUIElement, _ name: String) -> String? {
        guard let v = copyAttribute(el, name) else { return nil }
        if let s = v as? String { return s.isEmpty ? nil : s }
        if CFGetTypeID(v) == CFBooleanGetTypeID() {
            return (v as! CFBoolean) == kCFBooleanTrue ? "true" : "false"
        }
        if let n = v as? NSNumber { return "\(n)" }
        return "\(v)"
    }

    static func bool(_ el: AXUIElement, _ name: String, default def: Bool = false) -> Bool {
        guard let v = copyAttribute(el, name) else { return def }
        if CFGetTypeID(v) == CFBooleanGetTypeID() {
            return (v as! CFBoolean) == kCFBooleanTrue
        }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String {
            let lower = s.lowercased()
            if lower == "true" || lower == "1" { return true }
            if lower == "false" || lower == "0" { return false }
        }
        return def
    }

    static func asElement(_ value: AnyObject?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    public static func frame(of el: AXUIElement) -> CGRect? {
        guard let p = copyAttribute(el, kAXPositionAttribute as String),
              let s = copyAttribute(el, kAXSizeAttribute as String),
              CFGetTypeID(p) == AXValueGetTypeID(),
              CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        guard AXValueGetType(p as! AXValue) == .cgPoint,
              AXValueGetType(s as! AXValue) == .cgSize,
              AXValueGetValue(p as! AXValue, .cgPoint, &pos),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    // Action names come back as e.g. "Name:AXPress\nTarget:0x123\nSelector:press:";
    // everything after the first newline is a pointer address — pure noise.
    // Kept actions: the press-equivalent per role, focus, menus, pickers.
    static let usefulActions: Set<String> = [
        "AXPress", "AXIncrement", "AXDecrement", "AXConfirm",
        "AXShowMenu", "AXShowDefaultUI", "AXFocus", "AXScrollToVisible",
    ]

    public static func actionNames(of el: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(el, &names) == .success,
              let list = names as? [String] else { return [] }
        var seen = Set<String>()
        var out: [String] = []
        for raw in list {
            // Cocoa-style AXAction constants read "Name:press\nTarget:…"; take "press".
            // Real AX names read "AXPress"; keep as-is.
            var name = raw
            if let m = raw.range(of: "Name:([^\\n]+)", options: .regularExpression) {
                name = String(raw[m].dropFirst("Name:".count))
            } else if let nl = raw.firstIndex(of: "\n") {
                name = String(raw[..<nl])
            }
            name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.lowercased() == "press" { name = "AXPress" }
            guard usefulActions.contains(name), seen.insert(name).inserted else { continue }
            out.append(name)
        }
        return out
    }

    // Window/element titles get cut at 80 chars (agents get the gist; the
    // screenshot carries the rest). A trailing … marks truncation.
    public static func clip(_ s: String?, _ n: Int = 80) -> String? {
        guard var s = s else { return nil }
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        return s.count > n ? String(s.prefix(n - 1)) + "…" : s
    }

    public static func summary(of el: AXUIElement) -> String {
        let role = string(el, kAXRoleAttribute as String) ?? "?"
        let label = string(el, kAXTitleAttribute as String)
            ?? string(el, kAXDescriptionAttribute as String)
            ?? string(el, kAXValueAttribute as String)
        if let label {
            return "\(role) \"\(String(label.prefix(60).replacingOccurrences(of: "\n", with: " ")))\""
        }
        return role
    }

    public static func parent(of el: AXUIElement) -> AXUIElement? {
        guard let p = copyAttribute(el, kAXParentAttribute as String),
              CFGetTypeID(p) == AXUIElementGetTypeID() else { return nil }
        return (p as! AXUIElement)
    }

    public static func appInfo(pid: pid_t) -> AppInfo {
        if let app = NSRunningApplication(processIdentifier: pid) {
            return AppInfo(name: app.localizedName ?? "-",
                           bundleId: app.bundleIdentifier ?? "-",
                           pid: Int32(pid))
        }
        return AppInfo(name: "-", bundleId: "-", pid: Int32(pid))
    }

    // MARK: - Computer-use observation

    public static func screenBounds() -> Frame {
        Frame(CGDisplayBounds(CGMainDisplayID()))
    }

    public static func resolveTargetApp(named query: String?,
                                         excludingPid: pid_t = getpid()) -> NSRunningApplication? {
        let candidates = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.processIdentifier != excludingPid
        }
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            if let front = NSWorkspace.shared.frontmostApplication,
               front.processIdentifier != excludingPid, !front.isTerminated {
                return front
            }
            return candidates.first { $0.activationPolicy == .regular }
        }
        if let pid = Int32(trimmed), pid != excludingPid,
           let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
            return app
        }
        let q = trimmed.lowercased()
        var best: NSRunningApplication?
        var bestScore = Int.max
        for app in candidates {
            let name = app.localizedName?.lowercased() ?? ""
            let bundle = app.bundleIdentifier?.lowercased() ?? ""
            let exec = app.executableURL?.lastPathComponent.lowercased() ?? ""
            var score = Int.max
            if !bundle.isEmpty, bundle == q { score = 0 }
            else if !name.isEmpty, name == q { score = 1 }
            else if !bundle.isEmpty, bundle.hasPrefix(q) { score = 2 }
            else if !name.isEmpty, name.hasPrefix(q) { score = 3 }
            else if !bundle.isEmpty, bundle.contains(q) { score = 4 }
            else if !name.isEmpty, name.contains(q) { score = 5 }
            else if !exec.isEmpty, exec == q { score = 6 }
            let policyPenalty = app.activationPolicy == .regular ? 0 : 100
            let totalScore = score == Int.max ? Int.max : score + policyPenalty
            if totalScore < bestScore {
                bestScore = totalScore
                best = app
            }
        }
        return best
    }

    static func allWindows(of appEl: AXUIElement) -> [AXUIElement] {
        guard let list = copyAttribute(appEl, kAXWindowsAttribute as String) as? [AnyObject]
        else { return [] }
        return list.compactMap { asElement($0) }
    }

    public static func focusedOrMainWindow(of appEl: AXUIElement) -> AXUIElement? {
        if let el = asElement(copyAttribute(appEl, kAXFocusedWindowAttribute as String)) {
            return el
        }
        if let el = asElement(copyAttribute(appEl, kAXMainWindowAttribute as String)) {
            return el
        }
        return allWindows(of: appEl).first
    }

    /// Bounded BFS over the app's focused/main window (or all its windows)
    /// collecting visible, actionable elements with stable `e1`, `e2`, …
    /// IDs. Interactive elements and meaningful text are prioritized when
    /// the element budget is tight.
    public static func observe(app: NSRunningApplication,
                               scope: ObserveScope = .window,
                               interactiveOnly: Bool = true,
                               maxElements: Int = 120) -> AXSnapshot {
        let pid = app.processIdentifier
        let info = AppInfo(name: app.localizedName ?? "-",
                           bundleId: app.bundleIdentifier ?? "-",
                           pid: Int32(pid))
        let appEl = AXUIElementCreateApplication(pid)
        // Enable Chromium/Electron accessibility trees (Chrome, Paseo, VS Code, Cursor, etc.).
        _ = AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let focusedWin = focusedOrMainWindow(of: appEl)
        let windows = allWindows(of: appEl)

        var roots: [AXUIElement]
        switch scope {
        case .window:
            if let focusedWin {
                roots = [focusedWin]
            } else if let first = windows.first {
                roots = [first]
            } else {
                roots = []
            }
        case .app:
            roots = windows
            if roots.isEmpty, let focusedWin { roots = [focusedWin] }
        case .screen:
            roots = windows
            if roots.isEmpty, let focusedWin { roots = [focusedWin] }
            // Also include visible normal-layer windows from other on-screen apps
            // (front-to-back order, excluding Mark itself) so screen scope truly
            // observes everything visible across split-screen workspaces.
            let selfPid = getpid()
            var seenPids: Set<pid_t> = [pid, selfPid]
            if let rawList = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID) as? [[String: Any]] {
                var extraApps = 0
                for info in rawList {
                    guard extraApps < 4 else { break }
                    guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                          let ownerPid = info[kCGWindowOwnerPID as String] as? pid_t,
                          seenPids.insert(ownerPid).inserted else { continue }
                    let otherApp = AXUIElementCreateApplication(ownerPid)
                    _ = AXUIElementSetAttributeValue(otherApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                    _ = AXUIElementSetAttributeValue(otherApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                    let otherWins = allWindows(of: otherApp)
                    if !otherWins.isEmpty {
                        roots.append(contentsOf: otherWins.prefix(2))
                        extraApps += 1
                    }
                }
            }
        }
        if roots.isEmpty { roots = [appEl] }

        let preferred = focusedWin ?? roots.first
        let cgFront = Shots.frontWindow(pid: pid)

        let windowTitle: String
        let windowFrame: Frame?
        if let win = preferred {
            let axTitle = clip(string(win, kAXTitleAttribute as String), 120)
            windowTitle = axTitle ?? clip(cgFront?.title, 120) ?? ""
            if let f = frame(of: win) {
                windowFrame = Frame(f)
            } else if let b = cgFront?.bounds {
                windowFrame = Frame(b)
            } else {
                windowFrame = nil
            }
        } else {
            windowTitle = clip(cgFront?.title, 120) ?? ""
            windowFrame = cgFront.map { Frame($0.bounds) }
        }

        let limit = max(0, maxElements)
        if limit == 0 {
            return AXSnapshot(app: info, windowTitle: windowTitle, windowFrame: windowFrame,
                              focusedId: nil, elements: [])
        }

        let interactiveRoles: Set<String> = [
            "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
            "AXMenuItem", "AXMenuBarItem", "AXLink", "AXTextField", "AXTextArea",
            "AXSearchField", "AXComboBox", "AXSecureTextField", "AXSlider", "AXIncrementor",
            "AXStepper", "AXTab", "AXRadioGroup", "AXDisclosureTriangle", "AXColorWell",
            "AXDateField", "AXToolbarButton", "AXSwitch",
        ]
        let textRoles: Set<String> = [
            "AXStaticText", "AXHeading", "AXTextField", "AXTextArea", "AXLink", "AXImage",
        ]

        var candidates: [ObserveCandidate] = []
        var seenSignatures = Set<String>()
        var visitedBuckets: [CFHashCode: [AXUIElement]] = [:]
        func markVisited(_ el: AXUIElement) -> Bool {
            let h = CFHash(el)
            if let bucket = visitedBuckets[h], bucket.contains(where: { CFEqual($0, el) }) {
                return false
            }
            visitedBuckets[h, default: []].append(el)
            return true
        }

        let containerRoles: Set<String> = [
            "AXGroup", "AXWebArea", "AXScrollArea", "AXSplitGroup",
            "AXList", "AXLayoutArea", "AXGenericElement", "AXUnknown",
        ]
        let directActions: Set<String> = [
            "AXPress", "AXConfirm", "AXIncrement", "AXDecrement", "AXFocus",
        ]
        let windowArea: CGFloat = {
            guard let wf = windowFrame else { return 0 }
            return CGFloat(wf.w * wf.h)
        }()

        var queue: [(el: AXUIElement, depth: Int)] = []
        for root in roots where markVisited(root) {
            queue.append((root, 0))
        }
        var head = 0
        var visited = 0
        let maxDepth = 48
        let maxNodes = max(1200, min(4000, limit * 16))
        var order = 0

        while head < queue.count, visited < maxNodes {
            let (el, depth) = queue[head]
            head += 1
            visited += 1

            let role = string(el, kAXRoleAttribute as String) ?? ""
            // In window scope, skip the global menu bar so window controls aren't drowned out.
            if scope == .window, role == "AXMenuBar" || role == "AXMenuBarExtra" {
                continue
            }
            if !role.isEmpty, let rect = frame(of: el),
               rect.width >= 2, rect.height >= 2 {
                let actions = actionNames(of: el)
                let isInteractiveRole = interactiveRoles.contains(role)
                let isContainer = containerRoles.contains(role)
                let hasDirectAction = actions.contains { directActions.contains($0) }
                let isTextRole = textRoles.contains(role)

                let title = clip(string(el, kAXTitleAttribute as String), 80)
                let desc = clip(string(el, kAXDescriptionAttribute as String), 80)
                let rawValue = clip(string(el, kAXValueAttribute as String), 120)
                let identifier = clip(string(el, kAXIdentifierAttribute as String), 80)
                let label: String?
                if let title { label = title }
                else if let desc { label = desc }
                else if isTextRole { label = rawValue }
                else { label = nil }

                let isInteractive: Bool
                if isInteractiveRole {
                    isInteractive = true
                } else if isContainer {
                    // Don't let Chromium/Electron wrapper divs with passive AXShowMenu /
                    // AXScrollToVisible or unlabeled full-window AXPress backdrops drown out controls.
                    let coversMostOfWindow = windowArea > 0 && (rect.width * rect.height) > windowArea * 0.65
                    isInteractive = hasDirectAction && (label != nil || !coversMostOfWindow)
                } else {
                    isInteractive = !actions.isEmpty
                }
                let potentiallyIncluded = interactiveOnly ? isInteractive : (isInteractive || isTextRole)
                if potentiallyIncluded {
                    let include: Bool
                    let priority: Int
                    if interactiveOnly {
                        include = isInteractive
                        priority = 0
                    } else if isInteractive {
                        include = true
                        priority = 0
                    } else {
                        include = isTextRole && (label != nil || rawValue != nil || identifier != nil)
                        priority = 1
                    }
                    if include {
                        let f = Frame(rect)
                        let sig = "\(role)|\(label ?? "")|\(rawValue ?? "")|\(f.x),\(f.y),\(f.w),\(f.h)"
                        if seenSignatures.insert(sig).inserted {
                            let focused = bool(el, kAXFocusedAttribute as String)
                            let enabled = bool(el, kAXEnabledAttribute as String, default: true)
                            let item = UIElementItem(
                                id: "",
                                role: role,
                                label: label,
                                value: rawValue,
                                identifier: identifier,
                                frame: f,
                                actions: actions,
                                enabled: enabled,
                                focused: focused)
                            candidates.append(ObserveCandidate(
                                item: item, element: el, priority: priority, order: order))
                            order += 1
                        }
                    }
                }
            }

            if depth < maxDepth,
               let kids = copyAttribute(el, kAXChildrenAttribute as String) as? [AnyObject] {
                for k in kids where CFGetTypeID(k) == AXUIElementGetTypeID() {
                    let child = k as! AXUIElement
                    if markVisited(child) {
                        queue.append((child, depth + 1))
                    }
                }
            }
        }

        let selected: [ObserveCandidate]
        if candidates.count <= limit {
            selected = candidates
        } else {
            let ranked = candidates.sorted { a, b in
                if a.priority != b.priority { return a.priority < b.priority }
                return a.order < b.order
            }
            selected = ranked.prefix(limit).sorted { $0.order < $1.order }
        }

        var live: [LiveElement] = []
        var focusedId: String?
        for (index, candidate) in selected.enumerated() {
            let id = "e\(index + 1)"
            var item = candidate.item
            item.id = id
            if item.focused, focusedId == nil { focusedId = id }
            live.append(LiveElement(item: item, element: candidate.element))
        }

        return AXSnapshot(app: info, windowTitle: windowTitle, windowFrame: windowFrame,
                          focusedId: focusedId, elements: live)
    }

    public static func pid(of el: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(el, &pid) == .success ? pid : nil
    }

    /// Activates the application owning `el` and raises its window, waiting
    /// briefly until that app is genuinely frontmost so synthetic keyboard
    /// events cannot leak into a previously-focused app.
    @discardableResult
    public static func ensureFrontmost(element el: AXUIElement,
                                       timeout: TimeInterval = 0.35) -> Bool {
        guard let pid = pid(of: el),
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated else { return false }

        let appEl = AXUIElementCreateApplication(pid)
        if let win = asElement(copyAttribute(el, kAXWindowAttribute as String))
            ?? focusedOrMainWindow(of: appEl) {
            _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
            _ = AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        _ = app.activate(options: [.activateAllWindows])
        _ = AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)

        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
            return true
        }
        let deadline = Date().addingTimeInterval(max(0.02, timeout))
        while Date() < deadline {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                return true
            }
            usleep(12_000)
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    public static func performPress(_ el: AXUIElement) -> Bool {
        AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
    }

    public static func focusElement(_ el: AXUIElement) -> Bool {
        if AXUIElementSetAttributeValue(
            el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
            return true
        }
        return AXUIElementPerformAction(el, "AXFocus" as CFString) == .success
    }

    public static func raiseWindow(of app: NSRunningApplication, titleContains: String?) -> Bool {
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        var target: AXUIElement?
        let query = clip(titleContains, 120)
        if let query, !query.isEmpty {
            for win in allWindows(of: appEl) {
                if let title = string(win, kAXTitleAttribute as String),
                   title.localizedCaseInsensitiveContains(query) {
                    target = win
                    break
                }
            }
            if target == nil { return false }
        } else {
            target = focusedOrMainWindow(of: appEl)
        }

        let activated = app.activate(options: [.activateAllWindows])
        var raised = false
        if let target {
            if AXUIElementPerformAction(target, kAXRaiseAction as CFString) == .success {
                raised = true
            }
            _ = AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        _ = AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        return raised || activated
    }

    public static func isAlive(_ el: AXUIElement) -> Bool {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &value) == .success
    }

    private struct ObserveCandidate {
        var item: UIElementItem
        let element: AXUIElement
        let priority: Int
        let order: Int
    }
}

// Quartz rect (top-left origin) -> AppKit rect (bottom-left origin) for NSWindow
// placement. cocoaY = mainHeight - quartzY - height holds for all displays.
public func quartzToCocoa(_ r: CGRect) -> CGRect {
    guard let mainH = NSScreen.screens.first?.frame.height else { return r }
    return CGRect(x: r.origin.x, y: mainH - r.origin.y - r.height,
                  width: r.width, height: r.height)
}

extension CGRect {
    /// Tolerance equality — "would the context shot just duplicate the
    /// element crop" (element fills the window).
    public func approximatelyEquals(_ other: CGRect, tolerance: CGFloat = 2) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance
            && abs(width - other.width) <= tolerance
            && abs(height - other.height) <= tolerance
    }
}
