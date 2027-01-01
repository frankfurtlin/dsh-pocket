// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

/// 资源账本：这一次启动里，CPU / 内存 / 电量 / 流量在关键节点上花成了什么样。
///
/// 和 [PerfTrace]（阶段耗时）互补：那里记「哪一步慢」，这里记「这段时间总共
/// 吃了多少 CPU、涨了多少内存、掉了几格电」。取样点刻意很少 —— 启动完成、
/// 转前台、转后台、打开会话、回合结束，外加前台时每分钟一次；每次只是一次
/// 系统计数读取，不监听、不常驻定时器（后台一秒都不采）。
///
/// 只记数字，不记会话内容、主机地址或凭据。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../performance/performance_state.dart';
import '../state/notify_state.dart' show appForegroundProvider;

/// 一次取样：系统计数 + 与上一次取样的差值。
@immutable
class ResourceSample {
  const ResourceSample({
    required this.at,
    required this.label,
    this.cpuMs,
    this.pssKb,
    this.rssKb,
    this.jheapKb,
    this.imageBytes,
    this.batteryPct,
    this.batteryTempC,
    this.charging,
    this.rxBytes,
    this.txBytes,
    this.dCpuMs,
    this.dWallMs,
    this.dPssKb,
    this.dBatteryPct,
    this.dRxBytes,
    this.dTxBytes,
    this.foreground,
    this.frames,
    this.frameMs,
  });

  final DateTime at;

  /// 为什么取这一次（`boot` / `open` / `turn-end` / `foreground` / `background` / `tick`）。
  final String label;
  final int? cpuMs;
  final int? pssKb;

  /// Dart 进程常驻内存（`ProcessInfo.currentRss`）。
  final int? rssKb;

  /// 平台侧 JVM 堆；对 Flutter 参考意义有限，保留它是为了看得出差别。
  final int? jheapKb;
  /// Flutter 图片内存缓存当前占用的字节数（不含磁盘缓存）。
  final int? imageBytes;
  final int? batteryPct;
  final double? batteryTempC;
  final bool? charging;
  final int? rxBytes;
  final int? txBytes;
  final int? dCpuMs;
  final int? dWallMs;
  final int? dPssKb;
  final int? dBatteryPct;
  final int? dRxBytes;
  final int? dTxBytes;
  final bool? foreground;

  /// 这段间隔里画了多少帧，以及平均每帧的 build+raster 毫秒。
  final int? frames;
  final double? frameMs;

  /// 这段时间里这��进程占了多少 CPU（0..1+，多核可超过 1）。
  double? get cpuShare => (dCpuMs == null || dWallMs == null || dWallMs! <= 0) ? null : dCpuMs! / dWallMs!;

  ResourceSample withDeltaFrom(ResourceSample previous) => ResourceSample(
    at: at,
    label: label,
    cpuMs: cpuMs,
    pssKb: pssKb,
    rssKb: rssKb,
    jheapKb: jheapKb,
    imageBytes: imageBytes,
    batteryPct: batteryPct,
    batteryTempC: batteryTempC,
    charging: charging,
    rxBytes: rxBytes,
    txBytes: txBytes,
    dCpuMs: _delta(cpuMs, previous.cpuMs),
    dWallMs: at.difference(previous.at).inMilliseconds,
    dPssKb: _delta(pssKb, previous.pssKb),
    dBatteryPct: _delta(batteryPct, previous.batteryPct),
    dRxBytes: _delta(rxBytes, previous.rxBytes),
    dTxBytes: _delta(txBytes, previous.txBytes),
    foreground: foreground,
    frames: frames,
    frameMs: frameMs,
  );

  static int? _delta(int? now, int? before) => (now == null || before == null) ? null : now - before;

  /// 一行给人看的文字；缺的项不出现。
  String get line {
    final parts = <String>[label];
    if (cpuMs != null) {
      final share = cpuShare;
      parts.add(share == null ? 'cpuTotal=${cpuMs}ms' : 'cpu=${(share * 100).toStringAsFixed(1)}%');
    }
    if (dWallMs != null) parts.add('wall=${(dWallMs! / 1000).toStringAsFixed(1)}s');
    if (pssKb != null) parts.add('pss=${(pssKb! / 1024).toStringAsFixed(0)}MB');
    if (pssKb != null && dPssKb != null) parts.add('Δpss=${_signed((dPssKb! / 1024).round())}MB');
    if (rssKb != null) parts.add('rss=${(rssKb! / 1024).toStringAsFixed(0)}MB');
    if (imageBytes != null) parts.add('img=${(imageBytes! / 1048576).toStringAsFixed(1)}MB');
    if (batteryPct != null) parts.add('batt=${batteryPct!}%');
    if (batteryPct != null && dBatteryPct != null) parts.add('Δbatt=${_signed(dBatteryPct!)}%');
    if (batteryTempC != null) parts.add('t=${batteryTempC!.toStringAsFixed(1)}°C');
    if (charging == true) parts.add('charging');
    if (dRxBytes != null || dTxBytes != null) {
      parts.add('net=${_mb(dRxBytes)}↓/${_mb(dTxBytes)}↑');
    }
    if (frames != null) {
      parts.add('frames=$frames');
      if (dWallMs != null && dWallMs! > 0) {
        parts.add('fps=${(frames! / (dWallMs! / 1000)).toStringAsFixed(0)}');
      }
    }
    if (frameMs != null) parts.add('frame=${frameMs!.toStringAsFixed(1)}ms');
    if (foreground == false) parts.add('bg');
    return parts.join(' ');
  }

  static String _signed(int value) => value > 0 ? '+$value' : '$value';

  static String _mb(int? bytes) => bytes == null ? '?' : '${(bytes / 1048576).toStringAsFixed(1)}MB';
}

/// 两次取样之间 App 画了多少帧、画得多重。
///
/// 为什么要有：CPU 40% 的这种数字光看总数没法归因 —— 是动画一直在跑（帧数
/// 顶满 60），还是少数几帧特别重（build/raster 时间长），处理方式完全不同。
/// 这里的计数来自引擎的 `FrameTiming`，本身几乎不花时间。
class FrameStats {
  int frames = 0;
  double buildMs = 0;
  double rasterMs = 0;

  void add(int count, double build, double raster) {
    frames += count;
    buildMs += build;
    rasterMs += raster;
  }

  /// 取走并清零。
  ({int frames, double buildMs, double rasterMs}) take() {
    final result = (frames: frames, buildMs: buildMs, rasterMs: rasterMs);
    frames = 0;
    buildMs = 0;
    rasterMs = 0;
    return result;
  }
}

/// 取样器：只在关键节点取，前台时每分钟一次；后台不挂定时器。
class ResourceProbe {
  ResourceProbe({
    required this._read,
    this.tick = const Duration(minutes: 1),
    this.maxSamples = 40,
  });

  final Future<Map<String, Object?>?> Function() _read;

  /// 前台时的取样间隔。
  final Duration tick;
  final int maxSamples;

  final _samples = <ResourceSample>[];
  final _frames = FrameStats();
  var _timings = false;
  Timer? _timer;
  ResourceSample? _last;
  bool _inFlight = false;

  List<ResourceSample> get samples => List.unmodifiable(_samples);

  /// 前台守着（每分钟一次）；后台把它停掉。
  void setForeground(bool foreground) {
    _timer?.cancel();
    _timer = null;
    if (!foreground) {
      unawaited(sample('background', foreground: false));
      return;
    }
    unawaited(sample('foreground', foreground: true));
    _timer = Timer.periodic(tick, (_) => unawaited(sample('tick', foreground: true)));
  }

  /// 打开引擎的帧回调（每帧一次，开销可忽略）；只在取样器活着时开。
  void _ensureFrameTimings() {
    if (_timings || kIsWeb) return;
    // 没有 Flutter 绑定（纯 Dart 测试、后台 isolate）时没有帧回调可注册。
    try {
      SchedulerBinding.instance;
    } on Object {
      return;
    }
    _timings = true;
    SchedulerBinding.instance.addTimingsCallback((timings) {
      var count = 0;
      var build = 0.0;
      var raster = 0.0;
      for (final timing in timings) {
        count++;
        build += timing.buildDuration.inMicroseconds / 1000;
        raster += timing.rasterDuration.inMicroseconds / 1000;
      }
      _frames.add(count, build, raster);
    });
  }

  Future<void> sample(String label, {bool? foreground}) async {
    if (_inFlight) return;
    _inFlight = true;
    try {
      _ensureFrameTimings();
      final raw = await _read();
      final frameStats = _frames.take();
      final sample = ResourceSample(
        at: DateTime.now(),
        label: label,
        cpuMs: _int(raw?['cpuMs']),
        pssKb: _int(raw?['pssKb']),
        rssKb: _dartRssKb(),
        jheapKb: _int(raw?['jheapKb']),
        imageBytes: _imageCacheBytes(),
        batteryPct: _int(raw?['batteryPct']),
        batteryTempC: (raw?['batteryTempC'] as num?)?.toDouble(),
        charging: raw?['charging'] as bool?,
        rxBytes: _int(raw?['rxBytes']),
        txBytes: _int(raw?['txBytes']),
        foreground: foreground,
        frames: frameStats.frames,
        frameMs: frameStats.frames == 0
            ? null
            : (frameStats.buildMs + frameStats.rasterMs) / frameStats.frames,
      );
      final last = _last;
      _last = sample;
      _samples.add(last == null ? sample : sample.withDeltaFrom(last));
      if (_samples.length > maxSamples) _samples.removeRange(0, _samples.length - maxSamples);
    } finally {
      _inFlight = false;
    }
  }

  /// iOS/桌面没有 native 计数时，至少给 Dart 自己的常驻内存。
  int? _dartRssKb() {
    if (kIsWeb) return null;
    try {
      return ProcessInfo.currentRss ~/ 1024;
    } on Object {
      return null;
    }
  }

  /// Flutter 图片内存缓存占用；没有绑定或平台不可用时不给数。
  int? _imageCacheBytes() {
    if (kIsWeb) return null;
    try {
      SchedulerBinding.instance;
      return PaintingBinding.instance.imageCache.currentSizeBytes;
    } on Object {
      return null;
    }
  }

  static int? _int(Object? value) => value is int ? value : (value is num ? value.toInt() : null);

  /// 诊断页/上报用的多行文本；空账本返回空串。
  String text() => _samples.map((sample) => sample.line).join('\n');

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

String formatResourceSamples(Iterable<ResourceSample> samples) => samples.map((s) => s.line).join('\n');

/// 全局取样器：跟着前台/后台走，前台每分钟一次，后台只取一次「转后台」样本。
final resourceProbeProvider = Provider<ResourceProbe>((ref) {
  final probe = ResourceProbe(read: () => ref.read(performanceChannelProvider).resources());
  ref.listen(appForegroundProvider, (_, foreground) => probe.setForeground(foreground), fireImmediately: true);
  ref.onDispose(probe.dispose);
  return probe;
});
