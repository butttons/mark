import Foundation

// TypeSafe/Jev "SystemOne" decision-model client.
// Endpoint: POST <baseURL>/v1/systemone
//
// Request:
//   { "model": "jev-latest", "state": "...", "questions": { ... } }
// Response:
//   { "model": "jev-1.14.0", "answers": { ... }, "usage": { ... } }

public struct SystemOneQuestion: Encodable, Equatable, Sendable {
    public var type: String
    public var instructions: String
    /// Choice criteria (id -> description). A `nil` value encodes as explicit JSON null.
    public var criteria: [String: String?]?
    /// Score criteria for `type == "score"` (encoded as a JSON array under `criteria`).
    public var scoreCriteria: [String]?

    public init(type: String, instructions: String,
                criteria: [String: String?]? = nil,
                scoreCriteria: [String]? = nil) {
        self.type = type
        self.instructions = instructions
        self.criteria = criteria
        self.scoreCriteria = scoreCriteria
    }

    public static func noul(_ instructions: String,
                            trueCriteria: String? = nil,
                            falseCriteria: String? = nil) -> SystemOneQuestion {
        var criteria: [String: String?]? = nil
        if trueCriteria != nil || falseCriteria != nil {
            criteria = ["true": trueCriteria, "false": falseCriteria]
        }
        return SystemOneQuestion(type: "noul", instructions: instructions,
                                 criteria: criteria, scoreCriteria: nil)
    }

    public static func choice(_ instructions: String,
                              criteria: [String: String?]) -> SystemOneQuestion {
        SystemOneQuestion(type: "choice", instructions: instructions,
                          criteria: criteria, scoreCriteria: nil)
    }

    public static func score(_ instructions: String,
                             criteria: [String]) -> SystemOneQuestion {
        SystemOneQuestion(type: "score", instructions: instructions,
                          criteria: nil, scoreCriteria: criteria)
    }

    private enum CodingKeys: String, CodingKey {
        case type, instructions, criteria
    }

    private struct DynamicCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int?

        init?(stringValue: String) {
            self.stringValue = stringValue
            self.intValue = nil
        }

        init?(intValue: Int) {
            self.stringValue = "\(intValue)"
            self.intValue = intValue
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encode(instructions, forKey: .instructions)

        if let criteria {
            var nested = c.nestedContainer(keyedBy: DynamicCodingKey.self, forKey: .criteria)
            for key in criteria.keys.sorted() {
                guard let codingKey = DynamicCodingKey(stringValue: key) else { continue }
                if let value = criteria[key] ?? nil {
                    try nested.encode(value, forKey: codingKey)
                } else {
                    try nested.encodeNil(forKey: codingKey)
                }
            }
        } else if let scoreCriteria {
            try c.encode(scoreCriteria, forKey: .criteria)
        }
    }
}

public struct SystemOneRequest: Encodable, Equatable, Sendable {
    public var model: String
    public var state: String
    public var questions: [String: SystemOneQuestion]

    public init(model: String, state: String, questions: [String: SystemOneQuestion]) {
        self.model = model
        self.state = state
        self.questions = questions
    }
}

public struct SystemOneAnswer: Decodable, Equatable, Sendable {
    public var type: String
    public var noul: Double?
    public var choice: String?
    public var score: Double?
    public var confidence: Double?
    public var probabilities: [String: Double]?

    public init(type: String, noul: Double? = nil, choice: String? = nil,
                score: Double? = nil, confidence: Double? = nil,
                probabilities: [String: Double]? = nil) {
        self.type = type
        self.noul = noul
        self.choice = choice
        self.score = score
        self.confidence = confidence
        self.probabilities = probabilities
    }
}

public struct SystemOneUsage: Decodable, Equatable, Sendable {
    public var input_tokens: Int?
    public var output_tokens: Int?

    public init(input_tokens: Int? = nil, output_tokens: Int? = nil) {
        self.input_tokens = input_tokens
        self.output_tokens = output_tokens
    }
}

public struct SystemOneResponse: Decodable, Equatable, Sendable {
    public var model: String
    public var answers: [String: SystemOneAnswer]
    public var usage: SystemOneUsage?

    public init(model: String, answers: [String: SystemOneAnswer],
                usage: SystemOneUsage? = nil) {
        self.model = model
        self.answers = answers
        self.usage = usage
    }
}

public enum DecisionError: Error, CustomStringConvertible, Equatable {
    case disabled
    case invalidURL(String)
    case httpStatus(Int, String)
    case network(String)
    case decode(String)
    case missingAnswer(String)

    public var description: String {
        switch self {
        case .disabled:
            return "Decision model is disabled"
        case .invalidURL(let raw):
            return "Invalid decision model URL: \(raw)"
        case .httpStatus(let code, let body):
            if body.isEmpty { return "Decision model HTTP \(code)" }
            return "Decision model HTTP \(code): \(body.prefix(500))"
        case .network(let message):
            return "Decision model network error: \(message)"
        case .decode(let message):
            return "Decision model decode error: \(message)"
        case .missingAnswer(let key):
            return "Decision model response missing answer '\(key)'"
        }
    }
}

public struct DecisionClient: Sendable {
    public let config: DecisionConfig

    public init(config: DecisionConfig) {
        self.config = config
    }

    public func evaluateSync(state: String,
                             questions: [String: SystemOneQuestion]) throws -> SystemOneResponse {
        guard config.enabled else { throw DecisionError.disabled }

        let trimmedBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty else { throw DecisionError.invalidURL(config.baseURL) }
        var base = trimmedBase
        while base.hasSuffix("/") { base.removeLast() }
        let endpoint = base.hasSuffix("/v1/systemone") ? base : base + "/v1/systemone"
        guard let url = URL(string: endpoint), url.scheme != nil, url.host != nil else {
            throw DecisionError.invalidURL(config.baseURL)
        }

        let payload = SystemOneRequest(model: config.model, state: state, questions: questions)
        let body: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            body = try encoder.encode(payload)
        } catch {
            throw DecisionError.decode("failed to encode request: \(error)")
        }

        let timeout = config.timeoutSeconds > 0 ? config.timeoutSeconds : 5.0
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        if let token = config.resolvedToken() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: config.authHeader)
        }

        let box = ResponseBox()
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            box.store(data: data, response: response, error: error)
            semaphore.signal()
        }
        task.resume()

        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            task.cancel()
            throw DecisionError.network("timed out after \(timeout)s")
        }

        let (data, response, error) = box.snapshot()
        if let error {
            throw DecisionError.network(error.localizedDescription)
        }
        let status: Int
        if let http = response as? HTTPURLResponse {
            status = http.statusCode
        } else {
            throw DecisionError.network("non-HTTP response")
        }
        let rawBody = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        guard (200..<300).contains(status) else {
            throw DecisionError.httpStatus(status, rawBody)
        }
        do {
            return try JSONDecoder().decode(SystemOneResponse.self, from: data ?? Data())
        } catch {
            throw DecisionError.decode(String(describing: error))
        }
    }

    /// Maps each element to a concise choice description, plus a `"none"` option.
    public static func buildPickCriteria(from elements: [UIElementItem],
                                         maxChoices: Int = 250) -> [String: String?] {
        var criteria: [String: String?] = [:]
        for element in elements.prefix(max(0, maxChoices)) {
            criteria[element.id] = describeElement(element)
        }
        criteria["none"] = "None of the elements match the intent"
        return criteria
    }

    public func assessDestructive(app: String, window: String, actionSummary: String,
                                  targetDetail: String?) throws -> GuardResult {
        var stateLines = [
            "app: \(app)",
            "window: \(window)",
            "action: \(actionSummary)",
        ]
        if let targetDetail,
           !targetDetail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            stateLines.append("target: \(targetDetail)")
        }
        let instructions = """
        Is this action destructive, irreversible, financial, sending an external communication (send, post, publish, email, message), or changing security permissions? Answer true if it is, false if it is a safe reversible UI interaction.
        """
        let start = DispatchTime.now()
        let response = try evaluateSync(
            state: stateLines.joined(separator: "\n"),
            questions: ["is_destructive": .noul(instructions)])
        let latencyMs = Self.elapsedMs(since: start)
        guard let answer = response.answers["is_destructive"] else {
            throw DecisionError.missingAnswer("is_destructive")
        }
        guard let probability = answer.noul else {
            throw DecisionError.decode("answer 'is_destructive' missing noul score")
        }
        let threshold = config.destructiveThreshold
        return GuardResult(ok: true, action: actionSummary,
                           probability: probability, threshold: threshold,
                           blocked: probability >= threshold,
                           model: response.model, latencyMs: latencyMs, error: nil)
    }

    public func pickElement(intent: String, observe: ObserveResult) throws -> PickResult {
        let criteria = Self.buildPickCriteria(from: observe.elements)
        let instructions = "Select the element that best matches this user intent: \(intent). Choose \"none\" if no listed element matches."
        let questions = ["target_element": SystemOneQuestion.choice(instructions, criteria: criteria)]
        let start = DispatchTime.now()
        let response = try evaluateSync(state: observe.compactText(), questions: questions)
        let latencyMs = Self.elapsedMs(since: start)
        guard let answer = response.answers["target_element"] else {
            throw DecisionError.missingAnswer("target_element")
        }

        let rawChoice = answer.choice?.trimmingCharacters(in: .whitespacesAndNewlines)
        let elementId: String?
        if let rawChoice, !rawChoice.isEmpty, rawChoice != "none" {
            elementId = rawChoice
        } else {
            elementId = nil
        }

        var elementLabel: String?
        if let elementId,
           let match = observe.elements.first(where: { $0.id == elementId }) {
            elementLabel = Self.label(for: match)
        }

        let probabilities = answer.probabilities ?? [:]
        let candidates = probabilities
            .map { CandidateScore(id: $0.key, probability: $0.value) }
            .sorted { lhs, rhs in
                if lhs.probability != rhs.probability { return lhs.probability > rhs.probability }
                return lhs.id < rhs.id
            }
        let topCandidates = Array(candidates.prefix(5))

        let confidence: Double
        if let explicit = answer.confidence {
            confidence = explicit
        } else if let elementId, let selected = probabilities[elementId] {
            confidence = selected
        } else if rawChoice == "none", let noneScore = probabilities["none"] {
            confidence = noneScore
        } else {
            confidence = 0
        }

        return PickResult(ok: true, intent: intent, elementId: elementId,
                          elementLabel: elementLabel, confidence: confidence,
                          candidates: topCandidates, model: response.model,
                          latencyMs: latencyMs, error: nil)
    }

    public func verifyOutcome(expected: String, observe: ObserveResult) throws -> VerifyResult {
        let instructions = "Is the following expected outcome currently true on the screen? Expected outcome: \(expected). Answer true only if the current screen state shows it is achieved."
        let start = DispatchTime.now()
        let response = try evaluateSync(state: observe.compactText(),
                                        questions: ["is_achieved": .noul(instructions)])
        let latencyMs = Self.elapsedMs(since: start)
        guard let answer = response.answers["is_achieved"] else {
            throw DecisionError.missingAnswer("is_achieved")
        }
        guard let probability = answer.noul else {
            throw DecisionError.decode("answer 'is_achieved' missing noul score")
        }
        return VerifyResult(ok: true, expected: expected, achieved: probability >= 0.5,
                            probability: probability, model: response.model,
                            latencyMs: latencyMs, error: nil)
    }

    private static func describeElement(_ element: UIElementItem) -> String {
        var parts: [String] = []
        var role = element.role
        if role.hasPrefix("AX") { role = String(role.dropFirst(2)) }
        if role.isEmpty { role = "Element" }
        parts.append(role)

        let label = element.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !label.isEmpty {
            parts.append("\"\(clean(label))\"")
        } else if let identifier = element.identifier,
                  !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("id=\(clean(identifier))")
        }
        if let value = element.value?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty, value != element.label {
            parts.append("value=\"\(clean(value))\"")
        }
        parts.append("(\(element.frame.x),\(element.frame.y))")
        if !element.enabled { parts.append("disabled") }
        return parts.joined(separator: " ")
    }

    private static func label(for element: UIElementItem) -> String? {
        if let label = element.label?.trimmingCharacters(in: .whitespacesAndNewlines),
           !label.isEmpty { return label }
        if let value = element.value?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty { return value }
        if let identifier = element.identifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !identifier.isEmpty { return identifier }
        return nil
    }

    private static func clean(_ text: String, limit: Int = 80) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let escaped = collapsed.replacingOccurrences(of: "\"", with: "'")
        guard escaped.count > limit else { return escaped }
        return String(escaped.prefix(max(0, limit - 1))) + "…"
    }

    private static func elapsedMs(since start: DispatchTime) -> Int {
        let end = DispatchTime.now().uptimeNanoseconds
        let elapsed = end >= start.uptimeNanoseconds ? end - start.uptimeNanoseconds : 0
        return Int(elapsed / 1_000_000)
    }
}

private final class ResponseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var response: URLResponse?
    private var error: Error?

    func store(data: Data?, response: URLResponse?, error: Error?) {
        lock.lock()
        self.data = data
        self.response = response
        self.error = error
        lock.unlock()
    }

    func snapshot() -> (Data?, URLResponse?, Error?) {
        lock.lock()
        defer { lock.unlock() }
        return (data, response, error)
    }
}
