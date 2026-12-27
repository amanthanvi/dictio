import SwiftUI

/// Prose in which every word can be tapped to look it up.
struct WordText: View {
    var label = ""
    var text: String
    var faint = false
    var selected: Int?
    var open: (_ word: String, _ sentenceStart: Bool, _ index: Int) -> Void

    var body: some View {
        LinkedWordText(label: label, text: text, faint: faint, selected: selected, open: open)
            .equatable()
    }

    nonisolated static func words(in text: String) -> [Range<String.Index>] {
        // Most English prose is plain ASCII. Use the full grapheme-aware
        // expression for anything else, including curly quotes and accents.
        let bytes = text.utf8
        guard bytes.allSatisfy({ $0 < 128 }) else {
            return text.ranges(of: /[\p{L}\p{N}]+(?:['’\-][\p{L}\p{N}]+)*/)
        }
        func letterOrDigit(_ b: UInt8) -> Bool {
            switch b {
            case 48...57, 65...90, 97...122: true
            default: false
            }
        }
        var result: [Range<String.Index>] = []
        var start: String.Index?
        for i in bytes.indices {
            let byte = bytes[i]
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
}

private struct LinkedWordText: View, Equatable {
    let label: String
    let text: String
    let faint: Bool
    let selected: Int?
    let open: (_ word: String, _ sentenceStart: Bool, _ index: Int) -> Void

    private static let linkURLs: [URL] = (0..<64).compactMap { URL(string: "dictio:/\($0)") }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.label == rhs.label && lhs.text == rhs.text && lhs.faint == rhs.faint && lhs.selected == rhs.selected
    }

    var body: some View {
        let words = WordText.words(in: text)
        (label.isEmpty ? Text(linked(words)) : Text("\(Text(label).italic().foregroundStyle(Color.quiet))  \(Text(linked(words)))"))
            // Links take the tint, which is what keeps them from looking like links.
            .tint(faint ? Color.quiet : .primary)
            .foregroundStyle(faint ? Color.quiet : .primary)
            .environment(\.openURL, OpenURLAction { url in
                guard let n = Int(url.lastPathComponent), words.indices.contains(n) else { return .discarded }
                open(String(text[words[n]]), WordText.startsSentence(words[n], in: text), n)
                return .handled
            })
            // One link per word would bury the sentence, so VoiceOver reads it
            // whole and offers the words as actions.
            .accessibilityRepresentation {
                Text(label.isEmpty ? text : "\(label). \(text)").accessibilityActions {
                    ForEach(WordText.notable(words, in: text), id: \.self) { n in
                        let word = String(text[words[n]])
                        Button("Look up \(word)") { open(word, WordText.startsSentence(words[n], in: text), n) }
                    }
                }
            }
    }

    private func linked(_ words: [Range<String.Index>]) -> AttributedString {
        var out = AttributedString(text)
        let utf8 = text.utf8
        var attrPos = out.utf8.startIndex
        var strPos = utf8.startIndex
        var attrs = AttributeContainer()
        for (n, word) in words.enumerated() {
            if word.lowerBound > strPos {
                attrPos = out.utf8.index(attrPos, offsetBy: utf8.distance(from: strPos, to: word.lowerBound))
            }
            let attrEnd = out.utf8.index(attrPos, offsetBy: utf8.distance(from: word.lowerBound, to: word.upperBound))
            attrs.link = n < Self.linkURLs.count ? Self.linkURLs[n] : URL(string: "dictio:/\(n)")
            if n == selected {
                attrs.underlineStyle = .single
                out[attrPos..<attrEnd].setAttributes(attrs)
                attrs.underlineStyle = nil
            } else {
                out[attrPos..<attrEnd].setAttributes(attrs)
            }
            attrPos = attrEnd
            strPos = word.upperBound
        }
        return out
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

    struct Cache {
        var width: CGFloat?
        var frames: [CGRect] = []
        var size: CGSize = .zero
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
           width <= cachedWidth
        {
            return (cache.frames, cache.size)
        }
        var at = CGPoint.zero
        var line: CGFloat = 0
        var maxX: CGFloat = 0
        var maxY: CGFloat = 0
        var frames: [CGRect] = []
        frames.reserveCapacity(subviews.count)
        let proposal = ProposedViewSize(width: width, height: nil)
        for view in subviews {
            let size = view.sizeThatFits(proposal)
            if at.x > 0, at.x + size.width > width {
                at = CGPoint(x: 0, y: at.y + line)
                line = 0
            }
            let frame = CGRect(origin: at, size: size)
            frames.append(frame)
            maxX = max(maxX, frame.maxX)
            maxY = max(maxY, frame.maxY)
            at.x += size.width + spacing
            line = max(line, size.height)
        }
        let total = CGSize(width: maxX, height: maxY)
        cache = Cache(width: width, frames: frames, size: total)
        return (frames, total)
    }
}
