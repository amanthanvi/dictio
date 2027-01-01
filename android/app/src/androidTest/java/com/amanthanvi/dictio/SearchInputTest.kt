package com.amanthanvi.dictio

import android.os.SystemClock
import android.view.InputDevice
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import androidx.activity.ComponentActivity
import androidx.compose.runtime.saveable.SaverScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.platform.InterceptPlatformTextInput
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextInputSelection
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextRange
import androidx.test.ext.junit.runners.AndroidJUnit4
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.awaitCancellation
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class SearchInputTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    private val field get() = compose.onNode(hasSetTextAction())
    private val opened = mutableListOf<String>()

    private fun show(query: String = "", sidebar: Boolean = false): Search {
        val search = Search(query)
        compose.setContent {
            DictioTheme { SearchScreen(search, null, { opened.add(it) }, {}, inSidebar = sidebar) }
        }
        field.assertIsFocused()
        return search
    }

    private fun press(code: Int, meta: Int = 0) {
        val time = SystemClock.uptimeMillis()
        for (action in KeyEvent.ACTION_DOWN..KeyEvent.ACTION_UP) {
            compose.activity.dispatchKeyEvent(
                KeyEvent(time, time, action, code, 0, meta, KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD),
            )
        }
    }

    @Test fun hardwareBackspaceAndReturnUseTheLatestEditBeforeAFrame() {
        val search = show()
        compose.runOnIdle {
            press(KeyEvent.KEYCODE_A)
            press(KeyEvent.KEYCODE_DEL)
            assertEquals("", search.query)
            press(KeyEvent.KEYCODE_R)
            press(KeyEvent.KEYCODE_U)
            press(KeyEvent.KEYCODE_N)
            press(KeyEvent.KEYCODE_ENTER)
            assertEquals("run", search.query)
        }
        field.assertTextContains("run")
        compose.waitUntil(5_000) { opened.isNotEmpty() }
        compose.runOnIdle {
            assertEquals(listOf("run"), opened)
            assertEquals("run", search.result?.term)
        }
    }

    @Test fun editingAwayAndBackCancelsAnImeSearchBeforeTheNextFrame() {
        checkPendingReturn { replace ->
            replace("bank")
            replace("*ology")
        }
    }

    @Test fun undoAndRedoCancelReturnEvenIfTheTextEndsUpIdentical() {
        checkPendingReturn {
            press(KeyEvent.KEYCODE_Z, KeyEvent.META_CTRL_ON)
            assertEquals("", query)
            press(KeyEvent.KEYCODE_Z, KeyEvent.META_CTRL_ON or KeyEvent.META_SHIFT_ON)
        }
    }

    @Test fun switchingShelvesCancelsReturnBeforeTheNextFrame() {
        val search = show()
        val saved = compose.onNodeWithText("Saved").fetchSemanticsNode()
        val select = checkNotNull(saved.config[SemanticsActions.OnClick].action)
        checkPendingReturn(search) {
            assertTrue(select())
            assertEquals(Shelf.Saved, shelf)
        }
    }

    @Test fun openingSavedMenuCancelsReturnBeforeTheNextFrame() {
        val search = Search(shelf = Shelf.Saved)
        var imports = 0
        val pickers = SavedPickers({ imports++ }, { error("Unexpected export") })
        compose.setContent {
            DictioTheme { SearchScreen(search, null, { opened.add(it) }, {}, savedPickers = pickers) }
        }
        field.assertIsFocused()
        compose.waitUntil(5_000) { compose.activity.library.ready }
        val menu = compose.onNodeWithContentDescription("Saved words menu").fetchSemanticsNode()
        val showMenu = checkNotNull(menu.config[SemanticsActions.OnClick].action)
        checkPendingReturn(search, beforeRetry = {
            compose.onNodeWithText("Import saved words").performClick()
            compose.runOnIdle { assertEquals(1, imports) }
        }) { assertTrue(showMenu()) }
    }

    @Test fun askingToClearRecentCancelsReturnBeforeTheNextFrame() {
        val search = show()
        val library = compose.activity.library
        compose.waitUntil(5_000) { library.ready }
        val seeded = compose.runOnIdle {
            val empty = library.recent.isEmpty()
            if (empty) {
                val recording = library.recordsRecent
                library.keepRecent(true)
                library.record("serene")
                library.keepRecent(recording)
            }
            empty
        }
        try {
            val original = library.recent
            val clear = compose.onNodeWithContentDescription("Clear recent words").fetchSemanticsNode()
            val ask = checkNotNull(clear.config[SemanticsActions.OnClick].action)
            checkPendingReturn(search, beforeRetry = {
                compose.onNodeWithText("Cancel").performClick()
                assertEquals(original, library.recent)
            }) {
                assertTrue(ask())
                assertTrue(asksToClear)
            }
        } finally {
            if (seeded) compose.runOnIdle { library.removeRecent("serene") }
        }
    }

    @Test fun removingAShelfWordCancelsReturnBeforeTheNextFrame() {
        val search = show()
        val library = compose.activity.library
        compose.waitUntil(5_000) { library.ready }
        val (original, recording) = compose.runOnIdle { library.recent to library.recordsRecent }
        try {
            compose.runOnIdle {
                library.keepRecent(true)
                library.record("serene")
            }
            val row = compose.onNode(hasText("serene") and SemanticsMatcher.keyIsDefined(SemanticsActions.CustomActions))
                .fetchSemanticsNode()
            val remove = row.config[SemanticsActions.CustomActions].single { it.label == "Remove" }
            checkPendingReturn(search) {
                assertTrue(remove.action())
                assertFalse("serene" in library.recent)
            }
        } finally {
            compose.runOnIdle {
                library.removeRecent("serene")
                if ("serene" in original) library.record("serene")
                library.keepRecent(recording)
            }
        }
    }

    private fun checkPendingReturn(
        search: Search = show(),
        beforeRetry: () -> Unit = {},
        edit: Search.((String) -> Unit) -> Unit,
    ) {
        val node = field.fetchSemanticsNode().config
        val enter = checkNotNull(node[SemanticsActions.OnImeAction].action)
        val replace = checkNotNull(node[SemanticsActions.SetText].action)
        compose.runOnIdle {
            compose.activity.dictioApp.cache.clear()
            assertTrue(replace(AnnotatedString("*ology")))
            assertTrue(enter())
            search.edit { assertTrue(replace(AnnotatedString(it))) }
            assertEquals("*ology", search.query)
        }
        compose.waitUntil(5_000) { search.result?.term == "*ology" }
        compose.runOnIdle { assertTrue(opened.isEmpty()) }
        beforeRetry()
        compose.runOnIdle {
            val best = checkNotNull(search.result).suggestions.hits.first().word
            assertTrue(enter())
            assertEquals(listOf(best), opened)
        }
    }

    @Test fun movingTheCursorAfterReturnKeepsTheLookup() {
        val search = show()
        val node = field.fetchSemanticsNode().config
        compose.runOnIdle {
            compose.activity.dictioApp.cache.clear()
            assertTrue(checkNotNull(node[SemanticsActions.SetText].action)(AnnotatedString("bank")))
            assertTrue(checkNotNull(node[SemanticsActions.OnImeAction].action)())
            assertTrue(checkNotNull(node[SemanticsActions.SetSelection].action)(1, 1, false))
        }
        compose.waitUntil(5_000) { search.result?.term == "bank" }
        compose.runOnIdle { assertEquals(listOf("bank"), opened) }
    }

    @Test fun clearingAProgrammaticChangeInTheSameTurnLeavesNoResults() {
        val search = show()
        val replace = checkNotNull(field.fetchSemanticsNode().config[SemanticsActions.SetText].action)
        val app = compose.activity.dictioApp
        app.cache.putSuggestions("bank", app.lexicon.suggest("bank"))
        compose.runOnIdle {
            search.query = "bank"
            assertEquals("bank", search.result?.term)
            assertTrue(replace(AnnotatedString("")))
        }
        compose.runOnIdle {
            assertEquals("", search.query)
            assertNull(search.result)
        }
    }

    @Test fun clearingASelectionStartsANewUndoHistory() {
        val search = show("cafe")
        field.performTextInputSelection(TextRange(3, 4))
        compose.runOnIdle {
            search.query = "cafe"
            assertEquals(TextRange(3, 4), search.editor.selection)
        }
        field.performTextInput("é")
        field.assertTextContains("café")
        compose.waitUntil(5_000) { search.result?.term == "café" }
        compose.onNodeWithContentDescription("Clear").performClick()
        compose.runOnIdle {
            assertEquals("", search.query)
            assertEquals(TextRange.Zero, search.editor.selection)
            assertFalse(search.editor.undoState.canUndo)
            assertNull(search.result)
        }
        field.assertIsFocused()
        field.performTextInput("𐐀".repeat(180))
        compose.runOnIdle { assertEquals("𐐀".repeat(180), search.query) }
    }

    @OptIn(ExperimentalComposeUiApi::class)
    private fun connectIme(search: Search): InputConnection {
        val connection = AtomicReference<InputConnection?>()
        compose.setContent {
            InterceptPlatformTextInput(interceptor = { request, _ ->
                val input = request.createInputConnection(EditorInfo())
                connection.set(input)
                try {
                    awaitCancellation()
                } finally {
                    connection.compareAndSet(input, null)
                    input.closeConnection()
                }
            }) {
                DictioTheme { SearchScreen(search, null, { opened.add(it) }, {}) }
            }
        }
        field.assertIsFocused()
        compose.waitUntil(5_000) { connection.get() != null }
        return checkNotNull(connection.get())
    }

    @Test fun composingTextSurvivesLookupAndCommitsBeforeImeSearch() {
        val search = Search()
        val input = connectIme(search)
        compose.runOnIdle {
            assertTrue(input.setComposingText("caf", 1))
            assertEquals("caf", search.query)
            assertEquals(TextRange(0, 3), search.editor.composition)
        }
        compose.waitUntil(5_000) { search.result?.term == "caf" }
        compose.runOnIdle {
            search.query = "caf"
            assertEquals(TextRange(0, 3), search.editor.composition)
            assertTrue(input.setComposingText("cafe", 1))
            assertEquals(TextRange(0, 4), search.editor.composition)
            assertTrue(input.commitText("café", 1))
            assertEquals("café", search.query)
            assertNull(search.editor.composition)
            assertTrue(input.performEditorAction(EditorInfo.IME_ACTION_SEARCH))
        }
        compose.waitUntil(5_000) { opened.isNotEmpty() }
        compose.runOnIdle {
            assertEquals("café", search.result?.term)
            assertEquals(listOf("café"), opened)
        }
    }

    @Test fun aBatchedEditPreservesCapitalizationAndMultilinePaste() {
        val search = Search()
        val input = connectIme(search)
        compose.runOnIdle {
            input.beginBatchEdit()
            assertTrue(input.commitText("Polish", 1))
            assertTrue(input.commitText("\r\n𐐀", 1))
            input.endBatchEdit()
            assertEquals("Polish\r\n𐐀", search.query)
            assertTrue(input.deleteSurroundingText(4, 0))
            assertEquals("Polish", search.query)
        }
        compose.waitUntil(5_000) { search.result?.term == "Polish" }
        compose.runOnIdle { assertEquals("Polish", search.result?.suggestions?.hits?.first()?.word) }
    }

    @Test fun recreationPreservesSelectionWithoutSplittingACharacterOrKeepingUndoHistory() {
        val restoration = StateRestorationTester(compose)
        val saver = Search.saver()
        lateinit var search: Search
        restoration.setContent { search = rememberSaveable(saver = saver) { Search("old") } }
        val prefix = "a".repeat(317) + "𐐀"
        compose.runOnIdle {
            search.query = prefix + "𐐀trailing"
            search.editor.edit { selection = TextRange(length, 317) }
        }
        restoration.emulateSavedInstanceStateRestore()
        compose.runOnIdle {
            assertEquals(prefix, search.query)
            assertEquals(TextRange(prefix.length, 317), search.editor.selection)
            assertFalse(search.editor.undoState.canUndo)
            search.query = "𐐀".repeat(160)
            search.editor.edit { selection = TextRange(8, 16) }
        }
        restoration.emulateSavedInstanceStateRestore()
        compose.runOnIdle {
            assertEquals("𐐀".repeat(160), search.query)
            assertEquals(TextRange(8, 16), search.editor.selection)
        }
    }

    @Test fun savingAnEditBeforeCollectionCannotKeepThePreviousPreviewPinned() {
        val search = show("bank", sidebar = true)
        val saver = Search.saver()
        val scope = SaverScope { true }
        fun restored(): Search {
            val state = checkNotNull(with(saver) { scope.save(search) })
            return checkNotNull(saver.restore(state))
        }
        val setText = checkNotNull(field.fetchSemanticsNode().config[SemanticsActions.SetText].action)
        compose.runOnIdle {
            search.holdsPreview = true
            assertTrue(restored().holdsPreview)
            // A direct replacement, like Undo, can skip the input filter.
            search.editor.edit { replace(0, length, "take") }
            val saved = restored()
            assertEquals("take", saved.query)
            assertFalse(saved.holdsPreview)
            assertTrue(setText(AnnotatedString("bank")))
            assertFalse(restored().holdsPreview)
        }
    }
}
