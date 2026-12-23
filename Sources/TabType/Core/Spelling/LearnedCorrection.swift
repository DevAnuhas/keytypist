import Foundation

/// A correction the writer approved in review or in the word picker. Nothing is
/// saved unless they opted in, and one reversal removes it.
struct LearnedCorrection: Codable, Equatable, Sendable {
    static let limit = 200
    static let threshold = 2

    let original: String
    let replacement: String
    private(set) var approvals = 1

    init?(original: String, replacement: String) {
        var fix = replacement.trimmingCharacters(in: .whitespaces)
        // A capital that only starts the sentence isn't part of the choice.
        if original.first?.isUppercase == true, !fix.dropFirst().contains(where: \.isUppercase) {
            fix = fix.prefix(1).lowercased() + fix.dropFirst()
        }
        self.original = original.lowercased()
        self.replacement = fix
        guard valid else { return nil }
    }

    /// Letters only. Numbers, addresses and long passages never qualify.
    var valid: Bool {
        original != replacement && original == original.lowercased() && approvals > 0 &&
            original.split(separator: " ").count <= 3 && [original, replacement].allSatisfy { value in
                (2...40).contains(value.utf16.count) && value.first?.isLetter == true && value.last?.isLetter == true &&
                    value.allSatisfy { $0.isLetter || " '’-".contains($0) }
            }
    }

    var preferred: Bool { approvals >= Self.threshold }

    func approvedAgain() -> Self {
        var next = self
        next.approvals = min(Self.threshold, approvals + 1)
        return next
    }

    static func cased(_ fix: String, like original: String) -> String {
        original.first?.isUppercase == true ? fix.prefix(1).uppercased() + fix.dropFirst() : fix
    }

    /// Approving "login" to "log in" once in a sentence says nothing about the
    /// next one. Only fix a word by itself when macOS doesn't know it either.
    @MainActor static func replaces(_ word: String) -> Bool {
        guard SpellingPolicy.eligible(word) else { return false }
        switch NativeSpelling.check(word, language: "en") {
        case .recognized, .unavailable: return false
        case .noCorrection, .proposed: return true
        }
    }
}
