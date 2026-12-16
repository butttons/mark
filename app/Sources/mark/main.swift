import Foundation
import MarkCore

// mark: thin CLI over the Mark daemon for visible macOS computer use.
// All actions go through markd's file-based RPC; state lives in ~/.mark.
let rawArguments = Array(CommandLine.arguments.dropFirst())

if rawArguments.contains("--version") || rawArguments.contains("-V") {
    print("mark \(MARK_VERSION)")
    exit(0)
}

let requestJSON = rawArguments.contains("--json")
var cliArgs = rawArguments.filter { $0 != "--json" }

func usage() {
    print("""
    mark — visible macOS computer use for agents

    Usage:
      mark see [--app <name>] [--scope window|screen|app] [--shot] [--all] [--max <N>] [--json]
      mark click [<id|x,y>] [--intent <text>] [--right] [--double] [--mods cmd,shift] [--cgevent] [--confirm] [--label <text>] [--json]
      mark type <text> [--target <id>] [--clear] [--submit] [--confirm] [--label <text>] [--json]
      mark key <combo> [--confirm] [--label <text>] [--json]
      mark scroll <up|down|left|right> [--amount <N>] [--target <id|x,y>] [--dx <N>] [--dy <N>] [--json]
      mark focus <app> [--window <title>] [--json]
      mark open <url-or-app> [--json]
      mark pick <intent> [--app <name>] [--refresh] [--json]
      mark verify <expected> [--app <name>] [--json]
      mark guard <action> [--app <name>] [--json]
      mark decision [--enable|--disable] [--url <url>] [--model <model>] [--auth-header <name>] [--token <token>|--clear-token] [--guard on|off] [--threshold <0..1>] [--json]
      mark stop [--json]
      mark resume [--json]
      mark status [--json]
      mark settings
      mark install
      mark mcp
      mark --version | -V

    Flags:
      --json    machine-readable output (accepted anywhere in args)

    Typical loop:
      mark see                      observe: numbered elements e1, e2, …
      mark click e12                act (prefer element IDs over coordinates)
      mark see                      verify the result

    System-1 decision layer:
      mark pick "Save button"       ask the decision model to choose an element id
      mark click --intent "Save button"   click straight from a natural-language intent
      mark verify "dialog closed"   check the outcome against live AX state
      mark guard "Delete repository"   pre-flight destructive-action check
      mark decision --enable --url http://localhost:8000   configure Jev/Kev/Clef

    Safety:
      Moving the physical mouse during an action pauses control (`paused_by_user`).
      Double-Esc hard-stops it (`aborted_by_user`). If that happens, stop and check
      in with the user before continuing; they can resume from the menu bar or
      `mark resume`.
      A destructive action can pause with `destructive_action_blocked`; ask the
      user for explicit confirmation, run `mark resume`, then retry with `--confirm`.
    """)
}

if rawArguments.contains("--help") || rawArguments.contains("-h") {
    usage()
    exit(0)
}

struct ParsedCLIArgs {
    var positionals: [String] = []
    var flags: Set<String> = []
    var values: [String: String] = [:]
}

struct ErrorPayload: Codable {
    let ok: Bool
    let action: String
    let error: String
    let summary: String
    let controlState: String?
}

struct SuccessPayload: Codable {
    let ok: Bool
    let action: String
    let summary: String
}

struct StatusDownPayload: Codable {
    let daemonRunning: Bool
    let error: String
    let hint: String
    let version: String?
}

func printJSON<T: Encodable>(_ value: T) {
    do {
        let data = try MarkJSON.compactEncoder.encode(value)
        if let text = String(data: data, encoding: .utf8) { print(text) }
    } catch {
        print("{\"ok\":false,\"error\":\"encode_error\"}")
        exit(1)
    }
}

func normalizeCode(_ raw: String) -> String {
    if raw.contains("human_resume_required") { return "human_resume_required" }
    if raw.contains("paused_by_user") { return "paused_by_user" }
    if raw.contains("aborted_by_user") { return "aborted_by_user" }
    return raw
}

func errorGuidance(for code: String) -> String? {
    switch code {
    case "human_resume_required":
        return "Agent control was stopped by the user. Automated tools cannot self-resume a human stop. Resume from the Mark menu bar or run 'mark resume' in an interactive terminal."
    case "paused_by_user":
        return "Agent control is paused by the user. Stop and check in with the user — they can resume from the Mark menu bar or an interactive terminal."
    case "aborted_by_user":
        return "Agent control was stopped by the user. Stop immediately and check in with the user — they can resume from the Mark menu bar or an interactive terminal."
    case "ax_not_trusted":
        return "Accessibility permission is missing. Grant it in System Settings → Privacy & Security → Accessibility for Mark and your terminal."
    case "daemon_not_running":
        return "Start the Mark daemon (open Mark.app or run: markd &), then try again."
    case "destructive_action_blocked":
        return "The System-1 safety guardrail paused because this action looks destructive. Stop and ask the user for explicit confirmation; after they confirm, run: mark resume — then retry the action with --confirm."
    case "decision_model_disabled":
        return "The System-1 decision model is disabled. Enable it with: mark decision --enable --url <url> (local Kev, TypeSafe Jev, or Cloudflare Clef)."
    case "decision_failed":
        return "The System-1 decision model call failed. Check the server URL, model, and token with: mark decision"
    default:
        return nil
    }
}

func exitFailure(action: String, code: String, message: String? = nil, state: ControlState? = nil) -> Never {
    let resolved = normalizeCode(code)
    let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let detail = trimmed.isEmpty ? resolved : trimmed
    if requestJSON {
        printJSON(ErrorPayload(ok: false, action: action, error: resolved, summary: detail, controlState: state?.rawValue))
    } else {
        let suffix = detail == resolved ? "" : ": \(detail)"
        print("ERROR \(resolved)\(suffix)")
        if let hint = errorGuidance(for: resolved) { print(hint) }
    }
    exit(1)
}

func emitSuccess(action: String, summary: String) -> Never {
    if requestJSON {
        printJSON(SuccessPayload(ok: true, action: action, summary: summary))
    } else {
        print(summary)
    }
    exit(0)
}

func describeRPCError(_ error: Error) -> (code: String, message: String) {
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

func sendRPC(_ req: RPCRequest, action: String, timeout: TimeInterval = 30) -> RPCResponse {
    do {
        return try RPCClient.call(req, timeout: timeout)
    } catch {
        let info = describeRPCError(error)
        exitFailure(action: action, code: info.code, message: info.message)
    }
}

func interruptedCode(in res: RPCResponse) -> String? {
    let candidates: [String?] = [res.act?.error, res.act?.summary, res.error]
    for candidate in candidates.compactMap({ $0 }) {
        if candidate.contains("human_resume_required") { return "human_resume_required" }
        if candidate.contains("paused_by_user") { return "paused_by_user" }
        if candidate.contains("aborted_by_user") { return "aborted_by_user" }
    }
    return nil
}

func failureInfo(_ res: RPCResponse) -> (code: String, message: String, state: ControlState?)? {
    let state = res.act?.controlState ?? res.status?.controlState
    let interrupted = interruptedCode(in: res)
    if let act = res.act, !act.ok {
        let code = interrupted ?? normalizeCode(act.error ?? res.error ?? "action_failed")
        let summary = act.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = summary.isEmpty ? (res.error ?? code) : summary
        return (code, message, state)
    }
    if !res.ok {
        let raw = res.error ?? "action_failed"
        return (interrupted ?? normalizeCode(raw), raw, state)
    }
    if let interrupted = interrupted {
        let message = res.act?.summary ?? res.error ?? interrupted
        return (interrupted, message, state)
    }
    return nil
}

func emitAct(_ res: RPCResponse, action: String) -> Never {
    if let info = failureInfo(res) {
        exitFailure(action: action, code: info.code, message: info.message, state: info.state)
    }
    if let act = res.act {
        if requestJSON {
            printJSON(act)
        } else {
            let summary = act.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            print(summary.isEmpty ? act.action : summary)
        }
        exit(0)
    }
    emitSuccess(action: action, summary: "\(action) ok")
}

func parseCLIArgs(_ input: [String], action: String, valueOptions: Set<String> = [], flagOptions: Set<String> = []) -> ParsedCLIArgs {
    var out = ParsedCLIArgs()
    var index = 0
    var optionsEnded = false
    while index < input.count {
        let arg = input[index]
        if !optionsEnded {
            if arg == "--" {
                optionsEnded = true
                index += 1
                continue
            }
            if arg.hasPrefix("--") {
                if let eq = arg.firstIndex(of: "=") {
                    let key = String(arg[arg.index(arg.startIndex, offsetBy: 2)..<eq])
                    let value = String(arg[arg.index(after: eq)...])
                    if valueOptions.contains(key) {
                        out.values[key] = value
                        index += 1
                        continue
                    }
                }
                let name = String(arg.dropFirst(2))
                if flagOptions.contains(name) {
                    out.flags.insert(name)
                    index += 1
                    continue
                }
                if valueOptions.contains(name) {
                    guard index + 1 < input.count else {
                        exitFailure(action: action, code: "invalid_arguments", message: "missing value for --\(name)")
                    }
                    out.values[name] = input[index + 1]
                    index += 2
                    continue
                }
                exitFailure(action: action, code: "invalid_arguments", message: "unknown option --\(name)")
            }
        }
        out.positionals.append(arg)
        index += 1
    }
    return out
}

func parseOptionalInt(_ raw: String?, option: String, action: String) -> Int? {
    guard let raw = raw else { return nil }
    guard let value = Int(raw) else {
        exitFailure(action: action, code: "invalid_arguments", message: "\(option) must be an integer")
    }
    return value
}

func parseCoordinatePair(_ raw: String, action: String) -> (Double, Double) {
    let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
    guard parts.count == 2,
          let x = Double(parts[0].trimmingCharacters(in: .whitespaces)),
          let y = Double(parts[1].trimmingCharacters(in: .whitespaces)) else {
        exitFailure(action: action, code: "invalid_arguments", message: "invalid coordinates \"\(raw)\" (expected x,y)")
    }
    return (x, y)
}

func parseTargetPositionals(_ positionals: [String], action: String) -> (target: String?, x: Double?, y: Double?) {
    if positionals.isEmpty {
        exitFailure(action: action, code: "invalid_arguments", message: "\(action) needs an element id (e.g. e12) or coordinates (x,y)")
    }
    if positionals.count == 2, let x = Double(positionals[0]), let y = Double(positionals[1]) {
        return (nil, x, y)
    }
    if positionals.count == 1 {
        let arg = positionals[0]
        if arg.contains(",") {
            let (x, y) = parseCoordinatePair(arg, action: action)
            return (nil, x, y)
        }
        if Double(arg) != nil {
            exitFailure(action: action, code: "invalid_arguments", message: "coordinates need both x and y (e.g. 420,180 or 420 180)")
        }
        return (arg, nil, nil)
    }
    exitFailure(action: action, code: "invalid_arguments", message: "unexpected extra arguments")
}

func parseModifiers(_ raw: String) -> [String] {
    raw.split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        .filter { !$0.isEmpty }
}

func printControlStatus(_ status: ControlStatus) {
    print("daemon: v\(status.daemonVersion) alive")
    print("control: \(status.controlState.rawValue)")
    if let action = status.currentAction, !action.isEmpty { print("action: \(action)") }
    if let reason = status.pauseReason, !reason.isEmpty { print("pause reason: \(reason)") }
    print("accessibility: \(status.axTrusted ? "granted" : "MISSING — System Settings → Privacy & Security → Accessibility")")
    print("screen capture: \(status.screenCapture ? "granted" : "MISSING — screenshots skipped; System Settings → Privacy & Security → Screen Recording")")
    print("cached elements: \(status.cachedElements)")
    if let snapshot = status.lastSnapshotId, !snapshot.isEmpty { print("last snapshot: \(snapshot)") }
    if status.controlState == .paused || status.controlState == .aborted {
        print("safety: agent control is \(status.controlState.rawValue) — stop and check in with the user; resume with: mark resume")
    }
}

struct DecisionConfigPayload: Codable {
    let enabled: Bool
    let baseURL: String
    let model: String
    let authHeader: String
    let token: String
    let guardDestructive: Bool
    let destructiveThreshold: Double
    let timeoutSeconds: Double
}

func decisionTokenState(_ decision: DecisionConfig) -> String {
    if let apiKey = decision.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
        return "set (config)"
    }
    if decision.resolvedToken(env: ProcessInfo.processInfo.environment) != nil {
        return "set (env)"
    }
    return "none"
}

func printDecisionConfig(_ decision: DecisionConfig) {
    if requestJSON {
        printJSON(DecisionConfigPayload(enabled: decision.enabled,
                                        baseURL: decision.baseURL,
                                        model: decision.model,
                                        authHeader: decision.authHeader,
                                        token: decisionTokenState(decision),
                                        guardDestructive: decision.guardDestructive,
                                        destructiveThreshold: decision.destructiveThreshold,
                                        timeoutSeconds: decision.timeoutSeconds))
        return
    }
    print("enabled: \(decision.enabled ? "yes" : "no")")
    print("base url: \(decision.baseURL)")
    print("model: \(decision.model)")
    print("auth header: \(decision.authHeader)")
    print("token: \(decisionTokenState(decision))")
    print("guard destructive: \(decision.guardDestructive ? "on" : "off") (threshold \(decision.destructiveThreshold))")
    print("timeout: \(decision.timeoutSeconds)s")
}

func printPickResult(_ pick: PickResult) {
    if requestJSON {
        printJSON(pick)
        return
    }
    let element = pick.elementId ?? "none"
    let label = pick.elementLabel.map { " \"\($0)\"" } ?? ""
    print("pick: \(element)\(label) confidence=\(String(format: "%.2f", pick.confidence))")
    print("intent: \(pick.intent)")
    if !pick.candidates.isEmpty {
        let list = pick.candidates
            .map { "\($0.id)=\(String(format: "%.2f", $0.probability))" }
            .joined(separator: ", ")
        print("candidates: \(list)")
    }
    print("model: \(pick.model) latency: \(pick.latencyMs)ms")
}

func printVerifyResult(_ verify: VerifyResult) {
    if requestJSON {
        printJSON(verify)
        return
    }
    print("verify: achieved=\(verify.achieved) probability=\(String(format: "%.2f", verify.probability))")
    print("expected: \(verify.expected)")
    print("model: \(verify.model) latency: \(verify.latencyMs)ms")
}

func printGuardResult(_ guardResult: GuardResult) {
    if requestJSON {
        printJSON(guardResult)
        return
    }
    print("guard: blocked=\(guardResult.blocked) probability=\(String(format: "%.2f", guardResult.probability)) threshold=\(String(format: "%.2f", guardResult.threshold))")
    print("action: \(guardResult.action)")
    print("model: \(guardResult.model) latency: \(guardResult.latencyMs)ms")
    if guardResult.blocked {
        print("safety: action looks destructive — ask the user for explicit confirmation before resuming and retrying with --confirm")
    }
}

func emitPickResult(_ res: RPCResponse) -> Never {
    if let info = failureInfo(res) {
        exitFailure(action: "pick", code: info.code, message: info.message, state: info.state)
    }
    guard let pick = res.pick else {
        exitFailure(action: "pick", code: "empty_pick", message: "daemon returned no pick result")
    }
    if !pick.ok {
        exitFailure(action: "pick", code: pick.error ?? "pick_failed", message: pick.error)
    }
    printPickResult(pick)
    exit(0)
}

func emitVerifyResult(_ res: RPCResponse) -> Never {
    if let info = failureInfo(res) {
        exitFailure(action: "verify", code: info.code, message: info.message, state: info.state)
    }
    guard let verify = res.verify else {
        exitFailure(action: "verify", code: "empty_verify", message: "daemon returned no verify result")
    }
    if !verify.ok {
        exitFailure(action: "verify", code: verify.error ?? "verify_failed", message: verify.error)
    }
    printVerifyResult(verify)
    exit(0)
}

func emitGuardResult(_ res: RPCResponse) -> Never {
    if let info = failureInfo(res) {
        exitFailure(action: "guard", code: info.code, message: info.message, state: info.state)
    }
    guard let guardResult = res.guardResult else {
        exitFailure(action: "guard", code: "empty_guard", message: "daemon returned no guard result")
    }
    if !guardResult.ok {
        exitFailure(action: "guard", code: guardResult.error ?? "guard_failed", message: guardResult.error)
    }
    printGuardResult(guardResult)
    exit(0)
}

guard let first = cliArgs.first else { usage(); exit(0) }
let command = first
cliArgs.removeFirst()

if command == "help" {
    usage()
    exit(0)
}

switch command {
case "see":
    let parsed = parseCLIArgs(cliArgs, action: "see", valueOptions: ["app", "scope", "max"], flagOptions: ["shot", "all"])
    if !parsed.positionals.isEmpty {
        exitFailure(action: "see", code: "invalid_arguments", message: "unexpected argument: \(parsed.positionals[0])")
    }
    var scope: ObserveScope? = nil
    if let rawScope = parsed.values["scope"] {
        guard let value = ObserveScope(rawValue: rawScope.lowercased()) else {
            exitFailure(action: "see", code: "invalid_arguments", message: "--scope must be window, screen, or app")
        }
        scope = value
    }
    var maxElements: Int? = nil
    if let rawMax = parsed.values["max"] {
        guard let value = Int(rawMax), value > 0 else {
            exitFailure(action: "see", code: "invalid_arguments", message: "--max must be a positive integer")
        }
        maxElements = value
    }
    let req = RPCRequest(command: "see",
                         app: parsed.values["app"],
                         scope: scope,
                         screenshot: parsed.flags.contains("shot"),
                         interactiveOnly: !parsed.flags.contains("all"),
                         maxElements: maxElements)
    let res = sendRPC(req, action: "see")
    if let info = failureInfo(res) {
        exitFailure(action: "see", code: info.code, message: info.message, state: info.state)
    }
    guard let observe = res.observe else {
        exitFailure(action: "see", code: "empty_observe", message: "daemon returned no observation")
    }
    if requestJSON {
        printJSON(observe)
    } else {
        print(observe.compactText())
        if let path = observe.screenshotPath, !path.isEmpty {
            print("SCREENSHOT: \(path)")
        }
    }

case "click":
    let parsed = parseCLIArgs(cliArgs, action: "click",
                              valueOptions: ["mods", "label", "intent"],
                              flagOptions: ["right", "double", "cgevent", "confirm"])
    let rawIntent = parsed.values["intent"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    let intent = (rawIntent?.isEmpty ?? true) ? nil : rawIntent
    var target: (target: String?, x: Double?, y: Double?) = (nil, nil, nil)
    if !parsed.positionals.isEmpty {
        target = parseTargetPositionals(parsed.positionals, action: "click")
    } else if intent == nil {
        exitFailure(action: "click", code: "invalid_arguments",
                    message: "click needs an element id (e.g. e12), coordinates (x,y), or --intent <text>")
    }
    let modifiers = parsed.values["mods"].map(parseModifiers) ?? []
    let req = RPCRequest(command: "click",
                         target: target.target,
                         x: target.x,
                         y: target.y,
                         button: parsed.flags.contains("right") ? .right : .left,
                         clicks: parsed.flags.contains("double") ? 2 : 1,
                         modifiers: modifiers.isEmpty ? nil : modifiers,
                         label: parsed.values["label"],
                         forceCGEvent: parsed.flags.contains("cgevent") ? true : nil,
                         intent: intent,
                         confirm: parsed.flags.contains("confirm") ? true : nil)
    let res = sendRPC(req, action: "click")
    emitAct(res, action: "click")

case "type":
    let parsed = parseCLIArgs(cliArgs, action: "type", valueOptions: ["target", "label"], flagOptions: ["clear", "submit", "confirm"])
    let text = parsed.positionals.joined(separator: " ")
    if text.isEmpty {
        exitFailure(action: "type", code: "invalid_arguments", message: "type needs text to type")
    }
    let req = RPCRequest(command: "type",
                         target: parsed.values["target"],
                         text: text,
                         clear: parsed.flags.contains("clear") ? true : nil,
                         submit: parsed.flags.contains("submit") ? true : nil,
                         label: parsed.values["label"],
                         confirm: parsed.flags.contains("confirm") ? true : nil)
    let res = sendRPC(req, action: "type")
    emitAct(res, action: "type")

case "key":
    let parsed = parseCLIArgs(cliArgs, action: "key", valueOptions: ["label"], flagOptions: ["confirm"])
    guard let combo = parsed.positionals.first, !combo.isEmpty else {
        exitFailure(action: "key", code: "invalid_arguments", message: "key needs a combo (e.g. cmd+k, return, escape)")
    }
    if parsed.positionals.count > 1 {
        exitFailure(action: "key", code: "invalid_arguments", message: "key takes a single combo (e.g. cmd+k)")
    }
    let req = RPCRequest(command: "key", key: combo, label: parsed.values["label"],
                         confirm: parsed.flags.contains("confirm") ? true : nil)
    let res = sendRPC(req, action: "key")
    emitAct(res, action: "key")

case "scroll":
    let parsed = parseCLIArgs(cliArgs, action: "scroll", valueOptions: ["amount", "target", "dx", "dy", "label"])
    guard let rawDirection = parsed.positionals.first,
          let direction = ScrollDirection(rawValue: rawDirection.lowercased()) else {
        exitFailure(action: "scroll", code: "invalid_arguments", message: "scroll needs a direction: up, down, left, or right")
    }
    if parsed.positionals.count > 1 {
        exitFailure(action: "scroll", code: "invalid_arguments", message: "unexpected argument: \(parsed.positionals[1])")
    }
    let amount = parseOptionalInt(parsed.values["amount"], option: "--amount", action: "scroll")
    let dx = parseOptionalInt(parsed.values["dx"], option: "--dx", action: "scroll")
    let dy = parseOptionalInt(parsed.values["dy"], option: "--dy", action: "scroll")
    var target: String? = nil
    var x: Double? = nil
    var y: Double? = nil
    if let rawTarget = parsed.values["target"] {
        if rawTarget.contains(",") {
            let pair = parseCoordinatePair(rawTarget, action: "scroll")
            x = pair.0
            y = pair.1
        } else {
            target = rawTarget
        }
    }
    let req = RPCRequest(command: "scroll",
                         target: target,
                         x: x,
                         y: y,
                         direction: direction,
                         amount: amount,
                         dx: dx,
                         dy: dy,
                         label: parsed.values["label"])
    let res = sendRPC(req, action: "scroll")
    emitAct(res, action: "scroll")

case "focus":
    let parsed = parseCLIArgs(cliArgs, action: "focus", valueOptions: ["window"])
    let app = parsed.positionals.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    if app.isEmpty {
        exitFailure(action: "focus", code: "invalid_arguments", message: "focus needs an app name")
    }
    let req = RPCRequest(command: "focus", app: app, window: parsed.values["window"])
    let res = sendRPC(req, action: "focus")
    emitAct(res, action: "focus")

case "open":
    let parsed = parseCLIArgs(cliArgs, action: "open")
    let target = parsed.positionals.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    if target.isEmpty {
        exitFailure(action: "open", code: "invalid_arguments", message: "open needs a URL, file path, or app name")
    }
    let req = RPCRequest(command: "open", urlOrApp: target)
    let res = sendRPC(req, action: "open")
    emitAct(res, action: "open")

case "pick":
    let parsed = parseCLIArgs(cliArgs, action: "pick", valueOptions: ["app"], flagOptions: ["refresh"])
    let intent = parsed.positionals.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    if intent.isEmpty {
        exitFailure(action: "pick", code: "invalid_arguments", message: "pick needs an intent (e.g. mark pick \"Save button\")")
    }
    let req = RPCRequest(command: "pick",
                         app: parsed.values["app"],
                         intent: intent,
                         refresh: parsed.flags.contains("refresh") ? true : nil)
    let res = sendRPC(req, action: "pick")
    emitPickResult(res)

case "verify":
    let parsed = parseCLIArgs(cliArgs, action: "verify", valueOptions: ["app"])
    let expected = parsed.positionals.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    if expected.isEmpty {
        exitFailure(action: "verify", code: "invalid_arguments", message: "verify needs an expected outcome (e.g. mark verify \"dialog closed\")")
    }
    let req = RPCRequest(command: "verify", app: parsed.values["app"], expected: expected)
    let res = sendRPC(req, action: "verify")
    emitVerifyResult(res)

case "guard":
    let parsed = parseCLIArgs(cliArgs, action: "guard", valueOptions: ["app"])
    let actionText = parsed.positionals.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    if actionText.isEmpty {
        exitFailure(action: "guard", code: "invalid_arguments", message: "guard needs an action description (e.g. mark guard \"Delete repository\")")
    }
    let req = RPCRequest(command: "guard", app: parsed.values["app"], label: actionText)
    let res = sendRPC(req, action: "guard")
    emitGuardResult(res)

case "decision":
    let parsed = parseCLIArgs(cliArgs, action: "decision",
                              valueOptions: ["url", "model", "auth-header", "token", "guard", "threshold"],
                              flagOptions: ["enable", "disable", "clear-token"])
    if !parsed.positionals.isEmpty {
        exitFailure(action: "decision", code: "invalid_arguments", message: "unexpected argument: \(parsed.positionals[0])")
    }
    if parsed.flags.contains("enable") && parsed.flags.contains("disable") {
        exitFailure(action: "decision", code: "invalid_arguments", message: "use either --enable or --disable")
    }
    if parsed.values["token"] != nil && parsed.flags.contains("clear-token") {
        exitFailure(action: "decision", code: "invalid_arguments", message: "use either --token or --clear-token")
    }
    var config = ConfigStore.load()
    var changed = false
    if parsed.flags.contains("enable") {
        config.decision.enabled = true
        changed = true
    }
    if parsed.flags.contains("disable") {
        config.decision.enabled = false
        changed = true
    }
    if let raw = parsed.values["url"] {
        let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if url.isEmpty {
            exitFailure(action: "decision", code: "invalid_arguments", message: "--url must not be empty")
        }
        config.decision.baseURL = url
        changed = true
    }
    if let raw = parsed.values["model"] {
        let model = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isEmpty {
            exitFailure(action: "decision", code: "invalid_arguments", message: "--model must not be empty")
        }
        config.decision.model = model
        changed = true
    }
    if let raw = parsed.values["auth-header"] {
        let header = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if header.isEmpty {
            exitFailure(action: "decision", code: "invalid_arguments", message: "--auth-header must not be empty")
        }
        config.decision.authHeader = header
        changed = true
    }
    if let raw = parsed.values["token"] {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            exitFailure(action: "decision", code: "invalid_arguments", message: "--token must not be empty (use --clear-token to unset)")
        }
        config.decision.apiKey = token
        changed = true
    }
    if parsed.flags.contains("clear-token") {
        config.decision.apiKey = nil
        changed = true
    }
    if let raw = parsed.values["guard"] {
        switch raw.lowercased() {
        case "on", "true", "1":
            config.decision.guardDestructive = true
            changed = true
        case "off", "false", "0":
            config.decision.guardDestructive = false
            changed = true
        default:
            exitFailure(action: "decision", code: "invalid_arguments", message: "--guard must be on or off")
        }
    }
    if let raw = parsed.values["threshold"] {
        guard let value = Double(raw), value >= 0, value <= 1 else {
            exitFailure(action: "decision", code: "invalid_arguments", message: "--threshold must be a number between 0 and 1")
        }
        config.decision.destructiveThreshold = value
        changed = true
    }
    if changed { ConfigStore.save(config) }
    printDecisionConfig(config.decision)
    exit(0)

case "stop":
    _ = parseCLIArgs(cliArgs, action: "stop")
    if DaemonState.read()?.isFresh == true {
        do {
            let res = try RPCClient.call(RPCRequest(command: "stop"), timeout: 10)
            emitAct(res, action: "stop")
        } catch {
            IPC.post(IPC.stop)
            emitSuccess(action: "stop", summary: "stop signal posted")
        }
    } else {
        IPC.post(IPC.stop)
        emitSuccess(action: "stop", summary: "stop signal posted (daemon not running)")
    }

case "resume":
    _ = parseCLIArgs(cliArgs, action: "resume")
    let humanTTY = isatty(STDIN_FILENO) != 0
    let res = sendRPC(RPCRequest(command: "resume", humanConfirmed: humanTTY),
                      action: "resume", timeout: 10)
    emitAct(res, action: "resume")

case "status":
    _ = parseCLIArgs(cliArgs, action: "status")
    if DaemonState.read()?.isFresh == true {
        let res = sendRPC(RPCRequest(command: "status"), action: "status", timeout: 10)
        if let info = failureInfo(res) {
            exitFailure(action: "status", code: info.code, message: info.message, state: info.state)
        }
        guard let status = res.status else {
            exitFailure(action: "status", code: "empty_status", message: "daemon returned no status")
        }
        if requestJSON {
            printJSON(status)
        } else {
            printControlStatus(status)
        }
    } else {
        let stale = DaemonState.read()
        let hint = "Start Mark.app from Applications, or run: markd &"
        if requestJSON {
            printJSON(StatusDownPayload(daemonRunning: false, error: "daemon_not_running", hint: hint, version: stale?.version))
        } else {
            print("daemon: not running (missing or stale ~/.mark/state.json)")
            if let stale = stale { print("last version: v\(stale.version)") }
            print("start it: open Mark.app   (or run: markd &)")
        }
    }

case "settings":
    _ = parseCLIArgs(cliArgs, action: "settings")
    IPC.post(IPC.openSettings)
    if requestJSON {
        emitSuccess(action: "settings", summary: "opening settings…")
    } else {
        print("opening settings…")
    }

case "install":
    _ = parseCLIArgs(cliArgs, action: "install")
    installCLI()

case "mcp":
    MCPServer().run()

default:
    exitFailure(action: command, code: "unknown_command", message: "unknown command: \(command)")
}
