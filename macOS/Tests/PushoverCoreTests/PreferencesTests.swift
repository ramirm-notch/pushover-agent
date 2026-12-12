import Foundation
import XCTest
@testable import PushoverCore

final class PreferencesTests: XCTestCase {
    func testSettingsArePrivateSharedWithCodexAndContainNoCredentials() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = PreferenceStore(directory: folder)
        var settings = try storage.load()
        XCTAssertTrue(settings[.codex].questions)
        XCTAssertFalse(settings[.claude].permissions)
        settings[.chatgpt].questions = false
        settings[.gemini].titlePrefix = "Mobile"
        settings.setActive(false, for: .cursor)
        try storage.save(settings)
        let updated = try storage.load()
        XCTAssertEqual(updated[.codex], updated[.chatgpt])
        XCTAssertFalse(updated[.codex].questions)
        XCTAssertEqual(updated[.gemini].titlePrefix, "Mobile")
        XCTAssertTrue(updated.isActive(.gemini))
        XCTAssertFalse(updated.isActive(.cursor))
        let file = storage.file
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        let json = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(json.contains("userKey"))
        XCTAssertFalse(json.contains("token"))
        try Data("bad".utf8).write(to: file)
        XCTAssertThrowsError(try storage.load())
    }

    func testCredentialsDoNotLeakBetweenHosts() {
        let env = ["PUSHOVER_API_TOKEN_CODEX": "codex-test", "PUSHOVER_API_TOKEN_CC": "cc-test",
                   "PUSHOVER_USER_KEY": "test-user", "PUSHOVER_TOKEN": "shared"]
        let stored = LocalKeys(userKey: "local", token: "local-shared", overrides: ["cursor": "cursor"])
        XCTAssertEqual(stored.resolve(.cursor, env: env).token, "cursor")
        XCTAssertEqual(stored.resolve(.claude, env: env).token, "cc-test")
        XCTAssertEqual(stored.resolve(.chatgpt, env: env).token, "codex-test")
        XCTAssertEqual(stored.resolve(.gemini, env: env).token, "local-shared")
        XCTAssertEqual(stored.resolve(.gemini, env: env).userKey, "local")
        XCTAssertEqual(LocalKeys().resolve(.cursor, env: env).userKey, "test-user")
        XCTAssertEqual(LocalKeys().resolve(.gemini, env: env).token, "shared")
    }
}
