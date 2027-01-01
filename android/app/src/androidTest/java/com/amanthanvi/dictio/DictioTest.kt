package com.amanthanvi.dictio

import android.Manifest
import android.app.Application
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.PackageManager
import android.view.KeyEvent
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.click
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.junit4.v2.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.AndroidJUnitRunner
import java.io.File
import java.nio.file.Files
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

private val context get() = InstrumentationRegistry.getInstrumentation().targetContext

/** Start the app with a fresh library before its first background read. */
class DictioTestRunner : AndroidJUnitRunner() {
    override fun newApplication(cl: ClassLoader, className: String, context: Context): Application {
        val folder = Files.createTempDirectory(context.cacheDir.toPath(), "dictio-test-").toFile()
        val isolated = object : ContextWrapper(context) {
            override fun getFilesDir() = folder
        }
        return super.newApplication(cl, className, isolated).also {
            check(it.filesDir == folder && it.filesDir != context.filesDir)
        }
    }
}

/** Runs against the real dictionary that ships in the app. */
@RunWith(AndroidJUnit4::class)
class LexiconTest {
    private val lexicon = context.lexicon

    @Test fun firstSuggestion() {
        for ((typed, word) in listOf("ephem" to "ephemeral", "take of" to "take off", "Polish" to "Polish", "polish" to "polish")) {
            assertEquals(word, lexicon.suggest(typed).hits.first().word)
        }
    }

    @Test fun onlyTheAnswerIncludesASharedPronunciation() {
        val hits = lexicon.suggest("seren").hits
        val pronunciation = lexicon.page("serene")!!.entry.ipa.first()
        assertEquals(pronunciation.region + " " + pronunciation.text, hits.first().ipa)
        assertTrue(hits.drop(1).all { it.ipa == null })
        assertNull(lexicon.suggest("lead").hits.first().ipa)
        assertNull(lexicon.suggest("went").hits.first().ipa)
        assertNull(lexicon.rows(listOf("serene")).first().ipa)
    }

    @Test fun misspellingsAreGuessed() {
        val found = lexicon.suggest("acommodatoin")
        assertTrue(found.guess)
        assertEquals("accommodation", found.hits.first().word)
    }

    @Test fun formsOpenTheirBaseWord() {
        for ((form, base) in listOf("went" to "go", "mice" to "mouse", "colour" to "color", "took off" to "take off")) {
            val page = lexicon.page(form)!!
            assertEquals(base, page.word)
            assertEquals(form, page.via!!.word)
        }
    }

    @Test fun focusedRedirectUsesItsSourceSpellingToReopenTheSearchMeaning() {
        val hit = lexicon.suggest("résumé", 1).hits.single()
        val focused = lexicon.page("résumé")!!
        val via = focused.via!!
        val first = focused.entry.words.first().parts.first()
        assertEquals("resume", focused.word)
        assertEquals("résumé", focused.libraryWord)
        assertTrue(via.focused)
        assertEquals(listOf("resume", "alternative spelling of resume"), via.see.first())
        assertEquals("noun", first.pos)
        assertTrue(first.senses.first().gloss.contains("employment experiences and qualifications"))
        assertEquals(focused.libraryWord, hit.word)
        assertTrue(hit.gloss.endsWith(first.senses.first().gloss))

        val direct = lexicon.page("resume")!!
        assertEquals("resume", direct.libraryWord)
        assertEquals("verb", direct.entry.words.first().parts.first().pos)
        val ordinary = lexicon.page("went")!!
        assertFalse(ordinary.via!!.focused)
        assertEquals("go", ordinary.libraryWord)
    }

    @Test fun textBeyondAsciiSurvivesTheBridge() {
        assertEquals("café", lexicon.page("café")!!.word)
        assertTrue(lexicon.page("café")!!.entry.ipa.first().text.contains("æ"))
        lexicon.suggest("🙂")
        lexicon.suggest("\u0000")
    }

    @Test fun selectedTextResolves() {
        for (word in listOf("Set", "Us", "Running", "This", "Good")) assertEquals(word.lowercase(), lexicon.resolve(word, true))
        for (word in listOf("I", "Paris", "China", "NASA")) assertEquals(word, lexicon.resolve(word, true))
        for (word in listOf("it's", "one's", "McDonald's")) assertEquals(word, lexicon.resolve(word, true))
        assertEquals("dog", lexicon.resolve("dog's", true))
        assertEquals("ephemeral", lexicon.resolve("“ephemeral,”", true))
        assertNull(lexicon.resolve("https://example.com", true))
    }

    @Test fun theAppCannotUseTheNetwork() {
        val info = context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS)
        assertFalse(Manifest.permission.INTERNET in info.requestedPermissions.orEmpty())
    }

    @Test fun exportPreservesQuotesAccentsAndTheirMeanings() {
        val words = listOf("ephemeral", "no such \"word\"", "résumé", "resume")
        val csv = savedWordsCsv(words, lexicon)
        assertTrue(csv.startsWith("word,part of speech,meaning,source\r\n\"ephemeral\",\"adjective\","))
        assertTrue("\"no such \"\"word\"\"\",\"\",\"\"," in csv)
        assertTrue("\"résumé\",\"alternative spelling of resume\",\"(chiefly Canada, US, Australia) A summary" in csv)
        assertTrue("\"resume\",\"verb\",\"To start (something) again" in csv)
        val parsed = parseWordImport(csv.encodeToByteArray(), mimeType = "text/csv", displayName = "saved.csv")
        assertEquals(words, (parsed as ImportParseResult.Success).words)
    }
}

@RunWith(AndroidJUnit4::class)
class LibraryTest {
    private val folder = File(context.cacheDir, UUID.randomUUID().toString()).apply { mkdirs() }

    @Test fun savedWordsPersistNewestFirst() {
        Library(folder).run {
            setSaved("run", true)
            setSaved("Polish", true)
            setSaved("run", true)
        }
        assertEquals(listOf("run", "Polish"), Library(folder).saved)
    }

    @Test fun pausingStopsRecordingAndClearingKeepsSavedWords() {
        Library(folder).run {
            setSaved("cat", true)
            record("dog")
            keepRecent(false)
            record("bird")
            assertEquals(listOf("dog"), recent)
            clearRecent()
        }
        val reopened = Library(folder)
        assertEquals(emptyList<String>(), reopened.recent)
        assertEquals(listOf("cat"), reopened.saved)
        assertFalse(reopened.recordsRecent)
    }
}

@RunWith(AndroidJUnit4::class)
class FlowTest {
    @get:Rule val app = createAndroidComposeRule<MainActivity>()

    @Test fun clearOnlyErasesRecentAndExamplesStartASearch() {
        app.runOnIdle {
            context.library.keepRecent(true)
            context.library.setSaved("serene", true)
            context.library.record("serene")
        }
        app.onNodeWithContentDescription("Clear recent words").performClick()
        app.onNodeWithText("Cancel").performClick()
        assertTrue("serene" in context.library.recent)
        app.onNodeWithContentDescription("Clear recent words").performClick()
        app.onNodeWithText("Clear history").performClick()
        app.onNodeWithContentDescription("Clear recent words").assertDoesNotExist()
        assertTrue(context.library.recent.isEmpty())
        app.onNodeWithText("Saved").performClick()
        app.onNodeWithText("serene").assertExists()
        app.onNodeWithText("Recent").performClick()
        app.onNodeWithText("*ology").assertExists()
        app.onNodeWithText("Search patterns").performClick()
        app.onNodeWithText("*ology").assertDoesNotExist()
        app.onNode(hasSetTextAction()).performTextInput("zzzzqqqq")
        app.waitUntil(5_000) { app.onAllNodesWithText("*ology").fetchSemanticsNodes().isNotEmpty() }
        app.onNodeWithText("*ology").performClick()
        app.onNode(hasSetTextAction()).assertTextContains("*ology").assertIsFocused()
        app.waitUntil(5_000) { app.onAllNodesWithText("technology").fetchSemanticsNodes().isNotEmpty() }
    }

    @Test fun removingFromSavedCanBeUndoneWithoutOpeningTheWord() {
        val library = context.library
        app.runOnIdle {
            library.setSaved("chrysalis", true)
            library.setSaved("moth", true)
        }
        try {
            app.onNodeWithText("Saved").performClick()
            app.onNodeWithContentDescription("Remove chrysalis").performClick()
            app.onNodeWithText("Undo").performClick()
            app.onNodeWithText("chrysalis").assertExists()
            app.onNodeWithContentDescription("Remove chrysalis").assertExists()
            app.runOnIdle { assertEquals(listOf("moth", "chrysalis"), library.saved.take(2)) }
            app.onNodeWithText("chrysalis").performTouchInput { longClick() }
            app.onNodeWithText("Remove highlight").performClick()
            app.onNodeWithText("Undo").performClick()
            app.runOnIdle { assertEquals(listOf("moth", "chrysalis"), library.saved.take(2)) }
        } finally {
            app.runOnIdle {
                library.setSaved("chrysalis", false)
                library.setSaved("moth", false)
            }
        }
    }

    @Test fun historyControlsStayUnderPrivacy() {
        app.onNodeWithContentDescription("About Dictio").performClick()
        app.onNodeWithText("Keep recent words").assertDoesNotExist()
        app.onNodeWithText("Privacy & history").performClick()
        app.onNodeWithText("Privacy policy").assertExists()
        app.onNodeWithText("Keep recent words").performClick()
        assertFalse(context.library.recordsRecent)
        app.onNodeWithText("Keep recent words").performClick()
        assertTrue(context.library.recordsRecent)
    }

    @Test fun pausedHistoryKeepsPatternExamplesAvailable() {
        val library = context.library
        val recording = library.recordsRecent
        app.runOnIdle {
            library.keepRecent(false)
            library.clearRecent()
        }
        try {
            app.onNodeWithText("Recent words are paused.").assertExists()
            app.onNodeWithText("cr?ss").performClick()
            app.onNode(hasSetTextAction()).assertTextContains("cr?ss")
            app.onNodeWithContentDescription("Clear").performClick()
            app.onNodeWithText("Recent words are paused.").assertExists()
            app.onNodeWithContentDescription("Clear recent words").assertDoesNotExist()
            assertTrue(library.recent.isEmpty())
        } finally {
            app.runOnIdle { library.keepRecent(recording) }
        }
    }

    @Test fun saveTheFirstAnswerWithoutLeavingSearch() {
        context.library.setSaved("serenity", false)
        val field = app.onNode(hasSetTextAction())
        field.performTextInput("serenity")
        app.waitUntil(5_000) { app.onAllNodesWithText("serenity").fetchSemanticsNodes().isNotEmpty() }
        app.onNodeWithContentDescription("Highlight and save serenity").assertIsOff().performClick()
        assertTrue("serenity" in context.library.saved)
        field.assertIsFocused().assertTextContains("serenity")
        app.onNodeWithContentDescription("Remove highlight from serenity").assertIsOn().performClick()
        app.onNodeWithContentDescription("Highlight and save serenity").assertIsOff()
        assertFalse("serenity" in context.library.saved)
    }

    @Test fun focusedRedirectSavesAndReopensFromBothShelves() {
        val library = context.library
        app.waitUntil(5_000) { library.ready }
        val words = listOf("résumé", "resume")
        val savedBefore = app.runOnIdle { words.associateWith(library::isSaved) }
        val recentBefore = app.runOnIdle { library.recent.toList() }
        val recording = app.runOnIdle { library.recordsRecent }
        val field = app.onNode(hasSetTextAction())
        val search = app.onNodeWithContentDescription("New search")
        val save = app.onNodeWithContentDescription("Highlight and save résumé")
        val remove = app.onNodeWithContentDescription("Remove highlight from résumé")
        val relation = "résumé: alternative spelling of resume"
        fun assertFocusedReader() {
            app.waitUntil(5_000) { app.onAllNodesWithText(relation).fetchSemanticsNodes().isNotEmpty() }
            app.onNodeWithText("resume").assertExists()
            app.onNode(hasScrollToNodeAction())
                .performScrollToNode(hasText("employment experiences and qualifications", substring = true))
        }

        try {
            app.runOnIdle {
                library.keepRecent(true)
                words.forEach { library.setSaved(it, false) }
            }
            field.performTextInput("résumé")
            app.waitUntil(5_000) {
                app.onAllNodesWithContentDescription("Highlight and save résumé").fetchSemanticsNodes().isNotEmpty()
            }
            save.assertIsOff().performClick()
            field.assertIsFocused().assertTextContains("résumé")
            app.runOnIdle {
                assertEquals(listOf("résumé"), library.saved.filter { it in words })
                assertEquals(recentBefore, library.recent)
            }
            field.performImeAction()
            assertFocusedReader()
            remove.assertIsOn()
            app.runOnIdle { assertEquals("résumé", library.recent.first()) }

            app.runOnUiThread {
                assertTrue(
                    app.activity.window.callback.dispatchKeyEvent(
                        KeyEvent(0L, 0L, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_S, 0, KeyEvent.META_CTRL_ON),
                    ),
                )
            }
            save.assertIsOff().performClick()
            app.runOnIdle { assertEquals(listOf("résumé"), library.saved.filter { it in words }) }
            val nearby = hasContentDescription("Current word, resume")
            app.onNode(hasScrollToNodeAction()).performScrollToNode(nearby)
            assertEquals("Saved", app.onNode(nearby).fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))

            for (shelf in listOf("Recent", "Saved")) {
                search.performClick()
                app.onNodeWithText(shelf).performClick()
                app.onNode(hasText("résumé") and hasClickAction()).performClick()
                assertFocusedReader()
                remove.assertIsOn()
            }

            search.performClick()
            field.performTextInput("resume")
            field.performImeAction()
            app.waitUntil(5_000) {
                app.onAllNodesWithContentDescription("Highlight and save").fetchSemanticsNodes().isNotEmpty()
            }
            app.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("To start (something) again", substring = true))
            app.onNodeWithContentDescription("Highlight and save").assertIsOff().performClick()
            app.runOnIdle {
                assertEquals(listOf("resume", "résumé"), library.saved.filter { it in words })
                assertEquals(listOf("resume", "résumé"), library.recent.take(2))
            }
        } finally {
            app.runOnIdle {
                savedBefore.forEach { (word, saved) ->
                    if (library.isSaved(word) != saved) library.setSaved(word, saved)
                }
                words.filterNot { it in recentBefore }.forEach(library::removeRecent)
                library.keepRecent(recording)
            }
        }
    }

    @Test fun lookingUpTheCurrentWordKeepsTheExistingPreviewAndExplainsWhy() {
        val field = app.onNode(hasSetTextAction())
        field.performTextInput("serene")
        field.performImeAction()
        val example = "She looked at her students with joviality and a serene mentality."
        app.waitUntil(5_000) { app.onAllNodesWithText(example).fetchSemanticsNodes().isNotEmpty() }
        app.onNodeWithText("Calm, peaceful, unruffled.").performTouchInput { click(Offset(width * 0.08f, center.y)) }
        val actions = app.onNodeWithText(example).fetchSemanticsNode().config[SemanticsActions.CustomActions]
        app.runOnIdle { assertTrue(actions.single { it.label == "Look up serene" }.action()) }
        app.onNodeWithText("“serene” is already open").assertExists()
        app.onNodeWithContentDescription("Open calm").assertExists()
    }

    @Test fun inlineDefinitionFoldsAndSurvivesNavigation() {
        app.onNode(hasSetTextAction()).performTextInput("serene")
        app.onNode(hasSetTextAction()).performImeAction()
        val text = "Calm, peaceful, unruffled."
        app.waitUntil(5_000) { app.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }
        app.waitForIdle()
        fun tapCalm() = app.onNodeWithText(text).performTouchInput { click(Offset(width * 0.08f, height / 2f)) }
        tapCalm()
        val open = app.onNodeWithContentDescription("Open calm")
        val collapse = app.onNodeWithContentDescription("Collapse definition")
        collapse.performClick()
        open.assertExists()
        app.activityRule.scenario.recreate()
        app.onNodeWithContentDescription("Expand definition").performClick()
        open.performClick()
        app.waitForIdle()
        app.onNodeWithContentDescription("Back").performClick()
        app.waitForIdle()
        collapse.assertExists()
        tapCalm()
        open.assertDoesNotExist()
    }

    @Test fun typeOpenSaveAndSearchAgain() {
        context.library.setSaved("serendipity", false)
        val field = app.onNode(hasSetTextAction())
        field.assertIsFocused()
        field.performTextInput("serendip")
        app.waitUntil(5_000) { app.onAllNodesWithText("serendipity").fetchSemanticsNodes().isNotEmpty() }
        app.onAllNodesWithText("serendipity").onFirst().performClick()

        app.onNodeWithContentDescription("Highlight and save").performClick()
        app.onNodeWithContentDescription("Remove highlight").assertIsOn()
        assertTrue("serendipity" in context.library.saved)

        app.onNodeWithContentDescription("New search").performClick()
        app.onNode(hasSetTextAction()).assertIsFocused()
        app.onNodeWithText("Look up a word").assertExists()
        app.onNodeWithText("Saved").performClick()
        app.onNodeWithText("serendipity").assertExists()
    }

    @Test fun recreatingTheScreenKeepsTheReadersPlace() {
        app.onNode(hasSetTextAction()).performTextInput("bank")
        app.waitUntil(5_000) { app.onAllNodesWithText("banking").fetchSemanticsNodes().isNotEmpty() }
        app.onNodeWithText("banking").performClick()
        app.onNodeWithContentDescription("Back").assertExists()

        app.activityRule.scenario.recreate()
        app.onNodeWithContentDescription("Back").performClick()
        app.onNode(hasSetTextAction()).assertTextContains("bank")
    }

    @Test fun theSameWordCanBeOpenTwice() {
        fun follow(word: String) {
            app.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("From the Wiktionary", substring = true))
            app.waitForIdle()
            app.onAllNodes(hasText(word) and hasClickAction()).onLast().performClick()
            app.waitForIdle()
        }
        app.onNode(hasSetTextAction()).performTextInput("banker")
        app.onNode(hasSetTextAction()).performImeAction()
        app.waitUntil(5_000) { app.onAllNodesWithText("bankers", substring = true).fetchSemanticsNodes().isNotEmpty() }
        follow("banking")
        follow("banker")
        repeat(3) { app.onNodeWithContentDescription("Back").performClick(); app.waitForIdle() }
        app.onNode(hasSetTextAction()).assertTextContains("banker")
    }

    @Test fun submitLeadingWildcardOpensTheBestMatch() {
        val field = app.onNode(hasSetTextAction())
        field.performTextInput("*ology")
        field.performImeAction()
        app.waitUntil(5_000) { app.onAllNodesWithText("technology").fetchSemanticsNodes().isNotEmpty() }
        app.onNodeWithContentDescription("Back").assertExists()
        app.onNodeWithText("technology").assertExists()
    }

    @Test fun theSearchKeyOpensWhatWasTyped() {
        val field = app.onNode(hasSetTextAction())
        // No wait in between, so the list is still showing the previous results.
        field.performTextInput("bank")
        field.performImeAction()
        app.waitUntil(5_000) { app.onAllNodesWithText("banks", substring = true).fetchSemanticsNodes().isNotEmpty() }
    }
}

@RunWith(AndroidJUnit4::class)
class LookupTest {
    @get:Rule val app = createEmptyComposeRule()

    private fun look(action: String, extra: String, text: String, check: () -> Unit) {
        val intent = Intent(context, LookupActivity::class.java).setAction(action).setType("text/plain").putExtra(extra, text)
        ActivityScenario.launch<LookupActivity>(intent).use { check() }
    }

    private fun waitFor(text: String) =
        app.waitUntil(5_000) { app.onAllNodes(hasText(text, substring = true)).fetchSemanticsNodes().isNotEmpty() }

    @Test fun selectedText() = look(Intent.ACTION_PROCESS_TEXT, Intent.EXTRA_PROCESS_TEXT, "went") { waitFor("simple past of go") }

    @Test fun selectedFocusedRedirectCanBeSavedWhileRecentIsPaused() {
        val library = context.library
        app.waitUntil(5_000) { library.ready }
        val recording = app.runOnIdle { library.recordsRecent }
        val saved = app.runOnIdle { library.isSaved("résumé") }
        val baseSaved = app.runOnIdle { library.isSaved("resume") }
        val recent = app.runOnIdle { library.recent.toList() }
        try {
            app.runOnIdle {
                library.keepRecent(false)
                library.setSaved("résumé", false)
            }
            look(Intent.ACTION_PROCESS_TEXT, Intent.EXTRA_PROCESS_TEXT, "résumé") {
                waitFor("résumé: alternative spelling of resume")
                app.onNodeWithText("resume").assertExists()
                app.onNodeWithContentDescription("Highlight and save résumé").assertIsOff().performClick()
                app.onNodeWithContentDescription("Remove highlight from résumé").assertIsOn()
                app.runOnIdle {
                    assertTrue(library.isSaved("résumé"))
                    assertEquals(baseSaved, library.isSaved("resume"))
                    assertEquals(recent, library.recent)
                }
            }
        } finally {
            app.runOnIdle {
                if (library.isSaved("résumé") != saved) library.setSaved("résumé", saved)
                library.keepRecent(recording)
            }
        }
    }

    @Test fun turningThePhoneKeepsTheWord() {
        val intent = Intent(context, LookupActivity::class.java).setAction(Intent.ACTION_PROCESS_TEXT)
            .setType("text/plain").putExtra(Intent.EXTRA_PROCESS_TEXT, "ephemeral")
        ActivityScenario.launch<LookupActivity>(intent).use { sheet ->
            waitFor("Lasting for a short period")
            app.onAllNodesWithText("transitory").onFirst().performClick()
            app.waitUntil(5_000) { app.onAllNodesWithText("transitory").fetchSemanticsNodes().isNotEmpty() }
            app.onNodeWithContentDescription("Back").assertExists()
            sheet.recreate()
            app.onNodeWithContentDescription("Back").assertExists()
        }
    }

    @Test fun sharedText() = look(Intent.ACTION_SEND, Intent.EXTRA_TEXT, " “ephemeral.” ") { waitFor("Lasting for a short period") }

    @Test fun textThatIsNotAWord() =
        look(Intent.ACTION_SEND, Intent.EXTRA_TEXT, "https://example.com/a/very/long/path?with=things") { waitFor("Select a single word") }
}
