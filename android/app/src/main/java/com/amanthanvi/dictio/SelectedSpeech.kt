package com.amanthanvi.dictio

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.view.KeyEvent
import java.util.Locale

private val AmbiguousSpeechWords = setOf("lead", "bow", "read")
private val CommonwealthCountries = setOf("GB", "IE", "AU", "NZ", "IN", "SG", "ZA", "HK")

internal fun normalizeRegionTag(region: String): String =
    when (val upper = region.trim().uppercase(Locale.ROOT)) {
        "UK" -> "GB"
        else -> upper
    }

/** Distinct normalized region tags present in an entry's shared pronunciations. */
internal fun entrySpeechRegions(page: Page?): Set<String> {
    if (page == null) return emptySet()
    val out = LinkedHashSet<String>()
    for (p in page.entry.ipa) {
        val norm = normalizeRegionTag(p.region)
        if (norm.isNotEmpty()) out += norm
    }
    return out
}

/**
 * Only allow offline speech when the spelling has a single unambiguous pronunciation.
 * Blocks divergent per-part IPA, conflicting pronunciations for the same region, and known
 * heteronyms (`lead`, `bow`, `read`).
 */
internal fun canSpeakEntry(page: Page?): Boolean {
    if (page == null || page.word.isBlank() || page.entry.words.isEmpty()) return false
    if (page.word.trim().lowercase(Locale.ROOT) in AmbiguousSpeechWords) return false
    if (page.entry.words.any { homograph -> homograph.parts.any { it.ipa.isNotEmpty() } }) return false
    val seenByRegion = HashMap<String, String>()
    for (p in page.entry.ipa) {
        val text = p.text.trim()
        if (text.isEmpty()) continue
        val region = normalizeRegionTag(p.region)
        val previous = seenByRegion.putIfAbsent(region, text)
        if (previous != null && previous != text) return false
    }
    return true
}

/** Pure representation of an Android TTS voice for deterministic offline selection and testing. */
internal data class VoiceCandidate(
    val id: String,
    val language: String,
    val country: String,
    val offline: Boolean,
    val installed: Boolean,
    val quality: Int = 0,
    val latency: Int = Int.MAX_VALUE,
)

/** Ordered English country preferences derived from the user's configured locale list. */
internal fun preferredEnglishCountries(locales: List<Locale>): List<String> {
    val out = LinkedHashSet<String>()
    for (locale in locales) {
        if (!locale.language.equals("en", ignoreCase = true)) continue
        val country = normalizeRegionTag(locale.country)
        if (country.isNotEmpty()) out += country
    }
    val first = out.firstOrNull()
    if (first in CommonwealthCountries) {
        out += "GB"
        out += "US"
    } else {
        out += "US"
        out += "GB"
    }
    return out.toList()
}

private val VoiceOrder = compareByDescending<VoiceCandidate> { it.quality }
    .thenBy { it.latency }
    .thenBy { it.id }

/**
 * Selects the best installed offline English voice. If the entry only lists one region (e.g. UK),
 * prefers that region when installed offline; otherwise follows the user's English locale order.
 */
internal fun selectOfflineVoice(
    candidates: List<VoiceCandidate>,
    preferredLocales: List<Locale>,
    entryRegions: Set<String> = emptySet(),
): VoiceCandidate? {
    val offlineEnglish = candidates.filter {
        it.language.equals("en", ignoreCase = true) && it.offline && it.installed
    }
    if (offlineEnglish.isEmpty()) return null

    val orderedCountries = LinkedHashSet<String>()
    if (entryRegions.size == 1) {
        val only = normalizeRegionTag(entryRegions.first())
        if (only.isNotEmpty()) orderedCountries += only
    }
    orderedCountries += preferredEnglishCountries(preferredLocales)

    for (country in orderedCountries) {
        val match = offlineEnglish
            .filter { normalizeRegionTag(it.country) == country }
            .minWithOrNull(VoiceOrder)
        if (match != null) return match
    }
    return offlineEnglish.minWithOrNull(VoiceOrder)
}

internal enum class DictioShortcut {
    FOCUS_SEARCH,
    TOGGLE_SAVE,
    BACK,
}

/** Resolves activity-level keyboard shortcuts without intercepting typing or standard text edits. */
internal fun resolveShortcut(
    keyCode: Int,
    ctrl: Boolean,
    meta: Boolean,
    alt: Boolean,
    shift: Boolean,
    isDown: Boolean,
    repeatCount: Int,
): DictioShortcut? {
    if (!isDown || repeatCount != 0) return null
    val primary = (ctrl || meta) && !alt && !shift
    return when {
        keyCode == KeyEvent.KEYCODE_SEARCH && !ctrl && !meta && !alt && !shift -> DictioShortcut.FOCUS_SEARCH
        primary && keyCode == KeyEvent.KEYCODE_F -> DictioShortcut.FOCUS_SEARCH
        primary && keyCode == KeyEvent.KEYCODE_S -> DictioShortcut.TOGGLE_SAVE
        keyCode == KeyEvent.KEYCODE_ESCAPE && !ctrl && !meta && !alt && !shift -> DictioShortcut.BACK
        keyCode == KeyEvent.KEYCODE_DPAD_LEFT && alt && !ctrl && !meta && !shift -> DictioShortcut.BACK
        else -> null
    }
}

internal fun formatPronunciationCopy(ipa: List<Pronunciation>): String =
    ipa.joinToString(", ") { p -> if (p.region.isEmpty()) p.text else "${p.region} ${p.text}" }

internal fun formatSenseCopy(sense: Sense): String =
    if (sense.label.isEmpty()) sense.gloss else "(${sense.label}) ${sense.gloss}"

/** Copies plain text to the system clipboard without exposing diagnostics on failure. */
internal fun copyPlainText(context: Context, label: String, text: String): Boolean {
    if (text.isBlank()) return false
    return runCatching {
        val clipboard = context.getSystemService(ClipboardManager::class.java) ?: return false
        clipboard.setPrimaryClip(ClipData.newPlainText(label, text))
        true
    }.getOrDefault(false)
}
