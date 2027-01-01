package com.amanthanvi.dictio

import androidx.compose.runtime.snapshots.Snapshot
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LibraryStorageTests {
    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext

    private fun tempFolder(prefix: String = "lib-storage"): File =
        File(context.cacheDir, "$prefix-${UUID.randomUUID()}").apply { mkdirs() }

    @Test fun closingADeferredVisitWaitsOnlyForRecentEvenWhenPaused() {
        for (paused in listOf(false, true)) {
            val folder = tempFolder()
            val disk = FileLibraryStore(folder)
            val initial = RecentSnapshot(listOf("prior"), paused)
            disk.writeRecent(initial)
            val savedStarted = CountDownLatch(1)
            val releaseSaved = CountDownLatch(1)
            val releaseRecent = CountDownLatch(1)
            val writing = CountDownLatch(1)
            val releaseWrite = CountDownLatch(1)
            val writes = AtomicInteger()
            val library = Library(object : LibraryStore by disk {
                override fun loadSaved(): StoreLoadResult<List<String>> {
                    savedStarted.countDown()
                    check(releaseSaved.await(10, TimeUnit.SECONDS))
                    return disk.loadSaved()
                }

                override fun loadRecent(): StoreLoadResult<RecentSnapshot> {
                    check(releaseRecent.await(10, TimeUnit.SECONDS))
                    return disk.loadRecent()
                }

                override fun writeRecent(snapshot: RecentSnapshot) {
                    writes.incrementAndGet()
                    writing.countDown()
                    check(releaseWrite.await(10, TimeUnit.SECONDS))
                    disk.writeRecent(snapshot)
                }
            }, loadInBackground = true)
            try {
                assertTrue(savedStarted.await(5, TimeUnit.SECONDS))
                library.record("visit")
                val close = CompletableFuture.runAsync { library.finishChanges() }
                releaseRecent.countDown()
                if (!paused) {
                    assertTrue(writing.await(5, TimeUnit.SECONDS))
                    assertFalse(close.isDone)
                }
                releaseWrite.countDown()
                close.get(5, TimeUnit.SECONDS)
                assertFalse(library.ready)
                assertTrue(library.recent.isEmpty())
                assertFalse(library.recordsRecent)
                val expected = if (paused) initial else RecentSnapshot(listOf("visit", "prior"))
                assertEquals(if (paused) 0 else 1, writes.get())
                assertEquals(expected, (disk.loadRecent() as StoreLoadResult.Loaded).value)
                releaseSaved.countDown()
                Library.flushPendingWrites()
                assertTrue(library.ready)
                assertEquals(expected.words, library.recent)
                assertEquals(!paused, library.recordsRecent)
            } finally {
                releaseWrite.countDown()
                releaseRecent.countDown()
                releaseSaved.countDown()
                Library.flushPendingWrites()
                folder.deleteRecursively()
            }
        }
    }

    @Test fun pauseAndClearPersistWhileAnImportIsWritingSaved() {
        val folder = tempFolder()
        val disk = FileLibraryStore(folder)
        disk.writeRecent(RecentSnapshot(listOf("private")))
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val library = Library(object : LibraryStore by disk {
            override fun writeSaved(words: List<String>) {
                started.countDown()
                check(release.await(10, TimeUnit.SECONDS))
                disk.writeSaved(words)
            }
        })
        val importing = CompletableFuture.supplyAsync { library.importSavedDurable(listOf("saved")) }
        try {
            assertTrue(started.await(5, TimeUnit.SECONDS))
            library.keepRecent(false)
            library.record("ignored")
            CompletableFuture.runAsync { library.finishChanges() }.get(5, TimeUnit.SECONDS)
            assertEquals(RecentSnapshot(listOf("private"), paused = true), (disk.loadRecent() as StoreLoadResult.Loaded).value)
            library.clearRecent()
            CompletableFuture.runAsync { library.finishChanges() }.get(5, TimeUnit.SECONDS)
            assertEquals(RecentSnapshot(paused = true), (disk.loadRecent() as StoreLoadResult.Loaded).value)
            assertFalse(importing.isDone)
            release.countDown()
            assertTrue(importing.get(5, TimeUnit.SECONDS) is SavedImportResult.Imported)
            val reopened = Library(disk)
            assertEquals(listOf("saved"), reopened.saved)
            assertTrue(reopened.recent.isEmpty())
            assertFalse(reopened.recordsRecent)
        } finally {
            release.countDown()
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    @Test
    fun backgroundReadOrdersEarlyEditsAfterTheActualPrivacyPreference() {
        val folder = tempFolder()
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val disk = FileLibraryStore(folder)
        try {
            disk.writeSaved(listOf("kept", "drop"))
            disk.writeRecent(RecentSnapshot(listOf("prior"), paused = true))
            val store = object : LibraryStore by disk {
                override fun loadSaved(): StoreLoadResult<List<String>> {
                    entered.countDown()
                    check(release.await(10, TimeUnit.SECONDS))
                    return disk.loadSaved()
                }

                override fun loadRecent(): StoreLoadResult<RecentSnapshot> {
                    check(release.await(10, TimeUnit.SECONDS))
                    return disk.loadRecent()
                }
            }
            val library = Library(store, loadInBackground = true)
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            assertFalse(library.ready)
            assertFalse(library.recordsRecent)
            library.record("private")
            library.setSaved("drop", false)
            library.setSaved("new", true)
            library.keepRecent(true)
            library.record("visible")
            library.keepRecent(false)
            library.record("private-later")
            assertTrue(library.recent.isEmpty())
            release.countDown()
            library.finishChanges()
            assertTrue(library.ready)
            assertEquals(listOf("new", "kept"), library.saved)
            assertTrue(library.isSaved("new"))
            assertFalse(library.isSaved("drop"))
            assertEquals(listOf("visible", "prior"), library.recent)
            assertFalse(library.recordsRecent)
            val reopened = Library(folder)
            assertEquals(library.saved, reopened.saved)
            assertEquals(library.recent, reopened.recent)
            assertFalse(reopened.recordsRecent)
        } finally {
            release.countDown()
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    @Test fun clearAndPauseAreAppliedBeforePublishingReady() {
        val folder = tempFolder()
        val disk = FileLibraryStore(folder)
        disk.writeRecent(RecentSnapshot(listOf("private")))
        val gate = CountDownLatch(1)
        val library = Library(object : LibraryStore by disk {
            override fun loadRecent(): StoreLoadResult<RecentSnapshot> {
                check(gate.await(10, TimeUnit.SECONDS))
                return disk.loadRecent()
            }
        }, loadInBackground = true)
        val flashed = AtomicBoolean(false)
        val observer = Snapshot.registerApplyObserver { _, _ ->
            if (library.ready && (library.recordsRecent || library.recent.isNotEmpty())) flashed.set(true)
        }
        try {
            // Saved can finish in the opposite order without exposing a partial library.
            library.setSaved("first", true)
            val importing = CompletableFuture.supplyAsync { library.importSavedDurable(listOf("second")) }
            assertTrue(importing.get(5, TimeUnit.SECONDS) is SavedImportResult.Imported)
            assertEquals(listOf("first", "second"), (disk.loadSaved() as StoreLoadResult.Loaded).value)
            assertFalse(library.ready)
            assertTrue(library.saved.isEmpty())
            assertFalse(library.isSaved("first"))
            library.clearRecent()
            library.keepRecent(false)
            library.record("ignored")
            gate.countDown()
            library.finishChanges()
            assertTrue(library.ready)
            assertEquals(listOf("first", "second"), library.saved)
            assertTrue(library.isSaved("first"))
            assertFalse(flashed.get())
            val reopened = Library(disk)
            assertTrue(reopened.recent.isEmpty())
            assertFalse(reopened.recordsRecent)
        } finally {
            gate.countDown()
            observer.dispose()
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    @Test fun unreadablePrimaryNeverRevealsStaleHistoryOrAllowsOverwritingDamagedSaved() {
        val folder = tempFolder()
        val disk = FileLibraryStore(folder)
        disk.writeRecent(RecentSnapshot(listOf("private")))
        disk.writeSaved(listOf("still visible"))
        val history = File(folder, "recent.json")
        check(history.delete() && history.mkdir())
        val primary = File(folder, "saved.json")
        primary.writeText("preserve me")
        check(File(folder, "saved.json.corrupt").mkdir())
        val library = Library(folder)
        library.record("ignored")
        library.keepRecent(true)
        library.setSaved("still visible", false)
        library.finishChanges()
        assertFalse(library.recordsRecent)
        assertTrue(library.recent.isEmpty())
        assertEquals(listOf("still visible"), library.saved)
        assertEquals("preserve me", primary.readText())
        assertTrue(history.isDirectory)
    }

    @Test fun duplicateImportWaitsForDurabilityAndRetriesOnlyThePendingSnapshot() {
        for (permanent in listOf(true, false)) {
            val disk = FileLibraryStore(tempFolder())
            val first = CountDownLatch(1)
            val release = CountDownLatch(1)
            val library = Library(object : LibraryStore by disk {
                override fun writeSaved(words: List<String>) {
                    if (first.count != 0L) {
                        first.countDown()
                        check(release.await(5, TimeUnit.SECONDS))
                        throw IOException("transient")
                    }
                    if (permanent) throw IOException("full")
                    disk.writeSaved(words)
                }
            })
            library.setSaved("alpha", true)
            assertTrue(first.await(5, TimeUnit.SECONDS))
            val read = CountDownLatch(1)
            val words = object : AbstractList<String>() {
                override val size = 1
                override fun get(index: Int): String = "alpha".also { read.countDown() }
            }
            val result = CompletableFuture.supplyAsync { library.importSavedDurable(words) }
            try {
                assertTrue(read.await(5, TimeUnit.SECONDS))
            } finally {
                release.countDown()
            }
            assertEquals(!permanent, result.get(5, TimeUnit.SECONDS) is SavedImportResult.Imported)
            assertEquals(!permanent, Library(disk).isSaved("alpha"))
        }
    }

    @Test fun failedWaiterFollowsOnlyEditsThatCarryItsSnapshot() {
        for (rolledBack in listOf(true, false)) {
            val stream = LibraryWriteQueue.saved.Stream()
            val waiter = CompletableFuture<Boolean>()
            stream.enqueue(1L, { throw IOException("first") }, {}, {
                stream.enqueue(2L, {}, {}, { false })
                rolledBack
            }, waiter)
            assertEquals(!rolledBack, waiter.get(5, TimeUnit.SECONDS))
            Library.flushPendingWrites()
        }
    }

    @Test fun callbackFailuresKeepTheWorkerAliveAndReportTheActualWriteResult() {
        val issues = AtomicInteger()
        val stream = LibraryWriteQueue.saved.Stream { issues.incrementAndGet() }
        val failed = CompletableFuture<Boolean>()
        val committed = CompletableFuture<Boolean>()
        val next = CompletableFuture<Boolean>()
        lateinit var worker: Thread
        stream.enqueue(1L, {
            worker = Thread.currentThread()
            throw IOException("write failed")
        }, {}, {
            stream.enqueue(2L, {}, { error("could not publish") }, { false }, committed)
            error("could not roll back")
        }, failed)
        assertFalse(failed.get(5, TimeUnit.SECONDS))
        assertTrue(committed.get(5, TimeUnit.SECONDS))
        assertEquals(2, issues.get())
        stream.enqueue(3L, { check(worker === Thread.currentThread()) }, {}, { true }, next)
        assertTrue(next.get(5, TimeUnit.SECONDS))
    }

    @Test fun undoKeepsTheLastWordBetweenNewSavesAndImportsAfterReopen() {
        val folder = tempFolder()
        try {
            val library = Library(folder)
            library.setSaved("original", true)
            library.finishChanges()
            val removal = checkNotNull(library.removeSaved("original"))
            assertTrue(library.importSavedDurable(listOf("imported")) is SavedImportResult.Imported)
            library.setSaved("newest", true)
            removal.undo()
            library.finishChanges()
            val expected = listOf("newest", "original", "imported")
            assertEquals(expected, library.saved)
            assertEquals(expected, Library(folder).saved)
        } finally {
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    @Test fun undoDoesNotFollowARemovedNeighborToItsNewImportPosition() {
        val folder = tempFolder()
        try {
            val library = Library(folder)
            library.importSavedDurable(listOf("a", "b", "c"))
            val removal = checkNotNull(library.removeSaved("b"))
            library.setSaved("a", false)
            assertTrue(library.importSavedDurable(listOf("a")) is SavedImportResult.Imported)
            removal.undo()
            library.finishChanges()
            val expected = listOf("b", "c", "a")
            assertEquals(expected, library.saved)
            assertEquals(expected, Library(folder).saved)
        } finally {
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    @Test fun oldUndoCannotRestoreAWordRemovedAgainAfterSavingOrImportingIt() {
        for (importAgain in listOf(false, true)) {
            val folder = tempFolder()
            try {
                val library = Library(folder)
                library.importSavedDurable(listOf("a", "b", "c"))
                val older = checkNotNull(library.removeSaved("b"))
                if (importAgain) {
                    library.importSavedDurable(listOf("b"))
                } else {
                    library.setSaved("b", true)
                }
                val readded = library.saved
                val newer = checkNotNull(library.removeSaved("b"))
                older.undo()
                assertEquals(listOf("a", "c"), library.saved)
                newer.undo()
                library.finishChanges()
                assertEquals(readded, library.saved)
                assertEquals(readded, Library(folder).saved)
            } finally {
                Library.flushPendingWrites()
                folder.deleteRecursively()
            }
        }
    }

    @Test fun failedReSaveRestoresTheUndoThatBelongsToTheDurableRemoval() {
        val folder = tempFolder()
        try {
            val fail = AtomicBoolean(false)
            val library = Library(FaultyStore(FileLibraryStore(folder), fail::get) { false })
            val original = listOf("a", "b", "c")
            library.importSavedDurable(original)
            val removal = checkNotNull(library.removeSaved("b"))
            library.finishChanges()
            fail.set(true)
            library.setSaved("b", true)
            library.finishChanges()
            assertEquals(listOf("a", "c"), library.saved)
            fail.set(false)
            removal.undo()
            library.finishChanges()
            assertEquals(original, Library(folder).saved)
        } finally {
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    @Test fun rollbackRestoresAdjacentUndoPositionsWithTheDurableList() {
        val folder = tempFolder()
        try {
            val fail = AtomicBoolean(false)
            val library = Library(FaultyStore(FileLibraryStore(folder), fail::get) { false })
            val original = listOf("a", "b", "c", "d")
            library.importSavedDurable(original)
            val first = checkNotNull(library.removeSaved("b"))
            val second = checkNotNull(library.removeSaved("c"))
            library.finishChanges()
            fail.set(true)
            library.setSaved("failed", true)
            library.finishChanges()
            assertEquals(listOf("a", "d"), library.saved)
            assertEquals(Library.ISSUE_SAVED_WRITE_FAILED, library.storageIssue)
            fail.set(false)
            second.undo()
            first.undo()
            library.finishChanges()
            assertEquals(original, library.saved)
            assertEquals(original, Library(folder).saved)
        } finally {
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    @Test fun undoUsesSavedNeighborsAcrossPrependsAndImportsAndIgnoresReaddedWords() {
        val folder = tempFolder()
        try {
            val library = Library(folder)
            val original = listOf("a", "b", "c")
            library.importSavedDurable(original)
            val before = library.saved
            val middle = checkNotNull(library.removeSaved("b"))
            assertEquals("b", middle.word)
            assertFalse(library.isSaved("b"))
            assertNull(library.removeSaved("b"))
            library.setSaved("new", true)
            library.importSavedDurable(listOf("last"))
            middle.undo()
            assertTrue(library.isSaved("b"))
            assertEquals(listOf("new", "a", "b", "c", "last"), library.saved)
            assertEquals(original, before)

            val tail = checkNotNull(library.removeSaved("last"))
            library.importSavedDurable(listOf("appended"))
            library.setSaved("newer", true)
            tail.undo()
            assertEquals(listOf("newer", "new", "a", "b", "c", "last", "appended"), library.saved)

            val removed = checkNotNull(library.removeSaved("b"))
            library.setSaved("b", true)
            removed.undo()
            library.finishChanges()
            val expected = listOf("b", "newer", "new", "a", "c", "last", "appended")
            assertEquals(expected, library.saved)
            assertEquals(expected, Library(folder).saved)
        } finally {
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    @Test fun savedCollectionsPreserveMembershipAndOrderAcrossReopen() {
        for (size in listOf(100, 1_000, 10_000, 50_000)) {
            val folder = tempFolder()
            try {
                val words = List(size) { "fixture-$it" }
                val library = Library(folder)
                val started = System.nanoTime()
                val result = library.importSavedDurable(words + "fixture-0")
                val loaded = System.nanoTime()
                assertEquals(SavedImportResult.Imported(ImportSummary(size, 1, 0)), result)
                val reopened = Library(folder)
                val decoded = System.nanoTime()
                assertEquals(words, reopened.saved)
                val answers = context.lexicon.suggest("seren").hits
                assertEquals("serene", answers.first().word)
                val times = LongArray(100)
                var matches = 0
                for (i in times.indices) {
                    val start = System.nanoTime()
                    for (hit in answers) if (reopened.isSaved(hit.word)) matches++
                    if (reopened.isSaved(words.last())) matches++
                    times[i] = System.nanoTime() - start
                }
                assertEquals(100, matches)
                times.sort()
                android.util.Log.i("DictioFixture", "words=$size importMs=${(loaded-started)/1e6} reopenMs=${(decoded-loaded)/1e6} membershipP95us=${times[94]/1e3}")
                reopened.setSaved("serene", true)
                Library.flushPendingWrites()
                assertEquals("serene", Library(folder).saved.first())
            } finally {
                Library.flushPendingWrites()
                folder.deleteRecursively()
            }
        }
    }

    private fun assertSanitized(issue: String?, folder: File) {
        assertNotNull(issue)
        val text = issue!!
        assertTrue(text.isNotBlank())
        assertFalse("Diagnostic leaked folder path: $text", folder.absolutePath in text)
        assertFalse("Diagnostic leaked exception class: $text", "Exception" in text)
        assertFalse("Diagnostic leaked stack trace: $text", "\n\tat " in text)
    }

    @Test
    fun absentFolderInitializesCleanlyWithoutIssue() {
        val missingDir = File(context.cacheDir, "absent-${UUID.randomUUID()}")
        assertFalse(missingDir.exists())

        val lib = Library(missingDir)
        assertEquals(emptyList<String>(), lib.saved)
        assertEquals(emptyList<String>(), lib.recent)
        assertTrue(lib.recordsRecent)
        assertNull(lib.storageIssue)

        lib.setSaved("serene", true)
        lib.record("ephemeral")
        val reopened = Library(missingDir)
        assertEquals(listOf("serene"), reopened.saved)
        assertEquals(listOf("ephemeral"), reopened.recent)
        assertNull(reopened.storageIssue)
    }

    @Test
    fun legacyFormatMigratesPreservingOrderDuplicatesPauseAndBackup() {
        val folder = tempFolder("legacy")
        File(folder, "saved.json").writeText("""["run","Polish","run","café"]""")
        File(folder, "recent.json").writeText("""{"words":["dog","cat","dog"],"paused":true}""")

        val loaded = Library(folder)
        assertEquals(listOf("run", "Polish", "café"), loaded.saved)
        assertEquals(listOf("dog", "cat"), loaded.recent)
        assertFalse(loaded.recordsRecent)
        assertNull(loaded.storageIssue)

        Library.flushPendingWrites()
        val migratedSaved = File(folder, "saved.json").readText()
        val migratedRecent = File(folder, "recent.json").readText()
        assertTrue("Expected v2 saved envelope", "\"version\":2" in migratedSaved)
        assertTrue("Expected crc32 tag in saved", "\"crc32\"" in migratedSaved)
        assertTrue("Expected v2 recent envelope", "\"version\":2" in migratedRecent)
        assertTrue("Expected .good backup for saved", File(folder, "saved.json.good").isFile)
        assertTrue("Expected .good backup for recent", File(folder, "recent.json.good").isFile)

        // History pause remains enforced and survives another reopen.
        loaded.record("should-not-record")
        val reopened = Library(folder)
        assertEquals(listOf("run", "Polish", "café"), reopened.saved)
        assertEquals(listOf("dog", "cat"), reopened.recent)
        assertFalse(reopened.recordsRecent)
        assertNull(reopened.storageIssue)
    }

    @Test
    fun legacyEmptyRecentObjectMigratesCleanly() {
        val folder = tempFolder("legacy-empty-recent")
        // Legacy kotlinx.serialization omitted default fields, writing `{}` for empty non-paused Recent.
        File(folder, "recent.json").writeText("{}")

        val lib = Library(folder)
        assertEquals(emptyList<String>(), lib.recent)
        assertTrue(lib.recordsRecent)
        assertNull(lib.storageIssue)
    }

    @Test
    fun corruptedSavedWithoutBackupRefusesSilentOverwriteAndLeavesRecentWorking() {
        val folder = tempFolder("corrupt-saved")
        val rawCorrupt = """["unterminated"""
        val savedFile = File(folder, "saved.json")
        savedFile.writeText(rawCorrupt)

        val lib = Library(folder)
        assertEquals(emptyList<String>(), lib.saved)
        assertSanitized(lib.storageIssue, folder)

        // Mutations to Saved must NOT overwrite the unreadable file.
        lib.setSaved("serene", true)
        val importResult = lib.importSavedDurable(listOf("ephemeral"))
        Library.flushPendingWrites()

        assertTrue(importResult is SavedImportResult.Failed)
        assertEquals(emptyList<String>(), lib.saved)
        assertFalse(lib.isSaved("serene"))
        assertEquals(rawCorrupt, savedFile.readText())
        assertSanitized(lib.storageIssue, folder)

        // Recent remains independently functional.
        lib.record("calm")
        Library.flushPendingWrites()
        assertEquals(listOf("calm"), lib.recent)
        assertEquals(rawCorrupt, savedFile.readText())

        // UI can clear storageIssue to null.
        lib.storageIssue = null
        assertNull(lib.storageIssue)
    }

    @Test
    fun corruptedRecentWithoutBackupFailsClosedForHistoryPrivacy() {
        val folder = tempFolder("corrupt-recent")
        val rawCorrupt = "not-json"
        val recentFile = File(folder, "recent.json")
        recentFile.writeText(rawCorrupt)

        val lib = Library(folder)
        assertEquals(emptyList<String>(), lib.recent)
        assertFalse("Corrupt recent store must fail closed for privacy", lib.recordsRecent)
        assertSanitized(lib.storageIssue, folder)

        lib.record("private-word")
        lib.keepRecent(true)
        lib.clearRecent()
        Library.flushPendingWrites()

        assertEquals(emptyList<String>(), lib.recent)
        assertFalse(lib.recordsRecent)
        assertEquals(rawCorrupt, recentFile.readText())

        // Saved remains independently writable.
        lib.setSaved("serene", true)
        Library.flushPendingWrites()
        assertEquals(listOf("serene"), lib.saved)
    }

    @Test
    fun futureSchemaInvalidUtf8AndZeroByteFilesAreRejectedAsCorrupt() {
        val cases = listOf(
            "empty-bytes" to ByteArray(0),
            "invalid-utf8" to byteArrayOf(0xFF.toByte(), 0xFE.toByte(), 0x80.toByte()),
            "future-version" to """{"version":99,"words":["alpha"]}""".encodeToByteArray(),
            "bad-crc" to """{"version":2,"words":["alpha"],"crc32":"00000000"}""".encodeToByteArray(),
            "wrong-type" to """{"words":["alpha"]}""".encodeToByteArray(),
        )
        for ((name, payload) in cases) {
            val folder = tempFolder(name)
            val savedFile = File(folder, "saved.json")
            savedFile.writeBytes(payload)

            val lib = Library(folder)
            assertEquals("case=$name", emptyList<String>(), lib.saved)
            assertSanitized(lib.storageIssue, folder)

            lib.setSaved("newWord", true)
            Library.flushPendingWrites()
            assertEquals("case=$name should not mutate", emptyList<String>(), lib.saved)
            assertTrue("case=$name should preserve original bytes", savedFile.readBytes().contentEquals(payload))
        }
    }

    @Test
    fun ioErrorIsDistinguishedFromAbsenceAndPreventsOverwrite() {
        val folder = tempFolder("io-error")
        // Making saved.json a directory reliably triggers an I/O error without relying on chmod.
        val savedAsDir = File(folder, "saved.json").apply { mkdirs() }
        File(savedAsDir, "marker").writeText("keep")

        val lib = Library(folder)
        assertEquals(emptyList<String>(), lib.saved)
        assertSanitized(lib.storageIssue, folder)
        assertEquals(Library.ISSUE_SAVED_IO, lib.storageIssue)

        lib.setSaved("alpha", true)
        Library.flushPendingWrites()
        assertEquals(emptyList<String>(), lib.saved)
        assertTrue(savedAsDir.isDirectory)
        assertEquals("keep", File(savedAsDir, "marker").readText())
    }

    @Test
    fun corruptedPrimaryRecoversLastKnownGoodAndQuarantinesCorruptCopy() {
        val folder = tempFolder("recover-good")
        Library(folder).run {
            setSaved("alpha", true)
            setSaved("beta", true)
        }
        Library.flushPendingWrites()

        // Flip a byte inside a word so JSON stays syntactically valid while CRC32 detects bit-rot.
        val primary = File(folder, "saved.json")
        val corrupted = primary.readText().replace("alpha", "alphX")
        primary.writeText(corrupted)

        val recovered = Library(folder)
        assertEquals(listOf("beta", "alpha"), recovered.saved)
        assertTrue(recovered.isSaved("alpha"))
        assertTrue(recovered.isSaved("beta"))
        assertEquals(Library.ISSUE_SAVED_RECOVERED_CORRUPT, recovered.storageIssue)
        assertEquals(corrupted, File(folder, "saved.json.corrupt").readText())

        // Unrelated recent write must NOT clear the startup recovery banner.
        recovered.record("serene")
        Library.flushPendingWrites()
        assertEquals(Library.ISSUE_SAVED_RECOVERED_CORRUPT, recovered.storageIssue)

        // Subsequent edits persist normally and clean reopen has no issue.
        recovered.setSaved("gamma", true)
        val reopened = Library(folder)
        assertEquals(listOf("gamma", "beta", "alpha"), reopened.saved)
        assertNull(reopened.storageIssue)
    }

    @Test
    fun repeatedRecoveriesKeepEachDamagedPrimaryByteForByte() {
        for (saved in listOf(true, false)) {
            val folder = tempFolder("repeat-recovery")
            try {
                val disk = FileLibraryStore(folder)
                val words = listOf("kept")
                if (saved) disk.writeSaved(words) else disk.writeRecent(RecentSnapshot(words, paused = true))
                val name = if (saved) "saved.json" else "recent.json"
                val primary = File(folder, name)
                val good = File(folder, "$name.good").readBytes()
                val first = byteArrayOf(0, -1, 1, 2)
                val second = byteArrayOf(-128, 0, 3)
                val original = File(folder, "$name.corrupt")
                for (bytes in listOf(first, second)) {
                    primary.writeBytes(bytes)
                    val recovered = Library(folder)
                    val warning = if (saved) Library.ISSUE_SAVED_RECOVERED_CORRUPT else Library.ISSUE_RECENT_RECOVERED_CORRUPT
                    assertEquals(warning, recovered.storageIssue)
                    assertArrayEquals(good, primary.readBytes())
                    assertArrayEquals(good, File(folder, "$name.good").readBytes())
                    assertArrayEquals(first, original.readBytes())
                }
                val reopened = Library(folder)
                assertNull(reopened.storageIssue)
                assertEquals(words, if (saved) reopened.saved else reopened.recent)
                if (!saved) assertFalse(reopened.recordsRecent)
                val other = folder.listFiles().orEmpty().single { it.name.startsWith("$name.corrupt.") }
                assertArrayEquals(first, original.readBytes())
                assertArrayEquals(second, other.readBytes())
            } finally {
                Library.flushPendingWrites()
                folder.deleteRecursively()
            }
        }
    }

    @Test
    fun interruptedTempFilesAndLegacyAtomicBakRecoverCleanly() {
        val folder = tempFolder("interrupted-bak")
        // Simulate an interrupted legacy AtomicFile write: primary missing, .bak holds good data, .tmp/.new partial.
        File(folder, "saved.json.bak").writeText("""["Polish","run"]""")
        File(folder, "saved.json.new").writeText("""["broken""")
        File(folder, "saved.json.tmp.42.1").writeText("""{"version":2,"words":["partial""")

        val lib = Library(folder)
        assertEquals(listOf("Polish", "run"), lib.saved)
        assertEquals(Library.ISSUE_SAVED_RECOVERED_BACKUP, lib.storageIssue)
        assertFalse(File(folder, "saved.json.new").exists())
        assertFalse(File(folder, "saved.json.tmp.42.1").exists())

        val reopened = Library(folder)
        assertEquals(listOf("Polish", "run"), reopened.saved)
        assertNull(reopened.storageIssue)
    }

    @Test
    fun unrelatedVisitCannotDismissARolledBackRecentEditEvenBehindSaved() {
        val before = RecentSnapshot(listOf("prior", "older"))
        val visited = RecentSnapshot(listOf("visit", "prior", "older"))
        fun checkRetry(expected: RecentSnapshot, edit: Library.() -> Unit) {
            for (covered in listOf(false, true)) {
                val folder = tempFolder("recent-retry")
                try {
                    val disk = FileLibraryStore(folder)
                    disk.writeRecent(before)
                    val fail = AtomicBoolean(true)
                    val library = Library(FaultyStore(disk, fail::get, fail::get))
                    library.edit()
                    library.finishChanges()
                    assertTrue(library.recordsRecent)
                    assertEquals(before.words, library.recent)
                    assertEquals(before, (disk.loadRecent() as StoreLoadResult.Loaded).value)
                    assertEquals(Library.ISSUE_RECENT_WRITE_FAILED, library.storageIssue)
                    if (covered) {
                        library.setSaved("saved", true)
                        library.finishChanges()
                        assertEquals(Library.ISSUE_SAVED_WRITE_FAILED, library.storageIssue)
                    }

                    fail.set(false)
                    library.record("visit")
                    library.finishChanges()
                    assertEquals(visited, (disk.loadRecent() as StoreLoadResult.Loaded).value)
                    if (covered) {
                        assertEquals(Library.ISSUE_SAVED_WRITE_FAILED, library.storageIssue)
                        library.setSaved("saved", true)
                        library.finishChanges()
                    }
                    assertEquals(Library.ISSUE_RECENT_WRITE_FAILED, library.storageIssue)
                    library.edit()
                    library.finishChanges()
                    assertEquals(expected, (disk.loadRecent() as StoreLoadResult.Loaded).value)
                    assertNull(library.storageIssue)
                } finally {
                    Library.flushPendingWrites()
                    folder.deleteRecursively()
                }
            }
        }
        checkRetry(visited.copy(paused = true)) { keepRecent(false) }
        checkRetry(RecentSnapshot()) { clearRecent() }
        checkRetry(RecentSnapshot(listOf("visit", "older"))) { removeRecent("prior") }
    }

    @Test
    fun dismissTargetsOnlyTheDisplayedFailureAndPartialRetriesKeepTheRest() {
        val folder = tempFolder("dismiss")
        try {
            val disk = FileLibraryStore(folder)
            disk.writeRecent(RecentSnapshot(listOf("prior")))
            val fail = AtomicBoolean(true)
            val library = Library(FaultyStore(disk, fail::get, fail::get))
            library.setSaved("saved", true)
            library.finishChanges()
            val saved = checkNotNull(library.storageNotice)
            assertEquals(Library.ISSUE_SAVED_WRITE_FAILED, saved.message)
            library.keepRecent(false)
            library.finishChanges()
            val pause = checkNotNull(library.storageNotice)
            assertEquals(Library.ISSUE_RECENT_WRITE_FAILED, pause.message)
            saved.dismiss()
            assertTrue(library.storageNotice === pause)

            library.clearRecent()
            library.finishChanges()
            pause.dismiss() // Same message, different failure.
            assertEquals(Library.ISSUE_RECENT_WRITE_FAILED, library.storageIssue)
            fail.set(false)
            library.clearRecent()
            library.finishChanges()
            assertTrue(library.recordsRecent)
            assertTrue(library.recent.isEmpty())
            assertEquals(Library.ISSUE_RECENT_WRITE_FAILED, library.storageIssue)
            library.keepRecent(false)
            library.finishChanges()
            assertFalse(library.recordsRecent)
            assertNull(library.storageIssue)
        } finally {
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    @Test
    fun retryingARemovalDoesNotWaitForAWordThatAVisitPushedOut() {
        val folder = tempFolder("full")
        val release = CountDownLatch(1)
        try {
            val disk = FileLibraryStore(folder)
            val full = List(Library.RECENT_LIMIT) { "prior-$it" }
            disk.writeRecent(RecentSnapshot(full))
            val fail = AtomicBoolean(true)
            val library = Library(FaultyStore(disk, fail::get, fail::get))
            // Both changes fail in one write.
            LibraryWriteQueue.recent.initialize { check(release.await(10, TimeUnit.SECONDS)) }
            library.record("visit")
            library.removeRecent(full[5])
            release.countDown()
            library.finishChanges()
            assertEquals(full, library.recent)
            assertEquals(Library.ISSUE_RECENT_WRITE_FAILED, library.storageIssue)
            fail.set(false)
            library.removeRecent(full[5])
            library.finishChanges()
            assertEquals(full - full[5], library.recent)
            assertNull(library.storageIssue)
        } finally {
            release.countDown()
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    @Test
    fun aFailedVisitDoesNotReopenARemovalAlreadyOnDisk() {
        val folder = tempFolder("removed")
        val writing = CountDownLatch(1)
        val release = CountDownLatch(1)
        try {
            val disk = FileLibraryStore(folder)
            disk.writeRecent(RecentSnapshot(listOf("removed", "kept")))
            val writes = AtomicInteger()
            val library = Library(FaultyStore(disk, { false }) {
                // The removal succeeds, but not before the visit is waiting.
                when (writes.getAndIncrement()) {
                    0 -> { writing.countDown(); check(release.await(10, TimeUnit.SECONDS)); false }
                    1 -> true
                    else -> false
                }
            })
            library.removeRecent("removed")
            assertTrue(writing.await(10, TimeUnit.SECONDS))
            library.record("missed")
            release.countDown()
            library.finishChanges()
            assertEquals(listOf("kept"), library.recent)
            assertEquals(Library.ISSUE_RECENT_WRITE_FAILED, library.storageIssue)
            library.record("removed")
            library.finishChanges()
            assertEquals(listOf("removed", "kept"), library.recent)
            assertNull(library.storageIssue)
        } finally {
            release.countDown()
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    @Test
    fun retryClearsOnlyItsOwnWriteFailureEvenWhenTheOtherFailureIsHidden() {
        for (retrySavedFirst in listOf(false, true)) {
            val folder = tempFolder("retry")
            try {
                val fail = AtomicBoolean(true)
                val library = Library(FaultyStore(FileLibraryStore(folder), fail::get, fail::get))
                library.setSaved("first", true)
                library.finishChanges()
                assertEquals(Library.ISSUE_SAVED_WRITE_FAILED, library.storageIssue)
                library.keepRecent(false)
                library.finishChanges()
                assertEquals(Library.ISSUE_RECENT_WRITE_FAILED, library.storageIssue)
                assertTrue(library.saved.isEmpty())
                assertTrue(library.recordsRecent)

                fail.set(false)
                fun retry(saved: Boolean) {
                    if (saved) library.setSaved("first", true) else library.keepRecent(false)
                    library.finishChanges()
                }
                retry(retrySavedFirst)
                val remaining = if (retrySavedFirst) Library.ISSUE_RECENT_WRITE_FAILED else Library.ISSUE_SAVED_WRITE_FAILED
                assertEquals(remaining, library.storageIssue)
                retry(!retrySavedFirst)
                assertNull(library.storageIssue)
                val reopened = Library(folder)
                assertEquals(listOf("first"), reopened.saved)
                assertFalse(reopened.recordsRecent)
                assertNull(reopened.storageIssue)
            } finally {
                Library.flushPendingWrites()
                folder.deleteRecursively()
            }
        }
    }

    @Test
    fun writeFailureRollsBackSavedAndRecentToLastKnownGoodAndRecoversLater() {
        val folder = tempFolder("rollback")
        val backing = FileLibraryStore(folder)
        val failSaved = AtomicBoolean(false)
        val failRecent = AtomicBoolean(false)
        val store = FaultyStore(
            delegate = backing,
            shouldFailSaved = { failSaved.get() },
            shouldFailRecent = { failRecent.get() },
        )

        val lib = Library(store)
        lib.setSaved("first", true)
        lib.record("visited")
        Library.flushPendingWrites()
        assertEquals(listOf("first"), lib.saved)
        assertEquals(listOf("visited"), lib.recent)
        assertNull(lib.storageIssue)

        // Inject Saved write failure -> must roll back in-memory state and preserve disk.
        failSaved.set(true)
        lib.setSaved("second", true)
        Library.flushPendingWrites()
        assertEquals(listOf("first"), lib.saved)
        assertTrue(lib.isSaved("first"))
        assertFalse(lib.isSaved("second"))
        assertEquals(Library.ISSUE_SAVED_WRITE_FAILED, lib.storageIssue)

        // Durable import failure must also return Failed and roll back cleanly.
        val importOutcome = lib.importSavedDurable(listOf("third", "fourth"))
        assertTrue(importOutcome is SavedImportResult.Failed)
        assertEquals(listOf("first"), lib.saved)
        assertFalse(lib.isSaved("third"))

        // Once disk recovers, a successful Saved write persists and clears the Saved write issue.
        failSaved.set(false)
        lib.setSaved("recovered", true)
        Library.flushPendingWrites()
        assertEquals(listOf("recovered", "first"), lib.saved)
        assertNull(lib.storageIssue)

        // Inject Recent write failure -> rolls back both recent words and pause toggle.
        failRecent.set(true)
        lib.keepRecent(false)
        Library.flushPendingWrites()
        assertTrue("recordsRecent must roll back when write fails", lib.recordsRecent)
        assertEquals(listOf("visited"), lib.recent)
        assertEquals(Library.ISSUE_RECENT_WRITE_FAILED, lib.storageIssue)

        failRecent.set(false)
        lib.keepRecent(false)
        Library.flushPendingWrites()
        assertFalse(lib.recordsRecent)
        assertNull(lib.storageIssue)

        val reopened = Library(folder)
        assertEquals(listOf("recovered", "first"), reopened.saved)
        assertEquals(listOf("visited"), reopened.recent)
        assertFalse(reopened.recordsRecent)
    }

    @Test
    fun slowAndRapidWritesCoalesceWithoutStaleOverwriteAndPreserveLatestOrder() {
        val folder = tempFolder("stale-order")
        val backing = FileLibraryStore(folder)
        val firstWriteStarted = CountDownLatch(1)
        val releaseFirstWrite = CountDownLatch(1)
        val writeCount = AtomicInteger(0)
        val recordedWrites = mutableListOf<List<String>>()
        val failFirstOnly = AtomicBoolean(true)

        val store = object : LibraryStore by backing {
            override fun writeSaved(words: List<String>) {
                val n = writeCount.incrementAndGet()
                if (n == 1) {
                    firstWriteStarted.countDown()
                    assertTrue(releaseFirstWrite.await(5, TimeUnit.SECONDS))
                    if (failFirstOnly.getAndSet(false)) {
                        throw IOException("simulated transient first-write failure")
                    }
                }
                backing.writeSaved(words)
                synchronized(recordedWrites) { recordedWrites += words }
            }
        }

        val lib = Library(store)
        lib.setSaved("one", true)
        assertTrue(firstWriteStarted.await(5, TimeUnit.SECONDS))

        // Enqueue multiple updates while write #1 is blocked in flight.
        lib.setSaved("two", true)
        lib.setSaved("three", true)
        lib.setSaved("one", true) // moves "one" back to front -> ["one", "three", "two"]
        releaseFirstWrite.countDown()

        Library.flushPendingWrites()

        // Failure of stale write #1 must NOT roll back newer queued state; write #2 persists latest.
        assertEquals(listOf("one", "three", "two"), lib.saved)
        assertNull(lib.storageIssue)
        assertEquals(2, writeCount.get())
        assertEquals(listOf(listOf("one", "three", "two")), recordedWrites)

        val reopened = Library(folder)
        assertEquals(listOf("one", "three", "two"), reopened.saved)
        assertNull(reopened.storageIssue)
    }

    @Test
    fun concurrentImportAndToggleOnSharedLibraryPreserveAllWordsAndPersist() {
        val folder = tempFolder("shared-concurrent")
        val lib = Library(folder)
        lib.setSaved("seed", true)
        Library.flushPendingWrites()

        val importedBatch = List(200) { "imp_$it" }
        val startGate = CountDownLatch(1)
        val done = CountDownLatch(2)
        var importOutcome: SavedImportResult? = null

        val importThread = Thread {
            startGate.await(5, TimeUnit.SECONDS)
            importOutcome = lib.importSavedDurable(importedBatch, lookupRows = { emptyList() })
            done.countDown()
        }
        val uiThread = Thread {
            startGate.await(5, TimeUnit.SECONDS)
            for (i in 0 until 25) {
                lib.setSaved("live_$i", true)
                lib.record("recent_$i")
            }
            done.countDown()
        }
        importThread.start()
        uiThread.start()
        startGate.countDown()
        assertTrue(done.await(10, TimeUnit.SECONDS))
        Library.flushPendingWrites()

        assertTrue(importOutcome is SavedImportResult.Imported)
        assertEquals(1 + 200 + 25, lib.saved.size)
        assertEquals(lib.saved.size, lib.saved.toSet().size)
        assertTrue(lib.isSaved("seed"))
        assertTrue(lib.isSaved("imp_0"))
        assertTrue(lib.isSaved("imp_199"))
        assertTrue(lib.isSaved("live_24"))
        assertNull(lib.storageIssue)

        val reopened = Library(folder)
        assertEquals(lib.saved, reopened.saved)
        assertEquals(lib.recent, reopened.recent)
        assertNull(reopened.storageIssue)
    }

    @Test
    fun importReconcilesAddsAndRemovesMadeWhilePlanning() {
        val folder = tempFolder("optimistic-import")
        val lib = Library(folder)
        lib.setSaved("drop", true)
        lib.setSaved("keep", true)
        Library.flushPendingWrites()

        val incomingWords = listOf("drop", "new")
        val trigger = AtomicBoolean(true)
        val incoming = object : AbstractList<String>() {
            override val size: Int
                get() {
                    if (trigger.compareAndSet(true, false)) {
                        lib.setSaved("during", true)
                        lib.setSaved("drop", false)
                    }
                    return incomingWords.size
                }
            override fun get(index: Int): String = incomingWords[index]
        }
        val result = lib.importSavedDurable(incoming)
        assertEquals(SavedImportResult.Imported(ImportSummary(added = 2, duplicates = 0, unavailable = 0)), result)
        val expected = listOf("during", "keep", "drop", "new")
        assertEquals(expected, lib.saved)
        for (word in expected) assertTrue("Expected membership for $word", lib.isSaved(word))
        Library.flushPendingWrites()
        val reopened = Library(folder)
        assertEquals(expected, reopened.saved)
        assertNull(reopened.storageIssue)
        assertTrue("Expected .good mirror", File(folder, "saved.json.good").isFile)
    }

    @Test
    fun overlappingImportsReconcileMembershipAndPersistLatestOrder() {
        val folder = tempFolder("overlap-imports")
        val lib = Library(folder)
        lib.setSaved("base", true)
        Library.flushPendingWrites()

        val innerWords = listOf("shared", "a")
        val outerWords = listOf("shared", "b")
        val trigger = AtomicBoolean(true)
        var innerResult: SavedImportResult? = null
        val outer = object : AbstractList<String>() {
            override val size: Int
                get() {
                    if (trigger.compareAndSet(true, false)) {
                        innerResult = lib.importSavedDurable(innerWords)
                    }
                    return outerWords.size
                }
            override fun get(index: Int): String = outerWords[index]
        }
        val outerResult = lib.importSavedDurable(outer)
        assertEquals(SavedImportResult.Imported(ImportSummary(added = 2, duplicates = 0, unavailable = 0)), innerResult)
        assertEquals(SavedImportResult.Imported(ImportSummary(added = 1, duplicates = 1, unavailable = 0)), outerResult)
        val expected = listOf("base", "shared", "a", "b")
        assertEquals(expected, lib.saved)
        for (word in expected) assertTrue("Expected membership for $word", lib.isSaved(word))
        Library.flushPendingWrites()
        val reopened = Library(folder)
        assertEquals(expected, reopened.saved)
        assertNull(reopened.storageIssue)
    }

    @Test
    fun staleGenerationQueuedAfterNewerWriteStartedIsDropped() {
        Library.flushPendingWrites()
        val stream = LibraryWriteQueue.saved.Stream()
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val order = CopyOnWriteArrayList<String>()
        stream.enqueue(
            generation = 2L,
            perform = {
                started.countDown()
                assertTrue(release.await(5, TimeUnit.SECONDS))
                order += "g2"
            },
            onSuccess = {},
            onFailure = { false },
        )
        assertTrue(started.await(5, TimeUnit.SECONDS))
        val staleWaiter = CompletableFuture<Boolean>()
        stream.enqueue(
            generation = 1L,
            perform = { order += "g1" },
            onSuccess = {},
            onFailure = { false },
            waiter = staleWaiter,
        )
        release.countDown()
        Library.flushPendingWrites()
        assertEquals(listOf("g2"), order.toList())
        assertTrue(staleWaiter.isDone)
        assertFalse(staleWaiter.get(5, TimeUnit.SECONDS))
    }

    private class FaultyStore(
        private val delegate: LibraryStore,
        private val shouldFailSaved: () -> Boolean,
        private val shouldFailRecent: () -> Boolean,
    ) : LibraryStore by delegate {
        override fun writeSaved(words: List<String>) {
            if (shouldFailSaved()) throw IOException("simulated saved disk full")
            delegate.writeSaved(words)
        }

        override fun writeRecent(snapshot: RecentSnapshot) {
            if (shouldFailRecent()) throw IOException("simulated recent disk full")
            delegate.writeRecent(snapshot)
        }
    }
}
