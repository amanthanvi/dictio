package com.amanthanvi.dictio

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyListState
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
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.unit.LayoutDirection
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
private val GlossPadding = Modifier.padding(start = 12.dp, end = 12.dp, bottom = 12.dp)

/** Only the location and headword need to survive navigation and rotation. */
internal data class InlineDefinition(
    val source: String, val offset: Int, val word: String, val collapsed: Boolean = false,
) : java.io.Serializable {
    val sense get() = source.substringBefore(':')
}

private class PreviewAnchor : java.io.Serializable {
    var index = -1
    var width = 0
    var height = 0
}

/** The saved selection can outlive the view. Only a mounted page has
 * a requester, shared by whichever sentence is displaying the tray. */
internal class InlinePreview(selection: MutableState<InlineDefinition?>) {
    var value by selection
    val bring = BringIntoViewRequester()
    var visible = false
}

/** Track only an open definition, outside composition. On a resize the lazy
 * list may drop its row entirely before a BringIntoViewRequester can run. */
@Composable
internal fun KeepPreviewInReach(list: LazyListState, preview: InlinePreview) {
    val selection = preview.value ?: return
    val anchor = rememberSaveable(selection.source) { PreviewAnchor() }
    LaunchedEffect(list, selection.source) {
        val key = "sense.${selection.sense}"
        snapshotFlow { list.layoutInfo }.collect { layout ->
            val size = layout.viewportSize
            if (size.height == 0 || size.width == 0) return@collect
            val resized = size.width != anchor.width || size.height != anchor.height
            anchor.width = size.width
            anchor.height = size.height
            val item = layout.visibleItemsInfo.firstOrNull { it.key == key }
            if (resized && anchor.index >= 0) {
                if (item == null) list.scrollToItem(anchor.index)
                // A single sense with examples can exceed the new height.
                // Reveal the tray itself, not the beginning of that sense.
                preview.bring.bringIntoView()
            } else {
                anchor.index = if (preview.visible && item != null) item.index else -1
            }
        }
    }
}

@Composable
internal fun DefinitionText(
    source: String, preview: InlinePreview, reader: Reader, text: String,
    label: String = "", color: Color = Color.Unspecified, style: TextStyle = MaterialTheme.typography.bodyLarge,
    example: Boolean = false, number: String = "",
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
    val rule = MaterialTheme.colorScheme.outlineVariant
    val inset = if (example) {
        Modifier.drawBehind {
            val w = 2.dp.toPx()
            val x = if (layoutDirection == LayoutDirection.Ltr) 0f else size.width - w
            drawRect(rule, topLeft = Offset(x, 0f), size = Size(w, size.height))
        }.padding(start = 10.dp)
    } else Modifier
    WordText(
        text, modifier = inset, label = label, number = number, color = color, style = style, selected = selected?.offset, open = onTap,
    )
    val current = selected ?: return
    val context = LocalContext.current
    val hit = remember(current.word) { context.lexicon.rows(listOf(current.word)).firstOrNull() } ?: return
    val library = context.library
    val hitSaved by remember(hit.word, library) { derivedStateOf { library.isSaved(hit.word) } }
    Column(
        Modifier.fillMaxWidth().padding(top = 6.dp).bringIntoViewRequester(preview.bring)
            .onGloballyPositioned { preview.visible = !it.boundsInWindow().isEmpty }
            .background(MaterialTheme.colorScheme.surfaceContainer, CardShape),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            FlowRow(
                Modifier.weight(1f).heightIn(min = 48.dp)
                    .clickable(role = Role.Button) { reader.open(hit.word, false) }
                    .semantics { contentDescription = "Open ${hit.word}" }
                    .padding(start = 12.dp, top = 6.dp, bottom = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.Center,
            ) {
                LinkedHeadword(
                    hit.word, 21.sp, hitSaved, Modifier.alignByBaseline(), Modifier.clearAndSetSemantics {},
                    MaterialTheme.colorScheme.onSurface,
                )
                if (!current.collapsed && hit.pos.isNotEmpty()) {
                    Text(
                        hit.pos, Modifier.alignByBaseline(),
                        color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall,
                    )
                }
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
            Text(
                // TalkBack should answer with the word and its meaning, not the
                // card's buttons. "Ran" opens "run".
                hit.gloss,
                GlossPadding.semantics {
                    contentDescription = "${hit.word}. ${hit.gloss}"
                    liveRegion = LiveRegionMode.Polite
                },
                style = MaterialTheme.typography.bodyMedium,
            )
        }
    }
    LaunchedEffect(current) {
        if (reveal[0] && !current.collapsed) {
            reveal[0] = false
            preview.bring.bringIntoView()
        }
    }
}
