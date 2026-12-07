import Testing

@testable import ClaudeSource

@Suite struct PrefixScannerTests {
    func scan(_ s: String, _ keys: Set<String>) -> PrefixScanner.Result {
        PrefixScanner.scan(Array(s.utf8), wanted: keys)
    }

    @Test func readsTopLevelScalarsAndSkipsTheRest() {
        let r = scan(
            #"{"a": "x", "nested": {"a": "inner", "b": [1, {"c": "}"}]}, "b": 12.5, "c": true, "d": null, "e": ["p", "q"]}"#,
            ["a", "b", "c", "d", "e", "z"])
        #expect(r.values["a"] == .string("x"))
        #expect(r.values["b"] == .number(12.5))
        #expect(r.values["c"] == .bool(true))
        #expect(r.values["d"] == .null)
        #expect(r.values["e"] == .strings(["p", "q"]))
        #expect(r.values["z"] == nil)
        #expect(r.complete)
    }

    @Test func nestedKeysWithTheSameNameAreIgnored() {
        let r = scan(#"{"meta": {"title": "nested"}, "title": "top"}"#, ["title"])
        #expect(r.values["title"] == .string("top"))
    }

    @Test func decodesEscapesAndUnicode() {
        let r = scan(#"{"t": "a\"b\\c\/d\né🚀 café ünï"}"#, ["t"])
        #expect(r.values["t"] == .string("a\"b\\c/d\né🚀 café ünï"))
    }

    @Test func stopsQuietlyWhereTheBufferEnds() {
        let full = #"{"sessionId": "local_1", "lastActivityAt": 1790000000000, "title": "cut off here"#
        let r = scan(full, ["sessionId", "lastActivityAt", "title"])
        #expect(r.values["sessionId"] == .string("local_1"))
        #expect(r.values["lastActivityAt"] == .number(1_790_000_000_000))
        #expect(r.values["title"] == nil)
        #expect(!r.complete)
    }

    @Test func aNumberCutShortIsNotReported() {
        let r = scan(#"{"a": "x", "lastActivityAt": 17900"#, ["a", "lastActivityAt"])
        #expect(r.values["a"] == .string("x"))
        #expect(r.values["lastActivityAt"] == nil)
    }

    @Test func truncationInsideASkippedValueKeepsEarlierFields() {
        let r = scan(#"{"a": "x", "big": {"deep": ["unterminated \" quote"#, ["a", "b"])
        #expect(r.values["a"] == .string("x"))
        #expect(!r.complete)
    }

    @Test func garbageReturnsNothing() {
        #expect(scan("not json", ["a"]).values.isEmpty)
        #expect(scan("", ["a"]).values.isEmpty)
    }

    @Test func mixedArraysAreOther() {
        let r = scan(#"{"e": ["p", 1], "f": "after"}"#, ["e", "f"])
        #expect(r.values["e"] == .other)
        #expect(r.values["f"] == .string("after"))
    }
}
