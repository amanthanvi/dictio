import SwiftUI

@main
struct DictioApp: App {
    @State private var library = Library()

    var body: some Scene {
        WindowGroup {
            RootScreen()
                .environment(library)
                // The marker is the only colour, so controls are drawn in ink.
                .tint(.primary)
        }
    }
}
