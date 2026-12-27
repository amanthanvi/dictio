import Testing
@testable import Dictio

/// The test chooses the order in which native calls return, even after
/// cancellation. A fresh gate and search are created for each test case.
private actor LookupGate {
    struct Call: Sendable {
        let term: String
        let reply: CheckedContinuation<Suggestions?, Never>
    }

    private(set) var count = 0
    private let channel = AsyncStream<Call>.makeStream()

    func lookup(_ term: String) async -> Suggestions? {
        count += 1
        return await withCheckedContinuation { reply in
            channel.continuation.yield(Call(term: term, reply: reply))
        }
    }

    func next() async throws -> Call {
        var calls = channel.stream.makeAsyncIterator()
        return try #require(await calls.next())
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SearchTests {
    private let gate: LookupGate
    private let search: Search

    init() {
        let gate = LookupGate()
        self.gate = gate
        search = Search { await gate.lookup($0) }
    }

    private struct Pending {
        let request: Search.Request
        let task: Task<String?, Never>
        let call: LookupGate.Call

        func finish(_ words: String...) async -> String? {
            let hits = words.map { Hit(word: $0, pos: "noun", gloss: $0, form: false) }
            call.reply.resume(returning: Suggestions(hits: hits, guess: false))
            return await task.value
        }
    }

    private func begin(_ query: String) async throws -> Pending {
        search.query = query
        let request = try #require(search.request)
        let task = Task { await search.perform(request) }
        let call = try await gate.next()
        #expect(call.term == query)
        return Pending(request: request, task: task, call: call)
    }

    private func checkAnswer(_ term: String, _ words: String...) {
        #expect(search.displayed?.term == term)
        #expect(search.displayed?.results.hits.map(\.word) == words)
    }

    @Test func pendingSubmitUsesTheCurrentLookupOnce() async throws {
        let lookup = try await begin("*ology")
        #expect(search.submit() == nil)
        #expect(search.submit() == nil)
        search.query = "*ology" // An unchanged binding write keeps the submit.
        #expect(await lookup.finish("biology", "geology") == "biology")
        checkAnswer("*ology", "biology", "geology")
        #expect(search.submit() == nil)
        #expect(await gate.count == 1)
    }

    @Test(arguments: [true, false])
    func editingCancelsSubmitRegardlessOfCompletionOrder(oldFirst: Bool) async throws {
        let old = try await begin("*ology")
        #expect(search.submit() == nil)
        let new = try await begin("run")
        if oldFirst {
            #expect(await old.finish("biology") == nil)
            #expect(search.displayed == nil)
        }
        #expect(await new.finish("run", "runner") == nil)
        checkAnswer("run", "run", "runner")
        if !oldFirst {
            #expect(await old.finish("biology") == nil)
            checkAnswer("run", "run", "runner")
        }
    }

    @Test func oldResultsStayPairedWithTheirQueryButCannotOpenOnSubmit() async throws {
        let first = try await begin("run")
        #expect(await first.finish("run") == nil)
        let second = try await begin("*ology")
        checkAnswer("run", "run")
        #expect(search.submit() == nil)
        #expect(await second.finish("biology") == "biology")
        checkAnswer("*ology", "biology")
    }

    @Test func returningToTheVisibleAnswerNeedsNoNewLookup() async throws {
        let first = try await begin("run")
        #expect(await first.finish("run") == nil)
        let second = try await begin("runt")
        #expect(search.submit() == nil)
        search.query = "run"
        let request = try #require(search.request)
        #expect(!search.needsLookup(for: request))
        #expect(await second.finish("runt") == nil)
        #expect(search.submit() == "run")
        #expect(await gate.count == 2)
    }

    @Test func trailingWhitespaceCancelsSubmitWithoutRepeatingLookup() async throws {
        let lookup = try await begin("take")
        #expect(search.submit() == nil)
        search.query = "take "
        #expect(search.request == lookup.request)
        #expect(await lookup.finish("take", "take off") == nil)
        checkAnswer("take", "take", "take off")
        #expect(await gate.count == 1)
    }

    @Test func clearDropsResultsAndRejectsLateCompletion() async throws {
        #expect(search.submit() == nil)
        let first = try await begin("run")
        #expect(await first.finish("run") == nil)
        let second = try await begin("*ology")
        #expect(search.submit() == nil)
        search.query = "   "
        #expect(search.request == nil)
        #expect(search.displayed == nil)
        #expect(await second.finish("biology") == nil)
        #expect(search.displayed == nil)
    }

    @Test(arguments: ["", "*olog"])
    func retypingTheSameTermRejectsTheOriginalRequest(intermediate: String) async throws {
        let old = try await begin("*ology")
        #expect(search.submit() == nil)
        search.query = intermediate
        let fresh = try await begin("*ology")
        #expect(old.request != fresh.request)
        #expect(await old.finish("stale") == nil)
        #expect(search.displayed == nil)
        #expect(await fresh.finish("biology") == nil)
        checkAnswer("*ology", "biology")
    }

    @Test func leavingSearchCancelsSubmitAndKeepsTheAnswer() async throws {
        let lookup = try await begin("*ology")
        #expect(search.submit() == nil)
        search.cancelPendingSubmit()
        #expect(await lookup.finish("biology") == nil)
        checkAnswer("*ology", "biology")
        search.resetSubmission()
        #expect(search.submit() == "biology")
        #expect(search.submit() == nil)
        #expect(await gate.count == 1)
    }

    @Test func sidebarSelectionDoesNotRepeatSubmit() async throws {
        let lookup = try await begin("run")
        #expect(await lookup.finish("run", "runner") == nil)
        #expect(search.submit() == "run")
        search.resetSubmission(selected: "run")
        #expect(search.submit() == nil)
        search.resetSubmission(selected: "runner")
        #expect(search.submit() == "run")
    }

    @Test func emptyResultDoesNotNavigate() async throws {
        let lookup = try await begin("zzzzqqqq")
        #expect(search.submit() == nil)
        #expect(await lookup.finish() == nil)
        checkAnswer("zzzzqqqq")
        #expect(search.submit() == nil)
    }

    @Test func cancelledTaskDoesNotApplyAnswerOrNavigate() async throws {
        let lookup = try await begin("*ology")
        #expect(search.submit() == nil)
        lookup.task.cancel()
        #expect(await lookup.finish("biology") == nil)
        #expect(search.displayed == nil)
        #expect(search.needsLookup(for: lookup.request))
    }

    @Test func obsoleteRequestDoesNotStartLookup() async throws {
        search.query = "first"
        let obsolete = try #require(search.request)
        search.query = "second"
        #expect(await search.perform(obsolete) == nil)
        #expect(await gate.count == 0)
    }
}
