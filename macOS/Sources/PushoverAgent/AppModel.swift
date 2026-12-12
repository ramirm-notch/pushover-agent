import SwiftUI
import PushoverCore

enum Page: Hashable {
    case overview, host(Host), credentials, updates, tailnet
}

@MainActor
final class AppModel: ObservableObject {
    @Published var page: Page = .overview
    @Published var preferences = Preferences()
    @Published var settingsError: String?
    @Published var keys = LocalKeys()
    @Published var loadedKeys = false
    @Published var hookLists: [Host: [HookEntry]] = [:]
    @Published var hookErrors: [Host: String] = [:]
    @Published var pluginLists: [Host: [PluginEntry]] = [:]
    @Published var pluginErrors: [Host: String] = [:]
    @Published var backup: Set<Host> = []
    var onSharingChanged: ((Bool) -> Void)?
    @Published var status = TailnetStatus() {
        didSet {
            if oldValue.sharing != status.sharing { onSharingChanged?(status.sharing) }
        }
    }
    @Published var scheduled = false
    @Published var nativeSchedule = false
    @Published var busy = false
    @Published var error: String?
    @Published var notice: String?
    @Published var confirmation: Confirmation?
    struct Confirmation: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let button: String
        let action: () -> Void
    }
    let hosts: [Host] = [.codex, .claude, .cursor, .gemini]
    let hookStore: HookStore
    private let store = PreferenceStore()
    private let share = TailnetService()
    private var started = false
    private var monitor: Task<Void, Never>?

    init(hookStore: HookStore = HookStore()) {
        self.hookStore = hookStore
    }

    func start() async {
        guard !started else { return }
        started = true
        let inMenu = CommandLine.arguments.contains("--share-in-menu")
        let sharing = inMenu || CommandLine.arguments.contains("--share-on-launch")
        if sharing { page = .tailnet }
        do { preferences = try store.load() }
        catch { settingsError = "Não foi possível ler alerts.json. Corrija o arquivo e reabra o app." }
        if sharing { await setSharing(true) } else { status = await share.status() }
        await reload()
    }

    func setSharing(_ value: Bool) async {
        busy = true
        monitor?.cancel()
        monitor = nil
        defer { busy = false }
        do {
            if value {
                _ = try requireInstalledApp()
                status = try await share.start(appURL: Bundle.main.bundleURL)
                // This task belongs to the app, independent of a window's lifetime.
                monitor = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(30)) } catch { return }
                        guard let self, self.status.sharing else { return }
                        if self.busy { continue }
                        let state = await self.share.status()
                        if !Task.isCancelled { self.status = state }
                    }
                }
            } else {
                status = try await share.stop()
            }
        } catch {
            status = await share.status()
            self.error = error.localizedDescription
        }
    }

    func reload() async {
        busy = true
        defer { busy = false }
        let job = UpdateJob(executable: Bundle.main.executableURL!)
        (scheduled, nativeSchedule) = await Task.detached { (job.isEnabled, job.isNative) }.value
        for host in hosts {
            do {
                hookLists[host] = try hookStore.list(host)
                hookErrors[host] = nil
                if hookStore.hasBackup(host) { backup.insert(host) } else { backup.remove(host) }
            } catch {
                hookLists[host] = nil
                hookErrors[host] = error.localizedDescription
            }
        }
        await withTaskGroup(of: (Host, [PluginEntry], String?).self) { group in
            for host in hosts {
                group.addTask {
                    do { return (host, try PluginManager().list(host), nil) }
                    catch { return (host, [], error.localizedDescription) }
                }
            }
            for await (host, plugins, message) in group {
                pluginLists[host] = plugins
                pluginErrors[host] = message
            }
        }
    }

    func refresh() {
        guard !busy else { return }
        busy = true
        Task {
            status = await share.status()
            await reload()
        }
    }

    func native(_ host: Host) -> Bool {
        hookLists[host.integration]?.contains(where: \.isManaged) == true
    }

    func legacy(_ host: Host) -> Bool {
        pluginLists[host.integration]?.contains(where: \.enabled) == true
    }

    func commit(_ edit: (inout Preferences) -> Void) {
        guard settingsError == nil else { return }
        var next = preferences
        edit(&next)
        do { try store.save(next); preferences = next }
        catch { self.error = "O app não conseguiu salvar as preferências neste Mac." }
    }

    func setting<Value>(_ host: Host, _ path: WritableKeyPath<NotificationSettings, Value>) -> Binding<Value> {
        Binding(get: { self.preferences[host][keyPath: path] },
                set: { value in self.commit { $0[host][keyPath: path] = value } })
    }

    func perform(_ message: String, action: @escaping @Sendable () throws -> Void) {
        guard !busy else { return }
        busy = true
        notice = nil
        Task {
            do {
                try await Task.detached(operation: action).value
                notice = message
            } catch { self.error = error.localizedDescription }
            await reload()
        }
    }

    func install(_ host: Host) {
        perform("Hooks instalados. Revise os comandos no \(host.title) e abra uma nova sessão.") { [hookStore] in
            guard try !PluginManager().hasEnabledCopy(host) else {
                throw AppIssue("Desative o plugin anterior para evitar alertas duplicados.")
            }
            try hookStore.install(host, executable: requireInstalledApp())
        }
    }

    func remove(_ host: Host) {
        confirmation = Confirmation(title: "Remover hooks do Pushover?",
            message: "Os outros hooks de \(host.title) serão preservados.", button: "Remover") {
            self.perform("Hooks do Pushover removidos.") { [hookStore = self.hookStore] in try hookStore.remove(host) }
        }
    }

    func restore(_ host: Host) {
        confirmation = Confirmation(title: "Restaurar a versão anterior?",
            message: "O app vai desfazer a última alteração nos hooks de \(host.title).", button: "Restaurar") {
            self.perform("Hooks restaurados.") { [hookStore = self.hookStore] in
                guard try !PluginManager().hasEnabledCopy(host) else {
                    throw AppIssue("Desative o plugin antes de restaurar para evitar alertas duplicados.")
                }
                try hookStore.restore(host)
            }
        }
    }

    func toggle(_ entry: HookEntry) {
        let action = {
            self.perform("Hook atualizado. Revise a alteração no aplicativo de origem.") { [hookStore = self.hookStore] in
                if entry.isManaged, !entry.enabled, try PluginManager().hasEnabledCopy(entry.host) {
                    throw AppIssue("Desative o plugin anterior para evitar alertas duplicados.")
                }
                try hookStore.setEnabled(entry, enabled: !entry.enabled)
            }
        }
        if entry.isManaged { action(); return }
        confirmation = Confirmation(title: "Alterar hook de outro serviço?",
            message: "\(entry.event) · \(entry.title) em \(entry.host.title). O app salva uma cópia antes da alteração.",
            button: entry.enabled ? "Pausar" : "Reativar", action: action)
    }

    func changePlugin(_ plugin: PluginEntry) {
        perform("Plugin atualizado. Revise os hooks no aplicativo de origem.") { [hookStore] in
            if !plugin.enabled, try hookStore.list(plugin.host).contains(where: \.isManaged) {
                throw AppIssue("Remova os hooks nativos antes de ativar o plugin.")
            }
            if !plugin.enabled && plugin.host == .claude {
                let nativeCursor = try hookStore.list(.cursor).contains(where: \.isManaged)
                let cursorPlugin = try PluginManager().hasEnabledCopy(.cursor)
                guard !nativeCursor && !cursorPlugin else {
                    throw AppIssue("O Cursor já usa o Pushover e pode importar o plugin do Claude Code. Verifique essa integração primeiro.")
                }
            }
            try PluginManager().setEnabled(plugin, enabled: !plugin.enabled)
        }
    }
}
