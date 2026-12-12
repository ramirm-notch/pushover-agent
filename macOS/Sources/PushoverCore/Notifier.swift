import CryptoKit
import Foundation

public struct NotificationSettings: Codable, Equatable, Sendable {
    public var questions = true
    public var sessionEnd = true
    public var completions = false
    public var permissions = false
    public var sound = ""
    public var device = ""
    public var priority = 0
    public var urlTemplate = ""
    public var titlePrefix = ""
    public var includeMessage = true

    public init() {}
}

private enum DeliveryError: LocalizedError {
    case invalidInput, missingCredentials, invalidPriority, unsafeStorage, network, rejected(Int)

    var errorDescription: String? {
        switch self {
        case .invalidInput: "O evento recebido não é um objeto JSON válido."
        case .missingCredentials: "Informe o token do aplicativo e a chave do usuário."
        case .invalidPriority: "Use uma prioridade entre -2 e 1."
        case .unsafeStorage: "Não foi possível reservar a notificação em uma pasta privada."
        case .network: "O Pushover não confirmou o recebimento."
        case .rejected(let code): "O Pushover recusou a notificação (HTTP \(code))."
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var escaped: String {
        addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? ""
    }

    func clipped(to limit: Int) -> String {
        guard utf16.count > limit else { return self }
        var result = ""
        var length = 1 // Leave room for the ellipsis.
        for character in self {
            length += character.utf16.count
            if length > limit { break }
            result.append(character)
        }
        return result + "…"
    }

    var asksForInput: Bool {
        let line = suffix(800).split(whereSeparator: \.isNewline).last.map(String.init)?.trimmed ?? ""
        guard !line.isEmpty, !line.hasPrefix(">") else { return false }
        let sentence = line
            .replacingOccurrences(of: #"`[^`]*`"#, with: "…", options: .regularExpression)
            .replacingOccurrences(of: #"^.*[.!?]\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^[\s*_-]+"#, with: "", options: .regularExpression)
        func matches(_ pattern: String) -> Bool {
            sentence.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        if matches(#"^(?:anything else|mais alguma coisa)\s*\?"#)
            || matches(#"^(?:if you (?:want|prefer)|would you like me to|do you want me to|want me to|se (?:quiser|preferir)|quer que eu|gostaria que eu|posso (?:também|ajudar))\b"#) {
            return false
        }
        return matches(#"\?\s*[*_`.)\]]*$"#)
            || matches(#"^(?:(?:please,?|(?:can|could|would) you) (?:choose|confirm|provide|tell me|approve|select|send|reply|answer)|i need (?:your|you to)|waiting for your)(?=\s|[.!?,]|$)"#)
            || matches(#"^(?:preciso (?:da sua|do seu|que você)|aguardo (?:sua|seu)|(?:por favor[,\s]+)?(?:confirme|escolha|informe|envie|responda|autorize))(?=\s|[.!?,]|$)"#)
    }
}

private enum Signal: String {
    case question = "turn-input", sessionEnd = "sessionend", completion = "turn-complete"
    case permission = "permissionrequest", test

    var title: String {
        switch self {
        case .question: "precisa de uma resposta"
        case .sessionEnd: "encerrou a sessão"
        case .completion: "concluiu a tarefa"
        case .permission: "solicitou autorização"
        case .test: "· Teste do Pushover"
        }
    }

    var fallback: String {
        switch self {
        case .question: "Há uma pergunta aguardando sua resposta."
        case .sessionEnd: "A sessão terminou."
        case .completion: "A resposta está pronta."
        case .permission: "Confira a solicitação de autorização no aplicativo."
        case .test: "Esta é uma notificação de teste do Pushover Agent."
        }
    }
}

private struct Hook {
    let host: Host
    let fields: [String: Any]

    func text(_ keys: String...) -> String {
        for key in keys {
            if let value = fields[key] as? String, !value.trimmed.isEmpty { return value.trimmed }
        }
        return ""
    }

    var session: String { text("session_id", "sessionId", "conversation_id") }
    var thread: String { text("thread_id", "threadId", "thread-id") }
    var turn: String { text("turn_id", "turnId", "turn-id", "generation_id") }

    // Only the host's current response is eligible. Never copy prompts, tool input or transcript files.
    var finalMessage: String {
        switch host.integration {
        case .gemini: text("prompt_response")
        case .cursor: text("text")
        default: text("last_assistant_message", "last-assistant-message")
        }
    }

    func signal(for settings: NotificationSettings) -> Signal? {
        let event = text("hook_event_name", "hookEventName", "type").lowercased()
        switch (host.integration, event) {
        case (_, "sessionend"):
            return settings.sessionEnd ? .sessionEnd : nil
        case (.codex, "permissionrequest"), (.claude, "permissionrequest"):
            return settings.permissions ? .permission : nil
        case (.gemini, "notification"):
            return settings.permissions && text("notification_type") == "ToolPermission" ? .permission : nil
        case (.codex, "stop"), (.codex, "agent-turn-complete"), (.claude, "stop"),
             (.gemini, "afteragent"), (.cursor, "afteragentresponse"):
            guard fields["stop_hook_active"] as? Bool != true else { return nil }
            if finalMessage.asksForInput { return settings.questions ? .question : nil }
            return settings.completions ? .completion : nil
        default: return nil
        }
    }

    func markerName(for signal: Signal) throws -> String? {
        let id = session.isEmpty ? thread : session
        guard !id.isEmpty else { return nil }
        // Codex uses the same key as the CLI, including legacy agent-turn-complete events.
        var key: [Any] = host.integration == .codex ? [] : [host.rawValue]
        key += [id, signal.rawValue]
        if signal != .sessionEnd {
            let fallback = text("timestamp", "request_id")
            key.append(turn.isEmpty ? (fallback.isEmpty ? finalMessage : fallback) : turn)
        }
        if signal == .permission {
            let request = text("tool_use_id", "request_id")
            if request.isEmpty {
                key.append([text("tool_name"), fields["tool_input"] ?? fields["details"] ?? NSNull()] as [Any])
            } else {
                key.append(request)
            }
        }
        let data = try JSONSerialization.data(withJSONObject: key, options: [.sortedKeys, .withoutEscapingSlashes])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func conversationURL(_ template: String) -> String? {
        var value = text("conversation_url", "conversationUrl", "share_url", "shareUrl", "web_url")
        if value.isEmpty {
            value = template.trimmed
            let identifiers = ["host": host.title, "session_id": session, "thread_id": thread, "turn_id": turn]
            for (key, id) in identifiers where value.contains("{\(key)}") {
                guard !id.isEmpty else { return nil }
                value = value.replacingOccurrences(of: "{\(key)}", with: id.escaped)
            }
            let codexID = thread.isEmpty ? session : thread
            if value.isEmpty && host.integration == .codex && !codexID.isEmpty {
                value = "codex://threads/" + codexID.escaped
            }
        }
        guard value.utf16.count <= 512, value.range(of: #"[\s{}\\]"#, options: .regularExpression) == nil,
              let url = URL(string: value, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), url.host?.isEmpty == false,
              ["https", "http", "codex"].contains(scheme), url.user == nil, url.password == nil else { return nil }
        if scheme == "codex" && (url.host != "threads" || host.integration != .codex) { return nil }
        return value
    }

    func content(for signal: Signal, settings: NotificationSettings) -> [String: String] {
        var title = [settings.titlePrefix.trimmed, host.title, signal.title].filter { !$0.isEmpty }.joined(separator: " ")
        var message = signal.fallback
        var suffix = ""
        var result: [String: String] = [:]
        if signal != .test && settings.includeMessage {
            let root = (fields["workspace_roots"] as? [String])?.first ?? ""
            let project = ((text("cwd").isEmpty ? root : text("cwd")) as NSString).lastPathComponent
            if !project.isEmpty { title += " — " + project }
            if (signal == .question || signal == .completion) && !finalMessage.isEmpty { message = finalMessage }
            if let link = conversationURL(settings.urlTemplate) {
                result["url"] = link
                result["url_title"] = "Abrir conversa"
                suffix = "\n\nAbrir conversa: " + link
            }
        }
        result["title"] = title.clipped(to: 250)
        result["message"] = message.clipped(to: 1024 - suffix.utf16.count) + suffix
        return result
    }
}

private struct Claim {
    let name: String
    let directory: URL

    func acquire() throws -> Bool {
        // mkdir applies the private mode at creation, even when concurrent hook processes race.
        guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST else { throw DeliveryError.unsafeStorage }
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw DeliveryError.unsafeStorage }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw DeliveryError.unsafeStorage
        }
        let fd = openat(dir, name, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        if fd < 0 {
            if errno == EEXIST { return false }
            throw DeliveryError.unsafeStorage
        }
        close(fd)
        return true
    }

    func release() {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct Notifier: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Int, Data)
    private let markerDirectory: URL
    private let transport: Transport

    public init(markerDirectory: URL) {
        self.init(markerDirectory: markerDirectory) { request in
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForResource = request.timeoutInterval
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            let (body, response) = try await session.data(for: request, delegate: NoRedirect())
            guard let response = response as? HTTPURLResponse else { throw DeliveryError.network }
            return (response.statusCode, body)
        }
    }

    init(markerDirectory: URL, transport: @escaping Transport) {
        self.markerDirectory = markerDirectory
        self.transport = transport
    }

    @discardableResult
    public func notify(host: Host, input: Data, settings: NotificationSettings, token: String, userKey: String) async throws -> Bool {
        try await handle(host: host, input: input, settings: settings) { (userKey, token) }
    }

    fileprivate func handle(host: Host, input: Data, settings: NotificationSettings,
                            credentials: () throws -> (userKey: String, token: String)) async throws -> Bool {
        guard let fields = try? JSONSerialization.jsonObject(with: input) as? [String: Any] else {
            throw DeliveryError.invalidInput
        }
        let hook = Hook(host: host, fields: fields)
        guard let signal = hook.signal(for: settings) else { return false }
        let pair = try credentials()
        return try await deliver(hook, signal: signal, settings: settings, token: pair.token, userKey: pair.userKey)
    }

    public func sendTest(host: Host, settings: NotificationSettings, token: String, userKey: String) async throws {
        _ = try await deliver(Hook(host: host, fields: [:]), signal: .test, settings: settings, token: token, userKey: userKey)
    }

    private func deliver(_ hook: Hook, signal: Signal, settings: NotificationSettings,
                         token: String, userKey: String) async throws -> Bool {
        guard !token.trimmed.isEmpty, !userKey.trimmed.isEmpty else { throw DeliveryError.missingCredentials }
        guard (-2...1).contains(settings.priority) else { throw DeliveryError.invalidPriority }
        var form = hook.content(for: signal, settings: settings)
        form["token"] = token.trimmed
        form["user"] = userKey.trimmed
        form["priority"] = String(settings.priority)
        if !settings.device.trimmed.isEmpty { form["device"] = settings.device.trimmed }
        if !settings.sound.trimmed.isEmpty { form["sound"] = settings.sound.trimmed }
        var request = URLRequest(url: URL(string: "https://api.pushover.net/1/messages.json")!)
        request.httpMethod = "POST"
        request.timeoutInterval = signal == .sessionEnd ? 2 : 8
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form.map { "\($0.key)=\($0.value.escaped)" }.joined(separator: "&").utf8)

        let claim = try hook.markerName(for: signal).map { Claim(name: $0, directory: markerDirectory) }
        if let claim, try !claim.acquire() { return false }

        let result: (Int, Data)
        do { result = try await transport(request) } catch { throw DeliveryError.network }
        let (http, body) = result
        let response = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let status = response?["status"] as? Int
        // A timeout or a lost response does not prove that Pushover missed the request.
        if (400..<500).contains(http) || (http == 200 && status == 0) {
            claim?.release()
            throw DeliveryError.rejected(http)
        }
        guard http == 200, status == 1 else { throw DeliveryError.network }
        return true
    }
}

/// Keep event parsing and filtering ahead of Keychain access. The normal path for
/// tool activity should perform no network request or credential lookup.
public struct HookRunner {
    private let notifier: Notifier
    private let env: [String: String]

    public init(notifier: Notifier, env: [String: String] = ProcessInfo.processInfo.environment) {
        self.notifier = notifier
        self.env = env
    }

    public func handle(_ host: Host, input: Data, preferences: () throws -> Preferences, keys: () throws -> LocalKeys)
        async -> (response: String, exitCode: Int32) {
        let response = host == .gemini ? "{}\n" : ""
        do {
            let saved = try preferences()
            guard saved.isActive(host) else { return (response, 0) }
            _ = try await notifier.handle(host: host, input: input, settings: saved[host]) {
                try keys().resolve(host, env: env)
            }
            return (response, 0)
        } catch {
            return (response, env["PUSHOVER_FAIL_HARD"] == "1" ? 1 : 0)
        }
    }
}
