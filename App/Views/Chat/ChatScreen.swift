import SwiftUI

struct ChatScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var conversation: Conversation
    let openDrawer: () -> Void

    @State private var position = ScrollPosition(edge: .bottom)
    /// 用户没有上翻时才跟随新内容滚动。
    @State private var following = true
    @State private var nearBottom = true
    @State private var viewer: Attachment?
    @State private var confirmOff = false

    var body: some View {
        content
            .background(Color.canvas.ignoresSafeArea())
            .safeAreaBar(edge: .bottom, spacing: 0) { bottomBar }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .fullScreenCover(item: $viewer) { ImageViewer(attachment: $0) }
            .environment(\.openImage, OpenImageAction { viewer = $0 })
            .alert("提示", isPresented: .init(get: { conversation.alert != nil }, set: { if !$0 { conversation.alert = nil } })) {
                Button("好") {}
            } message: { Text(conversation.alert ?? "") }
            .confirmationDialog("关闭本会话的工具防护？", isPresented: $confirmOff, titleVisibility: .visible) {
                Button("关闭防护", role: .destructive) { setApproval(.off) }
                Button("取消", role: .cancel) {}
            } message: { Text("智能体将不经审批直接执行所有工具，包括删除文件和运行命令。") }
    }

    // MARK: 内容

    @ViewBuilder private var content: some View {
        switch conversation.loading {
        case .loading where conversation.isEmpty:
            ProgressView("正在加载聊天记录…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let reason):
            ContentUnavailableView {
                Label("加载失败", systemImage: "wifi.exclamationmark")
            } description: { Text(reason) } actions: {
                Button("重试") { Task { await conversation.open() } }.buttonStyle(.glassProminent)
            }
        default:
            if conversation.isEmpty, !conversation.isBusy { emptyState } else { transcript }
        }
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "pawprint.fill").font(.system(size: 40)).foregroundStyle(.tint).accessibilityHidden(true)
                Text(Greeting.text(hour: Calendar.current.component(.hour, from: .now), name: app.username))
                    .font(.title).fontDesign(.serif).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(32)
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: .center)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
    }

    private var transcript: some View {
        ScrollView {
            // 不用 LazyVStack：它估算的总高度会偏大，贴底时滚过头留下空白。历史分页加载，条数有限。
            VStack(alignment: .leading, spacing: 18) {
                if conversation.hasMore {
                    Button { loadOlder() } label: {
                        if conversation.loadingOlder { ProgressView() } else { Text("加载更早的消息").font(.footnote) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .disabled(conversation.isBusy || conversation.loadingOlder)
                }
                VStack(alignment: .leading, spacing: 0) {
                    rows(conversation.historyItems, before: nil, after: conversation.liveItems.first)
                    rows(conversation.liveItems, before: conversation.historyItems.last, after: nil)
                }
                .scrollTargetLayout()
                // 放在可滚动内容里：大字号、横屏或键盘弹出时也不会盖住导航栏和输入框。
                ForEach(workspace.approvals(for: conversation)) { ApprovalCard(approval: $0) }
                status
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 24)
            .frame(maxWidth: 780)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectHidden(true, for: .bottom)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: ScrollState.self) { g in
            ScrollState(near: g.contentSize.height - g.visibleRect.maxY + g.contentInsets.bottom < 80,
                        height: g.contentSize.height, inset: g.contentInsets.bottom)
        } action: { old, new in
            nearBottom = new.near
            // 内容增高或键盘弹出时，仍在跟随就保持贴底。
            if following, new.height != old.height || new.inset != old.inset { position.scrollTo(edge: .bottom) }
        }
        .onScrollPhaseChange { _, phase in
            switch phase {
            case .interacting: following = false
            case .idle: if nearBottom { following = true }
            default: break
            }
        }
    }

    private func rows(_ items: [ChatItem], before: ChatItem?, after: ChatItem?) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
            let next = i + 1 < items.count ? items[i + 1] : after
            ChatItemView(item: item, showsCopy: next?.isProcess != true).equatable()
                .padding(.top, ChatItem.gap(after: i > 0 ? items[i - 1] : before, item))
                .id(item.id)
        }
    }

    private struct ScrollState: Equatable { var near: Bool; var height: CGFloat; var inset: CGFloat }

    @ViewBuilder private var status: some View {
        switch conversation.phase {
        case .reconnecting(let attempt):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(!workspace.online ? "网络已断开，任务仍在服务器上继续" : attempt < 2 ? "正在接回任务…" : "连接中断，正在重试…")
            }
            .font(.footnote).foregroundStyle(.secondary)
        case .sending, .streaming:
            if conversation.liveItems.isEmpty || !hasActiveIndicator {
                ThinkingDots().accessibilityLabel("正在生成")
            }
        case .stopping:
            Text("正在停止…").font(.footnote).foregroundStyle(.secondary)
        case .idle:
            if let notice = conversation.notice {
                Label(notice, systemImage: notice == "已停止" ? "stop.circle" : "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(notice == "已停止" ? Color.secondary : Color.red)
                    .textSelection(.enabled)
            }
        }
    }

    private var hasActiveIndicator: Bool {
        switch conversation.liveItems.last?.body {
        case .reasoning(_, true): true
        case .tool(let card): card.state == .running
        default: false
        }
    }

    private func loadOlder() {
        let anchor = conversation.historyItems.first?.id
        following = false
        Task {
            await conversation.loadOlder()
            if let anchor { position.scrollTo(id: anchor, anchor: .top) }
        }
    }

    // MARK: 底部

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if !following, !nearBottom, !conversation.isEmpty {
                Button {
                    following = true
                    withAnimation(reduceMotion ? nil : .snappy) { position.scrollTo(edge: .bottom) }
                } label: {
                    if approvalIDs.isEmpty { Image(systemName: "arrow.down").frame(width: 28, height: 28) }
                    else { Label("待审批", systemImage: "hand.raised.fill").foregroundStyle(.orange) }
                }
                    .buttonStyle(.glass).buttonBorderShape(approvalIDs.isEmpty ? .circle : .capsule)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .accessibilityLabel(approvalIDs.isEmpty ? "回到底部" : "有工具等待审批，回到底部")
                    .transition(.opacity)
                    .zIndex(1)
            }
            // 过渡层只跟着输入框，“回到底部”按钮出现时不多遮正文。
            Composer(conversation: conversation) { following = true; position.scrollTo(edge: .bottom) }
                .frame(maxWidth: 780)
                .padding(.horizontal, 12).padding(.bottom, 8)
                .frame(maxWidth: .infinity)
                .background { BottomFade() }
        }
        .padding(.top, 8)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: approvalIDs)
    }

    private var approvalIDs: [String] { workspace.approvals(for: conversation).map(\.id) }

    // MARK: 顶部

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: openDrawer) {
                MenuIcon()
            }
            .badge(workspace.otherApprovals.count)
            .accessibilityLabel(workspace.otherApprovals.isEmpty ? "会话列表" : "会话列表，\(workspace.otherApprovals.count) 项待审批")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if conversation.chat != nil {
                Button { workspace.newChat() } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel("新会话")
                Menu {
                    if let usage = conversation.usage {
                        Section { Text("上下文 \(usage.used.formatted()) / \(usage.limit.formatted())（\(usage.ratio.formatted(.percent.precision(.fractionLength(0))))）") }
                    }
                    Menu("本会话审批级别", systemImage: "checkmark.shield") {
                        Button { setApproval(nil) } label: { choice("跟随智能体", approval == nil) }
                        ForEach(ApprovalLevel.allCases) { level in
                            Button { if level == .off { confirmOff = true } else { setApproval(level) } } label: {
                                choice(level.title, approval == level)
                            }
                        }
                    }
                } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("会话选项")
            }
        }
    }

    @State private var approvalRevision = 0
    private var approval: ApprovalLevel? {
        _ = approvalRevision
        return conversation.chat.flatMap { Preferences.approvalLevel($0.id) }
    }
    private func setApproval(_ level: ApprovalLevel?) {
        if let id = conversation.chat?.id { Preferences.setApprovalLevel(level, id); approvalRevision += 1 }
    }
    @ViewBuilder private func choice(_ title: String, _ on: Bool) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}

struct ThinkingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.title2.bold()).foregroundStyle(.secondary)
            .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
            .frame(minHeight: 24)
    }
}
