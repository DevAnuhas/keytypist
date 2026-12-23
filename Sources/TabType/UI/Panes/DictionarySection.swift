import SwiftUI

struct DictionarySection: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var original = ""
    @State private var preferred = ""
    @State private var kind = WritingRule.Kind.term

    private var rule: WritingRule {
        WritingRule(original: original.trimmingCharacters(in: .whitespaces),
                    preferred: preferred.trimmingCharacters(in: .whitespaces), kind: kind)
    }

    var body: some View {
        Section("Personal dictionary") {
            Text("Suggest your preferred terms and style in English review. Only you apply changes.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Rule", selection: $kind) {
                Text("Terminology").tag(WritingRule.Kind.term)
                Text("Style").tag(WritingRule.Kind.style)
            }.pickerStyle(.segmented)
            HStack {
                TextField("Original", text: $original, prompt: Text("Original")).textFieldStyle(.roundedBorder).labelsHidden()
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                TextField("Preferred", text: $preferred, prompt: Text("Preferred")).textFieldStyle(.roundedBorder).labelsHidden()
                Button("Add") {
                    settings.writingRules.append(rule)
                    original = ""
                    preferred = ""
                }
                .disabled(!rule.valid || settings.writingRules.count >= 100 ||
                          settings.writingRules.contains { $0.original.lowercased() == rule.original.lowercased() })
            }
            Text("Up to 100 rules. Use words or short phrases of up to 40 characters.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(settings.writingRules, id: \.original) { item in
                HStack {
                    Text(item.original + " → " + item.preferred)
                    Spacer()
                    Text(item.kind.rawValue).font(.caption).foregroundStyle(.secondary)
                    Button("Remove") { settings.writingRules.removeAll { $0 == item } }
                }
            }
        }
    }
}

/// Everything learned from review, in one list the writer can edit.
struct LearningSection: View {
    @EnvironmentObject private var settings: AppSettings

    private var total: Int { settings.corrections.count + settings.rejections.count }

    var body: some View {
        Section("Learning") {
            Toggle("Learn corrections I approve", isOn: $settings.learnCorrections)
            Text("After you approve the same choice twice, KeyTypist offers it first. If macOS doesn't know the original word, Fix typos automatically can use your correction too. Undo or Ignore forgets it. Saves up to 200 on this Mac.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Remember rejected spellings", isOn: $settings.learnRejections)
            Text("Saves up to 100 words you undo or ignore on this Mac. After two rejections, KeyTypist keeps your spelling.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if total > 0 {
                DisclosureGroup("What KeyTypist learned (\(total))") {
                    ForEach(settings.corrections.keys.sorted(), id: \.self) { word in
                        if let item = settings.corrections[word] {
                            row(word + " → " + item.replacement, item.preferred ? "Preferred" : "Approved once",
                                forget: "Forget correction for \(word)") { settings.reversed(word) }
                        }
                    }
                    ForEach(settings.rejections.keys.sorted(), id: \.self) { word in
                        row(word, settings.learnedWords.contains(word) ? "Kept as typed" : "Rejected once",
                            forget: "Forget \(word)") { settings.forget(word) }
                    }
                    Button("Clear everything learned", role: .destructive) { settings.clearLearned() }
                }
            }
            Text("Turning off a setting clears what it saved.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func row(_ title: String, _ status: String, forget: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(verbatim: title).lineLimit(1).truncationMode(.middle).help(title)
            Spacer()
            Text(status).font(.caption).foregroundStyle(.secondary)
            Button("Forget", action: action).accessibilityLabel(forget)
        }
    }
}
