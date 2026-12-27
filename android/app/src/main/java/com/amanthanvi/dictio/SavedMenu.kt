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
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import java.io.BufferedOutputStream
import java.io.IOException
import java.io.OutputStream
import java.io.OutputStreamWriter
import java.io.StringWriter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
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
    OutputStreamWriter(BufferedOutputStream(output), Charsets.UTF_8).use { writer ->
        writeSavedWordsCsv(words, lexicon::rows, writer, ::wiktionary)
    }
}

/**
 * Contextual Saved toolbar menu offering local import (even when Saved is empty) and CSV export
 * through system document pickers without storage permissions or networking.
 */
@Composable
fun SavedMenu(library: Library, app: DictioApp) {
    val resolver = LocalContext.current.contentResolver
    val scope = rememberCoroutineScope()
    val hasSaved by remember(library) { derivedStateOf { library.saved.isNotEmpty() } }
    var expanded by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var dialogTitle by rememberSaveable { mutableStateOf<String?>(null) }
    var dialogMessage by rememberSaveable { mutableStateOf<String?>(null) }

    val showDialog = remember {
        { title: String, message: String ->
            dialogTitle = title
            dialogMessage = message
        }
    }

    val exportLauncher = rememberLauncherForActivityResult(CreateDocument("text/csv")) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        val snapshot = library.saved
        if (snapshot.isEmpty()) return@rememberLauncherForActivityResult
        busy = true
        scope.launch {
            val failedMessage = try {
                withContext(Dispatchers.IO + NonCancellable) {
                    exportSavedDocument(resolver, uri, snapshot, app.lexicon)
                }
            } finally {
                busy = false
            }
            if (failedMessage != null) {
                showDialog("Could not export", failedMessage)
            }
        }
    }

    val importLauncher = rememberLauncherForActivityResult(OpenDocument()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        busy = true
        scope.launch {
            val outcome = try {
                withContext(Dispatchers.IO + NonCancellable) {
                    importSavedDocument(resolver, uri, library, app.lexicon)
                }
            } finally {
                busy = false
            }
            when (outcome) {
                is SavedImportResult.Imported -> {
                    val title = if (outcome.summary.added > 0) "Import complete" else "No new words added"
                    showDialog(title, formatImportSummary(outcome.summary))
                }
                is SavedImportResult.Failed -> {
                    showDialog("Could not import", outcome.message)
                }
            }
        }
    }

    Box {
        IconButton(
            onClick = { expanded = true },
            enabled = !busy,
        ) {
            Icon(MoreVertIcon, "Saved words menu")
        }
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
        ) {
            DropdownMenuItem(
                text = { Text("Import saved words") },
                enabled = !busy,
                onClick = {
                    expanded = false
                    try {
                        importLauncher.launch(IMPORT_MIME_TYPES)
                    } catch (_: ActivityNotFoundException) {
                        showDialog("Could not import", "No file picker is available on this device.")
                    }
                },
            )
            DropdownMenuItem(
                text = { Text("Export saved words") },
                enabled = hasSaved && !busy,
                onClick = {
                    expanded = false
                    try {
                        exportLauncher.launch(DEFAULT_EXPORT_FILENAME)
                    } catch (_: ActivityNotFoundException) {
                        showDialog("Could not export", "No file picker is available on this device.")
                    }
                },
            )
        }
    }

    val title = dialogTitle
    val message = dialogMessage
    if (title != null && message != null) {
        AlertDialog(
            onDismissRequest = {
                dialogTitle = null
                dialogMessage = null
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        dialogTitle = null
                        dialogMessage = null
                    },
                ) {
                    Text("OK")
                }
            },
            title = { Text(title) },
            text = { Text(message) },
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
