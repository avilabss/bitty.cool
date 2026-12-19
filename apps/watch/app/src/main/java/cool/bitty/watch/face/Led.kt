package cool.bitty.watch.face

import android.graphics.Canvas as AndroidCanvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import androidx.compose.foundation.layout.Spacer
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.core.graphics.createBitmap

/**
 * `cells` × `rows` pixels of `image` from `from()`, as the site paints the
 * panel: each pixel an LED, a square with rounded corners and a dark gap
 * around it, enlarged by the largest whole factor that fits and centred, moved
 * by `shift` screen pixels; a `round` image is cut to the circle it fills, so
 * its glass never shows a square's corners, however small it is drawn. The
 * lambdas are read while drawing, so a new frame only redraws.
 */
@Composable
fun LedImage(
    image: () -> ImageBitmap,
    cells: Int,
    modifier: Modifier = Modifier,
    rows: Int = cells,
    from: () -> IntOffset = { IntOffset.Zero },
    shift: IntOffset = IntOffset.Zero,
    round: Boolean = false,
) {
    Spacer(
        modifier.drawWithCache {
            val scale = maxOf(1, minOf(size.width / cells, size.height / rows).toInt())
            val width = cells * scale
            val height = rows * scale
            val corner = IntOffset(((size.width - width) / 2).toInt(), ((size.height - height) / 2).toInt()) + shift
            val gaps = ledGaps(cells, rows, scale)
            val topLeft = Offset(corner.x.toFloat(), corner.y.toFloat())
            val circle = Path().apply { addOval(Rect(topLeft, Size(width.toFloat(), height.toFloat()))) }
            onDrawBehind {
                fun leds() {
                    drawImage(
                        image = image(),
                        srcOffset = from(),
                        srcSize = IntSize(cells, rows),
                        dstOffset = corner,
                        dstSize = IntSize(width, height),
                        filterQuality = FilterQuality.None,
                    )
                    drawImage(gaps, topLeft = topLeft)
                }
                if (round) clipPath(circle) { leds() } else leds()
            }
        },
    )
}

/** Black everywhere but a rounded square for each LED: the site's 14% gap. */
private fun ledGaps(cells: Int, rows: Int, scale: Int): ImageBitmap {
    val bitmap = createBitmap(cells * scale, rows * scale)
    val canvas = AndroidCanvas(bitmap)
    canvas.drawColor(android.graphics.Color.BLACK)
    val clear = Paint(Paint.ANTI_ALIAS_FLAG).apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.CLEAR) }
    val gap = scale * 0.14f
    for (y in 0 until rows) {
        for (x in 0 until cells) {
            canvas.drawRoundRect(
                x * scale + gap / 2, y * scale + gap / 2,
                (x + 1) * scale - gap / 2, (y + 1) * scale - gap / 2,
                gap, gap, clear,
            )
        }
    }
    return bitmap.asImageBitmap()
}
