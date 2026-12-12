import Foundation
import XCTest
@testable import PushoverCore

private actor Receiver {
    private(set) var requests: [URLRequest] = []
    private var status = 200
    private var body = #"{"status":1}"#

    func respond(_ status: Int, _ body: String) {
        self.status = status
        self.body = body
    }

    func send(_ request: URLRequest) throws -> (Int, Data) {
        requests.append(request)
        if status == -1 { throw NSError(domain: "private-sentinel", code: 1) }
        return (status, Data(body.utf8))
    }
}

final class NotifierTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let receiver = Receiver()
    private var notifier: Notifier {
        let receiver = receiver
        return Notifier(markerDirectory: directory) { request in try await receiver.send(request) }
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    private func fields(_ request: URLRequest) throws -> [String: String] {
        let body = try XCTUnwrap(request.httpBody)
        var components = URLComponents()
        components.percentEncodedQuery = String(decoding: body, as: UTF8.self)
        return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    private func input(_ values: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: values)
    }

    @discardableResult
    private func send(_ values: [String: Any], host: PushoverCore.Host = .codex,
                      settings: NotificationSettings = .init()) async throws -> Bool {
        try await notifier.notify(host: host, input: input(values), settings: settings,
                                  token: "test+token", userKey: "test-key")
    }

    func testSilenceDoesNotRequireCredentialsOrReadTranscripts() async throws {
        let ignored: [[String: Any]] = [
            ["hook_event_name": "PermissionRequest", "message": "Confirm?"],
            ["hook_event_name": "PostToolUse", "last_assistant_message": "Confirm?"],
            ["hook_event_name": "Stop", "message": "Old question?", "transcript_path": "/dev/zero"],
            ["hook_event_name": "Stop", "stop_hook_active": true, "last_assistant_message": "Confirm?"],
            ["hook_event_name": "Stop", "last_assistant_message": "Tests passed. Would you like me to open a PR?"],
            ["hook_event_name": "Stop", "last_assistant_message": "Tudo pronto. Quer que eu faça o deploy?"],
            ["hook_event_name": "Stop", "last_assistant_message": "Tudo certo. Mais alguma coisa?"],
            ["hook_event_name": "Stop", "last_assistant_message": "An example: `Retry?`"],
            ["hook_event_name": "Stop", "last_assistant_message": "Quoted\n> Which one?"],
            ["hook_event_name": "Stop", "last_assistant_message": "Updated the tests."],
        ]
        for event in ignored {
            let sent = try await notifier.notify(host: .codex, input: input(event), settings: .init(),
                                                 token: "", userKey: "")
            XCTAssertFalse(sent)
        }
        let requests = await receiver.requests
        XCTAssertTrue(requests.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testQuestionAndSessionAreDistinctAndDeduplicatedIncludingChatGPT() async throws {
        let question = ["hook_event_name": "Stop", "session_id": "an id", "turn_id": "one",
                        "cwd": "/tmp/demo", "last_assistant_message": "Qual opção, `A` ou `B`?"]
        try await send(question)
        try await send(question, host: .chatgpt)
        try await send(["type": "agent-turn-complete", "thread-id": "an id", "turn-id": "one",
                        "last-assistant-message": "Which one?"])
        try await send(["hook_event_name": "Stop", "session_id": "an id", "turn_id": "two",
                        "last_assistant_message": "Preciso que você confirme a opção."])
        try await send(["hook_event_name": "SessionEnd", "session_id": "an id"])
        try await send(["hook_event_name": "SessionEnd", "session_id": "an id"])
        let requests = await receiver.requests
        XCTAssertEqual(requests.count, 3)
        let first = try fields(XCTUnwrap(requests.first))
        XCTAssertTrue(first["title"]?.contains("demo") == true)
        XCTAssertTrue(first["message"]?.contains("Qual opção") == true)
        XCTAssertEqual(first["url"], "codex://threads/an%20id")
        XCTAssertLessThanOrEqual(try XCTUnwrap(requests.last).timeoutInterval, 2.0)
    }

    func testHostPayloadsUseOnlyFinalResponsesAndSeparateControls() async throws {
        try await send(["hook_event_name": "AfterAgent", "prompt": "private-sentinel", "prompt_response": "Please choose one."], host: .gemini)
        try await send(["hook_event_name": "afterAgentResponse", "text": "Qual opção?"], host: .cursor)
        try await send(["hook_event_name": "Stop", "last_assistant_message": "Can you confirm the branch?"], host: .claude)
        try await send(["hook_event_name": "Notification", "notification_type": "ToolPermission"], host: .gemini)
        var settings = NotificationSettings()
        settings.permissions = true
        settings.questions = false
        settings.sessionEnd = false
        settings.completions = true
        try await send(["hook_event_name": "Notification", "notification_type": "ToolPermission"], host: .gemini, settings: settings)
        try await send(["hook_event_name": "Stop", "last_assistant_message": "Which one?"], settings: settings)
        try await send(["hook_event_name": "Stop", "last_assistant_message": "Done."], settings: settings)
        try await send(["hook_event_name": "SessionEnd", "session_id": "s"], settings: settings)
        let requests = await receiver.requests
        XCTAssertEqual(requests.count, 5)
        for (request, host) in zip(requests, [PushoverCore.Host.gemini, .cursor, .claude, .gemini, .codex]) {
            let form = try fields(request)
            XCTAssertTrue(form["title"]?.contains(host.title) == true)
            XCTAssertFalse(form["message"]?.contains("private-sentinel") == true)
        }
    }

    func testConcurrentCallsSendOnceAndStoreOnlyEmptyHashedMarkers() async throws {
        let event = try input(["hook_event_name": "SessionEnd", "session_id": "private-sentinel"])
        let delivered = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                let instance = notifier
                group.addTask {
                    try await instance.notify(host: .codex, input: event, settings: .init(), token: "fake", userKey: "key")
                }
            }
            var successes = 0
            for try await sent in group where sent { successes += 1 }
            return successes
        }
        XCTAssertEqual(delivered, 1)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files.first?.lastPathComponent.count, 64)
        XCTAssertTrue(try Data(contentsOf: XCTUnwrap(files.first)).isEmpty)
    }

    func testLegacyMarkerAndUnsafeDirectoryPreventDelivery() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        // SHA-256 of JSON.stringify(["legacy/thread", "sessionend"]) from the Node CLI.
        try Data().write(to: directory.appendingPathComponent("7143a0f3b9a53335b80a75e30e76a802852d184a39e61b71a5fda0437da8c71d"))
        let sent = try await send(["hook_event_name": "SessionEnd", "session_id": "legacy/thread"])
        XCTAssertFalse(sent)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        do {
            try await send(["hook_event_name": "SessionEnd", "session_id": "new"])
            XCTFail("Unexpected delivery from shared directory")
        } catch {}
        let requests = await receiver.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testPermissionDedupDoesNotExposeToolArguments() async throws {
        var settings = NotificationSettings()
        settings.permissions = true
        for command in ["private-sentinel", "private-sentinel", "second"] {
            try await send(["hook_event_name": "PermissionRequest", "session_id": "thread", "turn_id": "turn",
                            "tool_name": "Bash", "tool_input": ["command": command]], settings: settings)
        }
        let requests = await receiver.requests
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            XCTAssertFalse(try fields(request).values.contains { $0.contains("private-sentinel") })
        }
    }

    func testDeliveryUsesFormEncodingSettingsAndSafeConversationURLs() async throws {
        var settings = NotificationSettings()
        settings.urlTemplate = "https://example.org/{host}/{session_id}"
        settings.titlePrefix = "Home & Work"
        settings.device = "phone"
        settings.priority = 1
        settings.sound = "echo"
        try await send(["hook_event_name": "Stop", "last_assistant_message": "One + two & three?", "session_id": "a/b"], settings: settings)
        try await send(["hook_event_name": "SessionEnd", "session_id": "bad", "share_url": "https://user:pass@example.com"], settings: settings)
        settings.includeMessage = false
        try await send(["hook_event_name": "Stop", "last_assistant_message": "private-sentinel?", "cwd": "/home/private-sentinel", "session_id": "private-sentinel"], settings: settings)
        let requests = await receiver.requests
        XCTAssertEqual(requests.count, 3)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.pushover.net/1/messages.json")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertFalse(String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self).contains("+"))
        let first = try fields(request)
        XCTAssertEqual(first["token"], "test+token")
        XCTAssertEqual(first["user"], "test-key")
        XCTAssertEqual(first["device"], "phone")
        XCTAssertEqual(first["priority"], "1")
        XCTAssertEqual(first["sound"], "echo")
        XCTAssertEqual(first["url"], "https://example.org/Codex/a%2Fb")
        XCTAssertTrue(first["title"]?.hasPrefix("Home & Work") == true)
        XCTAssertTrue(first["message"]?.hasPrefix("One + two & three?") == true)
        XCTAssertNil(try fields(requests[1])["url"])
        XCTAssertFalse(try fields(requests[2]).values.contains { $0.contains("private-sentinel") })
    }

    func testManualTestAlwaysSendsAndHTTPRejectionAllowsRetryButTransportFailureDoesNot() async throws {
        let event = ["hook_event_name": "SessionEnd", "session_id": "session"]
        for status in [429, 200, -1] {
            await receiver.respond(status, #"{"status":0,"errors":["private-sentinel"]}"#)
            do {
                try await send(event)
                XCTFail("Expected rejection")
            } catch {
                XCTAssertFalse(error.localizedDescription.contains("private-sentinel"))
            }
        }
        await receiver.respond(200, #"{"status":1}"#)
        let delivered = try await send(event)
        XCTAssertFalse(delivered)
        try await notifier.sendTest(host: .claude, settings: .init(), token: "fake", userKey: "fake")
        let requests = await receiver.requests
        XCTAssertEqual(requests.count, 4)
    }
}
