/// One decoded page for the lifetime of this entry in the navigation stack.
/// The key also distinguishes a form's own page from its base word.
final class Route: Hashable {
    let word: String
    let stay: Bool
    @MainActor lazy var plan = Lexicon.shared.page(word, stay: stay).map { EntryPlan.build(for: $0) }
    @MainActor private var visited = false

    /// A remount or Back is not a new visit. A lookup made while history
    /// was paused must stay private even if recording has since resumed.
    @MainActor func recordVisit(in library: Library) {
        guard !visited, let page = plan?.page else { return }
        visited = true
        library.record(page.libraryWord)
    }

    init(word: String, stay: Bool = false) {
        self.word = word
        self.stay = stay
    }

    /// Previews and selected text can decode the page in the background.
    @MainActor convenience init(word: String, loaded: Page) {
        self.init(word: word)
        plan = EntryPlan.build(for: loaded)
    }

    static func == (lhs: Route, rhs: Route) -> Bool { lhs.word == rhs.word && lhs.stay == rhs.stay }
    func hash(into hasher: inout Hasher) {
        hasher.combine(word)
        hasher.combine(stay)
    }
}
