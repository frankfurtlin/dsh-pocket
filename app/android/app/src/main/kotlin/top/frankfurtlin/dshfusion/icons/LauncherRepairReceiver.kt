package top.frankfurtlin.dshfusion.icons

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Runs right after the app is replaced (an update installed over it): makes sure one launcher
 * entry is enabled, so an update can never leave the app without an icon (see [LauncherRepair]).
 *
 * No permission needed: MY_PACKAGE_REPLACED is delivered to the app itself, and the manifest
 * keeps the receiver non-exported like the other system-broadcast receivers here.
 */
class LauncherRepairReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            LauncherRepair.ensureEntry(context)
        }
    }
}
