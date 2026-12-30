import CoreGraphics
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import VideoToolbox

/// ScreenCaptureKit single-window capture -> JPEG, latest-frame-wins.
///
/// Pipeline: SCStream (BGRA) -> sample handler queue -> if the encoder is
/// busy the frame is dropped and counted (never queued: for a live view a
/// stale frame is worthless) -> JPEG encode -> onFrame callback.
/// AdaptiveController watches encode cost / drops / client RTT and retunes
/// fps, quality and scale; stream reconfiguration is throttled to actual
/// fps/scale changes.
final class CaptureEngine: NSObject {
    var onFrame: ((CapturedFrame) -> Void)?
    var onStopped: ((String, UUID) -> Void)?
    /// Raw frame tap for the optional WebRTC video track. Set only
    /// when WebRTC is enabled; nil in the default build/run, in
    /// which case the capture path is byte-for-byte the old one.
    /// Called on the encode queue with each *changed* frame (static
    /// duplicates are filtered by the content digest), plus once per
    /// heartbeat with the last frame so a static window does not
    /// look like a frozen video track to the receiver.
    private var pixelTap: ((CVPixelBuffer, CMTime, String) -> Void)?
    var onPixelBuffer: ((CVPixelBuffer, CMTime, String) -> Void)? {
        get { stateLock.withLock { pixelTap } }
        set {
            stateLock.withLock {
                pixelTap = newValue
                lastContentDigest = nil
                if newValue == nil { lastPixelBuffer = nil }
            }
        }
    }

    private let encodeQueue = DispatchQueue(label: "xisland.machost.encode", qos: .userInitiated)
    private let stateLock = NSLock()
    private var stream: SCStream?
    private var controller: AdaptiveController
    private var maxWidth: Int
    private var source = CaptureSource.window(0)
    private var sessionId = ""
    private var captureRevision = UUID()
    private var windowPointSize = CGSize.zero
    private var seq: UInt64 = 0
    private var encoding = false
    private var capturedSinceReport = 0
    private var droppedSinceReport = 0
    private var lastRTTMs: Double?
    private var appliedFPS: Double = 0
    private var appliedScale: Double = 0
    private var lastFrame: CapturedFrame?
    private var lastFrameAt: Date?
    /// Retained for the WebRTC heartbeat re-push (see onPixelBuffer).
    private var lastPixelBuffer: CVPixelBuffer?
    /// Pixel digest of the last encoded frame. SCStream keeps delivering
    /// identical sample buffers for an unchanged window at the target rate
    /// (observed on macOS 27), so static content must be detected by
    /// comparison instead of waiting for the stream to go silent — otherwise
    /// duplicates refresh lastFrameAt forever and the heartbeat never fires.
    private var lastContentDigest: Data?
    private var heartbeatTimer: DispatchSourceTimer?
    /// Static windows emit almost no SCStream frames; re-send the last
    /// frame at this cadence so phones can tell static from dead.
    var heartbeatInterval: TimeInterval = 2.0

    private(set) var isRunning = false

    init(config: HostConfig) {
        controller = AdaptiveController(fps: config.initialFPS, quality: config.jpegQuality)
        maxWidth = config.maxWidth
        super.init()
    }

    // MARK: Lifecycle

    func start(input: WindowCatalog.CaptureInput, session: String, revision: UUID, maxWidth requestedMaxWidth: Int?, fps: Double?) async throws {
        await stop()
        stateLock.withLock {
            if let requestedMaxWidth = requestedMaxWidth {
                maxWidth = min(3840, max(320, requestedMaxWidth))
            }
            controller.override(fps: fps, quality: nil)
            source = input.source
            sessionId = session
            captureRevision = revision
            windowPointSize = input.frame.size
            seq = 0
        }

        let newStream = SCStream(filter: input.filter, configuration: makeConfiguration(), delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: encodeQueue)
        // 第一帧可能早于 startCapture() 返回，必须先安装新流，不能事后清空静帧。
        stateLock.withLock {
            stream = newStream
            lastFrame = nil
            lastFrameAt = nil
            lastPixelBuffer = nil
            lastContentDigest = nil
        }
        do {
            try await newStream.startCapture()
        } catch {
            stateLock.withLock { if stream === newStream { stream = nil } }
            throw error
        }
        try stateLock.withLock {
            guard stream === newStream else { throw CancellationError() }
            isRunning = true
            appliedFPS = controller.settings.fps
            appliedScale = controller.settings.scale
        }
        startHeartbeat()
    }

    private func startHeartbeat() {
        heartbeatTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: encodeQueue)
        timer.schedule(deadline: .now() + heartbeatInterval,
                       repeating: heartbeatInterval)
        timer.setEventHandler { [weak self] in self?.emitHeartbeatIfStale() }
        timer.resume()
        heartbeatTimer = timer
    }

    /// Pure decision, unit-tested: heartbeat only while running, after a
    /// real frame exists, and once the last frame is stale.
    static func shouldHeartbeat(isRunning: Bool, hasFrame: Bool,
                                lastFrameAge: TimeInterval?,
                                interval: TimeInterval) -> Bool {
        guard isRunning, hasFrame, let age = lastFrameAge else { return false }
        return age >= interval
    }

    private func emitHeartbeatIfStale() {
        stateLock.lock()
        let age = lastFrameAt.map { Date().timeIntervalSince($0) }
        // The timer fires on a fixed cadence while `lastFrameAt` is stamped
        // when a frame is emitted, so the measured age can land a hair under
        // the interval; without slack every other tick would be skipped (2s/4s).
        let threshold = heartbeatInterval * 0.9
        guard Self.shouldHeartbeat(isRunning: isRunning,
                                   hasFrame: lastFrame != nil,
                                   lastFrameAge: age,
                                   interval: threshold),
              var frame = lastFrame else {
            stateLock.unlock()
            return
        }
        seq += 1
        frame.seq = seq
        frame.isHeartbeat = true
        frame.timestampMs = Date().timeIntervalSince1970 * 1000
        lastFrameAt = Date()
        let heartbeatPixelBuffer = lastPixelBuffer
        let tap = pixelTap
        stateLock.unlock()
        if let heartbeatPixelBuffer = heartbeatPixelBuffer {
            tap?(heartbeatPixelBuffer,
                           CMTime(seconds: Date().timeIntervalSince1970,
                                  preferredTimescale: 1_000_000), frame.sessionId)
        }
        onFrame?(frame)
    }

    func stop() async {
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        let old = stateLock.withLock { () -> SCStream? in
            let old = stream
            stream = nil
            isRunning = false
            return old
        }
        if let old = old {
            try? await old.stopCapture()
        }
    }

    /// Client ack/pong round trip feeds the adaptive controller.
    func noteRTT(ms: Double) {
        stateLock.lock()
        lastRTTMs = ms
        stateLock.unlock()
    }

    func overrideQuality(fps: Double?, quality: Double?) {
        stateLock.lock()
        controller.override(fps: fps, quality: quality)
        stateLock.unlock()
        reconfigureIfNeeded()
    }

    var currentSettings: AdaptiveController.Settings {
        stateLock.lock()
        defer { stateLock.unlock() }
        return controller.settings
    }

    // MARK: Configuration

    private func outputSize() -> (width: Int, height: Int) {
        // Caller holds stateLock (or is in start() before publishing).
        let targetWidth = Double(maxWidth) * controller.settings.scale
        let pointWidth = max(1, Double(windowPointSize.width))
        let pointHeight = max(1, Double(windowPointSize.height))
        // Capture at up to 2x for Retina sharpness, capped by targetWidth.
        let width = min(pointWidth * 2, targetWidth)
        let height = width * pointHeight / pointWidth
        // Even dimensions keep JPEG/video tooling happy.
        return (max(2, Int(width) / 2 * 2), max(2, Int(height) / 2 * 2))
    }

    private func makeConfiguration() -> SCStreamConfiguration {
        stateLock.lock()
        let size = outputSize()
        let fps = controller.settings.fps
        stateLock.unlock()
        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps.rounded())))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.queueDepth = 3
        configuration.showsCursor = true
        configuration.capturesAudio = false
        return configuration
    }

    private func reconfigureIfNeeded() {
        stateLock.lock()
        let settings = controller.settings
        let currentStream = stream
        let needsUpdate = isRunning && currentStream != nil
            && (abs(settings.fps - appliedFPS) >= 1 || abs(settings.scale - appliedScale) >= 0.05)
        if needsUpdate {
            appliedFPS = settings.fps
            appliedScale = settings.scale
        }
        stateLock.unlock()
        guard needsUpdate, let currentStream = currentStream else { return }
        let configuration = makeConfiguration()
        Task {
            try? await currentStream.updateConfiguration(configuration)
        }
    }
}

// MARK: - SCStreamOutput / SCStreamDelegate

extension CaptureEngine: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let digest = Self.contentDigest(pixelBuffer)

        stateLock.lock()
        guard self.stream === stream else { stateLock.unlock(); return }
        capturedSinceReport += 1
        // Unchanged content: drop the duplicate and let the heartbeat timer
        // re-send the last frame (marked heartbeat:true) once it goes stale.
        if let digest = digest, digest == lastContentDigest {
            stateLock.unlock()
            return
        }
        // WebRTC tap before the JPEG-busy drop: the video encoder has
        // its own pacing/congestion control and must not inherit the
        // JPEG path's drops. No-op when WebRTC is off.
        let pixelBufferTap = pixelTap
        let session = sessionId
        if pixelBufferTap != nil { lastPixelBuffer = pixelBuffer }
        stateLock.unlock()
        pixelBufferTap?(pixelBuffer,
                        CMSampleBufferGetPresentationTimeStamp(sampleBuffer), session)
        stateLock.lock()
        guard self.stream === stream else { stateLock.unlock(); return }
        if encoding {
            droppedSinceReport += 1
            stateLock.unlock()
            return
        }
        encoding = true
        seq += 1
        let frameSeq = seq
        let quality = controller.settings.quality
        let fps = controller.settings.fps
        let currentSource = source
        let currentSession = sessionId
        let revision = captureRevision
        stateLock.unlock()

        let started = DispatchTime.now()
        let jpeg = JPEGEncoder.encode(pixelBuffer: pixelBuffer, quality: quality)
        let encodeMs = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000

        stateLock.lock()
        encoding = false
        guard self.stream === stream else { stateLock.unlock(); return }
        let droppedRatio = capturedSinceReport > 0
            ? Double(droppedSinceReport) / Double(capturedSinceReport) : 0
        if capturedSinceReport >= 30 {
            capturedSinceReport = 0
            droppedSinceReport = 0
        }
        let changed = controller.observe(encodeMs: encodeMs, rttMs: lastRTTMs,
                                         droppedRatio: droppedRatio,
                                         frameBytes: jpeg?.count ?? 0)
        stateLock.unlock()

        if let jpeg = jpeg {
            let frame = CapturedFrame(
                windowID: currentSource.windowID,
                seq: frameSeq,
                width: CVPixelBufferGetWidth(pixelBuffer),
                height: CVPixelBufferGetHeight(pixelBuffer),
                jpeg: jpeg,
                quality: quality,
                fps: fps,
                encodeMs: encodeMs,
                timestampMs: Date().timeIntervalSince1970 * 1000,
                sessionId: currentSession, revision: revision, displayID: currentSource.displayID
            )
            stateLock.lock()
            guard self.stream === stream else { stateLock.unlock(); return }
            lastFrame = frame
            lastFrameAt = Date()
            lastContentDigest = digest
            stateLock.unlock()
            // Start the 2s staleness window from this fresh frame so the
            // first heartbeat lands one interval after the last change.
            heartbeatTimer?.schedule(deadline: .now() + heartbeatInterval,
                                     repeating: heartbeatInterval)
            onFrame?(frame)
        }
        if changed { reconfigureIfNeeded() }
    }

    private static func contentDigest(_ pixelBuffer: CVPixelBuffer) -> Data? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let count = CVPixelBufferGetBytesPerRow(pixelBuffer) * CVPixelBufferGetHeight(pixelBuffer)
        guard count > 0 else { return nil }
        let data = Data(bytesNoCopy: base, count: count, deallocator: .none)
        return Data(SHA256.hash(data: data))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        stateLock.lock()
        guard self.stream === stream else { stateLock.unlock(); return }
        isRunning = false
        self.stream = nil
        let revision = captureRevision
        stateLock.unlock()
        onStopped?(String(describing: error), revision)
    }
}

/// CVPixelBuffer -> JPEG via VideoToolbox CGImage + ImageIO quality control.
enum JPEGEncoder {
    static func encode(pixelBuffer: CVPixelBuffer, quality: Double) -> Data? {
        var cgImage: CGImage?
        let status = VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &cgImage)
        guard status == noErr, let image = cgImage else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
