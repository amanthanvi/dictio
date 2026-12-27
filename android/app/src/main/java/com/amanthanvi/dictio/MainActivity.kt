package com.amanthanvi.dictio

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.LocaleList
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedContentTransitionScope
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.FastOutLinearInEasing
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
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
import androidx.compose.runtime.MutableState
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
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.navigation3.runtime.NavEntry
import androidx.navigation3.scene.Scene
import androidx.navigation3.ui.NavDisplay
import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.launch

/** A word that was opened. [stay] keeps a form such as "went" on its own page. */
data class Route(val word: String, val stay: Boolean = false)

/** The same word can be open twice, so a page is known by its place in the trail too. */
private data class Place(val depth: Int, val route: Route)
private object SearchKey
private object AboutKey

private const val PUSH_TRANSITION_MS = 120
private const val POP_TRANSITION_MS = 110

// Navigation3 defaults to a 700 ms crossfade for push and pop. Keep the outgoing layer opaque
// underneath on push and the returning layer immediately opaque underneath on pop so transitions
// stay crisp without mid-fade washout or blank gaps. Predictive Back keeps Navigation3's default.
private val PushTransition: AnimatedContentTransitionScope<Scene<Any>>.() -> ContentTransform = {
    fadeIn(tween(PUSH_TRANSITION_MS, easing = LinearOutSlowInEasing)) togetherWith
        ExitTransition.KeepUntilTransitionsFinished
}

private val PopTransition: AnimatedContentTransitionScope<Scene<Any>>.() -> ContentTransform = {
    EnterTransition.None togetherWith
        fadeOut(tween(POP_TRANSITION_MS, easing = FastOutLinearInEasing))
}

val TrailSaver = listSaver<SnapshotStateList<Route>, String>(
    save = { trail -> trail.map { (if (it.stay) "=" else "-") + it.word } },
    restore = { saved -> saved.map { Route(it.drop(1), it.startsWith("=")) }.toMutableStateList() },
)

class MainActivity : ComponentActivity() {
    private var shortcutHandler: ((DictioShortcut) -> Boolean)? = null

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        val shortcut = resolveShortcut(
            keyCode = event.keyCode,
            ctrl = event.isCtrlPressed,
            meta = event.isMetaPressed,
            alt = event.isAltPressed,
            shift = event.isShiftPressed,
            isDown = event.action == KeyEvent.ACTION_DOWN,
            repeatCount = event.repeatCount,
        )
        if (shortcut != null && shortcutHandler?.invoke(shortcut) == true) return true
        return super.onKeyDown(keyCode, event)
    }

    override fun onStop() {
        super.onStop()
        Library.flushPendingWrites()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        setContent { DictioTheme { Main(onRegisterShortcuts = { shortcutHandler = it }) } }
    }
}

/**
 * The words opened so far are the layout's only state. A narrow window pushes them over the list. A
 * wide one shows them beside it, so rotating or unfolding draws the same trail differently and never
 * loses the reader's place.
 */
@Composable
private fun Main(onRegisterShortcuts: (((DictioShortcut) -> Boolean)?) -> Unit = {}) {
    val context = LocalContext.current
    val app = context.dictioApp
    val library = context.library
    val trail = rememberSaveable(saver = TrailSaver) { mutableStateListOf() }
    val aboutState = rememberSaveable { mutableStateOf(false) }
    val search = rememberSaveable(saver = Search.Saver) { Search() }
    val keyboard = LocalSoftwareKeyboardController.current

    // App-scoped bounded LRU page cache survives Back, New search, and configuration changes
    // without touching Lexicon on frame 1 when launching directly into Search.
    val pageFor = remember(app) {
        { route: Route -> app.cache.page(route) { app.lexicon.page(route.word, route.stay) } }
    }

    val speaker = remember(app) { Speaker(app) }
    DisposableEffect(speaker) { onDispose { speaker.shutdown() } }

    val density = LocalDensity.current
    val windowInfo = LocalWindowInfo.current
    val wide by remember(density, windowInfo) {
        derivedStateOf { with(density) { windowInfo.containerSize.width.toDp() >= 720.dp } }
    }
    val isWide = rememberUpdatedState(wide)
    val currentKeyboard = rememberUpdatedState(keyboard)

    // Picking from the list replaces what is open. A word inside an entry opens on top of it.
    val select: (String) -> Unit = remember(trail, aboutState) {
        { word: String ->
            if (!isWide.value) currentKeyboard.value?.hide()
            val next = Route(word)
            aboutState.value = false
            when {
                trail.size == 1 && trail[0] == next -> Unit
                trail.size == 1 -> {
                    trail[0] = next
                }
                else -> {
                    trail.clear()
                    trail += next
                }
            }
        }
    }
    val drillIn = remember(trail) {
        { word: String, stay: Boolean ->
            // A double tap is one tap.
            val next = Route(word, stay)
            if (trail.lastOrNull() != next) trail += next
        }
    }
    val back = remember(trail) {
        {
            if (!isWide.value || trail.size > 1) trail.removeLastOrNull()
            Unit
        }
    }
    val openSearch = remember(trail, aboutState, search) {
        {
            aboutState.value = false
            trail.clear()
            search.query = ""
            search.result = null
            search.wantsFocus = true
        }
    }
    val openAbout = remember(aboutState) {
        {
            if (!isWide.value) currentKeyboard.value?.hide()
            aboutState.value = true
        }
    }
    val closeAbout = remember(aboutState) { { aboutState.value = false } }
    val handleShortcut: (DictioShortcut) -> Boolean = remember(trail, aboutState, search, openSearch, closeAbout, back, pageFor, library) {
        { shortcut: DictioShortcut ->
            when (shortcut) {
                DictioShortcut.FOCUS_SEARCH -> {
                    if (trail.isNotEmpty() || aboutState.value) openSearch() else search.wantsFocus = true
                    true
                }
                DictioShortcut.TOGGLE_SAVE -> {
                    if (aboutState.value || trail.isEmpty()) {
                        false
                    } else {
                        val word = pageFor(trail.last())?.word
                        if (word != null) {
                            library.setSaved(word, !library.isSaved(word))
                            true
                        } else {
                            false
                        }
                    }
                }
                DictioShortcut.BACK -> {
                    when {
                        aboutState.value -> {
                            closeAbout()
                            true
                        }
                        trail.size > 1 || (!isWide.value && trail.isNotEmpty()) -> {
                            back()
                            true
                        }
                        else -> false
                    }
                }
            }
        }
    }
    DisposableEffect(onRegisterShortcuts, handleShortcut) {
        onRegisterShortcuts(handleShortcut)
        onDispose { onRegisterShortcuts(null) }
    }
    val rootModifier = Modifier
        .fillMaxSize()
        .background(MaterialTheme.colorScheme.background)
        .onPreviewKeyEvent { keyEvent ->
            val native = keyEvent.nativeKeyEvent
            val shortcut = resolveShortcut(
                keyCode = native.keyCode,
                ctrl = native.isCtrlPressed,
                meta = native.isMetaPressed,
                alt = native.isAltPressed,
                shift = native.isShiftPressed,
                isDown = native.action == KeyEvent.ACTION_DOWN,
                repeatCount = native.repeatCount,
            )
            shortcut != null && handleShortcut(shortcut)
        }
    val storageIssue = library.storageIssue?.takeIf { it.isNotBlank() }

    if (storageIssue == null) {
        Box(rootModifier) {
            MainContent(
                wide = wide,
                trail = trail,
                aboutState = aboutState,
                search = search,
                pageFor = pageFor,
                speaker = speaker,
                select = select,
                drillIn = drillIn,
                back = back,
                openSearch = openSearch,
                openAbout = openAbout,
                closeAbout = closeAbout,
            )
        }
    } else {
        Column(rootModifier) {
            val topInsets = WindowInsets.statusBars.union(WindowInsets.displayCutout)
                .only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
            StorageIssueBanner(
                message = storageIssue,
                onDismiss = { library.storageIssue = null },
                modifier = Modifier
                    .windowInsetsPadding(topInsets)
                    .padding(horizontal = 16.dp, vertical = 8.dp),
            )
            Box(Modifier.weight(1f).consumeWindowInsets(topInsets)) {
                MainContent(
                    wide = wide,
                    trail = trail,
                    aboutState = aboutState,
                    search = search,
                    pageFor = pageFor,
                    speaker = speaker,
                    select = select,
                    drillIn = drillIn,
                    back = back,
                    openSearch = openSearch,
                    openAbout = openAbout,
                    closeAbout = closeAbout,
                )
            }
        }
    }
}

@Composable
private fun MainContent(
    wide: Boolean,
    trail: SnapshotStateList<Route>,
    aboutState: MutableState<Boolean>,
    search: Search,
    pageFor: (Route) -> Page?,
    speaker: Speaker,
    select: (String) -> Unit,
    drillIn: (String, Boolean) -> Unit,
    back: () -> Unit,
    openSearch: () -> Unit,
    openAbout: () -> Unit,
    closeAbout: () -> Unit,
) {
    if (!wide) {
        NavPane(
            wide = false,
            trail = trail,
            aboutState = aboutState,
            search = search,
            pageFor = pageFor,
            speaker = speaker,
            select = select,
            drillIn = drillIn,
            back = back,
            openSearch = openSearch,
            openAbout = openAbout,
            closeAbout = closeAbout,
        )
    } else {
        Row {
            WideSearchPane(search, trail, select, openAbout)
            VerticalDivider()
            NavPane(
                wide = true,
                trail = trail,
                aboutState = aboutState,
                search = search,
                pageFor = pageFor,
                speaker = speaker,
                select = select,
                drillIn = drillIn,
                back = back,
                openSearch = openSearch,
                openAbout = openAbout,
                closeAbout = closeAbout,
            )
        }
    }
}

@Composable
private fun WideSearchPane(
    search: Search,
    trail: SnapshotStateList<Route>,
    select: (String) -> Unit,
    openAbout: () -> Unit,
) {
    val selected by remember(trail) { derivedStateOf { trail.firstOrNull()?.word } }
    Box(Modifier.width(360.dp)) {
        SearchScreen(search, selected, select, about = openAbout)
    }
}

@Composable
private fun NavPane(
    wide: Boolean,
    trail: SnapshotStateList<Route>,
    aboutState: MutableState<Boolean>,
    search: Search,
    pageFor: (Route) -> Page?,
    speaker: Speaker,
    select: (String) -> Unit,
    drillIn: (String, Boolean) -> Unit,
    back: () -> Unit,
    openSearch: () -> Unit,
    openAbout: () -> Unit,
    closeAbout: () -> Unit,
) {
    val stack by remember(wide, trail, aboutState) {
        derivedStateOf {
            val base: List<Any> = if (wide) emptyList() else listOf(SearchKey)
            val about = aboutState.value
            val size = base.size + trail.size + if (about) 1 else 0
            ArrayList<Any>(size).apply {
                addAll(base)
                for (i in trail.indices) add(Place(i, trail[i]))
                if (about) add(AboutKey)
            }
        }
    }
    if (stack.isEmpty()) return

    val onBack = remember(aboutState, back) {
        { if (aboutState.value) aboutState.value = false else back() }
    }
    // Single remembered composable lambda keeps NavEntry.content reference-equal across stack updates.
    val entryContent: @Composable (Any) -> Unit = { key ->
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
    val entryProvider = remember(entryContent) {
        { key: Any ->
            NavEntry(
                key = key,
                contentKey = if (key is Place) key.toString() else key.javaClass.name,
                content = entryContent,
            )
        }
    }
    NavDisplay(
        backStack = stack,
        onBack = onBack,
        transitionSpec = PushTransition,
        popTransitionSpec = PopTransition,
        entryProvider = entryProvider,
    )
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
    val app = context.dictioApp
    val library = context.library
    val page = remember(route, pageFor) { pageFor(route) }
    val list = rememberLazyListState()
    val beyondHeading = remember(list) { derivedStateOf { list.firstVisibleItemIndex > 0 } }
    val messages = remember { SnackbarHostState() }
    val scope = rememberCoroutineScope()
    val layoutDirection = LocalLayoutDirection.current
    val canSpeak = remember(page) { canSpeakEntry(page) }
    val speechRegions = remember(page) { entrySpeechRegions(page) }
    val onSpeechFailure = remember(messages, scope) {
        {
            scope.launch {
                messages.currentSnackbarData?.dismiss()
                messages.showSnackbar("Couldn't play pronunciation.")
            }
            Unit
        }
    }
    val onCopied: (String) -> Unit = remember(messages, scope) {
        { label: String ->
            scope.launch {
                messages.currentSnackbarData?.dismiss()
                messages.showSnackbar("Copied $label")
            }
        }
    }
    val isSaved = remember(page?.word, library) {
        derivedStateOf { page != null && library.isSaved(page.word) }
    }
    val isSavedProvider = remember(isSaved) { { isSaved.value } }
    val onShare = remember(page, context) {
        page?.let { p ->
            {
                val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, p.plainText)
                context.startActivity(Intent.createChooser(send, null))
            }
        }
    }
    val onToggleSaved = remember(page?.word, library, isSaved) {
        page?.let { p -> { library.setSaved(p.word, !isSaved.value) } }
    }

    LaunchedEffect(page) { page?.let { library.record(it.word) } }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { if (beyondHeading.value && page != null) Text(page.word, maxLines = 1) },
                navigationIcon = { if (back != null) IconButton(back) { Icon(Icons.Back, "Back") } },
                actions = {
                    if (page == null) return@TopAppBar
                    // The system voice knows one way to say each spelling, which would be wrong half
                    // the time for "lead", "bow", or "read".
                    if (canSpeak) SpeakButton(page.word, speechRegions, speaker, onSpeechFailure)
                    IconButton(onShare!!) { Icon(Icons.Share, "Share") }
                    SaveButton(isSaved = isSavedProvider, onClick = onToggleSaved!!)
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
        val currentOpen = rememberUpdatedState(open)
        val reader = remember(page.word, app, messages, scope) {
            Reader(
                open = { word, stay -> currentOpen.value(word, stay) },
                resolve = { text, start ->
                    val found = app.lexicon.resolve(text, start)
                    if (found == null) {
                        scope.launch {
                            messages.currentSnackbarData?.dismiss()
                            messages.showSnackbar("No entry for “$text”")
                        }
                    }
                    found?.takeIf { it != page.word }
                },
                onCopied = onCopied,
            )
        }
        EntryPage(page, isSaved = isSavedProvider, reader = reader, padding = inner.plusBottom(96, layoutDirection), list = list)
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
 * first entry that can be spoken without blocking on HandlerThread.getLooper(), and shut down off
 * the main thread when the activity leaves.
 */
private class Speaker(context: Context) {
    private val appContext = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val lock = Any()
    private val utteranceCounter = AtomicInteger(0)
    var available by mutableStateOf(false)
        private set

    private var started = false
    private var worker: Handler? = null
    @Volatile private var closed = false
    // Only the worker looper touches the engine, voices, and utterance state.
    private var engine: TextToSpeech? = null
    private var offlineVoices: List<Pair<Voice, VoiceCandidate>> = emptyList()
    private var defaultVoice: Voice? = null
    private var currentVoiceName: String? = null
    private var preferredLocales: List<Locale> = emptyList()
    private var activeUtteranceId: String? = null
    private var activeFailure: (() -> Unit)? = null

    fun warmUp() {
        val shouldStart = synchronized(lock) {
            if (started || closed) false else {
                started = true
                true
            }
        }
        if (!shouldStart) return
        val thread = object : HandlerThread("dictio-tts") {
            override fun onLooperPrepared() {
                val prepared = getLooper() ?: return
                val handler = Handler(prepared)
                val active = synchronized(lock) {
                    if (closed) {
                        false
                    } else {
                        worker = handler
                        true
                    }
                }
                if (!active) {
                    prepared.quitSafely()
                    return
                }
                handler.post {
                    if (!closed) {
                        engine = runCatching {
                            TextToSpeech(appContext) { status -> handler.post { configure(status) } }
                        }.getOrNull()
                    }
                }
            }
        }
        try {
            thread.start()
        } catch (_: IllegalThreadStateException) {
            synchronized(lock) { started = false }
        }
    }

    private fun configure(status: Int) {
        val speech = engine ?: return
        val handler = synchronized(lock) { worker } ?: return
        if (closed || status != TextToSpeech.SUCCESS) return
        val localeList = runCatching { LocaleList.getDefault() }.getOrNull()
        val locales = if (localeList != null) {
            List(localeList.size()) { localeList[it] }
        } else {
            listOf(Locale.getDefault())
        }
        val pairs = runCatching { speech.voices }.getOrNull().orEmpty().mapNotNull { voice ->
            val locale = voice.locale ?: return@mapNotNull null
            val candidate = VoiceCandidate(
                id = voice.name.orEmpty(),
                language = locale.language.orEmpty(),
                country = locale.country.orEmpty(),
                offline = !voice.isNetworkConnectionRequired,
                installed = TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in voice.features.orEmpty(),
                quality = voice.quality,
                latency = voice.latency,
            )
            voice to candidate
        }
        val chosen = selectOfflineVoice(pairs.map { it.second }, locales) ?: return
        val voice = pairs.firstOrNull { it.second === chosen }?.first ?: return
        val listener = runCatching {
            speech.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String?) {}

                override fun onDone(utteranceId: String?) {
                    handler.post { clearUtteranceIfCurrent(utteranceId) }
                }

                @Deprecated("Deprecated in Java")
                override fun onError(utteranceId: String?) {
                    handler.post { failUtteranceIfCurrent(utteranceId) }
                }

                override fun onError(utteranceId: String?, errorCode: Int) {
                    handler.post { failUtteranceIfCurrent(utteranceId) }
                }
            })
        }.getOrNull()
        if (listener != TextToSpeech.SUCCESS) return
        // Only show the button once the engine accepts an installed, offline voice.
        if (runCatching { speech.setVoice(voice) }.getOrNull() == TextToSpeech.SUCCESS) {
            preferredLocales = locales
            offlineVoices = pairs.filter { (_, c) ->
                c.language.equals("en", ignoreCase = true) && c.offline && c.installed
            }
            defaultVoice = voice
            currentVoiceName = voice.name
            main.post { if (!closed) available = true }
        }
    }

    private fun clearUtteranceIfCurrent(utteranceId: String?) {
        if (utteranceId != null && utteranceId == activeUtteranceId) {
            activeUtteranceId = null
            activeFailure = null
        }
    }

    private fun failUtteranceIfCurrent(utteranceId: String?) {
        if (utteranceId == null || utteranceId != activeUtteranceId) return
        val callback = activeFailure
        activeUtteranceId = null
        activeFailure = null
        if (!closed && callback != null) {
            main.post { if (!closed) callback() }
        }
    }

    fun speak(word: String, entryRegions: Set<String>, onFailure: () -> Unit) {
        if (!available) return
        val handler = synchronized(lock) { worker } ?: return
        handler.post {
            if (closed) return@post
            val speech = engine ?: run {
                main.post {
                    if (!closed) {
                        available = false
                        onFailure()
                    }
                }
                return@post
            }
            val desired = selectOfflineVoice(offlineVoices.map { it.second }, preferredLocales, entryRegions)
            val targetVoice = desired?.let { pick -> offlineVoices.firstOrNull { it.second === pick }?.first } ?: defaultVoice
            if (targetVoice != null && targetVoice.name != currentVoiceName) {
                val switched = runCatching { speech.setVoice(targetVoice) }
                when {
                    switched.isFailure -> {
                        main.post {
                            if (!closed) {
                                available = false
                                onFailure()
                            }
                        }
                        return@post
                    }
                    switched.getOrNull() == TextToSpeech.SUCCESS -> currentVoiceName = targetVoice.name
                }
            }
            val utteranceId = "u${utteranceCounter.incrementAndGet()}"
            activeUtteranceId = utteranceId
            activeFailure = onFailure
            val spoken = runCatching { speech.speak(word, TextToSpeech.QUEUE_FLUSH, null, utteranceId) }
            if (spoken.isFailure || spoken.getOrNull() != TextToSpeech.SUCCESS) {
                activeUtteranceId = null
                activeFailure = null
                main.post {
                    if (!closed) {
                        available = false
                        onFailure()
                    }
                }
            }
        }
    }

    fun stop() {
        val handler = synchronized(lock) { worker } ?: return
        handler.post {
            activeUtteranceId = null
            activeFailure = null
            if (runCatching { engine?.stop() }.isFailure) main.post { available = false }
        }
    }

    fun shutdown() {
        val handler = synchronized(lock) {
            closed = true
            worker.also { worker = null }
        } ?: return
        handler.post {
            activeUtteranceId = null
            activeFailure = null
            try {
                engine?.shutdown()
            } catch (_: RuntimeException) {
                // The system may have disconnected the voice service already.
            } finally {
                engine = null
                offlineVoices = emptyList()
                defaultVoice = null
                currentVoiceName = null
                handler.looper.quitSafely()
            }
        }
    }
}

/** Says the word with the phone's own speech engine. Hidden if there is no English voice offline. */
@Composable
private fun SpeakButton(word: String, entryRegions: Set<String>, speaker: Speaker, onFailure: () -> Unit) {
    val spoke = remember(word) { booleanArrayOf(false) }
    val currentFailure = rememberUpdatedState(onFailure)
    LaunchedEffect(speaker) { speaker.warmUp() }
    DisposableEffect(word, speaker) {
        onDispose { if (spoke[0]) speaker.stop() }
    }
    if (speaker.available) {
        IconButton({
            spoke[0] = true
            speaker.speak(word, entryRegions) { currentFailure.value() }
        }) { Icon(Icons.Speak, "Say it") }
    }
}
