import SwiftUI

/// 顶部切换器：智能体、本会话模型、思考强度。
struct ModelSheet: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    let conversation: Conversation
    @State private var thinking: ThinkingInfo?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section("智能体") {
                    ForEach(workspace.agents) { agent in
                        Button {
                            dismiss()
                            Task { await workspace.select(agent: agent.id) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(agent.name).foregroundStyle(.primary)
                                    if !agent.summary.isEmpty { Text(agent.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                                }
                                Spacer()
                                if agent.id == conversation.agentID { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(agent.id == conversation.agentID ? .isSelected : [])
                    }
                }
                if conversation.isWritable {
                    Section {
                        NavigationLink {
                            ModelPicker(selected: thinking?.model) { await choose($0) }
                        } label: {
                            LabeledContent("模型", value: thinking?.modelName ?? conversation.pendingModel?.model ?? "…")
                        }
                        if let thinking, !thinking.options.isEmpty {
                            Picker("思考强度", selection: .init(get: { conversation.pendingThinking ?? thinking.level },
                                                             set: { level in Task { await setThinking(level) } })) {
                                Text("默认（\(ThinkingInfo.title(thinking.effective))）").tag("inherit")
                                ForEach(thinking.options, id: \.self) { Text(ThinkingInfo.title($0)).tag($0) }
                                if thinking.level == "budget" { Text(ThinkingInfo.title("budget")).tag("budget") }
                            }
                        }
                    } header: { Text("本会话") } footer: {
                        if let error { Text(error).foregroundStyle(.red) } else { Text("只影响当前会话，默认模型在设置里修改。") }
                    }
                }
            }
            .navigationTitle("智能体与模型").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", role: .confirm) { dismiss() } } }
            .task { await reload() }
        }
        .presentationDetents([.medium, .large])
    }

    private func reload() async {
        do {
            thinking = try await workspace.api.thinking(agent: conversation.agentID, chat: conversation.chat?.id, model: conversation.pendingModel)
            error = nil
        } catch { if !error.isCancellation { self.error = error.userMessage } }
    }

    private func choose(_ slot: ModelSlot) async -> String? {
        if let chat = conversation.chat {
            do {
                try await workspace.api.setChatModel(agent: conversation.agentID, chat: chat.id, slot)
                await workspace.refreshChats()
            } catch { return error.userMessage }
        } else {
            conversation.pendingModel = slot
            conversation.pendingThinking = nil
        }
        await reload()
        return nil
    }

    private func setThinking(_ level: String) async {
        guard let chat = conversation.chat else {
            conversation.pendingThinking = level == "inherit" ? nil : level
            return
        }
        do { thinking = try await workspace.api.setThinking(agent: conversation.agentID, chat: chat.id, level: level); error = nil }
        catch { self.error = error.userMessage }
    }
}

struct ModelPicker: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    let selected: ModelSlot?
    /// 返回错误文字；nil 表示成功。
    let choose: (ModelSlot) async -> String?
    @State private var models: [ModelOption]?
    @State private var search = ""
    @State private var error: String?
    @State private var busy: ModelSlot?

    private var sections: [(String, [ModelOption])] {
        let list = (models ?? []).filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.slot.model.localizedCaseInsensitiveContains(search)
                || $0.providerName.localizedCaseInsensitiveContains(search)
        }
        var order: [String] = []
        for m in list where !order.contains(m.providerName) { order.append(m.providerName) }
        let by = Dictionary(grouping: list, by: \.providerName)
        return order.map { ($0, by[$0] ?? []) }
    }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(sections, id: \.0) { title, items in
                Section(title) {
                    ForEach(items) { m in
                        Button {
                            busy = m.slot
                            Task {
                                error = await choose(m.slot)
                                busy = nil
                                if error == nil { dismiss() }
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(m.name).foregroundStyle(.primary)
                                    if m.name != m.slot.model { Text(m.slot.model).font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                if busy == m.slot { ProgressView() }
                                else if m.slot == selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain).disabled(busy != nil)
                        .accessibilityAddTraits(m.slot == selected ? .isSelected : [])
                    }
                }
            }
        }
        .overlay {
            if models == nil, error == nil { ProgressView() }
            else if sections.isEmpty, error == nil {
                if search.isEmpty { ContentUnavailableView("没有可用模型", systemImage: "cpu") } else { ContentUnavailableView.search(text: search) }
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索模型")
        .navigationTitle("选择模型").navigationBarTitleDisplayMode(.inline)
        .task {
            do { models = try await workspace.api.models() } catch { if !error.isCancellation { self.error = error.userMessage } }
        }
    }
}
