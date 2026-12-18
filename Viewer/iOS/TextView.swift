//
//  TextView.swift
//  Subtext
//
//  Created by Nick Lockwood on 22/01/2022.
//

import UIKit

@objc protocol TextViewDelegate: UITextViewDelegate {
    @MainActor
    @objc optional func textView(_ textView: TextView, replacementForText text: String) -> String
}

// swiftformat:disable:next preferFinalClasses
@MainActor class TextView: UIScrollView {
    private static let lazyLayoutThreshold = 1_048_576

    private let layoutManager: LayoutManager = .init()
    private let gutterView = LineNumberView()
    private(set) var lineCount: Int = 0
    private var lastSpaceIndex: Int?
    private var previousSize: CGSize = .zero
    private var isUpdatingLayout = false
    private var previousSelectedRange: NSRange?
    private var lastInsertedTextAndRange: (text: String, range: NSRange)?
    private var keyboardFrame: CGRect?
    fileprivate var currentAction: TextAction?
    let textView: UITextView

    private var _contentInset: UIEdgeInsets = .zero {
        didSet { setNeedsLayout() }
    }

    // MARK: Lifecycle

    override init(frame: CGRect) {
        self.textView = TextView.textView(with: layoutManager)
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        self.textView = TextView.textView(with: layoutManager)
        super.init(coder: coder)
        setUp()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: Configuration

    /// Get or set the text
    /// > Note: Setting the text this way bypasses `shouldChangeIn`and`textViewDidChange`
    /// > Note: Setting this property clears the undo buffer
    var text: String {
        get { textView.text }
        set {
            currentAction = nil
            lastSpaceIndex = nil
            guard newValue != textView.text else { return }
            let isLargeDocument = newValue.utf16.count >= Self.lazyLayoutThreshold
            layoutManager.allowsNonContiguousLayout = isLargeDocument
            textView.text = newValue
            updateLineCount()
            previousSize = .zero
            setNeedsLayout()
        }
    }

    /// The font to use for typed text
    /// > Note: size will be automatically adjusted based on accessibility text size preferences
    var font: UIFont = .monospacedSystemFont(ofSize: 15, weight: .regular) {
        didSet { updateAttributes() }
    }

    /// Display line numbers to the left of the text
    var showLineNumbers: Bool = false {
        didSet {
            guard showLineNumbers != oldValue else { return }
            updateLineCount()
            setNeedsLayout()
        }
    }

    /// Wrap lines automatically to fit the view width
    var wrapLines: Bool = false {
        didSet { setNeedsLayout() }
    }

    /// Indent new lines automatically to match the previous line
    var indentNewLines: Bool = true

    /// Mark invisible characters such as space, tab and linebreak
    var showInvisibleCharacters: Bool = false {
        didSet {
            layoutManager.invalidateDisplay(forCharacterRange: NSRange(
                location: 0,
                length: textView.textStorage.length
            ))
            setNeedsLayout()
        }
    }

    var spellCheckingType: UITextSpellCheckingType = .no {
        didSet {
            textView.spellCheckingType = spellCheckingType
            // Workaround for spellcheck mode not updating
            textView.reloadInputViews()
        }
    }

    var disableAutocorrection: Bool = true {
        didSet { updateAutocorrectOptions() }
    }

    var disableDoubleSpacePeriodShortcut: Bool = false

    /// Tab width (specified in multiples of the base font width)
    var tabWidth: Int = 4 {
        didSet { updateAttributes() }
    }
}

// MARK: Public API

extension TextView {
    override var contentInset: UIEdgeInsets {
        get { _contentInset }
        set { _contentInset = newValue }
    }

    override var undoManager: UndoManager? {
        textView.undoManager
    }

    @available(iOS 16.0, *)
    var findInteraction: UIFindInteraction? {
        textView.findInteraction
    }

    var isEditable: Bool {
        get { textView.isEditable }
        set { textView.isEditable = newValue }
    }

    var textColor: UIColor {
        get { textView.textColor ?? .label }
        set { updateTextColor(newValue) }
    }

    /// The base text attributes
    var typingAttributes: [NSAttributedString.Key: Any] {
        textView.typingAttributes
    }

    var selectedRange: NSRange {
        get { textView.selectedRange }
        set { textView.selectedRange = newValue }
    }

    var isAllTextSelected: Bool {
        selectedRange.length > 0 && selectedRange == NSRange(
            location: 0,
            length: textView.textStorage.length
        )
    }

    var isUpdatingDictationPlaceholder: Bool {
        (textView as? _UITextView)?.isUpdatingDictationPlaceholder == true
    }

    override var isFirstResponder: Bool {
        textView.isFirstResponder
    }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        textView.becomeFirstResponder()
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        textView.resignFirstResponder()
    }

    func resetHorizontalScrollPosition() {
        layoutIfNeeded()
        textView.setContentOffset(
            CGPoint(x: -textView.adjustedContentInset.left, y: textView.contentOffset.y),
            animated: false
        )
        setContentOffset(CGPoint(x: 0, y: contentOffset.y), animated: false)
    }

    private func setUp() {
        layoutManager.delegate = self
        contentInsetAdjustmentBehavior = .never
        super.contentInset = .zero
        isDirectionalLockEnabled = true
        showsHorizontalScrollIndicator = true
        textView.adjustsFontForContentSizeCategory = true
        textView.contentInsetAdjustmentBehavior = .never
        textView.showsHorizontalScrollIndicator = false
        textView.showsVerticalScrollIndicator = true
        textView.alwaysBounceVertical = true
        textView.alwaysBounceHorizontal = false
        #if !os(visionOS)
        textView.keyboardDismissMode = .interactive
        #endif
        textView.allowsEditingTextAttributes = false
        textView.spellCheckingType = spellCheckingType
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        // This seems to have no effect when enabled, and since we
        // can't test it, the only safe option is to disable it
        textView.smartInsertDeleteType = .no
        if #available(iOS 17.0, *) {
            // Only meaningful when used in conjunction with UITextContentType
            textView.inlinePredictionType = .no
        }
        if #available(iOS 18.0, visionOS 2.0, *) {
            textView.mathExpressionCompletionType = .default
        }
        if #available(iOS 18.0, visionOS 2.4, *) {
            textView.writingToolsBehavior = .complete
            textView.allowedWritingToolsResultOptions = .plainText
        }
        updateAutocorrectOptions()
        textView.frame = bounds
        textView.delegate = self
        textView.textDragDelegate = self
        textView.textDropDelegate = self
        updateTextColor(.label)
        updateAttributes()
        addSubview(textView)
        gutterView.backgroundColor = textView.backgroundColor
        gutterView.contentMode = .right
        gutterView.isHidden = true
        addSubview(gutterView)
        avoidKeyboard()
        updateLineCount()
        updateInsets()

        if #available(iOS 16.0, *) {
            textView.isFindInteractionEnabled = true
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !isUpdatingLayout else { return }
        isUpdatingLayout = true
        defer { isUpdatingLayout = false }

        let size = frame.size
        guard size.width > 0, size.height > 0 else { return }
        updateKeyboardInset()
        updateInsets()
        let width = wrapLines ? size.width : max(
            size.width, textView.unwrappedTextWidth(using: layoutManager)
        )
        let inset = textView.contentInset
        let containerWidth = max(0, width - inset.left - inset.right)
        if width != previousSize.width || size.height != previousSize.height ||
            textView.textContainer.size.width != containerWidth
        {
            previousSize.width = width
            previousSize.height = size.height
            let oldOffset = textView.contentOffset
            UIView.performWithoutAnimation {
                textView.sizeToFitWidth(width, height: size.height, containerWidth: containerWidth)
            }
            textView.contentOffset = oldOffset
            if contentSize != textView.frame.size {
                contentSize = textView.frame.size
            }
            let resizedTextView = textView
            DispatchQueue.main.async {
                let maxY = max(
                    -resizedTextView.contentInset.top,
                    resizedTextView.contentSize.height
                        - resizedTextView.frame.height + resizedTextView.contentInset.bottom
                )
                if resizedTextView.contentOffset.y > maxY {
                    resizedTextView.contentOffset.y = maxY
                }
            }
        }
        // Workaround for resizing in background leaving layout in a broken state
        if UIApplication.shared.applicationState == .background {
            previousSize = .zero
        }
        showsHorizontalScrollIndicator = !wrapLines
        if _contentInset.bottom > safeAreaInsets.bottom {
            horizontalScrollIndicatorInsets.left =
                textView.contentInset.left - safeAreaInsets.left
            horizontalScrollIndicatorInsets.right =
                textView.contentInset.right - safeAreaInsets.right
            horizontalScrollIndicatorInsets.bottom = _contentInset.bottom
        } else {
            horizontalScrollIndicatorInsets.left =
                max(textView.contentInset.left, safeAreaInsets.bottom) - safeAreaInsets.left
            horizontalScrollIndicatorInsets.right =
                max(safeAreaInsets.right, safeAreaInsets.bottom) - safeAreaInsets.right
            horizontalScrollIndicatorInsets.bottom = -safeAreaInsets.bottom
        }
        textView.verticalScrollIndicatorInsets.bottom = max(
            _contentInset.bottom,
            safeAreaInsets.bottom
        )
        textView.verticalScrollIndicatorInsets.right = textView.frame.width
            - frame.width - contentOffset.x - safeAreaInsets.left
        updateInsets()
        updateLineNumbers()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateAttributes()
    }

    @objc func updateAttributes() {
        // Update font
        textView.font = UIFontMetrics.default.scaledFont(for: font)
        textView.typingAttributes[.font] = textView.font
        // Update tab indent
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.defaultTabInterval = NSString(" ")
            .size(withAttributes: typingAttributes)
            .width * CGFloat(tabWidth)
        paragraphStyle.tabStops = []
        textView.typingAttributes[.paragraphStyle] = paragraphStyle
        // Apply new attributes
        let range = NSRange(location: 0, length: textView.textStorage.length)
        textView.textStorage.addAttributes(typingAttributes, range: range)
        gutterView.attributes = typingAttributes
        setNeedsLayout()
    }

    /// Perform updates to the textView without triggering delegate or special behaviors
    func performWithoutUpdates(_ block: () -> Void) {
        textView.delegate = nil
        block()
        textView.delegate = self
        currentAction = nil
    }
}

// MARK: UIKeyInput

extension TextView: UIKeyInput {
    var hasText: Bool {
        textView.hasText
    }

    func insertText(_ text: String) {
        textView.insertText(text)
    }

    func deleteBackward() {
        textView.deleteBackward()
    }
}

// MARK: UITextInput

extension TextView {
    func text(in range: UITextRange) -> String? {
        textView.text(in: range)
    }

    func replace(_ range: UITextRange, withText text: String) {
        textView.replace(range, withText: text)
    }

    var selectedTextRange: UITextRange? {
        // Note: proxied value is actually read/write
        textView.selectedTextRange
    }

    func textRange(
        from fromPosition: UITextPosition,
        to toPosition: UITextPosition
    ) -> UITextRange? {
        textView.textRange(from: fromPosition, to: toPosition)
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        textView.position(from: position, offset: offset)
    }

    func position(
        from position: UITextPosition,
        in direction: UITextLayoutDirection,
        offset: Int
    ) -> UITextPosition? {
        textView.position(from: position, in: direction, offset: offset)
    }

    func shouldChangeText(in range: UITextRange, replacementText text: String) -> Bool {
        textView.shouldChangeText(in: range, replacementText: text)
    }
}

// MARK: UIResponderStandardEditActions

extension TextView {
    override func cut(_ sender: Any?) {
        textView.cut(sender)
    }

    override func copy(_ sender: Any?) {
        textView.copy(sender)
    }

    override func paste(_ sender: Any?) {
        textView.paste(sender)
    }

    override func selectAll(_ sender: Any?) {
        textView.selectAll(sender)
    }

    @objc func deselect(_: Any?) {
        selectedRange = NSRange(location: selectedRange.location, length: 0)
    }
}

// MARK: UITextViewDelegate

extension TextView: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        // A temporary dictation marker must never be saved as document text.
        guard !isUpdatingDictationPlaceholder else { return }
        let spaceIndex = lastSpaceIndex
        lastSpaceIndex = nil
        if let undoManager, undoManager.isUndoing || undoManager.isRedoing {
            updateLineCount()
        } else if currentAction == nil {
            // Check for period insertion
            if disableDoubleSpacePeriodShortcut,
               let lastSpaceIndex = spaceIndex,
               lastSpaceIndex < textView.textStorage.length,
               textView.textStorage.mutableString
                   .character(at: lastSpaceIndex) == ".".utf16.first
            {
                textView.textStorage.mutableString.replaceCharacters(in: NSRange(
                    location: lastSpaceIndex,
                    length: 1
                ), with: " ")
            }
            if layoutManager.needsLineCount {
                updateLineCount()
            }
        }
        currentAction = nil
        textViewDelegate?.textViewDidChange?(textView)
        if !wrapLines {
            previousSize = .zero
        }
        if !wrapLines || showLineNumbers {
            setNeedsLayout()
        }
    }

    func textViewDidChangeSelection(_: UITextView) {
        // Fix invalid selection range
        let newRange = fixRange(textView.selectedRange)
        if newRange != textView.selectedRange {
            textView.selectedRange = newRange
            return
        }

        // Scroll to caret position
        if !wrapLines, let range = textView.selectedTextRange?.start {
            var caretRect = convert(textView.caretRect(for: range), from: textView)
            caretRect = caretRect.insetBy(dx: -40, dy: 0) // allow breathing room
            caretRect.origin.x = max(0, caretRect.minX)
            if caretRect.minX < bounds.minX {
                setContentOffset(CGPoint(x: caretRect.minX, y: contentOffset.y), animated: true)
            } else if caretRect.maxX > bounds.maxX {
                let offset = contentOffset.x + (caretRect.maxX - bounds.maxX)
                setContentOffset(CGPoint(x: offset, y: contentOffset.y), animated: true)
            }
        }

        // Track range
        previousSelectedRange = textView.selectedRange
    }

    @available(iOS 16.0, *)
    func textView(
        _: UITextView,
        editMenuForTextIn _: NSRange,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard isAllTextSelected else {
            return nil
        }

        let actions = suggestedActions.replacingSelectAll(with: UIAction(
            title: "Deselect",
            image: UIImage(systemName: "xmark.rectangle")
        ) { [weak self] _ in
            self?.deselect(nil)
        })
        return UIMenu(children: actions)
    }

    func textView(
        _ textView: UITextView,
        shouldChangeTextIn range: NSRange,
        replacementText text: String
    ) -> Bool {
        lastSpaceIndex = nil
        let isUndoing = undoManager?.isUndoing ?? false
        guard !isUndoing, undoManager?.isRedoing != true else {
            if undoManager?.undoActionName == localized("Paste") {
                // This is handled by TextView so we need to block the default
                return false
            }
            if isUndoing, range.length == 0,
               undoManager?.undoActionName == localized("Dictation")
            {
                // Block weird behavior where undoing Dictation immediately
                // tries to re-insert the text
                return false
            }
            if isUndoing, range == lastInsertedTextAndRange?.range,
               undoManager?.undoActionName == localized("Replace"),
               text == lastInsertedTextAndRange?.text
            {
                // Block weird behavior where undoing Writing tools immediately
                // tries to re-insert the text
                lastInsertedTextAndRange = nil
                return false
            }
            return true
        }
        let fixedRange = fixRange(range)
        var text = text
        let mutableString = textView.textStorage.mutableString
        switch currentAction {
        case .replace, .delete, .typing, .drag:
            assertionFailure("Should never happen")
            currentAction = nil
            return true
        case .cut:
            // Ensure copy is called even though cut event is blocked
            copy(nil)
        case .paste:
            break
        case nil where text == "\n":
            currentAction = .typing
            text += self.text.indentForLine(at: fixedRange.location)
        case nil where text.isEmpty:
            switch fixedRange.length {
            case 0:
                // Delete with an empty range is triggered after autocorrect insertions
                // when there was text selected beforehand. Best to just ignore it
                return true
            case 1 where !"\n\r".contains(mutableString.substring(with: fixedRange)):
                // Probably a backspace keypress
                // Ideally we'd like to intercept this but that breaks Chinese input
                return true
            default:
                currentAction = .delete
            }
        case nil where fixedRange.length > 0:
            // This is a replace action, possibly triggered by autocorrection
            // We can block it, but we can't safely replace it at this point
            return uiTextViewDelegate?.textView?(
                textView,
                shouldChangeTextIn: fixedRange,
                replacementText: text
            ) ?? true
        case nil where [".", ",", ";", ":", "!", "?"].contains(text):
            if fixedRange.location == 0 ||
                mutableString.character(at: fixedRange.location - 1) != text.utf16.first
            {
                currentAction = .typing
            }
        case nil where text == " ":
            if disableDoubleSpacePeriodShortcut, fixedRange.location > 0,
               mutableString.character(at: fixedRange.location - 1) == " ".utf16.first
            {
                lastSpaceIndex = fixedRange.location - 1
            }
        case nil:
            break
        }
        if let newText = replacementFor(text) {
            text = newText
            // Prevent double-application of text replacement
            currentAction = currentAction ?? .typing
        }
        guard uiTextViewDelegate?.textView?(
            textView,
            shouldChangeTextIn: fixedRange,
            replacementText: text
        ) ?? true else {
            return false
        }
        if currentAction == nil, range != fixedRange {
            currentAction = .typing
        }
        guard let currentAction else {
            lastInsertedTextAndRange = (text, range)
            return true
        }
        replace(fixedRange, with: text, for: currentAction.actionName)
        return false
    }

    // MARK: Automatic forwarding of UITextViewDelegate methods

    private static func isMethod(_ selector: Selector, of proto: Protocol) -> Bool {
        protocol_getMethodDescription(
            proto,
            selector,
            false,
            true
        ).name != nil
    }

    override func responds(to selector: Selector) -> Bool {
        super.responds(to: selector) || MainActor.assumeIsolated {
            Self.isMethod(selector, of: UITextViewDelegate.self) &&
                (delegate?.responds(to: selector) ?? false)
        }
    }

    override func forwardingTarget(for selector: Selector) -> Any? {
        // swiftformat:disable:next redundantVariable
        nonisolated(unsafe) let target = MainActor.assumeIsolated {
            Self.isMethod(selector, of: UITextViewDelegate.self) ? delegate : nil
        }
        return target
    }
}

// MARK: UIScrollViewDelegate

extension TextView: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        delegate?.scrollViewDidScroll?(scrollView)
        updateLineNumbers()
    }
}

// MARK: Drag & Drop support

extension TextView: UITextDragDelegate, UITextDropDelegate {
    private func setText(_ text: String?) {
        textView.undoManager?.beginUndoGrouping()
        let oldText = textView.text ?? ""
        textView.undoManager?.registerUndo(withTarget: self) {
            $0.setText(oldText)
        }
        let actionName = localized("Drag")
        textView.undoManager?.setActionName(actionName)
        if let text {
            textView.text = text
        }
        textView.undoManager?.endUndoGrouping()
    }

    func textDroppableView(_: UIView & UITextDroppable, willPerformDrop drop: UITextDropRequest) {
        if drop.isSameView {
            currentAction = .drag
            setText(nil)
        } else {
            currentAction = .paste
        }
    }

    func textDroppableView(_: UIView & UITextDroppable, dropSessionDidEnd _: UIDropSession) {
        textViewDidChange(textView)
    }
}

// MARK: LayoutManager

extension TextView: @MainActor NSLayoutManagerDelegate {
    func updateLineNumbers() {
        guard showLineNumbers,
              let rects = layoutManager.lineNumberRects(in: textView, lineCount: lineCount)
        else { return }
        gutterView.scrollOffset = textView.contentOffset.y
        gutterView.indexRects = rects
        gutterView.setNeedsLayout()
    }
}

private final class LayoutManager: NSLayoutManager {
    private var lastParaLocation: Int = 0
    private var lastParaNumber: Int = 0
    private var isProcessingEditing = false
    private var widestLine: (start: Int, width: CGFloat)?
    private var pendingMeasurement: NSRange?
    var needsLineCount = true

    var gutterWidth: CGFloat = 0
    var drawInvisibleChars = false

    var textView: TextView? {
        delegate as! TextView?
    }

    override func processEditing(
        for textStorage: NSTextStorage,
        edited editMask: NSTextStorage.EditActions,
        range newCharRange: NSRange,
        changeInLength delta: Int,
        invalidatedRange invalidatedCharRange: NSRange
    ) {
        let wasProcessingEditing = isProcessingEditing
        isProcessingEditing = true
        defer { isProcessingEditing = wasProcessingEditing }
        if editMask.contains(.editedCharacters), !needsLineCount {
            // Ordinary typing cannot change the count unless it splits a CRLF pair.
            let text = textStorage.mutableString
            let start = newCharRange.location
            if delta != newCharRange.length || newCharRange.upperBound > text.length ||
                (start > 0 && text.character(at: start - 1) == 13)
            {
                needsLineCount = true
            } else {
                let newline = text.rangeOfCharacter(
                    from: .newlines,
                    options: [],
                    range: newCharRange
                )
                needsLineCount = newline.location != NSNotFound
            }
        }
        if var widestLine {
            /// Track the old widest line and merge edits until the next layout pass.
            /// Offsets after the replacement move by delta, deleted offsets collapse into it.
            func moved(_ offset: Int) -> Int {
                offset < newCharRange.location ? offset : max(newCharRange.location, offset + delta)
            }
            widestLine.start = moved(widestLine.start)
            self.widestLine = widestLine
            if let previous = pendingMeasurement {
                let start = min(previous.location, newCharRange.location)
                let end = max(moved(previous.upperBound), newCharRange.upperBound)
                pendingMeasurement = NSRange(location: start, length: end - start)
            } else {
                pendingMeasurement = newCharRange
            }
        }
        if invalidatedCharRange.location < lastParaLocation {
            lastParaLocation = 0
            lastParaNumber = 0
        }
        super.processEditing(
            for: textStorage,
            edited: editMask,
            range: newCharRange,
            changeInLength: delta,
            invalidatedRange: invalidatedCharRange
        )
    }

    func widestLineWidth(in text: NSString, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        func measure(_ range: NSRange) -> (start: Int, width: CGFloat) {
            var widest = (start: range.location, width: CGFloat.zero)
            text.enumerateSubstrings(in: range, options: [.byLines, .substringNotRequired]) {
                _, line, _, _ in
                let width = ceil(text.substring(with: line).size(withAttributes: attributes).width)
                if width > widest.width {
                    widest = (line.location, width)
                }
            }
            return widest
        }

        // A layout request can arrive before a batched deletion has been processed.
        let isEditing = isProcessingEditing || textStorage?.editedMask.isEmpty != true
        if let widestLine, pendingMeasurement == nil || isEditing {
            return widestLine.width
        }
        defer { pendingMeasurement = nil }
        if let widestLine, let edit = pendingMeasurement, edit.upperBound <= text.length {
            // Include both halves of a split line, even when the edit ends in a newline.
            let first = text.lineRange(for: NSRange(location: edit.location, length: 0))
            let last = text.lineRange(for: NSRange(location: edit.upperBound, length: 0))
            let lines = first.union(last)
            let changed = measure(lines)
            if lines.length == text.length || changed.width >= widestLine.width {
                self.widestLine = changed
                return changed.width
            }
            if widestLine.start < lines.location || widestLine.start > lines.upperBound {
                return widestLine.width
            }
            // The widest line may have shrunk. Find the next widest in the whole file.
        }
        let result = measure(NSRange(location: 0, length: text.length))
        widestLine = result
        return result.width
    }

    @MainActor
    func lineNumberRects(in editor: UITextView, lineCount: Int) -> [Int: CGRect]? {
        // Scroll callbacks can arrive before TextKit has invalidated the old glyph ranges.
        guard let textStorage, textStorage.editedMask.isEmpty, !isProcessingEditing else {
            return nil
        }
        let container = editor.textContainer
        let inset = editor.textContainerInset
        let text = textStorage.mutableString
        let visibleRect = CGRect(
            x: 0,
            y: editor.contentOffset.y - inset.top,
            width: container.size.width,
            height: editor.bounds.height
        )
        // A repaint may cover part of the viewport. Use the current layout for every visible line.
        let glyphs = glyphRange(forBoundingRectWithoutAdditionalLayout: visibleRect, in: container)
        var rects: [Int: CGRect] = [:]
        var paragraph: NSRange?

        func gutterRect(for rect: CGRect) -> CGRect {
            CGRect(x: inset.left, y: rect.minY + inset.top, width: gutterWidth, height: rect.height)
        }

        enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, glyphRange, _ in
            let charRange = self.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            guard charRange.location <= text.length,
                  charRange.length <= text.length - charRange.location,
                  paragraph?.contains(charRange.location) != true else { return }
            let range = text.paragraphRange(for: charRange)
            paragraph = range
            guard charRange.location == range.location else { return }
            let number = self.paraNumber(for: charRange, in: text) + 1
            if number <= lineCount {
                rects[number] = gutterRect(for: rect)
            }
        }

        // The trailing empty line has no glyphs of its own.
        if extraLineFragmentTextContainer === container,
           extraLineFragmentRect.intersects(visibleRect)
        {
            rects[lineCount] = gutterRect(for: extraLineFragmentRect)
        } else if textStorage.length == 0 {
            rects[1] = gutterRect(for: usedRect(for: container))
        }
        return rects
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        // Even the default drawing implementation reads attributes for these glyphs.
        guard let textStorage, textStorage.editedMask.isEmpty, !isProcessingEditing else { return }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        if drawInvisibleChars {
            let text = textStorage.mutableString
            enumerateLineFragments(
                forGlyphRange: glyphsToShow
            ) { _, _, textContainer, glyphRange, _ in
                let charRange = self.characterRange(
                    forGlyphRange: glyphRange,
                    actualGlyphRange: nil
                )

                guard charRange.location <= text.length,
                      charRange.length <= text.length - charRange.location else { return }

                func bounds(for range: NSRange) -> CGRect {
                    let glyphs = self.glyphRange(
                        forCharacterRange: range,
                        actualCharacterRange: nil
                    )
                    return self.boundingRect(forGlyphRange: glyphs, in: textContainer)
                }

                var lastRange: NSRange?
                text.enumerateSubstrings(
                    in: charRange,
                    options: .byComposedCharacterSequences
                ) { string, range, _, _ in
                    var attributes = textStorage.attributes(
                        at: range.location,
                        effectiveRange: nil
                    )
                    attributes[.foregroundColor] = UIColor.tertiaryLabel

                    let symbol: String
                    let isNewline = string?.first?.isNewline ?? false
                    switch string {
                    case "\t":
                        symbol = "\u{21E5}"
                    case " ":
                        symbol = "\u{00B7}" // "\u{2423}"
                    case _ where isNewline:
                        symbol = "\u{00B6}"
                    case let string:
                        guard let char = string?.unicodeScalars.first,
                              CharacterSet.controlCharacters.contains(char) ||
                              CharacterSet.whitespaces.contains(char)
                        else {
                            lastRange = range
                            return
                        }
                        symbol = "█" // "\u{00B7}"
                    }
                    var characterRect = bounds(for: range)
                    // Workaround for CRLF being split in two
                    if characterRect.width == 0 {
                        if string == "\r" {
                            return
                        } else if string == "\n", range.location > 0 {
                            characterRect = bounds(for: NSRange(
                                location: range.location - 1,
                                length: range.length + 1
                            ))
                        }
                    }
                    // Workaround for spurious newline position on last line
                    if isNewline, characterRect.origin.x == 0 {
                        if let lastRange {
                            characterRect.origin.x += bounds(for: lastRange).maxX
                        } else {
                            characterRect.origin.x += 5 // Magic!
                        }
                    }
                    lastRange = range
                    symbol.draw(
                        in: characterRect.offsetBy(dx: origin.x, dy: origin.y),
                        withAttributes: attributes
                    )
                }
            }
        }
        let editor = textView
        MainActor.assumeIsolated {
            editor?.updateLineNumbers()
        }
    }

    private func paraNumber(for charRange: NSRange, in text: NSString) -> Int {
        if charRange.location == lastParaLocation {
            return lastParaNumber
        }

        var paraNumber = lastParaNumber
        if charRange.location < lastParaLocation {
            text.enumerateSubstrings(
                in: NSRange(
                    location: charRange.location,
                    length: lastParaLocation - charRange.location
                ),
                options: [.byParagraphs, .substringNotRequired, .reverse]
            ) { _, _, enclosingRange, stop in
                if enclosingRange.location <= charRange.location {
                    stop.pointee = true
                }
                paraNumber -= 1
            }

            lastParaLocation = charRange.location
            lastParaNumber = paraNumber
            return paraNumber
        }

        text.enumerateSubstrings(
            in: NSRange(
                location: lastParaLocation,
                length: charRange.location - lastParaLocation
            ),
            options: [.byParagraphs, .substringNotRequired]
        ) { _, _, enclosingRange, stop in
            if enclosingRange.location >= charRange.location {
                stop.pointee = true
            }
            paraNumber += 1
        }

        lastParaLocation = charRange.location
        lastParaNumber = paraNumber
        return paraNumber
    }
}

// MARK: Private API

private extension TextView {
    static func textView(with layoutManager: LayoutManager) -> UITextView {
        let textContainer = NSTextContainer(size: .zero)
        textContainer.widthTracksTextView = false
        textContainer.heightTracksTextView = false
        layoutManager.addTextContainer(textContainer)
        let textStorage = NSTextStorage()
        textStorage.addLayoutManager(layoutManager)
        return _UITextView(frame: .zero, textContainer: textContainer)
    }

    var textViewDelegate: TextViewDelegate? {
        delegate as? TextViewDelegate
    }

    var uiTextViewDelegate: UITextViewDelegate? {
        delegate as? UITextViewDelegate
    }

    func updateAutocorrectOptions() {
        // This is tricky as it triggers updates that appear like typing, but
        // which cannot be intercepted without screwing up the text layout
        textView.autocorrectionType = disableAutocorrection ? .no : .default
        // This is safe as it doesn't affect text length
        textView.autocapitalizationType = disableAutocorrection ? .none : .sentences
    }

    func replacementFor(_ text: String) -> String? {
        if let replacement = textViewDelegate?.textView?(self, replacementForText: text),
           replacement != text
        {
            return replacement
        }
        return nil
    }

    /// Perform an undoable replacement of the text for a given action name
    func replace(_ range: NSRange, with text: String, for action: String) {
        let fullOldText = textView.text ?? ""
        let oldText = textView.textStorage.mutableString.substring(with: range)
        let newRange = NSRange(location: range.location, length: text.utf16.count)
        textView.undoManager?.beginUndoGrouping()
        textView.undoManager?.registerUndo(withTarget: self) {
            let fullRange = NSRange(location: 0, length: $0.textView.textStorage.length)
            if newRange.upperBound <= fullRange.upperBound,
               $0.textView.textStorage.mutableString.substring(with: newRange) == text
            {
                $0.replace(newRange, with: oldText, for: action)
                if $0.undoManager?.isUndoing ?? false, !"\n\r\n\r".contains(oldText) {
                    // When undoing restore the original range
                    $0.textView.selectedRange = range
                }
            } else {
                // Something went wrong, so we'll just restore the full text
                $0.replace(fullRange, with: fullOldText, for: action)
            }
        }
        textView.undoManager?.setActionName(action)
        textView.textStorage.mutableString.replaceCharacters(in: range, with: text)
        // Prevent font being reset when pasting into an empty document
        textView.textStorage.setAttributes(typingAttributes, range: newRange)
        textView.selectedRange = NSRange(location: newRange.upperBound, length: 0)
        updateLineCount(oldText: oldText, newText: text)
        textViewDidChange(textView)
        textView.undoManager?.endUndoGrouping()
        // Workaround for double insertion bug
        lastInsertedTextAndRange = (text, range)
    }

    func fixRange(_ range: NSRange) -> NSRange {
        // Avoid splitting Windows (CRLF) linebreaks
        var range = range
        let string = textView.textStorage.mutableString
        if range.location > 0, range.location < string.length,
           string.character(at: range.location) == 10,
           string.character(at: range.location - 1) == 13
        {
            let movingBackward = (previousSelectedRange?.location ?? 0) > range.location
            if range.length == 0 {
                // Keep an insertion point collapsed on either side of the line ending.
                return NSRange(location: range.location + (movingBackward ? -1 : 1), length: 0)
            }
            if movingBackward {
                range = NSRange(location: range.location - 1, length: range.length + 1)
            } else {
                range = NSRange(location: range.location + 1, length: range.length - 1)
            }
        } else if range.length == 1, range.location < string.length - 1,
                  string.character(at: range.location) == 13,
                  string.character(at: range.location + 1) == 10
        {
            range = NSRange(location: range.location, length: 2)
        }
        let rangeEnd = range.upperBound
        if range.length > 0, rangeEnd < string.length,
           string.character(at: rangeEnd) == 10,
           string.character(at: rangeEnd - 1) == 13
        {
            if let prev = previousSelectedRange, prev.upperBound > rangeEnd {
                range = NSRange(location: range.location, length: range.length - 1)
            } else {
                range = NSRange(location: range.location, length: range.length + 1)
            }
        }
        return range
    }

    func updateTextColor(_ color: UIColor) {
        textView.textColor = color
        textView.typingAttributes[.foregroundColor] = color
    }

    func updateInsets() {
        var inset = UIEdgeInsets(
            top: _contentInset.top + safeAreaInsets.top,
            left: _contentInset.left + safeAreaInsets.left,
            bottom: _contentInset.bottom + safeAreaInsets.bottom,
            right: _contentInset.right + safeAreaInsets.right
        )
        layoutManager.drawInvisibleChars = showInvisibleCharacters
        if showLineNumbers {
            layoutManager.gutterWidth = ceil(
                String(lineCount).size(withAttributes: typingAttributes).width + 8
            )
            inset.left = max(inset.left + layoutManager.gutterWidth - 10, layoutManager.gutterWidth)
            gutterView.isHidden = false
            gutterView.frame.origin.x = contentOffset.x
            gutterView.frame.size = CGSize(
                width: inset.left,
                height: frame.height
            )
        } else {
            gutterView.isHidden = true
            gutterView.frame.size.width = 0
        }
        if inset != textView.contentInset {
            textView.contentInset = inset
            if textView.contentOffset.y == 0 {
                textView.contentOffset.y = -inset.top
            }
        }
    }

    func updateLineCount() {
        guard showLineNumbers else {
            return
        }
        layoutManager.needsLineCount = false
        let lineCount = text.lineCount
        if lineCount != self.lineCount {
            self.lineCount = lineCount
            setNeedsLayout()
        }
    }

    func updateLineCount(oldText: String, newText: String) {
        guard showLineNumbers else {
            return
        }
        layoutManager.needsLineCount = false
        let count = newText.lineCount - oldText.lineCount
        if count != 0 {
            lineCount += count
            setNeedsLayout()
        }
    }

    // MARK: keyboard avoidance

    func avoidKeyboard() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillChangeFrame),
            name: UIResponder.keyboardWillShowNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillChangeFrame),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillHide),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }

    @objc func keyboardWillChangeFrame(_ notification: Notification) {
        if let userInfo = notification.userInfo,
           let rect = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        {
            keyboardFrame = rect
            updateKeyboardInset()
        }
    }

    @objc func keyboardWillHide(_: Notification) {
        keyboardFrame = nil
        _contentInset.bottom = .zero
    }

    func updateKeyboardInset() {
        guard let keyboardFrame, let window else {
            return
        }

        let overlap = frameInScreen(using: window).intersection(keyboardFrame).height
        let bottomInset = max(0, overlap - safeAreaInsets.bottom)
        if _contentInset.bottom != bottomInset {
            _contentInset.bottom = bottomInset
        }
    }

    func frameInScreen(using window: UIWindow) -> CGRect {
        #if os(visionOS)
        return convert(bounds, to: nil)
        #else
        let frameInWindow = convert(bounds, to: window)
        let frameInScene = frameInWindow.offsetBy(
            dx: window.frame.minX,
            dy: window.frame.minY
        )
        return window.windowScene?.coordinateSpace.convert(
            frameInScene,
            to: window.screen.coordinateSpace
        ) ?? convert(bounds, to: nil)
        #endif
    }
}

// MARK: UITextView subclass

/// Get existing localized text for a given label
private func localized(_ key: String) -> String {
    Bundle(for: UITextView.self).localizedString(forKey: key, value: nil, table: nil)
}

private enum TextAction: String {
    case typing, delete, cut, paste, drag, replace

    var actionName: String {
        localized(rawValue.capitalized)
    }
}

private final class _UITextView: UITextView {
    private var textView: TextView? {
        delegate as! TextView?
    }

    private(set) var isUpdatingDictationPlaceholder = false
    private var dictationSelections: [ObjectIdentifier: (range: NSRange, text: String)] = [:]

    // MARK: UIResponder

    override var keyCommands: [UIKeyCommand]? {
        let commands = [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow].map {
            let command = UIKeyCommand(
                input: $0,
                modifierFlags: .command,
                action: #selector(moveToDocumentBoundary(_:))
            )
            if #available(iOS 15.0, *) {
                command.wantsPriorityOverSystemBehavior = true
            }
            return command
        }
        return commands + (super.keyCommands ?? []).filter { command in
            !commands.contains {
                $0.input == command.input && $0.modifierFlags == command.modifierFlags
            }
        }
    }

    @objc private func moveToDocumentBoundary(_ command: UIKeyCommand) {
        // Bypass system keyboard scrolling, which can interrupt long jumps
        // and lose the caret. Resolve layout before revealing the destination.
        let position = command.input == UIKeyCommand.inputUpArrow
            ? beginningOfDocument : endOfDocument
        UIView.performWithoutAnimation {
            selectedTextRange = textRange(from: position, to: position)
            textView?.layoutIfNeeded()
            layoutManager.ensureLayout(for: textContainer)
            layoutIfNeeded()
            scrollRectToVisible(caretRect(for: position), animated: false)
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(selectAll(_:)):
            textView?.isAllTextSelected != true
        case #selector(deselect(_:)):
            textView?.isAllTextSelected == true
        case #selector(captureTextFromCamera(_:)):
            false // weird and broken
        default:
            super.canPerformAction(action, withSender: sender)
        }
    }

    @objc func deselect(_: Any?) {
        selectedRange = NSRange(location: selectedRange.location, length: 0)
    }

    override func captureTextFromCamera(_: Any?) {
        // Disabled, as it doesn't work correctly
        // TODO: might be OK now on iOS 18+; should verify this
    }

    // MARK: UIResponderStandardEditActions

    override func cut(_ sender: Any?) {
        if selectedTextRange != nil {
            textView?.currentAction = .cut
            super.cut(sender)
        }
    }

    override func paste(_ sender: Any?) {
        if UIPasteboard.general.string != nil {
            textView?.currentAction = .paste
            super.paste(sender)
        }
    }

    // MARK: UIKeyInput

    /// This is called when delete key is pressed and when undoing typing
    /// It doesn't trigger shouldChangeText but does call textViewDidChange
    override func deleteBackward() {
        super.deleteBackward()
    }

    /// This is called whenever typing
    /// It doesn't trigger shouldChangeText but does call textViewDidChange
    override func insertText(_ text: String) {
        // Some input methods skip shouldChangeText. Normalize only the insertion,
        // so existing mixed line endings and UIKit's undo history survive the edit.
        if let textView, textView.currentAction == nil,
           undoManager?.isUndoing != true, undoManager?.isRedoing != true,
           let replacement = textView.replacementFor(text)
        {
            super.insertText(replacement)
        } else {
            super.insertText(text)
        }
    }

    // MARK: UITextInput

    override var insertDictationResultPlaceholder: Any {
        // UIKit replaces the selection with a placeholder without registering undo.
        // Keep the selected text until the result can replace it in one edit.
        let range = selectedRange
        var original: String?
        if range.length > 0, let selection = selectedTextRange {
            original = text(in: selection)
            selectedRange = NSRange(location: range.location, length: 0)
        }
        isUpdatingDictationPlaceholder = true
        defer { isUpdatingDictationPlaceholder = false }
        let placeholder = super.insertDictationResultPlaceholder
        if let original {
            dictationSelections[ObjectIdentifier(placeholder as AnyObject)] = (range, original)
        }
        return placeholder
    }

    override func removeDictationResultPlaceholder(_ placeholder: Any, willInsertResult: Bool) {
        isUpdatingDictationPlaceholder = true
        defer { isUpdatingDictationPlaceholder = false }
        super.removeDictationResultPlaceholder(placeholder, willInsertResult: willInsertResult)

        // The user may have moved the caret or edited the document while dictating.
        let key = ObjectIdentifier(placeholder as AnyObject)
        guard let (range, original) = dictationSelections.removeValue(forKey: key),
              selectedRange == NSRange(location: range.location, length: 0),
              range.upperBound <= textStorage.length,
              textStorage.mutableString.substring(with: range) == original else { return }
        selectedRange = range
    }

    /// This invokes the `shouldChangeTextIn(_:replacementText:) delegate method
    /// It's not called by any of the standard typing functions
    override func shouldChangeText(in range: UITextRange, replacementText text: String) -> Bool {
        // NOTE: there is no super-implementation
        let range = self.range(for: range)
        return delegate?.textView?(self, shouldChangeTextIn: range, replacementText: text) ?? true
    }

    /// This is called directly by the Translate function, already inside an undo block
    /// It doesn't trigger shouldChangeText but does call textViewDidChange
    override func replace(_ range: UITextRange, withText text: String) {
        textView?.currentAction = .replace
        let text = textView?.replacementFor(text) ?? text
        let oldText = self.text(in: range) ?? ""
        super.replace(range, withText: text)
        textView?.updateLineCount(oldText: oldText, newText: text)
    }

    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        guard let textView = superview as? TextView, !textView.wrapLines else {
            return rect
        }
        // workaround for wrong value when caret goes off the right
        // of the screen due to wrapping having been disabled
        let offset = min(
            textStorage.mutableString.length,
            offset(from: beginningOfDocument, to: position)
        )
        let newlineRange = textStorage.mutableString.rangeOfCharacter(
            from: .newlines,
            options: .backwards,
            range: NSRange(location: 0, length: offset)
        )
        let lineStart = newlineRange.location == NSNotFound ? 0 : newlineRange.upperBound
        let line = textStorage.mutableString.substring(
            with: NSRange(location: lineStart, length: offset - lineStart)
        )
        let x = max(rect.origin.x, (line as NSString).size(
            withAttributes: font.map { [.font: $0] } ?? [:]
        ).width)
        rect.origin.x = x.isFinite ? x : 0
        return rect
    }
}

private extension UITextView {
    func unwrappedTextWidth(using layoutManager: LayoutManager) -> CGFloat {
        let textWidth = layoutManager.widestLineWidth(
            in: textStorage.mutableString,
            attributes: typingAttributes
        )
        let textContainerInsets = textContainerInset.left + textContainerInset.right
        let lineFragmentPadding = textContainer.lineFragmentPadding * 2
        let contentInsets = contentInset.left + contentInset.right
        return textWidth + textContainerInsets + lineFragmentPadding + contentInsets
    }

    func sizeToFitWidth(_ width: CGFloat, height: CGFloat, containerWidth: CGFloat) {
        let newSize = CGSize(width: width, height: height)
        let textContainerSize = CGSize(
            width: containerWidth,
            height: .greatestFiniteMagnitude
        )
        // Resize the view first to avoid recursive TextKit layout when opening long documents.
        if newSize != frame.size {
            frame.size = newSize
            DispatchQueue.main.async {
                self.contentOffset.x = -self.contentInset.left
            }
        }
        if textContainer.size != textContainerSize {
            textContainer.size = textContainerSize
        }
    }
}

@available(iOS 16.0, *)
@MainActor private extension [UIMenuElement] {
    func replacingSelectAll(with replacement: UIAction) -> [UIMenuElement] {
        flatMap { element -> [UIMenuElement] in
            if let command = element as? UICommand,
               command.action == #selector(UIResponderStandardEditActions.selectAll(_:))
            {
                return [replacement]
            }
            if let menu = element as? UIMenu {
                return [menu.replacingChildren(menu.children.replacingSelectAll(
                    with: replacement
                ))]
            }
            return [element]
        }
    }
}

// MARK: LineNumberView

private final class LineNumberView: UIView {
    private var numberViews: [UILabel] = []

    var scrollOffset: CGFloat = 0
    var indexRects: [Int: CGRect] = [:]
    var attributes: [NSAttributedString.Key: Any] = [:]

    override func layoutSubviews() {
        var attributes = attributes
        attributes[.foregroundColor] = UIColor.secondaryLabel

        var numberViews = numberViews
        for (i, rect) in indexRects {
            let rect = rect.offsetBy(dx: 0, dy: -scrollOffset)
            if rect.maxY < 0 || rect.minY > bounds.height {
                continue
            }
            let text = String(i)
            let size = text.size(withAttributes: attributes)

            let view = numberViews.popLast() ?? {
                let view = UILabel()
                self.numberViews.append(view)
                addSubview(view)
                return view
            }()

            UIView.performWithoutAnimation {
                view.attributedText = NSAttributedString(
                    string: text,
                    attributes: attributes
                )
                view.frame = rect.offsetBy(
                    dx: bounds.width - size.width - 4,
                    dy: 0
                )
            }
        }
        while let view = numberViews.popLast() {
            view.removeFromSuperview()
            self.numberViews.removeFirst()
        }
    }
}

// MARK: Utilities

extension UITextInput {
    /// Convert UITextRange to NSRange
    func range(for textRange: UITextRange) -> NSRange {
        let location = offset(from: beginningOfDocument, to: textRange.start)
        let length = offset(from: textRange.start, to: textRange.end)
        return NSRange(location: location, length: length)
    }

    /// Convert NSRange to UITextRange
    func textRange(for range: NSRange) -> UITextRange? {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length)
        else {
            return nil
        }
        return textRange(from: start, to: end)
    }
}

private extension String {
    /// Count the number of lines in the string
    var lineCount: Int {
        var count = 1
        var previousWasCR = false
        // Match NSString's paragraph boundaries used by the gutter.
        for unit in utf16 {
            let isCR = unit == 0x0D
            if isCR || (unit == 0x0A && !previousWasCR) || unit == 0x2029 {
                count += 1
            }
            previousWasCR = isCR
        }
        return count
    }

    /// Compute the index for the start of the line at the specified String index
    func startOfLine(at index: String.Index) -> String.Index {
        assert(index <= endIndex)
        var index = index
        while index > startIndex {
            let prev = self.index(before: index)
            if self[prev].isNewline {
                return index
            }
            index = prev
        }
        return index
    }

    /// Compute the indent for the line at the specified UTF16 offset
    func indentForLine(at index: Int) -> String {
        let endIndex = min(.init(utf16Offset: index, in: self), endIndex)
        var index = startOfLine(at: endIndex)
        var indent = ""
        while index < endIndex, case let char = self[index],
              char.isWhitespace, !char.isNewline
        {
            indent.append(char)
            index = self.index(after: index)
        }
        return indent
    }
}
