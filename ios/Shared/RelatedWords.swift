import CoreText
import SwiftUI
import UIKit

/// Expanding an earlier meaning can move a later group between the opening
/// text and the lazy stack. Its expansion belongs to the article either way.
@MainActor @Observable
final class ExpandedRelatedWords {
    struct Group: Hashable {
        let block: Int
        let title: String
    }
    var groups: Set<Group> = []
}

/// A run of related words, each of which opens its entry.
struct RelatedWords: View {
    @Environment(ExpandedRelatedWords.self) private var expanded
    let block: Int
    var title: String
    var words: [String]
    var open: (String) -> Void

    private static let shown = 8

    var body: some View {
        let group = ExpandedRelatedWords.Group(block: block, title: title)
        let hidden = words.count <= Self.shown + 1 || expanded.groups.contains(group) ? 0 : words.count - Self.shown
        let visible = hidden == 0 ? words : Array(words.prefix(words.count - hidden))
        RelatedWordsRepresentable(
            title: title,
            words: visible,
            allWords: words,
            hiddenCount: hidden,
            open: open,
            expand: { expanded.groups.insert(group) }
        )
    }
}

private struct RelatedWordsRepresentable: UIViewRepresentable {
    let title: String
    let words: [String]
    let allWords: [String]
    let hiddenCount: Int
    let open: (String) -> Void
    let expand: () -> Void

    func makeUIView(context: Context) -> RelatedWordsView {
        RelatedWordsView()
    }

    func updateUIView(_ uiView: RelatedWordsView, context: Context) {
        let titleFont = Font.subheadline.resolve(in: context.environment.fontResolutionContext).ctFont
        let wordFont = Font.subheadline.weight(.semibold).resolve(in: context.environment.fontResolutionContext).ctFont
        uiView.allWordsForCopy = allWords
        uiView.update(
            title: title,
            words: words,
            hiddenCount: hiddenCount,
            titleFont: titleFont,
            wordFont: wordFont,
            rtl: context.environment.layoutDirection == .rightToLeft,
            dark: context.environment.colorScheme == .dark,
            highContrast: context.environment.colorSchemeContrast == .increased,
            open: open,
            expand: expand
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: RelatedWordsView, context: Context) -> CGSize? {
        if let width = proposal.width {
            if width <= 0 { return CGSize(width: 0, height: uiView.singleRowHeight) }
            if !width.isFinite { return uiView.measure(width: 10_000) }
            return uiView.measure(width: width)
        }
        return uiView.measure(width: 10_000)
    }
}

/// A group shares a single view. Each word keeps its own button and tap target.
struct RelatedChipLayout {
    enum Kind: Equatable {
        case title
        case word(String)
        case more(Int)

        var isInteractive: Bool {
            if case .title = self { return false }
            return true
        }
    }

    struct MeasuredItem {
        let kind: Kind
        let text: String
        let font: CTFont
        let faint: Bool
        let singleLine: CTLine
        let singleWidth: CGFloat
        let singleHeight: CGFloat
        let singleAscent: CGFloat
    }

    struct PlacedChip {
        let kind: Kind
        let text: String
        let faint: Bool
        let rect: CGRect
        let singleLine: CTLine?
        let singleAscent: CGFloat
        let wrappedLines: [ProseLayout.LineInfo]
    }

    static let spacing: CGFloat = 14
    static let verticalPadding: CGFloat = 5
    static let hitInset: CGFloat = 7

    let proposedWidth: CGFloat
    let contentWidth: CGFloat
    let size: CGSize
    let rowCount: Int
    let rtl: Bool
    let chips: [PlacedChip]

    /// Only adjacent words on the same baseline share a separator. The
    /// dot is ink, never a separate VoiceOver item or a trailing fragment.
    func separator(before index: Int) -> CGPoint? {
        guard index > 0, index < chips.count else { return nil }
        let previous = chips[index - 1]
        let current = chips[index]
        guard case .word = previous.kind, case .word = current.kind,
              previous.rect.minY == current.rect.minY else { return nil }
        return CGPoint(
            x: rtl ? current.rect.maxX + Self.spacing / 2 : current.rect.minX - Self.spacing / 2,
            y: current.rect.midY
        )
    }

    static func measureItems(title: String, words: [String], hiddenCount: Int, titleFont: CTFont, wordFont: CTFont) -> [MeasuredItem] {
        var items: [MeasuredItem] = []
        items.reserveCapacity(words.count + (hiddenCount > 0 ? 2 : 1))
        let titleAttributes = [
            kCTFontAttributeName: titleFont,
            kCTForegroundColorFromContextAttributeName: kCFBooleanTrue as Any,
        ] as CFDictionary
        let wordAttributes = [
            kCTFontAttributeName: wordFont,
            kCTForegroundColorFromContextAttributeName: kCFBooleanTrue as Any,
        ] as CFDictionary

        func make(_ kind: Kind, _ text: String, font: CTFont, faint: Bool, attributes: CFDictionary) -> MeasuredItem {
            let attr = CFAttributedStringCreate(nil, text as CFString, attributes)!
            let line = CTLineCreateWithAttributedString(attr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let width = ceil(CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading)))
            let height = ceil(ascent + descent + leading) + verticalPadding * 2
            return MeasuredItem(
                kind: kind,
                text: text,
                font: font,
                faint: faint,
                singleLine: line,
                singleWidth: width,
                singleHeight: height,
                singleAscent: ascent
            )
        }

        if !title.isEmpty {
            items.append(make(.title, title, font: titleFont, faint: true, attributes: titleAttributes))
        }
        for word in words {
            items.append(make(.word(word), word, font: wordFont, faint: false, attributes: wordAttributes))
        }
        if hiddenCount > 0 {
            items.append(make(.more(hiddenCount), "+\(hiddenCount)", font: wordFont, faint: true, attributes: wordAttributes))
        }
        return items
    }

    static func layout(items: [MeasuredItem], width: CGFloat, rtl: Bool) -> RelatedChipLayout {
        let safeWidth = max(1, width)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxX: CGFloat = 0
        var maxY: CGFloat = 0
        var rows = 1
        var rowStartIndices: [Int] = [0]
        var placed: [PlacedChip] = []
        placed.reserveCapacity(items.count)
        var cachedWrapFont: CTFont?
        var cachedWrapAttributes: CFDictionary?

        for (index, item) in items.enumerated() {
            let chipWidth: CGFloat
            let chipHeight: CGFloat
            let wrappedLines: [ProseLayout.LineInfo]
            let singleLine: CTLine?

            if item.singleWidth <= safeWidth {
                chipWidth = item.singleWidth
                chipHeight = item.singleHeight
                singleLine = item.singleLine
                wrappedLines = []
            } else {
                // Multi-word related phrases at large Dynamic Type wrap cleanly within the row.
                let wrapped = wrappedChip(
                    for: item,
                    width: safeWidth,
                    rtl: rtl,
                    cachedFont: &cachedWrapFont,
                    cachedAttributes: &cachedWrapAttributes
                )
                chipWidth = wrapped.width
                chipHeight = wrapped.height
                singleLine = nil
                wrappedLines = wrapped.lines
            }

            // Keep the expansion count with the last word when the pair
            // fits together on a fresh line, including in right-to-left text.
            var needed = chipWidth
            if index + 1 < items.count, case .more = items[index + 1].kind {
                let pair = chipWidth + spacing + items[index + 1].singleWidth
                if pair <= safeWidth { needed = pair }
            }
            if x > 0, x + needed > safeWidth {
                x = 0
                y += lineHeight
                lineHeight = 0
                rows += 1
                rowStartIndices.append(placed.count)
            }

            let rect = CGRect(x: x, y: y, width: chipWidth, height: chipHeight)
            placed.append(PlacedChip(
                kind: item.kind,
                text: item.text,
                faint: item.faint,
                rect: rect,
                singleLine: singleLine,
                singleAscent: item.singleAscent,
                wrappedLines: wrappedLines
            ))
            maxX = max(maxX, rect.maxX)
            maxY = max(maxY, rect.maxY)
            x += chipWidth + spacing
            lineHeight = max(lineHeight, chipHeight)
        }

        let contentWidth = min(maxX, safeWidth)
        let finalWidth = (rtl && rows > 1) ? safeWidth : contentWidth

        if rtl {
            // Mirror each row's horizontal coordinates so chips flow right-to-left.
            for r in rowStartIndices.indices {
                let start = rowStartIndices[r]
                let end = (r + 1 < rowStartIndices.count) ? rowStartIndices[r + 1] : placed.count
                for i in start..<end {
                    let old = placed[i].rect
                    let mirrored = CGRect(x: finalWidth - old.maxX, y: old.minY, width: old.width, height: old.height)
                    let chip = placed[i]
                    placed[i] = PlacedChip(
                        kind: chip.kind,
                        text: chip.text,
                        faint: chip.faint,
                        rect: mirrored,
                        singleLine: chip.singleLine,
                        singleAscent: chip.singleAscent,
                        wrappedLines: chip.wrappedLines
                    )
                }
            }
        }

        return RelatedChipLayout(
            proposedWidth: safeWidth,
            contentWidth: contentWidth,
            size: CGSize(width: finalWidth, height: maxY),
            rowCount: rows,
            rtl: rtl,
            chips: placed
        )
    }

    private static func wrappedChip(
        for item: MeasuredItem,
        width: CGFloat,
        rtl: Bool,
        cachedFont: inout CTFont?,
        cachedAttributes: inout CFDictionary?
    ) -> (width: CGFloat, height: CGFloat, lines: [ProseLayout.LineInfo]) {
        if cachedFont.map({ CFEqual($0, item.font) }) != true {
            cachedFont = item.font
            cachedAttributes = [
                kCTFontAttributeName: item.font,
                kCTForegroundColorFromContextAttributeName: kCFBooleanTrue as Any,
                kCTParagraphStyleAttributeName: ProseLayout.makeParagraphStyle(rtl: rtl),
            ] as CFDictionary
        }
        let attr = CFAttributedStringCreate(nil, item.text as CFString, cachedAttributes!)!
        let len = CFAttributedStringGetLength(attr)
        let fs = CTFramesetterCreateWithAttributedString(attr)
        let wrapped = ProseLayout.build(framesetter: fs, fullLength: len, font: item.font, width: width)
        return (wrapped.size.width, wrapped.size.height + verticalPadding * 2, wrapped.lines)
    }

    func matches(width: CGFloat) -> Bool {
        if !rtl {
            return width >= contentWidth - 0.5 && (rowCount <= 1 || width <= proposedWidth + 0.5)
        }
        if rowCount <= 1, abs(width - size.width) < 0.5 {
            return true
        }
        return abs(width - proposedWidth) < 0.5
    }

    func hitChip(at point: CGPoint) -> Int? {
        var bestIndex: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (i, chip) in chips.enumerated() where chip.kind.isInteractive {
            let hitRect = chip.rect.insetBy(dx: -Self.hitInset, dy: -Self.hitInset)
            guard hitRect.contains(point) else { continue }
            let dx = max(0, max(chip.rect.minX - point.x, point.x - chip.rect.maxX))
            let dy = max(0, max(chip.rect.minY - point.y, point.y - chip.rect.maxY))
            let distSq = dx * dx + dy * dy
            if distSq < bestDistance {
                bestDistance = distSq
                bestIndex = i
            }
        }
        return bestIndex
    }
}

final class RelatedWordsView: UIView, UIContentSizeCategoryAdjusting, UIContextMenuInteractionDelegate {
    var adjustsFontForContentSizeCategory: Bool = true

    /// Full uncollapsed list for "Copy all", falling back to the visible `words` when unset.
    var allWordsForCopy: [String]? {
        didSet {
            if allWordsForCopy != oldValue {
                let hadCopy = !(oldValue ?? words).isEmpty
                let hasCopy = !(allWordsForCopy ?? words).isEmpty
                cachedAccessibilityElements = nil
                cachedCopyAllJoined = nil
                if hadCopy != hasCopy {
                    syncContextMenuInteraction()
                }
            }
        }
    }

    private var title = ""
    private var words: [String] = []
    private var hiddenCount = 0
    private var titleFont: CTFont?
    private var wordFont: CTFont?
    private var rtl = false
    private var dark = false
    private var highContrast = false
    private var onOpen: ((String) -> Void)?
    private var onExpand: (() -> Void)?

    private var measuredItems: [RelatedChipLayout.MeasuredItem] = []
    private(set) var currentLayout: RelatedChipLayout?
    private var pressedIndex: Int?
    private var cachedAccessibilityElements: [UIAccessibilityElement]?
    private var cachedCopyAllJoined: String?
    private var contextMenuInteraction: UIContextMenuInteraction?

    private var effectiveCopyWords: [String] {
        allWordsForCopy ?? words
    }

    private func allWordsJoinedIfNeeded() -> String? {
        let fullWords = effectiveCopyWords
        guard fullWords.count > 1 else { return nil }
        if let cachedCopyAllJoined { return cachedCopyAllJoined }
        let joined = fullWords.joined(separator: ", ")
        cachedCopyAllJoined = joined
        return joined
    }

    private(set) lazy var tapRecognizer: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        return tap
    }()

    var hasMaterializedAccessibilityElements: Bool { cachedAccessibilityElements != nil }

    var singleRowHeight: CGFloat {
        guard let font = wordFont ?? titleFont else { return 0 }
        return ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)) + RelatedChipLayout.verticalPadding * 2
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false
        contentMode = .redraw
        isAccessibilityElement = false
        addGestureRecognizer(tapRecognizer)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (self: Self, _) in
            self.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(
        title: String,
        words: [String],
        hiddenCount: Int,
        titleFont: CTFont,
        wordFont: CTFont,
        rtl: Bool,
        dark: Bool,
        highContrast: Bool,
        open: @escaping (String) -> Void,
        expand: @escaping () -> Void
    ) {
        self.onOpen = open
        self.onExpand = expand

        let itemsChanged = self.title != title
            || self.words != words
            || self.hiddenCount != hiddenCount
            || !fontsEqual(self.titleFont, titleFont)
            || !fontsEqual(self.wordFont, wordFont)
        let dirChanged = self.rtl != rtl
        let colorChanged = self.dark != dark || self.highContrast != highContrast

        if itemsChanged {
            self.title = title
            self.words = words
            self.hiddenCount = hiddenCount
            self.titleFont = titleFont
            self.wordFont = wordFont
            self.rtl = rtl
            self.dark = dark
            self.highContrast = highContrast
            measuredItems.removeAll(keepingCapacity: true)
            currentLayout = nil
            pressedIndex = nil
            cachedAccessibilityElements = nil
            cachedCopyAllJoined = nil
            syncContextMenuInteraction()
            setNeedsDisplay()
            return
        }

        if dirChanged {
            self.rtl = rtl
            currentLayout = nil
            cachedAccessibilityElements = nil
            setNeedsDisplay()
        }

        if colorChanged {
            self.dark = dark
            self.highContrast = highContrast
            setNeedsDisplay()
        }
    }

    func measure(width: CGFloat) -> CGSize {
        let safeWidth = max(1, width)
        if let layout = currentLayout, layout.matches(width: safeWidth) {
            return layout.size
        }
        guard let titleFont, let wordFont else { return .zero }
        if measuredItems.isEmpty {
            measuredItems = RelatedChipLayout.measureItems(
                title: title,
                words: words,
                hiddenCount: hiddenCount,
                titleFont: titleFont,
                wordFont: wordFont
            )
        }
        let layout = RelatedChipLayout.layout(items: measuredItems, width: safeWidth, rtl: rtl)
        currentLayout = layout
        cachedAccessibilityElements = nil
        if bounds.size != .zero {
            setNeedsDisplay()
        }
        return layout.size
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        if let layout = currentLayout, layout.matches(width: bounds.width) { return }
        _ = measure(width: bounds.width)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard bounds.width > 0, let ctx = UIGraphicsGetCurrentContext() else { return }
        _ = measure(width: bounds.width)
        guard let layout = currentLayout else { return }

        let ink = ColorTraits.ink(dark: dark, highContrast: highContrast)
        let primary = ink.primary
        let quiet = ink.quiet

        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.scaleBy(x: 1, y: -1)
        for (i, chip) in layout.chips.enumerated() {
            if let dot = layout.separator(before: i) {
                ctx.setFillColor(quiet)
                ctx.setAlpha(1)
                ctx.fillEllipse(in: CGRect(x: dot.x - 1.1, y: -dot.y - 1.1, width: 2.2, height: 2.2))
            }
            ctx.setAlpha(i == pressedIndex ? 0.4 : 1.0)
            ctx.setFillColor(chip.faint ? quiet : primary)
            if let line = chip.singleLine {
                ctx.textPosition = CGPoint(x: chip.rect.minX, y: -(chip.rect.minY + RelatedChipLayout.verticalPadding + chip.singleAscent))
                CTLineDraw(line, ctx)
            } else {
                for lineInfo in chip.wrappedLines {
                    ctx.textPosition = CGPoint(
                        x: chip.rect.minX + lineInfo.originX,
                        y: -(chip.rect.minY + RelatedChipLayout.verticalPadding + lineInfo.baselineY)
                    )
                    CTLineDraw(lineInfo.line, ctx)
                }
            }
        }
        ctx.restoreGState()
    }

    @discardableResult
    func tap(at point: CGPoint) -> RelatedChipLayout.Kind? {
        if bounds.width > 0 {
            _ = measure(width: bounds.width)
        }
        guard let layout = currentLayout, let index = layout.hitChip(at: point) else { return nil }
        let kind = layout.chips[index].kind
        activate(kind)
        return kind
    }

    private func activate(_ kind: RelatedChipLayout.Kind) {
        switch kind {
        case .title:
            break
        case .word(let word):
            onOpen?(word)
        case .more:
            onExpand?()
        }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        tap(at: recognizer.location(in: self))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let point = touches.first?.location(in: self) {
            let hit = currentLayout?.hitChip(at: point)
            if hit != pressedIndex {
                pressedIndex = hit
                setNeedsDisplay()
            }
        }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let pressedIndex, let point = touches.first?.location(in: self) {
            if currentLayout?.hitChip(at: point) != pressedIndex {
                self.pressedIndex = nil
                setNeedsDisplay()
            }
        }
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if pressedIndex != nil {
            pressedIndex = nil
            setNeedsDisplay()
        }
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if pressedIndex != nil {
            pressedIndex = nil
            setNeedsDisplay()
        }
        super.touchesCancelled(touches, with: event)
    }

    func copyActions(at point: CGPoint) -> (chipIndex: Int, actions: [ProseCopyAction])? {
        if bounds.width > 0 {
            _ = measure(width: bounds.width)
        }
        guard let layout = currentLayout else { return nil }
        let fullWords = effectiveCopyWords
        guard !fullWords.isEmpty else { return nil }

        if let index = layout.hitChip(at: point) {
            switch layout.chips[index].kind {
            case .word(let word):
                var actions = [
                    ProseCopyAction(
                        title: "Copy “\(word)”",
                        text: word,
                        announcement: "Copied \(word)"
                    ),
                ]
                if let allJoined = allWordsJoinedIfNeeded() {
                    actions.append(
                        ProseCopyAction(
                            title: "Copy all",
                            text: allJoined,
                            announcement: "Copied all"
                        )
                    )
                }
                return (index, actions)
            case .more, .title:
                return nil
            }
        }

        if let titleIndex = layout.chips.firstIndex(where: { $0.kind == .title }) {
            let hitRect = layout.chips[titleIndex].rect.insetBy(dx: -RelatedChipLayout.hitInset, dy: -RelatedChipLayout.hitInset)
            if hitRect.contains(point) {
                let action = if let allJoined = allWordsJoinedIfNeeded() {
                    ProseCopyAction(title: "Copy all", text: allJoined, announcement: "Copied all")
                } else {
                    ProseCopyAction(title: "Copy “\(fullWords[0])”", text: fullWords[0], announcement: "Copied \(fullWords[0])")
                }
                return (titleIndex, [action])
            }
        }
        return nil
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let target = copyActions(at: location) else { return nil }
        return UIContextMenuConfiguration(
            identifier: NSNumber(value: target.chipIndex),
            previewProvider: nil
        ) { _ in
            UIMenu(children: target.actions.map { item in
                UIAction(title: item.title, image: UIImage(systemName: "doc.on.doc")) { _ in
                    CopySupport.copy(item.text, announcement: item.announcement)
                }
            })
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        guard window != nil,
              let index = (configuration.identifier as? NSNumber)?.intValue,
              let layout = currentLayout,
              layout.chips.indices.contains(index),
              case .word = layout.chips[index].kind
        else { return nil }
        let highlight = layout.chips[index].rect.insetBy(dx: -4, dy: -2).intersection(bounds)
        guard !highlight.isNull, highlight.width > 1, highlight.height > 1 else { return nil }
        let params = UIPreviewParameters()
        params.backgroundColor = .clear
        params.visiblePath = UIBezierPath(roundedRect: highlight, cornerRadius: 6)
        return UITargetedPreview(view: self, parameters: params)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        if pressedIndex != nil {
            pressedIndex = nil
            setNeedsDisplay()
        }
    }

    private func syncContextMenuInteraction() {
        if effectiveCopyWords.isEmpty {
            if let existing = contextMenuInteraction {
                removeInteraction(existing)
                contextMenuInteraction = nil
            }
        } else if contextMenuInteraction == nil {
            let interaction = UIContextMenuInteraction(delegate: self)
            addInteraction(interaction)
            contextMenuInteraction = interaction
        }
    }

    // Build per-word button accessibility elements lazily on first AX/VoiceOver query.
    override var accessibilityElements: [Any]? {
        get {
            if let cached = cachedAccessibilityElements { return cached }
            if bounds.width > 0 {
                _ = measure(width: bounds.width)
            }
            guard let layout = currentLayout else { return [] }
            let groupTitle = title
            let allJoined = allWordsJoinedIfNeeded()
            var elements: [UIAccessibilityElement] = []
            elements.reserveCapacity(layout.chips.count)
            for chip in layout.chips where chip.kind.isInteractive {
                let kind = chip.kind
                let element = RelatedChipAccessibilityElement(accessibilityContainer: self) { [weak self] in
                    self?.activate(kind)
                }
                element.accessibilityTraits = .button
                element.accessibilityFrameInContainerSpace = chip.rect
                switch kind {
                case .title:
                    continue
                case .word(let word):
                    element.accessibilityLabel = "\(groupTitle): \(word)"
                    var customActions = [
                        UIAccessibilityCustomAction(name: "Copy \(word)") { _ in
                            CopySupport.copy(word, announcement: "Copied \(word)")
                            return true
                        },
                    ]
                    if let allJoined {
                        customActions.append(
                            UIAccessibilityCustomAction(name: "Copy all") { _ in
                                CopySupport.copy(allJoined, announcement: "Copied all")
                                return true
                            }
                        )
                    }
                    element.accessibilityCustomActions = customActions
                case .more(let remaining):
                    element.accessibilityLabel = "\(remaining) more"
                }
                elements.append(element)
            }
            cachedAccessibilityElements = elements
            return elements
        }
        set {
            super.accessibilityElements = newValue
        }
    }
}

private final class RelatedChipAccessibilityElement: UIAccessibilityElement {
    private let onActivate: () -> Void

    init(accessibilityContainer container: Any, onActivate: @escaping () -> Void) {
        self.onActivate = onActivate
        super.init(accessibilityContainer: container)
    }

    override func accessibilityActivate() -> Bool {
        onActivate()
        return true
    }
}
