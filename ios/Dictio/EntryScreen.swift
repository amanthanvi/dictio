import SwiftUI

struct EntryScreen: View {
    @Environment(Library.self) private var library
    var route: Route
    var open: (Route) -> Void
    /// Missing when the search field is already on screen beside the entry.
    var newSearch: (() -> Void)?

    @State private var showTitle = false
    @State private var speechOwner = UUID()
    @State private var speechUnavailableNotice = false

    var body: some View {
        if let plan = route.plan {
            let page = plan.page
            let saved = library.isSaved(page.word)
            let canSpeak = SelectedSpeech.canSpeak(page)
            EntryView(plan: plan, headingVisibility: { showTitle = !$0 }) { open(Route(word: $0, stay: $1)) }
                // Keep the native Back label stable when another entry covers this one.
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if showTitle {
                        ToolbarItem(placement: .principal) {
                            Text(page.word).font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
                        }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        // The system voice knows one way to say each spelling,
                        // which would be wrong half the time for "lead", "bow", or "read".
                        if canSpeak {
                            SpeakToolbarButton(word: page.word, owner: speechOwner) {
                                speechUnavailableNotice = true
                            }
                        }
                        ShareLink(item: SharedEntry(page: page), preview: SharePreview(page.word))
                    }
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(saved ? "Remove highlight" : "Highlight and save", systemImage: "highlighter") {
                            library.setSavedInBackground(page.word, !saved)
                        }
                        .keyboardShortcut("s")
                        .symbolVariant(saved ? .fill : .none)
                    }
                    if let newSearch {
                        ToolbarSpacer(.flexible, placement: .bottomBar)
                        ToolbarItem(placement: .bottomBar) {
                            Button("New search", systemImage: "magnifyingglass", action: newSearch)
                                .keyboardShortcut("f")
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    if speechUnavailableNotice {
                        Text("English speech voice unavailable")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .glassEffect()
                            .padding(.bottom, 12)
                            .transition(.opacity)
                            .task {
                                try? await Task.sleep(for: .seconds(2.5))
                                if !Task.isCancelled { speechUnavailableNotice = false }
                            }
                    }
                }
                .sensoryFeedback(.selection, trigger: saved)
                .task(id: canSpeak) {
                    if canSpeak {
                        EntrySpeaker.shared.warmUpIfNeeded()
                    }
                }
                .onAppear { library.record(page.word) }
                .onDisappear { EntrySpeaker.shared.stopIfOwned(by: speechOwner) }
        } else {
            ContentUnavailableView("“\(route.word)” is not in this edition", systemImage: "character.book.closed")
        }
    }
}

/// Observes `EntrySpeaker` in isolation so off-main voice discovery never invalidates `EntryScreen`.
private struct SpeakToolbarButton: View {
    let word: String
    let owner: UUID
    let onUnavailable: () -> Void
    private let speaker = EntrySpeaker.shared

    var body: some View {
        if speaker.availability != .unavailable {
            Button("Say it", systemImage: "speaker.wave.2") {
                Task {
                    let spoke = await speaker.speak(word, owner: owner)
                    if !spoke {
                        onUnavailable()
                    }
                }
            }
        }
    }
}

/// Build the text only when a share destination actually asks for it.
private struct SharedEntry: Transferable {
    let page: Page

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { $0.page.plainText })
    }
}
