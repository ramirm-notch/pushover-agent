import CryptoKit
import XCTest
@testable import PushoverCore

private final class TestServe: TailnetLease {
    var isRunning = true
    func terminate() { isRunning = false }
}

private final class FakeTailnet: TailnetRunning {
    let lease = TestServe()
    var calls = [[String]]()
    var target: URL?
    var identity = #"{"BackendState":"Running","Self":{"DNSName":"meu-mac.demo.ts.net."}}"#
    var routes = "{}"
    var routeChanged = false

    func read(_ arguments: [String]) throws -> Data {
        calls.append(arguments)
        if arguments.first == "status" { return Data(identity.utf8) }
        XCTAssertEqual(arguments, ["serve", "status", "--json"])
        guard let target, lease.isRunning else { return Data(routes.utf8) }
        if routeChanged { return Data(#"{"TCP":{"18443":{"HTTPS":true}}}"#.utf8) }
        let active = """
        {"Foreground":{"session":{"TCP":{"18443":{"HTTPS":true}},"Web":{
          "meu-mac.demo.ts.net:18443":{"Handlers":{"/":{"Proxy":"\(target.absoluteString)"}}}
        }}}}
        """
        return Data(active.utf8)
    }

    func launch(_ arguments: [String]) throws -> TailnetLease {
        calls.append(arguments)
        XCTAssertEqual(Array(arguments.dropLast()), ["serve", "--https=18443"])
        target = URL(string: try XCTUnwrap(arguments.last))
        XCTAssertEqual(target?.host, "127.0.0.1")
        return lease
    }
}

final class TailnetTests: XCTestCase {
    private func fixture() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Pushover Agent.app")
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"),
                                                withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "com.ramirm-notch.PushoverAgent", "CFBundleExecutable": "PushoverAgent"]
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        try Data("binary".utf8).write(to: contents.appendingPathComponent("MacOS/PushoverAgent"))
        try Data("never-share".utf8).write(to: dir.appendingPathComponent("private.txt"))
        return app
    }

    func testOnlyInstallerAndPortuguesePageAreAvailableUntilRevoked() async throws {
        let fake = FakeTailnet()
        let service = TailnetService(runner: fake)
        let app = try fixture()
        let result = try await service.start(appURL: app)
        XCTAssertTrue(result.sharing)
        XCTAssertEqual(result.url?.absoluteString, "https://meu-mac.demo.ts.net:18443/pushover/")
        let base = try XCTUnwrap(fake.target)
        let session = URLSession(configuration: .ephemeral)
        func request(_ path: String, expected: Int) async throws -> Data {
            let (body, response) = try await session.data(from: base.appendingPathComponent(path))
            let http = try XCTUnwrap(response as? HTTPURLResponse)
            XCTAssertEqual(http.statusCode, expected)
            XCTAssertEqual(http.value(forHTTPHeaderField: "Referrer-Policy"), "no-referrer")
            return body
        }
        let html = try await request("pushover/", expected: 200)
        let text = String(decoding: html, as: UTF8.self)
        XCTAssertTrue(text.contains("Baixar"))
        XCTAssertTrue(text.contains("Aplicativos"))
        XCTAssertTrue(text.contains("Stop"))
        XCTAssertTrue(text.contains("SessionEnd"))
        XCTAssertTrue(text.contains("Gatekeeper"))
        XCTAssertTrue(text.contains("Claude Code"))
        XCTAssertTrue(text.contains("https://github.com/ramirm-notch/pushover-agent/releases/tag/v0.3.0"))
        XCTAssertTrue(text.contains("SHA256SUMS"))
        XCTAssertTrue(text.contains("node install.mjs install"))
        XCTAssertTrue(text.contains("node install.mjs update"))
        XCTAssertFalse(text.contains("--auto"))
        XCTAssertFalse(text.contains("never-share"))
        let zip = try await request("pushover/Pushover-Agent-Mac.zip", expected: 200)
        XCTAssertTrue(zip.starts(with: [0x50, 0x4b]))
        let hash = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(result.sha256, hash)
        XCTAssertTrue(text.contains(hash))
        _ = try await request("private.txt", expected: 404)
        _ = try await request("pushover/private.txt", expected: 404)
        _ = try await service.start(appURL: app)
        XCTAssertEqual(fake.calls.filter { $0.contains("--https=18443") }.count, 1)
        let stopped = try await service.stop()
        XCTAssertFalse(stopped.sharing)
        XCTAssertFalse(fake.lease.isRunning)
        XCTAssertNil(stopped.url)
        XCTAssertFalse(fake.calls.flatMap { $0 }.contains(where: ["funnel", "reset", "off", "--bg"].contains))
    }

    func testSharingSameBuildAgainIgnoresFileAccessTimes() async throws {
        let app = try fixture()
        let service = TailnetService(runner: FakeTailnet())
        let original = try await service.start(appURL: app)
        _ = try await service.stop()
        let binary = app.appendingPathComponent("Contents/MacOS/PushoverAgent")
        let modified = try binary.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        var times = [timeval(tv_sec: 100, tv_usec: 0),
                     timeval(tv_sec: Int(try XCTUnwrap(modified).timeIntervalSince1970), tv_usec: 0)]
        XCTAssertEqual(utimes(binary.path, &times), 0)
        let again = try await TailnetService(runner: FakeTailnet()).start(appURL: app)
        XCTAssertEqual(original.sha256, again.sha256)
    }

    func testEmptyServeConfigurationsAcceptedButBlankCLIOutputIsNot() async {
        for value in ["{}", "null", ""] {
            let fake = FakeTailnet()
            fake.routes = value
            let state = await TailnetService(runner: fake).status()
            XCTAssertEqual(state.available, !value.isEmpty)
            XCTAssertFalse(state.sharing)
        }
    }

    func testExistingServeAndPublicRoutesAreNeverReplaced() async throws {
        for config in [
            #"{"TCP":{"18443":{"HTTPS":true}}}"#,
            #"{"Foreground":{"other":{"Web":{"host:18443":{"Handlers":{}}}}}}"#,
            #"{"AllowFunnel":{"host:18443":true}}"#,
            #"{"Services":{"svc:other":{"TCP":{"18443":{}}}}}"#,
            "bad json"
        ] {
            let fake = FakeTailnet()
            fake.routes = config
            let service = TailnetService(runner: fake)
            do {
                _ = try await service.start(appURL: fixture())
                XCTFail("Expected a conflict")
            } catch {}
            XCTAssertNil(fake.target)
            _ = try await service.stop()
            XCTAssertTrue(fake.lease.isRunning)
        }
    }

    func testUnrelatedRoutesAreAllowedAndLossOfOwnershipInvalidatesTheLink() async throws {
        let fake = FakeTailnet()
        fake.routes = #"{"TCP":{"443":{"HTTPS":true}}}"#
        let service = TailnetService(runner: fake)
        let started = try await service.start(appURL: fixture())
        XCTAssertTrue(started.sharing)
        fake.routeChanged = true
        let status = await service.status()
        XCTAssertFalse(status.sharing)
        XCTAssertNil(status.url)
        XCTAssertFalse(fake.lease.isRunning)
        XCTAssertFalse(fake.calls.flatMap { $0 }.contains("off"))
    }

    func testUnexpectedPrivateFilesInsideBundleBlockSharing() async throws {
        let app = try fixture()
        try Data("never-share".utf8).write(to: app.appendingPathComponent("Contents/.env"))
        let fake = FakeTailnet()
        let service = TailnetService(runner: fake)
        do {
            _ = try await service.start(appURL: app)
            XCTFail("Unexpected bundle file was included")
        } catch {}
        XCTAssertNil(fake.target)
    }

    func testMissingDisconnectedAndInvalidDNSDoNotOfferLinks() async {
        let missing = await TailnetService(runner: nil).status()
        XCTAssertFalse(missing.available)
        XCTAssertTrue(missing.message.contains("Tailscale"))
        for identity in [
            #"{"BackendState":"NeedsLogin"}"#,
            #"{"BackendState":"Running","Self":{"DNSName":"mac.ts.net@elsewhere.ts.net."}}"#,
            #"{"BackendState":"Running","Self":{"DNSName":"mac.example.com."}}"#,
            "private-sentinel"
        ] {
            let fake = FakeTailnet()
            fake.identity = identity
            let info = await TailnetService(runner: fake).status()
            XCTAssertFalse(info.available)
            XCTAssertNil(info.url)
            XCTAssertFalse(info.message.contains("private-sentinel"))
        }
    }

    func testRejectsInvalidBundleAndSymlinkOutsideBundle() async throws {
        let fake = FakeTailnet()
        let service = TailnetService(runner: fake)
        let app = try fixture()
        try FileManager.default.createSymbolicLink(at: app.appendingPathComponent("Contents/secret"),
                                                    withDestinationURL: app.deletingLastPathComponent().appendingPathComponent("private.txt"))
        for url in [app, app.deletingLastPathComponent()] {
            do {
                _ = try await service.start(appURL: url)
                XCTFail("Unexpected share")
            } catch {}
        }
        XCTAssertNil(fake.target)
    }
}
