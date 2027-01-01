package com.amanthanvi.dictio

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class InteractionPerformanceTest {
    @get:Rule val compose = createComposeRule()

    private val targetContext get() = InstrumentationRegistry.getInstrumentation().targetContext

    @Test
    fun libraryRapidMutationsCoalesceAndPersistInOrder() {
        val folder = File(targetContext.cacheDir, "lib-${UUID.randomUUID()}").apply { mkdirs() }
        val lib = Library(folder)
        repeat(40) { i ->
            lib.setSaved("word$i", true)
            lib.record("recent$i")
        }
        lib.setSaved("word0", true)
        lib.setSaved("word1", false)
        lib.setSaved("missing", false)
        lib.removeRecent("recent1")
        lib.removeRecent("missing")

        assertTrue(lib.isSaved("word0"))
        assertFalse(lib.isSaved("word1"))
        assertEquals("word0", lib.saved.first())
        assertEquals(39, lib.saved.size)
        assertEquals("recent39", lib.recent.first())
        assertFalse("recent1" in lib.recent)

        val reopened = Library(folder)
        assertEquals(lib.saved, reopened.saved)
        assertEquals(lib.recent, reopened.recent)
        assertTrue(reopened.isSaved("word0"))
        assertFalse(reopened.isSaved("word1"))
        reopened.record("before clear")
        reopened.clearRecent()
        reopened.record("after clear")
        reopened.keepRecent(false)
        reopened.record("private")
        val paused = Library(folder)
        assertEquals(listOf("after clear"), paused.recent)
        assertFalse(paused.recordsRecent)
        assertEquals(lib.saved, paused.saved)
    }

    @Test
    fun longEntryRendersSensesLazilyAndPreservesSubSenseNumbering() {
        val senses = List(120) { i ->
            Sense(
                gloss = "Meaning number $i for testing lazy rendering.",
                examples = listOf("Example sentence for sense $i."),
                sub = if (i == 0) {
                    listOf(
                        Sense(gloss = "First sub-sense of zero."),
                        Sense(gloss = "Second sub-sense of zero."),
                    )
                } else {
                    emptyList()
                },
                more = i >= 4,
            )
        }
        val page = Page(
            word = "take",
            entry = Entry(words = listOf(Homograph(parts = listOf(Part(pos = "verb", senses = senses))))),
        )
        var saved by mutableStateOf(false)
        val reader = Reader(open = { _, _ -> }, resolve = { _, _ -> null })

        compose.setContent {
            DictioTheme {
                EntryPage(page = page, isSaved = { saved }, reader = reader, padding = PaddingValues())
            }
        }

        compose.onNodeWithText("Meaning number 0 for testing lazy rendering.").assertExists()
        compose.onNodeWithText("First sub-sense of zero.").assertExists()
        compose.onNodeWithContentDescription("a, First sub-sense of zero.").assertExists()
        compose.onNodeWithContentDescription("b, Second sub-sense of zero.").assertExists()
        compose.onNodeWithText("116 more meanings").assertExists()

        // Expanding 116 senses must NOT eagerly compose the tail of the list off-screen.
        compose.onNodeWithText("116 more meanings").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Meaning number 4 for testing lazy rendering.").assertExists()
        assertTrue(
            compose.onAllNodesWithText("Meaning number 119 for testing lazy rendering.")
                .fetchSemanticsNodes().isEmpty(),
        )

        // Toggling save updates state without disturbing the rendered senses.
        compose.runOnUiThread { saved = true }
        compose.waitForIdle()
        compose.onNodeWithText("Meaning number 0 for testing lazy rendering.").assertExists()
    }

    @Test
    fun inlinePreviewChangesPreserveTheParentComposition() {
        val preview = InlinePreview(mutableStateOf(null))
        val reader = Reader(open = { _, _ -> }, resolve = { _, _ -> null })
        var otherScopeCompositions = 0

        compose.setContent {
            DictioTheme {
                Column {
                    DefinitionText("0.0.0", preview, reader, "Calm, peaceful, unruffled.")
                    DefinitionText("0.0.1", preview, reader, "Clear and untroubled.")
                    SideEffect { otherScopeCompositions++ }
                }
            }
        }
        compose.waitForIdle()
        val baseline = otherScopeCompositions

        compose.runOnUiThread {
            preview.value = InlineDefinition("0.0.0", 0, "calm")
        }
        compose.onNodeWithContentDescription("Collapse definition").assertExists()
        compose.runOnUiThread {
            preview.value = InlineDefinition("0.0.0", 0, "calm", collapsed = true)
        }
        compose.onNodeWithContentDescription("Expand definition").assertExists()
        compose.runOnUiThread {
            preview.value = null
        }
        compose.onNodeWithContentDescription("Open calm").assertDoesNotExist()

        assertEquals(baseline, otherScopeCompositions)
    }
}
