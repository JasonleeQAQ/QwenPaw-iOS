import Charts
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @State private var version: String?
    @State private var confirmLogout = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section("服务器") {
                    LabeledContent("地址", value: workspace.api.server.host() ?? "")
                    LabeledContent("版本", value: version ?? "…")
                    LabeledContent("用户", value: app.username)
                }
                Section {
                    NavigationLink {
                        ModelPicker(selected: workspace.globalModel) { await setModel($0, agent: nil) }
                    } label: { LabeledContent("全局默认模型", value: workspace.globalModel?.model ?? "未设置") }
                    if let agent = workspace.agent {
                        NavigationLink {
                            ModelPicker(selected: agent.activeModel) { await setModel($0, agent: agent.id) }
                        } label: { LabeledContent("“\(agent.name)”的模型", value: agent.activeModel?.model ?? "跟随全局") }
                    }
                } header: { Text("模型") }
                if let agent = workspace.agent {
                    Section("智能体：\(agent.name)") {
                        NavigationLink { RunningConfigView(agent: agent.id) } label: { Label("运行参数", systemImage: "slider.horizontal.3") }
                        NavigationLink { ToggleListView(agent: agent.id, kind: .skill, title: "技能") } label: { Label("技能", systemImage: "wand.and.stars") }
                        NavigationLink { ToggleListView(agent: agent.id, kind: .tool, title: "工具") } label: { Label("工具", systemImage: "wrench.and.screwdriver") }
                        NavigationLink { ToggleListView(agent: agent.id, kind: .mcp, title: "MCP") } label: { Label("MCP", systemImage: "point.3.connected.trianglepath.dotted") }
                        NavigationLink { CronView(agent: agent.id) } label: { Label("定时任务", systemImage: "clock") }
                        NavigationLink { ArchivedView(agent: agent.id) } label: { Label("已归档的会话", systemImage: "archivebox") }
                    }
                }
                Section { NavigationLink { VoiceSettingsView() } label: { Label("语音输入", systemImage: "mic") } }
                Section { NavigationLink { UsageView() } label: { Label("用量", systemImage: "chart.bar") } }
                Section { Button("退出登录", role: .destructive) { confirmLogout = true } } footer: {
                    Text("更换服务器地址需要先退出登录。")
                }
            }
            .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", role: .confirm) { dismiss() } } }
            .confirmationDialog("退出当前设备的登录？", isPresented: $confirmLogout, titleVisibility: .visible) {
                Button("退出登录", role: .destructive) { Task { await app.logout() } }
                Button("取消", role: .cancel) {}
            }
            .task {
                version = (try? await workspace.api.version()) ?? "未知"
                await workspace.refreshAgents()
            }
        }
    }

    private func setModel(_ slot: ModelSlot, agent: String?) async -> String? {
        do { try await workspace.api.setActiveModel(slot, agent: agent) } catch { return error.userMessage }
        await workspace.refreshAgents()
        return nil
    }
}

/// 加载 / 失败 / 内容三态。
private struct Loadable<Value: Sendable, Content: View>: View {
    let load: () async throws -> Value
    @Binding var value: Value?
    @ViewBuilder let content: (Value) -> Content
    @State private var error: String?

    var body: some View {
        Group {
            if let value { content(value) }
            else if let error {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "wifi.exclamationmark")
                } description: { Text(error) } actions: { Button("重试") { Task { await run() } } }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await run() }
        .refreshable { await run() }
    }

    private func run() async {
        error = nil
        do { value = try await load() } catch { if !error.isCancellation, value == nil { self.error = error.userMessage } }
    }
}

struct RunningConfigView: View {
    @Environment(Workspace.self) private var workspace
    let agent: String
    @State private var config: RunningConfig?
    @State private var iters = 100
    @State private var timeout = 60.0
    @State private var level: ApprovalLevel?
    @State private var saving = false
    @State private var message: String?
    @State private var failed = false
    @State private var confirmOff = false

    private var changes: [String: JSONValue] {
        guard let config else { return [:] }
        var out: [String: JSONValue] = [:]
        if iters != config.maxIters { out["max_iters"] = .int(Int64(iters)) }
        if timeout != config.shellTimeout { out["shell_command_timeout"] = .double(timeout) }
        if let level, level != config.approvalLevel { out["approval_level"] = .string(level.rawValue) }
        return out
    }

    var body: some View {
        Loadable(load: { try await workspace.api.runningConfig(agent: agent) }, value: $config) { config in
            Form {
                Section("可修改") {
                    LabeledContent("最大迭代次数") {
                        TextField("100", value: $iters, format: .number.grouping(.never)).keyboardType(.numberPad).accessibilityIdentifier("config.max_iters").multilineTextAlignment(.trailing)
                    }
                    LabeledContent("命令超时（秒）") {
                        TextField("60", value: $timeout, format: .number.grouping(.never)).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    Picker("工具审批", selection: $level) {
                        if config.approvalLevel == nil { Text("未设置").tag(ApprovalLevel?.none) }
                        ForEach(ApprovalLevel.allCases) { Text($0.title).tag(Optional($0)) }
                    }
                }
                Section {
                    Button { if level == .off, config.approvalLevel != .off { confirmOff = true } else { save() } } label: {
                        if saving { ProgressView() } else { Text("保存") }
                    }
                    .disabled(changes.isEmpty || saving || iters < 1 || timeout < 1)
                } footer: {
                    if let message { Text(message).foregroundStyle(failed ? .red : .secondary) }
                    else if iters < 1 || timeout < 1 { Text("数值不能小于 1").foregroundStyle(.red) }
                }
                Section("其他参数（只读）") {
                    ForEach(readOnly(config), id: \.0) { key, value in
                        LabeledContent(key) { Text(value).lineLimit(3).font(.footnote) }.font(.footnote)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("运行参数")
        .onChange(of: config) { _, c in if let c { iters = c.maxIters; timeout = c.shellTimeout; level = c.approvalLevel } }
        .confirmationDialog("关闭工具防护？", isPresented: $confirmOff, titleVisibility: .visible) {
            Button("关闭防护并保存", role: .destructive) { save() }
            Button("取消", role: .cancel) {}
        } message: { Text("智能体将不经审批直接执行所有工具，包括删除文件和运行命令。") }
    }

    private func readOnly(_ c: RunningConfig) -> [(String, String)] {
        (c.raw.object ?? [:]).filter { !RunningConfig.editable.contains($0.key) }.sorted { $0.key < $1.key }.map { key, value in
            switch value {
            case .object(let o): (key, "\(o.count) 项") // 嵌套配置可能含密钥，不展开
            case .array(let a): (key, "\(a.count) 项")
            case .null: (key, "未设置")
            case .bool(let b): (key, b ? "开" : "关")
            default: (key, value.displayText)
            }
        }
    }

    private func save() {
        let pending = changes
        saving = true
        message = nil
        Task {
            defer { saving = false }
            do {
                config = try await workspace.api.updateRunningConfig(agent: agent, changes: pending)
                failed = false
                message = "已保存，其余参数核对无变化"
            } catch {
                failed = true
                message = error.userMessage
                if let fresh = try? await workspace.api.runningConfig(agent: agent) { config = fresh }
            }
        }
    }
}

struct ToggleListView: View {
    @Environment(Workspace.self) private var workspace
    let agent: String
    let kind: Toggleable.Kind
    let title: String
    @State private var items: [Toggleable]?
    @State private var busy: Set<String> = []
    @State private var error: String?
    @State private var search = ""

    var body: some View {
        Loadable(load: { try await workspace.api.toggles(agent: agent, kind) }, value: $items) { items in
            List(items.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { item in
                Toggle(isOn: .init(get: { item.enabled }, set: { set(item, $0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                        if !item.detail.isEmpty { Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                    }
                }
                .disabled(busy.contains(item.id))
            }
            .overlay { if items.isEmpty { ContentUnavailableView("没有内容", systemImage: "tray") } }
            .searchable(text: $search, prompt: "搜索")
        }
        .navigationTitle(title)
        .alert("操作失败", isPresented: .init(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("好") {} } message: { Text(error ?? "") }
    }

    private func set(_ item: Toggleable, _ on: Bool) {
        change(item.id, on)
        busy.insert(item.id)
        Task {
            do { try await workspace.api.set(agent: agent, item, enabled: on) } catch {
                change(item.id, !on)
                self.error = error.userMessage
            }
            busy.remove(item.id)
        }
    }

    private func change(_ id: String, _ on: Bool) {
        if let i = items?.firstIndex(where: { $0.id == id }) { items?[i].enabled = on }
    }
}

struct CronView: View {
    @Environment(Workspace.self) private var workspace
    let agent: String
    @State private var jobs: [CronJob]?
    @State private var message: String?
    @State private var running: CronJob?
    @State private var editing: CronJob?

    var body: some View {
        Loadable(load: { try await workspace.api.cronJobs(agent: agent) }, value: $jobs) { jobs in
            List(jobs) { job in
                HStack {
                    Button { editing = job } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(job.name)
                            Text(job.schedule).font(.caption).foregroundStyle(.secondary)
                            if !job.enabled { Text("已暂停").font(.caption).foregroundStyle(.orange) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("编辑任务")
                    Menu {
                        Button("编辑", systemImage: "pencil") { editing = job }
                        Button("立即运行", systemImage: "play") { running = job }
                        if job.enabled { Button("暂停", systemImage: "pause") { act(job, "pause", "已暂停") } }
                        else { Button("恢复", systemImage: "arrow.clockwise") { act(job, "resume", "已恢复") } }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                        .accessibilityLabel("\(job.name) 的操作")
                }
            }
            .overlay { if jobs.isEmpty { ContentUnavailableView("没有定时任务", systemImage: "clock") } }
        }
        .navigationTitle("定时任务")
        .navigationDestination(item: $editing) { job in
            CronEditor(agent: agent, job: job) {
                if let list = try? await workspace.api.cronJobs(agent: agent) { jobs = list }
            }
        }
        .confirmationDialog("立即运行“\(running?.name ?? "")”？", isPresented: .init(get: { running != nil }, set: { if !$0 { running = nil } }),
                            titleVisibility: .visible) {
            Button("运行") { if let job = running { act(job, "run", "已开始运行") } }
            Button("取消", role: .cancel) {}
        }
        .alert(message ?? "", isPresented: .init(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("好") {} }
    }

    private func act(_ job: CronJob, _ action: String, _ done: String) {
        Task {
            do {
                try await workspace.api.cron(agent: agent, job: job.id, action: action)
                message = done
                jobs = try await workspace.api.cronJobs(agent: agent)
            } catch { message = error.userMessage }
        }
    }
}

struct ArchivedView: View {
    @Environment(Workspace.self) private var workspace
    let agent: String
    @State private var chats: [Chat]?
    @State private var error: String?

    var body: some View {
        Loadable(load: { try await workspace.api.chats(agent: agent, archived: true).sorted { $0.updatedAt > $1.updatedAt } }, value: $chats) { chats in
            List(chats) { chat in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(chat.name).lineLimit(1)
                        Text(chat.updatedAt, format: .dateTime.year().month().day()).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("恢复") { restore(chat) }.buttonStyle(.bordered)
                }
            }
            .overlay { if chats.isEmpty { ContentUnavailableView("没有已归档的会话", systemImage: "archivebox") } }
        }
        .navigationTitle("已归档的会话")
        .alert("操作失败", isPresented: .init(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("好") {} } message: { Text(error ?? "") }
    }

    private func restore(_ chat: Chat) {
        Task {
            do {
                try await workspace.api.setArchived(agent: agent, chat: chat.id, false)
                chats?.removeAll { $0.id == chat.id }
                await workspace.refreshChats()
            } catch { self.error = error.userMessage }
        }
    }
}

struct UsageView: View {
    @Environment(Workspace.self) private var workspace
    @State private var usage: TokenUsage?

    var body: some View {
        Loadable(load: { try await workspace.api.tokenUsage() }, value: $usage) { u in
            List {
                Section("最近 30 天") {
                    LabeledContent("输入", value: u.input.formatted())
                    LabeledContent("输出", value: u.output.formatted())
                    LabeledContent("调用次数", value: u.calls.formatted())
                }
                if u.byDate.count > 1 {
                    Section("每日用量（token）") {
                        Chart(u.byDate) { row in
                            BarMark(x: .value("日期", String(row.id.suffix(5))), y: .value("token", row.total))
                        }
                        // 日期是分类轴，不会自动抽稀标签，这里每隔几天标一个。
                        .chartXAxis {
                            let step = max(1, (u.byDate.count + 4) / 5)
                            AxisMarks { value in
                                if value.index % step == 0 { AxisValueLabel(collisionResolution: .disabled) }
                            }
                        }
                        .chartYAxis {
                            AxisMarks { AxisGridLine(); AxisValueLabel(format: IntegerFormatStyle<Int>.number.notation(.compactName)) }
                        }
                        .frame(height: 180).padding(.vertical, 8)
                    }
                }
                Section("按模型") {
                    ForEach(u.byModel) { row in
                        LabeledContent { Text(row.total.formatted()).monospacedDigit() } label: {
                            Text(row.id).lineLimit(2)
                            Text("\(row.calls) 次调用")
                        }
                    }
                }
            }
        }
        .navigationTitle("用量")
    }
}
