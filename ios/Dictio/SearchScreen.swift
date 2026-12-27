import SwiftUI

struct Route: Hashable {
    var word: String
    var stay = false
}

/// The words opened so far are the layout's only state. A narrow window pushes
/// them over the list. A wide one shows them beside it, so rotating or resizing
/// draws the same trail differently and never loses the reader's place.
struct RootScreen: View {
    @Environment(\.horizontalSizeClass) private var width
    @State private var trail: [Route] = []
    @State private var search = Search()
    @FocusState private var searchFocused: Bool

    var body: some View {
        if width == .regular {
            NavigationSplitView {
                SearchScreen(search: search, inSidebar: true, selected: trail.first?.word, open: select)
                    .searchFocused($searchFocused)
                    .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 420)
            } detail: {
                NavigationStack(path: Binding(get: { Array(trail.dropFirst()) }, set: { trail = trail.prefix(1) + $0 })) {
                    Group {
                        if let first = trail.first {
                            EntryScreen(route: first, open: drillIn, newSearch: nil).id(first)
                        } else {
                            Color.clear
                        }
                    }
                    .navigationDestination(for: Route.self) { EntryScreen(route: $0, open: drillIn, newSearch: nil) }
                }
            }
            .background { Button("Search", action: startOver).keyboardShortcut("f").hidden() }
        } else {
            NavigationStack(path: $trail) {
                SearchScreen(search: search, inSidebar: false, selected: nil, open: select)
                    .searchFocused($searchFocused)
                    .navigationDestination(for: Route.self) { route in
                        EntryScreen(route: route, open: drillIn, newSearch: startOver)
                            .onDisappear {
                                // Wait for the navigation transition to finish. Return
                                // leaves the field presented but without a cursor.
                                if trail.isEmpty && search.query.isEmpty { searchFocused = true }
                            }
                    }
            }
        }
    }

    /// Picking from the list replaces what is open.
    private func select(_ word: String) { trail = [Route(word: word)] }

    /// A word inside an entry opens on top of it, so Back returns to the entry.
    private func drillIn(_ route: Route) {
        // A double tap is one tap.
        if trail.last != route { trail.append(route) }
    }

    private func startOver() {
        search.query = ""
        if width == .regular {
            searchFocused = true
        } else {
            trail = []
        }
    }
}

struct SearchScreen: View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var search: Search
    // The sidebar itself has compact size class, even on a wide iPad.
    let inSidebar: Bool
    /// The word open beside the list, if there is room for one.
    var selected: String?
    var open: (String) -> Void

    @State private var showsAbout = false

    var body: some View {
        content
            .navigationTitle(search.term.isEmpty ? search.shelf.rawValue : "Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarVisibility(!inSidebar && !search.term.isEmpty ? .hidden : .automatic, for: .navigationBar)
            .toolbar { toolbar }
            .searchable(text: $search.query, isPresented: $search.active, prompt: "Look up a word")
            // The bar stays put, so that nothing jumps when typing starts.
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit(of: .search) {
                if let best = search.submit() { open(best) }
            }
            .task(id: search.request) { [request = search.request] in
                if let request, let best = await search.perform(request) { open(best) }
            }
            .onAppear { search.resetSubmission() }
            .onDisappear { search.cancelPendingSubmit() }
            .onChange(of: selected) { search.resetSubmission(selected: selected) }
            .onChange(of: scenePhase) { if scenePhase == .active { library.reload() } }
            .sheet(isPresented: $showsAbout) { AboutScreen() }
    }

    @ViewBuilder
    private var content: some View {
        if search.term.isEmpty {
            shelfList
        } else if let displayed = search.displayed {
            ResultList(term: displayed.term, results: displayed.results, selected: selected, open: openWord)
        } else {
            Color.clear
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if search.term.isEmpty {
            ToolbarItem(placement: .principal) {
                Picker("List", selection: $search.shelf) {
                    ForEach(Search.Shelf.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            if search.shelf == .saved, !library.saved.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    ShareLink(item: SavedWords(words: library.saved), preview: SharePreview("Saved words"))
                        .accessibilityLabel("Export saved words")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("About Dictio", systemImage: "info.circle") { showsAbout = true }
            }
        }
    }

    // MARK: Recent and saved

    private var shelfList: some View {
        let saved = search.shelf == .saved
        let words = saved ? library.saved : library.recent
        return Group {
            if words.isEmpty {
                ScrollView { EmptyShelf(saved: saved) }
            } else {
                WordList(words: words, selected: selected, open: openWord, remove: remove)
                    .id(search.shelf)
            }
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private func openWord(_ word: String) {
        search.cancelPendingSubmit()
        open(word)
    }

    private func remove(_ word: String) {
        if search.shelf == .saved { library.setSaved(word, false) } else { library.removeRecent(word) }
    }
}

/// Matches for what has been typed. The first is large enough to be the answer.
private struct ResultList: View {
    @Environment(Library.self) private var library
    var term: String
    var results: Suggestions
    var selected: String?
    var open: (String) -> Void

    var body: some View {
        if results.hits.isEmpty {
            ContentUnavailableView("No entry for “\(term)”", systemImage: "character.book.closed", description: Text("Check the spelling, or use ? for a letter you are not sure of and * for several."))
        } else {
            ScrollViewReader { list in
                List {
                    if results.guess {
                        Text("Nothing starts with “\(term)”. Did you mean:").font(.subheadline).foregroundStyle(Color.quiet)
                            .listRowSeparator(.hidden)
                    }
                    ForEach(results.hits) { hit in
                        let first = hit.word == results.hits.first?.word && !results.guess
                        let saved = library.isSaved(hit.word)
                        ZStack(alignment: .topTrailing) {
                            Button { open(hit.word) } label: {
                                HitRow(hit: hit, first: first, saved: saved)
                            }
                            if first {
                                Button {
                                    library.setSaved(hit.word, !saved)
                                } label: {
                                    Image(systemName: "highlighter")
                                        .symbolVariant(saved ? .fill : .none)
                                        .font(.title3)
                                        .frame(width: 44, height: 44)
                                        .contentShape(.rect)
                                }
                                .accessibilityLabel(saved ? "Remove highlight from \(hit.word)" : "Highlight and save \(hit.word)")
                                .sensoryFeedback(.selection, trigger: saved)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowSeparator(first ? .hidden : .automatic, edges: .top)
                        .listRowBackground(hit.word == selected ? Color(.secondarySystemFill) : nil)
                    }
                }
                .listStyle(.plain)
                .scrollDismissesKeyboard(.immediately)
                .onChange(of: results) {
                    // The answer is the first row, so new results start there.
                    list.scrollTo(results.hits.first?.id, anchor: .top)
                }
            }
        }
    }
}

private struct WordList: View {
    @Environment(Library.self) private var library
    var words: [String]
    var selected: String?
    var open: (String) -> Void
    var remove: (String) -> Void

    @State private var hits: [String: Hit] = [:]

    var body: some View {
        List {
            ForEach(words, id: \.self) { word in
                let hit = hits[word]
                Button { open(word) } label: {
                    HitRow(
                        hit: hit ?? Hit(word: word, pos: "", gloss: hits.isEmpty ? " " : "Not in this edition", form: false),
                        first: false, saved: library.isSaved(word)
                    )
                }
                .disabled(hit == nil && !hits.isEmpty)
                .listRowBackground(word == selected ? Color(.secondarySystemFill) : nil)
                .swipeActions {
                    Button("Remove", systemImage: "trash", role: .destructive) { remove(word) }
                }
            }
        }
        .listStyle(.plain)
        .task(id: words) {
            // Up to 200 lookups, so not on the main thread while the app opens.
            let found = await Task.detached { Lexicon.shared.rows(words) }.value
            if !Task.isCancelled { hits = Dictionary(uniqueKeysWithValues: found.map { ($0.word, $0) }) }
        }
    }
}

struct HitRow: View {
    var hit: Hit
    var first: Bool
    var saved: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: first ? 6 : 3) {
            if first {
                headword.padding(.trailing, 48)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) { details }
                    VStack(alignment: .leading, spacing: 2) { details }
                }
                .font(.subheadline)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) { headword.lineLimit(1); pos }
                    VStack(alignment: .leading, spacing: 2) { headword; pos }
                }
            }
            Text(hit.gloss)
                .font(first ? .body : .subheadline)
                .foregroundStyle(first ? Color.primary : .quiet)
                .lineLimit(first ? nil : 1)
        }
        .padding(.vertical, first ? 6 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var headword: some View {
        Headword(word: hit.word, size: first ? 36 : 18, style: first ? .largeTitle : .body, saved: saved)
    }

    @ViewBuilder private var details: some View {
        if let part = hit.pos.split(separator: ",").first { Text(part).fontWeight(.medium) }
        if let ipa = hit.ipa { Text(ipa).foregroundStyle(Color.quiet) }
    }

    private var pos: some View {
        Text(hit.pos).font(.footnote).foregroundStyle(Color.quiet).lineLimit(1)
    }
}

/// Shown before there is anything to list, which is also the first launch.
private struct EmptyShelf: View {
    var saved: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if saved {
                Text("Highlight a word in search or on its page to keep it here.")
            } else {
                Text("\(Lexicon.shared.edition.headwords.formatted()) words and phrases, all on this device.")
                    .font(.title3.weight(.semibold))
                Text("Tap any word in a definition to look it up.")
                Text("Stuck on a crossword? Use ? for one letter and * for any number, as in \(Text("cr?ss").bold()) or \(Text("*ology").bold()).")
            }
        }
        .foregroundStyle(saved ? Color.quiet : .primary)
        .frame(maxWidth: 640, alignment: .leading)
        .padding(20)
        .frame(maxWidth: .infinity)
    }
}

/// Saved words as a spreadsheet file, so that they are not locked in here. Each
/// row names its source, which Wiktionary's licence asks for.
struct SavedWords: Transferable {
    var words: [String]

    var csv: String {
        let quote = { (s: String) in "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" }
        let hits = Dictionary(uniqueKeysWithValues: Lexicon.shared.rows(words).map { ($0.word, $0) })
        let rows = words.map { word in
            let source = "\(Page.wiktionary(word)?.absoluteString ?? "") (CC BY-SA 4.0)"
            return [word, hits[word]?.pos ?? "", hits[word]?.gloss ?? "", source].map(quote).joined(separator: ",")
        }
        return (["word,part of speech,meaning,source"] + rows).joined(separator: "\r\n") + "\r\n"
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { Data($0.csv.utf8) }
            .suggestedFileName("Dictio saved words.csv")
    }
}
