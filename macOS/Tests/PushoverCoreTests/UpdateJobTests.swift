import Foundation
import XCTest
@testable import PushoverCore

final class UpdateJobTests: XCTestCase {
    func testNativeReplacementPreservesCredentialsAndRollsBackOnFailure() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let binary = home.appendingPathComponent("Applications/Pushover Agent.app/Contents/MacOS/PushoverAgent")
        var loaded = false
        var failOnce = false
        let job = UpdateJob(home: home, executable: binary) { args in
            if args.first == "print" { return loaded }
            if args.first == "bootout" { loaded = false }
            if args.first == "bootstrap" {
                if failOnce { failOnce = false; return false }
                loaded = true
            }
            return true
        }
        try FileManager.default.createDirectory(at: job.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = Data("legacy".utf8)
        try old.write(to: job.file)
        loaded = true
        failOnce = true
        XCTAssertThrowsError(try job.setEnabled(true))
        XCTAssertEqual(try Data(contentsOf: job.file), old)
        XCTAssertTrue(loaded)
        try job.setEnabled(true)
        let raw = try Data(contentsOf: job.file)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any])
        XCTAssertEqual(plist["ProgramArguments"] as? [String], [binary.path, "--update-plugins"])
        XCTAssertEqual(plist["StartInterval"] as? Int, 21_600)
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertNil(plist["EnvironmentVariables"])
        XCTAssertTrue(job.isNative)
        XCTAssertTrue(job.isEnabled)
        try job.setEnabled(false)
        XCTAssertFalse(job.isEnabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: job.file.path))
    }
}
