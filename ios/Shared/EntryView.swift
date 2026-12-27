import Observation
import SwiftUI

/// The contents of an entry page, shared by the app and its action extension.
struct EntryView: View {
    var page: Page
    var headingVisibility: ((Bool) -> Void)?
    /// Opens an exact headword. `stay` keeps a form such as "went" on its own page.
    var open: (_ word: String, _ stay: Bool) -> Void

    @State private var expanded: Set<String> = []
    @State private var notice = Notice()
    @State private var preview: InlineDefinition?

    private var entry: Entry { page.entry }

    var body: some View {
        ScrollViewReader { scroll in
            article
                .onChange(of: preview) {
                    // With no anchor SwiftUI scrolls only enough to reveal the tray.
                    if let preview, !preview.collapsed { scroll.scrollTo(preview.source) }
                }
        }
    }

    private var article: some View {
        let blocks = Self.blocks(for: entry, expanded: expanded)
        let opening = blocks.prefix(Self.openingCount(in: blocks))
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // Keep the opening passage together when Dynamic Type changes
                // the viewport. Later meanings only need layout as we scroll.
                VStack(alignment: .leading, spacing: 0) {
                    header
                    ForEach(opening) { block in blockView(block) }
                }
                ForEach(blocks.dropFirst(opening.count)) { block in
                    blockView(block)
                }
                neighbours
                source
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
        }
        .overlay(alignment: .bottom) { MissingNotice(notice: notice) }
    }

    // Keep about a screenful together. A short sense may be a single line,
    // while others have multiple examples and two rows of related words.
    private static func openingCount(in blocks: [Block]) -> Int {
        var passages = 0
        for (index, block) in blocks.prefix(10).enumerated() {
            if case .sense(let row) = block.kind {
                passages += 1 + row.sense.examples.count
                if !row.sense.similar.isEmpty { passages += 1 }
                if !row.sense.opposite.isEmpty { passages += 1 }
            } else { passages += 1 }
            if passages >= 12 { return index + 1 }
        }
        return min(10, blocks.count)
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block.kind {
        case .homographHeader(let number):
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(page.word).font(.headword(22, relativeTo: .title2))
                Text("\(number)").font(.footnote.weight(.semibold)).foregroundStyle(Color.quiet).baselineOffset(8)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 40)

        case .partHeader(let part, let topPadding):
            VStack(alignment: .leading, spacing: 4) {
                Text("\(Text(part.pos).font(.headline))\(part.forms.isEmpty ? "" : "   ")\(Text(part.forms.joined(separator: ", ")).font(.subheadline).foregroundStyle(Color.quiet))")
                    .accessibilityAddTraits(.isHeader)
                if !part.ipa.isEmpty { PronunciationLine(ipa: part.ipa) }
            }
            .padding(.top, topPadding)

        case .sense(let row):
            senseView(row)
                .padding(.leading, row.depth == 0 ? 0 : 30 + CGFloat(row.depth - 1) * 24)
                .padding(.top, row.topPadding)

        case .moreMeanings(let key, let folded, let isExpanded):
            Button {
                if isExpanded { expanded.remove(key) } else { expanded.insert(key) }
            } label: {
                HStack(spacing: 5) {
                    Text(isExpanded ? "Fewer meanings" : "\(folded) more \(folded == 1 ? "meaning" : "meanings")")
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down").imageScale(.small).accessibilityHidden(true)
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.leading, 30)
            .padding(.top, 14)

        case .relatedGroup(let group):
            related(group).padding(.top, 18)

        case .origin(let text):
            VStack(alignment: .leading, spacing: 6) {
                Text("Origin").font(.headline).accessibilityAddTraits(.isHeader)
                Text(text).font(.callout).foregroundStyle(Color.quiet).textSelection(.enabled)
            }
            .padding(.top, 28)

        case .thesaurusHeader:
            Text("Thesaurus").font(.title3.bold()).accessibilityAddTraits(.isHeader).padding(.top, 44)

        case .moreThesaurus(let remaining):
            Button { expanded.insert("thesaurus") } label: {
                Text("\(remaining) more").font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.top, 18)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let via = page.via {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(Text(via.word).bold()): \(via.see.first?.text ?? "")")
                    ForEach(via.see.dropFirst(), id: \.self) { link in
                        jump("Also \(link.text)", to: link.word)
                    }
                    if via.own {
                        jump("Other meanings of \(via.word)", to: via.word, stay: true)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(Color.quiet)
            }
            SavedHeadword(word: page.word)
                .accessibilityAddTraits(.isHeader)
                .onScrollVisibilityChange(threshold: 0.1) { visible in headingVisibility?(visible) }
            if !entry.ipa.isEmpty {
                PronunciationLine(ipa: entry.ipa)
            }
            if !page.lookalikes.isEmpty {
                RelatedWords(title: "See also", words: page.lookalikes) { open($0, false) }
            }
            ForEach(entry.also, id: \.self) { link in
                jump("Also \(link.text)", to: link.word).font(.subheadline).foregroundStyle(Color.quiet)
            }
        }
        .padding(.top, 8)
    }

    private func jump(_ title: String, to word: String, stay: Bool = false) -> some View {
        Button { open(word, stay) } label: {
            HStack(spacing: 4) {
                Text(title).multilineTextAlignment(.leading)
                Image(systemName: "chevron.forward").imageScale(.small).accessibilityHidden(true)
            }
            .frame(minHeight: 32)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: Meanings

    private func senseView(_ row: SenseRow) -> some View {
        let sense = row.sense
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(row.mark)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Color.quiet)
                .frame(minWidth: row.depth == 0 ? 30 : 24, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 6) {
                    prose(sense.gloss, senseID: row.id, exampleIndex: -1, label: sense.label)
                    ForEach(Array(sense.examples.enumerated()), id: \.offset) { offset, example in
                        prose(example, senseID: row.id, exampleIndex: offset, example: true)
                    }
                }
                .contextMenu {
                    Button("Copy meaning", systemImage: "doc.on.doc") { UIPasteboard.general.string = sense.gloss }
                }
                if !sense.similar.isEmpty { RelatedWords(title: "Similar", words: sense.similar) { tapped($0, false) } }
                if !sense.opposite.isEmpty { RelatedWords(title: "Opposite", words: sense.opposite) { tapped($0, false) } }
            }
        }
    }

    private static let letters = Array("abcdefghijklmnopqrstuvwxyz")

    private static func mark(_ n: Int, depth: Int) -> String {
        depth % 2 == 0 ? "\(n + 1)" : String(letters[n % letters.count])
    }

    private static func blocks(for entry: Entry, expanded: Set<String>) -> [Block] {
        var blocks: [Block] = []
        let homographCount = entry.words.count
        for (hIndex, homograph) in entry.words.enumerated() {
            let number = homographCount > 1 ? hIndex + 1 : nil
            if let number, number > 1 {
                blocks.append(Block(id: "h.\(hIndex)", kind: .homographHeader(number)))
            }
            for (pIndex, part) in homograph.parts.enumerated() {
                let key = "\(number ?? 0).\(pIndex)"
                let all = expanded.contains(key)
                let topPadding: CGFloat = (number ?? 1) > 1 && pIndex == 0 ? 12 : 28
                blocks.append(Block(id: "p.\(hIndex).\(pIndex)", kind: .partHeader(part, topPadding)))
                var previousDepth: Int?
                appendSenses(
                    part.senses,
                    all: all,
                    depth: 0,
                    parentID: "\(hIndex).\(pIndex)",
                    previousDepth: &previousDepth,
                    into: &blocks
                )
                let folded = part.senses.reduce(0) { $0 + $1.folded }
                if folded > 0 {
                    blocks.append(Block(id: "m.\(hIndex).\(pIndex)", kind: .moreMeanings(key: key, folded: folded, expanded: all)))
                }
                for (gIndex, group) in part.groups.enumerated() {
                    blocks.append(Block(id: "g.\(hIndex).\(pIndex).\(gIndex)", kind: .relatedGroup(group)))
                }
            }
            if !homograph.origin.isEmpty {
                blocks.append(Block(id: "o.\(hIndex)", kind: .origin(homograph.origin)))
            }
        }
        if !entry.thesaurus.isEmpty {
            let all = expanded.contains("thesaurus")
            blocks.append(Block(id: "th", kind: .thesaurusHeader))
            let shown = all ? entry.thesaurus.count : min(4, entry.thesaurus.count)
            for index in 0..<shown {
                blocks.append(Block(id: "t.\(index)", kind: .relatedGroup(entry.thesaurus[index])))
            }
            if entry.thesaurus.count > 4, !all {
                blocks.append(Block(id: "tm", kind: .moreThesaurus(remaining: entry.thesaurus.count - 4)))
            }
        }
        return blocks
    }

    private static func appendSenses(
        _ list: [Sense],
        all: Bool,
        depth: Int,
        parentID: String,
        previousDepth: inout Int?,
        into blocks: inout [Block]
    ) {
        var visibleIndex = 0
        for (sourceIndex, sense) in list.enumerated() {
            if !all && sense.more { continue }
            let id = "\(parentID).\(sourceIndex)"
            let topPadding: CGFloat = if let previousDepth, depth > previousDepth { 12 } else { 14 }
            let row = SenseRow(id: id, mark: mark(visibleIndex, depth: depth), depth: depth, topPadding: topPadding, sense: sense)
            blocks.append(Block(id: "s.\(id)", kind: .sense(row)))
            previousDepth = depth
            visibleIndex += 1
            if !sense.sub.isEmpty {
                appendSenses(sense.sub, all: all, depth: depth + 1, parentID: id, previousDepth: &previousDepth, into: &blocks)
            }
        }
    }

    // MARK: Related words

    private func related(_ group: Related) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !group.gloss.isEmpty {
                (group.pos.isEmpty ? Text(group.gloss) : Text("\(Text(group.pos).foregroundStyle(Color.quiet))  \(group.gloss)")).font(.callout)
            }
            let general = group.gloss.isEmpty
            if !group.similar.isEmpty { RelatedWords(title: general ? "Also similar" : "Similar", words: group.similar) { tapped($0, false) } }
            if !group.opposite.isEmpty { RelatedWords(title: general ? "Also opposite" : "Opposite", words: group.opposite) { tapped($0, false) } }
        }
    }

    @ViewBuilder
    private var neighbours: some View {
        if !page.before.isEmpty || !page.after.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Nearby words").font(.title3.bold()).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
                ForEach(page.before + [page.word] + page.after, id: \.self) { word in
                    if word == page.word {
                        Text(word).fontWeight(.bold).frame(minHeight: 44).accessibilityHidden(true)
                    } else {
                        Button { open(word, false) } label: {
                            Text(word).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.top, 44)
        }
    }

    private var source: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let url = page.wiktionary {
                Text("From the [Wiktionary entry for “\(page.word)”](\(url.absoluteString)) and its contributors, abridged. [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).")
            }
            if !entry.thesaurus.isEmpty {
                Text("Thesaurus from [Open English WordNet](https://en-word.net). [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).")
            }
        }
        .font(.footnote)
        .foregroundStyle(Color.quiet)
        // Links are told apart by weight, as there is no accent colour.
        .tint(.primary)
        .padding(.top, 36)
        .padding(.bottom, 32)
    }

    // MARK: Tapping a word

    private func prose(_ text: String, senseID: String, exampleIndex: Int, label: String = "", example: Bool = false) -> some View {
        let id = ProseID(sense: senseID, example: exampleIndex)
        return DefinitionText(
            id: id,
            pageWord: page.word,
            label: label,
            text: text,
            example: example,
            activePreview: preview?.source == id ? preview : nil,
            onTap: tapWord,
            onToggleCollapse: { preview?.collapsed.toggle() },
            onDismiss: { preview = nil },
            onOpen: { open($0, false) }
        )
        .equatable()
    }

    private func tapWord(_ source: ProseID, _ text: String, _ sentenceStart: Bool, _ index: Int) {
        if preview?.source == source, preview?.index == index {
            preview = nil
            return
        }
        // Only fetch the small index record. The full page, including its
        // thesaurus, is decoded only when the reader opens the headword.
        guard let word = resolve(text, sentenceStart), let hit = Lexicon.shared.rows([word]).first else { return }
        preview = InlineDefinition(source: source, index: index, hit: hit)
        AccessibilityNotification.Announcement("\(hit.word). \(hit.gloss)").post()
    }

    private func resolve(_ text: String, _ sentenceStart: Bool) -> String? {
        if notice.word != nil { notice.word = nil }
        guard let word = Lexicon.shared.resolve(text, maybeStart: sentenceStart) else {
            notice.word = text
            AccessibilityNotification.Announcement("No entry for \(text)").post()
            return nil
        }
        return word == page.word ? nil : word
    }

    private func tapped(_ text: String, _ sentenceStart: Bool) {
        if let word = resolve(text, sentenceStart) { open(word, false) }
    }
}

private struct Block: Identifiable {
    enum Kind {
        case homographHeader(Int)
        case partHeader(Part, CGFloat)
        case sense(SenseRow)
        case moreMeanings(key: String, folded: Int, expanded: Bool)
        case relatedGroup(Related)
        case origin(String)
        case thesaurusHeader
        case moreThesaurus(remaining: Int)
    }

    let id: String
    let kind: Kind
}

private struct SenseRow {
    let id: String
    let mark: String
    let depth: Int
    let topPadding: CGFloat
    let sense: Sense
}

@MainActor @Observable
private final class Notice {
    var word: String?
}

private struct SavedHeadword: View {
    @Environment(Library.self) private var library
    let word: String

    var body: some View {
        Headword(word: word, size: 40, style: .largeTitle, saved: library.isSaved(word))
    }
}

private struct MissingNotice: View {
    let notice: Notice

    var body: some View {
        if let missing = notice.word {
            Text("No entry for “\(missing)”")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glassEffect()
                .padding(.bottom, 12)
                .transition(.opacity)
                .task(id: missing) {
                    try? await Task.sleep(for: .seconds(2.5))
                    if !Task.isCancelled { notice.word = nil }
                }
        }
    }
}

struct PronunciationLine: View {
    var ipa: [Pronunciation]

    var body: some View {
        Flow(spacing: 14) {
            ForEach(ipa, id: \.self) { p in
                if p.region.isEmpty { Text(p.text) } else { Text("\(Text(p.region).font(.footnote)) \(p.text)") }
            }
        }
        .foregroundStyle(Color.quiet)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pronunciation")
        .accessibilityValue(Text(ipa.map(\.text).joined(separator: ", ")).speechSpellsOutCharacters(false))
    }
}

extension Page {
    var wiktionary: URL? { Self.wiktionary(word) }

    static func wiktionary(_ word: String) -> URL? {
        var url = URLComponents(string: "https://en.wiktionary.org")
        url?.path = "/wiki/" + word.replacingOccurrences(of: " ", with: "_")
        url?.fragment = "English"
        return url?.url
    }

    /// Everyday meanings as plain text, for sharing.
    var plainText: String {
        var lines = [word]
        for part in entry.words.flatMap(\.parts) {
            lines.append("\n" + part.pos)
            for (n, sense) in part.senses.filter({ !$0.more }).enumerated() {
                lines.append("\(n + 1). \(sense.label.isEmpty ? "" : "(\(sense.label)) ")\(sense.gloss)")
                lines += sense.sub.filter { !$0.more }.map { "   \($0.gloss)" }
            }
        }
        return (lines + ["\nWiktionary, CC BY-SA 4.0", wiktionary?.absoluteString ?? ""]).joined(separator: "\n")
    }
}
