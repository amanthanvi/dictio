import SwiftUI

struct AboutScreen: View {
    @Environment(\.dismiss) private var dismiss

    private var edition: Edition { Lexicon.shared.edition }

    var body: some View {
        NavigationStack {
            Form {
                Section("Dictionary") {
                    LabeledContent("Words and phrases", value: edition.headwords.formatted())
                    LabeledContent("Other forms", value: edition.forms.formatted())
                    LabeledContent("Edition", value: edition.edition)
                }
                Section {
                    NavigationLink {
                        PrivacyScreen()
                    } label: {
                        Label("Privacy & history", systemImage: "hand.raised")
                    }
                    Link(destination: URL(string: "https://github.com/amanthanvi/dictio/issues")!) {
                        Label("Get support on GitHub", systemImage: "arrow.up.right.square")
                    }
                } footer: {
                    Text("GitHub issues are public. Leave out personal details.")
                }
                Section("Looking up words") {
                    Text("Tap a word in a definition to read its meaning without leaving the entry.")
                    Text("Use ? for one missing letter, as in cr?ss. Use * for any number of letters, as in *ology.")
                }
                Section {
                    Link("Wiktionary, CC BY-SA 4.0", destination: URL(string: "https://en.wiktionary.org")!)
                    Link("Open English WordNet, CC BY 4.0", destination: URL(string: "https://en-word.net")!)
                    NavigationLink("Notices") { NoticesScreen() }
                } header: {
                    Text("Sources")
                } footer: {
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                       let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                        Text("Dictio \(version) (\(build))")
                    }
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

private struct PrivacyScreen: View {
    @Environment(Library.self) private var library

    var body: some View {
        Form {
            Section {
                Toggle("Keep recent words", isOn: Binding(get: { library.recordsRecent }, set: library.setRecordsRecent))
                    .disabled(!library.recentReady)
                    .tint(.green)
            } footer: {
                Text("Recent keeps the last 200 words you open on this device. Tap Clear in Recent to erase them. Only saved words go into device backups.")
                    .foregroundStyle(Color.quiet)
            }
            Section {
                Text("Searches stay on this device. Dictio has no account, ads or analytics. Links open in your browser when you tap them.")
                Link("Privacy policy", destination: URL(string: "https://github.com/amanthanvi/dictio/blob/main/docs/privacy.md")!)
            }
        }
        .navigationTitle("Privacy & history")
        .navigationBarTitleDisplayMode(.inline)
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
