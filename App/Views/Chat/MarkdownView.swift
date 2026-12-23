import SwiftUI

struct MarkdownView: View {
    let blocks: [MDBlock]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { MarkdownBlockView(block: $0.element) }
        }
    }
}

private struct MarkdownBlockView: View {
    let block: MDBlock

    var body: some View {
        switch block {
        case .paragraph(let t):
            Text(t).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let t):
            Text(t).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .textSelection(.enabled).padding(.top, 4).accessibilityAddTraits(.isHeader)
        case .code(let language, let text):
            CodeBlockView(language: language, text: text)
        case .quote(let blocks):
            AnyView(MarkdownView(blocks: blocks)).foregroundStyle(.secondary)
                .padding(.leading, 14)
                .overlay(alignment: .leading) { Capsule().fill(Color.accentColor.opacity(0.4)).frame(width: 3) }
        case .list(let start, let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        marker(start: start, index: i, checked: item.checked)
                        AnyView(MarkdownView(blocks: item.blocks))
                    }
                }
            }
        case .table(let header, let rows, let align):
            TableView(header: header, rows: rows, align: align)
        case .image(let url, let alt):
            if PathCoding.previewPath(for: url) != nil || url.hasPrefix("data:image/") {
                AttachmentsView(files: [Attachment(kind: .image, url: url, name: alt.isEmpty ? nil : alt)], alignment: .leading)
            } else if let link = URL(string: url), ["http", "https"].contains(link.scheme ?? "") {
                // 外部图片不自动加载，避免模型输出借图片地址向第三方泄露信息。
                Link(destination: link) { Label(alt.isEmpty ? "外部图片：\(link.host() ?? url)" : alt, systemImage: "photo") }
            } else { Text(alt) }
        case .rule: Divider()
        }
    }

    @ViewBuilder private func marker(start: Int?, index: Int, checked: Bool?) -> some View {
        if let checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square").foregroundStyle(checked ? Color.accentColor : .secondary)
                .accessibilityLabel(checked ? "已完成" : "未完成")
        } else if let start {
            Text("\(start + index).").monospacedDigit().foregroundStyle(.secondary)
        } else {
            Text("•").foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

private struct CodeBlockView: View {
    let language: String
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "代码" : language).font(.caption).foregroundStyle(.secondary)
                Spacer()
                CopyIconButton(text: text, label: "复制代码").frame(width: 32)
            }
            .padding(.leading, 14).padding(.trailing, 6).padding(.top, 4)
            ScrollView(.horizontal) {
                Text(text).font(.callout.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, 14).padding(.bottom, 12).padding(.top, 2)
            }
        }
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14))
    }
}

private struct TableView: View {
    let header: [AttributedString]
    let rows: [[AttributedString]]
    let align: [MDBlock.Align]
    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow { cells(header, bold: true) }.background(Color(.secondarySystemBackground))
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Divider()
                    GridRow { cells(row, bold: false) }
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(.separator), lineWidth: 0.5) }
        }
    }

    private func cells(_ row: [AttributedString], bold: Bool) -> some View {
        ForEach(0..<header.count, id: \.self) { i in
            Text(i < row.count ? row[i] : AttributedString())
                .font(.subheadline.weight(bold ? .semibold : .regular))
                .textSelection(.enabled)
                .frame(maxWidth: 260, alignment: Alignment(horizontal: alignment(i), vertical: .top))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .gridColumnAlignment(alignment(i))
        }
    }

    private func alignment(_ i: Int) -> HorizontalAlignment {
        guard i < align.count else { return .leading }
        return switch align[i] { case .leading: .leading; case .center: .center; case .trailing: .trailing }
    }
}
