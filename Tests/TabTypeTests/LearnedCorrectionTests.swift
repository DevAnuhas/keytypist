import XCTest
@testable import TabType

final class LearnedCorrectionTests: XCTestCase {
    private func field(_ text: String) -> PickerText {
        PickerText(text, range: NSRange(location: text.utf16.count, length: 0))!
    }

    @MainActor private func settings(_ body: (UserDefaults) throws -> Void) rethrows {
        let environment = ["KEYTYPIST_TEST_HOME": "/tmp/keytypist-learned-\(UUID())"]
        let defaults = AppPreferences.makeCurrent(environment: environment)
        let overrides = AppPolicyStore.userOverrides
        defer {
            defaults.removePersistentDomain(forName: AppPreferences.domain(environment: environment))
            AppPolicyStore.userOverrides = overrides
        }
        try body(defaults)
    }

    @MainActor func testLearningIsOptInReversibleAndLocal() throws {
        let fix = try XCTUnwrap(LearnedCorrection(original: "Donot", replacement: "Do not"))
        XCTAssertEqual(fix.original, "donot")
        XCTAssertEqual(fix.replacement, "do not")
        try settings { defaults in
            let settings = AppSettings(defaults: defaults)
            settings.approved(fix)
            XCTAssertTrue(settings.corrections.isEmpty, "Nothing is saved before opting in")

            // Consent to remember rejections never covered approvals.
            settings.learnRejections = true
            XCTAssertFalse(AppSettings(defaults: defaults).learnCorrections)
            settings.learnCorrections = true
            settings.rejected("donot")
            settings.approved(fix)
            XCTAssertNil(settings.rejections["donot"])
            XCTAssertTrue(settings.preferredCorrections.isEmpty, "One approval isn't a habit")
            let reopened = AppSettings(defaults: defaults)
            reopened.approved(fix)
            XCTAssertEqual(reopened.preferredCorrections, ["donot": "do not"])
            let snapshot = try JSONEncoder().encode(reopened.syncSnapshot)
            XCTAssertFalse(String(decoding: snapshot, as: UTF8.self).contains("donot"))

            let other = try XCTUnwrap(LearnedCorrection(original: "donot", replacement: "donut"))
            reopened.approved(other)
            XCTAssertTrue(reopened.preferredCorrections.isEmpty, "A new choice starts over")
            reopened.approved(fix)
            reopened.approved(fix)
            let revision = reopened.privacyRevision
            reopened.reversed("Donot")
            XCTAssertTrue(reopened.corrections.isEmpty)
            XCTAssertNotEqual(revision, reopened.privacyRevision, "Pending edits must not use it")

            reopened.approved(fix)
            reopened.learnCorrections = false
            XCTAssertTrue(AppSettings(defaults: defaults).corrections.isEmpty)
            reopened.learnCorrections = true
            XCTAssertTrue(reopened.corrections.isEmpty)
            reopened.approved(fix)
            reopened.rejected("teh")
            reopened.clearLearned()
            XCTAssertTrue(reopened.corrections.isEmpty && reopened.rejections.isEmpty)
            reopened.spellingExceptions = ["donot"]
            reopened.approved(fix)
            XCTAssertTrue(reopened.corrections.isEmpty)
        }
    }

    func testOnlyShortWordsCanBeSaved() {
        for (original, fix) in [("same", "same"), ("pin1234", "pin"), ("a@b.com", "ab"), ("a", "the"), (",", ", "),
                                ("one two three four", "one"), (String(repeating: "x", count: 41), "x y")] {
            XCTAssertNil(LearnedCorrection(original: original, replacement: fix), original)
        }
        XCTAssertEqual(LearnedCorrection(original: "Newyork", replacement: "New York")?.replacement, "New York")
    }

    @MainActor func testLearnedChoicesComeFirstAndNeverRewriteRealWords() async throws {
        let sentence = field("This is sufficient enough for now.")
        let usual = await Proofreader.shared.check(sentence, exceptions: [])
        XCTAssertEqual(usual.first?.choices, ["sufficient", "enough"])
        XCTAssertEqual(usual.first?.learnable(1)?.replacement, "enough")
        let learned = await Proofreader.shared.check(sentence, exceptions: [], learned: ["sufficient enough": "enough"])
        XCTAssertEqual(learned.first?.choices, ["enough", "sufficient"])

        let typo = field("Definatly send the file.")
        let quiet = await Proofreader.shared.check(typo, exceptions: [])
        XCTAssertTrue(quiet.isEmpty)
        let lower = field("I will definatly send the file.")
        let fixed = await Proofreader.shared.check(lower, exceptions: [], learned: ["definatly": "definitely"])
        XCTAssertEqual(fixed.map(\.replacement), ["definitely"])

        XCTAssertTrue(LearnedCorrection.replaces("definatly"))
        for word in ["login", "their", "setup", "Definatly"] { XCTAssertFalse(LearnedCorrection.replaces(word), word) }
        let real = await Proofreader.shared.check(field("Their login form is online."), exceptions: [],
                                                  learned: ["login": "log in", "their": "there"])
        XCTAssertTrue(real.isEmpty)
    }

    @MainActor func testGrammarWithOneAnswerIsNotSaved() async throws {
        let items = await Proofreader.shared.check(field("I should of sent the the file."), exceptions: [])
        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(items.allSatisfy { $0.learnable(0) == nil })
        let spacing = await Proofreader.shared.check(field("I donot agree."), exceptions: [])
        XCTAssertEqual(spacing.first?.learnable(0)?.replacement, "do not")
    }
}
