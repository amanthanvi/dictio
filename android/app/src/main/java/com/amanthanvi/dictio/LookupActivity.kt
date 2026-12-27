package com.amanthanvi.dictio

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.toMutableStateList
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

private val SheetPadding = PaddingValues(bottom = 40.dp)
private val Whitespace = Regex("\\s+")

/** Defines text selected in, or shared from, another app, in a sheet on top of it. */
class LookupActivity : ComponentActivity() {
    override fun onStop() {
        super.onStop()
        Library.flushPendingWrites()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        val text = when (intent.action) {
            Intent.ACTION_PROCESS_TEXT -> intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)
            else -> intent.getCharSequenceExtra(Intent.EXTRA_TEXT)
        }?.toString().orEmpty()
        setContent { DictioTheme { LookupSheet(text, lexicon, library, ::finish) } }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun LookupSheet(text: String, lexicon: Lexicon, library: Library, done: () -> Unit) {
    // Kept as routes, so that turning the phone returns to the same word.
    val trail = rememberSaveable(saver = TrailSaver) {
        listOfNotNull(lexicon.resolve(text, maybeStart = true)?.let { Route(it) }).toMutableStateList()
    }
    val route = trail.lastOrNull()
    val entries = rememberSaveableStateHolder()
    val pages = remember(lexicon) { mutableMapOf<Route, Page?>() }
    val back = remember(trail, entries, pages) {
        {
            if (trail.isNotEmpty()) {
                entries.removeState(trail.lastIndex)
                trail.removeAt(trail.lastIndex)
                pages.keys.retainAll(trail.toSet())
            }
        }
    }
    val show = remember(trail) {
        { word: String, stay: Boolean ->
            val next = Route(word, stay)
            if (trail.lastOrNull() != next) trail += next
        }
    }
    val page = remember(route, pages) {
        route?.let { r -> pages.getOrPut(r) { lexicon.page(r.word, r.stay) } }
    }
    ModalBottomSheet(done) {
        BackHandler(trail.size > 1, onBack = back)
        if (page == null) {
            Column(Modifier.padding(start = 24.dp, end = 24.dp, bottom = 40.dp), Arrangement.spacedBy(8.dp)) {
                val words = remember(text) { text.split(Whitespace).filter { it.isNotEmpty() } }
                val short = words.size in 1..4 && text.length < 60
                Text(
                    if (short) "No entry for “${words.joinToString(" ")}”" else "Nothing to look up",
                    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
                )
                Text("Select a single word or a short phrase.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            return@ModalBottomSheet
        }
        LaunchedEffect(page) { library.record(page.word) }
        val isSaved = remember(page.word, library) { derivedStateOf { library.isSaved(page.word) } }
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), Arrangement.SpaceBetween) {
            if (trail.size > 1) {
                IconButton(back) { Icon(Icons.Back, "Back") }
            } else {
                IconButton(done) { Icon(Icons.Close, "Close") }
            }
            SaveButton(isSaved = { isSaved.value }) { library.setSaved(page.word, !isSaved.value) }
        }
        val reader = remember(page.word, lexicon, show) {
            Reader(show) { word, start ->
                lexicon.resolve(word, start)?.takeIf { it != page.word }
            }
        }
        entries.SaveableStateProvider(trail.lastIndex) {
            EntryPage(page, isSaved = { isSaved.value }, reader = reader, padding = SheetPadding)
        }
    }
}
