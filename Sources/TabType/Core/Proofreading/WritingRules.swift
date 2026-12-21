import Foundation

/// Mask tokens without shifting UTF-16 offsets. Never accept an edit across a mask.
struct Prose {
    private static let protected = try! NSRegularExpression(
        pattern: #"(?<!\S)--[\w-]+|(?i)\x60[^\x60]*(?:\x60|$)|(?:\w+://|www\.)[^\s]+|[\w.+-]+@[\w.-]+|\b(?:[\w-]+\.)+[a-z]{2,}\b(?:/\S*)?|[\w.]+\([^()]*\)|<[^>]*>|\{[^}]*\}|\S+[_@=\\/#$]\S*|[_@=\\/#$]\S+"#)
    let masked: String
    let ranges: [NSRange]

    init(_ text: String, technical: Bool = false) {
        let common = Self.protected.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map(\.range)
        ranges = technical ? common + TechnicalText.tokens(in: text) : common
        let copy = NSMutableString(string: text)
        for range in ranges.reversed() {
            copy.replaceCharacters(in: range, with: String(repeating: "x", count: range.length))
        }
        masked = copy as String
    }

    func overlaps(_ range: NSRange) -> Bool {
        ranges.contains { NSIntersectionRange($0, range).length > 0 }
    }
}

struct WritingRule: Codable, Equatable, Sendable {
    enum Kind: String, Codable { case term = "Terminology", style = "Style" }
    let original: String
    let preferred: String
    let kind: Kind

    var terms: Set<String> {
        Set([original, preferred].flatMap {
            $0.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        })
    }

    var valid: Bool {
        original != preferred && [original, preferred].allSatisfy { value in
            (1...40).contains(value.utf16.count) && value.first?.isLetter == true &&
            value.last?.isWhitespace == false && value.allSatisfy { $0.isLetter || $0.isNumber || " '-’".contains($0) }
        }
    }
}

enum WritingRules {
    private struct Pattern {
        let expression: NSRegularExpression
        let replacement: String
        let label: String
        let message: String

        init(_ pattern: String, _ replacement: String, _ label: String, _ message: String) {
            expression = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            self.replacement = replacement
            self.label = label
            self.message = message
        }
    }

    // Only offer these constructions for review. Never auto-replace real words.
    private static let patterns = [
        Pattern(#"(?:^|[.!?]\s+|\b(?:please|to|can|could|should|must|will|you|we|they) )(login)(?= (?:to|with|using|again|as|before|now)\b)"#,
                "log in", "BoundaryError", "Use two words for the action of signing in."),
        Pattern(#"(?:^|[.!?]\s+|\b(?:please|to|can|could|should|must|will|you|we|they) )(signup)(?= (?:for|with|using|before|now)\b)"#,
                "sign up", "BoundaryError", "Use two words for the action of registering."),
        Pattern(#"(?:^|[.!?]\s+|\b(?:please|to|can|could|should|must|will|you|we|they) )(setup)(?= (?:a|an|the|my|our|your|their|this|that|new|two|some|each)\b|\s+[A-Za-z]+ (?:today|now|before|again|with|for)\b)"#,
                "set up", "BoundaryError", "Use the verb “set up” for preparing something."),
        Pattern(#"\b(loginto)(?= (?:my|your|the|our|their|this|an?)\b)"#,
                "log in to", "BoundaryError", "Separate the sign-in action from its destination."),
        Pattern(#"\b(letme)(?= (?:know|see|check|try|help|show|explain)\b)"#,
                "let me", "BoundaryError", "Separate the verb from the pronoun."),
        Pattern(#"\b(donot)(?= [a-z])"#, "do not", "BoundaryError", "Separate the verb from “not”."),
        Pattern(#"\b(?:my|your|the|a|our|their|new|old|reset) (?:\w+ )?(pass word)\b"#,
                "password", "BoundaryError", "Write the sign-in credential as one word."),
        Pattern(#"\b(?:my|your|our|their|some|any|more|useful|positive|negative) (feed back)\b"#,
                "feedback", "BoundaryError", "Use one word for comments or advice."),
        Pattern(#"\b(?:my|your|the|a|our|their|this|next|project|new) (?:\w+ )?(dead line)(?= (?:is|was|for|tomorrow|today|to|on|by)\b)"#,
                "deadline", "BoundaryError", "Use one word for a time limit."),
        Pattern(#"\b(?:my|your|the|a|our|their|this|new) (?:\w+ )?(web site)\b"#,
                "website", "BoundaryError", "Use one word for a site on the web."),
        Pattern(#"\b(your)(?= (?:going to|doing well|absolutely right|about to|supposed to|invited to)\b)"#,
                "you're", "WordChoice", "Use the contraction for “you are” here."),
        Pattern(#"\b(you['’]re)(?= (?:account|address|feedback|order|report|password|team|name)\b)"#,
                "your", "WordChoice", "Use the possessive form before this noun."),
        Pattern(#"\b(their)(?= (?:are|is|was|were) (?:no|a|an|some|two|many|several)\b)"#,
                "there", "WordChoice", "Use “there” to introduce something that exists."),
        Pattern(#"\b(there)(?= (?:account|proposal|project|decision|team) (?:is|was|has)\b)"#,
                "their", "WordChoice", "Use “their” to show who it belongs to."),
        Pattern(#"\b(?:can|could|will|may|might) (effect)(?= (?:your|our|their|my) (?:mood|health|work|sleep|performance|results)\b)"#,
                "affect", "WordChoice", "Use the verb meaning to influence."),
        Pattern(#"\b(?:an|the|a lasting|a positive|a negative) (affect)(?= on\b)"#,
                "effect", "WordChoice", "Use the noun meaning a result."),
        Pattern(#"(?:^|[.!?]\s+)(send)(?= (?:me |us )?(?:it|this|the \w+) (?:now|immediately|asap)\b)"#,
                "please send", "Direct", "This can sound abrupt. A polite request keeps the urgency."),
        Pattern(#"(?:^|[.!?]\s+)(give me)(?= .{1,40}\b(?:now|immediately|asap)\b)"#,
                "please give me", "Direct", "This may sound forceful. Consider a polite request."),
        Pattern(#"\b(I think (?:maybe|perhaps))\b"#, "I think", "Uncertain",
                "Two hedges can weaken your point. Keep one if you are unsure."),
        Pattern(#"\b(might possibly)\b"#, "might", "Uncertain", "“Might” already signals uncertainty."),
        Pattern(#"\b(please find attached)\b"#, "I've attached", "Formal",
                "This can sound formal. A direct phrase is easier to read."),
        Pattern(#"\b(at your earliest convenience)\b"#, "when you can", "Formal",
                "This can sound formal. Try a conversational phrase.")
    ]

    private static let professional = [
        Pattern(#"\b(due to the fact that)\b"#, "because", "Readability", "State the reason directly with “because”."),
        Pattern(#"\b(in order to)(?= [a-z])"#, "to", "Redundancy", "The shorter phrase usually conveys the same purpose."),
        Pattern(#"\b(at this point in time)\b"#, "now", "Readability", "“Now” gives the same timing in one word."),
        Pattern(#"\b(please do not hesitate to)(?= (?:contact|ask|call|email|reach)\b)"#, "please", "Readability",
                "Invite a reply with a shorter, direct request.")
    ]

    static func findings(in text: String, preferences: [WritingRule], goal: WritingGoal? = nil) -> [Finding] {
        let full = NSRange(location: 0, length: text.utf16.count)
        var result = [Finding]()
        for rule in preferences.prefix(100) where rule.valid {
            let literal = NSRegularExpression.escapedPattern(for: rule.original)
            guard let regex = try? NSRegularExpression(pattern: #"(?<![\w'-])"# + literal + #"(?![\w'-])"#,
                                                      options: .caseInsensitive) else { continue }
            for hit in regex.matches(in: text, range: full) {
                let original = (text as NSString).substring(with: hit.range)
                guard original != rule.preferred else { continue }
                result.append(Finding(rule: "Personal", category: rule.kind.rawValue, location: hit.range.location,
                                      length: hit.range.length, original: original, replacement: rule.preferred,
                                      message: "You chose this wording in your personal dictionary."))
            }
        }
        let active = goal == .professional ? patterns + professional : patterns
        for rule in active {
            for hit in rule.expression.matches(in: text, range: full) {
                let range = hit.range(at: 1)
                let original = (text as NSString).substring(with: range)
                var fix = rule.replacement
                if original.first?.isUppercase == true { fix = fix.prefix(1).uppercased() + fix.dropFirst() }
                result.append(Finding(rule: "Context", category: rule.label, location: range.location,
                                      length: range.length, original: original, replacement: fix, message: rule.message))
            }
        }
        return result
    }
}
