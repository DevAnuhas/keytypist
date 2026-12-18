import AppKit
import XCTest
@testable import TabType

final class ProofreadingTests: XCTestCase {
    private func field(_ text: String, at caret: Int? = nil) throws -> PickerText {
        try XCTUnwrap(PickerText(text, range: NSRange(location: caret ?? text.utf16.count, length: 0)))
    }

    @MainActor func testUnderlinesDefaultOnAndRememberAnExplicitChoice() {
        let environment = ["KEYTYPIST_TEST_HOME": "/tmp/keytypist-review-\(UUID())"]
        let defaults = AppPreferences.makeCurrent(environment: environment)
        let overrides = AppPolicyStore.userOverrides
        defer {
            defaults.removePersistentDomain(forName: AppPreferences.domain(environment: environment))
            AppPolicyStore.userOverrides = overrides
        }

        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.proofreadAfterPause)
        XCTAssertNil(defaults.object(forKey: "proofreadAfterPause"))

        settings.proofreadAfterPause = false
        let reopened = AppSettings(defaults: defaults)
        XCTAssertFalse(reopened.proofreadAfterPause)
        XCTAssertEqual(reopened.proofreadKey, settings.proofreadKey)

        reopened.proofreadAfterPause = true
        XCTAssertTrue(AppSettings(defaults: defaults).proofreadAfterPause)
    }

    func testOnlyAutomaticReviewHidesConfirmedNativeMarks() throws {
        let text = "👋 Please send teh invoice. I should of paid."
        let typo = (text as NSString).range(of: "teh")
        let phrase = (text as NSString).range(of: "should of")
        let items = [typo, phrase].map { range in
            Finding(rule: "test", category: "Typo", location: range.location, length: range.length,
                    original: (text as NSString).substring(with: range), replacement: "test", message: "")
        }
        let attributed = NSMutableAttributedString(string: text)
        let spelling = NSAttributedString.SpellingState.spelling.rawValue
        let grammar = NSAttributedString.SpellingState.grammar.rawValue
        func visible() -> [Finding] {
            NativeProofreading.visible(items, in: text, automatic: true) { range in
                XCTAssertEqual(range, NSUnionRange(typo, phrase))
                return attributed.attributedSubstring(from: range)
            }
        }

        // A spell-check result can exist without any visible underline.
        attributed.addAttributes([.accessibilityMisspelled: true, .accessibilityMarkedMisspelled: false,
                                  .underlineStyle: NSUnderlineStyle.single.rawValue], range: typo)
        XCTAssertEqual(visible(), items)
        attributed.addAttribute(.accessibilityMarkedMisspelled, value: true, range: typo)
        XCTAssertEqual(visible(), [items[1]])
        attributed.addAttribute(.spellingState, value: grammar, range: (text as NSString).range(of: "of"))
        XCTAssertEqual(visible(), [items[1]], "A different warning on one word cannot hide a phrase")
        attributed.addAttribute(.spellingState, value: grammar, range: phrase)
        XCTAssertTrue(visible().isEmpty)
        attributed.setAttributes([.spellingState: spelling], range: typo)
        XCTAssertTrue(visible().isEmpty)
        XCTAssertEqual(NativeProofreading.visible(items, in: text, automatic: false) { _ in
            XCTFail("Manual review should never query host marks")
            return nil
        }, items)
        XCTAssertEqual(NativeProofreading.visible(items, in: text, automatic: true) { _ in nil }, items)
        attributed.replaceCharacters(in: typo, with: "the")
        XCTAssertEqual(visible(), items, "Stale attributes must not suppress a suggestion")
    }

    @MainActor func testReviewShortcutsLeaveReturnAndDigitsAlone() {
        let keys = ReviewPanel.shortcuts(index: 0, total: 3, canProtect: false)
        XCTAssertEqual(keys[.tab], .apply)
        XCTAssertEqual(keys[.escape], .close)
        XCTAssertEqual(keys[.shiftTab], .open(1))
        XCTAssertEqual(ReviewPanel.shortcuts(index: 2, total: 3, canProtect: true)[.shiftTab], .open(0))
        XCTAssertFalse(keys.values.contains(.protect))
        for code in [36, 76, 18, 19, 20, 21, 125, 126] {
            XCTAssertNil(keys[KeyBinding(keyCode: code, modifiers: 0)])
        }
        let single = ReviewPanel.shortcuts(index: 0, total: 1, canProtect: true)
        XCTAssertTrue(single.values.contains(.protect))
        XCTAssertNil(single[.shiftTab])
    }

    func testEnglishReviewIsLocalToParagraphAndUsesUTF16() async throws {
        let text = "I should of gone.\n👋 I should of sent it today."
        let input = try field(text)
        let findings = await Proofreader.shared.check(input, exceptions: [])
        let item = try XCTUnwrap(findings.first { $0.original == "should of" })
        XCTAssertEqual(item.range, (text as NSString).range(of: "should of", options: .backwards))
        XCTAssertFalse(item.message.isEmpty)
        XCTAssertFalse(item.rule.isEmpty)
        let edit = try XCTUnwrap(CheckedEdit(input: input, finding: item))
        XCTAssertEqual(edit.replacement, "have")
        XCTAssertEqual((text as NSString).substring(with: edit.range), "of")
        XCTAssertEqual(edit.result.value, "I should of gone.\n👋 I should have sent it today.")
        XCTAssertEqual(edit.result.range.location, input.range.location + 2)
        XCTAssertNil(CheckedEdit(input: try field("Different"), finding: item))
        XCTAssertNil(CheckedEdit(input: try field(text, at: item.range.location + 1), finding: item))
        let earlier = try field(text, at: item.range.location - 1)
        XCTAssertEqual(CheckedEdit(input: earlier, finding: item)?.result.range, earlier.range)
    }

    func testReviewProtectsWordsAndCode() async throws {
        for text in ["Please use raycast for this task.", "I use KeyTypist and Raycast.", "I had had enough.", "Visit https://example.org/shouldof",
                     "let value = \"I should of left.\"", "The value is `should of` today.",
                     "Please run pnpm install.", "I need alot of help.", "I should of gone."] {
            let findings = await Proofreader.shared.check(try field(text), exceptions: ["alot", "should"])
            XCTAssertTrue(findings.isEmpty, text)
        }
    }

    func testPunctuationAndReviewActions() async throws {
        let input = try field("Send it,please.")
        let findings = await Proofreader.shared.check(input, exceptions: [])
        let comma = try XCTUnwrap(findings.first { $0.original == "," })
        XCTAssertEqual(CheckedEdit(input: input, finding: comma)?.result.value, "Send it, please.")
        XCTAssertNil(comma.exception)
        let words = await Proofreader.shared.check(try field("We have alot of time."), exceptions: [])
        XCTAssertEqual(words.count, 1, "Overlapping Harper rules should show one correction")
        XCTAssertEqual(words.first { $0.replacement == "a lot" }?.exception, "alot")
    }
}
