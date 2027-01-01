import CoreText
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Dictio

@MainActor
struct WordInteractionTests {
    private static func bodyFont(size: CGFloat = 17) -> CTFont {
        UIFont.systemFont(ofSize: size) as CTFont
    }

    private static func italicFont(size: CGFloat = 17) -> CTFont {
        UIFont.italicSystemFont(ofSize: size) as CTFont
    }

    private static func subheadlineFont(size: CGFloat = 15, semibold: Bool = false) -> CTFont {
        UIFont.systemFont(ofSize: size, weight: semibold ? .semibold : .regular) as CTFont
    }

    private func makeProseView(
        label: String = "",
        text: String,
        faint: Bool = false,
        selected: Int? = nil,
        font: CTFont? = nil,
        rtl: Bool = false,
        width: CGFloat = 320,
        open: @escaping (_ word: String, _ sentenceStart: Bool, _ index: Int) -> Void = { _, _, _ in }
    ) -> ProseTextView {
        let view = ProseTextView()
        let f = font ?? Self.bodyFont()
        let lf: CTFont? = label.isEmpty ? nil : Self.italicFont(size: CTFontGetSize(f))
        view.update(
            label: label,
            text: text,
            faint: faint,
            selected: selected,
            font: f,
            labelFont: lf,
            rtl: rtl,
            dark: false,
            highContrast: false,
            open: open
        )
        let size = view.measure(width: width)
        view.frame = CGRect(origin: .zero, size: size)
        return view
    }

    @Test func lazyTokenizationAndAccessibilityActions() throws {
        var opened: [(String, Bool, Int)] = []
        let text = "Calm, peaceful, unruffled demeanor in difficult circumstances."
        let view = makeProseView(label: "literary", text: text) { word, start, index in
            opened.append((word, start, index))
        }

        // Initial layout must defer tokenization and VoiceOver action construction.
        #expect(!view.hasTokenizedWords)
        #expect(!view.hasMaterializedAccessibilityActions)
        #expect(view.isAccessibilityElement)
        #expect(view.accessibilityTraits.contains(.staticText))
        #expect(view.accessibilityLabel == "literary. \(text)")

        let actions = try #require(view.accessibilityCustomActions)
        #expect(view.hasTokenizedWords)
        #expect(view.hasMaterializedAccessibilityActions)

        let expectedWords = WordText.words(in: text)
        let expectedNotable = WordText.notable(expectedWords, in: text)
        #expect(actions.map(\.name) == expectedNotable.map { "Look up \(text[expectedWords[$0]])" })

        #expect(view.accessibilityActivate() == UIAccessibility.isVoiceOverRunning)
        #expect(opened.isEmpty)
        #expect(actions.first?.name == "Look up Calm")
        let firstAction = try #require(actions.first { $0.name == "Look up peaceful" })
        let handler = try #require(firstAction.actionHandler)
        #expect(handler(firstAction))
        #expect(opened.count == 1)
        #expect(opened[0].0 == "peaceful")
        #expect(opened[0].1 == false)
        #expect(opened[0].2 == 1)
    }

    @Test func shortDefinitionsKeepTheirLookupActions() throws {
        var selected: String?
        let view = makeProseView(text: "To flow.") { word, _, _ in selected = word }
        let flow = try #require(view.accessibilityCustomActions?.first { $0.name == "Look up flow" })
        #expect(flow.actionHandler?(flow) == true)
        #expect(selected == "flow")
    }

    @Test func lookupActionsKeepDistinctEntriesAndFirstEquivalentOccurrence() throws {
        let text = "Go to Polish classes to polish and go. Set the Set game aside."
        var opened: [(String, Bool, Int)] = []
        let view = makeProseView(text: text) { opened.append(($0, $1, $2)) }
        let actions = try #require(view.accessibilityCustomActions)
        try #require(actions.map(\.name) == [
            "Look up Go", "Look up to", "Look up Polish, capitalized", "Look up classes", "Look up polish", "Look up and",
            "Look up Set at sentence start", "Look up the", "Look up Set within sentence", "Look up game", "Look up aside",
        ])

        for index in [0, 2, 4, 6, 8] {
            let action = actions[index]
            #expect(action.actionHandler?(action) == true)
        }
        #expect(opened.map { $0.0 } == ["Go", "Polish", "polish", "Set", "Set"])
        #expect(opened.map { $0.1 } == [true, false, false, true, false])
        #expect(opened.map { $0.2 } == [0, 2, 5, 8, 10])
        #expect(opened.map { Lexicon.shared.resolve($0.0, maybeStart: $0.1) } == ["go", "Polish", "polish", "set", "Set"])
    }

    @Test func longPassagesKeepLaterLookupActionsInReadingOrder() throws {
        let text = "If you do not see a name on the list and no one is in the room, it may be up to us to check the rules and leave it vacant."
        var selected: Int?
        let view = makeProseView(text: text) { _, _, index in selected = index }
        let actions = try #require(view.accessibilityCustomActions)
        #expect(actions.count == 20)
        #expect(actions.first?.name == "Look up If")
        #expect(actions.suffix(4).map(\.name) == ["Look up check", "Look up rules", "Look up leave", "Look up vacant"])
        let last = try #require(actions.last)
        #expect(last.actionHandler?(last) == true)
        #expect(selected == 30)
    }

    @Test func aMountedExampleTracksTextSizeDirectionAndItsOwnCopyActions() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        func plan(_ gloss: String) -> EntryPlan {
            let sense = Sense(label: "", gloss: gloss, to: "", examples: ["All was still."],
                              similar: [], opposite: [], sub: [], more: false)
            let part = Part(pos: "adjective", forms: [], ipa: [], senses: [sense], groups: [])
            let entry = Entry(also: [], ipa: [], words: [Homograph(origin: "", parts: [part])], thesaurus: [])
            return .build(for: Page(word: "still", entry: entry, lookalikes: [], before: [], after: []))
        }
        func example(_ plan: EntryPlan, size: DynamicTypeSize = .large, rtl: Bool = false) -> some View {
            EntryView(plan: plan) { _, _ in }
                .environment(library)
                .environment(\.dynamicTypeSize, size)
                .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        }
        func prose(in view: UIView) -> ProseTextView? {
            if let text = view as? ProseTextView, text.accessibilityLabel == "All was still." { return text }
            for child in view.subviews {
                if let text = prose(in: child) { return text }
            }
            return nil
        }

        let host = UIHostingController(rootView: example(plan("Quiet.")))
        let window = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow)
        host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 640)
        window.addSubview(host.view)
        defer { host.view.removeFromSuperview() }
        host.view.layoutIfNeeded()
        let text = try #require(prose(in: host.view))
        let height = text.singleLineHeight
        #expect(height > 0)
        #expect(text.copyActions.map(\.title) == ["Copy example", "Copy meaning"])
        #expect(text.copyActions.map(\.text) == ["All was still.", "Quiet."])
        #expect(text.currentLayout?.isAllLeftAligned == true)

        let next = plan("Motionless.")
        host.rootView = example(next)
        host.view.layoutIfNeeded()
        let updated = try #require(prose(in: host.view))
        #expect(updated.copyActions.map(\.text) == ["All was still.", "Motionless."])
        host.rootView = example(next, size: .accessibility3, rtl: true)
        host.view.layoutIfNeeded()
        let enlarged = try #require(prose(in: host.view))
        #expect(enlarged === updated)
        #expect(enlarged.singleLineHeight > height)
        #expect(enlarged.currentLayout?.isAllLeftAligned == false)
        #expect(enlarged.copyActions.map(\.text) == ["All was still.", "Motionless."])
    }

    @Test func selectionUnderlineCausesZeroTextReflow() throws {
        let text = "To move swiftly on foot so that both feet leave the ground during each stride."
        let font = Self.bodyFont()
        let view = makeProseView(text: text, font: font, width: 280)
        let initialGeneration = view.layoutGeneration
        #expect(initialGeneration == 1)
        #expect(view.underlineRects.isEmpty)

        for target in [Optional(0), Optional(4), Optional(9), nil] {
            view.update(
                label: "",
                text: text,
                faint: false,
                selected: target,
                font: font,
                labelFont: nil,
                rtl: false,
                dark: false,
                highContrast: false,
                open: { _, _, _ in }
            )
            #expect(view.layoutGeneration == initialGeneration)
            if target != nil {
                #expect(!view.underlineRects.isEmpty)
                #expect(view.underlineRects.allSatisfy { $0.width > 0 && $0.height >= 1 })
            } else {
                #expect(view.underlineRects.isEmpty)
            }
        }
    }

    @Test func repeatedHitTestingReusesLayoutAndTokensLazily() throws {
        let text = "Calm, peaceful, unruffled demeanor in difficult circumstances."
        let view = makeProseView(label: "literary", text: text, width: 170)
        let generation = view.layoutGeneration
        let layout = try #require(view.currentLayout)
        let words = WordText.words(in: text)
        let utf16 = WordText.utf16Ranges(for: words, in: text)
        let lead = "literary".utf16.count + 2

        #expect(!view.hasTokenizedWords)
        let firstRange = try #require(utf16.first)
        let firstLine = try #require(layout.lines.first)
        let firstSeg = try #require(
            ProseLayout.segments(for: (firstRange.lowerBound + lead)..<(firstRange.upperBound + lead), in: firstLine).first
        )
        let firstPoint = CGPoint(x: (firstSeg.minX + firstSeg.maxX) * 0.5, y: (firstLine.top + firstLine.bottom) * 0.5)
        #expect(view.hitWord(at: firstPoint) == 0)
        #expect(view.hasTokenizedWords)
        #expect(view.layoutGeneration == generation)

        let lastRange = try #require(utf16.last)
        let lastLine = try #require(layout.lines.last)
        let lastSeg = try #require(
            ProseLayout.segments(for: (lastRange.lowerBound + lead)..<(lastRange.upperBound + lead), in: lastLine).first
        )
        let lastPoint = CGPoint(x: (lastSeg.minX + lastSeg.maxX) * 0.5, y: (lastLine.top + lastLine.bottom) * 0.5)
        #expect(view.hitWord(at: lastPoint) == utf16.count - 1)
        #expect(view.hitWord(at: CGPoint(x: -100, y: -100)) == nil)
        #expect(view.layoutGeneration == generation)
    }

    @Test func distinctWordOffsetsForRepeatedWords() throws {
        let text = "To run a run that runs."
        var tapped: [(String, Bool, Int)] = []
        let font = Self.bodyFont()
        let view = makeProseView(text: text, font: font, width: 320) { word, start, index in
            tapped.append((word, start, index))
        }
        let layout = try #require(view.currentLayout)
        let words = WordText.words(in: text)
        let utf16 = WordText.utf16Ranges(for: words, in: text)
        #expect(words.map { String(text[$0]) } == ["To", "run", "a", "run", "that", "runs"])

        let firstRunRect = try #require(layout.underlineRects(for: utf16[1], leadUTF16: 0, font: font).first)
        let secondRunRect = try #require(layout.underlineRects(for: utf16[3], leadUTF16: 0, font: font).first)
        #expect(firstRunRect.maxX < secondRunRect.minX)

        let line = try #require(layout.lines.first)
        let midY = (line.top + line.bottom) * 0.5
        #expect(view.tap(at: CGPoint(x: firstRunRect.midX, y: midY)) == 1)
        #expect(view.tap(at: CGPoint(x: secondRunRect.midX, y: midY)) == 3)
        #expect(tapped.count == 2)
        #expect(tapped[0].0 == "run" && tapped[0].2 == 1)
        #expect(tapped[1].0 == "run" && tapped[1].2 == 3)
    }

    @Test func singleLineNormalizedTapLabelExclusionAndTrailingSpace() throws {
        var tapped: [(String, Bool, Int)] = []
        let sereneView = makeProseView(text: "Calm, peaceful, unruffled.", width: 353) { w, s, i in
            tapped.append((w, s, i))
        }
        // Matches DictioUITests normalized offset (0.08, 0.5) on this known definition.
        let firstWordPoint = CGPoint(x: sereneView.bounds.width * 0.08, y: sereneView.bounds.height * 0.5)
        #expect(sereneView.tap(at: firstWordPoint) == 0)
        #expect(tapped.count == 1)
        #expect(tapped[0].0 == "Calm" && tapped[0].1 == true && tapped[0].2 == 0)

        // Far trailing space beyond the fitted line must not hit the last word.
        #expect(sereneView.hitWord(at: CGPoint(x: sereneView.bounds.width + 25, y: sereneView.bounds.height * 0.5)) == nil)

        // Usage label prefix must not be tappable; word 0 begins after "label  ".
        var labelTapped: [(String, Bool, Int)] = []
        let labeled = makeProseView(label: "slang", text: "To flee quickly.", width: 320) { w, s, i in
            labelTapped.append((w, s, i))
        }
        let layout = try #require(labeled.currentLayout)
        let firstLine = try #require(layout.lines.first)
        let midY = (firstLine.top + firstLine.bottom) * 0.5
        let labelSeg = try #require(ProseLayout.segments(for: 0..<5, in: firstLine).first)
        #expect(labeled.tap(at: CGPoint(x: (labelSeg.minX + labelSeg.maxX) * 0.5, y: midY)) == nil)

        let lead = "slang".utf16.count + 2
        let toSeg = try #require(ProseLayout.segments(for: lead..<(lead + 2), in: firstLine).first)
        #expect(labeled.tap(at: CGPoint(x: (toSeg.minX + toSeg.maxX) * 0.5, y: midY)) == 0)
        #expect(labelTapped.count == 1)
        #expect(labelTapped[0].0 == "To" && labelTapped[0].1 == true && labelTapped[0].2 == 0)
    }

    @Test func unicodeLigaturesBidiRtlAndWrappedHyphenatedWords() throws {
        let cases: [(name: String, label: String, text: String, width: CGFloat, rtl: Bool)] = [
            ("ligatures", "", "fifty office waffle fluff", 320, false),
            ("combining", "", "cafe\u{301} naive\u{308} isn’t 𐐀-word", 320, false),
            ("emoji", "", "Happy 😀 world 🌍 end.", 320, false),
            ("bidi", "", "From Arabic سَلَام (salām) and مرحبا and لا here.", 320, false),
            ("hebrew", "", "Hebrew שָׁלוֹם means peace.", 320, false),
            ("pure_rtl", "", "مرحبا بكم في القاموس العربي", 260, true),
            ("wrapped_hyphen", "", "A very-long-hyphenated-compound-word-here end.", 120, false),
        ]

        let font = Self.bodyFont()
        for c in cases {
            let view = makeProseView(label: c.label, text: c.text, font: font, rtl: c.rtl, width: c.width)
            let layout = try #require(view.currentLayout, "\(c.name)")
            let words = WordText.words(in: c.text)
            let utf16 = WordText.utf16Ranges(for: words, in: c.text)
            #expect(!words.isEmpty, "\(c.name)")

            for (index, range) in utf16.enumerated() {
                let underlines = layout.underlineRects(for: range, leadUTF16: 0, font: font)
                #expect(!underlines.isEmpty, "\(c.name) word \(index)")
                if c.name == "wrapped_hyphen" && index == 1 {
                    #expect(underlines.count >= 2, "Wrapped hyphenated word should underline every wrapped line")
                }
                for line in layout.lines {
                    let segs = ProseLayout.segments(for: range, in: line)
                    let midY = (line.top + line.bottom) * 0.5
                    for seg in segs {
                        let midX = (seg.minX + seg.maxX) * 0.5
                        let hit = view.hitWord(at: CGPoint(x: midX, y: midY))
                        #expect(hit == index, "\(c.name) word \(index) '\(c.text[words[index]])'")
                    }
                }
            }
        }
    }

    @Test func dynamicTypeScalingAndFirstBaseline() throws {
        let text = "A clear, calm definition that wraps cleanly as the reader changes Dynamic Type."
        var heights: [CGFloat] = []
        for category in [UIContentSizeCategory.extraSmall, .large, .accessibilityExtraExtraExtraLarge] {
            let traits = UITraitCollection(preferredContentSizeCategory: category)
            let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits) as CTFont
            let view = makeProseView(text: text, font: font, width: 320)
            let layout = try #require(view.currentLayout)
            heights.append(layout.size.height)
            #expect(layout.firstBaseline >= ceil(CTFontGetAscent(font)) - 0.5)
        }
        #expect(heights[0] < heights[1])
        #expect(heights[1] < heights[2])
    }

    @Test func gesturesPreserveScrollAndContextMenu() {
        let prose = ProseTextView()
        #expect(prose.adjustsFontForContentSizeCategory)
        #expect(prose.tapRecognizer.numberOfTapsRequired == 1)
        #expect(prose.tapRecognizer.cancelsTouchesInView == false)
        #expect(prose.tapRecognizer.delaysTouchesBegan == false)
        #expect(prose.tapRecognizer.delaysTouchesEnded == false)

        let related = RelatedWordsView()
        #expect(related.adjustsFontForContentSizeCategory)
        #expect(related.tapRecognizer.numberOfTapsRequired == 1)
        #expect(related.tapRecognizer.cancelsTouchesInView == false)
        #expect(related.tapRecognizer.delaysTouchesBegan == false)
        #expect(related.tapRecognizer.delaysTouchesEnded == false)
    }

    @Test func relatedPhraseSeparatorsNeverStrandAtLineBreaks() throws {
        let items = RelatedChipLayout.measureItems(
            title: "Similar", words: ["at ease", "at peace", "calm"], hiddenCount: 3,
            titleFont: Self.subheadlineFont(), wordFont: Self.subheadlineFont(semibold: true)
        )
        for rtl in [false, true] {
            let line = RelatedChipLayout.layout(items: items, width: 600, rtl: rtl)
            #expect(line.chips.indices.filter { line.separator(before: $0) != nil } == [2, 3])
            let dot = try #require(line.separator(before: 2))
            #expect(!line.chips.contains { $0.rect.contains(dot) })
            let short = RelatedChipLayout.layout(items: items, width: line.size.width - 4, rtl: rtl)
            #expect(short.chips[3].rect.minY == short.chips[4].rect.minY)
            #expect(short.chips[2].rect.minY < short.chips[3].rect.minY)
            let wrapped = RelatedChipLayout.layout(items: items, width: 58, rtl: rtl)
            #expect(wrapped.chips.indices.allSatisfy { wrapped.separator(before: $0) == nil })
        }
    }

    @Test func relatedWordsLayoutRtlWrappingHitTargetsAndLazyAccessibility() throws {
        var opened: [String] = []
        var expandedCount = 0
        let view = RelatedWordsView()
        let words = ["calm", "peaceful", "tranquil", "placid", "go through the motions at length"]
        view.update(
            title: "Similar",
            words: words,
            hiddenCount: 4,
            titleFont: Self.subheadlineFont(),
            wordFont: Self.subheadlineFont(semibold: true),
            rtl: false,
            dark: false,
            highContrast: false,
            open: { opened.append($0) },
            expand: { expandedCount += 1 }
        )

        let size = view.measure(width: 170)
        view.frame = CGRect(origin: .zero, size: size)
        #expect(!view.hasMaterializedAccessibilityElements)

        let layout = try #require(view.currentLayout)
        // Title chip is first and non-interactive; long phrase wraps cleanly within 170pt.
        #expect(layout.chips.first?.kind == .title)
        #expect(layout.chips.allSatisfy { $0.rect.maxX <= 170.5 })
        let longChip = try #require(layout.chips.first { $0.text == "go through the motions at length" })
        #expect(longChip.wrappedLines.count >= 2)

        // Test the hit inset in the gap between words. The next line owns its own bounds.
        let titleRect = try #require(layout.chips.first?.rect)
        #expect(view.tap(at: CGPoint(x: titleRect.midX, y: titleRect.midY)) == nil)

        let calmChip = try #require(layout.chips.first { $0.text == "calm" })
        #expect(view.tap(at: CGPoint(x: calmChip.rect.maxX + 4, y: calmChip.rect.midY)) == .word("calm"))
        #expect(opened == ["calm"])

        let nextRow = try #require(layout.chips.first { $0.rect.minY >= calmChip.rect.maxY })
        #expect(view.tap(at: CGPoint(x: nextRow.rect.midX, y: nextRow.rect.minY + 4)) == nextRow.kind)
        #expect(opened == ["calm", nextRow.text])

        let moreChip = try #require(layout.chips.last)
        #expect(moreChip.kind == .more(4))
        #expect(view.tap(at: CGPoint(x: moreChip.rect.midX, y: moreChip.rect.midY)) == .more(4))
        #expect(expandedCount == 1)

        // Lazy accessibility elements expose only interactive buttons with exact labels.
        let elements = try #require(view.accessibilityElements as? [UIAccessibilityElement])
        #expect(view.hasMaterializedAccessibilityElements)
        #expect(elements.count == words.count + 1)
        #expect(elements.allSatisfy { $0.accessibilityTraits.contains(.button) })
        #expect(elements.first?.accessibilityLabel == "Similar: calm")
        let target = try #require(elements.first?.accessibilityFrameInContainerSpace)
        #expect(target.height >= 32 && view.bounds.contains(target))
        #expect(target.contains(CGPoint(x: calmChip.rect.maxX + 4, y: calmChip.rect.midY)))
        for a in elements.indices {
            for b in elements.indices where a < b {
                let overlap = elements[a].accessibilityFrameInContainerSpace.intersection(elements[b].accessibilityFrameInContainerSpace)
                #expect(overlap.isEmpty)
            }
        }
        #expect(elements.last?.accessibilityLabel == "4 more")
        #expect(elements.last?.accessibilityActivate() == true)
        #expect(expandedCount == 2)

        // RTL lays out title at trailing (right) edge and words flowing leftward.
        view.update(
            title: "Similar",
            words: ["calm", "peaceful"],
            hiddenCount: 0,
            titleFont: Self.subheadlineFont(),
            wordFont: Self.subheadlineFont(semibold: true),
            rtl: true,
            dark: false,
            highContrast: false,
            open: { opened.append($0) },
            expand: { expandedCount += 1 }
        )
        _ = view.measure(width: 260)
        let rtlLayout = try #require(view.currentLayout)
        #expect(rtlLayout.chips.count == 3)
        #expect(rtlLayout.chips[0].rect.minX > rtlLayout.chips[1].rect.minX)
        #expect(rtlLayout.chips[1].rect.minX > rtlLayout.chips[2].rect.minX)
    }

    @Test func realDictionaryEntriesProseAndRelatedInteraction() throws {
        let lexicon = Lexicon.shared
        let font = Self.bodyFont()
        let titleFont = Self.subheadlineFont()
        let wordFont = Self.subheadlineFont(semibold: true)

        for headword in ["serene", "run", "bank", "take"] {
            let page = try #require(lexicon.page(headword), "Missing \(headword)")
            var checkedGlosses = 0
            var checkedRelated = 0
            for homograph in page.entry.words {
                for part in homograph.parts {
                    for sense in part.senses.prefix(6) {
                        let view = makeProseView(label: sense.label, text: sense.gloss, font: font, width: 320)
                        let layout = try #require(view.currentLayout)
                        #expect(!view.hasTokenizedWords)
                        let words = WordText.words(in: sense.gloss)
                        let utf16 = WordText.utf16Ranges(for: words, in: sense.gloss)
                        let lead = sense.label.isEmpty ? 0 : sense.label.utf16.count + 2
                        if let firstRange = utf16.first, let firstLine = layout.lines.first,
                           let seg = ProseLayout.segments(for: (firstRange.lowerBound + lead)..<(firstRange.upperBound + lead), in: firstLine).first
                        {
                            let hit = view.hitWord(at: CGPoint(x: (seg.minX + seg.maxX) * 0.5, y: (firstLine.top + firstLine.bottom) * 0.5))
                            #expect(hit == 0, "\(headword): \(sense.gloss)")
                        }
                        checkedGlosses += 1

                        if !sense.similar.isEmpty {
                            let rel = RelatedWordsView()
                            let hidden = max(0, sense.similar.count - 9)
                            let visible = hidden == 0 ? sense.similar : Array(sense.similar.prefix(sense.similar.count - hidden))
                            rel.update(
                                title: "Similar",
                                words: visible,
                                hiddenCount: hidden,
                                titleFont: titleFont,
                                wordFont: wordFont,
                                rtl: false,
                                dark: false,
                                highContrast: false,
                                open: { _ in },
                                expand: {}
                            )
                            let s = rel.measure(width: 320)
                            #expect(s.width > 0 && s.height > 0)
                            checkedRelated += 1
                        }
                    }
                }
            }
            #expect(checkedGlosses > 0)
            _ = checkedRelated
        }
    }
}
