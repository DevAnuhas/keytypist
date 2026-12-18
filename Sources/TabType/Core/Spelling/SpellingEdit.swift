import AppKit

/// Replace only the final word and its space. Backspace already reaches the
/// host through the listen-only tap, so an undo requires the exact post-delete text.
struct SpellingEdit {
    let input: PickerText
    let range: NSRange
    let replacement: String
    let result: PickerText
    let original: String
    private let corrected: String

    init?(input: PickerText, word: String, fix: String) {
        guard input.selected.isEmpty, input.after.isEmpty,
              SpellingPolicy.word(before: input.before) == word,
              let boundary = input.before.last,
              // Both directions must fit one Unicode event, including the space.
              word.utf16.count <= 20, fix.utf16.count < 20 else { return nil }
        self.init(input: input, word: word, fix: fix, boundary: String(boundary))
    }

    private init?(input: PickerText, word: String, fix: String, boundary: String) {
        let suffix = word + boundary
        guard input.before.hasSuffix(suffix), !word.isEmpty, !fix.isEmpty,
              let result = PickerText(String(input.before.dropLast(suffix.count)) + fix + boundary,
                                      range: NSRange(location: input.range.location - word.utf16.count + fix.utf16.count, length: 0))
        else { return nil }
        self.input = input
        self.original = word
        self.corrected = fix
        self.range = NSRange(location: input.range.location - suffix.utf16.count, length: suffix.utf16.count)
        self.replacement = fix + boundary
        self.result = result
    }

    /// Some editors select the restored text when the writer uses native Undo.
    func restoredByHost(_ current: PickerText) -> Bool {
        current == input || (current.value == input.value && current.range == range)
    }

    func undo(_ current: PickerText) -> SpellingEdit? {
        guard current.selected.isEmpty, current.after.isEmpty,
              result.before.last?.isWhitespace == true,
              current.before == result.before.dropLast() else { return nil }
        return SpellingEdit(input: current, word: corrected, fix: original, boundary: "")
    }

    /// Selection changes are asynchronous in Chromium. WebKit and Chromium
    /// can acknowledge an AXSelectedText write without inserting anything.
    /// Send one Unicode event pair to the verified PID and check the result.
    @MainActor func apply(to target: PickerTarget, read: () -> PickerText?) async -> Bool {
        let field = target.element
        func select(_ range: NSRange) -> Bool {
            var cf = CFRange(location: range.location, length: range.length)
            guard let value = AXValueCreate(.cfRange, &cf) else { return false }
            return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success
        }
        let source = CGEventSource(stateID: .combinedSessionState)
        let units = Array(replacement.utf16)
        guard units.count <= 20,
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false),
              let selection = PickerText(input.value, range: range),
              !Task.isCancelled, read() == input, select(range) else { return false }

        // Only collapse our own selection if the text is still untouched.
        defer {
            if AccessibilityBridge.selectedRange(of: field) == range,
               !AccessibilityBridge.isSecureField(field), !AccessibilityBridge.isCredentialField(field),
               AccessibilityBridge.stringValue(of: field) == input.value {
                _ = select(input.range)
            }
        }
        for _ in 0..<4 {
            if AccessibilityBridge.selectedRange(of: field) != input.range { break }
            try? await Task.sleep(for: .milliseconds(3))
        }
        guard !Task.isCancelled, read() == selection else { return false }
        for event in [down, up] {
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.setIntegerValueField(.eventSourceUserData, value: TextInserter.injectedMarker)
            event.postToPid(target.pid)
        }
        for delay in [8, 16, 32, 64] {
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled, let current = read() else { return false }
            if current == result { return true }
            if current != selection { return false }
        }
        return false
    }
}
