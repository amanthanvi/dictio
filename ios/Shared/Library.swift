import Foundation
import Observation

/// Saved and recent words, newest first, kept in two small files that the app
/// and its action extension share.
@MainActor @Observable
final class Library {
    static let recentLimit = 200

    private(set) var saved: [String] = []
    private(set) var recent: [String] = []
    private(set) var recordsRecent = true

    @ObservationIgnored private let savedFile: URL
    @ObservationIgnored private let recentFile: URL

    private struct Recent: Codable {
        var words: [String] = []
        var paused = false
    }

    init(folder: URL? = nil) {
        let files = FileManager.default
        let folder = folder
            ?? files.containerURL(forSecurityApplicationGroupIdentifier: "group.com.amanthanvi.Dictio")
            ?? .applicationSupportDirectory
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        savedFile = folder.appendingPathComponent("saved.json")
        recentFile = folder.appendingPathComponent("recent.json")
        reload()
    }

    /// Picks up changes made by the other process.
    func reload() {
        let saved: [String] = read(savedFile) ?? []
        let recent: Recent = read(recentFile) ?? Recent()
        if self.saved != saved { self.saved = saved }
        if self.recent != recent.words { self.recent = recent.words }
        recordsRecent = !recent.paused
    }

    func isSaved(_ word: String) -> Bool { saved.contains(word) }

    func setSaved(_ word: String, _ on: Bool) {
        reload()
        saved.removeAll { $0 == word }
        if on { saved.insert(word, at: 0) }
        write(saved, to: savedFile)
    }

    func record(_ word: String) {
        reload()
        guard recordsRecent, recent.first != word else { return }
        recent.removeAll { $0 == word }
        recent.insert(word, at: 0)
        recent = Array(recent.prefix(Self.recentLimit))
        writeRecent()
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
        write(Recent(words: recent, paused: !recordsRecent), to: recentFile)
        // Saved words belong in the owner's backup. What they looked up does not.
        var file = recentFile
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    private func read<T: Decodable>(_ file: URL) -> T? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func write(_ value: some Encodable, to file: URL) {
        try? JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
