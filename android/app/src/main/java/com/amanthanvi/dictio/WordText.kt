package com.amanthanvi.dictio

import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.ui.platform.LocalContext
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
import androidx.compose.runtime.staticCompositionLocalOf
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
private val UnderlineSpan = SpanStyle(textDecoration = TextDecoration.Underline)
private val WordButtonSizing = Modifier
    .defaultMinSize(minHeight = 48.dp)
    .wrapContentHeight(Alignment.CenterVertically)
    .padding(horizontal = 4.dp)
private const val MAX_ACTIONS = 12

internal class WordLongPressAction(val label: String, val perform: () -> Unit)
internal val LocalWordLongPressAction = staticCompositionLocalOf<WordLongPressAction?> { null }

fun words(text: String): List<MatchResult> = Word.findAll(text).toList()

fun startsSentence(text: String, at: Int): Boolean {
    var i = at.coerceAtMost(text.length) - 1
    while (i >= 0) {
        val ch = text[i]
        if (ch.isWhitespace() || ch == '“' || ch == '"' || ch == '\'' || ch == '(') {
            i--
        } else {
            return ch == '.' || ch == '!' || ch == '?'
        }
    }
    return true
}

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
    val lead = if (label.isEmpty()) 0 else label.length + 2
    // Tap hit-testing uses the actual layout, including line breaks after resize.
    // Scan the prose only if tapped, selected, or read by TalkBack.
    val tap by rememberUpdatedState(open)
    val longPress = LocalWordLongPressAction.current
    val currentLongPress by rememberUpdatedState(longPress)
    val matches = remember(text) { lazy(LazyThreadSafetyMode.NONE) { words(text) } }
    val actions = remember(text, longPress?.label) {
        lazy(LazyThreadSafetyMode.NONE) {
            val lookups = matches.value.asSequence().filter { it.value.length > 4 }
                .distinctBy { it.value.lowercase() }.take(MAX_ACTIONS)
                .map { match ->
                    CustomAccessibilityAction("Look up ${match.value}") {
                        tap(match.value, startsSentence(text, match.range.first), match.range.first)
                        true
                    }
                }.toList()
            val copyLabel = longPress?.label
            if (copyLabel == null) {
                lookups
            } else {
                listOf(CustomAccessibilityAction(copyLabel) { currentLongPress?.perform?.invoke(); true }) + lookups
            }
        }
    }
    val hasLongPress = longPress != null
    val layout = remember { arrayOfNulls<TextLayoutResult>(1) }
    val onLayout: (TextLayoutResult) -> Unit = remember { { layout[0] = it } }
    val textModifier = modifier
        .pointerInput(text, label, hasLongPress) {
            detectTapGestures(
                onLongPress = if (hasLongPress) { { _ -> currentLongPress?.perform?.invoke() } } else null,
                onTap = { at ->
                    val offset = (layout[0] ?: return@detectTapGestures).getOffsetForPosition(at) - lead
                    matches.value.firstOrNull { offset in it.range.first..it.range.last + 1 }
                        ?.let { tap(it.value, startsSentence(text, it.range.first), it.range.first) }
                },
            )
        }
        .semantics { if (actions.value.isNotEmpty()) customActions = actions.value }
    if (label.isEmpty() && selected == null) {
        Text(text, textModifier, color = color, style = style, onTextLayout = onLayout)
    } else {
        val faint = if (label.isNotEmpty()) MaterialTheme.colorScheme.onSurfaceVariant else Color.Unspecified
        val shown = remember(text, label, faint, selected) {
            buildAnnotatedString {
                if (label.isNotEmpty()) {
                    withStyle(SpanStyle(color = faint, fontStyle = FontStyle.Italic)) {
                        append(label)
                        append("  ")
                    }
                }
                append(text)
                if (selected != null) {
                    matches.value.firstOrNull { it.range.first == selected }?.let {
                        addStyle(UnderlineSpan, lead + it.range.first, lead + it.range.last + 1)
                    }
                }
            }
        }
        Text(shown, textModifier, color = color, style = style, onTextLayout = onLayout)
    }
}

private const val SHOWN = 8

/** A run of related words, each of which opens its entry. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun RelatedWords(
    title: String,
    words: List<String>,
    open: (String) -> Unit,
    modifier: Modifier = Modifier,
    copyLabel: String? = null,
    onCopy: (() -> Unit)? = null,
) {
    var expanded by rememberSaveable(words) { mutableStateOf(false) }
    val visible = remember(words, expanded) {
        if (expanded || words.size <= SHOWN + 1) words else words.take(SHOWN)
    }
    val currentOnCopy by rememberUpdatedState(onCopy)
    val textStyle = MaterialTheme.typography.bodyMedium
    val onSurface = MaterialTheme.colorScheme.onSurface
    val faint = MaterialTheme.colorScheme.onSurfaceVariant
    val titleModifier = if (copyLabel != null && onCopy != null) {
        Modifier
            .defaultMinSize(minHeight = 48.dp)
            .wrapContentHeight(Alignment.CenterVertically)
            .padding(end = 4.dp)
            .pointerInput(words) {
                detectTapGestures(onLongPress = { _ -> currentOnCopy?.invoke() })
            }
            .semantics {
                contentDescription = title
                customActions = listOf(CustomAccessibilityAction(copyLabel) { currentOnCopy?.invoke(); true })
            }
    } else {
        Modifier.padding(end = 4.dp).clearAndSetSemantics {}
    }
    FlowRow(modifier, horizontalArrangement = Arrangement.spacedBy(6.dp), itemVerticalAlignment = Alignment.CenterVertically) {
        Text(
            title, titleModifier,
            style = textStyle, color = faint,
        )
        for (word in visible) {
            WordButton(word, "$title: $word", onSurface, textStyle, copyable = true) { open(word) }
        }
        if (visible.size < words.size) {
            val hidden = words.size - visible.size
            WordButton("+$hidden", "$hidden more", faint, textStyle) { expanded = true }
        }
    }
}

@Composable
private fun WordButton(
    text: String, description: String, color: Color, style: TextStyle,
    copyable: Boolean = false, onClick: () -> Unit,
) {
    val action = if (copyable) {
        val context = LocalContext.current
        Modifier.combinedClickable(
            role = Role.Button, onClick = onClick, onLongClickLabel = "Copy $text",
            onLongClick = { copyPlainText(context, "word", text) },
        )
    } else Modifier.clickable(role = Role.Button, onClick = onClick)
    Text(
        text,
        action.semantics { contentDescription = description }
            .then(WordButtonSizing),
        color = color,
        fontWeight = FontWeight.SemiBold,
        style = style,
    )
}
