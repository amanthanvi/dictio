import Darwin
import Foundation

struct RecentSnapshot: Codable, Equatable, Sendable {
    var words: [String] = []
    var paused = false

    private enum CodingKeys: String, CodingKey {
        case words
        case paused
    }

    init(words: [String] = [], paused: Bool = false) {
        self.words = words
        self.paused = paused
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        words = try container.decode([String].self, forKey: .words)
        // Only the original, one-key format may omit this preference.
        if container.contains(.paused) {
            guard try !container.decodeNil(forKey: .paused) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .paused, in: container, debugDescription: "Missing history preference"
                )
            }
            paused = try container.decode(Bool.self, forKey: .paused)
        }
    }

    private struct Stored: Decodable {
        let value: RecentSnapshot
        let keyCount: Int

        init(from decoder: Decoder) throws {
            value = try RecentSnapshot(from: decoder)
            keyCount = try decoder.container(keyedBy: CodingKeys.self).contains(.paused) ? 2 : 1
        }
    }

    /// Foundation accepts trailing commas and ignores duplicate and unknown
    /// keys. Never interpret a damaged privacy preference as permission to
    /// record. Count only separators outside strings in this flat object.
    static func decodeFile(_ data: Data) -> RecentSnapshot? {
        guard let decoded = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        var fields = 0
        var quoted = false
        var escaped = false
        var comma = false
        for byte in data {
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
            } else {
                switch byte {
                case 9, 10, 13, 32: continue
                case 34: quoted = true
                case 58: fields += 1
                case 93, 125: if comma { return nil }
                default: break
                }
                comma = byte == 44
            }
        }
        return fields == decoded.keyCount ? decoded.value : nil
    }

    mutating func visit(_ word: String, limit: Int) {
        words.removeAll { $0 == word }
        words.insert(word, at: 0)
        if words.count > limit {
            words.removeLast(words.count - limit)
        }
    }
}

struct FileStamp: Equatable, Sendable {
    var dev: Int32
    var ino: UInt64
    var size: Int64
    var mtimeSec: Int
    var mtimeNsec: Int
    var ctimeSec: Int
    var ctimeNsec: Int

    init(_ info: stat) {
        dev = info.st_dev
        ino = info.st_ino
        size = info.st_size
        mtimeSec = info.st_mtimespec.tv_sec
        mtimeNsec = info.st_mtimespec.tv_nsec
        ctimeSec = info.st_ctimespec.tv_sec
        ctimeNsec = info.st_ctimespec.tv_nsec
    }
}

enum FileReadResult<Value: Sendable>: Sendable {
    case absent
    case loaded(Value, data: Data, stamp: FileStamp)
    case corrupted(String)
    case failed(String)
}

enum SavedMutationResult: Sendable {
    case updated(words: [String], data: Data, stamp: FileStamp?)
    case unchanged(words: [String], data: Data?, stamp: FileStamp?)
    case failed(message: String, lastGood: [String]?)
}

enum RecentMutationResult: Sendable {
    case updated(RecentSnapshot, stamp: FileStamp?)
    case unchanged(RecentSnapshot, stamp: FileStamp?)
    case paused(RecentSnapshot, stamp: FileStamp?)
    case failed(message: String, lastGood: RecentSnapshot?)
}

enum ImportCommitResult: Sendable {
    case committed(words: [String], data: Data, stamp: FileStamp?, report: SavedImportReport)
    case unchanged(words: [String], data: Data?, stamp: FileStamp?, report: SavedImportReport)
    case failed(message: String, lastGood: [String]?)
}

/// Durable, cross-process serialized storage for `saved.json` and `recent.json`.
///
/// Each file is guarded by its own advisory `flock` lock file so the app and
/// action extension serialize every read-merge-write without lost updates.
/// Writes go to a same-directory temp file, set backup/protection metadata,
/// `fsync`, atomically `rename`, and `fsync` the parent directory.
struct LibraryStore: Sendable {
    static let maxSavedFileBytes = 32 * 1024 * 1024
    static let maxRecentFileBytes = 4 * 1024 * 1024

    enum Fault: Error, Sendable {
        case injected(Int32)
    }

    struct Hooks: Sendable {
        var beforeRead: (@Sendable (URL) -> Int32?)?
        var beforeTempWrite: (@Sendable (URL) -> Int32?)?
        var failAfterPartialWrite: (@Sendable (URL) -> Int32?)?
        var beforeRename: (@Sendable (URL) -> Int32?)?
        var afterRenameBeforeDirSync: (@Sendable (URL) -> Int32?)?

        init(
            beforeRead: (@Sendable (URL) -> Int32?)? = nil,
            beforeTempWrite: (@Sendable (URL) -> Int32?)? = nil,
            failAfterPartialWrite: (@Sendable (URL) -> Int32?)? = nil,
            beforeRename: (@Sendable (URL) -> Int32?)? = nil,
            afterRenameBeforeDirSync: (@Sendable (URL) -> Int32?)? = nil
        ) {
            self.beforeRead = beforeRead
            self.beforeTempWrite = beforeTempWrite
            self.failAfterPartialWrite = failAfterPartialWrite
            self.beforeRename = beforeRename
            self.afterRenameBeforeDirSync = afterRenameBeforeDirSync
        }
    }

    let hooks: Hooks

    init(hooks: Hooks = Hooks()) {
        self.hooks = hooks
    }

    static func lockFile(for file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).lock")
    }

    func ensureDirectory(at folder: URL) -> String? {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return nil
        } catch {
            return LibraryDiagnostics.message(for: error, context: "Could not prepare storage")
        }
    }

    func fileStamp(at file: URL) -> FileStamp? {
        var info = stat()
        guard file.path.withCString({ lstat($0, &info) }) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return FileStamp(info)
    }

    /// Copy legacy files only if the corresponding destination is absent.
    /// Each migration runs on its own file's queue before the first read.
    func migrateSaved(from source: URL, to target: URL) -> String? {
        guard !mayExist(target), mayExist(source) else { return nil }
        return withFileLock(for: target, readOnly: false) {
            switch readSavedUnlocked(from: target) {
            case .absent:
                switch readSavedUnlocked(from: source) {
                case .absent:
                    return nil
                case .loaded(let words, _, _):
                    do {
                        let bytes = try JSONEncoder().encode(words)
                        _ = try writeAtomically(bytes, to: target, excludeFromBackup: false)
                        return nil
                    } catch let error as StoreWriteError {
                        return error.message
                    } catch {
                        return LibraryDiagnostics.message(for: error, context: "Could not migrate saved words")
                    }
                case .corrupted(let msg), .failed(let msg):
                    return msg
                }
            case .loaded, .corrupted, .failed:
                return nil
            }
        } ?? "Could not lock saved words for migration."
    }

    func migrateRecent(from source: URL, to target: URL, limit: Int) -> String? {
        guard !mayExist(target), mayExist(source) else { return nil }
        return withFileLock(for: target, readOnly: false) {
            switch readRecentUnlocked(from: target) {
            case .absent:
                switch readRecentUnlocked(from: source) {
                case .absent:
                    return nil
                case .loaded(var snapshot, _, _):
                    if snapshot.words.count > limit {
                        snapshot.words.removeLast(snapshot.words.count - limit)
                    }
                    do {
                        let bytes = try JSONEncoder().encode(snapshot)
                        _ = try writeAtomically(bytes, to: target, excludeFromBackup: true)
                        return nil
                    } catch let error as StoreWriteError {
                        return error.message
                    } catch {
                        return LibraryDiagnostics.message(for: error, context: "Could not migrate recent words")
                    }
                case .corrupted(let msg), .failed(let msg):
                    return msg
                }
            case .loaded, .corrupted, .failed:
                return nil
            }
        } ?? "Could not lock recent words for migration."
    }

    /// A matching stamp is only conclusive under the same lock used for
    /// replacement. Capture the bytes and stamp together, then let a waiting
    /// writer proceed while we decode and deduplicate our private copy.
    func loadSaved(from file: URL, unlessUnchanged stamp: FileStamp? = nil) -> FileReadResult<[String]>? {
        let outcome = withFileLockResult(for: file, readOnly: true, context: "Could not load saved words") {
            () -> RawRead? in
            if let stamp, fileStamp(at: file) == stamp { return nil }
            return savedBytes(from: file)
        }
        switch outcome {
        case .success(let raw): return raw.map(decodeSaved)
        case .failure(let message): return .failed(message)
        }
    }

    func loadRecent(from file: URL) -> FileReadResult<RecentSnapshot> {
        let outcome = withFileLockResult(for: file, readOnly: true, context: "Could not load recent words") {
            recentBytes(from: file)
        }
        switch outcome {
        case .success(let raw): return decodeRecent(raw)
        case .failure(let message): return .failed(message)
        }
    }

    func mutateSaved(in file: URL, _ transform: (inout [String]) -> Bool) -> SavedMutationResult {
        let outcome = withFileLockResult(for: file, readOnly: false, context: "Could not save words") { () -> SavedMutationResult in
            let currentWords: [String]
            let currentData: Data?
            let currentStamp: FileStamp?
            switch readSavedUnlocked(from: file) {
            case .absent:
                currentWords = []
                currentData = nil
                currentStamp = nil
            case .loaded(let words, let data, let stamp):
                currentWords = words
                currentData = data
                currentStamp = stamp
            case .corrupted(let msg), .failed(let msg):
                return .failed(message: msg, lastGood: nil)
            }

            var updated = currentWords
            guard transform(&updated), updated != currentWords else {
                return .unchanged(words: currentWords, data: currentData, stamp: currentStamp)
            }
            do {
                let bytes = try JSONEncoder().encode(updated)
                let newStamp = try writeAtomically(bytes, to: file, excludeFromBackup: false)
                return .updated(words: updated, data: bytes, stamp: newStamp)
            } catch let error as StoreWriteError {
                return .failed(message: error.message, lastGood: error.replaced ? updated : currentWords)
            } catch {
                return .failed(message: LibraryDiagnostics.message(for: error, context: "Could not save words"), lastGood: currentWords)
            }
        }
        switch outcome {
        case .success(let value): return value
        case .failure(let message): return .failed(message: message, lastGood: nil)
        }
    }

    /// Appends unique new words from `parsed` behind the latest on-disk saved list under lock.
    func appendSaved(
        in file: URL,
        parsed: [String],
        unavailableWords: Set<String>?
    ) -> ImportCommitResult {
        let outcome = withFileLockResult(for: file, readOnly: false, context: "Could not import saved words") { () -> ImportCommitResult in
            let currentWords: [String]
            let currentData: Data?
            let currentStamp: FileStamp?
            switch readSavedUnlocked(from: file) {
            case .absent:
                currentWords = []
                currentData = nil
                currentStamp = nil
            case .loaded(let words, let data, let stamp):
                currentWords = words
                currentData = data
                currentStamp = stamp
            case .corrupted(let msg), .failed(let msg):
                return .failed(message: msg, lastGood: nil)
            }

            let plan = LibraryFormat.planImport(parsed: parsed, existing: currentWords)
            let unavailableCount = unavailableWords.map { missing in
                plan.newWords.reduce(into: 0) { count, word in
                    if missing.contains(word) { count += 1 }
                }
            } ?? 0
            let report = SavedImportReport(
                totalEntries: parsed.count,
                added: plan.newWords.count,
                alreadySaved: plan.alreadySaved,
                duplicateInFile: plan.duplicateInFile,
                unavailable: unavailableCount
            )
            guard !plan.newWords.isEmpty else {
                return .unchanged(words: currentWords, data: currentData, stamp: currentStamp, report: report)
            }

            var updated = currentWords
            updated.reserveCapacity(currentWords.count + plan.newWords.count)
            updated.append(contentsOf: plan.newWords)
            do {
                let bytes = try JSONEncoder().encode(updated)
                let newStamp = try writeAtomically(bytes, to: file, excludeFromBackup: false)
                return .committed(words: updated, data: bytes, stamp: newStamp, report: report)
            } catch let error as StoreWriteError {
                return .failed(message: error.message, lastGood: error.replaced ? updated : currentWords)
            } catch {
                return .failed(message: LibraryDiagnostics.message(for: error, context: "Could not import saved words"), lastGood: currentWords)
            }
        }
        switch outcome {
        case .success(let value): return value
        case .failure(let message): return .failed(message: message, lastGood: nil)
        }
    }

    func clearLegacyHistory(in folder: URL) -> String? {
        let file = folder.appendingPathComponent("recent.json")
        guard mayExist(file) else { return nil }
        let result = mutateRecent(in: file) { snapshot, _ in
            guard !snapshot.words.isEmpty else { return false }
            snapshot.words.removeAll()
            return true
        }
        if case .failed = result { return "Could not clear the older copy of Recent words." }
        return nil
    }

    func recordVisits(_ visits: [String], in file: URL, limit: Int) -> RecentMutationResult {
        guard !visits.isEmpty else {
            switch loadRecent(from: file) {
            case .absent: return .unchanged(RecentSnapshot(), stamp: nil)
            case .loaded(let snapshot, _, let stamp): return .unchanged(snapshot, stamp: stamp)
            case .corrupted(let msg), .failed(let msg): return .failed(message: msg, lastGood: nil)
            }
        }
        return mutateRecent(in: file) { snapshot, _ in
            if snapshot.paused { return false }
            let original = snapshot.words
            for word in visits where snapshot.words.first != word {
                snapshot.visit(word, limit: limit)
            }
            return snapshot.words != original
        }
    }

    func mutateRecent(
        in file: URL,
        _ transform: (inout RecentSnapshot, Bool) -> Bool
    ) -> RecentMutationResult {
        let outcome = withFileLockResult(for: file, readOnly: false, context: "Could not update recent words") { () -> RecentMutationResult in
            let existed: Bool
            var current: RecentSnapshot
            let currentStamp: FileStamp?
            switch readRecentUnlocked(from: file) {
            case .absent:
                existed = false
                current = RecentSnapshot()
                currentStamp = nil
            case .loaded(let snapshot, _, let stamp):
                existed = true
                current = snapshot
                currentStamp = stamp
            case .corrupted(let msg), .failed(let msg):
                return .failed(message: msg, lastGood: nil)
            }

            let wasPaused = current.paused
            var updated = current
            let shouldWrite = transform(&updated, existed)
            guard shouldWrite else {
                if wasPaused {
                    return .paused(current, stamp: currentStamp)
                }
                return .unchanged(current, stamp: currentStamp)
            }

            do {
                let bytes = try JSONEncoder().encode(updated)
                let newStamp = try writeAtomically(bytes, to: file, excludeFromBackup: true)
                return .updated(updated, stamp: newStamp)
            } catch let error as StoreWriteError {
                return .failed(message: error.message, lastGood: error.replaced ? updated : current)
            } catch {
                return .failed(message: LibraryDiagnostics.message(for: error, context: "Could not update recent words"), lastGood: current)
            }
        }
        switch outcome {
        case .success(let value): return value
        case .failure(let message): return .failed(message: message, lastGood: nil)
        }
    }

    // MARK: - Low-level reading

    private func savedBytes(from file: URL) -> RawRead {
        readBytes(from: file, maxBytes: Self.maxSavedFileBytes, context: "Could not read saved words")
    }

    private func readSavedUnlocked(from file: URL) -> FileReadResult<[String]> {
        decodeSaved(savedBytes(from: file))
    }

    private func decodeSaved(_ raw: RawRead) -> FileReadResult<[String]> {
        switch raw {
        case .absent:
            return .absent
        case .failed(let message):
            return .failed(message)
        case .bytes(let data, let stamp):
            guard !data.isEmpty else {
                return .corrupted("Saved words file is empty or damaged. Existing file was preserved.")
            }
            // JSONDecoder accepts a trailing comma. Our writer never emits
            // one, so preserve a possibly interrupted array for recovery.
            let tail = data.reversed().lazy.filter { $0 != 32 && $0 != 9 && $0 != 10 && $0 != 13 }
            guard tail.dropFirst().first != 44,
                  let decoded = try? JSONDecoder().decode([String].self, from: data) else {
                return .corrupted("Saved words file could not be read. Existing file was preserved.")
            }
            let normalized = deduplicatePreservingOrder(decoded)
            return .loaded(normalized, data: data, stamp: stamp)
        }
    }

    private func recentBytes(from file: URL) -> RawRead {
        readBytes(from: file, maxBytes: Self.maxRecentFileBytes, context: "Could not read recent words")
    }

    private func readRecentUnlocked(from file: URL) -> FileReadResult<RecentSnapshot> {
        decodeRecent(recentBytes(from: file))
    }

    private func decodeRecent(_ raw: RawRead) -> FileReadResult<RecentSnapshot> {
        switch raw {
        case .absent:
            return .absent
        case .failed(let message):
            return .failed(message)
        case .bytes(let data, let stamp):
            guard !data.isEmpty else {
                return .corrupted("Recent words file is empty or damaged. Existing file was preserved.")
            }
            guard let decoded = RecentSnapshot.decodeFile(data) else {
                return .corrupted("Recent words file could not be read. Existing file was preserved.")
            }
            var snapshot = decoded
            snapshot.words = deduplicatePreservingOrder(snapshot.words)
            return .loaded(snapshot, data: data, stamp: stamp)
        }
    }

    private func deduplicatePreservingOrder(_ words: [String]) -> [String] {
        guard words.count > 1 else { return words }
        var seen = Set<String>(minimumCapacity: words.count)
        var hasDuplicate = false
        for word in words where !seen.insert(word).inserted {
            hasDuplicate = true
            break
        }
        guard hasDuplicate else { return words }
        seen.removeAll(keepingCapacity: true)
        var result: [String] = []
        result.reserveCapacity(words.count)
        for word in words where seen.insert(word).inserted {
            result.append(word)
        }
        return result
    }

    private enum RawRead {
        case absent
        case bytes(Data, FileStamp)
        case failed(String)
    }

    private func readBytes(from file: URL, maxBytes: Int, context: String) -> RawRead {
        if let code = hooks.beforeRead?(file) {
            if code == ENOENT { return .absent }
            return .failed(LibraryDiagnostics.posixMessage(code, context: context))
        }
        let fd = file.path.withCString { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else {
            let code = errno
            if code == ENOENT { return .absent }
            return .failed(LibraryDiagnostics.posixMessage(code, context: context))
        }
        defer { _ = Darwin.close(fd) }

        var info = stat()
        guard Darwin.fstat(fd, &info) == 0 else {
            return .failed(LibraryDiagnostics.posixMessage(errno, context: context))
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            return .failed("\(context): unexpected file layout.")
        }
        if info.st_size > Int64(maxBytes) {
            return .failed("\(context): file exceeds the supported size limit.")
        }

        var data = Data()
        if info.st_size > 0 {
            data.reserveCapacity(Int(info.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, raw.count)
            }
            if count > 0 {
                if data.count + count > maxBytes {
                    return .failed("\(context): file exceeds the supported size limit.")
                }
                data.append(contentsOf: buffer.prefix(count))
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return .failed(LibraryDiagnostics.posixMessage(errno, context: context))
            }
        }
        return .bytes(data, FileStamp(info))
    }

    // MARK: - Low-level durable writing

    private struct StoreWriteError: Error {
        let message: String
        var replaced = false
    }

    private func writeAtomically(_ bytes: Data, to target: URL, excludeFromBackup: Bool) throws -> FileStamp? {
        let context = excludeFromBackup ? "Could not update recent words" : "Could not save words"
        // A successful write must remain readable on the next launch, even
        // after merging several individually valid files.
        guard bytes.count <= (excludeFromBackup ? Self.maxRecentFileBytes : Self.maxSavedFileBytes) else {
            throw StoreWriteError(message: "This library is too large. Your previous words are unchanged.")
        }
        if let code = hooks.beforeTempWrite?(target) {
            throw StoreWriteError(message: LibraryDiagnostics.posixMessage(code, context: context))
        }

        let directory = target.deletingLastPathComponent()
        let tempURL = directory.appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).tmp")
        let tempPath = tempURL.path

        let fd = tempPath.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600) }
        guard fd >= 0 else {
            throw StoreWriteError(message: LibraryDiagnostics.posixMessage(errno, context: context))
        }

        var needsClose = true
        var needsUnlink = true
        defer {
            if needsClose { _ = Darwin.close(fd) }
            if needsUnlink { _ = tempPath.withCString { Darwin.unlink($0) } }
        }

        applyFileProtection(at: tempPath)
        if excludeFromBackup {
            if !setExcludedFromBackup(true, on: tempURL) {
                throw StoreWriteError(message: "\(context): could not protect privacy metadata.")
            }
        }

        let partialHook = hooks.failAfterPartialWrite?(target)
        let writeCount = partialHook != nil ? max(1, bytes.count / 2) : bytes.count
        try writeAllBytes(bytes.prefix(writeCount), to: fd, context: context)

        if let code = partialHook {
            throw StoreWriteError(message: LibraryDiagnostics.posixMessage(code, context: context))
        }

        while Darwin.fsync(fd) != 0 {
            if errno != EINTR {
                throw StoreWriteError(message: LibraryDiagnostics.posixMessage(errno, context: context))
            }
        }

        needsClose = false
        if Darwin.close(fd) != 0 {
            throw StoreWriteError(message: LibraryDiagnostics.posixMessage(errno, context: context))
        }

        if let code = hooks.beforeRename?(target) {
            throw StoreWriteError(message: LibraryDiagnostics.posixMessage(code, context: context))
        }

        let renameStatus = tempPath.withCString { src in
            target.path.withCString { dst in
                Darwin.rename(src, dst)
            }
        }
        guard renameStatus == 0 else {
            throw StoreWriteError(message: LibraryDiagnostics.posixMessage(errno, context: context))
        }
        needsUnlink = false

        let stamp = fileStamp(at: target)

        // After rename the new contents are visible even if syncing the
        // directory fails. Report the durability failure without rolling
        // the UI back to data no longer on disk.
        do {
            if let code = hooks.afterRenameBeforeDirSync?(target) {
                throw StoreWriteError(message: LibraryDiagnostics.posixMessage(code, context: context))
            }
            try syncDirectory(directory, context: context)
        } catch var error as StoreWriteError {
            error.replaced = true
            throw error
        }
        return stamp
    }

    private func writeAllBytes(_ bytes: Data, to fd: Int32, context: String) throws {
        try bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    throw StoreWriteError(message: LibraryDiagnostics.posixMessage(errno, context: context))
                }
            }
        }
    }

    private func syncDirectory(_ directory: URL, context: String) throws {
        let dirFD = directory.path.withCString { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC) }
        guard dirFD >= 0 else {
            let code = errno
            if code == EINVAL || code == ENOTSUP { return }
            throw StoreWriteError(message: LibraryDiagnostics.posixMessage(code, context: context))
        }
        defer { _ = Darwin.close(dirFD) }

        while Darwin.fsync(dirFD) != 0 {
            let code = errno
            if code == EINTR { continue }
            if code == EINVAL || code == ENOTSUP { return }
            throw StoreWriteError(message: LibraryDiagnostics.posixMessage(code, context: context))
        }
    }

    // MARK: - Cross-process locking

    private enum LockOutcome<T> {
        case success(T)
        case failure(String)
    }

    private func withFileLock<T>(for file: URL, readOnly: Bool, _ body: () -> T) -> T? {
        switch withFileLockResult(for: file, readOnly: readOnly, context: "Could not access storage", body) {
        case .success(let value): return value
        case .failure: return nil
        }
    }

    private func withFileLockResult<T>(
        for file: URL,
        readOnly: Bool,
        context: String,
        _ body: () -> T
    ) -> LockOutcome<T> {
        let lockURL = Self.lockFile(for: file)
        var fd = lockURL.path.withCString {
            Darwin.open($0, O_CREAT | O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        var writable = true

        if fd < 0 {
            let openErr = errno
            if readOnly && (openErr == EACCES || openErr == EPERM || openErr == EROFS) {
                fd = lockURL.path.withCString { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) }
                if fd >= 0 {
                    writable = false
                } else if errno == ENOENT {
                    // Read-only directory without a lock file yet: safe to read directly.
                    return .success(body())
                } else {
                    return .failure(LibraryDiagnostics.posixMessage(openErr, context: context))
                }
            } else {
                return .failure(LibraryDiagnostics.posixMessage(openErr, context: context))
            }
        }
        defer {
            _ = flock(fd, LOCK_UN)
            _ = Darwin.close(fd)
        }

        var info = stat()
        guard Darwin.fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return .failure("\(context): invalid lock file.")
        }
        if writable {
            applyFileProtection(at: lockURL.path)
            _ = setExcludedFromBackup(true, on: lockURL)
        }

        let lockOp = readOnly ? LOCK_SH : LOCK_EX
        while flock(fd, lockOp) != 0 {
            if errno != EINTR {
                return .failure(LibraryDiagnostics.posixMessage(errno, context: context))
            }
        }
        return .success(body())
    }

    // MARK: - Metadata helpers

    private func mayExist(_ url: URL) -> Bool {
        var info = stat()
        return url.path.withCString { Darwin.lstat($0, &info) == 0 || errno != ENOENT }
    }

    private func setExcludedFromBackup(_ excluded: Bool, on url: URL) -> Bool {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = excluded
        do {
            try mutableURL.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

    private func applyFileProtection(at path: String) {
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: path
        )
        #endif
    }
}
