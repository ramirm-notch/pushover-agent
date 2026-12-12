import Foundation

/// Use the same label as the earlier installer. Only one copy of the updater may be active.
public struct UpdateJob {
    private let label = "com.github.ramirm-notch.pushover-agent.update"
    private var domain: String { "gui/\(getuid())" }
    private var target: String { domain + "/" + label }
    private let executable: URL
    private let run: ([String]) -> Bool
    public let file: URL
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, executable: URL,
                launch: (([String]) -> Bool)? = nil) {
        self.executable = executable
        self.file = home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
        self.run = launch ?? { args in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = args
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run(); process.waitUntilExit(); return process.terminationStatus == 0 }
            catch { return false }
        }
    }

    public var isEnabled: Bool { run(["print", target]) }
    public var isNative: Bool {
        guard let data = try? Data(contentsOf: file),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return false }
        return info["ProgramArguments"] as? [String] == [executable.path, "--update-plugins"]
    }

    public func setEnabled(_ enabled: Bool) throws {
        let active = isEnabled
        if enabled && active && isNative { return }
        let fs = FileManager.default
        let previous = fs.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        let plist: [String: Any] = [
            "Label": label, "RunAtLoad": true, "StartInterval": 21600,
            "ProgramArguments": [executable.path, "--update-plugins"]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try fs.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if active && !run(["bootout", target]) { throw JobError() }
        do {
            if !enabled {
                if previous != nil { try fs.removeItem(at: file) }
                return
            }
            try data.write(to: file, options: .atomic)
            try fs.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            guard run(["bootstrap", domain, file.path]) && isEnabled else { throw JobError() }
        } catch {
            if isEnabled { _ = run(["bootout", target]) }
            if let previous {
                try previous.write(to: file, options: .atomic)
                if active { _ = run(["bootstrap", domain, file.path]) }
            } else { try? fs.removeItem(at: file) }
            throw error
        }
    }
    private struct JobError: LocalizedError {
        var errorDescription: String? { "O macOS não confirmou a tarefa. Confira os Itens de Início em Ajustes do Sistema." }
    }
}
