import CGrammar
import Foundation
import NaturalLanguage

enum Synonyms {
    // Resolve common ambiguous meanings only when a single sense has
    // evidence in this sentence. Otherwise defer to the local model.
    private struct Sense {
        let cues: Set<String>
        let words: [String]

        init(_ cues: String, _ words: String...) {
            self.cues = Set(cues.split(separator: " ").map(String.init))
            self.words = words
        }
    }

    private static let meanings: [String: [Sense]] = [
        "bank": [Sense("river lake stream creek water shore flood", "shore", "waterfront"),
                 Sense("loan loans mortgage credit lending lender", "lender", "financial institution"),
                 Sense("deposit savings deposits account branch", "financial institution")],
        "bright": [Sense("student students child mind kids pupil engineer", "clever", "intelligent"),
                   Sense("sun light lamp sky lights room screen", "brilliant", "radiant"),
                   Sense("future prospects outlook", "promising", "hopeful")],
        "light": [Sense("suitcase bag pack luggage backpack laptop jacket", "lightweight"),
                  Sense("lunch meal dinner breakfast snack", "small", "modest"),
                  Sense("rain breeze wind shower snow", "gentle", "slight")],
        "strong": [Sense("coffee tea flavor scent smell", "intense", "bold"),
                   Sense("argument evidence case reasons arguments", "compelling", "convincing"),
                   Sense("password encryption protection", "secure", "robust")],
        "sharp": [Sense("knife blade scissors razor", "keen", "razor-sharp"),
                  Sense("decline increase drop rise fall", "steep", "sudden"),
                  Sense("mind student wit", "quick", "keen")],
        "quick": [Sense("reply response responses turnaround", "prompt", "swift"),
                  Sense("look glance chat update note question", "brief", "short")],
        "heavy": [Sense("traffic demand use load", "high", "intense"),
                  Sense("rain snowfall snow", "intense", "torrential")],
        "close": [Sense("friend friends relationship ally allies", "dear", "trusted"),
                  Sense("door doors window windows gate", "shut")],
        "clear": [Sense("explanation instructions message directions", "straightforward", "unambiguous"),
                  Sense("sky skies weather", "cloudless", "sunny")],
    ]

    static func senses(word: String, left: String, right: String) -> [String]? {
        guard let senses = meanings[word.lowercased()] else { return nil }
        let stop: (Character) -> Bool = { ".!?;".contains($0) || $0.isNewline }
        let before = left.suffix(120).reversed().prefix { !stop($0) }.reversed()
        let after = right.prefix(120).prefix { !stop($0) }
        let context = String(before) + " " + after
        let tokens = Set(context.lowercased().split { !$0.isLetter }.map(String.init))
        let matches = senses.filter { !$0.cues.isDisjoint(with: tokens) }
        return matches.count == 1 ? matches[0].words : nil
    }

    /// Compare each candidate in the same sentence. The lemma is the base
    /// form, so irregular pairs like bought/buy don't need a suffix list.
    private struct Form: Equatable {
        let part: NLTag
        let inflection: String

        init?(_ word: String, lemma: String?, tag: NLTag) {
            guard [.verb, .noun, .adjective, .adverb].contains(tag) else { return nil }
            part = tag
            let inflected = lemma.map { $0 != word } ?? Self.dictionaryInflection(word, tag: tag)
            if !inflected { inflection = "base" }
            else if tag == .noun { inflection = "plural" }
            else if tag == .verb {
                if word.hasSuffix("ing") { inflection = "progressive" }
                else if word.hasSuffix("s") && word != "was" { inflection = "present" }
                else { inflection = "past" }
            } else { inflection = word.hasSuffix("est") ? "superlative" : "comparative" }
        }

        private static func dictionaryInflection(_ word: String, tag: NLTag) -> Bool {
            guard tag == .verb || tag == .noun else { return false }
            return Array(word.utf8).withUnsafeBufferPointer { kt_inflected($0.baseAddress, $0.count, tag == .verb) }
        }
    }

    static func filtered(_ candidates: [String], in input: PickerText) -> [WordChoice] {
        let (word, left, right) = input.replacementContext
        var start = String(left.suffix(160))
        var end = String(right.prefix(160))
        let languages = MixedText(start + word + end)
        var english = word.allSatisfy { $0.isASCII && $0.isLetter }
        if languages.mixed {
            // Judge tense and number inside the English part of the sentence.
            let place = NSRange(location: start.utf16.count, length: word.utf16.count)
            if let part = languages.passages.first(where: { NSIntersectionRange($0.range, place).length == place.length }),
               part.kind != .uncertain, let span = Range(part.range, in: start + word + end) {
                let line = start + word + end
                let middle = Range(place, in: line)!
                end = String(line[middle.upperBound..<span.upperBound])
                start = String(line[span.lowerBound..<middle.lowerBound])
            } else { english = false }
        } else {
            english = english && NLLanguageRecognizer.dominantLanguage(for: start + word + end) == .english
        }
        let otherScript = MixedText.hasOtherScript(word)
        let tagger = NLTagger(tagSchemes: [.lemma, .lexicalClass])
        func analyze(_ token: String) -> (Form?, String) {
            let key = token.lowercased()
            guard english else { return (nil, key) }
            let sentence = start + key + end
            tagger.string = sentence
            tagger.setLanguage(.english, range: sentence.startIndex..<sentence.endIndex)
            guard let tokenRange = Range(NSRange(location: start.utf16.count, length: key.utf16.count), in: sentence)
            else { return (nil, key) }
            let at = tokenRange.lowerBound
            guard let part = tagger.tag(at: at, unit: .word, scheme: .lexicalClass).0 else { return (nil, key) }
            let lemma = tagger.tag(at: at, unit: .word, scheme: .lemma).0?.rawValue.lowercased()
            return (Form(key, lemma: lemma, tag: part), lemma ?? key)
        }

        let (form, lemma) = analyze(word)
        var seen = Set([lemma])
        var result = [WordChoice]()
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isLetter || "-’'".contains($0) }),
                  !languages.mixed || MixedText.hasOtherScript(trimmed) == otherScript else { continue }
            let (other, root) = analyze(trimmed)
            guard form == nil || other == form, seen.insert(root).inserted,
                  let choice = input.replacement(english ? trimmed.lowercased() : trimmed) else { continue }
            result.append(choice)
            if result.count == 3 { break }
        }
        return result
    }
}
