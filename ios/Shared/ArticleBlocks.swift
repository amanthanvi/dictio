import CoreText
import SwiftUI
import UIKit

extension ArticleView {
    func make(_ item: Item, reusing prose: [ProseTextView] = []) -> ArticleBlock {
        let block = ArticleBlock(id: item.id, article: self)
        switch item {
        case .heading: heading(block)
        case .neighbours: neighbours(block)
        case .source: source(block)
        case .block(let planned):
            switch planned.kind {
            case .homographHeader(let number): homograph(block, number)
            case .partHeader(let part, let top): partHeader(block, part, top: min(20, top))
            case .sense(let item, let fold): sense(block, item, fold, reusing: prose)
            case .moreMeanings(let fold, let folded): moreMeanings(block, fold, folded)
            case .relatedGroup(let group): relatedGroup(block, group)
            case .origin(let text): origin(block, text)
            case .thesaurusHeader: thesaurusHeader(block)
            case .moreThesaurus(let fold, let remaining): moreThesaurus(block, fold, remaining)
            }
        }
        block.update()
        return block
    }
}

private extension ArticleView {
    func heading(_ block: ArticleBlock) {
        let page = plan.page
        var rows: [ArticleBlock.Row] = []
        if let via = page.via {
            let text = style.run(via.word, style.font(.subheadline.bold()), .quiet)
            text.append(style.run(": \(via.see.first?.text ?? "")", style.note, .quiet))
            rows.append(.init(view: style.label(text)))
        }
        let headword = HeadwordView(page.word, 44, .largeTitle, style)
        headword.accessibilityTraits = [.staticText, .header]
        rows.append(.init(view: headword, gap: rows.isEmpty ? 0 : 4, trailing: showsIndex ? 56 : 0, least: showsIndex ? 48 : 0))
        if !page.entry.ipa.isEmpty { rows.append(.init(view: pronunciation(page.entry.ipa), gap: 4)) }
        if let via = page.via {
            rows += via.see.dropFirst().map { .init(view: jump("Also \($0.text)", to: $0.word), gap: 4) }
            if via.own { rows.append(.init(view: jump("Other meanings of \(via.word)", to: via.word, stay: true), gap: 4)) }
        }
        if !page.lookalikes.isEmpty {
            let similar = related("See also", page.lookalikes, in: block, underMeaning: true) { [state] in state.openExact($0) }
            rows.append(.init(view: similar, gap: 4))
        }
        rows += page.entry.also.map { .init(view: jump("Also \($0.text)", to: $0.word), gap: 4) }
        block.top = 8
        block.headword = headword
        block.index = showsIndex ? index() : nil
        block.updates.append { [library] in headword.saved = library.isSaved(page.libraryWord) }
        block.show(rows)
    }

    func homograph(_ block: ArticleBlock, _ number: Int) {
        let word = plan.page.word
        let text = style.run(word, style.font(.headword(22, relativeTo: .title2)), .label)
        text.addAttribute(.kern, value: 3, range: NSRange(location: max(0, text.length - 1), length: min(1, text.length)))
        let raised = style.run("\(number)", style.font(.footnote.weight(.semibold)), .quiet)
        raised.addAttribute(.baselineOffset, value: 8, range: NSRange(location: 0, length: raised.length))
        text.append(raised)
        let label = style.label(text, header: true)
        label.accessibilityLabel = "\(word), \(number)"
        block.top = 40
        block.show([.init(view: label)])
    }

    func partHeader(_ block: ArticleBlock, _ part: Part, top: CGFloat) {
        let text = style.run(part.pos, style.font(.headline.bold()), .label)
        if !part.forms.isEmpty {
            text.append(style.run("   \(part.forms.joined(separator: ", "))", style.note, .quiet))
        }
        var rows: [ArticleBlock.Row] = [.init(view: divider()), .init(view: style.label(text, header: true), gap: 12)]
        if !part.ipa.isEmpty { rows.append(.init(view: pronunciation(part.ipa), gap: 4)) }
        block.top = top
        block.show(rows)
    }

    func sense(_ block: ArticleBlock, _ item: SenseItem, _ fold: FoldState?, reusing prose: [ProseTextView]) {
        let sense = item.sense
        let sub = item.depth > 0
        let mark = style.label(font: sub ? style.letter : style.number, color: sub ? .quiet : .label)
        mark.isAccessibilityElement = false
        block.mark = .init(
            label: mark, indent: sub ? 24 + CGFloat(min(item.depth - 1, 2)) * 18 : 0, gutter: sub ? 24 : 30,
            baseline: ceil(CTFontGetAscent(style.body as CTFont))
        )
        let copy = ProseCopyAction(title: "Copy meaning", text: sense.gloss, announcement: "Copied meaning")
        let passages = ([sense.gloss] + sense.examples).enumerated().map { [plan] n, text in
            let view = prose.indices.contains(n) ? prose[n] : ProseTextView()
            let id = ProseID(sense: item.id, example: n - 1)
            return (view: view, id: id, text: text, slot: plan.preview.slot(for: id), bar: n == 0 ? nil : ArticleRule(.separator, 2))
        }
        // Skipped passages need their text metrics, but never present a menu.
        block.onMount = {
            for (view, id, text, _, _) in passages {
                view.copyActions = id.example < 0 ? [copy]
                    : [ProseCopyAction(title: "Copy example", text: text, announcement: "Copied example"), copy]
            }
        }
        let groups = [("Similar", sense.similar), ("Opposite", sense.opposite)].filter { !$0.1.isEmpty }.map {
            ArticleBlock.Row(view: related($0.0, $0.1, in: block, underMeaning: true) { [state] in state.tappedRelated($0) }, gap: 6)
        }
        block.updates.append { [unowned block, plan, state, library, style] in
            let expanded = fold?.isExpanded == true
            mark.text = expanded ? item.expandedMark : item.collapsedMark
            block.top = expanded ? item.expandedTopPadding : item.collapsedTopPadding
            var rows: [ArticleBlock.Row] = []
            var open: InlineTray?
            for (view, id, text, slot, bar) in passages {
                let example = bar != nil
                let label = example ? "" : sense.label
                view.update(
                    label: label, text: text, faint: example, selected: slot.selectedIndex,
                    font: (example ? style.example : style.body) as CTFont, labelFont: label.isEmpty ? nil : style.usage as CTFont,
                    rtl: style.traits.rtl, dark: style.traits.dark, highContrast: style.traits.highContrast,
                    open: { state.tapWord(id, $0, $1, $2) }
                )
                if !example, let number = mark.text {
                    // Read a meaning with its number, in one stop.
                    view.accessibilityLabel = "\(number), \(label.isEmpty ? "" : "\(label). ")\(text)"
                }
                rows.append(.init(view: view, gap: example ? 6 : 0, inset: example ? 10 : 0, bar: bar))
                if let item = slot.item {
                    // Keep the tray while it folds, so VoiceOver stays on its button.
                    let current = block.tray.flatMap { $0.item.source == id && $0.item.hit == item.hit ? $0 : nil }
                    let tray = current ?? InlineTray(item, style, preview: plan.preview) { state.openExact(item.hit.word) }
                    tray.item = item
                    tray.headword.saved = library.isSaved(item.hit.word)
                    rows.append(.init(view: tray, gap: 8))
                    open = tray
                }
            }
            block.tray = open
            block.show(rows + groups)
        }
    }

    func moreMeanings(_ block: ArticleBlock, _ fold: FoldState, _ folded: Int) {
        let label = style.label(font: style.strong, color: .label)
        let icon = style.symbol("chevron.down", style.strong)
        let button = ArticleButton(label, icon: icon, gap: 5, style) { [state, id = block.id] in state.togglePart(fold, button: id) }
        block.updates.append { [style] in
            let title = fold.isExpanded ? "Fewer meanings" : "\(folded) more \(folded == 1 ? "meaning" : "meanings")"
            label.text = title
            button.accessibilityLabel = title
            icon.image = style.image(fold.isExpanded ? "chevron.up" : "chevron.down", style.strong)
        }
        block.top = 14
        block.show([.init(view: button, inset: 30)])
    }

    func relatedGroup(_ block: ArticleBlock, _ group: Related) {
        var rows: [ArticleBlock.Row] = []
        if !group.gloss.isEmpty {
            let text = style.run(group.pos.isEmpty ? "" : "\(group.pos)  ", style.callout, .quiet)
            text.append(style.run(group.gloss, style.callout, .label))
            let copy = ProseCopyAction(title: "Copy meaning", text: group.gloss, announcement: "Copied meaning")
            let gloss = CopyText([style.label(text)], [copy], style)
            gloss.accessibilityLabel = text.string
            rows.append(.init(view: gloss))
        }
        let also = group.gloss.isEmpty
        for (title, words) in [(also ? "Also similar" : "Similar", group.similar), (also ? "Also opposite" : "Opposite", group.opposite)]
        where !words.isEmpty {
            let view = related(title, words, in: block) { [state] in state.tappedRelated($0) }
            rows.append(.init(view: view, gap: rows.isEmpty ? 0 : 6))
        }
        block.top = 18
        block.show(rows)
    }

    func origin(_ block: ArticleBlock, _ text: String) {
        block.top = 28
        block.show([
            .init(view: divider()),
            .init(view: style.label(style.run("Origin", style.font(.headline), .label), header: true), gap: 14),
            .init(view: passage(style.run(text, style.callout, .quiet)), gap: 6),
        ])
    }

    func thesaurusHeader(_ block: ArticleBlock) {
        let title = style.run("Thesaurus", style.font(.title2.bold()), .label)
        block.top = 32
        block.show([.init(view: ArticleRule(.label, 1.5)), .init(view: style.label(title, header: true), gap: 10)])
    }

    func moreThesaurus(_ block: ArticleBlock, _ fold: FoldState, _ remaining: Int) {
        let title = "\(remaining) more"
        let button = ArticleButton(style.label(style.run(title, style.strong, .label)), style) { [state] in state.expandThesaurus(fold) }
        button.accessibilityLabel = title
        block.top = 18
        block.show([.init(view: button)])
    }

    func neighbours(_ block: ArticleBlock) {
        let page = plan.page
        func neighbour(_ word: String) -> ArticleBlock.Row {
            let text = HeadwordView(word, 17, .body, style, plain: style.body)
            block.updates.append { [unowned block, library] in
                let saved = library.isSaved(word)
                if text.saved != saved { block.refit = true }
                text.saved = saved
            }
            let button = ArticleButton(text, fills: true, style) { [state] in state.openExact(word) }
            button.accessibilityLabel = word
            return .init(view: button)
        }
        let current = HeadwordView(page.word, 18, .body, style)
        current.accessibilityLabel = "Current word, \(page.word)"
        block.updates.append { [library] in current.saved = library.isSaved(page.libraryWord) }
        let title = style.label(style.run("Nearby words", style.font(.title3.bold()), .label), header: true)
        var rows = [ArticleBlock.Row(view: title)] + page.before.map(neighbour)
        rows.append(.init(view: current, least: 44))
        rows += page.after.map(neighbour)
        rows[1].gap = 6
        block.top = 44
        block.show(rows)
    }

    func source(_ block: ArticleBlock) {
        let page = plan.page
        let font = style.font(.footnote)
        func note(_ text: String, link: URL? = nil) -> NSMutableAttributedString {
            let result = style.run(text, font, .quiet)
            if let link { result.addAttribute(.link, value: link, range: NSRange(location: 0, length: result.length)) }
            return result
        }
        var notes: [NSAttributedString] = []
        if let url = page.wiktionary {
            let text = note("From the ")
            text.append(note("Wiktionary entry for “\(page.word)”", link: url))
            text.append(note(" and its contributors, abridged. "))
            text.append(note("CC BY-SA 4.0", link: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")))
            text.append(note("."))
            notes.append(text)
        }
        if !page.entry.thesaurus.isEmpty {
            let text = note("Thesaurus from ")
            text.append(note("Open English WordNet", link: URL(string: "https://en-word.net")))
            text.append(note(". "))
            text.append(note("CC BY 4.0", link: URL(string: "https://creativecommons.org/licenses/by/4.0/")))
            text.append(note("."))
            notes.append(text)
        }
        block.top = 36
        block.bottom = 32
        block.show(notes.enumerated().map { n, note in
            .init(view: passage(note), gap: n == 0 ? 0 : 8)
        })
    }

    // MARK: Parts of a block

    func divider() -> ArticleRule { ArticleRule(.separator, 1 / max(1, traitCollection.displayScale)) }

    func jump(_ title: String, to word: String, stay: Bool = false) -> ArticleButton {
        let label = style.label(style.run(title, style.note, .quiet))
        let icon = style.symbol("chevron.forward", style.note, .quiet)
        let button = ArticleButton(label, icon: icon, style) { [state] in state.openExact(word, stay: stay) }
        button.accessibilityLabel = title
        return button
    }

    func pronunciation(_ ipa: [Pronunciation]) -> CopyText {
        let labels = ipa.map { item in
            let text = style.run(item.region.isEmpty ? "" : "\(item.region) ", style.font(.footnote), .quiet)
            text.append(style.run(item.text, style.body, .quiet))
            return style.label(text)
        }
        let view = CopyText(labels, PronunciationCopy.actions(for: ipa), style)
        view.accessibilityLabel = "Pronunciation"
        view.accessibilityAttributedValue = NSAttributedString(
            string: ipa.map { $0.region.isEmpty ? $0.text : "\($0.region) \($0.text)" }.joined(separator: ", "), attributes: [.accessibilitySpeechSpellOut: false]
        )
        return view
    }

    func related(
        _ title: String, _ words: [String], in block: ArticleBlock, underMeaning: Bool = false,
        open: @escaping (String) -> Void
    ) -> RelatedWordsView {
        let view = RelatedWordsView()
        view.allWordsForCopy = words
        let group = ExpandedRelatedWords.Group(block: block.id, title: title)
        block.updates.append { [expanded = plan.expandedWords, style] in
            let shown = 8
            let hidden = words.count <= shown + 1 || expanded.groups.contains(group) ? 0 : words.count - shown
            view.update(
                title: title, words: hidden == 0 ? words : Array(words.prefix(shown)), hiddenCount: hidden,
                titleFont: style.note as CTFont, wordFont: (underMeaning ? style.medium : style.strong) as CTFont,
                rtl: style.traits.rtl, dark: style.traits.dark, highContrast: style.traits.highContrast,
                open: open, expand: { expanded.groups.insert(group) }
            )
        }
        return view
    }

    /// Text the reader can select, with links told apart by weight of ink.
    func passage(_ text: NSAttributedString) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isScrollEnabled = false
        view.scrollsToTop = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.linkTextAttributes = [.foregroundColor: UIColor.label, .underlineStyle: NSUnderlineStyle.single.rawValue]
        view.adjustsFontForContentSizeCategory = true
        view.delegate = links
        view.attributedText = text
        view.textAlignment = style.traits.rtl ? .right : .left
        return view
    }

    func index() -> UIButton {
        let view = UIButton(type: .custom)
        let symbol = UIImage.SymbolConfiguration(textStyle: .body).applying(UIImage.SymbolConfiguration(weight: .medium))
        view.setImage(UIImage(systemName: "list.bullet", withConfiguration: symbol), for: .normal)
        view.maximumContentSizeCategory = .extraExtraExtraLarge
        view.tintColor = .label
        view.accessibilityLabel = "Jump to section"
        view.menu = UIMenu(children: ([(EntryPlan.top, "Top of entry")] + plan.sections.map { ($0.id, $0.title) }).map { id, title in
            UIAction(title: title) { [state] _ in state.jump(to: id) }
        })
        view.preferredMenuElementOrder = .fixed
        view.showsMenuAsPrimaryAction = true
        return view
    }
}

/// A text view opens links through the application, which the action
/// extension doesn't have. SwiftUI's action works in both.
final class ArticleLinks: NSObject, UITextViewDelegate {
    var open: OpenURLAction?

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case .link(let url) = textItem.content, let open else { return defaultAction }
        return UIAction { _ in open(url) }
    }

    /// The system's menu loads the page as a preview. Nothing here goes
    /// online until the reader asks to open it.
    func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
        guard case .link(let url) = textItem.content, let open else { return nil }
        return .init(preview: nil, menu: UIMenu(children: [
            UIAction(title: "Open Link", image: UIImage(systemName: "safari")) { _ in open(url) },
            UIAction(title: "Copy Link", image: UIImage(systemName: "doc.on.doc")) { _ in
                CopySupport.copy(url.absoluteString, announcement: "Link copied")
            },
        ]))
    }
}

/// One row of the article: a run of views placed as they are measured, so
/// nothing is laid out twice.
final class ArticleBlock: UIView {
    fileprivate struct Row {
        let view: any ArticleFitting
        var gap: CGFloat = 0
        var inset: CGFloat = 0
        var trailing: CGFloat = 0
        /// Shorter content is centered in this height.
        var least: CGFloat = 0
        var bar: ArticleRule?
    }

    fileprivate struct Mark {
        let label: UILabel
        let indent: CGFloat
        let gutter: CGFloat
        /// The first baseline of the meaning beside it.
        let baseline: CGFloat
    }

    let id: Int
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    /// Every read of an observable model happens in one of these.
    var updates: [() -> Void] = []
    fileprivate var onMount: (() -> Void)?
    fileprivate var mark: Mark?
    var index: UIButton?
    var headword: HeadwordView?
    var tray: InlineTray?

    private weak var article: ArticleView?
    private var rows: [Row] = []
    var prose: [ProseTextView] { rows.compactMap { $0.view as? ProseTextView } }
    var trayPassage: ProseTextView? {
        guard let tray, let index = rows.firstIndex(where: { $0.view === tray }), index > 0 else { return nil }
        return rows[index - 1].view as? ProseTextView
    }
    var heading: UIView? { rows.first { $0.view.accessibilityTraits.contains(.header) }?.view }
    private var tracked = false
    /// A neighbour changes face, and perhaps height, when it is saved.
    fileprivate var refit = false

    init(id: Int, article: ArticleView) {
        self.id = id
        self.article = article
        super.init(frame: .zero)
        setNeedsUpdateProperties()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update() { updates.forEach { $0() } }

    override func updateProperties() {
        super.updateProperties()
        update()
        // The first run registers the models. The block was just measured,
        // unless the library changed between a jump and its layout.
        if tracked || refit { article?.remeasure(self) }
        tracked = true
    }

    func mount(in parent: ArticleView, after previous: ArticleBlock?) {
        onMount?()
        onMount = nil
        attach(rows)
        if let previous { parent.insertSubview(self, aboveSubview: previous) }
        else { parent.insertSubview(self, at: 0) }
    }

    fileprivate func show(_ next: [Row]) {
        if superview != nil {
            for row in rows where !next.contains(where: { $0.view === row.view }) { row.view.removeFromSuperview() }
            attach(next)
        }
        rows = next
    }

    /// An inline definition arrives after the rows below it. Insert it, and
    /// the index beside the headword, where someone reading would meet them.
    private func attach(_ next: [Row]) {
        var place = 0
        func add(_ view: UIView) {
            if !subviews.indices.contains(place) || subviews[place] !== view { insertSubview(view, at: place) }
            place += 1
        }
        if let mark { add(mark.label) }
        for row in next {
            add(row.view)
            if let bar = row.bar { add(bar) }
            if let index, row.view === headword { add(index) }
        }
    }

    func fit(_ width: CGFloat) -> CGSize {
        guard let style = article?.style else { return .zero }
        refit = false
        var y = top
        var leading: CGFloat = 0
        if let mark {
            let size = mark.label.intrinsicContentSize
            let drop = mark.baseline - mark.label.font.ascender
            y += max(0, -drop)
            leading = mark.indent + max(size.width + 8, mark.gutter)
            style.place(mark.label, CGRect(origin: CGPoint(x: mark.indent, y: y + drop), size: size), in: width)
        }
        for row in rows {
            y += row.gap
            let x = leading + row.inset
            let size = row.view.fit(max(1, width - x - row.trailing))
            let height = max(size.height, row.least)
            style.place(row.view, CGRect(x: x, y: y + (height - size.height) / 2, width: size.width, height: size.height), in: width)
            if let bar = row.bar { style.place(bar, CGRect(x: leading, y: y, width: bar.thickness, height: height), in: width) }
            if let index, row.view === headword { style.place(index, CGRect(x: width - 48, y: y, width: 48, height: 48), in: width) }
            y += height
        }
        return CGSize(width: width, height: style.pixel(y + bottom))
    }
}

private final class ArticleRule: UIView, ArticleFitting {
    let thickness: CGFloat

    init(_ color: UIColor, _ thickness: CGFloat) {
        self.thickness = thickness
        super.init(frame: .zero)
        backgroundColor = color
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func fit(_ width: CGFloat) -> CGSize { CGSize(width: width, height: thickness) }
}

/// Short texts that wrap as whole items, read and copied as one element.
private final class CopyText: UIView, ArticleFitting, UIContextMenuInteractionDelegate {
    private let labels: [UILabel]
    private let copies: [ProseCopyAction]
    private let style: ArticleStyle

    init(_ labels: [UILabel], _ copies: [ProseCopyAction], _ style: ArticleStyle) {
        self.labels = labels
        self.copies = copies
        self.style = style
        super.init(frame: .zero)
        labels.forEach(addSubview)
        addInteraction(UIContextMenuInteraction(delegate: self))
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityCustomActions = copies.map { item in
            UIAccessibilityCustomAction(name: item.title) { _ in
                CopySupport.copy(item.text, announcement: item.announcement)
                return true
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func fit(_ width: CGFloat) -> CGSize {
        let spacing: CGFloat = 14
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var line: CGFloat = 0
        for label in labels {
            let size = label.fit(width)
            if x > 0, x + size.width > width {
                x = 0
                y += line
                line = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            line = max(line, size.height)
        }
        let used = frames.map(\.maxX).max() ?? 0
        for (label, frame) in zip(labels, frames) { style.place(label, frame, in: used) }
        return CGSize(width: used, height: y + line)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(actionProvider: { [copies] _ in
            UIMenu(children: copies.map { item in
                UIAction(title: item.title, image: UIImage(systemName: "doc.on.doc")) { _ in
                    CopySupport.copy(item.text, announcement: item.announcement)
                }
            })
        })
    }
}
