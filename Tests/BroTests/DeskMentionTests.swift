import AppKit
import XCTest
@testable import Bro

final class DeskMentionTests: XCTestCase {
    private func mention(_ text: String) -> DeskMention? {
        DeskMention.atCaret(in: text, selection: NSRange(location: (text as NSString).length, length: 0))
    }

    func testChineseNamesAndEmojiBeforeMention() throws {
        for (text, query, remainder) in [
            ("@", "", ""),
            ("帮我问@产品", "产品", "帮我问"),
            ("找 @林澈", "林澈", "找 "),
            ("👍🏻@董", "董", "👍🏻"),
            ("🙇🏽‍♂️ @刘仁", "刘仁", "🙇🏽‍♂️ "),
            ("两行\n@测试", "测试", "两行\n")
        ] {
            let token = try XCTUnwrap(mention(text))
            XCTAssertEqual(token.filter, query)
            XCTAssertEqual(token.removingToken(from: text), remainder)
        }
    }

    func testSelectionInTheMiddleDoesNotChangeOtherText() throws {
        let text = "开头@林澈尾巴"
        let token = try XCTUnwrap(DeskMention.atCaret(in: text, selection: NSRange(location: 5, length: 0)))
        XCTAssertEqual(token.filter, "林澈")
        XCTAssertEqual(token.removingToken(from: text), "开头尾巴")
        XCTAssertEqual(token.removingToken(from: "开头@林海尾巴"), "开头@林海尾巴")
        XCTAssertEqual(token.removingToken(from: ""), "")
    }

    func testEmailAndInvalidSelectionsAreIgnored() {
        for text in ["", "没有提及", "user@example.org", "a-b@work", "name@", "@林澈，", "@产品 ", "@后端\n"] {
            XCTAssertNil(mention(text))
        }
        XCTAssertNil(DeskMention.atCaret(in: "@林", selection: NSRange(location: NSNotFound, length: 0)))
        XCTAssertNil(DeskMention.atCaret(in: "@林", selection: NSRange(location: 1, length: 1)))
    }

    @MainActor
    func testMarkedTextPassesThroughToInputMethod() async throws {
        _ = NSApplication.shared
        let editor = DeskPromptTextView(usingTextLayoutManager: false)
        editor.frame = NSRect(x: 0, y: 0, width: 400, height: 48)
        var actions: [DeskPromptAction] = []
        editor.onShortcut = { actions.append($0); return true }
        editor.setMarkedText("lin", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        for code: UInt16 in [36, 76, 125, 126, 53] {
            XCTAssertFalse(editor.handleShortcut(try Self.key(code)))
        }
        XCTAssertTrue(actions.isEmpty)
        editor.unmarkText()
        XCTAssertTrue(editor.handleShortcut(try Self.key(36)))
        XCTAssertEqual(actions, [.submit])
    }

    @MainActor
    func testReturnNewlineAndCandidateShortcuts() async throws {
        _ = NSApplication.shared
        let editor = DeskPromptTextView(usingTextLayoutManager: false)
        editor.frame = NSRect(x: 0, y: 0, width: 400, height: 48)
        editor.string = "输入"
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        var actions: [DeskPromptAction] = []
        editor.onShortcut = { actions.append($0); return true }
        editor.keyDown(with: try Self.key(36))
        editor.keyDown(with: try Self.key(36, repeating: true))
        editor.keyDown(with: try Self.key(76, .command))
        editor.keyDown(with: try Self.key(36, .shift))
        editor.keyDown(with: try Self.key(36, .option))
        editor.keyDown(with: try Self.key(125))
        editor.keyDown(with: try Self.key(126))
        editor.keyDown(with: try Self.key(53))
        XCTAssertEqual(editor.string, "输入\n\n")
        XCTAssertEqual(actions, [.submit, .submit, .next, .previous, .dismiss])
        XCTAssertFalse(editor.handleShortcut(try Self.key(125, .shift)))
    }

    @MainActor
    private static func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [],
                            repeating: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                       timestamp: 0, windowNumber: 0, context: nil, characters: "\r",
                                       charactersIgnoringModifiers: "\r", isARepeat: repeating, keyCode: code))
    }
}
