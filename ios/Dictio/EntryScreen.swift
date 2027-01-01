import SwiftUI

struct EntryScreen: View {
    @Environment(Library.self) private var library
    @Environment(\.colorScheme) private var colorScheme
    var route: Route
    var open: (Route) -> Void
    /// Missing when the search field is already on screen beside the entry.
    var newSearch: (() -> Void)?
    var recordsVisit = true

    @State private var showTitle = false
    @State private var speechOwner = UUID()

    var body: some View {
        if let plan = route.plan {
            let page = plan.page
            let saved = library.isSaved(page.libraryWord)
            let canSpeak = SelectedSpeech.canSpeak(page)
            EntryView(plan: plan, newSearch: newSearch, headingVisibility: { showTitle = !$0 }) { open(Route(word: $0, stay: $1)) }
                // Keep the native Back label stable when another entry covers this one.
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Color(.systemBackground), for: .navigationBar)
                .toolbarBackgroundVisibility(.visible, for: .navigationBar)
                .toolbarColorScheme(colorScheme, for: .navigationBar)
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
                                plan.notice.message = "English speech voice unavailable"
                                AccessibilityNotification.Announcement("English speech voice unavailable").post()
                            }
                        }
                        ShareLink(item: SharedEntry(page: page), preview: SharePreview(page.word))
                    }
                    if newSearch == nil {
                        ToolbarSpacer(.fixed, placement: .topBarTrailing)
                        ToolbarItem(placement: .topBarTrailing) {
                            EntrySaveButton(page: page)
                        }
                    }
                }
                .sensoryFeedback(.selection, trigger: saved)
                .task(id: canSpeak && recordsVisit) {
                    if canSpeak && recordsVisit {
                        EntrySpeaker.shared.warmUpIfNeeded()
                    }
                }
                .onChange(of: recordsVisit, initial: true) {
                    if recordsVisit { route.recordVisit(in: library) }
                }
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
    let onUnavailable: @MainActor () -> Void
    private let speaker = EntrySpeaker.shared

    var body: some View {
        if speaker.availability != .unavailable {
            Button("Say it", systemImage: "speaker.wave.2") {
                speaker.request(word, owner: owner, onUnavailable: onUnavailable)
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
