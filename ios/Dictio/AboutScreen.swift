import SwiftUI

struct AboutScreen: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsClear = false

    private var edition: Edition { Lexicon.shared.edition }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Keep recent words", isOn: Binding(get: { library.recordsRecent }, set: library.setRecordsRecent)).tint(.green)
                    Button("Clear recent words", role: .destructive) { confirmsClear = true }
                        .disabled(library.recent.isEmpty)
                        .confirmationDialog("Clear all recent words?", isPresented: $confirmsClear) {
                            Button("Clear recent words", role: .destructive) { library.clearRecent() }
                        } message: {
                            Text("Saved words are not affected.")
                        }
                } footer: {
                    Text("Recent and saved words are stored only on this device. Saved words are part of your device backup. Recent words are not.")
                }
                Section("Privacy") {
                    Text("Dictio does not use the network. It has no account, no analytics and no ads. Links open in your browser, and only when you tap them.")
                    Link("Privacy policy", destination: URL(string: "https://github.com/amanthanvi/dictio/blob/main/docs/privacy.md")!)
                }
                Section {
                    Link("Get support on GitHub", destination: URL(string: "https://github.com/amanthanvi/dictio/issues")!)
                } footer: {
                    Text("Issues are public. Leave out personal details.")
                }
                Section("Dictionary") {
                    LabeledContent("Edition", value: edition.edition)
                    LabeledContent("Words and phrases", value: edition.headwords.formatted())
                    LabeledContent("Other forms", value: edition.forms.formatted())
                }
                Section("Sources") {
                    Link("Wiktionary, CC BY-SA 4.0", destination: URL(string: "https://en.wiktionary.org")!)
                    Link("Open English WordNet, CC BY 4.0", destination: URL(string: "https://en-word.net")!)
                    NavigationLink("Notices") { NoticesScreen() }
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }
            }
            .navigationTitle("About Dictio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } }
            }
        }
    }
}

private struct NoticesScreen: View {
    private var text: String {
        Bundle.main.url(forResource: "NOTICES", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    var body: some View {
        ScrollView {
            Text(text).font(.footnote).textSelection(.enabled).frame(maxWidth: 640, alignment: .leading).padding(20)
        }
        .navigationTitle("Notices")
    }
}
