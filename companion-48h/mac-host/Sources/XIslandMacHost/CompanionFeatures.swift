import CryptoKit
import Foundation

/// Protocol v2.2 additions (docs/bridge-protocol-v2.md §十), pure
/// Foundation so both pieces are unit-testable without transport:
///  - AttachmentStore: screenshot chunks from the phone reassembled
///    under hard size/count/rate bounds, magic-byte checked, sha256
///    verified, written to a private temp directory for paste/path
///    injection into the agent session.
///  - FollowRegistry: task follows (window/session) with categorized
///    pushes (supplement/approval/completion), mute switches and a
///    24h expiry. Muted or expired follows never interrupt the phone.

// MARK: - Attachment store

final class AttachmentStore {
    static let maxBytes = 8 * 1024 * 1024
    static let chunkRawBytes = 32 * 1024
    static let maxChunks = (maxBytes + chunkRawBytes - 1) / chunkRawBytes
    static let maxConcurrent = 2
    static let uploadTimeout: TimeInterval = 120
    static let fileRetention: TimeInterval = 24 * 60 * 60
    /// Mirror of the signaling wsAttachmentChunk bucket (900/min) so
    /// the direct DataChannel/local-WS path is bounded the same way.
    static let maxChunksPerMinute = 900
    static let mimeTypes: Set<String> = [
        "image/png", "image/jpeg", "image/webp", "image/gif",
        "image/heic", "image/heif",
    ]

    struct Stored {
        var attachmentId: String
        var url: URL
        var fileName: String
        var mime: String
        var totalBytes: Int
        var delivery: String // paste | path
        var caption: String?
        var sessionId: String?
    }

    enum StoreError: Error, Equatable, CustomStringConvertible {
        case badMeta(String)
        case unknownAttachment
        case duplicateAttachment
        case tooManyConcurrent
        case chunkOutOfRange
        case chunkConflict
        case rateLimited
        case incomplete(received: Int, expected: Int)
        case sizeMismatch
        case checksumMismatch
        case magicMismatch
        case writeFailed(String)

        var code: String {
            switch self {
            case .badMeta: return "attachment_bad_meta"
            case .unknownAttachment: return "attachment_unknown"
            case .duplicateAttachment: return "attachment_duplicate"
            case .tooManyConcurrent: return "attachment_too_many"
            case .chunkOutOfRange: return "attachment_chunk_range"
            case .chunkConflict: return "attachment_chunk_conflict"
            case .rateLimited: return "attachment_rate_limited"
            case .incomplete: return "attachment_incomplete"
            case .sizeMismatch: return "attachment_size_mismatch"
            case .checksumMismatch: return "attachment_checksum_mismatch"
            case .magicMismatch: return "attachment_magic_mismatch"
            case .writeFailed: return "attachment_write_failed"
            }
        }
        var description: String {
            switch self {
            case .badMeta(let why): return "bad attachment metadata: \(why)"
            case .unknownAttachment: return "unknown or expired attachment upload"
            case .duplicateAttachment: return "attachment id already uploading"
            case .tooManyConcurrent: return "too many concurrent attachment uploads"
            case .chunkOutOfRange: return "attachment chunk index/size out of range"
            case .chunkConflict: return "attachment chunk resent with different bytes"
            case .rateLimited: return "attachment chunk rate limit exceeded"
            case .incomplete(let received, let expected):
                return "attachment incomplete: \(received)/\(expected) chunks"
            case .sizeMismatch: return "attachment byte count does not match declaration"
            case .checksumMismatch: return "attachment sha256 mismatch"
            case .magicMismatch: return "attachment bytes do not match declared image type"
            case .writeFailed(let why): return "attachment write failed: \(why)"
            }
        }
    }

    private struct Entry {
        var name: String
        var mime: String
        var totalBytes: Int
        var count: Int
        var sha256: String?
        var delivery: String
        var caption: String?
        var sessionId: String?
        var createdAt: Date
        var parts: [Int: Data] = [:]
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var chunkTimes: [Date] = []
    let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("XIslandAttachments", isDirectory: true)
    }

    func begin(attachmentId: String, name: String?, mime: String?,
               totalBytes: Int?, count: Int?, sha256: String?,
               delivery: String?, caption: String?, sessionId: String?,
               now: Date = Date()) throws {
        let mime = (mime ?? "").lowercased()
        guard !attachmentId.isEmpty, attachmentId.count <= 128 else {
            throw StoreError.badMeta("attachmentId")
        }
        guard Self.mimeTypes.contains(mime) else {
            throw StoreError.badMeta("unsupported mime \(mime)")
        }
        guard let totalBytes = totalBytes, totalBytes > 0,
              totalBytes <= Self.maxBytes else {
            throw StoreError.badMeta("totalBytes must be 1...\(Self.maxBytes)")
        }
        let expectedCount = (totalBytes + Self.chunkRawBytes - 1)
            / Self.chunkRawBytes
        guard count == expectedCount, expectedCount <= Self.maxChunks else {
            throw StoreError.badMeta("count does not match totalBytes")
        }
        let delivery = delivery ?? "paste"
        guard delivery == "paste" || delivery == "path" else {
            throw StoreError.badMeta("delivery must be paste|path")
        }
        if let sha256 = sha256,
           !(sha256.count == 64
             && sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase })) {
            throw StoreError.badMeta("sha256 must be 64 lowercase hex chars")
        }
        lock.lock()
        defer { lock.unlock() }
        pruneLocked(now: now)
        if entries[attachmentId] != nil { throw StoreError.duplicateAttachment }
        if entries.count >= Self.maxConcurrent {
            throw StoreError.tooManyConcurrent
        }
        entries[attachmentId] = Entry(
            name: name ?? "screenshot", mime: mime, totalBytes: totalBytes,
            count: expectedCount, sha256: sha256, delivery: delivery,
            caption: caption.map { String($0.prefix(2000)) },
            sessionId: sessionId, createdAt: now)
    }

    /// Returns received chunk count. Duplicate identical chunks are
    /// idempotent (relay retries); conflicting bytes abort the upload.
    @discardableResult
    func addChunk(attachmentId: String, index: Int?, dataBase64: String?,
                  now: Date = Date()) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked(now: now)
        guard var entry = entries[attachmentId] else {
            throw StoreError.unknownAttachment
        }
        chunkTimes = chunkTimes.filter { now.timeIntervalSince($0) < 60 }
        if chunkTimes.count >= Self.maxChunksPerMinute {
            throw StoreError.rateLimited
        }
        guard let index = index, index >= 0, index < entry.count,
              let dataBase64 = dataBase64,
              let data = Data(base64Encoded: dataBase64),
              !data.isEmpty, data.count <= Self.chunkRawBytes else {
            throw StoreError.chunkOutOfRange
        }
        if let previous = entry.parts[index] {
            if previous == data { return entry.parts.count }
            entries.removeValue(forKey: attachmentId)
            throw StoreError.chunkConflict
        }
        chunkTimes.append(now)
        entry.parts[index] = data
        entries[attachmentId] = entry
        return entry.parts.count
    }

    func complete(attachmentId: String, now: Date = Date()) throws -> Stored {
        lock.lock()
        pruneLocked(now: now)
        guard let entry = entries.removeValue(forKey: attachmentId) else {
            lock.unlock()
            throw StoreError.unknownAttachment
        }
        lock.unlock()
        guard entry.parts.count == entry.count else {
            throw StoreError.incomplete(received: entry.parts.count,
                                        expected: entry.count)
        }
        var bytes = Data()
        bytes.reserveCapacity(entry.totalBytes)
        for index in 0..<entry.count {
            guard let part = entry.parts[index] else {
                throw StoreError.incomplete(received: entry.parts.count,
                                            expected: entry.count)
            }
            bytes.append(part)
        }
        guard bytes.count == entry.totalBytes else {
            throw StoreError.sizeMismatch
        }
        if let expected = entry.sha256 {
            let digest = SHA256.hash(data: bytes)
                .map { String(format: "%02x", $0) }.joined()
            guard digest == expected else { throw StoreError.checksumMismatch }
        }
        guard Self.magicMatches(bytes: bytes, mime: entry.mime) else {
            throw StoreError.magicMismatch
        }
        let fileName = Self.sanitizedFileName(
            attachmentId: attachmentId, name: entry.name, mime: entry.mime)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let url = directory.appendingPathComponent(fileName)
            try bytes.write(to: url, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: url.path)
            cleanupOldFiles(now: now)
            return Stored(attachmentId: attachmentId, url: url,
                          fileName: fileName, mime: entry.mime,
                          totalBytes: entry.totalBytes,
                          delivery: entry.delivery, caption: entry.caption,
                          sessionId: entry.sessionId)
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.writeFailed(error.localizedDescription)
        }
    }

    func cancel(attachmentId: String) {
        lock.lock()
        entries.removeValue(forKey: attachmentId)
        lock.unlock()
    }

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    private func pruneLocked(now: Date) {
        entries = entries.filter {
            now.timeIntervalSince($0.value.createdAt) <= Self.uploadTimeout
        }
    }

    /// Stored screenshots are session inputs, not an archive: files
    /// older than 24h are removed whenever a new one lands.
    func cleanupOldFiles(now: Date = Date()) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        for file in files {
            let modified = (try? file.resourceValues(
                forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            if let modified = modified,
               now.timeIntervalSince(modified) > Self.fileRetention {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    static func magicMatches(bytes: Data, mime: String) -> Bool {
        let head = [UInt8](bytes.prefix(16))
        switch mime {
        case "image/png":
            return head.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        case "image/jpeg":
            return head.starts(with: [0xFF, 0xD8, 0xFF])
        case "image/gif":
            return head.starts(with: [UInt8]("GIF8".utf8))
        case "image/webp":
            return head.count >= 12
                && Array(head[0..<4]) == [UInt8]("RIFF".utf8)
                && Array(head[8..<12]) == [UInt8]("WEBP".utf8)
        case "image/heic", "image/heif":
            guard head.count >= 12,
                  Array(head[4..<8]) == [UInt8]("ftyp".utf8) else { return false }
            let brand = String(bytes: head[8..<12], encoding: .ascii) ?? ""
            return ["heic", "heix", "hevc", "mif1", "msf1", "heim", "heis"]
                .contains(brand)
        default:
            return false
        }
    }

    static func sanitizedFileName(attachmentId: String, name: String,
                                  mime: String) -> String {
        let ext: String
        switch mime {
        case "image/png": ext = "png"
        case "image/jpeg": ext = "jpg"
        case "image/webp": ext = "webp"
        case "image/gif": ext = "gif"
        default: ext = "heic"
        }
        let stem = (name as NSString).deletingPathExtension
        let safe = stem.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar)
                || scalar == "-" || scalar == "_" {
                return Character(scalar)
            }
            return "-"
        }
        let trimmed = String(safe).trimmingCharacters(
            in: CharacterSet(charactersIn: "-"))
        let idPart = attachmentId.unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }
            .map(Character.init)
        let base = trimmed.isEmpty ? "screenshot" : String(trimmed.prefix(60))
        return "\(String(idPart.prefix(32)))-\(base).\(ext)"
    }
}

// MARK: - Task follow registry

final class FollowRegistry {
    static let categories: Set<String> = ["supplement", "approval", "completion"]
    static let ttl: TimeInterval = 24 * 60 * 60

    struct Follow: Equatable {
        var key: String
        var windowID: Int?
        var sessionId: String?
        var title: String
        var categories: Set<String>
        var createdAt: Date
        var expiresAt: Date

        func wireObject() -> [String: Any] {
            var object: [String: Any] = [
                "key": key, "title": title,
                "categories": categories.sorted(),
                "createdAt": createdAt.timeIntervalSince1970 * 1000,
                "expiresAt": expiresAt.timeIntervalSince1970 * 1000,
            ]
            if let windowID = windowID { object["windowID"] = windowID }
            if let sessionId = sessionId { object["sessionId"] = sessionId }
            return object
        }
    }

    struct Prefs: Equatable {
        var muted = false
        var mutedCategories: Set<String> = []
    }

    private let lock = NSLock()
    /// sink identity -> follow key -> follow
    private var follows: [ObjectIdentifier: [String: Follow]] = [:]
    private var prefs: [ObjectIdentifier: Prefs] = [:]

    static func key(windowID: Int?, sessionId: String?) -> String? {
        if let windowID = windowID { return "window:\(windowID)" }
        if let sessionId = sessionId, !sessionId.isEmpty {
            return "session:\(sessionId)"
        }
        return nil
    }

    /// Create or renew a follow (re-following resets the 24h clock).
    /// Nil when neither window nor session is given, or a category is
    /// unknown — the caller answers with an error, never guesses.
    @discardableResult
    func follow(sink: ObjectIdentifier, windowID: Int?, sessionId: String?,
                title: String?, categories: [String]?,
                now: Date = Date()) -> Follow? {
        guard let key = Self.key(windowID: windowID, sessionId: sessionId)
        else { return nil }
        let cats = categories.map(Set.init) ?? Self.categories
        guard cats.isSubset(of: Self.categories) else { return nil }
        let follow = Follow(
            key: key, windowID: windowID, sessionId: sessionId,
            title: String((title ?? "未命名任务").prefix(120)),
            categories: cats, createdAt: now,
            expiresAt: now.addingTimeInterval(Self.ttl))
        lock.lock()
        pruneLocked(now: now)
        follows[sink, default: [:]][key] = follow
        lock.unlock()
        return follow
    }

    @discardableResult
    func unfollow(sink: ObjectIdentifier, windowID: Int?,
                  sessionId: String?) -> Bool {
        guard let key = Self.key(windowID: windowID, sessionId: sessionId)
        else { return false }
        lock.lock()
        defer { lock.unlock() }
        return follows[sink]?.removeValue(forKey: key) != nil
    }

    @discardableResult
    func setPrefs(sink: ObjectIdentifier, muted: Bool?,
                  mutedCategories: [String]?) -> Prefs? {
        if let mutedCategories = mutedCategories,
           !Set(mutedCategories).isSubset(of: Self.categories) {
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        var current = prefs[sink] ?? Prefs()
        if let muted = muted { current.muted = muted }
        if let mutedCategories = mutedCategories {
            current.mutedCategories = Set(mutedCategories)
        }
        prefs[sink] = current
        return current
    }

    func prefs(for sink: ObjectIdentifier) -> Prefs {
        lock.lock()
        defer { lock.unlock() }
        return prefs[sink] ?? Prefs()
    }

    func follows(for sink: ObjectIdentifier, now: Date = Date()) -> [Follow] {
        lock.lock()
        pruneLocked(now: now)
        let list = (follows[sink] ?? [:]).values
            .sorted { $0.createdAt < $1.createdAt }
        lock.unlock()
        return list
    }

    func removeSink(_ sink: ObjectIdentifier) {
        lock.lock()
        follows.removeValue(forKey: sink)
        prefs.removeValue(forKey: sink)
        lock.unlock()
    }

    /// Sinks that should be interrupted for this event: followed the
    /// window/session, subscribed to the category, not muted (global
    /// or per-category), follow unexpired. Everyone else gets nothing
    /// — categorized pushes are opt-in, unlike approval cards.
    func recipients(category: String, windowID: Int?, sessionId: String?,
                    now: Date = Date()) -> [ObjectIdentifier] {
        guard Self.categories.contains(category) else { return [] }
        lock.lock()
        pruneLocked(now: now)
        var out: [ObjectIdentifier] = []
        for (sink, sinkFollows) in follows {
            let sinkPrefs = prefs[sink] ?? Prefs()
            if sinkPrefs.muted || sinkPrefs.mutedCategories.contains(category) {
                continue
            }
            let matched = sinkFollows.values.contains { follow in
                follow.categories.contains(category)
                    && ((windowID != nil && follow.windowID == windowID)
                        || (sessionId != nil && follow.sessionId == sessionId))
            }
            if matched { out.append(sink) }
        }
        lock.unlock()
        return out
    }

    private func pruneLocked(now: Date) {
        for sink in Array(follows.keys) {
            follows[sink] = follows[sink]?.filter { $0.value.expiresAt > now }
            if follows[sink]?.isEmpty == true { follows.removeValue(forKey: sink) }
        }
    }
}
