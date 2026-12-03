import XCTest
@testable import MacCPCore

final class JSONValueTests: XCTestCase {
    func testRoundTripPreservesStructureAndTypes() throws {
        let source = #"{"a":1,"b":[true,null,"x"],"c":{"d":2.5},"e":false}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(source.utf8))

        XCTAssertEqual(value["a"]?.int, 1)
        XCTAssertEqual(value["b"]?.array?.count, 3)
        XCTAssertEqual(value["b"]?.array?[0].bool, true)
        XCTAssertEqual(value["b"]?.array?[1], .null)
        XCTAssertEqual(value["c"]?["d"], .number(2.5))
        XCTAssertEqual(value["e"]?.bool, false)

        let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))

        XCTAssertEqual(again, value)
    }

    func testIntRejectsFractionsAndBoolIsNotNumber() {
        XCTAssertNil(JSONValue.number(1.5).int)
        XCTAssertNil(JSONValue.bool(true).int)
        XCTAssertNil(JSONValue.number(1).bool)
    }
}
