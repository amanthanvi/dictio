import SwiftUI
import UniformTypeIdentifiers

/// Shows the definition of text shared from another app, in the share sheet.
final class ActionViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let extensionItems = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let attachments = extensionItems.flatMap { $0.attachments ?? [] }
        let provider = attachments.first { $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }
        let inlineFallback = extensionItems.compactMap { $0.attributedContentText?.string }.first { !$0.isEmpty }
        Task { [weak self] in
            let loaded: String
            if let provider {
                let shared = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier)
                loaded = Self.extractText(from: shared) ?? inlineFallback ?? ""
            } else {
                loaded = inlineFallback ?? ""
            }
            let initial = await Self.initialPage(for: loaded)
            guard let self, !Task.isCancelled, !self.isBeingDismissed else { return }
            self.show(loaded, root: initial.map { Route(word: $0.word, loaded: $0.page) })
        }
    }

    @concurrent private nonisolated static func initialPage(for text: String) async -> (word: String, page: Page)? {
        guard !Task.isCancelled, let word = SelectedLookup.resolveExact(text),
              !Task.isCancelled, let page = Lexicon.shared.page(word) else { return nil }
        return (word, page)
    }

    private nonisolated static func extractText(from item: (any NSSecureCoding)?) -> String? {
        let maxUnits = SelectedLookup.maxRawInspectScalars * 2
        if let string = item as? NSString {
            return string.length <= maxUnits ? string as String : ""
        }
        if let attributed = item as? NSAttributedString {
            return attributed.length <= maxUnits ? attributed.string : ""
        }
        if let data = item as? Data {
            // Avoid decoding huge arbitrary payloads; selections above a few kilobytes never match.
            guard data.count <= SelectedLookup.maxRawInspectScalars * 4 else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
        return nil
    }

    private func show(_ text: String, root: Route?) {
        let host = UIHostingController(rootView: SharedLookup(text: text, root: root) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private enum RecoveryPhase: Equatable {
    case loading
    case resolved(SelectedRecovery)
}

private struct SharedLookup: View {
    let text: String
    let done: () -> Void
    private let root: Route?
    @State private var library = Library(loadInBackground: true)
    @State private var closing = false
    @State private var path: [Route] = []
    @State private var recovery: RecoveryPhase

    init(text: String, root: Route?, done: @escaping () -> Void) {
        self.text = text
        self.done = done
        self.root = root
        if root != nil || !SelectedLookup.canAttemptRecovery(text) {
            _recovery = State(initialValue: .resolved(.none))
        } else {
            _recovery = State(initialValue: .loading)
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let root {
                    entry(root)
                } else {
                    recoveryBody
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") {
                        closing = true
                        Task {
                            await library.finishPendingWrites()
                            if library.storageIssue == nil { done() }
                            else { closing = false }
                        }
                    }
                    .disabled(closing)
                }
            }
            .navigationDestination(for: Route.self, destination: entry)
        }
        .modifier(StorageIssueAlertModifier(library: library))
        .disabled(closing)
        .onDisappear { library.finishExtensionWrites() }
        .environment(library)
        .tint(.primary)
    }

    @ViewBuilder
    private var recoveryBody: some View {
        switch recovery {
        case .loading:
            ProgressView()
                .accessibilityLabel("Looking up selection")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task {
                    let result = await SelectedLookup.recover(text)
                    guard !Task.isCancelled, !closing else { return }
                    recovery = .resolved(result)
                }
        case .resolved(.suggestions(let query, let hits)):
            RecoveryListView(
                heading: "No entry for “\(query)”",
                subtitle: "Did you mean:",
                hits: hits,
                open: { open(Route(word: $0)) }
            )
        case .resolved(.words(let query, let hits)):
            RecoveryListView(
                heading: "No entry for “\(query)”",
                subtitle: "Words in your selection:",
                hits: hits,
                open: { open(Route(word: $0)) }
            )
        case .resolved(.none):
            let query = SelectedLookup.unmatchedQuery(in: text)
            ContentUnavailableView(
                query.map { "No entry for “\($0)”" } ?? "Nothing to look up",
                systemImage: "character.book.closed",
                description: Text(query == nil
                    ? "Select a single word or a short phrase."
                    : "Check the spelling or select a different word.").foregroundStyle(Color.quiet)
            )
        }
    }

    /// Deduplicates rapid double taps without disturbing existing entries on the stack.
    private func open(_ next: Route) {
        let current = path.last ?? root
        guard current != next else { return }
        path.append(next)
    }

    @ViewBuilder
    private func entry(_ stop: Route) -> some View {
        if let plan = stop.plan {
            let page = plan.page
            let saved = library.isSaved(page.word)
            EntryView(plan: plan) { open(Route(word: $0, stay: $1)) }
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        EntrySaveButton(word: page.word)
                    }
                }
                .sensoryFeedback(.selection, trigger: saved)
                .onAppear { stop.recordVisit(in: library) }
        } else {
            ContentUnavailableView("“\(stop.word)” is not in this edition", systemImage: "character.book.closed")
        }
    }
}

private struct RecoveryListView: View {
    @Environment(Library.self) private var library
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let heading: String
    let subtitle: String
    let hits: [Hit]
    let open: (String) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(heading)
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Color.quiet)
                }
                .padding(.top, 12)
                .padding(.bottom, 12)

                ForEach(hits) { hit in
                    let saved = library.isSaved(hit.word)
                    Button { open(hit.word) } label: {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                if hit.pos.isEmpty {
                                    headword(hit.word, saved: saved)
                                } else {
                                    ViewThatFits(in: .horizontal) {
                                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                                            headword(hit.word, saved: saved)
                                            posLabel(hit.pos)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            headword(hit.word, saved: saved)
                                            posLabel(hit.pos)
                                        }
                                    }
                                }
                                if !hit.gloss.isEmpty {
                                    Text(hit.gloss)
                                        .font(.subheadline)
                                        .foregroundStyle(Color.quiet)
                                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.quiet)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.vertical, 10)
                        .contentShape(.rect)
                        .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .bottom) { Divider() }
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func headword(_ word: String, saved: Bool) -> some View {
        if saved {
            Headword(word: word, size: 18, style: .body, saved: true)
        } else {
            Text(word).font(.headword(18, relativeTo: .body))
        }
    }

    private func posLabel(_ pos: String) -> some View {
        Text(pos)
            .font(.footnote)
            .foregroundStyle(Color.quiet)
            .lineLimit(1)
    }
}

/// Observes `library.storageIssue` in isolation so storage alerts never invalidate `NavigationStack`.
private struct StorageIssueAlertModifier: ViewModifier {
    let library: Library

    func body(content: Content) -> some View {
        content.alert(
            "Library",
            isPresented: Binding(
                get: { library.storageIssue != nil },
                set: { if !$0 { library.storageIssue = nil } }
            ),
            presenting: library.storageIssue
        ) { _ in
            Button("OK", role: .cancel) { library.storageIssue = nil }
        } message: { issue in
            Text(issue)
        }
    }
}
