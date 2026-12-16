import Foundation

// Command + status channel between `mark` CLI and the `markd` daemon.
// Commands go over distributed notifications (same-user, no sockets).
// RPC request/response payloads travel as files under ~/.mark/rpc/;
// heartbeats live in ~/.mark/state.json.
public enum IPC {
    public static let rpc = "com.mark.cmd.rpc"
    public static let openSettings = "com.mark.cmd.openSettings"
    public static let stop = "com.mark.cmd.stop"
    public static let resume = "com.mark.cmd.resume"

    public static func rpcDone(_ id: String) -> String {
        "com.mark.cmd.rpc.done.\(id)"
    }

    public static func post(_ name: String, object: String? = nil) {
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name(name), object: object, userInfo: nil, deliverImmediately: true)
    }
}

public struct DaemonState: Codable {
    public var controlState: ControlState
    public var currentAction: String?
    public var updatedAt: Date
    public var version: String // MARK_VERSION — `mark status` shows who's running
    public var screenCapture: Bool // Screen Recording TCC
    public var axTrusted: Bool // Accessibility TCC

    public init(controlState: ControlState = .idle, currentAction: String? = nil,
                updatedAt: Date = Date(), version: String = MARK_VERSION,
                screenCapture: Bool = false, axTrusted: Bool = false) {
        self.controlState = controlState
        self.currentAction = currentAction
        self.updatedAt = updatedAt
        self.version = version
        self.screenCapture = screenCapture
        self.axTrusted = axTrusted
    }

    enum CodingKeys: String, CodingKey {
        case controlState, currentAction, updatedAt, version, screenCapture, axTrusted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        controlState = try c.decodeIfPresent(ControlState.self, forKey: .controlState) ?? .idle
        currentAction = try c.decodeIfPresent(String.self, forKey: .currentAction)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "-"
        screenCapture = try c.decodeIfPresent(Bool.self, forKey: .screenCapture) ?? false
        axTrusted = try c.decodeIfPresent(Bool.self, forKey: .axTrusted) ?? false
    }

    public static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".mark/state.json")
    }

    public static func read() -> DaemonState? {
        guard let data = try? Data(contentsOf: fileURL),
              let s = try? MarkJSON.decoder.decode(DaemonState.self, from: data) else { return nil }
        return s
    }

    public func write() {
        guard let data = try? MarkJSON.encoder.encode(self) else { return }
        try? FileManager.default.createDirectory(
            at: Self.fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    public var isFresh: Bool { Date().timeIntervalSince(updatedAt) < 15 }
}

public enum RPCError: Error, CustomStringConvertible {
    case daemonNotRunning
    case timeout
    case io(String)
    case decode(String)

    public var description: String {
        switch self {
        case .daemonNotRunning:
            return "markd is not running (start Mark.app first)"
        case .timeout:
            return "timed out waiting for markd response"
        case .io(let message):
            return "RPC I/O error: \(message)"
        case .decode(let message):
            return "RPC decode error: \(message)"
        }
    }
}

public enum RPCClient {
    public static func call(_ req: RPCRequest, timeout: TimeInterval = 30) throws -> RPCResponse {
        guard DaemonState.read()?.isFresh == true else {
            throw RPCError.daemonNotRunning
        }
        MarkPaths.ensure()

        let reqURL = MarkPaths.rpcReq.appendingPathComponent("\(req.id).json")
        let reqTmp = MarkPaths.rpcReq.appendingPathComponent("\(req.id).json.tmp")
        let resURL = MarkPaths.rpcRes.appendingPathComponent("\(req.id).json")

        do {
            let data = try MarkJSON.compactEncoder.encode(req)
            try data.write(to: reqTmp, options: .atomic)
            if FileManager.default.fileExists(atPath: reqURL.path) {
                try? FileManager.default.removeItem(at: reqURL)
            }
            try FileManager.default.moveItem(at: reqTmp, to: reqURL)
        } catch {
            throw RPCError.io("write request: \(error.localizedDescription)")
        }

        IPC.post(IPC.rpc)

        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if FileManager.default.fileExists(atPath: resURL.path) {
                if let data = try? Data(contentsOf: resURL) {
                    try? FileManager.default.removeItem(at: resURL)
                    try? FileManager.default.removeItem(at: reqURL)
                    do {
                        return try MarkJSON.decoder.decode(RPCResponse.self, from: data)
                    } catch {
                        throw RPCError.decode(String(describing: error))
                    }
                }
            }
            if Date() >= deadline { throw RPCError.timeout }
            Thread.sleep(forTimeInterval: 0.015)
        }
    }
}

public enum RPCServerIO {
    public static func pendingRequests() -> [(url: URL, request: RPCRequest)] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: MarkPaths.rpcReq,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return [] }
        let files = urls.filter { $0.pathExtension == "json" }.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if da != db { return da < db }
            return a.lastPathComponent < b.lastPathComponent
        }
        var out: [(url: URL, request: RPCRequest)] = []
        for url in files {
            guard let data = try? Data(contentsOf: url),
                  let req = try? MarkJSON.decoder.decode(RPCRequest.self, from: data)
            else { continue }
            out.append((url: url, request: req))
        }
        return out
    }

    public static func writeResponse(_ res: RPCResponse) {
        MarkPaths.ensure()
        guard let data = try? MarkJSON.compactEncoder.encode(res) else { return }
        let final = MarkPaths.rpcRes.appendingPathComponent("\(res.id).json")
        let tmp = MarkPaths.rpcRes.appendingPathComponent("\(res.id).json.tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            if FileManager.default.fileExists(atPath: final.path) {
                try? FileManager.default.removeItem(at: final)
            }
            try FileManager.default.moveItem(at: tmp, to: final)
            try? FileManager.default.removeItem(
                at: MarkPaths.rpcReq.appendingPathComponent("\(res.id).json"))
            IPC.post(IPC.rpcDone(res.id))
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    public static func cleanupStale() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-60)
        for dir in [MarkPaths.rpcReq, MarkPaths.rpcRes] {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]) else { continue }
            for u in urls {
                let modified = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                if modified < cutoff { try? fm.removeItem(at: u) }
            }
        }
        if let caps = try? fm.contentsOfDirectory(
            at: MarkPaths.captures,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) {
            let sorted = caps.sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                return da > db
            }
            for old in sorted.dropFirst(50) {
                try? fm.removeItem(at: old)
            }
        }
    }
}
