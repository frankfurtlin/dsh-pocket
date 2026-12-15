// 订阅源配置解析：内置列表、默认 feeds、自定义与 topics 都能读回。

import 'package:dsh_app/digest/digest_api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DigestSources.parse reads the server shape', () {
    final cfg = DigestSources.parse({
      'disabled': ['AI HOT'],
      'feeds': [
        {'name': 'My Feed', 'url': 'https://example.com/rss', 'topic': 'AI 工程'},
      ],
      'defaultFeeds': [
        {'name': 'TechCrunch · AI', 'url': 'https://example.com/tc', 'topic': 'AI 工程'},
      ],
      'builtin': ['AI HOT', '知乎日报'],
      'topics': [
        {'id': 'ai-eng', 'label': 'AI 工程'},
        {'id': 'society', 'label': '社会与热点'},
      ],
    });
    expect(cfg.disabled, {'AI HOT'});
    expect(cfg.feeds.single.name, 'My Feed');
    expect(cfg.defaultFeeds.single.topic, 'AI 工程');
    expect(cfg.builtin, ['AI HOT', '知乎日报']);
    expect(cfg.topics, ['AI 工程', '社会与热点']);
  });

  test('bad fields are ignored instead of throwing', () {
    final cfg = DigestSources.parse({'disabled': 'x', 'feeds': [1, {'name': 'no-url'}], 'topics': [3]});
    expect(cfg.disabled, isEmpty);
    expect(cfg.feeds, isEmpty);
    expect(cfg.topics, isEmpty);
  });
}
