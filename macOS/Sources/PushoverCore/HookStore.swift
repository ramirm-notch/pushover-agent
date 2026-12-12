import Foundation

public struct HookEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let host: Host
    public let event: String
    public let title: String
    public let isManaged: Bool
    public let enabled: Bool
    fileprivate let revision: Int
}

private enum HookError: String, LocalizedError {
    case invalid = "Configuração de hooks inválida. Confira o arquivo antes de editar."
    case conflict = "Os hooks mudaram fora do aplicativo. Confira o arquivo antes de continuar."
    case unsafeFile = "O arquivo de hooks precisa ser um arquivo local regular, sem links simbólicos."
    case executable = "Escolha o aplicativo instalado em um caminho de execução válido."
    case duplicate = "Outro comando do Pushover já está ativo neste arquivo. Desative-o antes de instalar."
    case noBackup = "Não existe uma alteração anterior para restaurar."
    var errorDescription: String? { rawValue }
}

private typealias Object = [String: Any]

// Cursor stores a flat array of handlers. Other hosts group handlers by matcher.
// Keep a single ordered model so pausing an item does not change its siblings or matcher.
private struct Handler {
    let value: Object
    var enabled: Bool = true
}

private struct Group {
    let metadata: Object
    var handlers: [Handler]
}

private struct HookState {
    var groups: [String: [Group]] = [:]
    var extra: Object = [:]
    var command: String?
    var hasHooks: Bool
    let flat: Bool

    init(_ json: Object, host: Host) throws {
        flat = host == .cursor
        hasHooks = json["hooks"] != nil
        guard let hooks = (json["hooks"] ?? Object()) as? Object else { throw HookError.invalid }
        let disabled = Set(json["paused"] as? [String] ?? [])
        command = json["managedCommand"] as? String
        for (event, value) in hooks {
            guard let rows = value as? [Object] else {
                // Some hosts keep non-event preferences such as disabled hook names under hooks.
                if host.events.contains(event) { throw HookError.invalid }
                extra[event] = value
                continue
            }
            var result: [Group] = []
            for (i, row) in rows.enumerated() {
                var metadata = row
                let handlers: [Object]
                if flat {
                    metadata = [:]
                    handlers = [row]
                } else {
                    guard let items = metadata.removeValue(forKey: "hooks") as? [Object] else {
                        throw HookError.invalid
                    }
                    handlers = items
                }
                result.append(Group(metadata: metadata, handlers: handlers.enumerated().map { index, item in
                    Handler(value: item, enabled: !disabled.contains("\(event):\(i):\(index)"))
                }))
            }
            groups[event] = result
        }
    }

    // Persist the hook subtree only. Host settings can include unrelated credentials.
    func snapshot(includePaused: Bool) -> Object {
        var hooks = extra
        var disabled: [String] = []
        for (event, rows) in groups {
            var values: [Object] = []
            for (i, group) in rows.enumerated() {
                var items: [Object] = []
                for (j, item) in group.handlers.enumerated() {
                    if !item.enabled {
                        disabled.append("\(event):\(i):\(j)")
                        if !includePaused { continue }
                    }
                    items.append(item.value)
                }
                if flat {
                    values += items
                } else if !items.isEmpty || group.handlers.isEmpty {
                    var row = group.metadata
                    row["hooks"] = items
                    values.append(row)
                }
            }
            if !values.isEmpty || rows.isEmpty { hooks[event] = values }
        }
        var result: Object = [:]
        if hasHooks { result["hooks"] = hooks }
        if includePaused {
            result["paused"] = disabled.sorted()
            result["managedCommand"] = command
        }
        return result
    }

    var rows: [(event: String, group: Int, index: Int, item: Handler)] {
        groups.keys.sorted().flatMap { event in
            (groups[event] ?? []).enumerated().flatMap { i, group in
                group.handlers.enumerated().map { j, item in (event, i, j, item) }
            }
        }
    }

    func owns(_ item: Handler) -> Bool {
        command != nil && item.value["command"] as? String == command
    }

    mutating func removeOwned() {
        guard let command else { return }
        for (event, rows) in groups {
            let filtered: [Group] = rows.compactMap { group in
                let items = group.handlers.filter { $0.value["command"] as? String != command }
                if items.isEmpty && !group.handlers.isEmpty { return nil }
                return Group(metadata: group.metadata, handlers: items)
            }
            groups[event] = filtered.isEmpty && !rows.isEmpty ? nil : filtered
        }
        self.command = nil
    }

    mutating func install(_ host: Host, path: String) throws {
        let quoted = path.replacingOccurrences(of: "'", with: "'\\''")
        let invocation = "'\(quoted)' --hook \(host.rawValue)"
        let paused = Set(rows.filter { owns($0.item) && !$0.item.enabled }.map(\.event))
        for row in rows where row.item.enabled && !owns(row.item) {
            guard let existing = row.item.value["command"] as? String else { continue }
            if existing.contains("pushover-notify.mjs") || existing == invocation {
                throw HookError.duplicate
            }
        }
        removeOwned()
        command = invocation
        hasHooks = true
        for event in host.events {
            let timeout = host == .gemini ? 15_000 : (host == .codex && event == "SessionEnd" ? 3 : 15)
            var value: Object = ["command": invocation, "timeout": timeout]
            if !flat { value["type"] = "command" }
            if host == .gemini { value["name"] = "pushover-agent-\(event)" }
            let item = Handler(value: value, enabled: !paused.contains(event))
            groups[event, default: []].append(Group(metadata: [:], handlers: [item]))
        }
    }
}

private extension Host {
    var events: [String] {
        switch self {
        case .codex, .claude, .chatgpt: ["Stop", "SessionEnd", "PermissionRequest"]
        case .cursor: ["afterAgentResponse", "sessionEnd"]
        case .gemini: ["AfterAgent", "SessionEnd", "Notification"]
        }
    }
}

public struct HookStore: Sendable {
    private let home: URL
    private static let lock = NSLock()

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    public func fileURL(for host: Host) -> URL {
        let file: String
        switch host {
        case .codex, .chatgpt: file = ".codex/hooks.json"
        case .claude: file = ".claude/settings.json"
        case .cursor: file = ".cursor/hooks.json"
        case .gemini: file = ".gemini/settings.json"
        }
        return home.appendingPathComponent(file)
    }

    private func historyURL(_ host: Host) -> URL {
        home.appendingPathComponent("Library/Application Support/Pushover Agent/HookStates/\(host.integration.rawValue).json")
    }

    public func list(_ host: Host) throws -> [HookEntry] {
        try Self.lock.withLock {
            let document = try load(host.integration)
            let titles = ["command": "Comando", "http": "HTTP", "mcp_tool": "MCP", "prompt": "Prompt", "agent": "Agente"]
            return document.state.rows.enumerated().map { ordinal, row in
                let managed = document.state.owns(row.item)
                let type = row.item.value["type"] as? String ?? "command"
                let label = titles[type] ?? "Hook"
                return HookEntry(id: "\(host.integration.rawValue):\(row.event):\(row.group):\(row.index)",
                                 host: host.integration, event: row.event,
                                 title: managed ? "Pushover Agent" : "\(label) · \(ordinal + 1)",
                                 isManaged: managed, enabled: row.item.enabled, revision: document.revision)
            }
        }
    }

    public func install(_ host: Host, executable: URL) throws {
        guard executable.isFileURL, executable.path.hasPrefix("/"),
              executable.path.rangeOfCharacter(from: .controlCharacters) == nil,
              FileManager.default.isExecutableFile(atPath: executable.path) else { throw HookError.executable }
        try edit(host) { state, _ in try state.install(host.integration, path: executable.path) }
    }

    public func remove(_ host: Host) throws {
        try edit(host) { state, _ in state.removeOwned() }
    }

    public func setEnabled(_ entry: HookEntry, enabled: Bool) throws {
        try edit(entry.host) { state, document in
            guard entry.revision == document.revision, let row = state.rows.first(where: {
                entry.id == "\(entry.host.rawValue):\($0.event):\($0.group):\($0.index)"
            }) else { throw HookError.conflict }
            state.groups[row.event]?[row.group].handlers[row.index].enabled = enabled
        }
    }

    public func hasBackup(_ host: Host) -> Bool {
        FileManager.default.fileExists(atPath: historyURL(host).path)
    }

    public func restore(_ host: Host) throws {
        try edit(host) { state, document in
            guard let previous = document.previous else { throw HookError.noBackup }
            state = previous
        }
    }

    private struct Document {
        var root: Object
        let state: HookState
        let previous: HookState?
        let source: Data?
        let journal: Data?
        var revision: Int {
            var hash = Hasher()
            hash.combine(source)
            hash.combine(journal)
            return hash.finalize()
        }
    }

    private func load(_ host: Host) throws -> Document {
        let data = try contents(fileURL(for: host))
        let journal = try contents(historyURL(host))
        let root = try parse(data)
        var visible: Object = [:]
        visible["hooks"] = root["hooks"]
        var state = try HookState(visible, host: host)
        var previous: HookState?
        if let journal {
            let history = try parse(journal)
            guard let current = history["current"] as? Object, let old = history["previous"] as? Object
            else { throw HookError.invalid }
            let saved = try HookState(current, host: host)
            if NSDictionary(dictionary: saved.snapshot(includePaused: false)).isEqual(to: visible) {
                state = saved
                previous = try HookState(old, host: host)
            } else {
                // Do not replay an outdated backup over commands edited by another application.
                guard !saved.rows.contains(where: { !$0.item.enabled }) else { throw HookError.conflict }
                state.command = saved.command
            }
        }
        return Document(root: root, state: state, previous: previous, source: data, journal: journal)
    }

    private func edit(_ requested: Host, mutate: (inout HookState, Document) throws -> Void) throws {
        try Self.lock.withLock {
            let host = requested.integration
            let document = try load(host)
            var state = document.state
            try mutate(&state, document)
            let before = document.state.snapshot(includePaused: true)
            let after = state.snapshot(includePaused: true)
            guard !NSDictionary(dictionary: before).isEqual(to: after) else { return }

            var root = document.root
            root["hooks"] = state.snapshot(includePaused: false)["hooks"]
            if host == .cursor && root["version"] == nil { root["version"] = 1 }
            let settings = try encode(root)
            let history = try encode(["previous": before, "current": after])
            let sourceURL = fileURL(for: host), journalURL = historyURL(host)
            guard try contents(journalURL) == document.journal else { throw HookError.conflict }
            try write(history, to: journalURL)
            do {
                guard try contents(sourceURL) == document.source else { throw HookError.conflict }
                try write(settings, to: sourceURL)
            } catch {
                if let old = document.journal { try write(old, to: journalURL) }
                else { try FileManager.default.removeItem(at: journalURL) }
                throw error
            }
        }
    }

    private func parse(_ data: Data?) throws -> Object {
        guard let data else { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? Object else { throw HookError.invalid }
        return object
    }

    private func encode(_ object: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    private func contents(_ url: URL) throws -> Data? {
        let manager = FileManager.default
        if (try? manager.destinationOfSymbolicLink(atPath: url.path)) != nil { throw HookError.unsafeFile }
        guard manager.fileExists(atPath: url.path) else { return nil }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw HookError.unsafeFile }
        return try Data(contentsOf: url)
    }

    private func write(_ data: Data, to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temp = folder.appendingPathComponent(".pushover-\(UUID().uuidString)")
        guard manager.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        defer { try? manager.removeItem(at: temp) }
        if manager.fileExists(atPath: url.path) {
            _ = try manager.replaceItemAt(url, withItemAt: temp, options: .usingNewMetadataOnly)
        } else {
            try manager.moveItem(at: temp, to: url)
        }
    }
}
