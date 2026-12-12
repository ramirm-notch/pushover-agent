import XCTest
@testable import PushoverCore

private let stable = "https://github.com/ramirm-notch/pushover-agent.git"
private let identifier = "pushover-agent@personal"

/// A CLI fixture that rejects any unscoped Codex listing and records all writes.
private final class PluginFixture: @unchecked Sendable {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var source: String? = "git"
    var enabled: Bool? = true
    var duplicate = false
    var malformed = false
    var upgradeResult: [String: Any] = ["selectedMarketplaces": ["personal"], "upgradedRoots": []]
    var writes: [[String]] = []
    var requests: [Data] = []
    var markets: [String] = []
    var manager: PluginManager {
        PluginManager(home: home, codexHome: home.appendingPathComponent(".codex")) { host, args, request in
            try self.execute(host, args, request)
        }
    }

    init() throws {
        try save(".codex-marketplace-install.json", ["source": stable, "ref_name": "codex/stable"])
        let cache = ".codex/plugins/cache/personal/pushover-agent/0.3.1"
        try save(cache + "/.codex-plugin/plugin.json", ["name": "pushover-agent", "version": "0.3.1"])
        try save(cache + "/scripts/pushover-notify.mjs", [:])
    }
    deinit { try? FileManager.default.removeItem(at: home) }

    func save(_ file: String, _ json: [String: Any]) throws {
        let url = home.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: json).write(to: url)
    }

    func execute(_ host: PushoverCore.Host, _ args: [String], _ request: Data?) throws -> Data {
        func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
        if host == .claude {
            if args == ["plugin", "list", "--json"] {
                return try json([
                    ["id": "pushover-agent@pushover-agent", "scope": "user", "enabled": enabled == true, "version": "0.3.1"],
                    ["id": "pushover-agent@project", "scope": "project", "enabled": true, "version": "0.3.1"],
                    ["id": "other@personal", "scope": "user", "enabled": true]
                ])
            }
            writes.append(args)
            enabled = args[1] == "enable"
            return Data()
        }
        XCTAssertEqual(host, .codex)
        if args == ["plugin", "marketplace", "list", "--json"] {
            let market: [String: Any] = ["name": "personal", "root": home.path,
                "marketplaceSource": ["sourceType": source ?? "", "source": source == "git" ? stable : home.path]]
            return try json(["marketplaces": source == nil ? [] : [market]])
        }
        if args.starts(with: ["plugin", "list"]) {
            guard args.count == 5, args[2] == "--marketplace", args[4] == "--json" else {
                XCTFail("Unscoped plugin list")
                throw CocoaError(.fileReadUnknown)
            }
            markets.append(args[3])
            if malformed { return try json(["unrelated": "sensitive"]) }
            let state = args[3] == "personal" ? enabled : (duplicate ? true : nil)
            let item: [String: Any] = ["pluginId": "pushover-agent@" + args[3], "name": "pushover-agent",
                                      "enabled": state == true, "installed": true, "version": "0.3.1"]
            return try json(["installed": state == nil ? [] : [item]])
        }
        writes.append(args)
        if args == ["app-server", "--stdio"], let request {
            requests.append(request)
            enabled?.toggle()
            return try json(["id": 2, "result": ["status": "ok"]])
        }
        if args == ["plugin", "marketplace", "add", stable, "--ref", "codex/stable", "--json"] {
            source = "git"
        } else if args == ["plugin", "add", identifier, "--json"] {
            enabled = true
        } else if args == ["plugin", "marketplace", "upgrade", "personal", "--json"] {
            return try json(upgradeResult)
        } else {
            XCTFail("Unexpected CLI invocation")
        }
        return try json([String: String]())
    }
}

final class PluginManagerTests: XCTestCase {
    func testFreshProfileDoesNotRequireCLIToUseNativeHooks() throws {
        let fake = try PluginFixture()
        fake.source = nil
        fake.enabled = nil
        XCTAssertTrue(try fake.manager.list(.codex).isEmpty)
        XCTAssertFalse(try fake.manager.hasEnabledCopy(.chatgpt))
        let unavailable = PluginManager(home: fake.home, codexHome: fake.home.appendingPathComponent(".codex")) {
            host, _, _ in throw PluginError.missing(host)
        }
        for host in PushoverCore.Host.allCases {
            XCTAssertFalse(try unavailable.hasEnabledCopy(host))
        }
        try fake.save(".claude/settings.json", ["enabledPlugins": ["pushover-agent@pushover-agent": true]])
        XCTAssertTrue(try unavailable.hasEnabledCopy(.cursor))
        XCTAssertTrue(try unavailable.hasEnabledCopy(.claude))
        let config = fake.home.appendingPathComponent(".codex/config.toml")
        for state in [true, false] {
            let text = """
                [plugins."pushover-agent@personal"]
                enabled = \(state)
                [hooks.state."pushover-agent@personal:hooks.json:stop:0:0"]
                enabled = true
                """
            try text.write(to: config, atomically: true, encoding: .utf8)
            XCTAssertEqual(try unavailable.hasEnabledCopy(.codex), state)
            XCTAssertEqual(try unavailable.hasEnabledCopy(.chatgpt), state)
        }
        try "[plugins]\n\"pushover-agent@personal\" = { enabled = true }".write(to: config, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try unavailable.hasEnabledCopy(.codex))
        XCTAssertTrue(fake.writes.isEmpty)
    }

    func testChatGPTUsesOnlyScopedCodexListsAndEditsOnlySelectedPlugin() throws {
        let fake = try PluginFixture()
        let entry = try XCTUnwrap(fake.manager.list(.chatgpt).first)
        XCTAssertEqual(Set(fake.markets), ["personal", "pushover-agent"])
        XCTAssertEqual(entry.id, identifier)
        XCTAssertTrue(entry.enabled)
        try fake.manager.setEnabled(entry, enabled: false)
        let request = try XCTUnwrap(fake.requests.first)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? NSDictionary)
        XCTAssertEqual(body, ["id": 2, "method": "config/batchWrite", "params": ["edits": [
            ["keyPath": "plugins.\"pushover-agent@personal\".enabled", "value": false, "mergeStrategy": "replace"]
        ]]])
        XCTAssertEqual(fake.writes, [["app-server", "--stdio"]])
    }

    func testClaudeUserScopeOnlyAndReadOnlyCursorAlias() throws {
        let fake = try PluginFixture()
        let cli = fake.manager
        let claude = try cli.list(.claude)
        XCTAssertEqual(claude.map(\.id), ["pushover-agent@pushover-agent"])
        let cursor = try XCTUnwrap(cli.list(.cursor).first)
        XCTAssertEqual(cursor.host, .cursor)
        XCTAssertThrowsError(try cli.setEnabled(cursor, enabled: false))
        try cli.setEnabled(try XCTUnwrap(claude.first), enabled: false)
        XCTAssertEqual(fake.writes, [["plugin", "disable", "pushover-agent@pushover-agent", "--scope", "user"]])
        try fake.save(".cursor/plugins/local/pushover-agent/.cursor-plugin/plugin.json",
                      ["name": "pushover-agent", "version": "0.4.0"])
        XCTAssertEqual(try cli.list(.cursor).filter(\.enabled).map(\.version), ["0.4.0"])
        XCTAssertTrue(try cli.list(.gemini).isEmpty)
    }

    func testInstallAndMigrateOnlyVerifiedLocalPlugin() throws {
        for source in [nil, "local"] {
            let fake = try PluginFixture()
            fake.source = source
            fake.enabled = nil
            try fake.save(".agents/plugins/marketplace.json", [
                "name": "personal",
                "plugins": [["name": "pushover-agent", "source": ["source": "local", "path": "./plugins/pushover-agent"]]]
            ])
            try fake.manager.installCodex()
            XCTAssertEqual(fake.writes, [
                ["plugin", "marketplace", "add", stable, "--ref", "codex/stable", "--json"],
                ["plugin", "add", identifier, "--json"]
            ])
        }
    }

    func testUnrelatedLocalSourceWrongRefAndDuplicateNeverMutate() throws {
        let fake = try PluginFixture()
        fake.source = "local"
        try fake.save(".agents/plugins/marketplace.json", ["name": "personal", "plugins": [["name": "other"]]])
        XCTAssertThrowsError(try fake.manager.installCodex())
        fake.source = "git"
        fake.duplicate = true
        XCTAssertThrowsError(try fake.manager.installCodex())
        fake.duplicate = false
        try fake.save(".codex-marketplace-install.json", ["source": stable, "ref_name": "main"])
        XCTAssertThrowsError(try fake.manager.installCodex())
        XCTAssertThrowsError(try fake.manager.updateCodex())
        XCTAssertTrue(fake.writes.isEmpty)
    }

    func testUpdateRequiresEnabledPluginAndVerifiesCacheAndUpgradeResponse() throws {
        let fake = try PluginFixture()
        fake.enabled = nil
        XCTAssertThrowsError(try fake.manager.updateCodex())
        fake.enabled = false
        XCTAssertThrowsError(try fake.manager.updateCodex())
        XCTAssertTrue(fake.writes.isEmpty)
        fake.enabled = true
        try fake.manager.updateCodex()
        XCTAssertEqual(fake.writes, [["plugin", "marketplace", "upgrade", "personal", "--json"]])
        fake.upgradeResult["errors"] = ["sensitive"]
        XCTAssertThrowsError(try fake.manager.updateCodex()) { XCTAssertFalse($0.localizedDescription.contains("sensitive")) }
        fake.upgradeResult["errors"] = []
        try fake.save(".codex/plugins/cache/personal/pushover-agent/0.3.1/.codex-plugin/plugin.json", [:])
        XCTAssertThrowsError(try fake.manager.updateCodex())
    }

    func testMalformedListAndDisappearedPluginNeverWrite() throws {
        let fake = try PluginFixture()
        let entry = try XCTUnwrap(fake.manager.list(.codex).first)
        fake.enabled = nil
        XCTAssertThrowsError(try fake.manager.setEnabled(entry, enabled: false))
        fake.malformed = true
        XCTAssertThrowsError(try fake.manager.installCodex())
        XCTAssertTrue(fake.writes.isEmpty)
    }
}
