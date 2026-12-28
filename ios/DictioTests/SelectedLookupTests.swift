import Foundation
import Synchronization
import Testing
@testable import Dictio

struct SelectedLookupTests {
    @Test func exactMatchResolvesDirectlyAgainstRealDictionary() {
        #expect(SelectedLookup.resolveExact("ephemeral") == "ephemeral")
        #expect(SelectedLookup.resolveExact("  “Serene.”  ") == "serene")
        #expect(SelectedLookup.resolveExact("went") == "went")
        #expect(SelectedLookup.resolveExact("Paris") == "Paris")
        #expect(SelectedLookup.resolveExact("serendip") == "Serendip")
        #expect(SelectedLookup.resolveExact("*ology") == nil)
        #expect(SelectedLookup.resolveExact("what?") == "what")
        #expect(SelectedLookup.resolveExact("“what?”") == "what")
        #expect(SelectedLookup.resolveExact("(serene?!)") == "serene")
        #expect(SelectedLookup.resolveExact("“www.example.com?”") == nil)
        #expect(SelectedLookup.resolveExact("what??") == nil)
        #expect(SelectedLookup.resolveExact("“wh?t?”") == nil)
        #expect(SelectedLookup.canAttemptRecovery("what??") == false)
        #expect(SelectedLookup.canAttemptRecovery("“www.example.com?”") == false)
        #expect(SelectedLookup.resolveExact("acommodatoin") == nil)
        #expect(SelectedLookup.resolveExact("ephemeral beauty") == nil)
    }

    @Test func misspelledWordRecoversCredibleSuggestionsWithGloss() async {
        let recovery = await SelectedLookup.recover("acommodatoin")
        guard case .suggestions(let query, let hits) = recovery else {
            Issue.record("Expected spelling suggestions, got \(recovery)")
            return
        }
        #expect(query == "acommodatoin")
        #expect((1...SelectedLookup.maxSuggestions).contains(hits.count))
        #expect(hits.first?.word == "accommodation")
        #expect(hits.allSatisfy { !$0.gloss.isEmpty })
    }

    @Test func clippedWordRecoversCrediblePrefixSuggestions() async {
        let recovery = await SelectedLookup.recover("serendipi")
        guard case .suggestions(let query, let hits) = recovery else {
            Issue.record("Expected suggestions for clipped word, got \(recovery)")
            return
        }
        #expect(query == "serendipi")
        #expect((1...SelectedLookup.maxSuggestions).contains(hits.count))
        #expect(hits.contains { $0.word == "serendipity" })
        #expect(hits.allSatisfy { !$0.gloss.isEmpty })
    }

    @Test func shortPhraseRecoversUniqueKnownWordsInOrderWithGloss() async {
        let recovery = await SelectedLookup.recover("“Ephemeral beauty and ephemeral calm.”")
        guard case .words(let query, let hits) = recovery else {
            Issue.record("Expected individual words recovery, got \(recovery)")
            return
        }
        #expect(query == "Ephemeral beauty and ephemeral calm")
        #expect(hits.map(\.word) == ["ephemeral", "beauty", "and", "calm"])
        #expect(hits.allSatisfy { !$0.gloss.isEmpty })
    }

    @Test func shortPhraseWithMisspelledCompoundRecoversPhraseGuess() async {
        let recovery = await SelectedLookup.recover("ice creem")
        guard case .suggestions(_, let hits) = recovery else {
            Issue.record("Expected phrase spelling suggestion, got \(recovery)")
            return
        }
        #expect(hits.contains { $0.word == "ice cream" })
    }

    @Test func longSelectionAndWildcardsNeverTriggerSuggestScans() async {
        let suggestCalls = Mutex<[String]>([])
        let resolveCalls = Mutex<[String]>([])
        let engine = SelectedLookupEngine(
            resolve: { text, _ in
                resolveCalls.withLock { $0.append(text) }
                return nil
            },
            suggest: { query, _ in
                suggestCalls.withLock { $0.append(query) }
                return Suggestions(hits: [], guess: false)
            },
            rows: { _ in [] }
        )

        let longWildcard = String(repeating: "a*b?", count: 40)
        #expect(!SelectedLookup.canAttemptRecovery(longWildcard))
        #expect(SelectedLookup.resolveExact(longWildcard, engine: engine) == nil)
        #expect(await SelectedLookup.recover(longWildcard, engine: engine) == .none)

        let longSentence = "This is a much longer sentence selected from an article that should never run recovery."
        #expect(!SelectedLookup.canAttemptRecovery(longSentence))
        #expect(await SelectedLookup.recover(longSentence, engine: engine) == .none)

        let tooManyWords = "one two three four five six seven"
        #expect(!SelectedLookup.canAttemptRecovery(tooManyWords))
        #expect(await SelectedLookup.recover(tooManyWords, engine: engine) == .none)

        let shortWildcard = "cr?ss*word"
        #expect(await SelectedLookup.recover(shortWildcard, engine: engine) == .none)

        let url = "https://example.com/serene?q=1"
        #expect(!SelectedLookup.canAttemptRecovery(url))
        #expect(await SelectedLookup.recover(url, engine: engine) == .none)

        let email = "reader@example.com"
        #expect(!SelectedLookup.canAttemptRecovery(email))
        #expect(await SelectedLookup.recover(email, engine: engine) == .none)

        let calledSuggest = suggestCalls.withLock { $0 }
        #expect(calledSuggest.isEmpty, "Wildcard, URL, email, or long selections must never call suggest: \(calledSuggest)")
        #expect(resolveCalls.withLock { $0 }.allSatisfy { $0.count <= SelectedLookup.maxSelectionChars + 40 })
    }

    @Test func trailingQuestionMarkStripsSafelyWithoutWildcardSuggest() async {
        let suggestCalls = Mutex<[String]>([])
        let engine = SelectedLookupEngine(
            resolve: { _, _ in nil },
            suggest: { query, _ in
                suggestCalls.withLock { $0.append(query) }
                return Suggestions(
                    hits: [Hit(word: "accommodation", pos: "noun", gloss: "The act of accommodating.", form: false)],
                    guess: true
                )
            },
            rows: { _ in [] }
        )

        let recovery = await SelectedLookup.recover("“acommodatoin?!”", engine: engine)
        guard case .suggestions(let query, let hits) = recovery else {
            Issue.record("Expected suggestion without wildcard scan")
            return
        }
        #expect(query == "acommodatoin")
        #expect(hits.map(\.word) == ["accommodation"])
        let called = suggestCalls.withLock { $0 }
        #expect(called == ["acommodatoin"])
        #expect(called.allSatisfy { !$0.contains("?") && !$0.contains("*") })
    }

    @Test func shortAmbiguousPrefixDoesNotProduceNoisySuggestions() async {
        let engine = SelectedLookupEngine(
            resolve: { _, _ in nil },
            suggest: { _, _ in
                Suggestions(
                    hits: [Hit(word: "xylophone", pos: "noun", gloss: "An instrument.", form: false)],
                    guess: false
                )
            },
            rows: { _ in [] }
        )
        #expect(await SelectedLookup.recover("xy", engine: engine) == .none)
        #expect(await SelectedLookup.recover("xyl", engine: engine) == .none)
    }

    @Test func missingEntryOnlyEchoesShortWordSelections() {
        #expect(SelectedLookup.unmatchedQuery(in: "  “zxqjvkw?”  ") == "zxqjvkw")
        #expect(SelectedLookup.unmatchedQuery(in: "one two three four") == "one two three four")
        for text in [
            "", "…", "12345", "user@example.com", "https://example.com", "*ology",
            "one two three four five", String(repeating: "a", count: 41), String(repeating: "a", count: 80)
        ] {
            #expect(SelectedLookup.unmatchedQuery(in: text) == nil)
        }
    }
}
