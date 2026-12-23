import Foundation
import Network
import Observation

/// 登录后的全部业务状态：智能体、会话列表、打开过的会话、审批。
@MainActor @Observable
final class Workspace {
    let api: APIClient
    private(set) var agents: [Agent] = []
    private(set) var agentID: String?
    private(set) var chats: [Chat] = []
    private(set) var groups: [ChatGroup] = []
    private(set) var listError: String?
    private(set) var listLoaded = false
    private(set) var current: Conversation?
    private(set) var approvals: [PendingApproval] = []
    private(set) var online = true
    private(set) var globalModel: ModelSlot?
    /// 侧边栏的分组筛选。分组属于各个智能体，切换智能体后必须清空，否则列表会被筛成空的。
    var groupFilter: String?
    var alert: String?

    @ObservationIgnored private var open: [Conversation] = []
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var active = true
    @ObservationIgnored private var backgroundedAt: Date?
    @ObservationIgnored private let monitor = NWPathMonitor()
    /// 用户点过、但服务端列表里可能还没消失的审批。
    @ObservationIgnored private var resolved: Set<String> = []

    init(api: APIClient) {
        self.api = api
        monitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(ok) }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    func shutdown() {
        monitor.cancel()
        pollTask?.cancel()
        open.forEach { $0.close() }
        open = []
        current = nil
    }

    var agent: Agent? { agents.first { $0.id == agentID } }

    /// 会话实际使用的模型：未发送的选择 → 会话自己的 → 智能体默认 → 全局默认。
    func model(for c: Conversation) -> ModelSlot? {
        c.pendingModel ?? c.chat?.model ?? agents.first { $0.id == c.agentID }?.activeModel ?? globalModel
    }

    // MARK: 智能体

    func load() async {
        do {
            agents = try await api.agents()
            globalModel = try? await api.activeModel()
            let keep = [agentID, Preferences.lastAgentID].compactMap { $0 }.first { id in agents.contains { $0.id == id } }
            guard let id = keep ?? agents.first(where: \.pinned)?.id ?? agents.first?.id else {
                listError = "没有可用于聊天的智能体"
                return
            }
            if agentID != id || current == nil { await select(agent: id) } else { await refreshChats() }
        } catch {
            if !error.isCancellation { listError = error.userMessage }
        }
    }

    func select(agent id: String) async {
        guard agentID != id || current == nil else { return }
        agentID = id
        Preferences.lastAgentID = id
        chats = []
        groups = []
        groupFilter = nil
        listLoaded = false
        newChat()
        await refreshChats()
    }

    func refreshAgents() async { 
        if let list = try? await api.agents() { agents = list }
        if let m = try? await api.activeModel() { globalModel = m }
    }

    // MARK: 会话列表

    func refreshChats() async {
        guard let agent = agentID else { return }
        do {
            async let g = try? api.groups(agent: agent)
            let list = try await api.chats(agent: agent, archived: false)
            let newGroups = await g
            guard agent == agentID else { return }
            apply(list)
            if let newGroups {
                groups = newGroups
                if let f = groupFilter, !newGroups.contains(where: { $0.id == f }) { groupFilter = nil }
            }
            listError = nil
            listLoaded = true
            updatePolling()
        } catch {
            if agent == agentID, !error.isCancellation { listError = error.userMessage }
        }
    }

    private func apply(_ list: [Chat]) {
        chats = list.sorted { $0.updatedAt > $1.updatedAt }
        for c in open { if let id = c.chat?.id, let fresh = list.first(where: { $0.id == id }) { c.update(chat: fresh) } }
    }

    func isRunning(_ chat: Chat) -> Bool {
        if let c = open.first(where: { $0.chat?.id == chat.id }) { return c.isBusy || (c !== current && chat.running) }
        return chat.running
    }

    func newChat() {
        guard let agentID else { return }
        if let c = current, c.agentID == agentID, c.chat == nil { return }
        let blank = open.first { $0.agentID == agentID && $0.chat == nil }
        show(blank ?? Conversation(api: api, workspace: self, agentID: agentID, chat: nil))
    }

    func select(_ chat: Chat) {
        guard let agentID else { return }
        if let c = open.first(where: { $0.chat?.id == chat.id }) { show(c) } else {
            show(Conversation(api: api, workspace: self, agentID: agentID, chat: chat))
        }
    }

    private func show(_ c: Conversation) {
        current = c
        open.removeAll { $0 === c }
        open.append(c)
        // 只回收空闲会话；运行中的保留，切回时内容不丢。
        while open.count > 8, let i = open.firstIndex(where: { !$0.isBusy && $0 !== current }) { open.remove(at: i) }
        Task { await c.open() }
    }

    func rename(_ chat: Chat, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != chat.name else { return }
        await mutate(chat) { $0.name = name } call: { try await $0.updateChat(agent: $1, chat: chat.id, ChatPatch(name: name)) }
    }

    func setPinned(_ chat: Chat, _ pinned: Bool) async {
        await mutate(chat) { $0.pinned = pinned } call: { try await $0.updateChat(agent: $1, chat: chat.id, ChatPatch(pinned: pinned)) }
    }

    func move(_ chat: Chat, to group: ChatGroup) async {
        await mutate(chat) { $0.groupID = group.id } call: { try await $0.updateChat(agent: $1, chat: chat.id, ChatPatch(groupID: group.id)) }
    }

    private func mutate(_ chat: Chat, _ change: (inout Chat) -> Void,
                        call: @Sendable (APIClient, String) async throws -> Chat?) async {
        guard let agentID, let i = chats.firstIndex(where: { $0.id == chat.id }) else { return }
        let old = chats[i]
        change(&chats[i])
        open.first { $0.chat?.id == chat.id }?.update(chat: chats[i])
        do { _ = try await call(api, agentID) } catch {
            if let i = chats.firstIndex(where: { $0.id == chat.id }) { chats[i] = old }
            open.first { $0.chat?.id == chat.id }?.update(chat: old)
            alert = error.userMessage
        }
        await refreshChats()
    }

    func archive(_ chat: Chat) async {
        guard let agentID else { return }
        do {
            try await api.setArchived(agent: agentID, chat: chat.id, true)
            forget(chat, erase: false)
        } catch { alert = error.userMessage }
        await refreshChats()
    }

    func delete(_ chat: Chat) async {
        guard let agentID else { return }
        do {
            try await api.deleteChat(agent: agentID, chat: chat.id)
            forget(chat, erase: true)
        } catch { alert = error.userMessage }
        await refreshChats()
    }

    private func forget(_ chat: Chat, erase: Bool) {
        chats.removeAll { $0.id == chat.id }
        if let c = open.first(where: { $0.chat?.id == chat.id }) {
            c.close()
            open.removeAll { $0 === c }
            if current === c { current = nil; newChat() }
        }
        if erase { Preferences.forget(chatID: chat.id) }
    }

    // MARK: 会话回调

    func conversationCreated(_ c: Conversation, _ chat: Chat) {
        if c.agentID == agentID, !chats.contains(where: { $0.id == chat.id }) { chats.insert(chat, at: 0) }
    }

    func conversationStarted(_ c: Conversation) { updatePolling() }

    func conversationSettled(_ c: Conversation) {
        Task {
            await refreshChats()
            // 标题由服务端异步生成，稍后再取一次。
            try? await Task.sleep(for: .seconds(6))
            await refreshChats()
        }
    }

    // MARK: 前后台与网络

    func sceneChanged(active now: Bool) {
        guard active != now else { return }
        active = now
        if now {
            let away = backgroundedAt.map { Date.now.timeIntervalSince($0) } ?? 0
            backgroundedAt = nil
            if away > 3 { open.filter(\.isBusy).forEach { $0.nudge() } }
            Task {
                if agents.isEmpty { await load() } else { await refreshChats() }
                if let c = current, !c.isBusy, away > 3 { await c.open() }
            }
        } else {
            backgroundedAt = .now
        }
        updatePolling()
    }

    private func networkChanged(_ ok: Bool) {
        let recovered = ok && !online
        online = ok
        guard recovered, active else { return }
        open.filter(\.isBusy).forEach { $0.nudge() }
        Task { if agents.isEmpty { await load() } else { await refreshChats() } }
    }

    // MARK: 审批

    func approvals(for c: Conversation) -> [PendingApproval] {
        guard let s = c.chat?.sessionID else { return [] }
        return approvals.filter { $0.rootSessionID == s }
    }

    var otherApprovals: [PendingApproval] {
        approvals.filter { $0.rootSessionID != current?.chat?.sessionID }
    }

    private var hasRunning: Bool { open.contains(where: \.isBusy) || chats.contains(where: \.running) }

    /// 仅在前台且有会话运行时轮询，间隔 2 秒。
    private func updatePolling() {
        guard active, hasRunning || !approvals.isEmpty else {
            pollTask?.cancel()
            pollTask = nil
            return
        }
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                if let list = try? await self.api.pendingApprovals(), !Task.isCancelled {
                    self.resolved.formIntersection(list.map(\.id))
                    let fresh = list.filter { !self.resolved.contains($0.id) }
                    if fresh != self.approvals { self.approvals = fresh }
                }
                tick += 1
                // 其他会话在服务端结束后要更新运行标记，否则轮询停不下来。
                if tick % 5 == 0 { await self.refreshChats() }
                if Task.isCancelled { return }
                if !self.hasRunning, self.approvals.isEmpty { self.pollTask = nil; return }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func resolve(_ a: PendingApproval, approve: Bool, scope: ApprovalScope = .once) async {
        do {
            try await api.resolve(a, approve: approve, scope: scope)
        } catch APIError.notFound {
        } catch APIError.conflict {
        } catch {
            alert = error.userMessage
            return
        }
        resolved.insert(a.id)
        approvals.removeAll { $0.id == a.id }
    }
}
