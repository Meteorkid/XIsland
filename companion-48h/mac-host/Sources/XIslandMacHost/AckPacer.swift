/// Ack-driven adaptive pacing for the degraded frame-chunk channel.
///
/// Pure logic, no platform dependencies and no internal clock: every
/// entry point takes an injected monotonic `now` in seconds, so the
/// whole state machine is unit-testable with synthetic time.
///
/// Why ack-driven: the old fixed 400 ms trickle (2.5 fps) was sized for
/// the room service's message bucket, not for the actual path. Frame
/// acks already come back from the guest, so the send interval can
/// follow the observed round trip instead:
///
///   interval target = clamp(rttEWMA / maxInFlight, min, max)
///
/// Dividing by the in-flight window keeps the window just full: at
/// 200 ms RTT two frames in flight sustain one send per 100 ms; at
/// 800 ms RTT the interval backs off to the 400 ms cap (2.5 fps, the
/// old fixed rate) instead of piling stale frames into the relay.
///
/// Two hard guards sit on top of the adaptive interval:
///
/// - Chunk budget: the effective interval for a frame is at least
///   chunkCount * 40 ms, i.e. at most 25 chunks/s sustained, safely
///   under the room bucket (1800/min = 30 chunks/s). This floor wins
///   over the 400 ms cap for very large frames: a 15-chunk frame
///   waits 600 ms rather than bursting the bucket.
/// - In-flight window: at most `maxInFlight` unacked frames. A send
///   that would exceed the window while the oldest unacked frame is
///   younger than `ackTimeout` is deferred — dropped, never queued
///   (latest-frame-wins; the next captured frame retries).
///
/// Ack timeout: an unacked frame older than `ackTimeout` (600 ms) is
/// presumed lost. It is pruned from the window and the interval backs
/// off (x1.5, capped), but sending resumes immediately subject to the
/// widened interval — a dead ack path degrades to a slow trickle,
/// never a stall. Repeated timeouts keep widening toward the cap.
struct AckPacer {
    struct Config {
        /// Starting interval before any ack sample: 200 ms = 5 fps.
        /// At the usual <=3 chunks/frame that is <=15 chunks/s, half
        /// the room bucket, so startup cannot trip the rate limit
        /// while the first RTT samples are still in flight.
        var initialInterval = 0.2
        /// Fastest adaptive interval (10 fps) however low RTT goes;
        /// the chunk budget floor usually binds first anyway.
        var minInterval = 0.1
        /// Slowest adaptive interval (2.5 fps, the old fixed rate).
        var maxInterval = 0.4
        /// Per-chunk budget: 40 ms/chunk = 25 chunks/s ceiling.
        var chunkInterval = 0.04
        /// Unacked frames allowed in flight at once.
        var maxInFlight = 2
        /// Age after which an unacked frame is presumed lost.
        var ackTimeout = 0.6
        /// EWMA weight of each new RTT sample.
        var rttEWMAAlpha = 0.25
        /// Fraction of the gap to the target interval closed per ack;
        /// damps interval swings on top of the EWMA smoothing.
        var intervalSmoothing = 0.5
        /// Interval multiplier applied once per ack-timeout batch.
        var timeoutBackoffFactor = 1.5
    }

    let config: Config
    /// Current adaptive interval in seconds, before the per-frame
    /// chunk-budget floor (see effectiveInterval).
    private(set) var interval: Double
    /// Smoothed ack round trip in seconds; nil until the first ack
    /// for a frame this pacer actually sent.
    private(set) var rttEWMA: Double?

    private var inFlight: [(seq: UInt64, sentAt: Double)] = []
    private var lastSentAt: Double?

    var inFlightCount: Int { inFlight.count }

    init(config: Config = Config()) {
        self.config = config
        self.interval = Self.clamp(config.initialInterval,
                                   config.minInterval, config.maxInterval)
    }

    /// Interval that must elapse since the previous send before a
    /// frame of `chunkCount` chunks may go out. The chunk-budget
    /// floor can exceed maxInterval for large frames (see header).
    func effectiveInterval(chunkCount: Int) -> Double {
        max(interval, Double(max(1, chunkCount)) * config.chunkInterval)
    }

    /// Decide whether a frame may be sent now, and if so record it as
    /// in flight. A denied frame is dropped by the caller, not
    /// queued: nothing is recorded, so the next (newer) frame is
    /// judged on its own. Pruning timed-out frames — and the backoff
    /// that comes with it — happens here because frame arrivals are
    /// the pacer's only regular heartbeat.
    mutating func tryAcquire(seq: UInt64, chunkCount: Int, now: Double) -> Bool {
        pruneTimedOut(now: now)
        // Window full of still-plausibly-alive frames: defer. After
        // pruning, anything left is younger than ackTimeout (given a
        // monotonic clock), so this is exactly the over-window case.
        guard inFlight.count < max(1, config.maxInFlight) else { return false }
        if let lastSentAt = lastSentAt,
           now - lastSentAt < effectiveInterval(chunkCount: chunkCount) {
            return false
        }
        // A re-sent seq (should not happen) replaces its old entry
        // instead of double-counting against the window.
        inFlight.removeAll { $0.seq == seq }
        inFlight.append((seq: seq, sentAt: now))
        lastSentAt = now
        return true
    }

    /// Feed a guest frame ack. Returns true when the seq matched an
    /// in-flight frame; acks for frames sent over another transport
    /// (DataChannel) or already pruned as timed out are ignored, so
    /// they cannot distort the relay channel's RTT estimate.
    @discardableResult
    mutating func recordAck(seq: UInt64, now: Double) -> Bool {
        guard let index = inFlight.firstIndex(where: { $0.seq == seq }) else {
            return false
        }
        let sentAt = inFlight.remove(at: index).sentAt
        let rtt = now - sentAt
        guard rtt >= 0 else { return true }
        // A very late ack (backgrounded guest tab) still signals a
        // slow path, but one multi-second sample must not pin the
        // EWMA at the cap long after recovery: clamp the sample.
        let sample = min(rtt, config.ackTimeout * 2)
        if let ewma = rttEWMA {
            rttEWMA = ewma + (sample - ewma) * config.rttEWMAAlpha
        } else {
            rttEWMA = sample
        }
        let target = Self.clamp((rttEWMA ?? sample) / Double(max(1, config.maxInFlight)),
                                config.minInterval, config.maxInterval)
        interval += (target - interval) * config.intervalSmoothing
        interval = Self.clamp(interval, config.minInterval, config.maxInterval)
        return true
    }

    /// The room service explicitly rate-limited us: jump straight to
    /// the slowest interval. Acks will walk it back down if the path
    /// is actually healthy.
    mutating func noteRateLimited() {
        interval = config.maxInterval
    }

    /// Back to startup state (peer left / disconnected): the next
    /// guest may be on a completely different path, so neither the
    /// RTT estimate nor the in-flight window carries over.
    mutating func reset() {
        interval = Self.clamp(config.initialInterval,
                              config.minInterval, config.maxInterval)
        rttEWMA = nil
        inFlight.removeAll()
        lastSentAt = nil
    }

    /// Drop frames unacked for at least ackTimeout and back the
    /// interval off once per batch. Pruning frees the window, so the
    /// send that triggered this can still go out (subject to the
    /// widened interval since the last send) — backoff, not stall.
    private mutating func pruneTimedOut(now: Double) {
        let before = inFlight.count
        inFlight.removeAll { now - $0.sentAt >= config.ackTimeout }
        guard inFlight.count < before else { return }
        interval = min(config.maxInterval,
                       max(interval * config.timeoutBackoffFactor,
                           interval + 0.05))
    }

    private static func clamp(_ value: Double, _ lower: Double,
                              _ upper: Double) -> Double {
        min(max(value, lower), upper)
    }
}
