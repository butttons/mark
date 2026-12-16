import Foundation

// TypeSafe/Jev `/v1/systemone` decision-model settings. Disabled by default.
public struct DecisionConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var baseURL: String
    public var model: String
    public var authHeader: String
    public var apiKey: String?
    public var guardDestructive: Bool
    public var destructiveThreshold: Double
    public var timeoutSeconds: Double

    public init(enabled: Bool = false,
                baseURL: String = "http://localhost:8000",
                model: String = "jev-latest",
                authHeader: String = "Authorization",
                apiKey: String? = nil,
                guardDestructive: Bool = true,
                destructiveThreshold: Double = 0.75,
                timeoutSeconds: Double = 5.0) {
        self.enabled = enabled
        self.baseURL = baseURL
        self.model = model
        self.authHeader = authHeader
        self.apiKey = apiKey
        self.guardDestructive = guardDestructive
        self.destructiveThreshold = destructiveThreshold
        self.timeoutSeconds = timeoutSeconds
    }

    public static func defaults() -> DecisionConfig { DecisionConfig() }

    enum CodingKeys: String, CodingKey {
        case enabled, baseURL, model, authHeader, apiKey
        case guardDestructive, destructiveThreshold, timeoutSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DecisionConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? d.baseURL
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        authHeader = try c.decodeIfPresent(String.self, forKey: .authHeader) ?? d.authHeader
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey)
        guardDestructive = try c.decodeIfPresent(Bool.self, forKey: .guardDestructive) ?? d.guardDestructive
        destructiveThreshold = try c.decodeIfPresent(Double.self, forKey: .destructiveThreshold) ?? d.destructiveThreshold
        timeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .timeoutSeconds) ?? d.timeoutSeconds
    }

    /// Inline key first, then environment fallbacks. Trims whitespace and
    /// treats empty values as absent.
    public func resolvedToken(env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let key = Self.clean(apiKey) { return key }
        if let key = Self.clean(env["MARK_DECISION_TOKEN"]) { return key }
        if let key = Self.clean(env["TYPESAFE_API_KEY"]) { return key }
        if let key = Self.clean(env["JEV_API_KEY"]) { return key }
        return nil
    }

    private static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

// Persistent user preferences in ~/.config/mark/config.json.
// Decoding is tolerant: missing keys fall back to defaults so older or
// hand-edited files load cleanly.
public struct MarkConfig: Codable {
    public var launchAtLogin: Bool
    public var onboarded: Bool
    public var showCursor: Bool
    public var showActionPill: Bool
    public var pauseOnMouseMove: Bool
    public var doubleEscAbort: Bool
    public var maxElements: Int
    public var decision: DecisionConfig

    public init(launchAtLogin: Bool = false, onboarded: Bool = false,
                showCursor: Bool = true, showActionPill: Bool = true,
                pauseOnMouseMove: Bool = true, doubleEscAbort: Bool = true,
                maxElements: Int = 120,
                decision: DecisionConfig = .defaults()) {
        self.launchAtLogin = launchAtLogin
        self.onboarded = onboarded
        self.showCursor = showCursor
        self.showActionPill = showActionPill
        self.pauseOnMouseMove = pauseOnMouseMove
        self.doubleEscAbort = doubleEscAbort
        self.maxElements = maxElements
        self.decision = decision
    }

    public static func defaults() -> MarkConfig { MarkConfig() }

    enum CodingKeys: String, CodingKey {
        case launchAtLogin, onboarded, showCursor, showActionPill
        case pauseOnMouseMove, doubleEscAbort, maxElements, decision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MarkConfig()
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        onboarded = try c.decodeIfPresent(Bool.self, forKey: .onboarded) ?? d.onboarded
        showCursor = try c.decodeIfPresent(Bool.self, forKey: .showCursor) ?? d.showCursor
        showActionPill = try c.decodeIfPresent(Bool.self, forKey: .showActionPill) ?? d.showActionPill
        pauseOnMouseMove = try c.decodeIfPresent(Bool.self, forKey: .pauseOnMouseMove) ?? d.pauseOnMouseMove
        doubleEscAbort = try c.decodeIfPresent(Bool.self, forKey: .doubleEscAbort) ?? d.doubleEscAbort
        maxElements = try c.decodeIfPresent(Int.self, forKey: .maxElements) ?? d.maxElements
        decision = try c.decodeIfPresent(DecisionConfig.self, forKey: .decision) ?? d.decision
    }
}

public enum ConfigStore {
    public static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/mark/config.json")
    }

    public static func load() -> MarkConfig {
        guard let data = try? Data(contentsOf: fileURL),
              let cfg = try? MarkJSON.decoder.decode(MarkConfig.self, from: data)
        else { return MarkConfig.defaults() }
        return cfg
    }

    public static func save(_ cfg: MarkConfig) {
        guard let data = try? MarkJSON.encoder.encode(cfg) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    public static func hasOnboarded() -> Bool { load().onboarded }

    public static func setOnboarded() {
        var cfg = load()
        cfg.onboarded = true
        save(cfg)
    }
}

public enum MarkPaths {
    public static var base: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".mark")
    }
    public static var rpcReq: URL { base.appendingPathComponent("rpc/req") }
    public static var rpcRes: URL { base.appendingPathComponent("rpc/res") }
    public static var captures: URL { base.appendingPathComponent("captures") }

    public static func ensure() {
        for u in [rpcReq, rpcRes, captures] {
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        }
    }
}
