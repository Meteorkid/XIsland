import Foundation

/// 和审批、提问完全分开的单次返回通道。插件回执只带关联标识。
public struct DIQuickReply: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case resumable, offer, submit, accepted, declined, uncertain
    }

    public let kind: Kind
    public let nativeID: String
    public let requestID: UUID?
    public let text: String?
    /// WorkBuddy 原生项目目录的单个文件名，仅用于在已知的客户端目录下复核当前回合。
    public let projectFolder: String?
    public static let maxBytes = 16 * 1024
    /// App 先释放通道，给桥接程序和客户端各留出结束时间。
    public static let cursorOfferSeconds = 18
    public static let cursorBridgeSeconds = cursorOfferSeconds + 3
    public static let cursorHookSeconds = cursorBridgeSeconds + 5

    public init(_ kind: Kind, nativeID: String, requestID: UUID? = nil, text: String? = nil,
                projectFolder: String? = nil) {
        self.kind = kind
        self.nativeID = nativeID
        self.requestID = requestID
        self.text = text
        self.projectFolder = projectFolder
    }

    public static func validText(_ value: String) -> Bool {
        value.utf8.count <= maxBytes && !value.utf8.contains(0)
            && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func sessionID(agent: String, nativeID: String) -> String {
        let key = agent == "workbuddy" ? Data(nativeID.utf8).base64EncodedString() : nativeID
        return agent + "-" + key
    }

    public static func validProjectFolder(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255
            && !name.contains("/") && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    public static func validOpenCodeID(_ id: String) -> Bool {
        id.hasPrefix("ses_") && (5...128).contains(id.utf8.count)
            && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                || (97...122).contains($0) || $0 == 95 || $0 == 45 }
    }
}
