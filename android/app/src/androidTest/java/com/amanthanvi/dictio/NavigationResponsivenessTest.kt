package com.amanthanvi.dictio

import android.content.ComponentName
import androidx.activity.BackEventCompat
import androidx.activity.ComponentActivity
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.input.InputModeManager
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.click
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.unit.Density
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

private val targetContext get() = InstrumentationRegistry.getInstrumentation().targetContext
private fun sectionHeading(title: String) = hasText(title) and SemanticsMatcher.keyIsDefined(SemanticsProperties.Heading)

@OptIn(ExperimentalCoroutinesApi::class)
class SessionCacheAndSearchControllerTest {
    @Test
    fun sessionCacheRetainsPagesAndEvictsLeastRecentlyUsed() {
        val cache = SessionCache(pageLimit = 2)
        val a = Page(word = "alpha", entry = Entry())
        val b = Page(word = "beta", entry = Entry())
        val c = Page(word = "gamma", entry = Entry())
        var loads = 0

        assertSame(a, cache.page(Route("alpha")) { loads++; a })
        assertSame(a, cache.page(Route("alpha")) { loads++; error("Must reuse cached page") })
        assertNull(cache.page(Route("missing")) { loads++; null })
        assertEquals(Cached.Found(null), cache.cachedPage(Route("missing")))
        assertNull(cache.page(Route("missing")) { loads++; error("Must reuse cached miss") })
        assertEquals(2, loads)

        // Touch alpha so missing becomes least-recently-used and is evicted when beta arrives.
        assertSame(a, cache.page(Route("alpha")) { error("Must hit") })
        assertSame(b, cache.page(Route("beta")) { loads++; b })
        assertEquals(Cached.Miss, cache.cachedPage(Route("missing")))
        assertEquals(Cached.Found(a), cache.cachedPage(Route("alpha")))
        assertEquals(Cached.Found(b), cache.cachedPage(Route("beta")))

        // Loading gamma evicts alpha (since beta was most recently inserted).
        assertSame(c, cache.page(Route("gamma")) { loads++; c })
        assertEquals(Cached.Miss, cache.cachedPage(Route("alpha")))
        assertEquals(Cached.Found(c), cache.cachedPage(Route("gamma")))

        cache.clear()
        assertEquals(Cached.Miss, cache.cachedPage(Route("beta")))
        assertEquals(Cached.Miss, cache.cachedPage(Route("gamma")))
    }

    @Test
    fun longPastesDoNotDisplaceCachedPrefixes() {
        val cache = SessionCache(suggestionLimit = 1)
        val prefix = "𐐀".repeat(80)
        val answer = Suggestions()
        val paste = "word ".repeat(1_000)
        cache.putSuggestions(prefix, answer)
        cache.putSuggestions(paste, Suggestions())
        assertNull(cache.suggestions(paste))
        assertSame(answer, cache.suggestions(prefix))
    }

    @Test
    fun sessionCacheCachesSuggestionsAndBatchesOnlyWindowedMissingRows() {
        val cache = SessionCache(suggestionLimit = 2, rowLimit = 8)
        val first = Suggestions(listOf(Hit("serene", "adjective", "Calm.", ipa = "US /səˈɹin/")))
        cache.putSuggestions("ser", first)
        assertSame(first, cache.suggestions("ser"))

        cache.putRow(first.hits.first())
        val cachedSerene = cache.row("serene")
        assertTrue(cachedSerene is Cached.Found)
        assertNull((cachedSerene as Cached.Found).value?.ipa)
        assertEquals("Calm.", cachedSerene.value?.gloss)

        val words = listOf("serene", "bank", "absent", "offscreen")
        assertEquals(listOf("bank", "absent"), cache.missingRows(words, startIndex = 0, windowSize = 3))

        cache.putRows(
            requested = listOf("bank", "absent"),
            found = listOf(Hit("bank", "noun", "An institution.")),
        )
        assertEquals(emptyList<String>(), cache.missingRows(words, startIndex = 0, windowSize = 3))
        assertEquals(Cached.Found(null), cache.row("absent"))
        assertEquals(Cached.Miss, cache.row("offscreen"))
        assertEquals(listOf("offscreen"), cache.missingRows(words, startIndex = 2, windowSize = 3))
    }

    @Test
    fun cachedBackspaceResolvesSynchronouslyAndCancelsInFlightRequest() = runTest(UnconfinedTestDispatcher()) {
        val cache = mutableMapOf(
            "s" to Suggestions(listOf(Hit("set"), Hit("see"))),
        )
        val inFlight = mutableListOf<CompletableDeferred<Suggestions>>()
        val started = mutableListOf<String>()
        val opened = mutableListOf<String>()
        val emitted = mutableListOf<SearchResult?>()

        val controller = SearchController(
            scope = this,
            suggest = { term ->
                val reply = CompletableDeferred<Suggestions>()
                started += term
                inFlight += reply
                withContext(NonCancellable) { reply.await() }
            },
            onOpen = { opened += it },
            onResult = { emitted += it },
            cached = cache::get,
        )

        controller.onQueryChanged("s")
        assertTrue(started.isEmpty())
        assertEquals("s", controller.result?.term)

        // Start a slow uncached query, then backspace to cached "s".
        controller.onQueryChanged("se")
        assertEquals(listOf("se"), started)
        controller.onQueryChanged("s")
        assertEquals("s", controller.result?.term)

        // Completing the obsolete in-flight "se" query must not overwrite cached "s".
        inFlight[0].complete(Suggestions(listOf(Hit("serene"))))
        assertEquals("s", controller.result?.term)
        assertEquals("set", controller.result?.suggestions?.hits?.first()?.word)

        controller.submit()
        assertEquals(listOf("set"), opened)
        assertEquals(listOf("se"), started)
    }

    @Test
    fun cachedSubmitAfterClearOpensSynchronouslyWithoutStartingSuggest() = runTest(UnconfinedTestDispatcher()) {
        val cache = mapOf("bank" to Suggestions(listOf(Hit("bank"), Hit("banking"))))
        val started = mutableListOf<String>()
        val opened = mutableListOf<String>()

        val controller = SearchController(
            scope = this,
            suggest = { term ->
                started += term
                Suggestions(listOf(Hit(term)))
            },
            onOpen = { opened += it },
            cached = cache::get,
        )

        controller.onQueryChanged("bank")
        controller.onQueryChanged("")
        assertNull(controller.result)

        controller.submit("bank")
        assertTrue(started.isEmpty())
        assertEquals("bank", controller.result?.term)
        assertEquals(listOf("bank"), opened)
    }
}

@RunWith(AndroidJUnit4::class)
class SearchResponsivenessTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @Test fun resizingAnOpenEntryPreservesTheCurrentSection() {
        var wide by mutableStateOf(false)
        compose.setContent {
            val density = if (wide) Density(1f, fontScale = 1.5f) else LocalDensity.current
            CompositionLocalProvider(LocalDensity provides density) { DictioTheme { Main() } }
        }
        val field = compose.onNode(hasSetTextAction())
        field.performTextInput("run")
        field.performImeAction()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("To move swiftly.").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithContentDescription("Jump to section").performClick()
        compose.onNode(hasText("Thesaurus") and hasClickAction()).performClick()
        val heading = compose.onNode(sectionHeading("Thesaurus"))
        heading.assertIsDisplayed()
        compose.runOnUiThread { wide = true }
        heading.assertIsDisplayed()
        compose.runOnUiThread { wide = false }
        heading.assertIsDisplayed()
        // A scroll made through accessibility supersedes the menu jump.
        compose.onNode(hasScrollToNodeAction()).performScrollToIndex(0)
        compose.onNodeWithText("To move swiftly.").assertIsDisplayed()
        compose.runOnUiThread { wide = true }
        compose.onAllNodesWithText("To move swiftly.").onLast().assertIsDisplayed()
        compose.runOnUiThread { wide = false }
        compose.onNodeWithText("To move swiftly.").assertIsDisplayed()
    }

    @Test fun wideReaderKeepsSectionJumpsAndSavedStateAfterScrolling() {
        val library = targetContext.library
        val wasSaved = library.isSaved("run")
        try {
            compose.runOnUiThread { library.setSaved("run", false) }
            compose.setContent {
                CompositionLocalProvider(LocalDensity provides Density(1f, fontScale = 1.5f)) {
                    DictioTheme { Main() }
                }
            }
            compose.onNode(hasSetTextAction()).performTextInput("run")
            compose.waitUntil(5_000) { compose.onAllNodesWithText("To move swiftly.").fetchSemanticsNodes().isNotEmpty() }
            val menu = compose.onNodeWithContentDescription("Jump to section")
            menu.performClick()
            compose.onNode(hasText("Nearby words") and hasClickAction()).performClick()
            compose.onNode(sectionHeading("Nearby words")).assertIsDisplayed()
            compose.onNodeWithContentDescription("Highlight and save").assertIsOff().performClick()
            compose.onNodeWithContentDescription("Remove highlight").assertIsOn()
            compose.onNodeWithContentDescription("Remove highlight from run").assertIsOn()
            compose.onNode(sectionHeading("Nearby words")).assertIsDisplayed()
            menu.assertIsDisplayed().performClick()
            compose.onNodeWithText("Top of entry").performClick()
            compose.onAllNodesWithText("To move swiftly.").onLast().assertIsDisplayed()
        } finally {
            compose.runOnUiThread { library.setSaved("run", wasSaved) }
        }
    }

    @Test fun wideBackRestoresPassageAfterDrillingIntoRecent() {
        val library = targetContext.library
        compose.runOnUiThread {
            library.keepRecent(true)
            library.record("serene")
        }
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(1f)) {
                DictioTheme { Main() }
            }
        }
        val meaning = "Calm, peaceful, unruffled."
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Her Serene Highness").fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodesWithText(meaning).onLast().performTouchInput { click(Offset(width * 0.08f, height / 2f)) }
        val open = compose.onNodeWithContentDescription("Open calm")
        open.performClick()
        compose.waitUntil(5_000) { library.recent.firstOrNull() == "calm" }
        compose.onNodeWithContentDescription("Back").performClick()
        compose.waitForIdle()
        open.assertIsDisplayed()
        compose.runOnIdle { assertEquals("calm", library.recent.first()) }
        compose.onNode(hasSetTextAction()).performTextInput("serenity")
        compose.waitUntil(5_000) { compose.onAllNodesWithText("serenity").fetchSemanticsNodes().size >= 2 }
    }

    @Test fun changingTheSidebarDuringALinkDoesNotRedirectBack() {
        val library = targetContext.library
        compose.runOnUiThread { library.keepRecent(true) }
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(1f)) { DictioTheme { Main() } }
        }
        val field = compose.onNode(hasSetTextAction())
        field.performTextInput("serene")
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Her Serene Highness").fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodesWithText("Calm, peaceful, unruffled.").onLast()
            .performTouchInput { click(Offset(width * 0.08f, height / 2f)) }
        val open = compose.onNodeWithContentDescription("Open calm")
        open.performClick()
        compose.waitUntil(5_000) { library.recent.firstOrNull() == "calm" }
        field.performTextClearance()
        compose.onNodeWithContentDescription("Back").performClick()
        compose.waitForIdle()
        open.assertIsDisplayed()
        field.performTextInput("serenity")
        compose.waitUntil(5_000) {
            compose.onAllNodesWithText("A lack of agitation or disturbance.").fetchSemanticsNodes().isNotEmpty()
        }
    }

    @Test fun foldingAfterDrillingIntoAPreviewKeepsTheSourcePassageOnBack() {
        val library = targetContext.library
        var wide by mutableStateOf(true)
        compose.runOnUiThread {
            library.keepRecent(true)
            library.record("serene")
        }
        compose.setContent {
            val density = if (wide) Density(1f) else LocalDensity.current
            CompositionLocalProvider(LocalDensity provides density) { DictioTheme { Main() } }
        }
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Her Serene Highness").fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodesWithText("Calm, peaceful, unruffled.").onLast()
            .performTouchInput { click(Offset(width * 0.08f, height / 2f)) }
        val open = compose.onNodeWithContentDescription("Open calm")
        open.performClick()
        compose.waitUntil(5_000) { library.recent.firstOrNull() == "calm" }
        compose.runOnUiThread { wide = false }
        val back = compose.onNodeWithContentDescription("Back")
        back.performClick()
        open.assertIsDisplayed()
        compose.runOnIdle { assertEquals("calm", library.recent.first()) }
        compose.runOnUiThread { wide = true }
        open.assertIsDisplayed()
        compose.onNode(hasSetTextAction()).performTextInput("serenity")
        compose.waitUntil(5_000) {
            compose.onAllNodesWithText("A lack of agitation or disturbance.").fetchSemanticsNodes().isNotEmpty()
        }
        compose.runOnIdle { assertEquals("calm", library.recent.first()) }
        compose.onNode(hasSetTextAction()).performTextClearance()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("calm").fetchSemanticsNodes().size >= 2 }
        compose.runOnUiThread { wide = false }
        compose.onNode(hasSetTextAction()).assertIsDisplayed()
    }

    @Test fun aDiscardedWidePreviewCannotReappearInsideAFreshLookupAfterRecreation() {
        val restoration = StateRestorationTester(compose)
        var nextWindowIsWide = true
        restoration.setContent {
            // Change size only when the composition is recreated. An ordinary
            // resize would give the old stack a chance to remove the preview.
            val wide = remember { nextWindowIsWide }
            val density = if (wide) Density(1f) else LocalDensity.current
            CompositionLocalProvider(LocalDensity provides density) { DictioTheme { Main() } }
        }
        val field = compose.onNode(hasSetTextAction())
        field.performTextInput("serene")
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Her Serene Highness").fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodesWithText("Calm, peaceful, unruffled.").onLast()
            .performTouchInput { click(Offset(width * 0.08f, height / 2f)) }
        val inline = compose.onNodeWithContentDescription("Open calm")
        inline.assertIsDisplayed()
        compose.runOnIdle { nextWindowIsWide = false }
        restoration.emulateSavedInstanceStateRestore()
        field.assertTextContains("serene")
        inline.assertDoesNotExist()
        field.performImeAction()
        compose.onNodeWithText("Calm, peaceful, unruffled.").assertIsDisplayed()
        inline.assertDoesNotExist()
        // An explicit lookup, unlike a discarded preview, is still open.
        compose.onNodeWithText("Calm, peaceful, unruffled.")
            .performTouchInput { click(Offset(width * 0.08f, height / 2f)) }
        inline.assertIsDisplayed()
        compose.runOnIdle { nextWindowIsWide = true }
        restoration.emulateSavedInstanceStateRestore()
        inline.assertIsDisplayed()
    }

    @Test fun focusingWideSearchKeepsTheChosenEntryWhenHistoryIsPaused() {
        val library = targetContext.library
        val recording = library.recordsRecent
        var shortcut: ((DictioShortcut) -> Boolean)? = null
        try {
            compose.runOnUiThread {
                library.keepRecent(true)
                library.record("run")
                library.keepRecent(false)
            }
            compose.setContent {
                CompositionLocalProvider(LocalDensity provides Density(1f)) {
                    DictioTheme { Main { shortcut = it } }
                }
            }
            val field = compose.onNode(hasSetTextAction())
            field.performTextInput("serene")
            compose.waitUntil(5_000) { compose.onAllNodesWithText("Her Serene Highness").fetchSemanticsNodes().isNotEmpty() }
            // Looking at an automatic preview is still editing the query.
            compose.runOnIdle { assertTrue(checkNotNull(shortcut)(DictioShortcut.FOCUS_SEARCH)) }
            field.assertIsFocused().assertTextContains("serene")
            field.performImeAction()
            compose.runOnIdle { assertTrue(checkNotNull(shortcut)(DictioShortcut.FOCUS_SEARCH)) }
            field.assertIsFocused().assertTextContains("")
            compose.onNodeWithText("Her Serene Highness").assertIsDisplayed()
            compose.runOnIdle { assertEquals("run", library.recent.first()) }
        } finally {
            compose.runOnUiThread { library.keepRecent(recording) }
        }
    }

    @Test fun clearingAndRetypingTheSameTermBeforeCompositionRestoresTheAnswer() {
        val term = "sidebar-${System.nanoTime()}"
        val hits = Suggestions(listOf(Hit("serene", gloss = "Calm.")))
        targetContext.dictioApp.cache.putSuggestions(term, hits)
        val search = Search(term).apply {
            wantsFocus = false
            result = SearchResult(term, hits)
        }
        compose.setContent { DictioTheme { SearchScreen(search, "bank", {}, {}, inSidebar = true) } }
        compose.runOnIdle {
            search.query = ""
            search.result = null
            search.query = term
        }
        compose.onNodeWithText("Calm.").assertIsDisplayed()
        compose.runOnIdle { assertEquals(term, search.result?.term) }
    }

    @Test fun editingBeforeTheFirstRestoredAnswerResetsItsScrollPosition() {
        val restoration = StateRestorationTester(compose)
        val saver = Search.saver()
        lateinit var search: Search
        val app = targetContext.dictioApp
        val first = SearchResult("s", app.lexicon.suggest("s"))
        val second = SearchResult("se", app.lexicon.suggest("se"))
        restoration.setContent { search = rememberSaveable(saver = saver) { Search("s") } }
        compose.runOnIdle {
            search.result = first
            search.resultPosition.requestScrollToItem(18, 7)
        }
        restoration.emulateSavedInstanceStateRestore()
        compose.runOnIdle {
            assertNull(search.result)
            assertEquals(18, search.resultPosition.firstVisibleItemIndex)
        }
        // The process can be recreated twice before the first response.
        restoration.emulateSavedInstanceStateRestore()
        compose.runOnIdle {
            assertEquals(18, search.resultPosition.firstVisibleItemIndex)
            assertEquals(7, search.resultPosition.firstVisibleItemScrollOffset)
            search.query = "se"
            search.result = second
            assertEquals(0, search.resultPosition.firstVisibleItemIndex)
            assertEquals(0, search.resultPosition.firstVisibleItemScrollOffset)
        }
    }

    @Test fun broadeningAQueryShowsTheNewBestAnswerEvenWhenTheOldWordIsStillListed() {
        val app = targetContext.dictioApp
        val broad = app.lexicon.suggest("s")
        val old = broad.hits.drop(12).first { app.lexicon.suggest(it.word).hits.firstOrNull()?.word == it.word }
        val initial = app.lexicon.suggest(old.word)
        app.cache.putSuggestions("s", broad)
        val search = Search(old.word).apply {
            result = SearchResult(old.word, initial)
            wantsFocus = false
        }
        compose.setContent { DictioTheme { SearchScreen(search, null, {}, {}) } }
        compose.onNode(hasText(old.word) and hasText(initial.hits.first().gloss)).assertIsDisplayed()
        compose.runOnUiThread { search.query = "s" }
        compose.waitUntil(5_000) { search.result?.term == "s" }
        val best = broad.hits.first()
        compose.runOnIdle { assertEquals(0, search.resultPosition.firstVisibleItemIndex) }
        compose.onNode(hasText(best.word) and hasText(best.gloss)).assertIsDisplayed()
    }

    @Test fun wordActionsFollowTheDisplayedResultAndItsSavedState() {
        val app = targetContext.dictioApp
        val library = app.library
        compose.waitUntil(5_000) { library.ready }
        val suffix = System.nanoTime()
        val before = "First $suffix"
        val after = "Second $suffix"
        val top = Hit("Lead")
        val initial = Suggestions(listOf(top, Hit(before)))
        val replacement = Suggestions(listOf(top, Hit(after)))
        val term = "replaced-$suffix"
        app.cache.putSuggestions(term, replacement)
        val search = Search("initial-$suffix").apply {
            result = SearchResult(query, initial)
            wantsFocus = false
        }
        compose.setContent { DictioTheme { SearchScreen(search, null, {}, {}) } }
        fun actions(word: String) = compose.onNode(hasText(word) and hasClickAction())
            .assertIsDisplayed().fetchSemanticsNode().config[SemanticsActions.CustomActions]
        val unsaved = listOf("Highlight and save", "Copy word")
        assertEquals(unsaved, actions(before).map { it.label })
        compose.runOnUiThread { search.query = term }
        try {
            val updated = actions(after)
            assertEquals(unsaved, updated.map { it.label })
            compose.runOnIdle { assertTrue(updated.first().action()) }
            val saved = actions(after)
            assertEquals(listOf("Remove highlight", "Copy word"), saved.map { it.label })
            compose.runOnIdle {
                assertTrue(library.isSaved(after))
                assertFalse(library.isSaved(before))
                assertTrue(saved.first().action())
            }
            assertEquals(unsaved, actions(after).map { it.label })
        } finally {
            compose.runOnIdle {
                if (library.isSaved(after)) library.setSaved(after, false)
                if (library.isSaved(before)) library.setSaved(before, false)
            }
        }
    }

    @Test fun aResultReplacingTheRowUnderAFingerDoesNotReceiveItsTap() {
        val app = targetContext.dictioApp
        val original = app.lexicon.suggest("serene")
        val replacement = app.lexicon.suggest("bank")
        app.cache.putSuggestions("serene", original)
        app.cache.putSuggestions("bank", replacement)
        val search = Search("serene").apply {
            result = SearchResult("serene", original)
            wantsFocus = false
        }
        val opened = mutableListOf<String>()
        compose.setContent {
            DictioTheme { SearchScreen(search, null, { opened.add(it) }, {}) }
        }
        fun row(hit: Hit) = compose.onNode(hasText(hit.word) and hasText(hit.gloss) and hasClickAction())
        val oldRow = row(original.hits.first())
        val newRow = row(replacement.hits.first())
        oldRow.performTouchInput { down(center) }
        compose.runOnUiThread { search.query = "bank" }
        newRow.assertIsDisplayed().performTouchInput { up() }
        // Compact rows share a layout even when the word changes again.
        row(replacement.hits[1]).performTouchInput { down(center) }
        compose.runOnUiThread { search.query = "serene" }
        val restored = row(original.hits[1])
        restored.assertIsDisplayed().performTouchInput { up() }
        compose.runOnIdle { assertTrue(opened.isEmpty()) }
        restored.performClick()
        compose.runOnIdle { assertEquals(listOf(original.hits[1].word), opened) }
    }

    @Test fun aReplacementNeverInheritsAHeldPressOrLongPress() {
        val app = targetContext.dictioApp
        val words = listOf("serene", "bank", "run")
        val results = words.associateWith { term ->
            app.lexicon.suggest(term).also { app.cache.putSuggestions(term, it) }
        }
        val search = Search("serene").apply {
            result = SearchResult("serene", results.getValue("serene"))
            wantsFocus = false
        }
        val opened = mutableListOf<String>()
        compose.setContent { DictioTheme { SearchScreen(search, null, { opened.add(it) }, {}) } }
        fun second(term: String) = compose.onNode(hasText(results.getValue(term).hits[1].word) and hasClickAction())
        fun showResults(term: String) {
            compose.runOnUiThread { search.query = term }
            second(term).assertIsDisplayed()
        }

        // Two changes before release, including a return to the same spelling.
        second("serene").performTouchInput { down(center) }
        showResults("bank")
        showResults("serene")
        second("serene").performTouchInput { up() }

        // A long press must not bring up options for the replacement.
        second("serene").performTouchInput { down(center) }
        showResults("run")
        compose.mainClock.advanceTimeBy(1_000)
        compose.onNodeWithText("Copy word").assertDoesNotExist()
        second("run").performTouchInput { up() }
        compose.runOnIdle { assertTrue(opened.isEmpty()) }

        // After the cancellation, a new physical press still opens the new row.
        second("run").performTouchInput { click(center) }
        compose.runOnIdle { assertEquals(listOf(results.getValue("run").hits[1].word), opened) }
    }

    @Test fun releasingAKeyDoesNotActivateAReplacementRow() {
        val app = targetContext.dictioApp
        val original = app.lexicon.suggest("serene")
        val replacement = app.lexicon.suggest("bank")
        app.cache.putSuggestions("bank", replacement)
        val search = Search("serene").apply {
            result = SearchResult("serene", original)
            wantsFocus = false
        }
        val opened = mutableListOf<String>()
        lateinit var input: InputModeManager
        compose.setContent {
            input = LocalInputModeManager.current
            DictioTheme { SearchScreen(search, null, { opened.add(it) }, {}) }
        }
        compose.runOnIdle { input.requestInputMode(InputMode.Keyboard) }
        fun row(results: Suggestions) = compose.onNode(hasText(results.hits[1].word) and hasClickAction())
        row(original).performSemanticsAction(SemanticsActions.RequestFocus)
        row(original).assertIsFocused().performKeyInput { keyDown(Key.Enter) }
        compose.runOnUiThread { search.query = "bank" }
        row(replacement).assertIsDisplayed().performKeyInput { keyUp(Key.Enter) }
        compose.runOnIdle { assertTrue(opened.isEmpty()) }
        row(replacement).performSemanticsAction(SemanticsActions.RequestFocus)
        row(replacement).assertIsFocused().performKeyInput {
            keyDown(Key.Enter)
            keyUp(Key.Enter)
        }
        compose.runOnIdle { assertEquals(listOf(replacement.hits[1].word), opened) }
    }

    @Test fun replacingTheFirstResultCancelsAnInFlightHighlighterPress() {
        val app = targetContext.dictioApp
        val search = Search("serene").apply {
            result = SearchResult("serene", app.lexicon.suggest("serene"))
            wantsFocus = false
        }
        app.cache.putSuggestions("bank", app.lexicon.suggest("bank"))
        val before = app.library.saved
        fun highlighter(word: String) = compose.onNodeWithContentDescription(
            if (word in before) "Remove highlight from $word" else "Highlight and save $word",
        )
        compose.setContent { DictioTheme { SearchScreen(search, null, {}, {}) } }
        highlighter("serene").performTouchInput { down(center) }
        compose.runOnUiThread { search.query = "bank" }
        highlighter("bank").assertIsDisplayed().performTouchInput { up() }
        compose.runOnIdle { assertEquals(before, app.library.saved) }
    }

    @Test fun restoringAPendingEditDoesNotReuseThePreviousAnswerPosition() {
        val restoration = StateRestorationTester(compose)
        val saver = Search.saver()
        lateinit var search: Search
        lateinit var positions: SearchPositions
        val answer = SearchResult("s", targetContext.dictioApp.lexicon.suggest("s"))
        restoration.setContent {
            search = rememberSaveable(saver = saver) { Search("s") }
            positions = rememberSearchPositions(search)
        }
        compose.runOnIdle {
            search.result = answer
            positions.results.requestScrollToItem(18, 7)
        }
        restoration.emulateSavedInstanceStateRestore()
        compose.runOnIdle {
            // Same term after recreation. The scroll offset belongs to it.
            assertEquals(18, positions.results.firstVisibleItemIndex)
            assertEquals(7, positions.results.firstVisibleItemScrollOffset)
            search.result = answer
            search.query = "se"
            // The new lookup hasn't finished, so "s" is still on screen.
        }
        restoration.emulateSavedInstanceStateRestore()
        compose.runOnIdle {
            assertEquals("se", search.query)
            assertSame(answer, search.result)
            assertEquals(0, positions.results.firstVisibleItemIndex)
            assertEquals(0, positions.results.firstVisibleItemScrollOffset)
        }
    }

    @Test fun restoringWidthAndSwitchingShelvesKeepsEachListInPlace() {
        val library = targetContext.library
        val fixtures = List(45) { "shelf-fixture-$it" }
        var wide by mutableStateOf(false)
        try {
            compose.runOnUiThread {
                // Match the real window. The default test host can pan the
                // entire list above the screen when the keyboard opens.
                val activity = compose.activity
                activity.enableEdgeToEdge()
                val main = ComponentName(activity, MainActivity::class.java)
                activity.window.setSoftInputMode(activity.packageManager.getActivityInfo(main, 0).softInputMode)
                fixtures.asReversed().forEach { library.setSaved(it, true) }
            }
            compose.setContent {
                val normal = LocalDensity.current
                CompositionLocalProvider(LocalDensity provides if (wide) Density(1f) else normal) {
                    DictioTheme { Main() }
                }
            }
            compose.onNodeWithText("Saved").performClick()
            compose.onNode(hasScrollToNodeAction()).performScrollToIndex(22)
            compose.onNodeWithText("Recent").assertIsDisplayed()
            compose.onNodeWithText(fixtures[22]).assertIsDisplayed()
            compose.onNodeWithText("Recent").performClick()
            compose.onNodeWithText("Saved").performClick()
            compose.onNodeWithText(fixtures[22]).assertIsDisplayed()
            compose.onNode(hasSetTextAction()).performClick().assertIsFocused()
            compose.runOnUiThread { wide = true }
            compose.onNodeWithText(fixtures[22]).assertIsDisplayed()
            compose.onNode(hasSetTextAction()).assertIsFocused().performTextInput("serene")
            compose.waitUntil(5_000) {
                compose.onAllNodesWithText("Her Serene Highness").fetchSemanticsNodes().isNotEmpty()
            }
            compose.onNode(hasSetTextAction()).performTextClearance()
            compose.runOnUiThread { wide = false }
            compose.onNodeWithText(fixtures[22]).assertIsDisplayed()
            compose.onNode(hasSetTextAction()).assertIsFocused()
        } finally {
            compose.runOnUiThread { fixtures.forEach { library.setSaved(it, false) } }
        }
    }

    @Test
    fun restoredSearchRendersCachedSuggestionsImmediatelyWithoutBlankFrame() {
        val app = targetContext.dictioApp
        val suggestions = app.lexicon.suggest("serene")
        app.cache.putSuggestions("serene", suggestions)

        // Mirrors a process restart where result starts null to stay out of the saved bundle.
        val restored = Search("serene").apply { wantsFocus = false }
        compose.setContent {
            DictioTheme {
                SearchScreen(restored, selected = null, open = {}, about = {})
            }
        }

        val answerGloss = suggestions.hits.first().gloss
        compose.onAllNodesWithText(answerGloss).onFirst().assertExists()
        assertEquals("serene", restored.result?.term)
    }

    @Test
    fun shelfListResolvesCachedRowsImmediatelyAndCachesMissingEditionWords() {
        val app = targetContext.dictioApp
        val library = targetContext.library
        val missingWord = "__dictio_missing_test_word__"
        val sereneHit = app.lexicon.rows(listOf("serene")).first()
        app.cache.putRow(sereneHit)

        compose.runOnUiThread {
            library.keepRecent(true)
            library.record("serene")
            library.record(missingWord)
        }
        try {
            val search = Search("", Shelf.Recent).apply { wantsFocus = false }
            compose.setContent {
                DictioTheme {
                    SearchScreen(search, selected = null, open = {}, about = {})
                }
            }

            // Cached "serene" gloss is present immediately without waiting on an async per-row load.
            compose.onAllNodesWithText(sereneHit.gloss).onFirst().assertExists()
            // The uncached missing word resolves in the batch and is recorded as Cached.Found(null).
            compose.waitUntil(5_000) {
                compose.onAllNodesWithText("Not in this edition").fetchSemanticsNodes().isNotEmpty()
            }
            assertEquals(Cached.Found(null), app.cache.row(missingWord))
        } finally {
            compose.runOnUiThread { library.removeRecent(missingWord) }
        }
    }
}

@RunWith(AndroidJUnit4::class)
class MainNavigationResponsivenessTest {
    @get:Rule val app = createAndroidComposeRule<MainActivity>()

    @Test fun recreationDoesNotReinsertAClearedVisit() {
        val library = targetContext.library
        app.runOnUiThread { library.keepRecent(true) }
        val field = app.onNode(hasSetTextAction())
        field.performTextInput("serene")
        field.performImeAction()
        app.onNodeWithContentDescription("Back").assertIsDisplayed()
        app.waitUntil(5_000) { library.recent.firstOrNull() == "serene" }
        app.runOnIdle { library.clearRecent() }
        app.activityRule.scenario.recreate()
        app.onNodeWithContentDescription("Back").assertIsDisplayed()
        app.runOnIdle { assertTrue(library.recent.isEmpty()) }
    }

    @Test fun backKeepsTheResultPositionButANewSearchStartsAtTheAnswer() {
        val dictio = targetContext.dictioApp
        val first = dictio.lexicon.suggest("s")
        val second = dictio.lexicon.suggest("t")
        val continued = dictio.lexicon.suggest("te")
        dictio.cache.putSuggestions("s", first)
        dictio.cache.putSuggestions("t", second)
        dictio.cache.putSuggestions("te", continued)
        val field = app.onNode(hasSetTextAction())
        field.performTextInput("s")
        val selected = first.hits[22].word
        app.onNode(hasScrollToNodeAction()).performScrollToIndex(22)
        app.onNodeWithText(selected).assertIsDisplayed().performClick()
        app.onNodeWithContentDescription("Back").performClick()
        app.onNodeWithText(selected).assertIsDisplayed()

        field.performTextClearance()
        app.onNodeWithText("Recent").assertIsDisplayed()
        field.performTextInput("t")
        app.onNodeWithText(second.hits.first().word).assertIsDisplayed()
        app.onNode(hasScrollToNodeAction()).performScrollToIndex(18)
        field.performTextInput("e")
        app.onAllNodesWithText(continued.hits.first().gloss).onFirst().assertIsDisplayed()
        app.onNode(hasScrollToNodeAction()).performScrollToIndex(18)
        field.performTextClearance()
        app.onNodeWithText("Recent").assertIsDisplayed()
        field.performTextInput("t")
        app.onNodeWithText(second.hits.first().word).assertIsDisplayed()
        app.onNode(hasScrollToNodeAction()).performScrollToIndex(18)
        app.onNodeWithText(second.hits[18].word).performClick()
        app.onNodeWithContentDescription("New search").performClick()
        field.performTextInput("s")
        app.onNodeWithText(first.hits.first().word).assertIsDisplayed()
    }

    @Test fun cancelledBackKeepsTheArticleAndCommitRestoresTheQuery() {
        val field = app.onNode(hasSetTextAction())
        field.performTextInput("serene")
        field.performImeAction()
        app.waitUntil(5_000) { app.onAllNodesWithText("Her Serene Highness").fetchSemanticsNodes().isNotEmpty() }
        val dispatcher = app.activity.onBackPressedDispatcher
        fun startSwipe() {
            app.runOnIdle {
                dispatcher.dispatchOnBackStarted(BackEventCompat(0f, 50f, 0f, BackEventCompat.EDGE_LEFT))
                dispatcher.dispatchOnBackProgressed(BackEventCompat(120f, 50f, 0.5f, BackEventCompat.EDGE_LEFT))
            }
            app.waitForIdle()
            field.assertDoesNotExist()
        }
        startSwipe()
        app.runOnIdle { dispatcher.dispatchOnBackCancelled() }
        app.onNodeWithContentDescription("Back").assertExists()
        field.assertDoesNotExist()
        startSwipe()
        app.runOnIdle { dispatcher.onBackPressed() }
        field.assertTextContains("serene")
    }

    @Test fun jumpingAfterExpandingMeaningsKeepsTheTopReachable() {
        app.onNode(hasSetTextAction()).performTextInput("run")
        app.onNode(hasSetTextAction()).performImeAction()
        app.waitUntil(5_000) { app.onAllNodesWithText("To move swiftly.").fetchSemanticsNodes().isNotEmpty() }
        fun jump(label: String) {
            app.onNodeWithContentDescription("Jump to section").performClick()
            app.onNode(hasText(label) and hasClickAction()).performClick()
        }
        app.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("54 more meanings"))
        app.onNodeWithText("54 more meanings").performClick()
        jump("Thesaurus")
        app.onNode(sectionHeading("Thesaurus")).assertIsDisplayed()
        jump("Nearby words")
        app.onNode(sectionHeading("Nearby words")).assertIsDisplayed()
        jump("Top of entry")
        app.onNodeWithText("To move swiftly.").assertIsDisplayed()
    }

    @Test fun transferCompletesAfterLeavingSavedAndRecreatingTheActivity() {
        val transfers = targetContext.dictioApp.transfers
        val release = CountDownLatch(1)
        val started = CountDownLatch(1)
        app.onNodeWithText("Saved").performClick()
        try {
            app.runOnIdle {
                transfers.start {
                    started.countDown()
                    check(release.await(15, TimeUnit.SECONDS))
                    TransferNotice("Import complete", "Added 2 words.")
                }
            }
            assertTrue(started.await(5, TimeUnit.SECONDS))
            app.onNodeWithText("Recent").performClick()
            app.activityRule.scenario.recreate()
            app.runOnIdle {
                assertTrue(transfers.busy)
                transfers.start { error("Overlapping transfer") }
            }
            release.countDown()
            app.waitUntil(5_000) { app.onAllNodesWithText("Added 2 words.").fetchSemanticsNodes().isNotEmpty() }
            app.onNodeWithText("OK").performClick()
            app.runOnIdle {
                assertFalse(transfers.busy)
                assertNull(transfers.notice)
            }
        } finally {
            release.countDown()
        }
    }

    @Test
    fun openRecreateBackAndNewSearchReuseCachesAndPreserveFocus() {
        val dictioApp = targetContext.dictioApp
        val sereneHit = dictioApp.lexicon.rows(listOf("serene")).first()
        app.runOnIdle {
            targetContext.library.keepRecent(true)
            targetContext.library.setSaved("serene", false)
        }

        val field = app.onNode(hasSetTextAction())
        field.assertIsFocused()
        field.performTextInput("seren")
        app.waitUntil(5_000) { app.onAllNodesWithText("serene").fetchSemanticsNodes().isNotEmpty() }
        assertTrue(dictioApp.cache.suggestions("seren") != null)

        app.onAllNodesWithText("serene").onFirst().performClick()
        app.onNodeWithContentDescription("Back").assertExists()
        assertTrue(dictioApp.cache.cachedPage(Route("serene")) is Cached.Found)

        // Recreation keeps the trail and reuses the in-memory page cache.
        app.activityRule.scenario.recreate()
        app.onNodeWithContentDescription("Back").assertExists()
        assertTrue(dictioApp.cache.cachedPage(Route("serene")) is Cached.Found)

        // Going Back keeps the page cached for quick re-entry and restores search results.
        app.onNodeWithContentDescription("Back").performClick()
        app.waitForIdle()
        assertTrue(dictioApp.cache.cachedPage(Route("serene")) is Cached.Found)
        app.onNode(hasSetTextAction()).assertTextContains("seren")
        app.onAllNodesWithText("serene").onFirst().assertExists()

        // Re-open and use New search FAB: clears query, restores focus, and shows cached Recent row.
        app.onAllNodesWithText("serene").onFirst().performClick()
        app.onNodeWithContentDescription("New search").performClick()
        app.waitForIdle()
        app.onNode(hasSetTextAction()).assertIsFocused()
        app.onNodeWithText("Look up a word").assertExists()
        app.onAllNodesWithText(sereneHit.gloss).onFirst().assertExists()
        assertFalse("serene" in targetContext.library.saved)
    }
}
