import Observation
import UIKit

/// Stable identity for one gloss or example in an entry, so an occurrence
/// belongs to its sentence even when identical text appears elsewhere.
struct ProseID: Hashable {
    /// Pre-order sense index within the entry's `EntryPlan`.
    let sense: Int
    /// `-1` for the meaning itself; `0...` for its examples.
    let example: Int
}

/// One preview per entry.
struct InlineDefinition: Equatable {
    let source: ProseID
    let index: Int
    let hit: Hit
    var collapsed = false
}

/// Per-sentence observation target so opening, switching, collapsing, or
/// dismissing a preview only updates the affected sentence.
@MainActor @Observable
final class ProseSlot {
    /// Tracked separately so collapsing or expanding a tray does not touch `WordText`.
    var selectedIndex: Int?
    var item: InlineDefinition?

    init(item: InlineDefinition? = nil) {
        self.selectedIndex = item?.index
        self.item = item
    }
}

/// Owns the single inline preview for one entry page without invalidating
/// unrelated blocks of the article.
@MainActor @Observable
final class PreviewStore {
    struct Reveal: Equatable {
        let id: ProseID
        let token: Int
    }

    @ObservationIgnored private(set) var current: InlineDefinition?
    @ObservationIgnored private(set) var visibleSource: ProseID?
    @ObservationIgnored private var slots: [ProseID: WeakSlot] = [:]
    @ObservationIgnored private var nextToken = 0
    /// Updated only when a preview is shown or expanded from collapsed.
    private(set) var reveal: Reveal?

    private struct WeakSlot {
        weak var value: ProseSlot?
    }

    func visibilityChanged(for source: ProseID, visible: Bool) {
        guard source == current?.source else { return }
        visibleSource = visible ? source : nil
    }

    func slot(for id: ProseID) -> ProseSlot {
        if let existing = slots[id]?.value {
            return existing
        }
        // An entry owns one key per passage. A long jump can keep every
        // slot alive until layout ends, so scanning here would be quadratic.
        let created = ProseSlot(item: current?.source == id ? current : nil)
        slots[id] = WeakSlot(value: created)
        return created
    }

    func show(_ next: InlineDefinition) {
        let previous = current
        if previous?.source != next.source { visibleSource = nil }
        current = next
        if let previousID = previous?.source, previousID != next.source {
            if let oldSlot = slots[previousID]?.value {
                oldSlot.selectedIndex = nil
                oldSlot.item = nil
            }
        }
        if let newSlot = slots[next.source]?.value {
            if newSlot.selectedIndex != next.index {
                newSlot.selectedIndex = next.index
            }
            newSlot.item = next
        }
        if !next.collapsed {
            bumpReveal(for: next.source)
        }
    }

    func toggleCollapse() {
        guard var item = current else { return }
        item.collapsed.toggle()
        current = item
        slots[item.source]?.value?.item = item
        if !item.collapsed {
            bumpReveal(for: item.source)
        }
    }

    func clear() {
        guard let previousID = current?.source else { return }
        current = nil
        visibleSource = nil
        if let oldSlot = slots[previousID]?.value {
            oldSlot.selectedIndex = nil
            oldSlot.item = nil
        }
    }

    func clearIfOwned(by senseIDs: Set<Int>) {
        guard let current, senseIDs.contains(current.source.sense) else { return }
        clear()
    }

    private func bumpReveal(for id: ProseID) {
        nextToken &+= 1
        reveal = Reveal(id: id, token: nextToken)
    }
}

/// The short definition of a tapped word, under the passage it came from.
final class InlineTray: UIView, ArticleFitting {
    let headword: HeadwordView
    var item: InlineDefinition { didSet { refresh() } }

    private let open: ArticleButton
    private let fold = UIButton(type: .custom)
    private let pos: UILabel
    private let gloss: UILabel
    private let style: ArticleStyle

    init(_ item: InlineDefinition, _ style: ArticleStyle, preview: PreviewStore, onOpen: @escaping () -> Void) {
        self.item = item
        self.style = style
        headword = HeadwordView(item.hit.word, 21, .title3, style)
        pos = style.label(style.run(item.hit.pos, style.font(.footnote.weight(.medium)), .quiet))
        open = ArticleButton(
            headword, icon: style.symbol("chevron.forward", style.font(.footnote.weight(.semibold)), scale: .default),
            detail: pos, gap: 5, fills: true, style, action: onOpen
        )
        open.accessibilityLabel = "Open \(item.hit.word)"
        gloss = style.definition(item.hit.gloss, style.callout)
        super.init(frame: .zero)
        [open, fold, gloss].forEach(addSubview)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        fold.tintColor = .label
        fold.addAction(UIAction { _ in preview.toggleCollapse() }, for: .touchUpInside)
        fold.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Dismiss definition") { _ in
            preview.clear()
            AccessibilityNotification.Announcement("Definition closed").post()
            return true
        }]
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        fold.setImage(style.image(item.collapsed ? "chevron.down" : "chevron.up", style.strong, scale: .default), for: .normal)
        fold.accessibilityLabel = item.collapsed ? "Expand definition" : "Collapse definition"
        pos.isHidden = item.collapsed || item.hit.pos.isEmpty
        gloss.isHidden = item.collapsed
    }

    func fit(_ width: CGFloat) -> CGSize {
        let inner = max(1, width - 16)
        let row = open.fit(max(1, inner - 48))
        style.place(open, CGRect(origin: CGPoint(x: 12, y: 0), size: row), in: width)
        style.place(fold, CGRect(x: width - 48, y: (row.height - 44) / 2, width: 44, height: 44), in: width)
        var y = row.height
        if !gloss.isHidden {
            let size = gloss.fit(max(1, inner - 8))
            style.place(gloss, CGRect(origin: CGPoint(x: 12, y: y), size: size), in: width)
            y += size.height + 12
        }
        return CGSize(width: width, height: y)
    }
}
