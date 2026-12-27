import Foundation
import DIShared

/// WorkBuddy 的 --resume 只接受会话 ID。发送前从头部已知的项目目录复核末条消息，
/// 拒绝过期回合、另一个工作区、未完成任务以及配置目录外的链接。不保存正文。
enum WorkBuddyReplyProof {
    static let script = "Contents/Resources/app.asar.unpacked/cli/dist/codebuddy-lite-wb.mjs"

    static func matches(_ target: QuickReplyTarget, home: URL) -> Bool {
        guard target.agent == .workBuddy, UUID(uuidString: target.nativeID) != nil,
              let folder = target.projectFolder, DIQuickReply.validProjectFolder(folder),
              let generation = target.turnID, !generation.isEmpty else { return false }
        let base = home.resolvingSymlinksInPath()
        var file = base
        for component in [".workbuddy", "projects", folder, target.nativeID + ".jsonl"] {
            file.appendPathComponent(component)
            var entry = stat()
            guard lstat(file.path, &entry) == 0, (entry.st_mode & S_IFMT) != S_IFLNK else { return false }
        }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var statBefore = stat()
        guard fstat(fd, &statBefore) == 0, (statBefore.st_mode & S_IFMT) == S_IFREG,
              statBefore.st_uid == getuid(), statBefore.st_nlink == 1, statBefore.st_size > 0 else { return false }
        do {
            let limit = 512 * 1024
            let size = Int(statBefore.st_size)
            try handle.seek(toOffset: UInt64(max(0, size - limit)))
            guard let bytes = try handle.read(upToCount: limit), bytes.count == min(limit, size),
                  bytes.last == 10, let line = bytes.split(separator: 10).last,
                  size <= limit || line.startIndex > 0,
                  let row = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  row["type"] as? String == "message", row["role"] as? String == "assistant",
                  row["status"] as? String == "completed", row["sessionId"] as? String == target.nativeID,
                  let cwd = row["cwd"] as? String, cwd == target.directory,
                  let baggage = (row["_meta"] as? [String: Any])?["baggage"] as? String else { return false }
            let parts = baggage.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            func unique(_ field: String, _ expected: String) -> Bool {
                parts.filter { $0.hasPrefix(field + "=") } == [field + "=" + expected]
            }
            var current = stat()
            return unique("codebuddy.session_id", target.nativeID)
                && unique("codebuddy.conversation_request_id", generation)
                && lstat(file.path, &current) == 0
                && current.st_ino == statBefore.st_ino && current.st_dev == statBefore.st_dev
                && current.st_size == statBefore.st_size && current.st_mtimespec.tv_sec == statBefore.st_mtimespec.tv_sec
                && current.st_mtimespec.tv_nsec == statBefore.st_mtimespec.tv_nsec
        } catch { return false }
    }
}
