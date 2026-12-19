@testable import ErgonMCP
import Foundation
import Testing

/// The stdio reader: no line is held past its limit, and the lines around a long one arrive.
struct BoundedLineReaderTests {
    private func items(_ chunks: [Data], maximum: Int) throws -> (items: [BoundedLineReader.Item], peak: Int) {
        let pipe = Pipe()
        let writer = Thread {
            for chunk in chunks { pipe.fileHandleForWriting.write(chunk) }
            try? pipe.fileHandleForWriting.close()
        }
        writer.start()
        var reader = BoundedLineReader(fd: pipe.fileHandleForReading.fileDescriptor, maximum: maximum)
        var items: [BoundedLineReader.Item] = []
        while let item = reader.next() { items.append(item) }
        return (items, reader.peak)
    }

    @Test func aLongLineIsDroppedAsItArrivesAndReportedOnce() throws {
        let long = Data(repeating: 0x41, count: 5_000_000)
        let result = try items([Data("one\r\n".utf8), long, long, Data("\ntwo\n\nlast".utf8)], maximum: 1000)
        #expect(result.items == [.line("one"), .tooLong, .line("two"), .line(""), .line("last")])
        // Ten megabytes went by; at most the limit plus one read was ever held.
        #expect(result.peak <= 1000 + 65_536)
    }

    @Test func aLineAtTheLimitIsReadAndOneByteMoreIsNot() throws {
        let at = String(repeating: "a", count: 1000)
        #expect(try items([Data((at + "\n").utf8)], maximum: 1000).items == [.line(at)])
        #expect(try items([Data((at + "a\nnext\n").utf8)], maximum: 1000).items == [.tooLong, .line("next")])
    }

    @Test func aLongLineThatNeverEndsIsReportedOnceAndTheInputEnds() throws {
        #expect(try items([Data(repeating: 0x41, count: 300_000)], maximum: 1000).items == [.tooLong])
        #expect(try items([], maximum: 1000).items.isEmpty)
    }

    @Test func theRefusalIsOneLineOfJSONRPC() throws {
        let object = try #require(try JSONSerialization.jsonObject(with: Data(BoundedLineReader.refusal.utf8)) as? [String: Any])
        #expect(object["jsonrpc"] as? String == "2.0" && object["id"] is NSNull)
        #expect((object["error"] as? [String: Any])?["code"] as? Int == -32600)
    }
}
