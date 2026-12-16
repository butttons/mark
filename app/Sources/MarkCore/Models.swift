import CoreGraphics
import Foundation

// Shared codec. Dates are ISO-8601 (readable, sortable); disk files are
// pretty-printed + sorted for human inspection, RPC/compact files sorted.
public enum MarkJSON {
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    public static var compactEncoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

// Quartz-space rectangle in whole points (origin top-left of main display).
public struct Frame: Codable, Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int

    public init(x: Int, y: Int, w: Int, h: Int) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public init(_ rect: CGRect) {
        self.init(x: Int(rect.origin.x.rounded()),
                  y: Int(rect.origin.y.rounded()),
                  w: Int(rect.size.width.rounded()),
                  h: Int(rect.size.height.rounded()))
    }

    public var cgRect: CGRect {
        CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(w), height: CGFloat(h))
    }

    public var center: CGPoint {
        CGPoint(x: CGFloat(x) + CGFloat(w) / 2, y: CGFloat(y) + CGFloat(h) / 2)
    }
}

public struct AppInfo: Codable, Equatable, Sendable {
    public var name: String
    public var bundleId: String
    public var pid: Int32?

    public init(name: String, bundleId: String, pid: Int32? = nil) {
        self.name = name
        self.bundleId = bundleId
        self.pid = pid
    }
}

public enum ControlState: String, Codable, Equatable, Sendable {
    case idle, acting, paused, aborted
}

public enum ObserveScope: String, Codable, Equatable, Sendable {
    case window, screen, app
}

public enum MouseButton: String, Codable, Equatable, Sendable {
    case left, right
}

public enum ScrollDirection: String, Codable, Equatable, Sendable {
    case up, down, left, right
}

public struct UIElementItem: Codable, Equatable, Sendable {
    public var id: String
    public var role: String
    public var label: String?
    public var value: String?
    public var identifier: String?
    public var frame: Frame
    public var actions: [String]
    public var enabled: Bool
    public var focused: Bool

    public init(id: String, role: String, label: String? = nil, value: String? = nil,
                identifier: String? = nil, frame: Frame, actions: [String] = [],
                enabled: Bool = true, focused: Bool = false) {
        self.id = id
        self.role = role
        self.label = label
        self.value = value
        self.identifier = identifier
        self.frame = frame
        self.actions = actions
        self.enabled = enabled
        self.focused = focused
    }
}

public struct ObserveResult: Codable, Equatable, Sendable {
    public var snapshotId: String
    public var app: AppInfo
    public var windowTitle: String
    public var windowFrame: Frame?
    public var screenSize: Frame
    public var focusedId: String?
    public var controlState: ControlState
    public var elements: [UIElementItem]
    public var screenshotPath: String?

    public init(snapshotId: String, app: AppInfo, windowTitle: String,
                windowFrame: Frame? = nil, screenSize: Frame,
                focusedId: String? = nil, controlState: ControlState = .idle,
                elements: [UIElementItem] = [], screenshotPath: String? = nil) {
        self.snapshotId = snapshotId
        self.app = app
        self.windowTitle = windowTitle
        self.windowFrame = windowFrame
        self.screenSize = screenSize
        self.focusedId = focusedId
        self.controlState = controlState
        self.elements = elements
        self.screenshotPath = screenshotPath
    }

    /// Tight token-efficient header + one line per element:
    /// `[e1] Button "Save" @ (420,180 80x28) [AXPress]`
    public func compactText() -> String {
        var lines: [String] = []
        var header = "snapshot=\(snapshotId) app=\(app.name) (\(app.bundleId))"
        if let pid = app.pid { header += " pid=\(pid)" }
        if !windowTitle.isEmpty {
            header += " window=\"\(Self.clean(windowTitle, limit: 100))\""
        }
        if let windowFrame { header += " frame=\(Self.frameText(windowFrame))" }
        header += " screen=\(Self.frameText(screenSize))"
        if let focusedId, !focusedId.isEmpty { header += " focus=\(focusedId)" }
        header += " state=\(controlState.rawValue) elements=\(elements.count)"
        if let screenshotPath, !screenshotPath.isEmpty { header += " shot=\(screenshotPath)" }
        lines.append(header)

        for el in elements {
            var parts = ["[\(el.id)]", Self.roleText(el.role)]
            if let label = el.label, !label.isEmpty {
                parts.append("\"\(Self.clean(label))\"")
            }
            if let value = el.value, !value.isEmpty, value != el.label {
                parts.append("= \"\(Self.clean(value))\"")
            }
            parts.append("@ \(Self.frameText(el.frame))")
            if el.focused { parts.append("focused") }
            if !el.enabled { parts.append("disabled") }
            if !el.actions.isEmpty {
                parts.append("[\(el.actions.joined(separator: ","))]")
            }
            lines.append(parts.joined(separator: " "))
        }
        return lines.joined(separator: "\n")
    }

    private static func frameText(_ f: Frame) -> String {
        "(\(f.x),\(f.y) \(f.w)x\(f.h))"
    }

    private static func roleText(_ role: String) -> String {
        let r = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        return r.isEmpty ? "Element" : r
    }

    private static func clean(_ s: String, limit: Int = 80) -> String {
        let collapsed = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let escaped = collapsed.replacingOccurrences(of: "\"", with: "'")
        guard escaped.count > limit else { return escaped }
        return String(escaped.prefix(max(0, limit - 1))) + "…"
    }
}

public struct CandidateScore: Codable, Equatable, Sendable {
    public var id: String
    public var probability: Double

    public init(id: String, probability: Double) {
        self.id = id
        self.probability = probability
    }
}

public struct PickResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var intent: String
    public var elementId: String?
    public var elementLabel: String?
    public var confidence: Double
    public var candidates: [CandidateScore]
    public var model: String
    public var latencyMs: Int
    public var error: String?

    public init(ok: Bool, intent: String, elementId: String? = nil,
                elementLabel: String? = nil, confidence: Double = 0,
                candidates: [CandidateScore] = [], model: String = "",
                latencyMs: Int = 0, error: String? = nil) {
        self.ok = ok
        self.intent = intent
        self.elementId = elementId
        self.elementLabel = elementLabel
        self.confidence = confidence
        self.candidates = candidates
        self.model = model
        self.latencyMs = latencyMs
        self.error = error
    }
}

public struct GuardResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var action: String
    public var probability: Double
    public var threshold: Double
    public var blocked: Bool
    public var model: String
    public var latencyMs: Int
    public var error: String?

    public init(ok: Bool, action: String, probability: Double = 0,
                threshold: Double = 0, blocked: Bool = false,
                model: String = "", latencyMs: Int = 0, error: String? = nil) {
        self.ok = ok
        self.action = action
        self.probability = probability
        self.threshold = threshold
        self.blocked = blocked
        self.model = model
        self.latencyMs = latencyMs
        self.error = error
    }
}

public struct VerifyResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var expected: String
    public var achieved: Bool
    public var probability: Double
    public var model: String
    public var latencyMs: Int
    public var error: String?

    public init(ok: Bool, expected: String, achieved: Bool = false,
                probability: Double = 0, model: String = "",
                latencyMs: Int = 0, error: String? = nil) {
        self.ok = ok
        self.expected = expected
        self.achieved = achieved
        self.probability = probability
        self.model = model
        self.latencyMs = latencyMs
        self.error = error
    }
}

public struct ActResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var action: String
    public var summary: String
    public var method: String?
    public var target: String?
    public var point: [Int]?
    public var error: String?
    public var controlState: ControlState
    public var guardProbability: Double? = nil

    public init(ok: Bool, action: String, summary: String, method: String? = nil,
                target: String? = nil, point: [Int]? = nil, error: String? = nil,
                controlState: ControlState = .idle,
                guardProbability: Double? = nil) {
        self.ok = ok
        self.action = action
        self.summary = summary
        self.method = method
        self.target = target
        self.point = point
        self.error = error
        self.controlState = controlState
        self.guardProbability = guardProbability
    }
}

public struct ControlStatus: Codable, Equatable, Sendable {
    public var daemonVersion: String
    public var controlState: ControlState
    public var currentAction: String?
    public var axTrusted: Bool
    public var screenCapture: Bool
    public var cachedElements: Int
    public var lastSnapshotId: String?
    public var pauseReason: String?

    public init(daemonVersion: String = MARK_VERSION, controlState: ControlState = .idle,
                currentAction: String? = nil, axTrusted: Bool = false,
                screenCapture: Bool = false, cachedElements: Int = 0,
                lastSnapshotId: String? = nil, pauseReason: String? = nil) {
        self.daemonVersion = daemonVersion
        self.controlState = controlState
        self.currentAction = currentAction
        self.axTrusted = axTrusted
        self.screenCapture = screenCapture
        self.cachedElements = cachedElements
        self.lastSnapshotId = lastSnapshotId
        self.pauseReason = pauseReason
    }
}

public struct RPCRequest: Codable, Equatable, Sendable {
    public var id: String
    public var command: String
    public var app: String?
    public var scope: ObserveScope?
    public var screenshot: Bool?
    public var interactiveOnly: Bool?
    public var maxElements: Int?
    public var target: String?
    public var x: Double?
    public var y: Double?
    public var button: MouseButton?
    public var clicks: Int?
    public var modifiers: [String]?
    public var text: String?
    public var clear: Bool?
    public var submit: Bool?
    public var key: String?
    public var direction: ScrollDirection?
    public var amount: Int?
    public var dx: Int?
    public var dy: Int?
    public var window: String?
    public var urlOrApp: String?
    public var label: String?
    public var forceCGEvent: Bool?
    public var intent: String?
    public var confirm: Bool?
    public var expected: String?
    public var refresh: Bool?
    public var humanConfirmed: Bool?

    public init(id: String = UUID().uuidString, command: String,
                app: String? = nil, scope: ObserveScope? = nil,
                screenshot: Bool? = nil, interactiveOnly: Bool? = nil,
                maxElements: Int? = nil, target: String? = nil,
                x: Double? = nil, y: Double? = nil,
                button: MouseButton? = nil, clicks: Int? = nil,
                modifiers: [String]? = nil, text: String? = nil,
                clear: Bool? = nil, submit: Bool? = nil,
                key: String? = nil, direction: ScrollDirection? = nil,
                amount: Int? = nil, dx: Int? = nil, dy: Int? = nil,
                window: String? = nil, urlOrApp: String? = nil,
                label: String? = nil, forceCGEvent: Bool? = nil,
                intent: String? = nil, confirm: Bool? = nil,
                expected: String? = nil, refresh: Bool? = nil,
                humanConfirmed: Bool? = nil) {
        self.id = id
        self.command = command
        self.app = app
        self.scope = scope
        self.screenshot = screenshot
        self.interactiveOnly = interactiveOnly
        self.maxElements = maxElements
        self.target = target
        self.x = x
        self.y = y
        self.button = button
        self.clicks = clicks
        self.modifiers = modifiers
        self.text = text
        self.clear = clear
        self.submit = submit
        self.key = key
        self.direction = direction
        self.amount = amount
        self.dx = dx
        self.dy = dy
        self.window = window
        self.urlOrApp = urlOrApp
        self.label = label
        self.forceCGEvent = forceCGEvent
        self.intent = intent
        self.confirm = confirm
        self.expected = expected
        self.refresh = refresh
        self.humanConfirmed = humanConfirmed
    }
}

public struct RPCResponse: Codable, Equatable, Sendable {
    public var id: String
    public var ok: Bool
    public var error: String?
    public var observe: ObserveResult?
    public var act: ActResult?
    public var status: ControlStatus?
    public var pick: PickResult?
    public var guardResult: GuardResult?
    public var verify: VerifyResult?

    public init(id: String, ok: Bool = true, error: String? = nil,
                observe: ObserveResult? = nil, act: ActResult? = nil,
                status: ControlStatus? = nil, pick: PickResult? = nil,
                guardResult: GuardResult? = nil, verify: VerifyResult? = nil) {
        self.id = id
        self.ok = ok
        self.error = error
        self.observe = observe
        self.act = act
        self.status = status
        self.pick = pick
        self.guardResult = guardResult
        self.verify = verify
    }
}

public struct KeyCombo: Equatable, Sendable {
    public var keyCode: UInt16
    public var flags: CGEventFlags
    public var display: String

    public init(keyCode: UInt16, flags: CGEventFlags = [], display: String) {
        self.keyCode = keyCode
        self.flags = flags
        self.display = display
    }

    /// Parses combos like `cmd+k`, `command+shift+p`, `ctrl+alt+delete`,
    /// `return`, `esc`, `f1`..`f12`, letters, digits, and punctuation.
    public static func parse(_ spec: String) -> KeyCombo? {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty }) else { return nil }

        var flags: CGEventFlags = []
        var keyToken: String?
        for (index, raw) in parts.enumerated() {
            switch raw.lowercased() {
            case "cmd", "command", "⌘", "meta", "super":
                guard index < parts.count - 1 else { return nil }
                flags.insert(.maskCommand)
            case "ctrl", "control", "⌃":
                guard index < parts.count - 1 else { return nil }
                flags.insert(.maskControl)
            case "alt", "opt", "option", "⌥":
                guard index < parts.count - 1 else { return nil }
                flags.insert(.maskAlternate)
            case "shift", "⇧":
                guard index < parts.count - 1 else { return nil }
                flags.insert(.maskShift)
            default:
                if keyToken != nil { return nil }
                keyToken = raw
            }
        }
        guard let token = keyToken, let key = resolveKey(token) else { return nil }
        return KeyCombo(keyCode: key.code, flags: flags,
                        display: displayFlags(flags) + key.display)
    }

    private static func displayFlags(_ flags: CGEventFlags) -> String {
        var s = ""
        if flags.contains(.maskCommand) { s += "⌘" }
        if flags.contains(.maskControl) { s += "⌃" }
        if flags.contains(.maskAlternate) { s += "⌥" }
        if flags.contains(.maskShift) { s += "⇧" }
        return s
    }

    private static func resolveKey(_ token: String) -> (code: UInt16, display: String)? {
        let lower = token.lowercased()
        switch lower {
        case "return", "enter": return (36, "Return")
        case "escape", "esc": return (53, "Esc")
        case "tab": return (48, "Tab")
        case "space": return (49, "Space")
        case "delete", "backspace": return (51, "Delete")
        case "forwarddelete", "forward delete": return (117, "ForwardDelete")
        case "up": return (126, "↑")
        case "down": return (125, "↓")
        case "left": return (123, "←")
        case "right": return (124, "→")
        case "home": return (115, "Home")
        case "end": return (119, "End")
        case "pageup": return (116, "PageUp")
        case "pagedown": return (121, "PageDown")
        case "f1": return (122, "F1")
        case "f2": return (120, "F2")
        case "f3": return (99, "F3")
        case "f4": return (118, "F4")
        case "f5": return (96, "F5")
        case "f6": return (97, "F6")
        case "f7": return (98, "F7")
        case "f8": return (100, "F8")
        case "f9": return (101, "F9")
        case "f10": return (109, "F10")
        case "f11": return (103, "F11")
        case "f12": return (111, "F12")
        default: break
        }

        guard token.count == 1, let ch = token.lowercased().first else { return nil }
        if let code = letterKeyCodes[ch] { return (code, String(ch).uppercased()) }
        if let code = digitKeyCodes[ch] { return (code, String(ch)) }
        if let code = punctuationKeyCodes[ch] { return (code, String(ch)) }
        return nil
    }

    private static let letterKeyCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
        "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16,
        "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40,
        "n": 45, "m": 46,
    ]

    private static let digitKeyCodes: [Character: UInt16] = [
        "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26,
        "8": 28, "9": 25, "0": 29,
    ]

    private static let punctuationKeyCodes: [Character: UInt16] = [
        "-": 27, "=": 24, "[": 33, "]": 30, "\\": 42, ";": 41, "'": 39,
        ",": 43, ".": 47, "/": 44, "`": 50,
    ]
}

public enum SafetyError: Error, Equatable, Sendable {
    case pausedByUser(String)
    case abortedByUser(String)
    case humanResumeRequired(String)

    public var code: String {
        switch self {
        case .pausedByUser: return "paused_by_user"
        case .abortedByUser: return "aborted_by_user"
        case .humanResumeRequired: return "human_resume_required"
        }
    }

    public var message: String {
        switch self {
        case .pausedByUser(let m), .abortedByUser(let m), .humanResumeRequired(let m):
            return m
        }
    }
}

public final class SafetyGate: @unchecked Sendable {
    public static let syntheticUserData: Int64 = 0x4D41524B

    public var pauseOnMouseMove: Bool
    public var doubleEscAbort: Bool
    public var mouseMoveThreshold: CGFloat
    public var doubleEscWindow: TimeInterval
    public var onStateChange: ((ControlState, String?) -> Void)?

    private let lock = NSLock()
    private var _state: ControlState = .idle
    private var _reason: String?
    private var _currentAction: String?
    private var _requiresHumanResume: Bool = false
    private var _lastEsc: Date?
    private var _mouseAnchor: CGPoint?
    private var _syntheticPoint: CGPoint?
    private var _syntheticAt: Date?

    public init(pauseOnMouseMove: Bool = true, doubleEscAbort: Bool = true,
                mouseMoveThreshold: CGFloat = 10, doubleEscWindow: TimeInterval = 0.65) {
        self.pauseOnMouseMove = pauseOnMouseMove
        self.doubleEscAbort = doubleEscAbort
        self.mouseMoveThreshold = mouseMoveThreshold
        self.doubleEscWindow = doubleEscWindow
        self.onStateChange = nil
    }

    public var state: ControlState {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    public var reason: String? {
        lock.lock()
        defer { lock.unlock() }
        return _reason
    }

    public var currentAction: String? {
        lock.lock()
        defer { lock.unlock() }
        return _currentAction
    }

    public var requiresHumanResume: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _requiresHumanResume
    }

    public func noteSyntheticEvent(at point: CGPoint?, now: Date = Date()) {
        lock.lock()
        if let point {
            _syntheticPoint = point
            _syntheticAt = now
        }
        lock.unlock()
    }

    /// Keyboard events only carry Mark's synthetic tag; never match them
    /// against `_syntheticPoint` (which is the mouse cursor position) or a
    /// physical Esc right after a synthetic click gets silently dropped.
    public func isSyntheticKeyEvent(userData: Int64) -> Bool {
        userData == Self.syntheticUserData
    }

    public func isSyntheticEvent(userData: Int64, location: CGPoint?, now: Date = Date()) -> Bool {
        if userData == Self.syntheticUserData { return true }
        lock.lock()
        defer { lock.unlock() }
        guard let location, let point = _syntheticPoint, let at = _syntheticAt else {
            return false
        }
        guard abs(now.timeIntervalSince(at)) <= 0.08 else { return false }
        let dx = location.x - point.x
        let dy = location.y - point.y
        return (dx * dx + dy * dy).squareRoot() <= 4
    }

    public func beginAction(_ description: String) -> Result<Void, SafetyError> {
        lock.lock()
        if _state == .paused {
            let message = _reason ?? "Paused by user"
            lock.unlock()
            return .failure(.pausedByUser(message))
        }
        if _state == .aborted {
            let message = _reason ?? "Stopped by user"
            lock.unlock()
            return .failure(.abortedByUser(message))
        }
        _state = .acting
        _mouseAnchor = nil
        _currentAction = description
        let callback = onStateChange
        let state = _state
        let reason = _reason
        lock.unlock()
        callback?(state, reason)
        return .success(())
    }

    public func finishAction() {
        lock.lock()
        guard _state == .acting else {
            lock.unlock()
            return
        }
        _state = .idle
        _currentAction = nil
        _mouseAnchor = nil
        let callback = onStateChange
        let reason = _reason
        lock.unlock()
        callback?(.idle, reason)
    }

    public func isInterrupted() -> SafetyError? {
        lock.lock()
        defer { lock.unlock() }
        switch _state {
        case .paused:
            return .pausedByUser(_reason ?? "Paused by user")
        case .aborted:
            return .abortedByUser(_reason ?? "Stopped by user")
        case .idle, .acting:
            return nil
        }
    }

    public func handlePhysicalMouseMove(to point: CGPoint, now: Date = Date()) -> Bool {
        lock.lock()
        guard _state == .acting, pauseOnMouseMove else {
            lock.unlock()
            return false
        }
        guard let anchor = _mouseAnchor else {
            _mouseAnchor = point
            lock.unlock()
            return false
        }
        let dx = point.x - anchor.x
        let dy = point.y - anchor.y
        guard (dx * dx + dy * dy).squareRoot() >= mouseMoveThreshold else {
            lock.unlock()
            return false
        }
        _state = .paused
        _reason = "Paused — mouse moved"
        _requiresHumanResume = true
        _currentAction = nil
        _mouseAnchor = nil
        let callback = onStateChange
        let state = _state
        let reason = _reason
        lock.unlock()
        callback?(state, reason)
        return true
    }

    public func handlePhysicalKeyDown(keyCode: Int64, modifiersEmpty: Bool, now: Date = Date()) -> Bool {
        guard keyCode == 53, modifiersEmpty else { return false }
        lock.lock()
        guard doubleEscAbort else {
            lock.unlock()
            return false
        }
        if let last = _lastEsc {
            let elapsed = now.timeIntervalSince(last)
            if elapsed >= 0, elapsed <= doubleEscWindow {
                _state = .aborted
                _reason = "Stopped — double-Esc"
                _requiresHumanResume = true
                _currentAction = nil
                _lastEsc = nil
                _mouseAnchor = nil
                let callback = onStateChange
                let state = _state
                let reason = _reason
                lock.unlock()
                callback?(state, reason)
                return true
            }
        }
        _lastEsc = now
        lock.unlock()
        return false
    }

    public func pauseForConfirmation(reason: String) {
        lock.lock()
        _state = .paused
        _reason = reason
        _requiresHumanResume = false
        _currentAction = nil
        _mouseAnchor = nil
        let callback = onStateChange
        let state = _state
        let pausedReason = _reason
        lock.unlock()
        callback?(state, pausedReason)
    }

    public func manualStop(reason: String = "Stopped by user", requiresHumanResume: Bool = true) {
        lock.lock()
        _state = .aborted
        _reason = reason
        _requiresHumanResume = requiresHumanResume
        _currentAction = nil
        _lastEsc = nil
        _mouseAnchor = nil
        let callback = onStateChange
        let state = _state
        let reason = _reason
        lock.unlock()
        callback?(state, reason)
    }

    @discardableResult
    public func tryResume(humanConfirmed: Bool) -> Result<Void, SafetyError> {
        lock.lock()
        if (_state == .paused || _state == .aborted), _requiresHumanResume, !humanConfirmed {
            let msg = _reason ?? "Stopped by user"
            lock.unlock()
            return .failure(.humanResumeRequired(msg))
        }
        _state = .idle
        _reason = nil
        _requiresHumanResume = false
        _currentAction = nil
        _lastEsc = nil
        _mouseAnchor = nil
        let callback = onStateChange
        lock.unlock()
        callback?(.idle, nil)
        return .success(())
    }

    public func resume() {
        _ = tryResume(humanConfirmed: true)
    }
}
