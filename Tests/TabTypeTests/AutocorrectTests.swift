import AppKit
import XCTest
@testable import TabType

final class AutocorrectTests: XCTestCase {
    @MainActor func testBundledEnglishDoesNotRewriteNames() async throws {
        let checker = SpellChecker.shared
        checker.loadIfNeeded(language: "en")
        for _ in 0..<300 {
            if await checker.completion(for: "unfortu", language: "en") != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let ready = await checker.completion(for: "unfortu", language: "en")
        XCTAssertNotNil(ready)
        for word in ["Figma", "Raycast", "Shopify", "OpenAI", "GitLab", "ChatGPT", "Vercel",
                     "Canva", "Supabase", "Ollama", "Xcode", "Airbnb", "Zapier", "Asana", "Jira",
                     "Trello", "KeyTypist", "Anne", "Amira", "API", "LLM", "MCP", "figma",
                     "openai", "raycast", "zapier", "kubectl", "pnpm", "webhook", "localhost",
                     "hola", "gracias", "merci", "bonjour", "café", "नमस्ते", "வணக்கம்", "ආයුබෝවන්"] {
            let result = await checker.correction(word, language: "en", mode: .automatic)
            XCTAssertNil(result, word)
        }
        for (word, expected) in [("teh", "the"), ("recieve", "receive"), ("definately", "definitely"), ("adn", "and")] {
            let result = await checker.correction(word, language: "en", mode: .automatic,
                                                  native: { _, _ in .proposed(expected) })
            XCTAssertEqual(result, expected, word)
        }
    }

    func testUnknownIsNotEvidenceAndAppleCanVeto() {
        func allowed(_ word: String, _ fix: String, _ native: NativeSpelling, _ mode: AutocorrectMode = .automatic) -> Bool {
            SpellingPolicy.permits(word, fix: fix, language: "en", native: native, mode: mode)
        }
        XCTAssertFalse(allowed("teh", "the", .recognized))
        XCTAssertFalse(allowed("teh", "the", .noCorrection))
        XCTAssertFalse(allowed("teh", "the", .proposed("ten")))
        XCTAssertFalse(allowed("teh", "the", .unavailable))
        XCTAssertTrue(allowed("teh", "the", .unavailable, .suggest))
        XCTAssertFalse(allowed("teh", "the", .proposed("the"), .off))
        XCTAssertFalse(allowed("openai", "open", .proposed("open")))
        XCTAssertFalse(allowed("canva", "canvas", .proposed("canvas")))
        XCTAssertFalse(allowed("figma", "sigma", .proposed("sigma")))
        XCTAssertFalse(allowed("raycast", "racist", .proposed("recast")))
        XCTAssertTrue(allowed("writign", "writing", .proposed("writing")))
        XCTAssertTrue(allowed("helppo", "helpo", .proposed("helpo"), .suggest))
        XCTAssertFalse(allowed("helppo", "helpo", .recognized, .suggest))
        XCTAssertFalse(allowed("helppo", "helpo", .proposed("helpo")))
    }

    func testOnlyProseAtAnActualBoundaryIsEligible() {
        for text in ["teh  ", "teh\n", "teh.", "me@teh ", "https://teh ", "foo.teh ", "a_teh ", "/teh ",
                     "#teh ", "Teh ", "TEH ", "tEh ", "teh1 ", "teh and teh ", "Teh, then teh "] {
            XCTAssertNil(SpellingPolicy.word(before: text), text)
        }
        XCTAssertEqual(SpellingPolicy.word(before: "please recieve "), "recieve")
        XCTAssertEqual(SpellingPolicy.word(before: "please recieve\u{a0}"), "recieve")
        XCTAssertFalse(Engine.partialMayBeTypo("openAI", context: "try openAI"))
        XCTAssertFalse(Engine.partialMayBeTypo("recie", context: "foo.recie"))
        XCTAssertTrue(SpellingPolicy.protected("recie", exceptions: ["recieve"], rejected: [], partial: true))
        XCTAssertTrue(SpellingPolicy.protected("recieve", exceptions: [], rejected: ["recieve"], partial: false))
        XCTAssertFalse(SpellingPolicy.protected("recie", exceptions: ["recieve"], rejected: [], partial: false))
    }

    func testReplacementAndUndoRequireExactInputAndCaret() throws {
        let original = try XCTUnwrap(PickerText("👋 teh ", range: NSRange(location: 7, length: 0)))
        let edit = try XCTUnwrap(SpellingEdit(input: original, word: "teh", fix: "the"))
        XCTAssertEqual(edit.range, NSRange(location: 3, length: 4))
        XCTAssertEqual(edit.result.value, "👋 the ")
        XCTAssertEqual(edit.result.range.location, 7)
        let afterDelete = try XCTUnwrap(PickerText("👋 the", range: NSRange(location: 6, length: 0)))
        XCTAssertEqual(edit.undo(afterDelete)?.result.value, "👋 teh")
        XCTAssertNil(edit.undo(original))
        XCTAssertTrue(edit.restoredByHost(original))
        XCTAssertTrue(edit.restoredByHost(try XCTUnwrap(PickerText(original.value, range: edit.range))))
        XCTAssertFalse(edit.restoredByHost(afterDelete))
        XCTAssertFalse(edit.restoredByHost(edit.result))
        XCTAssertNil(edit.undo(try XCTUnwrap(PickerText("👋 the", range: NSRange(location: 3, length: 3)))))
        XCTAssertNil(edit.undo(try XCTUnwrap(PickerText("other the", range: NSRange(location: 9, length: 0)))))
        XCTAssertNil(SpellingEdit(input: original, word: "eh", fix: "he"))
        XCTAssertNil(SpellingEdit(input: try XCTUnwrap(PickerText("teh xyz", range: NSRange(location: 4, length: 0))), word: "teh", fix: "the"))
    }

    func testNonbreakingSpaceAndDifferentLengthReadback() throws {
        let input = try XCTUnwrap(PickerText("untill\u{a0}", range: NSRange(location: 7, length: 0)))
        let edit = try XCTUnwrap(SpellingEdit(input: input, word: "untill", fix: "until"))
        XCTAssertEqual(edit.result.value, "until\u{a0}")
        XCTAssertEqual(edit.result.range.location, 6)
        let undo = try XCTUnwrap(edit.undo(try XCTUnwrap(PickerText("until", range: NSRange(location: 5, length: 0)))))
        XCTAssertEqual(undo.result.value, "untill")
        XCTAssertEqual(undo.result.range.location, 6)
        XCTAssertNil(SpellingEdit(input: input, word: "untill", fix: String(repeating: "a", count: 21)))
    }

    @MainActor func testModesMigrateAndExceptionsStayOnThisMac() throws {
        let domain = "dev.anuhas.keytypist.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let old = AppPolicyStore.userOverrides
        defer { defaults.removePersistentDomain(forName: domain); AppPolicyStore.userOverrides = old }
        XCTAssertEqual(AppSettings(defaults: defaults).autocorrectMode, .automatic)
        defaults.set(false, forKey: "autocorrectEnabled")
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.autocorrectMode, .off)
        XCTAssertEqual(settings.autocorrectMode.overridden(by: true), .automatic)
        settings.autocorrectMode = .suggest
        XCTAssertEqual(settings.autocorrectMode.overridden(by: false), .off)
        XCTAssertEqual(settings.autocorrectMode.overridden(by: true), .suggest)
        XCTAssertEqual(settings.autocorrectMode.overridden(by: nil), .suggest)
        settings.spellingExceptions = ["specialword"]
        let restored = AppSettings(defaults: defaults)
        XCTAssertEqual(restored.autocorrectMode, .suggest)
        XCTAssertEqual(restored.spellingExceptions, ["specialword"])
        let data = try JSONEncoder().encode(settings.syncSnapshot)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("specialword"))
        XCTAssertFalse(settings.syncSnapshot.autocorrectEnabled)
        restored.spellingExceptions = []
        restored.autocorrectMode = .off
        restored.apply(try JSONDecoder().decode(SyncedSettings.self, from: data))
        XCTAssertEqual(restored.autocorrectMode, .suggest)
        XCTAssertEqual(restored.spellingExceptions, [])
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "autocorrectMode")
        restored.apply(try JSONDecoder().decode(SyncedSettings.self, from: JSONSerialization.data(withJSONObject: legacy)))
        XCTAssertEqual(restored.autocorrectMode, .off)
    }
}
