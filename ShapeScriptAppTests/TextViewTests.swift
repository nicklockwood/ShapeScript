#if os(iOS)
@testable import Viewer
import UIKit
import XCTest

@MainActor
final class TextViewTests: XCTestCase {
    func testDictationPreservesHighlightedTextAndSelection() async throws {
        let editor = TokenView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let delegate = HighlightingDelegate()
        editor.delegate = delegate
        let original = "one blue three"
        let selection = NSRange(location: 4, length: 4)
        editor.text = original
        let input: UITextInput = editor.textView

        for willInsert in [false, true] {
            editor.selectedRange = selection
            let placeholder = try XCTUnwrap(input.insertDictationResultPlaceholder)
            input.removeDictationResultPlaceholder?(placeholder, willInsertResult: willInsert)
            XCTAssertEqual(editor.text, original)
            XCTAssertEqual(editor.selectedRange, selection)
            XCTAssertEqual(delegate.changeCount, 0)
        }

        editor.insertText("green")
        XCTAssertEqual(editor.text, "one green three")
        let undoManager = try XCTUnwrap(editor.undoManager)
        await MainActor.run { undoManager.undo() }
        XCTAssertEqual(editor.text, original)
        XCTAssertEqual(editor.selectedRange, selection)
    }

    func testUnwrappedSourceStartsAtLeftEdge() throws {
        let controller = SourceViewController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).shape")
        let document = Document(fileURL: url)
        document.autosaveEnabled = false
        let line = "// " + String(repeating: "long line ", count: 20)
        document.sourceString = String(repeating: line + "\n", count: 50)
        controller.document = document

        let editor = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? TokenView }.first)
        editor.wrapLines = false
        editor.showLineNumbers = true
        controller.view.layoutIfNeeded()
        let innerScrollView = editor.textView
        editor.contentOffset.x = 40
        innerScrollView.contentOffset = CGPoint(x: 0, y: 100)

        controller.viewIsAppearing(false)
        XCTAssertEqual(editor.contentOffset.x, 0)
        XCTAssertGreaterThan(innerScrollView.adjustedContentInset.left, 0)
        XCTAssertEqual(innerScrollView.contentOffset.x, -innerScrollView.adjustedContentInset.left)
        XCTAssertEqual(innerScrollView.contentOffset.y, 100)

        editor.contentOffset.x = 40
        controller.viewIsAppearing(false)
        XCTAssertEqual(editor.contentOffset.x, 40)
    }
}

private final class HighlightingDelegate: NSObject, TokenViewDelegate {
    private(set) var changeCount = 0

    func tokens(for input: String) -> [TokenView.Token] {
        guard !input.isEmpty else { return [] }
        return [.init(type: .init(rawValue: "test"), range: input.startIndex ..< input.endIndex)]
    }

    func attributes(for _: TokenView.TokenType) -> [NSAttributedString.Key: Any] {
        [.foregroundColor: UIColor.systemBlue]
    }

    func textViewDidChange(_: UITextView) {
        changeCount += 1
    }
}
#endif
