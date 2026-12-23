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

    @MainActor func apply(to target: PickerTarget, read: () -> PickerText?) async -> Bool {
        await CheckedEdit(input: input, range: range, replacement: replacement, result: result)
            .apply(to: target, read: read)
    }
}

/// One approved change with separate post-insertion and restored caret positions.
struct CheckedEdit {
    let input: PickerText
    let range: NSRange
    let replacement: String
    let result: PickerText
}

extension CheckedEdit {
    init?(input: PickerText, finding: Finding, option: Int = 0) {
        let range = finding.range
        let caret = input.range.location
        let choices = finding.choices
        guard choices.indices.contains(option) else { return nil }
        let replacement = choices[option]
        guard input.selected.isEmpty, range.location >= 0, range.length > 0,
              range.location <= input.value.utf16.count, range.length <= input.value.utf16.count - range.location,
              let span = Range(range, in: input.value), input.value[span] == finding.original,
              caret <= range.location || caret >= NSMaxRange(range),
              !replacement.isEmpty, replacement.utf16.count <= (finding.rule == "Personal" ? 40 : 20),
              // Joiners inside words count as control characters.
              !replacement.unicodeScalars.contains(where: { $0 != "\u{200C}" && $0 != "\u{200D}" && CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        let value = input.value.replacingCharacters(in: span, with: replacement)
        let position = caret <= range.location ? caret : caret + replacement.utf16.count - range.length
        guard let result = PickerText(value, range: NSRange(location: position, length: 0)) else { return nil }
        // Keep shared text and its styling in the editor. Leave at least
        // one character on each side of the edit for an atomic replacement.
        var removed = finding.original[...]
        var inserted = replacement[...]
        var start = range.location
        while removed.count > 1, inserted.count > 1, removed.first == inserted.first {
            start += removed.removeFirst().utf16.count
            inserted.removeFirst()
        }
        while removed.count > 1, inserted.count > 1, removed.last == inserted.last {
            removed.removeLast()
            inserted.removeLast()
        }
        self.init(input: input, range: NSRange(location: start, length: removed.utf16.count),
                  replacement: String(inserted), result: result)
    }

    /// Re-read the target on each field notification before delivering the edit.
    /// Only the original caret may remain pending. A new caret, a different
    /// value or a lost target invalidates this approval permanently.
    @MainActor func confirmSelection(changes: AsyncStream<Void>, read: () -> PickerText?) async -> Bool {
        var notifications = changes.makeAsyncIterator()
        while !Task.isCancelled, let current = read(), current.value.utf16.elementsEqual(input.value.utf16) {
            if current.range == range { return true }
            guard current.range == input.range, await notifications.next() != nil else { return false }
        }
        return false
    }

    func canRestoreSelection(_ current: PickerText) -> Bool {
        (current.range == input.range || current.range == range) &&
            current.value.utf16.elementsEqual(input.value.utf16)
    }

    @MainActor private func waitForSelection(in target: PickerTarget, read: () -> PickerText?) async -> Bool {
        let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observer = AXFieldObserver(pid: target.pid, element: target.element) { continuation.yield() }
        if observer == nil { continuation.finish() }
        // A silent editor must never hold an approval for a future selection.
        let expiry = Task {
            try await Task.sleep(for: .seconds(1))
            continuation.finish()
        }
        defer {
            expiry.cancel()
            continuation.finish()
            withExtendedLifetime(observer) {}
        }
        // The first read also covers a selection published during registration.
        return await confirmSelection(changes: changes, read: read)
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
        guard !units.isEmpty, units.count <= RewriteSource.limit,
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false),
              let selection = PickerText(input.value, range: range) else { return false }
        for event in [down, up] {
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.setIntegerValueField(.eventSourceUserData, value: TextInserter.injectedMarker)
            // Verify long sentence payloads before touching the editor's selection.
            // Never split an accepted rewrite into partially applied keystrokes.
            if units.count > 20 {
                var buffer = [UInt16](repeating: 0, count: units.count)
                var count = 0
                event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &count,
                                               unicodeString: &buffer)
                guard count == units.count, buffer == units else { return false }
            }
        }
        guard !Task.isCancelled, read() == input, select(range) else { return false }

        let confirmed: Bool
        if AccessibilityBridge.selectedRange(of: field) == input.range {
            confirmed = await waitForSelection(in: target, read: read)
        } else {
            confirmed = read() == selection
        }
        guard confirmed, !Task.isCancelled else {
            // Chromium may still have our selection queued. Queue the original
            // caret behind it only in the unchanged target, before posting any
            // key. Never move a user-selected caret or undo a delivered edit.
            if let current = read(), canRestoreSelection(current) { _ = select(input.range) }
            return false
        }
        down.postToPid(target.pid)
        up.postToPid(target.pid)

        var state = Readback.pending
        for delay in [8, 16, 32, 64] {
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled, let current = read() else { return false }
            state = readback(current)
            if state != .pending { break }
        }
        // If an edit in the middle is still pending, wait for the editor's
        // actual publication. A new key, click or focus change cancels the
        // owning review task. Never post another edit or guess an offset.
        if state == .pending, result.range != insertionEnd {
            let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            guard let observer = AXFieldObserver(pid: target.pid, element: field, handler: {
                continuation.yield()
            }) else { return false }
            defer { continuation.finish(); withExtendedLifetime(observer) {} }
            continuation.yield() // Cover publication during observer setup.
            for await _ in events {
                guard !Task.isCancelled, let current = read() else { return false }
                state = readback(current)
                if state != .pending { break }
            }
        }
        guard !Task.isCancelled else { return false }
        if state == .accepted { return true }
        guard state == .restoreCaret, select(result.range) else { return false }
        for delay in [0, 8, 16, 32] {
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled, let now = read() else { return false }
            switch readback(now) {
            case .accepted: return true
            case .restoreCaret: continue
            case .pending, .stale: return false
            }
        }
        return false
    }

    enum Readback { case pending, accepted, restoreCaret, stale }

    private var insertionEnd: NSRange {
        NSRange(location: range.location + replacement.utf16.count, length: 0)
    }

    func readback(_ current: PickerText) -> Readback {
        if current.value == input.value && current.range == range { return .pending }
        guard current.value == result.value else { return .stale }
        if current.range == result.range { return .accepted }
        return current.range == insertionEnd ? .restoreCaret : .stale
    }
}
