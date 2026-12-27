package com.amanthanvi.dictio

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.clipRect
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
import androidx.compose.ui.util.lerp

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

/** A headword, drawn under a marker stroke when it is saved. */
@Composable
fun Headword(word: String, size: TextUnit, saved: Boolean, modifier: Modifier = Modifier, maxLines: Int = Int.MAX_VALUE) {
    // Compose shortens this to nothing when the system has animations turned off.
    val progress by animateFloatAsState(if (saved) 1f else 0f, tween(250), label = "marker")
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    Text(
        word,
        modifier
            .drawWithContent {
                drawContent()
                if (progress <= 0f) return@drawWithContent
                val text = layout ?: return@drawWithContent
                val bleed = size.toPx() / 9
                val lines = (0 until text.lineCount).map {
                    Rect(text.getLineLeft(it) - bleed, text.getLineTop(it), text.getLineRight(it) + bleed, text.getLineBottom(it))
                }
                var ink = lerp(0f, lines.sumOf { it.width.toDouble() }.toFloat(), progress)
                for (line in lines) {
                    val width = ink.coerceIn(0f, line.width)
                    ink -= line.width
                    if (width <= 0f) break
                    drawRoundRect(Marker, line.topLeft, Size(width, line.height), CornerRadius(bleed * 0.75f))
                    // Ink stays black under the marker, in dark mode too.
                    clipRect(line.left, line.top, line.left + width, line.bottom) {
                        drawText(text, Color.Black, Offset.Zero)
                    }
                }
            }
            .semantics { if (saved) stateDescription = "Saved" },
        style = LocalTextStyle.current.copy(
            fontFamily = HeadwordFont, fontWeight = FontWeight.ExtraBold, fontSize = size, lineHeight = (size.value * 1.18f).sp,
        ),
        maxLines = maxLines,
        overflow = TextOverflow.Ellipsis,
        onTextLayout = { layout = it },
    )
}
