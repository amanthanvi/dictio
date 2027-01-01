import CoreText
import SwiftUI
import UIKit

extension Color {
    /// Yellow always means a saved word. Nothing else uses it.
    static let marker = Color(red: 1, green: 0.84, blue: 0.04)

    /// For labels and examples. The system's secondary grey is only 3.4:1 on
    /// white, which is too faint for text that people are here to read.
    static let quiet = Color(uiColor: UIColor { traits in
        let strong = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            // Leave enough contrast over the sidebar material as well as pure black.
            return UIColor(white: strong ? 0.83 : 0.70, alpha: 1)
        }
        return UIColor(white: strong ? 0.24 : 0.36, alpha: 1)
    })
}

extension Font {
    /// Headwords use a face drawn to keep similar letters apart.
    static func headword(_ size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
        .custom("AtkinsonHyperlegibleNext-ExtraBold", size: size, relativeTo: style)
    }
}

/// The stroke leaves the line's leading clear and extends past the letters.
/// Clip the black ink to the same path so uncovered accents stay legible.
enum Highlighter {
    static let seconds = 0.2
    private static let slant: CGFloat = 0.07

    static func overhang(for lineHeight: CGFloat) -> CGFloat { lineHeight * slant / 2 }

    static func path(in line: CGRect, width: CGFloat) -> CGPath {
        let stroke = CGRect(x: line.minX, y: line.minY + line.height * 0.12,
                            width: width, height: line.height * 0.81)
        var tilt = CGAffineTransform(a: 1, b: 0, c: -slant, d: 1, tx: stroke.midY * slant, ty: 0)
        return CGPath(roundedRect: stroke, cornerWidth: 1.5, cornerHeight: 1.5, transform: &tilt)
    }
}

private extension UIColor {
    static let marker = UIColor(Color.marker)
}

/// A headword, with a highlighter stroke across it while it is saved.
final class HeadwordView: UIView, ArticleFitting, UIContentSizeCategoryAdjusting {
    var adjustsFontForContentSizeCategory = true
    var reduceMotion = false
    var saved = false {
        didSet {
            guard saved != oldValue else { return }
            accessibilityValue = saved ? "Saved" : nil
            link?.invalidate()
            if !saved || window == nil || plain != nil || reduceMotion || UIAccessibility.isReduceMotionEnabled {
                progress = saved ? 1 : 0
                setNeedsDisplay()
            } else {
                start = (CACurrentMediaTime(), progress)
                link = CADisplayLink(target: self, selector: #selector(advance))
                link?.add(to: .main, forMode: .common)
            }
        }
    }

    private let word: String
    private let style: ArticleStyle
    private let marked: UIFont
    /// A word in a list only takes the headword face once it is saved.
    private let plain: UIFont?
    private let result: Bool
    private let size: CGFloat
    private var bleed: CGFloat { size / 9 }
    private let inset: CGFloat
    private(set) var layout: ProseLayout?
    var firstBaseline: CGFloat { layout?.firstBaseline ?? marked.ascender }
    var singleLine: Bool { layout?.lines.count == 1 }
    /// Logical trailing edge for a chevron, measured from the leading side.
    var lastLineEnd: CGPoint? {
        guard let layout, layout.lines.count > 1, let last = layout.lines.last else { return nil }
        let width = layout.size.width
        let end = style.traits.rtl ? width - last.originX : last.originX + last.visibleWidth
        return CGPoint(x: min(width, end), y: (last.top + last.bottom) / 2)
    }
    private var progress: CGFloat = 0
    private var start: (time: CFTimeInterval, progress: CGFloat) = (0, 0)
    private var link: CADisplayLink?

    init(
        _ word: String, _ size: CGFloat, _ relative: Font.TextStyle, _ style: ArticleStyle,
        plain: UIFont? = nil, result: Bool = false
    ) {
        self.word = word
        self.style = style
        self.plain = plain
        marked = style.font(.headword(size, relativeTo: relative))
        inset = ceil(size / 9 + Highlighter.overhang(for: marked.lineHeight))
        self.size = size
        self.result = result
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityLabel = word
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: HeadwordView, _) in
            view.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The stroke overhangs the word without moving it.
    override var alignmentRectInsets: UIEdgeInsets { UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil, let link else { return }
        link.invalidate()
        progress = saved ? 1 : 0
    }

    func fit(_ width: CGFloat) -> CGSize {
        var font = saved ? marked : plain ?? marked
        func lines(rtl: Bool, column: CGFloat) -> ProseLayout {
            let text = NSAttributedString(string: word, attributes: [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
                NSAttributedString.Key(kCTParagraphStyleAttributeName as String): ProseLayout.makeParagraphStyle(rtl: rtl),
            ])
            return .build(
                framesetter: CTFramesetterCreateWithAttributedString(text), fullLength: text.length,
                font: font as CTFont, width: column, lineSpacing: result ? 0 : nil
            )
        }
        var next = lines(rtl: false, column: width)
        if next.lines.count > 1, plain == nil, !style.traits.typeSize.isAccessibilitySize,
           word.utf8.count >= 10, !word.contains(" "), (result ? size >= 36 : marked.pointSize >= 32) {
            font = marked.withSize(marked.pointSize * 0.8)
            next = lines(rtl: false, column: width)
        }
        // Avoid leaving the last letter of a spelling on a line by itself.
        // Keep the chosen type size and only accept a fit with the same line count.
        if size >= 36, next.lines.count > 1, !word.contains(" "),
           let last = next.lines.last, last.utf16Range.count <= 2 {
            let total = next.lines.reduce(0.0) { $0 + $1.visibleWidth }
            let column = ceil(total / CGFloat(next.lines.count) + font.pointSize * 0.5)
            if column < width {
                let balanced = lines(rtl: false, column: column)
                if balanced.lines.count == next.lines.count { next = balanced }
            }
        }
        if style.traits.rtl, next.lines.count > 1 { next = lines(rtl: true, column: next.proposedWidth) }
        layout = next
        setNeedsDisplay()
        return next.size
    }

    @objc private func advance(_ link: CADisplayLink) {
        let time = min(1, (link.targetTimestamp - start.time) / Highlighter.seconds)
        let eased = 1 - (1 - time) * (1 - time)
        progress = start.progress + ((saved ? 1 : 0) - start.progress) * eased
        setNeedsDisplay()
        if time >= 1 { link.invalidate() }
    }

    override func draw(_ rect: CGRect) {
        guard let layout, let context = UIGraphicsGetCurrentContext() else { return }
        func draw(_ line: ProseLayout.LineInfo, _ ink: CGColor) {
            context.saveGState()
            context.textMatrix = .identity
            context.scaleBy(x: 1, y: -1)
            context.setFillColor(ink)
            context.textPosition = CGPoint(x: inset + line.originX, y: -line.baselineY)
            CTLineDraw(line.line, context)
            context.restoreGState()
        }
        if progress == 0 {
            for line in layout.lines { draw(line, style.ink) }
            return
        }
        var left = layout.lines.reduce(0) { $0 + $1.visibleWidth + 2 * bleed } * progress
        for line in layout.lines {
            let width = line.visibleWidth + 2 * bleed
            draw(line, style.ink)
            let stroke = CGRect(x: inset - bleed + line.originX, y: line.top,
                                width: min(max(left, 0), width), height: line.bottom - line.top)
            left -= width
            guard stroke.width > 0 else { continue }
            let path = Highlighter.path(in: stroke, width: stroke.width)
            context.setFillColor(UIColor.marker.cgColor)
            context.addPath(path)
            context.fillPath()
            // Ink stays black under the marker, in dark mode too.
            context.saveGState()
            context.addPath(path)
            context.clip()
            draw(line, UIColor.black.cgColor)
            context.restoreGState()
        }
    }
}
