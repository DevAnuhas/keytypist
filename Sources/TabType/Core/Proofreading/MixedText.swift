import Foundation
import NaturalLanguage

/// Common English words, from the bundled frequency list. A sentence made mostly
/// of words outside it is probably another language, whichever one that is.
enum EnglishWords {
    /// The rarest entries include names and words from many other languages.
    private static let limit = 40_000
    /// Few of these are foreign, apart from short words such as "de" and "con".
    private static let frequentLimit = 10_000
    private static let ranks: [String: Int] = {
        guard let url = Bundle.module.url(forResource: "frequency_dictionary_en", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var words = [String: Int](minimumCapacity: limit)
        for (rank, line) in text.utf8.split(separator: UInt8(ascii: "\n"), maxSplits: limit).prefix(limit).enumerated() {
            words[String(decoding: line.prefix { $0 != UInt8(ascii: " ") }, as: UTF8.self)] = rank
        }
        return words
    }()

    static let grammar: Set<String> = [
        "the", "a", "an", "to", "of", "is", "are", "was", "were", "be", "been", "am", "i", "you", "we", "they", "he", "she", "it",
        "my", "your", "our", "their", "his", "her", "this", "that", "these", "those", "and", "but", "or", "if", "when", "because",
        "have", "has", "had", "do", "does", "did", "will", "would", "can", "could", "should", "must", "might", "not", "for",
        "with", "from", "on", "in", "at", "by", "me", "us", "them", "there", "what", "who", "how", "so", "than", "before", "after"
    ]
    /// Mistakes we can fix, so they still count as English.
    private static let joined: Set<String> = ["alot", "donot", "letme", "loginto", "signup"]
    private static let endings: Set<String> = ["s", "t", "re", "ve", "ll", "d", "m"]

    /// Read the list early. It would otherwise load during the first review.
    static func prepare() { _ = ranks.count }

    private static func frequent(_ word: String) -> Bool { ranks[word].map { $0 < frequentLimit } ?? false }

    /// Two swapped letters, which autocorrect can also repair.
    private static func swapped(_ word: String) -> Bool {
        guard word.count >= 5 else { return false }
        var letters = Array(word)
        return (1..<letters.count).contains { index in
            guard letters[index] != letters[index - 1] else { return false }
            letters.swapAt(index, index - 1)
            defer { letters.swapAt(index, index - 1) }
            return frequent(String(letters))
        }
    }

    /// Short English messages often have no grammar words, and one typo is enough
    /// to make the system recognizer guess another language. Trust the longer
    /// words when nearly all of them are everyday English.
    static func vouches(for tokens: [String]) -> Bool {
        let long = tokens.map { $0.lowercased() }.filter { $0.count >= 4 }
        let known = long.filter { frequent($0) || SpellingPolicy.commonSlips[$0] != nil || swapped($0) }
        return known.count >= 2 && known.count * 10 >= long.count * 7
    }

    static func contains(_ word: some StringProtocol) -> Bool {
        let parts = word.lowercased().split(whereSeparator: { $0 == "'" || $0 == "’" })
        guard let first = parts.first.map(String.init) else { return false }
        if parts.count > 1 { return endings.contains(String(parts[parts.count - 1])) }
        return ranks.isEmpty || ranks[first] != nil || grammar.contains(first) || joined.contains(first) ||
            SpellingPolicy.commonSlips[first] != nil || swapped(first)
    }
}

/// Splits a paragraph that mixes English with another language into the parts we
/// can check. Grammar needs a whole English passage. A lone English word beside
/// another script only gets a spelling check. Leave anything uncertain alone.
struct MixedText {
    enum Kind { case english, words, uncertain }
    struct Passage: Equatable { let range: NSRange; let kind: Kind }

    let passages: [Passage]
    /// False for ordinary English, which skips all of this.
    let mixed: Bool

    /// A run of letters from any script but Latin, with its marks and joiners.
    private static let script = try! NSRegularExpression(
        pattern: #"[\p{L}--[\p{Latin}\p{Common}]][[\p{L}\p{M}\u200C\u200D]--[\p{Latin}]]*"#)
    private static let sentence = try! NSRegularExpression(
        pattern: #"[^.!?…。！？؟।۔]+(?:[.!?…](?!\s|$)[^.!?…。！？؟।۔]*)*[.!?…。！？؟।۔]*"#)
    private static let clause = try! NSRegularExpression(pattern: #"[^,;:()，、；：،]+"#)
    private static let word = try! NSRegularExpression(pattern: #"[\p{Latin}\p{M}]+(?:['’][\p{Latin}]+)*"#)

    static func hasOtherScript(_ text: String) -> Bool {
        script.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    private static func words(_ text: NSString, _ range: NSRange) -> [NSRange] {
        word.matches(in: text as String, range: range).map(\.range)
    }

    /// Capitals inside a sentence are usually names, which say nothing about the
    /// language around them.
    private static func judged(_ text: NSString, _ range: NSRange) -> [String] {
        words(text, range).enumerated().compactMap { index, span in
            let token = text.substring(with: span)
            guard token.count > 1, index == 0 || token.first?.isUppercase != true else { return nil }
            return token
        }
    }

    private static func likelyEnglish(_ text: String) -> Double {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: 3)[.english] ?? 0
    }

    private static func isForeign(_ text: NSString, _ range: NSRange) -> Bool {
        let tokens = judged(text, range)
        guard tokens.count >= 2 else { return false }
        let unknown = tokens.filter { !EnglishWords.contains($0) }.count
        if unknown * 2 >= tokens.count { return true }
        guard tokens.count >= 4 else { return false }
        let grammar = tokens.filter { EnglishWords.grammar.contains($0.lowercased()) }.count
        guard unknown * 4 >= tokens.count || grammar * 5 < tokens.count, !EnglishWords.vouches(for: tokens) else { return false }
        return likelyEnglish(text.substring(with: range)) < 0.5
    }

    init(_ text: String) {
        let source = text as NSString
        let full = NSRange(location: 0, length: source.length)
        let native = Self.script.matches(in: text, range: full).map(\.range)
        guard !native.isEmpty || Self.sentence.matches(in: text, range: full).contains(where: {
            Self.isForeign(source, $0.range)
        }) else {
            passages = [Passage(range: full, kind: .english)]
            mixed = false
            return
        }

        func classify(_ range: NSRange, divide: Bool) -> [Passage] {
            let count = Self.words(source, range).count
            guard count > 0 else { return [] }
            if Self.isForeign(source, range) {
                let parts = divide ? Self.clause.matches(in: text, range: range).map(\.range) : []
                return parts.count > 1 ? parts.flatMap { classify($0, divide: false) } : switches(range)
            }
            guard count >= 4 else { return [Passage(range: range, kind: .words)] }
            let english = Self.likelyEnglish(source.substring(with: range)) >= 0.5
            return [Passage(range: range, kind: english ? .english : .uncertain)]
        }

        /// People also change language halfway through a sentence. Pick out a run
        /// of five or more words only when it contains English grammar words.
        func switches(_ range: NSRange) -> [Passage] {
            var result = [Passage]()
            var start = range.location
            for run in Self.words(source, range).split(whereSeparator: { !EnglishWords.contains(source.substring(with: $0)) }) {
                guard run.count >= 5, let first = run.first, let last = run.last else { continue }
                let span = NSUnionRange(first, last)
                let known = run.filter { EnglishWords.grammar.contains(source.substring(with: $0).lowercased()) }.count
                guard known >= 2, known * 4 >= run.count, Self.likelyEnglish(source.substring(with: span)) >= 0.8 else { continue }
                if span.location > start {
                    result.append(Passage(range: NSRange(location: start, length: span.location - start), kind: .uncertain))
                }
                result.append(Passage(range: span, kind: .english))
                start = NSMaxRange(span)
            }
            if start < NSMaxRange(range) {
                result.append(Passage(range: NSRange(location: start, length: NSMaxRange(range) - start), kind: .uncertain))
            }
            return result
        }

        var spans = [NSRange]()
        var start = 0
        for run in native {
            spans.append(NSRange(location: start, length: run.location - start))
            start = NSMaxRange(run)
        }
        spans.append(NSRange(location: start, length: full.length - start))
        passages = spans.flatMap { span in
            Self.sentence.matches(in: text, range: span).flatMap { classify($0.range, divide: true) }
        }
        mixed = true
    }

    func kind(of range: NSRange) -> Kind? {
        passages.first { NSIntersectionRange($0.range, range).length == range.length }?.kind
    }

    /// Paragraph breaks stop a grammar rule from joining words on either side of
    /// another language. The length stays the same, so every range still fits.
    func english(in text: String) -> String {
        guard mixed else { return text }
        let result = NSMutableString(string: String(repeating: "\n", count: text.utf16.count))
        for passage in passages where passage.kind == .english {
            let value = (text as NSString).substring(with: passage.range)
            let indent = value.prefix { $0.isWhitespace }.utf16.count
            result.replaceCharacters(in: NSRange(location: passage.range.location + indent, length: passage.range.length - indent),
                                     with: String(value.dropFirst(indent)))
        }
        return result as String
    }

    /// Whether to leave the word at the end of `before` alone while typing. Judge
    /// only what comes before it, because the word itself may be misspelled.
    static func protects(_ word: String, before: String, partial: Bool = false) -> Bool {
        if !partial && knownSlip(word) { return false }
        let line = String(before.dropLast(word.count).suffix(300).reversed().prefix { !$0.isNewline }.reversed()) as NSString
        let full = NSRange(location: 0, length: line.length)
        guard let last = sentence.matches(in: line as String, range: full).last?.range,
              !(line.substring(with: last).last(where: { !$0.isWhitespace }).map { ".!?…。！？؟।۔".contains($0) } ?? false)
        else { return false }
        let part = clause.matches(in: line as String, range: last).last?.range ?? last
        let range = judged(line, part).count >= 3 ? part : last
        // Two or three words are too few to recognize a language, so one
        // unfamiliar word is enough to wait for the writer.
        let tokens = judged(line, range)
        if tokens.count <= 3 { return tokens.contains { !EnglishWords.contains($0) } }
        return isForeign(line, range)
    }

    /// Long slips on the fixed list aren't ordinary words elsewhere. Short ones could be.
    static func knownSlip(_ word: String) -> Bool {
        word.count >= 5 && SpellingPolicy.commonSlips[word] != nil
    }
}
