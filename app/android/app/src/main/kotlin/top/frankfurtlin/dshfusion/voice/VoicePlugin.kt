package top.frankfurtlin.dshfusion.voice

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * The microphone grant, for 设置 › 访问权限 (lib/state/access_state.dart).
 *
 * MethodChannel `dsh/voice`, three methods and nothing else:
 * - `permission`: the grant as it stands, without asking ("granted" / "denied");
 * - `requestPermission`: the system dialog ("granted" / "denied" / "blocked", the last one when
 *   only Settings can turn it on now);
 * - `openSettings`: this app's system info page.
 *
 * The recognizer, the recorder and the PCM tap went with the app's own voice input; the mic
 * permission itself is still read and asked for by the access page, and the features that record
 * on their own (the pet's ask bar, `dsh/speech` calls) check the grant themselves.
 */
class VoicePlugin :
    FlutterPlugin,
    ActivityAware,
    MethodChannel.MethodCallHandler,
    PluginRegistry.RequestPermissionsResultListener {

    private lateinit var appContext: Context
    private lateinit var methods: MethodChannel
    private var activity: ActivityPluginBinding? = null
    private var pendingPermission: MethodChannel.Result? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, "dsh/voice").also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods.setMethodCallHandler(null)
        pendingPermission = null
    }

    // ActivityAware

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activity?.removeRequestPermissionsResultListener(this)
        activity = null
        pendingPermission?.success("denied")
        pendingPermission = null
    }

    // MethodChannel

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // The microphone grant as it stands, without asking.
            "permission" -> result.success(if (hasPermission()) "granted" else "denied")
            "requestPermission" -> requestPermission(result)
            "openSettings" -> result.success(openSettings())
            else -> result.notImplemented()
        }
    }

    private fun hasPermission(): Boolean =
        appContext.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun requestPermission(result: MethodChannel.Result) {
        if (hasPermission()) return result.success("granted")
        val host = activity?.activity ?: return result.success("denied")
        if (pendingPermission != null) return result.error("busy", "a permission request is open", null)
        pendingPermission = result
        host.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQUEST_CODE)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val result = pendingPermission ?: return true
        pendingPermission = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        val host: Activity? = activity?.activity
        result.success(
            when {
                granted -> "granted"
                // Denied with "don't ask again" (or by policy): only Settings can turn it on now.
                host != null && !host.shouldShowRequestPermissionRationale(Manifest.permission.RECORD_AUDIO) ->
                    "blocked"
                else -> "denied"
            },
        )
        return true
    }

    private fun openSettings(): Boolean {
        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", appContext.packageName, null))
        val host = activity?.activity
        return runCatching {
            if (host != null) host.startActivity(intent)
            else appContext.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }.isSuccess
    }

    private companion object {
        const val REQUEST_CODE = 0x5643
    }
}
