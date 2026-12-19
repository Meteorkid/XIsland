import Foundation

/// Pure adaptive quality controller: trades frame rate, JPEG quality and
/// resolution scale against observed encode cost and client round-trip time.
///
/// Deliberately free of ScreenCaptureKit / Network types so it is unit
/// testable anywhere. The capture engine feeds it samples; it answers with
/// the settings to apply to the next frames. Adjustments are damped
/// (hysteresis + cooldown) so quality does not oscillate every frame.
struct AdaptiveController {
    struct Settings: Equatable {
        var fps: Double
        var quality: Double
        var scale: Double // multiplier on the configured max width, 0.4...1.0
    }

    private(set) var settings: Settings
    let fpsBounds: ClosedRange<Double> = 2...30
    let qualityBounds: ClosedRange<Double> = 0.35...0.85
    let scaleBounds: ClosedRange<Double> = 0.4...1.0

    private var samplesSinceChange = 0
    private var goodStreak = 0
    /// Minimum samples between two adjustments (at 15 fps ≈ 0.33 s).
    /// 8 samples made weak-network step-downs take ~0.53 s per notch and,
    /// combined with the old recovery gate, left the stream stuck at low
    /// fps long after the network recovered (see Tools/frame_bench.py).
    var cooldownSamples = 5

    init(fps: Double, quality: Double) {
        settings = Settings(
            fps: min(30, max(2, fps)),
            quality: min(0.85, max(0.35, quality)),
            scale: 1.0
        )
    }

    /// Target ceiling for one JPEG frame on the WS/chunk channel. Above
    /// this, chunk count and airtime grow faster than perceived quality.
    /// 96 KB = at most 3 signaling chunks (32 KB raw each); at the 400 ms
    /// trickle pacing that is 450 messages/min, inside the room service's
    /// 600/min limit. The old 140 KB allowed 5 chunks = 750/min.
    var frameBytesCeiling = 96_000

    /// Feed one delivered frame.
    /// - encodeMs: JPEG encode duration on the Mac.
    /// - rttMs: last client ack/pong round trip, if known.
    /// - droppedRatio: fraction of captured frames dropped because the
    ///   encoder or socket was still busy (0...1), windowed by the caller.
    /// Returns true when `settings` changed and the stream should reconfigure.
    @discardableResult
    mutating func observe(encodeMs: Double, rttMs: Double?, droppedRatio: Double,
                          frameBytes: Int = 0) -> Bool {
        samplesSinceChange += 1
        let frameBudgetMs = 1000.0 / settings.fps
        let encodeHeavy = encodeMs > frameBudgetMs * 0.7
        // Ack RTT includes phone decode/render, and on the signaling
        // trickle channel it routinely exceeds 350 ms without the LAN
        // path being weak; 450 ms avoids collapsing quality there.
        let networkHeavy = (rttMs ?? 0) > 450
        let dropping = droppedRatio > 0.25
        // Oversized frames: quality first (cheapest bytes), scale is
        // reserved for encode-bound pressure in stepDown.
        let bytesHeavy = frameBytes > frameBytesCeiling

        if encodeHeavy || networkHeavy || dropping || bytesHeavy {
            goodStreak = 0
            guard samplesSinceChange >= cooldownSamples else { return false }
            return stepDown(encodeHeavy: encodeHeavy && !bytesHeavy,
                            severeBytes: frameBytes > frameBytesCeiling * 3 / 2)
        }

        // Comfortable headroom: recover slowly, one notch at a time.
        // Recovery byte gate is 80% of the ceiling, not 50%: a normal
        // code window frame can sit between the two, which previously
        // blocked recovery forever after a weak-network episode.
        if encodeMs < frameBudgetMs * 0.3 && (rttMs ?? 0) < 120 && droppedRatio < 0.05
            && frameBytes < frameBytesCeiling * 4 / 5 {
            goodStreak += 1
            guard goodStreak >= cooldownSamples * 2, samplesSinceChange >= cooldownSamples else {
                return false
            }
            goodStreak = 0
            return stepUp()
        }
        goodStreak = 0
        return false
    }

    private mutating func stepDown(encodeHeavy: Bool, severeBytes: Bool = false) -> Bool {
        let before = settings
        if encodeHeavy && settings.scale > scaleBounds.lowerBound {
            // Encode cost is quadratic in pixels: shrink first.
            settings.scale = max(scaleBounds.lowerBound, settings.scale * 0.8)
        } else if settings.quality > qualityBounds.lowerBound + 0.01 {
            settings.quality = max(qualityBounds.lowerBound,
                                       settings.quality - (severeBytes ? 0.12 : 0.08))
        } else if settings.fps > fpsBounds.lowerBound {
            settings.fps = max(fpsBounds.lowerBound, (settings.fps * 0.75).rounded())
        } else if settings.scale > scaleBounds.lowerBound {
            settings.scale = max(scaleBounds.lowerBound, settings.scale * 0.8)
        }
        if settings != before { samplesSinceChange = 0 }
        return settings != before
    }

    private mutating func stepUp() -> Bool {
        let before = settings
        if settings.scale < scaleBounds.upperBound {
            settings.scale = min(scaleBounds.upperBound, settings.scale * 1.2)
        } else if settings.fps < 15 {
            // Smoothness first: restoring frame rate is what the hand
            // feels. The old order raised quality to 0.75 before fps,
            // so a stream degraded to 8 fps stayed there for ~24 s.
            settings.fps = min(15, settings.fps + 2)
        } else if settings.quality < 0.75 {
            settings.quality = min(0.75, settings.quality + 0.05)
        } else if settings.fps < 20 {
            settings.fps = min(20, settings.fps + 2)
        }
        if settings != before { samplesSinceChange = 0 }
        return settings != before
    }

    /// Manual override from the client (`setQuality` / start parameters).
    mutating func override(fps: Double?, quality: Double?) {
        if let fps = fps { settings.fps = min(fpsBounds.upperBound, max(fpsBounds.lowerBound, fps)) }
        if let quality = quality {
            settings.quality = min(qualityBounds.upperBound, max(qualityBounds.lowerBound, quality))
        }
        samplesSinceChange = 0
        goodStreak = 0
    }
}
