import SwiftUI

/// A preview can finish loading after Return or a tap has opened an entry.
/// Once the reader picks a result or follows a link, keep the source page
/// and its reading position for Back.
struct ReadingPath {
    var trail: [Route] = []
    var preview: Route?

    var automaticPreview: Route? {
        get { trail.isEmpty ? preview : nil }
        set { if trail.isEmpty { preview = newValue } }
    }

    var followsPreview: Bool {
        guard let preview else { return false }
        // Two visits to the same word compare equal but own separate inline definitions.
        return trail.first === preview
    }
}

/// The words opened so far are the layout's only state. A narrow window pushes
/// them over the list. A wide one shows them beside it, so rotating or resizing
/// draws the same trail differently and never loses the reader's place.
struct RootScreen: View {
    @Environment(\.horizontalSizeClass) private var width
    @State private var path = ReadingPath()
    @State private var search = Search()

    var body: some View {
        if width == .regular {
            NavigationSplitView {
                SearchScreen(
                    search: search, inSidebar: true, selected: path.trail.first?.word,
                    preview: path.automaticPreview?.word, open: select
                )
                .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 420)
            } detail: {
                NavigationStack(path: Binding(
                    get: { Array(path.trail.dropFirst()) },
                    set: { suffix in
                        guard !path.trail.dropFirst().elementsEqual(suffix) else { return }
                        search.cancelPendingSubmit()
                        if suffix.isEmpty, path.followsPreview { returnToPreview() }
                        else { path.trail = path.trail.prefix(1) + suffix }
                    }
                )) {
                    Group {
                        if let first = path.trail.first ?? path.preview {
                            EntryScreen(route: first, open: drillIn, newSearch: nil, recordsVisit: first !== path.preview)
                                .id(first)
                                .simultaneousGesture(TapGesture().onEnded { search.focusRequest = nil })
                        } else {
                            TitlePageWithPatterns(search: search, open: select)
                        }
                    }
                    .background {
                        if path.trail.isEmpty {
                            PreviewSelection(search: search, preview: $path.automaticPreview)
                        }
                    }
                    .navigationDestination(for: Route.self) { route in
                        EntryScreen(route: route, open: drillIn, newSearch: nil)
                            .simultaneousGesture(TapGesture().onEnded { search.focusRequest = nil })
                    }
                }
            }
            .onAppear {
                // Back may have revealed the source page in a compact window.
                if path.trail.count == 1, path.followsPreview { returnToPreview() }
            }
        } else {
            NavigationStack(path: $path.trail) {
                SearchScreen(search: search, inSidebar: false, selected: nil, open: select)
                    .navigationDestination(for: Route.self) { route in
                        EntryScreen(route: route, open: drillIn, newSearch: startOver, recordsVisit: route !== path.preview)
                    }
            }
            .background {
                // One shortcut for the compact stack, including while it shows an entry.
                Button("Search") {
                    if path.trail.isEmpty {
                        search.focusRequest = UUID()
                    } else {
                        startOver()
                    }
                }
                .keyboardShortcut("f")
                .hidden()
            }
            .onChange(of: path.trail, initial: true) {
                // Folding away the sidebar can reveal search without a pop.
                // A later lookup must not inherit the discarded preview.
                if path.trail.isEmpty {
                    if path.preview != nil { path.preview = nil }
                    search.holdsPreview = false
                }
            }
        }
    }

    private func returnToPreview() {
        search.holdsPreview = true
        path.trail = []
    }

    /// Picking from the list replaces what is open. Keep the existing scroll
    /// position and inline definition when picking the same word again.
    private func select(_ word: String) {
        search.focusRequest = nil
        search.holdsPreview = false
        if let first = path.trail.first, first.word == word, !first.stay {
            if path.preview != nil { path.preview = nil }
            if path.trail.count > 1 { path.trail = [first] }
            return
        }
        var selection = Transaction()
        selection.disablesAnimations = true
        let next = path.preview.flatMap { $0.word == word ? $0 : nil } ?? Route(word: word)
        withTransaction(selection) { path = ReadingPath(trail: [next]) }
    }

    private func drillIn(_ route: Route) {
        search.cancelPendingSubmit()
        search.focusRequest = nil
        if path.trail.isEmpty, let first = path.preview {
            guard first != route else { return }
            path.trail = [first, route]
        } else if path.trail.last != route {
            path.trail.append(route)
        }
    }

    private func startOver() {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            search.query = ""
            search.focusRequest = UUID()
            if width != .regular { path.trail = [] }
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
    /// Automatic previews mark a row without cancelling a pending Return.
    var preview: String?
    var open: (String) -> Void

    @State private var screen = UUID()
    @State private var showsAbout = false
    @State private var confirmsClear = false
    @State private var shelfRows = ShelfRows()
    @State private var removed: Library.SavedRemoval?

    var body: some View {
        let showingResults = search.hasDisplayed
        VStack(spacing: 0) {
            if inSidebar {
                SearchBar(search: search, edit: edit, open: open, inSidebar: true, hasSelection: selected != nil)
            }
            content(showingResults: showingResults)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !inSidebar {
                SearchBar(search: search, edit: edit, open: open)
                    .overlay(alignment: .top) { Divider() }
            }
        }
        .navigationTitle(showingResults ? "" : search.shelf.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(!inSidebar && showingResults ? .hidden : .automatic, for: .navigationBar)
        .toolbar { toolbar(showingResults: showingResults) }
        .onAppear {
            search.resume(on: screen)
            edit(search.query)
        }
        .task {
            // The sidebar's preview opens an entry on its own.
            guard !inSidebar, EntryRehearsal.claim() else { return }
            // Few people type before the keyboard has finished sliding in.
            // Leave its first frames to the words on the shelf.
            for await _ in NotificationCenter.default.notifications(named: UIResponder.keyboardWillShowNotification) {
                try? await Task.sleep(for: .milliseconds(120))
                if !Task.isCancelled { await EntryRehearsal.run(library: library) }
                return
            }
        }
        .task(priority: .utility) {
            // Keep preparation out of the keyboard transition and off the critical launch path.
            for await _ in NotificationCenter.default.notifications(named: UIResponder.keyboardDidShowNotification) {
                await search.prepareFirstLetters()
                return
            }
        }
        .onDisappear { search.pause(on: screen) }
        .onChange(of: selected) { search.resetSubmission(selected: selected) }
        .safeAreaInset(edge: .bottom) {
            if let removal = removed, search.shelf == .saved, !showingResults {
                let word = removal.word
                HStack {
                    Text("Removed “\(word)”").lineLimit(2)
                    Spacer()
                    Button("Undo") {
                        if library.undo(removal) { removed = nil }
                    }
                    .fontWeight(.medium)
                    .frame(minHeight: 44)
                }
                .padding(.horizontal)
                .background(.regularMaterial)
                .onChange(of: library.isSaved(word), initial: true) {
                    if library.isSaved(word) { removed = nil }
                }
                .task(id: UndoCountdown(word: word, paused: library.storageIssue != nil)) {
                    // A storage alert covers this. Leave time to try again.
                    guard library.storageIssue == nil else { return }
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
            SearchResultsView(search: search, inSidebar: inSidebar, selected: selected ?? preview, open: openWord) { pattern in
                edit(pattern)
                search.focusRequest = UUID()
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
                    Button("Clear") {
                        search.cancelPendingSubmit()
                        confirmsClear = true
                    }
                        .font(.subheadline)
                        .accessibilityLabel("Clear recent words")
                        .confirmationDialog("Clear all recent words?", isPresented: $confirmsClear, titleVisibility: .visible) {
                            Button("Clear history", role: .destructive) {
                                search.holdsPreview = false
                                library.clearRecent()
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Your saved words will stay in Saved.")
                        }
                }
            } else if search.shelf == .saved {
                ToolbarItem(placement: .topBarLeading) {
                    SavedMenu(search: search)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("About Dictio", systemImage: "info.circle") { search.cancelPendingSubmit(); showsAbout = true }
            }
        }
    }

    // MARK: Recent and saved

    private var shelfList: some View {
        let saved = search.shelf == .saved
        let words = saved ? library.saved : library.recent
        return Group {
            if !(saved ? library.savedReady : library.recentReady) {
                Color.clear
            } else if words.isEmpty {
                EmptyShelf(
                    saved: saved, paused: !saved && !library.recordsRecent,
                    inSidebar: inSidebar, showPatterns: $search.showPatterns
                ) { pattern in
                    edit(pattern)
                    search.focusRequest = UUID()
                }
            } else {
                WordList(
                    words: words, shelfRows: shelfRows, position: saved ? search.savedPosition : search.recentPosition,
                    selected: selected ?? preview, open: openWord, remove: remove
                )
                .id(search.shelf)
            }
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private func edit(_ text: String) {
        search.edit(text, open: open)
    }

    private func openWord(_ word: String) {
        search.cancelPendingSubmit()
        open(word)
    }

    private func remove(_ word: String) {
        search.cancelPendingSubmit()
        if word == preview { search.holdsPreview = false }
        if search.shelf == .saved {
            if let removal = library.removeSaved(word) { removed = removal }
        } else {
            library.removeRecent(word)
        }
    }
}

private struct UndoCountdown: Equatable {
    let word: String
    let paused: Bool
}

/// Observes `search.displayed` in isolation so keystrokes after the first
/// only update the result list.
private struct SearchResultsView: View {
    let search: Search
    let inSidebar: Bool
    let selected: String?
    let open: (String) -> Void
    let trySearch: (String) -> Void

    var body: some View {
        if let displayed = search.displayed {
            ResultList(
                term: displayed.term, results: displayed.results, inSidebar: inSidebar,
                selected: selected, open: open, trySearch: trySearch
            )
        }
    }
}

/// Matches for what has been typed. The first is large enough to be the answer.
private struct ResultList: View {
    @Environment(Library.self) private var library
    var term: String
    var results: Suggestions
    let inSidebar: Bool
    var selected: String?
    var open: (String) -> Void
    var trySearch: (String) -> Void
    @State private var scrollPosition = ScrollPosition()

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
            ScrollViewReader { list in
                Group {
                    if inSidebar {
                        List(results.hits) { hit in
                            row(hit)
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color(hit.word == selected ? .secondarySystemBackground : .systemBackground))
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .background(Color(.systemBackground))
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(results.hits) { hit in row(hit) }
                            }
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
                        if let first = results.hits.first { list.scrollTo(first.id, anchor: .top) }
                    }
                }
            }
        }
    }

    private func row(_ hit: Hit) -> some View {
        let first = hit.word == results.hits.first?.word
        return ResultRow(
            hit: hit,
            first: first,
            compact: inSidebar,
            guess: first && results.guess,
            selected: hit.word == selected,
            saved: library.isSaved(hit.word),
            canSave: library.savedReady,
            open: open,
            toggleSave: library.setSavedInBackground
        )
        .equatable()
        .overlay(alignment: .bottom) {
            if first && !inSidebar {
                Rectangle().frame(height: 1.5).padding(.horizontal, 20)
            } else {
                Divider().padding(.horizontal, 20)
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
    let compact: Bool
    let guess: Bool
    let selected: Bool
    let saved: Bool
    let canSave: Bool
    let open: (String) -> Void
    let toggleSave: (String, Bool) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hit == rhs.hit && lhs.first == rhs.first && lhs.compact == rhs.compact && lhs.guess == rhs.guess
            && lhs.selected == rhs.selected && lhs.saved == rhs.saved && lhs.canSave == rhs.canSave
    }

    // Keep the highlighter beside the word, even if the question wraps.
    private enum WordTop: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[.top] }
    }
    private static let wordTop = VerticalAlignment(WordTop.self)

    @ViewBuilder private var answer: some View {
        let row = HitRow(hit: hit, first: first && !compact, saved: saved, selected: selected)
            .alignmentGuide(Self.wordTop) { $0[.top] }
        if guess {
            VStack(alignment: .leading, spacing: compact ? 3 : 6) {
                Text("Did you mean…").font(.subheadline)
                    .foregroundStyle(selected ? Color.primary : Color.quiet)
                row
            }
            .accessibilityElement(children: .combine)
        } else {
            row
        }
    }

    var body: some View {
        ZStack(alignment: Alignment(horizontal: .trailing, vertical: Self.wordTop)) {
            Button { open(hit.word) } label: {
                answer
                    .padding(.trailing, first && compact ? 46 : 0)
                    .padding(.horizontal, 20)
                    .padding(.vertical, first && !compact ? 12 : 10)
                    .contentShape(.rect)
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            if first {
                Button {
                    toggleSave(hit.word, !saved)
                } label: {
                    HighlightIcon(saved: saved)
                }
                .padding(.trailing, 20)
                .disabled(!canSave)
                .accessibilityLabel(saved ? "Remove highlight from \(hit.word)" : "Highlight and save \(hit.word)")
                .accessibilityAddTraits(saved ? .isSelected : [])
                .sensoryFeedback(.selection, trigger: saved)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(saved ? "Remove highlight" : "Highlight and save", systemImage: "highlighter") {
                toggleSave(hit.word, !saved)
            }
            .disabled(!canSave)
            Button("Copy word", systemImage: "doc.on.doc") { CopySupport.copy(hit.word, announcement: "Word copied") }
        }
    }
}

/// Load a screen ahead in either direction. Only the visible cells observe
/// answers, so a batch arriving never rebuilds the list of up to 50,000 IDs.
@MainActor @Observable
final class ShelfRows {
    enum Entry: Equatable { case hit(Hit), missing }
    typealias Lookup = @Sendable ([String]) async -> [Hit]
    static let step = 12
    static let capacity = 12 * step
    private(set) var entries: [String: Entry] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var pending: Set<String> = []
    private let lookup: Lookup

    init(lookup: @escaping Lookup = ShelfRows.lookup) {
        self.lookup = lookup
    }

    @discardableResult
    func request(_ words: [String], at index: Int) -> Task<Void, Never>? {
        guard words.indices.contains(index) else { return nil }
        let word = words[index]
        let step = Self.step
        let edge = index % step
        guard edge == 0 || edge == step - 1 || (entries[word] == nil && !pending.contains(word)) else { return nil }

        let start = index - edge
        let nearby = words[max(0, start - step)..<min(words.count, start + 2 * step)]
        let missing = nearby.filter { entries[$0] == nil && pending.insert($0).inserted }
        guard !missing.isEmpty else { return nil }

        // Reserve space in scroll order. A slow batch from a previous
        // screen must not evict the definitions the reader can see now.
        let window = Set(nearby)
        order.removeAll(where: window.contains)
        order.append(contentsOf: nearby)
        let excess = order.count - Self.capacity
        if excess > 0 {
            var next = entries
            for word in order.prefix(excess) {
                pending.remove(word)
                next.removeValue(forKey: word)
            }
            order.removeFirst(excess)
            entries = next
        }
        return Task { [weak self, lookup] in
            guard self?.pending.isDisjoint(with: missing) == false else { return }
            let hits = await lookup(missing)
            guard let self, !pending.isDisjoint(with: missing) else { return }
            var next = entries
            for word in missing where pending.contains(word) { next[word] = .missing }
            for hit in hits where pending.contains(hit.word) { next[hit.word] = .hit(hit) }
            pending.subtract(missing)
            entries = next
        }
    }

    @concurrent private static func lookup(_ words: [String]) async -> [Hit] {
        Lexicon.shared.rows(words)
    }
}

private struct WordList: View {
    @Environment(Library.self) private var library
    var words: [String]
    var shelfRows: ShelfRows
    var position: Search.ShelfPosition
    var selected: String?
    var open: (String) -> Void
    var remove: (String) -> Void

    @State private var viewport = Viewport()

    private final class Viewport {
        var visible: [String: Int] = [:]
    }

    var body: some View {
        ScrollViewReader { list in
            List {
                ForEach(words.enumerated(), id: \.element) { index, word in
                    ShelfRow(word: word, cache: shelfRows, saved: library.isSaved(word), selected: word == selected, open: open)
                        .onAppear {
                            viewport.visible[word] = index
                            shelfRows.request(words, at: index)
                        }
                        .onDisappear { viewport.visible[word] = nil }
                        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                        .listRowSeparator(index == 0 ? .hidden : .automatic, edges: .top)
                        .listRowBackground(Color(word == selected ? .secondarySystemBackground : .systemBackground))
                        .swipeActions {
                            // The destructive role takes the row away even if
                            // the word could not be removed.
                            Button("Remove", systemImage: "trash") { withAnimation { remove(word) } }
                                .tint(.red)
                        }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(.systemBackground))
            .onScrollPhaseChange { _, phase in
                guard phase == .idle, let first = viewport.visible.min(by: { $0.value < $1.value }) else { return }
                position.top = first.value == 0 ? nil : first.key
            }
            .onAppear {
                if let word = position.top { list.scrollTo(word, anchor: .top) }
            }
        }
    }
}

private struct ShelfRow: View {
    let word: String
    let cache: ShelfRows
    let saved: Bool
    let selected: Bool
    let open: (String) -> Void

    var body: some View {
        let (hit, missing): (Hit, Bool) = switch cache.entries[word] {
        case .hit(let hit): (hit, false)
        case .missing: (Hit(word: word, pos: "", gloss: "Not in this edition", form: false), true)
        case nil: (Hit(word: word, pos: "", gloss: " ", form: false), false)
        }
        Button { open(word) } label: {
            HitRow(hit: hit, first: false, saved: saved, selected: selected)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(missing)
    }
}

/// Keep automatic previews out of the navigation path and out of history.
/// Results update on every edit. Only lay out a full article if the leading
/// word stays the same for a moment. Tapping or pressing Return never waits.
private struct PreviewSelection: View {
    @Environment(Library.self) private var library
    let search: Search
    @Binding var preview: Route?

    private var word: String? {
        if search.holdsPreview, let preview { return preview.word }
        if let answer = search.displayed { return answer.results.hits.first?.word }
        return search.shelf == .recent ? library.recent.first : library.saved.first
    }

    var body: some View {
        let candidate = word
        Color.clear
            .task(id: candidate) {
                guard let candidate else { preview = nil; return }
                guard candidate != preview?.word else { return }
                // Coalesce changing leaders during a burst of keystrokes.
                // The list and explicit selections never wait on the article.
                if search.hasDisplayed { try? await Task.sleep(for: .milliseconds(48)) }
                guard !Task.isCancelled else { return }
                let page = await Self.load(candidate)
                guard !Task.isCancelled, candidate == word else { return }
                preview = page.map { Route(word: candidate, loaded: $0) }
            }
    }

    @concurrent nonisolated private static func load(_ word: String) async -> Page? {
        Task.isCancelled ? nil : Lexicon.shared.page(word)
    }
}

private struct TitlePageWithPatterns: View {
    let search: Search
    let open: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                TitlePage()
                PatternExamples { pattern in
                    search.edit(pattern, open: open)
                    search.focusRequest = UUID()
                }
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 40)
            .padding(.vertical, 64)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct EmptyShelf: View {
    let saved: Bool
    let paused: Bool
    let inSidebar: Bool
    @Binding var showPatterns: Bool
    let trySearch: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if saved {
                    Text("Saved words").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Text("Tap the highlighter beside a word to save it here.")
                        .foregroundStyle(Color.quiet)
                } else if inSidebar {
                    Text(paused ? "Recent words are paused." : "Words you open appear here.")
                        .foregroundStyle(Color.quiet)
                } else {
                    TitlePage(paused: paused)
                    Divider().padding(.top, 12)
                    DisclosureGroup("Search patterns", isExpanded: $showPatterns) {
                        PatternExamples(trySearch: trySearch)
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                }
            }
            .frame(maxWidth: 480, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct TitlePage: View {
    var paused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Dictio")
                .font(.headword(44, relativeTo: .largeTitle))
                .accessibilityAddTraits(.isHeader)
            Text(paused ? "Recent words are paused." : "\(Lexicon.shared.edition.headwords.formatted()) English words and phrases")
                .font(.callout).foregroundStyle(Color.quiet)
        }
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
