import SwiftUI
import UniformTypeIdentifiers

/// SwiftUI 的 TextField 只能粘贴文字，所以用 UITextView 接管“粘贴”，让图片和文件也能进来。
struct ComposerTextView: UIViewRepresentable {
    @Binding var text: String
    let label: String
    let onFocus: (Bool) -> Void
    let onPaste: ([NSItemProvider]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PasteTextView {
        let v = PasteTextView()
        v.delegate = context.coordinator
        v.font = .preferredFont(forTextStyle: .body)
        v.adjustsFontForContentSizeCategory = true
        v.backgroundColor = .clear
        v.textContainer.lineFragmentPadding = 0
        v.textContainerInset = .init(top: 12, left: 0, bottom: 12, right: 0)
        v.showsVerticalScrollIndicator = false
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.accessibilityIdentifier = "composer.text"
        v.accessibilityLabel = label
        v.text = text
        v.selectedRange = NSRange(location: v.text.utf16.count, length: 0)
        return v
    }

    func updateUIView(_ v: PasteTextView, context: Context) {
        context.coordinator.parent = self
        v.onPaste = onPaste
        // 输入法组字期间内容本来就一致，不会走到这里，不会打断拼音。
        if v.text != text {
            v.text = text
            v.selectedRange = NSRange(location: v.text.utf16.count, length: 0)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView v: PasteTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let line = v.font?.lineHeight ?? 22
        let fit = v.sizeThatFits(.init(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(ceil(fit), ceil(line * 7 + 24)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerTextView
        init(_ parent: ComposerTextView) { self.parent = parent }
        func textViewDidChange(_ v: UITextView) { parent.text = v.text }
        func textViewDidBeginEditing(_ v: UITextView) { parent.onFocus(true) }
        func textViewDidEndEditing(_ v: UITextView) { parent.onFocus(false) }
    }
}

final class PasteTextView: UITextView {
    var onPaste: ([NSItemProvider]) -> Void = { _ in }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // 只看类型不读内容，不会触发系统的粘贴授权提示。
        if action == #selector(paste(_:)), isEditable,
           UIPasteboard.general.hasImages || PastedItem.type(in: UIPasteboard.general.types) != nil { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let items = UIPasteboard.general.itemProviders.filter(PastedItem.accepts)
        if items.isEmpty { super.paste(sender) } else { onPaste(items) }
    }
}

enum PastedItem {
    /// 剪贴板有时只提供系统内部的图片类型（com.apple.uikit.image），没有标准格式，但仍能读成 UIImage。
    static func accepts(_ p: NSItemProvider) -> Bool {
        type(in: p.registeredTypeIdentifiers) != nil || p.canLoadObject(ofClass: UIImage.self)
    }

    /// 应当作为附件上传的类型；nil 表示按文字粘贴。
    static func type(in identifiers: [String]) -> UTType? {
        let types = identifiers.compactMap { UTType($0) }
        if let t = types.first(where: { $0.conforms(to: .image) }) ?? types.first(where: { $0.conforms(to: .audiovisualContent) }) { return t }
        // 网页或文档里复制的文字会附带富文本等数据，仍按文字处理。
        if types.contains(where: { $0.conforms(to: .text) || $0.conforms(to: .url) }) { return nil }
        return types.first { !$0.isDynamic && $0.conforms(to: .data) }
    }
}
