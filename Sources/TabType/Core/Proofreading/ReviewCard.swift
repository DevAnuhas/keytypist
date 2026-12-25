import SwiftUI
import TabTypeKit

extension Finding.Kind {
    var mark: Color {
        self == .correction ? Color(red: 0.93, green: 0.22, blue: 0.31) : Color(red: 0.98, green: 0.51, blue: 0.08)
    }

    func ink(_ scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.correction, .dark): Color(red: 1, green: 0.49, blue: 0.54)
        case (.correction, _): Color(red: 0.76, green: 0.11, blue: 0.21)
        case (.suggestion, .dark): Color(red: 1, green: 0.69, blue: 0.31)
        case (.suggestion, _): Color(red: 0.66, green: 0.31, blue: 0.02)
        }
    }

    var icon: String { self == .correction ? "exclamationmark.circle.fill" : "sparkles" }
}

private let acceptColor = Color(red: 0.02, green: 0.43, blue: 0.35)

struct ReviewCount: View {
    let items: [Finding]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 7) {
            ForEach([Finding.Kind.correction, .suggestion], id: \.self) { kind in
                let count = items.filter { $0.kind == kind }.count
                if count > 0 {
                    Label(String(count), systemImage: kind.icon).foregroundStyle(kind.ink(scheme))
                }
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(.background, in: Capsule())
    }
}

private struct PanelButtonStyle: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background(.primary.opacity(configuration.isPressed ? 0.12 : hovered ? 0.06 : 0),
                        in: RoundedRectangle(cornerRadius: 5))
            .onHover { hovered = $0 }
    }
}

private extension View {
    func cardSurface(width: CGFloat) -> some View {
        self.font(.system(size: 13)).buttonStyle(PanelButtonStyle())
            .frame(width: width)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.12)))
    }
}

private struct IconButton: View {
    let symbol: String
    let title: String
    let hint: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                .frame(width: 22, height: 22)
        }.accessibilityLabel(title).help(hint)
    }
}

private func display(_ text: String) -> String {
    text.last == " " ? String(text.dropLast()) + "␣" : text
}

struct SentenceCard: View {
    let correction: SentenceCorrection
    let width: CGFloat
    let action: (ReviewPanel.Action) -> Void
    @Environment(\.colorScheme) private var scheme

    private var sentence: some View {
        var text = AttributedString(correction.text)
        for highlight in correction.highlights {
            guard let range = Range(highlight, in: correction.text),
                  let start = AttributedString.Index(range.lowerBound, within: text),
                  let end = AttributedString.Index(range.upperBound, within: text) else { continue }
            text[start..<end].font = .system(size: 14, weight: .semibold)
            text[start..<end].backgroundColor = Color.mint.opacity(scheme == .dark ? 0.25 : 0.22)
        }
        return Text(text).font(.system(size: 14)).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .vertical) {
                sentence
                ScrollView { sentence.padding(.trailing, 8) }.frame(height: 180)
            }
            .frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 13).padding(.vertical, 11)
            Divider()
            HStack(spacing: 4) {
                Button { action(.open(0)) } label: {
                    let count = correction.issues.count
                    Text(count == 1 ? "Review change" : "Review \(count) changes")
                        .padding(.horizontal, 5).frame(height: 24)
                }.foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { action(.applySentence) } label: {
                    HStack(spacing: 6) {
                        Text("Apply").fontWeight(.semibold)
                        Text("Tab").font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.6)))
                    }
                    .padding(.horizontal, 9).frame(height: 24)
                    .foregroundStyle(.white).background(acceptColor, in: RoundedRectangle(cornerRadius: 6))
                }.accessibilityLabel("Apply sentence").help("Apply sentence  Tab")
                IconButton(symbol: "xmark", title: "Dismiss", hint: "Dismiss  Esc") { action(.close) }
            }
            .font(.system(size: 12)).padding(.horizontal, 7).padding(.vertical, 6)
        }.cardSurface(width: width)
    }
}

struct ReviewCard: View {
    let items: [Finding]
    let index: Int
    let mode: ReviewPanel.Mode
    let canRewrite: Bool
    var document: String?
    var skipped = 0
    let action: (ReviewPanel.Action) -> Void
    @Environment(\.colorScheme) private var scheme
    private var item: Finding { items[index] }

    private var showsList: Bool { document == nil ? mode == .overview : mode == .card }

    private var header: some View {
        HStack(spacing: 1) {
            Label(item.label, systemImage: item.kind.icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(item.kind.ink(scheme))
                .accessibilityLabel((item.kind == .correction ? "Correction, " : "Suggestion, ") + item.label)
            Spacer(minLength: 2)
            if items.count > 1 {
                IconButton(symbol: "chevron.left", title: "Previous suggestion", hint: "Previous suggestion") {
                    action(.open((index + items.count - 1) % items.count))
                }
                Button { action(.overview) } label: {
                    HStack(spacing: 4) {
                        Text("\(index + 1)/\(items.count)").monospacedDigit()
                        Image(systemName: showsList ? "chevron.up" : "chevron.down").font(.system(size: 8))
                    }.padding(.horizontal, 4).frame(height: 22)
                }
                .accessibilityLabel(document != nil && showsList ? "Collapse suggestions" : "Review all").accessibilityValue("\(index + 1) of \(items.count)")
                .help(showsList ? "Collapse suggestions  ⌃⌥L" : "Review all  ⌃⌥L")
                IconButton(symbol: "chevron.right", title: "Next suggestion", hint: "Next suggestion  ⇧⇥") {
                    action(.open((index + 1) % items.count))
                }
            }
            IconButton(symbol: "xmark", title: "Close", hint: "Close  Esc") { action(.close) }
        }
        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        .padding(.leading, 11).padding(.trailing, 5).padding(.vertical, 3)
        .background(item.kind.mark.opacity(scheme == .dark ? 0.16 : 0.08))
    }

    private func change(_ option: Int, text: String) -> some View {
        let key = ["⇥", "⌥⇥", "⌥⇧⇥"][option]
        return Button { action(.apply(option)) } label: {
            HStack(spacing: 6) {
                if option == 0 {
                    Text(verbatim: display(item.original)).strikethrough()
                        .lineLimit(2).truncationMode(.middle).foregroundStyle(item.kind.ink(scheme))
                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                }
                HStack(spacing: 7) {
                    Text(verbatim: display(text)).fontWeight(.semibold)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(key).font(.system(size: 11, weight: .semibold)).opacity(0.88)
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .foregroundStyle(option == 0 ? .white : .primary)
                .background(option == 0 ? acceptColor : .primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                .layoutPriority(1)
                Spacer(minLength: 0)
            }.padding(.horizontal, 5).padding(.vertical, 2)
        }
        .accessibilityLabel(option == 0 ? "Apply" : "Apply alternative \(option)")
        .accessibilityValue("\(item.original) to \(display(text))")
        .help("\(item.original) → \(display(text))  \(key)")
    }

    private var overview: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items.indices, id: \.self) { i in
                        let issue = items[i]
                        Button { action(.open(i)) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: issue.kind.icon).foregroundStyle(issue.kind.ink(scheme))
                                    .frame(width: 14)
                                Text(verbatim: display(issue.original)).foregroundStyle(.secondary)
                                Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                                Text(verbatim: display(issue.replacement)).fontWeight(.medium).layoutPriority(1)
                                Spacer(minLength: 0)
                                if index == i { Image(systemName: "checkmark").font(.caption2) }
                            }
                            .padding(.horizontal, 6).lineLimit(1).frame(height: 28)
                            .background(index == i ? issue.kind.mark.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 5))
                        }
                        .accessibilityLabel("Review suggestion \(i + 1)")
                        .accessibilityValue("\(issue.label), \(issue.original) to \(issue.replacement)")
                        .help("\(issue.label) • \(issue.original) → \(issue.replacement)")
                    }
                }
            }
            .onAppear { reader.scrollTo(index, anchor: .center) }
        }
        .frame(height: CGFloat(min(items.count, 5)) * 28).font(.system(size: 12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let document, let range = Range(item.range, in: document) {
                let prefix = document[..<range.lowerBound]
                let line = prefix.lazy.filter(\.isNewline).count + 1
                let before = prefix.suffix(42).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? ""
                let after = document[range.upperBound...].prefix(54).prefix { !$0.isNewline }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("Document", systemImage: "doc.text").font(.headline)
                        Spacer()
                        Text("Paragraph \(line)").font(.caption).foregroundStyle(.secondary)
                    }
                    (Text(verbatim: String(before)) + Text(verbatim: item.original).bold().underline() +
                        Text(verbatim: String(after)))
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    if skipped > 0 {
                        Text("Skipped \(skipped) long or unsupported passages").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(11)
            }
            header
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(item.choices.enumerated()), id: \.offset) { i, choice in
                    change(i, text: choice)
                }
                if mode == .explanation {
                    Text(verbatim: item.message.replacingOccurrences(of: "`", with: ""))
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 5).padding(.vertical, 4)
                }
                if showsList && items.count > 1 {
                    Divider().padding(.vertical, 4)
                    overview
                }
            }.padding(.horizontal, 6).padding(.vertical, 5)
            Divider().opacity(0.6)
            HStack(spacing: 1) {
                Button { action(.details) } label: {
                    Text(mode == .explanation ? "Hide why" : "Why?").padding(.horizontal, 5).frame(height: 22)
                }.accessibilityLabel("Explanation").help("Explanation  ⌃⌥/")
                Button { action(.ignore) } label: {
                    Text("Ignore").padding(.horizontal, 5).frame(height: 22)
                }.help("Ignore  ⌃⌥I")
                if item.exception != nil {
                    IconButton(symbol: "text.badge.plus", title: "Never correct", hint: "Never correct  ⌃⌥N") {
                        action(.protect)
                    }
                }
                Spacer(minLength: 0)
                if canRewrite {
                    Button { action(.styles) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "wand.and.stars")
                            Text("Rewrite").fontWeight(.medium)
                        }.padding(.horizontal, 5).frame(height: 22)
                    }.accessibilityLabel("Rewrite").help("Rewrite sentence • Concise  ⌃⌥R")
                }
            }.font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.horizontal, 6).padding(.vertical, 2)
            if document != nil {
                Divider()
                Text("⇥ Apply     ⇧⇥ Next     ⌃⌥I Ignore     Esc Close")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(10)
            }
        }.cardSurface(width: document == nil ? 254 : 288)
    }
}

struct RewriteCard: View {
    let source: RewriteSource
    let mode: ReviewPanel.Mode
    let back: Int?
    var mixed = false
    let modelReady: Bool
    var canSwitch = false
    let action: (ReviewPanel.Action) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 5) {
                if let back {
                    IconButton(symbol: "chevron.left", title: "Back to suggestion", hint: "Back to suggestion") {
                        action(.open(back))
                    }
                }
                Label(source.selection ? "Rewrite selection" : source.wholeParagraph ? "Rewrite paragraph" : "Rewrite sentence", systemImage: "wand.and.stars")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Finding.Kind.suggestion.ink(scheme))
                Spacer()
                if canSwitch {
                    Button(source.wholeParagraph ? "Sentence" : "Paragraph") { action(.switchScope) }
                        .font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
                        .help("Switch scope  ⌃⌥⇧R")
                }
                IconButton(symbol: "xmark", title: "Close", hint: "Close  Esc") { action(.close) }
            }
            if back == nil && !source.selection && mode == .styles {
                Label(mixed ? "No issues found in the English" : "No issues found in this paragraph", systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if case .preview(_, let result) = mode {
                ViewThatFits(in: .vertical) {
                    comparison(result)
                    ScrollView { comparison(result) }.frame(height: 225)
                }.frame(maxHeight: 225).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(verbatim: source.text).foregroundStyle(.secondary)
                    .font(.callout).lineLimit(5)
            }
            if modelReady {
                HStack(spacing: 4) {
                    ForEach(source.styles, id: \.self) { style in
                        Button { action(.rewrite(style)) } label: {
                            Text(source.label(style)).font(.system(size: 11, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: 24)
                                .background(style == mode.style ? Finding.Kind.suggestion.mark.opacity(0.19) : .primary.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 6))
                        }.help("Rewrite in this style  ⇧⇥")
                    }
                }
            } else {
                Text("Choose a local model in Settings to rewrite sentences.").font(.callout)
            }
            switch mode {
            case .writing:
                HStack { ProgressView().controlSize(.small); Text("Rewriting on this Mac…").font(.callout) }
            case .preview:
                HStack {
                    Text("Check the meaning").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { action(.applyRewrite) } label: {
                        Text("Replace  ⇥").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 6)
                            .background(acceptColor, in: RoundedRectangle(cornerRadius: 6))
                    }.accessibilityLabel(source.selection ? "Replace selection" : source.wholeParagraph ? "Replace paragraph" : "Replace sentence").help("Replace  Tab")
                }
            case .blocked(_, let risk):
                Label("Could change \(risk). Your text was left alone.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(Finding.Kind.suggestion.ink(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            case .unavailable:
                Text("No suitable rewrite. Try another style.").font(.callout)
            default:
                if modelReady {
                    Text(source.selection ? "⌃⌥R Shorter • ⇧⇥ Change style" : "⌃⌥R for concise • ⇧⇥ to change style").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.padding(11).cardSurface(width: source.wholeParagraph ? 322 : 294)
    }

    private func comparison(_ result: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Before").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            changed(source.text, comparedTo: result, removed: true)
            Text("After").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            changed(result, comparedTo: source.text, removed: false)
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func changed(_ value: String, comparedTo other: String, removed: Bool) -> Text {
        let words = value.components(separatedBy: " ")
        let prior = other.components(separatedBy: " ")
        let changed = Set(words.difference(from: prior).insertions.compactMap { edit -> Int? in
            if case .insert(let index, _, _) = edit { return index }
            return nil
        })
        var result = AttributedString()
        for (index, word) in words.enumerated() {
            if index > 0 { result += AttributedString(" ") }
            var token = AttributedString(word)
            if changed.contains(index) {
                token.backgroundColor = (removed ? Color.red : Color.green).opacity(scheme == .dark ? 0.26 : 0.15)
                if removed { token.strikethroughStyle = .single }
                else { token.inlinePresentationIntent = .stronglyEmphasized }
            }
            result += token
        }
        return Text(result).accessibilityLabel(value)
    }
}
