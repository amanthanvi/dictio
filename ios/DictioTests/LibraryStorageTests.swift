import Darwin
import Foundation
import Synchronization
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

    @Test func undoKeepsSavedOrderAcrossEditsAndReload() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        for word in ["third", "second", "first"] { app.setSavedInBackground(word, true) }
        let removal = try #require(app.removeSaved("second"))
        #expect(!app.isSaved("second"))
        #expect(app.removeSaved("second") == nil)
        app.setSavedInBackground("new", true)
        app.undo(removal)
        #expect(app.saved == ["new", "first", "second", "third"])
        #expect(app.isSaved("second"))
        app.finishVisits()
        #expect(Library(folder: folder).saved == app.saved)

        let again = try #require(app.removeSaved("second"))
        app.finishVisits()
        let sheet = Library(folder: folder)
        sheet.setSaved("second", true)
        app.undo(again)
        app.finishVisits()
        #expect(app.saved == ["second", "new", "first", "third"])
        #expect(Library(folder: folder).saved == app.saved)
    }

    @Test(arguments: [false, true])
    func undoRestoresOnlyWordBetweenNewSaveAndImport(saveBeforeImport: Bool) async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        app.setSavedInBackground("original", true)
        let removal = try #require(app.removeSaved("original"))
        if saveBeforeImport { app.setSavedInBackground("newest", true) }
        _ = try await app.importSaved(data: Data("imported\n".utf8), kind: .plainText)
        if !saveBeforeImport { app.setSavedInBackground("newest", true) }
        app.undo(removal)

        let expected = ["newest", "original", "imported"]
        #expect(app.saved == expected)
        await app.finishPendingWrites()
        #expect(app.saved == expected)
        #expect(Library(folder: folder).saved == expected)
    }

    @Test(arguments: [false, true])
    func undoIgnoresReimportedPreviousNeighbor(otherWriter: Bool) async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        _ = try await app.importSaved(data: Data("older\nneighbor\noriginal\n".utf8), kind: .plainText)
        let removal = try #require(app.removeSaved("original"))
        let writer = otherWriter ? Library(folder: folder) : app
        writer.setSavedInBackground("neighbor", false)
        if otherWriter { app.reload() }
        _ = try await writer.importSaved(data: Data("imported\nneighbor\n".utf8), kind: .plainText)
        if otherWriter { app.reload() }
        app.setSavedInBackground("newest", true)
        app.undo(removal)

        let expected = ["newest", "older", "original", "imported", "neighbor"]
        #expect(app.saved == expected)
        await app.finishPendingWrites()
        #expect(app.saved == expected)
        #expect(Library(folder: folder).saved == expected)
    }

    @Test(arguments: [false, true])
    func undoKeepsItsPlaceWhenBothNeighborsDisappear(otherWriter: Bool) async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        _ = try await app.importSaved(data: Data("a\nb\nc\nd\ne\n".utf8), kind: .plainText)
        let removal = try #require(app.removeSaved("c"))
        let writer = otherWriter ? Library(folder: folder) : app
        writer.setSavedInBackground("b", false)
        writer.setSavedInBackground("d", false)
        writer.setSavedInBackground("new", true)
        _ = try await writer.importSaved(data: Data("added\n".utf8), kind: .plainText)
        if otherWriter { app.reload() }
        app.undo(removal)
        let expected = ["new", "a", "c", "e", "added"]
        #expect(app.saved == expected)
        await app.finishPendingWrites()
        #expect(Library(folder: folder).saved == expected)
    }

    @Test(arguments: [false, true], ["b", "d", "import"])
    func undoKeepsItsPlaceWhenAnotherWriterMovesANeighbor(reload: Bool, move: String) async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        _ = try await app.importSaved(data: Data("a\nb\nc\nd".utf8), kind: .plainText)
        let removal = try #require(app.removeSaved("c"))
        await app.finishPendingWrites()
        let sheet = Library(folder: folder)
        let expected: [String]
        if move == "import" {
            sheet.setSaved("b", false)
            _ = try await sheet.importSaved(data: Data("b".utf8), kind: .plainText)
            expected = ["a", "c", "d", "b"]
        } else {
            sheet.setSaved(move, false)
            sheet.setSaved(move, true)
            expected = move == "b" ? ["b", "a", "c", "d"] : ["d", "a", "b", "c"]
        }
        if reload { app.reload() }

        app.undo(removal)
        if reload { #expect(app.saved == expected) }
        await app.finishPendingWrites()
        #expect(app.saved == expected)
        #expect(Library(folder: folder).saved == expected)
    }

    @Test(arguments: [false, true])
    func adjacentRemovalsCanBeUndoneInEitherOrder(reverse: Bool) async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        _ = try await app.importSaved(data: Data("a\nb\nc\n".utf8), kind: .plainText)
        let first = try #require(app.removeSaved("a"))
        let second = try #require(app.removeSaved("b"))
        let third = try #require(app.removeSaved("c"))
        for item in reverse ? [third, second, first] : [first, second, third] {
            app.undo(item)
        }
        #expect(app.saved == ["a", "b", "c"])
        await app.finishPendingWrites()
        #expect(Library(folder: folder).saved == ["a", "b", "c"])
    }

    @Test(arguments: ["b", "d"])
    func undoKeepsItsPlaceAfterANeighborRemovalRollsBack(_ neighbor: String) throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fail = Mutex(false)
        let store = LibraryStore(hooks: .init(beforeRename: { _ in
            fail.withLock { $0 } ? ENOSPC : nil
        }))
        let app = Library(folder: folder, legacyFolder: nil, store: store)
        let original = ["a", "b", "c", "d", "e"]
        for word in original.reversed() { app.setSavedInBackground(word, true) }
        let removal = try #require(app.removeSaved("c"))
        app.finishVisits()
        fail.withLock { $0 = true }
        app.setSaved(neighbor, false)
        #expect(app.saved == ["a", "b", "d", "e"])
        #expect(app.storageIssue != nil)
        fail.withLock { $0 = false }
        app.undo(removal)
        #expect(app.saved == original)
        app.finishVisits()
        #expect(Library(folder: folder).saved == original)
    }

    @Test func undoAfterReSavingTheOnlyNeighborKeepsTheNewSaveFirst() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        app.setSaved("neighbor", true)
        app.setSaved("original", true)
        let removal = try #require(app.removeSaved("original"))
        app.finishVisits()
        app.setSavedInBackground("neighbor", false)
        app.setSavedInBackground("neighbor", true)
        app.undo(removal)
        #expect(app.saved == ["neighbor", "original"])
        app.finishVisits()
        #expect(Library(folder: folder).saved == app.saved)
        #expect(app.saved == ["neighbor", "original"])
    }

    @Test func undoRebasesOnAnotherWritersPrepend() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        app.setSaved("original", true)
        let removal = try #require(app.removeSaved("original"))
        _ = try await app.importSaved(data: Data("imported\n".utf8), kind: .plainText)
        app.setSaved("newest", true)
        Library(folder: folder).setSaved("other window", true)

        app.undo(removal)
        #expect(app.saved == ["newest", "original", "imported"])
        await app.finishPendingWrites()
        let expected = ["other window", "newest", "original", "imported"]
        #expect(app.saved == expected)
        #expect(Library(folder: folder).saved == expected)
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

    @Test func blockedRemoveAndUndoReportAfterDismissalAndKeepUndo() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        app.setSaved("a", true)
        app.setSaved("b", true)
        let removal = try #require(app.removeSaved("b"))
        app.finishVisits()
        let file = folder.appendingPathComponent("saved.json")
        let original = try Data(contentsOf: file)
        let damaged = Data("broken".utf8)
        try damaged.write(to: file, options: .atomic)
        app.reload()
        #expect(app.storageIssue != nil)

        app.storageIssue = nil
        #expect(app.removeSaved("a") == nil)
        app.finishVisits()
        #expect(app.storageIssue != nil)
        app.storageIssue = nil
        #expect(!app.undo(removal))
        #expect(app.storageIssue != nil)
        #expect(app.saved == ["a"])
        #expect(try Data(contentsOf: file) == damaged)

        // Once the file is readable again, the same Undo works on its own.
        app.storageIssue = nil
        try original.write(to: file, options: .atomic)
        #expect(app.undo(removal))
        #expect(app.storageIssue == nil)
        app.finishVisits()
        #expect(Library(folder: folder).saved == ["b", "a"])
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

    @Test func appAndExtensionCannotConsumeEachOthersResults() {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(hooks: .init(beforeRename: { _ in ENOSPC }))
        let app = Library(folder: folder, legacyFolder: nil, store: store)
        let sheet = Library(folder: folder)
        app.setSavedInBackground("lost", true)
        sheet.setSavedInBackground("kept", true)
        app.record("never written")
        sheet.record("opened")
        sheet.finishVisits()
        app.finishVisits()

        #expect(app.saved.isEmpty && app.recent.isEmpty)
        #expect(app.storageIssue?.contains("storage space") == true)
        #expect(sheet.saved == ["kept"] && sheet.recent == ["opened"])
        #expect(sheet.storageIssue == nil)
        app.reload()
        #expect(app.saved == sheet.saved && app.recent == sheet.recent)
        #expect(app.storageIssue != nil)
        app.storageIssue = nil
        #expect(app.storageIssue == nil)
    }

    @Test func failedSaveFollowedBySuccessKeepsTheErrorAndOnlyConfirmedWords() {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = Mutex(true)
        let started = DispatchSemaphore(value: 0), proceed = DispatchSemaphore(value: 0)
        let store = LibraryStore(hooks: .init(beforeRename: { _ in
            guard first.withLock({ wasFirst in
                defer { wasFirst = false }
                return wasFirst
            }) else { return nil }
            started.signal()
            _ = proceed.wait(timeout: .now() + 5)
            return ENOSPC
        }))
        let library = Library(folder: folder, legacyFolder: nil, store: store)
        library.setSavedInBackground("lost", true)
        #expect(started.wait(timeout: .now() + 5) == .success)
        library.setSavedInBackground("kept", true)
        proceed.signal()
        library.reloadInBackground()
        library.finishVisits()
        #expect(library.storageIssue?.contains("storage space") == true)
        #expect(library.saved == ["kept"])
        #expect(Library(folder: folder).saved == library.saved)
    }

    @Test func queuedEditsCannotCrossAnotherOperation() {
        let lane = LibraryQueue<String>("Dictio.test.batch")
        let file = LibraryFile<[String]>()
        let gate = DispatchSemaphore(value: 0)
        let calls = Mutex<[[String]]>([])
        lane.submit(to: file) { _ in
            _ = gate.wait(timeout: .now() + 5)
            return .unchanged
        } notify: {}
        for change in ["first", "second", nil, "last"] {
            lane.submit(to: file, change: change) { words in
                calls.withLock { $0.append(words) }
                return .unchanged
            } notify: {}
        }
        gate.signal()
        lane.flush()
        _ = file.drain()
        #expect(file.pending == 0)
        #expect(calls.withLock { $0 } == [["first", "second"], [], ["last"]])
    }

    @Test func pausedHistoryDoesNotFlashDuringStartupOrAfterExternalPause() {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sheet = Library(folder: folder)
        sheet.setRecordsRecent(false)
        let app = Library(folder: folder, loadInBackground: true)
        app.record("private")
        #expect(app.recent.isEmpty)
        app.finishVisits()
        #expect(!app.recordsRecent && app.recent.isEmpty)
        sheet.setRecordsRecent(true)
        app.reload()
        app.record("public")
        app.finishVisits()
        sheet.setRecordsRecent(false)
        app.record("second private word")
        app.finishVisits()
        #expect(!app.recordsRecent && app.recent == ["public"])
        #expect(Library(folder: folder).recent == ["public"])
    }

    @Test func loadingAndReloadingDoNotWaitForSavedFile() {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        Library(folder: folder).setSaved("seed", true)
        let entered = DispatchSemaphore(value: 0), proceed = DispatchSemaphore(value: 0)
        let held = Mutex(true)
        let store = LibraryStore(hooks: .init(beforeRead: { file in
            guard file.lastPathComponent == "saved.json", held.withLock({ $0 }) else { return nil }
            entered.signal()
            if proceed.wait(timeout: .now() + 5) == .timedOut { return EIO }
            return nil
        }))
        let app = Library(folder: folder, legacyFolder: nil, store: store, loadInBackground: true)
        #expect(entered.wait(timeout: .now() + 5) == .success)
        app.setSavedInBackground("early", true)
        app.reloadInBackground()
        #expect(!app.savedReady && app.saved == ["early"])
        held.withLock { $0 = false }
        proceed.signal()
        app.finishVisits()
        #expect(app.savedReady && app.saved == ["early", "seed"])
        #expect(app.storageIssue == nil)
    }

    @Test func failedDirectorySyncReflectsAlreadyRenamedFiles() {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(hooks: .init(afterRenameBeforeDirSync: { _ in EIO }))
        let library = Library(folder: folder, legacyFolder: nil, store: store)
        library.setSavedInBackground("visible", true)
        library.record("visited")
        library.finishVisits()
        let loaded = Library(folder: folder)
        #expect(library.storageIssue != nil)
        #expect(library.saved == ["visible"] && library.saved == loaded.saved)
        #expect(library.recent == ["visited"] && library.recent == loaded.recent)
    }

    @Test func damagedSavedArrayWithTrailingCommaIsPreserved() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = Data("[\"word\", \n ]\n".utf8)
        let file = folder.appendingPathComponent("saved.json")
        try bytes.write(to: file)
        let library = Library(folder: folder)
        library.setSaved("new", true)
        #expect(library.storageIssue != nil)
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func importUsesActualDiskStateWhenAnotherOwnerRemovedAWord() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        app.setSaved("unknown", true)
        Library(folder: folder).setSaved("unknown", false)
        let report = try await app.importSaved(data: Data("unknown\n".utf8), kind: .plainText) { _ in [] }
        #expect(report.added == 1 && report.unavailable == 1)
        #expect(app.saved == ["unknown"])
    }

    @Test func migrationFailureBlocksEarlyChangesAndRetriesOnReload() throws {
        let legacy = makeFolder(), group = makeFolder()
        defer {
            try? FileManager.default.removeItem(at: legacy)
            try? FileManager.default.removeItem(at: group)
        }
        let previous = Library(folder: legacy)
        previous.setSaved("existing", true)
        previous.record("before")
        previous.setRecordsRecent(false)
        let fault = Mutex(true)
        let store = LibraryStore(hooks: .init(beforeRename: { _ in fault.withLock { $0 } ? ENOSPC : nil }))
        let app = Library(folder: group, legacyFolder: legacy, store: store, loadInBackground: true)
        app.setSavedInBackground("early", true)
        app.record("private")
        app.finishVisits()
        #expect(app.storageIssue != nil)
        #expect(!app.recordsRecent)
        fault.withLock { $0 = false }
        app.setSaved("still blocked", true)
        app.record("private again")
        app.finishVisits()
        #expect(!FileManager.default.fileExists(atPath: group.appendingPathComponent("saved.json").path))
        #expect(!FileManager.default.fileExists(atPath: group.appendingPathComponent("recent.json").path))
        app.reload()
        #expect(app.storageIssue == nil)
        #expect(app.saved == ["existing"] && app.recent == ["before"])
        #expect(!app.recordsRecent)
        app.clearRecent()
        app.finishVisits()
        previous.reload()
        #expect(previous.recent.isEmpty && !previous.recordsRecent)
        #expect(previous.saved == ["existing"])
    }

    @Test func brokenPrivacyFieldsNeverEnableRecording() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let recent = folder.appendingPathComponent("recent.json")
        for text in [
            #"{"words":["old",],"paused":true}"#, #"{"words":[],}"#,
            #"{"words":[],"paused":null}"#, #"{"words":[],"pAused":true}"#,
            #"{"words":[],"paused":0}"#, #"{"words":[],"paused":"false"}"#,
            #"{"words":[],"paused":false,"paused":true}"#, #"{"words":[],"words":["x"]}"#,
        ] {
            let original = Data(text.utf8)
            #expect(RecentSnapshot.decodeFile(original) == nil, "Should refuse \(text)")
            try original.write(to: recent)
            let app = Library(folder: folder, loadInBackground: true)
            app.record("private")
            app.finishVisits()
            #expect(app.storageIssue != nil, "Invalid history: \(text)")
            #expect(!app.recordsRecent, "Recording: \(text)")
            #expect(try Data(contentsOf: recent) == original, "Overwritten: \(text)")
        }
        let snapshot = RecentSnapshot(words: [#"a: ",] \quoted" name"#, ":{}"], paused: true)
        try JSONEncoder().encode(snapshot).write(to: recent)
        let valid = Library(folder: folder)
        #expect(valid.recent == snapshot.words && !valid.recordsRecent)
        #expect(valid.storageIssue == nil)
    }

    @Test func migrationAfterRenameKeepsVisibleStateAndReportsFailure() {
        let legacy = makeFolder(), group = makeFolder()
        defer {
            try? FileManager.default.removeItem(at: legacy)
            try? FileManager.default.removeItem(at: group)
        }
        let original = Library(folder: legacy)
        original.setSaved("saved", true)
        original.setRecordsRecent(false)
        let store = LibraryStore(hooks: .init(afterRenameBeforeDirSync: { _ in EIO }))
        let app = Library(folder: group, legacyFolder: legacy, store: store)
        #expect(app.saved == ["saved"] && !app.recordsRecent)
        #expect(app.storageIssue != nil)
    }

    @Test func importReadFailureClearsWhenRepaired() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Library(folder: folder)
        let file = folder.appendingPathComponent("saved.json")
        try Data("broken".utf8).write(to: file)
        do {
            _ = try await app.importSaved(data: Data("new".utf8), kind: .plainText)
            Issue.record("Import should have failed on the unreadable file")
        } catch SavedImportError.storageUnavailable {}
        #expect(app.storageIssue != nil)
        try Data(#"["saved"]"#.utf8).write(to: file)
        app.reload()
        #expect(app.storageIssue == nil && app.saved == ["saved"])
    }

    @Test func importBelongsToTheAppAndRejectsOverlappingPickerResults() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "fixture.txt")
        try Data("serene\ncalm\nserene\n".utf8).write(to: file)
        let library = Library(folder: folder)
        let importer = SavedWordImport()
        #expect(importer.handle(.failure(CocoaError(.userCancelled)), library: library) == nil)
        #expect(importer.notice == nil)
        let task = try #require(importer.handle(.success([file]), library: library))
        #expect(importer.busy)
        #expect(importer.handle(.success([file]), library: library) == nil)

        // The picker can disappear or the app can background immediately.
        await library.finishPendingWrites()
        #expect(Library(folder: folder).saved == ["serene", "calm"])
        await task.value
        #expect(!importer.busy)
        #expect(importer.notice?.title == "Import complete")
        #expect(importer.notice?.message == "Added 2 words. 1 duplicate in file.")
        importer.notice = nil
        let missing = folder.appending(path: "missing.txt")
        await importer.handle(.success([missing]), library: library)?.value
        #expect(importer.notice?.title == "Could not import words")
        #expect(!importer.busy)
        #expect(library.saved == ["serene", "calm"])
    }

    @Test func closeIgnoresAnUnmodifiedReadAndWaitsForAnActiveImport() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let entered = Mutex(false), proceed = DispatchSemaphore(value: 0)
        let store = LibraryStore(hooks: .init(beforeRead: { file in
            guard file.lastPathComponent == "saved.json" else { return nil }
            entered.withLock { $0 = true }
            if proceed.wait(timeout: .now() + 3) == .timedOut { return EIO }
            return nil
        }))
        let app = Library(folder: folder, legacyFolder: nil, store: store, loadInBackground: true)
        let timeout = ContinuousClock.now + .seconds(3)
        while !entered.withLock({ $0 }) && ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(entered.withLock { $0 })
        await app.finishPendingWrites()
        #expect(!app.savedReady)
        proceed.signal()
        app.finishVisits()
        #expect(app.storageIssue == nil)
        let reader = Library(folder: folder)
        let started = Mutex(false)
        let task = Task { @MainActor in
            try await reader.importSaved(data: Data("one\ntwo".utf8), kind: .plainText) { batch in
                started.withLock { $0 = true }
                Thread.sleep(forTimeInterval: 0.03)
                return Set(batch)
            }
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while !started.withLock({ $0 }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(started.withLock { $0 })
        await reader.finishPendingWrites()
        #expect(Library(folder: folder).saved == ["one", "two"])
        _ = try await task.value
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
