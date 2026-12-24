import SwiftUI

struct OpenImageAction: Sendable {
    let action: @MainActor @Sendable (Attachment) -> Void
    @MainActor func callAsFunction(_ a: Attachment) { action(a) }
}
extension EnvironmentValues { @Entry var openImage = OpenImageAction { _ in } }

struct ChatItemView: View, @MainActor Equatable {
    let item: ChatItem
    /// 只有一段回复的末尾才放复制按钮；夹在工具之间的短句长按复制。
    var showsCopy = true
    static func == (a: Self, b: Self) -> Bool { a.item == b.item && a.showsCopy == b.showsCopy }

    var body: some View {
        switch item.body {
        case .user(let text, let files):
            VStack(alignment: .trailing, spacing: 8) {
                if !files.isEmpty { AttachmentsView(files: files, alignment: .trailing) }
                if !text.isEmpty {
                    Text(text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Color.accentColor.opacity(0.16), in: .rect(cornerRadius: 20))
                        .contextMenu { CopyButton(text: text) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 48)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("我")
        case .assistant(let source, let blocks):
            VStack(alignment: .leading, spacing: 8) {
                MarkdownView(blocks: blocks)
                if showsCopy {
                    HStack(spacing: 4) {
                        CopyIconButton(text: source)
                        SelectTextButton(blocks: blocks)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .attachments(let files):
            AttachmentsView(files: files, alignment: .leading)
        case .reasoning(let text, let active):
            ReasoningView(text: text, active: active)
        case .tool(let card):
            ToolCardView(card: card)
        }
    }
}

struct CopyButton: View {
    let text: String
    var body: some View { Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = text } }
}

struct CopyIconButton: View {
    let text: String
    var label = "复制回复"
    @State private var copied = false
    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 32, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "已复制" : label)
        .sensoryFeedback(.success, trigger: copied) { _, now in now }
    }
}

private struct SelectTextButton: View {
    let blocks: [MDBlock]
    @State private var shown = false
    var body: some View {
        Button { shown = true } label: {
            Image(systemName: "text.cursor")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 32, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("选择文字")
        .sheet(isPresented: $shown) { SelectTextSheet(blocks: blocks) }
    }
}

struct ReasoningView: View {
    let text: String
    let active: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "brain").font(.footnote).symbolEffect(.pulse, isActive: active).frame(width: 20)
                    Text(active ? "正在思考" : "思考过程")
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption2.bold()).rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.subheadline).foregroundStyle(.secondary)
                .frame(minHeight: 36).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded {
                Text(ChatItemBuilder.clip(text)).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Capsule().fill(.quaternary).frame(width: 3) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ToolCardView: View {
    let card: ToolCard
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 10) {
                    icon.frame(width: 20)
                    Text(card.name).foregroundStyle(card.state == .failed ? Color.red : .primary).layoutPriority(1)
                    Text(card.detail).font(.footnote.monospaced()).foregroundStyle(.secondary).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.subheadline).lineLimit(1)
                .frame(minHeight: 36).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(card.name)，\(stateText)")
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded {
                if !card.arguments.isEmpty { section("参数", card.arguments) }
                if !card.output.isEmpty { section("输出", card.output) }
                if card.arguments.isEmpty, card.output.isEmpty { Text("没有更多内容").font(.caption).foregroundStyle(.secondary) }
            }
            if !card.attachments.isEmpty { AttachmentsView(files: card.attachments, alignment: .leading) }
        }
        .padding(expanded ? 12 : 0)
        .background(Color.primary.opacity(expanded ? 0.06 : 0), in: .rect(cornerRadius: 16))
    }

    private var stateText: String {
        switch card.state { case .running: "运行中"; case .done: "完成"; case .failed: "失败"; case .stopped: "未完成" }
    }

    @ViewBuilder private var icon: some View {
        switch card.state {
        case .running: ProgressView().controlSize(.mini)
        case .done: Image(systemName: "chevron.left.forwardslash.chevron.right").font(.caption).foregroundStyle(.secondary)
        case .failed: Image(systemName: "xmark").font(.caption.bold()).foregroundStyle(.red)
        case .stopped: Image(systemName: "minus.circle").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                CopyIconButton(text: text, label: "复制\(title)").frame(width: 32)
            }
            ScrollView([.vertical, .horizontal]) {
                Text(text).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
