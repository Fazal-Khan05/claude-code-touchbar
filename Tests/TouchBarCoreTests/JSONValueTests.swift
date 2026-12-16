import XCTest
@testable import TouchBarCore

final class JSONValueTests: XCTestCase {
    func testReadsNestedValuesByKeyAndIndex() throws {
        let v = try XCTUnwrap(JSONValue.parse(#"{"a":{"b":[1,"x",true,null]},"n":2.5}"#))
        XCTAssertEqual(v["a"]?["b"]?[0]?.int, 1)
        XCTAssertEqual(v["a"]?["b"]?[1]?.string, "x")
        XCTAssertEqual(v["a"]?["b"]?[2]?.bool, true)
        XCTAssertEqual(v["a"]?["b"]?[3], .null)
        XCTAssertEqual(v["n"]?.double, 2.5)
        XCTAssertNil(v["missing"])
        XCTAssertNil(v["a"]?["b"]?[9])
    }

    func testBooleansAreNotConfusedWithNumbers() throws {
        let v = try XCTUnwrap(JSONValue.parse(#"{"t":true,"one":1}"#))
        XCTAssertEqual(v["t"], .bool(true))
        XCTAssertEqual(v["one"], .number(1))
        XCTAssertNil(v["t"]?.int)
        XCTAssertNil(v["one"]?.bool)
    }

    func testSerializationRoundTripsUnchanged() throws {
        let text = #"{"questions":[{"question":"Pick one?","options":[{"label":"A"},{"label":"B"}],"multiSelect":false}],"count":3}"#
        let v = try XCTUnwrap(JSONValue.parse(text))
        XCTAssertEqual(JSONValue.parse(v.serialized()), v)
    }

    func testIntegersSerializeWithoutDecimalPoint() {
        XCTAssertEqual(JSONValue.object(["n": .number(5)]).serialized(), #"{"n":5}"#)
    }

    func testSerializedTextNeverContainsANewline() {
        // The socket protocol is one JSON document per line, so a raw newline would split a message.
        let v = JSONValue.object(["command": .string("echo a\necho b")])
        XCTAssertFalse(v.serialized().contains("\n"))
        XCTAssertEqual(JSONValue.parse(v.serialized()), v)
    }

    func testInvalidJSONIsRejected() {
        XCTAssertNil(JSONValue.parse("{nope"))
        XCTAssertNil(JSONValue.parse(""))
    }
}
