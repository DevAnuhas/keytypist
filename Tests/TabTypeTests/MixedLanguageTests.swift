import XCTest
@testable import TabType

final class MixedLanguageTests: XCTestCase {
    private func field(_ text: String, at caret: Int? = nil) -> PickerText {
        PickerText(text, range: NSRange(location: caret ?? text.utf16.count, length: 0))!
    }

    private func dictionary() async throws {
        SpellChecker.shared.loadIfNeeded(language: "en")
        for _ in 0..<300 {
            if await SpellChecker.shared.completion(for: "unfortu", language: "en") != nil { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("The English dictionary did not load")
    }

    func testReviewsEnglishBesideAnotherLanguageWithExactRanges() async throws {
        for (before, after) in [("👋 Я уже еду. ", " Напиши мне."), ("मैं आ रहा हूँ। ", ""), ("", " ありがとう！"), ("أنا قادم. ", " شكرا"),
                                ("Mañana no puedo ir a la oficina. ", ""), ("", " Kannst du bitte morgen anrufen?"),
                                ("Bukas na lang tayo magkita, ", ""), ("Main kal nahi aa sakta. ", "")] {
            let input = field(before + "I should of sent the report." + after)
            let findings = await Proofreader.shared.check(input, exceptions: [])
            XCTAssertEqual(findings.compactMap { CheckedEdit(input: input, finding: $0)?.result.value },
                           [before + "I should have sent the report." + after])
        }
    }

    func testLeavesOtherLanguagesAndUncertainPassagesAlone() async throws {
        try await dictionary()
        for text in ["Я иду на meeting сегодня.", "この file を email で送ってください。", "I should мне of gone туда",
                     "Tengo un meeting con el equipo mañana.", "Kal office mein meeting hai yaar.", "Nasa office pa ako ngayon.",
                     "Ich habe das File schon hochgeladen.", "On se fait un call demain matin.", "Besok saya ada meeting di kantor.", "明日は行けない、sorry about that。",
                     "La casa de mi madre es muy grande.", "Das Wetter war gestern wirklich schlecht.", "Amara and Yuki will meet us in Lisbon on Friday."] {
            let findings = await Proofreader.shared.check(field(text), exceptions: [])
            XCTAssertTrue(findings.isEmpty, "\(text) \(findings)")
        }
    }

    func testFixesAnEnglishWordInsideAnotherScript() async throws {
        try await dictionary()
        let input = field("Я уже recieve этот файл.")
        let findings = await Proofreader.shared.check(input, exceptions: [])
        XCTAssertEqual(findings.compactMap { CheckedEdit(input: input, finding: $0)?.result.value }, ["Я уже receive этот файл."])
        let excluded = await Proofreader.shared.check(input, exceptions: ["recieve"])
        XCTAssertTrue(excluded.isEmpty)
    }

    func testOrdinaryEnglishIsNotTreatedAsMixed() {
        for text in ["Please send the invoice to Dilnoza before Friday.", "omg that was so good lol", "Running late, sorry!",
                     "I should of recieve the file.", "We need to letme know alot sooner.", "Thanks!",
                     "Please send teh invoice.", "Forgot laptop charger again.", "Update server befroe midnight."] {
            XCTAssertFalse(MixedText(text).mixed, text)
        }
    }

    func testShortEnglishWithoutGrammarWordsIsReviewed() async throws {
        try await dictionary()
        for (text, fixed) in [("Please send teh invoice.", "Please send the invoice."), ("Please send tihs file.", "Please send this file."),
                              ("let me ask teh team", "let me ask the team"),
                              ("Chị ơi, I should of saved you a seat.", "Chị ơi, I should have saved you a seat.")] {
            let input = field(text)
            let findings = await Proofreader.shared.check(input, exceptions: [])
            XCTAssertEqual(findings.compactMap { CheckedEdit(input: input, finding: $0)?.result.value }, [fixed])
        }
    }

    func testTypingFixesWaitBesideAnotherLanguage() {
        XCTAssertNil(field("Mañana recie").repairablePrefix)
        XCTAssertEqual(field("мне recie").repairablePrefix, "recie")
        XCTAssertEqual(field("Please recie").repairablePrefix, "recie")
        XCTAssertTrue(MixedText.protects("teh", before: "Mujhe teh"))
        XCTAssertTrue(MixedText.protects("teh", before: "Ich möchte morgen nicht teh"))
        XCTAssertFalse(MixedText.protects("tommorow", before: "Nos vemos tommorow"))
        XCTAssertFalse(MixedText.protects("teh", before: "Ich komme. Please send teh"))
        XCTAssertFalse(MixedText.protects("teh", before: "Please send teh"))
    }

    func testRewritesOnlyWholeEnglishSentences() throws {
        let text = "Я уже еду. Please send me the slides."
        let english = (text as NSString).range(of: "Please send me the slides.")
        XCTAssertEqual(RewriteSource(field(text), at: text.utf16.count)?.text, "Please send me the slides.")
        XCTAssertNil(RewriteSource(field(text), at: 0, wholeParagraph: true))
        XCTAssertNotNil(RewriteSource(try XCTUnwrap(PickerText(text, range: english)), at: english.location))
        let all = NSRange(location: 0, length: text.utf16.count)
        XCTAssertNil(RewriteSource(try XCTUnwrap(PickerText(text, range: all)), at: 0))
        XCTAssertNil(RewriteSource(field("Main kal office nahi aaunga."), at: 0))
    }

    func testSynonymsUseTheEnglishPartAndKeepTheScript() throws {
        func selected(_ text: String, _ word: String) throws -> PickerText {
            try XCTUnwrap(PickerText(text, range: (text as NSString).range(of: word)))
        }
        let input = try selected("Я уже еду. We walked home together.", "walked")
        XCTAssertEqual(Synonyms.filtered(["гуляли", "walk", "strolled"], in: input).map(\.title), ["strolled"])
        XCTAssertTrue(input.canReplace(automatic: true))
        // Selecting a word in another language works as it did before.
        XCTAssertTrue(try selected("Я купил дом", "купил").canReplace(automatic: true))
        XCTAssertTrue(try selected("una casa grande", "una").canReplace(automatic: true))
    }

    func testPersonalSpellingsAcceptJoiners() async throws {
        let rule = WritingRule(original: "mikhaham", preferred: "می\u{200C}خواهم", kind: .term)
        XCTAssertTrue(rule.valid)
        let input = field("من mikhaham بروم.")
        let findings = await Proofreader.shared.check(input, exceptions: [], preferences: [rule])
        XCTAssertEqual(findings.compactMap { CheckedEdit(input: input, finding: $0)?.result.value }, ["من می\u{200C}خواهم بروم."])
    }
}
