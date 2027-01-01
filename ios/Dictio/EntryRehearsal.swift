import SwiftUI

/// The first entry after launch also pays for fonts, text layout and the
/// system's own navigation. Open one out of sight before the reader asks, so
/// the first word they choose appears as quickly as the next one.
@MainActor
enum EntryRehearsal {
    private static var claimed = false

    /// True once per launch. Later entries are quick without help.
    static func claim() -> Bool {
        defer { claimed = true }
        return !claimed
    }

    static func run(library: Library, in stage: UIWindow? = nil) async {
        // A screen change, even a hidden one, could move the focus of these.
        guard !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning,
              let page = await load(), !Task.isCancelled,
              let window = stage ?? UIApplication.shared.connectedScenes.lazy.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first
        else { return }
        let host = UIHostingController(rootView: Stage(route: Route(word: page.word, loaded: page)).environment(library))
        host.view.isUserInteractionEnabled = false
        host.view.accessibilityElementsHidden = true
        host.view.frame = window.bounds
        window.insertSubview(host.view, at: 0)
        defer { host.view.removeFromSuperview() }
        // Wait for the article, then for it to reach the screen. A phone that
        // takes a second is better off doing without.
        for _ in 0..<60 {
            if article(in: host.view)?.subviews.contains(where: { $0 is ArticleBlock }) == true { break }
            guard (try? await Task.sleep(for: .milliseconds(16))) != nil else { return }
        }
        try? await Task.sleep(for: .milliseconds(50))
    }

    private static func article(in view: UIView) -> ArticleView? {
        (view as? ArticleView) ?? view.subviews.lazy.compactMap { article(in: $0) }.first
    }

    @concurrent nonisolated private static func load() async -> Page? { Lexicon.shared.page("word") }

    private struct Stage: View {
        let route: Route
        @State private var trail: [Route] = []

        var body: some View {
            NavigationStack(path: $trail) {
                Color.clear.navigationDestination(for: Route.self) {
                    EntryScreen(route: $0, open: { _ in }, newSearch: {}, recordsVisit: false)
                }
            }
            .task {
                var push = Transaction()
                push.disablesAnimations = true
                withTransaction(push) { trail = [route] }
            }
        }
    }
}
