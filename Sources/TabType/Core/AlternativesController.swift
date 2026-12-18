import AppKit
import SwiftUI

/// A number becomes visible only once the system owns its shortcut. The
/// observation tap cannot consume events and must never accept a choice.
@MainActor
final class AlternativesController {
    static let digits = [18, 19, 20, 21].map { KeyBinding(keyCode: $0, modifiers: 0) }
    private var panel: NSPanel?
    var onSelect: ((WordChoice, Int) -> Void)?
    private var words: [WordChoice] = []
    private var registered = Set<KeyBinding>()
    var updateKeys: (Set<KeyBinding>) -> Set<KeyBinding> = { _ in [] }

    /// Return can cause the host to select text or publish the old value
    /// again. Only a new user interaction makes those notifications useful.
    var waitingForInput = false

    var isActive: Bool { !words.isEmpty }
    var availableSlots: [Int] { words.indices.filter { registered.contains(Self.digits[$0]) } }

    /// Async sources append only. Never move a user's existing choice.
    func show(_ additions: [WordChoice], caretRect: CGRect?) {
        guard !waitingForInput else { return }
        for word in additions where words.count < Self.digits.count {
            guard !word.insert.isEmpty, !word.title.isEmpty, word.title != "…",
                  !words.contains(where: { $0.title.lowercased() == word.title.lowercased() }) else { continue }
            words.append(word)
        }
        guard isActive else { return }
        registered = updateKeys(Set(Self.digits.prefix(words.count)).union([.escape]))
        guard !availableSlots.isEmpty else { hide(); return }
        let bar = WordChoiceBar(slots: availableSlots, words: words) { [weak self] index in
            guard let self, self.words.indices.contains(index), self.registered.contains(Self.digits[index]) else { return }
            self.onSelect?(self.words[index], index + 1)
        }
        let frame = NSScreen.main?.visibleFrame ?? .zero
        let anchor = caretRect ?? CGRect(x: frame.midX - 90, y: NSScreen.primaryHeight - frame.minY - 145, width: 1, height: 1)
        panel?.orderOut(nil)
        panel = SuggestionWindow.make(bar, by: anchor)
        if panel == nil { hide() }
    }

    func choice(code: Int64, flags: CGEventFlags, hotKey: Bool) -> (slot: Int, word: WordChoice)? {
        guard hotKey, let index = Self.digits.firstIndex(where: { $0.matches(keyCode: code, flags: flags) }),
              words.indices.contains(index), registered.contains(Self.digits[index]) else { return nil }
        return (index + 1, words[index])
    }

    func hide() {
        guard isActive else { return }
        words.removeAll()
        registered.removeAll()
        _ = updateKeys([])
        panel?.orderOut(nil)
        panel = nil
    }
}

/// Keep the strip short without shrinking long suggestions into illegibility.
struct WordChoiceBar: View {
    let slots: [Int]
    let words: [WordChoice]
    let choose: (Int) -> Void
    @State private var hovered: Int?

    private func labelWidth(_ i: Int) -> CGFloat {
        let size = (words[i].title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)])
        return min(234, ceil(size.width) + 1)
    }

    private var rows: [[Int]] {
        var result: [[Int]] = []
        var width: CGFloat = 0
        for i in slots {
            let next = labelWidth(i) + 29
            if result.isEmpty || width + next > 274 { result.append([]); width = 0 }
            result[result.count - 1].append(i)
            width += next
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 1) {
                    ForEach(row, id: \.self) { i in
                        Button { choose(i) } label: {
                            HStack(spacing: 4) {
                                Text(String(i + 1)).font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.secondary).frame(width: 14, height: 15)
                                    .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
                                Text(verbatim: words[i].title).font(.system(size: 13))
                                    .frame(width: labelWidth(i))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 5).frame(minHeight: 23)
                            .background(hovered == i ? Color.accentColor.opacity(0.16) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).onHover { hovered = $0 ? i : nil }
                            .accessibilityLabel("\(i + 1) \(words[i].title)")
                    }
                }
            }
        }
        .padding(3)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12)))
    }
}
