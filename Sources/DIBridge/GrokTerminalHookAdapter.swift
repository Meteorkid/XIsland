import Foundation
import DIShared

/// Grok Terminal UI 使用 PascalCase 事件和 camelCase 字段。与窗口版的 Cursor 协议分别解析。
enum GrokTerminalHookAdapter {
    static func normalize(hookType: String, stdinData: [String: Any]?,
                          environment: [String: String] = ProcessInfo.processInfo.environment) throws -> DIMessage {
        guard let data = stdinData, JSONSerialization.isValidJSONObject(data),
              data["hookEventName"] as? String == hookType,
              let id = data["sessionId"] as? String, valid(id),
              environment["GROK_HOOK_EVENT"].map({ $0 == hookType }) ?? true,
              environment["GROK_SESSION_ID"].map({ $0 == id }) ?? true,
              let path = data["cwd"] as? String ?? data["workspaceRoot"] as? String,
              path.hasPrefix("/"), !path.utf8.contains(0) else {
            throw DIBridge.NativePayloadError.invalidField("Grok hook identity")
        }
        var message = DIMessage(type: .statusUpdate, sessionId: "grok_terminal-" + id)
        message.agentType = "grok_terminal"
        message.workingDir = path
        message.nativeEvent = hookType
        message.statusIsAssistantReply = false
        message.model = data["model"] as? String
        switch hookType {
        case "SessionStart", "UserPromptSubmit":
            message.type = .sessionStart
            if hookType == "UserPromptSubmit" { message.prompt = data["prompt"] as? String }
        case "PreToolUse", "PostToolUse", "PostToolUseFailure":
            guard let tool = data["toolName"] as? String, valid(tool) else {
                throw DIBridge.NativePayloadError.invalidField("toolName")
            }
            let call = data["toolCallId"] as? String
            let use = data["toolUseId"] as? String
            guard (call == nil || use == nil || call == use),
                  (data["toolCallId"] == nil || call.map(valid) == true),
                  (data["toolUseId"] == nil || use.map(valid) == true) else {
                throw DIBridge.NativePayloadError.invalidField("tool identity")
            }
            message.type = hookType == "PreToolUse" ? .toolStart : .toolComplete
            message.tool = tool
            message.toolCallId = call ?? use
            message.toolInput = DIBridge.outputText(data["toolInput"])
            if hookType != "PreToolUse" {
                let failed = hookType == "PostToolUseFailure"
                message.toolResult = DIBridge.outputText(failed ? data["error"] : data["toolResult"] ?? data["toolResponse"])
                if failed { message.observedState = "error" }
            }
        case "PermissionDenied":
            message.status = data["reason"] as? String ?? "Grok · PermissionDenied"
        case "Notification":
            message.status = data["message"] as? String
        case "Stop":
            message.observedState = "completionUnconfirmed"
            if let reply = data["lastAssistantMessage"] as? String, !reply.isEmpty {
                message.status = reply
                message.statusIsAssistantReply = true
            }
        case "StopFailure":
            message.status = DIBridge.outputText(data["error"]) ?? "Grok · StopFailure"
            message.observedState = "error"
        case "SessionEnd":
            message.type = .sessionEnd
            message.observedState = "completed"
        case "PreCompact": message.type = .contextCompact
        case "PostCompact": message.type = .recap
        case "SubagentStart", "SubagentStop":
            // 未提供可靠子会话 ID 时只保留事件，不能关闭主会话。
            message.status = "Grok · " + hookType
        default: throw DIBridge.NativePayloadError.invalidField("hookEventName")
        }
        return message
    }

    /// 终端还会读取 Claude/Cursor 的命令。仅在事件、会话与 Grok 的环境标记都吻合时抑制继承副本。
    static func isImportedCopy(agent: String, payload: [String: Any]?, environment: [String: String]) -> Bool {
        guard agent == "claude_code" || agent == "cursor",
              let event = environment["GROK_HOOK_EVENT"], !event.isEmpty,
              let session = environment["GROK_SESSION_ID"], valid(session),
              let payload else { return false }
        return payload["hookEventName"] as? String == event && payload["sessionId"] as? String == session
    }

    private static func valid(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.utf8.count <= 512 && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
}
