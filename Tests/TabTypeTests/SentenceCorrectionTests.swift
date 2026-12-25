import XCTest
@testable import TabType

final class SentenceCorrectionTests: XCTestCase {
    private func field(_ before: String, after: String = "") throws -> PickerText {
        try XCTUnwrap(PickerText(before + after, range: NSRange(location: before.utf16.count, length: 0)))
    }

    func testListSpacingBesideSlashSeparatedWords() async throws {
        let input = try field("The catalog lists lamps/chairs,etc.")
        let issues = await Proofreader.shared.check(input, exceptions: [])
        let item = try XCTUnwrap(issues.first { $0.category == "Punctuation" })
        XCTAssertEqual(CheckedEdit(input: input, finding: item)?.result.value, "The catalog lists lamps/chairs, etc.")
        for token in ["https://example.org/a/b,etc.", "src/assets/photos,etc.", "`lamps/chairs,etc.`"] {
            let protected = try field("Please keep " + token)
            let results = await Proofreader.shared.check(protected, exceptions: [])
            XCTAssertFalse(results.contains { $0.original == "," }, token)
        }
    }

    func testRunOnAndListSpacingShareOneSentenceEdit() async throws {
        let prefix = "👋 Ready. "
        let clause = "I compared the schedules but saw some differences between the paper and the digital calendar"
        let input = try field(prefix + clause + ", timeline doesn’t have dates/times,etc. ")
        let issues = await Proofreader.shared.check(input, exceptions: [])
        let preview = try XCTUnwrap(SentenceCorrection(input, findings: issues))
        let expected = clause + ". The timeline doesn’t have dates/times, etc."
        XCTAssertEqual(preview.text, expected)
        XCTAssertEqual(preview.edit.result, try field(prefix + expected + " "))
        XCTAssertEqual(preview.highlights.map { (preview.text as NSString).substring(with: $0) }, [". The timeline", ", "])
        let recheck = await Proofreader.shared.check(preview.edit.result, exceptions: [])
        XCTAssertNil(SentenceCorrection(preview.edit.result, findings: recheck))
    }

    func testRunOnRespectsProtectedWordsAndCode() async throws {
        let input = try field("We checked the report, sidebar doesn't show totals")
        let issues = await Proofreader.shared.check(input, exceptions: [])
        XCTAssertEqual(SentenceCorrection(input, findings: issues)?.text, "We checked the report. The sidebar doesn't show totals")
        let protected = await Proofreader.shared.check(input, exceptions: ["sidebar"])
        XCTAssertNil(SentenceCorrection(input, findings: protected))
        let code = try field("We checked the report, `sidebar` doesn't show totals")
        let masked = await Proofreader.shared.check(code, exceptions: [])
        XCTAssertNil(SentenceCorrection(code, findings: masked))
    }

    private func issue(_ original: String, _ replacement: String, in input: PickerText, category: String = "Grammar") -> Finding {
        let range = (input.value as NSString).range(of: original)
        return Finding(rule: "test", category: category, location: range.location, length: range.length,
                       original: original, replacement: replacement, message: "")
    }

    func testPauseWithoutPunctuationCombinesGrammarAndStyleInOneEdit() async throws {
        let input = try field("👋 Ready. I should of called in order to ask")
        let findings = await Proofreader.shared.check(input, exceptions: [], goal: .professional)
        let preview = try XCTUnwrap(SentenceCorrection(input, findings: findings))
        XCTAssertEqual(preview.text, "I should have called to ask")
        XCTAssertEqual(preview.issues.map(\.kind), [.correction, .suggestion])
        XCTAssertEqual(preview.highlights.map { (preview.text as NSString).substring(with: $0) }, ["should have", "to"])
        XCTAssertEqual(preview.edit.result, try field("👋 Ready. I should have called to ask"))
        XCTAssertEqual(preview.edit.readback(preview.edit.result), .accepted)
        XCTAssertEqual(preview.edit.readback(try field("An unrelated change")), .stale)
    }

    func testOnlyTheCurrentSentenceChangesAndCaretTracksEarlierEdits() throws {
        let prefix = "Earlier error.\n👋 Please wait.  "
        let input = try field(prefix + "We shoudl go", after: " to teh park. Another mistake.")
        let issues = [issue("error", "problem", in: input), issue("wait", "stay", in: input),
                      issue("teh", "the", in: input), issue("shoudl", "should", in: input),
                      issue("mistake", "issue", in: input)]
        let preview = try XCTUnwrap(SentenceCorrection(input, findings: issues))
        XCTAssertEqual(preview.text, "We should go to the park.")
        XCTAssertEqual(preview.edit.result, try field(prefix + "We should go", after: " to the park. Another mistake."))
        XCTAssertEqual(preview.issues.count, 2)
        let end = try field(prefix + "I should of gone!  ", after: "Keep this.")
        let correction = try XCTUnwrap(SentenceCorrection(end, findings: [issue("should of", "should have", in: end)]))
        XCTAssertEqual(correction.text, "I should have gone!")
        XCTAssertEqual(correction.edit.result, try field(prefix + "I should have gone!  ", after: "Keep this."))
        XCTAssertEqual((end.value as NSString).substring(with: correction.edit.range), "of")
    }

    func testOnlyTheExactInsertionEndpointCanRestoreTheCaret() throws {
        let input = try field("I should of sent teh invoice.")
        let preview = try XCTUnwrap(SentenceCorrection(input, findings: [
            issue("should of", "should have", in: input), issue("teh", "the", in: input)
        ]))
        XCTAssertEqual(preview.edit.readback(try field("I should have sent the", after: " invoice.")), .restoreCaret)
        XCTAssertEqual(preview.edit.readback(try field("I should have sent", after: " the invoice.")), .stale)
        XCTAssertEqual(preview.edit.readback(try field("I should have sent the", after: " receipt.")), .stale)
    }

    func testLastWordAndWordingOnlyCanTriggerAPreview() throws {
        let input = try field("This is sufficient enough")
        let style = issue("sufficient enough", "enough", in: input, category: "Redundancy")
        XCTAssertEqual(SentenceCorrection(input, findings: [style])?.text, "This is enough")
        let typo = try field("I can definately")
        XCTAssertEqual(SentenceCorrection(typo, findings: [issue("definately", "definitely", in: typo)])?.text, "I can definitely")
    }

    func testNoPreviewForCleanSelectedStaleOverlappingOrOversizeEdits() throws {
        let input = try field("I should of gone.")
        let fix = issue("should of", "should have", in: input)
        XCTAssertNil(SentenceCorrection(input, findings: []))
        XCTAssertNil(SentenceCorrection(try field("I should go now."), findings: [fix]))
        let selection = try XCTUnwrap(PickerText(input.value, range: fix.range))
        XCTAssertNil(SentenceCorrection(selection, findings: [fix]))
        XCTAssertNil(SentenceCorrection(input, findings: [fix, issue("of", "have", in: input)]))
        XCTAssertNil(SentenceCorrection(try field("I should of gone. All good."), findings: [fix]))
        let long = try field("I should of " + String(repeating: "gone ", count: 125))
        XCTAssertNil(SentenceCorrection(long, findings: [fix]))
    }

    @MainActor func testPreviewOnlyOwnsTabAndEscape() {
        XCTAssertEqual(ReviewPanel.sentenceKeys, [.tab: .applySentence, .escape: .close])
    }
}
