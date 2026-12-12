import CoreFoundation
import Foundation
import DIShared

/// Hermes 在每轮结束时也会发 on_session_end，只有明确成功的轮次才提醒验收。
enum HermesHookAdapter {
    static func normalize(hookType: String, stdinData: [String: Any]?) throws -> DIMessage {
        guard let data = stdinData, data["event"] as? String == hookType else {
            throw DIBridge.NativePayloadError.invalidField("event")
        }
        func text(_ key: String) throws -> String {
            guard let value = data[key] as? String, !value.utf8.contains(0),
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DIBridge.NativePayloadError.invalidField(key)
            }
            return value
        }
        func flag(_ key: String) throws -> Bool? {
            guard let value = data[key] else { return nil }
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                throw DIBridge.NativePayloadError.invalidField(key)
            }
            return number.boolValue
        }
        let session = try text("session_id")
        var message = DIMessage(type: .statusUpdate, sessionId: "hermes-" + session)
        message.agentType = "hermes"
        message.nativeEvent = hookType
        message.statusIsAssistantReply = false
        if let model = data["model"] as? String, !model.isEmpty { message.model = try text("model") }
        if let turn = data["turn_id"] as? String, !turn.isEmpty { message.nativeTurnId = try text("turn_id") }
        switch hookType {
        case "pre_llm_call":
            message.type = .sessionStart
            if let prompt = data["prompt"] as? String, !prompt.isEmpty {
                message.prompt = String(try text("prompt").prefix(512))
            }
        case "on_tool_start", "post_tool_call":
            message.type = hookType == "on_tool_start" ? .toolStart : .toolComplete
            message.tool = try text("tool_name")
            message.toolCallId = try text("tool_call_id")
            if hookType == "post_tool_call", let status = data["status"] as? String,
               ["error", "failed", "blocked"].contains(status) {
                message.observedState = "error"
                message.toolResult = status
            }
        case "on_session_end":
            let completed = try flag("completed")
            let interrupted = try flag("interrupted")
            let failed = try flag("failed")
            if interrupted == true {
                message.observedState = "idle"
            } else if failed == true {
                message.observedState = "error"
            } else if completed == true, interrupted == false {
                message.type = .sessionEnd
                message.observedState = "completed"
            } else {
                message.observedState = "completionUnconfirmed"
            }
        default:
            throw DIBridge.NativePayloadError.invalidField("event")
        }
        return message
    }
}
