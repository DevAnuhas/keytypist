import XCTest
@testable import TabType

final class WritingGoalTests: XCTestCase {
    @MainActor func testAutomaticAndExplicitPrecedence() {
        var goals = WritingGoals()
        XCTAssertEqual(goals.resolve(app: "com.apple.MobileSMS", host: nil), .casual)
        XCTAssertEqual(goals.resolve(app: "com.apple.mail", host: nil), .professional)
        XCTAssertEqual(goals.resolve(app: "com.apple.Safari", host: "mail.google.com"), .professional)
        XCTAssertEqual(goals.resolve(app: "com.apple.Safari", host: "app.slack.com"), .casual)
        XCTAssertNil(goals.resolve(app: "com.apple.TextEdit", host: nil))
        goals.fallback = .technical
        goals.apps["com.apple.Safari"] = .casual
        goals.sites = ["example.org": .professional, "api.example.org": .technical]
        XCTAssertEqual(goals.resolve(app: "com.apple.mail", host: nil), .technical)
        XCTAssertEqual(goals.resolve(app: "com.apple.Safari", host: "notexample.org"), .casual)
        XCTAssertEqual(goals.resolve(app: "com.apple.Safari", host: "sub.example.org"), .professional)
        XCTAssertEqual(goals.resolve(app: "com.apple.Safari", host: "docs.API.example.org"), .technical)
        XCTAssertEqual(goals.resolve(app: "com.apple.Safari", host: "api.example.org.test"), .casual)
    }

    @MainActor func testExplicitChoicesStayLocalAndDoNotShadowExclusions() {
        let environment = ["KEYTYPIST_TEST_HOME": "/tmp/keytypist-goals-\(UUID())"]
        let defaults = AppPreferences.makeCurrent(environment: environment)
        let oldOverrides = AppPolicyStore.userOverrides
        let oldGoals = AppPolicyStore.writingGoals
        defer {
            defaults.removePersistentDomain(forName: AppPreferences.domain(environment: environment))
            AppPolicyStore.userOverrides = oldOverrides
            AppPolicyStore.writingGoals = oldGoals
        }
        let settings = AppSettings(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "writingGoals"))
        settings.appOverrides["domain:example.org"] = AppOverride(enabled: false, customInstructions: "Use plain language.")
        let revision = settings.privacyRevision
        let prior = settings.syncSnapshot
        settings.writingGoals.apps["org.example.writer"] = .casual
        settings.writingGoals.sites["docs.example.org"] = .technical
        XCTAssertNotEqual(revision, settings.privacyRevision)
        XCTAssertEqual(settings.syncSnapshot, prior)
        let reopened = AppSettings(defaults: defaults)
        XCTAssertEqual(reopened.writingGoals, settings.writingGoals)
        let policy = AppPolicyStore.policy(forBundleId: "org.example.writer", host: "docs.example.org")
        XCTAssertEqual(policy.writingGoal, .technical)
        XCTAssertFalse(policy.isEnabled)
        XCTAssertEqual(policy.customInstructions, "Use plain language.")
        reopened.writingGoals.sites.removeAll()
        XCTAssertEqual(AppPolicyStore.policy(forBundleId: "org.example.writer", host: "docs.example.org").writingGoal, .casual)
        XCTAssertFalse(AppPolicyStore.policy(forBundleId: "com.apple.Passwords").isEnabled)
    }

    func testDomainSavesOnlyTheHost() {
        XCTAssertEqual(WritingGoals.domain(" HTTPS://Docs.Example.org:8080/draft?tab=2#top "), "docs.example.org")
        XCTAssertEqual(WritingGoals.domain("docs.example.org"), "docs.example.org")
        for value in ["", "not a site", "https://", "*.example.org", ".example.org", "https://user@example.org",
                      "file:///a.txt", "com", "example..org", "example.org:abc"] {
            XCTAssertNil(WritingGoals.domain(value), value)
        }
    }

    func testChatStaysBriefAndProfessionalAddsOptionalAdvice() async throws {
        let input = try field("At this point in time, I should of sent the the report.")
        let casual = await Proofreader.shared.check(input, exceptions: [], goal: .casual)
        let work = await Proofreader.shared.check(input, exceptions: [], goal: .professional)
        let clarity = try XCTUnwrap(work.first { $0.replacement == "Now" })
        XCTAssertEqual(clarity.kind, .suggestion)
        XCTAssertFalse(casual.contains(clarity))
        XCTAssertTrue(work.contains { $0.original == "should of" })
        XCTAssertEqual(WritingGoal.professional.passive(work), work)
        XCTAssertEqual(WritingGoal.casual.passive(work).count, 1)
        XCTAssertTrue(WritingGoal.casual.passive([clarity]).isEmpty)
        XCTAssertEqual(WritingGoal.casual.wordLimit(10), 2)
        XCTAssertEqual(WritingGoal.casual.wordLimit(1), 1)
        XCTAssertEqual(WritingGoal.professional.wordLimit(4), 4)
    }

    private func field(_ text: String) throws -> PickerText {
        try XCTUnwrap(PickerText(text, range: NSRange(location: text.utf16.count, length: 0)))
    }

    func testTechnicalProtectsCommandsSelectionsAndIdentifiersButChecksProse() async throws {
        let preference = WritingRule(original: "loginStatus", preferred: "Login status", kind: .term)
        let input = try field("We should of checked loginStatus before deploying.")
        let findings = await Proofreader.shared.check(input, exceptions: [], preferences: [preference], goal: .technical)
        XCTAssertTrue(findings.contains { $0.original == "should of" })
        XCTAssertFalse(findings.contains { $0.original == "loginStatus" })
        XCTAssertNil(RewriteSource(input, at: 0, technical: true))
        for text in ["git commit -m 'I should of left.'", "pnpm install teh ", "Deploy using --no-check",
                     "Use my_variable", "Review loginStatus", "Use config.yaml", "Check HTTP",
                     "Please run git checkout teh ", "Use \u{60}some code\u{60}", "Try npm install teh "] {
            let protected = try field(text)
            XCTAssertTrue(TechnicalText.protected(protected), text)
        }
        let cmd = "git commit -m 'I should of left.'"
        let selection = try XCTUnwrap(PickerText(cmd, range: (cmd as NSString).range(of: "I should of left.")))
        XCTAssertNil(RewriteSource(selection, at: selection.range.location, technical: true))
        let command = await Proofreader.shared.check(try field(cmd), exceptions: [], goal: .technical)
        XCTAssertTrue(command.isEmpty)
        let inside = try field("~~~\nI should of left.")
        let fenced = await Proofreader.shared.check(inside, exceptions: [], goal: .technical)
        XCTAssertTrue(fenced.isEmpty)
        XCTAssertFalse(TechnicalText.protected(try field("We should of sent it.")))
    }

    func testTechnicalDocumentDoesNotRestyleCommandsOrFlagNames() async throws {
        let input = try field("We use loginStatus and prefer colour.\ngit checkout color\nPlease pass --color to the tool.\nWe prefer color.")
        let review = await DocumentReview.scan(input, convention: .british, protected: [], goal: .technical) { _ in [] }
        XCTAssertEqual(review.findings.map(\.location), [(input.value as NSString).range(of: "color", options: .backwards).location])
    }
}
