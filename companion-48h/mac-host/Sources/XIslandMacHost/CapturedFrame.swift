import Foundation

/// One encoded frame ready for the wire.
struct CapturedFrame {
    var windowID: UInt32
    var seq: UInt64
    var width: Int
    var height: Int
    var jpeg: Data
    var quality: Double
    var fps: Double
    /// JPEG encode duration on the Mac (heartbeat re-sends keep the
    /// original frame's value). Feeds stats.avgEncodeMs.
    var encodeMs: Double = 0
    var timestampMs: Double
    /// True when this is a re-sent last frame (static window heartbeat),
    /// not fresh capture. Clients show "static" instead of "frozen".
    var isHeartbeat: Bool = false
    var sessionId: String = ""
    var revision = UUID()
    var displayID: UInt32?
}
