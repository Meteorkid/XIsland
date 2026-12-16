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
    public static let maxBytes = 16 * 1024

    public init(_ kind: Kind, nativeID: String, requestID: UUID? = nil, text: String? = nil) {
        self.kind = kind
        self.nativeID = nativeID
        self.requestID = requestID
        self.text = text
    }

    public static func validText(_ value: String) -> Bool {
        value.utf8.count <= maxBytes && !value.utf8.contains(0)
            && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func validOpenCodeID(_ id: String) -> Bool {
        id.hasPrefix("ses_") && (5...128).contains(id.utf8.count)
            && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                || (97...122).contains($0) || $0 == 95 || $0 == 45 }
    }
}
