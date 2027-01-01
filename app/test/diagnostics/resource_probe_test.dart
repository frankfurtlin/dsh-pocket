// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

// 资源账本：差值算法、前台/后台取样策略、文本输出。不碰平台通道。

import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_app/diagnostics/resource_probe.dart';

Map<String, Object?> raw({
  int cpuMs = 0,
  int pssKb = 0,
  int heapKb = 0,
  int? battery = 90,
  int? rx = 1000,
  int? tx = 500,
}) => {
  'cpuMs': cpuMs,
  'pssKb': pssKb,
  'heapUsedKb': heapKb,
  'batteryPct': battery,
  'batteryTempC': 31.5,
  'charging': false,
  'rxBytes': rx,
  'txBytes': tx,
};

void main() {
  group('ResourceSample', () {
    test('deltas come from the previous sample, not the process start', () {
      final first = ResourceSample(at: DateTime(2026, 12, 4, 10), label: 'boot', cpuMs: 1000, pssKb: 100 * 1024);
      final second = ResourceSample(
        at: DateTime(2026, 12, 4, 10, 0, 10),
        label: 'tick',
        cpuMs: 1500,
        pssKb: 110 * 1024,
      ).withDeltaFrom(first);

      expect(second.dCpuMs, 500);
      expect(second.dWallMs, 10000);
      // 500 ms CPU over 10 s wall = 5%
      expect(second.cpuShare, closeTo(0.05, 1e-9));
      expect(second.dPssKb, 10 * 1024);
      expect(second.line, contains('cpu=5.0%'));
      expect(second.line, contains('wall=10.0s'));
      expect(second.line, contains('pss=110MB'));
    });

    test('delta samples keep the frames and image cache of the new sample', () {
      final second = ResourceSample(
        at: DateTime(2026, 12, 4, 10, 0, 10),
        label: 'tick',
        cpuMs: 1500,
        pssKb: 110 * 1024,
        imageBytes: 2 * 1024 * 1024,
        frames: 20,
        frameMs: 4.5,
      ).withDeltaFrom(ResourceSample(at: DateTime(2026, 12, 4, 10), label: 'foreground', cpuMs: 1000));

      expect(second.frames, 20);
      expect(second.frameMs, 4.5);
      expect(second.imageBytes, 2 * 1024 * 1024);
      expect(second.line, contains('frames=20'));
      expect(second.line, contains('fps=2'));
      expect(second.line, contains('frame=4.5ms'));
      expect(second.line, contains('img=2.0MB'));
    });

    test('the first sample labels cumulative CPU and does not invent an fps', () {
      final first = ResourceSample(
        at: DateTime(2026, 12, 4),
        label: 'foreground',
        cpuMs: 382,
        frames: 2,
        frameMs: 3.2,
      );
      expect(first.line, contains('cpuTotal=382ms'));
      expect(first.line, isNot(contains('cpu=')));
      expect(first.line, contains('frames=2'));
      expect(first.line, contains('frame=3.2ms'));
      expect(first.line, isNot(contains('fps=')));
    });

    test('missing values are omitted rather than shown as zero', () {
      final sample = ResourceSample(at: DateTime(2026, 12, 4), label: 'open');
      expect(sample.line, 'open');
    });

    test('a background sample is marked', () {
      final sample = ResourceSample(
        at: DateTime(2026, 12, 4, 11),
        label: 'background',
        cpuMs: 2000,
        foreground: false,
      ).withDeltaFrom(ResourceSample(at: DateTime(2026, 12, 4, 10, 59), label: 'tick', cpuMs: 1500));
      expect(sample.line, contains('bg'));
    });
  });

  group('ResourceProbe', () {
    test('records one sample per trigger, capped by maxSamples', () async {
      var calls = 0;
      final probe = ResourceProbe(
        read: () async {
          calls++;
          return raw(cpuMs: calls * 100, pssKb: 50 * 1024);
        },
        maxSamples: 3,
      );
      for (var i = 0; i < 5; i++) {
        await probe.sample('tick');
      }
      expect(calls, 5);
      expect(probe.samples, hasLength(3), reason: 'the ledger keeps the newest samples');
      expect(probe.text().split('\n'), hasLength(3));
      probe.dispose();
    });

    test('a failing read still records the wall clock, without inventing numbers', () async {
      final probe = ResourceProbe(read: () async => null);
      await probe.sample('boot');
      expect(probe.samples, hasLength(1));
      expect(probe.samples.single.cpuMs, isNull);
      expect(probe.samples.single.line, contains('boot'));
      probe.dispose();
    });

    test('formatResourceSamples joins the ledger', () {
      final one = ResourceSample(at: DateTime(2026, 12, 4), label: 'boot', cpuMs: 10);
      final two = ResourceSample(at: DateTime(2026, 12, 4), label: 'open', cpuMs: 20);
      expect(formatResourceSamples([one, two]).split('\n'), hasLength(2));
      expect(formatResourceSamples(const []), isEmpty);
    });
  });
}
