package com.amanthanvi.dictio

import android.util.AtomicFile
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.Future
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

    private var savedSet by mutableStateOf<Set<String>>(emptySet())

    private val savedFile = AtomicFile(File(folder, "saved.json"))
    private val recentFile = AtomicFile(File(folder, "recent.json"))

    @Serializable
    private data class Recent(val words: List<String> = emptyList(), val paused: Boolean = false)

    init {
        // Ensure a fresh instance pointed at the same folder sees any just-queued writes.
        flushPendingWrites()
        val loadedSaved = read<List<String>>(savedFile) ?: emptyList()
        saved = loadedSaved
        savedSet = loadedSaved.toSet()
        val stored = read<Recent>(recentFile) ?: Recent()
        recent = stored.words
        recordsRecent = !stored.paused
    }

    internal fun isSaved(word: String): Boolean = word in savedSet

    fun setSaved(word: String, on: Boolean) {
        val next = if (on) {
            if (saved.firstOrNull() == word) return
            if (word in savedSet) listOf(word) + saved.filterNot { it == word } else listOf(word) + saved
        } else {
            if (word !in savedSet) return
            saved.filterNot { it == word }
        }
        saved = next
        savedSet = if (on) savedSet + word else savedSet - word
        enqueueWrite(savedFile) { Json.encodeToString(next).encodeToByteArray() }
    }

    fun record(word: String) {
        if (!recordsRecent || recent.firstOrNull() == word) return
        val next = (listOf(word) + (recent - word)).take(RECENT_LIMIT)
        recent = next
        writeRecent()
    }

    fun removeRecent(word: String) {
        val next = recent - word
        if (next.size == recent.size) return
        recent = next
        writeRecent()
    }

    fun clearRecent() {
        if (recent.isEmpty()) return
        recent = emptyList()
        writeRecent()
    }

    fun keepRecent(on: Boolean) {
        if (recordsRecent == on) return
        recordsRecent = on
        writeRecent()
    }

    private fun writeRecent() {
        val snapshot = Recent(recent, paused = !recordsRecent)
        enqueueWrite(recentFile) { Json.encodeToString(snapshot).encodeToByteArray() }
    }

    private inline fun <reified T> read(file: AtomicFile): T? =
        runCatching { Json.decodeFromString<T>(file.readFully().decodeToString()) }.getOrNull()

    companion object {
        const val RECENT_LIMIT = 200

        private val writer = Executors.newSingleThreadExecutor { task -> Thread(task, "dictio-library") }
        private val pending = mutableMapOf<File, () -> ByteArray>()
        @Volatile private var lastWrite: Future<*>? = null

        // A snapshot supersedes any earlier snapshot for this file still waiting to be encoded.
        private fun enqueueWrite(file: AtomicFile, encode: () -> ByteArray) {
            val key = file.baseFile
            synchronized(pending) {
                if (pending.put(key, encode) != null) return
                lastWrite = writer.submit {
                    val latest = synchronized(pending) { pending.remove(key) } ?: return@submit
                    writeBytes(file, latest())
                }
            }
        }

        // The single writer completes in order. Wait only when reopening or leaving the app.
        internal fun flushPendingWrites() {
            try {
                lastWrite?.get()
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }

        private fun writeBytes(file: AtomicFile, bytes: ByteArray) {
            val out = try {
                file.startWrite()
            } catch (_: java.io.IOException) {
                return
            }
            try {
                out.write(bytes)
                file.finishWrite(out)
            } catch (e: java.io.IOException) {
                file.failWrite(out)
            }
        }
    }
}
