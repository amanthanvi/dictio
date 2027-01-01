package com.amanthanvi.dictio

import java.io.File
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.nio.ByteBuffer
import java.io.IOException
import java.nio.channels.FileChannel
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.CRC32
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.intOrNull

internal const val LIBRARY_SCHEMA_VERSION = 2
internal const val MAX_LIBRARY_FILE_BYTES = 32 * 1024 * 1024

internal data class RecentSnapshot(
    val words: List<String> = emptyList(),
    val paused: Boolean = false,
)

internal enum class RecoverySource {
    LastKnownGood,
    LegacyBackup,
}

internal sealed interface StoreLoadResult<out T> {
    data object Absent : StoreLoadResult<Nothing>
    data class Loaded<T>(
        val value: T,
        val migratedFromLegacy: Boolean,
        val needsBackupSeed: Boolean,
    ) : StoreLoadResult<T>
    data class Recovered<T>(
        val value: T,
        val source: RecoverySource,
        val primaryWasCorrupt: Boolean,
    ) : StoreLoadResult<T>
    data object Corrupted : StoreLoadResult<Nothing>
    data class IoError<T>(val fallbackValue: T? = null) : StoreLoadResult<T>
}

internal interface LibraryStore {
    fun loadSaved(): StoreLoadResult<List<String>>
    fun loadRecent(): StoreLoadResult<RecentSnapshot>
    @Throws(IOException::class)
    fun writeSaved(words: List<String>)
    @Throws(IOException::class)
    fun writeRecent(snapshot: RecentSnapshot)
    fun quarantineSavedPrimary(): Boolean
    fun quarantineRecentPrimary(): Boolean
}

internal data class DecodedStore<T>(
    val value: T,
    val migratedFromLegacy: Boolean,
)

internal object LibraryCodec {
    private val jsonWriter = Json { encodeDefaults = true }
    private val savedV2Keys = setOf("version", "words", "crc32")
    private val recentV1Keys = setOf("words", "paused")
    private val recentV2Keys = setOf("version", "words", "paused", "crc32")

    @Serializable
    private data class SavedEnvelope(
        val version: Int = LIBRARY_SCHEMA_VERSION,
        val words: List<String>,
        val crc32: String,
    )

    @Serializable
    private data class RecentEnvelope(
        val version: Int = LIBRARY_SCHEMA_VERSION,
        val words: List<String>,
        val paused: Boolean,
        val crc32: String,
    )

    fun encodeSaved(words: List<String>): ByteArray {
        val clean = distinctPreservingOrder(words)
        val envelope = SavedEnvelope(
            version = LIBRARY_SCHEMA_VERSION,
            words = clean,
            crc32 = savedCrc32(LIBRARY_SCHEMA_VERSION, clean),
        )
        return jsonWriter.encodeToString(envelope).encodeToByteArray()
    }

    fun decodeSaved(bytes: ByteArray): DecodedStore<List<String>>? {
        val text = decodeUtf8Strict(bytes) ?: return null
        if (text.isBlank()) return null
        val element = runCatching { Json.parseToJsonElement(text) }.getOrNull() ?: return null
        return when (element) {
            is JsonArray -> {
                val words = decodeStringList(element) ?: return null
                DecodedStore(distinctPreservingOrder(words), migratedFromLegacy = true)
            }
            is JsonObject -> {
                if (!element.keys.all { it in savedV2Keys }) return null
                val version = (element["version"] as? JsonPrimitive)
                    ?.takeIf { !it.isString }?.intOrNull ?: return null
                if (version != LIBRARY_SCHEMA_VERSION) return null
                val rawWords = (element["words"] as? JsonArray)?.let(::decodeStringList) ?: return null
                val crcElement = element["crc32"]
                if (crcElement != null) {
                    val expected = (crcElement as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
                    if (expected != savedCrc32(version, rawWords)) return null
                }
                DecodedStore(distinctPreservingOrder(rawWords), migratedFromLegacy = false)
            }
            else -> null
        }
    }

    fun encodeRecent(snapshot: RecentSnapshot, limit: Int = Library.RECENT_LIMIT): ByteArray {
        val clean = distinctPreservingOrder(snapshot.words).take(limit)
        val envelope = RecentEnvelope(
            version = LIBRARY_SCHEMA_VERSION,
            words = clean,
            paused = snapshot.paused,
            crc32 = recentCrc32(LIBRARY_SCHEMA_VERSION, clean, snapshot.paused),
        )
        return jsonWriter.encodeToString(envelope).encodeToByteArray()
    }

    fun decodeRecent(bytes: ByteArray, limit: Int = Library.RECENT_LIMIT): DecodedStore<RecentSnapshot>? {
        val text = decodeUtf8Strict(bytes) ?: return null
        if (text.isBlank()) return null
        val element = runCatching { Json.parseToJsonElement(text) }.getOrNull() ?: return null
        if (element !is JsonObject) return null

        val versionElement = element["version"]
        if (versionElement == null) {
            if (!element.keys.all { it in recentV1Keys }) return null
            val words = when (val w = element["words"]) {
                null -> emptyList()
                is JsonArray -> decodeStringList(w) ?: return null
                else -> return null
            }
            val paused = when (val p = element["paused"]) {
                null -> false
                is JsonPrimitive -> if (p.isString) return null else p.booleanOrNull ?: return null
                else -> return null
            }
            return DecodedStore(
                RecentSnapshot(distinctPreservingOrder(words).take(limit), paused),
                migratedFromLegacy = true,
            )
        }

        if (!element.keys.all { it in recentV2Keys }) return null
        val version = (versionElement as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull ?: return null
        if (version != LIBRARY_SCHEMA_VERSION) return null
        val rawWords = (element["words"] as? JsonArray)?.let(::decodeStringList) ?: return null
        val paused = (element["paused"] as? JsonPrimitive)
            ?.takeIf { !it.isString }?.booleanOrNull ?: return null
        val crcElement = element["crc32"]
        if (crcElement != null) {
            val expected = (crcElement as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
            if (expected != recentCrc32(version, rawWords, paused)) return null
        }
        return DecodedStore(
            RecentSnapshot(distinctPreservingOrder(rawWords).take(limit), paused),
            migratedFromLegacy = false,
        )
    }

    private fun decodeUtf8Strict(bytes: ByteArray): String? =
        try {
            bytes.decodeToString(throwOnInvalidSequence = true)
        } catch (_: CharacterCodingException) {
            null
        }

    private fun decodeStringList(array: JsonArray): List<String>? {
        val result = ArrayList<String>(array.size)
        for (item in array) {
            val primitive = item as? JsonPrimitive ?: return null
            if (!primitive.isString) return null
            result += primitive.content
        }
        return result
    }

    private fun distinctPreservingOrder(words: List<String>): List<String> {
        if (words.size <= 1) return words
        val seen = HashSet<String>(words.size * 2)
        val out = ArrayList<String>(words.size)
        for (word in words) {
            if (seen.add(word)) out += word
        }
        return out
    }

    private fun savedCrc32(version: Int, words: List<String>): String {
        val crc = CRC32()
        updateLengthPrefixed(crc, "dictio:saved:v$version")
        updateInt(crc, words.size)
        for (word in words) updateLengthPrefixed(crc, word)
        return crc.value.toString(16).padStart(8, '0')
    }

    private fun recentCrc32(version: Int, words: List<String>, paused: Boolean): String {
        val crc = CRC32()
        updateLengthPrefixed(crc, "dictio:recent:v$version")
        crc.update(if (paused) 1 else 0)
        updateInt(crc, words.size)
        for (word in words) updateLengthPrefixed(crc, word)
        return crc.value.toString(16).padStart(8, '0')
    }

    private fun updateInt(crc: CRC32, value: Int) {
        crc.update((value ushr 24) and 0xFF)
        crc.update((value ushr 16) and 0xFF)
        crc.update((value ushr 8) and 0xFF)
        crc.update(value and 0xFF)
    }

    private fun updateLengthPrefixed(crc: CRC32, value: String) {
        val bytes = value.toByteArray(Charsets.UTF_8)
        updateInt(crc, bytes.size)
        crc.update(bytes)
    }
}

/**
 * Durable local file store for `saved.json` and `recent.json`.
 *
 * Writes go to a sibling temporary file, fsync its file descriptor, atomically replace the target,
 * fsync the directory on a best-effort basis, and refresh an independent `.good` backup.
 * Legacy v1 files and interrupted Android `AtomicFile` `.bak`/`.new` artifacts are handled cleanly.
 */
internal class FileLibraryStore(private val folder: File) : LibraryStore {
    private val savedPrimary = File(folder, SAVED_FILE_NAME)
    private val recentPrimary = File(folder, RECENT_FILE_NAME)

    override fun loadSaved(): StoreLoadResult<List<String>> =
        loadStore(savedPrimary, LibraryCodec::decodeSaved, LibraryCodec::encodeSaved)

    override fun loadRecent(): StoreLoadResult<RecentSnapshot> =
        loadStore(recentPrimary, LibraryCodec::decodeRecent, LibraryCodec::encodeRecent)

    override fun writeSaved(words: List<String>) {
        writeStore(savedPrimary, LibraryCodec.encodeSaved(words))
    }

    override fun writeRecent(snapshot: RecentSnapshot) {
        writeStore(recentPrimary, LibraryCodec.encodeRecent(snapshot))
    }

    override fun quarantineSavedPrimary(): Boolean = quarantinePrimary(savedPrimary)

    override fun quarantineRecentPrimary(): Boolean = quarantinePrimary(recentPrimary)

    private fun goodFile(primary: File) = File(folder, "${primary.name}.good")
    private fun legacyBackupFile(primary: File) = File(folder, "${primary.name}.bak")
    private fun legacyNewFile(primary: File) = File(folder, "${primary.name}.new")
    private fun corruptFile(primary: File) = File(folder, "${primary.name}.corrupt")

    private sealed interface ReadOutcome {
        data object Absent : ReadOutcome
        data class Bytes(val data: ByteArray) : ReadOutcome
        data object TooLarge : ReadOutcome
        data object IoError : ReadOutcome
    }

    private sealed interface BackupLookup<out T> {
        data object None : BackupLookup<Nothing>
        data class Valid<T>(val value: T, val source: RecoverySource) : BackupLookup<T>
        data object Corrupted : BackupLookup<Nothing>
        data object IoError : BackupLookup<Nothing>
    }

    private fun <T> loadStore(
        primary: File,
        decode: (ByteArray) -> DecodedStore<T>?,
        encode: (T) -> ByteArray,
    ): StoreLoadResult<T> {
        if (folder.exists() && !folder.isDirectory) {
            return StoreLoadResult.IoError()
        }
        cleanupInterruptedTemps(primary)

        return when (val primaryRead = readBytesBounded(primary)) {
            is ReadOutcome.Bytes -> {
                val decoded = decode(primaryRead.data)
                if (decoded != null) {
                    val good = goodFile(primary)
                    val needsBackupSeed = !good.isFile
                    if (!needsBackupSeed && !decoded.migratedFromLegacy) {
                        ignoreErrors { legacyBackupFile(primary).delete() }
                    }
                    StoreLoadResult.Loaded(
                        value = decoded.value,
                        migratedFromLegacy = decoded.migratedFromLegacy,
                        needsBackupSeed = needsBackupSeed,
                    )
                } else {
                    recoverCorruptedPrimary(primary, decode, encode)
                }
            }
            ReadOutcome.TooLarge -> recoverCorruptedPrimary(primary, decode, encode)
            ReadOutcome.Absent -> {
                when (val backup = readBackup(primary, decode)) {
                    BackupLookup.None -> StoreLoadResult.Absent
                    is BackupLookup.Valid -> {
                        restorePrimaryFromBackup(primary, backup.value, backup.source, encode)
                        StoreLoadResult.Recovered(
                            value = backup.value,
                            source = backup.source,
                            primaryWasCorrupt = false,
                        )
                    }
                    BackupLookup.Corrupted -> StoreLoadResult.Corrupted
                    BackupLookup.IoError -> StoreLoadResult.IoError()
                }
            }
            ReadOutcome.IoError -> {
                val fallback = (readBackup(primary, decode) as? BackupLookup.Valid)?.value
                StoreLoadResult.IoError(fallbackValue = fallback)
            }
        }
    }

    private fun <T> recoverCorruptedPrimary(
        primary: File,
        decode: (ByteArray) -> DecodedStore<T>?,
        encode: (T) -> ByteArray,
    ): StoreLoadResult<T> {
        val backup = readBackup(primary, decode)
        if (backup is BackupLookup.Valid) {
            if (!quarantinePrimary(primary)) {
                // A readable backup does not authorize overwriting the original.
                return StoreLoadResult.IoError(fallbackValue = backup.value)
            }
            restorePrimaryFromBackup(primary, backup.value, backup.source, encode)
            return StoreLoadResult.Recovered(
                value = backup.value,
                source = backup.source,
                primaryWasCorrupt = true,
            )
        }
        return StoreLoadResult.Corrupted
    }

    private fun <T> restorePrimaryFromBackup(
        primary: File,
        value: T,
        source: RecoverySource,
        encode: (T) -> ByteArray,
    ) {
        ignoreErrors {
            val encoded = encode(value)
            writeAtomically(primary, encoded)
            ignoreErrors { writeAtomically(goodFile(primary), encoded) }
            if (source == RecoverySource.LegacyBackup) {
                ignoreErrors { legacyBackupFile(primary).delete() }
            }
        }
    }

    private fun <T> readBackup(
        primary: File,
        decode: (ByteArray) -> DecodedStore<T>?,
    ): BackupLookup<T> {
        val candidates = listOf(
            goodFile(primary) to RecoverySource.LastKnownGood,
            legacyBackupFile(primary) to RecoverySource.LegacyBackup,
        )
        var sawCorrupt = false
        var sawIoError = false
        for ((file, source) in candidates) {
            when (val read = readBytesBounded(file)) {
                ReadOutcome.Absent -> Unit
                ReadOutcome.TooLarge -> sawCorrupt = true
                ReadOutcome.IoError -> sawIoError = true
                is ReadOutcome.Bytes -> {
                    val decoded = decode(read.data)
                    if (decoded != null) {
                        return BackupLookup.Valid(decoded.value, source)
                    }
                    sawCorrupt = true
                }
            }
        }
        return when {
            sawCorrupt -> BackupLookup.Corrupted
            sawIoError -> BackupLookup.IoError
            else -> BackupLookup.None
        }
    }

    private fun writeStore(primary: File, bytes: ByteArray) {
        val mirror = goodFile(primary)
        val legacy = legacyBackupFile(primary)
        writeAtomically(primary, bytes) {
            if (primary == recentPrimary && primary.isFile) {
                // Invalidate old history only after staging the new file. A
                // crash before replacement leaves the old primary intact.
                // A crash afterwards cannot resurrect erased words or undo Pause.
                Files.deleteIfExists(mirror.toPath())
                Files.deleteIfExists(legacy.toPath())
            }
        }
        ignoreErrors { writeAtomically(mirror, bytes) }
        ignoreErrors { if (legacy.isFile) legacy.delete() }
    }

    private fun quarantinePrimary(primary: File): Boolean {
        if (!primary.isFile) return false
        return try {
            // Reserve the destination before the replacing rename. Keep the
            // original .corrupt path, and never reuse it for later recoveries.
            val first = corruptFile(primary)
            val target = if (first.createNewFile()) first else {
                if (!Files.isRegularFile(first.toPath(), LinkOption.NOFOLLOW_LINKS)) return false
                File.createTempFile("${first.name}.", "", folder)
            }
            try {
                moveAtomically(primary, target)
            } catch (error: IOException) {
                ignoreErrors { target.delete() }
                throw error
            }
            syncDirectoryBestEffort(folder)
            true
        } catch (_: IOException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    private fun cleanupInterruptedTemps(primary: File) {
        if (!folder.isDirectory) return
        val tempPrefix = "${primary.name}.tmp."
        val mirrorPrefix = "${primary.name}.good.tmp."
        ignoreErrors {
            val legacyNew = legacyNewFile(primary)
            if (legacyNew.isFile) legacyNew.delete()
            folder.listFiles()?.forEach { child ->
                if (child.isFile && (child.name.startsWith(tempPrefix) || child.name.startsWith(mirrorPrefix))) {
                    child.delete()
                }
            }
        }
    }

    private fun readBytesBounded(file: File): ReadOutcome {
        val path = file.toPath()
        try {
            if (!Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS)) {
                return if (Files.notExists(path, LinkOption.NOFOLLOW_LINKS)) ReadOutcome.Absent else ReadOutcome.IoError
            }
            FileInputStream(file).use { input ->
                // Regular library files are atomically replaced, never
                // extended in place. Read the open descriptor's exact size,
                // with one bounded allocation. Treat a concurrent resize
                // as an I/O failure instead of overwriting a partial read.
                val size = input.channel.size()
                if (size > MAX_LIBRARY_FILE_BYTES) return ReadOutcome.TooLarge
                val bytes = ByteArray(size.toInt())
                var offset = 0
                while (offset < bytes.size) {
                    val n = input.read(bytes, offset, bytes.size - offset)
                    if (n <= 0) return ReadOutcome.IoError
                    offset += n
                }
                if (input.read() != -1) return ReadOutcome.IoError
                return ReadOutcome.Bytes(bytes)
            }
        } catch (_: FileNotFoundException) {
            return if (Files.notExists(path, LinkOption.NOFOLLOW_LINKS)) ReadOutcome.Absent else ReadOutcome.IoError
        } catch (_: IOException) {
            return ReadOutcome.IoError
        } catch (_: SecurityException) {
            return ReadOutcome.IoError
        }
    }

    companion object {
        const val SAVED_FILE_NAME = "saved.json"
        const val RECENT_FILE_NAME = "recent.json"

        private val tempSequence = AtomicLong(0L)

        @Throws(IOException::class)
        internal fun writeAtomically(target: File, bytes: ByteArray, beforeReplace: () -> Unit = {}) {
            if (bytes.size > MAX_LIBRARY_FILE_BYTES) throw IOException("Library size limit exceeded")
            val dir = target.parentFile ?: throw IOException("Missing storage directory")
            if (!dir.exists() && !dir.mkdirs() && !dir.exists()) {
                throw IOException("Could not create storage directory")
            }
            if (!dir.isDirectory) {
                throw IOException("Storage path is not a directory")
            }
            if (target.exists() && target.isDirectory) {
                throw IOException("Storage target is a directory")
            }
            val tmp = File(dir, "${target.name}.tmp.${tempSequence.incrementAndGet()}")
            var created = false
            try {
                FileChannel.open(tmp.toPath(), StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE).use { channel ->
                    created = true
                    val buffer = ByteBuffer.wrap(bytes)
                    while (buffer.hasRemaining()) channel.write(buffer)
                    channel.force(true)
                }
                beforeReplace()
                moveAtomically(tmp, target)
                syncDirectoryBestEffort(dir)
            } finally {
                if (created) ignoreErrors { tmp.delete() }
            }
        }

        private inline fun ignoreErrors(block: () -> Unit) {
            try {
                block()
            } catch (_: Exception) {
                // Best-effort secondary cleanup or mirror update.
            }
        }

        @Throws(IOException::class)
        private fun moveAtomically(source: File, target: File) {
            val src = source.toPath()
            val dst = target.toPath()
            try {
                Files.move(src, dst, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(src, dst, StandardCopyOption.REPLACE_EXISTING)
            }
        }

        private fun syncDirectoryBestEffort(dir: File) {
            try {
                FileChannel.open(dir.toPath(), StandardOpenOption.READ).use { channel ->
                    channel.force(true)
                }
            } catch (_: IOException) {
                // Directory fsync is unsupported on some filesystems and sandboxes.
            } catch (_: UnsupportedOperationException) {
                // Ignore when the provider does not support directory channels.
            }
        }
    }
}

/**
 * One serial worker per file kind, shared across Library instances. A large Saved read or
 * import must never sit in front of a Recent read, privacy change or durability fence.
 */
internal class LibraryWriteQueue private constructor(name: String) {
    companion object {
        val saved = LibraryWriteQueue("dictio-saved")
        val recent = LibraryWriteQueue("dictio-recent")
    }

    private val executor = Executors.newSingleThreadExecutor { task ->
        Thread(task, name)
    }
    private val lock = Any()
    private var tail = CompletableFuture.completedFuture(Unit)

    fun initialize(load: () -> Unit) = synchronized(lock) {
        schedule(load)
    }

    private fun schedule(work: () -> Unit): CompletableFuture<Unit> {
        val done = CompletableFuture<Unit>()
        tail = done
        executor.execute {
            try {
                work()
            } finally {
                done.complete(Unit)
            }
        }
        return done
    }

    private class PendingWrite(
        val perform: () -> Unit,
        val onSuccess: () -> Unit,
        val onFailure: () -> Boolean,
        val waiters: MutableList<CompletableFuture<Boolean>>,
    )

    // Each library owns a stream per file. Pending writes can only replace
    // snapshots from that same owner. No global map retains paths or owners.
    inner class Stream(private val onCallbackError: () -> Unit = {}) {
        private var latest = -1L
        private var pending: PendingWrite? = null

        fun enqueue(
            generation: Long,
            perform: () -> Unit,
            onSuccess: () -> Unit,
            onFailure: () -> Boolean,
            waiter: CompletableFuture<Boolean>? = null,
        ): CompletableFuture<Boolean> {
            synchronized(lock) {
                if (generation < latest) {
                    waiter?.complete(false)
                    return CompletableFuture.completedFuture(false)
                }
                latest = generation
                val previous = pending
                val waiters = previous?.waiters ?: mutableListOf()
                if (waiter != null) waiters += waiter
                // Coalesced edits share one fence, including when a failed write
                // hands its waiters to a newer snapshot that carries those edits.
                if (waiters.isEmpty()) waiters += CompletableFuture<Boolean>()
                pending = PendingWrite(perform, onSuccess, onFailure, waiters)
                if (previous == null) schedule { drainOne() }
                return waiters.first()
            }
        }

        private fun drainOne() {
            val task = synchronized(lock) { checkNotNull(pending).also { pending = null } }
            try {
                task.perform()
            } catch (error: Throwable) {
                // The owner decides rollback under its state lock. A later
                // write carries these waiters only when it built on this edit.
                var rolledBack = true
                try {
                    rolledBack = task.onFailure()
                } catch (_: Exception) {
                    // A failed rollback cannot vouch for a newer snapshot.
                    // Fail these waiters even if another write is queued.
                    onCallbackError()
                } finally {
                    val forwarded = !rolledBack && synchronized(lock) {
                        pending?.also { it.waiters.addAll(0, task.waiters) } != null
                    }
                    if (!forwarded) task.waiters.forEach { it.complete(false) }
                }
                if (error !is Exception && error !is OutOfMemoryError) throw error
                return
            }
            try {
                task.onSuccess()
            } catch (_: Exception) {
                // The atomic write already succeeded. Report the stale UI
                // separately without telling an importer to retry the write.
                onCallbackError()
            } finally {
                task.waiters.forEach { it.complete(true) }
            }
        }
    }

    fun flush() {
        // An initialization already queued can enqueue one further task for
        // a backup seed or deferred edits. Reopening must cover both.
        repeat(2) { synchronized(lock) { tail }.join() }
    }
}
