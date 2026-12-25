package com.amanthanvi.dictio

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AboutScreen(back: () -> Unit) {
    val context = LocalContext.current
    val library = context.library
    val edition = context.lexicon.edition
    val browser = LocalUriHandler.current
    var asksToClear by rememberSaveable { mutableStateOf(false) }
    var notices by rememberSaveable { mutableStateOf(false) }

    Scaffold(
        topBar = {
            TopAppBar({ Text("About Dictio", Modifier.semantics { heading() }) }, navigationIcon = { IconButton(back) { Icon(Icons.Back, "Back") } })
        },
    ) { inner ->
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(inner), horizontalAlignment = Alignment.CenterHorizontally) {
            Column(Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 32.dp)) {
                Row(
                    Modifier.fillMaxWidth().toggleable(library.recordsRecent, role = Role.Switch, onValueChange = library::keepRecent)
                        .defaultMinSize(minHeight = 56.dp),
                    Arrangement.SpaceBetween, Alignment.CenterVertically,
                ) {
                    Text("Keep recent words", Modifier.weight(1f))
                    Switch(library.recordsRecent, null)
                }
                if (library.recent.isNotEmpty()) LinkRow("Clear recent words") { asksToClear = true }
                Prose("Recent and saved words are stored only on this device. Saved words are part of your device backup. Recent words are not.")

                Section("Privacy")
                Prose("Dictio cannot use the network. You can check: Android lists everything an app may do under Settings, Apps, Dictio, Permissions, All permissions, and network access is not there. There is no account, no analytics and no ads. Links open in your browser, and only when you tap them.")

                Section("Dictionary")
                Fact("Edition", edition.edition)
                Fact("Words and phrases", "%,d".format(edition.headwords))
                Fact("Other forms", "%,d".format(edition.forms))

                Section("Sources")
                LinkRow("Wiktionary, CC BY-SA 4.0") { browser.openUri("https://en.wiktionary.org") }
                LinkRow("Open English WordNet, CC BY 4.0") { browser.openUri("https://en-word.net") }
                LinkRow("Notices") { notices = !notices }
                if (notices) {
                    val text = remember { context.assets.open("NOTICES.txt").use { it.readBytes().decodeToString() } }
                    Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }

    if (asksToClear) {
        AlertDialog(
            { asksToClear = false },
            confirmButton = { TextButton({ library.clearRecent(); asksToClear = false }) { Text("Clear") } },
            dismissButton = { TextButton({ asksToClear = false }) { Text("Cancel") } },
            title = { Text("Clear all recent words?") },
            text = { Text("Saved words are not affected.") },
        )
    }
}

@Composable
private fun Section(title: String) = Text(
    title, Modifier.padding(top = 32.dp, bottom = 8.dp).semantics { heading() },
    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold,
)

@Composable
private fun Prose(text: String) = Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)

@Composable
private fun Fact(name: String, value: String) = Row(
    Modifier.fillMaxWidth().padding(vertical = 8.dp).semantics(mergeDescendants = true) {}, Arrangement.SpaceBetween,
) {
    Text(name)
    Text(value, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun LinkRow(text: String, onClick: () -> Unit) = Text(
    text, Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onClick).defaultMinSize(minHeight = 48.dp).wrapContentHeight(),
    fontWeight = FontWeight.SemiBold,
)
