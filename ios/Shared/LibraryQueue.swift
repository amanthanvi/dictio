import Foundation
import Synchronization

/// One serial lane per file type, shared by all Library instances in this
/// process. A batch is open only until the worker takes it. Reads, imports,
/// explicit mutations and other owners always start a new position in FIFO.
@MainActor
final class LibraryQueue<Change: Sendable> {
    private final class Batch: Sendable {
        let owner: ObjectIdentifier
        let changes: Mutex<[Change]?>

        init(owner: ObjectIdentifier, first: Change) {
            self.owner = owner
            changes = Mutex([first])
        }

        func append(_ change: Change) -> Bool {
            changes.withLock {
                guard $0 != nil else { return false }
                $0?.append(change)
                return true
            }
        }

        func take() -> [Change] {
            changes.withLock {
                defer { $0 = nil }
                return $0 ?? []
            }
        }
    }

    private let queue: DispatchQueue
    private var tail: Batch?

    init(_ name: String) {
        queue = DispatchQueue(label: name, qos: .userInitiated)
    }

    func submit<Value: Sendable>(
        to file: LibraryFile<Value>,
        change: Change? = nil,
        reading: Bool = false,
        work: @escaping @Sendable ([Change]) -> LibraryFile<Value>.Update,
        notify: @escaping @MainActor @Sendable () -> Void
    ) {
        let owner = ObjectIdentifier(file)
        if let change, let tail, tail.owner == owner, tail.append(change) { return }
        let batch = change.map { Batch(owner: owner, first: $0) }
        tail = batch
        file.pending += 1
        if !reading { file.writes.enter() }
        queue.async {
            let changes = batch?.take() ?? []
            let update: LibraryFile<Value>.Update
            if !reading, let failure = file.migrationFailure {
                update = .unreadable(failure)
            } else {
                update = work(changes)
            }
            file.deliver(update, reading: reading)
            Task { @MainActor in notify() }
        }
    }

    func commit<Value: Sendable, Result: Sendable>(
        to file: LibraryFile<Value>,
        work: @escaping @Sendable (String?) -> (LibraryFile<Value>.Update, Result)
    ) async -> Result {
        tail = nil
        file.pending += 1
        file.writes.enter()
        return await withCheckedContinuation { continuation in
            queue.async {
                let (update, result) = work(file.migrationFailure)
                file.deliver(update, reading: false)
                continuation.resume(returning: result)
            }
        }
    }

    func flush() {
        tail = nil
        queue.sync {}
    }
}

/// Acknowledgements belong to the instance that made the change. Keep the
/// last confirmed snapshot for rollback even when a later read or lock fails.
@MainActor
final class LibraryFile<Value: Sendable> {
    enum Update: Sendable {
        case confirmed(Value)
        case unreadable(String)
        case migrationFailed(String)
        case failed(String, lastGood: Value?)
        case unchanged
    }

    nonisolated let writes = DispatchGroup()
    nonisolated private let inbox = Mutex<[Update]>([])
    // Early taps can reach the worker before the main actor sees a failed
    // migration. Never create a replacement file in that gap. Normal read
    // failures can be retried, since every mutation re-reads under lock.
    nonisolated private let failedMigration = Mutex<String?>(nil)
    nonisolated fileprivate var migrationFailure: String? { failedMigration.withLock { $0 } }
    fileprivate(set) var pending = 0
    private(set) var confirmed: Value?
    private(set) var blocked = false
    private var readIssue: String?
    private var writeIssue: String?
    var issue: String? { writeIssue ?? readIssue }

    nonisolated fileprivate func deliver(_ update: Update, reading: Bool) {
        if reading {
            failedMigration.withLock { reason in
                if case .migrationFailed(let message) = update { reason = message }
                else { reason = nil }
            }
        }
        inbox.withLock { $0.append(update) }
        if !reading { writes.leave() }
    }

    func acknowledge() {
        readIssue = nil
        writeIssue = nil
    }

    /// Never publish an intermediate result over a newer optimistic edit.
    /// A successful reload can repair a read error, but can't undo lost work.
    func drain() -> Value? {
        let updates = inbox.withLock { items in
            defer { items = [] }
            return items
        }
        guard !updates.isEmpty else { return nil }
        pending -= updates.count
        for update in updates {
            switch update {
            case .confirmed(let value):
                confirmed = value
                blocked = false
                readIssue = nil
            case .unreadable(let message), .migrationFailed(let message):
                blocked = true
                readIssue = message
            case .failed(let message, let previous):
                if let previous {
                    confirmed = previous
                    blocked = false
                    readIssue = nil
                }
                writeIssue = message
            case .unchanged:
                break
            }
        }
        return pending == 0 ? confirmed : nil
    }
}
