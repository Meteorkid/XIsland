import XCTest
@testable import XIslandMacHost

final class WebSocketTests: XCTestCase {
    /// RFC 6455 §1.3 worked example.
    func testAcceptKeyMatchesRFCExample() {
        XCTAssertEqual(
            WebSocketCodec.acceptKey(for: "dGhlIHNhbXBsZSBub25jZQ=="),
            "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
        )
    }

    func testEncodeSmallTextFrame() {
        let frame = WebSocketCodec.encode(opcode: .text, payload: Data("hi".utf8))
        XCTAssertEqual([UInt8](frame), [0x81, 0x02, 0x68, 0x69])
    }

    func testEncodeExtendedLengths() {
        let medium = WebSocketCodec.encode(opcode: .binary, payload: Data(count: 200))
        XCTAssertEqual([UInt8](medium.prefix(4)), [0x82, 126, 0x00, 0xC8])
        let large = WebSocketCodec.encode(opcode: .binary, payload: Data(count: 70_000))
        XCTAssertEqual(large[1], 127)
        XCTAssertEqual(large.count, 10 + 70_000)
    }

    /// Build a masked client frame the way a browser would.
    private func maskedClientFrame(opcode: UInt8, payload: Data, fin: Bool = true) -> Data {
        let mask: [UInt8] = [0x37, 0xFA, 0x21, 0x3D]
        var frame = Data()
        frame.append((fin ? 0x80 : 0x00) | opcode)
        if payload.count < 126 {
            frame.append(0x80 | UInt8(payload.count))
        } else {
            frame.append(0x80 | 126)
            frame.append(UInt8((payload.count >> 8) & 0xFF))
            frame.append(UInt8(payload.count & 0xFF))
        }
        frame.append(contentsOf: mask)
        for (index, byte) in payload.enumerated() {
            frame.append(byte ^ mask[index % 4])
        }
        return frame
    }

    func testParseMaskedTextFrameInChunks() throws {
        let parser = WSFrameParser()
        let wire = maskedClientFrame(opcode: 0x1, payload: Data("{\"type\":\"ping\"}".utf8))
        var frames: [WSFrame] = []
        for byte in wire {
            frames.append(contentsOf: try parser.feed(Data([byte])))
        }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?.opcode, .text)
        XCTAssertEqual(String(data: frames[0].payload, encoding: .utf8), "{\"type\":\"ping\"}")
    }

    func testParseFragmentedMessage() throws {
        let parser = WSFrameParser()
        var frames = try parser.feed(maskedClientFrame(opcode: 0x1, payload: Data("hel".utf8), fin: false))
        XCTAssertTrue(frames.isEmpty)
        frames = try parser.feed(maskedClientFrame(opcode: 0x0, payload: Data("lo".utf8)))
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(String(data: frames[0].payload, encoding: .utf8), "hello")
    }

    func testUnmaskedClientFrameIsRejected() {
        let parser = WSFrameParser()
        XCTAssertThrowsError(try parser.feed(Data([0x81, 0x02, 0x68, 0x69]))) { error in
            XCTAssertEqual(error as? WSFrameParser.ParseError, .unmaskedClientFrame)
        }
    }

    func testFrameEnvelopeLayout() throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let packed = try XCTUnwrap(FrameEnvelope.pack(
            header: ["seq": 7, "width": 1280], jpeg: jpeg
        ))
        XCTAssertEqual(packed[0], 0x58) // X
        XCTAssertEqual(packed[1], 0x49) // I
        XCTAssertEqual(packed[2], 0x02) // version (bridge-protocol-v2)
        let headerLength = Int(packed[3]) << 8 | Int(packed[4])
        let headerData = packed.subdata(in: 5..<(5 + headerLength))
        let header = try XCTUnwrap(
            JSONSerialization.jsonObject(with: headerData) as? [String: Any]
        )
        XCTAssertEqual(header["seq"] as? Int, 7)
        XCTAssertEqual(packed.suffix(4), jpeg)

        let unpacked = try XCTUnwrap(FrameEnvelope.unpack(packed))
        XCTAssertEqual(unpacked.header["seq"] as? Int, 7)
        XCTAssertEqual(unpacked.jpeg, jpeg)
        XCTAssertNil(FrameEnvelope.unpack(Data([0x58, 0x49, 0x09, 0, 0])))
    }
}
