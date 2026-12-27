package com.amanthanvi.dictio

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.isSpecified
import androidx.compose.ui.graphics.takeOrElse
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.sp

/** Yellow always means a saved word. Nothing else uses it. */
val Marker = Color(0xFFFFD60A)

/** Headwords use a face drawn to keep similar letters apart. */
val HeadwordFont = FontFamily(Font(R.font.atkinson_extrabold, FontWeight.ExtraBold))

// Plain grounds and black or white ink. There is no accent colour, because the
// marker is the only colour that means something.
private val Light = lightColorScheme(
    primary = Color.Black, onPrimary = Color.White,
    primaryContainer = Color(0xFFE6E6E8), onPrimaryContainer = Color.Black,
    secondaryContainer = Color(0xFFE6E6E8), onSecondaryContainer = Color.Black,
    background = Color.White, onBackground = Color.Black,
    surface = Color.White, onSurface = Color.Black, onSurfaceVariant = Color(0xFF5C5C61),
    surfaceContainerLowest = Color.White, surfaceContainerLow = Color(0xFFF7F7F8), surfaceContainer = Color(0xFFF2F2F4),
    surfaceContainerHigh = Color(0xFFEDEDEF), surfaceContainerHighest = Color(0xFFE6E6E8),
    outline = Color(0xFF7C7C82), outlineVariant = Color(0xFFDCDCE0),
)
private val Dark = darkColorScheme(
    primary = Color.White, onPrimary = Color.Black,
    primaryContainer = Color(0xFF2C2C2E), onPrimaryContainer = Color.White,
    secondaryContainer = Color(0xFF2C2C2E), onSecondaryContainer = Color.White,
    background = Color.Black, onBackground = Color.White,
    surface = Color.Black, onSurface = Color.White, onSurfaceVariant = Color(0xFFA5A5AC),
    surfaceContainerLowest = Color.Black, surfaceContainerLow = Color(0xFF141416), surfaceContainer = Color(0xFF1C1C1E),
    surfaceContainerHigh = Color(0xFF242426), surfaceContainerHighest = Color(0xFF2C2C2E),
    outline = Color(0xFF8E8E93), outlineVariant = Color(0xFF343437),
)

// Material spaces small text out for buttons and captions. This app is for reading.
private val Type = Typography().run {
    val none = 0.sp
    copy(
        titleMedium = titleMedium.copy(letterSpacing = none),
        bodyLarge = bodyLarge.copy(letterSpacing = none),
        bodyMedium = bodyMedium.copy(letterSpacing = none, fontSize = 15.sp, lineHeight = 21.sp),
        bodySmall = bodySmall.copy(letterSpacing = none, fontSize = 13.sp, lineHeight = 18.sp),
    )
}

@Composable
fun DictioTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) Dark else Light, typography = Type, content = content)
}

private val MarkerSpec = tween<Float>(250)
private val SavedSemantics = Modifier.semantics { stateDescription = "Saved" }

/** A headword, drawn under a marker stroke when it is saved. */
@Composable
fun Headword(word: String, size: TextUnit, saved: Boolean, modifier: Modifier = Modifier, maxLines: Int = Int.MAX_VALUE) {
    // Most rows never toggle. Allocate the animation on the first change
    // and read it while drawing so each frame skips composition and layout.
    val initial = remember(word) { saved }
    val animation = remember(word) { lazy(LazyThreadSafetyMode.NONE) { Animatable(if (initial) 1f else 0f) } }
    val changing = saved != initial || animation.isInitialized()
    if (changing) {
        LaunchedEffect(animation, saved) {
            animation.value.animateTo(if (saved) 1f else 0f, MarkerSpec)
        }
    }
    val localStyle = LocalTextStyle.current
    val style = remember(localStyle, size) {
        localStyle.copy(
            fontFamily = HeadwordFont, fontWeight = FontWeight.ExtraBold, fontSize = size, lineHeight = (size.value * 1.18f).sp,
        )
    }
    val needsLayout = saved || changing
    val layoutHolder = remember { arrayOfNulls<TextLayoutResult>(1) }
    val onTextLayout: ((TextLayoutResult) -> Unit)? = if (needsLayout) {
        remember(layoutHolder) { { layoutHolder[0] = it } }
    } else {
        null
    }
    val isPlainBlackInk = if (needsLayout) {
        val contentColor = LocalContentColor.current
        localStyle.color.takeOrElse { contentColor } == Color.Black && !localStyle.background.isSpecified
    } else {
        false
    }
    val drawModifier = if (needsLayout) {
        modifier.drawWithContent {
            val progress = if (changing) animation.value.value else 1f
            val text = layoutHolder[0]
            if (progress <= 0f || text == null) {
                drawContent()
                return@drawWithContent
            }
            val bleed = size.toPx() / 9f
            val corner = CornerRadius(bleed * 0.75f)
            fun lineWidth(i: Int) = text.getLineRight(i) - text.getLineLeft(i) + 2 * bleed
            var remaining = Float.POSITIVE_INFINITY
            if (progress < 1f) {
                var total = 0f
                for (i in 0 until text.lineCount) total += lineWidth(i)
                remaining = total * progress
            }
            if (!isPlainBlackInk) drawContent()
            for (i in 0 until text.lineCount) {
                val width = minOf(remaining, lineWidth(i))
                if (width <= 0f) break
                val left = text.getLineLeft(i) - bleed
                val top = text.getLineTop(i)
                val bottom = text.getLineBottom(i)
                drawRoundRect(Marker, Offset(left, top), Size(width, bottom - top), corner)
                // In dark mode, only the covered portion should turn black.
                if (!isPlainBlackInk) clipRect(left, top, left + width, bottom) {
                    drawText(text, Color.Black, Offset.Zero)
                }
                remaining -= width
            }
            if (isPlainBlackInk) drawContent()
        }
    } else {
        modifier
    }
    Text(
        word,
        if (saved) drawModifier.then(SavedSemantics) else drawModifier,
        style = style,
        maxLines = maxLines,
        overflow = TextOverflow.Ellipsis,
        onTextLayout = onTextLayout,
    )
}
