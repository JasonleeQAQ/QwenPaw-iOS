import Foundation

struct ModelSlot: Hashable, Sendable {
    var provider: String
    var model: String
    init(provider: String, model: String) { self.provider = provider; self.model = model }
    init?(_ j: JSONValue?) {
        guard let p = j?["provider_id"]?.string, let m = j?["model"]?.string, !m.isEmpty else { return nil }
        provider = p; model = m
    }
    var json: JSONValue { ["provider_id": .string(provider), "model": .string(model)] }
}

struct Agent: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var summary: String
    var pinned: Bool
    var activeModel: ModelSlot?
    var selectable: Bool

    init?(_ j: JSONValue) {
        guard let id = j["id"]?.string else { return nil }
        self.id = id
        name = j["name"]?.string ?? id
        summary = j["description"]?.string ?? ""
        pinned = j["pinned"]?.bool ?? false
        activeModel = ModelSlot(j["active_model"])
        selectable = (j["enabled"]?.bool ?? false) && (j["available_in_chat"]?.bool ?? true)
    }
}

struct Chat: Identifiable, Hashable, Sendable {
    let id: String
    let sessionID: String
    let userID: String
    let channel: String
    var name: String
    var pinned: Bool
    var groupID: String?
    var running: Bool
    var archived: Bool
    var updatedAt: Date
    var model: ModelSlot?

    init?(_ j: JSONValue) {
        guard let id = j["id"]?.string, let session = j["session_id"]?.string else { return nil }
        self.id = id
        sessionID = session
        userID = j["user_id"]?.string ?? "default"
        channel = j["channel"]?.string ?? "console"
        let title = j["name"]?.string ?? ""
        name = title.isEmpty ? "新会话" : title
        pinned = j["pinned"]?.bool ?? false
        groupID = j["group_id"]?.string
        running = j["status"]?.string == "running"
        archived = j["archived_at"]?.string != nil
        updatedAt = ServerDate.parse(j["updated_at"]?.string) ?? ServerDate.parse(j["created_at"]?.string) ?? .distantPast
        model = ModelSlot(j["meta"]?["runtime_context"]?["model"])
    }

    var isWritable: Bool { channel == "console" && !archived }
}

struct ChatGroup: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    init?(_ j: JSONValue) {
        guard let id = j["id"]?.string else { return nil }
        self.id = id
        name = switch j["kind"]?.string {
        case "default": "默认"
        case "cron": "定时任务"
        case "subagents": "子智能体"
        default: j["name"]?.string ?? id
        }
    }
}

struct ContextUsage: Hashable, Sendable {
    var used: Int
    var limit: Int
    var ratio: Double { limit > 0 ? min(Double(used) / Double(limit), 1) : 0 }

    init?(_ j: JSONValue?) {
        guard let c = j?["context_usage"], let used = c["estimated_tokens"]?.int, used > 0 else { return nil }
        self.used = used
        limit = c["max_input_length"]?.int ?? 0
    }
}
