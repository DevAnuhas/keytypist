import Foundation

public enum RewriteStyle: String, CaseIterable, Sendable {
    case concise = "Concise"
    case clear = "Clear"
    case friendly = "Friendly"
    case professional = "Professional"

    public static let sentenceLimit = 240

    public var next: Self {
        switch self {
        case .concise, .clear: return .friendly
        case .friendly: return .professional
        case .professional: return .concise
        }
    }

    // Base models complete a series of examples. Chat models get the same
    // task in their own user/assistant framing. Never add ambient context.
    func prompt(for sentence: String, template: ModelTemplate) -> String? {
        guard !sentence.isEmpty, sentence.utf16.count <= Self.sentenceLimit,
              !sentence.contains(where: \.isNewline),
              !template.reservedMarkers.contains(where: sentence.contains) else { return nil }
        let examples: (String, String, String)
        switch self {
        case .concise:
            examples = ("Please send the report by Friday.", "We need more time to review this proposal.",
                        "Can we meet tomorrow?")
        case .clear:
            examples = ("Send me the report by Friday, please.", "We need more time to review the proposal.",
                        "Can we schedule a meeting tomorrow?")
        case .friendly:
            examples = ("Could you please send the report by Friday?", "We'd love a little more time to review this proposal.",
                        "Would you be free to meet tomorrow?")
        case .professional:
            examples = ("Please provide the report by Friday.", "We require additional time to review this proposal.",
                        "Would you be available to meet tomorrow?")
        }
        let task = """
        Rewrite each sentence in a \(rawValue.lowercased()) style. Keep the same meaning and all facts. Output only the rewritten sentence.
        Original: I need you to send me the report by Friday.
        \(rawValue): \(examples.0)
        Original: We are going to need some more time to go over this proposal.
        \(rawValue): \(examples.1)
        Original: I was wondering whether we could have a meeting tomorrow?
        \(rawValue): \(examples.2)
        Original: \(sentence)
        \(rawValue):
        """
        return template.userPrefix + task + template.userSuffix + template.assistantPrefix
    }
}
