package com.amanthanvi.dictio

import android.content.ActivityNotFoundException
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.CreateDocument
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
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

enum class Shelf(val label: String) { Recent("Recent"), Saved("Saved") }

/** What the search screen shows. It is kept above the layouts, so that folding a phone changes neither. */
class Search(query: String = "", shelf: Shelf = Shelf.Recent) {
    var query by mutableStateOf(query)
    var shelf by mutableStateOf(shelf)
    /** Set to put the cursor in the field, which clears it again. */
    var wantsFocus by mutableStateOf(true)

    companion object {
        val Saver = listSaver<Search, String>(
            save = { listOf(it.query, it.shelf.name) },
            restore = { Search(it[0], Shelf.valueOf(it[1])).apply { wantsFocus = false } },
        )
    }
}

/** [selected] is the word open beside the list. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SearchScreen(search: Search, selected: String?, open: (String) -> Unit, about: () -> Unit) {
    val lexicon = LocalContext.current.lexicon
    val library = LocalContext.current.library
    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    val scope = rememberCoroutineScope()
    val currentOpen by rememberUpdatedState(open)
    val shelf = search.shelf
    val term = search.query.trim()

    // Most searches take microseconds. Patterns and misspellings scan the whole index, so none of
    // them run on the main thread. The old results stay until the new ones are in.
    var found by remember(search, lexicon, scope) { mutableStateOf<SearchResult?>(null) }
    val controller = remember(search, lexicon, scope) {
        SearchController(
            scope = scope,
            suggest = { query -> withContext(Dispatchers.Default) { lexicon.suggest(query) } },
            onOpen = { currentOpen(it) },
            onResult = { found = it },
        )
    }
    var observedSelected by remember(controller) { mutableStateOf(selected) }

    DisposableEffect(controller) {
        onDispose { controller.dispose() }
    }
    SideEffect {
        controller.onQueryChanged(search.query)
        if (observedSelected != selected) {
            observedSelected = selected
            controller.onSelectionChanged(selected)
        }
    }

    val openResult: (String) -> Unit = { word ->
        controller.onSelectionChanged(word)
        currentOpen(word)
    }
    val openAbout: () -> Unit = {
        controller.cancelPendingSubmit()
        about()
    }

    Scaffold(
        topBar = {
            if (term.isEmpty()) TopAppBar(
                title = { ShelfPicker(shelf) { search.shelf = it } },
                actions = {
                    if (shelf == Shelf.Saved && library.saved.isNotEmpty()) ExportButton(library.saved, lexicon)
                    IconButton(openAbout) { Icon(Icons.Info, "About Dictio") }
                },
            )
        },
        bottomBar = {
            // This lives beside the field, because Scaffold composes its bars later than its caller,
            // and a request for focus before then is lost.
            LaunchedEffect(search.wantsFocus) {
                if (search.wantsFocus) {
                    focus.requestFocus()
                    keyboard?.show()
                    search.wantsFocus = false
                }
            }
            SearchField(
                search.query,
                {
                    search.query = it
                    controller.onQueryChanged(it)
                },
                Modifier.focusRequester(focus),
            ) {
                controller.submit(search.query)
            }
        },
    ) { inner ->
        val current = found
        when {
            term.isEmpty() -> ShelfList(shelf, selected, inner, openResult)
            current != null -> Results(current.term, current.suggestions, selected, inner, openResult)
        }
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
    Box(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.background).navigationBarsPadding().imePadding(), Alignment.Center) {
        TextField(
            query, change,
            modifier.widthIn(max = 640.dp).fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
            placeholder = { Text("Look up a word") },
            leadingIcon = { Icon(Icons.Search, null) },
            trailingIcon = { if (query.isNotEmpty()) IconButton({ change("") }) { Icon(Icons.Close, "Clear") } },
            singleLine = true,
            shape = CircleShape,
            colors = TextFieldDefaults.colors(
                focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent,
                focusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
                unfocusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
            ),
            keyboardOptions = KeyboardOptions(KeyboardCapitalization.None, autoCorrectEnabled = false, imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { submit() }),
        )
    }
}

@Composable
private fun Results(term: String, results: Suggestions, selected: String?, padding: PaddingValues, open: (String) -> Unit) {
    val library = LocalContext.current.library
    val list = rememberLazyListState()
    // New results start at the top. Coming back to old ones does not.
    var listed by rememberSaveable { mutableStateOf(term) }
    LaunchedEffect(term) {
        if (listed != term) list.scrollToItem(0)
        listed = term
    }
    LazyColumn(Modifier.fillMaxSize(), list, padding, horizontalAlignment = Alignment.CenterHorizontally) {
        if (results.hits.isEmpty()) {
            item {
                Notes {
                    Text("No entry for “$term”", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text("Check the spelling, or use ? for a letter you are not sure of and * for several.")
                }
            }
        }
        if (results.guess) item { Notes { Text("Nothing starts with “$term”. Did you mean:") } }
        items(results.hits, key = { it.word }) { hit ->
            HitRow(hit, first = hit == results.hits.first() && !results.guess, saved = hit.word in library.saved, selected = hit.word == selected) { open(hit.word) }
        }
    }
}

@Composable
private fun ShelfList(shelf: Shelf, selected: String?, padding: PaddingValues, open: (String) -> Unit) {
    val lexicon = LocalContext.current.lexicon
    val library = LocalContext.current.library
    val words = if (shelf == Shelf.Saved) library.saved else library.recent
    // Up to 200 lookups, so not on the main thread while the app opens.
    val hits by produceState<Map<String, Hit>?>(null, words) {
        value = withContext(Dispatchers.Default) { lexicon.rows(words).associateBy { it.word } }
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = padding, horizontalAlignment = Alignment.CenterHorizontally) {
        if (words.isEmpty()) item { EmptyShelf(shelf, lexicon.edition) }
        items(words, key = { it }) { word ->
            val hit = hits?.get(word)
            HitRow(
                hit ?: Hit(word, gloss = if (hits == null) "" else "Not in this edition"), first = false, saved = word in library.saved, selected = word == selected,
                remove = { if (shelf == Shelf.Saved) library.setSaved(word, false) else library.removeRecent(word) },
                open = if (hit == null) null else ({ open(word) }),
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
    Row(
        Modifier.widthIn(max = 640.dp).fillMaxWidth()
            .background(if (selected) MaterialTheme.colorScheme.surfaceContainerHigh else Color.Transparent)
            .clickable(enabled = open != null) { open?.invoke() }
            .semantics(mergeDescendants = true) {
                if (remove != null) customActions = listOf(CustomAccessibilityAction("Remove") { remove(); true })
            },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(
            Modifier.weight(1f).padding(start = 20.dp, end = if (remove == null) 20.dp else 0.dp, top = if (first) 14.dp else 10.dp, bottom = if (first) 16.dp else 10.dp),
            Arrangement.spacedBy(if (first) 6.dp else 3.dp),
        ) {
            if (first) {
                val library = LocalContext.current.library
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
        if (hit.pos.isNotEmpty()) Text(hit.pos.substringBefore(','), Modifier.alignByBaseline(), fontWeight = FontWeight.Medium, style = MaterialTheme.typography.bodyMedium)
        hit.ipa?.let { Text(it, Modifier.alignByBaseline(), MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium) }
    }
}

@Composable
private fun Notes(content: @Composable () -> Unit) {
    Column(Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(20.dp), Arrangement.spacedBy(16.dp)) { content() }
}

/** Shown before there is anything to list, which is also the first launch. */
@Composable
private fun EmptyShelf(shelf: Shelf, edition: Edition) = Notes {
    if (shelf == Shelf.Saved) {
        Text("Highlight a word in search or on its page to keep it here.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        return@Notes
    }
    Text(
        "%,d words and phrases, all on this device.".format(edition.headwords),
        style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold,
    )
    Text("Tap any word in a definition to look it up.")
    Text(
        buildAnnotatedString {
            val bold = SpanStyle(fontWeight = FontWeight.Bold)
            append("Stuck on a crossword? Use ? for one letter and * for any number, as in ")
            withStyle(bold) { append("cr?ss") }
            append(" or ")
            withStyle(bold) { append("*ology") }
            append(".")
        },
    )
}

/**
 * Saved words as a spreadsheet file, so that they are not locked in here. Each row names its source,
 * which Wiktionary's licence asks for.
 */
fun savedWordsCsv(words: List<String>, lexicon: Lexicon): String {
    val hits = lexicon.rows(words).associateBy { it.word }
    fun quote(s: String) = "\"${s.replace("\"", "\"\"")}\""
    return words.joinToString("", "word,part of speech,meaning,source\r\n") {
        listOf(it, hits[it]?.pos.orEmpty(), hits[it]?.gloss.orEmpty(), "${wiktionary(it)} (CC BY-SA 4.0)").joinToString(",", postfix = "\r\n", transform = ::quote)
    }
}

@Composable
private fun ExportButton(words: List<String>, lexicon: Lexicon) {
    val files = LocalContext.current.contentResolver
    val save = rememberLauncherForActivityResult(CreateDocument("text/csv")) { uri ->
        if (uri != null) files.openOutputStream(uri, "wt")?.use { it.write(savedWordsCsv(words, lexicon).encodeToByteArray()) }
    }
    IconButton({
        try {
            save.launch("Dictio saved words.csv")
        } catch (e: ActivityNotFoundException) {
            // Some stripped-down systems have no file picker, and then there is nowhere to save to.
        }
    }) { Icon(Icons.Share, "Export saved words") }
}
