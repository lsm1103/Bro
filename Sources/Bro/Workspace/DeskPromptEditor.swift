import AppKit
import SwiftUI

struct DeskMention: Equatable {
    let range: NSRange
    let filter: String

    /// 光标位置来自 AppKit，与 NSString 一样使用 UTF-16 索引。
    static func atCaret(in text: String, selection: NSRange) -> Self? {
        let source = text as NSString
        let end = selection.location
        guard selection.length == 0, end > 0, end <= source.length else { return nil }
        let start = max(0, end - 64)
        let at = source.range(of: "@", options: .backwards, range: NSRange(location: start, length: end - start))
        guard at.location != NSNotFound else { return nil }
        if at.location > 0 {
            // 保留正常输入邮箱地址的能力，中文文本后仍可直接输入 @。
            let preceding = source.character(at: at.location - 1)
            if (48...57).contains(preceding) || (65...90).contains(preceding)
                || (97...122).contains(preceding) || [45, 46, 95].contains(preceding) {
                return nil
            }
        }
        let suffix = source.substring(with: NSRange(location: NSMaxRange(at), length: end - NSMaxRange(at)))
        guard !suffix.contains(where: { $0.isWhitespace || ($0.isPunctuation && $0 != "·") }) else { return nil }
        return DeskMention(range: NSRange(location: at.location, length: end - at.location), filter: suffix)
    }

    func removingToken(from text: String) -> String {
        let ns = text as NSString
        guard NSMaxRange(range) <= ns.length, ns.substring(with: range) == "@" + filter else { return text }
        return ns.replacingCharacters(in: range, with: "")
    }
}

enum DeskPromptAction {
    case submit, previous, next, dismiss
}

/// 让系统输入法、全选复制、拼写纠正和光标移动继续走原生文本系统。
final class DeskPromptTextView: NSTextView {
    var onShortcut: ((DeskPromptAction) -> Bool)?
    var placeholder = "" { didSet { needsDisplay = true } }
    private let localUndo = UndoManager()
    override var undoManager: UndoManager? { localUndo }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !hasMarkedText() {
            (placeholder as NSString).draw(
                at: NSPoint(x: 0, y: 2),
                withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 14.5),
                                 .foregroundColor: NSColor.secondaryLabelColor])
        }
    }

    override func keyDown(with event: NSEvent) {
        if !handleShortcut(event) { super.keyDown(with: event) }
    }

    /// 有未上屏的文字时，回车、方向键和 Esc 都由系统输入法处理。
    func handleShortcut(_ event: NSEvent) -> Bool {
        guard !hasMarkedText() else { return false }
        let modifiers = event.modifierFlags.intersection([.control, .command, .shift, .option])
        switch event.keyCode {
        case 36, 76:
            if modifiers == [.shift] || modifiers == [.option] {
                insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            guard modifiers.isEmpty || modifiers == [.command] else { return false }
            return event.isARepeat || onShortcut?(.submit) == true
        case 125 where modifiers.isEmpty:
            return onShortcut?(.next) == true
        case 126 where modifiers.isEmpty:
            return onShortcut?(.previous) == true
        case 53 where modifiers.isEmpty:
            return onShortcut?(.dismiss) == true
        default:
            return false
        }
    }

    func requestFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window, window.attachedSheet == nil else { return }
            window.makeFirstResponder(self)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { requestFocus() }
    }
}

struct DeskPromptEditor: NSViewRepresentable {
    @Binding var draft: String
    @Binding var mention: DeskMention?
    @Binding var isFocused: Bool
    let focusTicket: Int
    let placeholder: String
    let shortcut: (DeskPromptAction) -> Bool

    private static var font: NSFont { .systemFont(ofSize: 14.5) }
    private static var paragraph: NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping
        return paragraph
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 48))
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        let editor = DeskPromptTextView(usingTextLayoutManager: false)
        editor.frame = NSRect(origin: .zero, size: scroll.contentSize)
        editor.minSize = NSSize(width: 0, height: 44)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = .width
        editor.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainerInset = NSSize(width: 0, height: 2)
        editor.drawsBackground = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = Self.font
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.defaultParagraphStyle = Self.paragraph
        editor.placeholder = placeholder
        editor.string = draft
        editor.setSelectedRange(NSRange(location: (draft as NSString).length, length: 0))
        editor.setAccessibilityLabel("会话消息")
        editor.delegate = context.coordinator
        editor.onShortcut = shortcut
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let editor = view.documentView as? DeskPromptTextView else { return }
        let coordinator = context.coordinator
        let refocus = coordinator.owner.focusTicket != focusTicket
        coordinator.owner = self
        editor.onShortcut = shortcut
        if editor.placeholder != placeholder { editor.placeholder = placeholder }
        if !editor.hasMarkedText() && editor.string != draft {
            coordinator.updating = true
            let oldLength = (editor.string as NSString).length
            let length = (draft as NSString).length
            let caret = min(editor.selectedRange().location, oldLength)
            editor.string = draft
            editor.undoManager?.removeAllActions()
            let newPosition = min(length, max(0, caret + length - oldLength))
            editor.setSelectedRange(NSRange(location: newPosition, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
            coordinator.updating = false
        }
        if refocus { editor.requestFocus() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        if draft.utf8.count > 6_000 { return CGSize(width: width, height: 148) }
        let text = draft.hasSuffix("\n") ? draft + " " : draft
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: width, height: 160),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: Self.font, .paragraphStyle: Self.paragraph])
        return CGSize(width: width, height: min(148, max(48, ceil(bounds.height) + 8)))
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        guard let editor = nsView.documentView as? DeskPromptTextView else { return }
        editor.delegate = nil
        editor.onShortcut = nil
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: DeskPromptEditor
        var updating = false

        init(_ owner: DeskPromptEditor) { self.owner = owner }

        func textDidBeginEditing(_ notification: Notification) { owner.isFocused = true }
        func textDidEndEditing(_ notification: Notification) {
            owner.isFocused = false
            owner.mention = nil
        }

        func textDidChange(_ notification: Notification) {
            guard !updating, let text = notification.object as? NSTextView else { return }
            if !text.hasMarkedText() {
                owner.draft = text.string
                owner.mention = DeskMention.atCaret(in: text.string, selection: text.selectedRange())
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, owner.mention != nil, let text = notification.object as? NSTextView,
                  !text.hasMarkedText() else { return }
            owner.mention = DeskMention.atCaret(in: text.string, selection: text.selectedRange())
        }
    }
}
