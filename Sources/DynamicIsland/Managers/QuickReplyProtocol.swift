import Foundation

/// 一次调用只对应一个原生会话和一份输入，不读取“最近的会话”。
struct QuickReplyProtocol {
    typealias Object = [String: Any]
    enum Step {
        case wait
        case write([Object])
        case submit(Object)
        case accepted
        case rejected(QuickReplyResult)
        case finished(Bool)
    }

    let target: QuickReplyTarget
    let text: String
    private let messageID = UUID().uuidString.lowercased()
    private var request = 1
    private var turnID: String?
    private var initialized = false
    private var replayed = false
    private(set) var accepted = false

    init(target: QuickReplyTarget, text: String) {
        self.target = target
        self.text = text
    }

    var arguments: [String] {
        if target.agent == .codex { return ["app-server", "--stdio"] }
        return ["--print", "--resume", target.nativeID, "--input-format", "stream-json",
                "--output-format", "stream-json", "--verbose", "--replay-user-messages"]
    }

    var start: Step {
        if target.agent == .claudeCode || target.agent == .workBuddy {
            return .submit(["type": "user", "session_id": target.nativeID, "uuid": messageID,
                            "parent_tool_use_id": NSNull(), "message": ["role": "user", "content": text]])
        }
        return .write([["id": 1, "method": "initialize", "params": [
            "clientInfo": ["name": "xisland-quick-reply", "version": "1"]]]])
    }

    mutating func receive(_ frame: Object) -> Step {
        if target.agent == .claudeCode || target.agent == .workBuddy { return streamClient(frame) }
        if let method = frame["method"] as? String {
            // 原生交互不能由快捷回复代为批准。普通事件继续由原有 hooks 处理。
            if let id = frame["id"] {
                return .write([["id": id, "error": ["code": -32601, "message": "Interaction unavailable"]]])
            }
            guard method == "turn/completed", let params = frame["params"] as? Object,
                  params["threadId"] as? String == target.nativeID,
                  let turn = params["turn"] as? Object, let turnID, turn["id"] as? String == turnID
            else { return .wait }
            return .finished(turn["status"] as? String == "completed")
        }
        guard let number = frame["id"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number == NSNumber(value: request), !accepted else { return .wait }
        guard frame["error"] == nil, let result = frame["result"] as? Object else {
            return .rejected(request == 4 ? .uncertain : .unavailable)
        }
        request += 1
        switch request {
        case 2:
            return .write([["method": "initialized"], ["id": 2, "method": "thread/resume",
                "params": ["threadId": target.nativeID, "excludeTurns": true]]])
        case 3:
            guard let thread = result["thread"] as? Object, thread["id"] as? String == target.nativeID,
                  sameDirectory(thread["cwd"]), sameDirectory(result["cwd"]),
                  thread["ephemeral"] as? Bool == false, (thread["status"] as? Object)?["type"] as? String == "idle"
            else { return .rejected(.changed) }
            // 只取最后一轮的身份和状态，不把长历史和工具结果搬进灵动岛。
            return .write([["id": 3, "method": "thread/turns/list", "params": [
                "threadId": target.nativeID, "limit": 1, "sortDirection": "desc", "itemsView": "notLoaded"]]])
        case 4:
            guard let turns = result["data"] as? [Object], turns.count == 1, let last = turns.first,
                  let id = last["id"] as? String, !id.isEmpty, last["status"] as? String == "completed",
                  target.turnID == id else { return .rejected(.changed) }
            return .submit(["id": 4, "method": "turn/start", "params": [
                "threadId": target.nativeID, "clientUserMessageId": messageID,
                "input": [["type": "text", "text": text]]]])
        case 5:
            guard let turn = result["turn"] as? Object, let id = turn["id"] as? String, !id.isEmpty,
                  id != target.turnID, turn["status"] as? String == "inProgress" else { return .rejected(.uncertain) }
            turnID = id
            accepted = true
            return .accepted
        default: return .wait
        }
    }

    /// macOS 的 /var 和 /private/var 可能指向同一目录，仍需核实两端都是该目录。
    private func sameDirectory(_ value: Any?) -> Bool {
        guard let path = value as? String, path.hasPrefix("/"), !path.utf8.contains(0) else { return false }
        if path == target.directory { return true }
        var source = stat(), expected = stat()
        return stat(path, &source) == 0 && stat(target.directory, &expected) == 0
            && source.st_dev == expected.st_dev && source.st_ino == expected.st_ino
            && (source.st_mode & S_IFMT) == S_IFDIR
    }

    private mutating func streamClient(_ frame: Object) -> Step {
        let type = frame["type"] as? String
        if type == "control_request" { return .rejected(.uncertain) }
        guard type == "user" || type == "result" || (type == "system" && frame["subtype"] as? String == "init")
        else { return .wait }
        guard frame["session_id"] as? String == target.nativeID else { return .rejected(.uncertain) }
        if type == "result" {
            return .finished(accepted && frame["is_error"] as? Bool == false && frame["subtype"] as? String == "success")
        }
        if type == "system" {
            if target.agent == .workBuddy && !sameDirectory(frame["cwd"]) { return .rejected(.uncertain) }
            initialized = true
        }
        // 同一会话的后续 user 帧还承载工具结果。首次回显核对结束后只跟踪结束状态。
        if type == "user", accepted { return .wait }
        if type == "user", let message = frame["message"] as? Object, message["role"] as? String == "user" {
            if target.agent == .workBuddy {
                // 2.185 为回放帧重新分配 UUID。必须在同一子进程收到对应会话的逐字单块回执。
                guard initialized, frame["isReplay"] as? Bool == true, frame["parent_tool_use_id"] is NSNull,
                      let uuid = frame["uuid"] as? String, UUID(uuidString: uuid) != nil,
                      let parts = message["content"] as? [Object], parts.count == 1,
                      parts[0]["type"] as? String == "text", parts[0]["text"] as? String == text
                else { return .rejected(.uncertain) }
                replayed = true
            } else if frame["uuid"] as? String == messageID, message["content"] as? String == text {
                replayed = true
            }
        }
        if initialized && replayed && !accepted {
            accepted = true
            return .accepted
        }
        return .wait
    }
}
