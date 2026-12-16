import AppKit
import ApplicationServices
import MarkCore
import Darwin
import MarkUI

/// Serialized observe + act executor. Runs on the main thread so every
/// AppKit visual update (stage, pill) is safe; requests are queued FIFO
/// and only one action runs at a time.
final class ActionEngine {
    let safetyGate: SafetyGate
    let stage: AgentStageController
    let pill: ActionPill
    let config: () -> MarkConfig
    let onBeaconDirty: () -> Void

    private var lastSnapshotId: String?
    private var elementCache: [String: LiveElement] = [:]
    private var lastObserve: ObserveResult?
    private let decisionQueue = DispatchQueue(label: "com.mark.decision", qos: .userInitiated)

    private var pending: [(request: RPCRequest, completion: (RPCResponse) -> Void)] = []
    private var running = false
    private var visualGeneration = 0
    private var restWorkItem: DispatchWorkItem?
    private var sessionEndWorkItem: DispatchWorkItem?

    private static let restMorphDelay: TimeInterval = 1.15
    private static let sessionIdleTimeout: TimeInterval = 18.0

    init(safetyGate: SafetyGate, stage: AgentStageController, pill: ActionPill,
         config: @escaping () -> MarkConfig, onBeaconDirty: @escaping () -> Void) {
        self.safetyGate = safetyGate
        self.stage = stage
        self.pill = pill
        self.config = config
        self.onBeaconDirty = onBeaconDirty
    }

    // MARK: - Config / decisions

    private func reloadConfig() -> MarkConfig { ConfigStore.load() }
    // MARK: - Queue

    func handle(_ request: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        if Thread.isMainThread {
            pending.append((request, completion))
            startNextIfNeeded()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.pending.append((request, completion))
                self?.startNextIfNeeded()
            }
        }
    }

    /// Immediately reject any queued non-status/non-stop RPC calls when the
    /// user triggers pause or double-Esc abort so a hammering agent cannot
    /// coast through buffered commands.
    func abortPending(error: SafetyError) {
        let drain = { [weak self] in
            guard let self else { return }
            self.cancelSessionTimers()
            self.visualGeneration &+= 1
            guard !self.pending.isEmpty else { return }
            var keep: [(request: RPCRequest, completion: (RPCResponse) -> Void)] = []
            for item in self.pending {
                if item.request.command == "status" || item.request.command == "stop" {
                    keep.append(item)
                } else {
                    let act = ActResult(ok: false, action: item.request.command,
                                        summary: error.message, method: nil,
                                        target: item.request.target, point: nil,
                                        error: error.code,
                                        controlState: self.safetyGate.state)
                    item.completion(self.makeResponse(id: item.request.id,
                                                      act: act, error: error.code))
                }
            }
            self.pending = keep
        }
        if Thread.isMainThread {
            drain()
        } else {
            DispatchQueue.main.async(execute: drain)
        }
    }

    private func startNextIfNeeded() {
        guard !running, !pending.isEmpty else { return }
        running = true
        let item = pending.removeFirst()
        execute(item.request) { [weak self] response in
            item.completion(response)
            guard let self else { return }
            self.running = false
            self.onBeaconDirty()
            self.startNextIfNeeded()
        }
    }

    private func execute(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        switch req.command {
        case "status":
            handleStatus(req, completion: completion)
        case "stop":
            handleStop(req, completion: completion)
        case "resume":
            handleResume(req, completion: completion)
        case "see":
            handleSee(req, completion: completion)
        case "click":
            handleClick(req, completion: completion)
        case "type":
            handleType(req, completion: completion)
        case "key":
            handleKey(req, completion: completion)
        case "pick":
            handlePick(req, completion: completion)
        case "guard":
            handleGuard(req, completion: completion)
        case "verify":
            handleVerify(req, completion: completion)
        case "scroll":
            handleScroll(req, completion: completion)
        case "focus":
            handleFocus(req, completion: completion)
        case "open":
            handleOpen(req, completion: completion)
        default:
            fail(req, action: nil, code: "unknown_command",
                 message: "Unknown command: \(req.command)", completion: completion)
        }
    }

    // MARK: - Response helpers

    private func makeResponse(id: String, observe: ObserveResult? = nil,
                              act: ActResult? = nil, status: ControlStatus? = nil,
                              error: String? = nil) -> RPCResponse {
        let ok = error == nil && (act?.ok ?? true)
        return RPCResponse(id: id, ok: ok, error: error,
                           observe: observe, act: act, status: status)
    }

    private func fail(_ req: RPCRequest, action: String?, code: String,
                      message: String? = nil, target: String? = nil,
                      point: CGPoint? = nil,
                      completion: @escaping (RPCResponse) -> Void) {
        var act: ActResult?
        if let action {
            act = ActResult(ok: false, action: action,
                            summary: message ?? code, method: nil,
                            target: target, point: point.map(pointArray),
                            error: code, controlState: safetyGate.state)
        }
        completion(makeResponse(id: req.id, act: act, error: code))
    }

    private func flashBlockedPill(error: SafetyError) {
        guard config().showActionPill else { return }
        let pillState: ControlState = safetyGate.state == .aborted ? .aborted : .paused
        let hint = safetyGate.requiresHumanResume
            ? "Blocked agent call — resume in Mark menu bar"
            : "Confirm with user, then resume"
        pill.show(state: pillState, text: error.message, hint: hint, autoHideAfter: 4)
    }

    private func rejectIfInterrupted(_ req: RPCRequest, action: String?,
                                     completion: @escaping (RPCResponse) -> Void) -> Bool {
        guard let err = safetyGate.isInterrupted() else { return false }
        flashBlockedPill(error: err)
        fail(req, action: action, code: err.code, message: err.message,
             target: req.target, completion: completion)
        return true
    }

    private func beginAction(_ req: RPCRequest, action: String, pillText: String,
                             target: String?, point: CGPoint?,
                             completion: @escaping (RPCResponse) -> Void) -> Bool {
        switch safetyGate.beginAction(pillText) {
        case .failure(let err):
            flashBlockedPill(error: err)
            let act = ActResult(ok: false, action: action, summary: err.message,
                                method: nil, target: target,
                                point: point.map(pointArray), error: err.code,
                                controlState: safetyGate.state)
            completion(makeResponse(id: req.id, act: act, error: err.code))
            return false
        case .success:
            return true
        }
    }

    private func cancelSessionTimers() {
        restWorkItem?.cancel()
        restWorkItem = nil
        sessionEndWorkItem?.cancel()
        sessionEndWorkItem = nil
    }

    private func startVisual(pillText: String, cursorTag: String? = nil) -> Int {
        cancelSessionTimers()
        visualGeneration &+= 1
        let token = visualGeneration
        if config().showActionPill {
            pill.show(state: .acting, text: pillText, hint: "Esc×2")
        }
        if let cursorTag {
            stage.setCursorTag(cursorTag)
        }
        return token
    }

    private func notePassivePresence(pillText: String) {
        guard safetyGate.state == .idle else { return }
        cancelSessionTimers()
        visualGeneration &+= 1
        let token = visualGeneration
        if config().showActionPill {
            pill.show(state: .acting, text: pillText, hint: nil)
        }
        stage.setCursorTag(pillText)
        scheduleIdleCleanup(token: token)
    }

    private func completeAction(_ req: RPCRequest, action: String, summary: String,
                                method: String?, target: String?, point: CGPoint?,
                                token: Int,
                                completion: @escaping (RPCResponse) -> Void) {
        safetyGate.finishAction()
        scheduleIdleCleanup(token: token)
        let act = ActResult(ok: true, action: action, summary: summary,
                            method: method, target: target,
                            point: point.map(pointArray), error: nil,
                            controlState: safetyGate.state)
        completion(makeResponse(id: req.id, act: act))
    }

    private func completeInterrupted(_ req: RPCRequest, action: String,
                                     error: SafetyError, target: String?,
                                     point: CGPoint?,
                                     completion: @escaping (RPCResponse) -> Void) {
        cancelSessionTimers()
        // Do not overwrite the paused/aborted pill — Daemon's onStateChange
        // owns that UI.
        let act = ActResult(ok: false, action: action, summary: error.message,
                            method: nil, target: target,
                            point: point.map(pointArray), error: error.code,
                            controlState: safetyGate.state)
        completion(makeResponse(id: req.id, act: act, error: error.code))
    }

    private func interruptionError() -> SafetyError? {
        if let err = safetyGate.isInterrupted() { return err }
        if safetyGate.state != .acting {
            return .abortedByUser("Stopped — control released")
        }
        return nil
    }

    /// Two-stage persistent Skydive idle lifecycle:
    /// 1. After ~1.15s idle: morphs the status capsule into the compact glowing
    ///    floating orb ("ball of UI") while keeping the agent cursor gently
    ///    breathing where it last worked so it never pops in and out between
    ///    LLM tool calls.
    /// 2. After ~18s with no Mark RPCs: smoothly glides the cursor back into
    ///    the floating orb and tucks the orb away cleanly.
    private func scheduleIdleCleanup(token: Int) {
        cancelSessionTimers()

        let rest = DispatchWorkItem { [weak self] in
            guard let self,
                  self.visualGeneration == token,
                  self.safetyGate.state == .idle else { return }
            self.stage.enterResting(tag: "Thinking…", clearHighlightAfter: 0.45)
            if self.config().showActionPill {
                self.pill.showOrb()
            }
            self.onBeaconDirty()
        }
        restWorkItem = rest
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restMorphDelay, execute: rest)

        let end = DispatchWorkItem { [weak self] in
            guard let self,
                  self.visualGeneration == token,
                  self.safetyGate.state == .idle else { return }
            self.stage.dockToOrb { [weak self] in
                guard let self,
                      self.visualGeneration == token,
                      self.safetyGate.state == .idle else { return }
                if self.config().showActionPill {
                    self.pill.hide()
                }
                self.onBeaconDirty()
            }
        }
        sessionEndWorkItem = end
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.sessionIdleTimeout, execute: end)
    }

    private func pointArray(_ point: CGPoint) -> [Int] {
        [Int(point.x.rounded()), Int(point.y.rounded())]
    }

    // MARK: - Status / control

    private func currentStatus() -> ControlStatus {
        ControlStatus(daemonVersion: MARK_VERSION,
                      controlState: safetyGate.state,
                      currentAction: safetyGate.currentAction,
                      axTrusted: AX.isTrusted(),
                      screenCapture: ScreenCap.hasAccess(),
                      cachedElements: elementCache.count,
                      lastSnapshotId: lastSnapshotId,
                      pauseReason: safetyGate.reason)
    }

    private func handleStatus(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        completion(makeResponse(id: req.id, status: currentStatus()))
    }

    private func handleStop(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        cancelSessionTimers()
        safetyGate.manualStop(reason: "Stopped")
        visualGeneration &+= 1
        stage.clear(keepCursorBriefly: false)
        if config().showActionPill {
            pill.show(state: .aborted, text: "Stopped",
                      hint: "Resume in menu bar or mark resume", autoHideAfter: 4)
        }
        let act = ActResult(ok: true, action: "stop", summary: "Stopped agent control",
                            method: nil, target: nil, point: nil, error: nil,
                            controlState: safetyGate.state)
        completion(makeResponse(id: req.id, act: act))
    }

    private func handleResume(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        switch safetyGate.tryResume(humanConfirmed: req.humanConfirmed == true) {
        case .failure(let err):
            flashBlockedPill(error: err)
            let act = ActResult(ok: false, action: "resume",
                                summary: "Agent control was stopped by the user (\(err.message)). Resume from the Mark menu bar or an interactive terminal.",
                                method: nil, target: nil, point: nil,
                                error: err.code, controlState: safetyGate.state)
            completion(makeResponse(id: req.id, act: act, error: err.code))
        case .success:
            cancelSessionTimers()
            visualGeneration &+= 1
            stage.clear(keepCursorBriefly: false)
            pill.hide()
            let act = ActResult(ok: true, action: "resume", summary: "Resumed agent control",
                                method: nil, target: nil, point: nil, error: nil,
                                controlState: safetyGate.state)
            completion(makeResponse(id: req.id, act: act))
        }
    }

    // MARK: - Observe

    private func observeResult(app query: String?,
                               scope: ObserveScope,
                               interactiveOnly: Bool,
                               maxElements: Int?,
                               screenshot: Bool) -> Result<ObserveResult, TargetError> {
        guard AX.isTrusted() else {
            return .failure(TargetError(code: "ax_not_trusted"))
        }
        guard let app = AX.resolveTargetApp(named: query) else {
            return .failure(TargetError(code: "app_not_found"))
        }
        let limit = maxElements ?? reloadConfig().maxElements
        let snapshot = AX.observe(app: app, scope: scope,
                                  interactiveOnly: interactiveOnly,
                                  maxElements: limit)
        let snapshotId = String(UUID().uuidString.prefix(8))
        elementCache = Dictionary(uniqueKeysWithValues: snapshot.elements.map { ($0.item.id, $0) })
        lastSnapshotId = snapshotId

        var screenshotPath: String?
        if screenshot, ScreenCap.hasAccess() {
            screenshotPath = captureScreenshot(snapshot: snapshot, app: app,
                                               scope: scope, snapshotId: snapshotId)
        }

        let result = ObserveResult(
            snapshotId: snapshotId,
            app: snapshot.app,
            windowTitle: snapshot.windowTitle,
            windowFrame: snapshot.windowFrame,
            screenSize: AX.screenBounds(),
            focusedId: snapshot.focusedId,
            controlState: safetyGate.state,
            elements: snapshot.elements.map(\.item),
            screenshotPath: screenshotPath)
        lastObserve = result
        return .success(result)
    }

    @discardableResult
    private func observeNow(app query: String?) -> ObserveResult? {
        switch observeResult(app: query, scope: .window,
                             interactiveOnly: true, maxElements: nil,
                             screenshot: false) {
        case .success(let result): return result
        case .failure: return nil
        }
    }

    private func handleSee(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        if rejectIfInterrupted(req, action: "see", completion: completion) { return }
        let scope = req.scope ?? .window
        let interactiveOnly = req.interactiveOnly ?? true
        let maxElements = req.maxElements ?? config().maxElements
        switch observeResult(app: req.app, scope: scope,
                             interactiveOnly: interactiveOnly,
                             maxElements: maxElements,
                             screenshot: req.screenshot == true) {
        case .failure(let error):
            let message: String
            switch error.code {
            case "ax_not_trusted": message = "Accessibility permission is required"
            case "app_not_found": message = "No target application found"
            default: message = "Could not observe target application"
            }
            fail(req, action: nil, code: error.code,
                 message: message, completion: completion)
        case .success(let result):
            notePassivePresence(pillText: "Looking at \(shortText(result.app.name, max: 24))")
            completion(makeResponse(id: req.id, observe: result))
        }
    }

    private func captureScreenshot(snapshot: AXSnapshot, app: NSRunningApplication,
                                   scope: ObserveScope, snapshotId: String) -> String? {
        let rect: CGRect
        if scope == .screen {
            rect = AX.screenBounds().cgRect
        } else if let windowFrame = snapshot.windowFrame {
            rect = windowFrame.cgRect
        } else if let front = Shots.frontWindow(pid: app.processIdentifier) {
            rect = front.bounds
        } else {
            rect = AX.screenBounds().cgRect
        }
        guard rect.width >= 2, rect.height >= 2,
              let crop = Shots.captureQuartzRect(rect),
              !Shots.isBlack(crop.image) else { return nil }
        let scaled = Shots.downscaled(crop.image, maxDimension: 1440)
        try? FileManager.default.createDirectory(at: MarkPaths.captures,
                                                 withIntermediateDirectories: true)
        let url = MarkPaths.captures.appendingPathComponent("\(snapshotId).png")
        guard Shots.savePNG(scaled, to: url) else { return nil }
        return url.path
    }

    // MARK: - Decision commands

    private func handlePick(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        if rejectIfInterrupted(req, action: "pick", completion: completion) { return }
        guard let intent = req.intent?.trimmingCharacters(in: .whitespacesAndNewlines),
              !intent.isEmpty else {
            fail(req, action: nil, code: "missing_intent",
                 message: "Intent is required", completion: completion)
            return
        }
        let cfg = reloadConfig()
        guard cfg.decision.enabled else {
            fail(req, action: nil, code: "decision_model_disabled",
                 message: "Decision model is disabled (mark decision on)",
                 completion: completion)
            return
        }
        var observe = lastObserve
        if observe == nil || req.refresh == true || req.app != nil {
            switch observeResult(app: req.app, scope: req.scope ?? .window,
                                 interactiveOnly: req.interactiveOnly ?? true,
                                 maxElements: req.maxElements, screenshot: false) {
            case .success(let fresh):
                observe = fresh
            case .failure(let error):
                let message: String
                switch error.code {
                case "ax_not_trusted": message = "Accessibility permission is required"
                case "app_not_found": message = "No target application found"
                default: message = "Could not observe target application"
                }
                fail(req, action: nil, code: error.code,
                     message: message, completion: completion)
                return
            }
        }
        guard let observe else {
            fail(req, action: nil, code: "observe_failed",
                 message: "Could not observe target application", completion: completion)
            return
        }
        let client = DecisionClient(config: cfg.decision)
        decisionQueue.async { [weak self] in
            do {
                let result = try client.pickElement(intent: intent, observe: observe)
                DispatchQueue.main.async {
                    guard let self else { return }
                    if result.ok, let id = result.elementId {
                        self.highlightPickedElement(id: id, observe: observe)
                        if self.config().showActionPill {
                            let label = result.elementLabel?
                                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            let text = label.isEmpty ? "Picked \(id)" : "Picked \(id): \(label)"
                            self.pill.show(state: .acting,
                                           text: self.shortText(text, max: 80),
                                           hint: nil, autoHideAfter: 1.5)
                        }
                    }
                    completion(RPCResponse(id: req.id, ok: true, pick: result))
                }
            } catch {
                fputs("markd: decision pick failed: \(error)\n", stderr)
                DispatchQueue.main.async { [weak self] in
                    self?.fail(req, action: nil, code: "decision_failed",
                               message: "Decision model failed: \(error)",
                               completion: completion)
                }
            }
        }
    }

    private func highlightPickedElement(id: String, observe: ObserveResult) {
        guard let item = observe.elements.first(where: { $0.id == id }) else { return }
        stage.showTarget(rect: item.frame.cgRect, point: nil)
        visualGeneration &+= 1
        let token = visualGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.visualGeneration == token,
                  self.safetyGate.state == .idle else { return }
            self.stage.clear(keepCursorBriefly: false)
        }
    }

    private func handleGuard(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        if rejectIfInterrupted(req, action: "guard", completion: completion) { return }
        guard let actionSummary = (req.label ?? req.text ?? req.target)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !actionSummary.isEmpty else {
            fail(req, action: nil, code: "missing_label",
                 message: "Action description is required", completion: completion)
            return
        }
        let cfg = reloadConfig()
        guard cfg.decision.enabled else {
            fail(req, action: nil, code: "decision_model_disabled",
                 message: "Decision model is disabled (mark decision on)",
                 completion: completion)
            return
        }
        let appName = req.app ?? lastObserve?.app.name ?? ""
        let windowTitle = lastObserve?.windowTitle ?? ""
        let targetDetail: String? = req.target == actionSummary ? nil : req.target
        let client = DecisionClient(config: cfg.decision)
        decisionQueue.async { [weak self] in
            do {
                let result = try client.assessDestructive(
                    app: appName, window: windowTitle,
                    actionSummary: actionSummary, targetDetail: targetDetail)
                DispatchQueue.main.async {
                    completion(RPCResponse(id: req.id, ok: true, guardResult: result))
                }
            } catch {
                fputs("markd: decision guard failed: \(error)\n", stderr)
                DispatchQueue.main.async {
                    self?.fail(req, action: nil, code: "decision_failed",
                               message: "Decision model failed: \(error)",
                               completion: completion)
                }
            }
        }
    }

    private func handleVerify(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        if rejectIfInterrupted(req, action: "verify", completion: completion) { return }
        guard let expected = (req.expected ?? req.intent ?? req.text)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !expected.isEmpty else {
            fail(req, action: nil, code: "missing_expected",
                 message: "Expected outcome is required", completion: completion)
            return
        }
        let cfg = reloadConfig()
        guard cfg.decision.enabled else {
            fail(req, action: nil, code: "decision_model_disabled",
                 message: "Decision model is disabled (mark decision on)",
                 completion: completion)
            return
        }
        let observe: ObserveResult
        switch observeResult(app: req.app, scope: req.scope ?? .window,
                             interactiveOnly: false,
                             maxElements: req.maxElements, screenshot: false) {
        case .success(let fresh):
            observe = fresh
        case .failure(let error):
            let message: String
            switch error.code {
            case "ax_not_trusted": message = "Accessibility permission is required"
            case "app_not_found": message = "No target application found"
            default: message = "Could not observe target application"
            }
            fail(req, action: nil, code: error.code,
                 message: message, completion: completion)
            return
        }
        let client = DecisionClient(config: cfg.decision)
        decisionQueue.async { [weak self] in
            do {
                let result = try client.verifyOutcome(expected: expected, observe: observe)
                DispatchQueue.main.async {
                    completion(RPCResponse(id: req.id, ok: true, verify: result))
                }
            } catch {
                fputs("markd: decision verify failed: \(error)\n", stderr)
                DispatchQueue.main.async {
                    self?.fail(req, action: nil, code: "decision_failed",
                               message: "Decision model failed: \(error)",
                               completion: completion)
                }
            }
        }
    }

    // MARK: - Target resolution

    private enum Target {
        case element(LiveElement?, UIElementItem, rect: CGRect, id: String)
        case point(CGPoint, label: String)
    }

    private func parsePoint(_ spec: String) -> CGPoint? {
        let parts = spec.split(separator: ",", maxSplits: 1).map {
            String($0).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) else {
            return nil
        }
        return CGPoint(x: x, y: y)
    }

    private func coordLabel(_ point: CGPoint) -> String {
        "(\(Int(point.x.rounded())), \(Int(point.y.rounded())))"
    }

    private func shortText(_ text: String, max: Int = 24) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        if flat.count <= max { return flat }
        return String(flat.prefix(max)) + "…"
    }

    private func displayLabel(for item: UIElementItem) -> String {
        let raw = (item.label ?? item.value ?? item.identifier ?? item.role)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\"\(shortText(raw, max: 24))\""
    }

    private struct TargetError: Error {
        let code: String
    }

    private func parseTargetSpec(_ spec: String) -> Result<Target, TargetError> {
        if let live = elementCache[spec] {
            let item = live.item
            var rect = item.frame.cgRect
            let alive = AX.isAlive(live.element)
            if alive, let liveRect = AX.frame(of: live.element),
               liveRect.width > 0.5, liveRect.height > 0.5 {
                rect = liveRect
            }
            return .success(.element(alive ? live : nil, item, rect: rect, id: spec))
        }
        if let point = parsePoint(spec) {
            return .success(.point(point, label: coordLabel(point)))
        }
        return .failure(TargetError(code: "element_not_found"))
    }

    private func resolveRequiredTarget(_ req: RPCRequest) -> Result<Target, TargetError> {
        if let spec = req.target, !spec.isEmpty {
            return parseTargetSpec(spec)
        }
        if let x = req.x, let y = req.y {
            let point = CGPoint(x: x, y: y)
            return .success(.point(point, label: coordLabel(point)))
        }
        return .failure(TargetError(code: "missing_target"))
    }

    private func resolveOptionalTarget(_ req: RPCRequest) -> Result<Target?, TargetError> {
        if let spec = req.target, !spec.isEmpty {
            switch parseTargetSpec(spec) {
            case .success(let target): return .success(Optional(target))
            case .failure(let error): return .failure(error)
            }
        }
        if let x = req.x, let y = req.y {
            let point = CGPoint(x: x, y: y)
            return .success(.point(point, label: coordLabel(point)))
        }
        return .success(nil)
    }

    private func targetPoint(_ target: Target) -> CGPoint {
        switch target {
        case .element(_, _, let rect, _):
            return CGPoint(x: rect.midX, y: rect.midY)
        case .point(let point, _):
            return point
        }
    }

    private func targetLabel(_ target: Target) -> String {
        switch target {
        case .element(_, let item, _, _):
            return displayLabel(for: item)
        case .point(let point, _):
            return coordLabel(point)
        }
    }

    private func describeTarget(_ target: Target) -> String {
        switch target {
        case .element(_, let item, _, _):
            let role = item.role.hasPrefix("AX") ? String(item.role.dropFirst(2)) : item.role
            return "\(role) \(displayLabel(for: item))"
        case .point(_, let label):
            return label
        }
    }

    private func targetIdentifier(_ target: Target) -> String {
        switch target {
        case .element(_, _, _, let id):
            return id
        case .point(let point, _):
            return "\(Int(point.x.rounded())),\(Int(point.y.rounded()))"
        }
    }

    private func liveElement(_ target: Target) -> LiveElement? {
        if case .element(let live, _, _, _) = target { return live }
        return nil
    }

    private func showHighlight(for target: Target) {
        switch target {
        case .element(_, _, let rect, _):
            stage.showTarget(rect: rect, point: nil)
        case .point(let point, _):
            stage.showTarget(rect: nil, point: point)
        }
    }

    // MARK: - Visual helpers

    private func glide(to point: CGPoint, tag: String? = nil,
                       completion: @escaping (SafetyError?) -> Void) {
        if config().showCursor {
            stage.animateCursor(to: point, duration: nil, tag: tag,
                                safetyGate: safetyGate) { [weak self] completed in
                guard let self else { return }
                if let err = self.interruptionError() {
                    completion(err)
                    return
                }
                if !completed && self.safetyGate.state != .acting {
                    completion(.abortedByUser("Stopped — control released"))
                    return
                }
                completion(nil)
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self else { return }
                completion(self.interruptionError())
            }
        }
    }

    // MARK: - Decision guardrail

    private func runDestructiveGuardIfNeeded(actionSummary: String,
                                             targetDetail: String?,
                                             confirm: Bool?,
                                             completion: @escaping (GuardResult?) -> Void) {
        let cfg = reloadConfig()
        guard cfg.decision.enabled, cfg.decision.guardDestructive,
              confirm != true else {
            completion(nil)
            return
        }
        if config().showActionPill {
            pill.show(state: .acting, text: "Checking safety…", hint: "Esc×2 to stop")
        }
        let observe = lastObserve
        let appName = observe?.app.name ?? ""
        let windowTitle = observe?.windowTitle ?? ""
        let client = DecisionClient(config: cfg.decision)
        decisionQueue.async { [weak self] in
            do {
                let result = try client.assessDestructive(
                    app: appName, window: windowTitle,
                    actionSummary: actionSummary, targetDetail: targetDetail)
                DispatchQueue.main.async {
                    guard let self else { return }
                    if result.blocked {
                        let pct = Int((result.probability * 100).rounded())
                        self.safetyGate.pauseForConfirmation(
                            reason: "Confirm destructive action (\(pct)%): \(actionSummary)")
                        completion(result)
                    } else {
                        completion(nil)
                    }
                }
            } catch {
                fputs("markd: decision guard failed: \(error)\n", stderr)
                DispatchQueue.main.async {
                    completion(nil)
                }
            }
        }
    }

    // MARK: - Click

    private func handleClick(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        let hasExplicitTarget = !(req.target ?? "").isEmpty || (req.x != nil && req.y != nil)
        if !hasExplicitTarget, let intent = req.intent, !intent.isEmpty {
            clickByIntent(req, intent: intent, completion: completion)
            return
        }

        let target: Target
        switch resolveRequiredTarget(req) {
        case .failure(let error):
            fail(req, action: "click", code: error.code,
                 message: "Could not resolve click target", completion: completion)
            return
        case .success(let value):
            target = value
        }
        performClick(req, target: target, completion: completion)
    }

    private func clickByIntent(_ req: RPCRequest, intent: String,
                               completion: @escaping (RPCResponse) -> Void) {
        let cfg = reloadConfig()
        guard cfg.decision.enabled else {
            fail(req, action: "click", code: "decision_model_disabled",
                 message: "Decision model is disabled (mark decision on)",
                 completion: completion)
            return
        }
        if lastObserve == nil || req.refresh == true || req.app != nil {
            guard observeNow(app: req.app) != nil else {
                fail(req, action: "click", code: "observe_failed",
                     message: "Could not observe target application",
                     completion: completion)
                return
            }
        }
        guard let observe = lastObserve else {
            fail(req, action: "click", code: "observe_failed",
                 message: "Could not observe target application",
                 completion: completion)
            return
        }
        let client = DecisionClient(config: cfg.decision)
        decisionQueue.async { [weak self] in
            do {
                let picked = try client.pickElement(intent: intent, observe: observe)
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard let elementId = picked.elementId,
                          picked.confidence >= 0.45 else {
                        let confidence = String(format: "%.2f", picked.confidence)
                        let act = ActResult(
                            ok: false, action: "click",
                            summary: "No confident element match for \"\(intent)\" (confidence \(confidence))",
                            method: nil, target: nil, point: nil,
                            error: "element_not_found",
                            controlState: self.safetyGate.state)
                        completion(self.makeResponse(id: req.id, act: act,
                                                     error: "element_not_found"))
                        return
                    }
                    var resolved = req
                    resolved.target = elementId
                    resolved.x = nil
                    resolved.y = nil
                    let target: Target
                    switch self.resolveRequiredTarget(resolved) {
                    case .failure:
                        let confidence = String(format: "%.2f", picked.confidence)
                        let act = ActResult(
                            ok: false, action: "click",
                            summary: "No confident element match for \"\(intent)\" (confidence \(confidence))",
                            method: nil, target: elementId, point: nil,
                            error: "element_not_found",
                            controlState: self.safetyGate.state)
                        completion(self.makeResponse(id: req.id, act: act,
                                                     error: "element_not_found"))
                        return
                    case .success(let value):
                        target = value
                    }
                    self.performClick(resolved, target: target, completion: completion)
                }
            } catch {
                fputs("markd: decision pick failed: \(error)\n", stderr)
                DispatchQueue.main.async { [weak self] in
                    self?.fail(req, action: "click", code: "decision_failed",
                               message: "Decision model failed: \(error)",
                               completion: completion)
                }
            }
        }
    }

    private func performClick(_ req: RPCRequest, target: Target,
                              completion: @escaping (RPCResponse) -> Void) {
        let point = targetPoint(target)
        let label = targetLabel(target)
        let ident = targetIdentifier(target)
        let description = describeTarget(target)
        let customLabel = req.label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCustomLabel = customLabel != nil && !customLabel!.isEmpty
        let actionSummary = hasCustomLabel
            ? "\(customLabel!) (Clicking \(description))"
            : "Clicking \(description)"
        runDestructiveGuardIfNeeded(actionSummary: actionSummary,
                                    targetDetail: description,
                                    confirm: req.confirm) { [weak self] blocked in
            guard let self else { return }
            if let blocked {
                let act = ActResult(
                    ok: false, action: "click",
                    summary: "Blocked by System-1 safety guardrail — confirm with user and retry with confirm=true",
                    method: nil, target: ident,
                    point: self.pointArray(point),
                    error: "destructive_action_blocked",
                    controlState: .paused,
                    guardProbability: blocked.probability)
                completion(self.makeResponse(id: req.id, act: act,
                                             error: "destructive_action_blocked"))
                return
            }
            let pillText = hasCustomLabel ? customLabel! : "Clicking \(label)"
            let cursorTag = hasCustomLabel ? customLabel! : label
            guard self.beginAction(req, action: "click", pillText: pillText,
                                   target: ident, point: point,
                                   completion: completion) else { return }
            let token = self.startVisual(pillText: pillText, cursorTag: cursorTag)
            self.showHighlight(for: target)

            self.glide(to: point, tag: cursorTag) { [weak self] err in
                guard let self else { return }
                if let err {
                    self.completeInterrupted(req, action: "click", error: err,
                                             target: ident, point: point,
                                             completion: completion)
                    return
                }
                // Brief visual lock-on beat so human eyes clearly see the
                // highlight + pointer land on the control before clicking.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.075) { [weak self] in
                    guard let self else { return }
                    if let err = self.interruptionError() {
                        self.completeInterrupted(req, action: "click", error: err,
                                                 target: ident, point: point,
                                                 completion: completion)
                        return
                    }
                    self.stage.playClickRipple(at: point) { [weak self] in
                        guard let self else { return }
                        if let err = self.interruptionError() {
                            self.completeInterrupted(req, action: "click", error: err,
                                                     target: ident, point: point,
                                                     completion: completion)
                            return
                        }
                        let method = self.executeClick(req, point: point,
                                                       live: self.liveElement(target))
                        self.completeAction(req, action: "click",
                                            summary: "Clicked \(label)", method: method,
                                            target: ident, point: point, token: token,
                                            completion: completion)
                    }
                }
            }
        }
    }

    private func executeClick(_ req: RPCRequest, point: CGPoint, live: LiveElement?) -> String {
        let clicks = max(1, min(2, req.clicks ?? 1))
        let button = req.button ?? .left
        let flags = parseModifiers(req.modifiers)
        if let live, clicks == 1, button == .left, flags.isEmpty,
           req.forceCGEvent != true {
            if AX.actionNames(of: live.element).contains("AXPress"),
               AX.performPress(live.element) {
                return "ax"
            }
        }
        if let live {
            _ = AX.ensureFrontmost(element: live.element, timeout: 0.20)
        }
        postClickEvents(at: point, button: button, clicks: clicks, flags: flags)
        return "cgevent"
    }

    private func postClickEvents(at point: CGPoint, button: MouseButton,
                                 clicks: Int, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        let cgButton: CGMouseButton = button == .left ? .left : .right
        let downType: CGEventType = button == .left ? .leftMouseDown : .rightMouseDown
        let upType: CGEventType = button == .left ? .leftMouseUp : .rightMouseUp

        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                              mouseCursorPosition: point, mouseButton: .left) {
            move.flags = flags
            postTagged(move, at: point)
        }
        let count = max(1, clicks)
        for index in 1...count {
            if let down = CGEvent(mouseEventSource: source, mouseType: downType,
                                  mouseCursorPosition: point, mouseButton: cgButton) {
                down.flags = flags
                down.setIntegerValueField(.mouseEventClickState, value: Int64(index))
                postTagged(down, at: point)
            }
            if let up = CGEvent(mouseEventSource: source, mouseType: upType,
                                mouseCursorPosition: point, mouseButton: cgButton) {
                up.flags = flags
                up.setIntegerValueField(.mouseEventClickState, value: Int64(index))
                postTagged(up, at: point)
            }
            if index < count { usleep(70_000) }
        }
    }

    private func postTagged(_ event: CGEvent, at point: CGPoint?) {
        event.setIntegerValueField(.eventSourceUserData,
                                   value: SafetyGate.syntheticUserData)
        safetyGate.noteSyntheticEvent(at: point)
        event.post(tap: .cghidEventTap)
    }

    private func parseModifiers(_ list: [String]?) -> CGEventFlags {
        guard let list else { return [] }
        var flags: CGEventFlags = []
        for raw in list {
            for part in raw.split(whereSeparator: { $0 == "," || $0 == "+" || $0 == " " }) {
                let token = String(part).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                switch token {
                case "cmd", "command", "⌘", "meta": flags.insert(.maskCommand)
                case "shift", "⇧": flags.insert(.maskShift)
                case "alt", "option", "opt", "⌥": flags.insert(.maskAlternate)
                case "ctrl", "control", "⌃": flags.insert(.maskControl)
                case "fn": flags.insert(.maskSecondaryFn)
                default: break
                }
            }
        }
        return flags
    }

    // MARK: - Type

    private func handleType(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        guard let text = req.text else {
            fail(req, action: "type", code: "missing_text",
                 message: "Text is required", completion: completion)
            return
        }
        var target: Target?
        if let spec = req.target, !spec.isEmpty {
            switch parseTargetSpec(spec) {
            case .failure(let error):
                fail(req, action: "type", code: error.code,
                     message: "Could not resolve type target", completion: completion)
                return
            case .success(let value):
                target = value
            }
        }

        let pillText = text.isEmpty ? "Typing" : "Typing \"\(shortText(text))\""
        let ident = target.map { targetIdentifier($0) }
        let point = target.map { targetPoint($0) }
        let description = target.map { describeTarget($0) }
        let actionSummary: String
        if let description {
            actionSummary = text.isEmpty
                ? "Typing into \(description)"
                : "Typing \"\(shortText(text))\" into \(description)"
        } else {
            actionSummary = pillText
        }
        runDestructiveGuardIfNeeded(actionSummary: actionSummary,
                                    targetDetail: description,
                                    confirm: req.confirm) { [weak self] blocked in
            guard let self else { return }
            if let blocked {
                let act = ActResult(
                    ok: false, action: "type",
                    summary: "Blocked by System-1 safety guardrail — confirm with user and retry with confirm=true",
                    method: nil, target: ident,
                    point: point.map { self.pointArray($0) },
                    error: "destructive_action_blocked",
                    controlState: .paused,
                    guardProbability: blocked.probability)
                completion(self.makeResponse(id: req.id, act: act,
                                             error: "destructive_action_blocked"))
                return
            }
            guard self.beginAction(req, action: "type", pillText: pillText,
                                   target: ident, point: point,
                                   completion: completion) else { return }
            let token = self.startVisual(pillText: pillText, cursorTag: "Typing…")

            guard let target else {
                self.continueTyping(req, text: text, targetName: nil, point: nil,
                                    focusMethod: "cgevent", token: token,
                                    completion: completion)
                return
            }
            self.showHighlight(for: target)
            let focusPoint = self.targetPoint(target)
            self.glide(to: focusPoint, tag: "Focusing…") { [weak self] err in
                guard let self else { return }
                if let err {
                    self.completeInterrupted(req, action: "type", error: err,
                                             target: ident, point: point,
                                             completion: completion)
                    return
                }
                self.focusTarget(target) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .failure(let err):
                        self.completeInterrupted(req, action: "type", error: err,
                                                 target: ident, point: point,
                                                 completion: completion)
                    case .success(let method):
                        // Park the cursor neatly beside the text box while typing
                        // so it never blocks the text the user is watching appear.
                        if case .element(_, _, let rect, _) = target, self.config().showCursor {
                            self.stage.parkBesideRect(rect, tag: "Typing…", safetyGate: self.safetyGate)
                        } else {
                            self.stage.setCursorTag("Typing…")
                        }
                        self.continueTyping(req, text: text, targetName: ident, point: point,
                                            focusMethod: method, token: token,
                                            completion: completion)
                    }
                }
            }
        }
    }

    private func focusTarget(_ target: Target,
                             completion: @escaping (Result<String, SafetyError>) -> Void) {
        if let err = interruptionError() {
            completion(.failure(err))
            return
        }
        switch target {
        case .element(let live, _, let rect, _):
            // CRITICAL: Always activate the target app & raise its window BEFORE
            // focusing/typing. AXUIElementSetAttributeValue(kAXFocusedAttribute)
            // succeeds even on a background app, which would otherwise send
            // synthetic CGEvent keystrokes into whatever app was previously frontmost.
            let frontmost = live.map { AX.ensureFrontmost(element: $0.element, timeout: 0.40) } ?? false
            if frontmost, let live, AX.focusElement(live.element) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                    guard let self else { return }
                    if let err = self.interruptionError() {
                        completion(.failure(err))
                        return
                    }
                    completion(.success("ax"))
                }
                return
            }
            let point = CGPoint(x: rect.midX, y: rect.midY)
            stage.playClickRipple(at: point) { [weak self] in
                guard let self else { return }
                if let err = self.interruptionError() {
                    completion(.failure(err))
                    return
                }
                self.postClickEvents(at: point, button: .left, clicks: 1, flags: [])
                // Give macOS a brief moment to complete window activation before keystrokes.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    guard let self else { return }
                    if let err = self.interruptionError() {
                        completion(.failure(err))
                        return
                    }
                    completion(.success("cgevent"))
                }
            }
        case .point(let point, _):
            stage.playClickRipple(at: point) { [weak self] in
                guard let self else { return }
                if let err = self.interruptionError() {
                    completion(.failure(err))
                    return
                }
                self.postClickEvents(at: point, button: .left, clicks: 1, flags: [])
                completion(.success("cgevent"))
            }
        }
    }

    private func continueTyping(_ req: RPCRequest, text: String, targetName: String?,
                                point: CGPoint?, focusMethod: String, token: Int,
                                completion: @escaping (RPCResponse) -> Void) {
        if let err = interruptionError() {
            completeInterrupted(req, action: "type", error: err,
                                target: targetName, point: point, completion: completion)
            return
        }
        if req.clear == true {
            postKey(keyCode: 0, flags: .maskCommand) // ⌘A
            postKey(keyCode: 51, flags: [])          // Delete
        }
        let chunks = chunkText(text, size: 8)
        typeChunks(chunks, index: 0) { [weak self] err in
            guard let self else { return }
            if let err {
                self.completeInterrupted(req, action: "type", error: err,
                                         target: targetName, point: point,
                                         completion: completion)
                return
            }
            if req.submit == true {
                if let err = self.interruptionError() {
                    self.completeInterrupted(req, action: "type", error: err,
                                             target: targetName, point: point,
                                             completion: completion)
                    return
                }
                self.postKey(keyCode: 36, flags: []) // Return
            }
            let summary = text.isEmpty ? "Typed no text" : "Typed \"\(self.shortText(text))\""
            self.completeAction(req, action: "type", summary: summary,
                                method: focusMethod, target: targetName,
                                point: point, token: token, completion: completion)
        }
    }

    private func chunkText(_ text: String, size: Int) -> [String] {
        guard !text.isEmpty else { return [] }
        var chunks: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if current.count >= size {
                chunks.append(current)
                current = ""
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    private func typeChunks(_ chunks: [String], index: Int,
                            completion: @escaping (SafetyError?) -> Void) {
        if let err = interruptionError() {
            completion(err)
            return
        }
        guard index < chunks.count else {
            completion(nil)
            return
        }
        postUnicode(chunks[index])
        if index + 1 < chunks.count {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { [weak self] in
                guard let self else { return }
                self.typeChunks(chunks, index: index + 1, completion: completion)
            }
        } else {
            completion(interruptionError())
        }
    }

    private func postUnicode(_ string: String) {
        let utf16 = Array(string.utf16)
        guard !utf16.isEmpty else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown) else {
                continue
            }
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData,
                                       value: SafetyGate.syntheticUserData)
            utf16.withUnsafeBufferPointer { buffer in
                if let base = buffer.baseAddress {
                    event.keyboardSetUnicodeString(stringLength: utf16.count,
                                                   unicodeString: base)
                }
            }
            safetyGate.noteSyntheticEvent(at: nil)
            event.post(tap: .cghidEventTap)
        }
    }

    private func postKey(keyCode: UInt16, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode,
                                      keyDown: keyDown) else { continue }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData,
                                       value: SafetyGate.syntheticUserData)
            safetyGate.noteSyntheticEvent(at: nil)
            event.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Key

    private func handleKey(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        guard let spec = req.key, !spec.isEmpty, let combo = KeyCombo.parse(spec) else {
            fail(req, action: "key", code: "invalid_key",
                 message: "Could not parse key combination", completion: completion)
            return
        }
        let pillText = "Pressing \(combo.display)"
        runDestructiveGuardIfNeeded(actionSummary: pillText,
                                    targetDetail: nil,
                                    confirm: req.confirm) { [weak self] blocked in
            guard let self else { return }
            if let blocked {
                let act = ActResult(
                    ok: false, action: "key",
                    summary: "Blocked by System-1 safety guardrail — confirm with user and retry with confirm=true",
                    method: nil, target: nil, point: nil,
                    error: "destructive_action_blocked",
                    controlState: .paused,
                    guardProbability: blocked.probability)
                completion(self.makeResponse(id: req.id, act: act,
                                             error: "destructive_action_blocked"))
                return
            }
            guard self.beginAction(req, action: "key", pillText: pillText,
                                   target: nil, point: nil,
                                   completion: completion) else { return }
            let token = self.startVisual(pillText: pillText)
            if let err = self.interruptionError() {
                self.completeInterrupted(req, action: "key", error: err,
                                         target: nil, point: nil,
                                         completion: completion)
                return
            }
            self.postKey(keyCode: combo.keyCode, flags: combo.flags)
            self.completeAction(req, action: "key", summary: "Pressed \(combo.display)",
                                method: "cgevent", target: nil, point: nil,
                                token: token, completion: completion)
        }
    }

    // MARK: - Scroll

    private func handleScroll(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        let target: Target?
        switch resolveOptionalTarget(req) {
        case .failure(let error):
            fail(req, action: "scroll", code: error.code,
                 message: "Could not resolve scroll target", completion: completion)
            return
        case .success(let value):
            target = value
        }

        let amount = req.amount ?? 5
        var wheelX = req.dx ?? 0
        var wheelY = req.dy ?? 0
        let hasExplicitDelta = req.dx != nil || req.dy != nil
        if !hasExplicitDelta, let direction = req.direction {
            switch direction {
            case .up: wheelY = amount
            case .down: wheelY = -amount
            case .left: wheelX = amount
            case .right: wheelX = -amount
            }
        }
        guard wheelX != 0 || wheelY != 0 else {
            fail(req, action: "scroll", code: "empty_scroll",
                 message: "No scroll delta", completion: completion)
            return
        }

        let directionName: String
        if !hasExplicitDelta, let direction = req.direction {
            directionName = direction.rawValue
        } else {
            directionName = "dx \(wheelX), dy \(wheelY)"
        }
        let pillText = "Scrolling \(directionName)"
        let ident = target.map { targetIdentifier($0) }
        let point = target.map { targetPoint($0) }
        guard beginAction(req, action: "scroll", pillText: pillText,
                          target: ident, point: point, completion: completion) else { return }
        let token = startVisual(pillText: pillText, cursorTag: pillText)
        let eventPoint = point ?? AX.mouseQuartzPoint()

        if let target {
            showHighlight(for: target)
            glide(to: targetPoint(target), tag: pillText) { [weak self] err in
                guard let self else { return }
                if let err {
                    self.completeInterrupted(req, action: "scroll", error: err,
                                             target: ident, point: point,
                                             completion: completion)
                    return
                }
                let steps = max(1, min(8, max(abs(wheelX), abs(wheelY))))
                self.postScrollStep(wheelX: wheelX, wheelY: wheelY,
                                    totalSteps: steps, index: 1,
                                    eventPoint: eventPoint, req: req,
                                    summary: "Scrolled \(directionName)",
                                    target: ident, point: point, token: token,
                                    completion: completion)
            }
        } else {
            let steps = max(1, min(8, max(abs(wheelX), abs(wheelY))))
            postScrollStep(wheelX: wheelX, wheelY: wheelY,
                           totalSteps: steps, index: 1,
                           eventPoint: eventPoint, req: req,
                           summary: "Scrolled \(directionName)",
                           target: ident, point: point, token: token,
                           completion: completion)
        }
    }

    private func postScrollStep(wheelX: Int, wheelY: Int, totalSteps: Int, index: Int,
                                eventPoint: CGPoint, req: RPCRequest, summary: String,
                                target: String?, point: CGPoint?, token: Int,
                                completion: @escaping (RPCResponse) -> Void) {
        if let err = interruptionError() {
            completeInterrupted(req, action: "scroll", error: err,
                                target: target, point: point, completion: completion)
            return
        }
        guard index <= totalSteps else {
            completeAction(req, action: "scroll", summary: summary,
                           method: "cgevent", target: target, point: point,
                           token: token, completion: completion)
            return
        }
        let currentX = Int((Double(wheelX) * Double(index) / Double(totalSteps)).rounded())
        let previousX = Int((Double(wheelX) * Double(index - 1) / Double(totalSteps)).rounded())
        let currentY = Int((Double(wheelY) * Double(index) / Double(totalSteps)).rounded())
        let previousY = Int((Double(wheelY) * Double(index - 1) / Double(totalSteps)).rounded())
        let stepX = currentX - previousX
        let stepY = currentY - previousY

        if let event = CGEvent(scrollWheelEvent2Source: nil, units: .line,
                               wheelCount: 2, wheel1: Int32(stepY),
                               wheel2: Int32(stepX), wheel3: 0) {
            event.location = eventPoint
            event.setIntegerValueField(.eventSourceUserData,
                                       value: SafetyGate.syntheticUserData)
            safetyGate.noteSyntheticEvent(at: eventPoint)
            event.post(tap: .cghidEventTap)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.014) { [weak self] in
            guard let self else { return }
            self.postScrollStep(wheelX: wheelX, wheelY: wheelY,
                                totalSteps: totalSteps, index: index + 1,
                                eventPoint: eventPoint, req: req, summary: summary,
                                target: target, point: point, token: token,
                                completion: completion)
        }
    }

    // MARK: - Focus

    private func handleFocus(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        let query = req.app ?? req.target
        guard let app = AX.resolveTargetApp(named: query) else {
            fail(req, action: "focus", code: "app_not_found",
                 message: "Application not found", completion: completion)
            return
        }
        let appName = app.localizedName ?? query ?? "app"
        let pillText = "Focusing \(appName)"
        guard beginAction(req, action: "focus", pillText: pillText,
                          target: query, point: nil, completion: completion) else { return }
        let token = startVisual(pillText: pillText)
        if let err = interruptionError() {
            completeInterrupted(req, action: "focus", error: err,
                                target: query, point: nil, completion: completion)
            return
        }
        if #available(macOS 14.0, *) {
            app.activate()
        } else {
            app.activate(options: [.activateIgnoringOtherApps])
        }
        var raised = false
        if let window = req.window, !window.isEmpty {
            raised = AX.raiseWindow(of: app, titleContains: window)
        }
        let summary = raised ? "Focused \(appName) and raised window" : "Focused \(appName)"
        completeAction(req, action: "focus", summary: summary,
                       method: "workspace", target: query, point: nil,
                       token: token, completion: completion)
    }

    // MARK: - Open

    private func handleOpen(_ req: RPCRequest, completion: @escaping (RPCResponse) -> Void) {
        let raw = req.urlOrApp ?? req.target
        guard let rawTarget = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTarget.isEmpty else {
            fail(req, action: "open", code: "missing_target",
                 message: "URL, path, or app is required", completion: completion)
            return
        }
        let label = shortText(rawTarget, max: 28)
        let pillText = "Opening \(label)"
        guard beginAction(req, action: "open", pillText: pillText,
                          target: rawTarget, point: nil, completion: completion) else { return }
        let token = startVisual(pillText: pillText)
        if let err = interruptionError() {
            completeInterrupted(req, action: "open", error: err,
                                target: rawTarget, point: nil, completion: completion)
            return
        }
        // For application targets, launch via openApplication and wait briefly
        // until the app actually activates so the next mark_see immediately
        // observes the opened app instead of racing against LaunchServices.
        if !rawTarget.contains("://"),
           !(rawTarget as NSString).expandingTildeInPath.hasPrefix("/"),
           let appURL = applicationURL(for: rawTarget) {
            let openConfig = NSWorkspace.OpenConfiguration()
            openConfig.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: openConfig) { [weak self] app, error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let err = self.interruptionError() {
                        self.completeInterrupted(req, action: "open", error: err,
                                                 target: rawTarget, point: nil,
                                                 completion: completion)
                        return
                    }
                    guard let app, error == nil else {
                        self.safetyGate.finishAction()
                        self.scheduleIdleCleanup(token: token)
                        let act = ActResult(ok: false, action: "open",
                                            summary: "Could not open \(label)", method: "workspace",
                                            target: rawTarget, point: nil, error: "open_failed",
                                            controlState: self.safetyGate.state)
                        completion(self.makeResponse(id: req.id, act: act, error: "open_failed"))
                        return
                    }
                    self.waitForAppActivation(app, deadline: Date().addingTimeInterval(1.6)) { [weak self] in
                        guard let self else { return }
                        if let err = self.interruptionError() {
                            self.completeInterrupted(req, action: "open", error: err,
                                                     target: rawTarget, point: nil,
                                                     completion: completion)
                            return
                        }
                        self.completeAction(req, action: "open", summary: "Opened \(label)",
                                            method: "workspace", target: rawTarget, point: nil,
                                            token: token, completion: completion)
                    }
                }
            }
            return
        }

        guard openTarget(rawTarget) else {
            safetyGate.finishAction()
            scheduleIdleCleanup(token: token)
            let act = ActResult(ok: false, action: "open",
                                summary: "Could not open \(label)", method: "workspace",
                                target: rawTarget, point: nil, error: "open_failed",
                                controlState: safetyGate.state)
            completion(makeResponse(id: req.id, act: act, error: "open_failed"))
            return
        }
        completeAction(req, action: "open", summary: "Opened \(label)",
                       method: "workspace", target: rawTarget, point: nil,
                       token: token, completion: completion)
    }

    private func waitForAppActivation(_ app: NSRunningApplication,
                                      deadline: Date,
                                      completion: @escaping () -> Void) {
        if interruptionError() != nil || app.isTerminated {
            completion()
            return
        }
        let pid = app.processIdentifier
        let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let hasWindow = AX.focusedOrMainWindow(of: AXUIElementCreateApplication(pid)) != nil
        if isFront && hasWindow {
            completion()
            return
        }
        if Date() >= deadline {
            if !isFront {
                _ = app.activate(options: [.activateAllWindows])
            }
            completion()
            return
        }
        if !isFront {
            _ = app.activate(options: [.activateAllWindows])
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.waitForAppActivation(app, deadline: deadline, completion: completion)
        }
    }

    private func openTarget(_ target: String) -> Bool {
        if target.contains("://"), let url = URL(string: target) {
            return NSWorkspace.shared.open(url)
        }
        let expanded = (target as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            let url = URL(fileURLWithPath: expanded)
            guard FileManager.default.fileExists(atPath: expanded) else { return false }
            return NSWorkspace.shared.open(url)
        }
        if let appURL = applicationURL(for: target) {
            return NSWorkspace.shared.open(appURL)
        }
        return false
    }

    private func applicationURL(for target: String) -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) {
            return url
        }
        if let running = AX.resolveTargetApp(named: target), let url = running.bundleURL {
            return url
        }
        let name = target.hasSuffix(".app") ? target : target + ".app"
        let roots = [
            "/Applications",
            "/Applications/Utilities",
            "/System/Applications",
            "/System/Applications/Utilities",
            "/System/Library/CoreServices",
            NSHomeDirectory() + "/Applications",
            NSHomeDirectory() + "/Applications/Utilities",
        ]
        for root in roots {
            let path = root + "/" + name
            if FileManager.default.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }
}
