import SwiftUI

/// 本会话的模型与思考强度。
struct ModelSheet: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    let conversation: Conversation
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ModelPicker(selected: workspace.model(for: conversation), closes: false, choose: choose) {
                if let thinking = conversation.thinking, !thinking.options.isEmpty {
                    Section {
                        Picker("思考强度", selection: .init(get: { conversation.pendingThinking ?? thinking.level },
                                                         set: { level in Task { await setThinking(level) } })) {
                            Text("默认（\(ThinkingInfo.title(thinking.effective))）").tag("inherit")
                            ForEach(thinking.options, id: \.self) { Text(ThinkingInfo.title($0)).tag($0) }
                            if thinking.level == "budget" { Text(ThinkingInfo.title("budget")).tag("budget") }
                        }
                    } footer: { if let error { Text(error).foregroundStyle(.red) } }
                } else if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("本会话的模型")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", role: .confirm) { dismiss() } } }
            .task { await reload() }
        }
        .presentationDetents([.medium, .large])
    }

    private func reload() async {
        do {
            conversation.thinking = try await workspace.api.thinking(agent: conversation.agentID, chat: conversation.chat?.id, model: conversation.pendingModel)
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
        do {
            conversation.thinking = try await workspace.api.setThinking(agent: conversation.agentID, chat: chat.id, level: level)
            error = nil
        } catch { self.error = error.userMessage }
    }
}

/// 模型按“在线 / 本地”分开，供应商默认收起，点开才列出模型。
struct ModelPicker<Header: View>: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    let selected: ModelSlot?
    var closes = true
    /// 返回错误文字；nil 表示成功。
    let choose: (ModelSlot) async -> String?
    @ViewBuilder let header: Header
    @State private var models: [ModelOption]?
    @State private var local = false
    @State private var open: Set<String> = []
    @State private var search = ""
    @State private var error: String?
    @State private var busy: ModelSlot?

    private struct Provider: Identifiable { let id: String; let name: String; let models: [ModelOption] }

    private var searching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }
    private var hasBoth: Bool { Set((models ?? []).map(\.isLocal)).count == 2 }

    private var providers: [Provider] {
        let key = search.trimmingCharacters(in: .whitespaces)
        // 搜索时跨在线和本地一起找。
        let list = (models ?? []).filter { m in
            searching ? [m.name, m.slot.model, m.providerName].contains { $0.localizedCaseInsensitiveContains(key) }
                : !hasBoth || m.isLocal == local
        }
        var order: [String] = []
        for m in list where !order.contains(m.slot.provider) { order.append(m.slot.provider) }
        let by = Dictionary(grouping: list, by: \.slot.provider)
        return order.map { Provider(id: $0, name: by[$0]?.first?.providerName ?? $0, models: by[$0] ?? []) }
    }

    var body: some View {
        List {
            header
            if let error { Text(error).foregroundStyle(.red) }
            if hasBoth, !searching {
                Picker("模型来源", selection: $local) {
                    Text("在线").tag(false)
                    Text("本地").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear).listRowInsets(.init())
            }
            Section {
                ForEach(providers) { p in
                    DisclosureGroup(isExpanded: .init(get: { searching || open.contains(p.id) },
                                                      set: { if $0 { open.insert(p.id) } else { open.remove(p.id) } })) {
                        ForEach(p.models) { row($0) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name)
                                if let selected, selected.provider == p.id { Text(selected.model).font(.caption).foregroundStyle(.tint).lineLimit(1) }
                            }
                            Spacer()
                            Text("\(p.models.count)").foregroundStyle(.secondary).monospacedDigit()
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(p.name)，\(p.models.count) 个模型")
                    }
                }
            }
        }
        .overlay {
            if models == nil, error == nil { ProgressView() }
            else if providers.isEmpty, error == nil {
                if searching { ContentUnavailableView.search(text: search) } else { ContentUnavailableView("没有可用模型", systemImage: "cpu") }
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索模型")
        .navigationTitle("选择模型").navigationBarTitleDisplayMode(.inline)
        .task {
            guard models == nil else { return }
            do {
                let list = try await workspace.api.models()
                local = list.first { $0.slot == selected }?.isLocal ?? false
                models = list
            } catch { if !error.isCancellation { self.error = error.userMessage } }
        }
    }

    private func row(_ m: ModelOption) -> some View {
        Button {
            busy = m.slot
            Task {
                error = await choose(m.slot)
                busy = nil
                if error == nil, closes { dismiss() }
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

extension ModelPicker where Header == EmptyView {
    init(selected: ModelSlot?, choose: @escaping (ModelSlot) async -> String?) {
        self.init(selected: selected, choose: choose) { EmptyView() }
    }
}
