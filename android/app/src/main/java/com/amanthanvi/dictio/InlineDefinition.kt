package com.amanthanvi.dictio

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

private val CardShape = RoundedCornerShape(14.dp)
private val ForwardIconModifier = Modifier.size(20.dp)
private val GlossPadding = Modifier.padding(start = 12.dp, end = 12.dp, bottom = 12.dp)

/** Only the location and headword need to survive navigation and rotation. */
internal data class InlineDefinition(
    val source: String, val offset: Int, val word: String, val collapsed: Boolean = false,
) : java.io.Serializable

@Composable
internal fun DefinitionText(
    source: String, preview: MutableState<InlineDefinition?>, reader: Reader, text: String,
    label: String = "", color: Color = Color.Unspecified, style: TextStyle = MaterialTheme.typography.bodyLarge,
) {
    // Only the tapped passage (and the previously selected one) recomposes on preview changes.
    val selected by remember(source, preview) {
        derivedStateOf { preview.value?.takeIf { it.source == source } }
    }
    // Re-entering the viewport or going Back must not pull the reader to a
    // previously opened preview. Scroll only in response to a new tap.
    val reveal = remember { booleanArrayOf(false) }
    val onTap: (String, Boolean, Int) -> Unit = remember(source, preview, reader) {
        { token, start, offset ->
            val current = preview.value
            if (current != null && current.source == source && current.offset == offset) {
                preview.value = null
            } else {
                reader.resolve(token, start)?.let {
                    preview.value = InlineDefinition(source, offset, it)
                    reveal[0] = true
                }
            }
        }
    }
    WordText(
        text, label = label, color = color, style = style, selected = selected?.offset, open = onTap,
    )
    val current = selected ?: return
    val context = LocalContext.current
    val hit = remember(current.word) { context.lexicon.rows(listOf(current.word)).firstOrNull() } ?: return
    val library = context.library
    val hitSaved by remember(hit.word, library) { derivedStateOf { library.isSaved(hit.word) } }
    val bring = remember { BringIntoViewRequester() }
    Column(
        Modifier.fillMaxWidth().bringIntoViewRequester(bring)
            .background(MaterialTheme.colorScheme.surfaceContainer, CardShape)
            .semantics { liveRegion = LiveRegionMode.Polite },
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Row(
                Modifier.weight(1f).heightIn(min = 48.dp)
                    .clickable(role = Role.Button) { reader.open(hit.word, false) }
                    .semantics { contentDescription = "Open ${hit.word}" }
                    .padding(start = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Headword(hit.word, 21.sp, hitSaved, Modifier.weight(1f, fill = false).clearAndSetSemantics {})
                Icon(Icons.Forward, null, ForwardIconModifier)
            }
            IconButton(
                {
                    reveal[0] = current.collapsed
                    preview.value = current.copy(collapsed = !current.collapsed)
                },
                Modifier.semantics {
                    customActions = listOf(CustomAccessibilityAction("Dismiss definition") { preview.value = null; true })
                },
            ) {
                if (current.collapsed) Icon(Icons.Expand, "Expand definition")
                else Icon(Icons.Collapse, "Collapse definition")
            }
        }
        if (!current.collapsed) {
            if (" of " in hit.pos) Text(hit.pos, GlossPadding, style = MaterialTheme.typography.bodySmall)
            Text(
                hit.gloss, GlossPadding,
                style = MaterialTheme.typography.bodyMedium,
            )
        }
    }
    LaunchedEffect(current) {
        if (reveal[0] && !current.collapsed) {
            reveal[0] = false
            bring.bringIntoView()
        }
    }
}
