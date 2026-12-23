import Foundation

struct HistoryPage: Sendable {
    var messages: [WireMessage]
    var hasMore: Bool
    var nextBefore: String?

    init(_ j: JSONValue) {
        messages = (j["messages"]?.array ?? []).compactMap(WireMessage.init)
        nextBefore = j["next_before"]?.string
        hasMore = (j["has_more"]?.bool ?? false) && nextBefore != nil
    }
}

struct ChatPatch: Sendable {
    var name: String?
    var pinned: Bool?
    var groupID: String?
}

extension APIClient {
    static func agentPath(_ agent: String, _ rest: String) -> String {
        "/api/agents/" + PathCoding.segment(agent) + rest
    }
    static func chatPath(_ agent: String, _ chat: String, _ rest: String = "") -> String {
        agentPath(agent, "/chats/" + PathCoding.segment(chat) + rest)
    }

    func agents() async throws -> [Agent] {
        (try await send("GET", "/api/agents")["agents"]?.array ?? []).compactMap(Agent.init).filter(\.selectable)
    }

    func chats(agent: String, archived: Bool) async throws -> [Chat] {
        guard let list = try await send("GET", Self.agentPath(agent, "/chats"),
                                        query: ["archived": archived ? "true" : "false"]).array
        else { throw APIError.badResponse }
        return list.compactMap(Chat.init)
    }

    func groups(agent: String) async throws -> [ChatGroup] {
        (try await send("GET", Self.agentPath(agent, "/chats/groups")).array ?? []).compactMap(ChatGroup.init)
    }

    static func newChatBody(firstMessage: String, now: Date = .now) -> JSONValue {
        let title = String(firstMessage.trimmingCharacters(in: .whitespacesAndNewlines).prefix(10))
        let name = title.isEmpty ? "新会话" : title
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        let suffix = String((0..<7).map { _ in alphabet.randomElement()! })
        return [
            "name": .string(name),
            "session_id": .string("\(Int64(now.timeIntervalSince1970 * 1000))-\(suffix)"),
            "user_id": "default", "channel": "console",
            "meta": ["console_placeholder_name": .string(name)],
        ]
    }

    func createChat(agent: String, firstMessage: String) async throws -> Chat {
        let r = try await send("POST", Self.agentPath(agent, "/chats"), body: Self.newChatBody(firstMessage: firstMessage))
        guard let chat = Chat(r) else { throw APIError.badResponse }
        return chat
    }

    @discardableResult
    func updateChat(agent: String, chat: String, _ patch: ChatPatch) async throws -> Chat? {
        var body: [String: JSONValue] = [:]
        if let v = patch.name { body["name"] = .string(v) }
        if let v = patch.pinned { body["pinned"] = .bool(v) }
        if let v = patch.groupID { body["group_id"] = .string(v) }
        return Chat(try await send("PUT", Self.chatPath(agent, chat), body: .object(body)))
    }

    func setArchived(agent: String, chat: String, _ archived: Bool) async throws {
        try await send("POST", Self.chatPath(agent, chat, archived ? "/archive" : "/unarchive"))
    }

    func deleteChat(agent: String, chat: String) async throws {
        try await send("DELETE", Self.chatPath(agent, chat))
    }

    func isRunning(agent: String, chat: String) async throws -> Bool {
        try await send("GET", Self.chatPath(agent, chat, "/status"), timeout: 15)["status"]?.string == "running"
    }

    func history(agent: String, chat: String, before: String? = nil, limit: Int = 5) async throws -> HistoryPage {
        var q = ["limit": String(limit)]
        q["before"] = before
        return HistoryPage(try await send("GET", Self.chatPath(agent, chat, "/messages"), query: q, timeout: 60))
    }
}
