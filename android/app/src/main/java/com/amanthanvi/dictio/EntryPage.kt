package com.amanthanvi.dictio

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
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
class Reader(
    val open: (word: String, stay: Boolean) -> Unit,
    val resolve: (text: String, sentenceStart: Boolean) -> String?,
) {
    fun tap(text: String) { resolve(text, false)?.let { open(it, false) } }
}

/** The contents of an entry page, shared by the app and the lookup sheet. */
@Composable
fun EntryPage(page: Page, saved: Boolean, reader: Reader, padding: PaddingValues, modifier: Modifier = Modifier) {
    val preview = rememberSaveable(page.word) { mutableStateOf<InlineDefinition?>(null) }
    LazyColumn(modifier.fillMaxWidth(), contentPadding = padding, horizontalAlignment = Alignment.CenterHorizontally) {
        block { Header(page, saved, reader) }
        page.entry.words.forEachIndexed { n, homograph ->
            val number = if (page.entry.words.size > 1) n + 1 else null
            // The page title already stands over the first.
            val titled = number != null && number > 1
            if (titled) block(40) { HomographTitle(page.word, number) }
            homograph.parts.forEachIndexed { i, part ->
                block(if (titled && i == 0) 12 else 28) { Meanings(part, reader, "$n.$i", preview) }
            }
            if (homograph.origin.isNotEmpty()) block(28) { Origin(homograph.origin) }
        }
        if (page.entry.thesaurus.isNotEmpty()) block(44) { Thesaurus(page.entry.thesaurus, reader) }
        if (page.before.isNotEmpty() || page.after.isNotEmpty()) block(44) { Neighbours(page, reader) }
        block(36) { Source(page) }
    }
}

private fun LazyListScope.block(top: Int = 0, content: @Composable () -> Unit) = item {
    Column(Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(start = 20.dp, end = 20.dp, top = top.dp)) { content() }
}

private val faint @Composable get() = MaterialTheme.colorScheme.onSurfaceVariant

@Composable
private fun Title(text: String, modifier: Modifier = Modifier) =
    Text(text, modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)

@Composable
private fun Header(page: Page, saved: Boolean, reader: Reader) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        page.via?.let { via ->
            Column {
                Text(
                    buildAnnotatedString {
                        withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(via.word) }
                        append(": ${via.see.first().text}")
                    },
                    color = faint, style = MaterialTheme.typography.bodyMedium,
                )
                for (base in via.see.drop(1)) Jump("Also ${base.text}") { reader.open(base.word, false) }
                if (via.own) Jump("Other meanings of ${via.word}") { reader.open(via.word, true) }
            }
        }
        Headword(page.word, 40.sp, saved, Modifier.semantics { heading() })
        if (page.entry.ipa.isNotEmpty()) Pronunciations(page.entry.ipa)
        if (page.lookalikes.isNotEmpty()) RelatedWords("See also", page.lookalikes, { reader.open(it, false) })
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
private fun Pronunciations(ipa: List<Pronunciation>) = Text(
    buildAnnotatedString {
        ipa.forEachIndexed { n, p ->
            if (n > 0) append("    ")
            if (p.region.isNotEmpty()) withStyle(SpanStyle(fontSize = 13.sp)) { append("${p.region} ") }
            append(p.text)
        }
    },
    color = faint, style = MaterialTheme.typography.bodyLarge,
)

@Composable
private fun HomographTitle(word: String, number: Int) = Text(
    buildAnnotatedString {
        append(word)
        withStyle(SpanStyle(fontSize = 14.sp, baselineShift = BaselineShift.Superscript, color = faint)) { append(" $number") }
    },
    Modifier.semantics { heading() },
    fontFamily = HeadwordFont, fontWeight = FontWeight.ExtraBold, fontSize = 22.sp,
)

@Composable
private fun Meanings(part: Part, reader: Reader, key: String, preview: MutableState<InlineDefinition?>) {
    var all by rememberSaveable { mutableStateOf(false) }
    val folded = part.senses.sumOf { it.folded }
    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(
                buildAnnotatedString {
                    withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(part.pos) }
                    if (part.forms.isNotEmpty()) {
                        withStyle(SpanStyle(color = faint, fontSize = 14.sp)) { append("   " + part.forms.joinToString()) }
                    }
                },
                Modifier.semantics { heading() },
                style = MaterialTheme.typography.titleMedium,
            )
            if (part.ipa.isNotEmpty()) Pronunciations(part.ipa)
        }
        Senses(part.senses, all, 0, reader, key, preview)
        if (folded > 0) {
            TextButton({ all = !all }, Modifier.padding(start = 18.dp)) {
                Text(if (all) "Fewer meanings" else "$folded more ${if (folded == 1) "meaning" else "meanings"}")
            }
        }
        // Unlike the lists under a meaning, these cover the whole word.
        for (group in part.groups) RelatedGroup(group, reader)
    }
}

@Composable
private fun Senses(
    list: List<Sense>, all: Boolean, depth: Int, reader: Reader, key: String, preview: MutableState<InlineDefinition?>,
) {
    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        var visible = 0
        list.forEachIndexed { index, sense ->
            if (!all && sense.more) return@forEachIndexed
            val n = visible++
            val source = "$key.$index"
            Row {
                Text(
                    if (depth % 2 == 0) "${n + 1}" else "${'a' + n % 26}",
                    Modifier.widthIn(min = if (depth == 0) 30.dp else 24.dp).alignByBaseline(),
                    color = faint, style = MaterialTheme.typography.bodyMedium,
                )
                Column(Modifier.weight(1f).alignByBaseline(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    DefinitionText(source, preview, reader, sense.gloss, label = sense.label)
                    sense.examples.forEachIndexed { i, example ->
                        DefinitionText(
                            "$source:e$i", preview, reader, example, color = faint,
                            style = MaterialTheme.typography.bodyMedium.copy(fontStyle = FontStyle.Italic),
                        )
                    }
                    Related(sense.similar, sense.opposite, reader)
                    if (sense.sub.isNotEmpty()) Senses(sense.sub, all, depth + 1, reader, source, preview)
                }
            }
        }
    }
}

@Composable
private fun Related(similar: List<String>, opposite: List<String>, reader: Reader, general: Boolean = false) {
    if (similar.isNotEmpty()) RelatedWords(if (general) "Also similar" else "Similar", similar, reader::tap)
    if (opposite.isNotEmpty()) RelatedWords(if (general) "Also opposite" else "Opposite", opposite, reader::tap)
}

@Composable
private fun RelatedGroup(group: Related, reader: Reader, modifier: Modifier = Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (group.gloss.isNotEmpty()) {
            Text(
                buildAnnotatedString {
                    if (group.pos.isNotEmpty()) withStyle(SpanStyle(color = faint)) { append("${group.pos}  ") }
                    append(group.gloss)
                },
                style = MaterialTheme.typography.bodyMedium,
            )
        }
        Related(group.similar, group.opposite, reader, general = group.gloss.isEmpty())
    }
}

@Composable
private fun Origin(text: String) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("Origin", Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
        SelectionContainer { Text(text, color = faint, style = MaterialTheme.typography.bodyMedium) }
    }
}

@Composable
private fun Thesaurus(groups: List<Related>, reader: Reader) {
    var all by rememberSaveable { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Title("Thesaurus")
        for (group in if (all) groups else groups.take(4)) RelatedGroup(group, reader)
        if (groups.size > 4 && !all) TextButton({ all = true }) { Text("${groups.size - 4} more") }
    }
}

@Composable
private fun Neighbours(page: Page, reader: Reader) {
    Title("Nearby words", Modifier.padding(bottom = 6.dp))
    val row = Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp).wrapContentHeight()
    for (word in page.before) Text(word, Modifier.clickable(role = Role.Button) { reader.open(word, false) }.then(row))
    Text(page.word, row.clearAndSetSemantics {}, fontWeight = FontWeight.Bold)
    for (word in page.after) Text(word, Modifier.clickable(role = Role.Button) { reader.open(word, false) }.then(row))
}

@Composable
private fun Source(page: Page) {
    val link = TextLinkStyles(SpanStyle(textDecoration = TextDecoration.Underline))
    fun url(address: String) = LinkAnnotation.Url(address, link)
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        val style = LocalTextStyle.current.merge(MaterialTheme.typography.bodySmall)
        Text(
            buildAnnotatedString {
                append("From the ")
                withLink(url(page.wiktionary)) { append("Wiktionary entry for “${page.word}”") }
                append(" and its contributors, abridged. ")
                withLink(url("https://creativecommons.org/licenses/by-sa/4.0/")) { append("CC BY-SA 4.0") }
                append(".")
            },
            color = faint, style = style,
        )
        if (page.entry.thesaurus.isNotEmpty()) {
            Text(
                buildAnnotatedString {
                    append("Thesaurus from ")
                    withLink(url("https://en-word.net")) { append("Open English WordNet") }
                    append(". ")
                    withLink(url("https://creativecommons.org/licenses/by/4.0/")) { append("CC BY 4.0") }
                    append(".")
                },
                color = faint, style = style,
            )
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
