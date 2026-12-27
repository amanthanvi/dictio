import Darwin
import Foundation
import Testing
@testable import Dictio

@MainActor
struct LibraryStorageTests {
    private func makeFolder() -> URL {
        let url = URL.temporaryDirectory.appending(path: "dictio-store-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func absentFilesAreNotErrorsAndClearIssueWorks() {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let library = Library(folder: folder)
        #expect(library.saved.isEmpty)
        #expect(library.recent.isEmpty)
        #expect(library.recordsRecent)
        #expect(library.storageIssue == nil)

        // Assigning nil to storageIssue is safe and keeps state clean.
        library.storageIssue = nil
        #expect(library.storageIssue == nil)
    }

    @Test func corruptSavedFileIsPreservedAndBlocksSilentOverwrite() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let savedFile = folder.appendingPathComponent("saved.json")
        let corrupt = Data("{not valid json".utf8)
        try corrupt.write(to: savedFile)

        let library = Library(folder: folder)
        #expect(library.saved.isEmpty)
        #expect(library.storageIssue != nil)
        #expect(library.storageIssue?.contains(folder.path) == false)

        // Dismissing the message must NOT allow overwriting the corrupt file.
        library.storageIssue = nil
        #expect(library.storageIssue == nil)

        library.setSaved("ephemeral", true)
        #expect(library.saved.isEmpty)
        #expect(!library.isSaved("ephemeral"))
        #expect(library.storageIssue != nil)
        #expect(try Data(contentsOf: savedFile) == corrupt)

        // Recent remains independent and works while saved is corrupt.
        library.record("serendipity")
        library.finishVisits()
        #expect(library.recent == ["serendipity"])
    }

    @Test func truncatedZeroByteFileIsTreatedAsCorrupt() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let savedFile = folder.appendingPathComponent("saved.json")
        let recentFile = folder.appendingPathComponent("recent.json")
        try Data().write(to: savedFile)
        try Data().write(to: recentFile)

        let library = Library(folder: folder)
        #expect(library.storageIssue != nil)

        library.setSaved("keep", true)
        library.record("visit")
        library.finishVisits()

        #expect(try Data(contentsOf: savedFile).isEmpty)
        #expect(try Data(contentsOf: recentFile).isEmpty)
    }

    @Test func corruptRecentFileIsPreservedWithoutAffectingSaved() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let recentFile = folder.appendingPathComponent("recent.json")
        let corrupt = Data("{\"words\": [123]}".utf8)
        try corrupt.write(to: recentFile)

        let library = Library(folder: folder)
        #expect(library.storageIssue != nil)

        library.record("dog")
        library.clearRecent()
        library.setRecordsRecent(false)
        library.finishVisits()
        #expect(try Data(contentsOf: recentFile) == corrupt)

        library.setSaved("cat", true)
        #expect(library.saved == ["cat"])
        #expect(Library(folder: folder).saved == ["cat"])
    }

    @Test func directoryAtSavedPathIsReportedAsIOFailureAndDoesNotCrash() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let savedDir = folder.appendingPathComponent("saved.json")
        try FileManager.default.createDirectory(at: savedDir, withIntermediateDirectories: true)

        let library = Library(folder: folder)
        #expect(library.storageIssue != nil)
        #expect(library.storageIssue?.contains(folder.path) == false)

        library.setSaved("ephemeral", true)
        #expect(library.saved.isEmpty)
    }

    @Test func lastGoodSavedFileSurvivesPartialWriteAndRenameFailure() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let seed = Library(folder: folder)
        seed.setSaved("anchor", true)
        let savedFile = folder.appendingPathComponent("saved.json")
        let baseline = try Data(contentsOf: savedFile)

        let partialStore = LibraryStore(hooks: .init(failAfterPartialWrite: { _ in ENOSPC }))
        let partialLibrary = Library(folder: folder, legacyFolder: nil, store: partialStore)
        partialLibrary.setSaved("lost", true)
        #expect(partialLibrary.saved == ["anchor"])
        #expect(partialLibrary.storageIssue?.contains("storage space") == true)
        #expect(try Data(contentsOf: savedFile) == baseline)

        let renameStore = LibraryStore(hooks: .init(beforeRename: { _ in EIO }))
        let renameLibrary = Library(folder: folder, legacyFolder: nil, store: renameStore)
        renameLibrary.setSaved("lost2", true)
        #expect(renameLibrary.saved == ["anchor"])
        #expect(renameLibrary.storageIssue?.contains("I/O error") == true)
        #expect(try Data(contentsOf: savedFile) == baseline)

        // No stray temp files remain after failures.
        let entries = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(entries.filter { $0.hasSuffix(".tmp") }.isEmpty)
    }

    @Test func externalCorruptionAfterLoadKeepsInMemoryLastGoodState() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let library = Library(folder: folder)
        library.setSaved("alpha", true)
        library.setSaved("beta", true)

        let savedFile = folder.appendingPathComponent("saved.json")
        try Data("broken".utf8).write(to: savedFile)

        library.reload()
        #expect(library.saved == ["beta", "alpha"])
        #expect(library.isSaved("alpha"))
        #expect(library.storageIssue != nil)

        // Mutating while corrupt refuses overwrite and keeps last good memory state.
        library.setSaved("gamma", true)
        #expect(library.saved == ["beta", "alpha"])
        #expect(try Data(contentsOf: savedFile) == Data("broken".utf8))
    }

    @Test func readIOFailureRecoversCleanlyOnReload() {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let seed = Library(folder: folder)
        seed.setSaved("persist", true)

        let shouldFail = LockedFlag(true)
        let store = LibraryStore(hooks: .init(beforeRead: { _ in shouldFail.value ? EIO : nil }))
        let library = Library(folder: folder, legacyFolder: nil, store: store)
        #expect(library.storageIssue != nil)

        shouldFail.value = false
        library.reload()
        #expect(library.saved == ["persist"])
        #expect(library.storageIssue == nil)
    }

    @Test func legacyRecentWithoutPausedKeyDecodesSafely() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let recentFile = folder.appendingPathComponent("recent.json")
        try Data("{\"words\":[\"older\",\"first\"]}".utf8).write(to: recentFile)

        let library = Library(folder: folder)
        #expect(library.recent == ["older", "first"])
        #expect(library.recordsRecent)
        #expect(library.storageIssue == nil)
    }

    @Test func legacyMigrationCopiesAbsentTargetsAndPreservesBackupRules() throws {
        let legacy = makeFolder()
        let group = makeFolder()
        defer {
            try? FileManager.default.removeItem(at: legacy)
            try? FileManager.default.removeItem(at: group)
        }

        let oldLibrary = Library(folder: legacy)
        oldLibrary.setSaved("migrated-saved", true)
        oldLibrary.record("migrated-recent")
        oldLibrary.setRecordsRecent(false)
        oldLibrary.finishVisits()

        let migrated = Library(folder: group, legacyFolder: legacy, store: LibraryStore())
        #expect(migrated.saved == ["migrated-saved"])
        #expect(migrated.recent == ["migrated-recent"])
        #expect(!migrated.recordsRecent)
        #expect(migrated.storageIssue == nil)

        // Legacy files stay intact and backup policy matches spec.
        #expect(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("saved.json").path))
        let recentExcluded = try group.appendingPathComponent("recent.json")
            .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        let savedExcluded = try group.appendingPathComponent("saved.json")
            .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(recentExcluded == true)
        #expect(savedExcluded == false)
    }

    @Test func legacyMigrationNeverOverwritesCorruptGroupFile() throws {
        let legacy = makeFolder()
        let group = makeFolder()
        defer {
            try? FileManager.default.removeItem(at: legacy)
            try? FileManager.default.removeItem(at: group)
        }

        let oldLibrary = Library(folder: legacy)
        oldLibrary.setSaved("legacy-word", true)

        let corrupt = Data("corrupt-group".utf8)
        try corrupt.write(to: group.appendingPathComponent("saved.json"))

        let migrated = Library(folder: group, legacyFolder: legacy, store: LibraryStore())
        #expect(migrated.storageIssue != nil)
        #expect(try Data(contentsOf: group.appendingPathComponent("saved.json")) == corrupt)
    }

    @Test func lockFilesAndRecentStayExcludedFromBackup() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let library = Library(folder: folder)
        library.setSaved("kept", true)
        library.record("private")
        library.finishVisits()

        let excluded = { (name: String) in
            try folder.appendingPathComponent(name)
                .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        }
        #expect(try excluded("recent.json") == true)
        #expect(try excluded("saved.json") == false)
        #expect(try excluded(".recent.json.lock") == true)
        #expect(try excluded(".saved.json.lock") == true)
    }

    @Test func concurrentStoreMutationsDoNotLoseUpdates() async {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let savedFile = folder.appendingPathComponent("saved.json")
        let recentFile = folder.appendingPathComponent("recent.json")
        let store = LibraryStore()

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 {
                group.addTask {
                    let word = "saved-\(i)"
                    _ = store.mutateSaved(in: savedFile) { words in
                        words.insert(word, at: 0)
                        return true
                    }
                    _ = store.recordVisits(["recent-\(i)"], in: recentFile, limit: Library.recentLimit)
                }
            }
        }

        let library = Library(folder: folder)
        #expect(library.saved.count == 40)
        #expect(Set(library.saved) == Set((0..<40).map { "saved-\($0)" }))
        #expect(library.recent.count == 40)
        #expect(Set(library.recent) == Set((0..<40).map { "recent-\($0)" }))
        #expect(library.storageIssue == nil)
    }

    @Test func readFailureAfterOptimisticSaveRestoresPreviousSnapshot() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        library.setSaved("quiet", true)
        let damaged = Data("[".utf8)
        let file = folder.appendingPathComponent("saved.json")
        try damaged.write(to: file, options: .atomic)
        library.setSavedInBackground("temporary", true)
        library.finishVisits()
        #expect(library.saved == ["quiet"])
        #expect(library.isSaved("quiet"))
        #expect(!library.isSaved("temporary"))
        #expect(library.storageIssue != nil)
        #expect(try Data(contentsOf: file) == damaged)
    }

    @Test func backgroundSavedPreservesOrderAndRollsBackOnWriteFailure() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let library = Library(folder: folder)
        library.setSavedInBackground("first", true)
        library.setSavedInBackground("second", true)
        library.setSavedInBackground("first", true)
        library.setSavedInBackground("second", false)
        library.finishVisits()
        #expect(library.saved == ["first"])
        #expect(Library(folder: folder).saved == ["first"])

        let savedFile = folder.appendingPathComponent("saved.json")
        let baseline = try Data(contentsOf: savedFile)
        let failingStore = LibraryStore(hooks: .init(beforeRename: { _ in ENOSPC }))
        let failing = Library(folder: folder, legacyFolder: nil, store: failingStore)
        failing.setSavedInBackground("rolled-back", true)
        #expect(failing.saved == ["rolled-back", "first"])
        failing.finishVisits()
        #expect(failing.saved == ["first"])
        #expect(failing.storageIssue?.contains("storage space") == true)
        #expect(try Data(contentsOf: savedFile) == baseline)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool

    init(_ initial: Bool) { storage = initial }

    var value: Bool {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}
