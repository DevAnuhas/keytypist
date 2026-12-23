import XCTest
@testable import TabType

final class WritingQualityTests: XCTestCase {
    private func field(_ text: String) throws -> PickerText {
        try XCTUnwrap(PickerText(text, range: NSRange(location: text.utf16.count, length: 0)))
    }

    func testMixedParagraphKeepsExactRanges() async throws {
        let text = "👋 See https://example.org/alot or email alot@example.org. Use `let value = should of` here. I should of left."
        let input = try field(text)
        let issues = await Proofreader.shared.check(input, exceptions: [])
        let issue = try XCTUnwrap(issues.first { $0.original == "should of" })
        XCTAssertEqual(issue.range, (text as NSString).range(of: "should of", options: .backwards))
        XCTAssertTrue(issues.allSatisfy { $0.location >= (text as NSString).range(of: "I should").location })
        XCTAssertTrue(try XCTUnwrap(CheckedEdit(input: input, finding: issue)).result.value.hasSuffix("I should have left."))
        XCTAssertNil(RewriteSource(input, at: 5))
    }

    func testOrdinarySentencesStayQuiet() async throws {
        for sentence in ["I will get back to you tonight.", "They will show you photos of the house.",
                         "We bought some chillies and onions.", "We sat in the back seat.",
                         "I have had this bicycle since my school days.", "Does anyone want to come over?",
                         "Did somebody want the last slice?", "btw I'm gonna be late", "idk, lmk asap"] {
            let issues = await Proofreader.shared.check(try field(sentence), exceptions: [])
            XCTAssertTrue(issues.isEmpty, "\(sentence) \(issues)")
        }
        let input = try field("Wait there untill I call.")
        let issues = await Proofreader.shared.check(input, exceptions: [])
        XCTAssertEqual(issues.map(\.replacement), ["until"])
    }

    func testCasualWordsAreSpelledOutOnlyForWork() async throws {
        let work = await Proofreader.shared.check(try field("btw the report is ready"), exceptions: [], goal: .professional)
        XCTAssertEqual(work.map(\.replacement), ["by the way"])
        for (sentence, expected) in [("Everyone want to come.", "wants"), ("We are gonna to leave.", "going to"),
                                     ("I would like a other slice.", "another"), ("I have a lots of work.", "a lot")] {
            let issues = await Proofreader.shared.check(try field(sentence), exceptions: [])
            XCTAssertEqual(issues.map(\.replacement), [expected], sentence)
        }
    }

    func testContextAndToneAreReviewOnly() async throws {
        for (sentence, expected) in [("Their are two teams.", "There"), ("Your going to love it.", "You're"),
                                     ("This will effect your mood.", "affect"), ("Send it now!", "Please send"),
                                     ("I think maybe we can do it.", "I think"), ("Please find attached the report.", "I've attached")] {
            let issues = await Proofreader.shared.check(try field(sentence), exceptions: [])
            XCTAssertTrue(issues.contains { $0.replacement == expected }, sentence)
        }
    }

    func testOnlyAutomaticContinuationsCanSharePassiveUnderlines() throws {
        let text = "I should of left. "
        let caret = try field(text)
        let selected = try XCTUnwrap(PickerText(text, range: (text as NSString).range(of: "left")))
        XCTAssertTrue(ChoicePause.sharesUnderlines(for: caret, automatic: true))
        XCTAssertFalse(ChoicePause.sharesUnderlines(for: caret, automatic: false))
        XCTAssertFalse(ChoicePause.sharesUnderlines(for: selected, automatic: true))
    }

    func testBurstCoalescingAndQuietPeriod() {
        var pace = SuggestionTiming()
        pace.edit(gap: 0.06)
        XCTAssertFalse(pace.cancelSuperseded)
        pace.edit(gap: 0.07)
        XCTAssertTrue(pace.cancelSuperseded)
        XCTAssertGreaterThan(pace.delay, 0.07)
        pace.edit(gap: 0.4)
        XCTAssertEqual(pace.delay, 0.02)
        var pause = ChoicePause()
        XCTAssertTrue(pause.allows(at: 1, expanded: false))
        XCTAssertFalse(pause.allows(at: 1, expanded: true))
        pause.dismiss(at: 2)
        pause.dismiss(at: 5)
        XCTAssertFalse(pause.allows(at: 7, expanded: false))
        XCTAssertTrue(pause.allows(at: 50, expanded: false))
        let one = WordChoice(title: "world", insert: "ld")
        XCTAssertFalse(ChoicePause.useful([one, WordChoice(title: "World.", insert: "ld.")]))
        XCTAssertTrue(ChoicePause.useful([one, WordChoice(title: "work", insert: "k")]))
    }

    @MainActor func testParagraphPreviewValidatesEachSentenceAndOneEdit() async throws {
        let text = "Before.\nPlease send me the slides. Please do not move the call on July 7."
        let input = try field(text)
        let source = try XCTUnwrap(RewriteSource(input, at: input.range.location, wholeParagraph: true))
        let preview = await source.proposal(style: .friendly) { line in
            line.contains("slides") ? "Could you send me the slides?" : "Please move the call on July 8."
        }
        let safe = try XCTUnwrap(preview)
        XCTAssertEqual(safe, "Could you send me the slides? Please do not move the call on July 7.")
        let edit = try XCTUnwrap(source.edit(in: input, proposal: safe))
        XCTAssertEqual(edit.result.value, "Before.\n" + safe)
        XCTAssertEqual(edit.result.range.location, edit.result.value.utf16.count)
        XCTAssertNil(source.edit(in: input, proposal: safe.replacingOccurrences(of: "not ", with: "")))
        XCTAssertNil(source.edit(in: input, proposal: safe + " I hope you agree."))
        XCTAssertNil(RewriteSource(try field("Try this. Visit example.org."), at: 0, wholeParagraph: true))
    }

    @MainActor func testDictionaryConsentAndStatisticsStayLocalAndReset() async throws {
        let env = ["KEYTYPIST_TEST_HOME": "/tmp/keytypist-quality-\(UUID())"]
        let defaults = AppPreferences.makeCurrent(environment: env)
        let prior = AppPolicyStore.userOverrides
        defer {
            defaults.removePersistentDomain(forName: AppPreferences.domain(environment: env))
            AppPolicyStore.userOverrides = prior
        }
        defaults.set(true, forKey: "verboseLog")
        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.verboseLog)
        settings.rejected("recieve")
        XCTAssertTrue(settings.rejections.isEmpty)
        settings.learnRejections = true
        settings.rejected("recieve")
        XCTAssertFalse(settings.protectedWords.contains("recieve"))
        let restored = AppSettings(defaults: defaults)
        restored.rejected("recieve")
        XCTAssertTrue(restored.protectedWords.contains("recieve"))
        restored.learnRejections = false
        XCTAssertTrue(AppSettings(defaults: defaults).rejections.isEmpty)
        restored.writingRules = [
            WritingRule(original: "keytypist", preferred: "KeyTypist", kind: .term),
            WritingRule(original: "utilize", preferred: "use", kind: .style)
        ]
        let rules = AppSettings(defaults: defaults).writingRules
        let input = try field("Please utilize keytypist. Visit keytypist.org.")
        let findings = await Proofreader.shared.check(input, exceptions: [], preferences: rules)
        let personal = findings.filter { $0.rule == "Personal" }
        XCTAssertEqual(personal.map(\.replacement), ["use", "KeyTypist"])
        XCTAssertTrue(personal.allSatisfy { $0.kind == .suggestion })
        let stats = Statistics(defaults: defaults)
        stats.recordAccepted(wordCount: 1, characters: 4)
        stats.count(.automatic)
        stats.count(.undone)
        XCTAssertEqual(Statistics(defaults: defaults).total(.saved), 4)
        XCTAssertEqual(Statistics(defaults: defaults).total(.undone), 1)
        stats.reset()
        XCTAssertTrue(Statistics(defaults: defaults).activity.isEmpty)
    }
}
