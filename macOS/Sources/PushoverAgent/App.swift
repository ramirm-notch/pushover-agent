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
            AgentApp.main()
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}

struct AgentApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        Window("Pushover Agent", id: "settings") {
            Dashboard(model: model)
                .task { await model.start() }
        }
        .defaultSize(width: 960, height: 714)
        .windowResizability(.contentMinSize)
    }
}
