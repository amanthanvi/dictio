package com.amanthanvi.dictio

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.referentialEqualityPolicy
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import java.io.File
import java.util.concurrent.CompletableFuture
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Saved and recent words, newest first, in two local durable files. Only `saved.json` is part of
 * the owner's backup, see `res/xml/data_extraction_rules.xml`.
 *
 * State reads are observable from Compose. Writes run serially off the main thread with atomic
 * replacement, fsync, last-known-good backups, generation ordering, and rollback on failure.
 */
class Library internal constructor(
    private val store: LibraryStore,
    loadInBackground: Boolean = false,
) {
    constructor(folder: File, loadInBackground: Boolean = false) : this(FileLibraryStore(folder), loadInBackground)

    private enum class IssueSource {
        Startup,
        SavedWrite,
        RecentWrite,
    }

    private val stateLock = Any()
    private val savedWrites = LibraryWriteQueue.Stream {
        synchronized(stateLock) {
            savedBlockReason = ISSUE_SAVED_STALE
            reportIssueLocked(ISSUE_SAVED_STALE, IssueSource.SavedWrite)
        }
    }
    private val recentWrites = LibraryWriteQueue.Stream {
        synchronized(stateLock) {
            recentBlockReason = ISSUE_RECENT_STALE
            recordsRecent = false
            reportIssueLocked(ISSUE_RECENT_STALE, IssueSource.RecentWrite)
        }
    }

    var saved by mutableStateOf(emptyList<String>(), referentialEqualityPolicy())
        private set
    var recent by mutableStateOf(emptyList<String>())
        private set
    var recordsRecent by mutableStateOf(false)
        private set

    private var storageIssueState by mutableStateOf<String?>(null)

    /** Sanitized storage status or failure notice observable by the UI; assign `null` to dismiss. */
    var storageIssue: String?
        get() = storageIssueState
        set(value) {
            synchronized(stateLock) {
                Snapshot.withMutableSnapshot {
                    storageIssueState = value
                }
                if (value == null) issueSource = null
            }
        }

    // Build the full index once per load or import, outside the UI lock.
    // A small observable overlay keeps individual toggles O(1) and puts
    // membership and the ordered list in the same Compose snapshot.
    private var savedIndex by mutableStateOf<Set<String>>(emptySet(), referentialEqualityPolicy())
    private val edits = mutableStateMapOf<String, Boolean>()
    private var deferred: MutableList<() -> Unit>? = mutableListOf()
    var ready by mutableStateOf(false)
        private set

    private var durableSaved: List<String> = emptyList()
    private var durableRecent: RecentSnapshot = RecentSnapshot()
    private var savedGeneration: Long = 0L
    private var durableSavedGeneration: Long = 0L
    private var recentGeneration: Long = 0L
    private var durableRecentGeneration: Long = 0L
    private var savedBlockReason: String? = null
    private var recentBlockReason: String? = null
    private var issueSource: IssueSource? = null

    init {
        if (loadInBackground) {
            LibraryWriteQueue.initialize { load() }
        } else {
            flushPendingWrites()
            load()
        }
    }

    private fun load() {
        val savedLoad = store.loadSaved()
        val recentLoad = store.loadRecent()
        val words = when (savedLoad) {
            is StoreLoadResult.Loaded -> savedLoad.value
            is StoreLoadResult.Recovered -> savedLoad.value
            is StoreLoadResult.IoError -> savedLoad.fallbackValue.orEmpty()
            else -> emptyList()
        }
        // An unreadable primary can be newer than its mirror. Never infer
        // a recording preference or display old history from that mirror.
        val history = when (recentLoad) {
            is StoreLoadResult.Loaded -> recentLoad.value
            is StoreLoadResult.Recovered -> recentLoad.value
            StoreLoadResult.Absent -> RecentSnapshot()
            else -> RecentSnapshot(paused = true)
        }
        val index = words.toHashSet()
        synchronized(stateLock) {
            durableSaved = words
            durableRecent = history
            savedBlockReason = when (savedLoad) {
                StoreLoadResult.Corrupted -> ISSUE_SAVED_CORRUPT
                is StoreLoadResult.IoError -> ISSUE_SAVED_IO
                else -> null
            }
            recentBlockReason = when (recentLoad) {
                StoreLoadResult.Corrupted -> ISSUE_RECENT_CORRUPT
                is StoreLoadResult.IoError -> ISSUE_RECENT_IO
                else -> null
            }
            val startupIssue = combineStartupIssues(
                savedBlockReason ?: (savedLoad as? StoreLoadResult.Recovered<*>)?.let {
                    if (it.primaryWasCorrupt) ISSUE_SAVED_RECOVERED_CORRUPT else ISSUE_SAVED_RECOVERED_BACKUP
                },
                recentBlockReason ?: (recentLoad as? StoreLoadResult.Recovered<*>)?.let {
                    if (it.primaryWasCorrupt) ISSUE_RECENT_RECOVERED_CORRUPT else ISSUE_RECENT_RECOVERED_BACKUP
                },
            )
            seedBackups(savedLoad.needsSeed(), recentLoad.needsSeed())
            val waiting = deferred
            deferred = null
            // Publish one coherent snapshot, even if Clear or Pause was
            // requested while the disk read was in progress.
            Snapshot.withMutableSnapshot {
                saved = words
                savedIndex = index
                recent = history.words
                recordsRecent = !history.paused
                if (startupIssue != null) {
                    storageIssueState = startupIssue
                    issueSource = IssueSource.Startup
                }
                waiting?.forEach { it() }
                ready = true
            }
        }
    }

    private fun StoreLoadResult<*>.needsSeed(): Boolean =
        this is StoreLoadResult.Loaded && (migratedFromLegacy || needsBackupSeed)

    private fun seedBackups(shouldSeedSaved: Boolean, shouldSeedRecent: Boolean) {
        if (shouldSeedSaved) {
            val seed = durableSaved
            savedWrites.enqueue(
                generation = 0L,
                perform = { store.writeSaved(seed) },
                onSuccess = {},
                onFailure = { false },
            )
        }
        if (shouldSeedRecent) {
            val seed = durableRecent
            recentWrites.enqueue(
                generation = 0L,
                perform = { store.writeRecent(seed) },
                onSuccess = {},
                onFailure = { false },
            )
        }
    }

    internal fun isSaved(word: String): Boolean = edits[word] ?: (word in savedIndex)

    fun setSaved(word: String, on: Boolean) {
        val generation: Long
        val next: List<String>
        synchronized(stateLock) {
            deferred?.let {
                it.add { setSaved(word, on) }
                return
            }
            savedBlockReason?.let {
                reportIssueLocked(it, IssueSource.SavedWrite)
                return
            }
            val alreadySaved = isSaved(word)
            if (on && saved.firstOrNull() == word) return
            if (!on && !alreadySaved) return
            next = buildList(saved.size + 1) {
                if (on) add(word)
                if (alreadySaved) saved.filterNotTo(this) { it == word } else addAll(saved)
            }
            savedGeneration++
            generation = savedGeneration
            Snapshot.withMutableSnapshot {
                saved = next
                if (on == (word in savedIndex)) edits.remove(word) else edits[word] = on
            }
            enqueueSavedWrite(generation, next, waiter = null)
        }
    }

    /**
     * Imports pre-parsed words after existing saved words, deduplicating exact matches and
     * retaining unresolved entries. Waits for durable persistence before reporting success.
     */
    suspend fun importSaved(incoming: List<String>, lexicon: Lexicon): SavedImportResult =
        withContext(Dispatchers.IO) {
            importSavedDurable(incoming, lookupRows = lexicon::rows)
        }

    internal fun importSavedDurable(
        incoming: List<String>,
        lookupRows: ((List<String>) -> List<Hit>)? = null,
    ): SavedImportResult {
        if (!ready) flushPendingWrites()
        if (Thread.currentThread().isInterrupted) return SavedImportResult.Failed(ISSUE_SAVED_WRITE_FAILED)
        synchronized(stateLock) {
            if (deferred != null) return SavedImportResult.Failed(ISSUE_SAVED_WRITE_FAILED)
            savedBlockReason?.let {
                reportIssueLocked(it, IssueSource.SavedWrite)
                return SavedImportResult.Failed(it)
            }
        }
        val waiter = CompletableFuture<Boolean>()
        val plan = prepareImport(incoming.toList(), waiter)
        // Once queued, the write cannot be cancelled. Preserve the caller's
        // interrupt status and report the actual outcome of that generation.
        if (!waiter.join()) return SavedImportResult.Failed(ISSUE_SAVED_WRITE_FAILED)
        val unavailable = lookupRows?.let { countUnavailableWords(plan.addedWords, it) } ?: 0
        return SavedImportResult.Imported(ImportSummary(plan.addedWords.size, plan.duplicates, unavailable))
    }

    private fun prepareImport(
        input: List<String>,
        waiter: CompletableFuture<Boolean>,
    ): SavedMergePlan {
        fun apply(plan: SavedMergePlan, index: Set<String>): SavedMergePlan {
            // A previous write can fail to reconcile during the unlocked merge.
            if (savedBlockReason != null) {
                waiter.complete(false)
                return plan
            }
            if (plan.addedWords.isNotEmpty()) {
                Snapshot.withMutableSnapshot {
                    saved = plan.merged
                    savedIndex = index
                    edits.clear()
                }
            } else if (savedGeneration == durableSavedGeneration) {
                waiter.complete(true)
                return plan
            }
            // A duplicate may exist only in an optimistic, in-flight save.
            // Coalesce with it or retry that snapshot if it fails.
            savedGeneration++
            enqueueSavedWrite(savedGeneration, plan.merged, waiter)
            return plan
        }

        repeat(3) {
            val (base, generation) = synchronized(stateLock) { saved to savedGeneration }
            val (plan, index) = indexedSavedMerge(base, input)
            synchronized(stateLock) {
                if (generation == savedGeneration) return apply(plan, index)
            }
        }
        // Guarantee progress after repeated concurrent edits. The incoming
        // collection has already been copied outside the lock.
        return synchronized(stateLock) {
            val (plan, index) = indexedSavedMerge(saved, input)
            apply(plan, index)
        }
    }

    fun record(word: String) {
        val generation: Long
        val snapshot: RecentSnapshot
        synchronized(stateLock) {
            deferred?.let {
                it.add { record(word) }
                return
            }
            if (recentBlockReason != null) return
            if (!recordsRecent || recent.firstOrNull() == word) return
            val next = (listOf(word) + (recent - word)).take(RECENT_LIMIT)
            snapshot = RecentSnapshot(next, paused = !recordsRecent)
            recentGeneration++
            generation = recentGeneration
            Snapshot.withMutableSnapshot {
                recent = next
            }
            enqueueRecentWrite(generation, snapshot)
        }
    }

    fun removeRecent(word: String) {
        val generation: Long
        val snapshot: RecentSnapshot
        synchronized(stateLock) {
            deferred?.let {
                it.add { removeRecent(word) }
                return
            }
            recentBlockReason?.let {
                reportIssueLocked(it, IssueSource.RecentWrite)
                return
            }
            val next = recent - word
            if (next.size == recent.size) return
            snapshot = RecentSnapshot(next, paused = !recordsRecent)
            recentGeneration++
            generation = recentGeneration
            Snapshot.withMutableSnapshot {
                recent = next
            }
            enqueueRecentWrite(generation, snapshot)
        }
    }

    fun clearRecent() {
        val generation: Long
        val snapshot: RecentSnapshot
        synchronized(stateLock) {
            deferred?.let {
                it.add { clearRecent() }
                return
            }
            recentBlockReason?.let {
                reportIssueLocked(it, IssueSource.RecentWrite)
                return
            }
            if (recent.isEmpty()) return
            snapshot = RecentSnapshot(emptyList(), paused = !recordsRecent)
            recentGeneration++
            generation = recentGeneration
            Snapshot.withMutableSnapshot {
                recent = emptyList()
            }
            enqueueRecentWrite(generation, snapshot)
        }
    }

    fun keepRecent(on: Boolean) {
        val generation: Long
        val snapshot: RecentSnapshot
        synchronized(stateLock) {
            deferred?.let {
                it.add { keepRecent(on) }
                return
            }
            recentBlockReason?.let {
                reportIssueLocked(it, IssueSource.RecentWrite)
                return
            }
            if (recordsRecent == on) return
            snapshot = RecentSnapshot(recent, paused = !on)
            recentGeneration++
            generation = recentGeneration
            Snapshot.withMutableSnapshot {
                recordsRecent = on
            }
            enqueueRecentWrite(generation, snapshot)
        }
    }

    private fun enqueueSavedWrite(
        generation: Long,
        snapshot: List<String>,
        waiter: CompletableFuture<Boolean>?,
    ) {
        savedWrites.enqueue(
            generation = generation,
            perform = { store.writeSaved(snapshot) },
            onSuccess = {
                synchronized(stateLock) {
                    if (generation > durableSavedGeneration) {
                        durableSaved = snapshot
                        durableSavedGeneration = generation
                    }
                    if (issueSource == IssueSource.SavedWrite && generation == savedGeneration && savedBlockReason == null) {
                        Snapshot.withMutableSnapshot {
                            storageIssueState = null
                        }
                        issueSource = null
                    }
                }
            },
            onFailure = failed@{
                val rollback = synchronized(stateLock) {
                    if (savedGeneration != generation) return@failed false
                    durableSaved
                }
                val index = rollback.toHashSet()
                synchronized(stateLock) {
                    if (savedGeneration != generation) return@failed false
                    savedGeneration++
                    durableSavedGeneration = savedGeneration
                    issueSource = IssueSource.SavedWrite
                    Snapshot.withMutableSnapshot {
                        saved = rollback
                        savedIndex = index
                        edits.clear()
                        storageIssueState = ISSUE_SAVED_WRITE_FAILED
                    }
                    true
                }
            },
            waiter = waiter,
        )
    }

    private fun enqueueRecentWrite(generation: Long, snapshot: RecentSnapshot) {
        recentWrites.enqueue(
            generation = generation,
            perform = { store.writeRecent(snapshot) },
            onSuccess = {
                synchronized(stateLock) {
                    if (generation > durableRecentGeneration) {
                        durableRecent = snapshot
                        durableRecentGeneration = generation
                    }
                    if (issueSource == IssueSource.RecentWrite && generation == recentGeneration && recentBlockReason == null) {
                        Snapshot.withMutableSnapshot {
                            storageIssueState = null
                        }
                        issueSource = null
                    }
                }
            },
            onFailure = {
                synchronized(stateLock) {
                    if (recentGeneration != generation) return@synchronized false
                    recentGeneration++
                    durableRecentGeneration = recentGeneration
                    issueSource = IssueSource.RecentWrite
                    Snapshot.withMutableSnapshot {
                        recent = durableRecent.words
                        recordsRecent = !durableRecent.paused
                        storageIssueState = ISSUE_RECENT_WRITE_FAILED
                    }
                    true
                }
            },
        )
    }

    private fun reportIssueLocked(message: String, source: IssueSource) {
        issueSource = source
        storageIssueState = message
    }

    // Leaving a read-only screen during startup should never wait for a
    // large import to be decoded. A deferred mutation still needs a fence.
    fun finishChanges() {
        val needsFlush = synchronized(stateLock) {
            !deferred.isNullOrEmpty() || savedGeneration != durableSavedGeneration ||
                recentGeneration != durableRecentGeneration
        }
        if (needsFlush) flushPendingWrites()
    }

    companion object {
        const val RECENT_LIMIT = 200

        internal const val ISSUE_SAVED_CORRUPT =
            "Saved words could not be read. Saving is paused to avoid overwriting the existing file."
        internal const val ISSUE_SAVED_IO =
            "Saved words could not be opened right now. Saving is paused to protect the existing file."
        internal const val ISSUE_SAVED_RECOVERED_CORRUPT =
            "Saved words could not be read and were restored from the last good backup."
        internal const val ISSUE_SAVED_RECOVERED_BACKUP =
            "Saved words were restored from the last good backup."
        internal const val ISSUE_SAVED_WRITE_FAILED =
            "Could not save changes to Saved words. Your previous list was kept."
        private const val ISSUE_SAVED_STALE =
            "Saved words may be out of date. Restart Dictio to resume saving."

        internal const val ISSUE_RECENT_CORRUPT =
            "Recent words could not be read. History is paused to avoid overwriting the existing file."
        internal const val ISSUE_RECENT_IO =
            "Recent words could not be opened right now. History is paused to protect the existing file."
        internal const val ISSUE_RECENT_RECOVERED_CORRUPT =
            "Recent words could not be read and were restored from the last good backup."
        internal const val ISSUE_RECENT_RECOVERED_BACKUP =
            "Recent words were restored from the last good backup."
        internal const val ISSUE_RECENT_WRITE_FAILED =
            "Could not update Recent words. Previous history was kept."
        private const val ISSUE_RECENT_STALE =
            "Recent words may be out of date. History is paused until you restart Dictio."

        private fun combineStartupIssues(savedIssue: String?, recentIssue: String?): String? =
            when {
                savedIssue != null && recentIssue != null -> "$savedIssue $recentIssue"
                savedIssue != null -> savedIssue
                else -> recentIssue
            }

        // Wait for all queued writes and rollback callbacks to finish before reopening or leaving.
        internal fun flushPendingWrites() {
            LibraryWriteQueue.flush()
        }
    }
}
