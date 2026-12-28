import SwiftUI
import UniformTypeIdentifiers

@main
struct DictioApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var library: Library = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-isolatedLibrary") {
            let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
            if ProcessInfo.processInfo.arguments.contains("-populateSaved") {
                let store = LibraryStore()
                _ = store.ensureDirectory(at: folder)
                _ = store.mutateSaved(in: folder.appending(path: "saved.json")) { words in
                    words = Lexicon.shared.suggest("s").hits.map(\.word)
                    return true
                }
            }
            return Library(folder: folder, loadInBackground: true)
        }
        #endif
        return Library(loadInBackground: true)
    }()

    @State private var importer = SavedWordImport()
    @State private var activated = false
    @State private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    var body: some Scene {
        WindowGroup {
            RootScreen()
                .environment(library)
                .environment(importer)
                .fileImporter(
                    isPresented: $importer.showsPicker,
                    allowedContentTypes: [.commaSeparatedText, .plainText],
                    allowsMultipleSelection: false
                ) { result in
                    importer.handle(result, library: library)
                }
                .onChange(of: phase) {
                    if phase == .active {
                        if activated { library.reloadInBackground() }
                        activated = true
                    } else if phase == .background {
                        finishWrites()
                    }
                }
                // The marker is the only colour, so controls are drawn in ink.
                .tint(.primary)
                .alert(importer.notice?.title ?? "Library", isPresented: Binding(
                    get: { importer.notice != nil || library.storageIssue != nil },
                    set: { shown in
                        if !shown {
                            importer.notice = nil
                            library.storageIssue = nil
                        }
                    }
                )) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text([importer.notice?.message, library.storageIssue].compactMap { $0 }.joined(separator: "\n\n"))
                }
        }
    }

    private func finishWrites() {
        guard backgroundTask == .invalid else { return }
        let app = UIApplication.shared
        backgroundTask = app.beginBackgroundTask(withName: "Save words") { endBackgroundTask() }
        Task {
            await library.finishPendingWrites()
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
