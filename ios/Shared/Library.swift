import Foundation
import Observation
import Synchronization

/// Saved and recent words, newest first, kept in two JSON files that the app
/// and its action extension share safely across processes.
@MainActor @Observable
final class Library {
    nonisolated static let recentLimit = 200
    // A visit must finish before a later reload or Clear can read the file.
    private static let history = DispatchQueue(label: "Dictio.history", qos: .userInitiated)
    nonisolated private static let savedQueue = DispatchQueue(label: "Dictio.saved", qos: .userInitiated)
    nonisolated private static let pending = Mutex<[String: [String]]>([:])
    nonisolated private static let recentOutcomes = Mutex<[String: String?]>([:])
    nonisolated private static let savedState = Mutex<[String: SavedQueueState]>([:])

    private struct SavedQueueState: Sendable {
        var generation: UInt64 = 0
        var inFlight = 0
        var outcome: (generation: UInt64, result: SavedMutationResult)?
    }

    private(set) var saved: [String] = []
    @ObservationIgnored private var savedData: Data?
    @ObservationIgnored private var savedStamp: FileStamp?
    @ObservationIgnored private var savedBlocked = false
    private var highlights: Set<String> = []

    private(set) var recent: [String] = []
    private(set) var recordsRecent = true
    @ObservationIgnored private var recentBlocked = false

    /// Set when reading, migrating, or saving library files fails or detects damage.
    /// Assigning `nil` clears the visible message without allowing corrupt files to be overwritten.
    var storageIssue: String? {
        didSet {
            if storageIssue == nil {
                savedIssue = nil
                recentIssue = nil
            }
        }
    }
    @ObservationIgnored private var savedIssue: String?
    @ObservationIgnored private var recentIssue: String?

    @ObservationIgnored private let savedFile: URL
    @ObservationIgnored private let savedKey: String
    @ObservationIgnored private let recentFile: URL
    @ObservationIgnored private let recentKey: String
    @ObservationIgnored private let store: LibraryStore

    init(folder: URL? = nil) {
        let files = FileManager.default
        let usesDefaultFolder = folder == nil
        let resolvedFolder = folder
            ?? files.containerURL(forSecurityApplicationGroupIdentifier: "group.com.amanthanvi.dictio")
            ?? .applicationSupportDirectory
        let store = LibraryStore()
        self.store = store
        let dirIssue = store.ensureDirectory(at: resolvedFolder)
        savedFile = resolvedFolder.appendingPathComponent("saved.json")
        savedKey = savedFile.resolvingSymlinksInPath().standardizedFileURL.path
        recentFile = resolvedFolder.appendingPathComponent("recent.json")
        recentKey = recentFile.resolvingSymlinksInPath().standardizedFileURL.path

        var migrationSavedIssue: String?
        var migrationRecentIssue: String?
        if usesDefaultFolder, Bundle.main.bundleURL.pathExtension != "appex" {
            let legacy = URL.applicationSupportDirectory
            if legacy.resolvingSymlinksInPath().standardizedFileURL.path
                != resolvedFolder.resolvingSymlinksInPath().standardizedFileURL.path
            {
                let migrated = store.migrateIfNeeded(from: legacy, to: resolvedFolder, recentLimit: Self.recentLimit)
                migrationSavedIssue = migrated.savedIssue
                migrationRecentIssue = migrated.recentIssue
            }
        }

        if let dirIssue {
            savedBlocked = true
            recentBlocked = true
            savedIssue = dirIssue
            publishStorageIssue()
        } else {
            reload()
            if let migrationSavedIssue {
                savedIssue = migrationSavedIssue
                publishStorageIssue()
            }
            if let migrationRecentIssue {
                recentIssue = migrationRecentIssue
                publishStorageIssue()
            }
        }
    }

    internal init(folder: URL, legacyFolder: URL?, store: LibraryStore) {
        self.store = store
        let dirIssue = store.ensureDirectory(at: folder)
        savedFile = folder.appendingPathComponent("saved.json")
        savedKey = savedFile.resolvingSymlinksInPath().standardizedFileURL.path
        recentFile = folder.appendingPathComponent("recent.json")
        recentKey = recentFile.resolvingSymlinksInPath().standardizedFileURL.path

        var migrationSavedIssue: String?
        var migrationRecentIssue: String?
        if let legacyFolder,
           legacyFolder.resolvingSymlinksInPath().standardizedFileURL.path
            != folder.resolvingSymlinksInPath().standardizedFileURL.path
        {
            let migrated = store.migrateIfNeeded(from: legacyFolder, to: folder, recentLimit: Self.recentLimit)
            migrationSavedIssue = migrated.savedIssue
            migrationRecentIssue = migrated.recentIssue
        }

        if let dirIssue {
            savedBlocked = true
            recentBlocked = true
            savedIssue = dirIssue
            publishStorageIssue()
        } else {
            reload()
            if let migrationSavedIssue {
                savedIssue = migrationSavedIssue
                publishStorageIssue()
            }
            if let migrationRecentIssue {
                recentIssue = migrationRecentIssue
                publishStorageIssue()
            }
        }
    }

    /// Picks up changes made by the other process.
    func reload() {
        reloadSaved()
        reloadRecent()
    }

    func reloadSaved() {
        flushSavedIfNeeded()
        // Skip reading and decoding when the file stamp has not changed since the last clean load.
        if !savedBlocked, savedStamp != nil, store.fileStamp(at: savedFile) == savedStamp {
            return
        }
        switch store.loadSaved(from: savedFile) {
        case .absent:
            savedData = nil
            savedStamp = nil
            savedBlocked = false
            if !saved.isEmpty { saved = [] }
            if !highlights.isEmpty { highlights = [] }
            setSavedIssue(nil)
        case .loaded(let words, let data, let stamp):
            savedStamp = stamp
            savedBlocked = false
            if data != savedData {
                savedData = data
                if saved != words { saved = words }
                highlights = Set(words)
            }
            setSavedIssue(nil)
        case .corrupted(let message), .failed(let message):
            savedBlocked = true
            setSavedIssue(message)
        }
    }

    private func reloadRecent() {
        let outcome: FileReadResult<RecentSnapshot> = Self.history.sync {
            store.loadRecent(from: recentFile)
        }
        consumeAsyncRecentOutcome()
        switch outcome {
        case .absent:
            recentBlocked = false
            if !recent.isEmpty { recent = [] }
            if !recordsRecent { recordsRecent = true }
            setRecentIssue(nil)
        case .loaded(let snapshot, _, _):
            recentBlocked = false
            if recent != snapshot.words { recent = snapshot.words }
            let enabled = !snapshot.paused
            if recordsRecent != enabled { recordsRecent = enabled }
            setRecentIssue(nil)
        case .corrupted(let message), .failed(let message):
            recentBlocked = true
            setRecentIssue(message)
        }
    }

    /// Let queued visits and background saved updates finish before the app or the share sheet suspends.
    func finishVisits() {
        Self.history.sync {}
        consumeAsyncRecentOutcome()
        flushSavedIfNeeded()
    }

    func isSaved(_ word: String) -> Bool { highlights.contains(word) }

    func setSaved(_ word: String, _ on: Bool) {
        let key = savedKey
        let file = savedFile
        let store = store
        let result = Self.savedQueue.sync {
            let result = store.mutateSaved(in: file) { words in
                if let existing = words.firstIndex(of: word) {
                    if on && existing == 0 { return false }
                    words.removeAll { $0 == word }
                } else if !on {
                    return false
                }
                if on { words.insert(word, at: 0) }
                return true
            }
            Self.savedState.withLock { states in
                var state = states[key, default: SavedQueueState()]
                state.generation &+= 1
                state.outcome = nil
                states[key] = state
            }
            return result
        }
        applySavedMutation(result, rollbackOnFailure: false)
    }

    /// Updates Saved optimistically and persists off the main thread in strict FIFO order.
    /// Recommended for UI toggles when Saved may hold tens of thousands of entries.
    func setSavedInBackground(_ word: String, _ on: Bool) {
        let key = savedKey
        if !savedBlocked {
            if let existing = highlights.contains(word) ? saved.firstIndex(of: word) : nil {
                if on && existing == 0 {
                    let hasInFlight = Self.savedState.withLock { ($0[key]?.inFlight ?? 0) > 0 }
                    if !hasInFlight { return }
                }
                saved.removeAll { $0 == word }
                if !on { highlights.remove(word) }
            } else if !on {
                let hasInFlight = Self.savedState.withLock { ($0[key]?.inFlight ?? 0) > 0 }
                if !hasInFlight { return }
            } else {
                highlights.insert(word)
            }
            if on { saved.insert(word, at: 0) }
        }

        let gen = Self.savedState.withLock { states -> UInt64 in
            var state = states[key, default: SavedQueueState()]
            state.generation &+= 1
            state.inFlight += 1
            states[key] = state
            return state.generation
        }

        let file = savedFile
        let store = store
        Self.savedQueue.async { [weak self] in
            let result = store.mutateSaved(in: file) { words in
                if let existing = words.firstIndex(of: word) {
                    if on && existing == 0 { return false }
                    words.removeAll { $0 == word }
                } else if !on {
                    return false
                }
                if on { words.insert(word, at: 0) }
                return true
            }
            Self.savedState.withLock { states in
                var state = states[key, default: SavedQueueState()]
                state.inFlight = max(0, state.inFlight - 1)
                if gen >= (state.outcome?.generation ?? 0) {
                    state.outcome = (gen, result)
                }
                states[key] = state
            }
            Task { @MainActor [weak self] in
                self?.consumeAsyncSavedOutcome()
            }
        }
    }

    func record(_ word: String) {
        guard recordsRecent, !recentBlocked, recent.first != word else { return }
        var next = RecentSnapshot(words: recent)
        next.visit(word, limit: Self.recentLimit)
        recent = next.words
        // A burst of lookups needs one merge with the extension's history.
        // Take the batch before doing I/O so new arrivals queue the next write.
        let key = recentKey
        let first = Self.pending.withLock { pending in
            pending[key, default: []].append(word)
            return pending[key]?.count == 1
        }
        guard first else { return }
        let file = recentFile
        let store = store
        Self.history.async { [weak self] in
            let visits = Self.pending.withLock { $0.removeValue(forKey: key) ?? [] }
            let result = store.recordVisits(visits, in: file, limit: Self.recentLimit)
            let issue: String?
            switch result {
            case .failed(let message):
                issue = message
            case .updated, .unchanged, .paused:
                issue = nil
            }
            Self.recentOutcomes.withLock { $0[key] = issue }
            Task { @MainActor [weak self] in
                self?.consumeAsyncRecentOutcome()
            }
        }
    }

    func removeRecent(_ word: String) {
        mutateRecent { snapshot, existed in
            guard existed, snapshot.words.contains(word) else { return false }
            snapshot.words.removeAll { $0 == word }
            return true
        }
    }

    func clearRecent() {
        mutateRecent { snapshot, existed in
            if !existed && snapshot.words.isEmpty && !snapshot.paused {
                return false
            }
            if existed && snapshot.words.isEmpty {
                return false
            }
            snapshot.words = []
            return true
        }
    }

    func setRecordsRecent(_ on: Bool) {
        mutateRecent { snapshot, existed in
            if existed && snapshot.paused == !on { return false }
            snapshot.paused = !on
            return true
        }
    }

    /// Reads, validates, and atomically appends words from a local CSV or plain text file off the main thread.
    func importSaved(
        from url: URL,
        kind: SavedImportKind? = nil,
        availableWords: (@Sendable ([String]) -> Set<String>)? = nil
    ) async throws -> SavedImportReport {
        let detectedKind = kind ?? SavedImportKind.detect(url: url)
        let data = try await Task.detached(priority: .userInitiated) {
            try LibraryFormat.readBoundedData(from: url, maxBytes: LibraryFormat.maxImportBytes)
        }.value
        try Task.checkCancellation()
        return try await importSaved(data: data, kind: detectedKind, availableWords: availableWords)
    }

    /// Validates and atomically appends words from bounded CSV or plain text bytes off the main thread.
    func importSaved(
        data: Data,
        kind: SavedImportKind,
        availableWords: (@Sendable ([String]) -> Set<String>)? = nil
    ) async throws -> SavedImportReport {
        let parsed = try await Task.detached(priority: .userInitiated) {
            try LibraryFormat.parseImport(
                data: data,
                kind: kind,
                maxBytes: LibraryFormat.maxImportBytes,
                maxEntries: LibraryFormat.maxImportEntries
            )
        }.value
        try Task.checkCancellation()

        if parsed.isEmpty {
            return SavedImportReport(totalEntries: 0, added: 0, alreadySaved: 0, duplicateInFile: 0, unavailable: 0)
        }

        let currentSnapshot = saved
        let missingWords: Set<String>?
        if let availableWords {
            missingWords = await Task.detached(priority: .userInitiated) {
                Self.findUnavailableWords(parsed: parsed, existing: currentSnapshot, availableWords: availableWords)
            }.value
        } else {
            missingWords = nil
        }
        try Task.checkCancellation()

        let key = savedKey
        let file = savedFile
        let store = store
        let (result, committedGeneration) = await Task.detached(priority: .userInitiated) {
            Self.savedQueue.sync {
                let result = store.appendSaved(in: file, parsed: parsed, unavailableWords: missingWords)
                let gen = Self.savedState.withLock { states -> UInt64 in
                    var state = states[key, default: SavedQueueState()]
                    state.generation &+= 1
                    state.outcome = nil
                    states[key] = state
                    return state.generation
                }
                return (result, gen)
            }
        }.value

        let latestGeneration = Self.savedState.withLock { $0[key]?.generation ?? committedGeneration }
        let isLatest = latestGeneration == committedGeneration

        switch result {
        case .committed(let words, let bytes, let stamp, let report):
            if isLatest {
                savedBlocked = false
                savedData = bytes
                savedStamp = stamp
                if saved != words { saved = words }
                highlights = Set(words)
                setSavedIssue(nil)
            }
            return report
        case .unchanged(let words, let bytes, let stamp, let report):
            if isLatest {
                savedBlocked = false
                if let bytes { savedData = bytes }
                savedStamp = stamp
                if saved != words { saved = words }
                highlights = Set(words)
                setSavedIssue(nil)
            }
            return report
        case .failed(let message):
            savedBlocked = true
            setSavedIssue(message)
            throw SavedImportError.storageUnavailable(message)
        }
    }

    // MARK: - Private helpers

    private func applySavedMutation(_ result: SavedMutationResult, rollbackOnFailure: Bool) {
        switch result {
        case .updated(let words, let data, let stamp):
            savedBlocked = false
            savedData = data
            savedStamp = stamp
            if saved != words {
                saved = words
                highlights = Set(words)
            }
            setSavedIssue(nil)
        case .unchanged(let words, let data, let stamp):
            savedBlocked = false
            savedData = data
            if saved != words {
                saved = words
                highlights = Set(words)
            }
            savedStamp = stamp
            setSavedIssue(nil)
        case .failed(let message, let lastGood):
            savedBlocked = true
            if rollbackOnFailure {
                // A lock or read error precedes the store's snapshot. Restore
                // our last confirmed data in that case, never a pending toggle.
                let previous = lastGood ?? savedData.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
                var seen = Set<String>()
                saved = previous.filter { seen.insert($0).inserted }
                highlights = seen
            }
            setSavedIssue(message)
        }
    }

    private func flushSavedIfNeeded() {
        let needsSync = Self.savedState.withLock { ($0[savedKey]?.inFlight ?? 0) > 0 }
        if needsSync {
            Self.savedQueue.sync {}
        }
        consumeAsyncSavedOutcome()
    }

    private func consumeAsyncSavedOutcome() {
        let key = savedKey
        let maybeOutcome = Self.savedState.withLock { states -> SavedMutationResult? in
            guard var state = states[key], let outcome = state.outcome else { return nil }
            if outcome.generation == state.generation {
                state.outcome = nil
                states[key] = state
                return outcome.result
            }
            if case .failed = outcome.result {
                state.outcome = nil
                states[key] = state
                return outcome.result
            }
            return nil
        }
        guard let result = maybeOutcome else { return }
        applySavedMutation(result, rollbackOnFailure: true)
    }

    private func mutateRecent(_ transform: @escaping @Sendable (inout RecentSnapshot, Bool) -> Bool) {
        let file = recentFile
        let store = store
        let outcome = Self.history.sync {
            store.mutateRecent(in: file, transform)
        }
        consumeAsyncRecentOutcome()
        switch outcome {
        case .updated(let snapshot, _), .unchanged(let snapshot, _), .paused(let snapshot, _):
            recentBlocked = false
            if recent != snapshot.words { recent = snapshot.words }
            let enabled = !snapshot.paused
            if recordsRecent != enabled { recordsRecent = enabled }
            setRecentIssue(nil)
        case .failed(let message):
            recentBlocked = true
            setRecentIssue(message)
        }
    }

    private func consumeAsyncRecentOutcome() {
        let maybeOutcome = Self.recentOutcomes.withLock { $0.removeValue(forKey: recentKey) }
        guard let outcome = maybeOutcome else { return }
        if let message = outcome {
            recentBlocked = true
            setRecentIssue(message)
        } else {
            recentBlocked = false
            setRecentIssue(nil)
        }
    }

    private func setSavedIssue(_ message: String?) {
        savedIssue = message
        publishStorageIssue()
    }

    private func setRecentIssue(_ message: String?) {
        recentIssue = message
        publishStorageIssue()
    }

    private func publishStorageIssue() {
        let messages = [savedIssue, recentIssue].compactMap { $0 }
        let combined = messages.isEmpty ? nil : messages.joined(separator: " ")
        if storageIssue != combined {
            storageIssue = combined
        }
    }

    nonisolated private static func findUnavailableWords(
        parsed: [String],
        existing: [String],
        availableWords: @Sendable ([String]) -> Set<String>
    ) -> Set<String> {
        let candidates = LibraryFormat.planImport(parsed: parsed, existing: existing).newWords
        guard !candidates.isEmpty else { return [] }
        let lookupable = candidates.filter { !$0.contains("\n") && !$0.contains("\r") }
        var found = Set<String>()
        found.reserveCapacity(lookupable.count)
        let batchSize = 500
        var start = 0
        while start < lookupable.count {
            if Task.isCancelled { break }
            let end = min(start + batchSize, lookupable.count)
            found.formUnion(availableWords(Array(lookupable[start..<end])))
            start = end
        }
        var missing = Set<String>()
        for word in candidates where !found.contains(word) {
            missing.insert(word)
        }
        return missing
    }
}
