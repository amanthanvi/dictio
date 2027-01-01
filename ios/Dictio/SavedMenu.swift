import SwiftUI
import UniformTypeIdentifiers

/// Native toolbar menu for importing and exporting saved words, including when the shelf is empty.
struct SavedMenu: View {
    @Environment(Library.self) private var library
    @Environment(SavedWordImport.self) private var importer
    let search: Search

    var body: some View {
        Menu {
            Button(importer.busy ? "Importing…" : "Import words…", systemImage: "square.and.arrow.down") {
                search.cancelPendingSubmit()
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
        // A menu has no opening callback to cancel a waiting Return. Without
        // this, its answer could push an entry over the open menu.
        .disabled(!library.savedReady || search.opensNextAnswer)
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

/// Saved words as a spreadsheet with Wiktionary attribution on every row.
struct SavedWords: Transferable, Sendable {
    let words: [String]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { saved in
            try await Self.makeCSVData(words: saved.words)
        }
        .suggestedFileName("Dictio saved words.csv")
    }

    private static func metadata(for batch: ArraySlice<String>) -> (String) -> LibraryFormat.CSVMetadata {
        var hits: [String: Hit] = [:]
        for hit in Lexicon.shared.rows(Array(batch)) {
            hits[hit.word] = hit
        }
        return { word in
            let source = "\(Page.wiktionary(word)?.absoluteString ?? "") (CC BY-SA 4.0)"
            let hit = hits[word]
            return (pos: hit?.pos ?? "", gloss: hit?.gloss ?? "", source: source)
        }
    }

    private static func makeCSVData(words: [String]) async throws -> Data {
        let export = Task.detached(priority: .userInitiated) {
            try LibraryFormat.makeCSVData(words: words, metadata: Self.metadata)
        }
        return try await withTaskCancellationHandler {
            let data = try await export.value
            try Task.checkCancellation()
            return data
        } onCancel: {
            export.cancel()
        }
    }
}
