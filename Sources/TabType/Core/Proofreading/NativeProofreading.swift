import AppKit

/// Compare only the candidate span with marks actually drawn by the editor.
/// A dictionary lookup, AXMisspelled alone, or a formatting underline is
/// insufficient. Manual review always includes the full list.
enum NativeProofreading {
    static func visible(_ findings: [Finding], in value: String, automatic: Bool,
                        read: (NSRange) -> NSAttributedString?) -> [Finding] {
        guard automatic, let first = findings.first else { return findings }
        let span = findings.dropFirst().reduce(first.range) { NSUnionRange($0, $1.range) }
        guard (1...Proofreader.paragraphLimit).contains(span.length),
              let indices = Range(span, in: value),
              let text = read(span), text.length == span.length,
              text.string.utf16.elementsEqual(value[indices].utf16) else { return findings }

        // One AX read covers all candidates. Formatting can split a mark into
        // several runs, so combine them before deciding whether to suppress it.
        let flags = NSAttributedString.SpellingState.spelling.rawValue | NSAttributedString.SpellingState.grammar.rawValue
        var marked = IndexSet()
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            let state = (attributes[.spellingState] as? NSNumber)?.intValue ?? 0
            if attributes[.accessibilityMarkedMisspelled] as? Bool == true || state & flags != 0 {
                marked.insert(integersIn: (span.location + range.location)..<(span.location + NSMaxRange(range)))
            }
        }
        // Some hosts mark each word in a phrase separately. A plain space
        // between fully marked words does not require another underline.
        let source = value as NSString
        return findings.filter { finding in
            let indices = finding.location..<NSMaxRange(finding.range)
            guard marked.intersects(integersIn: indices) else { return true }
            return indices.contains { offset in
                let character = source.character(at: offset)
                return !marked.contains(offset) && character != 32 && character != 0x00a0
            }
        }
    }
}
