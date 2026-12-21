import AppKit
import CGrammar
import Foundation
import NaturalLanguage

struct Finding: Decodable, Equatable, Sendable {
    let rule: String
    let category: String
    var location: Int
    let length: Int
    let original: String
    let replacement: String
    let message: String
    var alternatives: [String] = []

    enum Kind { case correction, suggestion }

    var kind: Kind {
        switch category {
        case "Direct", "Uncertain", "Formal", "Terminology", "Redundancy", "Readability", "Style", "Enhancement": return .suggestion
        default: return .correction
        }
    }

    var choices: [String] { [replacement] + alternatives }

    var range: NSRange { NSRange(location: location, length: length) }
    var dismissalKey: Int {
        var hasher = Hasher()
        hasher.combine(rule)
        hasher.combine(original.lowercased())
        return hasher.finalize()
    }
    var exception: String? {
        let word = original.lowercased()
        return SpellingPolicy.eligible(word) ? word : nil
    }
    var label: String {
        if rule == "Personal" { return category }
        if rule == "Consistency" { return "Consistency" }
        if ["Direct", "Uncertain", "Formal"].contains(category) { return "Tone · " + category }
        if rule == "ModalOf" || rule == "LetsConfusion" { return "Grammar" }
        switch category {
        case "Redundancy": return "Conciseness"
        case "Readability", "Style": return "Clarity"
        case "Enhancement": return "Vocabulary"
        case "Agreement": return "Agreement"
        case "Punctuation": return "Punctuation"
        case "Spelling", "Typo": return "Spelling"
        case "Repetition": return "Repeated word"
        case "WordChoice", "Usage": return "Word choice"
        case "BoundaryError": return "Word spacing"
        default: return "Grammar"
        }
    }
}

/// The actor serializes the native checks off the main thread. No field contents
/// are saved between requests. Harper uses scalar offsets, converted in Rust.
actor Proofreader {
    static let shared = Proofreader()
    static let paragraphLimit = 1_200

    static func paragraph(_ input: PickerText) -> (text: String, offset: Int)? {
        guard input.selected.isEmpty else { return nil }
        let left = String(input.before.suffix(Self.paragraphLimit + 1).reversed().prefix { !$0.isNewline }.reversed())
        let right = input.after.prefix(Self.paragraphLimit + 1).prefix { !$0.isNewline }
        let paragraph = left + right
        let offset = input.range.location - left.utf16.count
        guard (3...Self.paragraphLimit).contains(paragraph.utf16.count), Self.isProse(paragraph) else { return nil }
        return (paragraph, offset)
    }

    func check(_ input: PickerText, exceptions: Set<String>, preferences: [WritingRule] = [],
               goal: WritingGoal? = nil) async -> [Finding] {
        guard !Task.isCancelled, let (paragraph, offset) = Self.paragraph(input) else { return [] }
        if goal == .technical, TechnicalText.isCommand(paragraph) || TechnicalText.inFence(input.before) { return [] }
        let prose = Prose(paragraph, technical: goal == .technical)
        let bytes = Array(prose.masked.utf8)
        guard let raw = bytes.withUnsafeBufferPointer({ kt_review($0.baseAddress, $0.count) }) else { return [] }
        defer { kt_free_review(raw) }
        guard !Task.isCancelled, let issues = try? JSONDecoder().decode(
            [Finding].self, from: Data(bytes: raw, count: strlen(raw))) else { return [] }

        var results = [Finding]()
        // Reserve spans for corrections before considering optional wording,
        // even when a longer style suggestion starts earlier in the text.
        let terms = Set(preferences.filter { $0.valid && $0.kind == .term }.flatMap(\.terms))
        let local = WritingRules.findings(in: prose.masked, preferences: preferences, goal: goal)
        for var issue in (local + issues).sorted(by: {
            if ($0.rule == "Personal") != ($1.rule == "Personal") { return $0.rule == "Personal" }
            if $0.kind != $1.kind { return $0.kind == .correction }
            return ($0.location, $0.length, $0.rule) < ($1.location, $1.length, $1.rule)
        }) {
            // A product roadmap is standard usage. Harper also treats the word
            // following "need to" as a noun even when we found a phrasal verb.
            guard !prose.overlaps(issue.range), issue.rule != "RoadMap" else { continue }
            if issue.rule == "NeedToNoun", local.contains(where: {
                $0.category == "BoundaryError" && $0.location == NSMaxRange(issue.range) + 1
            }) { continue }
            if issue.rule == "MissingTo", let span = Range(issue.range, in: paragraph),
               paragraph[span.upperBound...].drop(while: \.isWhitespace).first?.isUppercase == true { continue }
            issue.location += offset
            guard !Task.isCancelled, let span = Range(issue.range, in: input.value),
                  input.value[span] == issue.original,
                  !results.contains(where: { NSIntersectionRange($0.range, issue.range).length > 0 }),
                  !issue.original.split(whereSeparator: { !$0.isLetter }).contains(where: { exceptions.contains($0.lowercased()) }),
                  issue.rule == "Personal" || !terms.contains(issue.original.lowercased()),
                  issue.rule == "Personal" || !issue.original.contains(where: { $0.isNumber }),
                  issue.rule == "Personal" || !issue.original.split(separator: " ").contains(where: { $0.dropFirst().contains(where: { $0.isUppercase }) }),
                  CheckedEdit(input: input, finding: issue) != nil else { continue }
            if issue.rule != "Personal", let word = issue.exception, await MainActor.run(body: { NSSpellChecker.shared.hasLearnedWord(word) }) {
                continue
            }
            results.append(issue)
        }

        // Include a bounded number of high-confidence spelling fixes missed
        // during fast typing. A word under construction is never rewritten.
        var start = paragraph.startIndex
        var checked = 0
        for token in paragraph.split(whereSeparator: { !$0.isLetter }) {
            guard !Task.isCancelled, checked < 48 else { break }
            let word = String(token)
            let preceding = paragraph[start..<token.startIndex]
            start = token.endIndex
            guard SpellingPolicy.eligible(word), !exceptions.contains(word), !terms.contains(word),
                  preceding.last?.isWhitespace != false,
                  token.endIndex == paragraph.endIndex || paragraph[token.endIndex].isWhitespace ||
                  ".,;:!?".contains(paragraph[token.endIndex]) else { continue }
            let range = NSRange(token.startIndex..<token.endIndex, in: paragraph)
            guard !prose.overlaps(range) else { continue }
            let location = offset + range.location
            let absolute = NSRange(location: location, length: range.length)
            guard !results.contains(where: { NSIntersectionRange(absolute, $0.range).length > 0 }) else { continue }
            checked += 1
            guard let fix = await SpellChecker.shared.correction(word, language: "en") else { continue }
            let issue = Finding(rule: "LocalSpelling", category: "Spelling", location: location, length: range.length,
                                original: word, replacement: fix, message: "The local dictionary and macOS agree on this spelling.")
            if CheckedEdit(input: input, finding: issue) != nil { results.append(issue) }
        }
        return results.sorted { $0.location < $1.location }
    }

    private static func isProse(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains(where: { $0.isWhitespace }),
              !["/", "$", "#", ">", "func ", "let ", "var ", "const ", "import "].contains(where: trimmed.hasPrefix),
              !trimmed.hasPrefix("```") else { return false }
        let visible = NSMutableString(string: text)
        for range in Prose(text).ranges.reversed() { visible.replaceCharacters(in: range, with: " ") }
        let words = visible as String
        guard !words.contains(" = "), !words.contains(" => "), words.contains(where: \.isLetter),
              words.unicodeScalars.allSatisfy({ !$0.properties.isAlphabetic || $0.value <= 0x024F })
        else { return false }
        if words.split(whereSeparator: { $0.isWhitespace }).count >= 5,
           let language = NLLanguageRecognizer.dominantLanguage(for: words), language != .english { return false }
        return true
    }
}
