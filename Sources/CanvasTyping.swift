import AppKit

// Typing on the picture. The canvas draws the text itself while a clear text
// view on top supplies the caret, selection and input methods. So nothing
// moves or changes shape when typing ends.

extension CanvasView: NSTextViewDelegate {
    func beginText(_ mark: Mark) {
        stopDrag()
        history.begin()
        if self.mark(mark.id) == nil { history.update { $0.append(mark) } }
        editing = mark.id
        selected = mark.id

        let field = NSTextView(frame: .zero)
        field.isRichText = false
        field.importsGraphics = false
        field.allowsUndo = true
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isAutomaticTextReplacementEnabled = false
        field.isAutomaticSpellingCorrectionEnabled = false
        field.isContinuousSpellCheckingEnabled = false
        field.isHorizontallyResizable = false
        field.isVerticallyResizable = false
        field.textContainerInset = .zero
        field.textContainer?.lineFragmentPadding = 0
        field.textContainer?.widthTracksTextView = false
        field.textContainer?.size = CGSize(width: 1e6, height: 1e6)
        field.drawsBackground = false
        field.string = mark.text
        field.delegate = self
        self.field = field
        addSubview(field)
        layoutField()
        window?.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: field.string.utf16.count, length: 0))
        changed?()
    }

    func layoutField() {
        guard let field, let mark = mark(editing) else { return }
        let box = mark.rect
        field.font = mark.font
        field.textColor = .clear
        let ink = mark.filled ? mark.contrast : mark.color
        field.insertionPointColor = ink
        field.selectedTextAttributes = [.backgroundColor: NSColor.selectedTextBackgroundColor.withAlphaComponent(0.45),
                                        .foregroundColor: NSColor.clear]
        // Room for the caret after the last letter.
        field.frame = CGRect(x: box.minX + mark.padding, y: box.minY + mark.padding / 2,
                             width: box.width - mark.padding * 2 + mark.size, height: box.height)
    }

    func textDidChange(_ notification: Notification) {
        guard let field else { return }
        restyle { $0.text = field.string }
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        finishText()
        return true
    }

    /// Keeps what was typed. True if something was being typed.
    @discardableResult func finishText() -> Bool {
        guard let field, let id = editing else { return false }
        self.field = nil
        editing = nil
        field.delegate = nil
        let hadFocus = window?.firstResponder === field
        field.removeFromSuperview()
        if hadFocus { window?.makeFirstResponder(self) }
        if mark(id)?.isEmpty != false {
            history.update { $0.removeAll { $0.id == id } }
            selected = nil
        }
        history.commit()
        needsDisplay = true
        changed?()
        return true
    }
}
