import XCTest
@testable import PushoverCore

final class HookRunnerTests: XCTestCase {
    private let notifier = Notifier(markerDirectory: FileManager.default.temporaryDirectory) { _ in
        XCTFail("Unexpected delivery")
        return (500, Data())
    }

    func testDisabledAndSilentEventsDoNotReadSecrets() async {
        var preferences = Preferences()
        preferences.setActive(false, for: .codex)
        let runner = HookRunner(notifier: notifier)
        for (host, event) in [(Host.codex, "SessionEnd"), (.claude, "PermissionRequest"), (.gemini, "AfterAgent")] {
            let input = Data("{\"hook_event_name\":\"\(event)\"}".utf8)
            let result = await runner.handle(host, input: input, preferences: { preferences }, keys: {
                XCTFail("Unexpected Keychain access")
                return LocalKeys()
            })
            XCTAssertEqual(result.response, host == .gemini ? "{}\n" : "")
            XCTAssertEqual(result.exitCode, 0)
        }
    }

    func testStrictModeIsOptInAndGeminiAlwaysGetsJSON() async {
        for strict in [true, false] {
            let runner = HookRunner(notifier: notifier, env: strict ? ["PUSHOVER_FAIL_HARD": "1"] : [:])
            let result = await runner.handle(.gemini, input: Data(#"{"hook_event_name":"SessionEnd"}"#.utf8),
                                             preferences: { Preferences() }, keys: { LocalKeys() })
            XCTAssertEqual(result.response, "{}\n")
            XCTAssertEqual(result.exitCode, strict ? 1 : 0)
        }
    }
}
