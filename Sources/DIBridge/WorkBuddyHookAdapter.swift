import Foundation
import CryptoKit
import DIShared

/// WorkBuddy 5.7.6 安装包中验证的命令 hook；独立于 CodeBuddy CLI 合同。
enum WorkBuddyHookAdapter {
    static func normalize(hookType: String, stdinData: [String: Any]?) throws -> DIMessage {
        guard let data = stdinData, JSONSerialization.isValidJSONObject(data),
              data["hook_event_name"] as? String == hookType else { throw DIBridge.NativePayloadError.invalidField("hook_event_name") }
        let nativeID = try text(data, "session_id")
        var message = DIMessage(type: .statusUpdate, sessionId: DIQuickReply.sessionID(agent: "workbuddy", nativeID: nativeID))
        message.agentType = "workbuddy"
        message.terminal = "WorkBuddy"
        message.workingDir = try optionalText(data, "cwd")
        message.nativeEvent = "workbuddy_5_7_6:" + hookType
        message.statusIsAssistantReply = false
        switch hookType {
        case "SessionStart":
            message.status = "WorkBuddy 会话已连接"
            if try optionalText(data, "source") == "startup" { message.observedState = "idle" }
        case "UserPromptSubmit":
            message.type = .sessionStart
            let prompt = try text(data, "prompt")
            message.prompt = prompt
            // 市场插件与显式插件可同时收到同一条提示。身份由会话、回合和原文共同决定。
            if let turn = data["generation_id"] as? String, turn.utf8.count <= 256,
               !turn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !turn.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
                let fingerprint = Data(SHA256.hash(data: Data(prompt.utf8))).base64EncodedString()
                message.nativeMessageId = "workbuddy-\(turn)-\(fingerprint)"
            }
        case "PreToolUse", "PostToolUse", "PostToolUseFailure":
            let tool = try text(data, "tool_name")
            let call = try optionalText(data, "call_id"), toolUse = try optionalText(data, "tool_use_id")
            guard call == nil || toolUse == nil || call == toolUse,
                  let input = data["tool_input"] as? [String: Any] else { throw DIBridge.NativePayloadError.invalidField("tool identity or input") }
            if let id = call ?? toolUse, id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw DIBridge.NativePayloadError.invalidField("tool identity")
            }
            message.toolCallId = call ?? toolUse
            message.toolInput = DIBridge.outputText(input)
            if hookType == "PreToolUse" {
                // 前置检查还可能阻断或等待原生审批，不把它当成已执行。
                message.status = "WorkBuddy 准备调用：" + tool
                message.observedState = "active"
            } else {
                message.type = .toolComplete
                message.tool = tool
                message.toolResult = DIBridge.outputText(data[hookType == "PostToolUseFailure" ? "error" : "tool_response"])
            }
        case "Stop":
            // Stop hooks 可以请求继续；仅提供回复，不能据此完成会话或宣布空闲。
            message.observedState = "completionUnconfirmed"
            if let reply = try optionalText(data, "last_assistant_message"), !reply.isEmpty {
                message.status = reply
                message.statusIsAssistantReply = true
            } else { message.status = "WorkBuddy 回复阶段已结束" }
        case "FinalStop":
            let reason = try text(data, "final_stop_reason")
            message.status = "WorkBuddy 本轮处理已结束"
            if reason == "completed" {
                // 原生只在主任务最终停止、且 Stop hook 未要求继续时发出。
                // 标记本轮结果待查看；同一聊天的新提示仍可恢复活动。
                message.type = .sessionEnd
                message.observedState = "completed"
                if let generation = data["generation_id"] as? String, !generation.isEmpty {
                    message.nativeTurnId = generation
                }
            } else if reason == "failed" { message.observedState = "error" }
            else if ["cancelled", "interrupted"].contains(reason) { message.observedState = "idle" }
        case "SessionEnd":
            // JSON 的 session_id 可能已归并到父会话，不能据此删除父会话。
            message.status = "收到 WorkBuddy 会话结束通知"
        case "SubagentStart", "SubagentStop":
            let id = try optionalText(data, "agent_id")
            let name = try optionalText(data, "agent_type") ?? id ?? "未命名代理"
            message.status = "WorkBuddy 子代理" + (hookType == "SubagentStart" ? "已开始：" : "已结束：") + name
        case "Notification":
            message.status = try text(data, "message", allowsEmpty: true)
            let kind = try text(data, "notification_type")
            if kind == "permission_prompt" { message.observedState = "waitingPermission" }
        default: throw DIBridge.NativePayloadError.invalidField("unsupported WorkBuddy event")
        }
        return message
    }

    /// 只相信主任务 FinalStop 的结构化身份。路径必须来自当前 WorkBuddy 配置目录。
    static func replyRoute(_ message: DIMessage, payload: [String: Any]?,
                           home: URL = FileManager.default.homeDirectoryForCurrentUser) -> DIQuickReply? {
        guard message.agentType == "workbuddy", message.nativeEvent == "workbuddy_5_7_6:FinalStop",
              message.type == .sessionEnd, message.observedState == "completed",
              let p = payload, p["final_stop_reason"] as? String == "completed",
              p["agent_id"] == nil, p["parent_session_id"] == nil, p["is_truncation_recovery"] as? Bool != true,
              let id = p["session_id"] as? String, UUID(uuidString: id) != nil,
              message.sessionId == DIQuickReply.sessionID(agent: "workbuddy", nativeID: id),
              let turn = message.nativeTurnId, (1...128).contains(turn.utf8.count),
              turn == p["generation_id"] as? String, let cwd = message.workingDir,
              cwd.hasPrefix("/"), cwd != "/", cwd == p["cwd"] as? String,
              let path = p["transcript_path"] as? String, path.hasPrefix("/"), !path.utf8.contains(0)
        else { return nil }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let folder = file.deletingLastPathComponent()
        guard file.lastPathComponent == id + ".jsonl", DIQuickReply.validProjectFolder(folder.lastPathComponent),
              folder.deletingLastPathComponent().resolvingSymlinksInPath().path ==
                home.appendingPathComponent(".workbuddy/projects").resolvingSymlinksInPath().path else { return nil }
        return DIQuickReply(.resumable, nativeID: id, projectFolder: folder.lastPathComponent)
    }

    private static func text(_ data: [String: Any], _ key: String, allowsEmpty: Bool = false) throws -> String {
        guard let value = data[key] as? String, !value.utf8.contains(0),
              allowsEmpty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DIBridge.NativePayloadError.invalidField(key) }
        return value
    }

    private static func optionalText(_ data: [String: Any], _ key: String) throws -> String? {
        guard let value = data[key], !(value is NSNull) else { return nil }
        return try text(data, key, allowsEmpty: true)
    }
}
