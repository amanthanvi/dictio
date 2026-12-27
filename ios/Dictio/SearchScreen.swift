import SwiftUI

/// One decoded page for the lifetime of this entry in the navigation stack.
/// The key also distinguishes a form's own page from its base word.
final class Route: Hashable {
    let word: String
    let stay: Bool
    @MainActor lazy var page = Lexicon.shared.page(word, stay: stay)

    init(word: String, stay: Bool = false) {
        self.word = word
        self.stay = stay
    }

    static func == (lhs: Route, rhs: Route) -> Bool { lhs.word == rhs.word && lhs.stay == rhs.stay }
    func hash(into hasher: inout Hasher) {
        hasher.combine(word)
        hasher.combine(stay)
    }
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
    @Bindable var search: Search
    // The sidebar itself has compact size class, even on a wide iPad.
    let inSidebar: Bool
    /// The word open beside the list, if there is room for one.
    var selected: String?
    var open: (String) -> Void

    @State private var showsAbout = false
    @State private var confirmsClear = false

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
            if search.shelf == .recent, !library.recent.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") { confirmsClear = true }
                        .font(.subheadline)
                        .accessibilityLabel("Clear recent words")
                        .confirmationDialog("Clear all recent words?", isPresented: $confirmsClear, titleVisibility: .visible) {
                            Button("Clear history", role: .destructive) { library.clearRecent() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Your saved words will stay in Saved.")
                        }
                }
            } else if search.shelf == .saved, !library.saved.isEmpty {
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
                ScrollView {
                    EmptyShelf(saved: saved, paused: !library.recordsRecent) { pattern in
                        search.query = pattern
                        search.active = true
                    }
                }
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
    @State private var scrolled = false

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
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top > 1
                } action: { _, awayFromTop in
                    scrolled = awayFromTop
                }
                .onChange(of: term) {
                    // Let a list already at the top update in place while typing.
                    if scrolled { list.scrollTo(results.hits.first?.id, anchor: .top) }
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

    var body: some View {
        List {
            ForEach(words, id: \.self) { word in
                ShelfRow(word: word, saved: library.isSaved(word)) { open(word) }
                    .listRowBackground(word == selected ? Color(.secondarySystemFill) : nil)
                    .swipeActions {
                        Button("Remove", systemImage: "trash", role: .destructive) { remove(word) }
                    }
            }
        }
        .listStyle(.plain)
    }
}

/// The list only asks for visible rows. Moving or removing another word
/// doesn't invalidate this word's definition.
private struct ShelfRow: View {
    let word: String
    let saved: Bool
    let open: () -> Void
    @State private var hit: Hit?
    @State private var missing = false

    var body: some View {
        Button(action: open) {
            let placeholder = Hit(word: word, pos: "", gloss: missing ? "Not in this edition" : " ", form: false)
            HitRow(hit: hit ?? placeholder, first: false, saved: saved)
        }
        .disabled(missing)
        .task {
            guard hit == nil, !missing else { return }
            let result = await Self.lookup(word)
            guard !Task.isCancelled else { return }
            if let result { hit = result } else { missing = true }
        }
    }

    @concurrent private static func lookup(_ word: String) async -> Hit? {
        guard !Task.isCancelled else { return nil }
        return Lexicon.shared.rows([word]).first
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
    var paused: Bool
    var trySearch: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if saved {
                Text("Saved words").font(.headword(28, relativeTo: .title))
                Text("Tap the highlighter beside a word to save it here.").foregroundStyle(Color.quiet)
            } else {
                Text("Dictio").font(.headword(36, relativeTo: .largeTitle))
                Text(paused ? "Recent words are paused." : "\(Lexicon.shared.edition.headwords.formatted()) words and phrases, available offline.")
                    .foregroundStyle(Color.quiet)
                VStack(spacing: 0) {
                    example("cr?ss", "One missing letter")
                    Divider()
                    example("*ology", "Any number of letters")
                }
                .padding(.top, 12)
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 32)
        .frame(maxWidth: .infinity)
    }

    private func example(_ pattern: String, _ meaning: String) -> some View {
        Button { trySearch(pattern) } label: {
            HStack(spacing: 12) {
                Text(pattern).font(.headword(18, relativeTo: .body))
                    .frame(minWidth: 70, alignment: .leading)
                Text(meaning).font(.subheadline).foregroundStyle(Color.quiet)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(Color.quiet)
            }
            .frame(minHeight: 52)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Search for this pattern")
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
