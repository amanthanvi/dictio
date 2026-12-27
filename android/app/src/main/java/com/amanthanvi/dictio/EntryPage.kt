package com.amanthanvi.dictio

import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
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
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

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
private val Gutter0 = Modifier.widthIn(min = 30.dp)
private val GutterSub = Modifier.widthIn(min = 24.dp)
private val Space4 = Arrangement.spacedBy(4.dp)
private val Space6 = Arrangement.spacedBy(6.dp)
private val Space8 = Arrangement.spacedBy(8.dp)
private val BoldSpan = SpanStyle(fontWeight = FontWeight.Bold)
private val RegionSpan = SpanStyle(fontSize = 13.sp)

private class FlatSense(
    val source: String,
    val sense: Sense,
    val marker: String,
    val depth: Int,
    val topDp: Int,
) {
    val itemKey = "sense.$source"
}

/** Expand one part without rebuilding the other parts or changing their item identities. */
private class PartData(val key: String, val part: Part) {
    var folded = 0
        private set
    val collapsed = flatten(all = false)
    val expanded by lazy(LazyThreadSafetyMode.NONE) { flatten(all = true) }

    private fun flatten(all: Boolean): List<FlatSense> {
        val out = ArrayList<FlatSense>()
        fun visit(senses: List<Sense>, depth: Int, prefix: String) {
            var visible = 0
            senses.forEachIndexed { index, sense ->
                if (!all && sense.more) {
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

/** The contents of an entry page, shared by the app and the lookup sheet. */
@Composable
internal fun EntryPage(
    page: Page,
    isSaved: () -> Boolean,
    reader: Reader,
    padding: PaddingValues,
    modifier: Modifier = Modifier,
    list: LazyListState = rememberLazyListState(),
) {
    val preview = rememberSaveable(page.word) { mutableStateOf<InlineDefinition?>(null) }
    val expandedParts = rememberSaveable(page.word, saver = StringSetSaver) { mutableStateOf(emptySet()) }
    var allThesaurus by rememberSaveable(page.word) { mutableStateOf(false) }

    val preparedParts = remember(page) {
        page.entry.words.mapIndexed { n, homograph ->
            homograph.parts.mapIndexed { i, part -> PartData("$n.$i", part) }
        }
    }
    val expanded = expandedParts.value
    val thesaurus = page.entry.thesaurus
    val shownThesaurus = remember(thesaurus, allThesaurus) {
        if (allThesaurus || thesaurus.size <= 4) thesaurus else thesaurus.take(4)
    }

    val quiet = faint
    val bodyLarge = MaterialTheme.typography.bodyLarge
    val bodyMedium = MaterialTheme.typography.bodyMedium
    val titleMedium = MaterialTheme.typography.titleMedium
    val exampleStyle = remember(bodyMedium) { bodyMedium.copy(fontStyle = FontStyle.Italic) }

    LazyColumn(modifier.fillMaxWidth(), state = list, contentPadding = padding, horizontalAlignment = Alignment.CenterHorizontally) {
        item(key = "header", contentType = "header") { Header(page, isSaved, reader, quiet, bodyLarge, Modifier.entryBlock(0)) }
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
                val headTop = if (titled && i == 0) Modifier.entryBlock(12) else Modifier.entryBlock(28)
                item(key = "part.$partKey.head", contentType = "partHead") {
                    PartHeader(part, quiet, titleMedium, bodyLarge, reader.onCopied, headTop)
                }
                val senses = if (all) partData.expanded else partData.collapsed
                items(senses, key = { it.itemKey }, contentType = { "sense" }) { item ->
                    SenseRow(item, reader, preview, quiet, bodyLarge, bodyMedium, exampleStyle)
                }
                val folded = partData.folded
                if (folded > 0) {
                    item(key = "part.$partKey.toggle", contentType = "toggle") {
                        Box(Modifier.entryBlock(14)) {
                            TextButton(
                                {
                                    expandedParts.value = if (all) expandedParts.value - partKey else expandedParts.value + partKey
                                },
                                Modifier.padding(start = 18.dp),
                            ) {
                                Text(if (all) "Fewer meanings" else "$folded more ${if (folded == 1) "meaning" else "meanings"}")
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
            item(key = "thesaurus.title", contentType = "title") { Title("Thesaurus", Modifier.entryBlock(44)) }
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
                        TextButton({ allThesaurus = true }) { Text("${thesaurus.size - 4} more") }
                    }
                }
            }
        }
        if (page.before.isNotEmpty() || page.after.isNotEmpty()) {
            item(key = "neighbours", contentType = "neighbours") { Neighbours(page, reader, Modifier.entryBlock(44)) }
        }
        item(key = "source", contentType = "source") { Source(page, Modifier.entryBlock(36)) }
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
    Headword(word, 40.sp, isSaved(), HeadingSemantics)
}

@Composable
private fun Header(
    page: Page,
    isSaved: () -> Boolean,
    reader: Reader,
    quiet: Color,
    ipaStyle: TextStyle,
    modifier: Modifier = Modifier,
) {
    Column(modifier, verticalArrangement = Space8) {
        page.via?.let { via ->
            val viaLine = remember(via.word, via.see) {
                buildAnnotatedString {
                    withStyle(BoldSpan) { append(via.word) }
                    append(": ")
                    append(via.see.first().text)
                }
            }
            Column {
                Text(viaLine, color = quiet, style = MaterialTheme.typography.bodyMedium)
                for (i in 1 until via.see.size) {
                    val base = via.see[i]
                    Jump("Also ${base.text}") { reader.open(base.word, false) }
                }
                if (via.own) Jump("Other meanings of ${via.word}") { reader.open(via.word, true) }
            }
        }
        EntryHeadword(page.word, isSaved)
        if (page.entry.ipa.isNotEmpty()) Pronunciations(page.entry.ipa, quiet, ipaStyle, reader.onCopied)
        if (page.lookalikes.isNotEmpty()) RelatedWords("See also", page.lookalikes, reader.openExact)
        for (base in page.entry.also) Jump("Also ${base.text}") { reader.open(base.word, false) }
    }
}

@Composable
private fun Jump(text: String, onClick: () -> Unit) = Text(
    "$text  ›",
    Modifier.clickable(role = Role.Button, onClick = onClick).defaultMinSize(minHeight = 48.dp).wrapContentHeight(),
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
    preview: MutableState<InlineDefinition?>,
    quiet: Color,
    bodyLarge: TextStyle,
    bodyMedium: TextStyle,
    exampleStyle: TextStyle,
) {
    val indent = if (item.depth == 0) 0 else 30 + (item.depth - 1) * 24
    val rowModifier = Modifier.widthIn(max = 640.dp).fillMaxWidth()
        .padding(start = 20.dp + indent.dp, end = 20.dp, top = item.topDp.dp)
    val gutter = if (item.depth == 0) Gutter0 else GutterSub
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    val currentOnCopied by rememberUpdatedState(reader.onCopied)
    val sense = item.sense
    val copySenseAction = remember(context, haptics, sense) {
        val text = formatSenseCopy(sense)
        WordLongPressAction("Copy meaning") {
            if (copyPlainText(context, "meaning", text)) {
                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                currentOnCopied?.invoke("meaning")
            }
        }
    }
    Row(rowModifier) {
        Text(
            item.marker,
            gutter.alignByBaseline(),
            color = quiet, style = bodyMedium,
        )
        Column(Modifier.weight(1f).alignByBaseline(), verticalArrangement = Space6) {
            CompositionLocalProvider(LocalWordLongPressAction provides copySenseAction) {
                DefinitionText(item.source, preview, reader, sense.gloss, label = sense.label, style = bodyLarge)
            }
            val examples = sense.examples
            for (i in examples.indices) {
                DefinitionText(
                    "${item.source}:e$i", preview, reader, examples[i], color = quiet,
                    style = exampleStyle,
                )
            }
            Related(sense.similar, sense.opposite, reader)
        }
    }
}

@Composable
private fun Related(similar: List<String>, opposite: List<String>, reader: Reader, general: Boolean = false) {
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
    Column(modifier) {
        Title("Nearby words", Modifier.padding(bottom = 6.dp))
        for (word in page.before) Text(word, Modifier.clickable(role = Role.Button) { reader.open(word, false) }.then(Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp).wrapContentHeight()))
        Text(page.word, Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp).wrapContentHeight().clearAndSetSemantics {}, fontWeight = FontWeight.Bold)
        for (word in page.after) Text(word, Modifier.clickable(role = Role.Button) { reader.open(word, false) }.then(Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp).wrapContentHeight()))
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
