// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

/// 「什么时候该按住 CPU」的策略。
///
/// 为什么要有：`DshService` 过去在服务启动时就拿一把 PARTIAL_WAKE_LOCK，
/// 只在 `onDestroy` 放掉 —— 等于 App 在后台一天，CPU 一天没深睡。实际上
/// 前台服务的进程本来就活着，TCP 包到达会唤醒 CPU 处理，通知不会因为不放锁
/// 就收不到；真正需要按住不放的场景只有一个：
///
///   **App 在后台，而且有回合正在跑**（用户切走了，等它跑完弹通知）。
///
/// 前台且屏幕亮着时本来就不睡；后台且没在跑时什么都不会发生。所以这里只在
/// 「后台 + 至少一个会话在跑」时请求 native 持锁，条件不成立立刻放掉。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connection_state.dart' show activeConnectionProvider;
import 'notify_state.dart' show appForegroundProvider;

/// 记录「哪些会话在跑」，把前台状态与它合起来决定持不持锁。
class WakeLockPolicy {
  WakeLockPolicy({required bool Function() readForeground, required Future<void> Function(bool) invoke})
    : _readForeground = readForeground,
      _invoke = invoke;

  final bool Function() _readForeground;
  final Future<void> Function(bool) _invoke;

  final _running = <Object>{};
  bool? _held;

  /// 在跑状态变了时通知外面（心跳间隔跟着前台/在跑状态走）。
  void Function()? onChanged;

  /// 当前是否应该持锁。
  bool get shouldHold => !_readForeground() && _running.isNotEmpty;

  /// 有没有会话在跑。
  bool get anyRunning => _running.isNotEmpty;

  /// 上一次真的发给 native 的状态（null = 还没发过）。
  bool? get held => _held;

  /// 让某个会话的「在跑」状态跟上；重复设置同一状态不会重复过桥。
  void setRunning(Object owner, bool running) {
    final changed = running ? _running.add(owner) : _running.remove(owner);
    if (changed) sync();
  }

  /// 移除一个已经不存在（被销毁）的会话。
  void forget(Object owner) {
    if (_running.remove(owner)) sync();
  }

  /// 前台/后台切换、或其它会改变 [shouldHold] 的时机调用。
  void sync() {
    final wanted = shouldHold;
    if (_held == wanted) return;
    _held = wanted;
    // native 侧可能不在（桌面端、测试、服务没起）：这里永远不抛。
    unawaited(_invoke(wanted).catchError((Object _) {}));
  }
}

/// 前台（或有活在跑）时的心跳间隔：死链能在一分钟内发现。
const foregroundPing = Duration(seconds: 15);

/// 后台空闲时的心跳间隔：主机每 2 s 也会 ping，客户端这发只是自己发现死链
/// 的快慢；待机时把它放大到一分钟，射频唤醒从每小时 240 次降到 60 次。
const idlePing = Duration(minutes: 1);

/// 生产实例：App 在后台且有人跑着才按住 CPU；心跳间隔跟着同一状态走。
final wakeLockPolicyProvider = Provider<WakeLockPolicy>((ref) {
  final channel = const MethodChannel('dsh/runtime');
  final policy = WakeLockPolicy(
    readForeground: () => ref.read(appForegroundProvider),
    invoke: (hold) async {
      if (kIsWeb) return;
      await channel.invokeMethod<void>('setWakeLock', {'hold': hold});
    },
  );

  void applyPing() {
    final busy = policy.anyRunning || ref.read(appForegroundProvider);
    ref.read(activeConnectionProvider).value?.client.mux.setPingInterval(busy ? foregroundPing : idlePing);
  }

  policy.onChanged = applyPing;
  // 切到后台/回到前台都要重算一次；换主机/重连后新链路也要套上。
  ref.listen(appForegroundProvider, (_, _) {
    policy.sync();
    applyPing();
  });
  ref.listen(activeConnectionProvider, (_, _) => applyPing());
  ref.onDispose(() {
    policy.setRunning(const _Owner(), false);
  });
  return policy;
});

/// 只用来在 provider 销毁时清掉「某个在跑的 owner」的占位对象。
class _Owner {
  const _Owner();
}
