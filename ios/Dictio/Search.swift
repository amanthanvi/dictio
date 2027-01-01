import Foundation
import Observation

/// An edit invalidates both the old request and any Return waiting for it.
/// Already visible rows keep the query they describe until the next answer.
@MainActor @Observable
final class Search {
    enum Shelf: String, CaseIterable {
        case recent = "Recent", saved = "Saved"
    }

    /// The list owns its live scroll position. Remember just one word when
    /// it goes away so switching lists doesn't keep two large views alive.
    final class ShelfPosition {
        var top: String?
    }
    let recentPosition = ShelfPosition()
    let savedPosition = ShelfPosition()

    struct Request: Equatable, Sendable {
        let generation: UInt64
        let term: String
    }

    struct Answer: Equatable {
        let term: String
        let results: Suggestions
    }

    private enum Submission { case idle, waiting, opened }
    typealias Lookup = @Sendable (String) async -> Suggestions?

    var query = "" {
        didSet {
            guard query != oldValue else { return }
            holdsPreview = false
            cancelPendingSubmit()
            let next = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard next != term else { return }
            job?.cancel()
            job = nil
            // Compare requests, not strings. Clearing then retyping the same
            // word while the first search runs still creates a new request.
            generation &+= 1
            request = next.isEmpty ? nil : Request(generation: generation, term: next)
            if next.isEmpty {
                recentAnswers.removeAll()
                displayed = nil
                if hasDisplayed { hasDisplayed = false }
            } else if next.utf8.count == 1, let answer = firstLetters[next] {
                displayed = answer
                if !hasDisplayed { hasDisplayed = true }
            } else if let answer = recentAnswers.last(where: { $0.term == next }) {
                displayed = answer
            }
            if submission != .idle { submission = .idle }
        }
    }
    var focusRequest: UUID? = UUID()
    var showPatterns = true
    /// Back restores the source passage even if the sidebar changed while
    /// the reader was following a link. Resume previews on the next edit.
    var holdsPreview = false
    var shelf = Shelf.recent {
        didSet {
            if shelf != oldValue {
                holdsPreview = false
                cancelPendingSubmit()
            }
        }
    }
    var term: String { request?.term ?? "" }
    /// Stored separately from `displayed` so the search chrome only updates
    /// when switching between the shelf and results, not on every keystroke.
    private(set) var hasDisplayed = false
    private(set) var displayed: Answer?
    private(set) var request: Request?

    @ObservationIgnored private var activeScreen: UUID?
    private var submission = Submission.idle
    /// Return was pressed before its answer arrived.
    var opensNextAnswer: Bool { submission == .waiting }
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var recentAnswers: [Answer] = []
    @ObservationIgnored private(set) var job: Task<Void, Never>?
    @ObservationIgnored private var firstLetters: [String: Answer] = [:]
    private let lookup: Lookup

    init(lookup: @escaping Lookup = Search.systemLookup) {
        self.lookup = lookup
    }

    /// Fixed dictionary results only. Typing never waits for preparation
    /// and finishing the work never replaces an active search.
    func prepareFirstLetters() async {
        guard firstLetters.isEmpty, !Task.isCancelled else { return }
        let answers = await Self.readFirstLetters(using: lookup)
        if !Task.isCancelled { firstLetters = answers }
    }

    @concurrent nonisolated private static func readFirstLetters(using lookup: Lookup) async -> [String: Answer] {
        var results: [String: Answer] = [:]
        for letter in "abcdefghijklmnopqrstuvwxyz" {
            guard !Task.isCancelled else { break }
            let term = String(letter)
            if let suggestions = await lookup(term), !suggestions.hits.isEmpty {
                results[term] = Answer(term: term, results: suggestions)
            }
        }
        return results
    }

    func needsLookup(for request: Request) -> Bool {
        self.request == request && displayed?.term != request.term
    }

    /// Start work at the field edit, before SwiftUI lays out another frame.
    func edit(_ value: String, open: @escaping (String) -> Void) {
        query = value
        guard job == nil, let request, needsLookup(for: request) else { return }
        job = Task.immediate {
            if let word = await perform(request) { open(word) }
            if self.request == request && !Task.isCancelled { job = nil }
        }
    }

    /// A width change can mount the replacement field before the old one
    /// disappears. The outgoing screen must not cancel its replacement.
    func resume(on screen: UUID) {
        if activeScreen == nil { resetSubmission() }
        activeScreen = screen
    }

    func pause(on screen: UUID) {
        guard activeScreen == screen else { return }
        activeScreen = nil
        cancelPendingSubmit()
        job?.cancel()
        job = nil
    }

    func perform(_ request: Request) async -> String? {
        guard needsLookup(for: request), !Task.isCancelled,
              let results = await lookup(request.term),
              !Task.isCancelled, needsLookup(for: request) else { return nil }
        let answer = Answer(term: request.term, results: results)
        // Backspace can restore the last few answers synchronously. This
        // buffer belongs to the active query and is discarded on Clear.
        // The engine reads up to 80 Unicode scalars. Never retain a long
        // paste in the buffer just to accelerate backspacing.
        if request.term.utf8.count <= 80 * 4 {
            if recentAnswers.count == 8 { recentAnswers.removeFirst() }
            recentAnswers.append(answer)
        }
        displayed = answer
        if !hasDisplayed { hasDisplayed = true }
        return submission == .waiting ? submit() : nil
    }

    func submit() -> String? {
        guard request != nil, submission != .opened else { return nil }
        guard displayed?.term == term else {
            submission = .waiting
            return nil
        }
        let word = displayed?.results.hits.first?.word
        submission = word == nil ? .idle : .opened
        return word
    }

    func cancelPendingSubmit() {
        if submission == .waiting { submission = .idle }
    }

    func resetSubmission(selected: String? = nil) {
        // The sidebar echoes the word opened by Return. That echo must not
        // make a second Return act like a new submission.
        if submission == .opened, let selected, selected == displayed?.results.hits.first?.word { return }
        submission = .idle
    }

    /// Stay in the caller's task so a cancelled job can skip the blocking
    /// Rust call before it starts, and always run it off the main actor.
    @concurrent nonisolated private static func systemLookup(_ term: String) async -> Suggestions? {
        if term.contains("*") || term.contains("?") {
            return await Patterns.shared.lookup(term)
        }
        return Task.isCancelled ? nil : Lexicon.shared.suggest(term)
    }
}

// Serialize broad scans. A newer edit cancels any queued work before it
// enters Rust. Ordinary typing never waits behind a running pattern.
private actor Patterns {
    static let shared = Patterns()
    func lookup(_ term: String) -> Suggestions? {
        Task.isCancelled ? nil : Lexicon.shared.suggest(term)
    }
}
