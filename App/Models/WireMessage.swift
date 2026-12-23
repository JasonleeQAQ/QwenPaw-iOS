import Foundation

/// 与服务端一致的消息内容块。历史与流式事件共用，保证两条路径渲染结果相同。
struct WireContent: Hashable, Sendable {
    var type: String
    var text: String?
    var data: JSONValue?
    var url: String?
    var fileName: String?
    /// 最近一次写入是否为增量；全文快照之后的新增量要另起一块。
    var open = false

    init(text: String, open: Bool = false) { type = "text"; self.text = text; self.open = open }

    init?(_ j: JSONValue) {
        guard let type = j["type"]?.string else { return nil }
        self.type = type
        switch type {
        case "text": text = j["text"]?.string ?? ""
        case "refusal": text = j["refusal"]?.string ?? ""
        case "data": data = j["data"]
        case "image": url = j["image_url"]?.string
        case "video": url = j["video_url"]?.string
        case "audio": url = j["data"]?.string ?? j["audio_url"]?.string
        case "file":
            url = j["file_url"]?.string ?? j["file_id"]?.string
            fileName = j["file_name"]?.string ?? j["filename"]?.string
        default: break
        }
        open = j["delta"]?.bool ?? false
    }
}

struct WireMessage: Hashable, Sendable {
    var id: String
    var type: String
    var role: String
    var content: [WireContent]
    var status: String
    var turnID: String?
    var clientID: String?
    var usage: ContextUsage?

    init(id: String, type: String = "message", role: String, content: [WireContent], status: String = "completed",
         clientID: String? = nil) {
        self.id = id; self.type = type; self.role = role; self.content = content; self.status = status
        self.clientID = clientID
    }

    init?(_ j: JSONValue) {
        guard let id = j["id"]?.string else { return nil }
        self.id = id
        type = j["type"]?.string ?? "message"
        role = j["role"]?.string ?? "assistant"
        content = (j["content"]?.array ?? []).compactMap(WireContent.init)
        status = j["status"]?.string ?? "completed"
        let meta = j["metadata"]
        let layers = [meta, meta?["metadata"]]
        turnID = layers.lazy.compactMap { $0?["qwenpaw_transcript_position"]?["turn_id"]?.string }.first
        clientID = layers.lazy.compactMap { $0?["qwenpaw_client_message_id"]?.string }.first
        usage = layers.lazy.compactMap { ContextUsage($0?["qwenpaw_turn_usage"]) }.first
    }

    var isToolCall: Bool { ["plugin_call", "function_call", "mcp_tool_call"].contains(type) }
    var isToolOutput: Bool { ["plugin_call_output", "function_call_output", "mcp_tool_call_output"].contains(type) }
    var callID: String? { content.lazy.compactMap { $0.data?["call_id"]?.string }.first }
}
