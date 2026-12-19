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
            Toggle("Remember rejected spellings on this Mac", isOn: $settings.learnRejections)
            Text("Save up to 100 words you undo or ignore. After two rejections, keep your spelling. Turning this off clears the list.")
                .font(.caption).foregroundStyle(.secondary)
            if !settings.rejections.isEmpty {
                DisclosureGroup("Saved words (\(settings.rejections.count))") {
                    ForEach(settings.rejections.keys.sorted(), id: \.self) { word in
                        HStack {
                            Text(verbatim: word)
                            Spacer()
                            Text(settings.learnedWords.contains(word) ? "Protected" : "Once")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("Forget") { settings.forget(word) }
                        }
                    }
                    Button("Clear saved words", role: .destructive) { settings.clearRejections() }
                }
            }
        }
    }
}
