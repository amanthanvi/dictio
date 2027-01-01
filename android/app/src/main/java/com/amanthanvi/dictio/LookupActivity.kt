package com.amanthanvi.dictio

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.SaveableStateHolder
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val SheetPadding = PaddingValues(bottom = 40.dp)

/** Defines text selected in, or shared from, another app, in a sheet on top of it. */
class LookupActivity : ComponentActivity() {
    override fun onStop() {
        super.onStop()
        library.finishChanges()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        val text = when (intent.action) {
            Intent.ACTION_PROCESS_TEXT -> intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)
            else -> intent.getCharSequenceExtra(Intent.EXTRA_TEXT)
        }?.takeIf { it.length <= MAX_RAW_SELECTION }?.toString().orEmpty()
        setContent { DictioTheme { LookupSheet(text, dictioApp, library, ::finish) } }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun LookupSheet(text: String, app: DictioApp, library: Library, done: () -> Unit) {
    // Kept as routes, so that turning the phone returns to the same word.
    val trail = rememberSaveable(saver = TrailSaver) { mutableStateListOf<Route>() }
    val entries = rememberSaveableStateHolder()
    val back = remember(trail, entries) {
        {
            if (trail.size > 1) {
                entries.removeState(trail.lastIndex)
                trail.removeAt(trail.lastIndex)
            }
            Unit
        }
    }
    val show = remember(trail) {
        { word: String, stay: Boolean ->
            val next = Route(word, stay)
            if (trail.lastOrNull() != next) trail += next
        }
    }
    val pageFor = remember(app) {
        { route: Route -> app.cache.page(route) { app.lexicon.page(route.word, route.stay) } }
    }
    ModalBottomSheet(done) {
        LookupSheetBody(
            text = text,
            trail = trail,
            entries = entries,
            app = app,
            library = library,
            pageFor = pageFor,
            back = back,
            show = show,
            done = done,
        )
    }
}

@Composable
private fun LookupSheetBody(
    text: String,
    trail: SnapshotStateList<Route>,
    entries: SaveableStateHolder,
    app: DictioApp,
    library: Library,
    pageFor: (Route) -> Page?,
    back: () -> Unit,
    show: (String, Boolean) -> Unit,
    done: () -> Unit,
) {
    val route = trail.lastOrNull()
    val canGoBack = trail.size > 1
    BackHandler(canGoBack, onBack = back)
    val notice = library.storageNotice?.takeIf { it.message.isNotBlank() }
    if (notice != null) {
        key(notice) {
            StorageIssueBanner(
                message = notice.message,
                onDismiss = notice::dismiss,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
            )
        }
    }
    if (route == null) {
        val query = remember(text) { prepareSelection(text) }
        val recovery = remember(text) { parseSelectionRecoveryInput(text) }
        var suggestions by remember(text) { mutableStateOf<SelectedSuggestions?>(null) }
        if (query != null) {
            // Don't wait for a cold mmap or decode a long entry on the UI thread.
            LaunchedEffect(query, app) {
                val result = withContext(Dispatchers.Default) {
                    val exact = app.lexicon.resolve(query, maybeStart = true)
                    if (exact != null && isActive && pageFor(Route(exact)) != null) {
                        exact to null
                    } else {
                        null to recovery?.let { resolveSelectedSuggestions(app.lexicon, it) { !isActive } }
                    }
                }
                // withContext checks for cancellation again on returning.
                val word = result.first
                if (word != null) show(word, false) else suggestions = result.second ?: SelectedSuggestions()
            }
        }
        val padding = Modifier.padding(start = 24.dp, end = 24.dp, bottom = 40.dp)
        val loaded = suggestions
        if (query != null && loaded == null) {
            Text("Looking up…", modifier = padding)
        } else {
            SelectedSuggestionsView(
                query = recovery?.cleaned,
                suggestions = loaded ?: SelectedSuggestions(),
                onSelect = { show(it, false) },
                modifier = padding,
                isSaved = library::isSaved,
            )
        }
        return
    }
    val page = remember(route, pageFor) { pageFor(route) }
    if (page == null) {
        if (canGoBack) IconButton(back) { Icon(Icons.Back, "Back") }
        else IconButton(done) { Icon(Icons.Close, "Close") }
        Text("“${route.word}” is not in this edition", Modifier.padding(24.dp))
        return
    }
    val libraryWord = page.libraryWord
    val isSaved = remember(libraryWord, library) { derivedStateOf { library.isSaved(libraryWord) } }
    val isSavedProvider = remember(isSaved) { { isSaved.value } }
    val toggleSaved = remember(libraryWord, library, isSaved) {
        { library.setSaved(libraryWord, !isSaved.value) }
    }
    Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), Arrangement.SpaceBetween) {
        if (canGoBack) {
            IconButton(back) { Icon(Icons.Back, "Back") }
        } else {
            IconButton(done) { Icon(Icons.Close, "Close") }
        }
        SaveButton(
            ready = library.ready, isSaved = isSavedProvider, onClick = toggleSaved,
            word = libraryWord.takeIf { it != page.word },
        )
    }
    val messages = remember(route) { SnackbarHostState() }
    val scope = rememberCoroutineScope()
    val reader = remember(page.word, app, show, messages) {
        fun notify(message: String) {
            scope.launch {
                messages.currentSnackbarData?.dismiss()
                messages.showSnackbar(message)
            }
        }
        Reader(
            open = show,
            resolve = { word, start ->
                val target = app.lexicon.resolve(word, start)
                if (target == null) notify("No entry for “$word”")
                target?.takeIf { it != page.word }
            },
            onCopied = { notify("Copied $it") },
        )
    }
    Box {
        entries.SaveableStateProvider(trail.lastIndex) {
            RecordVisit(libraryWord, library)
            EntryPage(page, isSaved = isSavedProvider, reader = reader, padding = SheetPadding)
        }
        SnackbarHost(messages, modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 24.dp))
    }
}
