package com.amanthanvi.dictio

import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.StringWriter
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LibraryTransferTests {
    @get:Rule val compose = createComposeRule()

    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext
    private val lexicon get() = context.lexicon

    private fun tempFolder(prefix: String = "lib-transfer"): File =
        File(context.cacheDir, "$prefix-${UUID.randomUUID()}").apply { mkdirs() }

    @Test
    fun parsesDictioCsvWithBomMultilineEscapedQuotesAndPreservesOrder() {
        val csv = "\uFEFFword,part of speech,meaning,source\r\n" +
            "\"Polish\",\"adjective, noun\",\"Line one\r\n\"\"quoted\"\" line two\",\"https://en.wiktionary.org/wiki/Polish#English (CC BY-SA 4.0)\"\r\n" +
            "\"polish\",\"verb\",\"To make \"\"shiny\"\".\",\"https://en.wiktionary.org/wiki/polish#English (CC BY-SA 4.0)\"\r\n" +
            "\"take off\",\"verb\",\"Depart.\nLeave the ground.\",\"https://en.wiktionary.org/wiki/take_off#English (CC BY-SA 4.0)\"\r\n" +
            "\"no such \"\"word\"\"\",\"\",\"\",\"https://en.wiktionary.org/wiki/no_such_%22word%22#English (CC BY-SA 4.0)\"\r\n"

        val parsed = parseWordImport(csv.encodeToByteArray(), mimeType = "text/csv", displayName = "export.csv")
        assertTrue(parsed is ImportParseResult.Success)
        val ok = parsed as ImportParseResult.Success
        assertEquals(ImportFormat.DictioCsv, ok.format)
        assertEquals(listOf("Polish", "polish", "take off", "no such \"word\""), ok.words)
    }

    @Test
    fun parsesPlainTextWithBomPhrasesSpellingAndMixedLineEndings() {
        val text = "\uFEFF\r\n  Polish  \r\npolish\ntake off\rcafé\r\nrecieve\n\n"
        val parsed = parseWordImport(text.encodeToByteArray(), mimeType = "text/plain", displayName = "words.txt")
        assertTrue(parsed is ImportParseResult.Success)
        val ok = parsed as ImportParseResult.Success
        assertEquals(ImportFormat.PlainText, ok.format)
        assertEquals(listOf("Polish", "polish", "take off", "café", "recieve"), ok.words)
    }

    @Test
    fun malformedAndOverLimitFilesAreRejectedWithoutMutatingLibrary() {
        val folder = tempFolder("malformed")
        val lib = Library(folder)
        lib.setSaved("existing", true)
        Library.flushPendingWrites()

        val badInputs = listOf(
            Triple(byteArrayOf(0xFF.toByte(), 0xFE.toByte(), 0x80.toByte()), "text/plain", ImportFailureReason.InvalidEncoding),
            Triple("hello\u0000world".encodeToByteArray(), "text/plain", ImportFailureReason.MalformedText),
            Triple("   \r\n\t ".encodeToByteArray(), "text/plain", ImportFailureReason.Empty),
            Triple("word,part of speech,meaning,source\r\n".encodeToByteArray(), "text/csv", ImportFailureReason.Empty),
            Triple("term,definition\r\nfoo,bar\r\n".encodeToByteArray(), "text/csv", ImportFailureReason.WrongCsvHeader),
            Triple(
                "word,part of speech,meaning,source\r\n\"serene\",\"adj\",\"unclosed".encodeToByteArray(),
                "text/csv",
                ImportFailureReason.MalformedCsv,
            ),
            Triple(
                "word,part of speech,meaning,source\r\n\"serene\"junk,\"adj\",\"g\",\"s\"\r\n".encodeToByteArray(),
                "text/csv",
                ImportFailureReason.MalformedCsv,
            ),
            Triple(
                "word,part of speech,meaning,source\r\n\"serene\",\"adj\"\r\n".encodeToByteArray(),
                "text/csv",
                ImportFailureReason.MalformedCsv,
            ),
            Triple(
                "word,part of speech,meaning,source\r\n\"\",\"adj\",\"g\",\"s\"\r\n".encodeToByteArray(),
                "text/csv",
                ImportFailureReason.MalformedCsv,
            ),
            Triple(
                "word,part of speech,meaning,source\r\n\"bad\nword\",\"adj\",\"g\",\"s\"\r\n".encodeToByteArray(),
                "text/csv",
                ImportFailureReason.MalformedCsv,
            ),
        )

        for ((bytes, mime, expected) in badInputs) {
            val result = parseWordImport(ByteArrayInputStream(bytes), mimeType = mime)
            assertEquals("Expected $expected", ImportParseResult.Failure(expected), result)
        }

        // Byte-size bound check.
        assertEquals(16 * 1024 * 1024, MAX_IMPORT_BYTES)
        val overByteBound = parseWordImport(
            ByteArrayInputStream("a\n".repeat(64).encodeToByteArray()),
            maxBytes = 32,
        )
        assertEquals(ImportParseResult.Failure(ImportFailureReason.FileTooLarge), overByteBound)

        // Word-count bound check (50,001 words exceeds 50,000 limit).
        assertEquals(50_000, MAX_IMPORT_WORDS)
        val overWords = buildString(50_001 * 8) {
            for (i in 1..50_001) {
                append('w').append(i).append('\n')
            }
        }
        val overCountResult = parseWordImport(overWords.encodeToByteArray())
        assertEquals(ImportParseResult.Failure(ImportFailureReason.TooManyWords), overCountResult)

        // Library state remains untouched.
        assertEquals(listOf("existing"), lib.saved)
        assertNull(lib.storageIssue)
    }

    @Test
    fun mergeAppendsAfterExistingPreservesExactCaseDedupsAndReportsUnavailable() {
        val folder = tempFolder("merge")
        val lib = Library(folder)
        lib.setSaved("serene", true)
        lib.setSaved("Polish", true) // saved is ["Polish", "serene"]

        val incoming = listOf(
            "ephemeral",
            "Polish",             // duplicate of existing (exact case)
            "polish",             // distinct capitalization -> added
            "ephemeral",          // duplicate within file
            "__missing_edition__", // unavailable in edition -> retained and counted
            "take off",
        )
        val outcome = lib.importSavedDurable(incoming, lookupRows = lexicon::rows)
        assertTrue(outcome is SavedImportResult.Imported)
        val summary = (outcome as SavedImportResult.Imported).summary
        assertEquals(ImportSummary(added = 4, duplicates = 2, unavailable = 1), summary)
        assertEquals(
            "Added 4 words. 2 duplicates skipped, 1 unavailable in this edition.",
            formatImportSummary(summary),
        )

        val expectedOrder = listOf("Polish", "serene", "ephemeral", "polish", "__missing_edition__", "take off")
        assertEquals(expectedOrder, lib.saved)
        assertTrue(lib.isSaved("__missing_edition__"))

        val reopened = Library(folder)
        assertEquals(expectedOrder, reopened.saved)
        assertNull(reopened.storageIssue)
    }

    @Test
    fun exportAndImportRoundTripHundredWordsWithWiktionaryAttributionAndBatching() {
        val sampleWords = buildList(100) {
            add("ephemeral")
            add("Polish")
            add("polish")
            add("take off")
            add("café")
            add("no such \"word\"")
            for (i in 7..100) add("sample_word_$i")
        }

        val csv = savedWordsCsv(sampleWords, lexicon)
        assertTrue(csv.startsWith("word,part of speech,meaning,source\r\n"))
        assertTrue("https://en.wiktionary.org/wiki/ephemeral#English (CC BY-SA 4.0)" in csv)
        assertTrue("https://en.wiktionary.org/wiki/take_off#English (CC BY-SA 4.0)" in csv)
        assertTrue("\"no such \"\"word\"\"\",\"\",\"\"," in csv)

        val parsed = parseWordImport(csv.encodeToByteArray(), mimeType = "text/csv", displayName = "Dictio saved words.csv")
        assertTrue(parsed is ImportParseResult.Success)
        assertEquals(sampleWords, (parsed as ImportParseResult.Success).words)

        val folder = tempFolder("roundtrip-100")
        val lib = Library(folder)
        val outcome = lib.importSavedDurable(parsed.words, lookupRows = lexicon::rows)
        assertTrue(outcome is SavedImportResult.Imported)
        val summary = (outcome as SavedImportResult.Imported).summary
        assertEquals(100, summary.added)
        assertEquals(0, summary.duplicates)
        assertEquals(95, summary.unavailable) // 5 real headwords + 95 unavailable words
        assertEquals(sampleWords, Library(folder).saved)
    }

    @Test
    fun streamedExportPreservesQuotesAndUnicodeAcrossBatches() {
        val words = List(EXPORT_BATCH_SIZE + 1) { "item $it, \"café 𝄞\"" }
        val stream = ByteArrayOutputStream()
        writeSavedWordsCsv(words, lexicon, stream)

        val bytes = stream.toByteArray()
        val text = bytes.decodeToString(throwOnInvalidSequence = true)
        assertEquals(savedWordsCsv(words, lexicon), text)
        assertTrue("\"item 0, \"\"café 𝄞\"\"\"" in text)
        assertEquals(ImportParseResult.Success(words, ImportFormat.DictioCsv), parseWordImport(bytes))
    }

    @Test(expected = IOException::class)
    fun streamedExportReportsFailureWhenTheDestinationCloses() {
        val stream = object : ByteArrayOutputStream() {
            override fun close() {
                throw IOException("Could not finish writing")
            }
        }
        writeSavedWordsCsv(listOf("serene"), lexicon, stream)
    }

    @Test
    fun importBatchesKeepSavedOrderAndNeverSplitMultilineWords() {
        val folder = tempFolder("batches")
        val library = Library(folder)
        library.setSaved("first", true)
        val words = (500 downTo 0).flatMap { listOf("Z$it", "a$it") } + listOf("zen", "Zen", "two\nlines")
        val batches = mutableListOf<List<String>>()
        val outcome = library.importSavedDurable(words + listOf("first", "Zen"), lookupRows = { batch ->
            batches += batch
            batch.filter { it != "zen" }.map { Hit(it) }
        })
        assertEquals(3, batches.size)
        assertTrue(batches.all { it.size in 1..EXPORT_BATCH_SIZE })
        assertEquals(words.dropLast(1).toSet(), batches.flatten().toSet())
        assertEquals(ImportSummary(words.size, 2, 2), (outcome as SavedImportResult.Imported).summary)
        assertEquals(listOf("first") + words, library.saved)
        assertEquals(library.saved, Library(folder).saved)
    }

    @Test
    fun fiftyThousandWordsParseMergePersistAndBatchExportWithinLimits() {
        val count = MAX_IMPORT_WORDS
        val plain = buildString(count * 9) {
            for (i in 0 until count) {
                append("w").append(i).append('\n')
            }
        }
        val parsed = parseWordImport(plain.encodeToByteArray(), mimeType = "text/plain", displayName = "50k.txt")
        assertTrue(parsed is ImportParseResult.Success)
        val words = (parsed as ImportParseResult.Success).words
        assertEquals(count, words.size)
        assertEquals("w0", words.first())
        assertEquals("w49999", words.last())

        val folder = tempFolder("scale-50k")
        val lib = Library(folder)
        lib.setSaved("anchor", true)
        val outcome = lib.importSavedDurable(words, lookupRows = { emptyList() })
        assertTrue(outcome is SavedImportResult.Imported)
        val summary = (outcome as SavedImportResult.Imported).summary
        assertEquals(count, summary.added)
        assertEquals(0, summary.duplicates)
        assertEquals(count, summary.unavailable)
        assertEquals(count + 1, lib.saved.size)
        assertEquals("anchor", lib.saved.first())
        assertEquals("w0", lib.saved[1])
        assertEquals("w49999", lib.saved.last())
        assertTrue(lib.isSaved("w49999"))

        val reopened = Library(folder)
        assertEquals(count + 1, reopened.saved.size)
        assertEquals("anchor", reopened.saved.first())
        assertEquals("w49999", reopened.saved.last())
        assertNull(reopened.storageIssue)

        // Verify batched streaming export keeps every lookup batch <= EXPORT_BATCH_SIZE.
        val batchSizes = mutableListOf<Int>()
        val out = StringWriter(256 * 1024)
        writeSavedWordsCsv(
            words = words,
            lookupRows = { batch ->
                batchSizes += batch.size
                emptyList()
            },
            output = out,
            sourceUrl = { "https://en.wiktionary.org/wiki/$it#English" },
        )
        assertEquals(count / EXPORT_BATCH_SIZE, batchSizes.size)
        assertTrue(batchSizes.all { it in 1..EXPORT_BATCH_SIZE })
        val exported = out.toString()
        assertTrue(exported.startsWith("word,part of speech,meaning,source\r\n\"w0\",\"\",\"\",\"https://en.wiktionary.org/wiki/w0#English (CC BY-SA 4.0)\"\r\n"))
        assertTrue(exported.endsWith("\"w49999\",\"\",\"\",\"https://en.wiktionary.org/wiki/w49999#English (CC BY-SA 4.0)\"\r\n"))

        // Re-parsing the exported 50k Dictio CSV succeeds and preserves exact order.
        val reparsed = parseWordImport(exported.encodeToByteArray(), mimeType = "text/csv", displayName = "50k.csv")
        assertTrue(reparsed is ImportParseResult.Success)
        assertEquals(words, (reparsed as ImportParseResult.Success).words)
    }

    @Test
    fun savedMenuAllowsImportWhenEmptyAndEnablesExportOnceWordsExist() {
        val folder = tempFolder("saved-menu-ui")
        val lib = Library(folder)
        val app = context.dictioApp

        compose.setContent {
            DictioTheme {
                SavedMenu(library = lib, app = app)
            }
        }

        // Available even when Saved is empty.
        compose.onNodeWithContentDescription("Saved words menu").assertIsEnabled().performClick()
        compose.onNodeWithText("Import saved words").assertIsEnabled()
        compose.onNodeWithText("Export saved words").assertIsNotEnabled()

        // Saving a word enables Export contextually.
        compose.runOnUiThread { lib.setSaved("serene", true) }
        compose.waitForIdle()
        compose.onNodeWithText("Export saved words").assertIsEnabled()
        assertFalse(lib.saved.isEmpty())
    }
}
