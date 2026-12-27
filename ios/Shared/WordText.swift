import SwiftUI

/// Prose in which every word can be tapped to look it up.
struct WordText: View {
    var label = ""
    var text: String
    var faint = false
    var selected: Int?
    var open: (_ word: String, _ sentenceStart: Bool, _ index: Int) -> Void

    var body: some View {
        let words = Self.words(in: text)
        (label.isEmpty ? Text(linked(words)) : Text("\(Text(label).italic().foregroundStyle(Color.quiet))  \(Text(linked(words)))"))
            // Links take the tint, which is what keeps them from looking like links.
            .tint(faint ? Color.quiet : .primary)
            .foregroundStyle(faint ? Color.quiet : .primary)
            .environment(\.openURL, OpenURLAction { url in
                guard let n = Int(url.lastPathComponent), words.indices.contains(n) else { return .discarded }
                open(String(text[words[n]]), Self.startsSentence(words[n], in: text), n)
                return .handled
            })
            // One link per word would bury the sentence, so VoiceOver reads it
            // whole and offers the words as actions.
            .accessibilityRepresentation {
                Text(label.isEmpty ? text : "\(label). \(text)").accessibilityActions {
                    ForEach(Self.notable(words, in: text), id: \.self) { n in
                        let word = String(text[words[n]])
                        Button("Look up \(word)") { open(word, Self.startsSentence(words[n], in: text), n) }
                    }
                }
            }
    }

    private func linked(_ words: [Range<String.Index>]) -> AttributedString {
        var out = AttributedString()
        var end = text.startIndex
        for (n, word) in words.enumerated() {
            out += AttributedString(text[end..<word.lowerBound])
            var link = AttributedString(text[word])
            link.link = URL(string: "dictio:/\(n)")
            if n == selected { link.underlineStyle = .single }
            out += link
            end = word.upperBound
        }
        return out + AttributedString(text[end...])
    }

    nonisolated static func words(in text: String) -> [Range<String.Index>] {
        text.ranges(of: /[\p{L}\p{N}]+(?:['’\-][\p{L}\p{N}]+)*/)
    }

    nonisolated static func startsSentence(_ word: Range<String.Index>, in text: String) -> Bool {
        guard let before = text[..<word.lowerBound].last(where: { !$0.isWhitespace && !"“\"'(".contains($0) }) else { return true }
        return ".!?".contains(before)
    }

    nonisolated private static func notable(_ words: [Range<String.Index>], in text: String) -> [Int] {
        var seen = Set<String>()
        return Array(words.indices.filter {
            let word = text[words[$0]]
            return word.count > 4 && seen.insert(word.lowercased()).inserted
        }.prefix(12))
    }
}

/// A run of related words, each of which opens its entry.
struct RelatedWords: View {
    var title: String
    var words: [String]
    var open: (String) -> Void
    @State private var expanded = false

    private static let shown = 8

    var body: some View {
        let hidden = expanded ? 0 : max(0, words.count - Self.shown - 1)
        let visible = words.dropLast(hidden)
        Flow(spacing: 14) {
            Text(title).font(.subheadline).foregroundStyle(Color.quiet).padding(.vertical, 5).accessibilityHidden(true)
            ForEach(Array(visible), id: \.self) { word in
                Button(word) { open(word) }
                    .accessibilityLabel("\(title): \(word)")
            }
            if hidden > 0 {
                Button("+\(hidden)") { expanded = true }
                    .foregroundStyle(Color.quiet)
                    .accessibilityLabel("\(hidden) more")
            }
        }
        .buttonStyle(WordButton())
    }
}

private struct WordButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.leading)
            .padding(.vertical, 5)
            .contentShape(.rect.inset(by: -7))
            .opacity(configuration.isPressed ? 0.4 : 1)
    }
}

/// Lays views out like words on a line.
struct Flow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = frames(in: width, subviews)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(in: bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(in width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var at = CGPoint.zero
        var line: CGFloat = 0
        return subviews.map { view in
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if at.x > 0, at.x + size.width > width {
                at = CGPoint(x: 0, y: at.y + line)
                line = 0
            }
            defer {
                at.x += size.width + spacing
                line = max(line, size.height)
            }
            return CGRect(origin: at, size: size)
        }
    }
}
