package top.frankfurtlin.dshfusion.launch

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/**
 * The system's launch window shows the app's one icon (噜噜) and never another one: the splash
 * theme names the same icon the launcher entry does, the blank theme none, and the theme chosen
 * for the next launches follows the custom launch screen.
 *
 * 2026-12-10 the launcher icon became fixed, so the per-icon themes and their manifest aliases
 * are gone; this test keeps the remaining one honest.
 */
class LaunchThemesTest {
    private val main = File("src/main")
    private val ns = "top.frankfurtlin.dshfusion"

    private fun xml(file: File): Element = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file).documentElement

    private fun Element.children(tag: String): List<Element> {
        val nodes = getElementsByTagName(tag)
        return (0 until nodes.length).map { nodes.item(it) as Element }
    }

    private fun styles(): Map<String, Map<String, String>> =
        xml(File(main, "res/values-v31/styles.xml")).children("style").associate { style ->
            style.getAttribute("name") to style.children("item").associate { it.getAttribute("name") to it.textContent.trim() }
        }

    /** The launcher alias's android:icon, by class name. */
    private fun aliasIcons(): Map<String, String> =
        xml(File(main, "AndroidManifest.xml")).children("activity-alias").associate {
            val name = it.getAttribute("android:name")
            (if (name.startsWith(".")) ns + name else name) to it.getAttribute("android:icon")
        }

    @Test fun theSplashThemeShowsTheIconTheLauncherEntryShows() {
        val icons = aliasIcons()
        assertEquals(1, icons.size)
        val entryIcon = icons.getValue("$ns.LauncherMist")
        assertEquals("@mipmap/ic_launcher", entryIcon)
        val theme = styles().getValue(LaunchThemes.forIcon(LaunchThemes.LULU))
        assertEquals(entryIcon, theme["android:windowSplashScreenAnimatedIcon"])
    }

    /**
     * AOSP (SplashscreenContentDrawer) draws a windowSplashScreenAnimatedIcon 1.2x larger, 192dp
     * instead of the 160dp square the app's first frame takes over from, when the theme's
     * windowSplashScreenIconBackgroundColor is transparent or the splash colour itself.
     */
    @Test fun theSplashKeepsTheIconInThe160dpSquare() {
        fun colours(dir: String) = xml(File(main, "res/$dir/colors.xml")).children("color")
            .associate { it.getAttribute("name") to it.textContent.trim().uppercase() }
        for ((styleDir, colourDir) in listOf("values-v31" to "values", "values-night-v31" to "values-night")) {
            val colour = colours(colourDir)
            fun resolve(ref: String?) = colour[ref!!.removePrefix("@color/")] ?: error("$colourDir: no colour $ref")
            val launch = xml(File(main, "res/$styleDir/styles.xml")).children("style")
                .single { it.getAttribute("name") == LaunchThemes.BLANK }
                .children("item").associate { it.getAttribute("name") to it.textContent.trim() }
            val ground = resolve(launch["android:windowSplashScreenIconBackgroundColor"])
            val page = resolve(launch["android:windowSplashScreenBackground"])
            assertTrue(styleDir, ground != page)
            assertFalse(styleDir, ground.startsWith("#00"))
        }
        // The icon theme inherits both from LaunchTheme and sets only its icon.
        val theme = styles().getValue(LaunchThemes.forIcon(LaunchThemes.LULU))
        assertEquals(setOf("android:windowSplashScreenAnimatedIcon"), theme.keys)
    }

    @Test fun everyThemeTheSyncCanApplyExists() {
        val styles = styles()
        for (name in LaunchThemes.all) assertTrue(name, name in styles)
        // The plain ones for a custom launch screen: no icon of their own, their colour.
        for ((name, colour) in listOf(LaunchThemes.WHITE to "@android:color/white", LaunchThemes.BLACK to "@android:color/black")) {
            val theme = styles.getValue(name)
            assertFalse(name, "android:windowSplashScreenAnimatedIcon" in theme)
            assertEquals(name, colour, theme["android:windowSplashScreenBackground"])
            assertEquals(name, colour, theme["android:windowBackground"])
        }
    }

    @Test fun theNextLaunchesShowTheOneIcon() {
        assertEquals(LaunchThemes.forIcon(LaunchThemes.LULU), LaunchThemes.next("lulu", custom = null, dark = false))
        assertEquals(LaunchThemes.forIcon(LaunchThemes.LULU), LaunchThemes.next("anything", custom = null, dark = true))
    }

    @Test fun aCustomLaunchScreenGetsAPlainSplashOnTheNearestColour() {
        fun next(backdrop: String, edge: Int? = null, dark: Boolean = false) =
            LaunchThemes.next(LaunchThemes.LULU, LaunchThemes.Custom(backdrop, edge), dark)
        assertEquals(LaunchThemes.BLANK, next("auto"))
        assertEquals(LaunchThemes.WHITE, next("white"))
        assertEquals(LaunchThemes.BLACK, next("black"))
        // 取自图片: whichever of page, white and black is nearest the picture's edge.
        assertEquals(LaunchThemes.BLACK, next("edge", 0xFF050608.toInt()))
        assertEquals(LaunchThemes.WHITE, next("edge", 0xFFFCFCFC.toInt()))
        assertEquals(LaunchThemes.BLANK, next("edge", 0xFFE8EEFB.toInt()))
        assertEquals(LaunchThemes.BLANK, next("edge", 0xFF1E232D.toInt(), dark = true))
        // A sky blue is nearer the light page than white or black.
        assertEquals(LaunchThemes.BLANK, next("edge", 0xFF8DB3E2.toInt()))
        // No colour to take: the page.
        assertEquals(LaunchThemes.BLANK, next("edge", null))
    }

    @Test fun onlyTheIconsOwnThemeShowsIt() {
        assertTrue(LaunchThemes.showsIcon(LaunchThemes.forIcon(LaunchThemes.LULU), LaunchThemes.LULU))
        assertFalse(LaunchThemes.showsIcon("LaunchTheme.Mist", LaunchThemes.LULU))
        assertFalse(LaunchThemes.showsIcon(LaunchThemes.BLANK, LaunchThemes.LULU))
        assertFalse(LaunchThemes.showsIcon(LaunchThemes.WHITE, LaunchThemes.LULU))
        // Nothing applied yet (Android 12, a first launch): blank.
        assertFalse(LaunchThemes.showsIcon(null, LaunchThemes.LULU))
    }

    @Test fun thePlainThemesBackground() {
        assertEquals(0xFFFFFFFF.toInt(), LaunchThemes.background(LaunchThemes.WHITE, dark = true))
        assertEquals(0xFF000000.toInt(), LaunchThemes.background(LaunchThemes.BLACK, dark = false))
        assertEquals(LaunchThemes.PAGE_DARK, LaunchThemes.background(LaunchThemes.BLANK, dark = true))
        assertEquals(LaunchThemes.PAGE_LIGHT, LaunchThemes.background("LaunchTheme.Night", dark = false))
    }

    @Test fun pageColoursMatchColorsXml() {
        fun colour(dir: String) = xml(File(main, "res/$dir/colors.xml")).children("color")
            .single { it.getAttribute("name") == "launch_background_top" }.textContent.trim()
        assertEquals("#%08X".format(LaunchThemes.PAGE_LIGHT), colour("values").uppercase())
        assertEquals("#%08X".format(LaunchThemes.PAGE_DARK), colour("values-night").uppercase())
    }
}
