import Foundation

/// 把一轮对话的事件流还原为消息列表。语义与服务端 `replay_message_state` 相同，
/// 因此实时流、回放和历史三者结果一致。
struct TurnReducer: Sendable {
    enum Outcome: Equatable, Sendable { case completed, failed(String), cancelled }

    private(set) var messages: [WireMessage] = []
    private(set) var turnID: String?
    private(set) var usage: ContextUsage?
    private(set) var outcome: Outcome?
    private var index: [String: Int] = [:]

    mutating func reset() { self = TurnReducer() }

    mutating func apply(_ event: StreamEvent) {
        switch event {
        case .response(let status, let turn, let error, let output):
            if let turn { turnID = turn }
            for m in output where m.role != "user" { upsert(m) }
            switch status {
            case "completed": outcome = .completed
            case "failed": outcome = .failed(error ?? "任务执行失败")
            case "cancelled": outcome = .cancelled
            default: break
            }
        case .message(let m):
            upsert(m)
        case .content(let id, let c, let delta):
            guard let i = locate(id, c) else { return }
            if delta { append(c, at: i) } else { replace(c, at: i) }
        case .usage(let u):
            if let u { usage = u }
        case .streamError(let text):
            outcome = .failed(text)
        case .replayEnd, .reconnectRequired, .ignored:
            break
        }
    }

    private mutating func upsert(_ m: WireMessage) {
        guard let i = index[m.id] else {
            index[m.id] = messages.count
            messages.append(m)
            return
        }
        var merged = m
        // 空 content 的状态更新不能抹掉已收到的正文。
        if m.content.isEmpty { merged.content = messages[i].content }
        merged.turnID = m.turnID ?? messages[i].turnID
        messages[i] = merged
    }

    /// 工具收尾快照可能不带 msg_id，此时按 call_id 和消息类别归位。
    private func locate(_ id: String?, _ c: WireContent) -> Int? {
        if let id { return index[id] }
        guard let call = c.data?["call_id"]?.string else { return nil }
        let isOutput = c.data?["output"] != nil
        return messages.lastIndex { $0.callID == call && (isOutput ? $0.isToolOutput : $0.isToolCall) }
    }

    private mutating func append(_ c: WireContent, at i: Int) {
        guard let last = messages[i].content.indices.last, messages[i].content[last].open,
              messages[i].content[last].type == c.type else {
            messages[i].content.append(c)
            return
        }
        if c.type == "data" {
            guard messages[i].isToolCall, case .object(var old)? = messages[i].content[last].data,
                  let new = c.data?.object else {
                messages[i].content[last].data = c.data
                return
            }
            for (key, value) in new {
                if key == "arguments", let a = old[key]?.string, let b = value.string { old[key] = .string(a + b) }
                else if value != .null, value != .string("") { old[key] = value }
            }
            messages[i].content[last].data = .object(old)
        } else if let t = c.text {
            messages[i].content[last].text = (messages[i].content[last].text ?? "") + t
        }
    }

    private mutating func replace(_ c: WireContent, at i: Int) {
        if let last = messages[i].content.indices.last, messages[i].content[last].type == c.type {
            messages[i].content[last] = c
        } else {
            messages[i].content.append(c)
        }
    }
}

struct TurnSnapshot: Sendable {
    var sequence = 0
    var messages: [WireMessage] = []
    var items: [ChatItem] = []
    var turnID: String?
    var usage: ContextUsage?
    var outcome: TurnReducer.Outcome?
}

/// 在后台解码、归并并生成界面数据，最多约每 50 毫秒向界面提交一次。
actor TurnPump {
    enum End: Sendable { case terminal(TurnReducer.Outcome), interrupted, streamError(String) }

    private var reducer = TurnReducer()
    private var flushTask: Task<Void, Never>?
    private var cache = ChatItemBuilder.Cache()
    private var sequence = 0
    private let emit: @MainActor @Sendable (TurnSnapshot) -> Void

    init(emit: @escaping @MainActor @Sendable (TurnSnapshot) -> Void) { self.emit = emit }

    /// 读完一条流。返回时最后一次快照已提交到界面。
    /// `receivedAny` 为 false 表示服务端返回了空流（任务已结束）。
    func run(_ bytes: URLSession.AsyncBytes) async -> (end: End, receivedAny: Bool) {
        var parser = SSEParser()
        var any = false
        var result: End?
        var closer: Task<Void, Never>?
        do {
            for try await byte in bytes {
                guard let data = parser.feed(byte) else { continue }
                any = true
                let end = ingest(data)
                if result == nil, let end {
                    result = end
                    guard case .terminal = end else { break }
                    // 终态之后服务端还会补发一次用量，随后关闭连接；最多再等 2 秒。
                    await flush()
                    let task = bytes.task
                    closer = Task { try? await Task.sleep(for: .seconds(2)); task.cancel() }
                }
            }
        } catch {}
        closer?.cancel()
        bytes.task.cancel()
        if result == nil, !Task.isCancelled, let data = parser.finish() { any = true; result = ingest(data) }
        await flush()
        return (result ?? .interrupted, any)
    }

    private func ingest(_ data: Data) -> End? {
        let event = StreamEvent.decode(data)
        switch event {
        case .ignored, .replayEnd: return nil
        case .reconnectRequired: return .interrupted
        case .streamError(let text): return .streamError(text)
        default: break
        }
        reducer.apply(event)
        if let outcome = reducer.outcome { return .terminal(outcome) }
        schedule()
        return nil
    }

    private func schedule() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            await self?.publish()
        }
    }

    private func publish() async {
        flushTask = nil
        await emit(snapshot())
    }

    private func flush() async {
        flushTask?.cancel()
        flushTask = nil
        guard !Task.isCancelled else { return }
        await emit(snapshot())
    }

    private func snapshot() -> TurnSnapshot {
        sequence += 1
        return TurnSnapshot(sequence: sequence, messages: reducer.messages,
                     items: ChatItemBuilder.build(reducer.messages, live: reducer.outcome == nil, cache: &cache),
                     turnID: reducer.turnID, usage: reducer.usage, outcome: reducer.outcome)
    }
}
