import AppKit
import SwiftUI

/// Nonactivating panels leave keyboard focus and undo ownership with the editor.
@MainActor final class ReviewPanel {
    enum Action: Equatable { case open(Int), apply, ignore, protect, details, close }

    /// Only an explicitly opened card owns keys. Return and digits always
    /// belong to the editor. Never use the observation tap to accept an edit.
    static func shortcuts(index: Int, total: Int, canProtect: Bool) -> [KeyBinding: Action] {
        var keys: [KeyBinding: Action] = [.escape: .close, .tab: .apply]
        if total > 1 { keys[.shiftTab] = .open((index + 1) % total) }
        let chord: CGEventFlags = [.maskControl, .maskAlternate]
        keys[KeyBinding(keyCode: 34, flags: chord)] = .ignore
        keys[KeyBinding(keyCode: 44, flags: chord)] = .details
        if canProtect { keys[KeyBinding(keyCode: 45, flags: chord)] = .protect }
        return keys
    }

    private(set) var bindings: [KeyBinding: Action] = [:]
    private var perform: ((Action) -> Void)?
    func handle(_ key: KeyBinding) -> Bool {
        guard let action = bindings[key], let perform else { return false }
        perform(action)
        return true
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

    func show(_ findings: [Finding], at index: Int?, field: AXUIElement, details: Bool = false, action: @escaping (Action) -> Void) {
        hide()
        let frame = AccessibilityBridge.elementFrame(of: field)
        let caret = AccessibilityBridge.caretRect(of: field)
        func bounds(_ item: Finding) -> CGRect? {
            guard let rect = AccessibilityBridge.boundsForRange(field, location: item.location, length: item.length),
                  (2...500).contains(rect.width), (7...60).contains(rect.height),
                  frame?.insetBy(dx: -3, dy: -3).contains(rect) == true,
                  caret.map({ rect.height < 1.6 * $0.height || $0.height < 7 }) ?? true else { return nil }
            return rect
        }

        if let index {
            let item = findings[index]
            guard let rect = bounds(item) ?? caret ?? frame else { return }
            present(ReviewCard(item: item, index: index, total: findings.count, details: details, action: action), by: rect)
            expanded = visible
            if expanded {
                perform = action
                bindings = Self.shortcuts(index: index, total: findings.count, canProtect: item.exception != nil)
            }
            return
        }
        if findings.isEmpty {
            if let rect = caret ?? frame {
                present(Text("No suggestions for this paragraph").font(.callout).padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)), by: rect)
            }
            return
        }
        for (i, issue) in findings.prefix(8).enumerated() {
            guard let rect = bounds(issue) else { continue }
            let mark = Button { action(.open(i)) } label: {
                Capsule().fill(issue.label == "Spelling" ? Color.red : Color.blue)
                    .frame(width: max(8, rect.width), height: 2)
                    .padding(.vertical, 2).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Review " + issue.label.lowercased())
            present(mark, by: rect, underline: true)
        }
        if !visible, let rect = caret ?? frame {
            let indicator = Button { action(.open(0)) } label: {
                Label(String(findings.count), systemImage: "text.badge.checkmark")
                    .font(.callout.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.regularMaterial, in: Capsule())
            }.buttonStyle(.plain).accessibilityLabel("Review paragraph")
            present(indicator, by: rect)
        }
    }

    private func present<V: View>(_ view: V, by rect: CGRect, underline: Bool = false) {
        if let window = SuggestionWindow.make(view, by: rect, underline: underline) { windows.append(window) }
    }
}

@MainActor enum SuggestionWindow {
    static func make<V: View>(_ view: V, by rect: CGRect, underline: Bool = false) -> NSPanel? {
        let anchor = NSRect(x: rect.minX, y: NSScreen.primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(anchor) }) else { return nil }
        let area = screen.visibleFrame.insetBy(dx: 5, dy: 5)
        let content = ClickableHostingView(rootView: view)
        let size = content.fittingSize
        var origin = NSPoint(x: anchor.minX, y: anchor.minY - size.height - 5)
        if underline {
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

struct ReviewCard: View {
    let item: Finding
    let index: Int
    let total: Int
    let details: Bool
    let action: (ReviewPanel.Action) -> Void

    private var proposed: String {
        let value = item.replacement
        return value.last == " " ? String(value.dropLast()) + "␣" : value
    }

    private func tool(_ symbol: String, _ title: String, _ hint: String, _ command: ReviewPanel.Action) -> some View {
        Button { action(command) } label: {
            Image(systemName: symbol).frame(width: 20, height: 20).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title).help(title + "  " + hint)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(verbatim: item.original).strikethrough().foregroundStyle(.secondary)
                    .font(.callout).lineLimit(2).truncationMode(.middle).help(item.original)
                Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                Button { action(.apply) } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: proposed).fontWeight(.semibold)
                        Image(systemName: "arrow.right.to.line").font(.caption)
                    }
                    .padding(.horizontal, 6).frame(minHeight: 24)
                    .foregroundStyle(.white).background(Color(red: 0.02, green: 0.44, blue: 0.36), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain).layoutPriority(1)
                .accessibilityLabel("Apply").accessibilityValue(proposed).help("Apply with Tab")
                Spacer(minLength: 0)
                tool("xmark", "Close", "Esc", .close).foregroundStyle(.secondary)
            }
            if details {
                Text(item.label).font(.caption.bold()).padding(.top, 3)
                Text(verbatim: item.message.replacingOccurrences(of: "`", with: ""))
                    .font(.callout).fixedSize(horizontal: false, vertical: true).padding(.bottom, 3)
            }
            HStack(spacing: 6) {
                tool(details ? "info.circle.fill" : "info.circle", "Explanation", "⌃⌥/", .details)
                Button("Ignore") { action(.ignore) }.buttonStyle(.plain).help("Ignore  ⌃⌥I")
                if item.exception != nil {
                    tool("text.badge.plus", "Never correct", "⌃⌥N", .protect)
                }
                Spacer(minLength: 0)
                if total > 1 {
                    Button { action(.open((index + 1) % total)) } label: {
                        HStack(spacing: 5) {
                            Text("\(index + 1)/\(total)").monospacedDigit()
                            Text("⇧⇥").fontWeight(.medium)
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    .buttonStyle(.plain).accessibilityLabel("Next suggestion").help("Next suggestion  ⇧⇥")
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 9).padding(.vertical, 7)
        .frame(width: 234)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.12)))
    }
}
