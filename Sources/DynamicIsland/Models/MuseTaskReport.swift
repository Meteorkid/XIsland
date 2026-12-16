import Foundation

/// Muse 桌面应用目前只有显式的文件上报。此格式由 X Island 定义，不是 Muse Code 的 hook。
struct MuseTaskReport: Equatable, Sendable {
    enum State: String, CaseIterable, Sendable {
        case running, waiting, approval, completed, failed

        var terminal: Bool { self == .completed || self == .failed }

        var sessionStatus: SessionStatus {
            switch self {
            case .running: .active
            case .waiting: .waitingAnswer
            case .approval: .waitingPermission
            case .completed: .completed
            case .failed: .error
            }
        }

        func label(chinese: Bool) -> String {
            switch self {
            case .running: chinese ? "Muse 正在处理" : "In progress in Muse"
            case .waiting: chinese ? "请在 Muse 中回答" : "Reply in Muse"
            case .approval: chinese ? "请在 Muse 中审批" : "Review in Muse"
            case .completed: chinese ? "Muse 任务已完成" : "Completed in Muse"
            case .failed: chinese ? "Muse 任务失败" : "Failed in Muse"
            }
        }
    }

    let task: String
    let sequence: Int
    let title: String
    let state: State
    var sessionID: String { "muse-" + task }

    static let directoryName = "XIsland-Muse"
    static let maxBytes = 2048
    static let definition = "muse-desktop-report-v1"
    static let bundleID = "com.meta.endo"

    // 每次更新写新文件。文件名提供稳定的任务标识和单调递增序号，无需交换账号或对话 ID。
    static func identity(_ name: String) -> (task: String, sequence: Int)? {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2] == "json", (6...48).contains(parts[0].utf8.count),
              parts[0].utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
              parts[0].first != "-", parts[0].last != "-",
              (1...6).contains(parts[1].count), let number = Int(parts[1]), number > 0,
              String(number) == parts[1] else { return nil }
        return (String(parts[0]), number)
    }

    static func decode(name: String, data: Data) -> MuseTaskReport? {
        guard let identity = identity(name), data.count <= maxBytes,
              let values = try? JSONDecoder().decode([String: String].self, from: data),
              values.count == 2, let raw = values["state"], let state = State(rawValue: raw),
              let text = values["title"], !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 96 else { return nil }
        return MuseTaskReport(task: identity.task, sequence: identity.sequence, title: title, state: state)
    }

    static func instructions(chinese: Bool) -> String {
        if chinese {
            return """
            请将以下规则用于本次对话里的任务。先在这台 Mac 的用户主目录中找到 XIsland-Muse 文件夹。仅当你能在这台 Mac 上写入该文件夹且我已允许时，才按以下方式上报。若做不到，请如实告诉我，不要改用云端文件或修改权限。
            先用新的随机任务编号写一份测试报告，标题用“Muse 接入测试”，state 用 completed。之后每个任务换一个新编号（12 位小写英文字母和数字），每次状态变化都新建一个 UTF-8 JSON 文件，命名为 编号.序号.json，同一任务沿用编号，序号从 1 递增。示例文件名 abc123def456.1.json，请勿复用示例编号。
            文件内容只写 {"title":"简短任务名","state":"running"}。开始用 running，等我回答用 waiting，待我批准用 approval，继续用 running，完成用 completed，失败用 failed。标题用同一个不超过 40 字的简短名称，不含个人信息、路径、原文、命令或密钥。不要覆盖或删除已有文件。请直接在 Muse 中向我请求批准，报告不代表授权。
            """
        }
        return """
        For tasks in this conversation, use the XIsland-Muse folder in my user home on this Mac only if I have allowed you to write there. If unavailable, tell me. Do not use cloud files or change permissions.
        First write a test report with a fresh task ID, title "Muse setup check" and state completed. For each subsequent task choose a new 12-character lowercase ASCII letter/digit ID. Keep that ID for the task and write a new UTF-8 file named ID.sequence.json on each state change, counting up from 1. Example: abc123def456.1.json. Never reuse the example ID.
        Write only {"title":"Brief task name","state":"running"}. Use running on start or resume, waiting for a question, approval for a decision, completed on success, and failed on failure. Keep the title consistent and under 40 characters. Omit personal data, full prompts, paths, commands and credentials. Never overwrite or delete existing files. Ask me for approvals in Muse. A report grants no permission.
        """
    }
}
