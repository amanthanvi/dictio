import AVFoundation
import SwiftUI

struct EntryScreen: View {
    @Environment(Library.self) private var library
    var route: Route
    var open: (Route) -> Void
    /// Missing when the search field is already on screen beside the entry.
    var newSearch: (() -> Void)?

    @State private var speaker: AVSpeechSynthesizer?
    @State private var showTitle = false

    var body: some View {
        if let page = route.page {
            let saved = library.isSaved(page.word)
            EntryView(page: page, headingVisibility: { showTitle = !$0 }) { open(Route(word: $0, stay: $1)) }
                // Keep the native Back label stable when another entry covers this one.
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if showTitle {
                        ToolbarItem(placement: .principal) {
                            Text(page.word).font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
                        }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        // The system voice knows one way to say each spelling,
                        // which would be wrong half the time for "lead" or "bow".
                        if page.entry.words.allSatisfy({ $0.parts.allSatisfy(\.ipa.isEmpty) }) {
                            Button("Say it", systemImage: "speaker.wave.2") { say(page.word) }
                        }
                        ShareLink(item: SharedEntry(page: page), preview: SharePreview(page.word))
                    }
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(saved ? "Remove highlight" : "Highlight and save", systemImage: "highlighter") {
                            library.setSaved(page.word, !saved)
                        }
                        .symbolVariant(saved ? .fill : .none)
                    }
                    if let newSearch {
                        ToolbarSpacer(.flexible, placement: .bottomBar)
                        ToolbarItem(placement: .bottomBar) {
                            Button("New search", systemImage: "magnifyingglass", action: newSearch)
                        }
                    }
                }
                .sensoryFeedback(.selection, trigger: saved)
                .onAppear { library.record(page.word) }
        } else {
            ContentUnavailableView("“\(route.word)” is not in this edition", systemImage: "character.book.closed")
        }
    }

    private func say(_ word: String) {
        // Most readers never ask for speech. Don't initialize it on every push.
        let speaker = self.speaker ?? AVSpeechSynthesizer()
        self.speaker = speaker
        let speech = AVSpeechUtterance(string: word)
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        speech.voice = AVSpeechSynthesisVoice(language: language.hasPrefix("en") ? language : "en-US")
        speaker.stopSpeaking(at: .immediate)
        speaker.speak(speech)
    }
}

/// Build the text only when a share destination actually asks for it.
private struct SharedEntry: Transferable {
    let page: Page

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { $0.page.plainText })
    }
}
