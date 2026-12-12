#if DEBUG
import SwiftUI
import PushoverCore

// Render the real SwiftUI hierarchy with synthetic state. No lifecycle tasks,
// Keychain access, live network or installed profile queries.
@MainActor func renderPreviews(at directory: URL) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.appearance = NSAppearance(named: .aqua)
    let fs = FileManager.default
    let home = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fs.removeItem(at: home) }
    try fs.createDirectory(at: directory, withIntermediateDirectories: true)
    let model = AppModel(hookStore: HookStore(home: home))
    model.loadedKeys = true
    for host in model.hosts { model.pluginLists[host] = [] }
    model.status = TailnetStatus(available: true, sharing: true, message: "Link privado ativo enquanto o app estiver aberto.",
                                 url: URL(string: "https://mac.rede-exemplo.ts.net:18443/pushover/"),
                                 sha256: String(repeating: "a1b206f4", count: 8))
    let rect = NSRect(x: 0, y: 0, width: 970, height: 730)
    let pages: [(String, Page)] = [("tailnet", .tailnet), ("chaves", .credentials), ("instalar", .host(.codex)),
                                   ("alertas", .host(.codex)), ("integracoes", .overview)]
    for (name, page) in pages {
        if name == "alertas" {
            try model.hookStore.install(.codex, executable: Bundle.main.executableURL!)
            model.hookLists[.codex] = try model.hookStore.list(.codex)
        }
        model.page = page
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let view = NSHostingView(rootView: Dashboard(model: model).frame(width: rect.width, height: rect.height)
            .environment(\.controlActiveState, .key))
        window.contentView = view
        window.backgroundColor = .windowBackgroundColor
        window.setContentSize(rect.size)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else { throw AppIssue("Falha na captura") }
        view.cacheDisplay(in: rect, to: bitmap)
        guard let image = bitmap.representation(using: .png, properties: [:]) else { throw AppIssue("Imagem vazia") }
        try image.write(to: directory.appendingPathComponent(name + ".png"))
    }
}
#endif
