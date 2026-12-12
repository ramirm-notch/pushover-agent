import Foundation

public struct Preferences: Codable {
    private var settings: [String: NotificationSettings] = [:]
    private var paused: Set<String> = []

    public init() {}
    public subscript(host: Host) -> NotificationSettings {
        get { settings[host.integration.rawValue] ?? NotificationSettings() }
        set { settings[host.integration.rawValue] = newValue }
    }
    public func isActive(_ host: Host) -> Bool { !paused.contains(host.integration.rawValue) }
    public mutating func setActive(_ value: Bool, for host: Host) {
        let id = host.integration.rawValue
        if value { paused.remove(id) } else { paused.insert(id) }
    }
}

public struct PreferenceStore {
    public let file: URL
    public init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Pushover Agent")) {
        file = directory.appendingPathComponent("alerts.json")
    }
    public func load() throws -> Preferences {
        guard FileManager.default.fileExists(atPath: file.path) else { return Preferences() }
        return try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: file))
    }
    public func save(_ value: Preferences) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

// Only stored together inside a local Keychain item. Never include this type in Preferences.
public struct LocalKeys: Codable {
    public var userKey: String
    public var token: String
    public var overrides: [String: String]
    public init(userKey: String = "", token: String = "", overrides: [String: String] = [:]) {
        self.userKey = userKey
        self.token = token
        self.overrides = overrides
    }
    public func resolve(_ host: Host, env: [String: String] = ProcessInfo.processInfo.environment) -> (userKey: String, token: String) {
        func first(_ values: String?...) -> String {
            values.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
        }
        let name = host.integration.rawValue
        let key = "PUSHOVER_API_TOKEN_" + (name == "claude" ? "CC" : name.uppercased())
        return (first(userKey, env["PUSHOVER_USER_KEY"], env["PUSHOVER_USER"]),
                first(overrides[name], env[key], token, env["PUSHOVER_API_TOKEN"], env["PUSHOVER_TOKEN"]))
    }
}
