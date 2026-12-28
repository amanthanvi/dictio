package com.amanthanvi.dictio

import android.content.ClipboardManager
import android.content.Intent
import android.view.KeyEvent
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.junit4.v2.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

private val targetContext get() = InstrumentationRegistry.getInstrumentation().targetContext

@RunWith(AndroidJUnit4::class)
class SelectedReaderUnitTest {
    private val lexicon = targetContext.lexicon

    @Test
    fun parseSelectionRecoveryInputGuardsWildcardsUrlsAndLongText() {
        assertEquals(
            SelectionRecoveryInput("ephemeral", listOf("ephemeral")),
            parseSelectionRecoveryInput(" “ephemeral.” "),
        )
        assertEquals(
            SelectionRecoveryInput("take of", listOf("take", "of")),
            parseSelectionRecoveryInput("  take\n  of, "),
        )
        assertNull(parseSelectionRecoveryInput("   "))
        assertNull(parseSelectionRecoveryInput("..."))
        assertNull(parseSelectionRecoveryInput("*ology"))
        assertNull(parseSelectionRecoveryInput("c?t"))
        assertNull(parseSelectionRecoveryInput("word??"))
        assertEquals("word", parseSelectionRecoveryInput("“word?”")?.cleaned)
        assertEquals("word", parseSelectionRecoveryInput("(word?!)")?.cleaned)
        assertNull(parseSelectionRecoveryInput("“www.example.com?”"))
        assertNull(parseSelectionRecoveryInput("user@host"))
        assertNull(parseSelectionRecoveryInput("path/to/file"))
        assertNull(parseSelectionRecoveryInput("12345"))
        assertNull(prepareSelection("x".repeat(1025)))
        assertNull(prepareSelection("c?t?"))
        assertEquals("take off", prepareSelection("  take\u00a0 \n off? "))
        assertNull(parseSelectionRecoveryInput("https://example.com"))
        assertNull(parseSelectionRecoveryInput("www.example.com"))
        assertNull(parseSelectionRecoveryInput("user@example.com"))
        assertNull(parseSelectionRecoveryInput("one two three four five"))
        assertNull(parseSelectionRecoveryInput("a".repeat(60)))
        assertNull(parseSelectionRecoveryInput("a".repeat(41)))
    }

    @Test
    fun resolveSelectedSuggestionsHandlesTyposPhrasesAndNonScans() {
        val typoInput = parseSelectionRecoveryInput("“acommodatoin?”")!!
        assertTrue(resolveSelectedSuggestions(lexicon, typoInput) { true }.hits.isEmpty())
        val typo = resolveSelectedSuggestions(lexicon, typoInput)
        assertEquals("Did you mean:", typo.heading)
        assertEquals("accommodation", typo.hits.first().word)
        assertTrue(typo.hits.first().gloss.isNotBlank())

        val prefixInput = parseSelectionRecoveryInput("ephem")!!
        val prefix = resolveSelectedSuggestions(lexicon, prefixInput)
        assertEquals("Closest entries:", prefix.heading)
        assertTrue(prefix.hits.any { it.word == "ephemeral" && it.gloss.isNotBlank() })

        val phraseInput = parseSelectionRecoveryInput("ephemeral moon")!!
        val phrase = resolveSelectedSuggestions(lexicon, phraseInput)
        assertEquals("Words in selection:", phrase.heading)
        assertEquals(listOf("ephemeral", "moon"), phrase.hits.map { it.word })
        assertTrue(phrase.hits.all { it.gloss.isNotBlank() })

        val spacedInput = parseSelectionRecoveryInput("take of")!!
        val spaced = resolveSelectedSuggestions(lexicon, spacedInput)
        assertTrue(spaced.hits.any { it.word == "take off" })
        assertTrue(spaced.hits.any { it.word == "take" })
        assertTrue(spaced.hits.size <= MAX_SELECTED_SUGGESTIONS)

        val gibberish = resolveSelectedSuggestions(lexicon, SelectionRecoveryInput("zxqqqq", listOf("zxqqqq")))
        assertTrue(gibberish.hits.isEmpty())

        val wildcardGuard = resolveSelectedSuggestions(lexicon, SelectionRecoveryInput("*ology", listOf("*ology")))
        assertTrue(wildcardGuard.hits.isEmpty())
    }

    @Test
    fun canSpeakEntryBlocksAmbiguousHeteronymsAndDivergentIpa() {
        assertFalse(canSpeakEntry(assertNotNullPage(lexicon.page("lead"))))
        assertFalse(canSpeakEntry(assertNotNullPage(lexicon.page("bow"))))
        assertFalse(canSpeakEntry(assertNotNullPage(lexicon.page("read"))))
        assertTrue(canSpeakEntry(assertNotNullPage(lexicon.page("serene"))))

        val part = Part(pos = "verb", senses = listOf(Sense(gloss = "A meaning.")))
        for (word in listOf("lead", "bow", "read", "Read")) {
            val page = Page(
                word = word,
                entry = Entry(
                    ipa = listOf(Pronunciation(text = "/test/")),
                    words = listOf(Homograph(parts = listOf(part))),
                ),
            )
            assertFalse(word, canSpeakEntry(page))
        }

        val divergentPart = Page(
            word = "wound",
            entry = Entry(
                words = listOf(
                    Homograph(parts = listOf(part.copy(ipa = listOf(Pronunciation(text = "/waʊnd/"))))),
                    Homograph(parts = listOf(part.copy(ipa = listOf(Pronunciation(text = "/wuːnd/"))))),
                ),
            ),
        )
        assertFalse(canSpeakEntry(divergentPart))

        val conflictingSameRegion = Page(
            word = "either",
            entry = Entry(
                ipa = listOf(Pronunciation("US", "/ˈiːðɚ/"), Pronunciation("US", "/ˈaɪðɚ/")),
                words = listOf(Homograph(parts = listOf(part))),
            ),
        )
        assertFalse(canSpeakEntry(conflictingSameRegion))

        val distinctRegions = Page(
            word = "schedule",
            entry = Entry(
                ipa = listOf(Pronunciation("US", "/ˈskɛdʒʊl/"), Pronunciation("UK", "/ˈʃɛdjuːl/")),
                words = listOf(Homograph(parts = listOf(part))),
            ),
        )
        assertTrue(canSpeakEntry(distinctRegions))
    }

    @Test
    fun selectOfflineVoicePrefersInstalledOfflineRegionalAndHigherQuality() {
        val voices = listOf(
            VoiceCandidate("net-us", "en", "US", offline = false, installed = true, quality = 500, latency = 100),
            VoiceCandidate("uninstalled-gb", "en", "GB", offline = true, installed = false, quality = 500, latency = 100),
            VoiceCandidate("fr", "fr", "FR", offline = true, installed = true, quality = 500, latency = 100),
            VoiceCandidate("us-low", "en", "US", offline = true, installed = true, quality = 200, latency = 100),
            VoiceCandidate("us-high-slow", "en", "US", offline = true, installed = true, quality = 400, latency = 400),
            VoiceCandidate("us-high-fast", "en", "US", offline = true, installed = true, quality = 400, latency = 150),
            VoiceCandidate("gb-normal", "en", "GB", offline = true, installed = true, quality = 300, latency = 200),
        )

        assertEquals(
            "us-high-fast",
            selectOfflineVoice(voices, listOf(Locale.US))?.id,
        )
        assertEquals(
            "gb-normal",
            selectOfflineVoice(voices, listOf(Locale.UK))?.id,
        )
        assertEquals(
            "gb-normal",
            selectOfflineVoice(voices, listOf(Locale.FRANCE, Locale.UK))?.id,
        )
        assertEquals(
            "gb-normal",
            selectOfflineVoice(voices, listOf(Locale.Builder().setLanguage("en").setRegion("AU").build()))?.id,
        )
        assertEquals(
            "gb-normal",
            selectOfflineVoice(voices, listOf(Locale.US), entryRegions = setOf("GB"))?.id,
        )
        assertNull(
            selectOfflineVoice(voices.filter { !it.offline || !it.installed || it.language != "en" }, listOf(Locale.US)),
        )
    }

    @Test
    fun resolveShortcutMatchesNavigationAndIgnoresRepeatsAndConflicts() {
        assertEquals(
            DictioShortcut.FOCUS_SEARCH,
            resolveShortcut(KeyEvent.KEYCODE_F, ctrl = true, meta = false, alt = false, shift = false, isDown = true, repeatCount = 0),
        )
        assertEquals(
            DictioShortcut.FOCUS_SEARCH,
            resolveShortcut(KeyEvent.KEYCODE_F, ctrl = false, meta = true, alt = false, shift = false, isDown = true, repeatCount = 0),
        )
        assertEquals(
            DictioShortcut.FOCUS_SEARCH,
            resolveShortcut(KeyEvent.KEYCODE_SEARCH, ctrl = false, meta = false, alt = false, shift = false, isDown = true, repeatCount = 0),
        )
        assertEquals(
            DictioShortcut.TOGGLE_SAVE,
            resolveShortcut(KeyEvent.KEYCODE_S, ctrl = true, meta = false, alt = false, shift = false, isDown = true, repeatCount = 0),
        )
        assertEquals(
            DictioShortcut.BACK,
            resolveShortcut(KeyEvent.KEYCODE_ESCAPE, ctrl = false, meta = false, alt = false, shift = false, isDown = true, repeatCount = 0),
        )
        assertEquals(
            DictioShortcut.BACK,
            resolveShortcut(KeyEvent.KEYCODE_DPAD_LEFT, ctrl = false, meta = false, alt = true, shift = false, isDown = true, repeatCount = 0),
        )
        assertNull(
            resolveShortcut(KeyEvent.KEYCODE_F, ctrl = true, meta = false, alt = false, shift = false, isDown = false, repeatCount = 0),
        )
        assertNull(
            resolveShortcut(KeyEvent.KEYCODE_F, ctrl = true, meta = false, alt = false, shift = false, isDown = true, repeatCount = 1),
        )
        assertNull(
            resolveShortcut(KeyEvent.KEYCODE_F, ctrl = true, meta = false, alt = false, shift = true, isDown = true, repeatCount = 0),
        )
        assertNull(
            resolveShortcut(KeyEvent.KEYCODE_F, ctrl = true, meta = false, alt = true, shift = false, isDown = true, repeatCount = 0),
        )
        assertNull(
            resolveShortcut(KeyEvent.KEYCODE_F, ctrl = false, meta = false, alt = false, shift = false, isDown = true, repeatCount = 0),
        )
    }

    @Test
    fun storageIssuePropertyClearsToNull() {
        val lib = targetContext.library
        lib.storageIssue = null
        assertNull(lib.storageIssue)
    }
}

@RunWith(AndroidJUnit4::class)
class SelectedReaderUiTest {
    @get:Rule val compose = createComposeRule()

    @Test
    fun storageIssueBannerDisplaysAndDismissClearsState() {
        var issue by mutableStateOf<String?>("Couldn't save your words right now.")
        compose.setContent {
            DictioTheme {
                issue?.let { message ->
                    StorageIssueBanner(message = message, onDismiss = { issue = null })
                }
            }
        }
        compose.onNodeWithText("Couldn't save your words right now.").assertExists()
        compose.onNodeWithText("Dismiss").performClick()
        assertNull(issue)
        compose.onNodeWithText("Couldn't save your words right now.").assertDoesNotExist()
    }

    @Test
    fun entryPageExposesCopyActionsWithoutBreakingNavigation() {
        val copied = mutableListOf<String>()
        val opened = mutableListOf<String>()
        val page = Page(
            word = "serene",
            entry = Entry(
                ipa = listOf(Pronunciation("US", "/səˈɹin/"), Pronunciation("UK", "/sɪˈɹiːn/")),
                words = listOf(
                    Homograph(
                        parts = listOf(
                            Part(
                                pos = "adjective",
                                senses = listOf(
                                    Sense(
                                        label = "literary",
                                        gloss = "Calm, peaceful, unruffled.",
                                        similar = listOf("calm", "tranquil"),
                                        opposite = listOf("anxious"),
                                    ),
                                ),
                            ),
                        ),
                    ),
                ),
            ),
        )
        val reader = Reader(
            open = { word, _ -> opened += word },
            resolve = { word, _ -> word.lowercase(Locale.ROOT) },
            onCopied = { copied += it },
        )
        val clipboard = targetContext.getSystemService(ClipboardManager::class.java)

        compose.setContent {
            DictioTheme {
                EntryPage(page = page, isSaved = { false }, reader = reader, padding = PaddingValues())
            }
        }

        val ipaActions = compose.onNodeWithText("/səˈɹin/", substring = true)
            .fetchSemanticsNode().config.getOrNull(SemanticsActions.CustomActions).orEmpty()
        val copyIpa = ipaActions.firstOrNull { it.label == "Copy pronunciation" }
        assertNotNull(copyIpa)
        var ok = false
        compose.runOnUiThread { ok = copyIpa!!.action() }
        assertTrue(ok)
        assertEquals("US /səˈɹin/, UK /sɪˈɹiːn/", clipboard.primaryClip?.getItemAt(0)?.text?.toString())

        val glossNode = compose.onNodeWithText("Calm, peaceful, unruffled.", substring = true)
        val glossActions = glossNode.fetchSemanticsNode().config.getOrNull(SemanticsActions.CustomActions).orEmpty()
        assertEquals("Copy meaning", glossActions.first().label)
        compose.runOnUiThread { ok = glossActions.first().action() }
        assertTrue(ok)
        assertEquals("(literary) Calm, peaceful, unruffled.", clipboard.primaryClip?.getItemAt(0)?.text?.toString())

        // Word-lookup accessibility action in the same gloss still opens its inline definition.
        val lookUpPeaceful = glossActions.firstOrNull { it.label == "Look up peaceful" }
        assertNotNull(lookUpPeaceful)
        compose.runOnUiThread { ok = lookUpPeaceful!!.action() }
        assertTrue(ok)
        compose.onNodeWithContentDescription("Open peaceful").assertExists()

        val similarActions = compose.onNodeWithText("Similar")
            .fetchSemanticsNode().config.getOrNull(SemanticsActions.CustomActions).orEmpty()
        val copySimilar = similarActions.firstOrNull { it.label == "Copy synonyms" }
        assertNotNull(copySimilar)
        compose.runOnUiThread { ok = copySimilar!!.action() }
        assertTrue(ok)
        assertEquals("calm, tranquil", clipboard.primaryClip?.getItemAt(0)?.text?.toString())

        val oppositeActions = compose.onNodeWithText("Opposite")
            .fetchSemanticsNode().config.getOrNull(SemanticsActions.CustomActions).orEmpty()
        val copyOpposite = oppositeActions.firstOrNull { it.label == "Copy opposites" }
        assertNotNull(copyOpposite)
        compose.runOnUiThread { ok = copyOpposite!!.action() }
        assertTrue(ok)
        assertEquals("anxious", clipboard.primaryClip?.getItemAt(0)?.text?.toString())

        val longPress = compose.onNodeWithContentDescription("Similar: calm")
            .fetchSemanticsNode().config[SemanticsActions.OnLongClick]
        assertEquals("Copy calm", longPress.label)
        compose.runOnUiThread { ok = longPress.action!!.invoke() }
        assertTrue(ok)
        assertEquals("calm", clipboard.primaryClip?.getItemAt(0)?.text?.toString())
        assertTrue(opened.isEmpty())

        // Tapping an individual synonym still navigates cleanly.
        compose.onNodeWithContentDescription("Similar: calm").performClick()
        assertEquals(listOf("calm"), opened)
        assertEquals(listOf("pronunciation", "meaning", "synonyms", "opposites"), copied)
    }
}

private fun assertNotNullPage(page: Page?): Page {
    assertNotNull(page)
    return page!!
}

@RunWith(AndroidJUnit4::class)
class SelectedLookupFlowTest {
    @get:Rule val app = createEmptyComposeRule()

    @Test
    fun unmatchedWordOffersSpellingHelpWithoutRecording() {
        val library = targetContext.library
        val before = app.runOnIdle { library.recent.toList() }
        val intent = Intent(targetContext, LookupActivity::class.java)
            .setAction(Intent.ACTION_SEND)
            .setType("text/plain")
            .putExtra(Intent.EXTRA_TEXT, "“zzzzqqqq?”")
        ActivityScenario.launch<LookupActivity>(intent).use {
            app.waitUntil(5_000) {
                app.onAllNodesWithText("No entry for “zzzzqqqq”").fetchSemanticsNodes().isNotEmpty()
            }
            app.onNodeWithText("Check the spelling or select a different word.").assertExists()
            app.runOnIdle { assertEquals(before, library.recent) }
        }
    }

    @Test
    fun failedSelectionSuggestsWithoutRecordingAndOpensOnDeliberateTap() {
        val library = targetContext.library
        app.runOnIdle {
            library.keepRecent(true)
            library.removeRecent("acommodatoin")
            library.removeRecent("accommodation")
        }
        val intent = Intent(targetContext, LookupActivity::class.java)
            .setAction(Intent.ACTION_PROCESS_TEXT)
            .setType("text/plain")
            .putExtra(Intent.EXTRA_PROCESS_TEXT, "“acommodatoin?”")
        ActivityScenario.launch<LookupActivity>(intent).use {
            app.waitUntil(5_000) {
                app.onAllNodes(hasText("accommodation", substring = true) and hasClickAction())
                    .fetchSemanticsNodes().isNotEmpty()
            }
            app.onNodeWithText("No entry for “acommodatoin”").assertExists()
            assertFalse("acommodatoin" in library.recent)
            assertFalse("accommodation" in library.recent)

            app.onAllNodes(hasText("accommodation", substring = true) and hasClickAction())
                .onFirst()
                .performClick()
            app.waitUntil(5_000) {
                app.onAllNodesWithContentDescription("Close").fetchSemanticsNodes().isNotEmpty()
            }
            app.onAllNodesWithText("accommodation").onFirst().assertExists()
            assertFalse("acommodatoin" in library.recent)
            assertTrue("accommodation" in library.recent)
        }
    }

    @Test
    fun quotedQuestionOpensExactlyOnceThroughSendAndSurvivesRecreation() {
        val library = targetContext.library
        app.runOnIdle {
            library.keepRecent(true)
            library.removeRecent("serene")
        }
        val intent = Intent(targetContext, LookupActivity::class.java)
            .setAction(Intent.ACTION_SEND)
            .setType("text/plain")
            .putExtra(Intent.EXTRA_TEXT, "“serene?”")
        ActivityScenario.launch<LookupActivity>(intent).use { scenario ->
            repeat(2) { step ->
                app.waitUntil(5_000) {
                    app.onAllNodesWithContentDescription("Close").fetchSemanticsNodes().isNotEmpty()
                }
                app.onAllNodesWithText("serene").onFirst().assertExists()
                app.runOnIdle { assertEquals("serene", library.recent.firstOrNull()) }
                if (step == 0) scenario.recreate()
            }
        }
    }

    @Test
    fun deliberateTapRespectsPausedHistoryAndWildcardsSkipScan() {
        val library = targetContext.library
        app.runOnIdle {
            library.keepRecent(false)
            library.removeRecent("accommodation")
        }
        try {
            val typoIntent = Intent(targetContext, LookupActivity::class.java)
                .setAction(Intent.ACTION_PROCESS_TEXT)
                .setType("text/plain")
                .putExtra(Intent.EXTRA_PROCESS_TEXT, "“acommodatoin?”")
            ActivityScenario.launch<LookupActivity>(typoIntent).use {
                app.waitUntil(5_000) {
                    app.onAllNodes(hasText("accommodation", substring = true) and hasClickAction())
                        .fetchSemanticsNodes().isNotEmpty()
                }
                app.onAllNodes(hasText("accommodation", substring = true) and hasClickAction())
                    .onFirst()
                    .performClick()
                app.waitUntil(5_000) {
                    app.onAllNodesWithContentDescription("Close").fetchSemanticsNodes().isNotEmpty()
                }
                assertFalse("accommodation" in library.recent)
            }

            val wildcardIntent = Intent(targetContext, LookupActivity::class.java)
                .setAction(Intent.ACTION_SEND)
                .setType("text/plain")
                .putExtra(Intent.EXTRA_TEXT, "*ology")
            ActivityScenario.launch<LookupActivity>(wildcardIntent).use {
                app.waitUntil(5_000) {
                    app.onAllNodesWithText("Nothing to look up").fetchSemanticsNodes().isNotEmpty()
                }
                app.onNodeWithText("Select a single word or a short phrase.").assertExists()
            }
        } finally {
            app.runOnIdle { library.keepRecent(true) }
        }
    }
}

@RunWith(AndroidJUnit4::class)
class SelectedShortcutFlowTest {
    @get:Rule val app = createAndroidComposeRule<MainActivity>()

    @Test
    fun ctrlFResetsFromEntryAndCtrlSTogglesSaveAndEscapeGoesBack() {
        val library = targetContext.library
        app.runOnIdle { library.setSaved("serene", false) }
        try {
            val field = app.onNode(hasSetTextAction())
            field.performTextInput("serene")
            field.performImeAction()
            app.waitUntil(5_000) { app.onAllNodesWithContentDescription("Back").fetchSemanticsNodes().isNotEmpty() }

            app.runOnUiThread {
                assertTrue(
                    app.activity.window.callback.dispatchKeyEvent(
                        KeyEvent(0L, 0L, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_S, 0, KeyEvent.META_CTRL_ON),
                    ),
                )
            }
            app.waitForIdle()
            assertTrue("serene" in library.saved)

            app.runOnUiThread {
                assertTrue(
                    app.activity.window.callback.dispatchKeyEvent(
                        KeyEvent(0L, 0L, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ESCAPE, 0, 0),
                    ),
                )
            }
            app.waitForIdle()
            app.onNode(hasSetTextAction()).assertTextContains("serene")

            app.onNode(hasSetTextAction()).performImeAction()
            app.waitUntil(5_000) { app.onAllNodesWithContentDescription("Back").fetchSemanticsNodes().isNotEmpty() }

            app.runOnUiThread {
                assertTrue(
                    app.activity.window.callback.dispatchKeyEvent(
                        KeyEvent(0L, 0L, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_F, 0, KeyEvent.META_CTRL_ON),
                    ),
                )
            }
            app.waitForIdle()
            app.onNode(hasSetTextAction()).assertIsFocused()
            app.onNodeWithText("Look up a word").assertExists()
        } finally {
            app.runOnIdle { library.setSaved("serene", false) }
        }
    }
}
