import SwiftUI

extension Color {
    /// Yellow always means a saved word. Nothing else uses it.
    static let marker = Color(red: 1, green: 0.84, blue: 0.04)

    /// For labels and examples. The system's secondary grey is only 3.4:1 on
    /// white, which is too faint for text that people are here to read.
    static let quiet = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.66, alpha: 1) : UIColor(white: 0.36, alpha: 1)
    })
}

extension Font {
    /// Headwords use a face drawn to keep similar letters apart.
    static func headword(_ size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
        .custom("AtkinsonHyperlegibleNext-ExtraBold", size: size, relativeTo: style)
    }
}

/// Draws a highlighter stroke across text, line by line, up to `progress`.
private struct MarkerStroke: TextRenderer, Animatable {
    var progress: Double
    var bleed: CGFloat

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var displayPadding: EdgeInsets { EdgeInsets(top: 0, leading: bleed, bottom: 0, trailing: bleed) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        guard progress > 0 else {
            for line in layout { context.draw(line) }
            return
        }
        let lines = layout.map { ($0, $0.typographicBounds.rect.insetBy(dx: -bleed, dy: 0)) }
        var ink = lines.reduce(0) { $0 + $1.1.width } * progress
        for (line, bounds) in lines {
            context.draw(line)
            let width = min(max(ink, 0), bounds.width)
            ink -= bounds.width
            guard width > 0 else { continue }
            let stroke = CGRect(x: bounds.minX, y: bounds.minY, width: width, height: bounds.height)
            var covered = context
            covered.fill(Path(roundedRect: stroke, cornerRadius: bleed * 0.75), with: .color(.marker))
            // Ink stays black under the marker, in dark mode too.
            covered.clip(to: Path(stroke))
            covered.addFilter(.colorMultiply(.black))
            covered.draw(line)
        }
    }
}

/// A headword, highlighted when it is saved.
struct Headword: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var word: String
    var size: CGFloat
    var style: Font.TextStyle
    var saved: Bool

    var body: some View {
        Text(word)
            .font(.headword(size, relativeTo: style))
            .textRenderer(MarkerStroke(progress: saved ? 1 : 0, bleed: size / 9))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: saved)
            .accessibilityValue(saved ? "Saved" : "")
    }
}
