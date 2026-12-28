import AppIntents
import Foundation
import Testing
@testable import Dictio

/// Runs against the real dictionary that ships in the app.
struct LexiconTests {
    @Test func shortcutRequiresAnExactEntryAndKeepsTheBaseMeaning() {
        #expect(DefineWord.definition("went") == "simple past of go — To move or travel from one place to another.")
        #expect(DefineWord.definition("“red herring”")?.contains("real issue") == true)
        #expect(DefineWord.definition("fonetic") == nil)
        #expect(DefineWord.definition("*ology") == nil)
    }

    @Test func shortcutRunsWithTheInstalledDictionary() async throws {
        let intent = DefineWord()
        intent.word = "went"
        let result = try await intent.perform()
        #expect(result.value == "simple past of go — To move or travel from one place to another.")
        intent.word = "fonetic"
        await #expect(throws: (any Error).self) {
            _ = try await intent.perform()
        }
    }

    let lexicon = Lexicon.shared

    @Test(arguments: [
        ("ephemeral", "ephemeral"), ("ephem", "ephemeral"), ("take of", "take off"), ("Polish", "Polish"), ("polish", "polish"),
        ("serendipi", "serendipity"),
    ])
    func firstSuggestion(typed: String, expected: String) {
        #expect(lexicon.suggest(typed).hits.first?.word == expected)
    }

    @Test(arguments: [("cafe", "café"), ("cant", "can't"), ("polish", "Polish")])
    func otherSpellingsAreCloseBehind(typed: String, expected: String) {
        #expect(lexicon.suggest(typed).hits.prefix(6).contains { $0.word == expected })
    }

    @Test func onlyTheAnswerIncludesASharedPronunciation() throws {
        let hits = lexicon.suggest("seren").hits
        let pronunciation = try #require(lexicon.page("serene")?.entry.ipa.first)
        #expect(hits.first?.ipa == "\(pronunciation.region) \(pronunciation.text)")
        #expect(hits.dropFirst().allSatisfy { $0.ipa == nil })
        #expect(lexicon.suggest("lead").hits.first?.ipa == nil)
        #expect(lexicon.suggest("went").hits.first?.ipa == nil)
        #expect(lexicon.rows(["serene"]).first?.ipa == nil)
    }

    @Test func misspellingsAreGuessed() {
        let found = lexicon.suggest("acommodatoin")
        #expect(found.guess)
        #expect(found.hits.first?.word == "accommodation")
    }

    @Test(arguments: [("went", "go"), ("mice", "mouse"), ("colour", "color"), ("took off", "take off"), ("recieve", "receive"), ("accomodate", "accommodate"), ("hath", "have"), ("lent", "lend"), ("imagines", "imagine"), ("well known", "well-known")])
    func formsOpenTheirBaseWord(form: String, base: String) throws {
        let page = try #require(lexicon.page(form))
        #expect(page.word == base)
        #expect(page.via?.word == form)
    }

    @Test(arguments: ["mitochondrion", "formulate", "recruiter", "taquito", "sooth"])
    func wordsThatMentionAFormKeepTheirOwnPage(word: String) throws {
        let page = try #require(lexicon.page(word))
        #expect(page.word == word && page.via == nil)
    }

    @Test func pagesNameTheirLookalikes() throws {
        #expect(try #require(lexicon.page("polish")).lookalikes.contains("Polish"))
    }

    @Test func everydayMeaningsComeFirst() throws {
        let run = try #require(lexicon.page("run"))
        let verb = try #require(run.entry.words.first?.parts.first)
        #expect(verb.pos == "verb")
        #expect(verb.senses.filter { !$0.more }.count == 4)
        #expect(verb.senses.count > 20)
    }

    @Test func homographsStayApart() throws {
        #expect(try #require(lexicon.page("bank")).entry.words.count >= 3)
    }

    @Test func aWordThatIsAlsoAFormSaysSo() throws {
        #expect(try #require(lexicon.page("saw")).entry.also.contains { $0.word == "see" })
    }

    @Test func tappedWordsResolve() {
        for word in ["Set", "Us", "Running", "This", "Good"] {
            #expect(lexicon.resolve(word, maybeStart: true) == word.lowercased())
        }
        for word in ["I", "Paris", "China", "NASA"] {
            #expect(lexicon.resolve(word, maybeStart: true) == word)
        }
        #expect(lexicon.resolve("“ephemeral,”", maybeStart: true) == "ephemeral")
        #expect(lexicon.resolve("dog's", maybeStart: false) == "dog")
        for word in ["it's", "one's", "McDonald's"] {
            #expect(lexicon.resolve(word, maybeStart: true) == word)
        }
        #expect(lexicon.resolve("https://example.com", maybeStart: true) == nil)
    }

    @Test func everySuggestionOpens() throws {
        for prefix in ["a", "b", "th", "pre", "un", "x", "é", "1", "take "] {
            for hit in lexicon.suggest(prefix).hits {
                #expect(lexicon.page(hit.word) != nil, "\(hit.word)")
            }
        }
    }
}

@MainActor
struct LibraryTests {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func savedWordsPersistNewestFirst() {
        let library = Library(folder: folder)
        library.setSaved("run", true)
        library.setSaved("Polish", true)
        library.setSaved("run", true)
        #expect(Library(folder: folder).saved == ["run", "Polish"])
        library.setSaved("run", false)
        #expect(Library(folder: folder).saved == ["Polish"])
    }

    @Test func recentWordsAreUniqueAndCapped() {
        let library = Library(folder: folder)
        for n in 0..<(Library.recentLimit + 5) { library.record("word \(n)") }
        library.record("word 100")
        #expect(library.recent.count == Library.recentLimit)
        #expect(library.recent.first == "word 100")
        #expect(library.recent.filter { $0 == "word 100" }.count == 1)
    }

    @Test func pausingStopsRecordingAndClearingKeepsSavedWords() {
        let library = Library(folder: folder)
        library.setSaved("cat", true)
        library.record("dog")
        library.setRecordsRecent(false)
        library.record("bird")
        #expect(library.recent == ["dog"])
        library.clearRecent()
        let reopened = Library(folder: folder)
        #expect(reopened.recent.isEmpty && !reopened.recordsRecent && reopened.saved == ["cat"])
    }

    @Test func theAppAndExtensionSeeEachOthersChanges() {
        let app = Library(folder: folder), sheet = Library(folder: folder)
        sheet.setSaved("serendipity", true)
        app.setSaved("ephemeral", true)
        #expect(app.saved == ["ephemeral", "serendipity"])
    }

    @Test func clearAndPauseStayAheadOfPendingHistoryWrites() {
        let library = Library(folder: folder)
        library.setSaved("anchor", true)
        for n in 0..<30 { library.record("before \(n)") }
        library.clearRecent()
        library.record("after")
        library.setRecordsRecent(false)
        library.record("private")
        let reopened = Library(folder: folder)
        #expect(reopened.recent == ["after"])
        #expect(!reopened.recordsRecent)
        #expect(reopened.isSaved("anchor"))
        reopened.setRecordsRecent(true)
        reopened.record("again")
        reopened.removeRecent("after")
        library.reload()
        #expect(library.recent == ["again"])
    }

    @Test func visitsFromTheExtensionAndAppAreMergedAcrossReloads() {
        let app = Library(folder: folder), sheet = Library(folder: folder)
        app.record("first")
        sheet.record("second")
        app.record("third")
        app.reload()
        #expect(app.recent == ["third", "second", "first"])
        sheet.setRecordsRecent(false)
        app.record("must not persist")
        app.reload()
        #expect(app.recent == ["third", "second", "first"])
        #expect(!app.recordsRecent)
    }

    @Test func recentWordsStayOutOfBackups() throws {
        let library = Library(folder: folder)
        library.record("private")
        library.setSaved("kept", true)
        library.finishVisits()
        let excluded = { (name: String) in
            try self.folder.appending(path: name).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        }
        #expect(try excluded("recent.json") == true)
        #expect(try excluded("saved.json") == false)
    }

    @Test func rapidVisitsRespectOrderAndStayInTheirOwnLibrary() {
        let app = Library(folder: folder), sheet = Library(folder: folder)
        let other = Library(folder: folder.appending(path: "other"))
        for i in 0..<400 {
            (i.isMultiple(of: 2) ? app : sheet).record("word \(i)")
            if i.isMultiple(of: 50) { other.record("other \(i)") }
        }
        sheet.record("word 250")
        app.setSaved("one", true)
        sheet.setSaved("two", true)
        app.setSaved("one", false)
        app.reload()
        #expect(app.recent == ["word 250"] + (200..<400).reversed().filter { $0 != 250 }.map { "word \($0)" })
        #expect(app.saved == ["two"] && app.isSaved("two") && !app.isSaved("one"))
        #expect(Library(folder: folder.appending(path: "other")).recent == other.recent)
    }
}

struct TextTests {
    @Test func unicodeWordsAndLongDefinitions() {
        let joined = "foo\u{200D}bar"
        #expect(WordText.words(in: joined) == [joined.startIndex..<joined.endIndex])
        let text = "cafe\u{301} “isn’t” 2026年 co‑op 😀 naïve 𐐀-word a--b"
        let words = WordText.words(in: text)
        #expect(words.map { String(text[$0]) } == ["café", "isn’t", "2026年", "co", "op", "naïve", "𐐀-word", "a", "b"])
        let long = "Serene serene " + (0..<80).map { "example\($0)" }.joined(separator: " ")
        let ranges = WordText.words(in: long)
        #expect(ranges.count == 82)
        #expect(WordText.notable(ranges, in: long) == [0] + Array(2...12))
    }

    @Test func wordsAndSentenceStarts() {
        let text = "To can't. Well-known (Café) “Set” 3."
        let words = WordText.words(in: text)
        #expect(words.map { String(text[$0]) } == ["To", "can't", "Well-known", "Café", "Set", "3"])
        #expect(words.map { WordText.startsSentence($0, in: text) } == [true, false, true, false, false, false])
    }

    @Test func unicodeWordsKeepGraphemeSemantics() {
        let cases: [(String, [String])] = [
            (
                "cafe\u{301} “isn’t” 2026年 co‑op 😀 naïve 𐐀-word a--b",
                ["café", "isn’t", "2026年", "co", "op", "naïve", "𐐀-word", "a", "b"]
            ),
            ("\u{093F}n\u{0308}", ["n\u{0308}"]),
            ("a--b rock-'n'-roll 'quoted' -lead trail-", ["a", "b", "rock", "n", "roll", "quoted", "lead", "trail"]),
            ("1\u{FE0F}\u{20E3} Ⅷ ½ ٣", ["1\u{FE0F}\u{20E3}", "Ⅷ", "½", "٣"]),
            ("क्ष कि नमस्ते", ["क्ष", "कि", "नमस्ते"]),
            ("🇺🇸 👨‍👩‍👧‍👦 😀", []),
        ]
        for (text, expected) in cases {
            let words = WordText.words(in: text)
            #expect(words.map { String(text[$0]) } == expected, "\(text.debugDescription)")
            let utf16 = WordText.utf16Ranges(for: words, in: text)
            let units = Array(text.utf16)
            #expect(utf16.count == words.count)
            for (word, range) in zip(words, utf16) {
                #expect(String(decoding: units[range], as: UTF16.self) == String(text[word]))
            }
        }
    }

    @Test func exportQuotesCommasAndQuotes() {
        let csv = SavedWords(words: ["ephemeral", "no such \"word\""]).csv
        #expect(csv.hasPrefix("word,part of speech,meaning,source\r\n\"ephemeral\",\"adjective\","))
        #expect(csv.contains("\"no such \"\"word\"\"\",\"\",\"\","))
        #expect(csv.contains("https://en.wiktionary.org/wiki/ephemeral#English (CC BY-SA 4.0)"))
    }
}
