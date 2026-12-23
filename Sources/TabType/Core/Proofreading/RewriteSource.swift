import Foundation
import NaturalLanguage
import TabTypeKit

/// A selection or paragraph uses one verified edit for the entire result.
/// Process each sentence separately, preserving all whitespace between them.
struct RewriteSource {
    static let limit = 600
    let wholeParagraph: Bool
    let selection: Bool
    var styles: [RewriteStyle] {
        selection ? [.concise, .clear, .friendly] : [.concise, .friendly, .professional]
    }

    func label(_ style: RewriteStyle) -> String {
        guard selection else { return style.rawValue }
        switch style {
        case .concise: return "Shorter"
        case .clear: return "Clearer"
        case .friendly: return "Friendlier"
        case .professional: return style.rawValue
        }
    }
    let parts: [NSRange]
    let text: String
    let range: NSRange

    init?(_ input: PickerText, at location: Int, wholeParagraph: Bool = false, technical: Bool = false) {
        if technical && TechnicalText.protected(input) { return nil }
        selection = !input.selected.isEmpty
        if selection {
            guard !wholeParagraph, input.range.length <= Self.limit,
                  !technical || TechnicalText.tokens(in: input.selected).isEmpty,
                  Self.protectedSpans(input.selected).allSatisfy({ token in
                      token.hasPrefix("https://") || token.hasPrefix("http://") || token.hasPrefix("www.")
                  }),
                  input.selected.split(whereSeparator: \.isWhitespace).count >= 2 else { return nil }
            let pieces = Self.sentences(input.selected)
            guard (1...5).contains(pieces.count), pieces.allSatisfy({ part in
                let sentence = (input.selected as NSString).substring(with: part)
                return part.length <= RewriteStyle.sentenceLimit && !sentence.contains(where: \.isNewline) &&
                    !MixedText(sentence).mixed &&
                    PickerText(sentence, range: NSRange(location: 0, length: 0)).flatMap(Proofreader.paragraph) != nil
            }) else { return nil }
            text = input.selected
            parts = pieces
            range = input.range
            self.wholeParagraph = false
            return
        }
        guard let (paragraph, offset) = Proofreader.paragraph(input),
              (offset...offset + paragraph.utf16.count).contains(location) else { return nil }
        let all = Self.sentences(paragraph)
        guard let selected = all.last(where: { $0.location <= location - offset }) ?? all.first else { return nil }
        let spans = wholeParagraph ? all : [selected]
        guard !wholeParagraph || (2...5).contains(spans.count),
              let first = spans.first, let last = spans.last else { return nil }
        let combined = NSUnionRange(first, last)
        guard combined.length <= Self.limit, !Prose(paragraph, technical: technical).overlaps(combined),
              spans.allSatisfy({ $0.length <= RewriteStyle.sentenceLimit }) else { return nil }
        text = (paragraph as NSString).substring(with: combined)
        // The local model can translate or drop words it doesn't expect.
        guard text.contains(where: \.isLetter), text.split(whereSeparator: \.isWhitespace).count >= 2,
              !MixedText(text).mixed else { return nil }
        range = NSRange(location: offset + combined.location, length: combined.length)
        parts = spans.map { NSRange(location: $0.location - first.location, length: $0.length) }
        self.wholeParagraph = wholeParagraph
    }

    private static func sentences(_ value: String) -> [NSRange] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = value
        return tokenizer.tokens(for: value.startIndex..<value.endIndex).compactMap { span in
            let sentence = value[span]
            guard let first = sentence.firstIndex(where: { !$0.isWhitespace }),
                  let last = sentence.lastIndex(where: { !$0.isWhitespace }) else { return nil }
            return NSRange(first..<value.index(after: last), in: value)
        }
    }

    @MainActor func proposal(style: RewriteStyle, flag: (String) -> Void = { _ in }, generate: (String) async -> String?) async -> String? {
        var changes: [(NSRange, String)] = []
        for part in parts {
            guard !Task.isCancelled else { return nil }
            let sentence = (text as NSString).substring(with: part)
            guard sentence.split(whereSeparator: \.isWhitespace).count >= 2,
                  let result = await generate(sentence), result != sentence else { continue }
            if let risk = Self.risk(sentence, result) {
                flag(risk)
                if selection { return nil }
                continue
            }
            guard style != .concise || result.count < sentence.count,
                  Self.valid(sentence, result) else { continue }
            changes.append((part, result))
        }
        guard !Task.isCancelled, !changes.isEmpty else { return nil }
        let output = NSMutableString(string: text)
        for (part, change) in changes.reversed() { output.replaceCharacters(in: part, with: change) }
        return output as String
    }

    // A preview still needs human review. Reject obvious factual changes,
    // prompt echoes, unchanged suggestions and incomplete generations.
    func edit(in input: PickerText, proposal: String) -> CheckedEdit? {
        guard selection ? input.range == range : input.selected.isEmpty, let span = Range(range, in: input.value),
              input.value[span].utf16.elementsEqual(text.utf16), text != proposal,
              proposal.utf16.count <= Self.limit else { return nil }
        let revised = Self.sentences(proposal)
        guard revised.count == parts.count else { return nil }
        let expected = NSMutableString(string: text)
        for (source, result) in zip(parts, revised).reversed() {
            let old = (text as NSString).substring(with: source)
            let new = (proposal as NSString).substring(with: result)
            guard old == new || Self.valid(old, new) else { return nil }
            expected.replaceCharacters(in: source, with: new)
        }
        guard expected as String == proposal else { return nil }
        let value = input.value.replacingCharacters(in: span, with: proposal)
        let caret = input.range.location
        let position: Int
        if selection { position = range.location + proposal.utf16.count }
        else if caret <= range.location { position = caret }
        else if caret >= NSMaxRange(range) { position = caret + proposal.utf16.count - range.length }
        else { position = range.location + proposal.utf16.count }
        guard let result = PickerText(value, range: NSRange(location: position, length: 0)) else { return nil }
        return CheckedEdit(input: input, range: range, replacement: proposal, result: result)
    }

    private static func valid(_ text: String, _ proposal: String) -> Bool {
        guard (2...RewriteStyle.sentenceLimit).contains(proposal.utf16.count),
              !proposal.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !proposal.contains(where: { "<>{}[]|`".contains($0) }),
              proposal.last.map({ ".!?".contains($0) }) == true,
              !proposal.contains(":") || text.contains(":"),
              Self.risk(text, proposal) == nil else { return false }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = proposal
        guard tokenizer.tokens(for: proposal.startIndex..<proposal.endIndex).count == 1 else { return false }
        let words = text.split(whereSeparator: { !$0.isLetter })
        let revised = Set(proposal.split(whereSeparator: { !$0.isLetter }))
        let anchors = Set(words.filter { $0.count >= 3 }.map { $0.lowercased() })
        let normalized = Set(revised.map { $0.lowercased() })
        guard !anchors.isDisjoint(with: normalized),
              !normalized.contains("i") || words.contains("I"),
              !normalized.contains("we") || words.contains(where: { $0.lowercased() == "we" })
        else { return false }
        return true
    }

    private static let protectedFacts: [(String, NSRegularExpression)] = [
        ("a number", #"\p{N}+(?:[.,:/-]\p{N}+)*%?"#),
        ("a deadline", #"(?i)\b(?:in|within|for|over|under|at|by|after|before)\s+(?=\d)|\b(?:hours?|days?|weeks?|months?|years?|minutes?)\b"#),
        ("a date", #"(?i)\b(?:yesterday|today|tomorrow|tonight|monday|tuesday|wednesday|thursday|friday|saturday|sunday|january|february|march|april|may|june|july|august|september|october|november|december|next|last|before|after|until|by|am|pm)\b"#),
        ("a negation", #"(?i)\b(?:not|no|never|cannot|without|none|nothing|neither|nor|nobody|hardly)\b|n['’]t\b"#),
        ("a commitment", #"(?i)\b(?:can|could)\b(?!\s+(?:we|you|i)\b)"#),
        ("a commitment", #"(?i)\b(?:will|shall|must|might|would|should|won|promise[ds]?|guarantee[ds]?|agree[ds]?|commit(?:ted)?|plan(?:ned)?|expect(?:ed)?|intend(?:ed)?)\b|['’]ll\b"#)
    ].map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

    private static func protectedSpans(_ text: String) -> [String] {
        Prose(text).ranges.map { (text as NSString).substring(with: $0) }
    }

    static func risk(_ original: String, _ proposed: String) -> String? {
        if protectedSpans(original) != protectedSpans(proposed) { return "a link or protected text" }
        // Compare equivalent forms without changing anything in the preview.
        func facts(_ text: String) -> String {
            text.replacingOccurrences(of: #"(?i)\b(we|i|you|they|it|she|he)['’]ll\b"#,
                                      with: "$1 will", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)^I would like to ask you to\b"#,
                                      with: "Please", options: .regularExpression)
        }
        let before = facts(original)
        let after = facts(proposed)
        for (label, pattern) in protectedFacts {
            func matches(_ sentence: String) -> [String] {
                pattern.matches(in: sentence, range: NSRange(location: 0, length: sentence.utf16.count))
                    .map { (sentence as NSString).substring(with: $0.range).lowercased() }
            }
            if matches(before) != matches(after) { return label }
        }
        func names(_ sentence: String) -> [String] {
            let words = sentence.split(whereSeparator: { !$0.isLetter })
            return words.enumerated().compactMap { i, word in
                guard word != "I", word.contains(where: \.isUppercase) else { return nil }
                if i == 0, ["Please", "Send", "Can", "Could", "Will", "Would", "We", "Do", "May", "You", "It",
                            "The", "A", "This", "That", "Here", "There", "Let", "Is", "Thank", "Thanks", "Kindly",
                            "To", "If", "When", "Our", "My", "Your", "They", "Review", "Share"].contains(word) { return nil }
                return String(word)
            }
        }
        return names(original) == names(proposed) ? nil : "a name"
    }
}
