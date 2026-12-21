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

        XCTAssertEqual(settings.englishConvention, .document)
        settings.englishConvention = .british
        settings.proofreadAfterPause = false
        let reopened = AppSettings(defaults: defaults)
        XCTAssertEqual(reopened.englishConvention, .british)
        XCTAssertFalse(reopened.proofreadAfterPause)
        XCTAssertEqual(reopened.proofreadKey, settings.proofreadKey)

        reopened.proofreadAfterPause = true
        XCTAssertTrue(AppSettings(defaults: defaults).proofreadAfterPause)
    }

    func testEquivalentPromisesAndPoliteRequests() {
        XCTAssertNil(RewriteSource.risk("I would like to ask you to share the draft.", "Please share the draft."))
        XCTAssertNil(RewriteSource.risk("We will meet on Tuesday.", "We’ll meet on Tuesday."))
        XCTAssertNotNil(RewriteSource.risk("We will meet on Tuesday.", "We might meet on Tuesday."))
        XCTAssertNotNil(RewriteSource.risk("We will meet on Tuesday.", "We’ll meet on Thursday."))
        XCTAssertNotNil(RewriteSource.risk("I would send the draft.", "Please send the draft."))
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
        attributed.addAttribute(.spellingState, value: grammar, range: (text as NSString).range(of: "should"))
        XCTAssertTrue(visible().isEmpty, "Editors can leave the space between marked words unstyled")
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
        XCTAssertEqual(keys[.tab], .apply(0))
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

    func testCorrectionsAndWordingUseSeparateReviewStyles() async throws {
        let input = try field("👋 I should of sent the report. This is sufficient enough for now.")
        let items = await Proofreader.shared.check(input, exceptions: [])
        let correction = try XCTUnwrap(items.first { $0.original == "should of" })
        XCTAssertEqual(correction.kind, .correction)
        XCTAssertEqual(correction.label, "Grammar")
        let clarity = try XCTUnwrap(items.first { $0.original == "sufficient enough" })
        XCTAssertEqual(clarity.kind, .suggestion)
        XCTAssertEqual(clarity.label, "Conciseness")
        XCTAssertEqual(clarity.alternatives, ["enough"])
        let edit = try XCTUnwrap(CheckedEdit(input: input, finding: clarity, option: 1))
        XCTAssertEqual(edit.result.value, "👋 I should of sent the report. This is enough for now.")
        XCTAssertNil(CheckedEdit(input: input, finding: clarity, option: 2))
        XCTAssertNil(CheckedEdit(input: input, finding: clarity, option: -1))
        let other = await Proofreader.shared.check(try field("Please send an email to Jill. The results are very good."), exceptions: [])
        XCTAssertEqual(other.map(\.replacement), ["email", "excellent"])
        XCTAssertTrue(other.allSatisfy { $0.kind == .suggestion })
        let protected = await Proofreader.shared.check(input, exceptions: ["enough"])
        XCTAssertEqual(protected, [correction])
    }

    func testSelectionRewritePreservesSuffixAndRejectsChangedClaims() throws {
        let value = "👋 Start. Avery will deliver 12 files tomorrow. End."
        let span = (value as NSString).range(of: "Avery will deliver 12 files tomorrow.")
        let input = try XCTUnwrap(PickerText(value, range: span))
        let source = try XCTUnwrap(RewriteSource(input, at: span.location))
        let edit = try XCTUnwrap(source.edit(in: input, proposal: "Avery will send 12 files tomorrow."))
        XCTAssertEqual(edit.result.value, "👋 Start. Avery will send 12 files tomorrow. End.")
        XCTAssertEqual(edit.result.after, " End.")
        XCTAssertNil(source.edit(in: try field(value), proposal: edit.replacement))
        for change in ["Avery might deliver 12 files tomorrow.", "Avery will deliver 12 files today.",
                       "Casey will deliver 12 files tomorrow.", "Avery will not deliver 12 files tomorrow.",
                       "Avery will deliver 17 files tomorrow.", "Avery will send 12 files tomorrow via example.com."] {
            XCTAssertNil(source.edit(in: input, proposal: change), change)
        }
    }

    func testRewriteTargetsOneSentenceAndPreservesNeighbors() throws {
        let text = "👋 Ready. Please send the invoice by July 7. Thank you!"
        let span = (text as NSString).range(of: "Please send the invoice by July 7.")
        let input = try field(text, at: span.location + 6)
        let source = try XCTUnwrap(RewriteSource(input, at: input.range.location))
        XCTAssertEqual(source.range, span)
        let proposal = "Could you please send the invoice by July 7?"
        let edit = try XCTUnwrap(source.edit(in: input, proposal: proposal))
        XCTAssertEqual(edit.result.value, "👋 Ready. " + proposal + " Thank you!")
        XCTAssertEqual(edit.result.range.location, span.location + proposal.utf16.count)
        XCTAssertNil(source.edit(in: try field("Different text."), proposal: proposal))
        for invalid in [source.text, "Could you please send the invoice by July 8?", "Please do not send the invoice by July 7.",
                        proposal + "\nExtra content", "I will send the report to you on July 7.", "Here's a rewrite: " + proposal] {
            XCTAssertNil(source.edit(in: input, proposal: invalid), invalid)
        }
        let earlier = try field(text, at: 0)
        XCTAssertEqual(source.edit(in: earlier, proposal: proposal)?.result.range, earlier.range)
        let end = try field(text + " ")
        XCTAssertEqual(RewriteSource(end, at: end.range.location)?.text, "Thank you!")
        for invalid in ["let value = 2", "See https://example.org", String(repeating: "long text ", count: 45)] {
            XCTAssertNil(RewriteSource(try field(invalid), at: 0))
        }
    }

    @MainActor func testReviewCommandsAreScopedToTheCurrentPage() {
        let choices = ReviewPanel.shortcuts(index: 0, total: 2, canProtect: false, choices: 2)
        XCTAssertEqual(choices[KeyBinding(keyCode: 48, flags: .maskAlternate)], .apply(1))
        XCTAssertNotNil(choices[KeyBinding(keyCode: 37, flags: [.maskControl, .maskAlternate])])
        let busy = ReviewPanel.shortcuts(index: 0, total: 1, canProtect: false, mode: .writing(.friendly))
        XCTAssertNil(busy[.tab])
        XCTAssertNil(busy[KeyBinding(keyCode: 36, modifiers: 0)])
        XCTAssertEqual(busy[.escape], .close)
        let ready = ReviewPanel.shortcuts(index: 0, total: 1, canProtect: false, mode: .preview(.friendly, "A new sentence."))
        XCTAssertEqual(ready[.tab], .applyRewrite)
        XCTAssertEqual(ready[.shiftTab], .rewrite(.professional))
    }

    func testReviewProtectsWordsAndCode() async throws {
        for text in ["Please use raycast for this task.", "I use KeyTypist and Raycast.", "I had had enough.", "Visit https://example.org/shouldof",
                     "let value = \"I should of left.\"", "The value is `should of` today.",
                     "Please run pnpm install.", "I need alot of help.", "I should of gone."] {
            let findings = await Proofreader.shared.check(try field(text), exceptions: ["alot", "should"])
            XCTAssertTrue(findings.isEmpty, text)
        }
    }

    @MainActor func testDelayedParagraphSelectionRequiresAnExactAcknowledgement() async throws {
        let input = try field("Please send me the slides. Please send me the report.")
        let source = try XCTUnwrap(RewriteSource(input, at: 0, wholeParagraph: true))
        let edit = try XCTUnwrap(source.edit(in: input, proposal: "Send me the slides. Send me the report."))
        let selected = try XCTUnwrap(PickerText(input.value, range: edit.range))

        // Each notification wakes a fresh read. An unrelated notification
        // can arrive before Chromium has published the selection.
        func confirms(_ snapshots: [PickerText?]) async -> Bool {
            let (events, continuation) = AsyncStream<Void>.makeStream()
            for _ in snapshots.dropFirst() { continuation.yield() }
            continuation.finish()
            var states = snapshots.makeIterator()
            return await edit.confirmSelection(changes: events) { states.next() ?? nil }
        }
        let ready = await confirms([selected])
        let delayed = await confirms([input, input, selected])
        let unchanged = await confirms([input])
        let lostFocus = await confirms([input, nil, selected])
        let moved = await confirms([input, try field(input.value, at: 2), selected])
        let changed = await confirms([input, try field("Other text."), selected])
        XCTAssertTrue(ready)
        XCTAssertTrue(delayed)
        XCTAssertFalse(unchanged)
        XCTAssertFalse(lostFocus)
        XCTAssertFalse(moved)
        XCTAssertFalse(changed)
    }

    func testCancelledSelectionRestoresOnlyTheOriginalOrRequestedRange() throws {
        let input = try field("Send the slides. Send the report.")
        let source = try XCTUnwrap(RewriteSource(input, at: 0, wholeParagraph: true))
        let edit = try XCTUnwrap(source.edit(in: input, proposal: "Send slides. Send reports."))
        XCTAssertTrue(edit.canRestoreSelection(input)) // Selection is queued in the renderer.
        XCTAssertTrue(edit.canRestoreSelection(try XCTUnwrap(PickerText(input.value, range: edit.range))))
        XCTAssertFalse(edit.canRestoreSelection(try field(input.value, at: 5)))
        XCTAssertFalse(edit.canRestoreSelection(try field("Send the slides. Send the charts.")))
        XCTAssertFalse(edit.canRestoreSelection(edit.result))
    }

    func testLateEditorPublicationNeverRestoresTheOldCaret() throws {
        let input = try field("Send it,please.")
        let issue = Finding(rule: "CommaFixes", category: "Punctuation", location: 7, length: 1,
                            original: ",", replacement: ", ", message: "")
        let edit = try XCTUnwrap(CheckedEdit(input: input, finding: issue))
        let pending = try XCTUnwrap(PickerText(input.value, range: issue.range))
        XCTAssertEqual(edit.readback(pending), .pending)
        XCTAssertEqual(edit.readback(try field("Send it, please.", at: 9)), .restoreCaret)
        XCTAssertEqual(edit.result.range.location, 16)
        XCTAssertEqual(edit.readback(try field("Send it, please.", at: 15)), .stale)
        XCTAssertEqual(edit.readback(try field("New text.")), .stale)
        XCTAssertEqual(edit.readback(edit.result), .accepted)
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
