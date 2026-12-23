import Foundation

/// 按字节切分 SSE。只认 \n / \r\n：`AsyncBytes.lines` 会在 U+2028 等字符处断行，而它们可以合法出现在 JSON 字符串里。
struct SSEParser {
    private var line: [UInt8] = []
    private var event: [UInt8] = []

    /// 喂入一个字节；凑齐一个事件时返回其 data。
    mutating func feed(_ byte: UInt8) -> Data? {
        guard byte == 0x0A else { line.append(byte); return nil }
        defer { line.removeAll(keepingCapacity: true) }
        if line.last == 0x0D { line.removeLast() }
        if line.isEmpty { return finish() }
        if line.starts(with: Self.prefix) {
            var body = line[Self.prefix.count...]
            if body.first == 0x20 { body = body.dropFirst() }
            if !event.isEmpty { event.append(0x0A) }
            event.append(contentsOf: body)
        }
        return nil
    }

    /// 流结束时取出没有空行收尾的最后一个事件。
    mutating func finish() -> Data? {
        guard !event.isEmpty else { return nil }
        defer { event.removeAll(keepingCapacity: true) }
        return Data(event)
    }

    private static let prefix = Array("data:".utf8)
}

enum StreamEvent: Sendable {
    case response(status: String, turnID: String?, error: String?, output: [WireMessage])
    case message(WireMessage)
    case content(messageID: String?, WireContent, delta: Bool)
    case usage(ContextUsage?)
    case replayEnd
    case reconnectRequired
    case streamError(String)
    case ignored

    static func decode(_ data: Data) -> StreamEvent {
        guard let j = try? JSONValue.parse(data), j.object != nil else { return .ignored }
        let type = j["type"]?.string
        switch j["object"]?.string {
        case "response":
            return .response(status: j["status"]?.string ?? "", turnID: j["metadata"]?["turn_id"]?.string,
                             error: errorText(j["error"]), output: (j["output"]?.array ?? []).compactMap(WireMessage.init))
        case "message":
            guard type != "heartbeat", let m = WireMessage(j) else { return .ignored }
            return .message(m)
        case "content":
            guard let c = WireContent(j) else { return .ignored }
            return .content(messageID: j["msg_id"]?.string, c, delta: j["delta"]?.bool ?? false)
        case nil:
            switch type {
            case "turn_usage": return .usage(ContextUsage(j))
            case "replay_end": return .replayEnd
            case "reconnect_required": return .reconnectRequired
            case nil: return errorText(j["error"]).map(StreamEvent.streamError) ?? .ignored
            default: return .ignored
            }
        default: return .ignored
        }
    }

    private static func errorText(_ e: JSONValue?) -> String? {
        guard let e else { return nil }
        return e.string ?? e["message"]?.string ?? e["code"]?.string ?? "未知错误"
    }
}
