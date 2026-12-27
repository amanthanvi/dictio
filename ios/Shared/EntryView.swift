import SwiftUI

/// The contents of an entry page, shared by the app and its action extension.
struct EntryView: View {
    @Environment(Library.self) private var library
    var page: Page
    /// Opens an exact headword. `stay` keeps a form such as "went" on its own page.
    var open: (_ word: String, _ stay: Bool) -> Void

    @State private var expanded: Set<String> = []
    @State private var missing: String?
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                ForEach(Array(entry.words.enumerated()), id: \.offset) { n, homograph in
                    section(homograph, number: entry.words.count > 1 ? n + 1 : nil)
                }
                thesaurus
                neighbours
                source
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
        }
        .overlay(alignment: .bottom) { missingNotice }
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
            Headword(word: page.word, size: 40, style: .largeTitle, saved: library.isSaved(page.word))
                .accessibilityAddTraits(.isHeader)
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

    @ViewBuilder
    private func section(_ homograph: Homograph, number: Int?) -> some View {
        // The page title already stands over the first.
        if let number, number > 1 {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(page.word).font(.headword(22, relativeTo: .title2))
                Text("\(number)").font(.footnote.weight(.semibold)).foregroundStyle(Color.quiet).baselineOffset(8)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 40)
        }
        ForEach(Array(homograph.parts.enumerated()), id: \.offset) { n, part in
            meanings(part, key: "\(number ?? 0).\(n)")
                .padding(.top, (number ?? 1) > 1 && n == 0 ? 12 : 28)
        }
        if !homograph.origin.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Origin").font(.headline).accessibilityAddTraits(.isHeader)
                Text(homograph.origin).font(.callout).foregroundStyle(Color.quiet).textSelection(.enabled)
            }
            .padding(.top, 28)
        }
    }

    private func meanings(_ part: Part, key: String) -> some View {
        let all = expanded.contains(key)
        let folded = part.senses.reduce(0) { $0 + $1.folded }
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(Text(part.pos).font(.headline))\(part.forms.isEmpty ? "" : "   ")\(Text(part.forms.joined(separator: ", ")).font(.subheadline).foregroundStyle(Color.quiet))")
                    .accessibilityAddTraits(.isHeader)
                if !part.ipa.isEmpty { PronunciationLine(ipa: part.ipa) }
            }
            senses(part.senses, all: all, depth: 0)
            if folded > 0 {
                Button {
                    if all { expanded.remove(key) } else { expanded.insert(key) }
                } label: {
                    HStack(spacing: 5) {
                        Text(all ? "Fewer meanings" : "\(folded) more \(folded == 1 ? "meaning" : "meanings")")
                        Image(systemName: all ? "chevron.up" : "chevron.down").imageScale(.small).accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.leading, 30)
            }
            ForEach(Array(part.groups.enumerated()), id: \.offset) { _, group in
                // Unlike the lists under a meaning, these cover the whole word.
                related(group).padding(.top, 4)
            }
        }
    }

    private func senses(_ list: [Sense], all: Bool, depth: Int) -> AnyView {
        // Type-erased because meanings nest: the function would otherwise
        // return a type that contains itself.
        AnyView(VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(list.filter { all || !$0.more }.enumerated()), id: \.offset) { n, sense in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(Self.mark(n, depth: depth))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Color.quiet)
                        .frame(minWidth: depth == 0 ? 30 : 24, alignment: .leading)
                    VStack(alignment: .leading, spacing: 6) {
                        meaning(sense)
                        if !sense.sub.isEmpty { senses(sense.sub, all: all, depth: depth + 1).padding(.top, 6) }
                    }
                }
            }
        })
    }

    @ViewBuilder
    private func meaning(_ sense: Sense) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            prose(sense.gloss, label: sense.label)
            ForEach(sense.examples, id: \.self) { example in
                prose(example, example: true)
            }
        }
        .contextMenu {
            Button("Copy meaning", systemImage: "doc.on.doc") { UIPasteboard.general.string = sense.gloss }
        }
        if !sense.similar.isEmpty { RelatedWords(title: "Similar", words: sense.similar) { tapped($0, false) } }
        if !sense.opposite.isEmpty { RelatedWords(title: "Opposite", words: sense.opposite) { tapped($0, false) } }
    }

    private static func mark(_ n: Int, depth: Int) -> String {
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        return depth % 2 == 0 ? "\(n + 1)" : String(letters[n % letters.count])
    }

    // MARK: Related words

    @ViewBuilder
    private var thesaurus: some View {
        if !entry.thesaurus.isEmpty {
            let all = expanded.contains("thesaurus")
            VStack(alignment: .leading, spacing: 18) {
                Text("Thesaurus").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                ForEach(Array(entry.thesaurus.prefix(all ? .max : 4).enumerated()), id: \.offset) { _, group in
                    related(group)
                }
                if entry.thesaurus.count > 4, !all {
                    Button { expanded.insert("thesaurus") } label: {
                        Text("\(entry.thesaurus.count - 4) more").font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 44)
        }
    }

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

    private func prose(_ text: String, label: String = "", example: Bool = false) -> some View {
        DefinitionText(label: label, text: text, example: example, preview: $preview, resolve: resolve) {
            open($0, false)
        }
    }

    private func resolve(_ text: String, _ sentenceStart: Bool) -> String? {
        missing = nil
        guard let word = Lexicon.shared.resolve(text, maybeStart: sentenceStart) else {
            missing = text
            AccessibilityNotification.Announcement("No entry for \(text)").post()
            return nil
        }
        return word == page.word ? nil : word
    }

    private func tapped(_ text: String, _ sentenceStart: Bool) {
        if let word = resolve(text, sentenceStart) { open(word, false) }
    }

    @ViewBuilder
    private var missingNotice: some View {
        if let missing {
            Text("No entry for “\(missing)”")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glassEffect()
                .padding(.bottom, 12)
                .transition(.opacity)
                .task(id: missing) {
                    try? await Task.sleep(for: .seconds(2.5))
                    if !Task.isCancelled { self.missing = nil }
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
