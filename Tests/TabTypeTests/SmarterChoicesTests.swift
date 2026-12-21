import XCTest
@testable import TabType

final class SmarterChoicesTests: XCTestCase {
    private func field(_ text: String, _ selection: String? = nil) -> PickerText {
        PickerText(text, range: selection.map { (text as NSString).range(of: $0) } ??
            NSRange(location: text.utf16.count, length: 0))!
    }

    func testWordSpacingWinsOverConflictingGrammar() async {
        for (sentence, before, after) in [
            ("👋 We need to setup the app.", "setup", "set up"),
            ("Login to the portal.", "Login", "Log in"),
            ("Please loginto the portal.", "loginto", "log in to"),
            ("Signup for a free trial.", "Signup", "Sign up"),
            ("Please login to your account.", "login", "log in"),
            ("You can signup for updates.", "signup", "sign up"),
            ("I donot agree.", "donot", "do not"),
            ("Please letme know.", "letme", "let me"),
            ("Enter your pass word here.", "pass word", "password"),
            ("Send your feed back today.", "feed back", "feedback")
        ] {
            let input = field(sentence)
            let edits = await Proofreader.shared.check(input, exceptions: [])
            XCTAssertEqual(edits.compactMap { CheckedEdit(input: input, finding: $0)?.result.value },
                           [sentence.replacingOccurrences(of: before, with: after)])
        }
    }

    func testProtectsValidCompoundsAndTechnicalTerms() async {
        for sentence in ["The login page has a setup guide.", "Our roadmap covers KeyTypist.",
                         "They feed back the results.", "Try the --login option with API_KEY.",
                         "The signup form is online.", "Please login to the portal.",
                         "Call login() or open https://example.org/letme now."] {
            let edits = await Proofreader.shared.check(field(sentence), exceptions: ["login"])
            XCTAssertTrue(edits.isEmpty, sentence)
        }
    }

    func testProtectedSelectionsStayQuietUnlessRequested() {
        for (text, token) in [("Use KeyTypist here", "KeyTypist"), ("Try ABCD now", "ABCD"),
                              ("Try user_login here", "login"), ("Open example.com", "example"),
                              ("Use \u{60}bank\u{60}", "bank"), ("Type hello", "ell")] {
            let input = field(text, token)
            XCTAssertFalse(input.canReplace(automatic: true))
            XCTAssertTrue(input.canReplace(automatic: false))
        }
        XCTAssertTrue(field("This is a fine day.", "fine ").canReplace(automatic: true))
    }

    func testLocalSensesUseBothSidesAndStayInSentence() {
        XCTAssertEqual(Synonyms.senses(word: "bank", left: "We sat by the river ", right: ".")?.first, "shore")
        XCTAssertEqual(Synonyms.senses(word: "bank", left: "The ", right: " approved the loan.")?.first, "lender")
        XCTAssertNil(Synonyms.senses(word: "bank", left: "I saw a river. The ", right: " was empty."))
        XCTAssertNil(Synonyms.senses(word: "bank", left: "The river ", right: " approved my loan."))
        XCTAssertEqual(Synonyms.senses(word: "light", left: "A ", right: " suitcase.")?.first, "lightweight")
    }

    func testGrammaticalFormAndDistinctChoices() {
        func options(_ text: String, _ word: String, _ candidates: [String]) -> [String] {
            Synonyms.filtered(candidates, in: field(text, word)).map(\.title)
        }
        XCTAssertEqual(options("We walked home.", "walked", ["walk", "stroll", "strolled", "strolled.", "walking"]), ["strolled"])
        XCTAssertEqual(options("They bought shoes.", "bought", ["buy", "purchased", "purchase"]), ["purchased"])
        XCTAssertEqual(options("These cars are fast.", "cars", ["vehicle", "vehicles", "Vans", "cars"]), ["vehicles", "vans"])
        XCTAssertEqual(options("He is writing a note.", "writing", ["wrote", "drafting", "drafts"]), ["drafting"])
        XCTAssertEqual(options("A QUICK reply.", "QUICK", ["fast", "FAST!", "prompt", "swift", "rapid"]), ["FAST", "PROMPT", "SWIFT"])
    }

    func testSingleDeletionIndexRetainsOnlyApprovedDistantSlips() {
        let sym = SymSpell()
        sym.load(contents: "tomorrow 300000\nwriting 200000\ncoffee 500000\nsample 800000")
        XCTAssertEqual(sym.bestSuggestion("tommorow", language: "en"), "tomorrow")
        XCTAssertNil(sym.bestSuggestion("tommorow", language: "fr"))
        XCTAssertEqual(sym.bestSuggestion("writign", language: "en"), "writing")
        XCTAssertEqual(sym.bestSuggestion("cofffee", language: "en"), "coffee")
        XCTAssertNil(sym.bestSuggestion("sxmplez", language: "en"))
        XCTAssertNil(sym.bestSuggestion("coffee", language: "en"))
    }

    func testPrefixRepairPreservesSuffixAndRequiresExactWord() throws {
        let sym = SymSpell()
        sym.load(contents: "received 2100000\nreceive 2000000\nreceipt 1500000\nreceiver 1400000\nreceiveable 500\nrecipe 100000\nquietly 800000\ndefiantly 400000")
        XCTAssertEqual(sym.repairedCompletions("recie"), ["receive", "receipt", "receiver"])
        XCTAssertEqual(sym.repairedCompletions("definat"), ["definitely"])
        XCTAssertEqual(sym.repairedCompletions("quieet"), ["quietly"])
        XCTAssertEqual(sym.repairedCompletions("reciev"), ["receive", "receiver"])
        for invalid in ["Recie", "rec", "recie7", "reCie", "recip", "wxyzq"] {
            XCTAssertTrue(sym.repairedCompletions(invalid).isEmpty)
        }
        let left = "📮 Please recie"
        let input = try XCTUnwrap(PickerText(left + ", thanks", range: NSRange(location: left.utf16.count, length: 0)))
        let choice = WordChoice(title: "receive", insert: "receive", replacingPrefix: "recie")
        let edit = try XCTUnwrap(choice.prefixEdit(in: input))
        XCTAssertEqual(edit.result.value, "📮 Please receive, thanks")
        XCTAssertEqual(edit.result.range.location, left.utf16.count + 2)
        XCTAssertNil(choice.prefixEdit(in: field("Please recia")))
        XCTAssertNil(choice.prefixEdit(in: field("ID_recie")))
        XCTAssertNil(choice.prefixEdit(in: PickerText("reciever", range: NSRange(location: 5, length: 0))!))
    }
}
