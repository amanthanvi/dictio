import AVFoundation
import SwiftUI

struct EntryScreen: View {
    @Environment(Library.self) private var library
    var route: Route
    var open: (Route) -> Void
    /// Missing when the search field is already on screen beside the entry.
    var newSearch: (() -> Void)?

    @State private var page: Page?
    @State private var speaker: AVSpeechSynthesizer?

    init(route: Route, open: @escaping (Route) -> Void, newSearch: (() -> Void)?) {
        self.route = route
        self.open = open
        self.newSearch = newSearch
        // Read here and not in a task, so that the push shows the entry at once.
        _page = State(initialValue: Lexicon.shared.page(route.word, stay: route.stay))
    }

    var body: some View {
        if let page {
            let saved = library.isSaved(page.word)
            EntryView(page: page) { open(Route(word: $0, stay: $1)) }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        // The system voice knows one way to say each spelling,
                        // which would be wrong half the time for "lead" or "bow".
                        if page.entry.words.flatMap(\.parts).allSatisfy(\.ipa.isEmpty) {
                            Button("Say it", systemImage: "speaker.wave.2") { say(page.word) }
                        }
                        ShareLink(item: page.plainText)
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
