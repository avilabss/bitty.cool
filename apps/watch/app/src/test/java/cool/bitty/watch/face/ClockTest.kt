package cool.bitty.watch.face

import java.io.File
import java.time.LocalTime
import javax.imageio.ImageIO
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ClockTest {
    // what bitty-face-export wrote for the watch
    private val manifest = Manifest.parse(File("src/main/assets/face/face.json").readText())
    private val sheet = ImageIO.read(File("src/main/assets/face/${manifest.clock!!.sheet}"))
    private val pixels = sheet.getRGB(0, 0, sheet.width, sheet.height, null, 0, sheet.width)

    private fun still(hour: Int, minute: Int) = Clock.still(manifest, pixels, sheet.width, LocalTime.of(hour, minute))

    @Test
    fun `each minute shows in the eyes, and night is dimmer`() {
        val day = still(10, 42)
        assertNotEquals(day.toList(), still(10, 43).toList())

        fun light(frame: IntArray) = frame.sumOf { (it shr 16 and 0xFF) + (it shr 8 and 0xFF) + (it and 0xFF) }
        assertTrue(light(still(23, 58)) < light(day))
    }

    @Test
    fun `the time is shown 12-hour, as the panel shows it`() {
        assertEquals(listOf(1, 0, 4, 2), Clock.digits(LocalTime.of(10, 42)))
        assertEquals(listOf(1, 2, 0, 5), Clock.digits(LocalTime.of(0, 5)))
        assertEquals(listOf(0, 9, 3, 0), Clock.digits(LocalTime.of(21, 30)))
    }

    @Test
    fun `ambient keeps pale light on the round screen and turns the rest off`() {
        val size = 32
        val off = 0xFF000000.toInt()
        val eye = 0xFFC3F5FB.toInt() // cyan, pale: the eyes and digits
        val sweep = 0xFF7C3AED.toInt() // saturated violet: the glass
        val pixels = IntArray(size * size) { eye }
        pixels[16 * size + 16] = sweep

        val ambient = Clock.ambient(pixels, size, round = true)

        assertEquals(0xFF88ABAF.toInt(), ambient[16 * size + 17]) // dimmed to 70%
        assertEquals(off, ambient[16 * size + 16])
        assertEquals(off, ambient[0]) // the corner, outside the round screen
        // a square screen has its corners
        assertEquals(0xFF88ABAF.toInt(), Clock.ambient(pixels, size, round = false)[0])
    }

    @Test
    fun `a tall screen's clock is as tall as its tiles`() {
        val tall = Manifest.parse(File("src/main/assets/face-tall/face.json").readText())
        val tallSheet = ImageIO.read(File("src/main/assets/face-tall/${tall.clock!!.sheet}"))
        val tallPixels = tallSheet.getRGB(0, 0, tallSheet.width, tallSheet.height, null, 0, tallSheet.width)
        val frame = Clock.still(tall, tallPixels, tallSheet.width, LocalTime.of(10, 42))
        assertEquals(tall.size * tall.rows, frame.size)
        // the glass runs to the bottom row: nothing left unlit there
        assertTrue(frame.takeLast(tall.size).all { it != 0xFF000000.toInt() })
    }

    @Test
    fun `dimmed, a square or tall screen's bright corner is off`() {
        for (export in listOf("face-square", "face-tall")) {
            val shape = Manifest.parse(File("src/main/assets/$export/face.json").readText())
            val clock = ImageIO.read(File("src/main/assets/$export/${shape.clock!!.sheet}"))
            val all = clock.getRGB(0, 0, clock.width, clock.height, null, 0, clock.width)
            val frame = Clock.ambient(Clock.still(shape, all, clock.width, LocalTime.of(10, 42)), shape.size, round = false)
            assertTrue(export, frame.take(shape.size).all { it == 0xFF000000.toInt() })
        }
    }
}
