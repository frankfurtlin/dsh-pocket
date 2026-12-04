// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

// 冷启动是否跳过第一发 session/list 的判据（纯函数，不碰网络与 Riverpod）。

import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_app/state/sessions_state.dart';

void main() {
  group('SessionsController.skipColdRead', () {
    test('a fresh snapshot with rows skips the cold read', () {
      expect(SessionsController.skipColdRead(rows: 126, ageSeconds: 19), isTrue);
      expect(
        SessionsController.skipColdRead(rows: 1, ageSeconds: SessionsController.freshSnapshotWindow.inSeconds - 1),
        isTrue,
      );
    });

    test('a stale, missing or empty snapshot reads the list', () {
      expect(
        SessionsController.skipColdRead(rows: 126, ageSeconds: SessionsController.freshSnapshotWindow.inSeconds),
        isFalse,
      );
      expect(SessionsController.skipColdRead(rows: 126, ageSeconds: null), isFalse);
      expect(SessionsController.skipColdRead(rows: 0, ageSeconds: 0), isFalse);
    });

    test('the idle refresh lands after the first paint, not during the first tap', () {
      // 列表读与 session/follow 共用一条链路：太早会和用户点开会话撞车。
      expect(SessionsController.idleRefreshDelay.inSeconds, inInclusiveRange(5, 15));
      expect(SessionsController.freshSnapshotWindow.inMinutes, greaterThanOrEqualTo(1));
    });
  });
}
