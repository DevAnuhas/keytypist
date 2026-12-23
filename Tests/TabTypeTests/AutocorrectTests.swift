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
            let result = await checker.correction(word, language: "en")
            XCTAssertNil(result, word)
        }
        for (word, expected) in [("teh", "the"), ("recieve", "receive"), ("definately", "definitely"), ("adn", "and")] {
            let result = await checker.correction(word, language: "en",
                                                  native: { _, _ in .proposed(expected) })
            XCTAssertEqual(result, expected, word)
        }
    }

    func testUnknownIsNotEvidenceAndAppleCanVeto() {
        func allowed(_ word: String, _ fix: String, _ native: NativeSpelling) -> Bool {
            SpellingPolicy.permits(word, fix: fix, language: "en", native: native)
        }
        XCTAssertFalse(allowed("teh", "the", .recognized))
        XCTAssertFalse(allowed("teh", "the", .noCorrection))
        XCTAssertFalse(allowed("teh", "the", .proposed("ten")))
        XCTAssertFalse(allowed("teh", "the", .unavailable))
        XCTAssertFalse(allowed("openai", "open", .proposed("open")))
        XCTAssertFalse(allowed("canva", "canvas", .proposed("canvas")))
        XCTAssertFalse(allowed("figma", "sigma", .proposed("sigma")))
        XCTAssertFalse(allowed("raycast", "racist", .proposed("recast")))
        XCTAssertTrue(allowed("writign", "writing", .proposed("writing")))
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

    func testFieldDecidesTheWordAfterAClickOrAnApprovedEdit() {
        XCTAssertEqual(SpellingPolicy.typedToken(before: "Send teh ", keystrokes: "I agree.teh "), "teh")
        XCTAssertEqual(SpellingPolicy.typedToken(before: "Send teh\u{a0}", keystrokes: "helloteh "), "teh")
        XCTAssertNil(SpellingPolicy.typedToken(before: "foo.teh ", keystrokes: "teh "))
        XCTAssertNil(SpellingPolicy.typedToken(before: "Send teh ", keystrokes: "Send teh x "), "The field is behind")
        XCTAssertNil(SpellingPolicy.typedToken(before: "Send teh", keystrokes: "teh "))
        XCTAssertNil(SpellingPolicy.typedToken(before: "Send teh ", keystrokes: ""))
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

    @MainActor func testLegacySpellingModesBecomeOneToggleLocallyAndOverSync() throws {
        let domain = "dev.anuhas.keytypist.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let old = AppPolicyStore.userOverrides
        defer { defaults.removePersistentDomain(forName: domain); AppPolicyStore.userOverrides = old }

        let fresh = AppSettings(defaults: defaults)
        XCTAssertTrue(fresh.syncSnapshot.autocorrectEnabled)
        defaults.set(false, forKey: "autocorrectEnabled")
        XCTAssertFalse(AppSettings(defaults: defaults).syncSnapshot.autocorrectEnabled)

        fresh.autocorrectEnabled = false
        XCTAssertFalse(AppSettings(defaults: defaults).autocorrectEnabled)
        let peer = AppSettings(defaults: defaults)
        fresh.autocorrectEnabled = true
        peer.apply(fresh.syncSnapshot)
        XCTAssertTrue(peer.autocorrectEnabled)
        XCTAssertTrue(AppSettings(defaults: defaults).autocorrectEnabled)

        let app = "org.example.editor"
        let overrides = [app: AppOverride(autocorrectEnabled: true, customInstructions: "Keep it short"),
                         "org.example.plain": AppOverride(autocorrectEnabled: true),
                         "org.example.chat": AppOverride(autocorrectEnabled: false)]
        for mode in ["suggest", "off", "automatic"] {
            let enabled = mode == "automatic"
            defaults.set(mode, forKey: "autocorrectMode")
            defaults.set(enabled, forKey: "autocorrectEnabled")
            defaults.set(try JSONEncoder().encode(overrides), forKey: "appOverrides")
            let settings = AppSettings(defaults: defaults)
            XCTAssertNil(defaults.object(forKey: "autocorrectMode"))
            XCTAssertEqual(settings.syncSnapshot.autocorrectEnabled, enabled)
            // A per-app On in Suggest only never authorized automatic edits.
            XCTAssertEqual(settings.appOverrides[app]?.autocorrectEnabled, mode == "suggest" ? nil : true)
            XCTAssertEqual(settings.appOverrides["org.example.chat"]?.autocorrectEnabled, false)
            XCTAssertEqual(settings.appOverrides["org.example.plain"] == nil, mode == "suggest")
            XCTAssertEqual(AppSettings(defaults: defaults).appOverrides, settings.appOverrides)
            XCTAssertEqual(settings.appOverrides[app]?.customInstructions, "Keep it short")
            settings.spellingExceptions = ["specialword"]
            XCTAssertEqual(AppSettings(defaults: defaults).spellingExceptions, ["specialword"])
            let data = try JSONEncoder().encode(settings.syncSnapshot)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("specialword"))
            var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNil(payload["autocorrectMode"])
            payload["autocorrectMode"] = mode
            payload["appOverrides"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(overrides))
            let remote = try JSONDecoder().decode(SyncedSettings.self, from: JSONSerialization.data(withJSONObject: payload))
            fresh.appOverrides = overrides
            fresh.apply(remote)
            XCTAssertEqual(fresh.syncSnapshot.autocorrectEnabled, enabled)
            XCTAssertEqual(fresh.appOverrides, settings.appOverrides)
            XCTAssertTrue(fresh.spellingExceptions.isEmpty)
        }
    }
}
