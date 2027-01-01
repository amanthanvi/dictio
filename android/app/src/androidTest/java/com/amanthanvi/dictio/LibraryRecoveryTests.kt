package com.amanthanvi.dictio

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.compose.LocalActivityResultRegistryOwner
import androidx.activity.result.ActivityResultRegistry
import androidx.activity.result.ActivityResultRegistryOwner
import androidx.activity.result.contract.ActivityResultContract
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.unit.Density
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.core.app.ActivityOptionsCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LibraryRecoveryTests {
    @get:Rule val compose = createComposeRule()

    private val app get() = InstrumentationRegistry.getInstrumentation().targetContext.dictioApp

    @Test fun exportCompletesWhenFoldingHidesTheSavedSidebar() {
        checkFoldedPicker(export = true, recreate = false)
    }

    @Test fun importCompletesAfterRestoringWithoutTheSavedSidebar() {
        checkFoldedPicker(export = false, recreate = true)
    }

    @Test fun cancellingExportWhileFoldedLeavesTheDocumentAlone() {
        checkFoldedPicker(export = true, recreate = true, cancel = true)
    }

    private fun checkFoldedPicker(export: Boolean, recreate: Boolean, cancel: Boolean = false) {
        val library = app.library
        val restoration = StateRestorationTester(compose)
        val initial = PickerRegistry()
        var registry = initial
        val wide = mutableStateOf(true)
        val document = File.createTempFile("folded-picker", ".txt", app.cacheDir)
        val word = document.nameWithoutExtension
        try {
            document.writeText(if (export) "original" else word)
            restoration.setContent {
                val width = LocalWindowInfo.current.containerSize.width.coerceAtLeast(1)
                val dp = if (wide.value) 840f else 400f
                CompositionLocalProvider(
                    LocalActivityResultRegistryOwner provides registry,
                    LocalDensity provides Density(width / dp),
                ) {
                    DictioTheme { Main() }
                }
            }
            compose.waitUntil(5_000) { library.ready }
            val expected = compose.runOnIdle {
                assertFalse(library.isSaved(word))
                if (export) library.setSaved(word, true)
                library.saved
            }
            compose.onNodeWithText("Saved").performClick()
            compose.onNodeWithContentDescription("About Dictio").performClick()
            compose.onNodeWithText("Privacy & history").assertExists()
            val menu = compose.onNodeWithContentDescription("Saved words menu")
            menu.performClick()
            compose.onNodeWithText(if (export) "Export saved words" else "Import saved words").performClick()
            val code = compose.runOnIdle {
                if (recreate) {
                    val state = Bundle().apply { initial.onSaveInstanceState(this) }
                    registry = PickerRegistry().apply { onRestoreInstanceState(state) }
                }
                wide.value = false
                checkNotNull(initial.requestCode)
            }
            if (recreate) restoration.emulateSavedInstanceStateRestore()
            compose.onNodeWithText("Privacy & history").assertExists()
            menu.assertDoesNotExist()
            compose.runOnIdle {
                val result = if (cancel) Activity.RESULT_CANCELED else Activity.RESULT_OK
                assertTrue(registry.dispatchResult(code, result, Intent().setData(Uri.fromFile(document))))
                assertEquals("The transfer must start without going Back", !cancel, app.transfers.busy)
            }
            compose.waitUntil(5_000) { !app.transfers.busy }
            compose.runOnIdle {
                if (export) {
                    if (cancel) assertEquals("original", document.readText())
                    else {
                        val csv = document.inputStream().use { parseWordImport(it, "text/csv") }
                        assertEquals(expected, (csv as ImportParseResult.Success).words)
                    }
                    assertEquals(expected, library.saved)
                    assertNull(app.transfers.notice)
                } else {
                    assertEquals("Import complete", app.transfers.notice?.title)
                    assertEquals(expected + word, library.saved)
                }
            }
        } finally {
            compose.waitUntil(5_000) { !app.transfers.busy }
            compose.runOnUiThread {
                library.setSaved(word, false)
                app.transfers.notice = null
            }
            Library.flushPendingWrites()
            document.delete()
        }
    }

    @Test fun restoredExportWaitsForSavedAndUsesRecoveredWordsWhileRecentIsStillLoading() {
        val words = listOf("serene", "calm")
        val recovered = StoreLoadResult.Recovered(words, RecoverySource.LastKnownGood, primaryWasCorrupt = true)
        assertRestoredExport(recovered, expectedWords = words)
    }

    @Test fun restoredExportLeavesExistingDocumentWhenTheSavedPrimaryIsUnreadable() {
        assertRestoredExport(StoreLoadResult.IoError(listOf("older backup")), expectedWords = null)
    }

    @Test fun restoredExportLeavesExistingDocumentWhenSavedIsEmpty() {
        assertRestoredExport(StoreLoadResult.Absent, expectedWords = null)
    }

    private fun assertRestoredExport(result: StoreLoadResult<List<String>>, expectedWords: List<String>?) {
        val folder = Files.createTempDirectory(app.cacheDir.toPath(), "restored-export").toFile()
        val store = FileLibraryStore(folder)
        store.writeSaved(listOf("pre-recreation"))
        val document = File(folder, "export.csv").apply { writeText("existing document") }
        val releaseSaved = CountDownLatch(1)
        val releaseRecent = CountDownLatch(1)
        val originalRegistry = PickerRegistry()
        var registry = originalRegistry
        var library = Library(store)
        val restoration = StateRestorationTester(compose)

        try {
            restoration.setContent {
                CompositionLocalProvider(LocalActivityResultRegistryOwner provides registry) {
                    DictioTheme { SavedMenu(library, app) }
                }
            }
            compose.onNodeWithContentDescription("Saved words menu").performClick()
            compose.onNodeWithText("Export saved words").performClick()
            compose.runOnIdle {
                val registryState = Bundle().apply { originalRegistry.onSaveInstanceState(this) }
                registry = PickerRegistry().apply { onRestoreInstanceState(registryState) }
                library = Library(object : LibraryStore by store {
                    override fun loadSaved(): StoreLoadResult<List<String>> {
                        check(releaseSaved.await(15, TimeUnit.SECONDS))
                        return result
                    }

                    override fun loadRecent(): StoreLoadResult<RecentSnapshot> {
                        check(releaseRecent.await(15, TimeUnit.SECONDS))
                        return StoreLoadResult.Absent
                    }
                }, loadInBackground = true)
                assertTrue(registry.dispatchResult(
                    checkNotNull(originalRegistry.requestCode), Activity.RESULT_OK, Intent().setData(Uri.fromFile(document)),
                ))
            }

            restoration.emulateSavedInstanceStateRestore()
            compose.runOnIdle {
                assertFalse(library.ready)
                assertTrue("The restored picker result should start the transfer", app.transfers.busy)
                assertEquals("existing document", document.readText())
            }

            releaseSaved.countDown()
            compose.waitUntil(timeoutMillis = 5_000) { !app.transfers.busy }
            compose.runOnIdle {
                assertFalse(library.ready)
                if (expectedWords == null) {
                    assertEquals("existing document", document.readText())
                    assertEquals("Could not export", app.transfers.notice?.title)
                } else {
                    val parsed = document.inputStream().use { parseWordImport(it, "text/csv") }
                    assertEquals(expectedWords, (parsed as ImportParseResult.Success).words)
                    assertNull(app.transfers.notice)
                }
            }
        } finally {
            releaseSaved.countDown()
            releaseRecent.countDown()
            Library.flushPendingWrites()
            compose.waitUntil(timeoutMillis = 5_000) { !app.transfers.busy }
            compose.runOnUiThread { app.transfers.notice = null }
            folder.deleteRecursively()
        }
    }

    @Test fun unreadableSavedWarningSurvivesARecentWriteRetryAndRespectsDismissal() {
        assertUnreadableWarningSurvivesRetry(savedUnreadable = true)
    }

    @Test fun unreadableRecentWarningSurvivesASavedWriteRetryAndRespectsDismissal() {
        assertUnreadableWarningSurvivesRetry(savedUnreadable = false)
    }

    @Test fun unreadableWarningSurvivesAWriteThatFailedBeforeBothShelvesLoaded() {
        val folder = Files.createTempDirectory(app.cacheDir.toPath(), "startup-warning").toFile()
        val releaseRecent = CountDownLatch(1)
        try {
            val disk = FileLibraryStore(folder)
            val fail = AtomicBoolean(true)
            val library = Library(object : LibraryStore by disk {
                override fun loadRecent(): StoreLoadResult<RecentSnapshot> {
                    check(releaseRecent.await(15, TimeUnit.SECONDS))
                    return StoreLoadResult.IoError()
                }

                override fun writeSaved(words: List<String>) {
                    if (fail.get()) throw IOException()
                    disk.writeSaved(words)
                }
            }, loadInBackground = true)

            library.setSaved("first", true)
            library.finishChanges()
            assertFalse(library.ready)
            assertEquals(Library.ISSUE_SAVED_WRITE_FAILED, library.storageIssue)
            releaseRecent.countDown()
            Library.flushPendingWrites()
            assertTrue(library.ready)
            assertEquals(Library.ISSUE_SAVED_WRITE_FAILED, library.storageIssue)

            fail.set(false)
            library.setSaved("first", true)
            library.finishChanges()
            assertEquals(Library.ISSUE_RECENT_IO, library.storageIssue)
        } finally {
            releaseRecent.countDown()
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    @Test fun dismissingFailedImportRevealsUnreadableRecentEvenAfterSavedRetry() {
        val folder = Files.createTempDirectory(app.cacheDir.toPath(), "import-warning").toFile()
        val releaseRecent = CountDownLatch(1)
        try {
            val history = File(folder, "recent.json").apply { writeText("damaged history") }
            val disk = FileLibraryStore(folder)
            val fail = AtomicBoolean(true)
            val library = Library(object : LibraryStore by disk {
                override fun loadRecent(): StoreLoadResult<RecentSnapshot> {
                    check(releaseRecent.await(15, TimeUnit.SECONDS))
                    return disk.loadRecent()
                }

                override fun writeSaved(words: List<String>) {
                    if (fail.get()) throw IOException()
                    disk.writeSaved(words)
                }
            }, loadInBackground = true)

            val words = listOf("first")
            assertTrue(library.importSavedDurable(words) is SavedImportResult.Failed)
            assertFalse(library.ready)
            assertEquals(Library.ISSUE_SAVED_WRITE_FAILED, library.storageIssue)
            releaseRecent.countDown()
            Library.flushPendingWrites()
            assertTrue(library.ready)
            assertFalse(library.recordsRecent)
            assertEquals(Library.ISSUE_SAVED_WRITE_FAILED, library.storageIssue)
            library.storageIssue = null
            assertEquals(Library.ISSUE_RECENT_CORRUPT, library.storageIssue)

            fail.set(false)
            assertTrue(library.importSavedDurable(words) is SavedImportResult.Imported)
            assertEquals(Library.ISSUE_RECENT_CORRUPT, library.storageIssue)
            library.storageIssue = null
            assertNull(library.storageIssue)
            val reopened = Library(folder)
            assertEquals(words, reopened.saved)
            assertFalse(reopened.recordsRecent)
            assertEquals(Library.ISSUE_RECENT_CORRUPT, reopened.storageIssue)
            assertEquals("damaged history", history.readText())
        } finally {
            releaseRecent.countDown()
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    private fun assertUnreadableWarningSurvivesRetry(savedUnreadable: Boolean) {
        val folder = Files.createTempDirectory(app.cacheDir.toPath(), "unreadable-shelf").toFile()
        try {
            val file = File(folder, if (savedUnreadable) "saved.json" else "recent.json").apply { writeText("broken") }
            val disk = FileLibraryStore(folder)
            val fail = AtomicBoolean(false)
            val store = object : LibraryStore by disk {
                override fun writeSaved(words: List<String>) {
                    if (fail.get()) throw IOException()
                    disk.writeSaved(words)
                }

                override fun writeRecent(snapshot: RecentSnapshot) {
                    if (fail.get()) throw IOException()
                    disk.writeRecent(snapshot)
                }
            }
            val library = Library(store)
            val unreadable = if (savedUnreadable) Library.ISSUE_SAVED_CORRUPT else Library.ISSUE_RECENT_CORRUPT
            val writeFailed = if (savedUnreadable) Library.ISSUE_RECENT_WRITE_FAILED else Library.ISSUE_SAVED_WRITE_FAILED
            fun editOtherShelf(word: String) {
                if (savedUnreadable) library.record(word) else library.setSaved(word, true)
                library.finishChanges()
            }

            assertEquals(unreadable, library.storageIssue)
            fail.set(true)
            editOtherShelf("first")
            assertEquals(writeFailed, library.storageIssue)
            fail.set(false)
            editOtherShelf("first")
            assertEquals(unreadable, library.storageIssue)

            library.storageIssue = null
            fail.set(true)
            editOtherShelf("second")
            assertEquals(writeFailed, library.storageIssue)
            fail.set(false)
            editOtherShelf("second")
            assertNull(library.storageIssue)
            assertEquals("broken", file.readText())
            if (savedUnreadable) {
                assertEquals(listOf("second", "first"), library.recent)
            } else {
                assertEquals(listOf("second", "first"), library.saved)
                assertFalse(library.recordsRecent)
                assertTrue(library.recent.isEmpty())
            }
        } finally {
            Library.flushPendingWrites()
            folder.deleteRecursively()
        }
    }

    private class PickerRegistry : ActivityResultRegistry(), ActivityResultRegistryOwner {
        override val activityResultRegistry: ActivityResultRegistry get() = this
        var requestCode: Int? = null
            private set

        override fun <I, O> onLaunch(
            requestCode: Int,
            contract: ActivityResultContract<I, O>,
            input: I,
            options: ActivityOptionsCompat?,
        ) {
            this.requestCode = requestCode
        }
    }
}
