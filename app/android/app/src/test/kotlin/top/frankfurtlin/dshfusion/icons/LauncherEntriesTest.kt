package top.frankfurtlin.dshfusion.icons

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/**
 * The launcher entries: every historical alias still exists (so an update cannot drop a
 * home-screen icon that points at one), exactly `.LauncherMist` starts enabled, and the
 * MY_PACKAGE_REPLACED repair receiver is registered.
 *
 * 2026-12-10: 1.7.4 removed the five alternate aliases; a phone that had chosen another icon
 * ended up with no launcher entry and the user could not find the app after installing.
 */
class LauncherEntriesTest {
    private val main = File("src/main")
    private val ns = "top.frankfurtlin.dshfusion"

    private fun manifest(): Element =
        DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(File(main, "AndroidManifest.xml")).documentElement

    private fun Element.children(tag: String): List<Element> {
        val nodes = getElementsByTagName(tag)
        return (0 until nodes.length).map { nodes.item(it) as Element }
    }

    private fun launcherAliases(): List<Element> = manifest().children("activity-alias").filter { alias ->
        alias.children("intent-filter").any { filter ->
            filter.children("action").any { it.getAttribute("android:name") == "android.intent.action.MAIN" } &&
                filter.children("category").any { it.getAttribute("android:name") == "android.intent.category.LAUNCHER" }
        }
    }

    @Test fun everyHistoricalAliasIsKeptAndLooksTheSame() {
        val aliases = launcherAliases()
        val names = aliases.map { it.getAttribute("android:name") }
        assertEquals(LauncherRepair.ENTRIES.sorted(), names.sorted())
        for (alias in aliases) {
            assertEquals(alias.getAttribute("android:name"), ".MainActivity", alias.getAttribute("android:targetActivity"))
            assertEquals(alias.getAttribute("android:name"), "@mipmap/ic_launcher", alias.getAttribute("android:icon"))
            assertEquals(alias.getAttribute("android:name"), "@mipmap/ic_launcher_round", alias.getAttribute("android:roundIcon"))
        }
    }

    @Test fun exactlyTheDefaultStartsEnabled() {
        val enabled = launcherAliases().filter { it.getAttribute("android:enabled") == "true" }
        assertEquals(listOf("$ns.LauncherMist"), enabled.map { it.getAttribute("android:name") })
    }

    @Test fun theRepairReceiverListensForUpdates() {
        val receiver = manifest().children("receiver")
            .singleOrNull { it.getAttribute("android:name") == ".icons.LauncherRepairReceiver" }
            ?: error("LauncherRepairReceiver is not declared")
        assertEquals("false", receiver.getAttribute("android:exported"))
        val actions = receiver.children("intent-filter").flatMap { it.children("action") }
            .map { it.getAttribute("android:name") }
        assertTrue(actions.contains("android.intent.action.MY_PACKAGE_REPLACED"))
    }
}
