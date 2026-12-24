import Foundation
import Testing
@testable import QwenPaw

private func event(_ json: String) -> StreamEvent { StreamEvent.decode(Data(json.utf8)) }

private func reduce(_ lines: [String]) -> TurnReducer {
    var r = TurnReducer()
    lines.forEach { r.apply(event($0)) }
    return r
}

@Suite struct StreamTests {
    let start = #"{"object":"message","id":"m1","type":"message","role":"assistant","status":"in_progress","content":[]}"#
    func delta(_ t: String) -> String { #"{"object":"content","type":"text","delta":true,"msg_id":"m1","text":"\#(t)"}"# }

    @Test func deltasAppend() {
        let r = reduce([start, delta("你"), delta("好")])
        #expect(r.messages.first?.content.map(\.text) == ["你好"])
    }

    @Test func snapshotReplacesInsteadOfAppending() {
        let r = reduce([start, delta("你"), delta("好"),
                        #"{"object":"content","type":"text","delta":false,"msg_id":"m1","text":"你好！"}"#,
                        #"{"object":"message","id":"m1","type":"message","role":"assistant","status":"completed","content":[{"type":"text","text":"你好！"}]}"#])
        #expect(r.messages.count == 1)
        #expect(r.messages[0].content.compactMap(\.text) == ["你好！"])
        #expect(r.messages[0].status == "completed")
    }

    @Test func emptyCompletionKeepsText() {
        let r = reduce([start, delta("正文"), #"{"object":"message","id":"m1","type":"message","status":"completed","content":[]}"#])
        #expect(r.messages[0].content.compactMap(\.text) == ["正文"])
    }

    @Test func replayAfterResetDoesNotDuplicate() {
        let lines = [start, delta("甲"), delta("乙")]
        var r = reduce(lines)
        r.reset()
        (lines + [#"{"type":"replay_end"}"#, delta("丙")]).forEach { r.apply(event($0)) }
        #expect(r.messages.count == 1)
        #expect(r.messages[0].content.compactMap(\.text) == ["甲乙丙"])
    }

    @Test func failedResponseCarriesMessage() {
        let r = reduce([#"{"object":"response","status":"failed","error":{"code":"x","message":"额度不足"}}"#])
        #expect(r.outcome == .failed("额度不足"))
    }

    @Test func cancelledAndBareError() {
        #expect(reduce([#"{"object":"response","status":"cancelled"}"#]).outcome == .cancelled)
        #expect(reduce([#"{"error":"boom"}"#]).outcome == .failed("boom"))
    }

    @Test func unknownEventsAreIgnored() {
        let r = reduce([start, delta("a"), #"{"object":"hologram","x":1}"#, #"{"object":"message","type":"heartbeat"}"#,
                        #"{"type":"future_event"}"#, "not json", "[1]", #"{"object":"content","type":"smell","msg_id":"m1","delta":true}"#])
        #expect(r.outcome == nil)
        #expect(r.messages.count == 1)
        #expect(ChatItemBuilder.build(r.messages, live: true).count == 1)
    }

    @Test func toolCallAndOutputMergeIntoOneCard() throws {
        let r = reduce([
            #"{"object":"message","id":"c1","type":"plugin_call","role":"assistant","status":"in_progress","content":[]}"#,
            #"{"object":"content","type":"data","delta":true,"msg_id":"c1","data":{"call_id":"k1","name":"shell","arguments":""}}"#,
            #"{"object":"content","type":"data","delta":true,"msg_id":"c1","data":{"arguments":"{\"cmd\":"}}"#,
            #"{"object":"content","type":"data","delta":true,"msg_id":"c1","data":{"arguments":"\"ls\"}"}}"#,
            // 服务端的收尾快照不带 msg_id
            #"{"object":"content","type":"data","delta":false,"msg_id":null,"data":{"call_id":"k1","name":"shell","arguments":"{\"cmd\":\"ls\"}"}}"#,
            #"{"object":"message","id":"o1","type":"plugin_call_output","role":"tool","status":"in_progress","content":[]}"#,
            #"{"object":"content","type":"data","delta":false,"msg_id":"o1","data":{"call_id":"k1","name":"shell","output":"a"}}"#,
            #"{"object":"content","type":"data","delta":false,"msg_id":"o1","data":{"call_id":"k1","name":"shell","output":"a\nb"}}"#,
        ])
        let items = ChatItemBuilder.build(r.messages, live: true)
        #expect(items.count == 1)
        guard case .tool(let card) = try #require(items.first).body else { Issue.record("不是工具卡片"); return }
        #expect(card.name == "shell")
        #expect(card.arguments.contains(#""cmd" : "ls""#))
        #expect(card.output == "a\nb")
        #expect(card.state == .running)
    }

    @Test func emptyToolOutputDoesNotCreateExtraCard() {
        let r = reduce([
            #"{"object":"message","id":"c1","type":"plugin_call","status":"completed","content":[{"type":"data","data":{"call_id":"k","name":"sh","arguments":"{}"}}]}"#,
            #"{"object":"message","id":"o1","type":"plugin_call_output","role":"tool","status":"in_progress","content":[]}"#,
        ])
        #expect(ChatItemBuilder.build(r.messages, live: true).count == 1)
    }

    /// 服务端历史里，被用户停止的工具状态是 cancelled，消息本身仍是 completed。
    @Test(arguments: [("cancelled", ToolCard.State.stopped), ("interrupted", .stopped), ("denied", .failed), ("success", .done)])
    func toolStateFromHistory(state: String, expected: ToolCard.State) throws {
        let r = reduce([
            #"{"object":"message","id":"o1","type":"plugin_call_output","role":"tool","status":"completed","content":[{"type":"data","data":{"call_id":"k","name":"sh","output":"","state":"\#(state)"}}]}"#,
        ])
        guard case .tool(let card) = try #require(ChatItemBuilder.build(r.messages, live: false).first).body else { Issue.record("不是工具卡片"); return }
        #expect(card.state == expected)
    }

    @Test func usageEvent() {
        let r = reduce([#"{"type":"turn_usage","context_usage":{"estimated_tokens":50,"max_input_length":200}}"#])
        #expect(r.usage?.ratio == 0.25)
    }

    @Test func parserHandlesCRLFUnicodeSeparatorsAndMissingTail() {
        var p = SSEParser()
        var out: [String] = []
        let raw = "data: {\"a\":\"x\u{2028}y\u{85}z\"}\r\n\r\n: comment\n\ndata: 2\n\ndata: 尾"
        for b in raw.utf8 { if let d = p.feed(b) { out.append(String(decoding: d, as: UTF8.self)) } }
        // 流在事件中途结束时，未换行的残行不算完整事件。
        #expect(p.finish() == nil)
        #expect(out == ["{\"a\":\"x\u{2028}y\u{85}z\"}", "2"])
    }

    @Test func internalHeadlinesAreHidden() {
        let f = ChatItemBuilder.stripHeadlines
        #expect(f("答案\n\n⟦ 内部摘要 | 已完成 ⟧") == "答案")
        #expect(f("答案\n<!-- ⟦ 摘要 ⟧ -->\n后文") == "答案\n\n后文")
        #expect(f("答案\n⟦ 还没写") == "答案")
        #expect(f("⟦ 只有摘要 ⟧").isEmpty)
        #expect(f("行内 ⟦x⟧ 保留  ") == "行内 ⟦x⟧ 保留  ")
    }

    @Test func hugeOutputIsClipped() {
        #expect(ChatItemBuilder.clip(String(repeating: "a", count: 1_000_000)).count < ChatItemBuilder.outputLimit + 50)
    }
}

@Suite struct CodingTests {
    @Test func previewPathEncoding() {
        #expect(PathCoding.previewPath(for: "/data/我的 图#1?.png") == "/api/files/preview/data/%E6%88%91%E7%9A%84%20%E5%9B%BE%231%3F.png")
        // 服务端解码两次：磁盘路径里的 % 需要多编码一层。
        #expect(PathCoding.previewPath(for: "/a/100%41.txt") == "/api/files/preview/a/100%252541.txt")
        #expect(PathCoding.previewPath(for: "file:///a/b%20c.txt") == "/api/files/preview/a/b%2520c.txt")
        #expect(PathCoding.previewPath(for: "https://x.com/a.png") == nil)
        #expect(PathCoding.previewPath(for: "//x.com/a.png") == nil)
    }

    @Test func serverAddress() {
        #expect(PathCoding.normalizeServer("co.example.com/")?.absoluteString == "https://co.example.com")
        #expect(PathCoding.normalizeServer("http://example.com") == nil)
        #expect(PathCoding.normalizeServer("https://user:pw@example.com") == nil)
        #expect(PathCoding.normalizeServer("") == nil)
    }

    @Test func requestKeepsEncodingAndHidesToken() async throws {
        let api = APIClient(server: URL(string: "https://example.com")!, token: "secret") {}
        let r = try await api.makeRequest("GET", APIClient.chatPath("a/b", "c d"), query: ["before": "x+y=/&"])
        #expect(r.url?.absoluteString == "https://example.com/api/agents/a%2Fb/chats/c%20d?before=x%2By%3D%2F%26")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(r.url?.absoluteString.contains("secret") == false)
    }

    @Test func runningConfigKeepsUnknownFields() throws {
        let raw = #"{"max_iters":100,"shell_command_timeout":60.0,"approval_level":"AUTO","future":{"a":[1,2.5,null,true],"s":"x/y"},"nothing":null,"big":9007199254740993}"#
        let before = try #require(RunningConfig(JSONValue.parse(Data(raw.utf8))))
        let changed = before.applying(["max_iters": 50, "future": "黑客"])
        let round = try #require(RunningConfig(JSONValue.parse(changed.raw.data())))
        #expect(round.maxIters == 50)
        #expect(round.differences(from: before, ignoring: ["max_iters"]).isEmpty)
        #expect(round.raw.object?["nothing"] == .null)
        #expect(round.raw["big"] == .int(9007199254740993))
        #expect(round.raw["future"]?["a"]?.array?[3] == .bool(true))
    }

    @Test func newChatBody() throws {
        let b = APIClient.newChatBody(firstMessage: "  一二三四五六七八九十十一  ", now: Date(timeIntervalSince1970: 1.5))
        #expect(b["name"]?.string == "一二三四五六七八九十")
        #expect(b["name"] == b["meta"]?["console_placeholder_name"])
        #expect(try #require(b["session_id"]?.string).wholeMatch(of: /1500-[a-z0-9]{7}/) != nil)
    }

    @Test func serverDates() {
        let expected = Date(timeIntervalSince1970: 1_766_484_000)
        #expect(ServerDate.parse("2025-12-23T10:00:00Z") == expected)
        #expect(ServerDate.parse("2025-12-23T18:00:00+08:00") == expected)
        #expect(ServerDate.parse("2025-12-23T10:00:00") == expected)
        #expect(abs(ServerDate.parse("2025-12-23T10:00:00.123456+00:00")!.timeIntervalSince(expected) - 0.123456) < 0.001)
    }

    @Test func approvalUsesRootSessionAndDeadline() throws {
        let a = try #require(PendingApproval(JSONValue.parse(Data(
            #"{"request_id":"r","session_id":"child","root_session_id":"root","tool_name":"sh","created_at":100.5,"timeout_seconds":300,"tool_params":{"cmd":"ls"}}"#.utf8))))
        #expect(a.rootSessionID == "root")
        #expect(a.expiresAt == Date(timeIntervalSince1970: 400.5))
    }

    @Test func mcpNeverExposesSecrets() throws {
        let t = try #require(Toggleable(JSONValue.parse(Data(
            #"{"key":"k","name":"n","enabled":true,"transport":"sse","url":"https://x?key=SECRET","headers":{"Authorization":"SECRET"},"env":{"K":"SECRET"}}"#.utf8)), .mcp))
        #expect(!String(describing: t).contains("SECRET"))
    }

    @Test @MainActor func backoffSchedule() {
        #expect((0..<6).map(Conversation.delay) == [1, 2, 4, 8, 15, 15].map { .seconds($0) })
    }

    @Test func reattachBodyHasNoUserInput() {
        let chat = Chat(["id": "c", "session_id": "s", "channel": "console"])!
        let body = APIClient.chatBody(SessionRef(chat), text: "hi", attachments: [], clientID: "x", approval: nil)
        #expect(body["session_id"] == "s")
        #expect(body["request_context"] == nil)
    }
}

@Suite struct MarkdownTests {
    @Test func blocks() {
        let b = MarkdownParser.parse("# 标题\n\n正文 **粗** `码`\n\n```swift\nlet a = 1\n```\n\n- [x] 完成\n- 普通\n\n| a | b |\n|---|--:|\n| 1 | 2 |\n\n![图](/data/a.png)")
        #expect(b.count == 6)
        if case .code(let l, let t) = b[2] { #expect(l == "swift" && t == "let a = 1") } else { Issue.record("缺少代码块") }
        if case .list(nil, let items) = b[3] { #expect(items.map(\.checked) == [true, nil]) } else { Issue.record("缺少列表") }
        if case .table(let h, let rows, let align) = b[4] { #expect(h.count == 2 && rows.count == 1 && align[1] == .trailing) } else { Issue.record("缺少表格") }
        #expect(b[5] == .image(url: "/data/a.png", alt: "图"))
    }

    @Test func unsafeLinksAreDropped() {
        guard case .paragraph(let t) = MarkdownParser.parse("[x](javascript:alert(1)) [y](https://a.com)").first else { return }
        #expect(t.runs.compactMap(\.link).map(\.absoluteString) == ["https://a.com"])
    }

    /// 相邻文字合成一段才能连续选择；复制时列表标记和换行要还原。
    @Test func adjacentTextMergesAndCopiesCleanly() {
        let blocks = MarkdownParser.parse("# 标题\n\n一\n二\n\n1. 甲\n2. 乙\n   - 丙\n\n```\ncode\n```\n\n尾")
        let segments = MarkdownText.segments(blocks)
        #expect(segments.count == 3)
        guard case .text(let run) = segments[0] else { Issue.record("没有合并"); return }
        #expect(MarkdownText.plain(MarkdownText.build(run, size: .large)) == "标题\n一\n二\n1. 甲\n2. 乙\n  • 丙")
        #expect(MarkdownText.plain(MarkdownText.build(blocks, size: .large)).hasSuffix("丙\ncode\n尾"))
    }

    @Test func unfinishedFenceWhileStreaming() {
        if case .code(_, let t) = MarkdownParser.parse("```py\nprint(1)").first { #expect(t == "print(1)") } else { Issue.record("未识别") }
    }
}

@Suite struct CronDraftTests {
    private func job(_ schedule: JSONValue, input: JSONValue = [["role": "user", "content": [["type": "text", "text": "原文"]]]]) -> JSONValue {
        ["id": "a", "name": "任务", "task_type": "agent", "schedule": schedule, "request": ["input": input, "keep": 1], "dispatch": ["mode": "stream"]]
    }

    @Test(arguments: [("0 9 * * *", "每天 09:00"), ("30 8 * * mon,wed", "周一、周三 08:30"), ("0 9 * * 1-5", "周一、周二、周三、周四、周五 09:00"),
                      ("*/15 * * * *", "每 15 分钟"), ("0 * * * *", "每小时"), ("5 7 3 * *", "每月 3 日 07:05"),
                      ("0 9 1 1 *", "0 9 1 1 *"), ("0 9 * * mon#2", "0 9 * * mon#2"), ("7 * * * *", "7 * * * *"), ("0 9-17 * * *", "0 9-17 * * *")])
    func parsesAndRoundTrips(cron: String, summary: String) {
        let raw = job(["type": "cron", "cron": .string(cron), "timezone": "Europe/London"])
        let d = CronDraft(raw)
        #expect(d.summary == summary)
        #expect(d.applied(to: raw, original: d) == raw)
    }

    @Test func editsOnlyTouchChangedFields() {
        let raw = job(["type": "cron", "cron": "0 9 * * *", "timezone": "Europe/London", "future": 1])
        let old = CronDraft(raw)
        var new = old
        new.content = "新内容"
        new.time = CronDraft.wall(hour: 21, minute: 5)
        let out = new.applied(to: raw, original: old)
        #expect(out["schedule"]?["cron"] == "5 21 * * *")
        #expect(out["schedule"]?["future"] == 1)
        #expect(out["request"]?["keep"] == 1)
        #expect(out["dispatch"] == raw["dispatch"])
        #expect(CronDraft(out).content == "新内容")
    }

    /// 单次任务按任务时区的钟面时间编辑，夏令时与改时区都不能偏移。
    @Test func onceKeepsWallClock() {
        let raw = job(["type": "once", "run_at": "2026-07-01T09:00:00+01:00", "timezone": "Europe/London"])
        let old = CronDraft(raw)
        #expect(old.summary == "2026-7-1 09:00")
        #expect(old.applied(to: raw, original: old) == raw)
        var new = old
        new.timezone = "Asia/Shanghai"
        #expect(new.applied(to: raw, original: old)["schedule"]?["run_at"] == "2026-07-01T09:00:00+08:00")
        let naive = CronDraft(job(["type": "once", "run_at": "2026-07-01T09:00:00", "timezone": "Asia/Shanghai"]))
        #expect(naive.summary == "2026-7-1 09:00")
    }

    @Test func complexContentIsReadOnly() {
        let raw = job(["type": "cron", "cron": "0 9 * * *"], input: [["role": "user", "content": [["type": "image", "image_url": "x"]]]])
        #expect(CronDraft(raw).content == nil)
        #expect(CronDraft(raw).problem == nil)
    }
}

@Suite struct PasteTests {
    @Test func pastedTypes() {
        #expect(PastedItem.type(in: ["public.heic", "public.jpeg"])?.identifier == "public.heic")
        #expect(PastedItem.type(in: ["public.url", "public.png"])?.identifier == "public.png")
        #expect(PastedItem.type(in: ["com.adobe.pdf"])?.identifier == "com.adobe.pdf")
        #expect(PastedItem.type(in: ["public.utf8-plain-text"]) == nil)
        #expect(PastedItem.type(in: ["public.rtf", "com.apple.webarchive", "public.html"]) == nil)
        #expect(PastedItem.type(in: []) == nil)
    }

    /// 只有系统内部图片类型时也要能粘贴；纯文字不能当附件。
    @Test func pastedImageWithoutStandardType() {
        let image = NSItemProvider()
        image.registerDataRepresentation(forTypeIdentifier: "com.apple.uikit.image", visibility: .all) { $0(Data(), nil); return nil }
        #expect(PastedItem.type(in: image.registeredTypeIdentifiers) == nil)
        #expect(PastedItem.accepts(image))
        #expect(!PastedItem.accepts(NSItemProvider(object: "文字" as NSString)))
    }
}

@Suite struct TranscriberTests {
    @Test func cleansAndAppends() throws {
        #expect(try Transcriber.parse(Data(#"{"text":"<|zh|><|HAPPY|>打开 README 第 3 行。😊"}"#.utf8), status: 200) == "打开 README 第 3 行。")
        #expect(Transcriber.append("world", to: "hello") == "hello world")
        #expect(Transcriber.append("世界", to: "你好，") == "你好，世界")
        #expect(Transcriber.append("好", to: "") == "好")
    }

    @Test func reportsFailures() {
        #expect(throws: APIError.message("没有识别到说话内容")) { try Transcriber.parse(Data(#"{"text":" 🎼 "}"#.utf8), status: 200) }
        #expect(throws: APIError.message("转写失败（400）：bad")) { try Transcriber.parse(Data(#"{"code":1,"message":"bad"}"#.utf8), status: 400) }
        #expect { try Transcriber.parse(Data(#""Invalid token""#.utf8), status: 401) } throws: { $0.userMessage.contains("API Key 无效") }
        #expect(throws: APIError.badResponse) { try Transcriber.parse(Data("x".utf8), status: 200) }
    }
}

@Suite struct ToolRowTests {
    /// 只含换行的回复不显示，否则界面上只剩一个复制按钮。
    @Test func blankRepliesAreHidden() {
        let call = WireContent(["type": "data", "data": ["call_id": "c", "name": "execute_shell_command", "arguments": "{\"command\":\"cd /tmp\\n  ls\"}"]])!
        let items = ChatItemBuilder.build([
            WireMessage(id: "a", role: "assistant", content: [WireContent(text: "\n\n")]),
            WireMessage(id: "r", type: "reasoning", role: "assistant", content: [WireContent(text: " \n")]),
            WireMessage(id: "b", type: "plugin_call", role: "assistant", content: [call]),
        ], live: false)
        #expect(items.count == 1)
        guard case .tool(let card) = items.first?.body else { Issue.record("应为工具"); return }
        #expect(card.detail == "cd /tmp ls")
    }
}
