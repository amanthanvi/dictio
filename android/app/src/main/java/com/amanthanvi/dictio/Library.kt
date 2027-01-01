package com.amanthanvi.dictio

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.referentialEqualityPolicy
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import java.io.File
import java.lang.ref.WeakReference
import java.util.concurrent.CompletableFuture
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.future.asDeferred
import kotlinx.coroutines.withContext

/**
 * Saved and recent words, newest first, in two local durable files. Only `saved.json` is part of
 * the owner's backup, see `res/xml/data_extraction_rules.xml`.
 *
 * State reads are observable from Compose. Each file has a serial background worker with
 * atomic replacement, fsync, last-known-good backups, generation ordering and rollback.
 */
class Library internal constructor(
    private val store: LibraryStore,
    loadInBackground: Boolean = false,
) {
    constructor(folder: File, loadInBackground: Boolean = false) : this(FileLibraryStore(folder), loadInBackground)

    private val stateLock = Any()
    private val savedWrites = LibraryWriteQueue.saved.Stream {
        synchronized(stateLock) {
            savedBlockReason = ISSUE_SAVED_STALE
            reportIssueLocked(ISSUE_SAVED_STALE)
        }
    }
    private val recentWrites = LibraryWriteQueue.recent.Stream {
        synchronized(stateLock) {
            recentBlockReason = ISSUE_RECENT_STALE
            history = history.copy(paused = true)
            reportIssueLocked(ISSUE_RECENT_STALE)
        }
    }

    private var savedWords by mutableStateOf(emptyList<String>(), referentialEqualityPolicy())
    private var history by mutableStateOf(RecentSnapshot(paused = true))

    // Each file can accept and persist edits as soon as it loads. Keep both
    // shelves hidden until their initial edits are applied in full.
    val saved: List<String> get() = if (ready) savedWords else emptyList()
    val recent: List<String> get() = if (ready) history.words else emptyList()
    val recordsRecent: Boolean get() = ready && !history.paused

    // One banner at a time. A newer failure can cover an earlier one without
    // dismissing it. Each distinct notice has at most one pending copy.
    private var storageIssues by mutableStateOf(emptyList<StorageNotice>())
    internal val storageNotice get() = storageIssues.firstOrNull()

    // A callback can arrive after another failure, even one with identical text.
    internal inner class StorageNotice(val message: String) {
        fun dismiss() {
            synchronized(stateLock) {
                if (this !in storageIssues) return
                if (message == ISSUE_RECENT_WRITE_FAILED) recentFailure = null
                Snapshot.withMutableSnapshot { storageIssues = storageIssues - this@StorageNotice }
            }
        }
    }

    var storageIssue: String?
        get() = storageNotice?.message
        set(value) {
            if (value == null) storageNotice?.dismiss()
            else synchronized(stateLock) {
                Snapshot.withMutableSnapshot { reportIssueLocked(value) }
            }
        }

    // Build the full index once per load or import, outside the UI lock.
    // A small observable overlay keeps individual toggles O(1) and puts
    // membership and the ordered list in the same Compose snapshot.
    private var savedIndex by mutableStateOf<Set<String>>(emptySet(), referentialEqualityPolicy())
    private val edits = mutableStateMapOf<String, Boolean>()
    private var deferredSaved: MutableList<() -> Unit>? = mutableListOf()
    private var deferredRecent: MutableList<() -> Unit>? = mutableListOf()
    private var savedLoad: CompletableFuture<Unit>? = null
    private var recentLoad: CompletableFuture<Unit>? = null
    private var savedEdit: CompletableFuture<Boolean>? = null
    private var recentEdit: CompletableFuture<Boolean>? = null
    var ready by mutableStateOf(false)
        private set

    private var durableSaved: List<String> = emptyList()
    private var undoGaps = emptyList<UndoGap>()
    private var durableUndoGaps = emptyList<UndoGap>()
    private var durableRecent: RecentSnapshot = RecentSnapshot()
    private var savedGeneration: Long = 0L
    private var durableSavedGeneration: Long = 0L
    private var recentGeneration: Long = 0L
    private var durableRecentGeneration: Long = 0L
    private var savedBlockReason by mutableStateOf<String?>(null)
    private var recentBlockReason: String? = null

    private var savedStartupIssue: String? = null
    private var recentStartupIssue: String? = null

    init {
        if (loadInBackground) {
            recentLoad = LibraryWriteQueue.recent.initialize(::loadRecent)
            savedLoad = LibraryWriteQueue.saved.initialize(::loadSaved)
        } else {
            flushPendingWrites()
            loadRecent()
            loadSaved()
        }
    }

    private fun loadSaved() {
        val result = store.loadSaved()
        val words = when (result) {
            is StoreLoadResult.Loaded -> result.value
            is StoreLoadResult.Recovered -> result.value
            is StoreLoadResult.IoError -> result.fallbackValue.orEmpty()
            else -> emptyList()
        }
        val index = words.toHashSet()
        synchronized(stateLock) {
            durableSaved = words
            savedBlockReason = when (result) {
                StoreLoadResult.Corrupted -> ISSUE_SAVED_CORRUPT
                is StoreLoadResult.IoError -> ISSUE_SAVED_IO
                else -> null
            }
            savedStartupIssue = savedBlockReason ?: (result as? StoreLoadResult.Recovered)?.let {
                if (it.primaryWasCorrupt) ISSUE_SAVED_RECOVERED_CORRUPT else ISSUE_SAVED_RECOVERED_BACKUP
            }
            if (result.needsSeed()) {
                savedWrites.enqueue(0L, { store.writeSaved(words) }, {}, { false })
            }
            val waiting = deferredSaved
            deferredSaved = null
            Snapshot.withMutableSnapshot {
                savedWords = words
                savedIndex = index
                waiting?.forEach { it() }
                publishIfReadyLocked()
            }
        }
    }

    private fun loadRecent() {
        val result = store.loadRecent()
        // An unreadable primary can be newer than its mirror. Never infer
        // a recording preference or display old history from that mirror.
        val initial = when (result) {
            is StoreLoadResult.Loaded -> result.value
            is StoreLoadResult.Recovered -> result.value
            StoreLoadResult.Absent -> RecentSnapshot()
            else -> RecentSnapshot(paused = true)
        }
        synchronized(stateLock) {
            durableRecent = initial
            recentBlockReason = when (result) {
                StoreLoadResult.Corrupted -> ISSUE_RECENT_CORRUPT
                is StoreLoadResult.IoError -> ISSUE_RECENT_IO
                else -> null
            }
            recentStartupIssue = recentBlockReason ?: (result as? StoreLoadResult.Recovered)?.let {
                if (it.primaryWasCorrupt) ISSUE_RECENT_RECOVERED_CORRUPT else ISSUE_RECENT_RECOVERED_BACKUP
            }
            if (result.needsSeed()) {
                recentWrites.enqueue(0L, { store.writeRecent(initial) }, {}, { false })
            }
            val waiting = deferredRecent
            deferredRecent = null
            Snapshot.withMutableSnapshot {
                history = initial
                waiting?.forEach { it() }
                publishIfReadyLocked()
            }
        }
    }

    private fun publishIfReadyLocked() {
        if (deferredSaved != null || deferredRecent != null) return
        // A write may already have failed while the other shelf was loading.
        storageIssues = storageIssues + listOfNotNull(savedStartupIssue, recentStartupIssue).map(::StorageNotice)
        ready = true
    }

    private fun StoreLoadResult<*>.needsSeed(): Boolean =
        this is StoreLoadResult.Loaded && (migratedFromLegacy || needsBackupSeed)

    internal val canExportSaved: Boolean
        get() = ready && savedBlockReason == null && savedWords.isNotEmpty()

    internal suspend fun savedForExport(): List<String>? {
        // A restored picker can return before startup. Recent is independent and
        // need not finish loading before we can export the saved shelf.
        savedLoad?.asDeferred()?.await()
        return synchronized(stateLock) {
            if (deferredSaved != null || savedBlockReason != null) null else savedWords.takeIf { it.isNotEmpty() }
        }
    }

    internal fun isSaved(word: String): Boolean = ready && containsSaved(word)

    private fun containsSaved(word: String): Boolean = edits[word] ?: (word in savedIndex)

    private fun canEditSavedLocked(): Boolean {
        val reason = savedBlockReason ?: return true
        reportIssueLocked(reason)
        return false
    }

    fun setSaved(word: String, on: Boolean) {
        synchronized(stateLock) {
            deferredSaved?.let {
                it.add { setSaved(word, on) }
                return
            }
            if (!canEditSavedLocked()) return
            val alreadySaved = containsSaved(word)
            if (on && savedWords.firstOrNull() == word) return
            if (!on && !alreadySaved) return
            editSavedLocked(word, on) {
                if (on) add(word)
                if (alreadySaved) {
                    savedWords.forEachIndexed { index, saved ->
                        if (saved == word) trackRemovalLocked(index) else add(saved)
                    }
                } else {
                    addAll(savedWords)
                }
                if (on) trackInsertionLocked()
            }
        }
    }

    // Track one position per live Undo action, in shelf order. Appends always
    // follow these gaps, even when reimporting a former neighbor. Replace the
    // small list on edits so each queued write can roll back its positions.
    private data class UndoGap(val removal: WeakReference<SavedRemoval>, val index: Int)

    private fun trackRemovalLocked(index: Int, removal: SavedRemoval? = null) {
        if (undoGaps.isEmpty() && removal == null) return
        val gaps = undoGaps.filterTo(ArrayList()) { it.removal.get() != null }
        val after = gaps.indexOfLast { it.index <= index } + 1
        for (i in after until gaps.size) gaps[i] = gaps[i].copy(index = gaps[i].index - 1)
        if (removal != null) gaps.add(after, UndoGap(WeakReference(removal), index))
        undoGaps = gaps
    }

    private fun trackInsertionLocked(undo: SavedRemoval? = null): Int {
        if (undoGaps.isEmpty() && undo == null) return 0
        val gaps = undoGaps.filterTo(ArrayList()) { it.removal.get() != null }
        val after = if (undo == null) 0 else gaps.indexOfFirst { it.removal.get() === undo }
        if (after < 0) return -1
        val index = if (undo == null) 0 else gaps.removeAt(after).index
        for (i in after until gaps.size) gaps[i] = gaps[i].copy(index = gaps[i].index + 1)
        undoGaps = gaps
        return index
    }

    internal inner class SavedRemoval(val word: String) {
        fun undo() {
            synchronized(stateLock) {
                if (containsSaved(word) || !canEditSavedLocked()) return
                val position = trackInsertionLocked(this)
                if (position < 0) return
                editSavedLocked(word, true) {
                    addAll(savedWords)
                    add(position, this@SavedRemoval.word)
                }
            }
        }
    }

    internal fun removeSaved(word: String): SavedRemoval? = synchronized(stateLock) {
        if (!ready || !canEditSavedLocked()) return null
        val index = savedWords.indexOf(word)
        if (index < 0) return null
        val removal = SavedRemoval(word)
        editSavedLocked(word, false) {
            trackRemovalLocked(index, removal)
            addAll(savedWords)
            removeAt(index)
        }
        removal
    }

    private inline fun editSavedLocked(word: String, on: Boolean, edit: MutableList<String>.() -> Unit) {
        val next = buildList(savedWords.size + 1, edit)
        val generation = ++savedGeneration
        Snapshot.withMutableSnapshot {
            savedWords = next
            if (on == (word in savedIndex)) edits.remove(word) else edits[word] = on
        }
        if (generation == savedGeneration) enqueueSavedWrite(generation, next, waiter = null)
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
        try {
            savedLoad?.get()
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
        if (Thread.currentThread().isInterrupted) return SavedImportResult.Failed(ISSUE_SAVED_WRITE_FAILED)
        synchronized(stateLock) {
            if (deferredSaved != null) return SavedImportResult.Failed(ISSUE_SAVED_WRITE_FAILED)
            savedBlockReason?.let {
                reportIssueLocked(it)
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
                    savedWords = plan.merged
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
            val (base, generation) = synchronized(stateLock) { savedWords to savedGeneration }
            val (plan, index) = indexedSavedMerge(base, input)
            synchronized(stateLock) {
                if (generation == savedGeneration) return apply(plan, index)
            }
        }
        // Guarantee progress after repeated concurrent edits. The incoming
        // collection has already been copied outside the lock.
        return synchronized(stateLock) {
            val (plan, index) = indexedSavedMerge(savedWords, input)
            apply(plan, index)
        }
    }

    fun record(word: String) = updateRecent(reportBlocked = false) {
        if (paused || words.firstOrNull() == word) this
        else copy(words = (listOf(word) + (words - word)).take(RECENT_LIMIT))
    }

    fun removeRecent(word: String) = updateRecent { copy(words = words - word) }

    fun clearRecent() = updateRecent { copy(words = emptyList()) }

    fun keepRecent(on: Boolean) = updateRecent { copy(paused = !on) }

    private fun updateRecent(
        reportBlocked: Boolean = true,
        update: RecentSnapshot.() -> RecentSnapshot,
    ) {
        synchronized(stateLock) {
            deferredRecent?.let {
                it.add { updateRecent(reportBlocked, update) }
                return
            }
            recentBlockReason?.let {
                if (reportBlocked) reportIssueLocked(it)
                return
            }
            val next = history.update()
            if (next == history) return
            val generation = ++recentGeneration
            // A visit to a full list drops the oldest word too, but keeps the size.
            if (next.words.size < history.words.size) removing = removing + (history.words - next.words.toSet())
            Snapshot.withMutableSnapshot { history = next }
            if (generation == recentGeneration) enqueueRecentWrite(generation, next)
        }
    }

    private fun enqueueSavedWrite(
        generation: Long,
        snapshot: List<String>,
        waiter: CompletableFuture<Boolean>?,
    ) {
        // A save or import supersedes an older removal of the same word.
        // Keep this with the snapshot so a failed write can restore the gap.
        if (undoGaps.isNotEmpty()) {
            undoGaps = undoGaps.filter { gap ->
                val word = gap.removal.get()?.word
                word != null && !containsSaved(word)
            }
        }
        val gaps = undoGaps
        val completion = savedWrites.enqueue(
            generation = generation,
            perform = { store.writeSaved(snapshot) },
            onSuccess = {
                synchronized(stateLock) {
                    if (generation > durableSavedGeneration) {
                        durableSaved = snapshot
                        durableUndoGaps = gaps
                        durableSavedGeneration = generation
                    }
                    if (generation == savedGeneration) {
                        clearWriteIssueLocked(ISSUE_SAVED_WRITE_FAILED)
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
                    undoGaps = durableUndoGaps
                    Snapshot.withMutableSnapshot {
                        savedWords = rollback
                        savedIndex = index
                        edits.clear()
                        reportIssueLocked(ISSUE_SAVED_WRITE_FAILED)
                    }
                    true
                }
            },
            waiter = waiter,
        )
        // Imports already wait for durability on their background caller.
        if (waiter == null) savedEdit = completion
    }

    // What the reader asked for and didn't get. An automatic visit that
    // succeeds later must not hide that a pause or removal is still undone.
    private var recentFailure: RecentFailure? = null
    private var removing = emptySet<String>()

    private class RecentFailure {
        private var paused: Boolean? = null
        private val removed = mutableSetOf<String>()
        val resolved get() = paused == null && removed.isEmpty()

        // Several edits can roll back together.
        fun include(before: RecentSnapshot, attempted: RecentSnapshot, removing: Set<String>) {
            if (before.paused != attempted.paused) paused = attempted.paused
            // A removal can already be on disk when a later visit fails.
            removed += before.words.filter { it in removing && it !in attempted.words }
        }

        fun persisted(written: RecentSnapshot) {
            if (written.paused == paused) paused = null
            removed.retainAll(written.words.toSet())
        }
    }

    private fun enqueueRecentWrite(generation: Long, snapshot: RecentSnapshot) {
        recentEdit = recentWrites.enqueue(
            generation = generation,
            perform = { store.writeRecent(snapshot) },
            onSuccess = {
                synchronized(stateLock) {
                    if (generation > durableRecentGeneration) {
                        recentFailure?.persisted(snapshot)
                        durableRecent = snapshot
                        durableRecentGeneration = generation
                    }
                    if (generation == recentGeneration) {
                        removing = emptySet()
                        if (recentFailure?.resolved != false) clearWriteIssueLocked(ISSUE_RECENT_WRITE_FAILED)
                    }
                }
            },
            onFailure = {
                synchronized(stateLock) {
                    if (recentGeneration != generation) return@synchronized false
                    recentFailure = (recentFailure ?: RecentFailure()).apply {
                        include(durableRecent, snapshot, removing)
                    }
                    removing = emptySet()
                    recentGeneration++
                    durableRecentGeneration = recentGeneration
                    Snapshot.withMutableSnapshot {
                        history = durableRecent
                        reportIssueLocked(ISSUE_RECENT_WRITE_FAILED)
                    }
                    true
                }
            },
        )
    }

    private fun reportIssueLocked(message: String) {
        // A blocked edit can surface a read error before both shelves load.
        // Do not present it a second time at startup, even if dismissed early.
        if (message == savedStartupIssue) savedStartupIssue = null
        if (message == recentStartupIssue) recentStartupIssue = null
        storageIssues = listOf(StorageNotice(message)) + storageIssues.filterNot { it.message == message }
    }

    private fun clearWriteIssueLocked(message: String) {
        storageIssues.firstOrNull { it.message == message }?.dismiss()
    }

    // Only wait for a read if a user edit depends on it. Replay may drop
    // a visit (paused), or enqueue a write that must also finish before stop.
    fun finishChanges() {
        if (synchronized(stateLock) { !deferredRecent.isNullOrEmpty() }) recentLoad?.join()
        if (synchronized(stateLock) { !deferredSaved.isNullOrEmpty() }) savedLoad?.join()
        synchronized(stateLock) { recentEdit }?.join()
        synchronized(stateLock) { savedEdit }?.join()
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

        // Wait for all queued writes and rollback callbacks to finish before reopening.
        internal fun flushPendingWrites() {
            LibraryWriteQueue.recent.flush()
            LibraryWriteQueue.saved.flush()
        }
    }
}
