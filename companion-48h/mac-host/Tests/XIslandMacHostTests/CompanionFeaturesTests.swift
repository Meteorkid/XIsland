import CryptoKit
import XCTest
@testable import XIslandMacHost

/// Protocol v2.2: attachment reassembly bounds and follow registry
/// (categories, mute, 24h expiry). Pure Foundation, no transport.
final class CompanionFeaturesTests: XCTestCase {

    private func tempStore() -> (AttachmentStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xisland-attach-test-\(UUID().uuidString)",
                                    isDirectory: true)
        return (AttachmentStore(directory: dir), dir)
    }

    private func pngBytes(_ count: Int) -> Data {
        var bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        while bytes.count < count { bytes.append(UInt8(bytes.count % 251)) }
        return bytes.prefix(count)
    }

    func testAttachmentRoundTripStoresPrivateFile() throws {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = pngBytes(AttachmentStore.chunkRawBytes + 17)
        let sha = SHA256.hash(data: bytes)
            .map { String(format: "%02x", $0) }.joined()
        try store.begin(attachmentId: "att-1", name: "截图 1.png",
                        mime: "image/png", totalBytes: bytes.count, count: 2,
                        sha256: sha, delivery: "path", caption: "看这里",
                        sessionId: "sess-1")
        // Out-of-order chunks + identical duplicate are fine.
        let second = bytes.subdata(in: AttachmentStore.chunkRawBytes..<bytes.count)
        let first = bytes.subdata(in: 0..<AttachmentStore.chunkRawBytes)
        try store.addChunk(attachmentId: "att-1", index: 1,
                           dataBase64: second.base64EncodedString())
        try store.addChunk(attachmentId: "att-1", index: 0,
                           dataBase64: first.base64EncodedString())
        try store.addChunk(attachmentId: "att-1", index: 0,
                           dataBase64: first.base64EncodedString())
        let stored = try store.complete(attachmentId: "att-1")
        XCTAssertEqual(stored.delivery, "path")
        XCTAssertEqual(stored.caption, "看这里")
        XCTAssertTrue(stored.fileName.hasSuffix(".png"))
        XCTAssertEqual(try Data(contentsOf: stored.url), bytes)
        let perms = try FileManager.default.attributesOfItem(
            atPath: stored.url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(perms?.intValue, 0o600)
    }

    func testAttachmentRejectsOversizeBadMimeAndCountMismatch() {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertThrowsError(try store.begin(
            attachmentId: "big", name: nil, mime: "image/png",
            totalBytes: AttachmentStore.maxBytes + 1, count: 257,
            sha256: nil, delivery: nil, caption: nil, sessionId: nil))
        XCTAssertThrowsError(try store.begin(
            attachmentId: "pdf", name: nil, mime: "application/pdf",
            totalBytes: 100, count: 1, sha256: nil, delivery: nil,
            caption: nil, sessionId: nil))
        XCTAssertThrowsError(try store.begin(
            attachmentId: "count", name: nil, mime: "image/png",
            totalBytes: 100, count: 2, sha256: nil, delivery: nil,
            caption: nil, sessionId: nil))
    }

    func testAttachmentChecksumAndMagicMismatchAbort() throws {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = pngBytes(64)
        try store.begin(attachmentId: "sha", name: nil, mime: "image/png",
                        totalBytes: bytes.count, count: 1,
                        sha256: String(repeating: "0", count: 64),
                        delivery: nil, caption: nil, sessionId: nil)
        try store.addChunk(attachmentId: "sha", index: 0,
                           dataBase64: bytes.base64EncodedString())
        XCTAssertThrowsError(try store.complete(attachmentId: "sha")) {
            XCTAssertEqual(($0 as? AttachmentStore.StoreError)?.code,
                           "attachment_checksum_mismatch")
        }
        // PNG bytes declared as JPEG: magic check catches the lie.
        try store.begin(attachmentId: "magic", name: nil, mime: "image/jpeg",
                        totalBytes: bytes.count, count: 1, sha256: nil,
                        delivery: nil, caption: nil, sessionId: nil)
        try store.addChunk(attachmentId: "magic", index: 0,
                           dataBase64: bytes.base64EncodedString())
        XCTAssertThrowsError(try store.complete(attachmentId: "magic")) {
            XCTAssertEqual(($0 as? AttachmentStore.StoreError)?.code,
                           "attachment_magic_mismatch")
        }
    }

    func testAttachmentIncompleteConflictAndTimeout() throws {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let bytes = pngBytes(AttachmentStore.chunkRawBytes + 1)
        try store.begin(attachmentId: "inc", name: nil, mime: "image/png",
                        totalBytes: bytes.count, count: 2, sha256: nil,
                        delivery: nil, caption: nil, sessionId: nil, now: t0)
        try store.addChunk(attachmentId: "inc", index: 0,
                           dataBase64: bytes.prefix(AttachmentStore.chunkRawBytes)
                               .base64EncodedString(), now: t0)
        XCTAssertThrowsError(try store.complete(attachmentId: "inc", now: t0)) {
            XCTAssertEqual(($0 as? AttachmentStore.StoreError)?.code,
                           "attachment_incomplete")
        }
        // Conflicting resend aborts the upload.
        try store.begin(attachmentId: "conflict", name: nil, mime: "image/png",
                        totalBytes: 64, count: 1, sha256: nil, delivery: nil,
                        caption: nil, sessionId: nil, now: t0)
        try store.addChunk(attachmentId: "conflict", index: 0,
                           dataBase64: pngBytes(64).base64EncodedString(),
                           now: t0)
        XCTAssertThrowsError(try store.addChunk(
            attachmentId: "conflict", index: 0,
            dataBase64: pngBytes(63).base64EncodedString(), now: t0)) {
            XCTAssertEqual(($0 as? AttachmentStore.StoreError)?.code,
                           "attachment_chunk_conflict")
        }
        // Uploads older than the timeout are forgotten.
        try store.begin(attachmentId: "stale", name: nil, mime: "image/png",
                        totalBytes: 64, count: 1, sha256: nil, delivery: nil,
                        caption: nil, sessionId: nil, now: t0)
        XCTAssertThrowsError(try store.addChunk(
            attachmentId: "stale", index: 0,
            dataBase64: pngBytes(64).base64EncodedString(),
            now: t0.addingTimeInterval(AttachmentStore.uploadTimeout + 1))) {
            XCTAssertEqual(($0 as? AttachmentStore.StoreError)?.code,
                           "attachment_unknown")
        }
    }

    func testFollowCategoriesMuteAndExpiry() {
        let registry = FollowRegistry()
        let sinkObject = NSObject()
        let otherObject = NSObject()
        let sink = ObjectIdentifier(sinkObject)
        let other = ObjectIdentifier(otherObject)
        _ = (sinkObject, otherObject) // keep identities alive
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let follow = registry.follow(
            sink: sink, windowID: 42, sessionId: "s1", title: "长任务",
            categories: ["completion", "approval"], now: t0)
        XCTAssertNotNil(follow)
        XCTAssertEqual(follow?.expiresAt.timeIntervalSince(t0),
                       FollowRegistry.ttl)
        XCTAssertNil(registry.follow(sink: sink, windowID: nil,
                                     sessionId: nil, title: nil,
                                     categories: nil, now: t0))
        XCTAssertNil(registry.follow(sink: sink, windowID: 1,
                                     sessionId: nil, title: nil,
                                     categories: ["spam"], now: t0))

        XCTAssertEqual(registry.recipients(category: "completion",
                                           windowID: 42, sessionId: nil,
                                           now: t0), [sink])
        XCTAssertEqual(registry.recipients(category: "supplement",
                                           windowID: 42, sessionId: nil,
                                           now: t0), [],
                       "unsubscribed category must not interrupt")
        XCTAssertEqual(registry.recipients(category: "completion",
                                           windowID: 99, sessionId: nil,
                                           now: t0), [])
        XCTAssertEqual(registry.recipients(category: "approval",
                                           windowID: nil, sessionId: "s1",
                                           now: t0), [sink])

        // Category mute, then global mute.
        _ = registry.setPrefs(sink: sink, muted: nil,
                              mutedCategories: ["completion"])
        XCTAssertEqual(registry.recipients(category: "completion",
                                           windowID: 42, sessionId: nil,
                                           now: t0), [])
        _ = registry.setPrefs(sink: sink, muted: true, mutedCategories: [])
        XCTAssertEqual(registry.recipients(category: "approval",
                                           windowID: 42, sessionId: nil,
                                           now: t0), [])
        _ = registry.setPrefs(sink: sink, muted: false, mutedCategories: [])

        // 24h expiry: after the TTL nobody is interrupted.
        XCTAssertEqual(registry.recipients(
            category: "completion", windowID: 42, sessionId: nil,
            now: t0.addingTimeInterval(FollowRegistry.ttl + 1)), [])
        XCTAssertTrue(registry.follows(
            for: sink, now: t0.addingTimeInterval(FollowRegistry.ttl + 1)).isEmpty)

        // Unfollow + sink removal.
        _ = registry.follow(sink: other, windowID: 42, sessionId: nil,
                            title: nil, categories: nil, now: t0)
        XCTAssertTrue(registry.unfollow(sink: other, windowID: 42,
                                        sessionId: nil))
        _ = registry.follow(sink: other, windowID: 42, sessionId: nil,
                            title: nil, categories: nil, now: t0)
        registry.removeSink(other)
        XCTAssertTrue(registry.follows(for: other, now: t0).isEmpty)
    }

    func testV22ScopeTable() {
        for kind in ["attachment-begin", "attachment-chunk",
                     "attachment-complete", "attachment-cancel",
                     "revokeDevice"] {
            XCTAssertEqual(GuestScopes.required(forControlKind: kind),
                           .inject, kind)
        }
        for kind in ["follow-task", "unfollow-task", "set-follow-prefs",
                     "listDevices"] {
            XCTAssertEqual(GuestScopes.required(forControlKind: kind),
                           .view, kind)
        }
        XCTAssertEqual(GuestScopes.requiredToReceive(kind: "attachment-result"),
                       .inject)
        XCTAssertEqual(GuestScopes.requiredToReceive(kind: "device-list"),
                       .view)
        XCTAssertEqual(GuestScopes.requiredToReceive(kind: "task-event",
                                                     category: "approval"),
                       .approve)
        XCTAssertEqual(GuestScopes.requiredToReceive(kind: "task-event",
                                                     category: "completion"),
                       .view)
    }
}
