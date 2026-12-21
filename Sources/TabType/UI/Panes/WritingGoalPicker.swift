import SwiftUI

struct WritingGoalPicker: View {
    @Binding var selection: WritingGoal?
    var forApp = false

    var body: some View {
        Picker("Writing goal", selection: $selection) {
            Text(forApp ? "Use Default" : "Automatic").tag(WritingGoal?.none)
            ForEach(WritingGoal.allCases, id: \.self) { goal in
                Text(goal.rawValue).tag(Optional(goal))
            }
        }
        Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var detail: String {
        switch selection {
        case .casual: "Suggest up to two words and show one issue at a time as you type. Open review for the full list."
        case .professional: "Check for wordy phrases and tone in addition to spelling and grammar."
        case .technical: "Protect commands and identifiers. Suggest corrections in the surrounding prose."
        case nil: forApp
            ? "Use the default from Text Tools. Website goals take priority."
            : "Use Casual in supported chats and Professional in mail. Other apps keep their usual settings. Set exceptions in Apps."
        }
    }
}

struct WebsiteGoals: View {
    @Binding var sites: [String: WritingGoal]
    @State private var input = ""
    @State private var choice = WritingGoal.professional

    var body: some View {
        Section("Writing goals") {
            Text("Choose a goal for a domain and its subdomains on this Mac. The closest match wins. Disabled sites stay disabled.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Domain or URL", text: $input)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            HStack {
                Picker("Goal", selection: $choice) {
                    ForEach(WritingGoal.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Spacer()
                Button(domain.flatMap { sites[$0] } == nil ? "Add" : "Update", action: save)
                    .disabled(domain == nil)
            }
            ForEach(sites.keys.sorted(), id: \.self) { host in
                HStack {
                    Text(verbatim: host).lineLimit(1).truncationMode(.middle).help(host)
                    Spacer()
                    Picker("Goal for \(host)", selection: $sites[host]) {
                        ForEach(WritingGoal.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }.labelsHidden().fixedSize()
                    Button { sites[host] = nil } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Remove goal for \(host)")
                }
            }
        }
    }

    private var domain: String? { WritingGoals.domain(input) }

    private func save() {
        guard let domain else { return }
        sites[domain] = choice
        input = ""
    }
}
