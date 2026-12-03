import XCTest
@testable import MacCPCore

final class CalendarDateTests: XCTestCase {
    func testParsesCommonISOForms() throws {
        let full = try CalendarListEventsTool.parseDate("2026-12-03T10:00:00Z")

        XCTAssertEqual(full.timeIntervalSince1970, 1_796_292_000, accuracy: 0.5)
        XCTAssertEqual(try CalendarListEventsTool.parseDate("2026-12-03T10:00:00.500Z").timeIntervalSince1970, 1_796_292_000.5, accuracy: 0.01)
        XCTAssertNoThrow(try CalendarListEventsTool.parseDate("2026-12-03"))
        XCTAssertNoThrow(try CalendarListEventsTool.parseDate("2026-12-03T10:00:00"))
    }

    func testRejectsNonsense() {
        XCTAssertThrowsError(try CalendarListEventsTool.parseDate("tomorrow"))
        XCTAssertThrowsError(try CalendarListEventsTool.parseDate("2026-13-45"))
    }
}
