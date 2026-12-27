import SwiftUI
import UniformTypeIdentifiers

/// Native toolbar menu for importing and exporting saved words, including when the shelf is empty.
struct SavedMenu: View {
    @Environment(Library.self) private var library
    @State private var showsImporter = false
    @State private var isImporting = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showsAlert = false

    init() {}

    var body: some View {
        Menu {
            Button(isImporting ? "Importing…" : "Import words…", systemImage: "square.and.arrow.down") {
                showsImporter = true
            }
            .disabled(isImporting)

            if library.saved.isEmpty {
                Button("Export saved words", systemImage: "square.and.arrow.up") {}
                    .disabled(true)
                    .accessibilityHint("Save or import words before exporting.")
            } else {
                ShareLink(
                    item: SavedWords(words: library.saved),
                    preview: SharePreview("Saved words")
                ) {
                    Label("Export saved words", systemImage: "square.and.arrow.up")
                }
            }
        } label: {
            Label("Saved words options", systemImage: "ellipsis.circle")
        }
        .accessibilityLabel("Import or export saved words")
        .fileImporter(
            isPresented: $showsImporter,
            allowedContentTypes: [.commaSeparatedText, .plainText],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .alert(alertTitle, isPresented: $showsAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            alertTitle = "Could not open file"
            alertMessage = LibraryDiagnostics.message(for: error, context: "Import failed")
            showsAlert = true
        case .success(let urls):
            guard let url = urls.first, !isImporting else { return }
            isImporting = true
            Task {
                defer { isImporting = false }
                do {
                    let report = try await library.importSaved(from: url) { batch in
                        Set(Lexicon.shared.rows(batch).map(\.word))
                    }
                    alertTitle = report.totalEntries == 0 ? "No words found" : "Import complete"
                    alertMessage = report.totalEntries == 0
                        ? "The file had a valid Dictio header with no saved word rows."
                        : report.summary
                    showsAlert = true
                } catch is CancellationError {
                    return
                } catch {
                    alertTitle = "Could not import words"
                    alertMessage = (error as? LocalizedError)?.errorDescription
                        ?? LibraryDiagnostics.message(for: error, context: "Import failed")
                    showsAlert = true
                }
            }
        }
    }
}

/// Saved words as a spreadsheet file, so that they are not locked in here. Each
/// row names its source, which Wiktionary's licence asks for.
struct SavedWords: Transferable, Sendable {
    var words: [String]

    private static let exportBatchSize = 500

    init(words: [String]) {
        self.words = words
    }

    var csv: String {
        Self.makeCSV(words: words)
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { saved in
            await Self.makeCSVData(words: saved.words)
        }
        .suggestedFileName("Dictio saved words.csv")
    }

    static func makeCSV(words: [String]) -> String {
        var hits: [String: Hit] = [:]
        hits.reserveCapacity(words.count)
        let lookupable = words.filter { !$0.contains("\n") && !$0.contains("\r") }
        var start = 0
        while start < lookupable.count {
            let end = min(start + exportBatchSize, lookupable.count)
            for hit in Lexicon.shared.rows(Array(lookupable[start..<end])) {
                hits[hit.word] = hit
            }
            start = end
        }
        return LibraryFormat.makeCSV(words: words) { word in
            let source = "\(Page.wiktionary(word)?.absoluteString ?? "") (CC BY-SA 4.0)"
            let hit = hits[word]
            return (pos: hit?.pos ?? "", gloss: hit?.gloss ?? "", source: source)
        }
    }

    static func makeCSVData(words: [String]) async -> Data {
        await Task.detached(priority: .userInitiated) {
            Data(makeCSV(words: words).utf8)
        }.value
    }
}
