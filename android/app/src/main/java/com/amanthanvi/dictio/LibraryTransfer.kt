package com.amanthanvi.dictio

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.Writer
import java.util.Locale

const val MAX_IMPORT_BYTES: Int = 16 * 1024 * 1024
const val MAX_IMPORT_WORDS: Int = 50_000

internal const val MAX_IMPORT_WORD_LENGTH: Int = 512
internal const val EXPORT_BATCH_SIZE: Int = 500
internal const val DICTIO_CSV_HEADER_LINE: String = "word,part of speech,meaning,source"
internal const val WIKTIONARY_LICENSE_SUFFIX: String = " (CC BY-SA 4.0)"
internal val DICTIO_CSV_HEADER: List<String> = listOf("word", "part of speech", "meaning", "source")

enum class ImportFormat {
    DictioCsv,
    PlainText,
}

enum class ImportFailureReason(val userMessage: String) {
    Empty("No words were found in this file."),
    FileTooLarge("This file is too large to import. The limit is 16 MB."),
    TooManyWords("This file has more than 50,000 words. Split it into smaller files to import."),
    InvalidEncoding("This file could not be read as UTF-8 text."),
    MalformedCsv("This CSV file is malformed and could not be imported."),
    WrongCsvHeader("CSV files must start with the Dictio header: word,part of speech,meaning,source."),
    MalformedText("This file could not be read as a plain word list."),
    IoError("Could not read the selected file."),
}

sealed interface ImportParseResult {
    data class Success(val words: List<String>, val format: ImportFormat) : ImportParseResult
    data class Failure(val reason: ImportFailureReason) : ImportParseResult
}

data class SavedMergePlan(
    val merged: List<String>,
    val addedWords: List<String>,
    val duplicates: Int,
)

data class ImportSummary(
    val added: Int,
    val duplicates: Int,
    val unavailable: Int,
)

sealed interface SavedImportResult {
    data class Imported(val summary: ImportSummary) : SavedImportResult
    data class Failed(val message: String) : SavedImportResult
}

/**
 * Parses a bounded UTF-8 file (with optional BOM) into an ordered list of words/phrases.
 *
 * Accepts either a Dictio export CSV (exact header `word,part of speech,meaning,source`, full
 * RFC 4180 multiline quoted fields and doubled quotes) or plain UTF-8 text with one word/phrase
 * per line. Preserves capitalization, spelling, and file order; rejects malformed or oversized
 * inputs without mutating library state.
 */
fun parseWordImport(
    input: InputStream,
    mimeType: String? = null,
    displayName: String? = null,
    maxBytes: Int = MAX_IMPORT_BYTES,
    maxWords: Int = MAX_IMPORT_WORDS,
): ImportParseResult {
    require(maxBytes > 0) { "maxBytes must be positive" }
    require(maxWords > 0) { "maxWords must be positive" }
    val bytes = try {
        readBoundedBytes(input, maxBytes)
            ?: return ImportParseResult.Failure(ImportFailureReason.FileTooLarge)
    } catch (_: IOException) {
        return ImportParseResult.Failure(ImportFailureReason.IoError)
    }
    return parseWordImport(bytes, mimeType, displayName, maxBytes, maxWords)
}

fun parseWordImport(
    bytes: ByteArray,
    mimeType: String? = null,
    displayName: String? = null,
    maxBytes: Int = MAX_IMPORT_BYTES,
    maxWords: Int = MAX_IMPORT_WORDS,
): ImportParseResult {
    require(maxBytes > 0) { "maxBytes must be positive" }
    require(maxWords > 0) { "maxWords must be positive" }
    if (bytes.size > maxBytes) {
        return ImportParseResult.Failure(ImportFailureReason.FileTooLarge)
    }
    val rawText = try {
        bytes.decodeToString(throwOnInvalidSequence = true)
    } catch (_: CharacterCodingException) {
        return ImportParseResult.Failure(ImportFailureReason.InvalidEncoding)
    }
    val text = if (rawText.startsWith('\uFEFF')) rawText.substring(1) else rawText
    val csvHint = isCsvHint(mimeType, displayName)

    if (containsDisallowedControlChar(text)) {
        return ImportParseResult.Failure(
            if (csvHint) ImportFailureReason.MalformedCsv else ImportFailureReason.MalformedText,
        )
    }
    if (text.isBlank()) {
        return ImportParseResult.Failure(ImportFailureReason.Empty)
    }

    val headerCheck = tryParseDictioHeader(text)
    if (headerCheck != null) {
        return parseDictioCsvBody(text, headerCheck, maxWords)
    }
    if (csvHint) {
        return ImportParseResult.Failure(ImportFailureReason.WrongCsvHeader)
    }
    return parsePlainTextWords(text, maxWords)
}

/**
 * Merges incoming words after existing saved words, preserving exact capitalization, spelling,
 * and file order, while deduplicating exact matches against both existing words and earlier rows.
 */
fun planSavedMerge(existing: List<String>, incoming: List<String>): SavedMergePlan =
    indexedSavedMerge(existing, incoming).first

// The membership index is already complete when the merge finishes.
internal fun indexedSavedMerge(
    existing: List<String>,
    incoming: List<String>,
): Pair<SavedMergePlan, Set<String>> {
    val seen = HashSet<String>((existing.size + incoming.size).coerceAtLeast(16) * 2)
    for (word in existing) seen.add(word)

    val added = ArrayList<String>()
    var duplicates = 0
    for (word in incoming) {
        if (seen.add(word)) {
            added += word
        } else {
            duplicates++
        }
    }
    if (added.isEmpty()) {
        return SavedMergePlan(existing, emptyList(), duplicates) to seen
    }
    val merged = ArrayList<String>(existing.size + added.size)
    merged.addAll(existing)
    merged.addAll(added)
    return SavedMergePlan(merged, added, duplicates) to seen
}

/** Formats an import outcome in plain, sanitized language covering added/duplicate/unavailable. */
fun formatImportSummary(summary: ImportSummary): String {
    if (summary.added == 0) {
        return if (summary.duplicates > 0) {
            "No new words added. ${plural(summary.duplicates, "duplicate")} skipped."
        } else {
            ImportFailureReason.Empty.userMessage
        }
    }
    val details = buildList {
        if (summary.duplicates > 0) add("${plural(summary.duplicates, "duplicate")} skipped")
        if (summary.unavailable > 0) add("${summary.unavailable} unavailable in this edition")
    }
    val lead = "Added ${plural(summary.added, "word")}."
    return if (details.isEmpty()) lead else "$lead ${details.joinToString(", ")}."
}

internal fun countUnavailableWords(
    words: List<String>,
    lookupRows: (List<String>) -> List<Hit>,
    batchSize: Int = EXPORT_BATCH_SIZE,
): Int {
    if (words.isEmpty()) return 0
    require(batchSize > 0) { "batchSize must be positive" }
    // Nearby words share compressed blocks. Group only the lookup copy
    // and fold a short prefix once, even for long, nearly identical words.
    val lookups = if (words.size <= batchSize) words else {
        words.map { it.take(5).lowercase() to it }.sortedBy { it.first }.map { it.second }
    }
    var unavailable = 0
    var index = 0
    while (index < lookups.size) {
        val end = (index + batchSize).coerceAtMost(lookups.size)
        val chunk = lookups.subList(index, end)
        val queryable = chunk.filter { '\n' !in it && '\r' !in it }
        val found = if (queryable.isEmpty()) {
            emptySet()
        } else {
            val hits = lookupRows(queryable)
            HashSet<String>(hits.size * 2 + 1).apply {
                for (hit in hits) add(hit.word)
            }
        }
        for (word in chunk) {
            if (word !in found) unavailable++
        }
        index = end
    }
    return unavailable
}

/**
 * Streams saved words as RFC 4180 CSV with Wiktionary CC BY-SA 4.0 attribution, querying
 * definitions in bounded batches to keep peak memory low on large lists.
 */
internal fun writeSavedWordsCsv(
    words: List<String>,
    lookupRows: (List<String>) -> List<Hit>,
    output: Writer,
    sourceUrl: (String) -> String,
    batchSize: Int = EXPORT_BATCH_SIZE,
) {
    require(batchSize > 0) { "batchSize must be positive" }
    output.write(DICTIO_CSV_HEADER_LINE)
    output.write("\r\n")
    if (words.isEmpty()) {
        output.flush()
        return
    }
    var index = 0
    while (index < words.size) {
        val end = (index + batchSize).coerceAtMost(words.size)
        val chunk = words.subList(index, end)
        val queryable = chunk.filter { '\n' !in it && '\r' !in it }
        val hits = if (queryable.isEmpty()) {
            emptyMap()
        } else {
            lookupRows(queryable).associateBy { it.word }
        }
        for (word in chunk) {
            val hit = hits[word]
            writeCsvField(output, word)
            output.write(','.code)
            writeCsvField(output, hit?.pos.orEmpty())
            output.write(','.code)
            writeCsvField(output, hit?.gloss.orEmpty())
            output.write(','.code)
            writeCsvField(output, "${sourceUrl(word)}$WIKTIONARY_LICENSE_SUFFIX")
            output.write("\r\n")
        }
        index = end
    }
    output.flush()
}

private fun writeCsvField(output: Writer, value: String) {
    output.write('"'.code)
    output.write(value.replace("\"", "\"\""))
    output.write('"'.code)
}

private fun readBoundedBytes(input: InputStream, maxBytes: Int): ByteArray? {
    val out = ByteArrayOutputStream()
    val buffer = ByteArray(8 * 1024)
    var total = 0
    while (true) {
        val read = input.read(buffer)
        if (read < 0) break
        total += read
        if (total > maxBytes) return null
        out.write(buffer, 0, read)
    }
    return out.toByteArray()
}

private fun isCsvHint(mimeType: String?, displayName: String?): Boolean {
    val normalizedMime = mimeType?.substringBefore(';')?.trim()?.lowercase(Locale.ROOT)
    if (normalizedMime in setOf("text/csv", "text/comma-separated-values", "application/csv")) {
        return true
    }
    val name = displayName?.trim()?.lowercase(Locale.ROOT)
    return name != null && name.endsWith(".csv")
}

private fun containsDisallowedControlChar(text: String): Boolean {
    for (ch in text) {
        if (ch == '\u0000') return true
        if (ch < ' ' && ch != '\t' && ch != '\n' && ch != '\r') return true
    }
    return false
}

/** Returns the index right after the Dictio CSV header record, or null if line 1 is not the exact header. */
private fun tryParseDictioHeader(text: String): Int? {
    if (!text.startsWith("word,") && !text.startsWith("\"word\",")) return null
    val record = readCsvRecord(text, 0) as? CsvRecord.Row ?: return null
    return if (record.fields == DICTIO_CSV_HEADER) record.nextIndex else null
}

private fun parseDictioCsvBody(text: String, bodyStart: Int, maxWords: Int): ImportParseResult {
    val words = ArrayList<String>()
    var index = bodyStart
    val length = text.length
    while (index < length) {
        when (val record = readCsvRecord(text, index)) {
            CsvRecord.Eof -> break
            is CsvRecord.BlankLine -> {
                // Allow trailing blank lines at EOF only; reject blank lines inside CSV records.
                if (isOnlyNewlines(text, record.nextIndex)) break
                return ImportParseResult.Failure(ImportFailureReason.MalformedCsv)
            }
            CsvRecord.Malformed -> return ImportParseResult.Failure(ImportFailureReason.MalformedCsv)
            is CsvRecord.Row -> {
                if (record.fields.size != DICTIO_CSV_HEADER.size) {
                    return ImportParseResult.Failure(ImportFailureReason.MalformedCsv)
                }
                val rawWord = record.fields[0]
                if ('\r' in rawWord || '\n' in rawWord) {
                    return ImportParseResult.Failure(ImportFailureReason.MalformedCsv)
                }
                val word = rawWord.trim()
                if (word.isEmpty() || word.length > MAX_IMPORT_WORD_LENGTH) {
                    return ImportParseResult.Failure(ImportFailureReason.MalformedCsv)
                }
                if (words.size >= maxWords) {
                    return ImportParseResult.Failure(ImportFailureReason.TooManyWords)
                }
                words += word
                index = record.nextIndex
            }
        }
    }
    if (words.isEmpty()) {
        return ImportParseResult.Failure(ImportFailureReason.Empty)
    }
    return ImportParseResult.Success(words, ImportFormat.DictioCsv)
}

private sealed interface CsvRecord {
    data object Eof : CsvRecord
    data class BlankLine(val nextIndex: Int) : CsvRecord
    data class Row(val fields: List<String>, val nextIndex: Int) : CsvRecord
    data object Malformed : CsvRecord
}

private fun readCsvRecord(text: String, start: Int): CsvRecord {
    val n = text.length
    var i = start
    if (i >= n) return CsvRecord.Eof
    if (text[i] == '\r') {
        val next = if (i + 1 < n && text[i + 1] == '\n') i + 2 else i + 1
        return CsvRecord.BlankLine(next)
    }
    if (text[i] == '\n') {
        return CsvRecord.BlankLine(i + 1)
    }

    val fields = ArrayList<String>(4)
    while (true) {
        if (i < n && text[i] == '"') {
            i++
            val sb = StringBuilder()
            var closed = false
            while (i < n) {
                val c = text[i]
                if (c == '"') {
                    if (i + 1 < n && text[i + 1] == '"') {
                        sb.append('"')
                        i += 2
                    } else {
                        i++
                        closed = true
                        break
                    }
                } else {
                    sb.append(c)
                    i++
                }
            }
            if (!closed) return CsvRecord.Malformed
            fields += sb.toString()
            if (i >= n) return CsvRecord.Row(fields, i)
            when (text[i]) {
                ',' -> i++
                '\r' -> {
                    i += if (i + 1 < n && text[i + 1] == '\n') 2 else 1
                    return CsvRecord.Row(fields, i)
                }
                '\n' -> return CsvRecord.Row(fields, i + 1)
                else -> return CsvRecord.Malformed
            }
        } else {
            val fieldStart = i
            while (i < n) {
                val c = text[i]
                if (c == '"') return CsvRecord.Malformed
                if (c == ',' || c == '\r' || c == '\n') break
                i++
            }
            fields += text.substring(fieldStart, i)
            if (i >= n) return CsvRecord.Row(fields, i)
            when (text[i]) {
                ',' -> i++
                '\r' -> {
                    i += if (i + 1 < n && text[i + 1] == '\n') 2 else 1
                    return CsvRecord.Row(fields, i)
                }
                '\n' -> return CsvRecord.Row(fields, i + 1)
                else -> return CsvRecord.Malformed
            }
        }
    }
}

private fun isOnlyNewlines(text: String, start: Int): Boolean {
    for (i in start until text.length) {
        val c = text[i]
        if (c != '\r' && c != '\n') return false
    }
    return true
}

private fun parsePlainTextWords(text: String, maxWords: Int): ImportParseResult {
    val words = ArrayList<String>()
    val n = text.length
    var lineStart = 0
    var i = 0
    while (i <= n) {
        val atEnd = i == n
        val c = if (atEnd) '\n' else text[i]
        if (atEnd || c == '\n' || c == '\r') {
            val line = text.substring(lineStart, i).trim()
            if (line.isNotEmpty()) {
                if (line.length > MAX_IMPORT_WORD_LENGTH) {
                    return ImportParseResult.Failure(ImportFailureReason.MalformedText)
                }
                if (words.size >= maxWords) {
                    return ImportParseResult.Failure(ImportFailureReason.TooManyWords)
                }
                words += line
            }
            if (c == '\r' && i + 1 < n && text[i + 1] == '\n') {
                i += 2
            } else {
                i++
            }
            lineStart = i
        } else {
            i++
        }
    }
    if (words.isEmpty()) {
        return ImportParseResult.Failure(ImportFailureReason.Empty)
    }
    return ImportParseResult.Success(words, ImportFormat.PlainText)
}

private fun plural(count: Int, singular: String): String =
    if (count == 1) "1 $singular" else "$count ${singular}s"
