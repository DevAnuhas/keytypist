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
    // The alternatives timer can fire either side of an asynchronous review.
    // Only release a pending offer for a clean result from the same edit.
    private enum Review { case idle, checking, waiting }
    private var review = Review.idle

    mutating func beginReview() { review = .checking }
    mutating func cancelReview() { review = .idle }

    mutating func canOpen(underlined: Bool) -> Bool {
        guard !underlined else { return false }
        guard review == .idle else { review = .waiting; return false }
        return true
    }

    mutating func finishReview(hasIssues: Bool) -> Bool {
        defer { review = .idle }
        return review == .waiting && !hasIssues
    }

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

    static func useful(_ choices: [WordChoice]) -> Bool {
        let words = choices.map(\.key)
        return Set(words.filter { $0.count > 1 }).count >= 2
    }
}
