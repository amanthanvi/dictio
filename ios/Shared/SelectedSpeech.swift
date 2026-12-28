import AVFoundation
import Foundation
import Observation
import SwiftUI

/// Pure speech eligibility and offline English voice selection logic.
enum SelectedSpeech {
    struct VoiceDescriptor: Equatable, Sendable {
        let identifier: String
        let language: String
        let quality: Int
        let isNovelty: Bool
        let isPersonal: Bool
        let isInstalled: Bool

        init(
            identifier: String,
            language: String,
            quality: Int = AVSpeechSynthesisVoiceQuality.default.rawValue,
            isNovelty: Bool = false,
            isPersonal: Bool = false,
            isInstalled: Bool = true
        ) {
            self.identifier = identifier
            self.language = language
            self.quality = quality
            self.isNovelty = isNovelty
            self.isPersonal = isPersonal
            self.isInstalled = isInstalled
        }
    }

    /// Returns `true` only when the entry has an unambiguous pronunciation.
    /// Heteronyms such as "lead", "bow", and "read" keep per-part IPA and are never spoken.
    nonisolated static func canSpeak(_ page: Page) -> Bool {
        guard !page.word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard page.entry.words.allSatisfy({ $0.parts.allSatisfy(\.ipa.isEmpty) }) else { return false }
        let regions = page.entry.ipa.map(\.region)
        return Set(regions).count == regions.count
    }

    /// Extracts primary language and optional region/variant tag in normalized lowercase form
    /// (for example `"en_GB"` or `"en-Latn-GB"` -> `"en-gb"`).
    nonisolated static func normalizedLanguageTag(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let base = trimmed.split(separator: "@", maxSplits: 1).first.map(String.init) ?? trimmed
        let parts = base
            .replacingOccurrences(of: "_", with: "-")
            .split(separator: "-")
            .map { $0.lowercased() }
        guard let language = parts.first, !language.isEmpty else { return nil }
        guard parts.count > 1 else { return language }
        // Skip 4-letter ISO 15924 script subtags (e.g. "Latn") when identifying region/variant.
        let rest = parts.dropFirst().filter { !($0.count == 4 && $0.allSatisfy(\.isLetter)) }
        guard let region = rest.first, !region.isEmpty else { return language }
        return "\(language)-\(region)"
    }

    nonisolated static func isEnglishTag(_ raw: String) -> Bool {
        guard let normalized = normalizedLanguageTag(raw) else { return false }
        return normalized == "en" || normalized.hasPrefix("en-")
    }

    /// Ordered, deduplicated English BCP-47 tags honoring current voice language,
    /// preferred languages, region preference, and standard offline fallbacks.
    nonisolated static func preferredEnglishTags(
        currentLanguage: String?,
        preferredLanguages: [String],
        regionCode: String?
    ) -> [String] {
        var tags: [String] = []
        func add(_ raw: String?) {
            guard let raw, let normalized = normalizedLanguageTag(raw), isEnglishTag(normalized) else { return }
            if !tags.contains(normalized) {
                tags.append(normalized)
            }
            // Add close regional fallbacks for English regions that rarely ship a standalone TTS voice.
            if normalized == "en-ca", !tags.contains("en-us") {
                tags.append("en-us")
            } else if normalized == "en-nz" {
                if !tags.contains("en-au") { tags.append("en-au") }
                if !tags.contains("en-gb") { tags.append("en-gb") }
            } else if normalized == "en-sg" || normalized == "en-hk" || normalized == "en-my" || normalized == "en-uk" {
                if !tags.contains("en-gb") { tags.append("en-gb") }
            }
        }

        add(currentLanguage)
        for lang in preferredLanguages {
            add(lang)
        }
        if let region = regionCode?.trimmingCharacters(in: .whitespacesAndNewlines), !region.isEmpty {
            add("en-\(region)")
        }
        add("en-US")
        add("en-GB")
        if !tags.contains("en") {
            tags.append("en")
        }
        return tags
    }

    /// Selects the best installed offline English voice, preferring the reader's region and
    /// highest installed quality, then falling back to the system voice resolver if needed.
    nonisolated static func pickVoice(
        installed: [VoiceDescriptor],
        preferredTags: [String],
        systemFallback: (_ tag: String) -> VoiceDescriptor?
    ) -> VoiceDescriptor? {
        let eligible = installed.filter(isEligible)

        for tag in preferredTags {
            let matches: [VoiceDescriptor]
            if tag == "en" {
                matches = eligible
            } else {
                matches = eligible.filter { normalizedLanguageTag($0.language) == tag }
            }
            guard !matches.isEmpty else { continue }
            let bestQuality = matches.map(\.quality).max() ?? 0
            let topTier = matches.filter { $0.quality == bestQuality }
            if let systemVoice = systemFallback(tag),
               isEligible(systemVoice),
               let matchedSystem = topTier.first(where: { $0.identifier == systemVoice.identifier })
            {
                return matchedSystem
            }
            return topTier.first
        }

        if let bestAnyEnglish = eligible.max(by: { $0.quality < $1.quality }) {
            return bestAnyEnglish
        }

        // Fallback when `speechVoices()` is unavailable or empty on the host runtime.
        for tag in preferredTags {
            if let fallback = systemFallback(tag), isEligible(fallback) {
                return fallback
            }
        }
        return nil
    }

    private nonisolated static func isEligible(_ voice: VoiceDescriptor) -> Bool {
        voice.isInstalled && !voice.isNovelty && !voice.isPersonal && isEnglishTag(voice.language)
    }

    nonisolated static func descriptor(
        for voice: AVSpeechSynthesisVoice,
        installed: Bool
    ) -> VoiceDescriptor {
        VoiceDescriptor(
            identifier: voice.identifier,
            language: voice.language,
            quality: voice.quality.rawValue,
            isNovelty: voice.voiceTraits.contains(.isNoveltyVoice),
            isPersonal: voice.voiceTraits.contains(.isPersonalVoice),
            isInstalled: installed
        )
    }
}

/// Shared offline speech controller. Resolves installed voices off the main thread and
/// creates `AVSpeechSynthesizer` lazily on a serial worker only when the reader asks to hear a word.
@MainActor @Observable
final class EntrySpeaker {
    enum Availability: Equatable {
        case unknown
        case ready
        case unavailable
    }

    static let shared = EntrySpeaker()

    private(set) var availability: Availability = .unknown

    @ObservationIgnored private var cachedVoice: AVSpeechSynthesisVoice?
    @ObservationIgnored private var probeTask: Task<AVSpeechSynthesisVoice?, Never>?
    @ObservationIgnored private var activeOwner: UUID?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var voiceChangeObserver: NSObjectProtocol?
    @ObservationIgnored private let discover: @Sendable () async -> AVSpeechSynthesisVoice?

    @ObservationIgnored private static let worker = DispatchQueue(label: "Dictio.speech", qos: .userInitiated)
    @ObservationIgnored private let engine = SynthesizerBox()

    private final class SynthesizerBox: @unchecked Sendable {
        var synthesizer: AVSpeechSynthesizer?
    }

    init(discover: @escaping @Sendable () async -> AVSpeechSynthesisVoice?) {
        self.discover = discover
    }

    private convenience init() {
        self.init(discover: Self.discoverVoice)
        voiceChangeObserver = NotificationCenter.default.addObserver(
            forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.invalidateVoiceCache()
            }
        }
    }

    func warmUpIfNeeded() {
        guard availability == .unknown, probeTask == nil else { return }
        startProbe()
    }

    /// Claim the tap synchronously. A page can disappear before voice discovery
    /// finishes, and several taps can be waiting on the same probe.
    @discardableResult
    func request(_ word: String, owner: UUID, onUnavailable: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        if let activeOwner { stopIfOwned(by: activeOwner) }
        activeOwner = owner
        let task = Task {
            guard !Task.isCancelled else { return }
            let voice = await installedVoice()
            guard !Task.isCancelled else { return }
            pending = nil
            guard let voice else {
                activeOwner = nil
                onUnavailable()
                return
            }
            play(word.trimmingCharacters(in: .whitespacesAndNewlines), voice: voice)
        }
        pending = task
        return task
    }

    private func installedVoice() async -> AVSpeechSynthesisVoice? {
        if let candidate = cachedVoice {
            let verified = await Self.verifyInstalled(candidate)
            guard !Task.isCancelled else { return nil }
            if let verified { return verified }
            if cachedVoice === candidate {
                cachedVoice = nil
                availability = .unknown
            }
        }
        guard availability != .unavailable else { return nil }
        return await (probeTask ?? startProbe()).value
    }

    private func play(_ word: String, voice: AVSpeechSynthesisVoice) {
        let box = engine
        Self.worker.async {
            let synthesizer = box.synthesizer ?? {
                let created = AVSpeechSynthesizer()
                #if os(iOS)
                created.usesApplicationAudioSession = false
                #endif
                box.synthesizer = created
                return created
            }()
            let utterance = AVSpeechUtterance(string: word)
            utterance.voice = voice
            synthesizer.speak(utterance)
        }
    }

    func stopIfOwned(by owner: UUID) {
        guard activeOwner == owner else { return }
        activeOwner = nil
        if let pending {
            pending.cancel()
            self.pending = nil
            return
        }
        let box = engine
        Self.worker.async {
            box.synthesizer?.stopSpeaking(at: .immediate)
        }
    }

    private func invalidateVoiceCache() {
        if pending != nil, let activeOwner { stopIfOwned(by: activeOwner) }
        probeTask?.cancel()
        probeTask = nil
        cachedVoice = nil
        availability = .unknown
    }

    @discardableResult
    private func startProbe() -> Task<AVSpeechSynthesisVoice?, Never> {
        let task: Task<AVSpeechSynthesisVoice?, Never> = Task {
            let voice = await discover()
            guard !Task.isCancelled else { return nil }
            self.cachedVoice = voice
            self.availability = voice != nil ? .ready : .unavailable
            self.probeTask = nil
            return voice
        }
        probeTask = task
        return task
    }

    @concurrent nonisolated private static func verifyInstalled(
        _ voice: AVSpeechSynthesisVoice
    ) async -> AVSpeechSynthesisVoice? {
        AVSpeechSynthesisVoice(identifier: voice.identifier)
    }

    nonisolated static func bcp47Tag(for normalized: String) -> String {
        let parts = normalized.split(separator: "-")
        guard parts.count >= 2 else { return normalized }
        return "\(parts[0])-\(parts[1].uppercased())"
    }

    @concurrent nonisolated private static func discoverVoice() async -> AVSpeechSynthesisVoice? {
        guard !Task.isCancelled else { return nil }
        let current = AVSpeechSynthesisVoice.currentLanguageCode()
        let preferred = SelectedSpeech.preferredEnglishTags(
            currentLanguage: current,
            preferredLanguages: Locale.preferredLanguages,
            regionCode: Locale.current.region?.identifier
        )

        var byIdentifier: [String: AVSpeechSynthesisVoice] = [:]
        var descriptors: [SelectedSpeech.VoiceDescriptor] = []
        let allVoices = AVSpeechSynthesisVoice.speechVoices()
        descriptors.reserveCapacity(allVoices.count)

        for voice in allVoices {
            guard SelectedSpeech.isEnglishTag(voice.language) else { continue }
            let installed = AVSpeechSynthesisVoice(identifier: voice.identifier) != nil
            byIdentifier[voice.identifier] = voice
            descriptors.append(SelectedSpeech.descriptor(for: voice, installed: installed))
        }

        let chosen = SelectedSpeech.pickVoice(
            installed: descriptors,
            preferredTags: preferred
        ) { tag in
            guard let fallback = AVSpeechSynthesisVoice(language: bcp47Tag(for: tag)) else { return nil }
            byIdentifier[fallback.identifier] = fallback
            return SelectedSpeech.descriptor(for: fallback, installed: true)
        }

        guard let chosen else { return nil }
        return byIdentifier[chosen.identifier]
            ?? AVSpeechSynthesisVoice(identifier: chosen.identifier)
            ?? AVSpeechSynthesisVoice(language: chosen.language)
    }
}
