package com.amanthanvi.dictio

import android.app.Application
import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

class DictioApp : Application() {
    val lexicon by lazy { Lexicon(this) }
    val library by lazy { Library(filesDir, loadInBackground = true) }
    internal val cache = SessionCache()
    internal var cacheEpoch by mutableIntStateOf(0)
        private set
    internal val transfers = SavedTransfers()

    override fun onCreate() {
        super.onCreate()
        // Queue the library read independently of the memory-mapped dictionary.
        library
        Thread({ lexicon.edition }, "dictio-warmup").start()
    }

    private var preparedSearch = false

    // Only the main window needs suggestions. Keep selection lookups light
    // and never refill a cache the system asked us to release during startup.
    internal suspend fun prepareSearch() {
        if (preparedSearch) return
        preparedSearch = true
        val epoch = cacheEpoch
        val answers = withContext(Dispatchers.Default) {
            ('a'..'z').map { letter ->
                ensureActive()
                val term = letter.toString()
                term to lexicon.suggest(term)
            }
        }
        if (epoch == cacheEpoch) {
            for ((term, answer) in answers) cache.putSuggestions(term, answer)
        }
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= TRIM_MEMORY_BACKGROUND) {
            cache.clear()
            cacheEpoch++
        }
    }
}

val Context.lexicon get() = (applicationContext as DictioApp).lexicon
val Context.library get() = (applicationContext as DictioApp).library
internal val Context.dictioApp get() = applicationContext as DictioApp

internal sealed interface Cached<out T> {
    data object Miss : Cached<Nothing>
    data class Found<out T>(val value: T) : Cached<T>
}

/** Small thread-safe LRU map that distinguishes cached nulls from cache misses. */
internal class LruMap<K : Any, V>(private val maxEntries: Int) {
    private val map = object : LinkedHashMap<K, Cached.Found<V>>(maxEntries + 1, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<K, Cached.Found<V>>): Boolean =
            size > maxEntries
    }

    @Synchronized
    fun lookup(key: K): Cached<V> = map[key] ?: Cached.Miss

    @Synchronized
    fun put(key: K, value: V) {
        map[key] = Cached.Found(value)
    }

    fun getOrPut(key: K, load: () -> V): V {
        when (val existing = lookup(key)) {
            is Cached.Found -> return existing.value
            Cached.Miss -> Unit
        }
        val loaded = load()
        put(key, loaded)
        return loaded
    }

    @Synchronized
    fun clear() {
        map.clear()
    }
}

/**
 * In-memory bounded caches for pure read-only dictionary lookups across navigation, tabs,
 * configuration changes, and LookupActivity. Never serialized into Android saved-state bundles.
 */
internal class SessionCache(
    pageLimit: Int = 24,
    suggestionLimit: Int = 48,
    rowLimit: Int = 256,
) {
    private val pages = LruMap<Route, Page?>(pageLimit)
    private val suggestions = LruMap<String, Suggestions>(suggestionLimit)
    private val rows = LruMap<String, Hit?>(rowLimit)

    fun page(route: Route, load: () -> Page?): Page? = pages.getOrPut(route, load)

    fun cachedPage(route: Route): Cached<Page?> = pages.lookup(route)

    // The engine reads up to 80 Unicode scalars (at most 160 UTF-16 units).
    // Skip hashing and retaining long pastes in the app-wide cache.
    private fun cacheable(term: String) = term.length <= 80 * 2

    fun suggestions(term: String): Suggestions? {
        if (!cacheable(term)) return null
        return (suggestions.lookup(term) as? Cached.Found)?.value
    }

    fun putSuggestions(term: String, value: Suggestions) {
        if (cacheable(term)) suggestions.put(term, value)
    }

    fun row(word: String): Cached<Hit?> = rows.lookup(word)

    fun putRow(hit: Hit) {
        rows.put(hit.word, if (hit.ipa == null) hit else hit.copy(ipa = null))
    }

    fun putRows(requested: List<String>, found: List<Hit>) {
        if (requested.isEmpty()) return
        val byWord = HashMap<String, Hit>(found.size * 2)
        for (hit in found) byWord[hit.word] = hit
        for (word in requested) rows.put(word, byWord[word])
    }

    fun missingRows(words: List<String>, startIndex: Int, windowSize: Int): List<String> {
        if (words.isEmpty() || windowSize <= 0) return emptyList()
        val from = startIndex.coerceIn(0, words.lastIndex)
        val toExclusive = (from + windowSize).coerceAtMost(words.size)
        val missing = ArrayList<String>()
        for (i in from until toExclusive) {
            val word = words[i]
            if (rows.lookup(word) is Cached.Miss) missing += word
        }
        return missing
    }

    fun clear() {
        pages.clear()
        suggestions.clear()
        rows.clear()
    }
}
