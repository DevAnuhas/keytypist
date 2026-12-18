import Foundation
import NaturalLanguage
import TabTypeKit

/// The selected issue determines the sentence. A clean paragraph uses the
/// caret instead. The surrounding paragraph never enters the model prompt.
struct RewriteSource {
    static let limit = RewriteStyle.sentenceLimit
    let text: String
    let range: NSRange

    init?(_ input: PickerText, at location: Int) {
        guard let (paragraph, offset) = Proofreader.paragraph(input),
              (offset...offset + paragraph.utf16.count).contains(location) else { return nil }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = paragraph
        let spans = tokenizer.tokens(for: paragraph.startIndex..<paragraph.endIndex)
        guard let span = spans.last(where: { NSRange($0, in: paragraph).location <= location - offset }) ?? spans.first
        else { return nil }
        let sentence = paragraph[span]
        guard let start = sentence.firstIndex(where: { !$0.isWhitespace }),
              let end = sentence.lastIndex(where: { !$0.isWhitespace }) else { return nil }
        let slice = start..<paragraph.index(after: end)
        text = String(paragraph[slice])
        guard text.utf16.count <= Self.limit, text.contains(where: \.isLetter),
              text.split(whereSeparator: \.isWhitespace).count >= 2 else { return nil }
        let local = NSRange(slice, in: paragraph)
        range = NSRange(location: offset + local.location, length: local.length)
    }

    // A preview still needs human review. Reject obvious factual changes,
    // prompt echoes, unchanged suggestions and incomplete generations.
    func edit(in input: PickerText, proposal: String) -> CheckedEdit? {
        guard input.selected.isEmpty, let span = Range(range, in: input.value),
              input.value[span].utf16.elementsEqual(text.utf16), text != proposal,
              (2...Self.limit).contains(proposal.utf16.count),
              !proposal.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !proposal.contains(where: { "<>{}[]|`".contains($0) }),
              proposal.last.map({ ".!?".contains($0) }) == true,
              !proposal.contains(":") || text.contains(":"),
              Self.numbers(in: text) == Self.numbers(in: proposal),
              Self.isNegative(text) == Self.isNegative(proposal) else { return nil }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = proposal
        guard tokenizer.tokens(for: proposal.startIndex..<proposal.endIndex).count == 1 else { return nil }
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
        else { return nil }

        let value = input.value.replacingCharacters(in: span, with: proposal)
        let caret = input.range.location
        let position: Int
        if caret <= range.location { position = caret }
        else if caret >= NSMaxRange(range) { position = caret + proposal.utf16.count - range.length }
        else { position = range.location + proposal.utf16.count }
        guard let result = PickerText(value, range: NSRange(location: position, length: 0)) else { return nil }
        return CheckedEdit(input: input, range: range, replacement: proposal, result: result)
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
