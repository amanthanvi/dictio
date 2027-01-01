import AVFoundation
import CoreText
import Foundation
import Testing
import UIKit
@testable import Dictio

struct SelectedSpeechTests {
    private let lexicon = Lexicon.shared

    @MainActor @Test func leavingDuringVoiceDiscoveryDiscardsTheRequest() async {
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let speaker = EntrySpeaker {
            started.continuation.yield()
            for await _ in resume.stream { break }
            return nil
        }
        let owner = UUID()
        var failed = false
        let request = speaker.request("serene", owner: owner) { failed = true }
        for await _ in started.stream { break }
        speaker.stopIfOwned(by: owner)
        resume.continuation.finish()
        await request.value
        #expect(!failed)
    }

    @MainActor @Test func onlyTheLastTapReceivesTheVoiceResult() async {
        let resume = AsyncStream<Void>.makeStream()
        let speaker = EntrySpeaker {
            for await _ in resume.stream { break }
            return nil
        }
        let first = UUID()
        let second = UUID()
        var failures = [String]()
        let old = speaker.request("serene", owner: first) { failures.append("serene") }
        let next = speaker.request("calm", owner: second) { failures.append("calm") }
        speaker.stopIfOwned(by: first)
        let latest = speaker.request("calm", owner: second) { failures.append("latest") }
        resume.continuation.finish()
        for request in [old, next, latest] { await request.value }
        #expect(failures == ["latest"])
    }

    @Test(arguments: ["lead", "bow", "read", "tear", "wind", "live", "bass", "minute", "present", "wound", "row", "sow", "close", "use"])
    func heteronymsAreNotSpoken(word: String) throws {
        let page = try #require(lexicon.page(word))
        #expect(!SelectedSpeech.canSpeak(page), "\(word) is a heteronym and must not show a speak button")
    }

    @Test(arguments: ["serene", "ephemeral", "run", "bank", "polish", "take off"])
    func nonHeteronymsRemainSpeakable(word: String) throws {
        let page = try #require(lexicon.page(word))
        #expect(SelectedSpeech.canSpeak(page), "\(word) should remain speakable")
    }

    @Test func duplicateRegionPronunciationsDisableSpeech() {
        let page = Page(
            word: "ambiguous",
            via: nil,
            entry: Entry(
                also: [],
                ipa: [
                    Pronunciation(region: "", text: "/a/"),
                    Pronunciation(region: "", text: "/b/"),
                ],
                words: [Homograph(origin: "", parts: [Part(pos: "noun", forms: [], ipa: [], senses: [], groups: [])])],
                thesaurus: []
            ),
            lookalikes: [],
            before: [],
            after: []
        )
        #expect(!SelectedSpeech.canSpeak(page))
    }

    @Test func voiceSelectionHonorsRegionalPreferenceQualityOfflineAndSystemFallback() {
        let gbDefault = SelectedSpeech.VoiceDescriptor(identifier: "gb-default", language: "en-GB", quality: 1)
        let gbEnhanced = SelectedSpeech.VoiceDescriptor(identifier: "gb-enhanced", language: "en-GB", quality: 2)
        let gbNovelty = SelectedSpeech.VoiceDescriptor(identifier: "gb-novelty", language: "en-GB", quality: 3, isNovelty: true)
        let gbPersonal = SelectedSpeech.VoiceDescriptor(identifier: "gb-personal", language: "en-GB", quality: 3, isPersonal: true)
        let gbNotInstalled = SelectedSpeech.VoiceDescriptor(identifier: "gb-remote", language: "en-GB", quality: 3, isInstalled: false)
        let usEnhanced = SelectedSpeech.VoiceDescriptor(identifier: "us-enhanced", language: "en-US", quality: 2)
        let auDefault = SelectedSpeech.VoiceDescriptor(identifier: "au-default", language: "en-AU", quality: 1)
        let frPremium = SelectedSpeech.VoiceDescriptor(identifier: "fr-premium", language: "fr-FR", quality: 3)

        // Prefers installed non-novelty non-personal regional English voice with highest quality.
        let gbTags = SelectedSpeech.preferredEnglishTags(
            currentLanguage: "ja-JP",
            preferredLanguages: ["ja-JP", "en-GB"],
            regionCode: "JP"
        )
        #expect(gbTags.first == "en-gb")
        let pickedGB = SelectedSpeech.pickVoice(
            installed: [frPremium, gbDefault, gbNovelty, gbPersonal, gbNotInstalled, gbEnhanced, usEnhanced],
            preferredTags: gbTags,
            systemFallback: { _ in nil }
        )
        #expect(pickedGB?.identifier == "gb-enhanced")

        // Regional affinity: en-CA falls back to en-US before en-GB when en-CA is absent.
        let caTags = SelectedSpeech.preferredEnglishTags(
            currentLanguage: "en-CA",
            preferredLanguages: ["en-CA"],
            regionCode: "CA"
        )
        #expect(caTags.prefix(2) == ["en-ca", "en-us"])
        let pickedCA = SelectedSpeech.pickVoice(
            installed: [gbEnhanced, usEnhanced],
            preferredTags: caTags,
            systemFallback: { _ in nil }
        )
        #expect(pickedCA?.identifier == "us-enhanced")

        // Falls back to any installed English voice when preferred regions are absent.
        let pickedAU = SelectedSpeech.pickVoice(
            installed: [frPremium, auDefault],
            preferredTags: SelectedSpeech.preferredEnglishTags(currentLanguage: "en-US", preferredLanguages: [], regionCode: "US"),
            systemFallback: { _ in nil }
        )
        #expect(pickedAU?.identifier == "au-default")

        // Falls back to system resolver when speechVoices() list is empty.
        let pickedFallback = SelectedSpeech.pickVoice(
            installed: [],
            preferredTags: ["en-gb", "en-us", "en"],
            systemFallback: { tag in tag == "en-us" ? usEnhanced : nil }
        )
        #expect(pickedFallback?.identifier == "us-enhanced")

        // Unavailable when no English offline or fallback voice exists.
        let pickedNone = SelectedSpeech.pickVoice(
            installed: [frPremium, gbNovelty, gbNotInstalled],
            preferredTags: ["en-us", "en-gb", "en"],
            systemFallback: { _ in nil }
        )
        #expect(pickedNone == nil)
    }

    @Test func languageTagNormalizationHandlesScriptsAndUnderscores() {
        #expect(SelectedSpeech.normalizedLanguageTag("en_GB") == "en-gb")
        #expect(SelectedSpeech.normalizedLanguageTag("en-Latn-AU") == "en-au")
        #expect(SelectedSpeech.normalizedLanguageTag("en_US@calendar=gregorian") == "en-us")
        #expect(SelectedSpeech.isEnglishTag("en-IN"))
        #expect(!SelectedSpeech.isEnglishTag("fr-FR"))
        #expect(EntrySpeaker.bcp47Tag(for: "en-gb") == "en-GB")
    }
}

@MainActor
struct SelectedCopyTests {
    private static func bodyFont(size: CGFloat = 17) -> CTFont {
        UIFont.systemFont(ofSize: size) as CTFont
    }

    private static func subheadlineFont(size: CGFloat = 15, semibold: Bool = false) -> CTFont {
        UIFont.systemFont(ofSize: size, weight: semibold ? .semibold : .regular) as CTFont
    }

    @Test func pronunciationCopyFormatsSingleAndRegionalIPA() {
        let single = PronunciationCopy.actions(for: [Pronunciation(region: "", text: "/ɹʌn/")])
        #expect(single.map(\.title) == ["Copy pronunciation"])
        #expect(single.map(\.text) == ["/ɹʌn/"])

        let regional = PronunciationCopy.actions(for: [
            Pronunciation(region: "US", text: "/səˈɹin/"),
            Pronunciation(region: "UK", text: "/səˈɹiːn/"),
        ])
        #expect(regional.map(\.title) == ["Copy pronunciation", "Copy US pronunciation", "Copy UK pronunciation"])
        #expect(regional.map(\.text) == ["US /səˈɹin/, UK /səˈɹiːn/", "/səˈɹin/", "/səˈɹiːn/"])
        #expect(PronunciationCopy.actions(for: []).isEmpty)
    }

    @Test func proseCopyAddsAccessibleActionsAndMenuWithoutReflowOrTapInterference() throws {
        var copied: [(String, String?)] = []
        CopySupport.sink = { copied.append(($0, $1)) }
        defer { CopySupport.sink = nil }

        let view = ProseTextView()
        let font = Self.bodyFont()
        let text = "To go."
        view.update(
            label: "",
            text: text,
            faint: false,
            selected: nil,
            font: font,
            labelFont: nil,
            rtl: false,
            dark: false,
            highContrast: false,
            open: { _, _, _ in }
        )
        let size = view.measure(width: 280)
        view.frame = CGRect(origin: .zero, size: size)
        let initialGeneration = view.layoutGeneration
        #expect(!view.hasTokenizedWords)
        #expect(!view.hasMaterializedAccessibilityActions)

        view.copyActions = [
            ProseCopyAction(title: "Copy meaning", text: text, announcement: "Copied meaning"),
        ]
        // Configuring copy actions must not trigger CoreText reflow or eager tokenization.
        #expect(view.layoutGeneration == initialGeneration)
        #expect(!view.hasTokenizedWords)
        #expect(!view.hasMaterializedAccessibilityActions)
        #expect(view.tapRecognizer.cancelsTouchesInView == false)
        #expect(view.tapRecognizer.delaysTouchesBegan == false)
        #expect(view.tapRecognizer.delaysTouchesEnded == false)

        // Copy stays first even when every word is short.
        let actions = try #require(view.accessibilityCustomActions)
        #expect(actions.map(\.name) == ["Copy meaning", "Look up To", "Look up go"])
        let copyAction = try #require(actions.first)
        let handler = try #require(copyAction.actionHandler)
        #expect(handler(copyAction))
        #expect(copied.count == 1)
        #expect(copied[0].0 == "To go.")
        #expect(copied[0].1 == "Copied meaning")

        // Native UIContextMenuInteraction is installed and provides a configuration.
        let interaction = try #require(view.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
        let config = view.contextMenuInteraction(interaction, configurationForMenuAtLocation: CGPoint(x: 10, y: 10))
        #expect(config != nil)
    }

    @Test func relatedWordsCopyCacheTracksListChangesAndInstallsMenu() throws {
        var copied: [(String, String?)] = []
        CopySupport.sink = { copied.append(($0, $1)) }
        defer { CopySupport.sink = nil }

        let view = RelatedWordsView()
        view.update(
            title: "Similar",
            words: ["calm", "peaceful"],
            hiddenCount: 2,
            titleFont: Self.subheadlineFont(),
            wordFont: Self.subheadlineFont(semibold: true),
            rtl: false,
            dark: false,
            highContrast: false,
            open: { _ in },
            expand: {}
        )
        _ = view.measure(width: 280)
        let firstLayout = try #require(view.currentLayout)
        let calmChip = try #require(firstLayout.chips.first { $0.kind == .word("calm") })
        let calmPoint = CGPoint(x: calmChip.rect.midX, y: calmChip.rect.midY)
        let initial = try #require(view.copyActions(at: calmPoint))
        #expect(initial.actions.map(\.text) == ["calm", "calm, peaceful"])

        // Changing the visible words refreshes both the joined copy text and AX elements.
        view.update(
            title: "Similar",
            words: ["calm", "peaceful", "tranquil"],
            hiddenCount: 1,
            titleFont: Self.subheadlineFont(),
            wordFont: Self.subheadlineFont(semibold: true),
            rtl: false,
            dark: false,
            highContrast: false,
            open: { _ in },
            expand: {}
        )
        _ = view.measure(width: 280)
        let updatedLayout = try #require(view.currentLayout)
        let updatedChip = try #require(updatedLayout.chips.first { $0.kind == .word("calm") })
        let updatedPoint = CGPoint(x: updatedChip.rect.midX, y: updatedChip.rect.midY)
        let updated = try #require(view.copyActions(at: updatedPoint))
        #expect(updated.actions.map(\.text) == ["calm", "calm, peaceful, tranquil"])

        // Changing the full list behind a collapsed group updates Copy all and AX.
        view.allWordsForCopy = ["calm", "peaceful", "tranquil", "placid"]
        let full = try #require(view.copyActions(at: updatedPoint))
        #expect(full.actions.map(\.text) == ["calm", "calm, peaceful, tranquil, placid"])
        let elements = try #require(view.accessibilityElements as? [UIAccessibilityElement])
        let firstElement = try #require(elements.first)
        let copyAll = try #require(firstElement.accessibilityCustomActions?.last)
        #expect(copyAll.name == "Copy all")
        let handler = try #require(copyAll.actionHandler)
        #expect(handler(copyAll))
        #expect(copied.last?.0 == "calm, peaceful, tranquil, placid")
        #expect(copied.last?.1 == "Copied all")

        // Clearing the full list falls back to the visible words without stale copy text.
        view.allWordsForCopy = nil
        let fallback = try #require(view.copyActions(at: updatedPoint))
        #expect(fallback.actions.map(\.text) == ["calm", "calm, peaceful, tranquil"])

        // A copy target that starts empty installs its context menu when data arrives.
        let menuView = RelatedWordsView()
        menuView.update(
            title: "Similar",
            words: [],
            hiddenCount: 0,
            titleFont: Self.subheadlineFont(),
            wordFont: Self.subheadlineFont(semibold: true),
            rtl: false,
            dark: false,
            highContrast: false,
            open: { _ in },
            expand: {}
        )
        #expect(menuView.interactions.compactMap { $0 as? UIContextMenuInteraction }.isEmpty)
        menuView.allWordsForCopy = ["calm"]
        #expect(menuView.interactions.contains { $0 is UIContextMenuInteraction })
    }

    @Test func relatedWordsCopyCoversSingleWordAllWordsAndAccessibility() throws {
        var copied: [(String, String?)] = []
        CopySupport.sink = { copied.append(($0, $1)) }
        defer { CopySupport.sink = nil }

        let view = RelatedWordsView()
        view.allWordsForCopy = ["calm", "peaceful", "tranquil", "placid"]
        view.update(
            title: "Similar",
            words: ["calm", "peaceful"],
            hiddenCount: 2,
            titleFont: Self.subheadlineFont(),
            wordFont: Self.subheadlineFont(semibold: true),
            rtl: false,
            dark: false,
            highContrast: false,
            open: { _ in },
            expand: {}
        )
        let size = view.measure(width: 280)
        view.frame = CGRect(origin: .zero, size: size)
        #expect(!view.hasMaterializedAccessibilityElements)

        let layout = try #require(view.currentLayout)
        let calmChip = try #require(layout.chips.first { $0.text == "calm" })
        let titleChip = try #require(layout.chips.first { $0.kind == .title })
        let moreChip = try #require(layout.chips.last)

        let wordTarget = try #require(view.copyActions(at: CGPoint(x: calmChip.rect.midX, y: calmChip.rect.midY)))
        #expect(wordTarget.actions.map(\.title) == ["Copy “calm”", "Copy all"])
        #expect(wordTarget.actions.map(\.text) == ["calm", "calm, peaceful, tranquil, placid"])

        let titleTarget = try #require(view.copyActions(at: CGPoint(x: titleChip.rect.midX, y: titleChip.rect.midY)))
        #expect(titleTarget.actions.map(\.title) == ["Copy all"])
        #expect(titleTarget.actions.map(\.text) == ["calm, peaceful, tranquil, placid"])

        // The "+N" expansion chip should never offer a context copy menu.
        #expect(view.copyActions(at: CGPoint(x: moreChip.rect.midX, y: moreChip.rect.midY)) == nil)

        // VoiceOver button elements keep exact labels and add copy actions lazily.
        let elements = try #require(view.accessibilityElements as? [UIAccessibilityElement])
        let firstElement = try #require(elements.first)
        #expect(firstElement.accessibilityLabel == "Similar: calm")
        let custom = try #require(firstElement.accessibilityCustomActions)
        #expect(custom.map(\.name) == ["Copy calm", "Copy all"])
        let copyAllHandler = try #require(custom.last?.actionHandler)
        #expect(copyAllHandler(custom[1]))
        #expect(copied.count == 1)
        #expect(copied[0].0 == "calm, peaceful, tranquil, placid")
    }
}
