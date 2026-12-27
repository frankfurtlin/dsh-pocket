package top.frankfurtlin.dshpocket.digest

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import top.frankfurtlin.dshpocket.MainActivity
import java.util.concurrent.TimeUnit

/**
 * 兴趣推送：后台拉服务端的 digest.json 与 summary.json。默认策略（2026-12-15）：
 * 只有 P0（突发）会弹通知；其余只进列表。每天 08:15 / 18:15 的 summary 弹一条
 * 「每日简报」。不再「有新批次就弹」；消息页已经显示过的简报版本不再补弹。
 *
 * 为什么在 Kotlin 侧做：
 * - Flutter 的后台 isolate 要额外跑引擎，而这些活的全部内容就是"GET 一个 JSON + 发通知"；
 * - 网络用项目已有的 OkHttp，通知复用现有的通知渠道与 MainActivity 入口。
 *
 * 频率与退出：WorkManager 唯一周期任务，30 分钟一次，带网络约束，指数退避。
 * 用户在设置里关掉 → cancelUniqueWork 并清空 seen；服务端地址为空 → 不排期。
 *
 * 点通知切到「消息」tab（[TAP_URI]）：那是 App 自己的页面链接，Android 侧交给
 * Flutter 后由 links/page_links.dart 切 tab —— 兴趣推送现在是那个 tab 的内容，
 * 不再压一页上来（页面 id 见 ui/settings/index/spots.dart）。
 */
object DigestSync {
    private const val PREFS = "pocket_digest"
    private const val KEY_URL = "url"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_CACHE = "cache"
    private const val KEY_SEEN = "seen"
    private const val KEY_SUMMARY = "summary_id"
    private const val CHANNEL = "dsh-pocket-digest"
    private const val WORK = "pocket-digest"
    private const val NOTIFY_ID = 7301
    private const val NOTIFY_ID_SUMMARY = 7302

    /** 兴趣推送（消息 tab 的 DigestPage）在 `dshpocket://open/<id>` 里的 id 与整条链接。 */
    internal const val PAGE_ID = "digest"
    internal const val TAP_URI = "dshpocket://open/$PAGE_ID"

    /** 默认摘要地址：公网可读，但路径不可枚举（不包含任何隐私数据）。 */
    const val DEFAULT_URL = "https://hermes.frankfurtlin.top/pocket/r4itxgctmgwxby1pw102/digest.json"

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun url(context: Context): String = prefs(context).getString(KEY_URL, DEFAULT_URL) ?: DEFAULT_URL

    fun enabled(context: Context): Boolean = prefs(context).getBoolean(KEY_ENABLED, true)

    /** 缓存的摘要原文（Dart 页面直接读这个，离线也能看）。 */
    fun cached(context: Context): String = prefs(context).getString(KEY_CACHE, "") ?: ""

    /** 已经提示过的条目 id。 */
    fun seen(context: Context): Set<String> =
        prefs(context).getStringSet(KEY_SEEN, emptySet()) ?: emptySet()

    fun setEnabled(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY_ENABLED, enabled).apply()
        if (enabled) ensureScheduled(context) else cancel(context)
    }

    fun ensureScheduled(context: Context) {
        if (!enabled(context) || url(context).isBlank()) {
            cancel(context)
            return
        }
        // 30 分钟：摘要 08:15 / 18:15 才生成，半小时检查一次，生成后最多再等一轮。
        val request = PeriodicWorkRequestBuilder<DigestWorker>(30, TimeUnit.MINUTES)
            .setConstraints(
                Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build(),
            )
            .setBackoffCriteria(androidx.work.BackoffPolicy.EXPONENTIAL, 30, TimeUnit.MINUTES)
            .build()
        WorkManager.getInstance(context)
            .enqueueUniquePeriodicWork(WORK, ExistingPeriodicWorkPolicy.KEEP, request)
    }

    fun cancel(context: Context) {
        WorkManager.getInstance(context).cancelUniqueWork(WORK)
    }

    /** 拉一次；返回新条目的数量（0 表示没有新内容）。 */
    fun refresh(context: Context, notify: Boolean): Int {
        if (!enabled(context)) return 0
        val target = url(context)
        if (target.isBlank()) return 0

        val body = httpGet(target) ?: return 0          // 网络问题：静默跳过，下次再来
        if (body.isBlank()) return 0

        val items = try {
            JSONObject(body).optJSONArray("items") ?: JSONArray()
        } catch (_: Exception) {
            return 0
        }
        prefs(context).edit().putString(KEY_CACHE, body).apply()

        val known = seen(context)
        val fresh = mutableListOf<JSONObject>()
        for (i in 0 until items.length()) {
            val item = items.optJSONObject(i) ?: continue
            val id = item.optString("id")
            if (id.isNotEmpty() && id !in known) fresh += item
        }
        if (fresh.isEmpty()) {
            if (notify) notifySummary(context, target)
            return 0
        }

        val updated = known + fresh.mapNotNull { it.optString("id").takeIf { id -> id.isNotEmpty() } }
        prefs(context).edit().putStringSet(KEY_SEEN, updated).apply()
        if (notify) {
            // 默认策略 A：P0 突发立即弹；其它内容只进列表。
            val alarming = fresh.filter { it.optString("tier") == "P0" }
            if (alarming.isNotEmpty()) postP0(context, alarming)
            notifySummary(context, target)
        }
        return fresh.size
    }

    /** 同步 GET 一个 URL；失败返回 null。 */
    private fun httpGet(url: String): String? {
        return try {
            val client = OkHttpClient.Builder()
                .connectTimeout(15, TimeUnit.SECONDS)
                .readTimeout(20, TimeUnit.SECONDS)
                .build()
            client.newCall(
                Request.Builder().url(url).header("User-Agent", "dsh-pocket/1.0").build(),
            ).execute().use { response ->
                if (!response.isSuccessful) return null
                response.body?.string().orEmpty()
            }
        } catch (_: Exception) {
            null
        }
    }

    /** 把当前缓存的条目全部标记为已提示（打开页面时调用，避免后又弹一次）。 */
    fun markAllSeen(context: Context) {
        val cached = cached(context)
        if (cached.isBlank()) return
        val items = try {
            JSONObject(cached).optJSONArray("items") ?: return
        } catch (_: Exception) {
            return
        }
        val ids = seen(context).toMutableSet()
        for (i in 0 until items.length()) {
            items.optJSONObject(i)?.optString("id")?.takeIf { it.isNotEmpty() }?.let(ids::add)
        }
        prefs(context).edit().putStringSet(KEY_SEEN, ids).apply()
    }

    /**
     * 消息页已经显示过这一版每日简报：记下 id，后台之后不再为它补弹通知。
     * 摘要 id 是 `YYYYMMDD-HH`，按字符串比较就是时间顺序；只前进，不倒退。
     */
    fun markSummarySeen(context: Context, id: String) {
        val target = id.trim()
        if (target.isEmpty()) return
        val known = prefs(context).getString(KEY_SUMMARY, null)
        if (!known.isNullOrEmpty() && target <= known) return
        prefs(context).edit().putString(KEY_SUMMARY, target).apply()
    }

    /** 08:15 / 18:15 的每日简报：summary.json 的 id 变了才弹一次；消息页看过的版本不补弹。 */
    private fun notifySummary(context: Context, digestUrl: String) {
        val base = digestUrl.substringBeforeLast('/')
        val summaryUrl = if (base.isEmpty() || base == digestUrl) return else "$base/summary.json"
        val body = httpGet(summaryUrl) ?: return
        val id: String
        val items: JSONArray
        try {
            val json = JSONObject(body)
            id = json.optString("id")
            items = json.optJSONArray("items") ?: return
        } catch (_: Exception) {
            return
        }
        if (id.isEmpty() || items.length() == 0) return
        if (prefs(context).getString(KEY_SUMMARY, null) == id) return
        prefs(context).edit().putString(KEY_SUMMARY, id).apply()

        val lines = mutableListOf<String>()
        for (i in 0 until minOf(items.length(), 8)) {
            val item = items.optJSONObject(i) ?: continue
            val tier = item.optString("tier")
            val mark = when (tier) {
                "P0" -> "【突发】"
                "P1" -> "【重要】"
                else -> ""
            }
            lines += "· $mark" + item.optString("title")
        }
        val title = "每日简报 · ${items.length()} 条"
        val intent = tapIntent(context)
        val pending = PendingIntent.getActivity(
            context, NOTIFY_ID_SUMMARY, intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = Notification.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(title)
            .setContentText(lines.firstOrNull()?.take(120) ?: "今天的兴趣摘要")
            .setStyle(Notification.BigTextStyle().bigText(lines.joinToString("\n")))
            .setAutoCancel(true)
            .setContentIntent(pending)
            .build()
        post(context, NOTIFY_ID_SUMMARY, notification)
    }

    /** P0 突发：只在这里打断，正文带「为什么重要」。 */
    private fun postP0(context: Context, items: List<JSONObject>) {
        val first = items.first()
        val title = first.optString("title")
        val why = first.optJSONArray("why")
        val whyText = if (why != null && why.length() > 0) why.optString(0) else first.optString("summary")
        val lines = items.take(3).map { "· " + it.optString("title") }
        val pending = PendingIntent.getActivity(
            context, NOTIFY_ID, tapIntent(context),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = Notification.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle("突发 · ${title.take(40)}")
            .setContentText(whyText.take(120))
            .setStyle(Notification.BigTextStyle().bigText(lines.joinToString("\n")))
            .setAutoCancel(true)
            .setContentIntent(pending)
            .build()
        post(context, NOTIFY_ID, notification)
    }

    private fun tapIntent(context: Context): Intent = Intent(context, MainActivity::class.java).apply {
        action = Intent.ACTION_VIEW
        data = Uri.parse(TAP_URI)
        addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP,
        )
    }

    private fun post(context: Context, id: Int, notification: Notification) {
        ensureChannel(context)
        try {
            (context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager)
                ?.notify(id, notification)
        } catch (_: SecurityException) {
            // 没有通知权限：不打扰用户，页面里仍能看到内容
        }
    }

    private fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(CHANNEL) != null) return
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "兴趣推送", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "按你的兴趣方向挑的内容"
                setShowBadge(true)
            },
        )
    }
}
