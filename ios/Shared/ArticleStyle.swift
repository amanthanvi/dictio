import CoreText
import SwiftUI
import UIKit

/// Places its own content for a column and reports the space it used.
@MainActor protocol ArticleFitting: UIView {
    func fit(_ width: CGFloat) -> CGSize
}

extension ProseTextView: ArticleFitting {
    func fit(_ width: CGFloat) -> CGSize { measure(width: width) }
}

extension RelatedWordsView: ArticleFitting {
    func fit(_ width: CGFloat) -> CGSize { measure(width: width) }
}

extension UILabel: ArticleFitting {
    func fit(_ width: CGFloat) -> CGSize { sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)) }
}

extension UITextView: ArticleFitting {
    func fit(_ width: CGFloat) -> CGSize {
        CGSize(width: width, height: sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }
}

/// Fonts and inks for one set of traits, resolved as they are first needed.
@MainActor
final class ArticleStyle {
    struct Traits: Equatable {
        let fonts: Font.Context
        let typeSize: DynamicTypeSize
        let rtl: Bool
        let dark: Bool
        let highContrast: Bool
        let displayScale: CGFloat

        init(_ environment: EnvironmentValues) {
            fonts = environment.fontResolutionContext
            typeSize = environment.dynamicTypeSize
            rtl = environment.layoutDirection == .rightToLeft
            dark = environment.colorScheme == .dark
            highContrast = environment.colorSchemeContrast == .increased
            displayScale = max(1, environment.displayScale)
        }
    }

    var traits: Traits
    private(set) lazy var body = font(.body)
    private(set) lazy var number = font(.subheadline.monospacedDigit().weight(.bold))
    private(set) lazy var letter = font(.subheadline.monospacedDigit().weight(.medium))
    private(set) lazy var example = font(.callout.italic())
    private(set) lazy var usage = font(.subheadline.italic())
    private(set) lazy var callout = font(.callout)
    private(set) lazy var note = font(.subheadline)
    private(set) lazy var medium = font(.subheadline.weight(.medium))
    private(set) lazy var strong = font(.subheadline.weight(.semibold))
    var ink: CGColor { ColorTraits.ink(dark: traits.dark, highContrast: traits.highContrast).primary }

    init(_ traits: Traits) { self.traits = traits }

    func font(_ font: Font) -> UIFont { font.resolve(in: traits.fonts).ctFont as UIFont }

    func run(_ text: String, _ font: UIFont, _ color: UIColor) -> NSMutableAttributedString {
        NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    }

    func label(_ text: NSAttributedString, header: Bool = false) -> UILabel {
        let label = UILabel()
        label.attributedText = text
        if header {
            label.accessibilityLabel = text.string
            label.accessibilityTraits = [.staticText, .header]
        }
        return finish(label)
    }

    func definition(_ gloss: String, _ font: UIFont) -> UILabel {
        let text = run(gloss, font, .label)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        return label(text)
    }

    /// For text that changes with a fold.
    func label(font: UIFont, color: UIColor) -> UILabel {
        let label = UILabel()
        label.font = font
        label.textColor = color
        return finish(label)
    }

    private func finish(_ label: UILabel) -> UILabel {
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = traits.rtl ? .right : .left
        return label
    }

    func image(_ name: String, _ font: UIFont, scale: UIImage.SymbolScale = .small) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: font, scale: scale))
    }

    func symbol(_ name: String, _ font: UIFont, _ color: UIColor = .label, scale: UIImage.SymbolScale = .small) -> UIImageView {
        let view = UIImageView(image: image(name, font, scale: scale))
        view.contentMode = .center
        view.tintColor = color
        view.semanticContentAttribute = traits.rtl ? .forceRightToLeft : .forceLeftToRight
        return view
    }

    func pixel(_ value: CGFloat) -> CGFloat {
        (value * traits.displayScale).rounded() / traits.displayScale
    }

    /// Mirror leading positions and keep baselines on physical pixels.
    func place(_ view: UIView, _ rect: CGRect, in width: CGFloat) {
        let x = traits.rtl ? width - rect.maxX : rect.minX
        view.frame = view.frame(forAlignmentRect: CGRect(origin: CGPoint(x: pixel(x), y: pixel(rect.minY)), size: rect.size))
    }
}

extension UIColor {
    static let quiet = UIColor(Color.quiet)
}

/// A plain text button at least 44 points tall, with an optional symbol.
final class ArticleButton: UIButton, ArticleFitting {
    private let content: any ArticleFitting
    private let icon: UIImageView?
    private let detail: UILabel?
    private let gap: CGFloat
    private let fills: Bool
    private let style: ArticleStyle

    init(
        _ content: any ArticleFitting, icon: UIImageView? = nil, detail: UILabel? = nil, gap: CGFloat = 4, fills: Bool = false,
        _ style: ArticleStyle, action: @escaping () -> Void
    ) {
        self.content = content
        self.icon = icon
        self.detail = detail
        self.gap = gap
        self.fills = fills
        self.style = style
        super.init(frame: .zero)
        addSubview(content)
        content.isUserInteractionEnabled = false
        icon.map(addSubview)
        detail.map(addSubview)
        addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.4 : 1 } }

    override var accessibilityValue: String? {
        get {
            guard let detail, !detail.isHidden, let text = detail.text else { return content.accessibilityValue }
            return [text, content.accessibilityValue].compactMap { $0 }.joined(separator: ", ")
        }
        set {}
    }

    func fit(_ width: CGFloat) -> CGSize {
        let mark = icon?.intrinsicContentSize ?? .zero
        let extra = icon == nil ? 0 : mark.width + gap
        let text = content.fit(max(1, width - extra))
        let used = text.width + extra
        var height = text.height
        var subtitle = CGRect.zero
        if let detail, !detail.isHidden {
            let size = detail.fit(width)
            if used + 8 + size.width <= width, let word = content as? HeadwordView, word.singleLine {
                subtitle = CGRect(origin: CGPoint(x: used + 8, y: max(0, word.firstBaseline - detail.font.ascender)), size: size)
            } else {
                subtitle = CGRect(origin: CGPoint(x: 0, y: height + 2), size: size)
            }
            height = max(height, subtitle.maxY)
        }
        let size = CGSize(width: fills ? width : min(width, used), height: max(44, height + (detail == nil ? 0 : 12)))
        let y = (size.height - height) / 2
        style.place(content, CGRect(origin: CGPoint(x: 0, y: y), size: text), in: size.width)
        if let detail, !detail.isHidden { style.place(detail, subtitle.offsetBy(dx: 0, dy: y), in: size.width) }
        if let icon {
            let end = (content as? HeadwordView)?.lastLineEnd ?? CGPoint(x: text.width, y: text.height / 2)
            style.place(icon, CGRect(origin: CGPoint(x: end.x + gap, y: y + end.y - mark.height / 2), size: mark), in: size.width)
        }
        return size
    }
}
