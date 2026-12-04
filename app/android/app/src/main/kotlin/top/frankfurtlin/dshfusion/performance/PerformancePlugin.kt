package top.frankfurtlin.dshfusion.performance

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/** Facts are read on one worker; thermal state and channel delivery are serialized on main. */
class PerformancePlugin : FlutterPlugin, EventChannel.StreamHandler {
    private val main = Handler(Looper.getMainLooper())
    private var methods: MethodChannel? = null
    private var events: EventChannel? = null
    private var sink: EventChannel.EventSink? = null
    private var power: PowerManager? = null
    private var listener: PowerManager.OnThermalStatusChangedListener? = null
    private var listenerError: String? = null
    private var attached = false
    private var generation = 0L
    private var profile: DeviceProfile? = null
    private var app: Context? = null
    private var sequence = 0L
    private var thermal = ThermalPolicy()
    private val pending = ArrayList<MethodChannel.Result>()
    private var worker: ExecutorService? = null
    private val recovery = Runnable {
        if (attached && thermal.advance(SystemClock.uptimeMillis())) publish()
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attached = true
        val currentGeneration = ++generation
        profile = null
        thermal = ThermalPolicy()
        listenerError = null
        val app = binding.applicationContext
        this.app = app
        methods = MethodChannel(binding.binaryMessenger, "dsh/performance").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (!attached || generation != currentGeneration) result.error("detached", "Performance channel detached", null)
                else if (call.method == "snapshot") {
                    if (profile != null) result.success(snapshot()) else pending.add(result)
                } else if (call.method == "resources") result.success(resources())
                else result.notImplemented()
            }
        }
        events = EventChannel(binding.binaryMessenger, "dsh/performance/events").also { it.setStreamHandler(this) }
        if (Build.VERSION.SDK_INT >= 29) {
            power = app.getSystemService(Context.POWER_SERVICE) as? PowerManager
            val callback = PowerManager.OnThermalStatusChangedListener { status ->
                if (attached && generation == currentGeneration && thermal.update(status, SystemClock.uptimeMillis())) {
                    scheduleRecovery()
                    publish()
                }
            }
            runCatching {
                power?.let {
                    it.addThermalStatusListener({ command -> main.post(command) }, callback)
                    listener = callback
                    runCatching { thermal.update(it.currentThermalStatus, SystemClock.uptimeMillis()) }
                        .onFailure { error -> listenerError = error.javaClass.simpleName }
                    scheduleRecovery()
                } ?: run { listenerError = "power_manager_unavailable" }
            }.onFailure { listenerError = it.javaClass.simpleName }
        }
        ThermalRuntime.lightweight = if (listener != null) thermal.lightweight else null
        worker = Executors.newSingleThreadExecutor { r -> Thread(r, "dsh-performance").apply { isDaemon = true } }
        worker!!.execute {
            val facts = runCatching { DevicePerformance.read(app) }.getOrElse { DeviceProfile(sdkInt = Build.VERSION.SDK_INT) }
            main.post {
                if (!attached || generation != currentGeneration) return@post
                profile = facts
                publish()
                pending.toList().also { pending.clear() }.forEach { it.success(snapshot()) }
            }
        }
    }

    private fun scheduleRecovery() {
        main.removeCallbacks(recovery)
        thermal.recoveryAt?.let { main.postDelayed(recovery, (it - SystemClock.uptimeMillis()).coerceAtLeast(0)) }
    }

    /**
     * 进程级资源占用：CPU 时间、PSS、Java 堆、电量/温度/充电、流量。
     *
     * 都是「读一次系统计数」，没有轮询、没有监听器；调用方按需（转前台/转
     * 后台/回合结束/每分钟一次）取样即可。任何一项拿不到就给 null，不抛。
     */
    private fun resources(): Map<String, Any?> {
        val context = app ?: return emptyMap()
        val pss = runCatching {
            android.os.Debug.MemoryInfo().also { android.os.Debug.getMemoryInfo(it) }.totalPss
        }.getOrNull()
        val runtime = Runtime.getRuntime()
        val battery = runCatching {
            val filter = android.content.IntentFilter(android.content.Intent.ACTION_BATTERY_CHANGED)
            // Android 13+ 要求显式声明导出标志；读粘性广播不需要接收者，标志位被忽略。
            if (Build.VERSION.SDK_INT >= 33) {
                context.registerReceiver(null, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                context.registerReceiver(null, filter)
            }
        }.getOrNull()
        val level = battery?.getIntExtra(android.os.BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = battery?.getIntExtra(android.os.BatteryManager.EXTRA_SCALE, -1) ?: -1
        val status = battery?.getIntExtra(android.os.BatteryManager.EXTRA_STATUS, -1) ?: -1
        val temp = battery?.getIntExtra(android.os.BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE) ?: Int.MIN_VALUE
        val uid = android.os.Process.myUid()
        return mapOf(
            "cpuMs" to android.os.Process.getElapsedCpuTime(),
            "pssKb" to pss,
            // 这是 JVM 堆：Flutter 的 Dart 堆不在里面，只作为「平台侧内存」参考；
            // 进程真实占用看 Dart 侧的 rssKb 与上面的 pssKb。
            "jheapKb" to (runtime.totalMemory() - runtime.freeMemory()) / 1024,
            "batteryPct" to if (level >= 0 && scale > 0) level * 100 / scale else null,
            "batteryTempC" to if (temp != Int.MIN_VALUE) temp / 10.0 else null,
            "charging" to (status == android.os.BatteryManager.BATTERY_STATUS_CHARGING ||
                status == android.os.BatteryManager.BATTERY_STATUS_FULL),
            "rxBytes" to android.net.TrafficStats.getUidRxBytes(uid).takeIf { it >= 0 },
            "txBytes" to android.net.TrafficStats.getUidTxBytes(uid).takeIf { it >= 0 },
        )
    }

    private fun snapshot(): Map<String, Any?> = mapOf(
        "sequence" to sequence,
        "device" to profile?.toMap(),
        "thermal" to (thermal.toMap(Build.VERSION.SDK_INT >= 29, listener != null) + ("listenerError" to listenerError)),
    )

    private fun publish() {
        ThermalRuntime.lightweight = if (listener != null) thermal.lightweight else null
        sequence++
        sink?.success(snapshot())
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
        if (profile != null) events?.success(snapshot())
    }

    override fun onCancel(arguments: Any?) { sink = null }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attached = false
        generation++
        main.removeCallbacks(recovery)
        if (Build.VERSION.SDK_INT >= 29) listener?.let { runCatching { power?.removeThermalStatusListener(it) } }
        listener = null
        power = null
        ThermalRuntime.lightweight = null
        methods?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        methods = null
        events = null
        sink = null
        pending.forEach { it.error("detached", "Performance channel detached", null) }
        pending.clear()
        worker?.shutdownNow()
        worker = null
    }
}
