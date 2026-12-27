package com.amanthanvi.dictio

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.speech.tts.TextToSpeech
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.rememberLazyListState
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
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.runtime.toMutableStateList
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalWindowInfo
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
    override fun onStop() {
        super.onStop()
        Library.flushPendingWrites()
    }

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
    val context = LocalContext.current
    val lexicon = context.lexicon
    val trail = rememberSaveable(saver = TrailSaver) { mutableStateListOf() }
    var about by rememberSaveable { mutableStateOf(false) }
    val search = rememberSaveable(saver = Search.Saver) { Search() }

    // Retain decoded pages only for routes currently on the back stack so Back does not re-decode.
    val pages = remember(lexicon) { mutableMapOf<Route, Page?>() }
    val pageFor = remember(lexicon, pages) {
        { route: Route -> pages.getOrPut(route) { lexicon.page(route.word, route.stay) } }
    }

    val speaker = remember(context.applicationContext) { Speaker(context) }
    DisposableEffect(speaker) { onDispose { speaker.shutdown() } }

    // Picking from the list replaces what is open. A word inside an entry opens on top of it.
    val select = remember(trail, pages) {
        { word: String ->
            val next = Route(word)
            trail.clear()
            trail += next
            pages.keys.retainAll(setOf(next))
            Unit
        }
    }
    val drillIn = remember(trail) {
        { word: String, stay: Boolean ->
            // A double tap is one tap.
            val next = Route(word, stay)
            if (trail.lastOrNull() != next) trail += next
        }
    }
    val back = remember(trail, pages) {
        {
            trail.removeLastOrNull()
            pages.keys.retainAll(trail.toSet())
            Unit
        }
    }
    val openSearch = remember(trail, pages, search) {
        {
            trail.clear()
            pages.clear()
            search.query = ""
            search.wantsFocus = true
        }
    }
    val openAbout = remember { { about = true } }
    val closeAbout = remember { { about = false } }

    val density = LocalDensity.current
    val windowInfo = LocalWindowInfo.current
    val wide by remember(density, windowInfo) {
        derivedStateOf { with(density) { windowInfo.containerSize.width.toDp() >= 720.dp } }
    }

    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        val base = if (wide) emptyList() else listOf(SearchKey)
        val stack: List<Any> = base + trail.mapIndexed(::Place) + if (about) listOf(AboutKey) else emptyList()
        val display = @Composable {
            NavDisplay(
                backStack = stack,
                onBack = { if (about) about = false else back() },
                entryProvider = { key ->
                    NavEntry(key, contentKey = if (key is Place) key.toString() else key.javaClass.name) {
                        when (key) {
                            is Place -> EntryScreen(
                                key.route,
                                pageFor = pageFor,
                                speaker = speaker,
                                // Beside the list, the first page has nothing to go back to.
                                back = if (wide && key.depth == 0) null else back,
                                open = drillIn,
                                search = if (wide) null else openSearch,
                            )
                            AboutKey -> AboutScreen(back = closeAbout)
                            else -> SearchScreen(search, null, select, about = openAbout)
                        }
                    }
                },
            )
        }
        if (!wide) {
            display()
        } else {
            Row {
                Box(Modifier.width(360.dp)) { SearchScreen(search, trail.firstOrNull()?.word, select, about = openAbout) }
                VerticalDivider()
                if (stack.isNotEmpty()) display()
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun EntryScreen(
    route: Route,
    pageFor: (Route) -> Page?,
    speaker: Speaker,
    back: (() -> Unit)?,
    open: (String, Boolean) -> Unit,
    search: (() -> Unit)?,
) {
    val context = LocalContext.current
    val lexicon = context.lexicon
    val library = context.library
    val page = remember(route, pageFor) { pageFor(route) }
    val list = rememberLazyListState()
    val beyondHeading by remember(list) { derivedStateOf { list.firstVisibleItemIndex > 0 } }
    val messages = remember { SnackbarHostState() }
    val scope = rememberCoroutineScope()
    val layoutDirection = LocalLayoutDirection.current
    val canSpeak = remember(page) {
        page != null && page.entry.words.all { homograph -> homograph.parts.all { it.ipa.isEmpty() } }
    }
    val isSaved = remember(page?.word, library) {
        derivedStateOf { page != null && library.isSaved(page.word) }
    }

    LaunchedEffect(page) { page?.let { library.record(it.word) } }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { if (beyondHeading && page != null) Text(page.word, maxLines = 1) },
                navigationIcon = { if (back != null) IconButton(back) { Icon(Icons.Back, "Back") } },
                actions = {
                    if (page == null) return@TopAppBar
                    // The system voice knows one way to say each spelling, which would be wrong half
                    // the time for "lead" or "bow".
                    if (canSpeak) SpeakButton(page.word, speaker)
                    IconButton({
                        val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, page.plainText)
                        context.startActivity(Intent.createChooser(send, null))
                    }) { Icon(Icons.Share, "Share") }
                    SaveButton(isSaved = { isSaved.value }) { library.setSaved(page.word, !isSaved.value) }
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
        val currentOpen by rememberUpdatedState(open)
        val reader = remember(page.word, lexicon, messages, scope) {
            Reader(
                open = { word, stay -> currentOpen(word, stay) },
                resolve = { text, start ->
                    val found = lexicon.resolve(text, start)
                    if (found == null) {
                        scope.launch {
                            messages.currentSnackbarData?.dismiss()
                            messages.showSnackbar("No entry for “$text”")
                        }
                    }
                    found?.takeIf { it != page.word }
                },
            )
        }
        EntryPage(page, isSaved = { isSaved.value }, reader = reader, padding = inner.plusBottom(96, layoutDirection), list = list)
    }
}

/** Room below the last line, so that a floating button never covers it. */
private fun PaddingValues.plusBottom(extra: Int, layoutDirection: LayoutDirection) = PaddingValues(
    calculateStartPadding(layoutDirection), calculateTopPadding(),
    calculateEndPadding(layoutDirection), calculateBottomPadding() + extra.dp,
)

@Composable
internal fun SaveButton(isSaved: () -> Boolean, onClick: () -> Unit) {
    val saved = isSaved()
    IconButton(onClick) {
        Icon(
            Icons.Highlight, if (saved) "Remove highlight" else "Highlight and save",
            tint = if (saved) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/**
 * Shared offline speech engine for the activity. Initialized lazily off the main thread on the
 * first entry that can be spoken, and shut down off the main thread when the activity leaves.
 */
private class Speaker(context: Context) {
    private val appContext = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    var available by mutableStateOf(false)
        private set

    private var worker: Handler? = null
    @Volatile private var closed = false
    // Only the worker looper touches the engine, including the initialization callback.
    private var engine: TextToSpeech? = null

    fun warmUp() {
        if (worker != null || closed) return
        val thread = HandlerThread("dictio-tts").apply { start() }
        val handler = Handler(thread.looper)
        worker = handler
        handler.post {
            if (!closed) {
                engine = runCatching {
                    TextToSpeech(appContext) { status -> handler.post { configure(status) } }
                }.getOrNull()
            }
        }
    }

    private fun configure(status: Int) {
        val speech = engine ?: return
        if (closed || status != TextToSpeech.SUCCESS) return
        // Only show the button once the engine accepts an installed, offline voice.
        val local = runCatching { speech.voices }.getOrNull().orEmpty()
            .filter { it.locale.language == "en" && !it.isNetworkConnectionRequired && "notInstalled" !in it.features }
        val here = Locale.getDefault().country
        val voice = local.firstOrNull { it.locale.country == here }
            ?: local.firstOrNull { it.locale.country == "US" } ?: local.firstOrNull() ?: return
        if (runCatching { speech.setVoice(voice) }.getOrNull() == TextToSpeech.SUCCESS) {
            main.post { if (!closed) available = true }
        }
    }

    fun speak(word: String) {
        if (available) worker?.post {
            if (!closed && runCatching { engine?.speak(word, TextToSpeech.QUEUE_FLUSH, null, word) }.isFailure) {
                main.post { available = false }
            }
        }
    }

    fun stop() {
        worker?.post {
            if (runCatching { engine?.stop() }.isFailure) main.post { available = false }
        }
    }

    fun shutdown() {
        closed = true
        val handler = worker ?: return
        worker = null
        handler.post {
            try {
                engine?.shutdown()
            } catch (_: RuntimeException) {
                // The system may have disconnected the voice service already.
            } finally {
                engine = null
                handler.looper.quitSafely()
            }
        }
    }
}

/** Says the word with the phone's own speech engine. Hidden if there is no English voice offline. */
@Composable
private fun SpeakButton(word: String, speaker: Speaker) {
    val spoke = remember(word) { booleanArrayOf(false) }
    LaunchedEffect(speaker) { speaker.warmUp() }
    DisposableEffect(word, speaker) {
        onDispose { if (spoke[0]) speaker.stop() }
    }
    if (speaker.available) {
        IconButton({
            spoke[0] = true
            speaker.speak(word)
        }) { Icon(Icons.Speak, "Say it") }
    }
}
