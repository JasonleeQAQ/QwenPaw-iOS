import Foundation
import Markdown
import SwiftUI

struct MDListItem: Hashable, Sendable {
    var checked: Bool?
    var blocks: [MDBlock]
}

indirect enum MDBlock: Hashable, Sendable {
    enum Align: Sendable { case leading, center, trailing }
    case paragraph(AttributedString)
    case heading(Int, AttributedString)
    case code(language: String, text: String)
    case quote([MDBlock])
    case list(start: Int?, items: [MDListItem])
    case table(header: [AttributedString], rows: [[AttributedString]], align: [Align])
    case image(url: String, alt: String)
    case rule
}

enum MarkdownParser {
    static func parse(_ source: String) -> [MDBlock] {
        Document(parsing: source, options: [.disableSmartOpts]).children.flatMap(block)
    }

    private static func block(_ node: any Markup) -> [MDBlock] {
        switch node {
        case let p as Paragraph: return paragraph(p)
        case let h as Heading: return [.heading(h.level, inline(h))]
        case let c as CodeBlock:
            var code = c.code
            if code.hasSuffix("\n") { code.removeLast() }
            return [.code(language: c.language ?? "", text: code)]
        case let q as BlockQuote: return [.quote(q.children.flatMap(block))]
        case let l as UnorderedList: return [.list(start: nil, items: l.listItems.map(item))]
        case let l as OrderedList: return [.list(start: Int(l.startIndex), items: l.listItems.map(item))]
        case let t as Markdown.Table:
            let align = t.columnAlignments.map { a -> MDBlock.Align in
                switch a { case .center: .center; case .right: .trailing; default: .leading }
            }
            return [.table(header: t.head.cells.map { inline($0) },
                           rows: t.body.rows.map { $0.cells.map { inline($0) } }, align: align)]
        case is ThematicBreak: return [.rule]
        case let h as HTMLBlock: // 不渲染 HTML，按原文显示
            return [.paragraph(AttributedString(h.rawHTML.trimmingCharacters(in: .newlines)))]
        default:
            return node.childCount > 0 ? node.children.flatMap(block) : []
        }
    }

    private static func item(_ i: ListItem) -> MDListItem {
        MDListItem(checked: i.checkbox.map { $0 == .checked }, blocks: i.children.flatMap(block))
    }

    /// 段落中的图片拆成独立块。
    private static func paragraph(_ p: Paragraph) -> [MDBlock] {
        var out: [MDBlock] = []
        var run = AttributedString()
        func flush() {
            if !run.characters.allSatisfy(\.isWhitespace) { out.append(.paragraph(run)) }
            run = AttributedString()
        }
        for child in p.children {
            if let img = child as? Markdown.Image, let src = img.source, !src.isEmpty {
                flush()
                out.append(.image(url: src, alt: img.plainText))
            } else {
                run += inline(child, [])
            }
        }
        flush()
        return out
    }

    private static func inline(_ container: any Markup) -> AttributedString {
        container.children.reduce(into: AttributedString()) { $0 += inline($1, []) }
    }

    private static func inline(_ node: any Markup, _ intent: InlinePresentationIntent) -> AttributedString {
        func leaf(_ s: String, _ i: InlinePresentationIntent) -> AttributedString {
            var a = AttributedString(s)
            if !i.isEmpty { a.inlinePresentationIntent = i }
            return a
        }
        func nested(_ i: InlinePresentationIntent) -> AttributedString {
            node.children.reduce(into: AttributedString()) { $0 += inline($1, i) }
        }
        switch node {
        case let t as Markdown.Text: return leaf(t.string, intent)
        case is Strong: return nested(intent.union(.stronglyEmphasized))
        case is Emphasis: return nested(intent.union(.emphasized))
        case is Strikethrough: return nested(intent.union(.strikethrough))
        case let c as InlineCode:
            var a = leaf(c.code, intent.union(.code))
            a.backgroundColor = Color.secondary.opacity(0.14)
            return a
        case let l as Markdown.Link:
            var a = nested(intent)
            if let d = l.destination, let url = URL(string: d),
               ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { a.link = url }
            return a
        case is SoftBreak, is LineBreak: return leaf("\n", intent)
        case let h as InlineHTML:
            return leaf(["<br>", "<br/>", "<br />"].contains(h.rawHTML.lowercased()) ? "\n" : h.rawHTML, intent)
        case let i as Markdown.Image: return leaf(i.plainText.isEmpty ? "[图片]" : i.plainText, intent)
        default: return node.childCount > 0 ? nested(intent) : AttributedString()
        }
    }
}
