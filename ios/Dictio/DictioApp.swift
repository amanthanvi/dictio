import SwiftUI

@main
struct DictioApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var library: Library = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-isolatedLibrary") {
            return Library(folder: URL.temporaryDirectory.appending(path: UUID().uuidString))
        }
        #endif
        return Library()
    }()

    var body: some Scene {
        WindowGroup {
            RootScreen()
                .environment(library)
                .onChange(of: phase) {
                    if phase == .active { library.reload() }
                    if phase == .background { library.finishVisits() }
                }
                // The marker is the only colour, so controls are drawn in ink.
                .tint(.primary)
                .alert("Library", isPresented: Binding(
                    get: { library.storageIssue != nil },
                    set: { if !$0 { library.storageIssue = nil } }
                )) {
                    Button("OK", role: .cancel) { library.storageIssue = nil }
                } message: {
                    Text(library.storageIssue ?? "")
                }
        }
    }
}
