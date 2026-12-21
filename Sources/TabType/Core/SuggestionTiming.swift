import Foundation

/// Spend less time starting predictions during bursts. Keep the fast first
/// character and the splice path for isolated keystrokes.
struct SuggestionTiming {
    private var fastGaps = 0
    private(set) var delay = 0.020
    var cancelSuperseded: Bool { fastGaps >= 2 }

    mutating func edit(gap: TimeInterval) {
        fastGaps = (0..<0.14).contains(gap) ? min(fastGaps + 1, 3) : 0
        delay = cancelSuperseded ? min(0.115, max(0.060, gap * 1.25)) : 0.020
    }
}

struct ChoicePause {
    private var ignored = 0
    private var quietUntil: TimeInterval = 0

    mutating func dismiss(at time: TimeInterval) {
        ignored += 1
        if ignored >= 2 {
            quietUntil = time + 45
            ignored = 0
        }
    }

    func allows(at time: TimeInterval, expanded: Bool) -> Bool { !expanded && time >= quietUntil }

    /// Automatic continuations can share the editor with passive underlines.
    /// An explicit picker or a synonym selection owns the interaction instead.
    static func sharesUnderlines(for input: PickerText, automatic: Bool) -> Bool {
        automatic && input.selected.isEmpty
    }

    static func useful(_ choices: [WordChoice]) -> Bool {
        let words = choices.map(\.key)
        return Set(words.filter { $0.count > 1 }).count >= 2
    }
}
