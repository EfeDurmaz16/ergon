import Foundation
import Testing
@testable import ErgonVerify

@Suite("JSON comparison")
struct JSONComparisonTests {
    let value: JSON = ["a": [1, "1", true, nil, ["b": 2]]]

    @Test func equalAfterRoundTrip() throws {
        let text = try #require(String(data: try value.encoded(), encoding: .utf8))
        #expect(sameJSON(value, try JSON.parse(text)))
    }

    @Test(arguments: [
        #"{"a":[1,"1",true,null,{"b":2}],"extra":1}"#,
        #"{"a":[1,"1",true,null]}"#,
        #"{"a":["1","1",true,null,{"b":2}]}"#,
        #"{"a":[1,"1","true",null,{"b":2}]}"#,
        #"{"a":[1,"1",true,{},{"b":2}]}"#,
        #"{"a":[1.5,"1",true,null,{"b":2}]}"#,
        #"{"a":[1,"1",true,null,{"b":2,"c":null}]}"#,
        #"{"a":[1,"1",true,null,[2]]}"#,
        #"{"a":[{"b":2},null,true,"1",1]}"#,
    ])
    func differences(other: String) throws {
        #expect(!sameJSON(value, try JSON.parse(other)))
    }

    @Test func integerVersusFractionIsAWrongValue() throws {
        // JSON has one number kind, so 5 against 5.25 is a value difference.
        let mismatch = try #require(compareJSON(expected: 5, actual: 5.25))
        #expect(mismatch.kind == .value && !mismatch.isTypeMismatch)
        #expect(mismatch.description == "Wrong value at $: expected 5, got 5.25.")
        #expect(compareJSON(expected: 5.25, actual: 5)?.kind == .value)
        #expect(compareJSON(expected: 5, actual: "5")?.description == "Wrong type at $: expected number, got string \"5\".")
        // JSON text cannot tell 2 from 2.0 apart.
        #expect(try JSON.parse("2.0") == .integer(2))
        #expect(try JSON.parse("2e0") == .integer(2))
        #expect(sameJSON(try JSON.parse("[2.0]"), [2]))
        #expect(compareJSON(expected: 2.5, actual: 2.25)?.kind == .value)
    }

    @Test func scalarTypesAreExact() throws {
        #expect(compareJSON(expected: 0, actual: false)?.kind == .type)
        #expect(compareJSON(expected: "", actual: nil)?.kind == .type)
        #expect(compareJSON(expected: [], actual: [:])?.kind == .type)
        #expect(compareJSON(expected: true, actual: "true")?.kind == .type)
        #expect(compareJSON(expected: 1, actual: "1")?.kind == .type)
        #expect(try JSON.parse("true") == .bool(true))
        #expect(try JSON.parse("1") == .integer(1))
    }

    @Test func keySetsMustMatch() throws {
        let missing = try #require(compareJSON(expected: ["a": 1, "b": 2], actual: ["a": 1]))
        #expect(missing.kind == .missingKey && missing.expected == "b" && !missing.isTypeMismatch)
        let extra = try #require(compareJSON(expected: ["a": 1], actual: ["a": 1, "z": nil]))
        #expect(extra.kind == .extraKey && extra.actual == "z")
        #expect(sameJSON(["a": 1, "b": 2], try JSON.parse(#"{"b":2,"a":1}"#)))
    }

    @Test func arraysCompareInOrder() throws {
        #expect(compareJSON(expected: [1, 2], actual: [2, 1])?.path == "$[0]")
        let length = try #require(compareJSON(expected: [1, 2], actual: [1]))
        #expect(length.kind == .length && length.description == "Wrong value at $: expected 2 items, got 1.")
    }

    @Test func nestedPathsPointAtTheDifference() throws {
        let expected: JSON = ["title": "Swift", "pinned": false, "uses": 2, "tags": ["a"], "source": nil]
        let fraction = try #require(
            compareJSON(expected: expected, actual: ["title": "Swift", "pinned": false, "uses": 2.5, "tags": ["a"], "source": nil]))
        #expect(fraction.kind == .value && fraction.path == "$.uses")
        let wrongValue = try #require(
            compareJSON(expected: expected, actual: ["title": "Swift", "pinned": false, "uses": 2, "tags": ["b"], "source": nil]))
        #expect(wrongValue.kind == .value && wrongValue.path == "$.tags[0]")
        #expect(wrongValue.description == #"Wrong value at $.tags[0]: expected "a", got "b"."#)
    }

    @Test func documentValidity() {
        #expect(value.isValidDocument())
        #expect(!JSON.double(.nan).isValidDocument())
        #expect(!JSON.array([.double(.infinity)]).isValidDocument())
        var deep: JSON = 1
        for _ in 0..<33 { deep = [deep] }
        #expect(!deep.isValidDocument())
    }

    @Test func caseDecodesConnectInputKey() throws {
        let c = try JSONDecoder().decode(
            VerifyCase.self,
            from: Data(#"{"tool":"isNewer","input":{"candidate":"1.10.0"},"expected":true}"#.utf8))
        #expect(c == VerifyCase(tool: "isNewer", arguments: ["candidate": "1.10.0"], expected: true))
    }

    @Test func percentilesUseNearestRank() {
        #expect(percentile([], 50) == nil)
        #expect(percentile([5], 95) == 5)
        #expect(percentile([4, 1, 3, 2], 50) == 2)
        #expect(percentile(Array(1...20).map(Double.init), 95) == 19)
    }
}


@Suite("Shell words")
struct ShellWordTests {
    @Test func onlyASCIIScalarsAreBare() {
        #expect(ShellWord.isBare("Debug", also: "_-"))
        #expect(ShellWord.isBare("-skipMacroValidation", also: "-_=./:"))
        // One Character, two scalars: U+0D4E and `;`. A Character test called it a letter.
        #expect("\u{0D4E};".count == 1 && "\u{0D4E};".first!.isLetter)
        #expect(!ShellWord.isBare("\u{0D4E};", also: "-_=./:"))
        #expect(!ShellWord.isBare("é", also: ""))
        #expect(!ShellWord.isBare("", also: ""))
        #expect(ShellWord.shown("\u{0D4E};", also: "") == "'\u{0D4E};'")
        #expect(ShellWord.shown("it's", also: "") == "'it'\\''s'")
    }
}
