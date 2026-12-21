import XCTest
@testable import TabType

final class DocumentReviewTests: XCTestCase {
    private func field(_ text: String) throws -> PickerText {
        try XCTUnwrap(PickerText(text, range: NSRange(location: text.utf16.count, length: 0)))
    }

    func testMatchDocumentRespectsTermsAndOffsets() async throws {
        let text = "👋 We use KeyTypist and prefer colour. It’s ready.\r\nWe use keytypist and prefer color. It's ready."
        let input = try field(text)
        XCTAssertTrue(DocumentReview.supports(input, reportedLength: text.utf16.count))
        XCTAssertFalse(DocumentReview.supports(input, reportedLength: text.count))
        XCTAssertFalse(DocumentReview.supports(input, reportedLength: nil))
        let review = await DocumentReview.scan(input, convention: .document, protected: []) { _ in [] }
        XCTAssertEqual(review.findings.map(\.replacement), ["KeyTypist", "colour", "’"])
        for issue in review.findings {
            XCTAssertNotNil(CheckedEdit(input: input, finding: issue))
        }
        let explicit = await DocumentReview.scan(input, convention: .american, protected: ["keytypist"]) { _ in [] }
        XCTAssertEqual(explicit.findings.map(\.replacement), ["color", "’"])
    }

    func testRecheckReusesOnlyUnchangedPassagesAndMovesDismissals() async throws {
        actor Counter {
            var count = 0
            func check() -> [Finding] { count += 1; return [] }
        }
        let counter = Counter()
        let input = try field("We prefer color.\nWe prefer color.\nWe prefer color.")
        var review = await DocumentReview.scan(input, convention: .british, protected: []) { _ in await counter.check() }
        XCTAssertEqual(review.findings.count, 3)
        let edit = try XCTUnwrap(CheckedEdit(input: input, finding: try XCTUnwrap(review.findings.first)))
        review.ignore(review.findings[1])
        review.adjust(after: edit)
        let updated = await DocumentReview.scan(edit.result, convention: .british, protected: [],
                                                previous: review) { _ in await counter.check() }
        let count = await counter.count
        XCTAssertEqual(count, 4)
        XCTAssertEqual(updated.findings.map(\.range), [(edit.result.value as NSString).range(of: "color", options: .backwards)])
    }

    func testConsistencyLeavesCodeLinksAndOrdinaryCapitalizationAlone() async throws {
        let input = try field("Color is nice. We prefer colour.\nVisit https://example.org/color or use " + "\u{60}color\u{60}." +
                              "\n~~~\nWe prefer color.\n~~~\nWe like color.")
        let review = await DocumentReview.scan(input, convention: .british, protected: []) { _ in [] }
        XCTAssertEqual(review.findings.map(\.range), [(input.value as NSString).range(of: "color", options: .backwards)])
    }

    func testLinkMustSurviveSelectionRewriteExactly() throws {
        let text = "Please send the file from https://example.org/report today."
        let input = try XCTUnwrap(PickerText(text, range: NSRange(location: 0, length: text.utf16.count)))
        let source = try XCTUnwrap(RewriteSource(input, at: 0))
        XCTAssertNotNil(source.edit(in: input, proposal: "Send the file from https://example.org/report today."))
        XCTAssertNil(source.edit(in: input, proposal: "Send the file from https://example.org/other today."))
        XCTAssertNil(source.edit(in: input, proposal: "Send the file today."))
    }

    @MainActor func testSelectionActionsAndWarnings() async throws {
        let text = "Please send the report."
        let input = try XCTUnwrap(PickerText(text, range: NSRange(location: 0, length: text.utf16.count)))
        let source = try XCTUnwrap(RewriteSource(input, at: 0))
        XCTAssertEqual(source.styles.map(source.label), ["Shorter", "Clearer", "Friendlier"])
        var warning: String?
        let proposal = await source.proposal(style: .friendly, flag: { warning = $0 }) { _ in "We will send the report." }
        XCTAssertNil(proposal)
        XCTAssertEqual(warning, "a commitment")
        let keys = ReviewPanel.shortcuts(index: 0, total: 0, canProtect: false, mode: .blocked(.friendly, "a commitment"), selection: true)
        XCTAssertNil(keys[.tab])
        XCTAssertEqual(keys[.shiftTab], .rewrite(.concise))
    }
}
