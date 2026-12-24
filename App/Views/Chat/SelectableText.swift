import SwiftUI

extension EnvironmentValues { @Entry var markdownSecondary = false }

/// 一段连续正文放进同一个文本视图，系统的选择光标才能跨段落、标题和列表拖动。
struct SelectableText: UIViewRepresentable {
    let blocks: [MDBlock]
    /// 独立的选择页自己滚动；聊天里按内容撑开高度。
    var scrolls = false

    struct Key: Equatable { var blocks: [MDBlock]; var size: DynamicTypeSize; var secondary: Bool }
    final class Coordinator { var key: Key? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SelectableTextView {
        let v = SelectableTextView()
        v.isEditable = false
        v.isScrollEnabled = scrolls
        v.backgroundColor = .clear
        v.textContainer.lineFragmentPadding = 0
        v.textContainerInset = scrolls ? .init(top: 16, left: 20, bottom: 40, right: 20) : .zero
        v.alwaysBounceVertical = scrolls
        v.linkTextAttributes = [.foregroundColor: UIColor(Color.accentColor)]
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return v
    }

    func updateUIView(_ v: SelectableTextView, context: Context) {
        let env = context.environment
        let key = Key(blocks: blocks, size: env.dynamicTypeSize, secondary: env.markdownSecondary)
        guard context.coordinator.key != key else { return }
        context.coordinator.key = key
        // 流式输出会不断刷新文字，保住用户正在选的范围。
        let selected = v.selectedRange
        v.attributedText = MarkdownText.build(blocks, size: key.size, secondary: key.secondary)
        if selected.length > 0, NSMaxRange(selected) <= v.textStorage.length { v.selectedRange = selected }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SelectableTextView, context: Context) -> CGSize? {
        if scrolls { return nil }
        let limit = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let fit = uiView.sizeThatFits(CGSize(width: limit ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        return CGSize(width: limit ?? ceil(fit.width), height: ceil(fit.height))
    }
}

final class SelectableTextView: UITextView {
    override func copy(_ sender: Any?) {
        guard selectedRange.length > 0 else { return }
        UIPasteboard.general.string = MarkdownText.plain(attributedText.attributedSubstring(from: selectedRange))
    }

    override func resignFirstResponder() -> Bool {
        let done = super.resignFirstResponder()
        if done, selectedRange.length > 0 { selectedRange = NSRange(location: 0, length: 0) }
        return done
    }
}

/// 整条回复放在一页里选择，可以跨代码块和表格，也能边选边滚动。
struct SelectTextSheet: View {
    let blocks: [MDBlock]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            SelectableText(blocks: blocks, scrolls: true)
                .ignoresSafeArea(edges: .bottom)
                .background(Color.canvas.ignoresSafeArea())
                .navigationTitle("选择文字").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

enum MarkdownText {
    /// 值为复制时代替列表标记的文字。
    static let marker = NSAttributedString.Key("qwenpaw.marker")
    /// 段内换行；普通换行会被当成新段落，带上段间距。
    private static let lineBreak = "\u{2028}"

    enum Segment { case text([MDBlock]); case block(MDBlock) }

    /// 相邻的文字块合成一段，代码、表格、图片等仍单独显示。
    static func segments(_ blocks: [MDBlock]) -> [Segment] {
        var out: [Segment] = []
        var run: [MDBlock] = []
        func flush() { if !run.isEmpty { out.append(.text(run)); run = [] } }
        for b in blocks {
            if isText(b) { run.append(b) } else { flush(); out.append(.block(b)) }
        }
        flush()
        return out
    }

    private static func isText(_ b: MDBlock) -> Bool {
        switch b {
        case .paragraph, .heading: true
        case .list(_, let items): items.allSatisfy { $0.blocks.allSatisfy(isText) }
        default: false
        }
    }

    static func build(_ blocks: [MDBlock], size: DynamicTypeSize, secondary: Bool = false) -> NSAttributedString {
        var b = Builder(traits: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size)))
        b.add(blocks, .init(color: secondary ? .secondaryLabel : .label))
        return b.out
    }

    static func plain(_ s: NSAttributedString) -> String {
        var out = ""
        s.enumerateAttribute(marker, in: NSRange(location: 0, length: s.length)) { value, range, _ in
            let part = (s.string as NSString).substring(with: range)
            if let whole = value as? String, part.hasSuffix("\t"), part.count > 1 { out += whole }
            else { out += value == nil ? part : part.replacingOccurrences(of: "\t", with: " ") }
        }
        return out.replacingOccurrences(of: lineBreak, with: "\n")
    }

    private struct Context { var indent: CGFloat = 0; var depth = 0; var color: UIColor }

    private struct Builder {
        let traits: UITraitCollection
        let out = NSMutableAttributedString()
        private var pending: (text: String, width: CGFloat, done: Bool?)?

        init(traits: UITraitCollection) { self.traits = traits }

        private func font(_ style: UIFont.TextStyle, bold: Bool = false) -> UIFont {
            let f = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
            return bold ? Self.adding(.traitBold, to: f) : f
        }
        private static func adding(_ t: UIFontDescriptor.SymbolicTraits, to f: UIFont) -> UIFont {
            f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(t)).map { UIFont(descriptor: $0, size: 0) } ?? f
        }

        mutating func add(_ blocks: [MDBlock], _ c: Context, spacing: CGFloat = 12, first: CGFloat? = nil) {
            for (i, block) in blocks.enumerated() {
                let gap = i == 0 ? first ?? spacing : spacing
                switch block {
                case .paragraph(let t): line(styled(t, font(.body), c.color), c, gap)
                case .heading(let level, let t):
                    let f = level == 1 ? font(.title2, bold: true) : level == 2 ? font(.title3, bold: true) : font(.headline)
                    let s = styled(t, f, c.color)
                    s.addAttribute(.accessibilityTextHeadingLevel, value: level, range: NSRange(location: 0, length: s.length))
                    line(s, c, gap + 4)
                case .list(let start, let items): list(start, items, c, gap)
                case .quote(let inner):
                    add(inner, Context(indent: c.indent + 14, depth: c.depth, color: .secondaryLabel), first: gap)
                case .code(_, let text):
                    let size = font(.callout).pointSize
                    line(NSMutableAttributedString(string: text.replacingOccurrences(of: "\n", with: lineBreak),
                                                   attributes: [.font: UIFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: c.color]), c, gap)
                case .table(let header, let rows, _):
                    for (n, row) in ([header] + rows).enumerated() {
                        let s = NSMutableAttributedString()
                        for (k, cell) in row.enumerated() {
                            if k > 0 { s.append(NSAttributedString(string: " | ", attributes: [.font: font(.subheadline), .foregroundColor: UIColor.tertiaryLabel])) }
                            s.append(styled(cell, font(.subheadline, bold: n == 0), c.color))
                        }
                        line(s, c, n == 0 ? gap : 6)
                    }
                case .image(let url, let alt): line(styled(AttributedString(alt.isEmpty ? url : alt), font(.body), .secondaryLabel), c, gap)
                case .rule: line(styled(AttributedString("———"), font(.body), .tertiaryLabel), c, gap)
                }
            }
        }

        private mutating func list(_ start: Int?, _ items: [MDListItem], _ c: Context, _ gap: CGFloat) {
            let markers = items.enumerated().map { i, item in
                item.checked.map { $0 ? "☑" : "☐" } ?? start.map { "\($0 + i)." } ?? "•"
            }
            let f = markerFont
            let width = ceil(markers.map { ($0 as NSString).size(withAttributes: [.font: f]).width }.max() ?? 0) + 8
            for (i, item) in items.enumerated() {
                let space = i == 0 ? gap : 6
                let inner = Context(indent: c.indent + width, depth: c.depth + 1, color: c.color)
                pending = (markers[i], width, item.checked)
                switch item.blocks.first {
                case .paragraph, .heading: break
                default: line(NSMutableAttributedString(), inner, space) // 标记单独占一行，后面的内容照常缩进。
                }
                add(item.blocks, inner, first: pending == nil ? 6 : space)
            }
        }

        private var markerFont: UIFont { .monospacedDigitSystemFont(ofSize: font(.body).pointSize, weight: .regular) }

        private mutating func line(_ text: NSMutableAttributedString, _ c: Context, _ gap: CGFloat) {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 3
            style.headIndent = c.indent
            style.firstLineHeadIndent = c.indent
            if out.length > 0 {
                style.paragraphSpacingBefore = max(0, gap - 3) // 行距也会加在段尾。
                out.append(NSAttributedString(string: "\n", attributes: out.attributes(at: out.length - 1, effectiveRange: nil).filter { $0.key == .font || $0.key == .paragraphStyle }))
            }
            if let p = pending {
                pending = nil
                style.firstLineHeadIndent = c.indent - p.width
                style.tabStops = [NSTextTab(textAlignment: .natural, location: c.indent)]
                let whole = String(repeating: "  ", count: max(0, c.depth - 1)) + p.text + " "
                text.insert(NSAttributedString(string: p.text + "\t", attributes: [
                    .font: markerFont, .foregroundColor: p.done == true ? UIColor(Color.accentColor) : .secondaryLabel, MarkdownText.marker: whole,
                ]), at: 0)
            }
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            out.append(text)
        }

        private func styled(_ s: AttributedString, _ base: UIFont, _ color: UIColor) -> NSMutableAttributedString {
            let r = NSMutableAttributedString()
            for run in s.runs {
                let i = run.inlinePresentationIntent ?? []
                var f = i.contains(.code) ? UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: .regular) : base
                if i.contains(.stronglyEmphasized) { f = Self.adding(.traitBold, to: f) }
                if i.contains(.emphasized) { f = Self.adding(.traitItalic, to: f) }
                var a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: color]
                if i.contains(.code) { a[.backgroundColor] = UIColor.secondaryLabel.withAlphaComponent(0.14) }
                if i.contains(.strikethrough) { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link { a[.link] = link }
                r.append(NSAttributedString(string: String(s[run.range].characters).replacingOccurrences(of: "\n", with: lineBreak), attributes: a))
            }
            return r
        }
    }
}
