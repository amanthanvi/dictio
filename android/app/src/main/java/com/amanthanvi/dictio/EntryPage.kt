package com.amanthanvi.dictio

import androidx.compose.foundation.clickable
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
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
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
) {
    internal val openExact: (String) -> Unit = { open(it, false) }
    internal val tapAction: (String) -> Unit = ::tap

    fun tap(text: String) { resolve(text, false)?.let { open(it, false) } }
}

private val StringSetSaver = listSaver<MutableState<Set<String>>, String>(
    save = { it.value.toList() },
    restore = { mutableStateOf(it.toSet()) },
)

private data class FlatSense(
    val source: String,
    val sense: Sense,
    val marker: String,
    val depth: Int,
    val topDp: Int,
)

private fun flattenSenses(list: List<Sense>, all: Boolean, key: String): List<FlatSense> {
    val out = ArrayList<FlatSense>()
    fun visit(senses: List<Sense>, depth: Int, prefix: String) {
        var visible = 0
        senses.forEachIndexed { index, sense ->
            if (!all && sense.more) return@forEachIndexed
            val n = visible++
            val source = "$prefix.$index"
            val marker = if (depth % 2 == 0) "${n + 1}" else "${'a' + n % 26}"
            val topDp = if (depth > 0 && n == 0) 6 else 14
            out += FlatSense(source, sense, marker, depth, topDp)
            if (sense.sub.isNotEmpty()) visit(sense.sub, depth + 1, source)
        }
    }
    visit(list, 0, key)
    return out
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

    val foldedCounts = remember(page) {
        buildMap {
            page.entry.words.forEachIndexed { n, homograph ->
                homograph.parts.forEachIndexed { i, part ->
                    put("$n.$i", part.senses.sumOf { it.folded })
                }
            }
        }
    }
    val expanded = expandedParts.value
    val flatSenses = remember(page, expanded) {
        buildMap {
            page.entry.words.forEachIndexed { n, homograph ->
                homograph.parts.forEachIndexed { i, part ->
                    val partKey = "$n.$i"
                    put(partKey, flattenSenses(part.senses, partKey in expanded, partKey))
                }
            }
        }
    }
    val bodyMedium = MaterialTheme.typography.bodyMedium
    val exampleStyle = remember(bodyMedium) { bodyMedium.copy(fontStyle = FontStyle.Italic) }

    LazyColumn(modifier.fillMaxWidth(), state = list, contentPadding = padding, horizontalAlignment = Alignment.CenterHorizontally) {
        item(key = "header", contentType = "header") { Header(page, isSaved, reader, blockModifier()) }
        page.entry.words.forEachIndexed { n, homograph ->
            val number = if (page.entry.words.size > 1) n + 1 else null
            // The page title already stands over the first.
            val titled = number != null && number > 1
            if (titled) {
                item(key = "homograph.$n", contentType = "homograph") {
                    HomographTitle(page.word, number, blockModifier(40))
                }
            }
            homograph.parts.forEachIndexed { i, part ->
                val partKey = "$n.$i"
                val all = partKey in expanded
                val headTop = if (titled && i == 0) 12 else 28
                item(key = "part.$partKey.head", contentType = "partHead") {
                    PartHeader(part, blockModifier(headTop))
                }
                val senses = flatSenses[partKey].orEmpty()
                items(senses, key = { "sense.${it.source}" }, contentType = { "sense" }) { item ->
                    SenseRow(item, reader, preview, exampleStyle)
                }
                val folded = foldedCounts[partKey] ?: 0
                if (folded > 0) {
                    item(key = "part.$partKey.toggle", contentType = "toggle") {
                        Box(blockModifier(14)) {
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
                        RelatedGroup(group, reader, blockModifier(14))
                    }
                }
            }
            if (homograph.origin.isNotEmpty()) {
                item(key = "origin.$n", contentType = "origin") { Origin(homograph.origin, blockModifier(28)) }
            }
        }
        val thesaurus = page.entry.thesaurus
        if (thesaurus.isNotEmpty()) {
            val shown = if (allThesaurus || thesaurus.size <= 4) thesaurus else thesaurus.take(4)
            item(key = "thesaurus.title", contentType = "title") { Title("Thesaurus", blockModifier(44)) }
            itemsIndexed(
                shown,
                key = { g, _ -> "thesaurus.$g" },
                contentType = { _, _ -> "relatedGroup" },
            ) { _, group ->
                RelatedGroup(group, reader, blockModifier(16))
            }
            if (thesaurus.size > 4 && !allThesaurus) {
                item(key = "thesaurus.more", contentType = "toggle") {
                    Box(blockModifier(16)) {
                        TextButton({ allThesaurus = true }) { Text("${thesaurus.size - 4} more") }
                    }
                }
            }
        }
        if (page.before.isNotEmpty() || page.after.isNotEmpty()) {
            item(key = "neighbours", contentType = "neighbours") { Neighbours(page, reader, blockModifier(44)) }
        }
        item(key = "source", contentType = "source") { Source(page, blockModifier(36)) }
    }
}

private fun blockModifier(top: Int = 0) =
    Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(start = 20.dp, end = 20.dp, top = top.dp)

private val faint @Composable get() = MaterialTheme.colorScheme.onSurfaceVariant

@Composable
private fun Title(text: String, modifier: Modifier = Modifier) =
    Text(text, modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)

@Composable
private fun EntryHeadword(word: String, isSaved: () -> Boolean) {
    Headword(word, 40.sp, isSaved(), Modifier.semantics { heading() })
}

@Composable
private fun Header(page: Page, isSaved: () -> Boolean, reader: Reader, modifier: Modifier = Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        page.via?.let { via ->
            val viaLine = remember(via.word, via.see) {
                buildAnnotatedString {
                    withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(via.word) }
                    append(": ${via.see.first().text}")
                }
            }
            Column {
                Text(viaLine, color = faint, style = MaterialTheme.typography.bodyMedium)
                for (base in via.see.drop(1)) Jump("Also ${base.text}") { reader.open(base.word, false) }
                if (via.own) Jump("Other meanings of ${via.word}") { reader.open(via.word, true) }
            }
        }
        EntryHeadword(page.word, isSaved)
        if (page.entry.ipa.isNotEmpty()) Pronunciations(page.entry.ipa)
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
private fun Pronunciations(ipa: List<Pronunciation>) {
    val text = remember(ipa) {
        buildAnnotatedString {
            ipa.forEachIndexed { n, p ->
                if (n > 0) append("    ")
                if (p.region.isNotEmpty()) withStyle(SpanStyle(fontSize = 13.sp)) { append("${p.region} ") }
                append(p.text)
            }
        }
    }
    Text(text, color = faint, style = MaterialTheme.typography.bodyLarge)
}

@Composable
private fun HomographTitle(word: String, number: Int, modifier: Modifier = Modifier) {
    val quiet = faint
    val text = remember(word, number, quiet) {
        buildAnnotatedString {
            append(word)
            withStyle(SpanStyle(fontSize = 14.sp, baselineShift = BaselineShift.Superscript, color = quiet)) { append(" $number") }
        }
    }
    Text(
        text,
        modifier.semantics { heading() },
        fontFamily = HeadwordFont, fontWeight = FontWeight.ExtraBold, fontSize = 22.sp,
    )
}

@Composable
private fun PartHeader(part: Part, modifier: Modifier = Modifier) {
    val quiet = faint
    val heading = remember(part.pos, part.forms, quiet) {
        buildAnnotatedString {
            withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(part.pos) }
            if (part.forms.isNotEmpty()) {
                withStyle(SpanStyle(color = quiet, fontSize = 14.sp)) { append("   " + part.forms.joinToString()) }
            }
        }
    }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(
            heading,
            Modifier.semantics { heading() },
            style = MaterialTheme.typography.titleMedium,
        )
        if (part.ipa.isNotEmpty()) Pronunciations(part.ipa)
    }
}

@Composable
private fun SenseRow(
    item: FlatSense,
    reader: Reader,
    preview: MutableState<InlineDefinition?>,
    exampleStyle: TextStyle,
) {
    val indent = if (item.depth == 0) 0.dp else (30 + (item.depth - 1) * 24).dp
    val gutter = if (item.depth == 0) 30.dp else 24.dp
    val sense = item.sense
    Row(
        Modifier
            .widthIn(max = 640.dp)
            .fillMaxWidth()
            .padding(start = 20.dp + indent, end = 20.dp, top = item.topDp.dp),
    ) {
        Text(
            item.marker,
            Modifier.widthIn(min = gutter).alignByBaseline(),
            color = faint, style = MaterialTheme.typography.bodyMedium,
        )
        Column(Modifier.weight(1f).alignByBaseline(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            DefinitionText(item.source, preview, reader, sense.gloss, label = sense.label)
            sense.examples.forEachIndexed { i, example ->
                DefinitionText(
                    "${item.source}:e$i", preview, reader, example, color = faint,
                    style = exampleStyle,
                )
            }
            Related(sense.similar, sense.opposite, reader)
        }
    }
}

@Composable
private fun Related(similar: List<String>, opposite: List<String>, reader: Reader, general: Boolean = false) {
    if (similar.isNotEmpty()) RelatedWords(if (general) "Also similar" else "Similar", similar, reader.tapAction)
    if (opposite.isNotEmpty()) RelatedWords(if (general) "Also opposite" else "Opposite", opposite, reader.tapAction)
}

@Composable
private fun RelatedGroup(group: Related, reader: Reader, modifier: Modifier = Modifier) {
    val quiet = faint
    Column(modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (group.gloss.isNotEmpty()) {
            val text = remember(group.pos, group.gloss, quiet) {
                buildAnnotatedString {
                    if (group.pos.isNotEmpty()) withStyle(SpanStyle(color = quiet)) { append("${group.pos}  ") }
                    append(group.gloss)
                }
            }
            Text(text, style = MaterialTheme.typography.bodyMedium)
        }
        Related(group.similar, group.opposite, reader, general = group.gloss.isEmpty())
    }
}

@Composable
private fun Origin(text: String, modifier: Modifier = Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("Origin", Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
        SelectionContainer { Text(text, color = faint, style = MaterialTheme.typography.bodyMedium) }
    }
}

@Composable
private fun Neighbours(page: Page, reader: Reader, modifier: Modifier = Modifier) {
    Column(modifier) {
        Title("Nearby words", Modifier.padding(bottom = 6.dp))
        val row = Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp).wrapContentHeight()
        for (word in page.before) Text(word, Modifier.clickable(role = Role.Button) { reader.open(word, false) }.then(row))
        Text(page.word, row.clearAndSetSemantics {}, fontWeight = FontWeight.Bold)
        for (word in page.after) Text(word, Modifier.clickable(role = Role.Button) { reader.open(word, false) }.then(row))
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
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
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
