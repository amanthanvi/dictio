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
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.IconToggleButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.retain.retain
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.runtime.toMutableStateList
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.coroutines.launch

/** A word that was opened. [stay] keeps a form such as "went" on its own page. */
data class Route(val word: String, val stay: Boolean = false)

val TrailSaver = listSaver<SnapshotStateList<Route>, String>(
    save = { trail -> trail.map { (if (it.stay) "=" else "-") + it.word } },
    restore = { saved -> saved.map { Route(it.drop(1), it.startsWith("=")) }.toMutableStateList() },
)

internal class ReaderNavigation(
    search: Search,
    trail: SnapshotStateList<Route>,
    preview: MutableState<String?>,
    wide: State<Boolean>,
) {
    val drillIn: (String, Boolean) -> Unit = { word, stay ->
        search.onReaderNavigation()
        if (trail.isEmpty() && wide.value) {
            preview.value?.let { trail += Route(it) }
        }
        // A double tap is one tap.
        val next = Route(word, stay)
        if (trail.lastOrNull() != next) trail += next
    }

    val back: () -> Unit = {
        search.onReaderNavigation()
        if (!wide.value || trail.size > 1) trail.removeLastOrNull()
        if (!wide.value && trail.isEmpty()) preview.value = null
    }
}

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
        library.finishChanges()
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
internal fun Main(onRegisterShortcuts: (((DictioShortcut) -> Boolean)?) -> Unit = {}) {
    val context = LocalContext.current
    val app = context.dictioApp
    val trail = rememberSaveable(saver = TrailSaver) { mutableStateListOf() }
    val aboutState = rememberSaveable { mutableStateOf(false) }
    val preview = rememberSaveable { mutableStateOf<String?>(null) }
    val search = rememberSaveable(saver = retain { Search.saver() }) { Search() }
    val keyboard = LocalSoftwareKeyboardController.current

    LaunchedEffect(app) { app.prepareSearch() }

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
    val focus = LocalFocusManager.current
    val dismissKeyboard = remember(search, focus, keyboard) {
        {
            search.wantsFocus = false
            search.focused = false
            focus.clearFocus()
            keyboard?.hide()
            Unit
        }
    }
    val dismiss = rememberUpdatedState(dismissKeyboard)

    // Picking from the list replaces what is open. A word inside an entry opens on top of it.
    val select: (String) -> Unit = remember(trail, aboutState, search) {
        { word: String ->
            dismiss.value()
            search.holdsPreview = false
            preview.value = null
            val next = Route(word)
            aboutState.value = false
            if (trail.firstOrNull() != next) {
                trail.clear()
                trail += next
            } else if (trail.size > 1) {
                trail.removeRange(1, trail.size)
            }
        }
    }
    val navigation = remember(search, trail, preview, isWide) {
        ReaderNavigation(search, trail, preview, isWide)
    }
    val openSearch = remember(trail, aboutState, search) {
        {
            aboutState.value = false
            // A wide window already has a search field beside the reader.
            // Focusing it must not dismiss the selected passage.
            if (!isWide.value) {
                preview.value = null
                trail.clear()
            }
            search.query = ""
            search.result = null
            search.wantsFocus = true
        }
    }
    val openAbout = remember(aboutState, search) {
        {
            dismiss.value()
            aboutState.value = true
        }
    }
    val closeAbout = remember(aboutState, search) {
        {
            search.onReaderNavigation()
            aboutState.value = false
        }
    }
    val handleShortcut: (DictioShortcut) -> Boolean = remember(trail, aboutState, search, openSearch, closeAbout, navigation, pageFor, app) {
        { shortcut: DictioShortcut ->
            when (shortcut) {
                DictioShortcut.FOCUS_SEARCH -> {
                    if (trail.isNotEmpty() || aboutState.value) openSearch() else search.wantsFocus = true
                    true
                }
                DictioShortcut.TOGGLE_SAVE -> {
                    val route = trail.lastOrNull() ?: preview.value?.takeIf { isWide.value }?.let { Route(it) }
                    if (aboutState.value || route == null || !app.library.ready) {
                        false
                    } else {
                        val word = pageFor(route)?.libraryWord
                        if (word != null) {
                            val library = app.library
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
                            navigation.back()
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
    val background = MaterialTheme.colorScheme.background
    val rootModifier = remember(background, handleShortcut) {
        Modifier
            .fillMaxSize()
            .background(background)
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
    }

    TransferNoticeDialog(app.transfers)
    StorageIssueHost(app = app, modifier = rootModifier) {
        MainContent(
            preview = preview,
            wide = wide,
            trail = trail,
            aboutState = aboutState,
            search = search,
            pageFor = pageFor,
            speaker = speaker,
            select = select,
            drillIn = navigation.drillIn,
            back = navigation.back,
            openSearch = openSearch,
            openAbout = openAbout,
            closeAbout = closeAbout,
            dismissKeyboard = dismissKeyboard,
        )
    }
}

/** Keep the reader and its state mounted when a storage warning appears. */
@Composable
private fun StorageIssueHost(
    app: DictioApp,
    modifier: Modifier,
    content: @Composable () -> Unit,
) {
    val library = app.library
    val notice = library.storageNotice?.takeIf { it.message.isNotBlank() }
    Column(modifier) {
        val bodyModifier = if (notice != null) {
            val topInsets = WindowInsets.statusBars.union(WindowInsets.displayCutout)
                .only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
            key(notice) {
                StorageIssueBanner(
                    message = notice.message,
                    onDismiss = notice::dismiss,
                    modifier = Modifier
                        .windowInsetsPadding(topInsets)
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                )
            }
            Modifier.weight(1f).consumeWindowInsets(topInsets)
        } else {
            Modifier.weight(1f)
        }
        Box(bodyModifier.fillMaxWidth()) {
            content()
        }
    }
}

@Composable
private fun MainContent(
    preview: MutableState<String?>,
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
    dismissKeyboard: () -> Unit,
) {
    val app = LocalContext.current.dictioApp
    val about = aboutState.value
    val holder = rememberSaveableStateHolder()
    // Back can land on a passive preview while folded. Once the sidebar is
    // visible, let that same page follow the next query again. Its saveKey
    // stays the same so neither the passage nor the tray is remounted.
    if (wide && preview.value != null && trail.singleOrNull()?.word == preview.value) {
        SideEffect {
            search.holdsPreview = true
            trail.clear()
        }
    }
    if (trail.isEmpty() && !about) {
        if (wide) PreviewSelection(search, app, pageFor, preview)
        else SideEffect {
            search.holdsPreview = false
            preview.value = null
        }
    }
    // Hoist all three list positions above the width split. A saveable
    // provider cannot transfer a live state across branches in one frame.
    val positions = rememberSearchPositions(search)
    val savedPickers = rememberSavedPickers(app)
    // Scaffold disposes the old field before composing its replacement.
    // Capture focus before that teardown can report a spurious blur.
    val restoreFocus = remember(wide, search) { search.focused }
    LaunchedEffect(wide) {
        if (restoreFocus && !about && (wide || trail.isEmpty())) search.wantsFocus = true
    }
    val pages = destinations(wide, trail.toList(), about, preview.value)
    val selected = if (wide && !about && preview.value == null) trail.singleOrNull()?.word else null
    Row(Modifier.fillMaxSize()) {
        if (wide) {
            Box(Modifier.width(360.dp)) {
                holder.SaveableStateProvider(SearchDestination.saveKey) {
                    SearchScreen(
                        search, selected, select, about = openAbout, inSidebar = true,
                        positions = positions, savedPickers = savedPickers,
                        preview = preview.value.takeIf { !about && trail.isEmpty() },
                    )
                }
            }
            VerticalDivider()
        }
        val detail = if (wide) {
            Modifier.imePadding().pointerInput(dismissKeyboard) {
                awaitPointerEventScope {
                    while (true) {
                        val event = awaitPointerEvent(PointerEventPass.Initial)
                        if (search.focused && event.changes.any { it.pressed && !it.previousPressed }) dismissKeyboard()
                    }
                }
            }
        } else Modifier
        ReadingStack(
            pages, holder, onBack = if (about) closeAbout else back,
            modifier = Modifier.weight(1f).fillMaxHeight().then(detail),
        ) { destination, current ->
            when (destination) {
                is Place -> EntryScreen(
                    route = destination.route,
                    pageFor = pageFor,
                    speaker = speaker,
                    back = if (wide && destination.depth == 0) null else back,
                    open = drillIn,
                    search = if (wide) null else openSearch,
                    current = current,
                    recordsVisit = !destination.passive,
                )
                TitleDestination -> TitleAndPatterns(search)
                AboutDestination -> AboutScreen(back = closeAbout)
                SearchDestination -> SearchScreen(
                    search, null, select, about = openAbout, positions = positions, savedPickers = savedPickers,
                )
            }
        }
    }
}

/** A passive preview can warm the page cache. Only an explicit visit records history. */
@Composable
private fun PreviewSelection(
    search: Search,
    app: DictioApp,
    pageFor: (Route) -> Page?,
    selection: MutableState<String?>,
) {
    if (search.holdsPreview && selection.value != null) return
    val query = search.query.trim()
    val word = if (query.isNotEmpty()) {
        val suggestions = search.result?.takeIf { it.term == query }?.suggestions
            ?: app.cache.suggestions(query)
            ?: return // Keep the last preview while a new answer is pending.
        suggestions.hits.firstOrNull()?.word
    } else {
        if (!app.library.ready) return
        if (search.shelf == Shelf.Saved) app.library.saved.firstOrNull() else app.library.recent.firstOrNull()
    }
    LaunchedEffect(word, query.isNotEmpty()) {
        if (word == null) {
            selection.value = null
        } else if (word != selection.value) {
            // Coalesce a burst before mounting an article, including the
            // first letter. The sidebar and explicit selections never wait.
            if (query.isNotEmpty()) delay(48)
            selection.value = withContext(Dispatchers.Default) { word.takeIf { pageFor(Route(it)) != null } }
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
    current: Boolean,
    recordsVisit: Boolean,
) {
    val context = LocalContext.current
    val app = context.dictioApp
    val library = context.library
    val page = remember(route, pageFor) { pageFor(route) }
    val libraryWord = page?.libraryWord
    val saveLabelWord = libraryWord?.takeIf { it != page.word }
    val article = page?.let { rememberArticleState(it) }
    val beyondHeading = remember(article) { derivedStateOf { article != null && article.list.firstVisibleItemIndex > 0 } }
    val messages = remember { SnackbarHostState() }
    val scope = rememberCoroutineScope()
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
    val isSaved = remember(libraryWord, library) {
        derivedStateOf { libraryWord != null && library.isSaved(libraryWord) }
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
    val onToggleSaved = remember(libraryWord, library, isSaved) {
        libraryWord?.let { word -> { library.setSaved(word, !isSaved.value) } }
    }

    if (libraryWord != null) RecordVisit(libraryWord, library, current && recordsVisit)

    Scaffold(
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(actionIconContentColor = MaterialTheme.colorScheme.onSurface),
                title = {
                    if (beyondHeading.value && page != null) Text(page.word, maxLines = 1, overflow = TextOverflow.Ellipsis)
                },
                navigationIcon = { if (back != null) IconButton(back) { Icon(Icons.Back, "Back") } },
                actions = {
                    if (page == null) return@TopAppBar
                    // The system voice knows one way to say each spelling, which would be wrong half
                    // the time for "lead", "bow", or "read".
                    if (canSpeak) SpeakButton(page.word, speechRegions, speaker, current, onSpeechFailure)
                    IconButton(onShare!!) { Icon(Icons.Share, "Share") }
                    if (search == null && article != null) {
                        SaveButton(library.ready, isSavedProvider, onToggleSaved!!, word = saveLabelWord)
                        SectionMenu(article)
                    }
                },
            )
        },
        bottomBar = {
            if (search != null && article != null) {
                ReadingBar(article, search) {
                    SaveButton(library.ready, isSavedProvider, onToggleSaved!!, word = saveLabelWord)
                }
            }
        },
        snackbarHost = { SnackbarHost(messages) },
    ) { inner ->
        if (page == null || article == null) {
            Text("“${route.word}” is not in this edition", Modifier.padding(inner).padding(20.dp))
            return@Scaffold
        }
        val currentOpen = rememberUpdatedState(open)
        val reader = remember(page.word, app, messages, scope) {
            Reader(
                open = { word, stay -> currentOpen.value(word, stay) },
                resolve = { text, start ->
                    val found = app.lexicon.resolve(text, start)
                    if (found == null || found == page.word) {
                        val message = if (found == null) "No entry for “$text”" else "“$found” is already open"
                        scope.launch {
                            messages.currentSnackbarData?.dismiss()
                            messages.showSnackbar(message)
                        }
                        null
                    } else {
                        found
                    }
                },
                onCopied = onCopied,
            )
        }
        EntryPage(page, isSaved = isSavedProvider, reader = reader, padding = inner, article = article, menuInHeader = false)
    }
}

@Composable
internal fun SaveButton(ready: Boolean, isSaved: () -> Boolean, onClick: () -> Unit, word: String? = null) {
    val saved = isSaved()
    val label = when {
        word == null -> if (saved) "Remove highlight" else "Highlight and save"
        saved -> "Remove highlight from $word"
        else -> "Highlight and save $word"
    }
    val colors = MaterialTheme.colorScheme
    IconToggleButton(
        checked = saved, onCheckedChange = { onClick() }, enabled = ready,
        colors = IconButtonDefaults.iconToggleButtonColors(
            contentColor = colors.onSurface, checkedContainerColor = colors.onSurface, checkedContentColor = colors.surface,
        ),
    ) {
        Icon(Icons.Highlight, label)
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
    private var offlineVoiceCandidates: List<VoiceCandidate> = emptyList()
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
            val filtered = pairs.filter { (_, c) ->
                c.language.equals("en", ignoreCase = true) && c.offline && c.installed
            }
            offlineVoices = filtered
            offlineVoiceCandidates = filtered.map { it.second }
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
            val desired = selectOfflineVoice(offlineVoiceCandidates, preferredLocales, entryRegions)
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
                offlineVoiceCandidates = emptyList()
                defaultVoice = null
                currentVoiceName = null
                handler.looper.quitSafely()
            }
        }
    }
}

/** Says the word with the phone's own speech engine. Hidden if there is no English voice offline. */
@Composable
private fun SpeakButton(
    word: String,
    entryRegions: Set<String>,
    speaker: Speaker,
    active: Boolean,
    onFailure: () -> Unit,
) {
    val spoke = remember(word) { booleanArrayOf(false) }
    val currentFailure = rememberUpdatedState(onFailure)
    LaunchedEffect(speaker, active) { if (active) speaker.warmUp() }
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
