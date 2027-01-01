import Foundation
import Testing
import UIKit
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

    @Test func latePreviewCannotReplaceASelectionOrItsOpenDefinition() throws {
        let selected = Route(word: "serene")
        let late = Route(word: "serene")
        let plan = try #require(selected.plan)
        let source = ProseID(sense: 0, example: -1)
        let hit = Hit(word: "calm", pos: "adjective", gloss: "Peaceful", form: false)
        let definition = InlineDefinition(source: source, index: 0, hit: hit)
        var path = ReadingPath()
        path.trail = [selected]
        path.automaticPreview = late
        #expect(path.preview == nil)
        plan.preview.show(definition)
        path.trail.append(Route(word: hit.word))
        path.automaticPreview = Route(word: "serenity")
        #expect(!path.followsPreview)
        path.trail.removeLast()
        #expect(path.trail.first === selected)
        #expect(path.trail.first?.plan?.preview.current == definition)
    }

    @Test func onlyTheOriginalPreviewOwnsTheReturnTrip() {
        let source = Route(word: "serene")
        var path = ReadingPath()
        path.automaticPreview = source
        #expect(path.automaticPreview === source)
        path.trail = [source, Route(word: "calm")]
        path.automaticPreview = nil
        #expect(path.automaticPreview == nil)
        #expect(path.followsPreview)
        #expect(path.preview === source)
        path.trail = [Route(word: "serene"), Route(word: "calm")]
        #expect(path.trail.first == source)
        #expect(!path.followsPreview)
        path.trail = []
        path.automaticPreview = nil
        #expect(path.preview == nil)
    }

    @Test func firstLettersServeTheDictionaryWithoutRecordingAQuery() async throws {
        let search = Search()
        await search.prepareFirstLetters()
        #expect(search.query.isEmpty)
        #expect(search.displayed == nil)
        #expect(!search.hasDisplayed)
        for letter in "abcdefghijklmnopqrstuvwxyz" {
            let term = String(letter)
            search.edit(term) { _ in Issue.record("Typing must not open an entry") }
            let request = try #require(search.request)
            #expect(search.job == nil)
            #expect(!search.needsLookup(for: request))
            #expect(search.hasDisplayed)
            let expected = Lexicon.shared.suggest(term)
            #expect(search.displayed?.results == expected)
            #expect(search.submit() == expected.hits.first?.word)
            #expect(search.submit() == nil)
            search.query = ""
            #expect(!search.hasDisplayed)
            #expect(search.displayed == nil)
        }
        for term in ["A", "é", "?", "*", "my"] {
            search.query = term
            let request = try #require(search.request)
            #expect(search.needsLookup(for: request))
        }
    }

    @Test func preparedLetterSupersedesAWildcardWaitingForReturn() async throws {
        let lookup = try await begin("*ology")
        #expect(search.submit() == nil)
        let task = Task { await search.prepareFirstLetters() }
        for letter in "abcdefghijklmnopqrstuvwxyz" {
            let call = try await gate.next()
            #expect(call.term == String(letter))
            let hit = Hit(word: call.term, pos: "noun", gloss: "Example", form: false)
            call.reply.resume(returning: Suggestions(hits: [hit], guess: false))
        }
        await task.value
        #expect(search.displayed == nil)
        #expect(search.term == "*ology")
        search.edit(" s ") { _ in Issue.record("An edit must cancel the previous Return") }
        checkAnswer("s", "s")
        #expect(await lookup.finish("biology") == nil)
        #expect(search.submit() == "s")
        #expect(search.submit() == nil)
        await search.prepareFirstLetters()
        #expect(await gate.count == 27)
    }

    @Test func rehearsingDrawsAnEntryAndLeavesNothingBehind() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        func article(in view: UIView) -> ArticleView? {
            (view as? ArticleView) ?? view.subviews.lazy.compactMap(article).first
        }
        let views = window.subviews
        let rehearsal = Task { await EntryRehearsal.run(library: library, in: window) }
        weak var stage: UIView?
        var drew = false
        for _ in 0..<400 where !drew {
            try await Task.sleep(for: .milliseconds(5))
            stage = stage ?? window.subviews.first { !views.contains($0) }
            drew = stage.flatMap(article)?.subviews.contains { $0 is ArticleBlock } == true
        }
        #expect(drew)
        #expect(stage?.isUserInteractionEnabled == false && stage?.accessibilityElementsHidden == true)
        await rehearsal.value
        #expect(window.subviews == views)
        await library.finishPendingWrites()
        #expect(library.recent.isEmpty && library.saved.isEmpty)
    }

    @Test func cancelledPreparationLeavesNormalSearchAvailable() async throws {
        let task = Task { await search.prepareFirstLetters() }
        let first = try await gate.next()
        #expect(first.term == "a")
        task.cancel()
        first.reply.resume(returning: Suggestions(hits: [
            Hit(word: "abandoned", pos: "noun", gloss: "Example", form: false),
        ], guess: false))
        await task.value
        #expect(await gate.count == 1)
        let real = try await begin("a")
        #expect(await real.finish("a") == nil)
        checkAnswer("a", "a")
    }

    @Test func switchingShelvesCancelsANavigationStillWaitingForResults() async throws {
        let lookup = try await begin("*ology")
        #expect(search.submit() == nil)
        search.shelf = .saved
        #expect(await lookup.finish("biology") == nil)
        checkAnswer("*ology", "biology")
        #expect(search.submit() == "biology")
    }

    /// The Saved menu can't tell when it opens, so it waits for this instead.
    @Test func onlyAReturnWaitingForItsAnswerHoldsTheSavedMenu() async throws {
        search.shelf = .saved
        let lookup = try await begin("*ology")
        #expect(!search.opensNextAnswer)
        #expect(search.submit() == nil)
        #expect(search.opensNextAnswer)
        search.cancelPendingSubmit()
        #expect(!search.opensNextAnswer)
        #expect(search.submit() == nil)
        #expect(await lookup.finish("biology") == "biology")
        #expect(!search.opensNextAnswer)
        let edited = try await begin("*ism")
        #expect(search.submit() == nil)
        search.query = "*isms"
        #expect(!search.opensNextAnswer)
        #expect(await edited.finish("prism") == nil)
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

    @Test func hasDisplayedTracksWhetherAnAnswerIsVisible() async throws {
        #expect(!search.hasDisplayed)
        let first = try await begin("run")
        #expect(!search.hasDisplayed)
        #expect(await first.finish("run") == nil)
        #expect(search.hasDisplayed)

        let second = try await begin("runt")
        #expect(search.hasDisplayed)
        #expect(await second.finish() == nil)
        #expect(search.hasDisplayed)
        checkAnswer("runt")

        let third = try await begin("calm")
        search.query = "   "
        #expect(!search.hasDisplayed)
        #expect(await third.finish("calm") == nil)
        #expect(!search.hasDisplayed)
    }

    @Test func longPastesAreSearchedButNotBuffered() async throws {
        let paste = String(repeating: "word ", count: 1_000) + "end"
        let first = try await begin(paste)
        #expect(await first.finish("word") == nil)
        checkAnswer(paste, "word")
        let second = try await begin("run")
        #expect(await second.finish("run") == nil)
        search.query = paste
        let request = try #require(search.request)
        #expect(search.needsLookup(for: request))
        checkAnswer("run", "run")
    }

    @Test func largeShelvesReadOnlyNearbyWindowsAndRememberMissingWords() async throws {
        let words = (0..<50_000).map { "fixture-\($0)" }
        let cache = ShelfRows { words in
            words.filter { $0 != "fixture-5" }.map { Hit(word: $0, pos: "noun", gloss: "Test", form: false) }
        }
        let step = ShelfRows.step
        let first = try #require(cache.request(words, at: 0))
        for row in 1..<step { #expect(cache.request(words, at: row) == nil) }
        await first.value
        #expect(cache.entries.count == 2 * step)
        #expect(cache.entries[words[5]] == .missing)
        #expect(cache.request(words, at: 5) == nil)
        #expect(cache.entries[words[step + 1]] != nil)
        for index in stride(from: step, through: 400, by: step) {
            await cache.request(words, at: index)?.value
            #expect(cache.entries.count <= ShelfRows.capacity)
            #expect(cache.entries[words[index + step]] != nil)
        }
        #expect(cache.entries[words[0]] == nil)
        await cache.request(words, at: 27_199)?.value
        #expect(cache.entries[words[27_199]] != nil)
        await cache.request(words, at: words.count - 1)?.value
        #expect(cache.entries[words.last!] != nil)
        #expect(cache.request([], at: 0) == nil)
    }

    @Test func slowShelfBatchesCannotEvictTheReadersCurrentWindow() async throws {
        let words = (0..<2_000).map { "shelf-\($0)" }
        let gate = LookupGate()
        let cache = ShelfRows { batch in
            _ = await gate.lookup(batch[0])
            return batch.map { Hit(word: $0, pos: "noun", gloss: "Meaning", form: false) }
        }
        var earlier: [(Task<Void, Never>, LookupGate.Call)] = []
        for index in stride(from: 100, through: 700, by: 100) {
            let task = try #require(cache.request(words, at: index))
            earlier.append((task, try await gate.next()))
        }
        let visible = try #require(cache.request(words, at: 1_500))
        let call = try await gate.next()
        call.reply.resume(returning: nil)
        await visible.value
        for (task, call) in earlier.reversed() {
            call.reply.resume(returning: nil)
            await task.value
            #expect(cache.entries.count <= ShelfRows.capacity)
        }
        #expect(cache.entries[words[1_500]] != nil)
        #expect(cache.entries[words[1_500 + ShelfRows.step]] != nil)
        #expect(cache.entries[words[100]] == nil)
        let back = try #require(cache.request(words, at: 100))
        let again = try await gate.next()
        again.reply.resume(returning: nil)
        await back.value
        #expect(cache.entries[words[100]] != nil)
        #expect(cache.entries[words[1_500]] != nil)
    }

    @Test func leavingTheOldWidthCannotCancelTheNewField() async throws {
        let phone = UUID(), sidebar = UUID()
        var opened: [String] = []
        search.resume(on: phone)
        search.edit("*ology") { opened.append($0) }
        let pending = try await gate.next()
        search.resume(on: sidebar)
        #expect(search.submit() == nil)
        search.pause(on: phone)
        pending.reply.resume(returning: Suggestions(hits: [Hit(word: "biology", pos: "", gloss: "", form: false)], guess: false))
        await search.job?.value
        checkAnswer("*ology", "biology")
        #expect(opened == ["biology"])
        search.pause(on: sidebar)
        #expect(search.job == nil)
    }

    @Test func fieldEditsReusePrefixesAndRejectLateSubmissions() async throws {
        var opened: [String] = []
        func edit(_ text: String) { search.edit(text) { opened.append($0) } }
        edit("ru")
        let first = try await gate.next()
        first.reply.resume(returning: Suggestions(hits: [Hit(word: "run", pos: "verb", gloss: "", form: false)], guess: false))
        await search.job?.value
        edit("runt")
        let later = try await gate.next()
        let pending = search.job
        #expect(search.submit() == nil)
        edit("ru")
        checkAnswer("ru", "run")
        #expect(search.job == nil)
        later.reply.resume(returning: Suggestions(hits: [], guess: false))
        await pending?.value
        #expect(opened.isEmpty)
        #expect(search.submit() == "run")
        edit("")
        edit("ru")
        #expect(!search.hasDisplayed)
        let again = try await gate.next()
        let cancelled = search.job
        #expect(search.submit() == nil)
        let screen = UUID()
        search.resume(on: screen)
        search.pause(on: screen)
        again.reply.resume(returning: Suggestions(hits: [Hit(word: "run", pos: "", gloss: "", form: false)], guess: false))
        await cancelled?.value
        #expect(opened.isEmpty && !search.hasDisplayed)
    }
}
