package top.frankfurtlin.dshfusion.theme

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The live activity's island colour: the app accent lightened towards white.
 *
 * HyperOS / Android 16 draw the island's text in the notification colour on a dark pill; the
 * accent (#4B67B4) made it unreadable (2026-12-11). The pure blend is tested here; the Android
 * side only reads the stored accent.
 */
class ThemeAccentTest {
    @Test
    fun blendTowardsWhite_keepsAlphaAndLightensEveryChannel() {
        val accent = 0xFF4B67B4.toInt()
        val light = ThemeAccent.blendTowardsWhite(accent, 0.72f)
        assertEquals(0xFF, (light ushr 24) and 0xFF)
        assertTrue(((light shr 16) and 0xFF) > 0x4B)
        assertTrue(((light shr 8) and 0xFF) > 0x67)
        assertTrue((light and 0xFF) > 0xB4)
        // Pale enough for dark ink: every channel well past the accent.
        assertTrue(((light shr 16) and 0xFF) >= 0xC0)
    }

    @Test
    fun blendTowardsWhite_zeroIsTheColourItself() {
        assertEquals(0xFF4B67B4.toInt(), ThemeAccent.blendTowardsWhite(0xFF4B67B4.toInt(), 0f))
    }

    @Test
    fun blendTowardsWhite_oneIsWhite() {
        assertEquals(0xFFFFFFFF.toInt(), ThemeAccent.blendTowardsWhite(0xFF123456.toInt(), 1f))
    }

    @Test
    fun blendTowardsWhite_clampsOutsideZeroToOne() {
        assertEquals(0xFFFFFFFF.toInt(), ThemeAccent.blendTowardsWhite(0xFF123456.toInt(), 3f))
        assertEquals(0xFF123456.toInt(), ThemeAccent.blendTowardsWhite(0xFF123456.toInt(), -1f))
    }
}
