package top.frankfurtlin.dshpocket.links

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.File
import java.lang.ref.WeakReference
import kotlin.concurrent.thread

/**
 * Incoming links and opened files: MethodChannel `dsh/links`.
 *
 * Dart calls `ready` once its handler is set; from then on every arrival is pushed to Dart as a
 * `link` call. (A method call, not an EventChannel: Dart can probe `ready` and treat a missing
 * native side — widget tests, desktop — as "no links", without an error report.)
 *
 * Sources: MainActivity's launch intent (cold start) and every onNewIntent (the activity is
 * singleTop). What is delivered, one map per arrival:
 *
 * - `{uri}`: an ACTION_VIEW link (`dshpocket://…`, or `https://…` once App Links are verified).
 * - `{uri: "file://…", name}`: a file opened with the app (ACTION_VIEW `content:` / `file:`),
 *   copied into `cache/links/` first so Dart can read it with dart:io. The copy keeps the
 *   sender's display name as its last path segment. (Files *shared* to the app, `.dshpocket`
 *   included, come through share/SharePlugin.kt.)
 * - `{error, name}`: a file that couldn't be read (`too_large` over [MAX_FILE_BYTES],
 *   `unreadable`).
 *
 * Arrivals before `ready` are held and delivered, in order, on `ready`. The launch intent
 * is taken once: it is marked as consumed (survives config-change reattach), and intents that
 * Android replays when the task is reopened from recents are ignored.
 *
 * A running app can also be handed an intent straight — [handOver] — by whoever holds it
 * (MainActivity's own onNewIntent, the trampoline): the path through the activity's
 * onNewIntent → Flutter's plugin forwarding is the one that can be skipped when the app is
 * already on screen, and a link must arrive once either way. Deliveries are deduplicated by
 * the Intent object, so a link that comes in through both paths still opens one page.
 */
class LinksPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler, PluginRegistry.NewIntentListener {

    private lateinit var context: Context
    private lateinit var methods: MethodChannel
    private var activity: ActivityPluginBinding? = null
    private var ready = false
    private val pending = ArrayList<Map<String, Any?>>()
    private val main = Handler(Looper.getMainLooper())

    /** The intent last taken, so the same object handed in twice is delivered once. */
    private var taken: Intent? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
        instance = WeakReference(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods.setMethodCallHandler(null)
        if (instance?.get() === this) instance = null
        ready = false
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ready" -> {
                ready = true
                val held = ArrayList(pending)
                pending.clear()
                result.success(true)
                for (event in held) methods.invokeMethod("link", event)
            }
            else -> result.notImplemented()
        }
    }

    // ActivityAware

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding
        binding.addOnNewIntentListener(this)
        val launch = binding.activity.intent ?: return
        if (launch.getBooleanExtra(EXTRA_TAKEN, false)) return
        if ((launch.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return
        if (take(launch)) launch.putExtra(EXTRA_TAKEN, true)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activity?.removeOnNewIntentListener(this)
        activity = null
    }

    override fun onNewIntent(intent: Intent): Boolean = take(intent)

    /** Delivers what [intent] carries for us; false when it's not a link or a file. */
    private fun take(intent: Intent): Boolean {
        // MainActivity, the trampoline and Flutter's own forwarding can all see the
        // same arrival; the Intent object tells them apart from a second link.
        if (taken === intent) return false
        when (intent.action) {
            Intent.ACTION_VIEW -> {
                val data = intent.data ?: return false
                when (data.scheme?.lowercase()) {
                    SCHEME, "https", "http" -> deliver(mapOf("uri" to data.toString()))
                    "content", "file" -> copyThenDeliver(data)
                    else -> return false
                }
                taken = intent
                return true
            }
            else -> return false
        }
    }

    // Files

    /** Copies [source] into `cache/links/` off the main thread, then delivers it. */
    private fun copyThenDeliver(source: Uri) {
        thread(name = "dsh-links", isDaemon = true) {
            val event = try {
                copy(source)
            } catch (_: Throwable) {
                mapOf("error" to "unreadable", "name" to null)
            }
            main.post { deliver(event) }
        }
    }

    private fun copy(source: Uri): Map<String, Any?> {
        val resolver = context.contentResolver
        var name: String? = null
        var size = -1L
        if (source.scheme == "content") {
            resolver.query(source, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                if (it.moveToFirst()) {
                    val n = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val s = it.getColumnIndex(OpenableColumns.SIZE)
                    if (n >= 0 && !it.isNull(n)) name = it.getString(n)
                    if (s >= 0 && !it.isNull(s)) size = it.getLong(s)
                }
            }
        }
        val shown = safeName(name ?: source.lastPathSegment ?: "shared")
        if (size > MAX_FILE_BYTES) return mapOf("error" to "too_large", "name" to shown)
        val dir = File(context.cacheDir, "links").apply { mkdirs() }
        return LinkCopySlots.withSlot(dir) { slot ->
            val target = File(slot, shown)
            val input = resolver.openInputStream(source) ?: return@withSlot mapOf("error" to "unreadable", "name" to shown)
            input.use { stream ->
                target.outputStream().use { out ->
                    val buffer = ByteArray(16 * 1024)
                    var total = 0L
                    while (true) {
                        val read = stream.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > MAX_FILE_BYTES) {
                            out.close()
                            slot.deleteRecursively()
                            return@withSlot mapOf("error" to "too_large", "name" to shown)
                        }
                        out.write(buffer, 0, read)
                    }
                }
            }
            mapOf("uri" to Uri.fromFile(target).toString(), "name" to shown)
        }
    }

    // Delivery

    private fun deliver(event: Map<String, Any?>) {
        if (ready) methods.invokeMethod("link", event) else pending += event
    }

    companion object {
        const val CHANNEL = "dsh/links"
        const val SCHEME = "dshpocket"
        private const val EXTRA_TAKEN = "top.frankfurtlin.dshpocket.links.TAKEN"
        private const val MAX_FILE_BYTES = 4L * 1024 * 1024

        /** The plugin of the engine that is up, for an intent nobody forwarded to it. */
        private var instance: WeakReference<LinksPlugin>? = null

        /**
         * Hands [intent] to the running engine now: Dart routes it exactly as if Flutter had
         * forwarded it. False when no engine is up — a cold start, where the activity's launch
         * intent is the path.
         *
         * This is for the arrivals nobody guarantees: an intent delivered while the app is
         * already on screen can be coalesced by Android's task bookkeeping, and Flutter only
         * forwards onNewIntent to plugins while the engine is attached to the activity (it
         * detaches for a config change, and the app keeps one engine for the whole process).
         */
        fun handOver(intent: Intent): Boolean = instance?.get()?.take(intent) ?: false

        /** Marks [intent] delivered, so a launch intent replayed on recreation is ignored. */
        fun markTaken(intent: Intent) {
            intent.putExtra(EXTRA_TAKEN, true)
        }

        /** Whether [intent] was already delivered ([handOver], or on attaching it). */
        fun isTaken(intent: Intent): Boolean = intent.getBooleanExtra(EXTRA_TAKEN, false)

        /** At most 120 UTF-16 units / 255 UTF-8 bytes, keeping a fitting suffix and whole code points. */
        fun safeName(name: String): String {
            val cleaned = wellFormedName(name.substringAfterLast('/')).replace(Regex("[\\u0000-\\u001f\\\\:*?\"<>|]"), "_").trim()
            val safe = cleaned.ifEmpty { "shared" }
            if (safe == "." || safe == "..") return "shared"
            if (safe.length <= 120 && safe.toByteArray(Charsets.UTF_8).size <= 255) return safe
            val dot = safe.lastIndexOf('.')
            val suffix = if (dot > 0 && dot < safe.lastIndex) safe.substring(dot) else ""
            val suffixBytes = suffix.toByteArray(Charsets.UTF_8).size
            if (suffix.length in 1 until 120 && suffixBytes in 1 until 255) {
                val stem = namePrefix(safe.substring(0, dot), 120 - suffix.length, 255 - suffixBytes)
                if (stem.isNotEmpty()) return stem + suffix
            }
            return namePrefix(safe, 120, 255)
        }

        /** Filesystem encoders need not replace malformed UTF-16 like CharsetEncoder does. */
        private fun wellFormedName(text: String): String = buildString(text.length) {
            var index = 0
            while (index < text.length) {
                val current = text[index++]
                if (Character.isHighSurrogate(current)) {
                    if (index < text.length && Character.isLowSurrogate(text[index])) {
                        append(current)
                        append(text[index++])
                    } else append('\uFFFD')
                } else append(if (Character.isLowSurrogate(current)) '\uFFFD' else current)
            }
        }

        private fun namePrefix(text: String, maxUnits: Int, maxBytes: Int): String {
            var end = 0
            var bytes = 0
            while (end < text.length) {
                val point = text.codePointAt(end)
                val units = Character.charCount(point)
                val size = when {
                    point <= 0x7f -> 1
                    point <= 0x7ff -> 2
                    point <= 0xffff -> 3
                    else -> 4
                }
                if (end + units > maxUnits || bytes + size > maxBytes) break
                end += units
                bytes += size
            }
            return text.substring(0, end)
        }
    }
}
