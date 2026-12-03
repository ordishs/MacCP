import XCTest
@testable import MacCPCore

final class TimeFormatTests: XCTestCase {
    override func tearDown() {
        TimeFormat.zone = nil
    }

    private let winter = Date(timeIntervalSince1970: 1_796_306_400)
    private let summer = Date(timeIntervalSince1970: 1_782_907_200)

    func testGibraltarWinterIsPlusOneAndSummerIsPlusTwo() {
        TimeFormat.zone = TimeZone(identifier: "Europe/Gibraltar")

        XCTAssertEqual(TimeFormat.iso(winter), "2026-12-03T15:00:00+01:00")
        XCTAssertEqual(TimeFormat.iso(summer), "2026-07-01T14:00:00+02:00")
    }

    func testNegativeAndHalfHourOffsets() {
        TimeFormat.zone = TimeZone(identifier: "America/New_York")

        XCTAssertEqual(TimeFormat.iso(winter), "2026-12-03T09:00:00-05:00")

        TimeFormat.zone = TimeZone(identifier: "Asia/Kolkata")

        XCTAssertEqual(TimeFormat.iso(winter), "2026-12-03T19:30:00+05:30")
    }

    func testUTCZoneStillWritesAnExplicitDesignator() {
        TimeFormat.zone = TimeZone(identifier: "UTC")

        XCTAssertEqual(TimeFormat.iso(winter), "2026-12-03T14:00:00Z")
    }

    func testEveryOutputRoundTripsToTheSameInstant() {
        for name in ["Europe/Gibraltar", "America/New_York", "Asia/Kolkata", "Pacific/Auckland", "UTC"] {
            TimeFormat.zone = TimeZone(identifier: name)

            for date in [winter, summer] {
                let parsed = ISO8601DateFormatter().date(from: TimeFormat.iso(date))

                XCTAssertEqual(parsed, date, name)
            }
        }
    }

    func testDescriptionNamesZoneAndOffset() {
        TimeFormat.zone = TimeZone(identifier: "Asia/Kolkata")

        XCTAssertTrue(TimeFormat.description.contains("Asia/Kolkata"))
        XCTAssertTrue(TimeFormat.description.contains("UTC+05:30"))

        TimeFormat.zone = TimeZone(identifier: "America/New_York")

        XCTAssertTrue(TimeFormat.description.contains("UTC-05:00") || TimeFormat.description.contains("UTC-04:00"))
    }

    func testMailRowsAreReportedInLocalTimeAtTheSameInstant() throws {
        TimeFormat.zone = TimeZone(identifier: "Asia/Kolkata")

        let fixture = try MailFixture()
        var filter = MailFilter()
        filter.mailboxID = 1
        filter.limit = 1

        let list = try fixture.database.messages(filter)[0]["date"]?.string ?? ""
        let read = try fixture.database.message(id: 1000, maxChars: 500)["date"]?.string ?? ""

        XCTAssertTrue(list.hasSuffix("+05:30"), list)
        XCTAssertEqual(list, read)

        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: list))

        XCTAssertEqual(instant.timeIntervalSinceNow, -3600, accuracy: 5)
    }

    func testInitializeInstructionsStateTheZone() async throws {
        TimeFormat.zone = TimeZone(identifier: "Europe/Gibraltar")

        let store = ConfigStore(config: Config())
        let handler = MCPHandler(tools: [], config: store, audit: AuditLog(url: nil))
        let response = try await rpc(handler, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        let text = response?["result"]?["instructions"]?.string ?? ""

        XCTAssertTrue(text.contains("Europe/Gibraltar"), text)
        XCTAssertTrue(text.contains("local time zone"), text)
    }
}

final class InstructionsTests: XCTestCase {
    func testInitializeTellsTheModelNotToBypassTheServerWithScripts() async throws {
        let handler = MCPHandler(tools: [], config: ConfigStore(config: Config()), audit: AuditLog(url: nil))
        let response = try await rpc(handler, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        let text = response?["result"]?["instructions"]?.string ?? ""

        XCTAssertTrue(text.contains("Never use osascript"), text)
        XCTAssertTrue(text.contains("bypasses the human approval"), text)
    }
}
