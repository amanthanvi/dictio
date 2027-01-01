package com.amanthanvi.dictio

import android.content.Context
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/**
 * The dictionary file and the Rust engine that reads it.
 *
 * The file is mapped directly from the APK. There's nothing to unpack on first
 * launch. Calls are safe from any thread, including concurrent pattern searches.
 */
class Lexicon(context: Context) {
    private val pack: Long = context.assets.openFd("en.dictio").use {
        open(it.parcelFileDescriptor.fd, it.startOffset, it.length)
    }

    init {
        check(pack != 0L) { "The app was built without its dictionary" }
    }

    val edition: Edition by lazy { decode<Edition>(meta(pack)) ?: Edition() }

    fun suggest(query: String, limit: Int = 40): Suggestions =
        decode<Suggestions>(suggest(pack, query.encodeToByteArray(), limit)) ?: Suggestions()

    /**
     * The page for an exact headword. A form such as "went" opens its base word, unless [stay] asks
     * for the form's own page.
     */
    fun page(word: String, stay: Boolean = false): Page? = decode<Page>(page(pack, word.encodeToByteArray(), stay))

    /**
     * The headword for text tapped in a definition or selected in another app.
     *
     * [maybeStart] says that a capital may only be there because the word opens a sentence, which is
     * always possible in text from elsewhere.
     */
    fun resolve(text: String, maybeStart: Boolean): String? =
        resolve(pack, text.encodeToByteArray(), maybeStart)?.decodeToString()

    /** Summaries for known headwords, without those missing from this edition. */
    fun rows(words: List<String>): List<Hit> =
        decode<List<Hit>>(rows(pack, words.filterNot { '\n' in it || '\r' in it }.joinToString("\n").encodeToByteArray())) ?: emptyList()

    private inline fun <reified T> decode(bytes: ByteArray?): T? =
        bytes?.let { json.decodeFromString<T>(it.decodeToString()) }

    private companion object {
        init {
            System.loadLibrary("dictio_core")
        }

        val json = Json { ignoreUnknownKeys = true }

        @JvmStatic external fun open(fd: Int, offset: Long, length: Long): Long
        @JvmStatic external fun meta(pack: Long): ByteArray?
        @JvmStatic external fun suggest(pack: Long, query: ByteArray, limit: Int): ByteArray?
        @JvmStatic external fun page(pack: Long, word: ByteArray, stay: Boolean): ByteArray?
        @JvmStatic external fun resolve(pack: Long, text: ByteArray, maybeStart: Boolean): ByteArray?
        @JvmStatic external fun rows(pack: Long, words: ByteArray): ByteArray?
    }
}

@Serializable
data class Edition(val edition: String = "", val headwords: Int = 0, val forms: Int = 0)

/** [guess] means the leading answer is a suggested correction. */
@Serializable
data class Suggestions(val hits: List<Hit> = emptyList(), val guess: Boolean = false)

/** [form] means the entry opens a base. Resolved forms have the relationship in [pos]. */
@Serializable
data class Hit(val word: String, val pos: String = "", val gloss: String = "", val form: Boolean = false, val ipa: String? = null)

@Serializable
data class Page(
    val word: String,
    /** Set when a form such as "went" led here. */
    val via: Via? = null,
    val entry: Entry,
    /** Words that differ only in capitals or accents, as "Polish" does from "polish". */
    val lookalikes: List<String> = emptyList(),
    val before: List<String> = emptyList(),
    val after: List<String> = emptyList(),
) {
    /** The spelling that reopens the same reading from Recent or Saved. */
    val libraryWord: String get() = via?.takeIf { it.focused }?.word ?: word
}

/** A base word and the relation to it: "go", "simple past of go". */
typealias BaseWord = List<String>

val BaseWord.word get() = this[0]
val BaseWord.text get() = this[1]

/** [own] means the form also has meanings of its own, though not everyday ones. */
@Serializable
data class Via(
    val word: String,
    val see: List<BaseWord>,
    val own: Boolean = false,
    val focused: Boolean = false,
)

@Serializable
data class Entry(
    val also: List<BaseWord> = emptyList(),
    val ipa: List<Pronunciation> = emptyList(),
    /** One per origin, so that "bank" (money) and "bank" (river) stay apart. */
    val words: List<Homograph> = emptyList(),
    val thesaurus: List<Related> = emptyList(),
)

@Serializable
data class Pronunciation(val region: String = "", val text: String)

@Serializable
data class Homograph(val origin: String = "", val parts: List<Part> = emptyList())

@Serializable
data class Part(
    val pos: String,
    val forms: List<String> = emptyList(),
    val ipa: List<Pronunciation> = emptyList(),
    val senses: List<Sense> = emptyList(),
    val groups: List<Related> = emptyList(),
)

@Serializable
data class Sense(
    val label: String = "",
    val gloss: String,
    val to: String = "",
    val examples: List<String> = emptyList(),
    val similar: List<String> = emptyList(),
    val opposite: List<String> = emptyList(),
    val sub: List<Sense> = emptyList(),
    /** Starts folded away under "more meanings". */
    val more: Boolean = false,
)

@Serializable
data class Related(
    val pos: String = "",
    val gloss: String = "",
    val similar: List<String> = emptyList(),
    val opposite: List<String> = emptyList(),
)
