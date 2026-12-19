import Foundation
import NaturalLanguage
import TabTypeKit

/// Sentence is the default. An explicit paragraph request processes each
/// sentence separately and uses one verified edit for the entire result.
struct RewriteSource {
    static let limit = 600
    let wholeParagraph: Bool
    let parts: [NSRange]
    let text: String
    let range: NSRange

    init?(_ input: PickerText, at location: Int, wholeParagraph: Bool = false) {
        guard let (paragraph, offset) = Proofreader.paragraph(input),
              (offset...offset + paragraph.utf16.count).contains(location) else { return nil }
        let all = Self.sentences(paragraph)
        guard let selected = all.last(where: { $0.location <= location - offset }) ?? all.first else { return nil }
        let spans = wholeParagraph ? all : [selected]
        guard !wholeParagraph || (2...5).contains(spans.count),
              let first = spans.first, let last = spans.last else { return nil }
        let combined = NSUnionRange(first, last)
        guard combined.length <= Self.limit, !Prose(paragraph).overlaps(combined),
              spans.allSatisfy({ $0.length <= RewriteStyle.sentenceLimit }) else { return nil }
        text = (paragraph as NSString).substring(with: combined)
        guard text.contains(where: \.isLetter), text.split(whereSeparator: \.isWhitespace).count >= 2 else { return nil }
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

    @MainActor func proposal(style: RewriteStyle, generate: (String) async -> String?) async -> String? {
        var changes: [(NSRange, String)] = []
        for part in parts {
            guard !Task.isCancelled else { return nil }
            let sentence = (text as NSString).substring(with: part)
            guard sentence.split(whereSeparator: \.isWhitespace).count >= 2,
                  let result = await generate(sentence), result != sentence,
                  style != .concise || result.count < sentence.count,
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
        guard input.selected.isEmpty, let span = Range(range, in: input.value),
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
        if caret <= range.location { position = caret }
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
              Self.numbers(in: text) == Self.numbers(in: proposal),
              Self.isNegative(text) == Self.isNegative(proposal) else { return false }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = proposal
        guard tokenizer.tokens(for: proposal.startIndex..<proposal.endIndex).count == 1 else { return false }
        let words = text.split(whereSeparator: { !$0.isLetter })
        let revised = Set(proposal.split(whereSeparator: { !$0.isLetter }))
        let names = words.enumerated().compactMap { index, word in
            word != "I" && (word.dropFirst().contains(where: \.isUppercase) ||
                            (index > 0 && word.first?.isUppercase == true)) ? word : nil
        }
        let anchors = Set(words.filter { $0.count >= 3 }.map { $0.lowercased() })
        let normalized = Set(revised.map { $0.lowercased() })
        guard names.allSatisfy(revised.contains),
              !anchors.isDisjoint(with: normalized),
              !normalized.contains("i") || words.contains("I"),
              !normalized.contains("we") || words.contains(where: { $0.lowercased() == "we" })
        else { return false }
        return true
    }

    private static func numbers(in value: String) -> [Substring] {
        value.split(whereSeparator: { !$0.isNumber })
    }

    private static func isNegative(_ value: String) -> Bool {
        value.lowercased().split(whereSeparator: { !$0.isLetter }).contains {
            ["not", "no", "never", "cannot", "without"].contains($0)
        } || value.lowercased().replacingOccurrences(of: "’", with: "'").contains("n't")
    }
}
