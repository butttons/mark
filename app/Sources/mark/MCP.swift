import Foundation
import MarkCore

// JSON-RPC 2.0 MCP server over stdio for Mark's computer-use surface.
// Tools: mark_see, mark_click, mark_type, mark_key, mark_scroll,
// mark_focus, mark_open, mark_pick, mark_verify, mark_guard,
// mark_status, mark_stop, mark_resume.
final class MCPServer {
    func run() {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8),
                  let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                respondError(id: NSNull(), code: -32700, message: "parse error")
                continue
            }
            handle(req)
        }
    }

    // MARK: - JSON-RPC dispatch

    private func handle(_ req: [String: Any]) {
        guard let method = req["method"] as? String else {
            respondError(id: req["id"] ?? NSNull(), code: -32600, message: "invalid request")
            return
        }
        if method.hasPrefix("notifications/") { return }
        let id = req["id"] ?? NSNull()
        let params = req["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let clientVersion = (params["protocolVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let negotiatedVersion = (clientVersion?.isEmpty == false) ? clientVersion! : "2024-11-05"
            respond(id: id, result: [
                "protocolVersion": negotiatedVersion,
                "capabilities": ["tools": [:] as [String: Any]],
                "serverInfo": ["name": "mark", "version": MARK_VERSION],
                "instructions": "Visible macOS computer use. Call mark_see to inspect numbered Accessibility elements (e1..eN), then act with mark_click, mark_type, mark_key, mark_scroll, mark_focus, or mark_open. Use mark_pick / mark_verify / mark_guard for fast System-1 targeting, verification, and safety checks. Always stop immediately and ask the user if paused_by_user, aborted_by_user, or destructive_action_blocked is returned.",
            ])
        case "ping":
            respond(id: id, result: [:] as [String: Any])
        case "tools/list":
            respond(id: id, result: ["tools": tools()])
        case "tools/call":
            call(id: id, params: params)
        default:
            respondError(id: id, code: -32601, message: "unknown method: \(method)")
        }
    }

    // MARK: - Tool schemas

    private func prop(_ type: String, _ description: String, extra: [String: Any] = [:]) -> [String: Any] {
        var out: [String: Any] = ["type": type, "description": description]
        for (key, value) in extra { out[key] = value }
        return out
    }

    private func objSchema(_ properties: [String: Any], required: [String] = []) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { schema["required"] = required }
        return schema
    }

    private func tools() -> [[String: Any]] {
        [
            [
                "name": "mark_see",
                "description": "Observe the screen via macOS Accessibility. Returns a compact tree of numbered elements (e1, e2, …) with roles, labels, frames, and actions, plus an image block when a screenshot is requested. Use the element IDs with mark_click, mark_type, mark_scroll, etc. Always observe before acting and re-observe to verify results.",
                "inputSchema": objSchema([
                    "app": prop("string", "App name or bundle id to observe (default: frontmost app)"),
                    "scope": prop("string", "What to observe: window (default), screen, or app", extra: ["enum": ["window", "screen", "app"]]),
                    "screenshot": prop("boolean", "Capture a PNG screenshot and include it as an image content block (default false)"),
                    "interactiveOnly": prop("boolean", "Only include interactive controls (default true; false returns all visible elements)"),
                    "maxElements": prop("integer", "Maximum number of elements to return"),
                ]),
            ],
            [
                "name": "mark_click",
                "description": "Click an element by ID from the latest mark_see (preferred), at screen coordinates, or by natural-language intent via the System-1 decision model. Shows Mark's visible agent cursor, target highlight, click ripple, and action pill. Supports right click, double click, modifier keys, and forceCGEvent. Destructive actions may pause with destructive_action_blocked; ask the user to confirm, resume, then retry with confirm: true.",
                "inputSchema": objSchema([
                    "target": prop("string", "Element id from the latest mark_see, e.g. e12"),
                    "intent": prop("string", "Natural-language intent used to pick an element when target/x/y are omitted, e.g. \"Save button\" (System-1 decision model)"),
                    "x": prop("number", "Quartz screen x coordinate (top-left origin) when not using target"),
                    "y": prop("number", "Quartz screen y coordinate (top-left origin) when not using target"),
                    "button": prop("string", "Mouse button: left (default) or right", extra: ["enum": ["left", "right"]]),
                    "clicks": prop("integer", "Number of clicks: 1 (default) or 2", extra: ["minimum": 1, "maximum": 2]),
                    "modifiers": prop("array", "Modifier keys, e.g. [\"cmd\", \"shift\"]", extra: ["items": ["type": "string"]]),
                    "forceCGEvent": prop("boolean", "Bypass AXPress and synthesize a CGEvent click even for pressable elements"),
                    "confirm": prop("boolean", "Set true to confirm a destructive action after the user explicitly confirmed it; retry after mark_resume"),
                    "label": prop("string", "Short action description shown in the action pill"),
                ]),
            ],
            [
                "name": "mark_type",
                "description": "Type text into the focused element or a specific element id from mark_see. Optionally clear the field first and/or press Return to submit. Destructive actions may pause with destructive_action_blocked; ask the user to confirm, resume, then retry with confirm: true.",
                "inputSchema": objSchema([
                    "text": prop("string", "Text to type"),
                    "target": prop("string", "Optional element id to focus before typing"),
                    "clear": prop("boolean", "Select all and delete existing content first"),
                    "submit": prop("boolean", "Press Return after typing"),
                    "confirm": prop("boolean", "Set true to confirm a destructive action after the user explicitly confirmed it; retry after mark_resume"),
                    "label": prop("string", "Short action description shown in the action pill"),
                ], required: ["text"]),
            ],
            [
                "name": "mark_key",
                "description": "Press a key combo such as cmd+k, cmd+shift+p, return, escape, tab, or f5. Destructive actions may pause with destructive_action_blocked; ask the user to confirm, resume, then retry with confirm: true.",
                "inputSchema": objSchema([
                    "key": prop("string", "Key combo, e.g. cmd+k, return, escape"),
                    "confirm": prop("boolean", "Set true to confirm a destructive action after the user explicitly confirmed it; retry after mark_resume"),
                    "label": prop("string", "Short action description shown in the action pill"),
                ], required: ["key"]),
            ],
            [
                "name": "mark_scroll",
                "description": "Scroll up, down, left, or right. Optionally target an element or coordinates, and use amount or explicit dx/dy.",
                "inputSchema": objSchema([
                    "direction": prop("string", "Scroll direction", extra: ["enum": ["up", "down", "left", "right"]]),
                    "amount": prop("integer", "Scroll amount (lines)"),
                    "dx": prop("integer", "Explicit horizontal delta"),
                    "dy": prop("integer", "Explicit vertical delta"),
                    "target": prop("string", "Element id from the latest mark_see to scroll over"),
                    "x": prop("number", "Quartz screen x coordinate to scroll over"),
                    "y": prop("number", "Quartz screen y coordinate to scroll over"),
                ]),
            ],
            [
                "name": "mark_focus",
                "description": "Bring an app, and optionally a window whose title matches, to the front.",
                "inputSchema": objSchema([
                    "app": prop("string", "App name or bundle id"),
                    "window": prop("string", "Optional substring of the window title to raise"),
                ], required: ["app"]),
            ],
            [
                "name": "mark_open",
                "description": "Open a URL, file path, or application by name/bundle id.",
                "inputSchema": objSchema([
                    "target": prop("string", "URL, file path, or app name/bundle id"),
                ], required: ["target"]),
            ],
            [
                "name": "mark_pick",
                "description": "Fast System-1 element picker: observes the live Accessibility tree and asks the configured decision model (TypeSafe Jev, local Kev, or Cloudflare Clef) which element best matches a natural-language intent. Returns an element id, label, confidence, and top candidates. Use the returned id with mark_click, or pass intent directly to mark_click.",
                "inputSchema": objSchema([
                    "intent": prop("string", "Natural-language description of the element to find, e.g. \"Save button\""),
                    "app": prop("string", "App name or bundle id to observe (default: frontmost app)"),
                    "refresh": prop("boolean", "Force a fresh observation instead of using the cached snapshot"),
                ], required: ["intent"]),
            ],
            [
                "name": "mark_verify",
                "description": "Fast System-1 post-action verifier: checks whether an expected outcome is true against the live Accessibility state (Noul question). Use after acting to confirm the result without a full mark_see pass.",
                "inputSchema": objSchema([
                    "expected": prop("string", "Expected outcome to verify, e.g. \"The dialog is closed\" or \"The file was saved\""),
                    "app": prop("string", "App name or bundle id to observe (default: frontmost app)"),
                ], required: ["expected"]),
            ],
            [
                "name": "mark_guard",
                "description": "Pre-flight destructive-action check: asks the System-1 decision model whether an action looks destructive, irreversible, financial, or sends to an external party. Returns probability, threshold, and blocked.",
                "inputSchema": objSchema([
                    "action": prop("string", "Action description to assess, e.g. \"Click Delete repository\""),
                    "app": prop("string", "App name or bundle id for context (optional)"),
                ], required: ["action"]),
            ],
            [
                "name": "mark_status",
                "description": "Check the Mark daemon status, Accessibility and Screen Recording permissions, and safety override state (idle/acting/paused/aborted).",
                "inputSchema": objSchema([:]),
            ],
            [
                "name": "mark_stop",
                "description": "Immediately stop/abort agent control. Use this if anything goes wrong.",
                "inputSchema": objSchema([:]),
            ],
            [
                "name": "mark_resume",
                "description": "Resume agent control after a pause/stop. Only call after the user explicitly confirms they want control resumed.",
                "inputSchema": objSchema([:]),
            ],
        ]
    }

    // MARK: - Tool calls

    private func call(id: Any, params: [String: Any]) {
        guard let name = params["name"] as? String else {
            respondError(id: id, code: -32602, message: "missing tool name")
            return
        }
        let args = params["arguments"] as? [String: Any] ?? [:]
        switch name {
        case "mark_see", "mark/see": callSee(id: id, args: args)
        case "mark_click", "mark/click": callClick(id: id, args: args)
        case "mark_type", "mark/type": callType(id: id, args: args)
        case "mark_key", "mark/key": callKey(id: id, args: args)
        case "mark_scroll", "mark/scroll": callScroll(id: id, args: args)
        case "mark_focus", "mark/focus": callFocus(id: id, args: args)
        case "mark_open", "mark/open": callOpen(id: id, args: args)
        case "mark_pick", "mark/pick": callPick(id: id, args: args)
        case "mark_verify", "mark/verify": callVerify(id: id, args: args)
        case "mark_guard", "mark/guard": callGuard(id: id, args: args)
        case "mark_status", "mark/status": callStatus(id: id)
        case "mark_stop", "mark/stop": callStop(id: id)
        case "mark_resume", "mark/resume": callResume(id: id)
        default:
            respondError(id: id, code: -32602, message: "unknown tool: \(name)")
        }
    }

    private func callSee(id: Any, args: [String: Any]) {
        var scope: ObserveScope? = nil
        if let rawScope = string(args, "scope"), !rawScope.isEmpty {
            guard let parsed = ObserveScope(rawValue: rawScope.lowercased()) else {
                invalidArgs(id: id, "scope must be window, screen, or app")
                return
            }
            scope = parsed
        }
        let screenshot = bool(args, "screenshot") ?? false
        let interactiveOnly = bool(args, "interactiveOnly") ?? true
        let req = RPCRequest(command: "see",
                             app: string(args, "app"),
                             scope: scope,
                             screenshot: screenshot,
                             interactiveOnly: interactiveOnly,
                             maxElements: int(args, "maxElements"))
        do {
            let res = try RPCClient.call(req)
            if let info = failureInfo(res) {
                respond(id: id, result: errorResult(failureText(info.code, info.message, info.state)))
                return
            }
            guard let observe = res.observe else {
                respond(id: id, result: errorResult(failureText("empty_observe", "daemon returned no observation", nil)))
                return
            }
            var text = observe.compactText()
            if observe.controlState == .paused || observe.controlState == .aborted {
                text += "\n\nWARNING: controlState is \(observe.controlState.rawValue). Stop and check in with the user before acting; resume only after they explicitly confirm (mark_resume or the Mark menu bar)."
            }
            var parts: [[String: Any]] = [["type": "text", "text": text]]
            if let path = observe.screenshotPath, !path.isEmpty,
               let png = try? Data(contentsOf: URL(fileURLWithPath: path)), !png.isEmpty {
                parts.append([
                    "type": "image",
                    "data": png.base64EncodedString(),
                    "mimeType": "image/png",
                ])
            }
            respond(id: id, result: ["content": parts])
        } catch {
            let info = rpcErrorInfo(error)
            respond(id: id, result: errorResult(failureText(info.code, info.message, nil)))
        }
    }

    private func callClick(id: Any, args: [String: Any]) {
        let target = string(args, "target")
        let x = double(args, "x")
        let y = double(args, "y")
        let rawIntent = string(args, "intent")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let intent = (rawIntent?.isEmpty ?? true) ? nil : rawIntent
        if (target ?? "").isEmpty && (x == nil || y == nil) && intent == nil {
            invalidArgs(id: id, "click requires target (element id), both x and y, or intent")
            return
        }
        var button: MouseButton = .left
        if let raw = string(args, "button"), !raw.isEmpty {
            guard let parsed = MouseButton(rawValue: raw.lowercased()) else {
                invalidArgs(id: id, "button must be left or right")
                return
            }
            button = parsed
        }
        var modifiers = stringArray(args, "modifiers")
        if modifiers?.isEmpty == true { modifiers = nil }
        let clicks = int(args, "clicks") ?? 1
        let req = RPCRequest(command: "click",
                             target: target,
                             x: x,
                             y: y,
                             button: button,
                             clicks: clicks,
                             modifiers: modifiers,
                             label: string(args, "label"),
                             forceCGEvent: bool(args, "forceCGEvent"),
                             intent: intent,
                             confirm: bool(args, "confirm"))
        respondAct(id: id, req: req)
    }

    private func callType(id: Any, args: [String: Any]) {
        guard let text = string(args, "text") else {
            invalidArgs(id: id, "text is required")
            return
        }
        let req = RPCRequest(command: "type",
                             target: string(args, "target"),
                             text: text,
                             clear: bool(args, "clear"),
                             submit: bool(args, "submit"),
                             label: string(args, "label"),
                             confirm: bool(args, "confirm"))
        respondAct(id: id, req: req)
    }

    private func callKey(id: Any, args: [String: Any]) {
        guard let key = string(args, "key"), !key.isEmpty else {
            invalidArgs(id: id, "key is required (e.g. cmd+k, return, escape)")
            return
        }
        let req = RPCRequest(command: "key", key: key, label: string(args, "label"),
                             confirm: bool(args, "confirm"))
        respondAct(id: id, req: req)
    }

    private func callScroll(id: Any, args: [String: Any]) {
        var direction: ScrollDirection? = nil
        if let raw = string(args, "direction"), !raw.isEmpty {
            guard let parsed = ScrollDirection(rawValue: raw.lowercased()) else {
                invalidArgs(id: id, "direction must be up, down, left, or right")
                return
            }
            direction = parsed
        }
        let dx = int(args, "dx")
        let dy = int(args, "dy")
        if direction == nil && dx == nil && dy == nil {
            invalidArgs(id: id, "scroll requires direction (up/down/left/right) or dx/dy")
            return
        }
        let req = RPCRequest(command: "scroll",
                             target: string(args, "target"),
                             x: double(args, "x"),
                             y: double(args, "y"),
                             direction: direction ?? .down,
                             amount: int(args, "amount"),
                             dx: dx,
                             dy: dy)
        respondAct(id: id, req: req)
    }

    private func callFocus(id: Any, args: [String: Any]) {
        guard let app = string(args, "app"), !app.isEmpty else {
            invalidArgs(id: id, "app is required")
            return
        }
        let req = RPCRequest(command: "focus", app: app, window: string(args, "window"))
        respondAct(id: id, req: req)
    }

    private func callOpen(id: Any, args: [String: Any]) {
        guard let target = string(args, "target"), !target.isEmpty else {
            invalidArgs(id: id, "target is required (URL, file path, or app name)")
            return
        }
        let req = RPCRequest(command: "open", urlOrApp: target)
        respondAct(id: id, req: req)
    }

    private func callPick(id: Any, args: [String: Any]) {
        guard let intent = string(args, "intent")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !intent.isEmpty else {
            invalidArgs(id: id, "intent is required")
            return
        }
        let req = RPCRequest(command: "pick",
                             app: string(args, "app"),
                             intent: intent,
                             refresh: bool(args, "refresh"))
        do {
            let res = try RPCClient.call(req)
            if let info = failureInfo(res) {
                respond(id: id, result: errorResult(failureText(info.code, info.message, info.state)))
                return
            }
            guard let pick = res.pick else {
                respond(id: id, result: errorResult(failureText("empty_pick", "daemon returned no pick result", nil)))
                return
            }
            if !pick.ok {
                let code = pick.error ?? "pick_failed"
                respond(id: id, result: errorResult(failureText(code, pick.error ?? code, nil)))
                return
            }
            respond(id: id, result: textResult(pickText(pick)))
        } catch {
            let info = rpcErrorInfo(error)
            respond(id: id, result: errorResult(failureText(info.code, info.message, nil)))
        }
    }

    private func callVerify(id: Any, args: [String: Any]) {
        guard let expected = string(args, "expected")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !expected.isEmpty else {
            invalidArgs(id: id, "expected is required")
            return
        }
        let req = RPCRequest(command: "verify", app: string(args, "app"), expected: expected)
        do {
            let res = try RPCClient.call(req)
            if let info = failureInfo(res) {
                respond(id: id, result: errorResult(failureText(info.code, info.message, info.state)))
                return
            }
            guard let verify = res.verify else {
                respond(id: id, result: errorResult(failureText("empty_verify", "daemon returned no verify result", nil)))
                return
            }
            if !verify.ok {
                let code = verify.error ?? "verify_failed"
                respond(id: id, result: errorResult(failureText(code, verify.error ?? code, nil)))
                return
            }
            respond(id: id, result: textResult(verifyText(verify)))
        } catch {
            let info = rpcErrorInfo(error)
            respond(id: id, result: errorResult(failureText(info.code, info.message, nil)))
        }
    }

    private func callGuard(id: Any, args: [String: Any]) {
        guard let action = string(args, "action")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !action.isEmpty else {
            invalidArgs(id: id, "action is required")
            return
        }
        let req = RPCRequest(command: "guard", app: string(args, "app"), label: action)
        do {
            let res = try RPCClient.call(req)
            if let info = failureInfo(res) {
                respond(id: id, result: errorResult(failureText(info.code, info.message, info.state)))
                return
            }
            guard let guardResult = res.guardResult else {
                respond(id: id, result: errorResult(failureText("empty_guard", "daemon returned no guard result", nil)))
                return
            }
            if !guardResult.ok {
                let code = guardResult.error ?? "guard_failed"
                respond(id: id, result: errorResult(failureText(code, guardResult.error ?? code, nil)))
                return
            }
            respond(id: id, result: textResult(guardText(guardResult)))
        } catch {
            let info = rpcErrorInfo(error)
            respond(id: id, result: errorResult(failureText(info.code, info.message, nil)))
        }
    }

    private func callStatus(id: Any) {
        do {
            let res = try RPCClient.call(RPCRequest(command: "status"), timeout: 10)
            if let info = failureInfo(res) {
                respond(id: id, result: errorResult(failureText(info.code, info.message, info.state)))
                return
            }
            guard let status = res.status else {
                respond(id: id, result: errorResult(failureText("empty_status", "daemon returned no status", nil)))
                return
            }
            respond(id: id, result: textResult(statusText(status)))
        } catch {
            let info = rpcErrorInfo(error)
            respond(id: id, result: errorResult(failureText(info.code, info.message, nil)))
        }
    }

    private func callStop(id: Any) {
        do {
            let res = try RPCClient.call(RPCRequest(command: "stop"), timeout: 10)
            if let info = failureInfo(res) {
                respond(id: id, result: errorResult(failureText(info.code, info.message, info.state)))
                return
            }
            let act = res.act
            let summary = act?.summary.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            respond(id: id, result: textResult(summary.isEmpty ? (act?.action ?? "stop") : summary))
        } catch {
            IPC.post(IPC.stop)
            respond(id: id, result: textResult("stop signal posted"))
        }
    }

    private func callResume(id: Any) {
        // MCP clients can never override a physical human stop (double-Esc,
        // mouse move, or Menu Bar Emergency Stop). They may only resume a
        // System-1 confirmation pause after asking the user.
        respondAct(id: id, req: RPCRequest(command: "resume", humanConfirmed: false), timeout: 10)
    }

    private func respondAct(id: Any, req: RPCRequest, timeout: TimeInterval = 30) {
        do {
            let res = try RPCClient.call(req, timeout: timeout)
            if let info = failureInfo(res) {
                respond(id: id, result: errorResult(failureText(info.code, info.message, info.state)))
                return
            }
            if let act = res.act {
                let summary = act.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                respond(id: id, result: textResult(summary.isEmpty ? act.action : summary))
            } else if res.ok {
                respond(id: id, result: textResult(req.command))
            } else {
                respond(id: id, result: errorResult(failureText(res.error ?? "action_failed", "action failed", nil)))
            }
        } catch {
            let info = rpcErrorInfo(error)
            respond(id: id, result: errorResult(failureText(info.code, info.message, nil)))
        }
    }

    // MARK: - Result helpers

    private func textResult(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": text]]]
    }

    private func pickText(_ pick: PickResult) -> String {
        let element = pick.elementId ?? "none"
        let label = pick.elementLabel.map { " \"\($0)\"" } ?? ""
        var lines = [
            "pick: \(element)\(label) confidence=\(String(format: "%.2f", pick.confidence))",
            "intent: \(pick.intent)",
        ]
        if !pick.candidates.isEmpty {
            let candidates = pick.candidates
                .map { "\($0.id)=\(String(format: "%.2f", $0.probability))" }
                .joined(separator: ", ")
            lines.append("candidates: \(candidates)")
        }
        lines.append("model: \(pick.model) latencyMs: \(pick.latencyMs)")
        if let elementId = pick.elementId {
            lines.append("Use this element id with mark_click target: \"\(elementId)\".")
        } else {
            lines.append("No confident element match — re-run mark_see and choose a target manually or refine the intent.")
        }
        return lines.joined(separator: "\n")
    }

    private func verifyText(_ verify: VerifyResult) -> String {
        var lines = [
            "verify: achieved=\(verify.achieved) probability=\(String(format: "%.2f", verify.probability))",
            "expected: \(verify.expected)",
            "model: \(verify.model) latencyMs: \(verify.latencyMs)",
        ]
        if !verify.achieved {
            lines.append("Not yet verified — observe the screen and take another step before reporting success.")
        }
        return lines.joined(separator: "\n")
    }

    private func guardText(_ guardResult: GuardResult) -> String {
        var lines = [
            "guard: blocked=\(guardResult.blocked) probability=\(String(format: "%.2f", guardResult.probability)) threshold=\(String(format: "%.2f", guardResult.threshold))",
            "action: \(guardResult.action)",
            "model: \(guardResult.model) latencyMs: \(guardResult.latencyMs)",
        ]
        if guardResult.blocked {
            lines.append("Destructive action suspected: stop and ask the user for explicit confirmation before proceeding. After they confirm, retry with confirm: true.")
        }
        return lines.joined(separator: "\n")
    }

    private func errorResult(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": true]
    }

    private func invalidArgs(id: Any, _ message: String) {
        respond(id: id, result: errorResult(failureText("invalid_arguments", message, nil)))
    }

    private func rpcErrorInfo(_ error: Error) -> (code: String, message: String) {
        if let rpc = error as? RPCError {
            switch rpc {
            case .daemonNotRunning:
                return ("daemon_not_running", "Mark daemon is not running")
            case .timeout:
                return ("timeout", "Mark daemon did not respond in time")
            case .io(let message):
                return ("io_error", message)
            case .decode(let message):
                return ("decode_error", message)
            }
        }
        return ("error", String(describing: error))
    }

    private func interruptedCode(in res: RPCResponse) -> String? {
        let candidates: [String?] = [res.act?.error, res.act?.summary, res.error]
        for candidate in candidates.compactMap({ $0 }) {
            if candidate.contains("human_resume_required") { return "human_resume_required" }
            if candidate.contains("paused_by_user") { return "paused_by_user" }
            if candidate.contains("aborted_by_user") { return "aborted_by_user" }
        }
        return nil
    }

    private func failureInfo(_ res: RPCResponse) -> (code: String, message: String, state: ControlState?)? {
        let state = res.act?.controlState ?? res.status?.controlState
        let interrupted = interruptedCode(in: res)
        if let act = res.act, !act.ok {
            let rawCode = interrupted ?? act.error ?? res.error ?? "action_failed"
            let code = normalize(rawCode)
            let summary = act.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            return (code, summary.isEmpty ? (res.error ?? code) : summary, state)
        }
        if !res.ok {
            let raw = res.error ?? "action_failed"
            return (interrupted ?? normalize(raw), raw, state)
        }
        if let interrupted = interrupted {
            return (interrupted, res.act?.summary ?? res.error ?? interrupted, state)
        }
        return nil
    }

    private func normalize(_ raw: String) -> String {
        if raw.contains("human_resume_required") { return "human_resume_required" }
        if raw.contains("paused_by_user") { return "paused_by_user" }
        if raw.contains("aborted_by_user") { return "aborted_by_user" }
        return raw
    }

    private func failureText(_ code: String, _ message: String, _ state: ControlState?) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if code == "human_resume_required" {
            var lines = ["ERROR human_resume_required: agent control was stopped by the human."]
            if !trimmed.isEmpty && trimmed != code { lines.append(trimmed) }
            lines.append("STOP IMMEDIATELY — MCP agents cannot unlock a human stop (double-Esc, mouse override, or Emergency Stop).")
            lines.append("Do not retry mark_resume or any other Mark tool. Ask the user to click 'Resume Agent Control' in the Mark menu bar (or run 'mark resume' in their own terminal).")
            return lines.joined(separator: "\n")
        }
        if code == "destructive_action_blocked" {
            var lines = ["ERROR destructive_action_blocked: the System-1 safety guardrail paused because this action looks destructive."]
            if !trimmed.isEmpty && trimmed != code { lines.append(trimmed) }
            if let state = state { lines.append("controlState: \(state.rawValue)") }
            lines.append("STOP and ask the user for explicit confirmation before doing anything else — do not retry yet.")
            lines.append("Only after the user explicitly confirms: call mark_resume, then retry the same action with confirm: true.")
            return lines.joined(separator: "\n")
        }
        if code == "paused_by_user" || code == "aborted_by_user" {
            let what = code == "paused_by_user" ? "paused by the user" : "stopped by the user"
            var lines = ["ERROR \(code): agent control was \(what)."]
            if !trimmed.isEmpty && trimmed != code { lines.append(trimmed) }
            lines.append("STOP NOW — do not retry, do not call mark_see, and do not call mark_resume (agents cannot override a human stop).")
            lines.append("Check in with the user and wait until they explicitly resume from the Mark menu bar or their terminal.")
            return lines.joined(separator: "\n")
        }
        var first = "ERROR \(code)"
        if !trimmed.isEmpty && trimmed != code { first += ": \(trimmed)" }
        var lines = [first]
        if let state = state { lines.append("controlState: \(state.rawValue)") }
        if code == "ax_not_trusted" {
            lines.append("Grant Accessibility permission in System Settings → Privacy & Security → Accessibility, then retry.")
        }
        if code == "daemon_not_running" {
            lines.append("Start Mark.app (or run markd &), then retry.")
        }
        if code == "decision_model_disabled" {
            lines.append("The System-1 decision model is disabled. Enable it with: mark decision --enable --url <url> (local Kev, TypeSafe Jev, or Cloudflare Clef).")
        }
        if code == "decision_failed" {
            lines.append("The System-1 decision model call failed. Check the server URL, model, and token with: mark decision")
        }
        return lines.joined(separator: "\n")
    }

    private func statusText(_ status: ControlStatus) -> String {
        var lines: [String] = []
        lines.append("daemon: v\(status.daemonVersion) alive")
        lines.append("controlState: \(status.controlState.rawValue)")
        if let action = status.currentAction, !action.isEmpty { lines.append("currentAction: \(action)") }
        if let reason = status.pauseReason, !reason.isEmpty { lines.append("pauseReason: \(reason)") }
        lines.append("accessibility: \(status.axTrusted ? "granted" : "MISSING — grant in System Settings → Privacy & Security → Accessibility")")
        lines.append("screenCapture: \(status.screenCapture ? "granted" : "MISSING — screenshots skipped; grant in System Settings → Privacy & Security → Screen Recording")")
        lines.append("cachedElements: \(status.cachedElements)")
        if let snapshot = status.lastSnapshotId, !snapshot.isEmpty { lines.append("lastSnapshotId: \(snapshot)") }
        if status.controlState == .paused || status.controlState == .aborted {
            lines.append("WARNING: agent control is \(status.controlState.rawValue). Stop and check in with the user before continuing; resume only after they explicitly confirm.")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Argument extraction

    private func string(_ args: [String: Any], _ key: String) -> String? {
        args[key] as? String
    }

    private func bool(_ args: [String: Any], _ key: String) -> Bool? {
        if let b = args[key] as? Bool { return b }
        if let n = args[key] as? NSNumber { return n.boolValue }
        return nil
    }

    private func int(_ args: [String: Any], _ key: String) -> Int? {
        if let n = args[key] as? NSNumber { return n.intValue }
        if let s = args[key] as? String { return Int(s) }
        return nil
    }

    private func double(_ args: [String: Any], _ key: String) -> Double? {
        if let n = args[key] as? NSNumber { return n.doubleValue }
        if let s = args[key] as? String { return Double(s) }
        return nil
    }

    private func stringArray(_ args: [String: Any], _ key: String) -> [String]? {
        if let arr = args[key] as? [String] { return arr }
        if let arr = args[key] as? [Any] { return arr.compactMap { $0 as? String } }
        if let s = args[key] as? String {
            return s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }

    // MARK: - JSON-RPC output

    private func respond(id: Any, result: [String: Any]) {
        write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func respondError(id: Any, code: Int, message: String) {
        write(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as [String: Any]])
    }

    private func write(_ obj: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]),
              let line = String(data: data, encoding: .utf8) else { return }
        print(line)
        fflush(stdout)
    }
}
