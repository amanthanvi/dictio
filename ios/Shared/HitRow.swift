import SwiftUI
import UIKit

/// The surrounding SwiftUI button owns the hit target, menu and selection.
struct HitRow: View, Equatable {
    let hit: Hit
    let first: Bool
    var saved: Bool
    var selected = false
    var recovery = false

    var body: some View {
        Ink(row: self)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityValue(saved ? "Saved" : "")
    }

    private var label: String {
        var text = hit.word
        if !hit.pos.isEmpty { text += ", \(hit.pos)" }
        if first, let ipa = hit.ipa, !ipa.isEmpty { text += ", \(ipa)" }
        if !hit.gloss.isEmpty { text += ", \(hit.gloss)" }
        return text
    }

    private struct Ink: UIViewRepresentable {
        let row: HitRow

        func makeUIView(context: Context) -> HitView {
            let view = HitView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            return view
        }

        func updateUIView(_ view: HitView, context: Context) {
            view.show(row, in: context.environment)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: HitView, context: Context) -> CGSize? {
            guard let width = proposal.width, width.isFinite else { return nil }
            // SwiftUI can probe another width without changing the final bounds.
            if uiView.bounds.width != width { uiView.setNeedsLayout() }
            return uiView.fit(width)
        }
    }
}

private final class HitView: UIView {
    private var row: HitRow?
    private var style: ArticleStyle?
    private var word: HeadwordView?
    private var arrow: UIImageView?
    private var part: UILabel?
    private var ipa: UILabel?
    private var gloss: UILabel?
    private var fitted = CGSize.zero

    func show(_ next: HitRow, in environment: EnvironmentValues) {
        func updateWord() {
            word?.alpha = environment.isEnabled ? 1 : 0.55
            word?.reduceMotion = !next.first || environment.accessibilityReduceMotion
            word?.saved = next.saved
        }
        let traits = ArticleStyle.Traits(environment)
        if style?.traits == traits {
            // Saving changes only the stroke. Keep the mounted word for its animation.
            row?.saved = next.saved
            if row == next {
                updateWord()
                return
            }
        }
        subviews.forEach { $0.removeFromSuperview() }
        row = next
        let style = ArticleStyle(traits)
        self.style = style
        let first = next.first
        let secondary: UIColor = next.selected ? .label : .quiet
        let hit = next.hit

        func label(_ text: String, _ font: UIFont, _ color: UIColor) -> UILabel {
            let label = style.label(font: font, color: color)
            label.text = text
            return label
        }
        word = HeadwordView(hit.word, first ? 36 : 18, first ? .largeTitle : .body, style, result: true)
        // A word already in Saved appears fully marked on its first frame.
        updateWord()
        if first {
            let font = style.strong.withSize(min(22, style.strong.pointSize))
            arrow = style.symbol("chevron.forward", font, .quiet, scale: .default)
        } else {
            arrow = nil
        }
        let font = first ? style.medium : next.recovery ? style.font(.footnote) : style.note
        part = hit.pos.isEmpty ? nil : label(hit.pos, font, first ? .label : secondary)
        if next.recovery, !traits.typeSize.isAccessibilitySize { part?.numberOfLines = 1 }
        ipa = first ? hit.ipa.map { label($0, style.note, .quiet) } : nil
        if first {
            gloss = style.definition(hit.gloss, style.body)
        } else {
            gloss = next.recovery && hit.gloss.isEmpty ? nil : label(hit.gloss, style.note, secondary)
            if !traits.typeSize.isAccessibilitySize { gloss?.numberOfLines = 2 }
        }
        let views: [UIView?] = [word, arrow, part, ipa, gloss]
        for case let view? in views { addSubview(view) }
        fitted = .zero
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width > 0 { _ = fit(bounds.width) }
    }

    func fit(_ width: CGFloat) -> CGSize {
        guard width > 0, let row, let style, let word else { return .zero }
        if fitted.width == width { return fitted }
        let edge: CGFloat = row.first || row.recovery ? 0 : 1
        let column = max(1, width - (row.first ? 48 : 0))
        var y = edge

        func place(_ view: UIView, _ size: CGSize, x: CGFloat = 0, dy: CGFloat = 0) {
            style.place(view, CGRect(origin: CGPoint(x: x, y: y + dy), size: size), in: width)
        }
        func line(_ label: UILabel, _ available: CGFloat) {
            var size = label.fit(available)
            size.width = min(size.width, available)
            place(label, size)
            y += size.height
        }
        // Two single lines share a baseline. Otherwise each gets the full column.
        func pair(_ view: UIView, _ size: CGSize, _ baseline: CGFloat, _ single: Bool, _ detail: UILabel?) {
            let gap: CGFloat = row.recovery ? 8 : 10
            if let detail, single, size.width + gap + detail.intrinsicContentSize.width <= width {
                let other = detail.intrinsicContentSize
                let drop = baseline - detail.font.ascender
                place(view, size, dy: max(0, -drop))
                place(detail, other, x: size.width + gap, dy: max(0, drop))
                y += max(size.height + max(0, -drop), other.height + max(0, drop))
            } else {
                place(view, size)
                y += size.height
                if let detail {
                    y += 2
                    line(detail, width)
                }
            }
        }
        if let arrow {
            let icon = arrow.intrinsicContentSize
            let size = word.fit(max(1, column - 8 - icon.width))
            let height = max(size.height, icon.height)
            place(word, size, dy: (height - size.height) / 2)
            let end = word.lastLineEnd ?? CGPoint(x: size.width, y: height / 2)
            place(arrow, icon, x: end.x + 8, dy: end.y - icon.height / 2)
            y += height
            if let part {
                y += 6
                let ideal = part.intrinsicContentSize
                let single = ideal.width <= width
                pair(part, single ? ideal : part.fit(width), part.font.ascender, single, ipa)
            } else if let ipa {
                y += 6
                line(ipa, width)
            }
        } else {
            let size = word.fit(width)
            pair(word, size, word.firstBaseline, word.singleLine, part)
        }
        if let gloss {
            y += row.first ? 9 : 3
            line(gloss, width)
        }
        fitted = CGSize(width: width, height: style.pixel(y + edge))
        return fitted
    }
}
