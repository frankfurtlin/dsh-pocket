import 'package:dsh_app/diagnostics/diagnostics_ai.dart';
import 'package:dsh_app/diagnostics/diagnostics_bundle.dart';
import 'package:dsh_app/diagnostics/diagnostics_channel.dart';
import 'package:dsh_app/diagnostics/system_ime_evidence.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/state/app_info.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final at = DateTime(2027, 1, 1, 8, 15, 27);

  DiagnosticsSnapshot snapshot({SystemImeEvidence? systemIme}) => DiagnosticsSnapshot(
    at: at,
    settings: const AppSettings(),
    native: const NativeDiagnostics(
      app: {'versionName': '2.0.5', 'versionCode': 99},
      device: {'manufacturer': 'Test', 'brand': 'Test', 'model': 'Phone', 'android': '15', 'sdkInt': 35},
      manifest: {'dshVersion': '0.4.0'},
    ),
    connection: const {'kind': 'web', 'state': 'connected'},
    performance: const {'deviceFps': 120},
    systemIme: systemIme,
  );

  test('一键诊断提示词带上手动报告、性能与资源账本，并脱敏', () {
    final evidence = SystemImeEvidence.fromNative(
      {
        'ok': true,
        'code': 'noEvents',
        'capturedAt': at.millisecondsSinceEpoch,
        'source': 'privilegedIme',
        'events': <Object?>[],
      },
      now: at,
    );
    final text = diagnosticsAiPrompt(
      snapshot: snapshot(systemIme: evidence),
      intro: '帮我分析这份诊断数据',
      performance: 'boot 43ms\nopen 221ms records=314',
      resources: 'open cpu=20.4% wall=3.0s pss=437MB token=sk-secret1234567890',
    );

    expect(text, startsWith('帮我分析这份诊断数据'));
    expect(text, contains('# DSH Pocket 诊断'));
    expect(text, contains(AppInfo.version));
    expect(text, contains('Test · Phone'));
    expect(text, contains('state：connected'));
    expect(text, contains('System IME evidence'));
    expect(text, contains('## 本次启动性能账本'));
    expect(text, contains('open 221ms records=314'));
    expect(text, contains('## 本次资源账本'));
    expect(text, contains('cpu=20.4% wall=3.0s'));
    expect(text, contains('token=•••'));
    expect(text, isNot(contains('sk-secret1234567890')));
  });

  test('提示词超长时截断并说明，仍不超过上限', () {
    final text = diagnosticsAiPrompt(
      snapshot: snapshot(),
      intro: '分析一下',
      performance: List.filled(200, 'boot 43ms').join('\n'),
      maxChars: 260,
    );
    expect(text.length, lessThanOrEqualTo(260));
    expect(text, contains('已截断'));
  });
}
