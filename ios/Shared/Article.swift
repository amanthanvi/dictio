import SwiftUI
import UIKit

/// The scrolling article. One representable keeps every block out of the
/// SwiftUI graph. The blocks still read the shared observable models: UIKit
/// runs `updateProperties` again when one of them changes.
struct Article: UIViewRepresentable {
    @Environment(Library.self) private var library
    let plan: EntryPlan
    let state: EntryState
    /// The action extension has no bar for the section index.
    let showsIndex: Bool

    func makeUIView(context: Context) -> ArticleView {
        let style = ArticleStyle(ArticleStyle.Traits(context.environment))
        let view = ArticleView(plan: plan, state: state, library: library, style: style, showsIndex: showsIndex)
        view.links.open = context.environment.openURL
        state.article = view
        return view
    }

    func updateUIView(_ view: ArticleView, context: Context) {
        view.links.open = context.environment.openURL
        view.restyle(ArticleStyle.Traits(context.environment))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ArticleView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

// MARK: Scrolling

/// Lays out blocks from the top down and mounts only those near the viewport.
/// Everything above the reader has its real height, so text never jumps on
/// the way back up. Only the scroll indicator depends on an estimate.
final class ArticleView: UIScrollView, UIScrollViewDelegate {
    enum Item {
        case heading
        case block(PlanBlock)
        case neighbours
        case source

        var id: Int {
            switch self {
            case .heading: EntryPlan.top
            case .block(let block): block.id
            case .neighbours: EntryPlan.neighbours
            case .source: Self.sourceID
            }
        }
        static let sourceID = -3

        var isHeading: Bool {
            switch self {
            case .heading, .neighbours: true
            case .source: false
            case .block(let block):
                switch block.kind {
                case .homographHeader, .partHeader, .origin, .thesaurusHeader: true
                default: false
                }
            }
        }
    }

    private enum Target {
        case block(Int)
        case tray(ProseID)
    }

    let plan: EntryPlan
    let state: EntryState
    let library: Library
    let links = ArticleLinks()
    private(set) var style: ArticleStyle
    let showsIndex: Bool

    private var items: [Item] = []
    private var positions: [Int: Int] = [:]
    /// Where each measured item starts, then the end of the last one.
    private var tops: [CGFloat] = [0]
    private var heights: [Int: CGFloat] = [:]
    private var blocks: [Int: ArticleBlock] = [:]

    private var size = CGSize.zero
    private var column: CGFloat = 0
    private var restyled = false
    private var target: Target?
    private enum Pin {
        case passage(Int, distance: CGFloat, height: CGFloat)
        case survivor(Int, top: CGFloat)
    }
    private var pin: Pin?
    private var preview: InlineDefinition?
    private var revealed: Int?
    private var headingVisible: Bool?
    /// The first pass mounts exactly what the viewport shows. Later passes
    /// also keep half a screen ready on both sides.
    private var overscan: Bool?

    fileprivate init(plan: EntryPlan, state: EntryState, library: Library, style: ArticleStyle, showsIndex: Bool) {
        self.plan = plan
        self.state = state
        self.library = library
        self.style = style
        self.showsIndex = showsIndex
        revealed = plan.preview.reveal?.token
        super.init(frame: .zero)
        delegate = self
        alwaysBounceVertical = true
        contentInsetAdjustmentBehavior = .never
        keyboardDismissMode = .onDrag
        topEdgeEffect.isHidden = true
        accessibilityCustomRotors = [
            UIAccessibilityCustomRotor(systemType: .heading) { [weak self] in self?.findHeading($0) },
        ]
        arrange()
        setNeedsUpdateProperties()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    fileprivate func restyle(_ traits: ArticleStyle.Traits) {
        let old = style.traits
        guard traits != old else { return }
        if old.fonts == traits.fonts, old.typeSize == traits.typeSize, old.rtl == traits.rtl,
           old.displayScale == traits.displayScale {
            style.traits = traits
            for block in blocks.values { block.update() }
            return
        }
        style = ArticleStyle(traits)
        restyled = true
        setNeedsLayout()
    }

    override func updateProperties() {
        super.updateProperties()
        guard state.article === self else { return }
        arrange()
        if let reveal = plan.preview.reveal, reveal.token != revealed {
            revealed = reveal.token
            if plan.preview.current?.source == reveal.id, plan.preview.current?.collapsed == false {
                target = .tray(reveal.id)
                setNeedsLayout()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard state.article === self, bounds.width > 0, bounds.height > 0 else { return }
        // A keyboard or rotation animation must not fly new rows in from zero.
        UIView.performWithoutAnimation {
            updatePreview()
            repeat {
                reflow()
                if let target {
                    self.target = nil
                    show(target)
                }
            } while !mount()
        }
        reportVisibility()
        if overscan == nil {
            overscan = false
            DispatchQueue.main.async { [weak self] in
                self?.overscan = true
                self?.setNeedsLayout()
            }
        }
    }

    /// A drag on a neighbouring word scrolls instead of holding its button.
    override func touchesShouldCancel(in view: UIView) -> Bool { true }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard state.article === self else { return }
        // A request can still be waiting for UIKit's next property update.
        revealed = plan.preview.reveal?.token
        state.foldTarget = nil
        plan.sectionAnchor = nil
        state.restoreAnchor = nil
        target = nil
        if case .passage = pin { pin = nil }
    }

    func scroll(to id: Int) {
        arrange()
        updatePreview()
        guard let index = positions[id] else { return }
        if isDecelerating { stopScrollingAndZooming() }
        revealed = plan.preview.reveal?.token
        target = nil
        pin = nil
        measure(through: index)
        move(to: tops[index])
    }

    /// Only the blocks near the screen have views. Search the whole article,
    /// then return the actual heading once it has been mounted.
    private func findHeading(_ request: UIAccessibilityCustomRotorSearchPredicate) -> UIAccessibilityCustomRotorItemResult? {
        let item: UIAccessibilityCustomRotorItemResult? = request.currentItem
        let element = item?.targetElement
        let current = (element as? UIView) ?? (element as? UIAccessibilityElement)?.accessibilityContainer as? UIView
        var view = current
        while let ancestor = view, !(ancestor is ArticleBlock) { view = ancestor.superview }
        let forward = request.searchDirection == .next
        let step = forward ? 1 : -1
        var index = forward ? 0 : items.count - 1
        if let block = view as? ArticleBlock, let position = positions[block.id] {
            index = position + step
            if let current, let heading = block.heading, current !== heading {
                // The redirect label is above the headword in the same block.
                let beforeHeading = current.convert(current.bounds, to: block).maxY <= heading.frame.minY
                if forward == beforeHeading { index = position }
            }
        }
        while items.indices.contains(index) {
            let target = items[index]
            if target.isHeading {
                state.jump(to: target.id)
                setNeedsLayout()
                layoutIfNeeded()
                guard let heading = blocks[target.id]?.heading else { return nil }
                return UIAccessibilityCustomRotorItemResult(targetElement: heading, targetRange: nil)
            }
            index += step
        }
        return nil
    }

    /// Match the visible blocks to the folds, keeping what is already measured.
    private func arrange() {
        var next = [Item.heading] + plan.visibleBlocks.map(Item.block)
        if !plan.page.before.isEmpty || !plan.page.after.isEmpty { next.append(.neighbours) }
        next.append(.source)
        let same = zip(items, next).prefix { $0.id == $1.id }.count
        let row = state.foldTarget
        state.foldTarget = nil
        guard same < items.count || same < next.count else { return }
        invalidate(from: same)
        // Previously hidden rows can lose a tray. Surviving senses can change
        // their numbering and spacing even while their views are offscreen.
        for item in items.dropFirst(same) { heights[item.id] = nil }
        let collapsed = next.count < items.count
        items = next
        positions = Dictionary(uniqueKeysWithValues: items.enumerated().lazy.map { ($0.element.id, $0.offset) })
        for (id, block) in blocks where positions[id] == nil {
            block.removeFromSuperview()
            blocks[id] = nil
        }
        if let row {
            pin = nil
            target = .block(row)
        }
        // If a drag cancels the reveal after the top meaning disappears,
        // the first surviving row can follow the finger instead.
        if collapsed {
            let visible = blocks.values.lazy.filter { $0.superview === self && self.bounds.intersects($0.frame) }
            if let first = visible.min(by: { $0.frame.minY < $1.frame.minY }) {
                pin = .survivor(first.id, top: first.frame.minY)
            }
        }
    }

    private func owner(of source: ProseID) -> Int? {
        items.firstIndex {
            if case .block(let block) = $0, case .sense(let item, _) = block.kind { item.id == source.sense } else { false }
        }
    }

    // Offscreen blocks have no live observation of their preview slot.
    private func updatePreview() {
        let current = plan.preview.current
        if case .tray = target, current?.collapsed != false { target = nil }
        guard preview != current else { return }
        let previous = preview
        preview = current
        for source in [previous?.source, current?.source] {
            guard let source, let index = owner(of: source) else { continue }
            let id = items[index].id
            let expected = current?.source.sense == source.sense ? current : nil
            if let block = blocks[id], block.tray?.item != expected {
                block.update()
            }
            if heights.removeValue(forKey: id) != nil { invalidate(from: index) }
        }
    }

    func remeasure(_ block: ArticleBlock) {
        guard blocks[block.id] === block, let index = positions[block.id] else { return }
        heights[block.id] = nil
        invalidate(from: index)
    }

    private func invalidate(from index: Int) {
        if pin == nil, let first = rows(in: bounds).first, index <= first {
            pin = .passage(items[first].id, distance: bounds.minY - tops[first], height: tops[first + 1] - tops[first])
        }
        tops.removeLast(max(0, tops.count - 1 - index))
        setNeedsLayout()
    }

    /// The first intersecting row is the first whose bottom is past the top edge.
    private func rows(in rect: CGRect) -> Range<Int> {
        var low = 0
        var high = tops.count - 1
        while low < high {
            let mid = (low + high) / 2
            if tops[mid + 1] <= rect.minY { low = mid + 1 }
            else { high = mid }
        }
        var end = low
        while end < tops.count - 1, tops[end] < rect.maxY { end += 1 }
        return low..<end
    }

    private func reflow() {
        let first = size == .zero
        let width = max(1, min(640, bounds.width - 40))
        let resized = width != column || restyled
        if resized {
            if tops.count > 1 { invalidate(from: 0) }
            column = width
            // Resizing alone only changes the measurements. Keep native focus
            // and selected text, including when a split pane changes width.
            if restyled {
                restyled = false
                for (id, old) in blocks {
                    old.removeFromSuperview()
                    if let index = positions[id] { blocks[id] = make(items[index], reusing: old.prose) }
                }
            }
            heights = [:]
        }
        if size != bounds.size || resized {
            size = bounds.size
            if let section = plan.sectionAnchor {
                scroll(to: section)
            } else {
                if first {
                    let anchor = state.restoreAnchor ?? plan.readingAnchor
                    if anchor != EntryPlan.top { scroll(to: anchor) }
                }
                // The example being read can be well below the top of its sense.
                if target == nil, let tray = plan.preview.visibleSource { target = .tray(tray) }
            }
            state.restoreAnchor = nil
        }
        if target == nil, case .survivor(let id, let top) = pin, let index = positions[id] {
            measure(through: index)
            // Use the current offset so movement since the tap still counts.
            move(to: bounds.minY + (tops[index] - top))
        } else if case .passage(let id, let distance, let oldHeight) = pin, let index = positions[id] {
            measure(through: index)
            let height = tops[index + 1] - tops[index]
            // Keep the same point unless wrapping changed or it no longer exists.
            let scale = resized || distance >= height
            let y = tops[index] + (scale ? distance * height / max(1, oldHeight) : distance)
            if abs(y - contentOffset.y) > 0.5 { move(to: y) }
        }
        pin = nil
    }

    private func mount() -> Bool {
        let extra = overscan == true ? bounds.height / 2 : 0
        measure(to: bounds.maxY + extra)
        var range = rows(in: bounds.insetBy(dx: 0, dy: -extra))
        if extra > 0 {
            // A single origin or example can span several screens in large
            // type. Keep a neighbour available for the next accessibility swipe.
            let visible = rows(in: bounds)
            let start = max(0, min(range.lowerBound, visible.lowerBound - 1))
            let end = min(items.count, max(range.upperBound, visible.upperBound + 1))
            if end >= tops.count { measure(through: end - 1) }
            range = start..<end
        }
        let offset = bounds.minY
        updateContentSize()
        let bottom = max(0, contentSize.height - bounds.height)
        if !isTracking, !isDecelerating, contentOffset.y > bottom { contentOffset.y = bottom }
        // A shorter extent can move the viewport. Recompute the mounted range.
        if bounds.minY != offset { return false }
        for (id, block) in blocks where !range.contains(positions[id] ?? -1) {
            block.removeFromSuperview()
            blocks[id] = nil
        }
        let x = (bounds.width - column) / 2
        // Scrolling back up mounts rows above the others. Keep the views in
        // reading order for assistive technologies.
        var previous: ArticleBlock?
        for index in range {
            let item = items[index]
            let frame = CGRect(x: x, y: tops[index], width: column, height: tops[index + 1] - tops[index])
            let (block, height) = block(for: item)
            // A remount can discover a different fit. The next pass reuses it.
            if abs(height - frame.height) > 0.5 {
                invalidate(from: index)
                return false
            }
            if block.superview == nil { block.mount(in: self, after: previous) }
            previous = block
            if block.frame != frame { block.frame = frame }
        }
        return true
    }

    private func measure(to y: CGFloat = 0, through index: Int = -1) {
        while tops.count <= items.count, tops[tops.count - 1] < y || tops.count <= index + 1 {
            let item = items[tops.count - 1]
            let height = heights[item.id] ?? block(for: item).height
            tops.append(tops[tops.count - 1] + height)
        }
    }

    private func updateContentSize() {
        let measured = tops.count - 1
        let end = tops[measured]
        let rest = end / CGFloat(max(1, measured)) * CGFloat(items.count - measured)
        let content = CGSize(width: bounds.width, height: end + rest)
        if contentSize != content { contentSize = content }
    }

    private func block(for item: Item) -> (view: ArticleBlock, height: CGFloat) {
        if let block = blocks[item.id], let height = heights[item.id] { return (block, height) }
        let block = blocks[item.id] ?? make(item)
        blocks[item.id] = block
        let height = block.fit(column).height
        heights[item.id] = height
        return (block, height)
    }

    private func show(_ target: Target) {
        switch target {
        case .block(let id):
            guard let index = positions[id] else { return }
            measure(through: index)
            reveal(tops[index]...tops[index + 1])
        case .tray(let source):
            guard plan.preview.current?.source == source, let index = owner(of: source) else { return }
            measure(through: index)
            let block = block(for: items[index]).view
            guard let tray = block.tray else { return }
            // Replacing a tray above an example moves the example up. Keep
            // the tapped passage with its definition whenever both fit.
            var start = tray.frame.minY
            if let passage = block.trayPassage, tray.frame.maxY - passage.frame.minY <= bounds.height {
                start = passage.frame.minY
            }
            reveal((tops[index] + start)...(tops[index] + tray.frame.maxY))
        }
    }

    /// Scrolls only enough to bring a row into view.
    private func reveal(_ rows: ClosedRange<CGFloat>) {
        var y = bounds.minY
        if rows.upperBound > bounds.maxY { y = rows.upperBound - bounds.height }
        if rows.lowerBound < y { y = rows.lowerBound }
        move(to: y)
    }

    private func move(to y: CGFloat) {
        measure(to: y + bounds.height)
        updateContentSize()
        let reachable = max(0, min(y, contentSize.height - bounds.height))
        if reachable != contentOffset.y { contentOffset.y = reachable }
    }

    private func reportVisibility() {
        func shows(_ top: CGFloat, _ height: CGFloat, _ share: CGFloat) -> Bool {
            min(top + height, bounds.maxY) - max(top, bounds.minY) >= min(height, bounds.height) * share
        }
        let ids = rows(in: bounds).filter { shows(tops[$0], tops[$0 + 1] - tops[$0], 0.05) }
            .map { items[$0].id }.filter { $0 != Item.sourceID }
        plan.noteVisibleBlocks(ids)
        let headword = blocks[EntryPlan.top]?.headword?.frame
        let heading = headword.map { shows($0.minY, $0.height, 0.1) } ?? false
        if heading != headingVisible {
            headingVisible = heading
            // The navigation title is SwiftUI state. Never set it mid-layout.
            DispatchQueue.main.async { [weak self] in
                guard let self, state.article === self, headingVisible == heading else { return }
                state.reportHeadingVisibility(heading)
            }
        }
        if let source = plan.preview.current?.source {
            let shown = blocks.values.contains { block in
                guard let tray = block.tray, tray.item.source == source else { return false }
                return shows(block.frame.minY + tray.frame.minY, tray.frame.height, 0.2)
            }
            plan.preview.visibilityChanged(for: source, visible: shown)
        }
    }
}
