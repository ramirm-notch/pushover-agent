import Foundation
import Darwin

public struct PluginEntry: Identifiable, Sendable {
    public let id: String
    public let host: Host
    public let version: String
    public let enabled: Bool
}

enum PluginError: LocalizedError {
    case missing(Host), failed(Host), invalid, timeout, conflict, source, disabled, cache, readOnly
    var errorDescription: String? {
        switch self {
        case .missing(let host): "CLI de \(host.title) não encontrada neste Mac."
        case .failed(let host): "Falha ao executar o comando de \(host.title). Verifique a instalação e a conexão."
        case .invalid: "A CLI não confirmou a operação. Confira o estado dos plugins."
        case .timeout: "Tempo limite da CLI excedido. Confira o estado antes de tentar de novo."
        case .conflict: "Outra cópia de Pushover Agent está ativa. Desative-a antes de continuar."
        case .source: "Origem de personal incompatível. Verifique o repositório e a referência codex/stable."
        case .disabled: "Atualização ignorada. O plugin está desativado ou ausente."
        case .cache: "Os arquivos do plugin não correspondem à versão instalada."
        case .readOnly: "Confira a cópia importada do Claude Code e a pasta de plugins locais do Cursor."
        }
    }
}

private typealias Object = [String: Any]

private func object(_ data: Data) throws -> Object {
    guard let json = (try? JSONSerialization.jsonObject(with: data)) as? Object else { throw PluginError.invalid }
    return json
}

private func manifest(_ url: URL) -> Object? {
    try? object(Data(contentsOf: url))
}

public struct PluginManager: Sendable {
    private static let source = "https://github.com/ramirm-notch/pushover-agent.git"
    private static let ref = "codex/stable"
    private static let name = "pushover-agent"
    private static let primary = "pushover-agent@personal"
    private let home: URL
    private let codexHome: URL
    private let claudeHome: URL
    private let run: @Sendable (Host, [String], Data?) throws -> Data

    public init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap {
            $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil
        } ?? home.appendingPathComponent(".codex")
        let claudeHome = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].flatMap {
            $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil
        } ?? home.appendingPathComponent(".claude")
        let cli = PluginCLI(home: home, codexHome: codexHome)
        self.init(home: home, codexHome: codexHome, claudeHome: claudeHome) { try cli.execute($0, $1, $2) }
    }

    init(home: URL, codexHome: URL, claudeHome: URL? = nil,
         run: @escaping @Sendable (Host, [String], Data?) throws -> Data) {
        self.home = home
        self.codexHome = codexHome
        self.claudeHome = claudeHome ?? home.appendingPathComponent(".claude")
        self.run = run
    }

    public func hasEnabledCopy(_ host: Host) throws -> Bool {
        try list(host).contains(where: \.enabled)
    }

    public func list(_ host: Host) throws -> [PluginEntry] {
        do { return try installed(host) }
        catch PluginError.missing { return try localEntries(host) }
    }

    // A desktop installation can have a user profile without a standalone CLI.
    // Only recognize canonical plugin settings. Never infer activation from hook review or cache files.
    private func localEntries(_ host: Host) throws -> [PluginEntry] {
        if host == .claude {
            let file = claudeHome.appendingPathComponent("settings.json")
            guard FileManager.default.fileExists(atPath: file.path) else { return [] }
            guard let settings = manifest(file) else { throw PluginError.missing(host) }
            guard let raw = settings["enabledPlugins"] else { return [] }
            guard let plugins = raw as? Object else { throw PluginError.missing(host) }
            return try plugins.compactMap { id, value in
                guard id.hasPrefix(Self.name + "@") else { return nil }
                guard let enabled = value as? Bool else { throw PluginError.missing(host) }
                return PluginEntry(id: id, host: host, version: "", enabled: enabled)
            }
        }
        let file = codexHome.appendingPathComponent("config.toml")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let config = try String(contentsOf: file, encoding: .utf8)
        var copies: [PluginEntry] = []
        var current: String?
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.prefix(while: { $0 != "#" }).filter { !$0.isWhitespace }
            if line.hasPrefix("[") {
                guard current == nil else { throw PluginError.missing(host) }
                if line.hasPrefix("[hooks.state.") { continue }
            }
            if line.contains(Self.name + "@") {
                guard let match = line.wholeMatch(of: #/\[plugins\."(pushover-agent@[a-zA-Z0-9_-]+)"\]/#) else {
                    throw PluginError.missing(host)
                }
                current = String(match.1)
            } else if let id = current, line == "enabled=true" || line == "enabled=false" {
                copies.append(PluginEntry(id: id, host: host, version: "", enabled: line == "enabled=true"))
                current = nil
            }
        }
        guard current == nil else { throw PluginError.missing(host) }
        return copies
    }

    /// Restrict discovery to the two marketplaces used by this project. An unscoped
    /// Codex query can activate remote providers and stall local hook management.
    private func installed(_ host: Host) throws -> [PluginEntry] {
        switch host.integration {
        case .codex:
            return try ["personal", Self.name].compactMap { market in
                let response = try codex(["list", "--marketplace", market])
                guard let installed = response["installed"] as? [Object] else { throw PluginError.invalid }
                let id = Self.name + "@" + market
                guard let item = installed.first(where: { $0["pluginId"] as? String == id }) else { return nil }
                guard item["installed"] as? Bool == true, let enabled = item["enabled"] as? Bool else {
                    throw PluginError.invalid
                }
                return PluginEntry(id: id, host: host, version: item["version"] as? String ?? "", enabled: enabled)
            }
        case .claude:
            let data = try run(.claude, ["plugin", "list", "--json"], nil)
            guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Object] else { throw PluginError.invalid }
            return try rows.compactMap { row in
                guard row["scope"] as? String == "user", let id = row["id"] as? String,
                      id.hasPrefix(Self.name + "@") else { return nil }
                guard let enabled = row["enabled"] as? Bool else { throw PluginError.invalid }
                return PluginEntry(id: id, host: host, version: row["version"] as? String ?? "", enabled: enabled)
            }
        case .cursor:
            var copies: [PluginEntry] = []
            let file = home.appendingPathComponent(".cursor/plugins/local/pushover-agent/.cursor-plugin/plugin.json")
            if let plugin = manifest(file), plugin["name"] as? String == Self.name {
                copies.append(PluginEntry(id: "pushover-agent@cursor-local", host: .cursor,
                                          version: plugin["version"] as? String ?? "", enabled: true))
            }
            copies += try list(.claude).map {
                PluginEntry(id: $0.id, host: .cursor, version: $0.version, enabled: $0.enabled)
            }
            return copies
        default:
            return []
        }
    }

    public func setEnabled(_ entry: PluginEntry, enabled: Bool) throws {
        let host = entry.host.integration
        guard host == .codex || host == .claude else { throw PluginError.readOnly }
        let plugins = try list(host)
        guard let current = plugins.first(where: { $0.id == entry.id }) else { throw PluginError.invalid }
        guard current.enabled != enabled else { return }
        guard !enabled || !plugins.contains(where: \.enabled) else { throw PluginError.conflict }
        if host == .claude {
            _ = try run(.claude, ["plugin", enabled ? "enable" : "disable", current.id, "--scope", "user"], nil)
        } else {
            let edit: Object = ["keyPath": "plugins.\"\(current.id)\".enabled",
                                "value": enabled, "mergeStrategy": "replace"]
            let request = try JSONSerialization.data(withJSONObject: [
                "id": 2, "method": "config/batchWrite", "params": ["edits": [edit]]
            ])
            let reply = try object(run(.codex, ["app-server", "--stdio"], request))
            guard reply["id"] as? Int == 2, reply["error"] == nil,
                  (reply["result"] as? Object)?["status"] as? String == "ok" else { throw PluginError.invalid }
        }
        guard try list(host).first(where: { $0.id == current.id })?.enabled == enabled else { throw PluginError.invalid }
    }

    public func installCodex() throws { try refresh(install: true) }
    public func updateCodex() throws { try refresh(install: false) }

    @discardableResult
    private func codex(_ args: [String]) throws -> Object {
        let result = try object(run(.codex, ["plugin"] + args + ["--json"], nil))
        guard result["error"] == nil, result["errors"] == nil || (result["errors"] as? [Any])?.isEmpty == true
        else { throw PluginError.failed(.codex) }
        return result
    }

    private enum Source { case absent, local, stable }

    private func marketplace() throws -> Source {
        let response = try codex(["marketplace", "list"])
        guard let markets = response["marketplaces"] as? [Object] else { throw PluginError.invalid }
        let personal = markets.filter { $0["name"] as? String == "personal" }
        guard let market = personal.first else { return .absent }
        guard personal.count == 1, let path = market["root"] as? String, path.hasPrefix("/"),
              let origin = market["marketplaceSource"] as? Object else { throw PluginError.source }
        let root = URL(fileURLWithPath: path)
        if origin["sourceType"] as? String == "git", origin["source"] as? String == Self.source {
            let metadata = root.appendingPathComponent(".codex-marketplace-install.json")
            if let info = manifest(metadata), info["source"] as? String == Self.source,
               info["ref_name"] as? String == Self.ref { return .stable }
            // Older builds only recorded the tracked branch in the checkout.
            if !FileManager.default.fileExists(atPath: metadata.path),
               let head = try? String(contentsOf: root.appendingPathComponent(".git/HEAD"), encoding: .utf8),
               head.trimmingCharacters(in: .whitespacesAndNewlines) == "ref: refs/heads/" + Self.ref { return .stable }
        }
        if origin["sourceType"] as? String == "local",
           let catalog = manifest(root.appendingPathComponent(".agents/plugins/marketplace.json")),
           catalog["name"] as? String == "personal", let plugins = catalog["plugins"] as? [Object],
           plugins.count == 1, plugins[0]["name"] as? String == Self.name,
           let source = plugins[0]["source"] as? Object, source["source"] as? String == "local",
           source["path"] as? String == "./plugins/pushover-agent" { return .local }
        throw PluginError.source
    }

    private func primaryPlugin() throws -> PluginEntry? {
        let copies = try list(.codex)
        guard !copies.contains(where: { $0.enabled && $0.id != Self.primary }) else { throw PluginError.conflict }
        return copies.first(where: { $0.id == Self.primary })
    }

    private func refresh(install: Bool) throws {
        let source = try marketplace()
        let active = try primaryPlugin()?.enabled == true
        if source == .stable && active {
            let upgrade = try codex(["marketplace", "upgrade", "personal"])
            guard (upgrade["selectedMarketplaces"] as? [String])?.contains("personal") == true else {
                throw PluginError.invalid
            }
        } else {
            guard install else { throw PluginError.disabled }
            if source != .stable {
                try codex(["marketplace", "add", Self.source, "--ref", Self.ref])
                guard try marketplace() == .stable else { throw PluginError.source }
            }
            try codex(["add", Self.primary])
        }
        guard try marketplace() == .stable else { throw PluginError.source }
        guard let plugin = try primaryPlugin(), plugin.enabled,
              plugin.version.wholeMatch(of: #/[0-9]+\.[0-9]+\.[0-9]+/#) != nil else { throw PluginError.cache }
        let root = codexHome.appendingPathComponent("plugins/cache/personal/pushover-agent/" + plugin.version)
        guard let info = manifest(root.appendingPathComponent(".codex-plugin/plugin.json")),
              info["name"] as? String == Self.name, info["version"] as? String == plugin.version,
              FileManager.default.isReadableFile(atPath: root.appendingPathComponent("scripts/pushover-notify.mjs").path)
        else { throw PluginError.cache }
    }
}

/// Execute directly, without a shell, inheriting neither Pushover credentials nor unrelated environment variables.
private struct PluginCLI: Sendable {
    let home: URL
    let codexHome: URL

    private var directories: [String] {
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: nvm.path)) ?? []
        let nodes = versions.filter { $0.hasPrefix("v") }.sorted {
            $0.compare($1, options: .numeric) == .orderedDescending
        }.map { nvm.appendingPathComponent($0 + "/bin").path }
        return [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS",
            "/Applications/Codex.app/Contents/Resources", home.appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin", "/usr/local/bin"
        ] + nodes + ["/usr/bin", "/bin"]
    }

    func execute(_ host: Host, _ args: [String], _ request: Data?) throws -> Data {
        let paths = directories
        guard let binary = paths.map({ $0 + "/" + host.rawValue }).first(where: FileManager.default.isExecutableFile)
        else { throw PluginError.missing(host) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: binary)
        task.arguments = args
        task.currentDirectoryURL = home
        task.environment = ["HOME": home.path, "CODEX_HOME": codexHome.path, "GIT_TERMINAL_PROMPT": "0",
                            "PATH": paths.joined(separator: ":")]
        if let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], dir.hasPrefix("/") {
            task.environment?["CLAUDE_CONFIG_DIR"] = dir
        }
        let output = Pipe()
        let input = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        if request != nil { task.standardInput = input } else { task.standardInput = FileHandle.nullDevice }
        let finished = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in finished.signal() }
        do { try task.run() } catch { throw PluginError.failed(host) }
        defer {
            if task.isRunning {
                task.terminate()
                if finished.wait(timeout: .now() + 0.5) == .timedOut, task.isRunning {
                    kill(task.processIdentifier, SIGKILL)
                }
            }
        }
        let deadline = DispatchTime.now() + (args.contains("upgrade") || args.contains("add") ? 30 : 12)
        let reader = output.fileHandleForReading
        if let request {
            return try rpc(request, input: input.fileHandleForWriting, output: reader, deadline: deadline)
        }
        var data = Data()
        while let chunk = try readChunk(reader, deadline: deadline) {
            data += chunk
            guard data.count <= 8 * 1024 * 1024 else { throw PluginError.invalid }
        }
        guard finished.wait(timeout: deadline) == .success else { throw PluginError.timeout }
        guard task.terminationStatus == 0 else { throw PluginError.failed(host) }
        return data
    }

    // The server can keep stdout open indefinitely. Only wait for our two replies.
    private func rpc(_ request: Data, input: FileHandle, output: FileHandle, deadline: DispatchTime) throws -> Data {
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
        let initialize = #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"pushover_agent","title":"Pushover Agent","version":"1.0.0"},"capabilities":{"experimentalApi":true}}}"#
        let initialized = #"{"method":"initialized","params":{}}"#
        try input.write(contentsOf: Data((initialize + "\n").utf8))
        var pending = Data()
        var ready = false
        while let chunk = try readChunk(output, deadline: deadline) {
            pending += chunk
            guard pending.count <= 1024 * 1024 else { throw PluginError.invalid }
            while let newline = pending.firstIndex(of: 10) {
                let line = Data(pending[..<newline])
                pending.removeSubrange(...newline)
                let message = try object(line)
                guard let id = message["id"] as? Int else { continue }
                guard message["error"] == nil, message["result"] != nil else { throw PluginError.invalid }
                if id == 1 && !ready {
                    try input.write(contentsOf: Data((initialized + "\n").utf8) + request + Data([10]))
                    ready = true
                } else if id == 2 && ready {
                    return line
                }
            }
        }
        throw PluginError.invalid
    }

    private func readChunk(_ handle: FileHandle, deadline: DispatchTime) throws -> Data? {
        let now = DispatchTime.now().uptimeNanoseconds
        guard deadline.uptimeNanoseconds > now else { throw PluginError.timeout }
        let timeout = Int32((deadline.uptimeNanoseconds - now) / 1_000_000)
        var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, timeout) > 0 else { throw PluginError.timeout }
        var bytes = [UInt8](repeating: 0, count: 16_384)
        let count = Darwin.read(handle.fileDescriptor, &bytes, bytes.count)
        guard count >= 0 else { throw PluginError.invalid }
        return count == 0 ? nil : Data(bytes.prefix(count))
    }
}
