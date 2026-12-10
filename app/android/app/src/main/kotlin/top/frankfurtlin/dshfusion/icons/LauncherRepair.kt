package top.frankfurtlin.dshfusion.icons

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.util.Log

/**
 * The launcher entries the app has ever shipped, and the repair for "装完找不到图标".
 *
 * 1.7.4 deleted the five alternate `<activity-alias>` entries (换图标 was removed) and kept
 * only `.LauncherMist`. Android remembers a component's enabled state **across updates**, so a
 * phone whose icon had been 噜噜/夜幕/霜白/墨/雾蓝 still had that alias enabled — and after the
 * update the enabled alias no longer existed, leaving the app with no launcher entry at all
 * (2026-12-10 the user installed 1.7.4 and could not find it on the home screen).
 *
 * 1.7.5 keeps all the old alias names (same 噜噜 icon, so they look identical) and fixes the
 * state in two places: [LauncherRepairReceiver] runs on MY_PACKAGE_REPLACED, and MainActivity
 * checks again on every start. If none of them is enabled, `.LauncherMist` is turned back on;
 * if one still is, the person's home-screen icon keeps working exactly where it was.
 */
internal object LauncherRepair {
    /** Must match the `<activity-alias>` names in AndroidManifest.xml. */
    val ENTRIES = listOf(
        ".LauncherMist",
        ".LauncherMistAlt",
        ".LauncherNight",
        ".LauncherFrost",
        ".LauncherInk",
        ".LauncherLulu",
    )

    const val DEFAULT = ".LauncherMist"

    private fun stateOf(context: Context, name: String): Int? = runCatching {
        context.packageManager.getComponentEnabledSetting(ComponentName(context.packageName, context.packageName + name))
    }.getOrNull()

    /**
     * Turns the default entry back on when the phoned ended up with none.
     *
     * A component whose state was never changed reports STATE_DEFAULT even when the manifest
     * says enabled, so this only writes when no entry is explicitly enabled; the extra write is
     * harmless (the same component, same state).
     */
    fun ensureEntry(context: Context) {
        val packageName = context.packageName
        val anyOn = ENTRIES.any {
            stateOf(context, it) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED
        }
        if (anyOn) {
            return
        }
        runCatching {
            context.packageManager.setComponentEnabledSetting(
                ComponentName(packageName, packageName + DEFAULT),
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                PackageManager.DONT_KILL_APP,
            )
            Log.i("LauncherRepair", "re-enabled $DEFAULT")
        }.onFailure { Log.w("LauncherRepair", "cannot enable $DEFAULT", it) }
    }

    /** The entry shortcuts should be published to: the one currently on the launcher. */
    fun currentEntry(context: Context): ComponentName {
        val packageName = context.packageName
        val enabled = ENTRIES.firstOrNull {
            stateOf(context, it) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED
        } ?: DEFAULT
        return ComponentName(packageName, packageName + enabled)
    }
}
