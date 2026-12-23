import Foundation

struct Attachment: Hashable, Sendable, Identifiable {
    enum Kind: String, Sendable { case image, video, audio, file }
    var kind: Kind
    var url: String
    var name: String
    var id: String { url }

    init(kind: Kind, url: String, name: String? = nil) {
        self.kind = kind
        self.url = url
        let last = url.hasPrefix("data:") ? kind.rawValue : (url.split(separator: "/").last.map(String.init) ?? kind.rawValue)
        // 上传后的文件名形如 <32 位十六进制>_原名。
        let base = name ?? last
        let parts = base.split(separator: "_", maxSplits: 1)
        self.name = parts.count == 2 && parts[0].count == 32 && parts[0].allSatisfy(\.isHexDigit) ? String(parts[1]) : base
    }
}

struct ToolCard: Hashable, Sendable {
    enum State: Sendable { case running, done, failed, stopped }
    var callID: String
    var name: String
    var arguments: String
    /// 工具名后面的一行摘要，如实际命令。
    var detail = ""
    var output: String
    var attachments: [Attachment]
    var state: State
}

/// 界面上的一行。
struct ChatItem: Identifiable, Hashable, Sendable {
    enum Body: Hashable, Sendable {
        case user(String, [Attachment])
        case assistant(source: String, blocks: [MDBlock])
        case attachments([Attachment])
        case reasoning(String, active: Bool)
        case tool(ToolCard)
    }
    let id: String
    var body: Body

    /// 思考和工具调用属于过程，连续出现时排成一组。
    var isProcess: Bool {
        switch body { case .reasoning, .tool: true; default: false }
    }

    /// 与上一条的间距。
    static func gap(after previous: ChatItem?, _ item: ChatItem) -> CGFloat {
        guard let previous else { return 0 }
        if previous.isProcess, item.isProcess { return 2 }
        return previous.isProcess || item.isProcess ? 10 : 18
    }
}

enum ChatItemBuilder {
    /// 工具输出可能有数 MB；界面只保留这一截，完整内容不进入视图树。
    static let outputLimit = 20_000

    /// 流式刷新每秒约 20 次，已定稿的消息不重复解析。
    struct Cache: Sendable {
        fileprivate var markdown: [String: (String, [MDBlock])] = [:]
        fileprivate var outputs: [String: (JSONValue?, String, [Attachment])] = [:]
    }

    static func build(_ messages: [WireMessage], live: Bool) -> [ChatItem] {
        var cache = Cache()
        return build(messages, live: live, cache: &cache)
    }

    static func build(_ messages: [WireMessage], live: Bool, cache: inout Cache) -> [ChatItem] {
        var items: [ChatItem] = []
        var toolIndex: [String: Int] = [:]
        var used: Set<String> = []

        func append(_ id: String, _ body: ChatItem.Body) {
            var key = id
            var n = 1
            while !used.insert(key).inserted { n += 1; key = "\(id)#\(n)" }
            items.append(ChatItem(id: key, body: body))
        }

        for m in messages {
            if m.isToolCall || m.isToolOutput {
                // 刚建立、还没有内容的工具消息无法归位，等带 call_id 的内容到达再显示。
                if m.content.isEmpty { continue }
                let data = m.content.last(where: { $0.data != nil })?.data
                let callID = m.callID ?? m.id
                let index: Int
                if let i = toolIndex[callID] { index = i } else {
                    append("tool-" + callID, .tool(ToolCard(callID: callID, name: "工具", arguments: "", output: "",
                                                            attachments: [], state: live ? .running : .stopped)))
                    index = items.count - 1
                    toolIndex[callID] = index
                }
                guard case .tool(var card) = items[index].body else { continue }
                if let name = data?["name"]?.string, !name.isEmpty { card.name = name }
                if m.isToolCall {
                    let (shown, parsed) = pretty(data?["arguments"])
                    card.arguments = clip(shown)
                    card.detail = detail(parsed)
                } else {
                    let raw = data?["output"]
                    if let hit = cache.outputs[m.id], hit.0 == raw {
                        (card.output, card.attachments) = (hit.1, hit.2)
                    } else {
                        (card.output, card.attachments) = output(raw)
                        cache.outputs[m.id] = (raw, card.output, card.attachments)
                    }
                    let state = data?["state"]?.string ?? ""
                    if ["error", "failed", "denied"].contains(state) { card.state = .failed }
                    else if ["cancelled", "interrupted"].contains(state) { card.state = .stopped }
                    else if m.status == "completed" || !live { card.state = .done }
                }
                items[index].body = .tool(card)
                continue
            }

            var text = m.content.compactMap(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
            if m.role != "user" {
                text = stripHeadlines(text)
                // 工具调用之间常有只含换行的消息，显示出来只剩一个复制按钮。
                if text.allSatisfy(\.isWhitespace) { text = "" }
            }
            let files = m.content.compactMap(attachment)
            switch m.type {
            case "message", "result":
                if m.role == "user" {
                    if !text.isEmpty || !files.isEmpty { append(m.id, .user(text, files)) }
                } else if m.role != "system" {
                    if !text.isEmpty {
                        let blocks: [MDBlock]
                        if let hit = cache.markdown[m.id], hit.0 == text { blocks = hit.1 } else {
                            blocks = MarkdownParser.parse(text)
                            cache.markdown[m.id] = (text, blocks)
                        }
                        append(m.id, .assistant(source: text, blocks: blocks))
                    }
                    if !files.isEmpty { append(m.id + "-files", .attachments(files)) }
                }
            case "reasoning":
                if !text.isEmpty { append(m.id, .reasoning(text, active: live && m.status == "in_progress")) }
            default:
                break // progress、heartbeat 及未来新增类型
            }
        }
        return items
    }

    /// 去掉智能体写给自己看的 `⟦ … ⟧` 摘要行，规则与官方网页端 headlineFilter.ts 一致。
    static func stripHeadlines(_ text: String) -> String {
        guard text.contains(where: { $0 == "⟦" || $0 == "〚" }) else { return text }
        var s = text
        for pattern in [#"(?m)^[ \t]*(?:<!--)?[ \t]*[⟦〚][ \t]*(.+?)[ \t]*[⟧〛][ \t]*(?:-->)?[ \t]*$"#,
                        #"(?:<!--[ \t]*[⟦〚]|(?:^|\n)[ \t]*[⟦〚])[^\r\n]*\z"#] {
            s = s.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        guard s != text else { return text }
        return s.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func attachment(_ c: WireContent) -> Attachment? {
        guard let kind = Attachment.Kind(rawValue: c.type), let url = c.url, !url.isEmpty else { return nil }
        return Attachment(kind: kind, url: url, name: c.fileName)
    }

    /// 参数里最能说明在做什么的那一项，压成一行。
    static func detail(_ arguments: JSONValue?) -> String {
        let keys = ["command", "cmd", "query", "pattern", "url", "file_path", "image_path", "video_path", "path", "to_agent", "action"]
        guard let text = keys.lazy.compactMap({ arguments?[$0]?.string }).first(where: { !$0.isEmpty }) else { return "" }
        return String(text.prefix(400).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160))
    }

    private static func pretty(_ value: JSONValue?) -> (String, JSONValue?) {
        guard let value else { return ("", nil) }
        if case .string(let s) = value {
            // 参数是 JSON 字符串；流式过程中不完整，解析失败就原样显示。
            if s.utf8.count < 100_000, let j = try? JSONValue.parse(Data(s.utf8)), j.object != nil { return (j.displayText, j) }
            return (s, nil)
        }
        return (value.displayText, value)
    }

    private static func output(_ value: JSONValue?) -> (String, [Attachment]) {
        guard let value else { return ("", []) }
        var blocks = value.array
        if blocks == nil, let s = value.string, s.hasPrefix("[{"), let parsed = try? JSONValue.parse(Data(s.utf8)).array,
           parsed.allSatisfy({ $0["type"]?.string != nil }) { blocks = parsed }
        guard let blocks else { return (clip(value.displayText), []) }
        var texts: [String] = []
        var files: [Attachment] = []
        for b in blocks {
            let type = b["type"]?.string ?? ""
            if let t = b["text"]?.string { texts.append(t); continue }
            let source = b["source"]
            if let url = source?["url"]?.string ?? b["image_url"]?.string ?? b["file_url"]?.string {
                files.append(Attachment(kind: .init(rawValue: type) ?? .file, url: url, name: b["name"]?.string))
            } else if type == "image", let data = source?["data"]?.string {
                files.append(Attachment(kind: .image, url: "data:\(source?["media_type"]?.string ?? "image/png");base64,\(data)"))
            }
        }
        return (clip(texts.joined(separator: "\n")), files)
    }

    static func clip(_ s: String) -> String {
        guard s.utf8.count > outputLimit else { return s }
        return String(s.prefix(outputLimit)) + "\n…（内容过长，已截断）"
    }
}
