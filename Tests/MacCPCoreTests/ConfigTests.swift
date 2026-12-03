import XCTest
@testable import MacCPCore

final class ConfigTests: XCTestCase {
    func testMissingFileCreatesSafeDefaultsWithSendDisabled() throws {
        let directory = try temporaryDirectory()
        let url = directory.appendingPathComponent("config.json")
        let store = try ConfigStore.load(from: url)

        XCTAssertFalse(store.isEnabled("mail_send"))
        XCTAssertTrue(store.isEnabled("mail_read_message"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
    }

    func testTogglePersistsAndReloads() throws {
        let url = try temporaryDirectory().appendingPathComponent("config.json")
        let store = try ConfigStore.load(from: url)

        try store.setEnabled("mail_send", true)
        try store.setEnabled("mail_search", false)

        let reloaded = try ConfigStore.load(from: url)

        XCTAssertTrue(reloaded.isEnabled("mail_send"))
        XCTAssertFalse(reloaded.isEnabled("mail_search"))
    }

    func testPartialFileFallsBackToDefaultsForMissingKeys() throws {
        let url = try temporaryDirectory().appendingPathComponent("config.json")
        try Data(#"{"port": 9000}"#.utf8).write(to: url)

        let store = try ConfigStore.load(from: url)

        XCTAssertEqual(store.current.port, 9000)
        XCTAssertEqual(store.current.enabledTools, Config.defaultEnabledTools)
        XCTAssertEqual(store.current.maxSendPromptsPerHour, 10)
    }

    func testCorruptConfigFailsLoudlyInsteadOfSilentlyWideningAccess() throws {
        let url = try temporaryDirectory().appendingPathComponent("config.json")
        try Data("{broken".utf8).write(to: url)

        XCTAssertThrowsError(try ConfigStore.load(from: url))
    }

    func testClientTokenIsRandomPersistentAndPrivate() throws {
        let url = try temporaryDirectory().appendingPathComponent("sub/clients.json")
        let first = try ClientStore.load(from: url).all[0].token
        let second = try ClientStore.load(from: url).all[0].token

        XCTAssertEqual(first, second)
        XCTAssertEqual(first.count, 64)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int, 0o700)

        try FileManager.default.removeItem(at: url)

        XCTAssertNotEqual(try ClientStore.load(from: url).all[0].token, first)
    }
}
