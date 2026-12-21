import Foundation

enum WritingGoal: String, Codable, CaseIterable, Sendable {
    case casual = "Casual"
    case professional = "Professional"
    case technical = "Technical"

    var instructions: String {
        switch self {
        case .casual: "Keep replies brief, natural and conversational."
        case .professional: "Use clear, courteous language suited to work email."
        case .technical: "Use precise language. Preserve commands, identifiers and technical terms exactly."
        }
    }

    func wordLimit(_ limit: Int) -> Int {
        self == .casual ? min(2, limit) : limit
    }

    /// Run this after checking host marks so a hidden first issue never
    /// crowds out a visible one. Explicit review always has the full list.
    func passive(_ findings: [Finding]) -> [Finding] {
        switch self {
        case .professional: return findings
        case .casual: return Array(findings.filter { $0.kind == .correction || $0.rule == "Personal" }.suffix(1))
        case .technical: return findings.filter { $0.kind == .correction || $0.rule == "Personal" }
        }
    }
}

/// Only explicit preferences are saved. Keep them separate from synced app
/// policies so adding a site goal cannot shadow an existing exclusion.
struct WritingGoals: Codable, Equatable {
    var fallback: WritingGoal?
    var apps: [String: WritingGoal] = [:]
    var sites: [String: WritingGoal] = [:]

    static func domain(_ input: String) -> String? {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let value = raw.contains("://") ? raw : "https://" + raw
        guard let url = URLComponents(string: value), ["http", "https"].contains(url.scheme),
              url.user == nil, url.password == nil, let host = url.host,
              host.utf8.count <= 253, host.contains("."),
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                  (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-") &&
                      label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { return nil }
        return host
    }

    @MainActor func resolve(app: String?, host: String?) -> WritingGoal? {
        if var domain = host?.lowercased(), !sites.isEmpty {
            while domain.contains(".") {
                if let goal = sites[domain] { return goal }
                guard let dot = domain.firstIndex(of: ".") else { break }
                domain.removeSubrange(...dot)
            }
        }
        return app.flatMap { apps[$0] } ?? fallback ?? AppPolicyStore.automaticGoal(app: app, host: host)
    }
}

enum TechnicalText {
    // A command owns its arguments too. Never "fix" a bare word in a path,
    // branch name, flag value or command just because it looks like prose.
    private static let command = try! NSRegularExpression(pattern: #"""
        (?mx)
        ^[ \t]*(?:[$%>]|(?:let|var|const|func|def|class|import|return)\s+|[A-Za-z_]\w*=|[./~]*/\S+)
        |(?:^[ \t]*|(?i:\b(?:run|try|type|execute|using|use)\s+))(?:sudo\s+)?
          (?:git|npm|npx|pnpm|yarn|bun|node|cargo|swift|xcodebuild|go\s+(?:run|build|test|get)
            |python3?|pip3?|uv|docker|kubectl|brew|curl|ssh|make|grep|echo|export|cd|ls|rm|mv|cp
            |chmod|bash|zsh|sh|cat|mkdir|rg|terraform|rustc|deno|gh)\b
        """#)
    private static let identifiers = try! NSRegularExpression(pattern:
        #"\x60[^\x60]*(?:\x60|$)|(?<!\S)(?:--?[\w-]+|\S*[/\\_=@#]\S*)|\b\w+\([^)]*\)|\b(?:\w*[a-z][A-Z]\w*|[A-Z]{2,}\w*|\w+[-.:]\w+(?:[-.:]\w+)*|\w*\d\w*)\b"#)
    private static let fence = try! NSRegularExpression(pattern: #"(?m)^[ \t]*(?:\x60{3}|~~~)"#)

    static func isCommand(_ text: String) -> Bool {
        command.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    static func tokens(in text: String) -> [NSRange] {
        identifiers.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map(\.range)
    }

    static func inFence(_ before: String) -> Bool {
        fence.numberOfMatches(in: before, range: NSRange(location: 0, length: before.utf16.count)) % 2 != 0
    }

    static func protected(_ input: PickerText) -> Bool {
        let left = String(input.before.reversed().prefix { !$0.isNewline }.reversed())
        let right = input.after.prefix { !$0.isNewline }
        let line = left + input.selected + right
        if inFence(input.before) || isCommand(line) { return true }
        let selection = NSRange(location: left.utf16.count, length: input.range.length)
        return tokens(in: line).contains { span in
            selection.length > 0 ? NSIntersectionRange(selection, span).length > 0 :
                (span.location...NSMaxRange(span)).contains(selection.location)
        }
    }
}
