import Foundation
import Observation

/// An edit invalidates both the old request and any Return waiting for it.
/// Already visible rows keep the query they describe until the next answer.
@MainActor @Observable
final class Search {
    enum Shelf: String, CaseIterable {
        case recent = "Recent", saved = "Saved"
    }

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
            cancelPendingSubmit()
            let next = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard next != term else { return }
            // Compare requests, not strings. Clearing then retyping the same
            // word while the first search runs still creates a new request.
            generation &+= 1
            request = next.isEmpty ? nil : Request(generation: generation, term: next)
            if next.isEmpty { displayed = nil }
            submission = .idle
        }
    }
    var active = true
    var shelf = Shelf.recent
    var term: String { request?.term ?? "" }
    private(set) var displayed: Answer?
    private(set) var request: Request?

    @ObservationIgnored private var submission = Submission.idle
    @ObservationIgnored private var generation: UInt64 = 0
    private let lookup: Lookup

    init(lookup: @escaping Lookup = Search.systemLookup) {
        self.lookup = lookup
    }

    func needsLookup(for request: Request) -> Bool {
        self.request == request && displayed?.term != request.term
    }

    func perform(_ request: Request) async -> String? {
        guard needsLookup(for: request), !Task.isCancelled,
              let results = await lookup(request.term),
              !Task.isCancelled, needsLookup(for: request) else { return nil }
        displayed = Answer(term: request.term, results: results)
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
        Task.isCancelled ? nil : Lexicon.shared.suggest(term)
    }
}
