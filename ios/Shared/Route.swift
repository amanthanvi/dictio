/// One decoded page for the lifetime of this entry in the navigation stack.
/// The key also distinguishes a form's own page from its base word.
final class Route: Hashable {
    let word: String
    let stay: Bool
    @MainActor lazy var plan = Lexicon.shared.page(word, stay: stay).map { EntryPlan.build(for: $0) }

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
