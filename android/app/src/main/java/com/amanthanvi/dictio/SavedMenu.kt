package com.amanthanvi.dictio

import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.CreateDocument
import androidx.activity.result.contract.ActivityResultContracts.OpenDocument
import androidx.compose.foundation.layout.Box
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.unit.dp
import java.io.IOException
import java.io.OutputStream
import java.io.StringWriter
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private const val DEFAULT_EXPORT_FILENAME = "Dictio saved words.csv"
private val IMPORT_MIME_TYPES = arrayOf(
    "text/csv",
    "text/comma-separated-values",
    "application/csv",
    "text/plain",
)

// Material Symbols `more_vert` (outlined, 24 dp, 960-unit grid). Apache License 2.0, Google.
private val MoreVertIcon: ImageVector =
    ImageVector.Builder("more_vert", 24.dp, 24.dp, 960f, 960f)
        .addGroup(translationY = 960f)
        .addPath(
            addPathNodes(
                "M480-160q-33 0-56.5-23.5T400-240q0-33 23.5-56.5T480-320q33 0 56.5 23.5T560-240q0 33-23.5 56.5T480-160Z" +
                    "m0-240q-33 0-56.5-23.5T400-480q0-33 23.5-56.5T480-560q33 0 56.5 23.5T560-480q0 33-23.5 56.5T480-400Z" +
                    "m0-240q-33 0-56.5-23.5T400-720q0-33 23.5-56.5T480-800q33 0 56.5 23.5T560-720q0 33-23.5 56.5T480-640Z",
            ),
            fill = SolidColor(Color.Black),
        )
        .clearGroup()
        .build()

/**
 * Saved words as a spreadsheet file, so that they are not locked in here. Each row names its source,
 * which Wiktionary's licence asks for.
 */
fun savedWordsCsv(words: List<String>, lexicon: Lexicon): String {
    val out = StringWriter((words.size.coerceAtMost(4_096) * 96).coerceAtLeast(64))
    writeSavedWordsCsv(words, lexicon::rows, out, ::wiktionary)
    return out.toString()
}

internal fun writeSavedWordsCsv(words: List<String>, lexicon: Lexicon, output: OutputStream) {
    output.bufferedWriter(Charsets.UTF_8).use { writer ->
        writeSavedWordsCsv(words, lexicon::rows, writer, ::wiktionary)
    }
}

internal data class TransferNotice(val title: String, val message: String)

/** An accepted document outlives its menu and Activity. Never retain either here. */
internal class SavedTransfers {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    var busy by mutableStateOf(false)
        private set
    var notice by mutableStateOf<TransferNotice?>(null)

    fun start(work: suspend () -> TransferNotice?) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                notice = withContext(Dispatchers.IO) { work() }
            } finally {
                busy = false
            }
        }
    }
}

internal class SavedPickers(val importWords: () -> Unit, val exportWords: () -> Unit)

/** The sidebar can disappear while the system file picker is in front. */
@Composable
internal fun rememberSavedPickers(app: DictioApp, library: Library = app.library): SavedPickers {
    val resolver = app.contentResolver
    val transfers = app.transfers
    val exportLauncher = rememberLauncherForActivityResult(remember { CreateDocument("text/csv") }) { uri ->
        if (uri != null) transfers.start {
            val snapshot = library.savedForExport()
                ?: return@start TransferNotice("Could not export", "Your saved words are unavailable or the list is empty.")
            exportSavedDocument(resolver, uri, snapshot, app.lexicon)?.let { TransferNotice("Could not export", it) }
        }
    }
    val importLauncher = rememberLauncherForActivityResult(remember { OpenDocument() }) { uri ->
        if (uri != null) transfers.start {
            when (val outcome = importSavedDocument(resolver, uri, library, app.lexicon)) {
                is SavedImportResult.Imported -> {
                    val title = if (outcome.summary.added > 0) "Import complete" else "No new words added"
                    TransferNotice(title, formatImportSummary(outcome.summary))
                }
                is SavedImportResult.Failed -> TransferNotice("Could not import", outcome.message)
            }
        }
    }

    return remember(importLauncher, exportLauncher) {
        SavedPickers(
            importWords = { importLauncher.launch(IMPORT_MIME_TYPES) },
            exportWords = { exportLauncher.launch(DEFAULT_EXPORT_FILENAME) },
        )
    }
}

@Composable
internal fun SavedMenu(
    library: Library,
    app: DictioApp,
    pickers: SavedPickers = rememberSavedPickers(app, library),
    menuOpen: MutableState<Boolean> = remember { mutableStateOf(false) },
    onOpen: () -> Unit = {},
) {
    val transfers = app.transfers
    val busy = transfers.busy
    val canExport by remember(library) { derivedStateOf { library.canExportSaved } }
    var expanded by menuOpen
    Box {
        IconButton(
            onClick = {
                onOpen()
                expanded = true
            },
            enabled = library.ready && !busy,
        ) {
            Icon(MoreVertIcon, "Saved words menu")
        }
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
        ) {
            DropdownMenuItem(
                text = { Text("Import saved words") },
                enabled = library.ready && !busy,
                onClick = {
                    expanded = false
                    try {
                        pickers.importWords()
                    } catch (_: ActivityNotFoundException) {
                        transfers.notice = TransferNotice("Could not import", "No file picker is available on this device.")
                    }
                },
            )
            DropdownMenuItem(
                text = { Text("Export saved words") },
                enabled = canExport && !busy,
                onClick = {
                    expanded = false
                    try {
                        pickers.exportWords()
                    } catch (_: ActivityNotFoundException) {
                        transfers.notice = TransferNotice("Could not export", "No file picker is available on this device.")
                    }
                },
            )
        }
    }
}

@Composable
internal fun TransferNoticeDialog(transfers: SavedTransfers) {
    val notice = transfers.notice
    if (notice != null) {
        AlertDialog(
            onDismissRequest = { transfers.notice = null },
            confirmButton = {
                TextButton(onClick = { transfers.notice = null }) {
                    Text("OK")
                }
            },
            title = { Text(notice.title) },
            text = { Text(notice.message) },
        )
    }
}

private data class DocumentMetadata(
    val displayName: String? = null,
    val sizeBytes: Long? = null,
)

private fun queryDocumentMetadata(resolver: ContentResolver, uri: Uri): DocumentMetadata =
    runCatching {
        resolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
            null,
            null,
            null,
        )?.use { cursor ->
            if (!cursor.moveToFirst()) return@use DocumentMetadata()
            val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
            val name = if (nameIdx >= 0 && !cursor.isNull(nameIdx)) cursor.getString(nameIdx) else null
            val size = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) cursor.getLong(sizeIdx) else null
            DocumentMetadata(displayName = name, sizeBytes = size)
        } ?: DocumentMetadata()
    }.getOrDefault(DocumentMetadata())

private fun exportSavedDocument(
    resolver: ContentResolver,
    uri: Uri,
    words: List<String>,
    lexicon: Lexicon,
): String? {
    val stream = try {
        openWritableStream(resolver, uri)
    } catch (_: IOException) {
        return "Could not write to the selected file."
    } catch (_: SecurityException) {
        return "Could not access the selected file."
    } catch (_: IllegalArgumentException) {
        return "Could not open the selected file."
    } ?: return "Could not open the selected file."

    return try {
        writeSavedWordsCsv(words, lexicon, stream)
        null
    } catch (_: IOException) {
        "Could not finish writing the exported CSV file."
    } catch (_: SecurityException) {
        "Could not access the selected file."
    }
}

private fun openWritableStream(resolver: ContentResolver, uri: Uri): OutputStream? =
    try {
        resolver.openOutputStream(uri, "wt") ?: resolver.openOutputStream(uri, "w")
    } catch (_: IllegalArgumentException) {
        resolver.openOutputStream(uri, "w")
    }

private fun importSavedDocument(
    resolver: ContentResolver,
    uri: Uri,
    library: Library,
    lexicon: Lexicon,
): SavedImportResult {
    val meta = queryDocumentMetadata(resolver, uri)
    val advertisedSize = meta.sizeBytes
    if (advertisedSize != null && advertisedSize > MAX_IMPORT_BYTES) {
        return SavedImportResult.Failed(ImportFailureReason.FileTooLarge.userMessage)
    }
    val mimeType = runCatching { resolver.getType(uri) }.getOrNull()
    val parsed = try {
        resolver.openInputStream(uri)?.use { stream ->
            parseWordImport(stream, mimeType = mimeType, displayName = meta.displayName)
        } ?: return SavedImportResult.Failed(ImportFailureReason.IoError.userMessage)
    } catch (_: IOException) {
        return SavedImportResult.Failed(ImportFailureReason.IoError.userMessage)
    } catch (_: SecurityException) {
        return SavedImportResult.Failed(ImportFailureReason.IoError.userMessage)
    } catch (_: IllegalArgumentException) {
        return SavedImportResult.Failed(ImportFailureReason.IoError.userMessage)
    }

    return when (parsed) {
        is ImportParseResult.Failure -> SavedImportResult.Failed(parsed.reason.userMessage)
        is ImportParseResult.Success -> library.importSavedDurable(parsed.words, lookupRows = lexicon::rows)
    }
}
