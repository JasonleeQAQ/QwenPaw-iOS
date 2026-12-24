import Foundation

/// 普通偏好。这里不得存放密码或 Token。
@MainActor
enum Preferences {
    private static let d = UserDefaults.standard

    static var serverAddress: String {
        get { d.string(forKey: "server") ?? "" }
        set { d.set(newValue, forKey: "server") }
    }
    static var lastAgentID: String? {
        get { d.string(forKey: "agent") }
        set { d.set(newValue, forKey: "agent") }
    }
    static var asrModel: String {
        get { d.string(forKey: "asr.model") ?? Transcriber.models[0].id }
        set { d.set(newValue, forKey: "asr.model") }
    }
    static func draft(_ key: String) -> String { d.string(forKey: "draft." + key) ?? "" }
    static func setDraft(_ text: String, _ key: String) {
        if text.isEmpty { d.removeObject(forKey: "draft." + key) } else { d.set(text, forKey: "draft." + key) }
    }
    static func approvalLevel(_ chatID: String) -> ApprovalLevel? {
        d.string(forKey: "approval." + chatID).flatMap(ApprovalLevel.init)
    }
    static func setApprovalLevel(_ level: ApprovalLevel?, _ chatID: String) {
        d.set(level?.rawValue, forKey: "approval." + chatID)
    }
    static func forget(chatID: String) {
        d.removeObject(forKey: "draft." + chatID)
        d.removeObject(forKey: "approval." + chatID)
    }
}

enum ApprovalLevel: String, CaseIterable, Sendable, Identifiable {
    case strict = "STRICT", smart = "SMART", auto = "AUTO", off = "OFF"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .strict: "全部审批"
        case .smart: "低风险放行"
        case .auto: "仅受保护工具"
        case .off: "关闭防护"
        }
    }
}
