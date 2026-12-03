import XCTest
@testable import MacCPCore

final class RealWhatsAppIntegrationTests: XCTestCase {
    private func realDatabase() throws -> WhatsAppDatabase {
        let database = WhatsAppDatabase()

        guard (try? database.chats(limit: 1)) != nil else {
            throw XCTSkip("WhatsApp's ChatStorage.sqlite is not readable from this process (Full Disk Access)")
        }

        return database
    }

    func testRealChatsAreListedNewestFirstWithRealShapes() throws {
        let chats = try realDatabase().chats(limit: 50)

        XCTAssertFalse(chats.isEmpty)

        let dates = chats.compactMap { $0["lastMessage"]?.string }

        XCTAssertEqual(dates.count, chats.count)
        XCTAssertEqual(dates, dates.sorted(by: >))
        XCTAssertTrue(chats.allSatisfy { ($0["chat"]?.string ?? "").contains("@") })
        XCTAssertTrue(chats.contains { $0["group"] == true })
        XCTAssertTrue(chats.contains { $0["group"] == false })
    }

    func testRealMessagesQueryRunsAndKeepsItsContracts() throws {
        let database = try realDatabase()
        let started = Date()
        let rows = try database.messages(chat: nil, since: Date().addingTimeInterval(-90 * 86_400), limit: 200)

        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertFalse(rows.isEmpty)
        XCTAssertLessThanOrEqual(rows.count, 200)

        let dates = rows.compactMap { $0["date"]?.string }

        XCTAssertEqual(dates, dates.sorted(by: >))
        XCTAssertTrue(rows.allSatisfy { $0["from"]?.string?.isEmpty == false && $0["type"]?.string?.isEmpty == false })
        XCTAssertTrue(rows.allSatisfy { $0["type"]?.string != nil })
        XCTAssertFalse(rows.contains { $0["chat"]?.string?.contains("status@") == true })
    }

    func testRealChatFilterReturnsOnlyThatChat() throws {
        let database = try realDatabase()
        let chat = try XCTUnwrap(try database.chats(limit: 1).first?["chat"]?.string)
        let rows = try database.messages(chat: chat, since: Date.distantPast, limit: 20)

        XCTAssertTrue(rows.allSatisfy { $0["chat"]?.string == chat })
    }
}
