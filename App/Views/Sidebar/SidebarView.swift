import SwiftUI

struct SidebarView: View {
    @Environment(Workspace.self) private var workspace
    let close: () -> Void
    let openSettings: () -> Void
    @State private var search = ""
    @State private var pinnedOpen = true
    @State private var renaming: Chat?
    @State private var newName = ""
    @State private var deleting: Chat?

    private var filtered: [Chat] {
        workspace.chats.filter {
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search))
                && (workspace.groupFilter == nil || $0.groupID == workspace.groupFilter)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            list
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { footer.background { BottomFade() } }
        .alert("重命名会话", isPresented: .init(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("会话名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("保存") { if let c = renaming { Task { await workspace.rename(c, to: newName) } } }
        }
        .confirmationDialog("删除“\(deleting?.name ?? "")”？", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("删除会话", role: .destructive) { if let c = deleting { Task { await workspace.delete(c) } } }
            Button("取消", role: .cancel) {}
        } message: { Text("服务器上的聊天记录会一并删除，无法恢复。") }
    }

    /// 左上角的智能体名字就是切换入口。
    private var header: some View {
        Menu {
            ForEach(workspace.agents) { a in
                Button {
                    search = ""
                    Task { await workspace.select(agent: a.id) }
                } label: {
                    Text(a.name)
                    if !a.summary.isEmpty { Text(a.summary) }
                    if a.id == workspace.agentID { Image(systemName: "checkmark") }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(workspace.agent?.name ?? "智能体").font(.title).fontWeight(.medium).fontDesign(.serif).lineLimit(1)
                Image(systemName: "chevron.down").font(.footnote.bold()).foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切换智能体")
        .accessibilityValue(workspace.agent?.name ?? "")
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 12)
    }

    private var list: some View {
        let pinned = filtered.filter(\.pinned), recent = filtered.filter { !$0.pinned }
        return List {
            Group {
                if !workspace.otherApprovals.isEmpty {
                    title("其他会话待审批")
                    ForEach(workspace.otherApprovals) { ApprovalCard(approval: $0) }
                }
                if !pinned.isEmpty {
                    Button { withAnimation { pinnedOpen.toggle() } } label: {
                        HStack {
                            title("已置顶")
                            Spacer()
                            Image(systemName: "chevron.up").font(.footnote.bold()).foregroundStyle(.secondary)
                                .rotationEffect(.degrees(pinnedOpen ? 0 : 180))
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(pinnedOpen ? "已展开" : "已收起")
                    if pinnedOpen { ForEach(pinned) { row($0) } }
                }
                HStack {
                    title(filterName.map { "最近 · " + $0 } ?? "最近")
                    Spacer()
                    if workspace.groups.count > 1 { filterMenu }
                }
                ForEach(recent) { row($0) }
                if filtered.isEmpty, workspace.listLoaded { empty }
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(.init(top: 0, leading: 24, bottom: 0, trailing: 24))
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectHidden(true, for: .bottom)
        .contentMargins(.bottom, 20, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, 10)
        .refreshable { await workspace.refreshChats() }
        .overlay {
            if let error = workspace.listError, workspace.chats.isEmpty {
                ContentUnavailableView {
                    Label("会话加载失败", systemImage: "wifi.exclamationmark")
                } description: { Text(error) } actions: {
                    Button("重试") { Task { await workspace.refreshChats() } }
                }
            } else if !workspace.listLoaded { ProgressView() }
        }
    }

    private var filterName: String? { workspace.groups.first { $0.id == workspace.groupFilter }?.name }

    private var filterMenu: some View {
        @Bindable var workspace = workspace
        return Menu {
            Picker("分组", selection: $workspace.groupFilter) {
                Text("全部会话").tag(String?.none)
                ForEach(workspace.groups) { Text($0.name).tag(Optional($0.id)) }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .foregroundStyle(workspace.groupFilter == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .frame(width: 44, height: 44, alignment: .trailing).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("按分组筛选")
        .accessibilityValue(filterName ?? "全部会话")
    }

    /// 说清楚是真的没有，还是被搜索或分组筛掉了。
    private var empty: some View {
        VStack(spacing: 12) {
            if !search.isEmpty { Text("没有找到“\(search)”") }
            else if let filterName {
                Text("“\(filterName)”分组里没有会话")
                Button("显示全部会话") { workspace.groupFilter = nil }.buttonStyle(.bordered)
            } else { Text("还没有会话") }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity).padding(.top, 60)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).frame(minHeight: 44)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ chat: Chat) -> some View {
        let selected = workspace.current?.chat?.id == chat.id
        let running = workspace.isRunning(chat)
        let waiting = workspace.approvals.contains { $0.rootSessionID == chat.sessionID }
        return Button {
            workspace.select(chat)
            close()
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chat.name).lineLimit(1).fontWeight(selected ? .semibold : .regular)
                    if chat.channel != "console" {
                        Text(chat.channel).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if waiting {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange).accessibilityLabel("待审批")
                } else if running {
                    ProgressView().controlSize(.small).accessibilityLabel("运行中")
                }
            }
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowBackground(RoundedRectangle(cornerRadius: 14).fill(selected ? Color.primary.opacity(0.07) : .clear).padding(.horizontal, 12))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("重命名", systemImage: "pencil") { newName = chat.name; renaming = chat }
            Button(chat.pinned ? "取消置顶" : "置顶", systemImage: chat.pinned ? "pin.slash" : "pin") {
                Task { await workspace.setPinned(chat, !chat.pinned) }
            }
            if workspace.groups.count > 1 {
                Menu("移到分组", systemImage: "folder") {
                    ForEach(workspace.groups) { g in
                        Button { Task { await workspace.move(chat, to: g) } } label: {
                            if g.id == chat.groupID { Label(g.name, systemImage: "checkmark") } else { Text(g.name) }
                        }
                    }
                }
            }
            Button("归档", systemImage: "archivebox") { Task { await workspace.archive(chat) } }.disabled(running)
            Divider()
            Button("删除", systemImage: "trash", role: .destructive) { deleting = chat }
        }
    }

    private var footer: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: openSettings) {
                    Image(systemName: "gearshape").font(.system(size: 20)).frame(width: 48, height: 48).contentShape(.circle)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("设置")
                HStack(spacing: 6) {
                    TextField("搜索", text: $search).autocorrectionDisabled().submitLabel(.search)
                        .accessibilityLabel("搜索会话")
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal, 16).frame(minHeight: 48)
                .glassEffect(.regular.interactive(), in: .capsule)
                Button { workspace.newChat(); close() } label: {
                    Image(systemName: "square.and.pencil").font(.system(size: 20, weight: .medium)).frame(width: 48, height: 48)
                        .foregroundStyle(Color(.systemBackground)).contentShape(.circle)
                }
                .glassEffect(.regular.tint(Color(.label)).interactive(), in: .circle)
                .accessibilityLabel("新会话")
            }
        }
        .buttonStyle(.plain)
        // 底部浮动按钮过大会遮住列表；完整文字仍由辅助功能标签提供。
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 20).padding(.vertical, 8)
    }
}
