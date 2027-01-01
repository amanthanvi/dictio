import SwiftUI
import UIKit

/// Keep the native search field mounted as the shelf gives way to results.
/// Only this view observes the raw query. An unfinished edit never rebuilds
/// the surrounding navigation or needs a second cancel button.
struct SearchBar: View {
    let search: Search
    let edit: (String) -> Void
    let open: (String) -> Void
    var inSidebar = false
    var hasSelection = false

    var body: some View {
        Field(text: search.query, focusRequest: search.focusRequest, resignOnSelection: inSidebar, edit: edit, focus: {
            if search.focusRequest == nil { search.focusRequest = UUID() }
        }, blur: { request in
            if search.focusRequest == request { search.focusRequest = nil }
        }) {
            if let best = search.submit() { open(best) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background {
            if inSidebar {
                Button(hasSelection ? "New search" : "Focus search") {
                    if hasSelection { edit("") }
                    search.focusRequest = UUID()
                }
                .keyboardShortcut("f")
                .hidden()
            }
        }
    }

    private struct Field: UIViewRepresentable {
        let text: String
        let focusRequest: UUID?
        let resignOnSelection: Bool
        let edit: (String) -> Void
        let focus: () -> Void
        let blur: (UUID) -> Void
        let submit: () -> Void

        func makeUIView(context: Context) -> Input {
            let input = Input()
            input.attributedPlaceholder = NSAttributedString(
                string: "Look up a word",
                attributes: [.foregroundColor: UIColor(Color.quiet)]
            )
            input.accessibilityTraits.insert(.searchField)
            input.accessibilityLabel = "Look up a word"
            input.autocapitalizationType = .none
            input.autocorrectionType = .no
            input.spellCheckingType = .no
            input.returnKeyType = .search
            input.enablesReturnKeyAutomatically = true
            input.clearButtonMode = .always
            input.font = .preferredFont(forTextStyle: .body)
            input.adjustsFontForContentSizeCategory = true
            input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            input.addTarget(input, action: #selector(Input.began), for: .editingDidBegin)
            input.addTarget(input, action: #selector(Input.ended), for: .editingDidEnd)
            input.addTarget(input, action: #selector(Input.changed), for: .editingChanged)
            input.addTarget(input, action: #selector(Input.submitted), for: .editingDidEndOnExit)
            return input
        }

        func updateUIView(_ input: Input, context: Context) {
            input.edit = edit
            input.focus = focus
            input.blur = blur
            input.submit = submit
            if input.text != text { input.text = text }
            if input.request != focusRequest {
                input.request = focusRequest
                if focusRequest == nil && resignOnSelection { input.resignFirstResponder() }
                else { input.focusWhenVisible() }
            }
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: Input, context: Context) -> CGSize? {
            guard let width = proposal.width, width.isFinite else { return nil }
            // Keep the field the same height as the reading bar at ordinary
            // sizes. At large sizes use the actual metrics of the system font.
            let height = ceil(uiView.font?.lineHeight ?? 0) + 24
            return CGSize(width: width, height: max(48, height, uiView.intrinsicContentSize.height))
        }
    }

    private final class Input: UISearchTextField {
        var edit: ((String) -> Void)?
        var focus: (() -> Void)?
        var blur: ((UUID) -> Void)?
        var submit: (() -> Void)?
        var request: UUID?
        private var fulfilled: UUID?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            focusWhenVisible()
        }

        func focusWhenVisible() {
            guard window != nil, let request, request != fulfilled else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.request == request,
                      self.fulfilled != request else { return }
                if self.becomeFirstResponder() { self.fulfilled = request }
            }
        }

        @objc func began() { focus?() }
        @objc func ended() {
            guard let request, request == fulfilled else { return }
            // Dismissal by scrolling is an explicit choice. Removing the
            // field during a width change is not a request to drop focus.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, !self.isFirstResponder else { return }
                self.blur?(request)
            }
        }
        @objc func changed() { edit?(text ?? "") }
        @objc func submitted() { submit?() }
    }
}
