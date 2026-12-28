import SwiftUI
import UniformTypeIdentifiers

/// Native toolbar menu for importing and exporting saved words, including when the shelf is empty.
struct SavedMenu: View {
    @Environment(Library.self) private var library
    @Environment(SavedWordImport.self) private var importer

    var body: some View {
        Menu {
            Button(importer.busy ? "Importing…" : "Import words…", systemImage: "square.and.arrow.down") {
                importer.showsPicker = true
            }
            .disabled(importer.busy)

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
    }
}

/// The toolbar comes and goes as the reader types or switches shelves.
/// Keep the active import and its result with the app, just like the library.
@MainActor @Observable
final class SavedWordImport {
    struct Notice: Equatable {
        let title: String
        let message: String
    }

    var showsPicker = false
    private(set) var busy = false
    var notice: Notice?

    @discardableResult
    func handle(_ result: Result<[URL], Error>, library: Library) -> Task<Void, Never>? {
        guard !busy else { return nil }
        switch result {
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled {
                notice = Notice(title: "Could not open file", message: LibraryDiagnostics.message(for: error, context: "Import failed"))
            }
            return nil
        case .success(let urls):
            guard let url = urls.first else { return nil }
            busy = true
            // Enter the library's write group before a background transition
            // can ask it to finish. The file read and lookups run off main.
            return Task.immediate {
                defer { busy = false }
                do {
                    let report = try await library.importSaved(from: url) { batch in
                        Set(Lexicon.shared.rows(batch).map(\.word))
                    }
                    if report.totalEntries == 0 {
                        notice = Notice(title: "No words found", message: "The file had a valid Dictio header with no saved word rows.")
                    } else {
                        notice = Notice(title: "Import complete", message: report.summary)
                    }
                } catch SavedImportError.storageUnavailable {
                    // The library already reports this error.
                } catch is CancellationError {
                    return
                } catch {
                    let message = (error as? LocalizedError)?.errorDescription
                        ?? LibraryDiagnostics.message(for: error, context: "Import failed")
                    notice = Notice(title: "Could not import words", message: message)
                }
            }
        }
    }
}

/// Saved words as a spreadsheet/// Saved words as a spreadsheet file, so that they are not locked in here. Each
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
        let lookupable = words.filter { !$0.contains(where: \.isNewline) }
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
