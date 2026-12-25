import AppKit
import SwiftUI
import TabTypeKit

/// Nonactivating panels leave keyboard focus and undo ownership with the editor.
@MainActor final class ReviewPanel {
    enum Action: Equatable {
        case open(Int), apply(Int), applySentence, ignore, protect, details, overview, close
        case styles, switchScope, rewrite(RewriteStyle), applyRewrite
    }

    enum Mode: Equatable {
        case card, explanation, overview, styles
        case writing(RewriteStyle), preview(RewriteStyle, String), unavailable(RewriteStyle), blocked(RewriteStyle, String)

        var style: RewriteStyle? {
            switch self {
            case .writing(let style), .preview(let style, _), .unavailable(let style), .blocked(let style, _): return style
            default: return nil
            }
        }
    }

    /// A visible sentence preview takes only these keys. Return and digits stay in the editor.
    static let sentenceKeys: [KeyBinding: Action] = [.tab: .applySentence, .escape: .close]

    /// The other shortcuts are reserved for explicitly opened cards.
    static func shortcuts(index: Int, total: Int, canProtect: Bool, choices: Int = 1,
                          mode: Mode = .card, canRewrite: Bool = true, canSwitch: Bool = false, selection: Bool = false) -> [KeyBinding: Action] {
        var keys: [KeyBinding: Action] = [.escape: .close]
        let chord: CGEventFlags = [.maskControl, .maskAlternate]
        if canRewrite { keys[KeyBinding(keyCode: 15, flags: chord)] = .rewrite(.concise) }
        if canSwitch && (mode == .styles || mode.style != nil) {
            keys[KeyBinding(keyCode: 15, flags: chord.union(.maskShift))] = .switchScope
        }
        if let style = mode.style {
            let next: RewriteStyle = style == .concise ? .clear : style == .clear ? .friendly : .concise
            keys[.shiftTab] = .rewrite(selection ? next : style.next)
            if case .preview = mode { keys[.tab] = .applyRewrite }
            return keys
        }
        if mode == .styles && canRewrite { keys[.shiftTab] = .rewrite(selection ? .clear : .friendly) }
        guard total > 0, mode != .styles else { return keys }
        if total > 1 {
            keys[.shiftTab] = .open((index + 1) % total)
            keys[KeyBinding(keyCode: 37, flags: chord)] = .overview
        }
        keys[.tab] = .apply(0)
        if choices > 1 { keys[KeyBinding(keyCode: 48, flags: .maskAlternate)] = .apply(1) }
        if choices > 2 { keys[KeyBinding(keyCode: 48, flags: [.maskAlternate, .maskShift])] = .apply(2) }
        keys[KeyBinding(keyCode: 34, flags: chord)] = .ignore
        keys[KeyBinding(keyCode: 44, flags: chord)] = .details
        if canProtect { keys[KeyBinding(keyCode: 45, flags: chord)] = .protect }
        return keys
    }

    private(set) var bindings: [KeyBinding: Action] = [:]
    private var perform: ((Action) -> Bool)?
    func handle(_ key: KeyBinding) -> Bool {
        guard let action = bindings[key], let perform else { return false }
        return perform(action)
    }

    private var windows: [NSPanel] = []
    private(set) var expanded = false
    var visible: Bool { !windows.isEmpty }

    func hide() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        expanded = false
        bindings.removeAll()
        perform = nil
    }

    func show(_ findings: [Finding], at index: Int?, field: AXUIElement,
              mode: Mode = .card, source: RewriteSource? = nil, input: PickerText,
              document: DocumentReview? = nil, technical: Bool = false,
              modelReady: Bool = false, canSwitch: Bool = false,
              correction: SentenceCorrection? = nil, validate: @escaping () -> Bool,
              onAction: @escaping (Action) -> Void) {
        hide()
        func send(_ event: Action) -> Bool {
            guard validate() else { return false }
            onAction(event)
            return true
        }
        let action: (Action) -> Void = { _ = send($0) }
        let frame = AccessibilityBridge.elementFrame(of: field)
        let caret = AccessibilityBridge.caretRect(of: field)
        func bounds(_ item: Finding) -> CGRect? {
            guard let rect = AccessibilityBridge.boundsForRange(field, location: item.location, length: item.length),
                  (2...500).contains(rect.width), (7...60).contains(rect.height),
                  frame?.insetBy(dx: -3, dy: -3).contains(rect) == true,
                  caret.map({ rect.height < 1.6 * $0.height || $0.height < 7 }) ?? true else { return nil }
            return rect
        }

        if let correction, let rect = caret ?? frame {
            let width = min(370, max(270, frame?.width ?? 370))
            let card = SentenceCard(correction: correction, width: width, action: action)
            if let panel = SuggestionWindow.make(card, by: rect) {
                // A fading preview would still offer Tab after the shortcut has been released.
                panel.animationBehavior = .none
                windows.append(panel)
                expanded = true
                perform = send
                bindings = Self.sentenceKeys
                return
            }
        }

        if let index {
            let item = findings.indices.contains(index) ? findings[index] : nil
            guard let rect = item.flatMap(bounds) ?? caret ?? frame else { return }
            if let source, mode == .styles || mode.style != nil {
                let mixed = Proofreader.paragraph(input).map { MixedText($0.text).mixed } ?? false
                present(RewriteCard(source: source, mode: mode, back: item.map { _ in index }, mixed: mixed,
                                    modelReady: modelReady, canSwitch: canSwitch, action: action), by: rect)
            } else if item != nil {
                let card = ReviewCard(items: findings, index: index, mode: mode, canRewrite: source != nil,
                                      document: document == nil ? nil : input.value, skipped: document?.skipped ?? 0,
                                      action: action)
                if document != nil, let panel = SuggestionWindow.make(card, by: frame ?? rect, sidebar: true) {
                    windows.append(panel)
                } else { present(card, by: rect) }
            } else { return }
            expanded = visible
            if expanded {
                perform = send
                bindings = Self.shortcuts(index: index, total: findings.count, canProtect: item?.exception != nil,
                                          choices: item?.choices.count ?? 0, mode: mode,
                                          canRewrite: source != nil && modelReady, canSwitch: canSwitch,
                                          selection: source?.selection == true)
            }
            return
        }
        if findings.isEmpty {
            if let rect = caret ?? frame {
                let message: String
                if let document {
                    message = document.skipped == 0 ? "No more document suggestions" :
                        "No more suggestions. Skipped \(document.skipped) passages."
                } else if technical && TechnicalText.protected(input) {
                    message = "Technical writing protects commands and identifiers. Select the surrounding prose to rewrite it."
                } else if !input.selected.isEmpty {
                    message = MixedText(input.selected).mixed ? "Rewrites work on English only. Select an English sentence." :
                        Prose(input.selected).ranges.isEmpty ?
                        "Select up to five short English sentences (600 characters)." :
                        "Select text without links or code to protect them from changes."
                } else if Proofreader.paragraph(input).map({ MixedText($0.text).mixed }) == true {
                    message = "No suggestions. KeyTypist only checks the English here."
                } else if MixedText.hasOtherScript(input.value) {
                    message = "KeyTypist checks English only."
                } else { message = "No suggestions for this paragraph" }
                present(Text(message).font(.callout).frame(maxWidth: 264).fixedSize(horizontal: false, vertical: true).padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)), by: rect)
            }
            return
        }
        for (i, issue) in findings.prefix(8).enumerated() {
            guard let rect = bounds(issue) else { continue }
            let mark = Button { action(.open(i)) } label: {
                Capsule().fill(issue.kind.mark)
                    .frame(width: max(8, rect.width), height: 2.5)
                    .padding(.vertical, 2).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Review " + issue.label.lowercased())
            present(mark, by: rect, underline: true)
        }
        if !visible, let rect = caret ?? frame {
            let indicator = Button { action(.open(0)) } label: {
                ReviewCount(items: findings)
            }.buttonStyle(.plain).accessibilityLabel("Review paragraph")
            present(indicator, by: rect)
        }
    }

    private func present<V: View>(_ view: V, by rect: CGRect, underline: Bool = false) {
        if let window = SuggestionWindow.make(view, by: rect, underline: underline) { windows.append(window) }
    }
}

@MainActor enum SuggestionWindow {
    static func make<V: View>(_ view: V, by rect: CGRect, underline: Bool = false, sidebar: Bool = false) -> NSPanel? {
        let anchor = NSRect(x: rect.minX, y: NSScreen.primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(anchor) }) else { return nil }
        let area = screen.visibleFrame.insetBy(dx: 5, dy: 5)
        let content = ClickableHostingView(rootView: view)
        let size = content.fittingSize
        var origin = NSPoint(x: anchor.minX, y: anchor.minY - size.height - 5)
        if sidebar {
            origin.x = anchor.maxX + size.width + 8 <= area.maxX ? anchor.maxX + 8 : area.maxX - size.width
            origin.y = min(max(anchor.maxY - size.height, area.minY), area.maxY - size.height)
        } else if underline {
            origin.y = anchor.minY - 2
            guard area.contains(NSRect(origin: origin, size: size)) else { return nil }
        } else {
            if origin.y < area.minY { origin.y = anchor.maxY + 5 }
            origin.y = min(max(origin.y, area.minY), area.maxY - size.height)
            origin.x = min(max(origin.x, area.minX), area.maxX - size.width)
        }
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = !underline
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = content
        panel.orderFrontRegardless()
        return panel
    }
}

private final class ClickableHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
