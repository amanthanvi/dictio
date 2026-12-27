import SwiftUI
import UniformTypeIdentifiers

/// Shows the definition of text shared from another app, in the share sheet.
final class ActionViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        let provider = items.first { $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }
        Task {
            let shared = try? await provider?.loadItem(forTypeIdentifier: UTType.plainText.identifier)
            show((shared as? String) ?? (shared as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "")
        }
    }

    private func show(_ text: String) {
        let host = UIHostingController(rootView: SharedLookup(text: text) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private struct SharedLookup: View {
    private struct Stop: Hashable {
        var word: String
        var stay: Bool
    }

    var text: String
    var done: () -> Void
    @State private var library = Library()
    @State private var path: [Stop] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let word = Lexicon.shared.resolve(text, maybeStart: true) {
                    entry(Stop(word: word, stay: false))
                } else {
                    ContentUnavailableView(title, systemImage: "character.book.closed", description: Text("Select a single word or a short phrase."))
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") {
                        library.finishVisits()
                        done()
                    }
                }
            }
            .navigationDestination(for: Stop.self, destination: entry)
        }
        .environment(library)
        .tint(.primary)
    }

    private var title: String {
        let words = text.split(whereSeparator: \.isWhitespace)
        return (1...4).contains(words.count) && text.count < 60 ? "No entry for “\(words.joined(separator: " "))”" : "Nothing to look up"
    }

    @ViewBuilder
    private func entry(_ stop: Stop) -> some View {
        if let page = Lexicon.shared.page(stop.word, stay: stop.stay) {
            let saved = library.isSaved(page.word)
            EntryView(page: page) { path.append(Stop(word: $0, stay: $1)) }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(saved ? "Remove highlight" : "Highlight and save", systemImage: "highlighter") {
                            library.setSaved(page.word, !saved)
                        }
                    }
                }
                .onAppear { library.record(page.word) }
        }
    }
}
