import CryptoKit
import Foundation

/// Minimal RFC 6455 WebSocket codec (server side), clean-room implementation.
///
/// Why hand-rolled: one TCP port must serve plain HTTP (health / windows /
/// smoke page) *and* WebSocket upgrades for the PWA. Network.framework's
/// NWProtocolWebSocket owns the whole connection stack and cannot fall back
/// to HTTP on the same listener, so framing is done here over NWConnection.
/// No third-party dependency keeps the offline `swift build` story intact.
enum WebSocketCodec {
    static let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    static func acceptKey(for clientKey: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((clientKey + guid).utf8))
        return digest.withUnsafeBytes { Data($0).base64EncodedString() }
    }

    enum Opcode: UInt8 {
        case continuation = 0x0
        case text = 0x1
        case binary = 0x2
        case close = 0x8
        case ping = 0x9
        case pong = 0xA
    }

    /// Encode one server -> client frame (never masked, always FIN).
    static func encode(opcode: Opcode, payload: Data) -> Data {
        var frame = Data()
        frame.reserveCapacity(payload.count + 10)
        frame.append(0x80 | opcode.rawValue)
        switch payload.count {
        case 0..<126:
            frame.append(UInt8(payload.count))
        case 126...0xFFFF:
            frame.append(126)
            frame.append(UInt8((payload.count >> 8) & 0xFF))
            frame.append(UInt8(payload.count & 0xFF))
        default:
            frame.append(127)
            var length = UInt64(payload.count)
            for _ in 0..<8 {
                frame.append(UInt8((length >> 56) & 0xFF))
                length <<= 8
            }
        }
        frame.append(payload)
        return frame
    }
}

struct WSFrame: Equatable {
    var opcode: WebSocketCodec.Opcode
    var payload: Data
}

/// Incremental client -> server frame parser. Feed arbitrary TCP chunks;
/// complete (reassembled) messages come out. Client frames must be masked
/// per RFC 6455 §5.3; unmasked frames are a protocol error.
final class WSFrameParser {
    enum ParseError: Error, Equatable {
        case unmaskedClientFrame
        case frameTooLarge
        case reservedOpcode
    }

    /// Hard cap so a broken/hostile client cannot grow memory unbounded.
    var maxPayloadBytes = 4 * 1024 * 1024

    private var buffer = Data()
    private var fragmentOpcode: WebSocketCodec.Opcode?
    private var fragmentPayload = Data()

    func feed(_ chunk: Data) throws -> [WSFrame] {
        buffer.append(chunk)
        var frames: [WSFrame] = []
        while let frame = try nextFrame() {
            switch frame.opcode {
            case .ping, .pong, .close:
                frames.append(WSFrame(opcode: frame.opcode, payload: frame.payload)) // control frames are never fragmented
            case .text, .binary:
                if frame.fin {
                    frames.append(WSFrame(opcode: frame.opcode, payload: frame.payload))
                } else {
                    fragmentOpcode = frame.opcode
                    fragmentPayload = frame.payload
                }
            case .continuation:
                fragmentPayload.append(frame.payload)
                if fragmentPayload.count > maxPayloadBytes { throw ParseError.frameTooLarge }
                if frame.fin, let opcode = fragmentOpcode {
                    frames.append(WSFrame(opcode: opcode, payload: fragmentPayload))
                    fragmentOpcode = nil
                    fragmentPayload = Data()
                }
            }
        }
        return frames
    }

    private struct RawFrame {
        var fin: Bool
        var opcode: WebSocketCodec.Opcode
        var payload: Data
    }

    private func nextFrame() throws -> RawFrame? {
        guard buffer.count >= 2 else { return nil }
        let bytes = [UInt8](buffer)
        let fin = bytes[0] & 0x80 != 0
        guard let opcode = WebSocketCodec.Opcode(rawValue: bytes[0] & 0x0F) else {
            throw ParseError.reservedOpcode
        }
        let masked = bytes[1] & 0x80 != 0
        guard masked else { throw ParseError.unmaskedClientFrame }
        var length = UInt64(bytes[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard bytes.count >= offset + 2 else { return nil }
            length = UInt64(bytes[offset]) << 8 | UInt64(bytes[offset + 1])
            offset += 2
        } else if length == 127 {
            guard bytes.count >= offset + 8 else { return nil }
            length = 0
            for i in 0..<8 { length = length << 8 | UInt64(bytes[offset + i]) }
            offset += 8
        }
        guard length <= UInt64(maxPayloadBytes) else { throw ParseError.frameTooLarge }
        guard bytes.count >= offset + 4 else { return nil }
        let mask = Array(bytes[offset..<(offset + 4)])
        offset += 4
        guard bytes.count >= offset + Int(length) else { return nil }
        var payload = Data(count: Int(length))
        for i in 0..<Int(length) {
            payload[i] = bytes[offset + i] ^ mask[i % 4]
        }
        buffer.removeFirst(offset + Int(length))
        return RawFrame(fin: fin, opcode: opcode, payload: payload)
    }
}

/// Binary frame envelope for captured JPEGs (server -> client):
///   bytes 0-1  "XI" magic
///   byte  2    version (2; bridge-protocol-v2 §二)
///   bytes 3-4  JSON header length, UInt16 big-endian
///   then       JSON header with the unified v2 fields
///              {v:2, type:"frame", kind:"jpeg", id, sessionId, seq,
///               windowID, width, height, ts, quality, fps}
///              (tsMs is kept as a legacy mirror of ts)
///   then       JPEG bytes
/// One self-describing message keeps metadata and pixels in sync; the PWA
/// slices the JPEG into a Blob for an <img>/canvas without base64 overhead.
/// Readers must accept version 1 headers too (no v/type/kind/id/ts).
enum FrameEnvelope {
    static let version: UInt8 = 2

    static func pack(header: [String: Any], jpeg: Data) -> Data? {
        guard let headerData = JSONWire.encodeObject(header),
              headerData.count <= 0xFFFF else { return nil }
        var out = Data()
        out.reserveCapacity(5 + headerData.count + jpeg.count)
        out.append(contentsOf: [0x58, 0x49, version]) // "XI", v2
        out.append(UInt8((headerData.count >> 8) & 0xFF))
        out.append(UInt8(headerData.count & 0xFF))
        out.append(headerData)
        out.append(jpeg)
        return out
    }

    /// Split a packed frame back into header + JPEG. Used by the signaling
    /// bridge to re-chunk frames as frame-chunk messages; accepts v1 and v2.
    static func unpack(_ data: Data) -> (header: [String: Any], jpeg: Data)? {
        guard data.count >= 5, data[0] == 0x58, data[1] == 0x49,
              data[2] == 1 || data[2] == 2 else { return nil }
        let headerLength = Int(data[3]) << 8 | Int(data[4])
        guard data.count >= 5 + headerLength else { return nil }
        let headerData = data.subdata(in: 5..<(5 + headerLength))
        guard let header = (try? JSONSerialization.jsonObject(with: headerData))
                as? [String: Any] else { return nil }
        return (header, data.subdata(in: (5 + headerLength)..<data.count))
    }
}
