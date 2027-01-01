import CoreTransferable
import Foundation
import Synchronization
import Testing
import UniformTypeIdentifiers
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

    @Test func savedWordsRoundTripsCSVWithAttributionAndMultilineWord() async throws {
        let input = ["ephemeral", "Polish", "no such \"word\"", "comma,word", "run\ncat", "résumé", "resume"]
        let export = SavedWords(words: input)
        #expect(export.suggestedFilename == "Dictio saved words.csv")
        let data = try await export.exported(as: .commaSeparatedText)
        let csv = String(decoding: data, as: UTF8.self)
        #expect(csv.hasPrefix("word,part of speech,meaning,source\r\n\"ephemeral\",\"adjective\","))
        #expect(csv.contains("https://en.wiktionary.org/wiki/ephemeral#English (CC BY-SA 4.0)"))
        #expect(csv.contains("\"no such \"\"word\"\"\",\"\",\"\","))
        #expect(csv.contains("\"run\ncat\",\"\",\"\",\"https://en.wiktionary.org/wiki/run%0Acat#English (CC BY-SA 4.0)\"\r\n"))
        #expect(csv.contains("\"résumé\",\"alternative spelling of resume\",\"(chiefly Canada, US, Australia) A summary"))
        #expect(csv.contains("\"resume\",\"verb\",\"To start (something) again"))
        #expect(try LibraryFormat.parseImport(data: data, kind: .csv) == input)
    }

    @Test func csvExportBatchesLookupsAndSurvivesUTF8BufferFlushes() throws {
        let folder = URL.temporaryDirectory.appending(path: "dictio-export-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        let words = (0..<1_003).map { "word-\($0)" }
        let longText = String(repeating: "é🙂", count: 20_000)
        var batchSizes: [Int] = []
        let data = try LibraryFormat.makeCSVData(words: words, temporaryDirectory: folder) { batch in
            batchSizes.append(batch.count)
            let source = "batch \(batch.startIndex)"
            return { word in
                let gloss = word == words.last ? "\(longText)\"\u{0301}\r\nlast line" : ""
                return ("noun", gloss, source)
            }
        }

        #expect(batchSizes == [500, 500, 3])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(try LibraryFormat.parseImport(data: data, kind: .csv) == words)
        let csv = String(decoding: data, as: UTF8.self)
        #expect(csv.contains("\"word-499\",\"noun\",\"\",\"batch 0\"\r\n\"word-500\",\"noun\",\"\",\"batch 500\"\r\n"))
        #expect(csv.hasSuffix("\"word-1002\",\"noun\",\"\(longText)\"\"\u{0301}\r\nlast line\",\"batch 1000\"\r\n"))
    }

    @Test func csvExportLeavesNoFileAfterFailureInLaterBatch() throws {
        enum LookupError: Error { case unavailable }
        let folder = URL.temporaryDirectory.appending(path: "dictio-export-failure-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        let words = (0..<501).map { "word-\($0)" }
        let gloss = String(repeating: "example", count: 10_000)
        #expect(throws: LookupError.unavailable) {
            try LibraryFormat.makeCSVData(words: words, temporaryDirectory: folder) { batch in
                guard batch.startIndex == 0 else { throw LookupError.unavailable }
                return { word in ("", word == words.first ? gloss : "", "") }
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func cancelledCSVExportLeavesNoFile() async throws {
        let folder = URL.temporaryDirectory.appending(path: "dictio-export-cancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        let export = Task.detached {
            try LibraryFormat.makeCSVData(words: ["word"], temporaryDirectory: folder) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return { _ in ("", "", "") }
            }
        }
        await #expect(throws: CancellationError.self) { try await export.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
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
    @Test func importBatchesDoNotChangeSavedOrderOrSplitMultilineWords() async throws {
        let folder = URL.temporaryDirectory.appending(path: "dictio-batches-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        library.setSaved("first", true)
        let words = (0..<501).reversed().flatMap { ["Z\($0)", "a\($0)"] } + ["zen", "Zen", "two\nlines"]
        let rows = (words + ["first", "Zen"]).map { "\"\($0)\",,,\r\n" }
        let data = Data(("word,part of speech,meaning,source\r\n" + rows.joined()).utf8)
        let calls = Mutex<[[String]]>([])
        let report = try await library.importSaved(data: data, kind: .csv) { batch in
            calls.withLock { $0.append(batch) }
            return Set(batch.filter { $0 != "zen" })
        }
        let batches = calls.withLock { $0 }
        #expect(batches.map(\.count) == [500, 500, 5])
        #expect(Set(batches.joined()) == Set(words.dropLast() + ["first"]))
        #expect(report == SavedImportReport(
            totalEntries: words.count + 2, added: words.count, alreadySaved: 1, duplicateInFile: 1, unavailable: 2
        ))
        #expect(library.saved == ["first"] + words)
        #expect(Library(folder: folder).saved == library.saved)
    }

    @MainActor
    @Test func largeLibrarySurvivesFileTransferAndExtensionWrites() async throws {
        let folder = URL.temporaryDirectory.appending(path: "dictio-transfer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        var words = (0..<10_000).map { "unlisted-fixture-\($0)" }
        words[0] = "went"
        words[500] = "centre"
        words[9_998] = "fungi"
        let file = folder.appendingPathComponent("saved.csv")
        let data = try await SavedWords(words: words).exported(as: .commaSeparatedText)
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
