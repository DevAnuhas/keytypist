import AppKit
import XCTest
@testable import TabType

@MainActor
final class WordPickerTests: XCTestCase {
    private func field(_ text: String, _ selected: String? = nil) -> PickerText {
        let range = selected.map { (text as NSString).range(of: $0) }
            ?? NSRange(location: text.utf16.count, length: 0)
        return PickerText(text, range: range)!
    }

    func testSpaceIsPartOfInsertion() throws {
        let choice = try XCTUnwrap(field("Hello.").continuation(" World", space: false, punctuation: false))
        XCTAssertEqual(choice.title, "World")
        XCTAssertEqual(choice.insert, " World")
        for before in ["Hello ", "Hello. ", "Hello.  ", "Hello.\u{a0}"] {
            XCTAssertEqual(field(before).continuation(" World", space: false, punctuation: false)?.insert, "World")
        }
    }

    func testTitleAndEditAreDifferentMidWord() {
        let words = field("Hello wor")
        let choice = words.continuation("ld again", space: false, punctuation: false)
        XCTAssertEqual(choice?.title, "world")
        XCTAssertEqual(choice?.insert, "ld")
        XCTAssertEqual(words.continuation("k.", space: true, punctuation: false)?.insert, "k")
        XCTAssertEqual(words.continuation("k.", space: true, punctuation: true)?.insert, "k. ")
        XCTAssertNil(words.continuation("…", space: true, punctuation: true))
        XCTAssertNil(words.continuation("\nnext", space: false, punctuation: false))
    }

    func testExistingSuffixAndPunctuationSurvive() throws {
        for suffix in [", again", " today", "!", "\u{a0}there"] {
            let f = try XCTUnwrap(PickerText("Hello wor" + suffix, range: NSRange(location: 9, length: 0)))
            let word = try XCTUnwrap(f.continuation("ld", space: true, punctuation: false))
            XCTAssertEqual(f.applying(word.insert)?.value, "Hello world" + suffix)
        }
        let f = try XCTUnwrap(PickerText("Hello worlD", range: NSRange(location: 9, length: 0)))
        XCTAssertNil(f.continuation("ld", space: false, punctuation: false))
        let punctuated = try XCTUnwrap(PickerText("Hello wor, again", range: NSRange(location: 9, length: 0)))
        XCTAssertEqual(punctuated.continuation("ld,", space: true, punctuation: true)?.insert, "ld")
    }

    func testSelectionRangeAndUnicodeReadback() throws {
        let f = field("🐈 Quick, reply", "Quick, ")
        let word = try XCTUnwrap(f.replacement("fast"))
        XCTAssertEqual(word.insert, "Fast, ")
        XCTAssertNil(f.replacement("quick"))
        let result = try XCTUnwrap(f.applying(word.insert))
        XCTAssertEqual(result.value, "🐈 Fast, reply")
        XCTAssertEqual(result.range, NSRange(location: 9, length: 0))
        XCTAssertNil(PickerText("🐈", range: NSRange(location: 1, length: 0)))
        XCTAssertNil(PickerText("e\u{301}", range: NSRange(location: 0, length: 1)))
        XCTAssertNil(PickerText("hello", range: NSRange(location: NSNotFound, length: 2)))
        XCTAssertFalse(field("two words", "two words").canReplace(automatic: true))
        XCTAssertTrue(field("two words", "two words").canReplace(automatic: false))
        XCTAssertFalse(field("one two three four", "one two three four").canReplace(automatic: false))
        XCTAssertFalse(field("a\nb", "a\nb").canReplace(automatic: false))
        XCTAssertNotEqual(field("word word", "word"), PickerText("word word", range: NSRange(location: 5, length: 4)))
    }

    func testOnlyRegisteredHotkeysCanSelectAndLateChoicesKeepSlots() {
        _ = NSApplication.shared
        let picker = AlternativesController()
        var keys = Set<KeyBinding>()
        let unavailable = KeyBinding(keyCode: 19, modifiers: 0)
        picker.updateKeys = { requested in
            keys = requested.subtracting([unavailable])
            return keys
        }
        let one = WordChoice(title: "world", insert: "ld")
        let two = WordChoice(title: "work", insert: "k")
        picker.show([one, one], caretRect: nil)
        XCTAssertEqual(keys, [.escape, KeyBinding(keyCode: 18, modifiers: 0)])
        XCTAssertNil(picker.choice(code: 18, flags: [], hotKey: false))
        XCTAssertNil(picker.choice(code: 18, flags: .maskShift, hotKey: true))
        XCTAssertNil(picker.choice(code: 18, flags: .maskCommand, hotKey: true))
        picker.show([two, one], caretRect: nil)
        XCTAssertEqual(picker.choice(code: 18, flags: [], hotKey: true)?.word, one)
        XCTAssertNil(picker.choice(code: 19, flags: [], hotKey: true))
        XCTAssertNil(picker.choice(code: 20, flags: [], hotKey: true))
        XCTAssertEqual(picker.availableSlots, [0])
        picker.hide()
        XCTAssertTrue(keys.isEmpty)
        XCTAssertNil(picker.choice(code: 18, flags: [], hotKey: true))
    }

    func testReturnClosesChoicesAndRejectsPostSubmitResultsUntilNewInput() {
        _ = NSApplication.shared
        let picker = AlternativesController()
        var keys = Set<KeyBinding>()
        picker.updateKeys = { keys = $0; return $0 }
        let engine = Engine(alternatives: picker, accessibilityTrusted: { false })
        let word = WordChoice(title: "world", insert: "ld")
        let replacement = WordChoice(title: "fast", insert: "fast")

        for code: Int64 in [36, 76] {
            picker.show([word], caretRect: nil)
            XCTAssertTrue(picker.isActive)
            XCTAssertEqual(engine.handleControlKey(keyCode: code, flags: []), .passthrough)
            XCTAssertTrue(keys.isEmpty)
            XCTAssertFalse(picker.isActive)

            // A host can select its text as a side effect of submitting.
            picker.show([replacement], caretRect: nil)
            XCTAssertFalse(picker.isActive, "The host's selection must not reopen the picker")
            XCTAssertTrue(keys.isEmpty, "The next number belongs to the host")
            XCTAssertEqual(engine.handleControlKey(keyCode: 15, flags: []), .notControl)
            picker.show([word], caretRect: nil)
            XCTAssertTrue(picker.isActive, "Typing should re-enable suggestions immediately")
            picker.hide()
        }
    }

    func testReturnDuringLoadingAllowsAnImmediateExplicitRequest() {
        _ = NSApplication.shared
        let picker = AlternativesController()
        picker.updateKeys = { $0 }
        let engine = Engine(alternatives: picker, accessibilityTrusted: { false })
        let word = WordChoice(title: "world", insert: "ld")

        for flags: CGEventFlags in [[], .maskShift, .maskCommand] {
            XCTAssertEqual(engine.handleControlKey(keyCode: 36, flags: flags), .passthrough)
            picker.show([word], caretRect: nil)
            XCTAssertFalse(picker.isActive)
            XCTAssertEqual(engine.handleControlKey(keyCode: 49, flags: [.maskControl, .maskAlternate],
                                                   hotKey: true), .swallow)
            picker.show([word], caretRect: nil)
            XCTAssertTrue(picker.isActive)
            picker.hide()
        }
    }

    func testOnlyTheAlreadyConsumedDigitIsIgnored() {
        let press = PickerPress(binding: .init(keyCode: 18, modifiers: 0), handledAt: 500)
        XCTAssertTrue(press.covers(keyCode: 18, flags: [], timestamp: 495))
        XCTAssertFalse(press.covers(keyCode: 18, flags: [], timestamp: 501))
        XCTAssertFalse(press.covers(keyCode: 18, flags: .maskShift, timestamp: 495))
        XCTAssertFalse(press.covers(keyCode: 19, flags: [], timestamp: 495))
    }

    func testOnlyMatchingCaretContextCanProvideCandidates() {
        let word = field("Hello\u{a0}")
        XCTAssertTrue(word.matches(before: "Hello ", after: "", cap: 100))
        XCTAssertFalse(word.matches(before: "lo ", after: "", cap: 100))
        XCTAssertFalse(word.matches(before: "Hello ", after: "next", cap: 100))
        let moved = PickerText("Hello next", range: NSRange(location: 6, length: 0))!
        XCTAssertFalse(moved.matches(before: "Hello ", after: "", cap: 100))
        XCTAssertTrue(moved.matches(before: "lo ", after: "next", cap: 3))
        XCTAssertEqual(word.applying("world")?.value, "Hello\u{a0}world")
    }

    func testPauseIsMeasuredFromEdit() {
        XCTAssertEqual(PickerPause.remaining(delay: 1.5, elapsed: 0.25), 1.25)
        XCTAssertEqual(PickerPause.remaining(delay: 1.5, elapsed: 1.8), 0)
        XCTAssertTrue(PickerPause.eligible(before: "Hello ", suggestion: nil))
        XCTAssertTrue(PickerPause.eligible(before: "Hello. ", suggestion: nil))
        XCTAssertTrue(PickerPause.eligible(before: "Hello wor", suggestion: "ld"))
        XCTAssertFalse(PickerPause.eligible(before: "\n ", suggestion: nil))
        XCTAssertFalse(PickerPause.eligible(before: "https://example.com ", suggestion: nil))
    }
}
