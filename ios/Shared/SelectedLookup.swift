import Foundation

/// Off-main recovery results when text shared from another app has no exact entry.
enum SelectedRecovery: Equatable, Sendable {
    /// Credible spelling or clipped-word suggestions for a single token or short misspelled phrase.
    case suggestions(query: String, hits: [Hit])
    /// Individual known words extracted from a short phrase with no combined entry.
    case words(query: String, hits: [Hit])
    /// Nothing credible to offer (empty, too long, URL/email, or unrecognized text).
    case none
}

/// Lookup abstraction so selection resolution and recovery stay unit-testable without UI.
struct SelectedLookupEngine: Sendable {
    var resolve: @Sendable (_ text: String, _ maybeStart: Bool) -> String?
    var suggest: @Sendable (_ query: String, _ limit: Int) -> Suggestions
    var rows: @Sendable (_ words: [String]) -> [Hit]

    static let live = SelectedLookupEngine(
        resolve: { Lexicon.shared.resolve($0, maybeStart: $1) },
        suggest: { Lexicon.shared.suggest($0, limit: $1) },
        rows: { Lexicon.shared.rows($0) }
    )
}

/// Resolves text selected in another app: exact match first, then bounded off-main recovery.
enum SelectedLookup {
    /// Matches `MAX_QUERY` in the Rust engine. Selections beyond this are never scanned.
    nonisolated static let maxSelectionChars = 80
    /// Hard cap on raw characters inspected during trimming so megabyte shares stay O(1).
    nonisolated static let maxRawInspectScalars = 1024
    /// Maximum words considered a short phrase for individual-word recovery.
    nonisolated static let maxPhraseWords = 6
    /// Maximum number of suggestions shown in the tiny recovery list.
    nonisolated static let maxSuggestions = 5
    /// Minimum word length for spelling-guess recovery.
    nonisolated static let minGuessLength = 3
    /// Minimum word length for prefix/clipped-word recovery (`guess == false`).
    nonisolated static let minPrefixLength = 4
    /// Maximum single-token length passed to suggestion lookup.
    nonisolated static let maxSuggestChars = 40

    /// Strip a single question mark only at the end of a sentence. Keep
    /// internal or repeated wildcards out of both resolve and suggestions.
    private nonisolated static func query(_ raw: String, maxChars: Int) -> String? {
        guard var text = collapsedSelection(raw, maxChars: maxChars) else { return nil }
        if let end = text.lastIndex(where: { !"\"'”’)]}!»".contains($0) }), text[end] == "?" {
            text.remove(at: end)
        }
        guard !text.isEmpty, !isNonDictionaryText(text) else { return nil }
        return text
    }

    nonisolated static func resolveExact(_ raw: String, engine: SelectedLookupEngine = .live) -> String? {
        guard let bounded = query(raw, maxChars: maxSelectionChars + 40) else { return nil }
        return engine.resolve(bounded, true)
    }

    /// Cheap synchronous check so clearly unrecoverable selections (empty, long prose, URLs)
    /// skip background work and render the empty state immediately with no loading flash.
    nonisolated static func canAttemptRecovery(_ raw: String) -> Bool {
        guard let bounded = query(raw, maxChars: maxSelectionChars) else { return false }
        let words = WordText.words(in: bounded)
        guard !words.isEmpty, words.count <= maxPhraseWords else { return false }
        return words.contains { range in bounded[range].contains(where: \.isLetter) }
    }

    /// Echo only a short, word-like selection when lookup and suggestions both miss.
    nonisolated static func unmatchedQuery(in raw: String) -> String? {
        guard let bounded = query(raw, maxChars: 59), bounded.contains(where: \.isLetter) else { return nil }
        let parts = WordText.words(in: bounded)
        guard let first = parts.first, let last = parts.last, parts.count <= 4,
              parts.allSatisfy({ bounded[$0].count <= maxSuggestChars }) else { return nil }
        return String(bounded[first.lowerBound..<last.upperBound])
    }

    /// Runs off the main actor after exact lookup fails. Never invokes wildcard scans,
    /// never touches the clipboard, and never auto-opens a result.
    @concurrent nonisolated static func recover(
        _ raw: String,
        engine: SelectedLookupEngine = .live
    ) async -> SelectedRecovery {
        guard !Task.isCancelled else { return .none }
        return recoverSync(raw, engine: engine)
    }

    nonisolated static func recoverSync(
        _ raw: String,
        engine: SelectedLookupEngine = .live
    ) -> SelectedRecovery {
        guard let bounded = query(raw, maxChars: maxSelectionChars) else { return .none }

        let wordRanges = WordText.words(in: bounded)
        guard !wordRanges.isEmpty, wordRanges.count <= maxPhraseWords else { return .none }

        if wordRanges.count == 1 {
            return recoverSingleWord(
                token: String(bounded[wordRanges[0]]),
                engine: engine
            )
        }
        return recoverShortPhrase(
            bounded: bounded,
            wordRanges: wordRanges,
            engine: engine
        )
    }

    // MARK: - Private helpers

    private nonisolated static func recoverSingleWord(
        token: String,
        engine: SelectedLookupEngine
    ) -> SelectedRecovery {
        guard token.contains(where: \.isLetter) else { return .none }
        guard token.count <= maxSuggestChars else { return .none }
        guard !containsWildcard(token) else { return .none }

        // A known word recovered from a longer selection is a suggestion
        // until the reader explicitly chooses it.
        if let exact = engine.resolve(token, true) {
            let hits = engine.rows([exact])
            if !hits.isEmpty {
                return .suggestions(query: token, hits: hits)
            }
        }

        guard token.count >= minGuessLength else { return .none }
        guard !Task.isCancelled else { return .none }
        let found = engine.suggest(token, maxSuggestions)
        guard !found.hits.isEmpty else { return .none }

        // Prefix hits (`guess == false`) are only credible when the user clipped a longer word.
        if !found.guess && token.count < minPrefixLength {
            return .none
        }

        let hits = Array(found.hits.prefix(maxSuggestions))
        return hits.isEmpty ? .none : .suggestions(query: token, hits: hits)
    }

    private nonisolated static func recoverShortPhrase(
        bounded: String,
        wordRanges: [Range<String.Index>],
        engine: SelectedLookupEngine
    ) -> SelectedRecovery {
        var resolvedWords: [String] = []
        resolvedWords.reserveCapacity(wordRanges.count)
        var seen = Set<String>()
        var letterTokens = 0
        var unresolvedLetterTokens = 0

        for range in wordRanges {
            guard !Task.isCancelled else { return .none }
            let token = String(bounded[range])
            guard token.contains(where: \.isLetter) else { continue }
            letterTokens += 1
            let sentenceStart = WordText.startsSentence(range, in: bounded)
            if let word = engine.resolve(token, sentenceStart) {
                if seen.insert(word).inserted {
                    resolvedWords.append(word)
                }
            } else {
                unresolvedLetterTokens += 1
            }
        }

        guard letterTokens > 0 else { return .none }

        // For a 2–3 word selection with a typo (e.g. "ice creem" or "well knwon"),
        // check for a close phrase spelling guess without ever running wildcard scans.
        if unresolvedLetterTokens > 0,
           wordRanges.count <= 3,
           bounded.count <= maxSuggestChars,
           !containsWildcard(bounded)
        {
            let phraseQuery = cleanPhraseForSuggest(bounded)
            if !phraseQuery.isEmpty,
               !containsWildcard(phraseQuery),
               phraseQuery.count <= maxSuggestChars
            {
                let guessed = engine.suggest(phraseQuery, maxSuggestions)
                if guessed.guess, !guessed.hits.isEmpty {
                    let phraseHits = guessed.hits.filter { $0.word.contains(" ") || $0.word.contains("-") }
                    if resolvedWords.isEmpty {
                        return .suggestions(query: phraseQuery, hits: Array(guessed.hits.prefix(maxSuggestions)))
                    }
                    if !phraseHits.isEmpty {
                        return .suggestions(query: phraseQuery, hits: Array(phraseHits.prefix(maxSuggestions)))
                    }
                }
            }
        }

        guard !resolvedWords.isEmpty else { return .none }
        let byWord = Dictionary(uniqueKeysWithValues: engine.rows(resolvedWords).map { ($0.word, $0) })
        let orderedHits = resolvedWords.compactMap { byWord[$0] }
        guard !orderedHits.isEmpty else { return .none }
        return .words(query: displayPhrase(bounded), hits: orderedHits)
    }

    /// Collapses whitespace within bounded work. Returns `nil` when empty or longer than `maxChars`.
    nonisolated static func collapsedSelection(_ raw: String, maxChars: Int) -> String? {
        var result = ""
        result.reserveCapacity(maxChars)
        var inspected = 0
        var charCount = 0
        var pendingSpace = false
        var started = false

        for scalar in raw.unicodeScalars {
            inspected += 1
            if inspected > maxRawInspectScalars {
                return nil
            }
            if scalar.properties.isWhitespace {
                if started { pendingSpace = true }
                continue
            }
            if pendingSpace {
                charCount += 1
                if charCount > maxChars { return nil }
                result.append(" ")
                pendingSpace = false
            }
            started = true
            charCount += 1
            if charCount > maxChars { return nil }
            result.unicodeScalars.append(scalar)
        }
        return result.isEmpty ? nil : result
    }

    private nonisolated static func containsWildcard(_ text: String) -> Bool {
        text.contains("*") || text.contains("?")
    }

    private nonisolated static func cleanPhraseForSuggest(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        return trimmed.isEmpty ? text : trimmed
    }

    private nonisolated static func displayPhrase(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        return trimmed.isEmpty ? text : trimmed
    }

    private nonisolated static func isNonDictionaryText(_ text: String) -> Bool {
        let lower = text.drop(while: { !$0.isLetter && !$0.isNumber }).lowercased()
        if lower.contains("://") || lower.hasPrefix("www.") || lower.hasPrefix("mailto:") {
            return true
        }
        if text.contains("@") || text.contains("*") || text.contains("?") {
            return true
        }
        // Reject file paths or URL-like multi-slash segments, while allowing "calm/serene".
        if text.filter({ $0 == "/" }).count >= 2 || text.contains("\\") {
            return true
        }
        return false
    }
}
