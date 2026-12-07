import ChromeWire
import Foundation
import Testing

@Suite struct FramingTests {
    @Test func roundTripsSeveralMessagesInOneChunk() throws {
        let a = Data(#"{"type":"tabs","n":1}"#.utf8)
        let b = Data(#"{"type":"reply","id":"x","ok":true}"#.utf8)
        let empty = Data()
        var decoder = FrameDecoder()
        let out = try decoder.append(Frame.encode(a) + Frame.encode(empty) + Frame.encode(b))
        #expect(out == [a, empty, b])
        #expect(decoder.pendingByteCount == 0)
    }

    @Test func headerIsLittleEndianLength() {
        let framed = Frame.encode(Data(repeating: 0x41, count: 258))
        #expect(Array(framed.prefix(4)) == [2, 1, 0, 0])
        #expect(framed.count == 262)
    }

    @Test func reassemblesAcrossPartialReads() throws {
        let messages = (0..<20).map { i in Data("{\"type\":\"m\",\"i\":\(i),\"pad\":\"\(String(repeating: "é", count: i * 7))\"}".utf8) }
        let stream = messages.reduce(Data()) { $0 + Frame.encode($1) }
        // Feed with every chunk size from 1 to 13 bytes.
        for size in 1...13 {
            var decoder = FrameDecoder()
            var got: [Data] = []
            var i = 0
            while i < stream.count {
                let end = min(i + size, stream.count)
                got += try decoder.append(stream[i..<end])
                i = end
            }
            #expect(got == messages, "chunk size \(size)")
            #expect(decoder.pendingByteCount == 0)
        }
    }

    @Test func rejectsOversizedHeaderBeforeReadingTheBody() {
        var decoder = FrameDecoder()
        let n = UInt32(Frame.maxMessageBytes + 1)
        let header = withUnsafeBytes(of: n.littleEndian) { Data($0) }
        #expect(throws: FrameError.oversized(Frame.maxMessageBytes + 1)) { try decoder.append(header) }
    }

    @Test func acceptsAHeaderAtExactlyTheLimitAndWaitsForTheBody() throws {
        var decoder = FrameDecoder()
        let n = UInt32(Frame.maxMessageBytes)
        let header = withUnsafeBytes(of: n.littleEndian) { Data($0) }
        #expect(try decoder.append(header).isEmpty)
        #expect(decoder.pendingByteCount == 4)
    }

    @Test func smallerLimitsApply() {
        var decoder = FrameDecoder(maxMessageBytes: 10)
        #expect(throws: FrameError.oversized(11)) { try decoder.append(Frame.encode(Data(count: 11))) }
    }

    @Test func readsTheTypeCheaply() {
        #expect(wireMessageType(Data(#"{"type":"history","items":[]}"#.utf8)) == "history")
        #expect(wireMessageType(Data(#"{"id":"1","type":"reply"}"#.utf8)) == "reply")  // fallback parse
        #expect(wireMessageType(Data("not json".utf8)) == nil)
    }
}
