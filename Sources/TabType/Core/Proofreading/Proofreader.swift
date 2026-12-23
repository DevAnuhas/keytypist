import AppKit
import CGrammar
import Foundation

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
    /// Remember a choice between options, or the fix for a word that macOS
    /// doesn't know. A grammar rule with one answer has nothing to learn.
    @MainActor func learnable(_ option: Int) -> LearnedCorrection? {
        guard rule != "Personal", rule != "Consistency", choices.indices.contains(option),
              choices.count > 1 || LearnedCorrection.replaces(original.lowercased()) else { return nil }
        return LearnedCorrection(original: original, replacement: choices[option])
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
               goal: WritingGoal? = nil, learned: [String: String] = [:]) async -> [Finding] {
        guard !Task.isCancelled, let (paragraph, offset) = Self.paragraph(input) else { return [] }
        if goal == .technical, TechnicalText.isCommand(paragraph) || TechnicalText.inFence(input.before) { return [] }
        let prose = Prose(paragraph, technical: goal == .technical)
        let languages = MixedText(prose.masked)
        let english = languages.english(in: prose.masked)
        let bytes = Array(english.utf8)
        guard let raw = bytes.withUnsafeBufferPointer({ kt_review($0.baseAddress, $0.count) }) else { return [] }
        defer { kt_free_review(raw) }
        guard !Task.isCancelled, let issues = try? JSONDecoder().decode(
            [Finding].self, from: Data(bytes: raw, count: strlen(raw))) else { return [] }

        var results = [Finding]()
        // Reserve spans for corrections before considering optional wording,
        // even when a longer style suggestion starts earlier in the text.
        let terms = Set(preferences.filter { $0.valid && $0.kind == .term }.flatMap(\.terms))
        let local = WritingRules.personal(in: prose.masked, preferences) + WritingRules.findings(in: english, goal: goal)
        for var issue in (local + issues).sorted(by: {
            if ($0.rule == "Personal") != ($1.rule == "Personal") { return $0.rule == "Personal" }
            if $0.kind != $1.kind { return $0.kind == .correction }
            return ($0.location, $0.length, $0.rule) < ($1.location, $1.length, $1.rule)
        }) {
            // Harper also treats the word following "need to" as a noun even
            // when we found a phrasal verb.
            guard !prose.overlaps(issue.range), !WritingRules.misread(issue, in: english, goal: goal) else { continue }
            if let slip = SpellingPolicy.commonSlips[issue.original.lowercased()] {
                issue = Finding(rule: "LocalSpelling", category: "Spelling", location: issue.location, length: issue.length,
                                original: issue.original, replacement: LearnedCorrection.cased(slip, like: issue.original),
                                message: "This is a common misspelling.")
            }
            // After another language, "otherwise" may not start a sentence, and
            // a full-width comma belongs to the text beside the English.
            if languages.mixed, issue.rule == "DiscourseMarkers" || issue.original.contains(where: { "、，".contains($0) }) { continue }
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
            results.append(await preferred(issue, learned: learned))
        }

        // Include a bounded number of high-confidence spelling fixes missed
        // during fast typing. A word under construction is never rewritten.
        var start = paragraph.startIndex
        var checked = 0
        for token in paragraph.split(whereSeparator: { !$0.isLetter }) {
            guard !Task.isCancelled, checked < 48 else { break }
            // A capital could be a name, so only known slips count at the start
            // of a sentence. Typing never changes a capitalized word.
            let original = String(token)
            let word = MixedText.knownSlip(original.lowercased()) && original.dropFirst().allSatisfy(\.isLowercase)
                ? original.lowercased() : original
            let preceding = paragraph[start..<token.startIndex]
            start = token.endIndex
            guard SpellingPolicy.eligible(word), word.unicodeScalars.allSatisfy({ $0.value <= 0x024F }),
                  !exceptions.contains(word), !terms.contains(word),
                  preceding.last?.isWhitespace != false,
                  token.endIndex == paragraph.endIndex || paragraph[token.endIndex].isWhitespace ||
                  ".,;:!?".contains(paragraph[token.endIndex]) else { continue }
            let range = NSRange(token.startIndex..<token.endIndex, in: paragraph)
            guard !prose.overlaps(range) else { continue }
            let location = offset + range.location
            let absolute = NSRange(location: location, length: range.length)
            guard !results.contains(where: { NSIntersectionRange(absolute, $0.range).length > 0 }) else { continue }
            if languages.mixed {
                guard languages.kind(of: range) != .uncertain || MixedText.knownSlip(word) else { continue }
            }
            checked += 1
            let issue: Finding
            if let fix = learned[word], await LearnedCorrection.replaces(word) {
                issue = Finding(rule: "Learned", category: "Spelling", location: location, length: range.length,
                                original: original, replacement: LearnedCorrection.cased(fix, like: original),
                                message: "You approved this correction before.")
            } else {
                guard let fix = await SpellChecker.shared.correction(word, language: "en") else { continue }
                issue = Finding(rule: "LocalSpelling", category: "Spelling", location: location, length: range.length,
                                original: original, replacement: LearnedCorrection.cased(fix, like: original),
                                message: "The local dictionary and macOS agree on this spelling.")
            }
            if CheckedEdit(input: input, finding: issue) != nil { results.append(issue) }
        }
        return results.sorted { $0.location < $1.location }
    }

    /// Put an approved choice first when this rule already offers it. A learned
    /// word never replaces the options for a phrase it wasn't approved for.
    private func preferred(_ issue: Finding, learned: [String: String]) async -> Finding {
        guard issue.rule != "Personal", let choice = learned[issue.original.lowercased()] else { return issue }
        let fix = LearnedCorrection.cased(choice, like: issue.original)
        let known = issue.choices.contains { $0.trimmingCharacters(in: .whitespaces) == fix }
        guard issue.replacement != fix else { return issue }
        if !known { guard await LearnedCorrection.replaces(issue.original.lowercased()) else { return issue } }
        let others = issue.choices.filter { $0.trimmingCharacters(in: .whitespaces) != fix }
        return Finding(rule: issue.rule, category: issue.category, location: issue.location, length: issue.length,
                       original: issue.original, replacement: fix, message: issue.message,
                       alternatives: Array(others.prefix(2)))
    }

    private static func isProse(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains(where: { $0.isWhitespace }),
              !["/", "$", "#", ">", "func ", "var ", "const ", "import "].contains(where: trimmed.hasPrefix),
              !trimmed.hasPrefix("```") else { return false }
        let visible = NSMutableString(string: text)
        for range in Prose(text).ranges.reversed() { visible.replaceCharacters(in: range, with: " ") }
        let words = visible as String
        guard !words.contains(" = "), !words.contains(" => "), words.contains(where: \.isLetter) else { return false }
        let languages = MixedText(words)
        return !languages.mixed || !languages.passages.isEmpty
    }
}
