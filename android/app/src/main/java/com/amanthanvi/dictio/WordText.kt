package com.amanthanvi.dictio

import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.ui.platform.LocalContext
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.defaultMinSize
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
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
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
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp

private val UnderlineSpan = SpanStyle(textDecoration = TextDecoration.Underline)
private val WordButtonSizing = Modifier
    .defaultMinSize(minHeight = 32.dp)
    .wrapContentHeight(Alignment.CenterVertically)
private val RelatedWordGap = 14.dp
private const val MAX_ACTIONS = 12

internal class WordLongPressAction(val label: String, val perform: () -> Unit)
internal val LocalWordLongPressAction = staticCompositionLocalOf<WordLongPressAction?> { null }

private fun wordPart(code: Int): Boolean {
    if (code < 128) return code in 'A'.code..'Z'.code || code in 'a'.code..'z'.code || code in '0'.code..'9'.code
    if (Character.isLetterOrDigit(code)) return true
    val kind = Character.getType(code)
    return kind == Character.LETTER_NUMBER.toInt() || kind == Character.OTHER_NUMBER.toInt()
}

/** Work in the same UTF-16 offsets as Compose. A tap can stop at its
 * word, and TalkBack only needs the first few distinct long words. */
internal inline fun forEachWord(text: String, visit: (Int, Int) -> Unit) {
    var start = -1
    var i = 0
    while (i < text.length) {
        val code = text.codePointAt(i)
        val next = i + Character.charCount(code)
        if (wordPart(code)) {
            if (start < 0) start = i
        } else if (start >= 0) {
            val connector = code == '\''.code || code == '’'.code || code == '-'.code
            val mark = code >= 128 && when (Character.getType(code).toByte()) {
                Character.NON_SPACING_MARK, Character.COMBINING_SPACING_MARK, Character.ENCLOSING_MARK -> true
                else -> false
            }
            if (!mark && !(connector && next < text.length && wordPart(text.codePointAt(next)))) {
                visit(start, i)
                start = -1
            }
        }
        i = next
    }
    if (start >= 0) visit(start, i)
}

internal fun wordAt(text: String, offset: Int): IntRange? {
    forEachWord(text) { start, end ->
        if (start > offset) return null
        if (offset <= end) return start until end
    }
    return null
}

private fun TextLayoutResult.tappedWord(at: Offset, text: String, lead: Int): IntRange? {
    // getOffsetForPosition clamps a tap in empty space to the nearest
    // caret. Only accept a caret beside a glyph on the line actually hit.
    if (lineCount == 0 || layoutInput.text.length != lead + text.length) return null
    val line = getLineForVerticalPosition(at.y)
    if (at.y !in getLineTop(line)..getLineBottom(line) ||
        at.x !in getLineLeft(line)..getLineRight(line)
    ) return null
    val caret = getOffsetForPosition(at)
    val word = wordAt(text, caret - lead) ?: return null
    // Android may place the caret after a whole grapheme. The preceding
    // UTF-16 unit can be a zero-width accent or the low half of a pair.
    val first = maxOf(getLineStart(line), lead + word.first)
    val last = minOf(getLineEnd(line) - 1, lead + word.last)
    for (index in minOf(caret, last) downTo first) {
        val box = getBoundingBox(index)
        if (box.width <= 0f) continue
        if (at.x in box.left..box.right) return word
        if (index < caret) break
    }
    return null
}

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
    val actions = remember(text, longPress?.label) {
        lazy(LazyThreadSafetyMode.NONE) {
            buildList {
                longPress?.label?.let { label ->
                    add(CustomAccessibilityAction(label) { currentLongPress?.perform?.invoke(); true })
                }
                val seen = mutableSetOf<String>()
                forEachWord(text) { start, end ->
                    if (end - start <= 4) return@forEachWord
                    val word = text.substring(start, end)
                    if (!seen.add(word.lowercase())) return@forEachWord
                    add(CustomAccessibilityAction("Look up $word") {
                        tap(word, startsSentence(text, start), start)
                        true
                    })
                    if (seen.size == MAX_ACTIONS) return@buildList
                }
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
                    layout[0]?.tappedWord(at, text, lead)?.let { range ->
                        tap(text.substring(range), startsSentence(text, range.first), range.first)
                    }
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
                    wordAt(text, selected)?.takeIf { it.first == selected }?.let {
                        addStyle(UnderlineSpan, lead + it.first, lead + it.last + 1)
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
            .defaultMinSize(minHeight = 32.dp)
            .wrapContentHeight(Alignment.CenterVertically)
            .pointerInput(words) {
                detectTapGestures(onLongPress = { _ -> currentOnCopy?.invoke() })
            }
            .semantics {
                contentDescription = title
                customActions = listOf(CustomAccessibilityAction(copyLabel) { currentOnCopy?.invoke(); true })
            }
    } else {
        Modifier.clearAndSetSemantics {}
    }
    // Draw the separator in the gap before each subsequent word. A new
    // line clips the leading dot automatically. It has no semantics of its own.
    val separator = Modifier.drawBehind {
        val gap = RelatedWordGap.toPx() / 2
        val x = if (layoutDirection == LayoutDirection.Ltr) -gap else size.width + gap
        drawCircle(faint, radius = 1.1.dp.toPx(), center = Offset(x, size.height / 2))
    }
    FlowRow(
        modifier.clipToBounds(),
        horizontalArrangement = Arrangement.spacedBy(RelatedWordGap),
        itemVerticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            title, titleModifier,
            style = textStyle, color = faint,
        )
        val hidden = words.size - visible.size
        for ((index, word) in visible.withIndex()) {
            val prefix = if (index == 0) Modifier else separator
            if (index == visible.lastIndex && hidden > 0) {
                // Keep the count with its last word whenever the pair fits.
                FlowRow(
                    modifier = prefix,
                    horizontalArrangement = Arrangement.spacedBy(RelatedWordGap),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    WordButton(word, "$title: $word", onSurface, textStyle, copyable = true) { open(word) }
                    WordButton("+$hidden", "$hidden more", faint, textStyle) { expanded = true }
                }
            } else {
                WordButton(word, "$title: $word", onSurface, textStyle, copyable = true, modifier = prefix) { open(word) }
            }
        }
    }
}

@Composable
private fun WordButton(
    text: String, description: String, color: Color, style: TextStyle,
    modifier: Modifier = Modifier, copyable: Boolean = false, onClick: () -> Unit,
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
        modifier.then(action).semantics { contentDescription = description }
            .then(WordButtonSizing),
        color = color,
        fontWeight = FontWeight.SemiBold,
        style = style,
    )
}
