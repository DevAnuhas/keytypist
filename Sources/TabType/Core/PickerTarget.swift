import AppKit
import Carbon.HIToolbox

/// A transient target for one request. Two identical strings in different
/// fields (or at two positions in the same field) must never be interchangeable.
struct PickerTarget: Equatable {
    let pid: pid_t
    let element: AXUIElement
    let window: AXUIElement
    let page: URL?
    let input: PickerText

    func sameDestination(as other: Self) -> Bool {
        pid == other.pid && CFEqual(element, other.element) && CFEqual(window, other.window) && page == other.page
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sameDestination(as: rhs) && lhs.input == rhs.input
    }
}

/// Text an input method hasn't committed yet belongs to the input method. Never
/// edit around it or take the keys it uses.
enum InputComposition {
    private static let attribute = "AXTextInputMarkedRange"

    /// The uncommitted range. WebKit has no value here between words.
    static func marked(in element: AXUIElement) -> NSRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: max(0, range.length))
    }

    /// Chromium doesn't offer the attribute, so nothing there can confirm that
    /// a word is finished.
    private static func reports(_ element: AXUIElement) -> Bool {
        var names: CFArray?
        return AXUIElementCopyAttributeNames(element, &names) == .success &&
            (names as? [String])?.contains(attribute) == true
    }

    @MainActor static var usesInputMethod: Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let type = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return true }
        return !CFEqual(Unmanaged<CFString>.fromOpaque(type).takeUnretainedValue(), kTISTypeKeyboardLayout)
    }

    /// Input methods choose words with the number row and Return, so the word
    /// picker stays closed. Review can open between words when the editor
    /// confirms that nothing is being composed.
    @MainActor static func allows(_ element: AXUIElement, review: Bool) -> Bool {
        guard marked(in: element)?.length ?? 0 == 0 else { return false }
        return !usesInputMethod || (review && reports(element))
    }
}

/// Carbon may deliver a hotkey before the listen-only tap observes the same
/// keydown. Releasing the picker immediately must not turn it into a new edit.
struct PickerPress {
    let binding: KeyBinding
    let handledAt: UInt64

    func covers(keyCode: Int64, flags: CGEventFlags, timestamp: UInt64) -> Bool {
        timestamp <= handledAt && binding.matches(keyCode: keyCode, flags: flags)
    }
}
