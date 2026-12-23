import Foundation
import Observation

/// 一个会话的全部状态。切换到别的会话后对象仍保留，各自的流互不影响。
@MainActor @Observable
final class Conversation: Identifiable {
    enum Phase: Equatable {
        case idle, sending, streaming, stopping
        case reconnecting(attempt: Int)
    }
    enum Loading: Equatable { case none, loading, failed(String) }

    @ObservationIgnored let id = UUID()
    let agentID: String
    private(set) var chat: Chat?
    private(set) var phase: Phase = .idle
    private(set) var loading: Loading = .none
    private(set) var loadingOlder = false
    private(set) var hasMore = false
    private(set) var historyItems: [ChatItem] = []
    private(set) var liveItems: [ChatItem] = []
    private(set) var usage: ContextUsage?
    /// 上一轮的结果提示（失败、已停止）。
    private(set) var notice: String?
    var alert: String?

    var draft: String { didSet { Preferences.setDraft(draft, draftKey) } }
    var uploads: [Upload] = []
    var pendingModel: ModelSlot?
    var pendingThinking: String?
    /// 当前模型支持的思考强度与取值，输入框展开时读取。
    var thinking: ThinkingInfo?

    struct Upload: Identifiable, Equatable {
        enum State: Equatable { case uploading, ready(Attachment), failed(String) }
        let id = UUID()
        var name: String
        var kind: Attachment.Kind
        var preview: Data?
        var state: State
    }

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private weak var workspace: Workspace?
    @ObservationIgnored private var history: [WireMessage] = []
    @ObservationIgnored private var live: [WireMessage] = []
    @ObservationIgnored private var liveTurnID: String?
    @ObservationIgnored private var nextBefore: String?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var streamTask: Task<(TurnPump.End, Bool), any Error>?
    @ObservationIgnored private var backoff: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var renderToken = 0

    init(api: APIClient, workspace: Workspace, agentID: String, chat: Chat?) {
        self.api = api
        self.workspace = workspace
        self.agentID = agentID
        self.chat = chat
        draft = Preferences.draft(chat?.id ?? "new." + agentID)
    }

    private var draftKey: String { chat?.id ?? "new." + agentID }
    var isBusy: Bool { phase != .idle }
    var isWritable: Bool { chat?.isWritable ?? true }
    var isEmpty: Bool { historyItems.isEmpty && liveItems.isEmpty }
    var canSend: Bool {
        guard !isBusy, isWritable, loading == .none else { return false }
        let ready = uploads.allSatisfy { if case .ready = $0.state { true } else { false } }
        return ready && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !uploads.isEmpty)
    }

    func update(chat new: Chat) {
        guard chat?.id == new.id else { return }
        chat = new
    }

    // MARK: 历史

    func open() async {
        guard let chat, loading != .loading, runTask == nil else { return }
        // 已加载过的会话静默刷新：其他设备可能追加了内容。
        if !loaded { loading = .loading }
        do {
            let running = try await api.isRunning(agent: agentID, chat: chat.id)
            guard runTask == nil else { loading = .none; return }
            if !loaded || !running { try await reloadHistory() }
            loading = .none
            if running, runTask == nil { recover() }
        } catch {
            if !loaded { loading = error.isCancellation ? .none : .failed(error.userMessage) }
        }
    }

    /// 以服务端历史为准重建内容，同时清空本轮的流式内容。
    private func reloadHistory() async throws {
        guard let chat else { return }
        let page = try await api.history(agent: agentID, chat: chat.id)
        history = page.messages
        nextBefore = page.nextBefore
        live = []
        liveTurnID = nil
        usage = history.reversed().lazy.compactMap(\.usage).first ?? usage
        let items = await render(history)
        if let items { historyItems = items }
        liveItems = []
        hasMore = page.hasMore
        loaded = true
    }

    func loadOlder() async {
        guard let chat, hasMore, !loadingOlder, let cursor = nextBefore, !isBusy else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            let page = try await api.history(agent: agentID, chat: chat.id, before: cursor)
            guard cursor == nextBefore else { return } // 期间历史已被整体刷新
            let known = Set(history.map(\.id))
            history = page.messages.filter { !known.contains($0.id) } + history
            nextBefore = page.nextBefore
            if let items = await render(history) { historyItems = items }
            hasMore = page.hasMore
        } catch {
            if !error.isCancellation { alert = error.userMessage }
        }
    }

    /// 后台生成界面数据；被更新的请求取代时返回 nil。
    private func render(_ messages: [WireMessage]) async -> [ChatItem]? {
        renderToken += 1
        let token = renderToken
        let items = await Task.detached(priority: .userInitiated) { ChatItemBuilder.build(messages, live: false) }.value
        return token == renderToken ? items : nil
    }

    // MARK: 发送

    func send() {
        guard canSend, runTask == nil else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedUploads = uploads
        let files = uploads.compactMap { if case .ready(let a) = $0.state { a } else { nil } }
        notice = nil
        phase = .sending
        draft = ""
        uploads = []
        runTask = Task {
            await perform(text: text, files: files, uploads: savedUploads)
            runTask = nil
            phase = .idle
            workspace?.conversationSettled(self)
        }
    }

    private func perform(text: String, files: [Attachment], uploads saved: [Upload]) async {
        func restore(_ error: any Error) {
            if draft.isEmpty { draft = text }
            if uploads.isEmpty { uploads = saved }
            if !error.isCancellation { alert = error.userMessage }
        }

        let clientID = UUID().uuidString.lowercased()
        await commitLive()
        let local = WireMessage(id: clientID, role: "user", content: Self.localContent(text, files), clientID: clientID)
        history.append(local)
        historyItems += ChatItemBuilder.build([local], live: false)

        do {
            try await prepareChat(firstMessage: text.isEmpty ? (files.first?.name ?? "附件") : text)
        } catch {
            removeLocal(clientID)
            restore(error)
            return
        }
        guard let chat else { return }
        loaded = true
        workspace?.conversationStarted(self)

        let body = APIClient.chatBody(SessionRef(chat), text: text, attachments: files, clientID: clientID,
                                      approval: Preferences.approvalLevel(chat.id))
        do {
            let end = try await stream { [api, agentID] in try await api.startTurn(agent: agentID, body: body) }
            await finish(end.0)
        } catch let error as APIError where !error.isAmbiguous {
            // 服务端明确没有接收：撤回本地气泡，内容还给输入框。
            removeLocal(clientID)
            restore(error)
            if case .conflict = error {
                alert = "该会话已有任务在运行，消息未发送，已放回输入框"
                await recoverLoop()
            }
        } catch {
            // 不确定是否送达：绝不重发，由服务端状态和历史判断。
            await recoverLoop()
            let delivered = history.contains { $0.clientID == clientID && $0.id != clientID }
                || (history.last { $0.role == "user" }.map { $0.id != clientID && $0.content.compactMap(\.text).joined() == text } ?? false)
            if !Task.isCancelled, !delivered {
                removeLocal(clientID)
                restore(APIError.message("消息未送达服务器，已放回输入框"))
            }
        }
    }

    private static func localContent(_ text: String, _ files: [Attachment]) -> [WireContent] {
        var out = text.isEmpty ? [] : [WireContent(text: text)]
        for f in files {
            var c = WireContent(text: "")
            c.type = f.kind.rawValue; c.text = nil; c.url = f.url; c.fileName = f.name
            out.append(c)
        }
        return out
    }

    private func removeLocal(_ id: String) {
        history.removeAll { $0.id == id }
        historyItems.removeAll { $0.id == id }
    }

    private func prepareChat(firstMessage: String) async throws {
        if chat == nil {
            let oldKey = draftKey
            let created = try await api.createChat(agent: agentID, firstMessage: firstMessage)
            chat = created
            Preferences.setDraft("", oldKey)
            Preferences.setDraft(draft, created.id)
            workspace?.conversationCreated(self, created)
        }
        guard let chat else { return }
        if let model = pendingModel {
            try await api.setChatModel(agent: agentID, chat: chat.id, model)
            pendingModel = nil
        }
        if let level = pendingThinking {
            _ = try await api.setThinking(agent: agentID, chat: chat.id, level: level)
            pendingThinking = nil
        }
    }

    /// 上一轮的流式内容并入历史区，为新一轮腾出位置。
    private func commitLive() async {
        guard !live.isEmpty else { return }
        history += live
        historyItems += liveItems
        live = []
        liveItems = []
        liveTurnID = nil
    }

    // MARK: 流

    private func stream(_ open: @escaping @Sendable () async throws -> URLSession.AsyncBytes) async throws -> (TurnPump.End, Bool) {
        generation += 1
        let current = generation
        var last = 0
        let pump = TurnPump { [weak self] snapshot in
            guard let self, self.generation == current, snapshot.sequence > last else { return }
            last = snapshot.sequence
            self.apply(snapshot)
        }
        let task = Task.detached(priority: .userInitiated) { () async throws -> (TurnPump.End, Bool) in
            let bytes = try await open()
            return await pump.run(bytes)
        }
        streamTask = task
        defer { streamTask = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func apply(_ s: TurnSnapshot) {
        // 重连初期的空快照不覆盖屏幕上已有的内容。
        guard !s.messages.isEmpty || s.outcome != nil || s.turnID != nil else { return }
        if s.outcome == nil, phase != .stopping { phase = .streaming }
        if let turn = s.turnID, liveTurnID != turn {
            liveTurnID = turn
            // 历史里可能已有本轮的部分助手内容，接回会完整重放，先移除以免重复。
            if history.contains(where: { $0.turnID == turn && $0.role != "user" }) {
                history.removeAll { $0.turnID == turn && $0.role != "user" }
                historyItems = ChatItemBuilder.build(history, live: false)
            }
        }
        if !s.messages.isEmpty || live.isEmpty {
            live = s.messages
            liveItems = s.items
        }
        if let u = s.usage { usage = u }
    }

    private func finish(_ end: TurnPump.End) async {
        switch end {
        case .terminal(.completed): break
        case .terminal(.cancelled): notice = "已停止"
        case .terminal(.failed(let text)): notice = text
        case .interrupted: await recoverLoop()
        case .streamError(let text):
            await recoverLoop()
            if !Task.isCancelled, notice == nil { notice = text }
        }
    }

    // MARK: 接回

    /// 会话已知在服务端运行（刚打开、回到前台），接回输出。
    func recover() {
        guard runTask == nil, chat != nil else { return }
        phase = .reconnecting(attempt: 0)
        runTask = Task {
            await recoverLoop()
            runTask = nil
            phase = .idle
            workspace?.conversationSettled(self)
        }
    }

    static func delay(attempt: Int) -> Duration { .seconds([1, 2, 4, 8].indices.contains(attempt) ? [1, 2, 4, 8][attempt] : 15) }

    private func recoverLoop() async {
        guard let chat else { return }
        var attempt = 0
        while !Task.isCancelled {
            if phase != .stopping { phase = .reconnecting(attempt: attempt) }
            let started = ContinuousClock.now
            do {
                guard try await api.isRunning(agent: agentID, chat: chat.id) else {
                    try await reloadHistory()
                    return
                }
                let (end, receivedAny) = try await stream { [api, agentID] in
                    try await api.reattach(agent: agentID, SessionRef(chat))
                }
                if case .terminal(let outcome) = end {
                    switch outcome {
                    case .completed: break
                    case .cancelled: notice = "已停止"
                    case .failed(let text): notice = text
                    }
                    try await reloadHistory()
                    return
                }
                // 正常保持过一段时间的连接被反代切断，立即接回；瞬断则退避。
                if receivedAny, ContinuousClock.now - started > .seconds(5) { attempt = 0; continue }
            } catch APIError.unauthorized {
                return
            } catch APIError.notFound {
                notice = "会话不存在或已被删除"
                return
            } catch {
                if Task.isCancelled { return }
            }
            await pause(Self.delay(attempt: attempt))
            attempt += 1
        }
    }

    private func pause(_ d: Duration) async {
        let task = Task { _ = try? await Task.sleep(for: d) }
        backoff = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        backoff = nil
    }

    /// 回到前台或网络恢复：丢弃可能已僵死的连接，立即重新核对。
    func nudge() {
        if let backoff { backoff.cancel() }
        else { streamTask?.cancel() } // 之后只查询状态与历史，不会重发消息
    }

    // MARK: 停止

    func stop() async {
        guard let chat, isBusy, phase != .stopping else { return }
        phase = .stopping
        do {
            try await api.stop(agent: agentID, chat: chat.id)
            // 正常会收到 cancelled 终态；收不到就主动核对服务端状态。
            let current = generation
            Task {
                try? await Task.sleep(for: .seconds(4))
                guard phase == .stopping, generation == current else { return }
                phase = .reconnecting(attempt: 0)
                nudge()
            }
        } catch {
            if phase == .stopping { phase = .streaming }
            alert = "停止失败：" + error.userMessage
        }
    }

    func uploadData(_ p: UploadPreparer.Prepared) async throws -> String {
        try await api.upload(agent: agentID, data: p.data, fileName: p.name, mimeType: p.mime)
    }

    func close() {
        runTask?.cancel()
        streamTask?.cancel()
    }
}

// MARK: 思考强度

extension Conversation {
    func reloadThinking(_ api: APIClient) async {
        // 读不到时输入框只显示模型名；具体错误在模型面板里展示。
        if let t = try? await api.thinking(agent: agentID, chat: chat?.id, model: pendingModel) { thinking = t }
    }

    /// 输入框上显示的强度；模型不支持调整时为 nil。
    var effort: String? {
        guard let t = thinking, !t.options.isEmpty else { return nil }
        let level = pendingThinking ?? t.level
        let shown = level == "inherit" ? t.effective : level
        return shown == "inherit" ? nil : ThinkingInfo.title(shown)
    }
}
