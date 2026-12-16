import Foundation
import Testing
import MarkCore

@Suite("Decision model")
struct DecisionModelTests {
    @Test("SystemOneRequest encodes noul, choice (null criteria), and score questions")
    func requestEncoding() throws {
        let request = SystemOneRequest(
            model: "jev-latest",
            state: "snapshot=s1 app=Example",
            questions: [
                "is_destructive": .noul("Is this action destructive?"),
                "target_element": .choice(
                    "Which element matches the intent?",
                    criteria: ["e1": "Button \"Save\"", "none": nil]),
                "confidence": .score("How confident?", criteria: ["low", "medium", "high"]),
            ])

        let data = try JSONEncoder().encode(request)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["model"] as? String == "jev-latest")
        #expect(object["state"] as? String == "snapshot=s1 app=Example")

        let questions = try #require(object["questions"] as? [String: Any])

        let noul = try #require(questions["is_destructive"] as? [String: Any])
        #expect(noul["type"] as? String == "noul")
        #expect(noul["instructions"] as? String == "Is this action destructive?")
        #expect(noul["criteria"] == nil)

        let choice = try #require(questions["target_element"] as? [String: Any])
        #expect(choice["type"] as? String == "choice")
        #expect(choice["instructions"] as? String == "Which element matches the intent?")
        let choiceCriteria = try #require(choice["criteria"] as? [String: Any])
        #expect(choiceCriteria["e1"] as? String == "Button \"Save\"")
        #expect(choiceCriteria.keys.contains("none"))
        #expect(choiceCriteria["none"] is NSNull)

        let score = try #require(questions["confidence"] as? [String: Any])
        #expect(score["type"] as? String == "score")
        #expect(score["instructions"] as? String == "How confident?")
        #expect(score["criteria"] as? [String] == ["low", "medium", "high"])
    }

    @Test("SystemOneResponse decodes the live jev-1.14.0 payload")
    func responseDecodingLivePayload() throws {
        let json = """
        {
          "model": "jev-1.14.0",
          "answers": {
            "is_destructive": { "type": "noul", "noul": 0.97 },
            "target_element": {
              "type": "choice",
              "choice": "e14",
              "confidence": 1.0,
              "probabilities": { "e12": 0.0, "e14": 1.0, "none": 0.0 }
            }
          },
          "usage": { "input_tokens": 407, "output_tokens": 64 }
        }
        """

        let response = try JSONDecoder().decode(
            SystemOneResponse.self,
            from: Data(json.utf8))

        #expect(response.model == "jev-1.14.0")
        #expect(response.usage?.input_tokens == 407)
        #expect(response.usage?.output_tokens == 64)

        let destructive = try #require(response.answers["is_destructive"])
        #expect(destructive.type == "noul")
        #expect(destructive.noul == 0.97)

        let target = try #require(response.answers["target_element"])
        #expect(target.type == "choice")
        #expect(target.choice == "e14")
        #expect(target.confidence == 1.0)
        #expect(target.probabilities?["e12"] == 0.0)
        #expect(target.probabilities?["e14"] == 1.0)
        #expect(target.probabilities?["none"] == 0.0)
    }

    @Test("buildPickCriteria maps elements, adds none, and respects maxChoices")
    func pickCriteriaMapping() {
        let elements = [
            UIElementItem(
                id: "e1",
                role: "AXButton",
                label: "Save",
                frame: Frame(x: 420, y: 180, w: 80, h: 28),
                actions: ["AXPress"]),
            UIElementItem(
                id: "e2",
                role: "AXTextField",
                value: "hello",
                frame: Frame(x: 10, y: 20, w: 200, h: 24)),
            UIElementItem(
                id: "e3",
                role: "AXButton",
                label: "Delete",
                frame: Frame(x: 510, y: 180, w: 80, h: 28),
                enabled: false),
        ]

        let criteria = DecisionClient.buildPickCriteria(from: elements)
        #expect(criteria.count == elements.count + 1)
        #expect((criteria["e1"] ?? nil) == "Button \"Save\" (420,180)")
        #expect((criteria["e2"] ?? nil) == "TextField value=\"hello\" (10,20)")
        #expect((criteria["e3"] ?? nil) == "Button \"Delete\" (510,180) disabled")
        #expect((criteria["none"] ?? nil) == "None of the elements match the intent")

        let limited = DecisionClient.buildPickCriteria(from: elements, maxChoices: 2)
        #expect(limited.count == 3)
        #expect(limited["e1"] != nil)
        #expect(limited["e2"] != nil)
        #expect(limited["e3"] == nil)
        #expect(limited["none"] != nil)

        let noneOnly = DecisionClient.buildPickCriteria(from: elements, maxChoices: 0)
        #expect(noneOnly.count == 1)
        #expect((noneOnly["none"] ?? nil) == "None of the elements match the intent")
    }

    @Test("DecisionConfig defaults and tolerant partial JSON decoding")
    func decisionConfigDefaultsAndPartialDecode() throws {
        let defaults = DecisionConfig.defaults()
        #expect(defaults.enabled == false)
        #expect(defaults.baseURL == "http://localhost:8000")
        #expect(defaults.model == "jev-latest")
        #expect(defaults.authHeader == "Authorization")
        #expect(defaults.apiKey == nil)
        #expect(defaults.guardDestructive == true)
        #expect(defaults.destructiveThreshold == 0.75)
        #expect(defaults.timeoutSeconds == 5.0)
        #expect(DecisionConfig() == defaults)

        let partial = Data(#"{"enabled": true, "model": "kev-1"}"#.utf8)
        let decoded = try JSONDecoder().decode(DecisionConfig.self, from: partial)
        #expect(decoded.enabled == true)
        #expect(decoded.model == "kev-1")
        #expect(decoded.baseURL == defaults.baseURL)
        #expect(decoded.authHeader == defaults.authHeader)
        #expect(decoded.apiKey == nil)
        #expect(decoded.guardDestructive == defaults.guardDestructive)
        #expect(decoded.destructiveThreshold == defaults.destructiveThreshold)
        #expect(decoded.timeoutSeconds == defaults.timeoutSeconds)

        let empty = try JSONDecoder().decode(DecisionConfig.self, from: Data("{}".utf8))
        #expect(empty == defaults)

        let full = Data("""
        {
          "enabled": true,
          "baseURL": "https://proxy.example.com",
          "model": "jev-latest",
          "authHeader": "X-Authorization",
          "apiKey": "inline-token",
          "guardDestructive": false,
          "destructiveThreshold": 0.9,
          "timeoutSeconds": 2.5
        }
        """.utf8)
        let decodedFull = try JSONDecoder().decode(DecisionConfig.self, from: full)
        #expect(decodedFull.enabled == true)
        #expect(decodedFull.baseURL == "https://proxy.example.com")
        #expect(decodedFull.authHeader == "X-Authorization")
        #expect(decodedFull.apiKey == "inline-token")
        #expect(decodedFull.guardDestructive == false)
        #expect(decodedFull.destructiveThreshold == 0.9)
        #expect(decodedFull.timeoutSeconds == 2.5)
    }

    @Test("resolvedToken priority is config apiKey > MARK_DECISION_TOKEN > TYPESAFE_API_KEY > JEV_API_KEY")
    func resolvedTokenPriority() {
        let allEnv = [
            "MARK_DECISION_TOKEN": "mark-token",
            "TYPESAFE_API_KEY": "typesafe-token",
            "JEV_API_KEY": "jev-token",
        ]

        var config = DecisionConfig(apiKey: "  inline-token  ")
        #expect(config.resolvedToken(env: allEnv) == "inline-token")

        config.apiKey = "   "
        #expect(config.resolvedToken(env: allEnv) == "mark-token")

        config.apiKey = nil
        var env = allEnv
        env["MARK_DECISION_TOKEN"] = "  "
        #expect(config.resolvedToken(env: env) == "typesafe-token")

        env.removeValue(forKey: "MARK_DECISION_TOKEN")
        env["TYPESAFE_API_KEY"] = ""
        #expect(config.resolvedToken(env: env) == "jev-token")

        env.removeValue(forKey: "TYPESAFE_API_KEY")
        #expect(config.resolvedToken(env: env) == "jev-token")

        env.removeValue(forKey: "JEV_API_KEY")
        #expect(config.resolvedToken(env: env) == nil)
        #expect(config.resolvedToken(env: [:]) == nil)
    }

    @Test("pauseForConfirmation pauses the gate and blocks beginAction until resume")
    func pauseForConfirmation() {
        let gate = SafetyGate()
        var states: [(ControlState, String?)] = []
        gate.onStateChange = { state, reason in
            states.append((state, reason))
        }

        #expect(gate.state == .idle)
        let reason = "Confirm destructive action (97%): Click Delete"
        gate.pauseForConfirmation(reason: reason)
        #expect(gate.state == .paused)
        #expect(gate.reason == reason)
        #expect(gate.currentAction == nil)
        #expect(states.count == 1)
        #expect(states.last?.0 == .paused)
        #expect(states.last?.1 == reason)

        switch gate.beginAction("Click Delete") {
        case .success:
            Issue.record("beginAction should be blocked while paused for confirmation")
        case .failure(let error):
            guard case .pausedByUser(let message) = error else {
                Issue.record("expected pausedByUser, got \(error)")
                return
            }
            #expect(message == reason)
        }
        #expect(gate.state == .paused)
        if let interrupted = gate.isInterrupted() {
            if case .pausedByUser = interrupted {
                // expected
            } else {
                Issue.record("isInterrupted should report pausedByUser while awaiting confirmation")
            }
        } else {
            Issue.record("isInterrupted should not be nil while awaiting confirmation")
        }

        gate.resume()
        #expect(gate.state == .idle)
        #expect(gate.reason == nil)
        #expect(states.last?.0 == .idle)

        switch gate.beginAction("Click Delete") {
        case .success:
            break
        case .failure(let error):
            Issue.record("beginAction should succeed after resume: \(error)")
        }
        #expect(gate.state == .acting)
    }
}
