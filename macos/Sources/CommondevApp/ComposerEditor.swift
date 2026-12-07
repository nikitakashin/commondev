import AppKit
import SwiftUI

/// Only the message editor owns Return, Tab (for suggestion), and Up/Down (for prompt history).
final class ComposerTextView: NSTextView {
    var submit: () -> Void = {}
    var acceptSuggestion: () -> Bool = { false }
    var promptHistory: [String] = []
    var onProgrammaticDraft: ((String) -> Void)?
    private let draftUndo = UndoManager()
    private var historyIndex: Int?
    private var stashedDraft = ""
    override var undoManager: UndoManager? { draftUndo }

    func showDraft(_ draft: String) {
        guard string != draft else { return }
        string = draft
        setSelectedRange(NSRange(location: draft.utf16.count, length: 0))
        draftUndo.removeAllActions()
    }

    func resetHistoryNavigation() {
        historyIndex = nil
        stashedDraft = ""
    }

    private func isAtFirstLine() -> Bool {
        let location = selectedRange().location
        let prefix = (string as NSString).substring(to: min(location, string.utf16.count))
        return !prefix.contains("\n")
    }

    private func isAtLastLine() -> Bool {
        let location = selectedRange().location
        let suffix = (string as NSString).substring(from: min(location, string.utf16.count))
        return !suffix.contains("\n")
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard isEditable, !hasMarkedText() else {
            super.keyDown(with: event)
            return
        }
        // Tab accepts predicted next-prompt placeholder when editor is empty.
        if event.keyCode == 48, modifiers.isEmpty, string.isEmpty, acceptSuggestion() {
            return
        }
        // Up arrow walks backward through sent prompts when on first line.
        if event.keyCode == 126, modifiers.isEmpty, !promptHistory.isEmpty, isAtFirstLine() || historyIndex != nil {
            if let current = historyIndex {
                if current > 0 {
                    let nextIndex = current - 1
                    historyIndex = nextIndex
                    let text = promptHistory[nextIndex]
                    showDraft(text)
                    onProgrammaticDraft?(text)
                }
            } else {
                stashedDraft = string
                let nextIndex = promptHistory.count - 1
                historyIndex = nextIndex
                let text = promptHistory[nextIndex]
                showDraft(text)
                onProgrammaticDraft?(text)
            }
            return
        }
        // Down arrow walks forward through prompt history back to stashed draft.
        if event.keyCode == 125, modifiers.isEmpty, let current = historyIndex, isAtLastLine() {
            if current + 1 < promptHistory.count {
                let nextIndex = current + 1
                historyIndex = nextIndex
                let text = promptHistory[nextIndex]
                showDraft(text)
                onProgrammaticDraft?(text)
            } else {
                historyIndex = nil
                let restored = stashedDraft
                stashedDraft = ""
                showDraft(restored)
                onProgrammaticDraft?(restored)
            }
            return
        }
        guard event.keyCode == 36 || event.keyCode == 76 else {
            super.keyDown(with: event)
            return
        }
        switch modifiers {
        case [], .command:
            if !event.isARepeat {
                resetHistoryNavigation()
                submit()
            }
        case .shift:
            insertNewline(nil)
        default:
            super.keyDown(with: event)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { focusAfterLayout() }
    }

    func focusAfterLayout() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditable, let window = self.window, window.attachedSheet == nil else { return }
            window.makeFirstResponder(self)
        }
    }
}

struct ComposerEditor: NSViewRepresentable {
    @Binding var text: String
    let editable: Bool
    @Binding var height: CGFloat
    var history: [String] = []
    var acceptSuggestion: () -> Bool = { false }
    let submit: () -> Void

    private static let minHeight: CGFloat = 36
    private static let maxHeight: CGFloat = 150

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var updateText: ((String) -> Void)?
        var updateHeight: ((CGFloat) -> Void)?

        func textDidChange(_ notification: Notification) {
            if let editor = notification.object as? ComposerTextView {
                editor.resetHistoryNavigation()
                updateText?(editor.string)
                recalcHeight(editor)
            }
        }

        func recalcHeight(_ editor: NSTextView) {
            guard let layoutManager = editor.layoutManager, let container = editor.textContainer else { return }
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container).height + editor.textContainerInset.height * 2 + 6
            let clamped = min(ComposerEditor.maxHeight, max(ComposerEditor.minHeight, ceil(used)))
            DispatchQueue.main.async {
                self.updateHeight?(clamped)
            }
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = ComposerTextView()
        editor.isRichText = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.font = .preferredFont(forTextStyle: .body)
        editor.textColor = .labelColor
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityLabel("Сообщение агенту")
        editor.setAccessibilityHelp("Enter отправляет сообщение. Shift-Enter добавляет строку.")
        editor.delegate = context.coordinator
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? ComposerTextView else { return }
        context.coordinator.updateText = { text = $0 }
        context.coordinator.updateHeight = { newHeight in
            if abs(height - newHeight) > 0.5 { height = newHeight }
        }
        editor.promptHistory = history
        editor.acceptSuggestion = acceptSuggestion
        editor.onProgrammaticDraft = { [weak editor] newText in
            text = newText
            if let editor { context.coordinator.recalcHeight(editor) }
        }
        editor.submit = { [weak editor] in
            submit()
            editor?.showDraft(text)
            if let editor { context.coordinator.recalcHeight(editor) }
        }
        let textChanged = editor.string != text
        editor.showDraft(text)
        if textChanged {
            context.coordinator.recalcHeight(editor)
        }
        let wasEditable = editor.isEditable
        editor.isEditable = editable
        if editable && !wasEditable { editor.focusAfterLayout() }
    }
}
