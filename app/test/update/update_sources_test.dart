// 哪些清单源必须验签：只有官方发布源（<updateDownloadOrigin>/update.json）。
// 自定义 feed / 内测通道是构建者自己的来源，有签名才验；GitHub API 另一套格式。

import 'package:dsh_app/update/release.dart';
import 'package:dsh_app/update/update_config.dart';
import 'package:dsh_app/update/version.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('GitHub releases use the DSH Pocket asset name', () {
    final release = parseGithubRelease({
      'tag_name': 'v1.7.56',
      'assets': [
        {
          'name': 'dsh-pocket-1.7.56-93-arm64.apk',
          'browser_download_url': 'https://example.com/pocket-arm64.apk',
          'size': 123,
        },
        {'name': 'dsh-pocket-1.7.56-x64.apk', 'browser_download_url': 'https://example.com/go-x64.apk', 'size': 456},
      ],
    });
    expect(release.apks[ApkFlavor.arm64]?.name, 'dsh-pocket-1.7.56-93-arm64.apk');
    expect(release.apks[ApkFlavor.x64]?.name, 'dsh-pocket-1.7.56-x64.apk');
    expect(apkAssetName(AppVersion.tryParse('1.7.56')!, ApkFlavor.arm64), 'dsh-pocket-1.7.56-arm64.apk');
  });

  test('a manifest without asset names falls back to the DSH Pocket filename', () {
    final release = parseUpdateManifest({
      'schema': 1,
      'version': '1.7.56+93',
      'tag': 'v1.7.56',
      'assets': {'arm64': <String, Object?>{}},
    });
    expect(release.apkFor(ApkFlavor.arm64)?.name, 'dsh-pocket-1.7.56-arm64.apk');
  });
  test('the official feed requires a signature', () {
    final sources = buildUpdateSources();
    final feed = sources.metadataEndpoints().firstWhere((e) => e.id == 'feed');
    expect(feed.url, UpdateSources.officialFeed);
    expect(feed.requireSignature, isTrue);
    // GitHub API 不在签名范围内。
    final api = sources.metadataEndpoints().firstWhere((e) => e.kind == EndpointKind.githubApi);
    expect(api.requireSignature, isFalse);
  });

  test('a build-time feed override is the builder’s own source', () {
    final sources = buildUpdateSources(feed: 'https://example.com/update.json');
    final feed = sources.metadataEndpoints().firstWhere((e) => e.id == 'feed');
    expect(feed.requireSignature, isFalse);
  });

  test('with no mirror origin there is no feed to ask', () {
    final sources = buildUpdateSources(mirror: '', feed: '');
    expect(sources.feed, isNull);
  });
}
