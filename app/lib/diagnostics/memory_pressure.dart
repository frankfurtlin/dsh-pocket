// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

/// 系统内存压力：Android 会在进程吃紧时发这个信号（`onTrimMemory`）。
///
/// 为什么要有：Flutter 的图片内存缓存最多能占 100 MiB，聊天里那些图不会自己
/// 让位；会话 transcript 也会把老事件一直攥着。Element X 之类成熟客户端的
/// 做法一样 —— 收到压力就先松手，下次要用时再从磁盘/主机拿回来（我们两样都有：
/// `image_disk_cache.dart` 与磁盘快照）。
///
/// 这里只做两件事：清图片内存缓存、告诉订阅者（聊天页收缩 transcript）。
/// 不写盘、不上报、不影响任何正在跑的东西。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'perf_trace.dart';

/// 收到内存压力的次数；每次 +1 就是一次通知。
class MemoryPressureController extends Notifier<int> {
  @override
  int build() {
    final observer = _Observer(_onPressure);
    WidgetsBinding.instance.addObserver(observer);
    ref.onDispose(() => WidgetsBinding.instance.removeObserver(observer));
    return 0;
  }

  void _onPressure() {
    final cache = PaintingBinding.instance.imageCache;
    final count = cache.currentSize;
    cache.clear();
    cache.clearLiveImages();
    state = state + 1;
    PerfTrace.note('memory_pressure', 0, {'clearedImages': count, 'count': state});
  }
}

class _Observer extends WidgetsBindingObserver {
  _Observer(this.onPressure);

  final VoidCallback onPressure;

  @override
  void didHaveMemoryPressure() => onPressure();
}

/// 订阅它即可收到压力通知（值就是累计次数）。
final memoryPressureProvider = NotifierProvider<MemoryPressureController, int>(MemoryPressureController.new);
