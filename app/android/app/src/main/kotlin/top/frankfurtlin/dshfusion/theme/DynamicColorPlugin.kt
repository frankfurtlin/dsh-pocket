package top.frankfurtlin.dshfusion.theme

import android.content.Context
import android.os.Build
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Wallpaper colours for 设置 › 外观 › 跟随壁纸: MethodChannel `dsh/dynamic_color`
 * (see lib/state/appearance_state.dart).
 *
 * `palette` answers the system's Monet tones (`system_accent1_*`, `system_neutral1_500`) on
 * Android 12 and later, null before that. The app only takes the hue and chroma and builds its
 * own quiet palette from them, so no Material dependency is needed.
 */
class DynamicColorPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var methods: MethodChannel
    private lateinit var context: Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "palette" -> result.success(palette())
            else -> result.notImplemented()
        }
    }

    private fun palette(): Map<String, Long>? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        return runCatching {
            fun tone(id: Int): Long = context.getColor(id).toLong() and 0xFFFFFFFFL
            mapOf(
                "accent" to tone(android.R.color.system_accent1_500),
                "accentLight" to tone(android.R.color.system_accent1_600),
                "accentDark" to tone(android.R.color.system_accent1_200),
                "neutral" to tone(android.R.color.system_neutral1_500),
            )
        }.getOrNull()
    }

    companion object {
        private const val CHANNEL = "dsh/dynamic_color"
    }
}

/**
 * The palette's light accent, for notification colour: the Dart side keeps it in
 * SharedPreferences (`appearance.notify_color`) whenever the palette changes.
 */
object ThemeAccent {
    private const val PREFS = "FlutterSharedPreferences"
    private const val KEY = "flutter.appearance.notify_color"

    /** 雾蓝, until the app has written one. */
    private const val DEFAULT = 0xFF4B67B4.toInt()

    fun notificationColor(context: Context): Int = runCatching {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (prefs.contains(KEY)) prefs.getLong(KEY, 0L).toInt() else DEFAULT
    }.getOrDefault(DEFAULT)

    /**
     * The live activity's colour: the same accent, lightened towards white.
     *
     * HyperOS 3 draws the 超级岛 with this notification colour as its fill, and its own text in a
     * dark ink: the app's accent (#4B67B4) made the island a dark-blue block whose text could not
     * be read (2026-12-11, Xiaomi). A pale tint keeps that ink readable while still being the
     * app's colour; the chat notifications keep the full accent.
     */
    fun liveColor(context: Context): Int = blendTowardsWhite(notificationColor(context), 0.72f)

    /** [color] mixed [t] towards white (0 keeps it, 1 is white). Pure, for the unit test. */
    internal fun blendTowardsWhite(color: Int, t: Float): Int {
        val k = t.coerceIn(0f, 1f)
        fun channel(shift: Int): Int {
            val v = (color shr shift) and 0xFF
            return (v + (255 - v) * k).toInt().coerceIn(0, 255)
        }
        return (color.toLong() and 0xFF000000L.toLong()).toInt() or (channel(16) shl 16) or (channel(8) shl 8) or channel(0)
    }
}
