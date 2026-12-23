import Foundation

/// Loads per-language SymSpell dictionaries (in the background) and offers
/// conservative autocorrections that preserve the original word's casing.
/// Only the languages actually used are indexed in memory (small LRU).
final class SpellChecker: @unchecked Sendable {
    static let shared = SpellChecker()

    /// Languages we ship a frequency dictionary for.
    static let supported: [String] = [
        "en", "es", "fr", "de", "it", "pt",       // Western
        "hi", "bn", "ta", "te", "ml", "ur",       // Indian
    ]
    static func displayName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code.uppercased()
    }

    private let queue = DispatchQueue(label: "app.tabtype.spell", qos: .utility)
    private var loaded: [String: SymSpell] = [:]       // language -> index
    private var lru: [String] = []                     // most-recent last
    /// Building an index takes seconds: it runs here, never on `queue`, so a
    /// check made meanwhile fails open instead of stalling a suggestion.
    private let loadQueue = DispatchQueue(label: "app.tabtype.spell.load", qos: .utility)
    private var loading = Set<String>()                // on `queue`
    private let maxLoaded = 2

    private init() {}

    /// Kick off a background index build for `language` (idempotent).
    func loadIfNeeded(language: String) {
        let lang = normalized(language)
        queue.async { [weak self] in _ = self?.ensureLoaded(lang) }
    }

    /// A dictionary neighbor is a candidate only. Check macOS and the editing
    /// policy after the background lookup, before applying it.
    @MainActor func correction(_ word: String, language: String,
                               native: @MainActor (String, String) -> NativeSpelling = NativeSpelling.check) async -> String? {
        guard Self.supported.contains(language), SpellingPolicy.eligible(word) else { return nil }
        let candidate: String? = await withCheckedContinuation { cont in
            queue.async { [weak self] in
                cont.resume(returning: self?.ensureLoaded(language)?.bestSuggestion(word, language: language))
            }
        }
        guard !Task.isCancelled, let candidate,
              SpellingPolicy.permits(word, fix: candidate, language: language,
                                     native: native(word, language)) else { return nil }
        return candidate
    }

    /// Whether `partial + fragment` is a known word or a prefix of one, for the given
    /// language. Falls open (true) if no dictionary is loaded/ready. Used as a
    /// mid-word sanity check on model suggestions — cheap, since it runs once per
    /// suggestion (not per keystroke).
    ///
    /// Also checks English as a second pass when the configured language rejects a
    /// fragment: `autocorrectLanguage` defaults from the system locale, which often
    /// doesn't match the language actually being typed (e.g. a non-English system
    /// locale with the user typing English) — without this, the guard would reject
    /// nearly everything typed in a different language than the configured one.
    func isPlausibleContinuation(partial: String, fragment: String, language: String) async -> Bool {
        let lang = normalized(language)
        if await checkPlausible(partial: partial, fragment: fragment, lang: lang) { return true }
        guard lang != "en" else { return false }
        return await checkPlausible(partial: partial, fragment: fragment, lang: "en")
    }

    /// A known word or prefix never blocks a prediction. For other tokens,
    /// require the same evidence as automatic correction, including macOS.
    @MainActor func isLikelyTypo(word: String, isPartial: Bool, language: String) async -> Bool {
        guard SpellingPolicy.eligible(word) else { return false }
        let lang = normalized(language)
        if !(await checkTypo(word: word, isPartial: isPartial, lang: lang)) { return false }
        if lang != "en", !(await checkTypo(word: word, isPartial: isPartial, lang: "en")) { return false }
        // A missing prefix alone is common with jargon and unfamiliar names.
        return await correction(word, language: language) != nil
    }

    /// Instant dictionary word completion for the partial word being typed —
    /// zero-latency mid-word ghosts while the LLM works on phrase continuations.
    /// Returns the FULL completed word (typed casing applied), or nil.
    func completion(for prefix: String, language: String) async -> String? {
        guard prefix.count >= 3, prefix.allSatisfy({ $0.isLetter }) else { return nil }
        let lang = normalized(language)
        if let word = await dictCompletion(prefix: prefix, lang: lang) { return word }
        guard lang != "en" else { return nil }
        return await dictCompletion(prefix: prefix, lang: "en")
    }

    @MainActor func repairedCompletions(for prefix: String, language: String) async -> [String] {
        guard language == "en", (5...14).contains(prefix.count) else { return [] }
        let matches: [String] = await withCheckedContinuation { cont in
            queue.async { [weak self] in
                cont.resume(returning: self?.ensureLoaded(language)?.repairedCompletions(prefix) ?? [])
            }
        }
        guard !matches.isEmpty, !Task.isCancelled else { return [] }
        switch NativeSpelling.check(prefix, language: language) {
        case .recognized, .unavailable: return []
        case .noCorrection, .proposed: return matches
        }
    }

    private func dictCompletion(prefix: String, lang: String) async -> String? {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self, let sym = self.ensureLoaded(lang), sym.isReady,
                      let word = sym.topCompletion(prefix: prefix) else {
                    cont.resume(returning: nil)
                    return
                }
                cont.resume(returning: Self.applyCase(of: prefix, to: word))
            }
        }
    }

    private func checkTypo(word: String, isPartial: Bool, lang: String) async -> Bool {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self, let sym = self.ensureLoaded(lang), sym.isReady else {
                    cont.resume(returning: false)   // fail open — no dictionary, don't block
                    return
                }
                if isPartial {
                    cont.resume(returning: !sym.isKnownOrPrefix(word.lowercased()))
                } else {
                    cont.resume(returning: sym.bestSuggestion(word, language: lang) != nil)
                }
            }
        }
    }

    private func checkPlausible(partial: String, fragment: String, lang: String) async -> Bool {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self, let sym = self.ensureLoaded(lang), sym.isReady else {
                    cont.resume(returning: true)   // fail open — no dictionary, don't block
                    return
                }
                cont.resume(returning: sym.isKnownOrPrefix(partial + fragment))
            }
        }
    }

    // MARK: - Private (all on `queue`)

    private func normalized(_ language: String) -> String {
        let code = language.lowercased()
        return Self.supported.contains(code) ? code : "en"
    }

    /// The language's index, or nil while it's built in the background.
    private func ensureLoaded(_ lang: String) -> SymSpell? {
        if let s = loaded[lang] {
            touch(lang)
            return s
        }
        guard !loading.contains(lang) else { return nil }
        loading.insert(lang)
        loadQueue.async { [weak self] in
            EnglishWords.prepare()
            let sym = Self.build(lang)
            self?.queue.async {
                self?.loading.remove(lang)
                if let sym { self?.store(lang, sym) }
            }
        }
        return nil
    }

    private static func build(_ lang: String) -> SymSpell? {
        let urls = [
            Bundle.module.url(forResource: "frequency_dictionary_\(lang)", withExtension: "txt"),
            Bundle.main.url(forResource: "frequency_dictionary_\(lang)", withExtension: "txt"),
        ]
        for case let url? in urls {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                let sym = SymSpell()
                sym.load(contents: text)
                Log.shared.info("SpellChecker ready [\(lang)]")
                return sym
            }
        }
        Log.shared.info("SpellChecker: dictionary not found for \(lang)")
        return nil
    }

    private func store(_ lang: String, _ sym: SymSpell) {
        loaded[lang] = sym
        touch(lang)
        while lru.count > maxLoaded {
            let evict = lru.removeFirst()
            loaded[evict] = nil
        }
    }

    private func touch(_ lang: String) {
        lru.removeAll { $0 == lang }
        lru.append(lang)
    }

    private static func applyCase(of original: String, to corrected: String) -> String {
        if original == original.uppercased() { return corrected.uppercased() }
        if let f = original.first, f.isUppercase { return corrected.capitalized }
        return corrected
    }
}
