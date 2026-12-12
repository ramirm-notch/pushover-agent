import AppKit
import CryptoKit
import Foundation
import Network

public struct TailnetStatus: Sendable {
    public let available: Bool
    public let sharing: Bool
    public let message: String
    public let url: URL?
    public let sha256: String?

    public init(available: Bool = false, sharing: Bool = false, message: String = "Verificando o Tailscale…",
                url: URL? = nil, sha256: String? = nil) {
        self.available = available
        self.sharing = sharing
        self.message = message
        self.url = url
        self.sha256 = sha256
    }
}

private struct TailnetError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
    static let unavailable = TailnetError("Não foi possível consultar o Tailscale. Abra o aplicativo e conecte este Mac.")
    static let setup = TailnetError("Não foi possível iniciar o Tailscale Serve. Confira o MagicDNS, o HTTPS e as permissões da rede.")
    static let invalidApp = TailnetError("Abra o Pushover Agent.app instalado em Aplicativos para compartilhar o instalador.")
    static let unexpectedFiles = TailnetError("O pacote contém arquivos inesperados. Reinstale o app antes de compartilhá-lo.")
}

protocol TailnetLease: AnyObject {
    var isRunning: Bool { get }
    func terminate()
}

protocol TailnetRunning {
    func read(_ arguments: [String]) throws -> Data
    func launch(_ arguments: [String]) throws -> TailnetLease
}

extension Process: TailnetLease {}

private struct TailnetCLI: TailnetRunning {
    let executable: String

    static func detect() -> Self? {
        let paths = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale",
                     "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"]
        return paths.first(where: FileManager.default.isExecutableFile).map(Self.init)
    }

    private func process(_ arguments: [String]) -> Process {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "TAILSCALE_BE_CLI": "1"]
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        return task
    }

    func read(_ arguments: [String]) throws -> Data {
        let task = process(arguments)
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { [weak task] in
            if let task, task.isRunning { task.terminate() }
        }
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw TailnetError.unavailable }
        return data
    }

    func launch(_ arguments: [String]) throws -> TailnetLease {
        let task = process(arguments)
        try task.run()
        return task
    }
}

// Serve keeps a foreground configuration only for the lifetime of its CLI session.
// Never use global "off" or "reset" operations, even during error recovery.
private final class Share {
    let lease: TailnetLease
    let server: InstallerServer
    let url: URL
    private var observer: NSObjectProtocol?

    init(lease: TailnetLease, server: InstallerServer, url: URL) {
        self.lease = lease
        self.server = server
        self.url = url
        observer = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                           object: nil, queue: nil) { [weak self] _ in self?.close() }
    }

    func close() {
        server.stop()
        if lease.isRunning { lease.terminate() }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        close()
    }
}

public actor TailnetService {
    private static let port = "18443"
    private let runner: TailnetRunning?
    private var current: Share?

    public init() { runner = TailnetCLI.detect() }
    init(runner: TailnetRunning?) { self.runner = runner }

    public func status() -> TailnetStatus {
        do {
            let (url, _) = try inspect()
            if let current {
                guard current.lease.isRunning, current.url == url else { throw TailnetError.setup }
                return TailnetStatus(available: true, sharing: true, message: "O link continua ativo ao fechar a janela.",
                                     url: url, sha256: current.server.checksum)
            }
            return TailnetStatus(available: true, message: "Tailscale conectado. Compartilhe com dispositivos autorizados da sua rede.")
        } catch {
            current = nil
            return TailnetStatus(message: error.localizedDescription)
        }
    }

    public func start(appURL: URL) throws -> TailnetStatus {
        if current != nil { return status() }
        let (url, cli) = try inspect()
        let archive = try Self.package(appURL)
        let server = try InstallerServer(archive: archive)
        do {
            let proxy = try server.start()
            let lease = try cli.launch(["serve", "--https=\(Self.port)", proxy])
            let share = Share(lease: lease, server: server, url: url)
            let deadline = Date().addingTimeInterval(8)
            while lease.isRunning && Date() < deadline {
                let config = try configuration(cli)
                if config.owns(url: url, proxy: proxy) {
                    current = share
                    return TailnetStatus(available: true, sharing: true, message: "O link continua ativo ao fechar a janela.",
                                         url: url, sha256: server.checksum)
                }
                Thread.sleep(forTimeInterval: 0.15)
            }
            throw TailnetError.setup
        } catch {
            server.stop()
            throw TailnetError.setup
        }
    }

    public func stop() throws -> TailnetStatus {
        current = nil
        return TailnetStatus(available: runner != nil, message: "Compartilhamento encerrado.")
    }

    private func inspect() throws -> (URL, TailnetRunning) {
        guard let runner else { throw TailnetError("Instale o Tailscale neste Mac para gerar um link privado.") }
        let identity: Identity
        let config: ServeConfig
        do {
            identity = try JSONDecoder().decode(Identity.self, from: runner.read(["status", "--json", "--peers=false"]))
            guard identity.BackendState == "Running" else { throw TailnetError.unavailable }
            config = try configuration(runner)
        } catch {
            throw TailnetError.unavailable
        }
        var name = identity.peer?.DNSName?.lowercased() ?? ""
        if name.hasSuffix(".") { name.removeLast() }
        guard name.hasSuffix(".ts.net"), name.utf8.count <= 253,
              name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  $0.range(of: #"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$"#, options: .regularExpression) != nil
              }), let url = URL(string: "https://\(name):\(Self.port)/pushover/") else {
            throw TailnetError("Verifique se o MagicDNS e o HTTPS estão ativos no Tailscale.")
        }
        if let current {
            guard config.owns(url: url, proxy: current.server.proxy) else { throw TailnetError.setup }
        } else if config.uses(port: Self.port) {
            throw TailnetError("A porta \(Self.port) já está em uso no Tailscale. Nenhuma rota foi alterada.")
        }
        return (url, runner)
    }

    private func configuration(_ cli: TailnetRunning) throws -> ServeConfig {
        let data = try cli.read(["serve", "status", "--json"])
        return try JSONDecoder().decode(ServeConfig?.self, from: data) ?? ServeConfig()
    }

    private struct Identity: Decodable {
        struct Peer: Decodable { let DNSName: String? }
        var BackendState: String
        var peer: Peer?
        enum CodingKeys: String, CodingKey { case BackendState, peer = "Self" }
    }

    private struct ServeConfig: Decodable {
        struct TCPHandler: Decodable { var HTTPS: Bool? }
        struct Handler: Decodable { var Proxy: String? }
        struct Site: Decodable { var Handlers: [String: Handler]? }
        var TCP: [String: TCPHandler]?
        var Web: [String: Site]?
        var AllowFunnel: [String: Bool]?
        var Foreground: [String: ServeConfig]?
        var Services: [String: ServeConfig]?

        func uses(port: String) -> Bool {
            TCP?[port] != nil || Web?.keys.contains { $0.hasSuffix(":\(port)") } == true
                || AllowFunnel?.contains { $0.key.hasSuffix(":\(port)") && $0.value } == true
                || Foreground?.values.contains { $0.uses(port: port) } == true
                || Services?.values.contains { $0.uses(port: port) } == true
        }

        func owns(url: URL, proxy: String) -> Bool {
            guard let host = url.host, let port = url.port else { return false }
            let address = "\(host):\(port)"
            guard AllowFunnel?[address] != true else { return false }
            return Foreground?.values.contains {
                $0.AllowFunnel?[address] != true && $0.TCP?[String(port)]?.HTTPS == true
                    && $0.Web?[address]?.Handlers?["/"]?.Proxy == proxy
            } == true
        }
    }

    private static func package(_ app: URL) throws -> Data {
        let files = FileManager.default
        let contents = app.appendingPathComponent("Contents")
        guard app.isFileURL, app.lastPathComponent == "Pushover Agent.app",
              try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
              info["CFBundleIdentifier"] as? String == "com.ramirm-notch.PushoverAgent",
              info["CFBundleExecutable"] as? String == "PushoverAgent",
              files.fileExists(atPath: contents.appendingPathComponent("MacOS/PushoverAgent").path),
              let entries = files.enumerator(atPath: app.path) else {
            throw TailnetError.invalidApp
        }
        let directories = ["Contents", "Contents/MacOS", "Contents/_CodeSignature", "Contents/Resources"]
        let permitted = ["Contents/Info.plist", "Contents/MacOS/PushoverAgent",
                         "Contents/_CodeSignature/CodeResources", "Contents/Resources/AppIcon.icns"]
        var names: [String] = []
        for case let name as String in entries {
            let type = entries.fileAttributes?[.type] as? FileAttributeType
            if type == .typeDirectory, directories.contains(name) { continue }
            guard type == .typeRegular, permitted.contains(name) else { throw TailnetError.unexpectedFiles }
            names.append(app.lastPathComponent + "/" + name)
        }
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let archive = directory.appendingPathComponent("Pushover-Agent-Mac.zip")
        let task = Process()
        // Enumerate only the validated files. Exclude Unix access time and uid/gid
        // so merely running the app cannot change the advertised checksum.
        task.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        task.currentDirectoryURL = app.deletingLastPathComponent()
        task.environment = ["PATH": "/usr/bin:/bin", "TZ": "UTC"]
        task.arguments = ["-q", "-X", "-y", "-MM", archive.path] + names.sorted()
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw TailnetError("Não foi possível compactar o aplicativo.") }
        return try Data(contentsOf: archive)
    }
}

// The macOS Tailscale app can proxy HTTP but cannot serve directories. Keep the
// ZIP in memory and accept only two fixed targets, never a requested file path.
private final class InstallerServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "PushoverAgent.installer")
    private let archive: Data
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var stopped = false
    let checksum: String
    private(set) var proxy = ""

    init(archive: Data) throws {
        self.archive = archive
        checksum = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        let tcp = NWParameters.tcp
        tcp.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        tcp.requiredInterfaceType = .loopback
        listener = try NWListener(using: tcp)
    }

    func start() throws -> String {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, !self.stopped, self.connections.count < 12 else { connection.cancel(); return }
            let id = ObjectIdentifier(connection)
            self.connections[id] = connection
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .cancelled, .failed: self?.connections[id] = nil
                default: break
                }
            }
            connection.start(queue: self.queue)
            self.queue.asyncAfter(deadline: .now() + 60) { [weak connection] in connection?.cancel() }
            self.receive(connection, prefix: Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 3) == .success, let port = listener.port else { throw TailnetError.setup }
        proxy = "http://127.0.0.1:\(port.rawValue)"
        return proxy
    }

    func stop() {
        queue.sync {
            stopped = true
            listener.cancel()
            connections.values.forEach { $0.cancel() }
            connections.removeAll()
        }
    }

    private func receive(_ connection: NWConnection, prefix: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            guard let self, let data, error == nil, prefix.count + data.count <= 16384 else {
                connection.cancel()
                return
            }
            let bytes = prefix + data
            guard let end = bytes.range(of: Data("\r\n\r\n".utf8)) else {
                if complete { connection.cancel() } else { self.receive(connection, prefix: bytes) }
                return
            }
            let line = String(decoding: bytes[..<end.lowerBound], as: UTF8.self).prefix { $0 != "\r\n" }
            let request = line.split(separator: " ")
            guard request.count == 3, request[0] == "GET" || request[0] == "HEAD" else {
                connection.cancel()
                return
            }
            var status = "200 OK"
            var contentType = "text/html; charset=utf-8"
            let body: Data
            switch request[1] {
            case "/pushover/", "/pushover":
                body = Data(self.page.utf8)
            case "/pushover/Pushover-Agent-Mac.zip":
                body = self.archive
                contentType = "application/zip\r\nContent-Disposition: attachment; filename=\"Pushover-Agent-Mac.zip\""
            default:
                status = "404 Not Found"
                body = Data()
            }
            let headers = [
                "HTTP/1.1 \(status)", "Content-Type: \(contentType)", "Content-Length: \(body.count)",
                "Connection: close", "Cache-Control: no-store", "X-Content-Type-Options: nosniff",
                "Referrer-Policy: no-referrer",
                "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'", "", ""
            ].joined(separator: "\r\n")
            var response = Data(headers.utf8)
            if request[0] == "GET" { response.append(body) }
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private var page: String {
        """
        <!doctype html><html lang="pt-BR"><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Instalar Pushover Agent</title>
        <style>
        body{margin:0 auto;padding:8vh 6vw;max-width:610px;background:#f4f7fa;color:#132b45;font:18px/1.55 system-ui}
        h1{line-height:1.1;margin:.4em 0}small{font-weight:650;color:#006954}li{margin-bottom:.8em}
        a{color:#006954;font-weight:600}
        a[download]{display:inline-block;background:#006954;color:white;border-radius:12px;padding:.8em 1.2em;text-decoration:none}
        details{margin:1.5em 0;border-top:1px solid #cbd9df;padding-top:1em;font-size:16px}
        summary{cursor:pointer;font-weight:600}li code{display:inline;padding:.25em}
        code{display:block;font-size:14px;overflow-wrap:anywhere;padding:1em;background:white;border-radius:10px}
        </style><main><small>REDE PRIVADA · macOS 14+</small><h1>Pushover Agent</h1>
        <p>Receba no celular avisos quando o Codex pedir uma resposta ou encerrar uma sessão.
        O app também funciona com Claude Code, Cursor e Gemini CLI.</p>
        <a href="/pushover/Pushover-Agent-Mac.zip" download>Baixar para Mac</a>
        <ol><li>Confira o SHA-256 do arquivo com quem compartilhou o link.</li>
        <li>Descompacte o arquivo e mova <b>Pushover Agent</b> para <b>Aplicativos</b>.</li>
        <li>O app usa assinatura local (ad hoc). Se o Gatekeeper bloquear a abertura,
        interrompa a instalação e peça uma versão notarizada.</li>
        <li>Abra o app, configure o Pushover neste Mac e confirme a instalação local.</li>
        <li>Em <b>Configurações → Hooks</b> do Codex, revise <b>Stop</b> e <b>SessionEnd</b>.
        Inicie uma nova conversa.</li></ol>
        <small>SHA-256 DO ZIP</small><code>\(checksum)</code>
        <p>O link funciona enquanto o Mac de origem estiver compartilhando na sua rede Tailscale.</p>
        <details><summary>Outras plataformas · Plugin para o Codex CLI</summary>
        <p>O plugin anterior é uma alternativa ao app para Mac. Requer Git, Codex CLI e Node.js 18 ou superior.
        Mantenha apenas uma integração ativa para evitar alertas repetidos.</p>
        <ol><li>Baixe <b>install.mjs</b> e <b>SHA256SUMS</b> da
        <a href="https://github.com/ramirm-notch/pushover-agent/releases/tag/v0.3.0" rel="noreferrer">versão 0.3.0 no GitHub</a>.</li>
        <li>Compare o SHA-256 de <b>install.mjs</b> com o valor em <b>SHA256SUMS</b>. Só prossiga se forem iguais.</li>
        <li>Na pasta dos arquivos, execute <code>node install.mjs install</code> e revise os hooks no Codex.</li>
        <li>Para atualizar manualmente, execute <code>node install.mjs update</code>.</li></ol></details>
        </main></html>
        """
    }
}
