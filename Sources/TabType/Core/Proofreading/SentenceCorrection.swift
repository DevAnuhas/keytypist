import Foundation

/// One preview and one editor operation, both derived from the same field snapshot.
struct SentenceCorrection {
    let issues: [Finding]
    let text: String
    let highlights: [NSRange]
    let edit: CheckedEdit

    init?(_ input: PickerText, findings: [Finding]) {
        guard !findings.isEmpty, let (paragraph, offset) = Proofreader.paragraph(input),
              let sentence = RewriteSource.sentences(paragraph).last(where: {
                  $0.location < input.range.location - offset
              }), sentence.length <= RewriteSource.limit else { return nil }
        let span = NSRange(location: offset + sentence.location, length: sentence.length)
        let items = findings.filter {
            $0.location >= span.location && $0.location < NSMaxRange(span) &&
                $0.length <= NSMaxRange(span) - $0.location
        }.sorted { $0.location < $1.location }
        guard !items.isEmpty else { return nil }

        var caret = input.range.location
        var previousEnd = span.location
        var changed: NSRange?
        var highlights = [NSRange]()
        var corrected = ""
        let source = input.value as NSString
        for issue in items {
            guard issue.location >= previousEnd, let part = CheckedEdit(input: input, finding: issue),
                  source.substring(with: issue.range).utf16.elementsEqual(issue.original.utf16) else { return nil }
            corrected += source.substring(with: NSRange(location: previousEnd, length: issue.location - previousEnd))
            highlights.append(NSRange(location: corrected.utf16.count, length: issue.replacement.utf16.count))
            corrected += issue.replacement
            previousEnd = NSMaxRange(issue.range)
            if previousEnd <= input.range.location { caret += issue.replacement.utf16.count - issue.length }
            changed = changed.map { NSUnionRange($0, part.range) } ?? part.range
        }
        corrected += source.substring(with: NSRange(location: previousEnd, length: NSMaxRange(span) - previousEnd))
        guard let changed, corrected.utf16.count <= RewriteSource.limit else { return nil }

        // Leave the unchanged prefix and suffix in the editor, with their original styling.
        let patch = NSRange(location: changed.location - span.location,
                            length: changed.length + corrected.utf16.count - span.length)
        guard let indices = Range(patch, in: corrected) else { return nil }
        let replacement = String(corrected[indices])
        guard !replacement.isEmpty, !replacement.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) && $0 != "\u{200C}" && $0 != "\u{200D}"
        }), let result = PickerText(source.replacingCharacters(in: changed, with: replacement),
                                    range: NSRange(location: caret, length: 0)), result.value != input.value else { return nil }
        self.issues = items
        self.text = corrected
        self.highlights = highlights
        self.edit = CheckedEdit(input: input, range: changed, replacement: replacement, result: result)
    }
}
