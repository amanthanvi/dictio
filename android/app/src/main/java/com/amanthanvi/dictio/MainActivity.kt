package com.amanthanvi.dictio

import android.content.Intent
import android.os.Bundle
import android.speech.tts.TextToSpeech
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.runtime.toMutableStateList
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.navigation3.runtime.NavEntry
import androidx.navigation3.ui.NavDisplay
import java.util.Locale
import kotlinx.coroutines.launch

/** A word that was opened. [stay] keeps a form such as "went" on its own page. */
data class Route(val word: String, val stay: Boolean = false)

/** The same word can be open twice, so a page is known by its place in the trail too. */
private data class Place(val depth: Int, val route: Route)
private object SearchKey
private object AboutKey

val TrailSaver = listSaver<SnapshotStateList<Route>, String>(
    save = { trail -> trail.map { (if (it.stay) "=" else "-") + it.word } },
    restore = { saved -> saved.map { Route(it.drop(1), it.startsWith("=")) }.toMutableStateList() },
)

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        setContent { DictioTheme { Main() } }
    }
}

/**
 * The words opened so far are the layout's only state. A narrow window pushes them over the list. A
 * wide one shows them beside it, so rotating or unfolding draws the same trail differently and never
 * loses the reader's place.
 */
@Composable
private fun Main() {
    val trail = rememberSaveable(saver = TrailSaver) { mutableStateListOf() }
    var about by rememberSaveable { mutableStateOf(false) }
    val search = rememberSaveable(saver = Search.Saver) { Search() }

    // Picking from the list replaces what is open. A word inside an entry opens on top of it.
    val select = { word: String -> trail.clear(); trail += Route(word) }
    val drillIn = { word: String, stay: Boolean ->
        // A double tap is one tap.
        if (trail.lastOrNull() != Route(word, stay)) trail += Route(word, stay)
    }
    val back = { trail.removeLastOrNull(); Unit }

    BoxWithConstraints(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        val wide = maxWidth >= 720.dp
        val base = if (wide) emptyList() else listOf(SearchKey)
        val stack: List<Any> = base + trail.mapIndexed(::Place) + if (about) listOf(AboutKey) else emptyList()
        val pages = @Composable {
            NavDisplay(
                backStack = stack,
                onBack = { if (about) about = false else back() },
                entryProvider = { key ->
                    NavEntry(key, contentKey = if (key is Place) key.toString() else key.javaClass.name) {
                        when (key) {
                            is Place -> EntryScreen(
                                key.route,
                                // Beside the list, the first page has nothing to go back to.
                                back = if (wide && key.depth == 0) null else back,
                                open = drillIn,
                                search = if (wide) null else ({
                                    trail.clear()
                                    search.query = ""
                                    search.wantsFocus = true
                                }),
                            )
                            AboutKey -> AboutScreen(back = { about = false })
                            else -> SearchScreen(search, null, select, about = { about = true })
                        }
                    }
                },
            )
        }
        if (!wide) {
            pages()
        } else {
            Row {
                Box(Modifier.width(360.dp)) { SearchScreen(search, trail.firstOrNull()?.word, select, about = { about = true }) }
                VerticalDivider()
                if (stack.isNotEmpty()) pages()
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun EntryScreen(route: Route, back: (() -> Unit)?, open: (String, Boolean) -> Unit, search: (() -> Unit)?) {
    val context = LocalContext.current
    val (lexicon, library) = context.lexicon to context.library
    val page = remember(route) { lexicon.page(route.word, route.stay) }
    val messages = remember { SnackbarHostState() }
    val scope = rememberCoroutineScope()
    val saved = page != null && page.word in library.saved

    LaunchedEffect(page) { page?.let { library.record(it.word) } }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {},
                navigationIcon = { if (back != null) IconButton(back) { Icon(Icons.Back, "Back") } },
                actions = {
                    if (page == null) return@TopAppBar
                    // The system voice knows one way to say each spelling, which would be wrong half
                    // the time for "lead" or "bow".
                    if (page.entry.words.flatMap { it.parts }.all { it.ipa.isEmpty() }) SpeakButton(page.word)
                    IconButton({
                        val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, page.plainText)
                        context.startActivity(Intent.createChooser(send, null))
                    }) { Icon(Icons.Share, "Share") }
                    SaveButton(saved) { library.setSaved(page.word, !saved) }
                },
            )
        },
        floatingActionButton = {
            if (search != null) FloatingActionButton(search) { Icon(Icons.Search, "New search") }
        },
        snackbarHost = { SnackbarHost(messages) },
    ) { inner ->
        if (page == null) {
            Text("“${route.word}” is not in this edition", Modifier.padding(inner).padding(20.dp))
            return@Scaffold
        }
        val reader = Reader(open) { text, start ->
            val found = lexicon.resolve(text, start)
            if (found == null) {
                scope.launch {
                    messages.currentSnackbarData?.dismiss()
                    messages.showSnackbar("No entry for “$text”")
                }
            } else if (found != page.word) {
                open(found, false)
            }
        }
        EntryPage(page, saved, reader, inner.plusBottom(96))
    }
}

/** Room below the last line, so that a floating button never covers it. */
private fun PaddingValues.plusBottom(extra: Int) = PaddingValues(
    calculateStartPadding(LayoutDirection.Ltr), calculateTopPadding(),
    calculateEndPadding(LayoutDirection.Ltr), calculateBottomPadding() + extra.dp,
)

@Composable
fun SaveButton(saved: Boolean, onClick: () -> Unit) {
    IconButton(onClick) {
        Icon(
            Icons.Highlight, if (saved) "Remove highlight" else "Highlight and save",
            tint = if (saved) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** Says the word with the phone's own speech engine. Hidden if there is no English voice offline. */
@Composable
private fun SpeakButton(word: String) {
    val context = LocalContext.current
    var ready by remember { mutableIntStateOf(0) }
    val speech = remember { arrayOfNulls<TextToSpeech>(1) }
    DisposableEffect(Unit) {
        speech[0] = TextToSpeech(context) { status -> if (status == TextToSpeech.SUCCESS) ready = 1 }
        onDispose { speech[0]?.shutdown() }
    }
    val voice = remember(ready) {
        // Some voices send the text to a server. Those are never used.
        val local = runCatching { speech[0]?.voices }.getOrNull().orEmpty()
            .filter { it.locale.language == "en" && !it.isNetworkConnectionRequired && "notInstalled" !in it.features }
        val here = Locale.getDefault().country
        local.firstOrNull { it.locale.country == here } ?: local.firstOrNull { it.locale.country == "US" } ?: local.firstOrNull()
    }
    if (ready == 1 && voice != null) {
        IconButton({
            speech[0]?.voice = voice
            speech[0]?.speak(word, TextToSpeech.QUEUE_FLUSH, null, word)
        }) { Icon(Icons.Speak, "Say it") }
    }
}
