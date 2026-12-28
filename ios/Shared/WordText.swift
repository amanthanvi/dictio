import CoreText
import SwiftUI
import UIKit

/// Prose in which every word can be tapped to look it up.
struct WordText: UIViewRepresentable {
    let label: String
    let text: String
    let faint: Bool
    let selected: Int?
    let font: CTFont
    let copyActions: [ProseCopyAction]
    let open: (_ word: String, _ sentenceStart: Bool, _ index: Int) -> Void

    func makeUIView(context: Context) -> ProseTextView {
        ProseTextView()
    }

    func updateUIView(_ uiView: ProseTextView, context: Context) {
        uiView.copyActions = copyActions
        uiView.update(
            label: label,
            text: text,
            faint: faint,
            selected: selected,
            font: font,
            labelFont: label.isEmpty ? nil : Font.subheadline.italic().resolve(in: context.environment.fontResolutionContext).ctFont,
            rtl: context.environment.layoutDirection == .rightToLeft,
            dark: context.environment.colorScheme == .dark,
            highContrast: context.environment.colorSchemeContrast == .increased,
            open: open
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ProseTextView, context: Context) -> CGSize? {
        if let width = proposal.width {
            if width <= 0 { return CGSize(width: 0, height: uiView.singleLineHeight) }
            if !width.isFinite { return uiView.measure(width: 10_000) }
            return uiView.measure(width: width)
        }
        return uiView.measure(width: 10_000)
    }
}

extension WordText {
    nonisolated static func words(in text: String) -> [Range<String.Index>] {
        // Most English prose is plain ASCII. Scan it in one pass and fall back
        // to grapheme-aware matching for anything else, including curly quotes.
        let bytes = text.utf8
        func letterOrDigit(_ b: UInt8) -> Bool {
            switch b {
            case 48...57, 65...90, 97...122: true
            default: false
            }
        }
        var result: [Range<String.Index>] = []
        result.reserveCapacity(max(1, bytes.count / 6))
        var start: String.Index?
        for i in bytes.indices {
            let byte = bytes[i]
            if byte >= 128 {
                return unicodeWords(in: text)
            }
            if letterOrDigit(byte) {
                if start == nil { start = i }
            } else if let first = start {
                let next = bytes.index(after: i)
                if (byte == UInt8(ascii: "'") || byte == UInt8(ascii: "-")),
                   next < bytes.endIndex, letterOrDigit(bytes[next]) { continue }
                result.append(first..<i)
                start = nil
            }
        }
        if let start { result.append(start..<text.endIndex) }
        return result
    }

    private nonisolated static func isWordCharacter(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        return switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            true
        default:
            false
        }
    }

    private nonisolated static func unicodeWords(in text: String) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = []
        result.reserveCapacity(max(1, text.utf8.count / 6))
        var start: String.Index?
        var i = text.startIndex
        while i < text.endIndex {
            let character = text[i]
            if isWordCharacter(character) {
                if start == nil { start = i }
                i = text.index(after: i)
            } else if let first = start, character == "'" || character == "’" || character == "-" {
                let next = text.index(after: i)
                if next < text.endIndex, isWordCharacter(text[next]) {
                    i = next
                    continue
                }
                result.append(first..<i)
                start = nil
                i = next
            } else if let first = start {
                result.append(first..<i)
                start = nil
                i = text.index(after: i)
            } else {
                i = text.index(after: i)
            }
        }
        if let start { result.append(start..<text.endIndex) }
        return result
    }

    nonisolated static func startsSentence(_ word: Range<String.Index>, in text: String) -> Bool {
        guard let before = text[..<word.lowerBound].last(where: { !$0.isWhitespace && !"“\"'(".contains($0) }) else { return true }
        return ".!?".contains(before)
    }

    nonisolated static func notable(_ words: [Range<String.Index>], in text: String) -> [Int] {
        var seen = Set<String>()
        seen.reserveCapacity(12)
        var result: [Int] = []
        result.reserveCapacity(12)
        for n in words.indices {
            let word = text[words[n]]
            if word.count > 4, seen.insert(word.lowercased()).inserted {
                result.append(n)
                if result.count == 12 { break }
            }
        }
        return result
    }

    nonisolated static func utf16Ranges(for words: [Range<String.Index>], in text: String) -> [Range<Int>] {
        let utf16 = text.utf16
        var result: [Range<Int>] = []
        result.reserveCapacity(words.count)
        var cursor = utf16.startIndex
        var offset = 0
        for word in words {
            offset += utf16.distance(from: cursor, to: word.lowerBound)
            let length = utf16.distance(from: word.lowerBound, to: word.upperBound)
            result.append(offset..<(offset + length))
            offset += length
            cursor = word.upperBound
        }
        return result
    }
}

/// A sentence is one accessibility element. Words are resolved on demand.
final class ProseTextView: UIView, UIContentSizeCategoryAdjusting, UIContextMenuInteractionDelegate {
    var adjustsFontForContentSizeCategory: Bool = true

    /// Optional native contextual copy actions (e.g. meaning or example copy).
    /// Setting this never reflows CoreText lines and installs the context menu only when needed.
    var copyActions: [ProseCopyAction] = [] {
        didSet {
            guard copyActions != oldValue else { return }
            cachedCustomActions = nil
            hasCachedCustomActions = false
            syncContextMenuInteraction()
        }
    }

    private var label = ""
    private var text = ""
    private var faint = false
    private var selected: Int?
    private var font: CTFont?
    private var labelFont: CTFont?
    private var rtl = false
    private var dark = false
    private var highContrast = false
    private var onOpen: ((_ word: String, _ sentenceStart: Bool, _ index: Int) -> Void)?

    private var framesetter: CTFramesetter?
    private var fullLength = 0
    private var leadUTF16 = 0
    private(set) var currentLayout: ProseLayout?
    /// Increments only when CoreText re-typesets lines; selecting a word leaves this unchanged.
    private(set) var layoutGeneration = 0
    private(set) var underlineRects: [CGRect] = []

    // Tokenization and VoiceOver custom actions stay nil until actually needed.
    private var cachedWords: [Range<String.Index>]?
    private var cachedWordUTF16: [Range<Int>]?
    private var cachedCustomActions: [UIAccessibilityCustomAction]?
    private var hasCachedCustomActions = false
    private var contextMenuInteraction: UIContextMenuInteraction?

    private(set) lazy var tapRecognizer: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        return tap
    }()

    var hasTokenizedWords: Bool { cachedWords != nil }
    var hasMaterializedAccessibilityActions: Bool { hasCachedCustomActions }

    var singleLineHeight: CGFloat {
        guard let font else { return 0 }
        return ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false
        contentMode = .redraw
        accessibilityTraits = .staticText
        addGestureRecognizer(tapRecognizer)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (self: Self, _) in
            if !self.label.isEmpty {
                self.framesetter = nil
                self.currentLayout = nil
            }
            self.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(
        label: String,
        text: String,
        faint: Bool,
        selected: Int?,
        font: CTFont,
        labelFont: CTFont?,
        rtl: Bool,
        dark: Bool,
        highContrast: Bool,
        open: @escaping (_ word: String, _ sentenceStart: Bool, _ index: Int) -> Void
    ) {
        self.onOpen = open

        let textChanged = self.text != text
        let labelChanged = self.label != label
        let fontChanged = !fontsEqual(self.font, font) || !fontsEqual(self.labelFont, labelFont)
        let colorChanged = self.faint != faint || self.dark != dark || self.highContrast != highContrast
        let directionChanged = self.rtl != rtl
        let needsRetypeset = textChanged || labelChanged || fontChanged || directionChanged || (colorChanged && !label.isEmpty)

        if textChanged || labelChanged {
            self.label = label
            self.text = text
            let hasContent = !text.isEmpty || !label.isEmpty
            isAccessibilityElement = hasContent
            accessibilityLabel = label.isEmpty ? text : "\(label). \(text)"
            if textChanged {
                cachedWords = nil
                cachedWordUTF16 = nil
                cachedCustomActions = nil
                hasCachedCustomActions = false
            }
        }

        if needsRetypeset {
            self.faint = faint
            self.font = font
            self.labelFont = labelFont
            self.rtl = rtl
            self.dark = dark
            self.highContrast = highContrast
            self.selected = selected
            framesetter = nil
            currentLayout = nil
            underlineRects = []
            setNeedsDisplay()
            return
        }

        var needsRedraw = false
        if colorChanged {
            self.faint = faint
            self.dark = dark
            self.highContrast = highContrast
            needsRedraw = true
        }
        if self.selected != selected {
            self.selected = selected
            recomputeUnderline()
            needsRedraw = true
        }
        if needsRedraw {
            setNeedsDisplay()
        }
    }

    func measure(width: CGFloat) -> CGSize {
        let safeWidth = max(1, width)
        if let layout = currentLayout, layout.matches(width: safeWidth) {
            return layout.size
        }
        guard let font else { return .zero }
        let fs = ensureFramesetter()
        let layout = ProseLayout.build(framesetter: fs, fullLength: fullLength, font: font, width: safeWidth)
        currentLayout = layout
        layoutGeneration += 1
        if selected != nil {
            recomputeUnderline()
        } else if !underlineRects.isEmpty {
            underlineRects.removeAll(keepingCapacity: true)
        }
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
        guard let layout = currentLayout, !layout.lines.isEmpty else { return }

        let ink = resolvedInkColor(faint: faint)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(ink)
        for info in layout.lines {
            ctx.textPosition = CGPoint(x: info.originX, y: -info.baselineY)
            CTLineDraw(info.line, ctx)
        }
        ctx.restoreGState()

        if !underlineRects.isEmpty {
            ctx.setFillColor(ink)
            for underline in underlineRects {
                ctx.fill(underline)
            }
        }
    }

    func hitWord(at point: CGPoint) -> Int? {
        guard bounds.width > 0 || currentLayout != nil else { return nil }
        if bounds.width > 0 {
            _ = measure(width: bounds.width)
        }
        guard let layout = currentLayout else { return nil }
        let (_, utf16Ranges) = ensureWords()
        return layout.hitWord(at: point, wordUTF16Ranges: utf16Ranges, leadUTF16: leadUTF16)
    }

    @discardableResult
    func tap(at point: CGPoint) -> Int? {
        guard let index = hitWord(at: point) else { return nil }
        let (words, _) = ensureWords()
        guard words.indices.contains(index) else { return nil }
        let range = words[index]
        onOpen?(String(text[range]), WordText.startsSentence(range, in: text), index)
        return index
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        tap(at: recognizer.location(in: self))
    }

    // VoiceOver queries custom actions only when this element is inspected.
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            if hasCachedCustomActions {
                return cachedCustomActions?.isEmpty == true ? nil : cachedCustomActions
            }
            hasCachedCustomActions = true
            let (words, _) = ensureWords()
            let notable = WordText.notable(words, in: text)
            var actions = notable.map { n in
                let range = words[n]
                let word = String(text[range])
                let sentenceStart = WordText.startsSentence(range, in: text)
                return UIAccessibilityCustomAction(name: "Look up \(word)") { [weak self] _ in
                    self?.onOpen?(word, sentenceStart, n)
                    return true
                }
            }
            for item in copyActions {
                actions.append(UIAccessibilityCustomAction(name: item.title) { _ in
                    CopySupport.copy(item.text, announcement: item.announcement)
                    return true
                })
            }
            cachedCustomActions = actions
            return actions.isEmpty ? nil : actions
        }
        set {
            super.accessibilityCustomActions = newValue
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        let items = copyActions
        guard !items.isEmpty else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: items.map { item in
                UIAction(title: item.title, image: UIImage(systemName: "doc.on.doc")) { _ in
                    CopySupport.copy(item.text, announcement: item.announcement)
                }
            })
        }
    }

    private func syncContextMenuInteraction() {
        if copyActions.isEmpty {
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

    private func ensureWords() -> ([Range<String.Index>], [Range<Int>]) {
        if let words = cachedWords, let utf16 = cachedWordUTF16 {
            return (words, utf16)
        }
        let words = WordText.words(in: text)
        let utf16 = WordText.utf16Ranges(for: words, in: text)
        cachedWords = words
        cachedWordUTF16 = utf16
        return (words, utf16)
    }

    private func ensureFramesetter() -> CTFramesetter {
        if let fs = framesetter { return fs }
        let full = label.isEmpty ? text : "\(label)  \(text)"
        leadUTF16 = label.isEmpty ? 0 : label.utf16.count + 2

        let attributed = CFAttributedStringCreateMutable(nil, 0)!
        CFAttributedStringReplaceString(attributed, CFRange(location: 0, length: 0), full as CFString)
        fullLength = CFAttributedStringGetLength(attributed)
        let fullRange = CFRange(location: 0, length: fullLength)

        if let font {
            CFAttributedStringSetAttribute(attributed, fullRange, kCTFontAttributeName, font)
        }
        let paragraphStyle = ProseLayout.makeParagraphStyle(rtl: rtl)
        CFAttributedStringSetAttribute(attributed, fullRange, kCTParagraphStyleAttributeName, paragraphStyle)

        if label.isEmpty {
            // Pull foreground color from CGContext at draw time so Dark Mode
            // switches never rebuild the framesetter or lines.
            CFAttributedStringSetAttribute(attributed, fullRange, kCTForegroundColorFromContextAttributeName, kCFBooleanTrue)
        } else {
            let quiet = resolvedInkColor(faint: true)
            let body = resolvedInkColor(faint: faint)
            CFAttributedStringSetAttribute(attributed, fullRange, kCTForegroundColorAttributeName, body)
            let labelRange = CFRange(location: 0, length: leadUTF16 - 2)
            if let labelFont {
                CFAttributedStringSetAttribute(attributed, labelRange, kCTFontAttributeName, labelFont)
            }
            CFAttributedStringSetAttribute(attributed, labelRange, kCTForegroundColorAttributeName, quiet)
        }

        let fs = CTFramesetterCreateWithAttributedString(attributed)
        framesetter = fs
        return fs
    }

    private func recomputeUnderline() {
        underlineRects.removeAll(keepingCapacity: true)
        guard let selected, let layout = currentLayout, let font else { return }
        let (_, utf16Ranges) = ensureWords()
        guard utf16Ranges.indices.contains(selected) else { return }
        underlineRects = layout.underlineRects(for: utf16Ranges[selected], leadUTF16: leadUTF16, font: font)
    }

    private func resolvedInkColor(faint: Bool) -> CGColor {
        let ink = ColorTraits.ink(dark: dark, highContrast: highContrast)
        return faint ? ink.quiet : ink.primary
    }
}

func fontsEqual(_ lhs: CTFont?, _ rhs: CTFont?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): true
    case let (a?, b?): CFEqual(a, b)
    default: false
    }
}

@MainActor
enum ColorTraits {
    struct Ink {
        let primary: CGColor
        let quiet: CGColor
    }

    private static let lightNormal = UITraitCollection {
        $0.userInterfaceStyle = .light
        $0.accessibilityContrast = .normal
    }
    private static let lightHigh = UITraitCollection {
        $0.userInterfaceStyle = .light
        $0.accessibilityContrast = .high
    }
    private static let darkNormal = UITraitCollection {
        $0.userInterfaceStyle = .dark
        $0.accessibilityContrast = .normal
    }
    private static let darkHigh = UITraitCollection {
        $0.userInterfaceStyle = .dark
        $0.accessibilityContrast = .high
    }

    // Resolve the dynamic system and quiet colors once per trait pair rather
    // than constructing and resolving them on every draw and relayout.
    private static let lightNormalInk = resolve(lightNormal)
    private static let lightHighInk = resolve(lightHigh)
    private static let darkNormalInk = resolve(darkNormal)
    private static let darkHighInk = resolve(darkHigh)

    private static func resolve(_ traits: UITraitCollection) -> Ink {
        Ink(
            primary: UIColor.label.resolvedColor(with: traits).cgColor,
            quiet: UIColor(Color.quiet).resolvedColor(with: traits).cgColor
        )
    }

    static func ink(dark: Bool, highContrast: Bool) -> Ink {
        switch (dark, highContrast) {
        case (false, false): lightNormalInk
        case (false, true): lightHighInk
        case (true, false): darkNormalInk
        case (true, true): darkHighInk
        }
    }
}

/// Lays views out like words on a line.
struct Flow: Layout {
    var spacing: CGFloat

    struct Cache {
        var width: CGFloat?
        var frames: [CGRect] = []
        var size: CGSize = .zero
        var rowCount: Int = 0
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        layout(in: proposal.width ?? .infinity, subviews: subviews, cache: &cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let frames = layout(in: bounds.width, subviews: subviews, cache: &cache).frames
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func layout(in width: CGFloat, subviews: Subviews, cache: inout Cache) -> (frames: [CGRect], size: CGSize) {
        if let cachedWidth = cache.width,
           cache.frames.count == subviews.count,
           width >= cache.size.width,
           cache.rowCount <= 1 || width <= cachedWidth
        {
            return (cache.frames, cache.size)
        }
        var at = CGPoint.zero
        var line: CGFloat = 0
        var maxX: CGFloat = 0
        var maxY: CGFloat = 0
        var rows = 1
        var frames: [CGRect] = []
        frames.reserveCapacity(subviews.count)
        let proposal = ProposedViewSize(width: width, height: nil)
        for view in subviews {
            let size = view.sizeThatFits(proposal)
            if at.x > 0, at.x + size.width > width {
                at = CGPoint(x: 0, y: at.y + line)
                line = 0
                rows += 1
            }
            let frame = CGRect(origin: at, size: size)
            frames.append(frame)
            maxX = max(maxX, frame.maxX)
            maxY = max(maxY, frame.maxY)
            at.x += size.width + spacing
            line = max(line, size.height)
        }
        let total = CGSize(width: maxX, height: maxY)
        cache = Cache(width: width, frames: frames, size: total, rowCount: rows)
        return (frames, total)
    }
}
