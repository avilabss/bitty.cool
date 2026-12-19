package cool.bitty.watch.face

import androidx.compose.ui.unit.IntOffset
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ManifestTest {
    // what bitty-face-export wrote for the watch: for a round screen, a square
    // one and a tall one
    private val exports = listOf("face", "face-square", "face-tall")
        .associateWith { Manifest.parse(File("src/main/assets/$it/face.json").readText()) }
    private val manifest = exports.getValue("face")

    @Test
    fun `every mood the watch shows was exported, for every screen`() {
        for ((dir, export) in exports) {
            for (mood in Mood.entries) {
                val loop = export.loop(mood)
                assertEquals(dir, "${mood.key}.png", loop.sheet)
                assertEquals(dir, 6_000L, export.loopMs(mood))
            }
        }
    }

    @Test
    fun `a round screen plays the round export, cut to a circle wherever it is drawn`() {
        assertTrue(manifest.round)
        assertEquals("face", Face.fitting(exports, round = true, width = 480, height = 480))
        assertEquals("face", Face.fitting(exports, round = true, width = 454, height = 454))
    }

    @Test
    fun `other screens play the export that fills most of them in whole LEDs`() {
        assertEquals("face-square", Face.fitting(exports, round = false, width = 400, height = 400))
        assertEquals("face-square", Face.fitting(exports, round = false, width = 360, height = 380))
        // rectangular watches, 1.2 times as tall as wide
        assertEquals("face-tall", Face.fitting(exports, round = false, width = 320, height = 385))
        assertEquals("face-tall", Face.fitting(exports, round = false, width = 410, height = 502))
        // wider than tall: the square, never stretched
        assertEquals("face-square", Face.fitting(exports, round = false, width = 480, height = 400))
        // a little taller than wide, but the square fills more of it in whole
        // LEDs (320 by 320 against 288 by 342), though the tall is nearer its shape
        assertEquals("face-square", Face.fitting(exports, round = false, width = 320, height = 360))
    }

    @Test
    fun `frames follow the clock and loop`() {
        assertEquals(0, manifest.frame(Mood.Idle, 0))
        assertEquals(0, manifest.frame(Mood.Idle, manifest.frameMs - 1L))
        assertEquals(1, manifest.frame(Mood.Idle, manifest.frameMs.toLong()))
        assertEquals(0, manifest.frame(Mood.Idle, manifest.loopMs(Mood.Idle)))
    }

    @Test
    fun `tiles run across the sheet in rows`() {
        val size = manifest.size
        assertEquals(IntOffset(0, 0), manifest.tile(0))
        assertEquals(IntOffset(size, 0), manifest.tile(1))
        assertEquals(IntOffset(0, size), manifest.tile(manifest.columns))
    }

    @Test
    fun `a tall export's tiles are taller than wide`() {
        val tall = exports.getValue("face-tall")
        assertTrue(tall.rows > tall.size)
        assertEquals(IntOffset(tall.size, 0), tall.tile(1))
        assertEquals(IntOffset(0, tall.rows), tall.tile(tall.columns))
    }
}
