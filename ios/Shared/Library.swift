import Foundation
import Observation

/// Newest first. The app and the action extension share these files and
/// re-read the current contents under lock before every mutation.
@MainActor @Observable
final class Library {
    nonisolated static let recentLimit = 200
    private static let history = LibraryQueue<String>("Dictio.history")
    private static let saves = LibraryQueue<SavedChange>("Dictio.saved")

    private(set) var saved: [String] = []
    private var highlights: Set<String> = []
    private(set) var recent: [String] = []
    private(set) var recordsRecent = true
    private(set) var savedReady = false
    private(set) var recentReady = false

    /// Dismissing an alert does not authorize overwriting a damaged file.
    var storageIssue: String? {
        didSet {
            if storageIssue == nil {
                savedState.acknowledge()
                recentState.acknowledge()
            }
        }
    }

    private let savedState = LibraryFile<SavedSnapshot>()
    private let recentState = LibraryFile<RecentSnapshot>()
    private let savedFile: URL
    private let recentFile: URL
    private let store: LibraryStore
    private let legacyFolder: URL?
    private let background: Bool
    @ObservationIgnored private var checkingRecent = false
    // One gap per visible Undo action, ordered even when adjacent words
    // disappear. Importing thousands of words doesn't create any more gaps.
    private struct Gap {
        weak var removal: SavedRemoval?
        var index: Int
    }
    @ObservationIgnored private var gaps: [Gap] = []

    convenience init(folder: URL? = nil, loadInBackground: Bool = false) {
        let group = folder ?? FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.amanthanvi.dictio"
        ) ?? .applicationSupportDirectory
        let migrate = folder == nil && Bundle.main.bundleURL.pathExtension != "appex"
        self.init(
            folder: group,
            legacyFolder: migrate ? .applicationSupportDirectory : nil,
            store: LibraryStore(),
            loadInBackground: loadInBackground
        )
    }

    init(folder: URL, legacyFolder: URL?, store: LibraryStore, loadInBackground: Bool = false) {
        self.store = store
        self.legacyFolder = legacyFolder
        background = loadInBackground
        savedFile = folder.appendingPathComponent("saved.json")
        recentFile = folder.appendingPathComponent("recent.json")
        load()
        if !background { finishVisits() }
    }

    /// Both streams queue reads behind earlier writes. Later edits queue
    /// behind the reads even if the other process is still holding a lock.
    func reloadInBackground() { load() }

    func reload() {
        load()
        finishVisits()
    }

    private func load() {
        let stamp = savedState.pending == 0 && !savedState.blocked ? savedState.confirmed?.stamp : nil
        let folder = savedFile.deletingLastPathComponent()
        let prepareSaved = !savedReady || savedState.blocked
        Self.saves.submit(to: savedState, reading: true) { [store, savedFile, legacyFolder] _ in
            var migrationIssue: String?
            if prepareSaved {
                if let issue = store.ensureDirectory(at: folder) {
                    return legacyFolder == nil ? .unreadable(issue) : .migrationFailed(issue)
                }
                if let legacyFolder, Self.different(legacyFolder, folder) {
                    migrationIssue = store.migrateSaved(from: legacyFolder.appendingPathComponent("saved.json"), to: savedFile)
                }
            }
            switch store.loadSaved(from: savedFile, unlessUnchanged: stamp) {
            case nil: return .unchanged
            case .absent:
                if let migrationIssue { return .migrationFailed(migrationIssue) }
                return .confirmed(SavedSnapshot([]))
            case .loaded(let words, _, let stamp):
                let current = SavedSnapshot(words, stamp)
                if let migrationIssue { return .failed(migrationIssue, lastGood: current) }
                return .confirmed(current)
            case .corrupted(let message), .failed(let message):
                if let migrationIssue { return .migrationFailed(migrationIssue) }
                return .unreadable(message)
            }
        } notify: { [weak self] in self?.receiveSaved() }

        checkingRecent = true
        let prepareRecent = !recentReady || recentState.blocked
        Self.history.submit(to: recentState, reading: true) { [store, recentFile, legacyFolder] _ in
            var migrationIssue: String?
            if prepareRecent {
                if let issue = store.ensureDirectory(at: folder) {
                    return legacyFolder == nil ? .unreadable(issue) : .migrationFailed(issue)
                }
                if let legacyFolder, Self.different(legacyFolder, folder) {
                    migrationIssue = store.migrateRecent(
                        from: legacyFolder.appendingPathComponent("recent.json"), to: recentFile, limit: Self.recentLimit
                    )
                }
            }
            switch store.loadRecent(from: recentFile) {
            case .absent:
                if let migrationIssue { return .migrationFailed(migrationIssue) }
                return .confirmed(RecentSnapshot())
            case .loaded(let snapshot, _, _):
                if let migrationIssue { return .failed(migrationIssue, lastGood: snapshot) }
                return .confirmed(snapshot)
            case .corrupted(let message), .failed(let message):
                if let migrationIssue { return .migrationFailed(migrationIssue) }
                return .unreadable(message)
            }
        } notify: { [weak self] in self?.receiveRecent() }
    }

    nonisolated private static func different(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().standardizedFileURL.path != b.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Synchronous barrier for initial loads and callers that need an immediate snapshot.
    func finishVisits() {
        if recentState.pending > 0 { Self.history.flush() }
        if savedState.pending > 0 { Self.saves.flush() }
        receiveRecent()
        receiveSaved()
    }

    /// Include imports that are still parsing, and edits submitted while
    /// suspended at a previous barrier. Pure reads never delay dismissal.
    func finishPendingWrites() async {
        let writes = [recentState.writes, savedState.writes]
        while let group = writes.first(where: { $0.wait(timeout: .now()) == .timedOut }) {
            await withCheckedContinuation { continuation in
                group.notify(queue: .main) { continuation.resume() }
            }
        }
        receiveRecent()
        receiveSaved()
    }

    #if os(iOS)
    /// A swipe can dismiss the extension without going through Close. Give
    /// durable writes time to finish without blocking UIKit or the host.
    func finishExtensionWrites() {
        let pending = [recentState.writes, savedState.writes].filter { $0.wait(timeout: .now()) == .timedOut }
        guard !pending.isEmpty else { return }
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Save words") { expired in
            if !expired { for group in pending { group.wait() } }
        }
    }
    #endif

    func isSaved(_ word: String) -> Bool { highlights.contains(word) }

    func setSaved(_ word: String, _ on: Bool) {
        setSavedInBackground(word, on)
        Self.saves.flush()
        receiveSaved()
    }

    func setSavedInBackground(_ word: String, _ on: Bool) {
        if !savedState.blocked, !on || saved.first != word {
            if highlights.contains(word), let index = saved.firstIndex(of: word) {
                removeRow(at: index)
            }
            if on {
                gaps.removeAll { $0.removal == nil || $0.removal?.word == word }
                for i in gaps.indices { gaps[i].index += 1 }
                saved.insert(word, at: 0)
                highlights.insert(word)
            }
        }
        persist(SavedChange(word: word, on: on))
    }

    @MainActor final class SavedRemoval {
        let word: String
        // Share the last confirmed list until this Undo action goes away.
        fileprivate var confirmed: SavedRestoration?
        fileprivate init(_ word: String) { self.word = word }
    }

    private func removeRow(at index: Int, for removal: SavedRemoval? = nil) {
        highlights.remove(saved.remove(at: index))
        guard removal != nil || !gaps.isEmpty else { return }
        gaps.removeAll { $0.removal == nil }
        let slot = gaps.firstIndex { $0.index > index } ?? gaps.count
        for i in slot..<gaps.count { gaps[i].index -= 1 }
        if let removal { gaps.insert(Gap(removal: removal, index: index), at: slot) }
    }

    /// The file may be readable again since the last failure. If not, the
    /// second look reports it again, even after the reader dismissed it.
    private func canEditSaved() -> Bool {
        if savedState.blocked { reload() }
        return !savedState.blocked
    }

    func removeSaved(_ word: String) -> SavedRemoval? {
        guard canEditSaved(), let index = saved.firstIndex(of: word) else { return nil }
        let removal = SavedRemoval(word)
        removeRow(at: index, for: removal)
        persist(SavedChange(word: word, on: false))
        return removal
    }

    /// False if the words can't be read right now, so the action can stay.
    @discardableResult
    func undo(_ removal: SavedRemoval) -> Bool {
        guard canEditSaved() else { return false }
        guard !highlights.contains(removal.word),
              let slot = gaps.firstIndex(where: { $0.removal === removal }) else { return true }
        let index = gaps.remove(at: slot).index
        for i in slot..<gaps.count { gaps[i].index += 1 }
        let restoration = SavedRestoration(words: saved, index: index)
        saved.insert(removal.word, at: index)
        highlights.insert(removal.word)
        persist(SavedChange(word: removal.word, on: true, restoring: restoration, confirmed: removal.confirmed))
        return true
    }

    private func persist(_ change: SavedChange) {
        Self.saves.submit(to: savedState, change: change) { [store, savedFile] changes in
            let result = store.mutateSaved(in: savedFile) { words in
                var changed = false
                for edit in changes {
                    if edit.apply(to: &words) { changed = true }
                }
                return changed
            }
            switch result {
            case .updated(let words, _, let stamp), .unchanged(let words, _, let stamp):
                return .confirmed(SavedSnapshot(words, stamp))
            case .failed(let message, let previous):
                if let previous { return .failed(message, lastGood: SavedSnapshot(previous)) }
                return .unreadable(message)
            }
        } notify: { [weak self] in self?.receiveSaved() }
    }

    func record(_ word: String) {
        guard recordsRecent, !recentState.blocked else { return }
        // During launch and foreground reloads the privacy setting on disk
        // may differ. Don't display a visit until the store has checked it.
        if !checkingRecent, recent.first != word {
            var snapshot = RecentSnapshot(words: recent)
            snapshot.visit(word, limit: Self.recentLimit)
            recent = snapshot.words
        }
        Self.history.submit(to: recentState, change: word) { [store, recentFile] visits in
            store.recordVisits(visits, in: recentFile, limit: Self.recentLimit).update
        } notify: { [weak self] in self?.receiveRecent() }
    }

    func removeRecent(_ word: String) {
        mutateRecent { $0.words.removeAll { $0 == word } }
    }

    func clearRecent() {
        mutateRecent(clearingHistory: true) { $0.words.removeAll() }
    }

    func setRecordsRecent(_ on: Bool) {
        mutateRecent { $0.paused = !on }
    }

    private func mutateRecent(clearingHistory: Bool = false, _ edit: @escaping @Sendable (inout RecentSnapshot) -> Void) {
        if !recentState.blocked {
            var snapshot = RecentSnapshot(words: recent, paused: !recordsRecent)
            edit(&snapshot)
            display(snapshot)
        }
        Self.history.submit(to: recentState) { [store, recentFile, legacyFolder] _ in
            let result = store.mutateRecent(in: recentFile) { snapshot, _ in
                let previous = snapshot
                edit(&snapshot)
                return previous != snapshot
            }.update
            // A confirmed Clear covers the old private copy too. Preserve its
            // recording preference and leave a damaged source untouched.
            if clearingHistory, case .confirmed(let snapshot) = result,
               let legacyFolder, Self.different(legacyFolder, recentFile.deletingLastPathComponent()),
               let issue = store.clearLegacyHistory(in: legacyFolder) {
                return .failed(issue, lastGood: snapshot)
            }
            return result
        } notify: { [weak self] in self?.receiveRecent() }
        if !background {
            Self.history.flush()
            receiveRecent()
        }
    }

    private func receiveSaved() {
        let value = savedState.drain()
        if savedState.pending == 0 {
            if !savedReady { savedReady = true }
            if let value {
                let changed = value.words != saved
                if !gaps.isEmpty { reconcileGaps(with: value, changed: changed) }
                if changed {
                    saved = value.words
                    highlights = value.highlights
                }
            } else if savedState.confirmed == nil, !saved.isEmpty {
                saved = []
                highlights = []
                gaps.removeAll()
            }
        }
        publishIssue()
    }

    private func reconcileGaps(with value: SavedSnapshot, changed: Bool) {
        gaps.removeAll { gap in
            guard let removal = gap.removal else { return true }
            return value.highlights.contains(removal.word)
        }
        // All confirmed gaps share the most recently published snapshot.
        let rollback = changed && gaps.lazy.compactMap { $0.removal?.confirmed }.first?.words == value.words
        lazy var positions = SavedRestoration.positions(from: saved, to: value.words)
        var previous = 0
        for i in gaps.indices {
            guard let removal = gaps[i].removal else { continue }
            if changed {
                let original = rollback ? removal.confirmed?.index : nil
                gaps[i].index = max(previous, original ?? positions[gaps[i].index])
            }
            previous = gaps[i].index
            removal.confirmed = SavedRestoration(words: value.words, index: previous)
        }
    }

    private func receiveRecent() {
        let value = recentState.drain()
        if recentState.pending == 0 {
            checkingRecent = false
            if !recentReady { recentReady = true }
            if let value { display(value) }
            else if recentState.confirmed == nil { display(RecentSnapshot(paused: true)) }
        }
        publishIssue()
    }

    private func display(_ snapshot: RecentSnapshot) {
        if snapshot.words != recent { recent = snapshot.words }
        if recordsRecent == snapshot.paused { recordsRecent = !snapshot.paused }
    }

    private func publishIssue() {
        let messages = [savedState.issue, recentState.issue].compactMap { $0 }
        let combined = messages.isEmpty ? nil : messages.joined(separator: " ")
        if storageIssue != combined { storageIssue = combined }
    }

    /// Reads, validates, and atomically appends words from a local CSV or plain text file off the main thread.
    func importSaved(
        from url: URL,
        kind: SavedImportKind? = nil,
        availableWords: (@Sendable ([String]) -> Set<String>)? = nil
    ) async throws -> SavedImportReport {
        savedState.writes.enter()
        defer { savedState.writes.leave() }
        let (data, detectedKind) = try await Task.detached(priority: .userInitiated) {
            try LibraryFormat.readImport(from: url, kind: kind)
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
        savedState.writes.enter()
        defer { savedState.writes.leave() }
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

        // Validate every unique candidate. A word already on screen may
        // disappear before commit (another process, or a failed toggle).
        let missingWords: Set<String>?
        if let availableWords {
            missingWords = await Task.detached(priority: .userInitiated) {
                Self.findUnavailableWords(parsed: parsed, availableWords: availableWords)
            }.value
        } else {
            missingWords = nil
        }
        try Task.checkCancellation()

        let result: ImportCommitResult = await Self.saves.commit(to: savedState) { [store, savedFile] failure in
            if let failure { return (.unreadable(failure), .failed(message: failure, lastGood: nil)) }
            let result = store.appendSaved(in: savedFile, parsed: parsed, unavailableWords: missingWords)
            switch result {
            case .committed(let words, _, let stamp, _), .unchanged(let words, _, let stamp, _):
                return (.confirmed(SavedSnapshot(words, stamp)), result)
            case .failed(let message, let previous):
                guard let previous else { return (.unreadable(message), result) }
                return (.failed(message, lastGood: SavedSnapshot(previous)), result)
            }
        }
        receiveSaved()
        switch result {
        case .committed(_, _, _, let report), .unchanged(_, _, _, let report): return report
        case .failed(let message, _): throw SavedImportError.storageUnavailable(message)
        }
    }

    nonisolated private static func findUnavailableWords(
        parsed: [String],
        availableWords: @Sendable ([String]) -> Set<String>
    ) -> Set<String> {
        let candidates = Set(parsed)
        guard !candidates.isEmpty else { return [] }
        var lookupable = candidates.compactMap { $0.contains(where: \.isNewline) ? nil : $0 }
        let batchSize = 500
        if lookupable.count > batchSize {
            // Nearby words share compressed blocks. Group the lookup copy by
            // a short, case-folded prefix, leaving the import in file order.
            lookupable = lookupable.map { ($0.prefix(6).lowercased(), $0) }
                .sorted { $0.0 < $1.0 }.map(\.1)
        }
        var found = Set<String>()
        found.reserveCapacity(lookupable.count)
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

/// Apply the same insertion to the latest list under the file lock. A
/// second window or the extension may have edited either side in the meantime.
private struct SavedRestoration: Sendable {
    let words: [String]
    let index: Int

    func position(in latest: [String], confirmed: Self?) -> Int {
        // Removing and re-saving a neighbour can leave the same words on
        // disk with the gap now on the other side of that neighbour.
        if words == latest { return index }
        // A failed edit can put a removed neighbour back on either side.
        if let confirmed, confirmed.words == latest { return confirmed.index }
        return Self.positions(from: words, to: latest)[index]
    }

    // Saves prepend and imports append. In between, surviving words keep
    // their relative order, so match the longest such run in the latest list.
    static func positions(from words: [String], to latest: [String]) -> [Int] {
        func align(from start: Int) -> [Int] {
            var next = start
            var result = [start]
            result.reserveCapacity(words.count + 1)
            for word in words {
                if next < latest.count, word == latest[next] { next += 1 }
                result.append(next)
            }
            return result
        }

        // Avoid indexing a large list for common saves, removals and imports.
        // A run covering a majority cannot be beaten by another run.
        if let first = words.first, let start = latest.firstIndex(of: first) {
            let result = align(from: start)
            if result[words.count] - start > min(words.count, latest.count) / 2 { return result }
        }

        let offsets = Dictionary(zip(words, words.indices), uniquingKeysWith: { first, _ in first })
        var previous = Int.max, start = 0, best = 0, longest = 0
        for (i, word) in latest.enumerated() {
            guard let old = offsets[word] else { previous = .max; continue }
            if old <= previous { start = i }
            previous = old
            // Equal runs are indistinguishable. Prefer new saves at the front.
            if i - start + 1 >= longest {
                longest = i - start + 1
                best = start
            }
        }
        return align(from: best)
    }
}

private struct SavedChange: Sendable {
    let word: String
    let on: Bool
    var restoring: SavedRestoration?
    var confirmed: SavedRestoration?

    func apply(to words: inout [String]) -> Bool {
        if let restoring {
            guard !words.contains(word) else { return false }
            words.insert(word, at: restoring.position(in: words, confirmed: confirmed))
            return true
        }
        if let existing = words.firstIndex(of: word) {
            if on && existing == 0 { return false }
            words.remove(at: existing)
        } else if !on {
            return false
        }
        if on { words.insert(word, at: 0) }
        return true
    }
}

private struct SavedSnapshot: Sendable {
    let words: [String]
    let highlights: Set<String>
    let stamp: FileStamp?

    init(_ words: [String], _ stamp: FileStamp? = nil) {
        self.words = words
        self.highlights = Set(words)
        self.stamp = stamp
    }
}

private extension RecentMutationResult {
    var update: LibraryFile<RecentSnapshot>.Update {
        switch self {
        case .updated(let snapshot, _), .unchanged(let snapshot, _), .paused(let snapshot, _):
            return .confirmed(snapshot)
        case .failed(let message, let previous):
            if let previous { return .failed(message, lastGood: previous) }
            return .unreadable(message)
        }
    }
}
