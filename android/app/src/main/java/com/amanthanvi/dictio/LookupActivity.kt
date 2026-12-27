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
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.toMutableStateList
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

/** Defines text selected in, or shared from, another app, in a sheet on top of it. */
class LookupActivity : ComponentActivity() {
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
    val back = {
        entries.removeState(trail.lastIndex)
        trail.removeAt(trail.lastIndex)
        Unit
    }
    val page = remember(route) { route?.let { lexicon.page(it.word, it.stay) } }
    ModalBottomSheet(done) {
        BackHandler(trail.size > 1, onBack = back)
        if (page == null) {
            Column(Modifier.padding(start = 24.dp, end = 24.dp, bottom = 40.dp), Arrangement.spacedBy(8.dp)) {
                val words = text.split(Regex("\\s+")).filter { it.isNotEmpty() }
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
        val saved = page.word in library.saved
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), Arrangement.SpaceBetween) {
            if (trail.size > 1) {
                IconButton(back) { Icon(Icons.Back, "Back") }
            } else {
                IconButton(done) { Icon(Icons.Close, "Close") }
            }
            SaveButton(saved) { library.setSaved(page.word, !saved) }
        }
        val show = { word: String, stay: Boolean -> trail += Route(word, stay) }
        val reader = Reader(show) { word, start ->
            lexicon.resolve(word, start)?.takeIf { it != page.word }
        }
        entries.SaveableStateProvider(trail.lastIndex) {
            EntryPage(page, saved, reader, PaddingValues(bottom = 40.dp))
        }
    }
}
