import XCTest
@testable import MacCPCore

final class RealMailIntegrationTests: XCTestCase {
    private func realDatabase() throws -> MailDatabase {
        let database = MailDatabase()

        guard FileManager.default.isReadableFile(atPath: database.indexPath), (try? database.mailboxes()) != nil else {
            throw XCTSkip("Mail's Envelope Index is not readable from this process (Full Disk Access)")
        }

        return database
    }

    func testRealMailboxesAreListedWithAccountsAndCounts() throws {
        let database = try realDatabase()
        let boxes = try database.mailboxes()

        XCTAssertFalse(boxes.isEmpty)
        XCTAssertTrue(boxes.contains { $0.isInbox })
        XCTAssertTrue(boxes.allSatisfy { !$0.account.isEmpty && $0.total >= 0 })
    }

    func testRealInboxListAndSearchAreFast() throws {
        let database = try realDatabase()
        var filter = MailFilter()
        filter.inboxOnly = true
        filter.limit = 50

        let started = Date()
        let rows = try database.messages(filter)
        let listSeconds = Date().timeIntervalSince(started)

        XCTAssertFalse(rows.isEmpty)
        XCTAssertLessThan(listSeconds, 2)

        let dates = rows.compactMap { ISO8601DateFormatter().date(from: $0["date"]?.string ?? "") }

        XCTAssertEqual(dates.count, rows.count)
        XCTAssertEqual(dates, dates.sorted(by: >))

        var search = MailFilter()
        search.subject = "e"

        let searchStarted = Date()
        let hits = try database.messages(search)

        XCTAssertFalse(hits.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(searchStarted), 3)
    }

    func testRealMessageIdsAreConsistentBetweenListAndRead() throws {
        let database = try realDatabase()
        var filter = MailFilter()
        filter.inboxOnly = true
        filter.limit = 25

        let rows = try database.messages(filter)
        var withBody = 0

        for row in rows {
            let id = try XCTUnwrap(row["id"]?.int)
            let message = try database.message(id: id, maxChars: 2_000)

            XCTAssertEqual(message["id"]?.int, id)
            XCTAssertEqual(message["subject"], row["subject"])
            XCTAssertEqual(message["from"], row["from"])
            XCTAssertNotNil(message["bodyAvailable"]?.bool)

            if message["bodyAvailable"] == true {
                withBody += 1

                XCTAssertLessThanOrEqual(message["body"]?.string?.count ?? 0, 2_000)
                XCTAssertFalse(message["body"]?.string?.contains("\0") ?? true)
            }
        }

        XCTAssertGreaterThan(withBody, 0, "none of the 25 newest inbox messages had a readable body on disk")
    }
}
