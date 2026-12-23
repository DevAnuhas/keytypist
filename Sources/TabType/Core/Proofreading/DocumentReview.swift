import Foundation

enum EnglishConvention: String, CaseIterable {
    case document = "Match document"
    case british = "British English"
    case american = "American English"
}

/// One explicit review session. Keep local ranges so an edit in an earlier
/// paragraph cannot move a cached suggestion onto the wrong word.
struct DocumentReview {
    struct Passage {
        let text: String
        let issues: [Finding]
        let observations: [Observation]
    }

    struct Observation {
        enum Topic: Hashable {
            case spelling, apostrophe, name(String)
        }
        let topic: Topic
        let range: NSRange
        let original: String
        let form: String
        let alternate: String
    }

    private var passages: [Int: Passage] = [:]
    private(set) var findings: [Finding] = []
    private(set) var skipped = 0
    private var ignored: [Finding] = []

    mutating func ignore(_ issue: Finding) {
        ignored.append(issue)
    }

    mutating func adjust(after edit: CheckedEdit) {
        ignored = ignored.compactMap { issue in
            guard NSIntersectionRange(edit.range, issue.range).length == 0 else { return nil }
            var moved = issue
            if issue.location >= NSMaxRange(edit.range) {
                moved.location += edit.replacement.utf16.count - edit.range.length
            }
            return moved
        }
    }

    static func supports(_ input: PickerText, reportedLength: Int?) -> Bool {
        input.selected.isEmpty && reportedLength == input.value.utf16.count &&
            (2...200).contains(input.value.split(whereSeparator: \.isNewline).count)
    }

    static func scan(_ input: PickerText, convention: EnglishConvention, protected: Set<String>,
                     goal: WritingGoal? = nil, previous: Self? = nil, check: @Sendable (PickerText) async -> [Finding]) async -> Self {
        var document = Self()
        document.ignored = previous?.ignored ?? []
        var spans: [(Int, Passage)] = []
        var fenced = false
        for (index, line) in input.value.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            guard !Task.isCancelled else { return Self() }
            let trimmed = line.drop(while: \.isWhitespace)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fenced.toggle()
                continue
            }
            guard !trimmed.isEmpty else { continue }
            guard !fenced else { document.skipped += 1; continue }
            let offset = line.startIndex.utf16Offset(in: input.value)
            let passage: Passage
            if let cached = previous?.passages[index], cached.text.utf16.elementsEqual(line.utf16) {
                passage = cached
            } else {
                let value = String(line)
                guard value.utf16.count <= Proofreader.paragraphLimit,
                      goal != .technical || !TechnicalText.isCommand(value),
                      let local = PickerText(value, range: NSRange(location: 0, length: 0)),
                      Proofreader.paragraph(local) != nil else { document.skipped += 1; continue }
                let issues = await check(local)
                passage = Passage(text: value, issues: issues, observations: observations(in: value, protected: protected, goal: goal))
            }
            document.passages[index] = passage
            spans.append((offset, passage))
        }
        let preferences = preferredForms(spans.flatMap { $0.1.observations }, convention: convention)
        for (offset, passage) in spans {
            var results = passage.issues
            for observation in passage.observations {
                guard let form = preferences[observation.topic], form != observation.form,
                      let suggestion = suggestion(observation, preferred: form),
                      !results.contains(where: { NSIntersectionRange($0.range, observation.range).length > 0 }) else { continue }
                results.append(suggestion)
            }
            for var result in results.sorted(by: { $0.location < $1.location }) {
                result.location += offset
                guard !document.ignored.contains(result),
                      !NSLocationInRange(input.range.location, result.range) || input.range.location == result.location
                else { continue }
                document.findings.append(result)
            }
        }
        return document
    }

    private static let pairs = [
        "colour": "color", "colours": "colors", "favourite": "favorite", "favourites": "favorites",
        "behaviour": "behavior", "neighbour": "neighbor", "neighbours": "neighbors", "honour": "honor",
        "flavour": "flavor", "labour": "labor", "centre": "center", "centres": "centers",
        "litre": "liter", "theatre": "theater", "defence": "defense",
        "travelling": "traveling", "travelled": "traveled", "cancelled": "canceled",
        "analyse": "analyze", "analysed": "analyzed", "organise": "organize", "organised": "organized",
        "organisation": "organization", "recognise": "recognize", "recognised": "recognized"
    ]
    private static let reverse = Dictionary(uniqueKeysWithValues: pairs.map { ($1, $0) })
    private static let token = try! NSRegularExpression(pattern: #"\b[A-Za-z]{3,20}\b|(?<=[a-zA-Z])['’](?=[a-zA-Z])"#)

    private static func observations(in text: String, protected: Set<String>, goal: WritingGoal?) -> [Observation] {
        let prose = Prose(text, technical: goal == .technical)
        let languages = MixedText(prose.masked)
        return token.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).compactMap { match in
            guard !prose.overlaps(match.range), let span = Range(match.range, in: text),
                  !languages.mixed || languages.kind(of: match.range).map({ $0 != .uncertain }) == true else { return nil }
            let original = String(text[span])
            let lower = original.lowercased()
            guard !protected.contains(lower) else { return nil }
            if original == "'" || original == "’" {
                return Observation(topic: .apostrophe, range: match.range, original: original, form: original, alternate: "")
            }
            if original == lower, let other = pairs[lower] ?? reverse[lower] {
                return Observation(topic: .spelling, range: match.range, original: original,
                                   form: (pairs[lower] == nil ? EnglishConvention.american : .british).rawValue,
                                   alternate: other)
            }
            guard original != original.uppercased() else { return nil }
            return Observation(topic: .name(lower), range: match.range, original: original, form: original, alternate: "")
        }
    }

    private static func preferredForms(_ observations: [Observation], convention: EnglishConvention) -> [Observation.Topic: String] {
        var forms: [Observation.Topic: String] = [:]
        for item in observations {
            if case .name = item.topic, !item.original.dropFirst().contains(where: \.isUppercase) { continue }
            if forms[item.topic] == nil { forms[item.topic] = item.form }
        }
        if convention != .document { forms[.spelling] = convention.rawValue }
        return forms
    }

    private static func suggestion(_ item: Observation, preferred: String) -> Finding? {
        let message: String
        let replacement: String
        switch item.topic {
        case .name:
            message = "Match the capitalization used elsewhere for this name."
            replacement = preferred
        case .spelling:
            message = "Use \(preferred) consistently throughout this document."
            replacement = item.alternate
        case .apostrophe:
            message = "Match the first apostrophe used between letters."
            replacement = preferred
        }
        return Finding(rule: "Consistency", category: "Style", location: item.range.location, length: item.range.length,
                       original: item.original, replacement: replacement, message: message)
    }
}
