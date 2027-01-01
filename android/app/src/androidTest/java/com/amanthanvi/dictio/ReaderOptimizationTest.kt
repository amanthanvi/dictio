package com.amanthanvi.dictio

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ReaderOptimizationTest {
    @get:Rule val compose = createComposeRule()

    @Test fun wordActionsWaitForTheFirstReaderAndOnlyBuildOnce() {
        var builds = 0
        val actions = WordActions {
            builds++
            listOf(CustomAccessibilityAction("Look up flow") { true })
        }
        assertEquals(0, builds)
        assertEquals(1, actions.size)
        assertEquals("Look up flow", actions.first().label)
        assertTrue(actions[0].action())
        assertEquals(1, builds)
    }

    @Test fun accessibilityActionsKeepCopyFirstAndUseCurrentCallbacks() {
        var version by mutableStateOf(1)
        val calls = mutableListOf<String>()
        compose.setContent {
            val current = version
            val copy = WordLongPressAction("Copy meaning") { calls += "copy $current" }
            CompositionLocalProvider(LocalWordLongPressAction provides copy) {
                WordText("Go to go.", { word, _, index -> calls += "$word $index $current" })
            }
        }
        val actions = compose.onNodeWithText("Go to go.").fetchSemanticsNode().config[SemanticsActions.CustomActions]
        assertEquals(listOf("Copy meaning", "Look up Go", "Look up to"), actions.map { it.label })
        compose.runOnIdle { version = 2 }
        compose.runOnIdle {
            assertTrue(actions[0].action())
            assertTrue(actions[1].action())
            assertTrue(actions[2].action())
        }
        assertEquals(listOf("copy 2", "Go 0 2", "to 3 2"), calls)
    }

    @Test fun lookupActionsKeepDistinctEntriesAndFirstEquivalentOccurrence() {
        val text = "Go to Polish classes to polish and go. Set the Set game aside."
        val opened = mutableListOf<Triple<String, Boolean, Int>>()
        compose.setContent {
            WordText(text, { word, start, offset -> opened += Triple(word, start, offset) })
        }
        val actions = compose.onNodeWithText(text).fetchSemanticsNode().config[SemanticsActions.CustomActions]
        assertEquals(listOf(
            "Look up Go", "Look up to", "Look up Polish, capitalized", "Look up classes", "Look up polish", "Look up and",
            "Look up Set at sentence start", "Look up the", "Look up Set within sentence", "Look up game", "Look up aside",
        ), actions.map { it.label })

        compose.runOnIdle {
            for (index in listOf(0, 2, 4, 6, 8)) assertTrue(actions[index].action())
        }
        assertEquals(listOf(
            Triple("Go", true, 0),
            Triple("Polish", false, text.indexOf("Polish")),
            Triple("polish", false, text.indexOf("polish")),
            Triple("Set", true, text.indexOf("Set")),
            Triple("Set", false, text.lastIndexOf("Set")),
        ), opened)
        val lexicon = InstrumentationRegistry.getInstrumentation().targetContext.lexicon
        assertEquals(listOf("go", "Polish", "polish", "set", "Set"), opened.map { (word, start, _) ->
            lexicon.resolve(word, start)
        })
    }

    @Test fun longPassagesKeepLaterLookupActionsInReadingOrder() {
        val text = "If you do not see a name on the list and no one is in the room, it may be up to us to check the rules and leave it vacant."
        var selected = -1
        compose.setContent {
            WordText(text, { _, _, offset -> selected = offset })
        }
        val actions = compose.onNodeWithText(text).fetchSemanticsNode().config[SemanticsActions.CustomActions]
        assertEquals(20, actions.size)
        assertEquals("Look up If", actions.first().label)
        assertEquals(listOf("Look up check", "Look up rules", "Look up leave", "Look up vacant"), actions.takeLast(4).map { it.label })
        compose.runOnIdle { assertTrue(actions.last().action()) }
        assertEquals(text.indexOf("vacant"), selected)
    }

    @Test fun reducingReadingHeightKeepsTheVisibleDefinitionUntilTheReaderScrollsAway() {
        val senses = List(32) { Sense(gloss = "Calm meaning $it") }
        val part = Part(pos = "noun", senses = senses)
        val page = Page(word = "serene", entry = Entry(words = listOf(Homograph(parts = listOf(part)))))
        val reader = Reader(open = { _, _ -> }, resolve = { _, _ -> "calm" })
        var height by mutableStateOf(560.dp)
        compose.setContent {
            DictioTheme { EntryPage(page, { false }, reader, PaddingValues(), Modifier.height(height)) }
        }
        compose.onNodeWithText("Calm meaning 6").performTouchInput { click(Offset(12f, center.y)) }
        val open = compose.onNodeWithContentDescription("Open calm")
        open.assertIsDisplayed()
        compose.runOnUiThread { height = 220.dp }
        open.assertIsDisplayed()
        compose.onNode(hasScrollToNodeAction()).performScrollToIndex(24)
        compose.onNodeWithText("Calm meaning 22").assertIsDisplayed()
        compose.runOnUiThread { height = 360.dp }
        compose.onNodeWithText("Calm meaning 22").assertIsDisplayed()
        open.assertDoesNotExist()
    }

    @Test fun expandingFromBelowDoesNotSkipTheFirstNewMeaning() {
        val before = Part(pos = "noun", senses = listOf(Sense(gloss = "A noun.")))
        val verb = Part(pos = "verb", senses = listOf(
            Sense(gloss = "A verb.", sub = listOf(
                Sense(gloss = "A visible sub-meaning."),
                Sense(gloss = "First newly revealed sub-meaning.", more = true),
            )),
        ) + List(12) { Sense(gloss = "Another meaning $it.") })
        val page = Page(word = "run", entry = Entry(words = listOf(Homograph(parts = listOf(before, verb)))))
        val reader = Reader(open = { _, _ -> }, resolve = { _, _ -> null })
        compose.setContent {
            DictioTheme { EntryPage(page, { false }, reader, PaddingValues(), Modifier.height(240.dp)) }
        }
        val list = compose.onNode(hasScrollToNodeAction())
        list.performScrollToNode(hasText("1 more meaning"))
        compose.onNodeWithText("1 more meaning").performClick()
        compose.onNodeWithText("First newly revealed sub-meaning.").assertIsDisplayed()
        list.performScrollToNode(hasText("Fewer meanings"))
        compose.onNodeWithText("Fewer meanings").performClick()
        compose.onNodeWithText("1 more meaning").assertIsDisplayed()
    }

    @Test fun foldingDismissesOnlyDefinitionsInsideTheHiddenMeanings() {
        val part = Part(pos = "verb", senses = listOf(
            Sense(gloss = "Calm again.", more = true, examples = listOf("Calm example.")),
            Sense(gloss = "Calm down."),
        ))
        val page = Page(word = "serene", entry = Entry(words = listOf(Homograph(parts = listOf(part)))))
        val reader = Reader(open = { _, _ -> }, resolve = { _, _ -> "calm" })
        compose.setContent {
            DictioTheme { EntryPage(page, { false }, reader, PaddingValues()) }
        }
        val more = compose.onNodeWithText("1 more meaning")
        val fewer = compose.onNodeWithText("Fewer meanings")
        val open = compose.onNodeWithContentDescription("Open calm")
        more.performClick()
        compose.onNodeWithText("Calm example.").performTouchInput { click(Offset(width * 0.1f, center.y)) }
        open.assertIsDisplayed()
        fewer.performClick()
        more.performClick()
        open.assertDoesNotExist()
        compose.onNodeWithText("Calm down.").performTouchInput { click(Offset(12f, center.y)) }
        fewer.performClick()
        open.assertIsDisplayed()
    }

    @Test fun movingALookupFromAMeaningToItsExampleKeepsBothInView() {
        val senses = List(32) { Sense(gloss = "Calm meaning $it", examples = listOf("Quiet example $it")) }
        val page = Page(word = "serene", entry = Entry(words = listOf(Homograph(parts = listOf(Part(pos = "noun", senses = senses))))))
        val reader = Reader(open = { _, _ -> }, resolve = { word, _ -> word.lowercase() })
        lateinit var article: ArticleState
        compose.setContent {
            DictioTheme {
                article = rememberArticleState(page)
                EntryPage(page, { false }, reader, PaddingValues(), Modifier.height(360.dp), article)
            }
        }
        val list = compose.onNode(hasScrollToNodeAction())
        list.performScrollToIndex(14)
        compose.onNodeWithText("Calm meaning 12").performTouchInput { click(Offset(12f, center.y)) }
        compose.onNodeWithContentDescription("Open calm").assertIsDisplayed()
        val example = compose.onNodeWithText("Quiet example 12")
        val top = list.fetchSemanticsNode().positionInRoot.y
        val distance = example.fetchSemanticsNode().positionInRoot.y - top - 16
        compose.runOnIdle { article.list.dispatchRawDelta(distance) }
        val before = example.fetchSemanticsNode().positionInRoot.y - top
        assertTrue("Expected example just inside top edge, got $before", before in 14f..18f)
        example.performTouchInput { click(Offset(width * 0.1f, center.y)) }
        compose.onNodeWithContentDescription("Open quiet").assertIsDisplayed()
        example.assertIsDisplayed()
        assertTrue(example.fetchSemanticsNode().positionInRoot.y >= top - 1)
    }

    @Test fun resizingKeepsTheExampleInViewEvenWhenItsMeaningIsTallerThanTheWindow() {
        val passage = Sense(gloss = "A long passage.", examples = List(10) { "Calm example $it" })
        val part = Part(pos = "noun", senses = listOf(passage) + List(20) { Sense(gloss = "Meaning $it") })
        val page = Page(word = "serene", entry = Entry(words = listOf(Homograph(parts = listOf(part)))))
        val reader = Reader(open = { _, _ -> }, resolve = { _, _ -> "calm" })
        var height by mutableStateOf(560.dp)
        compose.setContent {
            DictioTheme { EntryPage(page, { false }, reader, PaddingValues(), Modifier.height(height)) }
        }
        compose.onNodeWithText("Calm example 9").performTouchInput { click(Offset(width * 0.1f, center.y)) }
        val open = compose.onNodeWithContentDescription("Open calm")
        open.assertIsDisplayed()
        compose.runOnUiThread { height = 200.dp }
        open.assertIsDisplayed()
        compose.onNode(hasScrollToNodeAction()).performScrollToIndex(2)
        compose.onNodeWithText("A long passage.").assertIsDisplayed()
        compose.runOnUiThread { height = 240.dp }
        compose.onNodeWithText("A long passage.").assertIsDisplayed()
    }

    @Test fun jumpingToTheFirstPartOfAHomographShowsItsNumber() {
        val noun = Part(pos = "noun", senses = List(32) { Sense(gloss = "Meaning $it") })
        val verb = Part(pos = "verb", senses = listOf(Sense(gloss = "Later meaning")))
        val page = Page(
            word = "bank",
            entry = Entry(words = listOf(Homograph(parts = listOf(verb)), Homograph(parts = listOf(noun, verb)))),
        )
        val reader = Reader(open = { _, _ -> }, resolve = { _, _ -> null })
        compose.setContent {
            DictioTheme { EntryPage(page, { false }, reader, PaddingValues()) }
        }
        compose.onNodeWithContentDescription("Jump to section").performClick()
        compose.onNodeWithText("Noun · 2").performClick()
        compose.onNodeWithText("bank 2").assertIsDisplayed()
        compose.onNodeWithText("Meaning 0").assertIsDisplayed()
    }

    @Test fun largeTextShowsFormRelationshipAndMeaningWithAnAccessibleSaveTarget() {
        val search = Search()
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, fontScale = 2f)) {
                DictioTheme { SearchScreen(search, null, {}, {}) }
            }
        }
        compose.onNode(hasSetTextAction()).performTextInput("went")
        compose.waitUntil(5_000) { compose.onAllNodesWithText("simple past of go").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("simple past of go").assertIsDisplayed()
        compose.onNodeWithText("To move or travel from one place to another.").assertIsDisplayed()
        compose.onNodeWithContentDescription("Highlight and save went").assertIsDisplayed()
    }

    @Test fun aLargeSpellingSuggestionWrapsWithoutLosingLettersOrReducingType() {
        var column by mutableStateOf(640.dp)
        val spelling = "accommodate"
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(1f, fontScale = 2f)) {
                Box(Modifier.width(column)) { DictioTheme { Headword(spelling, 36.sp, saved = true) } }
            }
        }
        fun layout(): TextLayoutResult {
            val node = compose.onNodeWithText(spelling).assertIsDisplayed()
            val layouts = mutableListOf<TextLayoutResult>()
            val read = node.fetchSemanticsNode().config[SemanticsActions.GetTextLayoutResult].action!!
            compose.runOnUiThread { check(read(layouts)) }
            return layouts.single()
        }
        val whole = layout()
        assertEquals(1, whole.lineCount)
        compose.runOnIdle { column = (whole.getLineRight(0) * 0.94f).dp }
        val result = layout()
        assertEquals(2, result.lineCount)
        assertEquals(36.sp, result.layoutInput.style.fontSize)
        assertEquals(spelling.length, result.getLineEnd(1, visibleEnd = true))
        assertTrue("Unexpected break at ${result.getLineStart(1)}", result.getLineStart(1) in 3..spelling.length - 3)
    }

    @Test fun dictionaryCountsStayReadableInANarrowWindowWithLargeText() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val count = "%,d".format(context.lexicon.edition.headwords)
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, fontScale = 2f)) {
                Box(Modifier.width(280.dp)) { DictioTheme { AboutScreen {} } }
            }
        }
        compose.onNodeWithText("Words and phrases", useUnmergedTree = true).assertIsDisplayed()
        val number = compose.onNodeWithText(count, useUnmergedTree = true).assertIsDisplayed()
        val layouts = mutableListOf<TextLayoutResult>()
        val read = number.fetchSemanticsNode().config[SemanticsActions.GetTextLayoutResult].action!!
        compose.runOnUiThread { check(read(layouts)) }
        val layout = layouts.single()
        assertEquals(1, layout.lineCount)
        assertEquals(count.length, layout.getLineEnd(0, visibleEnd = true))
        // FlowRow can measure a paragraph at the full available width,
        // then place only its ink. Check the actual glyphs against the clip.
        val visible = number.fetchSemanticsNode().boundsInRoot
        assertTrue(layout.getLineRight(0) - layout.getLineLeft(0) <= visible.width + 1f)
        assertTrue(layout.getLineBottom(0) <= visible.height + 1f)
    }

    @Test
    fun startsSentenceMatchesAcrossBoundaries() {
        val text = "First. “Second!” (Third?) mid sentence."
        for (at in -1..text.length + 2) {
            val expected = text.take(at.coerceAtLeast(0))
                .trimEnd { it.isWhitespace() || it in "“\"'(" }
                .lastOrNull()
                .let { it == null || it in ".!?" }
            assertEquals("at=$at", expected, startsSentence(text, at))
        }
    }

    @Test
    fun wordTextTapWorksInitiallyAfterResizeAndViaAccessibility() {
        val text = "Calm peaceful unruffled extraordinary extraordinary"
        var selected by mutableStateOf<Int?>(null)
        var boxWidth by mutableStateOf(320.dp)
        val taps = mutableListOf<Triple<String, Boolean, Int>>()

        compose.setContent {
            DictioTheme {
                Box(Modifier.width(boxWidth)) {
                    WordText(
                        text = text,
                        selected = selected,
                        open = { word, start, offset ->
                            taps += Triple(word, start, offset)
                            selected = if (selected == offset) null else offset
                        },
                    )
                }
            }
        }

        // The first tap on plain prose must resolve immediately.
        compose.onNodeWithText(text).performTouchInput { click(Offset(width * 0.05f, height * 0.1f)) }
        compose.waitForIdle()
        assertEquals(1, taps.size)
        assertEquals("Calm", taps[0].first)
        assertTrue(taps[0].second)
        assertEquals(0, taps[0].third)
        assertEquals(0, selected)

        // Second tap dismisses cleanly.
        compose.onNodeWithText(text).performTouchInput { click(Offset(width * 0.05f, height * 0.1f)) }
        compose.waitForIdle()
        assertNull(selected)

        // Resizing while unselected must re-measure before resolving the next tap.
        compose.runOnUiThread { boxWidth = 140.dp }
        compose.waitForIdle()
        compose.onNodeWithText(text).performTouchInput { click(Offset(width * 0.1f, height * 0.1f)) }
        compose.waitForIdle()
        assertEquals(3, taps.size)
        assertEquals("Calm", taps[2].first)

        // Short words remain available. A repeated spelling needs only one action.
        val actions = compose.onNodeWithText(text)
            .fetchSemanticsNode()
            .config
            .getOrNull(SemanticsActions.CustomActions)
            .orEmpty()
        assertEquals(listOf("Look up Calm", "Look up peaceful", "Look up unruffled", "Look up extraordinary"), actions.map { it.label })
        assertTrue(actions.first().action())
        assertEquals("Calm", taps.last().first)
        assertTrue(actions[1].action())
        assertEquals("peaceful", taps.last().first)
        assertFalse(taps.last().second)
    }

    @Test fun labelledProseRejectsGapsAndKeepsUnicodeOffsets() {
        val text = "cafe\u0301   \n\n𐐀ark"
        val lead = "rare  "
        val taps = mutableListOf<Pair<String, Int>>()
        compose.setContent {
            DictioTheme {
                WordText(
                    text, { word, _, index -> taps += word to index },
                    modifier = Modifier.width(300.dp), label = "rare",
                )
            }
        }
        val node = compose.onNodeWithText(lead + text)
        val layouts = mutableListOf<TextLayoutResult>()
        val getLayout = node.fetchSemanticsNode().config[SemanticsActions.GetTextLayoutResult].action!!
        compose.runOnUiThread { check(getLayout(layouts)) }
        val layout = layouts.single()
        fun tap(index: Int, fraction: Float = 0.5f) {
            val glyph = layout.getBoundingBox(index)
            node.performTouchInput { click(Offset(glyph.left + glyph.width * fraction, glyph.center.y)) }
        }
        tap(0)
        tap(lead.length + 6)
        node.performTouchInput {
            click(Offset(width - 8f, height * 0.1f))
            click(Offset(8f, height * 0.5f))
        }
        compose.runOnIdle { assertTrue(taps.isEmpty()) }
        val second = text.indexOf("𐐀")
        tap(lead.length + 3, 0.8f)
        tap(lead.length + second, 0.8f)
        compose.runOnIdle { assertEquals(listOf("cafe\u0301" to 0, "𐐀ark" to second), taps) }
    }

    @Test fun tapsBesideAShortRelatedWordReachTheNearestButton() {
        val opened = mutableListOf<String>()
        compose.setContent {
            DictioTheme {
                RelatedWords("Similar", listOf("in", "on", "by"), { opened += it })
            }
        }
        val target = compose.onNodeWithContentDescription("Similar: on")
        target.performTouchInput {
            click(Offset(-4.dp.toPx(), center.y))
            click(Offset(width + 4.dp.toPx(), center.y))
        }
        compose.runOnIdle { assertEquals(listOf("on", "on"), opened) }
    }

    @Test fun longerRelatedRunsExpandWithoutSplittingPhrases() {
        val words = listOf("at ease", "at peace") + List(9) { "synonym$it" }
        var opened: String? = null
        compose.setContent {
            DictioTheme {
                RelatedWords("Similar", words, { opened = it }, Modifier.width(310.dp))
            }
        }
        compose.onNodeWithContentDescription("Similar: at peace").performClick()
        compose.runOnIdle { assertEquals("at peace", opened) }
        compose.onNodeWithContentDescription("Similar: synonym8").assertDoesNotExist()
        compose.onNodeWithContentDescription("3 more").performClick()
        compose.onNodeWithContentDescription("Similar: synonym8").assertIsDisplayed()
    }

    @Test
    fun headwordSaveToggleAndWordSwitchPreserveSavedSemantics() {
        var word by mutableStateOf("serene")
        var saved by mutableStateOf(false)
        var ink by mutableStateOf(Color.White)

        compose.setContent {
            DictioTheme {
                CompositionLocalProvider(LocalContentColor provides ink) {
                    Box(Modifier.width(120.dp)) {
                        Headword(word, 28.sp, saved)
                    }
                }
            }
        }

        fun stateDesc() = compose.onNodeWithText(word)
            .fetchSemanticsNode()
            .config
            .getOrNull(SemanticsProperties.StateDescription)

        assertNull(stateDesc())

        compose.runOnUiThread { saved = true }
        compose.waitForIdle()
        assertEquals("Saved", stateDesc())

        compose.runOnUiThread { saved = false }
        compose.waitForIdle()
        assertNull(stateDesc())

        // Jumping to a different already-saved word in the same slot keeps semantics accurate.
        compose.runOnUiThread {
            word = "extraordinary long phrase"
            saved = true
        }
        compose.waitForIdle()
        assertEquals("Saved", stateDesc())

        // Exercise both black-ink and white-ink marker paths on a multi-line headword.
        compose.runOnUiThread {
            ink = Color.Black
            saved = false
        }
        compose.waitForIdle()
        assertNull(stateDesc())
        compose.runOnUiThread { saved = true }
        compose.waitForIdle()
        assertEquals("Saved", stateDesc())
    }

    @Test
    fun entryExpansionCountsNestedFoldedSubSensesAndRenumbersMarkers() {
        val part0 = Part(
            pos = "verb",
            senses = listOf(
                Sense(gloss = "Hidden early sense.", more = true),
                Sense(
                    gloss = "Always visible sense.",
                    sub = listOf(
                        Sense(gloss = "Visible sub."),
                        Sense(gloss = "Hidden sub.", more = true),
                    ),
                ),
            ),
        )
        val part1 = Part(
            pos = "noun",
            senses = listOf(
                Sense(gloss = "Noun visible sense."),
                Sense(gloss = "Noun hidden sense.", more = true),
            ),
        )
        val page = Page(
            word = "foldtest",
            entry = Entry(
                words = listOf(Homograph(parts = listOf(part0, part1))),
                thesaurus = List(6) { Related(gloss = "Group $it", similar = listOf("word$it")) },
            ),
        )
        val reader = Reader(open = { _, _ -> }, resolve = { _, _ -> null })

        compose.setContent {
            DictioTheme {
                EntryPage(page = page, isSaved = { false }, reader = reader, padding = PaddingValues())
            }
        }

        compose.onNodeWithText("2 more meanings").assertExists()
        compose.onNodeWithText("1 more meaning").assertExists()
        compose.onNodeWithText("Hidden early sense.").assertDoesNotExist()
        compose.onNodeWithText("Hidden sub.").assertDoesNotExist()
        compose.onNodeWithText("Noun hidden sense.").assertDoesNotExist()
        compose.onNodeWithContentDescription("1, Always visible sense.").assertExists()

        compose.onNodeWithText("2 more meanings").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Hidden early sense.").assertExists()
        compose.onNodeWithText("Hidden sub.").assertExists()
        compose.onNodeWithContentDescription("2, Always visible sense.").assertExists()
        compose.onNodeWithContentDescription("b, Hidden sub.").assertExists()
        compose.onNodeWithText("Fewer meanings").assertExists()
        compose.onNodeWithText("Noun hidden sense.").assertDoesNotExist()

        compose.onNodeWithText("Fewer meanings").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Hidden early sense.").assertDoesNotExist()
        compose.onNodeWithText("Hidden sub.").assertDoesNotExist()
        compose.onNodeWithContentDescription("1, Always visible sense.").assertExists()
        compose.onNodeWithText("2 more meanings").assertExists()

        compose.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("2 more"))
        compose.onNodeWithText("2 more").assertExists()
    }
}
