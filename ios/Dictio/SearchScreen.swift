import SwiftUI

/// The words opened so far are the layout's only state. A narrow window pushes
/// them over the list. A wide one shows them beside it, so rotating or resizing
/// draws the same trail differently and never loses the reader's place.
struct RootScreen: View {
    @Environment(\.horizontalSizeClass) private var width
    @State private var trail: [Route] = []
    @State private var search = Search()
    @FocusState private var searchFocused: Bool
    @State private var focusOnReturn = false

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
                                if trail.isEmpty && focusOnReturn {
                                    focusOnReturn = false
                                    searchFocused = true
                                }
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
            // A new lookup is a reset. Do not make the keyboard wait for
            // a pop animation. Regular Back and interactive swipes stay native.
            focusOnReturn = true
            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) { trail = [] }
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
    @State private var shelfRows = ShelfRows()
    @State private var removed: String?

    var body: some View {
        let showingResults = search.hasDisplayed
        content(showingResults: showingResults)
            .navigationTitle(showingResults ? "Search" : search.shelf.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarVisibility(!inSidebar && showingResults ? .hidden : .automatic, for: .navigationBar)
            .toolbar { toolbar(showingResults: showingResults) }
            .searchable(text: Binding(get: { search.query }, set: edit), isPresented: $search.active, prompt: "Look up a word")
            // The bar stays put, so that nothing jumps when typing starts.
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit(of: .search) {
                if let best = search.submit() { open(best) }
            }
            .onAppear {
                search.resetSubmission()
                edit(search.query)
            }
            .onDisappear { search.pause() }
            .onChange(of: selected) { search.resetSubmission(selected: selected) }
            .safeAreaInset(edge: .bottom) {
                if let word = removed, search.shelf == .saved, !showingResults, !library.isSaved(word) {
                    HStack {
                        Text("Removed “\(word)”").lineLimit(2)
                        Spacer()
                        Button("Undo") {
                            library.setSavedInBackground(word, true)
                            removed = nil
                        }
                        .fontWeight(.medium)
                        .frame(minHeight: 44)
                    }
                    .padding(.horizontal)
                    .background(.regularMaterial)
                    .task(id: word) {
                        try? await Task.sleep(for: .seconds(6))
                        if !Task.isCancelled { removed = nil }
                    }
                }
            }
            .onChange(of: search.shelf) { removed = nil }
            .onChange(of: showingResults) { removed = nil }
            .sheet(isPresented: $showsAbout) { AboutScreen() }
    }

    @ViewBuilder
    private func content(showingResults: Bool) -> some View {
        if showingResults {
            SearchResultsView(search: search, selected: selected, open: openWord) { pattern in
                edit(pattern)
                search.active = true
            }
        } else {
            shelfList
        }
    }

    @ToolbarContentBuilder
    private func toolbar(showingResults: Bool) -> some ToolbarContent {
        if !showingResults {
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
            } else if search.shelf == .saved {
                ToolbarItem(placement: .topBarLeading) { SavedMenu() }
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
                    EmptyShelf(saved: saved, paused: !saved && !library.recordsRecent)
                }
            } else {
                WordList(words: words, shelfRows: shelfRows, selected: selected, open: openWord, remove: remove)
                    .id(search.shelf)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .onChange(of: Array(library.recent.prefix(ShelfRows.limit))) { shelfRows.prune(library) }
        .onChange(of: Array(library.saved.prefix(ShelfRows.limit))) { shelfRows.prune(library) }
    }

    private func edit(_ text: String) {
        search.edit(text, open: open)
    }

    private func openWord(_ word: String) {
        search.cancelPendingSubmit()
        open(word)
    }

    private func remove(_ word: String) {
        if search.shelf == .saved {
            library.setSavedInBackground(word, false)
            removed = word
        } else {
            library.removeRecent(word)
        }
    }
}

/// Observes `search.displayed` in isolation so keystrokes after the first
/// only update the result list.
private struct SearchResultsView: View {
    let search: Search
    let selected: String?
    let open: (String) -> Void
    let trySearch: (String) -> Void

    var body: some View {
        if let displayed = search.displayed {
            ResultList(term: displayed.term, results: displayed.results, selected: selected, open: open, trySearch: trySearch)
        }
    }
}

/// Matches for what has been typed. The first is large enough to be the answer.
private struct ResultList: View {
    @Environment(Library.self) private var library
    var term: String
    var results: Suggestions
    var selected: String?
    var open: (String) -> Void
    var trySearch: (String) -> Void
    @State private var scrollPosition = ScrollPosition()

    private static let guessBannerID = "\0dictio.guess"

    var body: some View {
        if results.hits.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("No entry for “\(term.prefix(80))”").font(.headline)
                    Text("Check the spelling or try a pattern.").foregroundStyle(Color.quiet)
                    PatternExamples(trySearch: trySearch)
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(20)
            }
            .onAppear { scrollPosition.awayFromTop = false }
        } else {
            let leadWord = results.hits.first?.word
            ScrollViewReader { list in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if results.guess {
                            Text("Did you mean this word?")
                                .font(.subheadline).foregroundStyle(Color.quiet)
                                .padding(.horizontal, 20).padding(.vertical, 10)
                                .id(Self.guessBannerID)
                        }
                        ForEach(results.hits) { hit in
                            let first = hit.word == leadWord
                            ResultRow(
                                hit: hit,
                                first: first,
                                saved: library.isSaved(hit.word),
                                open: open,
                                toggleSave: library.setSavedInBackground
                            )
                            .equatable()
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(hit.word == selected ? Color(.secondarySystemFill) : .clear)
                            .overlay(alignment: .bottom) { Divider().padding(.leading, 20) }
                        }
                    }
                }
                .scrollDismissesKeyboard(.immediately)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top > 1
                } action: { _, awayFromTop in
                    scrollPosition.awayFromTop = awayFromTop
                }
                .onChange(of: term) {
                    // Let a list already at the top update in place while typing.
                    if scrollPosition.awayFromTop {
                        let topID = results.guess ? Self.guessBannerID : results.hits.first?.id
                        list.scrollTo(topID, anchor: .top)
                    }
                }
            }
        }
    }
}

private final class ScrollPosition {
    var awayFromTop = false
}

private struct ResultRow: View, Equatable {
    let hit: Hit
    let first: Bool
    let saved: Bool
    let open: (String) -> Void
    let toggleSave: (String, Bool) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hit == rhs.hit && lhs.first == rhs.first && lhs.saved == rhs.saved
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button { open(hit.word) } label: {
                HitRow(hit: hit, first: first, saved: saved)
            }
            if first {
                Button {
                    toggleSave(hit.word, !saved)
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
        .contextMenu {
            Button(saved ? "Remove highlight" : "Highlight and save", systemImage: "highlighter") {
                toggleSave(hit.word, !saved)
            }
            Button("Copy word", systemImage: "doc.on.doc") { CopySupport.copy(hit.word, announcement: "Word copied") }
        }
    }
}

/// Batch the first screen of each shelf. A long Saved list must never
/// trigger a lookup or allocate previews for every word when it opens.
@MainActor @Observable
private final class ShelfRows {
    static let limit = 20
    enum Entry: Equatable { case hit(Hit), missing }
    private(set) var entries: [String: Entry] = [:]

    func prune(_ library: Library) {
        guard !entries.isEmpty else { return }
        let keep = Set(library.recent.prefix(Self.limit)).union(library.saved.prefix(Self.limit))
        if entries.keys.contains(where: { !keep.contains($0) }) {
            entries = entries.filter { keep.contains($0.key) }
        }
    }

    func load(_ words: [String], library: Library) async {
        let missing = words.filter { entries[$0] == nil }
        guard !missing.isEmpty else { return }
        let hits = await Self.lookup(missing)
        guard !Task.isCancelled else { return }
        var next = entries
        for word in missing { next[word] = .missing }
        for hit in hits { next[hit.word] = .hit(hit) }
        entries = next
        prune(library)
    }

    @concurrent static func lookup(_ words: [String]) async -> [Hit] {
        Task.isCancelled ? [] : Lexicon.shared.rows(words)
    }
}

private struct WordList: View {
    @Environment(Library.self) private var library
    var words: [String]
    var shelfRows: ShelfRows
    var selected: String?
    var open: (String) -> Void
    var remove: (String) -> Void

    var body: some View {
        let start = Array(words.prefix(ShelfRows.limit))
        let summaries = shelfRows.entries
        List {
            ForEach(words.enumerated(), id: \.element) { index, word in
                ShelfRow(word: word, entry: summaries[word], batched: index < start.count,
                         saved: library.isSaved(word), open: open)
                    .listRowBackground(word == selected ? Color(.secondarySystemFill) : nil)
                    .swipeActions {
                        Button("Remove", systemImage: "trash", role: .destructive) { remove(word) }
                            .tint(.red)
                    }
            }
        }
        .listStyle(.plain)
        .task(id: start) { await shelfRows.load(start, library: library) }
    }
}

private struct ShelfRow: View {
    let word: String
    let entry: ShelfRows.Entry?
    let batched: Bool
    let saved: Bool
    let open: (String) -> Void
    @State private var local: ShelfRows.Entry?

    var body: some View {
        let (hit, missing): (Hit, Bool) = switch entry ?? local {
        case .hit(let hit): (hit, false)
        case .missing: (Hit(word: word, pos: "", gloss: "Not in this edition", form: false), true)
        case nil: (Hit(word: word, pos: "", gloss: " ", form: false), false)
        }
        Button { open(word) } label: {
            HitRow(hit: hit, first: false, saved: saved)
        }
        .disabled(missing)
        .task(id: batched) {
            guard !batched, local == nil else { return }
            let hits = await ShelfRows.lookup([word])
            guard !Task.isCancelled else { return }
            local = hits.first.map(ShelfRows.Entry.hit) ?? .missing
        }
    }
}

struct HitRow: View, Equatable {
    var hit: Hit
    var first: Bool
    var saved: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hit == rhs.hit && lhs.first == rhs.first && lhs.saved == rhs.saved
    }

    var body: some View {
        VStack(alignment: .leading, spacing: first ? 6 : 3) {
            if first {
                headword.padding(.trailing, 48)
                details.font(.subheadline)
            } else if hit.pos.isEmpty {
                headword
            } else {
                InlinePair {
                    headword
                    pos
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

    @ViewBuilder private var headword: some View {
        if first || saved {
            Headword(word: hit.word, size: first ? 36 : 18, style: first ? .largeTitle : .body, saved: saved)
        } else {
            Text(hit.word).font(.headword(18, relativeTo: .body))
        }
    }

    @ViewBuilder private var details: some View {
        let part = hit.pos.isEmpty ? nil : hit.pos
        switch (part, hit.ipa) {
        case let (part?, ipa?):
            InlinePair {
                Text(part).fontWeight(.medium)
                Text(ipa).foregroundStyle(Color.quiet)
            }
        case let (part?, nil):
            Text(part).fontWeight(.medium)
        case let (nil, ipa?):
            Text(ipa).foregroundStyle(Color.quiet)
        case (nil, nil):
            EmptyView()
        }
    }

    private var pos: some View {
        Text(hit.pos).font(.footnote).foregroundStyle(Color.quiet).lineLimit(1)
    }
}

/// Places two views side by side on their first text baseline when they fit
/// on one line, and stacks them vertically otherwise without duplicate views.
private struct InlinePair: Layout {
    struct Cache {
        var width: CGFloat?
        var first = CGRect.zero
        var second = CGRect.zero

        var size: CGSize { first.union(second).size }
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        measure(proposal.width ?? .infinity, subviews, &cache)
        return cache.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard subviews.count == 2 else { return }
        measure(bounds.width, subviews, &cache)
        for i in subviews.indices {
            let frame = i == 0 ? cache.first : cache.second
            subviews[i].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                              anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func measure(_ width: CGFloat, _ views: Subviews, _ cache: inout Cache) {
        guard cache.width != width, views.count == 2 else { return }
        let a = views[0].dimensions(in: .unspecified)
        let b = views[1].dimensions(in: .unspecified)
        cache.width = width
        if a.width + 10 + b.width <= width {
            let baseline = max(a[.firstTextBaseline], b[.firstTextBaseline])
            cache.first = CGRect(x: 0, y: baseline - a[.firstTextBaseline], width: a.width, height: a.height)
            cache.second = CGRect(x: a.width + 10, y: baseline - b[.firstTextBaseline], width: b.width, height: b.height)
        } else {
            let wrapped = ProposedViewSize(width: width, height: nil)
            cache.first = CGRect(origin: .zero, size: views[0].sizeThatFits(wrapped))
            cache.second = CGRect(origin: CGPoint(x: 0, y: cache.first.maxY + 2), size: views[1].sizeThatFits(wrapped))
        }
    }
}

/// Shown before there is anything to list, which is also the first launch.
private struct EmptyShelf: View {
    var saved: Bool
    var paused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if saved {
                Text("Saved words").font(.headword(28, relativeTo: .title))
                Text("Tap the highlighter beside a word to save it here.").foregroundStyle(Color.quiet)
            } else {
                Text("Dictio").font(.headword(36, relativeTo: .largeTitle))
                Text(paused ? "Recent words are paused." : "\(Lexicon.shared.edition.headwords.formatted()) words and phrases, available offline.")
                    .foregroundStyle(Color.quiet)
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 32)
        .frame(maxWidth: .infinity)
    }

}

private struct PatternExamples: View {
    let trySearch: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            example("cr?ss", "One missing letter")
            Divider()
            example("*ology", "Any number of letters")
        }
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
