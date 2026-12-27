import Foundation
import Observation

/// Saved and recent words, newest first, kept in two small files that the app
/// and its action extension share.
@MainActor @Observable
final class Library {
    nonisolated static let recentLimit = 200
    // A visit must finish before a later reload or Clear can read the file.
    private static let history = DispatchQueue(label: "Dictio.history", qos: .userInitiated)

    private(set) var saved: [String] = [] {
        didSet { highlights = Set(saved) }
    }
    private var highlights: Set<String> = []
    private(set) var recent: [String] = []
    private(set) var recordsRecent = true

    @ObservationIgnored private let savedFile: URL
    @ObservationIgnored private let recentFile: URL

    private struct Recent: Codable {
        var words: [String] = []
        var paused = false

        mutating func visit(_ word: String) {
            words.removeAll { $0 == word }
            words.insert(word, at: 0)
            if words.count > recentLimit { words.removeLast(words.count - recentLimit) }
        }
    }

    init(folder: URL? = nil) {
        let files = FileManager.default
        let folder = folder
            ?? files.containerURL(forSecurityApplicationGroupIdentifier: "group.com.amanthanvi.dictio")
            ?? .applicationSupportDirectory
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        savedFile = folder.appendingPathComponent("saved.json")
        recentFile = folder.appendingPathComponent("recent.json")
        reload()
    }

    /// Picks up changes made by the other process.
    func reload() {
        let saved: [String] = Self.read(savedFile) ?? []
        let recent: Recent = Self.history.sync { Self.read(recentFile) ?? Recent() }
        if self.saved != saved { self.saved = saved }
        if self.recent != recent.words { self.recent = recent.words }
        recordsRecent = !recent.paused
    }

    /// Let queued visits finish before the app or the share sheet suspends.
    func finishVisits() { Self.history.sync {} }

    func isSaved(_ word: String) -> Bool { highlights.contains(word) }

    func setSaved(_ word: String, _ on: Bool) {
        reload()
        var next = saved.filter { $0 != word }
        if on { next.insert(word, at: 0) }
        saved = next
        Self.write(saved, to: savedFile)
    }

    func record(_ word: String) {
        guard recordsRecent, recent.first != word else { return }
        var next = Recent(words: recent)
        next.visit(word)
        recent = next.words
        // Update the list immediately. Merge the visit with the latest on-disk
        // history off the navigation path, including visits from the extension.
        Self.history.async { [recentFile] in
            var stored: Recent = Self.read(recentFile) ?? Recent()
            guard !stored.paused, stored.words.first != word else { return }
            stored.visit(word)
            Self.persist(stored, to: recentFile)
        }
    }

    func removeRecent(_ word: String) {
        reload()
        recent.removeAll { $0 == word }
        writeRecent()
    }

    func clearRecent() {
        reload()
        recent = []
        writeRecent()
    }

    func setRecordsRecent(_ on: Bool) {
        reload()
        recordsRecent = on
        writeRecent()
    }

    private func writeRecent() {
        let snapshot = Recent(words: recent, paused: !recordsRecent)
        Self.history.sync { Self.persist(snapshot, to: recentFile) }
    }

    nonisolated private static func persist(_ snapshot: Recent, to recentFile: URL) {
        write(snapshot, to: recentFile)
        // Saved words belong in the owner's backup. What they looked up does not.
        var file = recentFile
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    nonisolated private static func read<T: Decodable>(_ file: URL) -> T? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    nonisolated private static func write(_ value: some Encodable, to file: URL) {
        try? JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
