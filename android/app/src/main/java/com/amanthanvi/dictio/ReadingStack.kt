package com.amanthanvi.dictio

import androidx.activity.BackEventCompat
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.SaveableStateHolder
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp

internal sealed interface Destination {
    val saveKey: String
}

internal data object SearchDestination : Destination {
    override val saveKey = "search"
}

internal data object AboutDestination : Destination {
    override val saveKey = "about"
}

internal data object TitleDestination : Destination {
    override val saveKey = "title"
}

// A word can occur more than once in a trail. Promoting a preview keeps
// the same identity so the reader's scroll position and folds survive.
internal data class Place(val depth: Int, val route: Route, val passive: Boolean = false) : Destination {
    override val saveKey = "place:$depth:${if (route.stay) "=" else "-"}${route.word}"
}

internal fun destinations(wide: Boolean, trail: List<Route>, about: Boolean, preview: String?): List<Destination> =
    buildList {
        if (!wide) add(SearchDestination)
        if (wide && trail.isEmpty()) {
            add(if (preview == null) TitleDestination else Place(0, Route(preview), passive = true))
        }
        trail.forEachIndexed { i, route ->
            add(Place(i, route, passive = i == 0 && route.word == preview))
        }
        if (about) add(AboutDestination)
    }

private val swipeShape = RoundedCornerShape(24.dp)

/**
 * A tap replaces the visible page in one composition. During an edge swipe
 * the previous page is mounted for drawing only. Its visit becomes real
 * when Android commits the gesture, never on a cancelled Back.
 */
@Composable
internal fun ReadingStack(
    pages: List<Destination>,
    holder: SaveableStateHolder,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    content: @Composable (Destination, Boolean) -> Unit,
) {
    val top = pages.last()
    val previous = pages.getOrNull(pages.lastIndex - 1)
    val latest by rememberUpdatedState(pages)
    val latestBack by rememberUpdatedState(onBack)
    val progress = remember { mutableFloatStateOf(0f) }
    val edge = remember { mutableIntStateOf(BackEventCompat.EDGE_LEFT) }
    var gesture by remember { mutableStateOf<List<Destination>?>(null) }

    PredictiveBackHandler(enabled = previous != null) { events ->
        val start = pages
        try {
            events.collect { event ->
                if (gesture == null) gesture = start
                edge.intValue = event.swipeEdge
                progress.floatValue = event.progress.coerceIn(0f, 1f)
            }
            // A resize can change the underlying stack mid-swipe. Commit
            // only while the same page is on top and still has a parent.
            if (latest.size > 1 && start.last().saveKey == latest.last().saveKey) latestBack()
        } finally {
            gesture = null
            progress.floatValue = 0f
        }
    }

    val background = MaterialTheme.colorScheme.background
    val swiping = previous != null && gesture == pages
    Box(modifier) {
        val first = if (swiping) pages.lastIndex - 1 else pages.lastIndex
        for (index in first..pages.lastIndex) {
            val destination = pages[index]
            val current = index == pages.lastIndex
            key(destination.saveKey) {
                val layer = when {
                    !current -> Modifier.clearAndSetSemantics {}
                    !swiping -> Modifier
                    else -> Modifier.graphicsLayer {
                        val fraction = progress.floatValue
                        scaleX = 1f - 0.1f * fraction
                        scaleY = scaleX
                        val sign = if (edge.intValue == BackEventCompat.EDGE_RIGHT) -1f else 1f
                        translationX = sign * size.width * 0.05f * fraction
                        shape = swipeShape
                        clip = true
                    }.background(background)
                }
                Box(Modifier.fillMaxSize().then(layer)) {
                    holder.SaveableStateProvider(destination.saveKey) { content(destination, current) }
                }
            }
        }
    }

    // Restore the keys alongside the holder. A new Activity can start
    // narrow and drop a wide preview before its first composition.
    val tracked = rememberSaveable(holder) { arrayListOf<String>() }
    SideEffect {
        val live = pages.mapTo(mutableSetOf()) { it.saveKey }
        live.add(SearchDestination.saveKey)
        for (key in tracked) if (key !in live) holder.removeState(key)
        tracked.clear()
        tracked.addAll(live)
    }
}
