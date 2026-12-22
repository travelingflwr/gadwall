import Foundation
import NodKit
import Observation

/// agentpad's bridge on this Mac: its board, kept current, and what the
/// app can do with it. It connects with the local token the bridge writes
/// for apps on this Mac, so there's nothing to pair.
@MainActor @Observable
final class Agentpad {
    enum Connection: Equatable {
        case connecting
        case live
        /// The bridge isn't running, or can't be reached; why, in a line.
        case down(String)
    }

    private(set) var snapshot = Snapshot.empty
    private(set) var connection: Connection = .connecting
    private(set) var bridge: LiveBridge?

    private var streamTask: Task<Void, Never>?

    /// What needs you: open requests.
    var needsYou: Int { snapshot.requests.count }

    // MARK: - Where the bridge is

    static var stateDir: URL {
        let base = ProcessInfo.processInfo.environment["XDG_STATE_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/state")
        return base.appending(path: "agentpad")
    }

    private struct ServeInfo: Decodable { var pid: Int; var port: Int }

    /// The running bridge's port and the local token, read fresh: both change
    /// each time the bridge starts.
    private func locate() throws -> (port: Int, token: String) {
        let dir = Self.stateDir
        guard let data = try? Data(contentsOf: dir.appending(path: "serve.json")),
              let info = try? JSONDecoder().decode(ServeInfo.self, from: data),
              kill(pid_t(info.pid), 0) == 0 else {
            throw BridgeError.http(503, "agentpad serve isn't running", gone: nil)
        }
        guard let tok = try? String(contentsOf: dir.appending(path: "local-token"), encoding: .utf8) else {
            throw BridgeError.http(503, "agentpad serve hasn't written its local token", gone: nil)
        }
        return (info.port, tok.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - The stream

    func start() {
        guard streamTask == nil else { return }
        streamTask = Task { [weak self] in
            var wait: Duration = .seconds(1)
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    let (port, token) = try self.locate()
                    let host = Host.current().localizedName ?? "This Mac"
                    let bridge = LiveBridge(pairing: Pairing(host: "127.0.0.1", port: port, macName: host, deviceId: "local"), token: token)
                    self.bridge = bridge
                    for try await snap in bridge.events() {
                        self.snapshot = snap
                        StateHistory.shared.note(snap.agents)
                        self.connection = .live
                        wait = .seconds(1)
                    }
                } catch {
                    self.connection = .down(Self.describe(error))
                    StateHistory.shared.pause()
                }
                try? await Task.sleep(for: wait)
                wait = min(wait * 2, .seconds(10))
            }
        }
    }

    func restart() {
        streamTask?.cancel()
        streamTask = nil
        connection = .connecting
        start()
    }

    static func describe(_ error: Error) -> String {
        if let e = error as? BridgeError, case let .http(_, msg, _) = e { return msg }
        if (error as? URLError)?.code == .cannotConnectToHost { return "agentpad serve isn't answering" }
        return error.localizedDescription
    }

    // MARK: - Acting on agents

    func answer(_ request: AgentRequest, _ answer: Answer) async throws {
        guard let bridge else { throw BridgeError.notPaired }
        try await bridge.answer(request.id, answer)
    }

    func send(_ message: Outgoing, to agent: Agent) async throws {
        guard let bridge else { throw BridgeError.notPaired }
        try await bridge.sendMessage(agent.sessionId, message)
    }

    func interrupt(_ agent: Agent) async throws {
        guard let bridge else { throw BridgeError.notPaired }
        try await bridge.interrupt(agent.sessionId)
    }

    // MARK: - The Mac app's own API (local token only)

    private func call<T: Decodable>(_ path: String, method: String = "GET", body: Encodable? = nil, as: T.Type) async throws -> T {
        let (port, token) = try locate()
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(path)")!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try JSONEncoder().encode(body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let msg = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw BridgeError.http(http.statusCode, msg, gone: nil)
        }
        return try Self.decoder.decode(T.self, from: data)
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            for f in [Date.ISO8601FormatStyle(includingFractionalSeconds: true), Date.ISO8601FormatStyle()] {
                if let d = try? f.parse(s) { return d }
            }
            if s.hasPrefix("0001-01-01") { return .distantPast }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "bad date \(s)"))
        }
        return d
    }()

    func settings() async throws -> [Setting] {
        try await call("v1/settings", as: SettingsReply.self).settings
    }

    func save(_ change: [String: String]) async throws -> [Setting] {
        try await call("v1/settings", method: "PUT", body: change, as: SettingsReply.self).settings
    }

    func devices() async throws -> [Device] {
        try await call("v1/devices", as: DevicesReply.self).devices
    }

    func trust(_ device: Device, _ canType: Bool) async throws -> [Device] {
        struct Body: Encodable { var can_type: Bool }
        return try await call("v1/devices/\(device.id)/trust", method: "POST", body: Body(can_type: canType), as: DevicesReply.self).devices
    }

    func remove(_ device: Device) async throws -> [Device] {
        try await call("v1/devices/\(device.id)", method: "DELETE", as: DevicesReply.self).devices
    }

    func pairingLink() async throws -> PairingOffer {
        try await call("v1/pairing", method: "POST", as: PairingOffer.self)
    }

    func status() async throws -> BridgeStatus {
        try await call("v1/status", as: BridgeStatus.self)
    }
}

struct Setting: Decodable, Identifiable, Equatable {
    var key: String
    var env: String
    var label: String
    var help: String
    var values: [String]?
    var `default`: String
    var value: String
    var fromEnv: Bool
    var id: String { key }
}

private struct SettingsReply: Decodable { var settings: [Setting] }

struct Device: Decodable, Identifiable, Equatable {
    var id: String
    var name: String
    var created: Date
    var lastSeen: Date?
    var canType: Bool
    var push: Bool
}

private struct DevicesReply: Decodable { var devices: [Device] }

struct PairingOffer: Decodable {
    var link: String
    var expires: Date
}

struct BridgeStatus: Decodable {
    var version: String
    var pid: Int
    var port: Int
    var https: String?
    var push: Bool
    var engine: String?
    var engineError: String?
    var claude: String?
    var devices: Int
    var ownedRunning: Int
}
