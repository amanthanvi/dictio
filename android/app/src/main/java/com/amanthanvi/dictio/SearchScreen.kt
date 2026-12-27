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
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CenterAlignedTopAppBar
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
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
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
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
    var query by mutableStateOf(query)
    var shelf by mutableStateOf(shelf)
    // Keep the answer while an entry covers the list. Never put it in the saved state bundle.
    var result by mutableStateOf<SearchResult?>(null)
    /** Set to put the cursor in the field, which clears it again. */
    var wantsFocus by mutableStateOf(true)

    companion object {
        val Saver = listSaver<Search, String>(
            save = { listOf(it.query.take(320), it.shelf.name) },
            restore = { saved ->
                val shelf = Shelf.entries.firstOrNull { it.name == saved.getOrNull(1) } ?: Shelf.Recent
                Search(saved.firstOrNull().orEmpty().take(320), shelf).apply { wantsFocus = false }
            },
        )
    }
}

/** [selected] is the word open beside the list. */
@Composable
fun SearchScreen(search: Search, selected: String?, open: (String) -> Unit, about: () -> Unit) {
    val context = LocalContext.current
    val app = context.dictioApp
    val library = context.library
    val cache = app.cache
    val focus = remember { FocusRequester() }
    val scope = rememberCoroutineScope()
    val currentOpen = rememberUpdatedState(open)
    val currentAbout = rememberUpdatedState(about)
    val hasQuery by remember(search) { derivedStateOf { search.query.isNotBlank() } }
    val messages = remember { SnackbarHostState() }
    var removed by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(removed, search.shelf, hasQuery) {
        val word = removed ?: return@LaunchedEffect
        if (search.shelf == Shelf.Saved && !hasQuery &&
            messages.showSnackbar("Removed “$word”", actionLabel = "Undo", duration = androidx.compose.material3.SnackbarDuration.Short) == SnackbarResult.ActionPerformed
        ) library.setSaved(word, true)
        removed = null
    }
    var asksToClear by rememberSaveable { mutableStateOf(false) }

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
    var observedSelected by remember(controller) { mutableStateOf(selected) }

    DisposableEffect(controller) {
        onDispose { controller.dispose() }
    }
    SideEffect {
        if (!appliedInitial) {
            appliedInitial = true
            if (search.result == null && initialResult != null && search.query.trim() == initialResult.term) {
                search.result = initialResult
            }
        }
        if (observedSelected != selected) {
            observedSelected = selected
            controller.onSelectionChanged(selected)
        }
    }

    val openResult: (String) -> Unit = remember(controller, search, cache) {
        { word ->
            search.result?.suggestions?.hits?.firstOrNull { it.word == word }?.let(cache::putRow)
            controller.onSelectionChanged(word)
            currentOpen.value(word)
        }
    }
    val openAbout: () -> Unit = remember(controller) {
        {
            controller.cancelPendingSubmit()
            currentAbout.value()
        }
    }
    val trySearch: (String) -> Unit = remember(search, controller) {
        { pattern ->
            search.query = pattern
            search.wantsFocus = true
            controller.onQueryChanged(pattern)
        }
    }
    val askClear = remember { { asksToClear = true } }

    Scaffold(
        snackbarHost = { SnackbarHost(messages) },
        topBar = {
            if (!hasQuery) SearchTopBar(search, library, app, askClear, openAbout)
        },
        bottomBar = {
            SearchBottomBar(search, controller, focus)
        },
    ) { inner ->
        SearchBody(
            search = search,
            hasQuery = hasQuery,
            fallbackResult = if (!appliedInitial) initialResult else null,
            selected = selected,
            padding = inner,
            open = openResult,
            trySearch = trySearch,
            didRemove = { removed = it },
        )
    }
    if (asksToClear) {
        AlertDialog(
            { asksToClear = false },
            confirmButton = { TextButton({ library.clearRecent(); asksToClear = false }) { Text("Clear history") } },
            dismissButton = { TextButton({ asksToClear = false }) { Text("Cancel") } },
            title = { Text("Clear all recent words?") },
            text = { Text("Your saved words will stay in Saved.") },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SearchTopBar(
    search: Search,
    library: Library,
    app: DictioApp,
    onAskClear: () -> Unit,
    onOpenAbout: () -> Unit,
) {
    val shelf = search.shelf
    val hasRecent by remember(library) { derivedStateOf { library.recent.isNotEmpty() } }
    val chooseShelf = remember(search) { { next: Shelf -> search.shelf = next } }
    CenterAlignedTopAppBar(
        title = { ShelfPicker(shelf, chooseShelf) },
        navigationIcon = {
            if (shelf == Shelf.Recent && hasRecent) {
                TextButton(onAskClear, Modifier.semantics { contentDescription = "Clear recent words" }) {
                    Text("Clear")
                }
            } else if (shelf == Shelf.Saved) {
                SavedMenu(library, app)
            }
        },
        actions = { IconButton(onOpenAbout) { Icon(Icons.Info, "About Dictio") } },
    )
}

@Composable
private fun SearchBottomBar(
    search: Search,
    controller: SearchController,
    focus: FocusRequester,
) {
    val keyboard = LocalSoftwareKeyboardController.current
    val query = search.query
    SideEffect {
        controller.onQueryChanged(query)
    }
    // This lives beside the field, because Scaffold composes its bars later than its caller,
    // and a request for focus before then is lost.
    LaunchedEffect(search.wantsFocus) {
        if (search.wantsFocus) {
            focus.requestFocus()
            keyboard?.show()
            search.wantsFocus = false
        }
    }
    val onQueryChange = remember(search, controller) {
        { value: String ->
            search.query = value
            controller.onQueryChanged(value)
        }
    }
    val onSubmit = remember(search, controller) {
        { controller.submit(search.query) }
    }
    SearchField(query, onQueryChange, Modifier.focusRequester(focus), onSubmit)
}

@Composable
private fun SearchBody(
    search: Search,
    hasQuery: Boolean,
    fallbackResult: SearchResult?,
    selected: String?,
    padding: PaddingValues,
    open: (String) -> Unit,
    trySearch: (String) -> Unit,
    didRemove: (String) -> Unit,
) {
    if (!hasQuery) {
        ShelfList(search.shelf, selected, padding, open, didRemove)
        return
    }
    val current = search.result ?: fallbackResult
    if (current != null) {
        Results(current.term, current.suggestions, selected, padding, open, trySearch)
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
private fun SearchField(query: String, change: (String) -> Unit, modifier: Modifier, submit: () -> Unit) {
    val actions = remember(submit) { KeyboardActions(onSearch = { submit() }) }
    val clear = remember(change) { { change("") } }
    Box(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.background).navigationBarsPadding().imePadding(), Alignment.Center) {
        TextField(
            query, change,
            modifier.widthIn(max = 640.dp).fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
            placeholder = SearchPlaceholder,
            leadingIcon = SearchLeadingIcon,
            trailingIcon = { if (query.isNotEmpty()) IconButton(clear) { Icon(Icons.Close, "Clear") } },
            singleLine = true,
            shape = CircleShape,
            colors = TextFieldDefaults.colors(
                focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent,
                focusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
                unfocusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
            ),
            keyboardOptions = SearchKeyboardOptions,
            keyboardActions = actions,
        )
    }
}

@Composable
private fun Results(term: String, results: Suggestions, selected: String?, padding: PaddingValues, open: (String) -> Unit, trySearch: (String) -> Unit) {
    val library = LocalContext.current.library
    val list = rememberLazyListState()
    // New results start at the top. Coming back to old ones does not.
    var listed by rememberSaveable { mutableStateOf(term) }
    LaunchedEffect(term) {
        if (listed != term) list.requestScrollToItem(0)
        listed = term
    }
    LazyColumn(Modifier.fillMaxSize(), list, padding, horizontalAlignment = Alignment.CenterHorizontally) {
        if (results.hits.isEmpty()) {
            item(key = "\u0000empty", contentType = "notes") {
                Notes {
                    Text("No entry for “${term.take(80)}”", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text("Check the spelling or try a pattern.")
                    Column {
                        Example("cr?ss", "One missing letter", trySearch)
                        HorizontalDivider()
                        Example("*ology", "Any number of letters", trySearch)
                    }
                }
            }
        }
        if (results.guess) {
            item(key = "\u0000guess", contentType = "notes") {
                Notes { Text("Did you mean this word?") }
            }
        }
        itemsIndexed(
            results.hits,
            key = { _, hit -> hit.word },
            contentType = { index, _ -> if (index == 0) "answer" else "hit" },
        ) { index, hit ->
            val first = index == 0
            val saved by remember(hit.word, library) { derivedStateOf { library.isSaved(hit.word) } }
            val onOpen = remember(hit.word, open) { { open(hit.word) } }
            HitRow(hit, first = first, saved = saved, selected = hit.word == selected, open = onOpen)
        }
    }
}

@Composable
private fun ShelfList(shelf: Shelf, selected: String?, padding: PaddingValues, open: (String) -> Unit, didRemove: (String) -> Unit) {
    val context = LocalContext.current
    val app = context.dictioApp
    val library = context.library
    val cache = app.cache
    val words = if (shelf == Shelf.Saved) library.saved else library.recent
    val list = rememberLazyListState()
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
                EmptyShelf(shelf, !library.recordsRecent)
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
                Cached.Miss -> Hit(word)
            }
            val saved by remember(word, library) { derivedStateOf { library.isSaved(word) } }
            val onRemove = remember(shelf, word, library, didRemove) {
                {
                    if (shelf == Shelf.Saved) {
                        library.setSaved(word, false)
                        didRemove(word)
                    } else library.removeRecent(word)
                }
            }
            val onOpen = remember(word, open, missingFromEdition) {
                if (missingFromEdition) null else ({ open(word) })
            }
            HitRow(
                hit, first = false, saved = saved, selected = word == selected,
                remove = onRemove,
                open = onOpen,
            )
        }
    }
}

/** The first match is large enough to be the answer. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HitRow(
    hit: Hit, first: Boolean, saved: Boolean, selected: Boolean, remove: (() -> Unit)? = null, open: (() -> Unit)?,
) {
    val faint = MaterialTheme.colorScheme.onSurfaceVariant
    val context = LocalContext.current
    val library = context.library
    var menu by remember(hit.word) { mutableStateOf(false) }
    val saveLabel = if (saved) "Remove highlight" else "Highlight and save"
    Row(
        Modifier.widthIn(max = 640.dp).fillMaxWidth()
            .background(if (selected) MaterialTheme.colorScheme.surfaceContainerHigh else Color.Transparent)
            .combinedClickable(enabled = open != null, onLongClickLabel = "Word options", onLongClick = { menu = true }) { open?.invoke() }
            .semantics(mergeDescendants = true) {
                customActions = buildList {
                    if (remove != null) add(CustomAccessibilityAction("Remove") { remove(); true })
                    else add(CustomAccessibilityAction(saveLabel) { library.setSaved(hit.word, !saved); true })
                    add(CustomAccessibilityAction("Copy word") { copyPlainText(context, "word", hit.word) })
                }
            },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(
            Modifier.weight(1f).padding(start = 20.dp, end = if (remove == null) 20.dp else 0.dp, top = if (first) 14.dp else 10.dp, bottom = if (first) 16.dp else 10.dp),
            Arrangement.spacedBy(if (first) 6.dp else 3.dp),
        ) {
            if (menu) {
                DropdownMenu(expanded = true, onDismissRequest = { menu = false }) {
                    DropdownMenuItem(text = { Text(saveLabel) }, onClick = {
                        menu = false
                        library.setSaved(hit.word, !saved)
                    })
                    DropdownMenuItem(text = { Text("Copy word") }, onClick = {
                        menu = false
                        copyPlainText(context, "word", hit.word)
                    })
                }
            }
            if (first) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Headword(hit.word, 36.sp, saved, Modifier.weight(1f).padding(end = 8.dp))
                    IconButton({ library.setSaved(hit.word, !saved) }) {
                        Icon(Icons.Highlight, if (saved) "Remove highlight from ${hit.word}" else "Highlight and save ${hit.word}")
                    }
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
                maxLines = if (first) Int.MAX_VALUE else 1, overflow = TextOverflow.Ellipsis,
            )
        }
        if (remove != null) IconButton(remove) { Icon(Icons.Close, "Remove ${hit.word}", tint = faint) }
    }
    HorizontalDivider(Modifier.widthIn(max = 640.dp).padding(horizontal = 20.dp))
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

/** Shown before there is anything to list, which is also the first launch. */
@Composable
private fun EmptyShelf(shelf: Shelf, paused: Boolean) = Notes {
    val faint = MaterialTheme.colorScheme.onSurfaceVariant
    if (shelf == Shelf.Saved) {
        Headword("Saved words", 28.sp, false)
        Text("Tap the highlighter beside a word to save it here.", color = faint)
        return@Notes
    }
    val edition = if (paused) null else LocalContext.current.lexicon.edition
    Headword("Dictio", 36.sp, false)
    Text(
        if (paused) "Recent words are paused." else "%,d words and phrases, available offline.".format(edition!!.headwords),
        color = faint,
    )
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
