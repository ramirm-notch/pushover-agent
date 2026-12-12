import XCTest
@testable import PushoverCore

final class HookStoreTests: XCTestCase {
    private typealias JSON = [String: Any]
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var store: HookStore { HookStore(home: home) }
    private var app: URL { home.appendingPathComponent("Apps with 'quotes' & $vars/PushoverAgent") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: app)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: app.path)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    private func write(_ document: JSON, to host: PushoverCore.Host) throws {
        let file = store.fileURL(for: host)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: document).write(to: file)
    }

    private func read(_ host: PushoverCore.Host) throws -> JSON {
        let data = try Data(contentsOf: store.fileURL(for: host))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
    }

    func testInstallationIsIdempotentAndUsesHostSpecificCommandsAndTimeouts() throws {
        for (host, events) in [(PushoverCore.Host.codex, ["PermissionRequest", "SessionEnd", "Stop"]),
                               (.claude, ["PermissionRequest", "SessionEnd", "Stop"]),
                               (.cursor, ["afterAgentResponse", "sessionEnd"]),
                               (.gemini, ["AfterAgent", "Notification", "SessionEnd"])] {
            XCTAssertTrue(try store.list(host).isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(for: host).path))
            try store.install(host, executable: app)
            try store.install(host, executable: app)
            XCTAssertEqual(try store.list(host).map(\.event).sorted(), events)
            XCTAssertTrue(try store.list(host).allSatisfy { $0.isManaged && $0.enabled })
            let document = try read(host)
            if host == .cursor { XCTAssertEqual(document["version"] as? Int, 1) }
            let hooks = try XCTUnwrap(document["hooks"] as? [String: [JSON]])
            for event in events {
                let group = try XCTUnwrap(hooks[event]?.first)
                let handler = host == .cursor ? group : try XCTUnwrap((group["hooks"] as? [JSON])?.first)
                let command = try XCTUnwrap(handler["command"] as? String)
                XCTAssertTrue(command.hasPrefix("'/"))
                XCTAssertTrue(command.contains("'\\''"))
                XCTAssertTrue(command.hasSuffix("' --hook " + host.rawValue))
                if host != .cursor { XCTAssertEqual(handler["type"] as? String, "command") }
                if host == .codex && event == "SessionEnd" {
                    XCTAssertLessThanOrEqual(try XCTUnwrap(handler["timeout"] as? Int), 3)
                }
                if host == .gemini { XCTAssertGreaterThanOrEqual(try XCTUnwrap(handler["timeout"] as? Int), 3000) }
            }
            try store.remove(host)
            XCTAssertTrue(try store.list(host).isEmpty)
        }
    }

    func testChatGPTUsesTheSingleCodexSurface() throws {
        try store.install(.chatgpt, executable: app)
        try store.install(.codex, executable: app)
        XCTAssertEqual(store.fileURL(for: .chatgpt), store.fileURL(for: .codex))
        XCTAssertEqual(try store.list(.chatgpt), try store.list(.codex))
        XCTAssertEqual(try store.list(.codex).count, 3)
    }

    func testDisablingASingleHookPreservesSiblingsMatchersAndSettingsAcrossLaunches() throws {
        let hooks: JSON = ["PreToolUse": [["matcher": "Bash", "hooks": [
            ["type": "command", "command": "echo private-command", "timeout": 12],
            ["type": "http", "url": "https://example.invalid/private-url"] as JSON
        ]]]]
        let original: JSON = ["hooks": hooks, "env": ["TOKEN": "private-setting"], "enabledPlugins": ["other": true]]
        try write(original, to: .claude)
        let entries = try store.list(.claude)
        XCTAssertEqual(entries.count, 2)
        XCTAssertFalse(entries.contains { $0.isManaged || $0.title.contains("private") || $0.id.contains("private") })
        try store.setEnabled(entries[0], enabled: false)
        let current = try read(.claude)
        let group = try XCTUnwrap((current["hooks"] as? [String: [JSON]])?["PreToolUse"]?.first)
        XCTAssertEqual(group["matcher"] as? String, "Bash")
        XCTAssertEqual((group["hooks"] as? [JSON])?.count, 1)
        XCTAssertEqual(try store.list(.claude).map(\.enabled), [false, true])
        try store.install(.claude, executable: app)
        try store.remove(.claude)
        let paused = try XCTUnwrap(store.list(.claude).first { !$0.enabled })
        try store.setEnabled(paused, enabled: true)
        XCTAssertTrue(NSDictionary(dictionary: try read(.claude)).isEqual(to: original))
        let support = home.appendingPathComponent("Library/Application Support")
        let files = FileManager.default.enumerator(at: support, includingPropertiesForKeys: nil)
        for case let url as URL in try XCTUnwrap(files) where url.pathExtension == "json" {
            XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("private-setting"))
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        }
    }

    func testCursorIdenticalHooksCanBePausedAndRestoredIndependently() throws {
        let handler = ["command": "echo hi"]
        let original: JSON = ["version": 1, "hooks": ["stop": [handler, handler]]]
        try write(original, to: .cursor)
        let entries = try store.list(.cursor)
        XCTAssertNotEqual(entries[0].id, entries[1].id)
        try store.setEnabled(entries[1], enabled: false)
        try store.setEnabled(store.list(.cursor)[0], enabled: false)
        XCTAssertEqual(try store.list(.cursor).map(\.enabled), [false, false])
        try store.setEnabled(store.list(.cursor)[1], enabled: true)
        try store.setEnabled(store.list(.cursor)[0], enabled: true)
        XCTAssertTrue(NSDictionary(dictionary: try read(.cursor)).isEqual(to: original))
    }

    func testRestorePreservesNewUnrelatedUserSettingsAndRefusesHookConflicts() throws {
        try write(["model": "before"], to: .gemini)
        try store.install(.gemini, executable: app)
        XCTAssertTrue(store.hasBackup(.gemini))
        var settings = try read(.gemini)
        settings["model"] = "after"
        try write(settings, to: .gemini)
        try store.restore(.gemini)
        XCTAssertTrue(NSDictionary(dictionary: try read(.gemini)).isEqual(to: ["model": "after"]))
        try store.install(.gemini, executable: app)
        let stale = try XCTUnwrap(store.list(.gemini).first)
        try write(["hooks": ["AfterAgent": [["hooks": [["command": "echo external"]]]]]], to: .gemini)
        let bytes = try Data(contentsOf: store.fileURL(for: .gemini))
        XCTAssertThrowsError(try store.restore(.gemini))
        XCTAssertThrowsError(try store.setEnabled(stale, enabled: false))
        XCTAssertEqual(try Data(contentsOf: store.fileURL(for: .gemini)), bytes)
    }

    func testMalformedInputAndSymlinksCannotBeReplaced() throws {
        try write(["hooks": ["Stop": "invalid"]], to: .codex)
        let file = store.fileURL(for: .codex)
        let bytes = try Data(contentsOf: file)
        XCTAssertThrowsError(try store.install(.codex, executable: app))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        try Data("broken".utf8).write(to: file)
        XCTAssertThrowsError(try store.install(.codex, executable: app))
        XCTAssertEqual(try Data(contentsOf: file), Data("broken".utf8))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: app)
        XCTAssertThrowsError(try store.install(.codex, executable: app))
        XCTAssertEqual(try Data(contentsOf: app), Data())
    }
}
