package com.amanthanvi.dictio

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.mutableStateSetOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import java.io.File
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutionException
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
) {
    constructor(folder: File) : this(FileLibraryStore(folder))

    private enum class IssueSource {
        Startup,
        SavedWrite,
        RecentWrite,
    }

    private val stateLock = Any()
    private val instanceId = LibraryWriteQueue.nextInstanceId()
    private val savedWriteKey = "${store.writeKeyPrefix}#saved"
    private val recentWriteKey = "${store.writeKeyPrefix}#recent"

    var saved by mutableStateOf(emptyList<String>())
        private set
    var recent by mutableStateOf(emptyList<String>())
        private set
    var recordsRecent by mutableStateOf(true)
        private set

    private var storageIssueState by mutableStateOf<String?>(null)

    /** Sanitized storage status or failure notice observable by the UI; assign `null` to dismiss. */
    var storageIssue: String?
        get() = storageIssueState
        set(value) {
            synchronized(stateLock) {
                commitState(notify = false) {
                    storageIssueState = value
                }
                if (value == null) issueSource = null
            }
        }

    private val savedSet = mutableStateSetOf<String>()

    private var durableSaved: List<String> = emptyList()
    private var durableRecent: RecentSnapshot = RecentSnapshot()
    private var savedGeneration: Long = 0L
    private var durableSavedGeneration: Long = 0L
    private var recentGeneration: Long = 0L
    private var durableRecentGeneration: Long = 0L
    private var savedBlocked: Boolean = false
    private var savedBlockReason: String? = null
    private var recentBlocked: Boolean = false
    private var recentBlockReason: String? = null
    private var issueSource: IssueSource? = null

    init {
        // Ensure a fresh instance pointed at the same folder sees any previously queued writes.
        flushPendingWrites()

        val savedLoad = store.loadSaved()
        val recentLoad = store.loadRecent()

        var savedStartupIssue: String? = null
        var recentStartupIssue: String? = null
        var shouldSeedSaved = false
        var shouldSeedRecent = false

        when (savedLoad) {
            StoreLoadResult.Absent -> {
                durableSaved = emptyList()
            }
            is StoreLoadResult.Loaded -> {
                durableSaved = savedLoad.value
                shouldSeedSaved = savedLoad.migratedFromLegacy || savedLoad.needsBackupSeed
            }
            is StoreLoadResult.Recovered -> {
                durableSaved = savedLoad.value
                savedStartupIssue = if (savedLoad.primaryWasCorrupt) {
                    ISSUE_SAVED_RECOVERED_CORRUPT
                } else {
                    ISSUE_SAVED_RECOVERED_BACKUP
                }
            }
            StoreLoadResult.Corrupted -> {
                durableSaved = emptyList()
                savedBlocked = true
                savedBlockReason = ISSUE_SAVED_CORRUPT
                savedStartupIssue = ISSUE_SAVED_CORRUPT
            }
            is StoreLoadResult.IoError -> {
                durableSaved = savedLoad.fallbackValue.orEmpty()
                savedBlocked = true
                savedBlockReason = ISSUE_SAVED_IO
                savedStartupIssue = ISSUE_SAVED_IO
            }
        }

        when (recentLoad) {
            StoreLoadResult.Absent -> {
                durableRecent = RecentSnapshot()
            }
            is StoreLoadResult.Loaded -> {
                durableRecent = recentLoad.value
                shouldSeedRecent = recentLoad.migratedFromLegacy || recentLoad.needsBackupSeed
            }
            is StoreLoadResult.Recovered -> {
                durableRecent = recentLoad.value
                recentStartupIssue = if (recentLoad.primaryWasCorrupt) {
                    ISSUE_RECENT_RECOVERED_CORRUPT
                } else {
                    ISSUE_RECENT_RECOVERED_BACKUP
                }
            }
            StoreLoadResult.Corrupted -> {
                // Fail closed on history recording if we cannot read whether history was paused.
                durableRecent = RecentSnapshot(words = emptyList(), paused = true)
                recentBlocked = true
                recentBlockReason = ISSUE_RECENT_CORRUPT
                recentStartupIssue = ISSUE_RECENT_CORRUPT
            }
            is StoreLoadResult.IoError -> {
                durableRecent = recentLoad.fallbackValue ?: RecentSnapshot(words = emptyList(), paused = true)
                recentBlocked = true
                recentBlockReason = ISSUE_RECENT_IO
                recentStartupIssue = ISSUE_RECENT_IO
            }
        }

        saved = durableSaved
        savedSet.addAll(durableSaved)
        recent = durableRecent.words
        recordsRecent = !durableRecent.paused

        val startupIssue = combineStartupIssues(savedStartupIssue, recentStartupIssue)
        if (startupIssue != null) {
            storageIssueState = startupIssue
            issueSource = IssueSource.Startup
        }

        if (shouldSeedSaved && !savedBlocked) {
            val seed = durableSaved
            LibraryWriteQueue.enqueue(
                key = savedWriteKey,
                instanceId = instanceId,
                generation = 0L,
                perform = { store.writeSaved(seed) },
                onSuccess = {},
                onFailure = { /* Best-effort migration/backup seed must not error on read-only open. */ },
            )
        }
        if (shouldSeedRecent && !recentBlocked) {
            val seed = durableRecent
            LibraryWriteQueue.enqueue(
                key = recentWriteKey,
                instanceId = instanceId,
                generation = 0L,
                perform = { store.writeRecent(seed) },
                onSuccess = {},
                onFailure = { /* Best-effort migration/backup seed must not error on read-only open. */ },
            )
        }
    }

    internal fun isSaved(word: String): Boolean = word in savedSet

    fun setSaved(word: String, on: Boolean) {
        val generation: Long
        val next: List<String>
        synchronized(stateLock) {
            if (savedBlocked) {
                reportIssueLocked(savedBlockReason ?: ISSUE_SAVED_CORRUPT, IssueSource.SavedWrite, notify = false)
                return
            }
            val alreadySaved = word in savedSet
            if (on && saved.firstOrNull() == word) return
            if (!on && !alreadySaved) return
            next = buildList(saved.size + 1) {
                if (on) add(word)
                if (alreadySaved) saved.filterNotTo(this) { it == word } else addAll(saved)
            }
            savedGeneration++
            generation = savedGeneration
            commitState(notify = false) {
                saved = next
                if (on) savedSet.add(word) else savedSet.remove(word)
            }
        }
        enqueueSavedWrite(generation, next, waiter = null)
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
        val plan: SavedMergePlan
        val generation: Long
        synchronized(stateLock) {
            if (savedBlocked) {
                val message = savedBlockReason ?: ISSUE_SAVED_CORRUPT
                reportIssueLocked(message, IssueSource.SavedWrite, notify = true)
                return SavedImportResult.Failed(message)
            }
            plan = planSavedMerge(saved, incoming)
            if (plan.addedWords.isEmpty()) {
                return SavedImportResult.Imported(
                    ImportSummary(added = 0, duplicates = plan.duplicates, unavailable = 0),
                )
            }
            savedGeneration++
            generation = savedGeneration
            commitState(notify = true) {
                saved = plan.merged
                savedSet.addAll(plan.addedWords)
            }
        }

        val waiter = CompletableFuture<Boolean>()
        enqueueSavedWrite(generation, plan.merged, waiter = waiter)
        val persisted = try {
            waiter.get()
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return SavedImportResult.Failed(ISSUE_SAVED_WRITE_FAILED)
        } catch (_: ExecutionException) {
            false
        }
        if (!persisted) {
            return SavedImportResult.Failed(ISSUE_SAVED_WRITE_FAILED)
        }
        val unavailable = lookupRows?.let { countUnavailableWords(plan.addedWords, it) } ?: 0
        return SavedImportResult.Imported(
            ImportSummary(
                added = plan.addedWords.size,
                duplicates = plan.duplicates,
                unavailable = unavailable,
            ),
        )
    }

    fun record(word: String) {
        val generation: Long
        val snapshot: RecentSnapshot
        synchronized(stateLock) {
            if (recentBlocked) return
            if (!recordsRecent || recent.firstOrNull() == word) return
            val next = (listOf(word) + (recent - word)).take(RECENT_LIMIT)
            snapshot = RecentSnapshot(next, paused = !recordsRecent)
            recentGeneration++
            generation = recentGeneration
            commitState(notify = false) {
                recent = next
            }
        }
        enqueueRecentWrite(generation, snapshot)
    }

    fun removeRecent(word: String) {
        val generation: Long
        val snapshot: RecentSnapshot
        synchronized(stateLock) {
            if (recentBlocked) {
                reportIssueLocked(recentBlockReason ?: ISSUE_RECENT_CORRUPT, IssueSource.RecentWrite, notify = false)
                return
            }
            val next = recent - word
            if (next.size == recent.size) return
            snapshot = RecentSnapshot(next, paused = !recordsRecent)
            recentGeneration++
            generation = recentGeneration
            commitState(notify = false) {
                recent = next
            }
        }
        enqueueRecentWrite(generation, snapshot)
    }

    fun clearRecent() {
        val generation: Long
        val snapshot: RecentSnapshot
        synchronized(stateLock) {
            if (recentBlocked) {
                reportIssueLocked(recentBlockReason ?: ISSUE_RECENT_CORRUPT, IssueSource.RecentWrite, notify = false)
                return
            }
            if (recent.isEmpty()) return
            snapshot = RecentSnapshot(emptyList(), paused = !recordsRecent)
            recentGeneration++
            generation = recentGeneration
            commitState(notify = false) {
                recent = emptyList()
            }
        }
        enqueueRecentWrite(generation, snapshot)
    }

    fun keepRecent(on: Boolean) {
        val generation: Long
        val snapshot: RecentSnapshot
        synchronized(stateLock) {
            if (recentBlocked) {
                reportIssueLocked(recentBlockReason ?: ISSUE_RECENT_CORRUPT, IssueSource.RecentWrite, notify = false)
                return
            }
            if (recordsRecent == on) return
            snapshot = RecentSnapshot(recent, paused = !on)
            recentGeneration++
            generation = recentGeneration
            commitState(notify = false) {
                recordsRecent = on
            }
        }
        enqueueRecentWrite(generation, snapshot)
    }

    private fun enqueueSavedWrite(
        generation: Long,
        snapshot: List<String>,
        waiter: CompletableFuture<Boolean>?,
    ) {
        LibraryWriteQueue.enqueue(
            key = savedWriteKey,
            instanceId = instanceId,
            generation = generation,
            perform = { store.writeSaved(snapshot) },
            onSuccess = {
                synchronized(stateLock) {
                    if (generation > durableSavedGeneration) {
                        durableSaved = snapshot
                        durableSavedGeneration = generation
                    }
                    if (issueSource == IssueSource.SavedWrite && generation == savedGeneration) {
                        commitState(notify = true) {
                            storageIssueState = null
                        }
                        issueSource = null
                    }
                }
            },
            onFailure = {
                synchronized(stateLock) {
                    if (savedGeneration == generation) {
                        val rollback = durableSaved
                        savedGeneration++
                        commitState(notify = true) {
                            saved = rollback
                            savedSet.clear()
                            savedSet.addAll(rollback)
                            storageIssueState = ISSUE_SAVED_WRITE_FAILED
                        }
                        issueSource = IssueSource.SavedWrite
                    }
                }
            },
            waiter = waiter,
        )
    }

    private fun enqueueRecentWrite(generation: Long, snapshot: RecentSnapshot) {
        LibraryWriteQueue.enqueue(
            key = recentWriteKey,
            instanceId = instanceId,
            generation = generation,
            perform = { store.writeRecent(snapshot) },
            onSuccess = {
                synchronized(stateLock) {
                    if (generation > durableRecentGeneration) {
                        durableRecent = snapshot
                        durableRecentGeneration = generation
                    }
                    if (issueSource == IssueSource.RecentWrite && generation == recentGeneration) {
                        commitState(notify = true) {
                            storageIssueState = null
                        }
                        issueSource = null
                    }
                }
            },
            onFailure = {
                synchronized(stateLock) {
                    if (recentGeneration == generation) {
                        val rollback = durableRecent
                        recentGeneration++
                        commitState(notify = true) {
                            recent = rollback.words
                            recordsRecent = !rollback.paused
                            storageIssueState = ISSUE_RECENT_WRITE_FAILED
                        }
                        issueSource = IssueSource.RecentWrite
                    }
                }
            },
        )
    }

    private fun reportIssueLocked(message: String, source: IssueSource, notify: Boolean) {
        commitState(notify = notify) {
            storageIssueState = message
        }
        issueSource = source
    }

    private inline fun commitState(notify: Boolean, crossinline block: () -> Unit) {
        Snapshot.withMutableSnapshot { block() }
        if (notify) {
            Snapshot.sendApplyNotifications()
        }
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
