package com.amanthanvi.dictio

import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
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
    @get:Rule val compose = createComposeRule()

    @Test
    fun restoredSearchRendersCachedSuggestionsImmediatelyWithoutBlankFrame() {
        val app = targetContext.dictioApp
        val suggestions = app.lexicon.suggest("serene")
        app.cache.putSuggestions("serene", suggestions)

        // Mirrors Search.Saver.restore where result starts null to stay out of the saved bundle.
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
