import PushoverCore
import SwiftUI

typealias Host = PushoverCore.Host
let notifier = Notifier(markerDirectory: FileManager.default.temporaryDirectory
    .appendingPathComponent("pushover-agent-\(getuid())"))

struct AppIssue: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

func requireInstalledApp() throws -> URL {
    let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath()
    let parent = bundle.deletingLastPathComponent().path
    let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
    guard ["/Applications", userApps].contains(parent), bundle.lastPathComponent == "Pushover Agent.app",
          let executable = Bundle.main.executableURL else {
        throw AppIssue("Mova Pushover Agent.app para Aplicativos e abra-o de lá para continuar.")
    }
    return executable
}

func configureUpdates(_ enabled: Bool) throws {
    let job = UpdateJob(executable: try requireInstalledApp())
    if enabled {
        guard try PluginManager().list(.codex).contains(where: { $0.id == "pushover-agent@personal" && $0.enabled })
        else { throw AppIssue("Instale e ative o plugin do catálogo personal antes de agendar.") }
    }
    try job.setEnabled(enabled)
}

@main
enum Entry {
    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--hook" {
            guard args.count == 2, let host = Host(rawValue: args[1]) else { exit(1) }
            Task.detached {
                let input = FileHandle.standardInput.readData(ofLength: 4_194_305)
                let result = await HookRunner(notifier: notifier).handle(host, input: input,
                    preferences: { try PreferenceStore().load() },
                    keys: { try Keychain.read(interactive: false) })
                FileHandle.standardOutput.write(Data(result.response.utf8))
                exit(result.exitCode)
            }
            dispatchMain()
        }
        do {
            #if DEBUG
            if args.first == "--render-previews", args.count == 2 {
                try renderPreviews(at: URL(fileURLWithPath: args[1]))
                return
            }
            #endif
            if args == ["--enable-updates"] { try configureUpdates(true); return }
            if args == ["--update-plugins"] { try PluginManager().updateCodex(); return }
            if args == ["--plugin-status"] {
                for plugin in try PluginManager().list(.codex) {
                    print(plugin.id, plugin.version, plugin.enabled ? "enabled" : "disabled")
                }
                return
            }
            AgentApp.run()
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}

/// An explicit window lifetime keeps the private server independent of SwiftUI
/// scene restoration. There is exactly one window and one status item.
@MainActor final class AgentApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = AppModel()
    private var window: NSWindow!
    private var item: NSStatusItem?
    private var activity: NSObjectProtocol?

    static func run() {
        let app = NSApplication.shared
        let delegate = AgentApp()
        app.setActivationPolicy(isMenuLaunch ? .accessory : .regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private static var isMenuLaunch: Bool {
        CommandLine.arguments.contains("--share-in-menu") || CommandLine.arguments.contains("--check-window")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let main = NSMenu()
        let appMenu = NSMenu()
        main.addItem(withTitle: "Pushover Agent", action: nil, keyEquivalent: "").submenu = appMenu
        appMenu.addItem(withTitle: "Sair do Pushover Agent", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Editar")
        main.addItem(withTitle: "Editar", action: nil, keyEquivalent: "").submenu = edit
        for (name, command, key) in [("Desfazer", "undo:", "z"), ("Recortar", "cut:", "x"),
                                     ("Copiar", "copy:", "c"), ("Colar", "paste:", "v"),
                                     ("Selecionar tudo", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: Selector(command), keyEquivalent: key)
        }
        let windows = NSMenu(title: "Janela")
        main.addItem(withTitle: "Janela", action: nil, keyEquivalent: "").submenu = windows
        windows.addItem(withTitle: "Fechar", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windows.addItem(withTitle: "Minimizar", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.mainMenu = main
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 714),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Pushover Agent"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: Dashboard(model: model))
        window.contentMinSize = NSSize(width: 850, height: 595)
        window.center()
        model.onSharingChanged = { [weak self] sharing in self?.updateMenu(sharing) }
        if !CommandLine.arguments.contains("--share-in-menu") { window.makeKeyAndOrderFront(nil) }
        #if DEBUG
        if CommandLine.arguments.contains("--check-window") {
            checkWindowClosure(model, window: window) { self.item?.isVisible == true }
            return
        }
        #endif
        Task {
            await model.start()
            if Self.isMenuLaunch && !model.status.sharing { showWindow() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWindow() }
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard item != nil else { return true }
        sender.orderOut(nil)
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { item == nil }

    private func updateMenu(_ sharing: Bool) {
        if !sharing {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            NSApp.setActivationPolicy(.regular)
            if !window.isVisible { showWindow() }
            return
        }
        guard item == nil else { return }
        NSApp.setActivationPolicy(.accessory)
        activity = ProcessInfo.processInfo.beginActivity(options: [.automaticTerminationDisabled],
                                                         reason: "Compartilhando o instalador pela Tailnet")
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "bell.badge.fill", accessibilityDescription: "Pushover Agent")
        status.button?.toolTip = "Pushover Agent · Link privado ativo"
        let menu = NSMenu()
        menu.addItem(withTitle: "Pushover Agent · Link privado ativo", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Copiar link", action: #selector(copyLink), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Abrir Pushover Agent", action: #selector(showWindow), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Encerrar compartilhamento", action: #selector(stopSharing), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Sair do Pushover Agent", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
        item = status
    }

    @objc private func copyLink() {
        guard let url = model.status.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    @objc private func showWindow() {
        model.page = .tailnet
        NSApp.setActivationPolicy(item == nil ? .regular : .accessory)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func stopSharing() {
        Task { await model.setSharing(false) }
    }
}
