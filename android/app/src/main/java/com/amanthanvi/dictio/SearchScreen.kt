package com.amanthanvi.dictio

import androidx.compose.foundation.combinedClickable
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.InputTransformation
import androidx.compose.foundation.text.input.KeyboardActionHandler
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.setTextAndPlaceCursorAtEnd
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CenterAlignedTopAppBar
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.withContext

enum class Shelf(val label: String) { Recent("Recent"), Saved("Saved") }

// One running wildcard scan. Queued, superseded edits are cancelled by the
// controller before reaching native code. Prefixes keep the normal dispatcher.
private val patternDispatcher = Dispatchers.Default.limitedParallelism(1)

private const val SHELF_WINDOW_SIZE = 40
private const val SHELF_WINDOW_STEP = 8

private val SearchKeyboardOptions = KeyboardOptions(
    KeyboardCapitalization.None,
    autoCorrectEnabled = false,
    imeAction = ImeAction.Search,
)
private val SearchPlaceholder: @Composable () -> Unit = { Text("Look up a word") }
private val SearchLeadingIcon: @Composable () -> Unit = { Icon(Icons.Search, null) }

/** What the search screen shows. It is kept above the layouts, so that folding a phone changes neither. */
class Search(query: String = "", shelf: Shelf = Shelf.Recent) {
    // Back belongs to the passage the reader came from, even if the list
    // changed while following a link. Resume previews on the next edit.
    internal var holdsPreview by mutableStateOf(false)
    private var activeController: SearchController? = null

    // The field, Control-F and the wide title page all edit this same query.
    // A pending Return can finish before the next composition sees an edit.
    internal fun connect(controller: SearchController): () -> Unit {
        activeController = controller
        syncEdit()
        controller.onQueryChanged(query)
        return {
            if (activeController === controller) activeController = null
            controller.dispose()
        }
    }

    // A preview and a nested passage both have no selected row. Notify at the
    // action so we cancel only a Return that came before it, even within a frame.
    internal fun onReaderNavigation() {
        syncEdit()
        activeController?.onSelectionChanged(null)
    }

    /** The shelf can still be on screen, and in use, while Return waits. */
    internal fun cancelPendingSubmit() { activeController?.cancelPendingSubmit() }

    // A hardware Backspace must see the live cursor, including before the
    // first typed character has made it through a frame.
    internal val editor = TextFieldState(query)
    private var lastEdit = query
    private var edited = false
    internal val edits = InputTransformation {
        // An IME can change the query and change it back in one turn. Track
        // that fact only. The controller reads the committed text below.
        if (!originalText.contentEquals(asCharSequence())) edited = true
    }
    var query: String
        get() = editor.text.toString()
        set(value) {
            if (value != query) editor.setTextAndPlaceCursorAtEnd(value)
            if (value.isEmpty()) editor.undoState.clearHistory()
            syncEdit()
        }

    private fun hasPendingEdit(text: String) = edited || lastEdit != text

    internal fun syncEdit() {
        val current = query
        if (!hasPendingEdit(current)) return
        edited = false
        lastEdit = current
        holdsPreview = false
        activeController?.cancelPendingSubmit()
        activeController?.onQueryChanged(current)
    }

    internal val canClear by derivedStateOf { editor.text.isNotEmpty() }
    internal val hasQuery by derivedStateOf { this.query.isNotBlank() }
    private var currentShelf by mutableStateOf(shelf)
    var shelf: Shelf
        get() = currentShelf
        set(value) {
            if (value != currentShelf) {
                holdsPreview = false
                activeController?.cancelPendingSubmit()
            }
            currentShelf = value
        }
    // Keep the answer while an entry covers the list. Never put it in the saved state bundle.
    internal val resultPosition = LazyListState()
    // After recreation the position can outlive the answer it belonged to.
    private var positionTerm: String? = null
    private var displayed by mutableStateOf<SearchResult?>(null)
    var result: SearchResult?
        get() = displayed
        set(next) {
            // Reset before the new rows are measured, including when New
            // search clears the answer while an article covers the list.
            if (positionTerm != null && positionTerm != next?.term &&
                (resultPosition.firstVisibleItemIndex != 0 || resultPosition.firstVisibleItemScrollOffset != 0 ||
                    resultPosition.isScrollInProgress)
            ) resultPosition.requestScrollToItem(0)
            positionTerm = next?.term
            displayed = next
        }
    /** Set to put the cursor in the field, which clears it again. */
    var wantsFocus by mutableStateOf(true)
    internal var focused = false
    internal var asksToClear by mutableStateOf(false)
    internal var showPatterns by mutableStateOf(true)

    companion object {
        // A saved edit and both ends of a selection must fit between code points.
        private fun String.boundary(index: Int): Int {
            val end = index.coerceIn(0, length)
            return if (end > 0 && this[end - 1].isHighSurrogate()) end - 1 else end
        }

        private fun String.savedQuery() = take(boundary(320))

        // Retain this saver for one Activity across configuration changes.
        // A partially typed edit may still show the previous answer. Keep
        // that answer out of the bundle and out of other search windows.
        fun saver(): Saver<Search, Any> {
            var previous: SearchResult? = null
            return listSaver<Search, String>(
                save = { search ->
                    // A pending edit leaves the old answer visible. Only carry
                    // its position over if it belongs to the query we restore.
                    val current = search.query
                    val query = current.savedQuery()
                    // Saving can run before the field observer has released a pinned preview.
                    val hold = search.holdsPreview && query == current && !search.hasPendingEdit(current)
                    val selection = search.editor.selection
                    previous = search.result?.takeIf { query.isNotBlank() && it.term != query.trim() }
                    val position = search.resultPosition.takeIf { search.positionTerm == query.trim() }
                    listOf(
                        query, search.shelf.name, (search.focused || search.wantsFocus).toString(),
                        search.asksToClear.toString(), search.showPatterns.toString(), hold.toString(),
                        (position?.firstVisibleItemIndex ?: 0).toString(),
                        (position?.firstVisibleItemScrollOffset ?: 0).toString(),
                        selection.start.toString(), selection.end.toString(),
                    )
                },
                restore = { saved ->
                    val shelf = Shelf.entries.firstOrNull { it.name == saved.getOrNull(1) } ?: Shelf.Recent
                    val text = saved.firstOrNull().orEmpty().savedQuery()
                    fun offset(at: Int) = text.boundary(saved.getOrNull(at)?.toIntOrNull() ?: text.length)
                    Search(text, shelf).apply {
                        editor.edit { selection = TextRange(offset(8), offset(9)) }
                        result = previous
                        previous = null
                        wantsFocus = saved.getOrNull(2).toBoolean()
                        asksToClear = saved.getOrNull(3).toBoolean()
                        showPatterns = saved.getOrNull(4) != "false"
                        holdsPreview = saved.getOrNull(5).toBoolean()
                        val index = saved.getOrNull(6)?.toIntOrNull() ?: 0
                        val offset = saved.getOrNull(7)?.toIntOrNull() ?: 0
                        if (index > 0 || offset > 0) {
                            positionTerm = query.trim()
                            resultPosition.requestScrollToItem(index, offset)
                        }
                    }
                },
            )
        }
    }
}

internal class SearchPositions(val recent: LazyListState, val saved: LazyListState, val results: LazyListState)

@Composable
internal fun rememberSearchPositions(search: Search): SearchPositions {
    val recent = rememberLazyListState()
    val saved = rememberLazyListState()
    val results = search.resultPosition
    return remember(recent, saved, results) { SearchPositions(recent, saved, results) }
}

/** A passive preview is distinct from an explicit sidebar selection. */
@Composable
internal fun SearchScreen(
    search: Search, selected: String?, open: (String) -> Unit, about: () -> Unit, inSidebar: Boolean = false,
    positions: SearchPositions = rememberSearchPositions(search), preview: String? = null,
    savedPickers: SavedPickers = rememberSavedPickers(LocalContext.current.dictioApp),
) {
    val context = LocalContext.current
    val app = context.dictioApp
    val library = context.library
    val cache = app.cache
    val focus = remember { FocusRequester() }
    val scope = rememberCoroutineScope()
    val currentOpen = rememberUpdatedState(open)
    val menuOpen = remember { mutableStateOf(false) }
    val hasQuery = search.hasQuery
    val messages = remember { SnackbarHostState() }
    var removed by remember { mutableStateOf<Library.SavedRemoval?>(null) }
    val canUndo = removed?.let { search.shelf == Shelf.Saved && !hasQuery && !library.isSaved(it.word) } == true
    LaunchedEffect(removed, canUndo) {
        val removal = removed ?: return@LaunchedEffect
        if (canUndo && messages.showSnackbar(
                "Removed “${removal.word}”", actionLabel = "Undo", duration = androidx.compose.material3.SnackbarDuration.Short,
            ) == SnackbarResult.ActionPerformed
        ) removal.undo()
        removed = null
    }

    // Restore warm results immediately after configuration changes without storing them in the bundle.
    val initialResult = remember(search, cache) {
        search.result ?: search.query.trim().takeIf { it.isNotEmpty() }?.let { term ->
            cache.suggestions(term)?.let { SearchResult(term, it) }
        }
    }
    var appliedInitial by remember(search) { mutableStateOf(search.result != null || initialResult == null) }

    // Most searches take microseconds. Patterns and misspellings scan the whole index, so none of
    // them run on the main thread. Cached prefixes resolve immediately and old results stay until
    // uncached ones arrive.
    val controller = remember(search, app, scope) {
        SearchController(
            scope = scope,
            // The pattern dispatcher runs one scan. Don't occupy both
            // controller slots when one scan is merely waiting its turn.
            maxPatterns = 1,
            syncInput = search::syncEdit,
            suggest = { query ->
                val dispatcher = if ('*' in query || '?' in query) patternDispatcher else Dispatchers.Default
                withContext(dispatcher) {
                    app.lexicon.suggest(query).also { cache.putSuggestions(query, it) }
                }
            },
            onOpen = { word ->
                search.result?.suggestions?.hits?.firstOrNull { it.word == word }?.let(cache::putRow)
                currentOpen.value(word)
            },
            onResult = { search.result = it },
            initialResult = initialResult,
            cached = cache::suggestions,
        )
    }
    DisposableEffect(search, controller) {
        onDispose(search.connect(controller))
    }
    LaunchedEffect(search, controller) {
        // A shortcut can publish a query and the IME can erase it before
        // collection. A flow of text alone would drop that return to empty.
        snapshotFlow {
            search.editor.text
            Any()
        }.collect { search.syncEdit() }
    }
    SideEffect {
        if (!appliedInitial) {
            appliedInitial = true
            if (search.result == null && initialResult != null && search.query.trim() == initialResult.term) {
                search.result = initialResult
            }
        }
    }

    val openResult: (String) -> Unit = remember(controller, search, cache) {
        { word ->
            search.result?.suggestions?.hits?.firstOrNull { it.word == word }?.let(cache::putRow)
            controller.onSelectionChanged(word)
            currentOpen.value(word)
        }
    }
    val trySearch: (String) -> Unit = remember(search) {
        { pattern ->
            search.query = pattern
            search.wantsFocus = true
        }
    }

    Scaffold(
        modifier = if (inSidebar) Modifier.imePadding() else Modifier,
        snackbarHost = { SnackbarHost(messages) },
        topBar = {
            // A menu tap can arrive after Return but before the field redraws.
            // Keep its anchor until the reader has chosen or dismissed it.
            val showShelf = !hasQuery || menuOpen.value
            if (inSidebar) {
                val insets = WindowInsets.systemBars.union(WindowInsets.displayCutout)
                    .only(WindowInsetsSides.Top + WindowInsetsSides.Start)
                Column(Modifier.windowInsetsPadding(insets)) {
                    SearchInput(search, controller, focus, inSidebar = true)
                    if (showShelf) SearchTopBar(search, controller, savedPickers, menuOpen, about)
                }
            } else if (showShelf) {
                SearchTopBar(search, controller, savedPickers, menuOpen, about)
            }
        },
        bottomBar = {
            if (!inSidebar) {
                Column {
                    HorizontalDivider()
                    SearchInput(search, controller, focus, inSidebar = false)
                }
            }
        },
    ) { inner ->
        SearchBody(
            search = search,
            hasQuery = hasQuery,
            inSidebar = inSidebar,
            fallbackResult = if (!appliedInitial) initialResult else null,
            selected = selected,
            preview = preview,
            positions = positions,
            padding = inner,
            open = openResult,
            trySearch = trySearch,
            didRemove = { removed = it },
        )
    }
    if (search.asksToClear) {
        AlertDialog(
            { search.asksToClear = false },
            confirmButton = {
                TextButton({
                    search.holdsPreview = false
                    library.clearRecent()
                    search.asksToClear = false
                }) { Text("Clear history") }
            },
            dismissButton = { TextButton({ search.asksToClear = false }) { Text("Cancel") } },
            title = { Text("Clear all recent words?") },
            text = { Text("Your saved words will stay in Saved.") },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SearchTopBar(
    search: Search,
    controller: SearchController,
    pickers: SavedPickers,
    menuOpen: MutableState<Boolean>,
    about: () -> Unit,
) {
    val app = LocalContext.current.dictioApp
    val library = app.library
    val shelf = search.shelf
    val hasRecent by remember(library) { derivedStateOf { library.recent.isNotEmpty() } }
    val chooseShelf = remember(search) { { next: Shelf -> search.shelf = next } }
    CenterAlignedTopAppBar(
        title = { ShelfPicker(shelf, chooseShelf) },
        navigationIcon = {
            if (shelf == Shelf.Recent && hasRecent) {
                TextButton(
                    onClick = {
                        controller.cancelPendingSubmit()
                        search.asksToClear = true
                    },
                    modifier = Modifier.semantics { contentDescription = "Clear recent words" },
                ) {
                    Text("Clear")
                }
            } else if (shelf == Shelf.Saved) {
                SavedMenu(library, app, pickers, menuOpen, controller::cancelPendingSubmit)
            }
        },
        actions = {
            IconButton({
                controller.cancelPendingSubmit()
                about()
            }) { Icon(Icons.Info, "About Dictio") }
        },
    )
}

@Composable
private fun SearchInput(
    search: Search,
    controller: SearchController,
    focus: FocusRequester,
    inSidebar: Boolean,
) {
    val keyboard = LocalSoftwareKeyboardController.current
    // This lives beside the field, because Scaffold composes its bars later than its caller,
    // and a request for focus before then is lost.
    LaunchedEffect(search.wantsFocus) {
        if (search.wantsFocus) {
            focus.requestFocus()
            keyboard?.show()
            search.wantsFocus = false
        }
    }
    val onSubmit = remember(search, controller) {
        KeyboardActionHandler {
            search.syncEdit()
            controller.submit(search.query)
        }
    }
    val modifier = remember(focus, search) {
        Modifier.focusRequester(focus).onFocusChanged { search.focused = it.isFocused }
            // Hardware undo and redo bypass the input transformation.
            .onPreviewKeyEvent { search.syncEdit(); false }
    }
    SearchField(search, modifier, inSidebar, onSubmit)
}

@Composable
private fun SearchBody(
    search: Search,
    hasQuery: Boolean,
    inSidebar: Boolean,
    fallbackResult: SearchResult?,
    selected: String?,
    preview: String?,
    positions: SearchPositions,
    padding: PaddingValues,
    open: (String) -> Unit,
    trySearch: (String) -> Unit,
    didRemove: (Library.SavedRemoval) -> Unit,
) {
    if (!hasQuery) {
        val list = if (search.shelf == Shelf.Saved) positions.saved else positions.recent
        ShelfList(search, list, selected, preview, padding, open, didRemove, trySearch, inSidebar)
        return
    }
    val current = search.result ?: fallbackResult
    if (current != null) {
        Results(current, selected, preview, positions.results, inSidebar, padding, open, trySearch)
    } else {
        // Skip the animated bar when the first lookup crosses a single frame.
        var slow by remember { mutableStateOf(false) }
        LaunchedEffect(Unit) {
            delay(120)
            slow = true
        }
        if (slow) LinearProgressIndicator(Modifier.padding(padding).fillMaxWidth())
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ShelfPicker(shelf: Shelf, choose: (Shelf) -> Unit) {
    SingleChoiceSegmentedButtonRow {
        Shelf.entries.forEachIndexed { n, s ->
            SegmentedButton(s == shelf, { choose(s) }, SegmentedButtonDefaults.itemShape(n, Shelf.entries.size), icon = {}) {
                Text(s.label)
            }
        }
    }
}

/** At the bottom, next to the keyboard and within reach of a thumb. */
@Composable
private fun SearchField(
    search: Search, modifier: Modifier, inSidebar: Boolean, submit: KeyboardActionHandler,
) {
    val clear = remember(search) { { search.query = "" } }
    val edges = if (inSidebar) Modifier else Modifier.windowInsetsPadding(
        WindowInsets.systemBars.union(WindowInsets.displayCutout)
            .only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom),
    ).imePadding()
    Box(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.background).then(edges), Alignment.Center) {
        TextField(
            search.editor,
            modifier.widthIn(max = 640.dp).fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
            placeholder = SearchPlaceholder,
            leadingIcon = SearchLeadingIcon,
            trailingIcon = { if (search.canClear) IconButton(clear) { Icon(Icons.Close, "Clear") } },
            inputTransformation = search.edits,
            lineLimits = TextFieldLineLimits.SingleLine,
            shape = CircleShape,
            colors = TextFieldDefaults.colors(
                focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent,
                focusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
                unfocusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
            ),
            keyboardOptions = SearchKeyboardOptions,
            onKeyboardAction = submit,
        )
    }
}

/**
 * Reuse text layout at the same list position while typing. Once a press
 * starts, replacing the word must also cancel the old click or long press.
 * Observe before children consume input. This counter isn't Compose state
 * because a press must not trigger recomposition or cancel itself.
 */
private class ResultPresses {
    var generation = 0
        private set

    val observer = Modifier
        .pointerInput(this) {
            awaitPointerEventScope {
                while (true) {
                    if (awaitPointerEvent(PointerEventPass.Initial).type == PointerEventType.Press) generation++
                }
            }
        }
        .onPreviewKeyEvent {
            generation++
            false
        }
}

@Composable
private fun Results(
    current: SearchResult, selected: String?, preview: String?, list: LazyListState, inSidebar: Boolean,
    padding: PaddingValues, open: (String) -> Unit, trySearch: (String) -> Unit,
) {
    val library = LocalContext.current.library
    val (term, results) = current
    val presses = remember { ResultPresses() }
    LazyColumn(
        Modifier.fillMaxSize().padding(padding).then(presses.observer),
        list,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (results.hits.isEmpty()) {
            item(key = "\u0000empty", contentType = "notes") {
                Notes {
                    Text("No entry for “${term.take(80)}”", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text("Check the spelling or try a pattern.")
                    PatternExamples(trySearch)
                }
            }
        }
        itemsIndexed(
            results.hits,
            contentType = { index, _ -> if (index == 0) "answer" else "hit" },
        ) { index, hit ->
            // Keep this key until the word changes after a press.
            val generation = remember(hit.word) { presses.generation }
            key(generation) {
                val first = index == 0
                val saved by remember(hit.word, library) { derivedStateOf { library.isSaved(hit.word) } }
                val onOpen = remember(hit.word, open) { { open(hit.word) } }
                HitRow(
                    hit, first = first && !inSidebar, sidebarAnswer = first && inSidebar, saved = saved, selected = hit.word == selected,
                    preview = hit.word == preview, guess = first && results.guess, open = onOpen,
                )
            }
        }
    }
}

@Composable
private fun ShelfList(
    search: Search,
    list: LazyListState,
    selected: String?,
    preview: String?,
    padding: PaddingValues,
    open: (String) -> Unit,
    didRemove: (Library.SavedRemoval) -> Unit,
    trySearch: (String) -> Unit,
    inSidebar: Boolean,
) {
    val context = LocalContext.current
    val app = context.dictioApp
    val library = context.library
    val cache = app.cache
    if (!library.ready) return
    val shelf = search.shelf
    val words = if (shelf == Shelf.Saved) library.saved else library.recent
    var revision by remember(cache) { mutableIntStateOf(0) }

    // Batch-resolve only visible and near-visible uncached rows in a single native lookup,
    // avoiding per-row coroutine storms and blank gloss flicker across Back or tab switches.
    LaunchedEffect(words, list, cache, app.cacheEpoch) {
        if (words.isEmpty()) return@LaunchedEffect
        snapshotFlow { (list.firstVisibleItemIndex / SHELF_WINDOW_STEP) * SHELF_WINDOW_STEP }
            .distinctUntilChanged()
            .collect { windowStart ->
                val missing = cache.missingRows(words, windowStart, SHELF_WINDOW_SIZE)
                if (missing.isEmpty()) return@collect
                val loaded = withContext(Dispatchers.Default) { app.lexicon.rows(missing) }
                cache.putRows(missing, loaded)
                revision++
            }
    }

    LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = padding, horizontalAlignment = Alignment.CenterHorizontally) {
        if (words.isEmpty()) {
            item(key = "\u0000empty.${shelf.name}", contentType = "empty") {
                EmptyShelf(search, !library.recordsRecent, inSidebar, trySearch)
            }
        }
        items(words, key = { it }, contentType = { "shelf" }) { word ->
            // Subscribe to revision only while this row is uncached so later scroll batches skip resolved rows.
            val cached = cache.row(word).let { current ->
                if (current is Cached.Found) current else {
                    revision
                    cache.row(word)
                }
            }
            val missingFromEdition = cached is Cached.Found && cached.value == null
            val hit = when (cached) {
                is Cached.Found -> cached.value ?: Hit(word, gloss = "Not in this edition")
                Cached.Miss -> Hit(word, gloss = " ")
            }
            val saved by remember(word, library) { derivedStateOf { library.isSaved(word) } }
            val onRemove: () -> Unit = remember(shelf, word, library, didRemove, search, preview) {
                {
                    search.cancelPendingSubmit()
                    if (word == preview) search.holdsPreview = false
                    if (shelf == Shelf.Saved) {
                        library.removeSaved(word)?.let(didRemove)
                    } else library.removeRecent(word)
                }
            }
            val onOpen = remember(word, open, missingFromEdition) {
                if (missingFromEdition) null else ({ open(word) })
            }
            HitRow(
                hit, first = false, saved = saved, selected = word == selected, preview = word == preview,
                remove = onRemove, fromSaved = shelf == Shelf.Saved,
                open = onOpen,
            )
        }
    }
}

/** The first match is large enough to be the answer. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HitRow(
    hit: Hit, first: Boolean, saved: Boolean, selected: Boolean, preview: Boolean, guess: Boolean = false,
    sidebarAnswer: Boolean = false, remove: (() -> Unit)? = null, fromSaved: Boolean = false, open: (() -> Unit)?,
) {
    val faint = if (selected || preview) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant
    val context = LocalContext.current
    val library = context.library
    var menu by remember(hit.word) { mutableStateOf(false) }
    val saveLabel = if (saved) "Remove highlight" else "Highlight and save"
    @Composable fun saveButton() {
        SaveButton(library.ready, { saved }, { library.setSaved(hit.word, !saved) }, hit.word)
    }
    Row(
        Modifier.widthIn(max = 640.dp).fillMaxWidth()
            .background(when {
                selected -> MaterialTheme.colorScheme.surfaceContainerHighest
                preview -> MaterialTheme.colorScheme.surfaceContainer
                else -> Color.Transparent
            })
            .combinedClickable(enabled = open != null, onLongClickLabel = "Word options", onLongClick = { menu = true }) { open?.invoke() }
            .semantics(mergeDescendants = true) {
                if (selected) this.selected = true
                customActions = buildList {
                    if (remove != null) add(CustomAccessibilityAction("Remove") { remove(); true })
                    else if (library.ready) add(CustomAccessibilityAction(saveLabel) { library.setSaved(hit.word, !saved); true })
                    add(CustomAccessibilityAction("Copy word") { copyPlainText(context, "word", hit.word) })
                }
            },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(
            Modifier.weight(1f).padding(start = 20.dp, end = if (remove == null && !sidebarAnswer) 20.dp else 0.dp, top = if (first) 12.dp else 10.dp, bottom = if (first) 14.dp else 10.dp),
            Arrangement.spacedBy(if (first) 6.dp else 3.dp),
        ) {
            if (menu) {
                DropdownMenu(expanded = true, onDismissRequest = { menu = false }) {
                    DropdownMenuItem(text = { Text(saveLabel) }, enabled = library.ready, onClick = {
                        menu = false
                        if (fromSaved && remove != null) remove() else library.setSaved(hit.word, !saved)
                    })
                    DropdownMenuItem(text = { Text("Copy word") }, onClick = {
                        menu = false
                        copyPlainText(context, "word", hit.word)
                    })
                }
            }
            if (guess) Text("Did you mean…", style = MaterialTheme.typography.bodyMedium, color = faint)
            if (first) {
                Row(Modifier.fillMaxWidth()) {
                    LinkedHeadword(
                        hit.word, 36.sp, saved, Modifier.weight(1f).heightIn(min = 48.dp),
                        Modifier.semantics { heading() }, faint,
                    )
                    saveButton()
                }
                AnswerDetails(hit)
            } else FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Headword(hit.word, 18.sp, saved, Modifier.alignByBaseline())
                Text(hit.pos, Modifier.alignByBaseline(), faint, style = MaterialTheme.typography.bodySmall)
            }
            Text(
                hit.gloss,
                color = if (first) MaterialTheme.colorScheme.onSurface else faint,
                style = if (first) MaterialTheme.typography.bodyLarge else MaterialTheme.typography.bodyMedium,
                maxLines = if (first || LocalDensity.current.fontScale > 1.35f) Int.MAX_VALUE else 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (sidebarAnswer) saveButton()
        if (remove != null) IconButton(remove) { Icon(Icons.Close, "Remove ${hit.word}", tint = faint) }
    }
    val divider = Modifier.widthIn(max = 640.dp).padding(horizontal = 20.dp)
    if (first) HorizontalDivider(divider, thickness = 1.5.dp, color = MaterialTheme.colorScheme.onSurface)
    else HorizontalDivider(divider)
}

@Composable
private fun AnswerDetails(hit: Hit) {
    FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        if (hit.pos.isNotEmpty()) Text(hit.pos, Modifier.alignByBaseline(), fontWeight = FontWeight.Medium, style = MaterialTheme.typography.bodyMedium)
        hit.ipa?.let { Text(it, Modifier.alignByBaseline(), MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium) }
    }
}

@Composable
private fun Notes(content: @Composable () -> Unit) {
    Column(Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(20.dp), Arrangement.spacedBy(16.dp)) { content() }
}

@Composable
internal fun TitlePage(paused: Boolean = false) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Headword("Dictio", 44.sp, false, Modifier.semantics { heading() })
        val count = LocalContext.current.lexicon.edition.headwords
        Text(
            if (paused) "Recent words are paused." else remember(count) { "%,d English words and phrases".format(count) },
            style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
internal fun TitleAndPatterns(search: Search) {
    Column(
        Modifier.fillMaxSize().safeDrawingPadding().verticalScroll(rememberScrollState())
            .padding(horizontal = 40.dp, vertical = 64.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Column(Modifier.widthIn(max = 480.dp), Arrangement.spacedBy(24.dp)) {
            TitlePage()
            PatternExamples { pattern ->
                search.query = pattern
                search.wantsFocus = true
            }
        }
    }
}

@Composable
private fun EmptyShelf(search: Search, paused: Boolean, inSidebar: Boolean, trySearch: (String) -> Unit) {
    val faint = MaterialTheme.colorScheme.onSurfaceVariant
    Column(Modifier.widthIn(max = 480.dp).fillMaxWidth().padding(horizontal = 20.dp, vertical = 24.dp), Arrangement.spacedBy(12.dp)) {
        when {
            search.shelf == Shelf.Saved -> {
                Text("Saved words", Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                Text("Tap the highlighter beside a word to save it here.", color = faint)
            }
            inSidebar -> Text(if (paused) "Recent words are paused." else "Words you open appear here.", color = faint)
            else -> {
                TitlePage(paused)
                HorizontalDivider(Modifier.padding(top = 12.dp))
                val expanded = search.showPatterns
                Row(
                    Modifier.fillMaxWidth().clickable(role = Role.Button) { search.showPatterns = !expanded }
                        .heightIn(min = 48.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Search patterns", Modifier.weight(1f), fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.bodyMedium)
                    Icon(if (expanded) Icons.Collapse else Icons.Expand, if (expanded) "Collapse" else "Expand")
                }
                if (expanded) PatternExamples(trySearch)
            }
        }
    }
}

@Composable
internal fun PatternExamples(trySearch: (String) -> Unit) {
    Column {
        Example("cr?ss", "One missing letter", trySearch)
        HorizontalDivider()
        Example("*ology", "Any number of letters", trySearch)
    }
}

@Composable
private fun Example(pattern: String, meaning: String, trySearch: (String) -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable { trySearch(pattern) }.heightIn(min = 56.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        Headword(pattern, 18.sp, false, Modifier.widthIn(min = 70.dp))
        Text(meaning, Modifier.weight(1f), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
        Icon(Icons.Forward, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
