package com.amanthanvi.dictio

import android.util.AtomicFile
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.File
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/**
 * Saved and recent words, newest first, in two small files. Only `saved.json` is part of the owner's
 * backup, see `res/xml/data_extraction_rules.xml`. Used from the main thread.
 */
class Library(folder: File) {
    var saved by mutableStateOf(emptyList<String>())
        private set
    var recent by mutableStateOf(emptyList<String>())
        private set
    var recordsRecent by mutableStateOf(true)
        private set

    private val savedFile = AtomicFile(File(folder, "saved.json"))
    private val recentFile = AtomicFile(File(folder, "recent.json"))

    @Serializable
    private data class Recent(val words: List<String> = emptyList(), val paused: Boolean = false)

    init {
        saved = read<List<String>>(savedFile) ?: emptyList()
        val stored = read<Recent>(recentFile) ?: Recent()
        recent = stored.words
        recordsRecent = !stored.paused
    }

    fun setSaved(word: String, on: Boolean) {
        saved = (if (on) listOf(word) else emptyList()) + (saved - word)
        write(savedFile, saved)
    }

    fun record(word: String) {
        if (!recordsRecent || recent.firstOrNull() == word) return
        recent = (listOf(word) + (recent - word)).take(RECENT_LIMIT)
        writeRecent()
    }

    fun removeRecent(word: String) {
        recent = recent - word
        writeRecent()
    }

    fun clearRecent() {
        recent = emptyList()
        writeRecent()
    }

    fun keepRecent(on: Boolean) {
        recordsRecent = on
        writeRecent()
    }

    private fun writeRecent() = write(recentFile, Recent(recent, paused = !recordsRecent))

    private inline fun <reified T> read(file: AtomicFile): T? =
        runCatching { Json.decodeFromString<T>(file.readFully().decodeToString()) }.getOrNull()

    private inline fun <reified T> write(file: AtomicFile, value: T) {
        val out = file.startWrite()
        try {
            out.write(Json.encodeToString(value).encodeToByteArray())
            file.finishWrite(out)
        } catch (e: java.io.IOException) {
            file.failWrite(out)
        }
    }

    companion object {
        const val RECENT_LIMIT = 200
    }
}
