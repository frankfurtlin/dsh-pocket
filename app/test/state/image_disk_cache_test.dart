// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

// 外链图片磁盘缓存：命中、写回、上限淘汰、坏文件当作未命中。
// 只碰临时目录，不发网络请求。

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_app/ui/chat/render/image_disk_cache.dart';

Directory tempDir() {
  final dir = Directory.systemTemp.createTempSync('image-disk-cache-test');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

Uint8List bytesOf(int size) => Uint8List.fromList(List<int>.generate(size, (i) => i % 251));

void main() {
  group('ImageDiskCache', () {
    test('writes one image and reads it back', () async {
      final dir = tempDir();
      final cache = ImageDiskCache(directory: () async => dir);
      expect(await cache.read('https://example.com/a.png'), isNull);
      await cache.write('https://example.com/a.png', bytesOf(1024));
      final read = await cache.read('https://example.com/a.png');
      expect(read, isNotNull);
      expect(read!.length, 1024);
      // Distinct URLs are distinct files.
      expect(await cache.read('https://example.com/b.png'), isNull);
    });

    test('the same URL maps to one file, and the file name is not the URL', () async {
      final dir = tempDir();
      final cache = ImageDiskCache(directory: () async => dir);
      await cache.write('https://example.com/x/y.png?token=1', bytesOf(16));
      final files = Directory('${dir.path}/image_cache').listSync().whereType<File>().toList();
      expect(files, hasLength(1));
      expect(files.single.path, isNot(contains('token')));
      expect(ImageDiskCache.keyOf('https://example.com/x/y.png?token=1'), hasLength(64));
    });

    test('a newer write for the same URL replaces the bytes', () async {
      final dir = tempDir();
      final cache = ImageDiskCache(directory: () async => dir);
      await cache.write('https://example.com/a.png', bytesOf(100));
      await cache.write('https://example.com/a.png', bytesOf(200));
      expect((await cache.read('https://example.com/a.png'))!.length, 200);
      final files = Directory('${dir.path}/image_cache').listSync().whereType<File>().toList();
      expect(files, hasLength(1), reason: 'no duplicate file per URL');
    });

    test('prunes down to maxFiles, keeping the most recent', () async {
      final dir = tempDir();
      final cache = ImageDiskCache(directory: () async => dir, maxFiles: 2);
      for (final name in ['a', 'b', 'c']) {
        await cache.write('https://example.com/$name.png', bytesOf(64));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final files = Directory('${dir.path}/image_cache').listSync().whereType<File>().toList();
      expect(files, hasLength(2));
      expect(await cache.read('https://example.com/a.png'), isNull, reason: 'oldest evicted');
      expect(await cache.read('https://example.com/c.png'), isNotNull);
    });

    test('prunes down to maxBytes', () async {
      final dir = tempDir();
      final cache = ImageDiskCache(directory: () async => dir, maxBytes: 3000, maxFiles: 100);
      for (final name in ['a', 'b', 'c', 'd']) {
        await cache.write('https://example.com/$name.png', bytesOf(1000));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final files = Directory('${dir.path}/image_cache').listSync().whereType<File>().toList();
      expect(files.length, lessThanOrEqualTo(3));
      expect(await cache.read('https://example.com/d.png'), isNotNull);
    });

    test('a corrupt or unreadable entry behaves like a miss', () async {
      final dir = tempDir();
      final cache = ImageDiskCache(directory: () async => dir);
      final cacheDir = Directory('${dir.path}/image_cache')..createSync(recursive: true);
      File('${cacheDir.path}/${ImageDiskCache.keyOf('https://example.com/a.png')}').writeAsBytesSync([]);
      expect(await cache.read('https://example.com/a.png'), isNull);
    });

    test('clear removes the whole cache directory', () async {
      final dir = tempDir();
      final cache = ImageDiskCache(directory: () async => dir);
      await cache.write('https://example.com/a.png', bytesOf(32));
      await cache.clear();
      expect(Directory('${dir.path}/image_cache').existsSync(), isFalse);
      // A later read recreates the directory but finds nothing.
      expect(await cache.read('https://example.com/a.png'), isNull);
    });
  });
}
