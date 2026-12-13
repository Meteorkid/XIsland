/// 只声明有明确回传合同的能力。相同的事件名不代表支持相同的决定字段。
public enum PermissionHookContract {
    public static func supportsDenialMessage(_ agent: String) -> Bool {
        switch agent {
        case "claude_code", "codex", "qwen", "qoder": true
        default: false
        }
    }
}
