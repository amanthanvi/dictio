package com.amanthanvi.dictio

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableIntState
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.BaselineShift
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.flow.first

/** What an entry page can do. [tap] is for text in prose, [open] for an exact headword. */
@Immutable
class Reader(
    val open: (word: String, stay: Boolean) -> Unit,
    val resolve: (text: String, sentenceStart: Boolean) -> String?,
    val onCopied: ((label: String) -> Unit)? = null,
) {
    internal val openExact: (String) -> Unit = { open(it, false) }
    internal val tapAction: (String) -> Unit = ::tap

    fun tap(text: String) { resolve(text, false)?.let { open(it, false) } }
}

private val StringSetSaver = listSaver<MutableState<Set<String>>, String>(
    save = { it.value.toList() },
    restore = { mutableStateOf(it.toSet()) },
)

private val HeadingSemantics = Modifier.semantics { heading() }
private val Gutter0 = Modifier.widthIn(min = 30.dp).padding(end = 8.dp)
private val GutterSub = Modifier.widthIn(min = 24.dp).padding(end = 8.dp)
private val Space4 = Arrangement.spacedBy(4.dp)
private val Space6 = Arrangement.spacedBy(6.dp)
private val Space8 = Arrangement.spacedBy(8.dp)
private val BoldSpan = SpanStyle(fontWeight = FontWeight.Bold)
private val RegionSpan = SpanStyle(fontSize = 13.sp)

internal class FlatSense(
    val source: String,
    val sense: Sense,
    val marker: String,
    val depth: Int,
    val topDp: Int,
) {
    val itemKey = "sense.$source"
}

/** Expand one part without rebuilding the other parts or changing their item identities. */
internal class PartData(val key: String, val part: Part) {
    val toggleKey = "part.$key.toggle"
    var folded = 0
        private set
    var firstHidden = 0
        private set
    val collapsed = flatten(all = false)
    val expanded by lazy(LazyThreadSafetyMode.NONE) { flatten(all = true) }

    private fun flatten(all: Boolean): List<FlatSense> {
        val out = ArrayList<FlatSense>()
        fun visit(senses: List<Sense>, depth: Int, prefix: String) {
            var visible = 0
            senses.forEachIndexed { index, sense ->
                if (!all && sense.more) {
                    if (folded == 0) firstHidden = out.size
                    folded++
                    return@forEachIndexed
                }
                val n = visible++
                val source = "$prefix.$index"
                val marker = if (depth % 2 == 0) "${n + 1}" else "${'a' + n % 26}"
                val topDp = if (depth > 0 && n == 0) 6 else 14
                out += FlatSense(source, sense, marker, depth, topDp)
                if (sense.sub.isNotEmpty()) visit(sense.sub, depth + 1, source)
            }
        }
        visit(part.senses, 0, key)
        return out
    }
}

/** The toolbar and article share the very same folds and scroll position. */
internal class ArticleState(
    val page: Page,
    val list: LazyListState,
    val expandedParts: MutableState<Set<String>>,
    val allThesaurus: MutableState<Boolean>,
    private val section: MutableIntState,
) {
    private var foldPosition: Pair<Int, Int>? = null

    fun jumpTo(index: Int) {
        foldPosition = null
        section.intValue = index
        list.requestScrollToItem(index)
    }

    fun clearJump() { section.intValue = -1 }

    fun togglePart(part: PartData, wasExpanded: Boolean, preview: InlinePreview) {
        val expanded = expandedParts.value
        if ((part.key in expanded) != wasExpanded) return
        clearJump()
        foldPosition = null
        val toggle = list.layoutInfo.visibleItemsInfo.firstOrNull { it.key == part.toggleKey }
        if (!wasExpanded) {
            expandedParts.value = expanded + part.key
            // Extra sub-meanings can appear well above the button. Leave
            // short entries in place if the insertion is already in view.
            if (toggle != null) {
                val first = toggle.index - part.collapsed.size + part.firstHidden
                if (first <= list.firstVisibleItemIndex) foldPosition = first to 0
            }
            return
        }
        val source = preview.value?.sense
        if (source != null && source.startsWith("${part.key}.") && part.collapsed.none { it.source == source }) {
            preview.value = null
        }
        expandedParts.value = expanded - part.key
        if (toggle != null) {
            val index = toggle.index - part.expanded.size + part.collapsed.size
            foldPosition = index to -toggle.offset
        }
    }

    // Before composition, this index still belongs to an old row. The
    // lazy list would follow that row's key past the inserted meanings.
    fun applyFoldPosition() {
        val (index, offset) = foldPosition ?: return
        foldPosition = null
        list.requestScrollToItem(index, offset)
    }

    val parts = page.entry.words.mapIndexed { n, homograph ->
        homograph.parts.mapIndexed { i, part -> PartData("$n.$i", part) }
    }
    private val initialGroups = page.entry.thesaurus.take(4)
    val visibleGroups get() = if (allThesaurus.value) page.entry.thesaurus else initialGroups
}

@Composable
internal fun rememberArticleState(page: Page): ArticleState {
    val list = rememberLazyListState()
    val expanded = rememberSaveable(page.word, saver = StringSetSaver) { mutableStateOf(emptySet()) }
    val allGroups = rememberSaveable(page.word) { mutableStateOf(false) }
    val section = rememberSaveable(page.word) { mutableIntStateOf(-1) }
    val article = remember(page, list, expanded, allGroups, section) {
        ArticleState(page, list, expanded, allGroups, section)
    }
    // Near the end of an entry a taller window can pull earlier rows into
    // view. Keep the requested heading when folding back, until the reader
    // scrolls or changes the rows in the article.
    val target = section.intValue
    if (target >= 0) {
        LaunchedEffect(article, target, LocalDensity.current, LocalWindowInfo.current.containerSize) {
            if (list.firstVisibleItemIndex != target) list.scrollToItem(target)
            // An accessibility jump can begin and finish between two frames.
            // Observe the resulting position as well as ongoing drag gestures.
            val first = list.firstVisibleItemIndex
            val offset = list.firstVisibleItemScrollOffset
            snapshotFlow {
                list.isScrollInProgress || list.firstVisibleItemIndex != first || list.firstVisibleItemScrollOffset != offset
            }.first { it }
            article.clearJump()
        }
    }
    return article
}

/** The active route owns one visit, even when recording is paused.
 * Recreating a page must not bring back a cleared or private word. */
@Composable
internal fun RecordVisit(word: String, library: Library, active: Boolean = true) {
    var visited by rememberSaveable(word) { mutableStateOf(false) }
    LaunchedEffect(word, active) {
        if (active && !visited) {
            visited = true
            library.record(word)
        }
    }
}

/** The contents of an entry page, shared by the app and the lookup sheet. */
@Composable
internal fun EntryPage(
    page: Page,
    isSaved: () -> Boolean,
    reader: Reader,
    padding: PaddingValues,
    modifier: Modifier = Modifier,
    article: ArticleState = rememberArticleState(page),
    menuInHeader: Boolean = true,
) {
    val selection = rememberSaveable(page.word) { mutableStateOf<InlineDefinition?>(null) }
    val preview = remember(selection) { InlinePreview(selection) }
    KeepPreviewInReach(article.list, preview)
    val expanded = article.expandedParts.value
    val preparedParts = article.parts
    val thesaurus = page.entry.thesaurus
    val shownThesaurus = article.visibleGroups
    var allThesaurus by article.allThesaurus

    val quiet = faint
    val bodyLarge = MaterialTheme.typography.bodyLarge
    val bodyMedium = MaterialTheme.typography.bodyMedium
    val titleMedium = MaterialTheme.typography.titleMedium
    val exampleStyle = remember(bodyMedium) { bodyMedium.copy(fontStyle = FontStyle.Italic) }

    LazyColumn(modifier.fillMaxWidth().padding(padding), state = article.list, horizontalAlignment = Alignment.CenterHorizontally) {
        item(key = "header", contentType = "header") {
            Header(page, isSaved, reader, quiet, bodyLarge, Modifier.entryBlock(0)) {
                if (menuInHeader) SectionMenu(article)
            }
        }
        page.entry.words.forEachIndexed { n, homograph ->
            val number = if (page.entry.words.size > 1) n + 1 else null
            // The page title already stands over the first.
            val titled = number != null && number > 1
            if (titled) {
                item(key = "homograph.$n", contentType = "homograph") {
                    HomographTitle(page.word, number, quiet, Modifier.entryBlock(40))
                }
            }
            val homographParts = preparedParts[n]
            homographParts.forEachIndexed { i, partData ->
                val part = partData.part
                val partKey = partData.key
                val all = partKey in expanded
                val headTop = if (titled && i == 0) Modifier.entryBlock(12) else Modifier.entryBlock(20)
                item(key = "part.$partKey.head", contentType = "partHead") {
                    PartHeader(part, quiet, titleMedium, bodyLarge, reader.onCopied, headTop)
                }
                val senses = if (all) partData.expanded else partData.collapsed
                items(senses, key = { it.itemKey }, contentType = { "sense" }) { item ->
                    SenseRow(item, reader, preview, quiet, bodyLarge, bodyMedium, exampleStyle)
                }
                val folded = partData.folded
                if (folded > 0) {
                    item(key = partData.toggleKey, contentType = "toggle") {
                        Box(Modifier.entryBlock(14)) {
                            TextButton({ article.togglePart(partData, all, preview) }, Modifier.padding(start = 18.dp)) {
                                Text(if (all) "Fewer meanings" else "$folded more ${if (folded == 1) "meaning" else "meanings"}")
                                Icon(if (all) Icons.Collapse else Icons.Expand, null, Modifier.size(20.dp))
                            }
                        }
                    }
                }
                if (part.groups.isNotEmpty()) {
                    // Unlike the lists under a meaning, these cover the whole word.
                    itemsIndexed(
                        part.groups,
                        key = { g, _ -> "part.$partKey.group.$g" },
                        contentType = { _, _ -> "relatedGroup" },
                    ) { _, group ->
                        RelatedGroup(group, reader, quiet, bodyMedium, Modifier.entryBlock(14))
                    }
                }
            }
            if (homograph.origin.isNotEmpty()) {
                item(key = "origin.$n", contentType = "origin") { Origin(homograph.origin, quiet, bodyMedium, Modifier.entryBlock(28)) }
            }
        }
        if (thesaurus.isNotEmpty()) {
            item(key = "thesaurus.title", contentType = "title") {
                Column(Modifier.entryBlock(32), verticalArrangement = Space8) {
                    HorizontalDivider(thickness = 1.5.dp, color = MaterialTheme.colorScheme.onSurface)
                    Title("Thesaurus")
                }
            }
            itemsIndexed(
                shownThesaurus,
                key = { g, _ -> "thesaurus.$g" },
                contentType = { _, _ -> "relatedGroup" },
            ) { _, group ->
                RelatedGroup(group, reader, quiet, bodyMedium, Modifier.entryBlock(16))
            }
            if (thesaurus.size > 4 && !allThesaurus) {
                item(key = "thesaurus.more", contentType = "toggle") {
                    Box(Modifier.entryBlock(16)) {
                        TextButton({ article.clearJump(); allThesaurus = true }) { Text("${thesaurus.size - 4} more") }
                    }
                }
            }
        }
        if (page.before.isNotEmpty() || page.after.isNotEmpty()) {
            item(key = "neighbours", contentType = "neighbours") { Neighbours(page, reader, Modifier.entryBlock(44)) }
        }
        item(key = "source", contentType = "source") { Source(page, Modifier.entryBlock(36)) }
    }
    SideEffect { article.applyFoldPosition() }
}

@Composable
internal fun ReadingBar(article: ArticleState, newSearch: () -> Unit, save: @Composable () -> Unit) {
    val insets = WindowInsets.systemBars.union(WindowInsets.displayCutout)
        .only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom)
    Column(Modifier.windowInsetsPadding(insets)) {
        HorizontalDivider()
        Row(
            Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 10.dp, bottom = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Row(
                Modifier.weight(1f).heightIn(min = 56.dp)
                    .clip(CircleShape).background(MaterialTheme.colorScheme.surfaceContainerHigh)
                    .clickable(role = Role.Button, onClick = newSearch)
                    .semantics { contentDescription = "New search" }
                    .padding(horizontal = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Icon(Icons.Search, null)
                Text(
                    if (LocalDensity.current.fontScale > 1.3f) "Search" else "Look up a word",
                    Modifier.clearAndSetSemantics {}, color = faint, maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
            SectionMenu(article)
            save()
        }
    }
}

private data class ArticleSection(val title: String, val index: Int)

private fun articleSections(
    page: Page, parts: List<List<PartData>>, expanded: Set<String>, visibleGroups: Int,
): List<ArticleSection> = buildList {
    add(ArticleSection("Top of entry", 0))
    var index = 1
    page.entry.words.forEachIndexed { n, word ->
        val suffix = if (parts.size > 1) " · " + (n + 1) else ""
        // The numbered heading belongs with the first part of this spelling.
        val firstPart = index
        if (n > 0) index++
        for ((part, data) in parts[n].withIndex()) {
            val target = if (part == 0) firstPart else index
            add(ArticleSection(data.part.pos.replaceFirstChar { it.titlecase() } + suffix, target))
            index++
            index += if (data.key in expanded) data.expanded.size else data.collapsed.size
            if (data.folded > 0) index++
            index += data.part.groups.size
        }
        if (word.origin.isNotEmpty()) add(ArticleSection("Origin$suffix", index++))
    }
    if (visibleGroups > 0) {
        add(ArticleSection("Thesaurus", index++))
        index += visibleGroups
        if (visibleGroups < page.entry.thesaurus.size) index++
    }
    if (page.before.isNotEmpty() || page.after.isNotEmpty()) add(ArticleSection("Nearby words", index))
}

@Composable
internal fun SectionMenu(article: ArticleState) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton({ open = true }) { Icon(Icons.Contents, "Jump to section") }
        if (open) {
            DropdownMenu(expanded = true, onDismissRequest = { open = false }) {
                // Resolve positions on demand, after any changes to folds.
                val sections = articleSections(article.page, article.parts, article.expandedParts.value, article.visibleGroups.size)
                for (section in sections) {
                    DropdownMenuItem(
                        text = { Text(section.title) },
                        onClick = { open = false; article.jumpTo(section.index) },
                    )
                }
            }
        }
    }
}

private fun Modifier.entryBlock(top: Int) =
    widthIn(max = 640.dp).fillMaxWidth().padding(start = 20.dp, end = 20.dp, top = top.dp)

private val faint @Composable get() = MaterialTheme.colorScheme.onSurfaceVariant

@Composable
private fun Title(text: String, modifier: Modifier = Modifier) =
    Text(text, modifier.then(HeadingSemantics), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)

@Composable
private fun EntryHeadword(word: String, isSaved: () -> Boolean) {
    Headword(word, 44.sp, isSaved(), HeadingSemantics)
}

@Composable
private fun Header(
    page: Page,
    isSaved: () -> Boolean,
    reader: Reader,
    quiet: Color,
    ipaStyle: TextStyle,
    modifier: Modifier = Modifier,
    menu: @Composable () -> Unit,
) {
    Column(modifier, verticalArrangement = Space4) {
        page.via?.let { via ->
            val viaLine = remember(via.word, via.see) {
                buildAnnotatedString {
                    withStyle(BoldSpan) { append(via.word) }
                    append(": ")
                    append(via.see.first().text)
                }
            }
            Text(viaLine, color = quiet, style = MaterialTheme.typography.bodyMedium)
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
            Box(Modifier.weight(1f)) { EntryHeadword(page.word, isSaved) }
            menu()
        }
        if (page.entry.ipa.isNotEmpty()) Pronunciations(page.entry.ipa, quiet, ipaStyle, reader.onCopied)
        page.via?.let { via ->
            for (i in 1 until via.see.size) {
                val base = via.see[i]
                Jump("Also ${base.text}") { reader.open(base.word, false) }
            }
            if (via.own) Jump("Other meanings of ${via.word}") { reader.open(via.word, true) }
        }
        if (page.lookalikes.isNotEmpty()) RelatedWords("See also", page.lookalikes, reader.openExact)
        for (base in page.entry.also) Jump("Also ${base.text}") { reader.open(base.word, false) }
    }
}

@Composable
private fun Jump(text: String, onClick: () -> Unit) = Text(
    "$text  ›",
    Modifier.clickable(role = Role.Button, onClick = onClick).semantics { contentDescription = text }
        .defaultMinSize(minHeight = 48.dp).wrapContentHeight(),
    color = faint, style = MaterialTheme.typography.bodyMedium,
)

@Composable
private fun Pronunciations(ipa: List<Pronunciation>, quiet: Color, style: TextStyle, onCopied: ((String) -> Unit)?) {
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    val currentOnCopied by rememberUpdatedState(onCopied)
    val clipText = remember(ipa) { formatPronunciationCopy(ipa) }
    val copyAction = remember(context, haptics, clipText) {
        {
            if (copyPlainText(context, "pronunciation", clipText)) {
                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                currentOnCopied?.invoke("pronunciation")
            }
        }
    }
    val copyModifier = Modifier
        .pointerInput(clipText) { detectTapGestures(onLongPress = { _ -> copyAction() }) }
        .semantics {
            customActions = listOf(CustomAccessibilityAction("Copy pronunciation") { copyAction(); true })
        }
    if (ipa.size == 1 && ipa[0].region.isEmpty()) {
        Text(ipa[0].text, copyModifier, color = quiet, style = style)
        return
    }
    val text = remember(ipa) {
        buildAnnotatedString {
            ipa.forEachIndexed { n, p ->
                if (n > 0) append("    ")
                if (p.region.isNotEmpty()) withStyle(RegionSpan) { append("${p.region} ") }
                append(p.text)
            }
        }
    }
    Text(text, copyModifier, color = quiet, style = style)
}

@Composable
private fun HomographTitle(word: String, number: Int, quiet: Color, modifier: Modifier = Modifier) {
    val text = remember(word, number, quiet) {
        buildAnnotatedString {
            append(word)
            withStyle(SpanStyle(fontSize = 14.sp, baselineShift = BaselineShift.Superscript, color = quiet)) { append(" $number") }
        }
    }
    Text(
        text,
        modifier.then(HeadingSemantics),
        fontFamily = HeadwordFont, fontWeight = FontWeight.ExtraBold, fontSize = 22.sp,
    )
}

@Composable
private fun PartHeader(
    part: Part,
    quiet: Color,
    titleStyle: TextStyle,
    ipaStyle: TextStyle,
    onCopied: ((String) -> Unit)?,
    modifier: Modifier = Modifier,
) {
    Column(modifier, verticalArrangement = Space4) {
        HorizontalDivider(Modifier.padding(bottom = 8.dp))
        if (part.forms.isEmpty()) {
            Text(part.pos, HeadingSemantics, fontWeight = FontWeight.Bold, style = titleStyle)
        } else {
            val heading = remember(part.pos, part.forms, quiet) {
                buildAnnotatedString {
                    withStyle(BoldSpan) { append(part.pos) }
                    withStyle(SpanStyle(color = quiet, fontSize = 14.sp)) {
                        append("   ")
                        append(part.forms.joinToString())
                    }
                }
            }
            Text(heading, HeadingSemantics, style = titleStyle)
        }
        if (part.ipa.isNotEmpty()) Pronunciations(part.ipa, quiet, ipaStyle, onCopied)
    }
}

@Composable
private fun SenseRow(
    item: FlatSense,
    reader: Reader,
    preview: InlinePreview,
    quiet: Color,
    bodyLarge: TextStyle,
    bodyMedium: TextStyle,
    exampleStyle: TextStyle,
) {
    val indent = if (item.depth == 0) 0 else 24 + (item.depth - 1).coerceAtMost(2) * 18
    val rowModifier = Modifier.widthIn(max = 640.dp).fillMaxWidth()
        .padding(start = 20.dp + indent.dp, end = 20.dp, top = item.topDp.dp)
    val gutter = if (item.depth == 0) Gutter0 else GutterSub
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    val currentOnCopied by rememberUpdatedState(reader.onCopied)
    val sense = item.sense
    val copySenseAction = remember(context, haptics, sense) {
        WordLongPressAction("Copy meaning") {
            if (copyPlainText(context, "meaning", formatSenseCopy(sense))) {
                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                currentOnCopied?.invoke("meaning")
            }
        }
    }
    Row(rowModifier) {
        Text(
            item.marker,
            gutter.alignByBaseline().clearAndSetSemantics {},
            color = if (item.depth == 0) MaterialTheme.colorScheme.onSurface else quiet,
            fontWeight = if (item.depth == 0) FontWeight.Bold else FontWeight.Medium,
            style = bodyMedium,
        )
        Column(Modifier.weight(1f).alignByBaseline(), verticalArrangement = Space6) {
            CompositionLocalProvider(LocalWordLongPressAction provides copySenseAction) {
                DefinitionText(item.source, preview, reader, sense.gloss, label = sense.label, number = item.marker, style = bodyLarge)
            }
            val examples = sense.examples
            for (i in examples.indices) {
                DefinitionText(
                    "${item.source}:e$i", preview, reader, examples[i], color = quiet,
                    style = exampleStyle, example = true,
                )
            }
            Related(sense.similar, sense.opposite, reader, weight = FontWeight.Medium)
        }
    }
}

@Composable
private fun Related(
    similar: List<String>, opposite: List<String>, reader: Reader,
    general: Boolean = false, weight: FontWeight = FontWeight.SemiBold,
) {
    if (similar.isEmpty() && opposite.isEmpty()) return
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    val currentOnCopied by rememberUpdatedState(reader.onCopied)
    if (similar.isNotEmpty()) {
        val copySimilar = remember(context, haptics, similar) {
            {
                if (copyPlainText(context, "synonyms", similar.joinToString(", "))) {
                    haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                    currentOnCopied?.invoke("synonyms")
                }
            }
        }
        RelatedWords(
            if (general) "Also similar" else "Similar",
            similar,
            reader.tapAction,
            copyLabel = "Copy synonyms",
            onCopy = copySimilar,
            weight = weight,
        )
    }
    if (opposite.isNotEmpty()) {
        val copyOpposite = remember(context, haptics, opposite) {
            {
                if (copyPlainText(context, "opposites", opposite.joinToString(", "))) {
                    haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                    currentOnCopied?.invoke("opposites")
                }
            }
        }
        RelatedWords(
            if (general) "Also opposite" else "Opposite",
            opposite,
            reader.tapAction,
            copyLabel = "Copy opposites",
            onCopy = copyOpposite,
            weight = weight,
        )
    }
}

@Composable
private fun RelatedGroup(group: Related, reader: Reader, quiet: Color, bodyMedium: TextStyle, modifier: Modifier = Modifier) {
    Column(modifier, verticalArrangement = Space4) {
        if (group.gloss.isNotEmpty()) {
            if (group.pos.isEmpty()) {
                Text(group.gloss, style = bodyMedium)
            } else {
                val text = remember(group.pos, group.gloss, quiet) {
                    buildAnnotatedString {
                        withStyle(SpanStyle(color = quiet)) { append("${group.pos}  ") }
                        append(group.gloss)
                    }
                }
                Text(text, style = bodyMedium)
            }
        }
        Related(group.similar, group.opposite, reader, general = group.gloss.isEmpty())
    }
}

@Composable
private fun Origin(text: String, quiet: Color, bodyMedium: TextStyle, modifier: Modifier = Modifier) {
    Column(modifier, verticalArrangement = Space6) {
        Text("Origin", HeadingSemantics, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
        SelectionContainer { Text(text, color = quiet, style = bodyMedium) }
    }
}

@Composable
private fun Neighbours(page: Page, reader: Reader, modifier: Modifier = Modifier) {
    val library = LocalContext.current.library
    val row = Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp).wrapContentHeight()
    @Composable fun Link(word: String) {
        val action = Modifier.clickable(role = Role.Button) { reader.open(word, false) }.then(row)
        if (library.isSaved(word)) Headword(word, 16.sp, true, action) else Text(word, action)
    }
    Column(modifier) {
        Title("Nearby words", Modifier.padding(bottom = 6.dp))
        for (word in page.before) Link(word)
        Headword(page.word, 18.sp, library.isSaved(page.libraryWord), row.semantics { contentDescription = "Current word, ${page.word}" })
        for (word in page.after) Link(word)
    }
}

private val LinkStyle = TextLinkStyles(SpanStyle(textDecoration = TextDecoration.Underline))
private val WordNetSource = buildAnnotatedString {
    append("Thesaurus from ")
    withLink(LinkAnnotation.Url("https://en-word.net", LinkStyle)) { append("Open English WordNet") }
    append(". ")
    withLink(LinkAnnotation.Url("https://creativecommons.org/licenses/by/4.0/", LinkStyle)) { append("CC BY 4.0") }
    append(".")
}

@Composable
private fun Source(page: Page, modifier: Modifier = Modifier) {
    val wiktionaryText = remember(page.word) {
        buildAnnotatedString {
            append("From the ")
            withLink(LinkAnnotation.Url(page.wiktionary, LinkStyle)) { append("Wiktionary entry for “${page.word}”") }
            append(" and its contributors, abridged. ")
            withLink(LinkAnnotation.Url("https://creativecommons.org/licenses/by-sa/4.0/", LinkStyle)) { append("CC BY-SA 4.0") }
            append(".")
        }
    }
    Column(modifier, verticalArrangement = Space8) {
        val style = LocalTextStyle.current.merge(MaterialTheme.typography.bodySmall)
        Text(wiktionaryText, color = faint, style = style)
        if (page.entry.thesaurus.isNotEmpty()) {
            Text(WordNetSource, color = faint, style = style)
        }
    }
}

val Page.wiktionary: String get() = wiktionary(word)

fun wiktionary(word: String) = "https://en.wiktionary.org/wiki/${android.net.Uri.encode(word.replace(' ', '_'))}#English"

/** Everyday meanings as plain text, for sharing. */
val Page.plainText: String
    get() = buildString {
        appendLine(word)
        for (part in entry.words.flatMap { it.parts }) {
            appendLine("\n${part.pos}")
            part.senses.filter { !it.more }.forEachIndexed { n, sense ->
                appendLine("${n + 1}. ${if (sense.label.isEmpty()) "" else "(${sense.label}) "}${sense.gloss}")
                sense.sub.filter { !it.more }.forEach { appendLine("   ${it.gloss}") }
            }
        }
        append("\nWiktionary, CC BY-SA 4.0\n$wiktionary")
    }
