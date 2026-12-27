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

private val SelectionWhitespace = Regex("\\s+")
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

private fun isSelectionEdge(ch: Char): Boolean = !ch.isLetterOrDigit()

internal fun looksLikeNonLookup(text: String): Boolean =
    text.contains('*') ||
        text.contains('?') ||
        text.contains("://") ||
        text.contains('@') ||
        text.startsWith("www.", ignoreCase = true)

/**
 * Accepts only short plain words/phrases for fallback lookup. Wildcards, URLs, emails, blank text,
 * and long passages return null so no full-dictionary scan runs.
 */
internal fun parseSelectionRecoveryInput(raw: String): SelectionRecoveryInput? {
    if (raw.length > 1024) return null
    val collapsed = raw.trim().replace(SelectionWhitespace, " ")
    if (collapsed.isEmpty() || collapsed.length >= MAX_SELECTION_LENGTH) return null
    if (looksLikeNonLookup(collapsed)) return null
    val cleaned = collapsed.trim(::isSelectionEdge)
    if (cleaned.isEmpty() || cleaned.any(Char::isLetterOrDigit).not()) return null
    if (looksLikeNonLookup(cleaned)) return null
    val rawTokens = cleaned.split(' ')
    if (rawTokens.size !in 1..MAX_SELECTION_WORDS) return null
    val words = rawTokens.mapNotNull { token ->
        val word = token.trim(::isSelectionEdge)
        word.takeIf { it.isNotEmpty() && it.any(Char::isLetterOrDigit) }
    }
    if (words.size !in 1..MAX_SELECTION_WORDS) return null
    if (words.any { it.length > MAX_WORD_LENGTH }) return null
    return SelectionRecoveryInput(cleaned = cleaned, words = words)
}

/**
 * Resolves credible recovery candidates off the main thread for a failed short selection.
 * Never mutates history or app caches.
 */
internal fun resolveSelectedSuggestions(lexicon: Lexicon, input: SelectionRecoveryInput): SelectedSuggestions {
    if (looksLikeNonLookup(input.cleaned) || input.cleaned.length >= MAX_SELECTION_LENGTH) {
        return SelectedSuggestions()
    }
    val ordered = LinkedHashMap<String, Hit>()

    if (input.words.size == 1) {
        if (input.cleaned.length > MAX_SCAN_LENGTH) return SelectedSuggestions()
        val found = lexicon.suggest(input.cleaned, limit = MAX_SELECTED_SUGGESTIONS)
        val credible = found.hits.filter { it.gloss.isNotBlank() }.take(MAX_SELECTED_SUGGESTIONS)
        if (credible.isEmpty()) return SelectedSuggestions()
        val heading = if (found.guess) "Did you mean:" else "Closest entries:"
        return SelectedSuggestions(heading = heading, hits = credible)
    }

    // Fast exact per-word lookup first (no dictionary scans).
    val validWords = ArrayList<String>(input.words.size)
    val seen = HashSet<String>(input.words.size * 2)
    for (token in input.words) {
        val resolved = lexicon.resolve(token, maybeStart = true) ?: continue
        if (seen.add(resolved)) validWords += resolved
    }

    // Check phrase prefix/guess matches only when safe and short.
    val allowScan = input.cleaned.length <= MAX_SCAN_LENGTH
    var phraseGuess = false
    if (allowScan) {
        val allWordsValid = validWords.size == input.words.size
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
    title: String,
    suggestions: SelectedSuggestions,
    onSelect: (String) -> Unit,
    modifier: Modifier = Modifier,
    resolving: Boolean = false,
) {
    val faint = MaterialTheme.colorScheme.onSurfaceVariant
    Column(modifier.verticalScroll(rememberScrollState()), Arrangement.spacedBy(8.dp)) {
        Text(
            title,
            modifier = Modifier.semantics { heading() },
            style = MaterialTheme.typography.titleMedium,
            fontWeight = FontWeight.SemiBold,
        )
        if (suggestions.hits.isEmpty()) {
            if (!resolving) Text("Select a single word or a short phrase.", color = faint)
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
                            Text(
                                hit.word,
                                modifier = Modifier.alignByBaseline(),
                                style = MaterialTheme.typography.bodyLarge,
                                fontWeight = FontWeight.SemiBold,
                            )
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
