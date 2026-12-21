import Foundation

/// Symmetric-delete spelling corrector (Wolf Garbe's SymSpell algorithm).
/// Builds a delete-index once (in the background) and answers nearest-word lookups.
final class SymSpell {
    private let maxEditDistance: Int
    private let prefixLength: Int

    private var words: [String: Int] = [:]                 // word -> frequency
    private var deletes: [String: [String]] = [:]          // delete-variant -> words
    private var sortedWords: [String] = []
    private(set) var isReady = false

    init(maxEditDistance: Int = 2, prefixLength: Int = 7) {
        self.maxEditDistance = maxEditDistance
        self.prefixLength = prefixLength
    }

    /// Parse a "word<space>frequency" dictionary and build the index.
    func load(contents: String) {
        for line in contents.split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count >= 2 else { continue }
            let word = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF} \t\r"))
                .lowercased()
            guard !word.isEmpty, let freq = Int(parts[1]) else { continue }
            words[word] = freq
        }
        for word in words.keys {
            for d in editsPrefix(word) {
                deletes[d, default: []].append(word)
            }
        }
        sortedWords = words.keys.sorted()
        isReady = true
    }

    /// Find the first matching word once, then visit only this prefix.
    private func completions(_ prefix: String) -> ArraySlice<String> {
        var lo = 0, hi = sortedWords.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sortedWords[mid] < prefix { lo = mid + 1 } else { hi = mid }
        }
        return sortedWords[lo...].prefix { $0.hasPrefix(prefix) }
    }

    func isKnownOrPrefix(_ candidate: String) -> Bool {
        !isReady || candidate.isEmpty || !completions(candidate.lowercased()).isEmpty
    }

    func topCompletion(prefix: String) -> String? {
        guard isReady, prefix.count >= 3 else { return nil }
        let p = prefix.lowercased()
        let matches = completions(p).filter { $0.count > p.count }
        guard let word = matches.max(by: { words[$0]! < words[$1]! }),
              words[word]! >= max(1000, words[p] ?? 0) else { return nil }
        return word
    }

    /// Review only. Preserve known prefixes and the initial letter. Allow
    /// one adjacent swap or one repeated key, never an arbitrary substitution.
    func repairedCompletions(_ prefix: String) -> [String] {
        guard (5...14).contains(prefix.count), prefix.utf8.allSatisfy({ (97...122).contains($0) }),
              !isKnownOrPrefix(prefix) else { return [] }
        let letters = Array(prefix)
        var hits = Set<String>()
        for index in 1..<letters.count {
            var variant = letters
            if letters[index] == letters[index - 1] {
                variant.remove(at: index)
            } else if index > 1 {
                variant.swapAt(index, index - 1)
            } else { continue }
            for word in completions(String(variant)) where word.count <= variant.count + 7 &&
                words[word]! >= 100_000 && word.allSatisfy(\.isLetter) {
                hits.insert(word)
            }
        }
        // Prefer the base form over duplicate inflections, such as receive,
        // receives and received. Break ties deterministically across launches.
        let distinct = hits.filter { word in
            !["s", "d", "ed", "ing"].contains { suffix in
                guard word.hasSuffix(suffix) else { return false }
                let stem = String(word.dropLast(suffix.count))
                return hits.contains(stem) || (suffix == "ing" && hits.contains(stem + "e"))
            }
        }
        let ranked = distinct.sorted { a, b in
            if words[a] == words[b] { return a < b }
            return words[a]! > words[b]!
        }
        if let common = SpellingPolicy.commonCompletions(prefix).first, !ranked.contains(common) {
            return [common]
        }
        return Array(ranked.prefix(3))
    }

    /// Best correction for `input`, or nil if it's already a known word or no
    /// confident suggestion exists.
    func bestSuggestion(_ input: String) -> String? {
        guard isReady else { return nil }
        let word = input.lowercased()
        if words[word] != nil { return nil }               // already valid
        guard word.count >= 3 else { return nil }

        var best: (word: String, dist: Int, freq: Int)?
        var considered = Set<String>()
        for cand in candidateDeletes(word) {
            guard let list = deletes[cand] else { continue }
            for candidateWord in list where !considered.contains(candidateWord) {
                considered.insert(candidateWord)
                let dist = Self.damerauOSA(word, candidateWord, max: maxEditDistance)
                guard dist >= 0 else { continue }
                let freq = words[candidateWord] ?? 0
                if best == nil || dist < best!.dist || (dist == best!.dist && freq > best!.freq) {
                    best = (candidateWord, dist, freq)
                }
            }
        }
        return best?.word
    }

    // MARK: - Delete generation

    private func editsPrefix(_ word: String) -> Set<String> {
        let key = word.count > prefixLength ? String(word.prefix(prefixLength)) : word
        var result: Set<String> = [key]
        edits(key, distance: 0, into: &result)
        return result
    }

    private func edits(_ word: String, distance: Int, into set: inout Set<String>) {
        guard distance < maxEditDistance, word.count > 1 else { return }
        let chars = Array(word)
        for i in 0..<chars.count {
            var deleted = chars
            deleted.remove(at: i)
            let s = String(deleted)
            if set.insert(s).inserted {
                edits(s, distance: distance + 1, into: &set)
            }
        }
    }

    private func candidateDeletes(_ word: String) -> Set<String> {
        let key = word.count > prefixLength ? String(word.prefix(prefixLength)) : word
        var result: Set<String> = [key]
        edits(key, distance: 0, into: &result)
        return result
    }

    // MARK: - Distance

    /// Damerau optimal-string-alignment distance, bailing out past `max` (returns -1).
    static func damerauOSA(_ a: String, _ b: String, max: Int) -> Int {
        let s = Array(a), t = Array(b)
        if abs(s.count - t.count) > max { return -1 }
        let n = s.count, m = t.count
        if n == 0 { return m <= max ? m : -1 }
        if m == 0 { return n <= max ? n : -1 }

        var d = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { d[i][0] = i }
        for j in 0...m { d[0][j] = j }

        for i in 1...n {
            var rowMin = Int.max
            for j in 1...m {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                var val = Swift.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, s[i - 1] == t[j - 2], s[i - 2] == t[j - 1] {
                    val = Swift.min(val, d[i - 2][j - 2] + 1)  // transposition
                }
                d[i][j] = val
                rowMin = Swift.min(rowMin, val)
            }
            if rowMin > max { return -1 }
        }
        let result = d[n][m]
        return result <= max ? result : -1
    }
}
