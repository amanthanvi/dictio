package com.amanthanvi.dictio

import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp

private val Word = Regex("""[\p{L}\p{N}]+(?:['’\-][\p{L}\p{N}]+)*""")

fun words(text: String): List<MatchResult> = Word.findAll(text).toList()

fun startsSentence(text: String, at: Int): Boolean =
    text.take(at).trimEnd { it.isWhitespace() || it in "“\"'(" }.lastOrNull().let { it == null || it in ".!?" }

/** Prose in which every word can be tapped to look it up. */
@Composable
fun WordText(
    text: String,
    open: (word: String, sentenceStart: Boolean, offset: Int) -> Unit,
    modifier: Modifier = Modifier,
    selected: Int? = null,
    label: String = "",
    style: TextStyle = LocalTextStyle.current,
    color: Color = Color.Unspecified,
) {
    val faint = MaterialTheme.colorScheme.onSurfaceVariant
    val lead = if (label.isEmpty()) 0 else label.length + 2
    // Regex matching is deferred until a word is tapped, underlined, or queried by accessibility.
    val matches = remember(text) { lazy(LazyThreadSafetyMode.NONE) { words(text) } }
    val shown = remember(text, label, faint, selected) {
        if (label.isEmpty() && selected == null) {
            AnnotatedString(text)
        } else {
            buildAnnotatedString {
                if (label.isNotEmpty()) withStyle(SpanStyle(color = faint, fontStyle = FontStyle.Italic)) { append("$label  ") }
                append(text)
                if (selected != null) {
                    matches.value.firstOrNull { it.range.first == selected }?.let {
                        addStyle(SpanStyle(textDecoration = TextDecoration.Underline), lead + it.range.first, lead + it.range.last + 1)
                    }
                }
            }
        }
    }
    val tap by rememberUpdatedState(open)
    val layout = remember { arrayOfNulls<TextLayoutResult>(1) }
    Text(
        shown,
        modifier
            .pointerInput(text, label) {
                detectTapGestures { at ->
                    val offset = (layout[0] ?: return@detectTapGestures).getOffsetForPosition(at) - lead
                    // A tap past the end of a line reports the nearest letter.
                    matches.value.firstOrNull { offset in it.range.first..it.range.last + 1 }
                        ?.let { tap(it.value, startsSentence(text, it.range.first), it.range.first) }
                }
            }
            // One target per word would bury the sentence, so TalkBack reads it
            // whole and offers the words as actions.
            .semantics {
                customActions = matches.value.filter { it.value.length > 4 }.distinctBy { it.value.lowercase() }.take(12)
                    .map { match ->
                        CustomAccessibilityAction("Look up ${match.value}") {
                            tap(match.value, startsSentence(text, match.range.first), match.range.first)
                            true
                        }
                    }
            },
        color = color,
        style = style,
        onTextLayout = { layout[0] = it },
    )
}

private const val SHOWN = 8

/** A run of related words, each of which opens its entry. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun RelatedWords(title: String, words: List<String>, open: (String) -> Unit, modifier: Modifier = Modifier) {
    var expanded by rememberSaveable(words) { mutableStateOf(false) }
    val visible = remember(words, expanded) {
        if (expanded || words.size <= SHOWN + 1) words else words.take(SHOWN)
    }
    val textStyle = MaterialTheme.typography.bodyMedium
    val onSurface = MaterialTheme.colorScheme.onSurface
    val faint = MaterialTheme.colorScheme.onSurfaceVariant
    FlowRow(modifier, horizontalArrangement = Arrangement.spacedBy(6.dp), itemVerticalAlignment = Alignment.CenterVertically) {
        Text(
            title, Modifier.padding(end = 4.dp).clearAndSetSemantics {},
            style = textStyle, color = faint,
        )
        for (word in visible) {
            WordButton(word, "$title: $word", onSurface, textStyle) { open(word) }
        }
        if (visible.size < words.size) {
            val hidden = words.size - visible.size
            WordButton("+$hidden", "$hidden more", faint, textStyle) { expanded = true }
        }
    }
}

@Composable
private fun WordButton(text: String, description: String, color: Color, style: TextStyle, onClick: () -> Unit) {
    Text(
        text,
        Modifier
            .clickable(role = Role.Button, onClick = onClick)
            .semantics { contentDescription = description }
            .defaultMinSize(minHeight = 48.dp)
            .wrapContentHeight(Alignment.CenterVertically)
            .padding(horizontal = 4.dp),
        color = color,
        fontWeight = FontWeight.SemiBold,
        style = style,
    )
}
