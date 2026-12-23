import SwiftUI

enum ChatSection {
    static func group(_ chats: [Chat], now: Date = .now, calendar: Calendar = .current) -> [(title: String, chats: [Chat])] {
        let today = calendar.startOfDay(for: now)
        func title(_ c: Chat) -> String {
            if c.pinned { return "置顶" }
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: c.updatedAt), to: today).day ?? 999
            return switch days {
            case ...0: "今天"
            case 1: "昨天"
            case 2...7: "最近 7 天"
            case 8...30: "最近 30 天"
            default: "更早"
            }
        }
        let order = ["置顶", "今天", "昨天", "最近 7 天", "最近 30 天", "更早"]
        let buckets = Dictionary(grouping: chats, by: title)
        return order.compactMap { t in buckets[t].map { (t, $0) } }
    }
}

struct SidebarView: View {
    @Environment(Workspace.self) private var workspace
    let close: () -> Void
    let openSettings: () -> Void
    @State private var search = ""
    @State private var groupFilter: String?
    @State private var renaming: Chat?
    @State private var newName = ""
    @State private var deleting: Chat?

    private var filtered: [Chat] {
        workspace.chats.filter {
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search))
                && (groupFilter == nil || $0.groupID == groupFilter)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            list
        }
        .safeAreaBar(edge: .bottom) { footer }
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

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("搜索会话", text: $search).autocorrectionDisabled().submitLabel(.search)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Color(.secondarySystemBackground), in: .capsule)
            if workspace.groups.count > 1 {
                Menu {
                    Picker("分组", selection: $groupFilter) {
                        Text("全部会话").tag(String?.none)
                        ForEach(workspace.groups) { Text($0.name).tag(Optional($0.id)) }
                    }
                } label: {
                    Image(systemName: groupFilter == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("按分组筛选")
            }
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)
    }

    private var list: some View {
        List {
            if !workspace.otherApprovals.isEmpty {
                Section("其他会话待审批") {
                    ForEach(workspace.otherApprovals) { ApprovalCard(approval: $0).listRowSeparator(.hidden) }
                }
            }
            ForEach(ChatSection.group(filtered), id: \.title) { section in
                Section(section.title) {
                    ForEach(section.chats) { row($0) }
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await workspace.refreshChats() }
        .overlay {
            if let error = workspace.listError, workspace.chats.isEmpty {
                ContentUnavailableView {
                    Label("会话加载失败", systemImage: "wifi.exclamationmark")
                } description: { Text(error) } actions: {
                    Button("重试") { Task { await workspace.refreshChats() } }
                }
            } else if !workspace.listLoaded {
                ProgressView()
            } else if filtered.isEmpty {
                if search.isEmpty { ContentUnavailableView("还没有会话", systemImage: "bubble.left.and.bubble.right") }
                else { ContentUnavailableView.search(text: search) }
            }
        }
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
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowBackground(selected ? Color.accentColor.opacity(0.12) : Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(.init(top: 6, leading: 16, bottom: 6, trailing: 20))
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
        HStack {
            Button { openSettings() } label: { Label("设置", systemImage: "gearshape").padding(.vertical, 4) }
                .buttonStyle(.glass)
            Spacer()
            Button { workspace.newChat(); close() } label: { Label("新会话", systemImage: "square.and.pencil").padding(.vertical, 4) }
                .buttonStyle(.glassProminent)
        }
        .lineLimit(1)
        // 底部浮动按钮过大会遮住列表；完整文字仍由辅助功能标签提供。
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
}
