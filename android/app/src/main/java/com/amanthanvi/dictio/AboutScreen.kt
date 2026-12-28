package com.amanthanvi.dictio

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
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
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AboutScreen(back: () -> Unit) {
    val context = LocalContext.current
    val library = context.library
    val edition = context.lexicon.edition
    val browser = LocalUriHandler.current
    var privacy by rememberSaveable { mutableStateOf(false) }
    var notices by rememberSaveable { mutableStateOf(false) }

    Scaffold(
        topBar = {
            TopAppBar({ Text("About Dictio", Modifier.semantics { heading() }) }, navigationIcon = { IconButton(back) { Icon(Icons.Back, "Back") } })
        },
    ) { inner ->
        Column(Modifier.fillMaxWidth().padding(inner).verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally) {
            Column(Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 32.dp)) {
                Section("Dictionary")
                Fact("Words and phrases", "%,d".format(edition.headwords))
                Fact("Other forms", "%,d".format(edition.forms))
                Fact("Edition", edition.edition)

                Row(
                    Modifier.fillMaxWidth().padding(top = 16.dp)
                        .clickable(role = Role.Button) { privacy = !privacy }
                        .semantics { stateDescription = if (privacy) "Expanded" else "Collapsed" }
                        .defaultMinSize(minHeight = 52.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Privacy & history", Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
                    Icon(if (privacy) Icons.Collapse else Icons.Expand, null)
                }
                if (privacy) {
                    Row(
                        Modifier.fillMaxWidth().toggleable(library.recordsRecent, enabled = library.ready, role = Role.Switch, onValueChange = library::keepRecent)
                            .defaultMinSize(minHeight = 56.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text("Keep recent words", Modifier.weight(1f))
                        Switch(library.recordsRecent, null, enabled = library.ready)
                    }
                    Prose("Recent keeps the last 200 words you open on this device. Tap Clear in Recent to erase them. Only saved words go into device backups.")
                    Prose("Dictio has no network permission, account, ads or analytics. Links open in your browser when you tap them.")
                    LinkRow("Privacy policy") { browser.openUri("https://github.com/amanthanvi/dictio/blob/main/docs/privacy.md") }
                }

                Section("Looking up words")
                Prose("Tap a word in a definition to read its meaning without leaving the entry.")
                Prose("Use ? for one missing letter, as in cr?ss. Use * for any number of letters, as in *ology.")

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

}

@Composable
private fun Section(title: String) = Text(
    title, Modifier.padding(top = 32.dp, bottom = 8.dp).semantics { heading() },
    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold,
)

@Composable
private fun Prose(text: String) = Text(text, Modifier.padding(bottom = 12.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)

@Composable
private fun Fact(name: String, value: String) = FlowRow(
    Modifier.fillMaxWidth().padding(vertical = 8.dp).semantics(mergeDescendants = true) {},
    horizontalArrangement = Arrangement.SpaceBetween,
    verticalArrangement = Arrangement.spacedBy(4.dp),
) {
    Text(name, Modifier.padding(end = 12.dp).alignByBaseline())
    Text(value, Modifier.alignByBaseline(), color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun LinkRow(text: String, onClick: () -> Unit) = Text(
    text, Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onClick).defaultMinSize(minHeight = 48.dp).wrapContentHeight(),
    fontWeight = FontWeight.SemiBold,
)
