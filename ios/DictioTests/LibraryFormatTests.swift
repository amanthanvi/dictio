import Foundation
import Testing
@testable import Dictio

struct LibraryFormatTests {
    @Test func csvParsesBOMQuotedMultilineAndEscapedQuotes() throws {
        let csv = "\u{FEFF}\"word\",\"part of speech\",\"meaning\",\"source\"\r\n"
            + "\"Polish\",\"adjective\",\"from\r\nPoland\",\"https://en.wiktionary.org/wiki/Polish#English (CC BY-SA 4.0)\"\r\n"
            + "\"say \"\"hi\"\"\",\"phrase\",\"a greeting, casual\",\"src\"\n"
            + "\"line\nbreak\",\"noun\",\"multiline word\",\"src\"\r\n\r\n"

        let words = try LibraryFormat.parseImport(data: Data(csv.utf8), kind: .csv)
        #expect(words == ["Polish", "say \"hi\"", "line\nbreak"])
    }

    @Test func csvRejectsWrongHeadersAndColumnCountsWithoutGuessing() {
        let badHeaders = [
            "term,definition\nfoo,bar\n",
            "word,meaning\nfoo,bar\n",
            "word,part of speech,meaning\nfoo,noun,bar\n",
            "meaning,word,part of speech,source\na,b,c,d\n",
            "foo,bar\nbaz,qux\n",
        ]
        for sample in badHeaders {
            #expect(throws: SavedImportError.invalidHeader) {
                try LibraryFormat.parseImport(data: Data(sample.utf8), kind: .csv)
            }
        }

        let shortRow = "word,part of speech,meaning,source\r\n\"ok\",\"n\",\"g\",\"s\"\r\n\"bad\",\"n\",\"g\"\r\n"
        #expect(throws: SavedImportError.invalidColumnCount(row: 2, expected: 4, actual: 3)) {
            try LibraryFormat.parseImport(data: Data(shortRow.utf8), kind: .csv)
        }

        let extraRow = "word,part of speech,meaning,source\r\n\"bad\",\"n\",\"g\",\"s\",\"extra\"\r\n"
        #expect(throws: SavedImportError.invalidColumnCount(row: 1, expected: 4, actual: 5)) {
            try LibraryFormat.parseImport(data: Data(extraRow.utf8), kind: .csv)
        }
    }

    @Test func csvRejectsMalformedQuotesEmptyWordInvalidUTF8AndBounds() {
        let unclosed = "word,part of speech,meaning,source\r\n\"open,n,g,s"
        #expect(throws: SavedImportError.unclosedQuote(line: 2)) {
            try LibraryFormat.parseImport(data: Data(unclosed.utf8), kind: .csv)
        }

        let strayQuote = "word,part of speech,meaning,source\r\nfoo\"bar,n,g,s\r\n"
        #expect(throws: SavedImportError.malformedCSV(line: 2)) {
            try LibraryFormat.parseImport(data: Data(strayQuote.utf8), kind: .csv)
        }

        let emptyWord = "word,part of speech,meaning,source\r\n\"   \",\"n\",\"g\",\"s\"\r\n"
        #expect(throws: SavedImportError.emptyWord(row: 1)) {
            try LibraryFormat.parseImport(data: Data(emptyWord.utf8), kind: .csv)
        }

        #expect(throws: SavedImportError.invalidEncoding) {
            try LibraryFormat.parseImport(data: Data([0xFF, 0xFE, 0x20]), kind: .plainText)
        }

        #expect(throws: SavedImportError.containsNullByte) {
            try LibraryFormat.parseImport(data: Data([0x61, 0x00, 0x62]), kind: .plainText)
        }

        #expect(throws: SavedImportError.fileTooLarge(limitBytes: 10)) {
            try LibraryFormat.parseImport(data: Data("01234567890".utf8), kind: .plainText, maxBytes: 10)
        }

        #expect(throws: SavedImportError.tooManyEntries(limit: 2)) {
            try LibraryFormat.parseImport(data: Data("one\ntwo\nthree\n".utf8), kind: .plainText, maxEntries: 2)
        }
    }

    @Test func longImportsAreRejectedAndMultilineKeysCannotSplitIntoExtraHits() {
        let word = String(repeating: "x", count: 513)
        #expect(throws: SavedImportError.wordTooLong) {
            try LibraryFormat.parseImport(data: Data(word.utf8), kind: .plainText)
        }
        #expect(throws: SavedImportError.wordTooLong) {
            try LibraryFormat.parseImport(data: Data("word,part of speech,meaning,source\r\n\(word),,,\r\n".utf8), kind: .csv)
        }
        #expect(Lexicon.shared.rows(["run\ncat", "run\r\ncat", "go"]).map(\.word) == ["go"])
    }

    @Test func headerOnlyCSVProducesZeroEntriesAndPlainTextPreservesCaseAndOrder() throws {
        let headerOnly = "word,part of speech,meaning,source\r\n"
        #expect(try LibraryFormat.parseImport(data: Data(headerOnly.utf8), kind: .csv).isEmpty)

        let text = "\u{FEFF}Polish\r\n\r\npolish\n\n  \nUnlistedWord\r\"quoted\"\n"
        #expect(try LibraryFormat.parseImport(data: Data(text.utf8), kind: .plainText) == [
            "Polish",
            "polish",
            "UnlistedWord",
            "\"quoted\"",
        ])
    }

    @Test func savedWordsRoundTripsCSVWithAttributionAndMultilineWord() throws {
        let input = ["ephemeral", "Polish", "no such \"word\"", "comma,word", "line\nbreak"]
        let csv = SavedWords(words: input).csv
        #expect(csv.hasPrefix("word,part of speech,meaning,source\r\n"))
        #expect(csv.contains("https://en.wiktionary.org/wiki/ephemeral#English (CC BY-SA 4.0)"))
        let parsed = try LibraryFormat.parseImport(data: Data(csv.utf8), kind: .csv)
        #expect(parsed == input)
    }

    @MainActor
    @Test func importAppendsBehindExistingPreservesCaseAndReportsCounts() async throws {
        let folder = URL.temporaryDirectory.appending(path: "dictio-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let library = Library(folder: folder)
        library.setSaved("existing", true)
        library.setSaved("newest", true)

        let text = "beta\nexisting\nBeta\nbeta\nmissingword\nalpha\n"
        let report = try await library.importSaved(data: Data(text.utf8), kind: .plainText) { batch in
            Set(batch.filter { $0 != "missingword" })
        }

        #expect(library.saved == ["newest", "existing", "beta", "Beta", "missingword", "alpha"])
        #expect(report == SavedImportReport(
            totalEntries: 6,
            added: 4,
            alreadySaved: 1,
            duplicateInFile: 1,
            unavailable: 1
        ))
        #expect(report.summary.contains("Added 4 words."))
        #expect(report.summary.contains("1 already saved."))
        #expect(report.summary.contains("1 duplicate in file."))
        #expect(report.summary.contains("1 not in this edition."))
    }

    @MainActor
    @Test func largeLibrarySurvivesFileTransferAndExtensionWrites() async throws {
        let folder = URL.temporaryDirectory.appending(path: "dictio-transfer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        let words = ["went", "centre", "fungi"] + (3..<10_000).map { "unlisted-fixture-\($0)" }
        let file = folder.appendingPathComponent("saved.csv")
        let data = await SavedWords.makeCSVData(words: words)
        try data.write(to: file, options: .atomic)
        let report = try await app.importSaved(from: file) { batch in
            Set(Lexicon.shared.rows(batch).map(\.word))
        }
        #expect(report.added == 10_000)
        #expect(report.unavailable == 9_997)
        #expect(app.saved == words)
        let reader = Library(folder: folder)
        reader.setSavedInBackground("run", true)
        reader.finishVisits()
        app.reload()
        #expect(app.isSaved("run"))
        #expect(app.isSaved("unlisted-fixture-9999"))
        app.setSavedInBackground("run", false)
        app.finishVisits()
        #expect(Library(folder: folder).saved == words)
    }

    @MainActor
    @Test func invalidImportLeavesSavedUnchangedAtomically() async {
        let folder = URL.temporaryDirectory.appending(path: "dictio-import-bad-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let library = Library(folder: folder)
        library.setSaved("keep", true)

        let badCSV = "word,part of speech,meaning,source\r\n\"good\",\"n\",\"g\",\"s\"\r\n\"broken\",\"n\"\r\n"
        do {
            _ = try await library.importSaved(data: Data(badCSV.utf8), kind: .csv)
            Issue.record("Expected invalid CSV to throw")
        } catch let error as SavedImportError {
            #expect(error == .invalidColumnCount(row: 2, expected: 4, actual: 2))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(library.saved == ["keep"])
        #expect(library.storageIssue == nil)
    }

    @Test func fileReaderRejectsDirectoriesAndOversizedFilesBeforeLoading() throws {
        let folder = URL.temporaryDirectory.appending(path: "dictio-read-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(throws: SavedImportError.notRegularFile) {
            try LibraryFormat.readBoundedData(from: folder, maxBytes: 1024)
        }

        let big = folder.appendingPathComponent("big.txt")
        try Data(repeating: 0x61, count: 1025).write(to: big)
        #expect(throws: SavedImportError.fileTooLarge(limitBytes: 1024)) {
            try LibraryFormat.readBoundedData(from: big, maxBytes: 1024)
        }
    }
}
