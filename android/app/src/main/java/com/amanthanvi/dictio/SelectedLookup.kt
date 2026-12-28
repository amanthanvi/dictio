package com.amanthanvi.dictio

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

internal const val MAX_RAW_SELECTION = 1024
private const val MAX_SELECTION_LENGTH = 60
private const val MAX_SCAN_LENGTH = 48
private const val MAX_SELECTION_WORDS = 4
private const val MAX_WORD_LENGTH = 40
internal const val MAX_SELECTED_SUGGESTIONS = 5
private val BannerShape = RoundedCornerShape(14.dp)

/** Normalized input eligible for off-main recovery after exact selected-text lookup fails. */
internal data class SelectionRecoveryInput(
    val cleaned: String,
    val words: List<String>,
)

/** Suggestions offered after exact lookup fails; never auto-opened or recorded. */
internal data class SelectedSuggestions(
    val heading: String = "",
    val hits: List<Hit> = emptyList(),
)

internal fun looksLikeNonLookup(text: String): Boolean {
    if ('*' in text || '?' in text || '@' in text || "://" in text || '\\' in text) return true
    val start = text.trimStart { !it.isLetterOrDigit() }
    return start.startsWith("www.", ignoreCase = true) || start.startsWith("mailto:", ignoreCase = true) ||
        text.count { it == '/' } > 1
}

/** One terminal question mark can be punctuation even inside quotes.
 * Reject patterns before trimming can turn them into dictionary queries. */
internal fun prepareSelection(raw: String): String? {
    if (raw.isEmpty() || raw.length > MAX_RAW_SELECTION) return null
    val text = buildString {
        var space = false
        for (ch in raw) {
            if (ch.isWhitespace()) {
                space = isNotEmpty()
            } else {
                if (space) append(' ')
                append(ch)
                space = false
                if (length > 120) return null
            }
        }
    }
    val end = text.indexOfLast { it !in "\"'”’)]}!»" }
    val plain = if (end >= 0 && text[end] == '?') text.removeRange(end, end + 1) else text
    return plain.takeIf { it.isNotEmpty() && !looksLikeNonLookup(it) && it.any(Char::isLetterOrDigit) }
}

internal fun parseSelectionRecoveryInput(raw: String): SelectionRecoveryInput? {
    val text = prepareSelection(raw) ?: return null
    if (text.length >= MAX_SELECTION_LENGTH) return null
    val words = ArrayList<String>(MAX_SELECTION_WORDS)
    var first = -1
    var last = 0
    forEachWord(text) { start, end ->
        if (words.size == MAX_SELECTION_WORDS || end - start > MAX_WORD_LENGTH) return null
        if (first == -1) first = start
        last = end
        words.add(text.substring(start, end))
    }
    if (words.none { it.any(Char::isLetter) }) return null
    return SelectionRecoveryInput(text.substring(first, last), words)
}

/**
 * Resolves credible recovery candidates off the main thread for a failed short selection.
 * Never mutates history or app caches.
 */
internal fun resolveSelectedSuggestions(
    lexicon: Lexicon, input: SelectionRecoveryInput, cancelled: () -> Boolean = { false },
): SelectedSuggestions {
    if (cancelled() || input.words.size !in 1..MAX_SELECTION_WORDS ||
        looksLikeNonLookup(input.cleaned) || input.cleaned.length >= MAX_SELECTION_LENGTH
    ) {
        return SelectedSuggestions()
    }
    val ordered = LinkedHashMap<String, Hit>()

    if (input.words.size == 1) {
        if (input.cleaned.length !in 3..MAX_SCAN_LENGTH) return SelectedSuggestions()
        val found = lexicon.suggest(input.cleaned, limit = MAX_SELECTED_SUGGESTIONS)
        if (cancelled() || !found.guess && input.cleaned.length < 4) return SelectedSuggestions()
        val credible = found.hits.filter { it.gloss.isNotBlank() }.take(MAX_SELECTED_SUGGESTIONS)
        if (credible.isEmpty()) return SelectedSuggestions()
        val heading = if (found.guess) "Did you mean:" else "Closest entries:"
        return SelectedSuggestions(heading = heading, hits = credible)
    }

    // Fast exact per-word lookup first (no dictionary scans).
    val validWords = ArrayList<String>(input.words.size)
    val seen = HashSet<String>(input.words.size * 2)
    var from = 0
    var allWordsValid = true
    for (token in input.words) {
        if (cancelled()) return SelectedSuggestions()
        val offset = input.cleaned.indexOf(token, from)
        if (offset < 0) return SelectedSuggestions()
        from = offset + token.length
        val resolved = lexicon.resolve(token, maybeStart = startsSentence(input.cleaned, offset))
        if (resolved == null) {
            allWordsValid = false
            continue
        }
        if (seen.add(resolved)) validWords += resolved
    }

    // Check phrase prefix/guess matches only when safe and short.
    val allowScan = input.cleaned.length <= MAX_SCAN_LENGTH
    var phraseGuess = false
    if (allowScan) {
        if (cancelled()) return SelectedSuggestions()
        val phraseMatches = lexicon.suggest(input.cleaned, limit = 3)
        phraseGuess = phraseMatches.guess
        val keepPhrase = !phraseMatches.guess || !allWordsValid
        if (keepPhrase) {
            for (hit in phraseMatches.hits) {
                if (hit.gloss.isBlank()) continue
                // Avoid unrelated single-word typo guesses when valid words are already present.
                if (phraseMatches.guess && validWords.isNotEmpty() && !hit.word.contains(' ')) continue
                ordered.putIfAbsent(hit.word, hit)
                if (ordered.size >= MAX_SELECTED_SUGGESTIONS) break
            }
        }
    }

    if (validWords.isNotEmpty() && ordered.size < MAX_SELECTED_SUGGESTIONS) {
        if (cancelled()) return SelectedSuggestions()
        val rows = lexicon.rows(validWords)
        val byWord = rows.associateBy { it.word }
        for (word in validWords) {
            val hit = byWord[word] ?: continue
            if (hit.gloss.isBlank()) continue
            ordered.putIfAbsent(hit.word, hit)
            if (ordered.size >= MAX_SELECTED_SUGGESTIONS) break
        }
    }

    val hits = ordered.values.toList()
    if (hits.isEmpty()) return SelectedSuggestions()
    val heading = when {
        validWords.isNotEmpty() && ordered.keys.all { it in validWords } -> "Words in selection:"
        phraseGuess && validWords.isEmpty() -> "Did you mean:"
        else -> "Closest entries:"
    }
    return SelectedSuggestions(heading = heading, hits = hits)
}

/** Accessible dismissible warning banner shown when local storage reports an issue. */
@Composable
internal fun StorageIssueBanner(
    message: String,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        modifier = modifier
            .fillMaxWidth()
            .semantics { liveRegion = LiveRegionMode.Polite },
        shape = BannerShape,
        color = MaterialTheme.colorScheme.surfaceContainerHighest,
    ) {
        Row(
            modifier = Modifier.padding(start = 16.dp, end = 8.dp, top = 6.dp, bottom = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                message,
                modifier = Modifier.weight(1f),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis,
            )
            TextButton(onClick = onDismiss) {
                Text("Dismiss")
            }
        }
    }
}

/** Compact list of credible fallback suggestions opened only on a deliberate tap. */
@Composable
internal fun SelectedSuggestionsView(
    query: String?,
    suggestions: SelectedSuggestions,
    onSelect: (String) -> Unit,
    modifier: Modifier = Modifier,
    isSaved: (String) -> Boolean = { false },
) {
    val faint = MaterialTheme.colorScheme.onSurfaceVariant
    Column(modifier.verticalScroll(rememberScrollState()), Arrangement.spacedBy(8.dp)) {
        Text(
            if (query != null) "No entry for “$query”" else "Nothing to look up",
            modifier = Modifier.semantics { heading() },
            style = MaterialTheme.typography.titleMedium,
            fontWeight = FontWeight.SemiBold,
        )
        if (suggestions.hits.isEmpty()) {
            Text(
                if (query == null) "Select a single word or a short phrase."
                else "Check the spelling or select a different word.",
                color = faint,
            )
            return@Column
        }
        if (suggestions.heading.isNotEmpty()) {
            Text(suggestions.heading, style = MaterialTheme.typography.bodyMedium, color = faint)
        }
        Column(Modifier.fillMaxWidth()) {
            suggestions.hits.forEachIndexed { index, hit ->
                if (index > 0) HorizontalDivider()
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 48.dp)
                        .clickable(role = Role.Button) { onSelect(hit.word) }
                        .semantics(mergeDescendants = true) {}
                        .padding(vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Headword(hit.word, 18.sp, isSaved(hit.word), Modifier.weight(1f, fill = false).alignByBaseline())
                            if (hit.pos.isNotEmpty()) {
                                Text(
                                    hit.pos.substringBefore(','),
                                    modifier = Modifier.alignByBaseline(),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = faint,
                                )
                            }
                        }
                        Text(
                            hit.gloss,
                            style = MaterialTheme.typography.bodyMedium,
                            color = faint,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }
}
