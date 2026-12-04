// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

/// Markdown 里外链图片的**磁盘**缓存。
///
/// 为什么要有：Flutter 的 `ImageCache` 只在内存里（约 100 MB / 1000 张），
/// 进程一重启就空，于是每次进会话、每次翻历史都要把同一张外链图重新下一次。
/// 这里把成功下载过的字节落到 `<support>/image_cache/`，下次直接解码本地文件。
///
/// 只缓存 `http(s)` 外链图：工作区/引擎图片走带鉴权的 reader，不能混进来。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// 一张图片的磁盘缓存：按 URL 的 sha256 命名，按字节与条数上限淘汰。
class ImageDiskCache {
  ImageDiskCache({
    required Future<Directory> Function() directory,
    this.maxBytes = 96 * 1024 * 1024,
    this.maxFiles = 600,
  }) : _directory = directory;

  final Future<Directory> Function() _directory;

  /// 整个缓存目录的上限；超了按最久没用的删。
  final int maxBytes;
  final int maxFiles;

  Directory? _dir;

  Future<Directory> _dirOf() async {
    final cached = _dir;
    if (cached != null) return cached;
    final base = await _directory();
    final dir = Directory('${base.path}/image_cache');
    await dir.create(recursive: true);
    return _dir = dir;
  }

  static String keyOf(String url) => sha256.convert(utf8.encode(url)).toString();

  File _fileOf(Directory dir, String url) => File('${dir.path}/${keyOf(url)}');

  /// 命中的字节；没有就是 null（读失败也当没有）。
  Future<Uint8List?> read(String url) async {
    try {
      final file = _fileOf(await _dirOf(), url);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        // 上次写到一半（空文件）不算命中，顺手清掉。
        unawaited(file.delete().catchError((_) => file));
        return null;
      }
      // 让最近使用时间往前走（淘汰按它排序）；文件可能刚好被 prune 删掉，
      // 那不算错误，也不该变成未捕获的异步异常。
      unawaited(() async {
        try {
          await file.setLastModified(DateTime.now());
        } on Object {
          // 已被淘汰：下次再下载即可。
        }
      }());
      return bytes;
    } on Object {
      return null;
    }
  }

  /// 落盘；失败静默（缓存永远不是正确性的前提）。
  Future<void> write(String url, Uint8List bytes) async {
    if (bytes.isEmpty) return;
    try {
      final file = _fileOf(await _dirOf(), url);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
      await prune();
    } on Object {
      // 忽略：无存储、无权限都只是这一张没缓存上。
    }
  }

  /// 删掉超出上限的最旧文件；同时顺手清理上次写到一半的 `.tmp`。
  Future<void> prune() async {
    try {
      final dir = await _dirOf();
      final entries = <({File file, DateTime at, int size})>[];
      await for (final entry in dir.list()) {
        if (entry is! File) continue;
        if (entry.path.endsWith('.tmp')) {
          unawaited(entry.delete().catchError((_) => entry));
          continue;
        }
        try {
          final stat = await entry.stat();
          entries.add((file: entry, at: stat.modified, size: stat.size));
        } on Object {
          continue;
        }
      }
      entries.sort((a, b) => b.at.compareTo(a.at));
      var bytes = 0;
      for (var index = 0; index < entries.length; index++) {
        bytes += entries[index].size;
        if (index < maxFiles && bytes <= maxBytes) continue;
        unawaited(entries[index].file.delete().catchError((_) => entries[index].file));
      }
    } on Object {
      // 同上。
    }
  }

  Future<void> clear() async {
    try {
      final dir = await _dirOf();
      if (await dir.exists()) await dir.delete(recursive: true);
      _dir = null;
    } on Object {
      // 同上。
    }
  }
}

/// 缓存目录默认在应用支持目录下；测试里覆盖这个 provider 用临时目录。
final imageDiskCacheProvider = Provider<ImageDiskCache>(
  (ref) => ImageDiskCache(directory: getApplicationSupportDirectory),
);

/// 外链图片的内存 + 磁盘两级缓存。
///
/// 命中磁盘时一次网络请求都不发；没命中才下载并写回。解码仍然交给调用方
/// （`inlineImageProvider` 会先用 `ResizeImage` 限定尺寸）。
@immutable
class DiskCachedNetworkImage extends ImageProvider<DiskCachedNetworkImage> {
  const DiskCachedNetworkImage(
    this.url, {
    required this.cache,
    this.timeout = const Duration(seconds: 20),
    this.maxBytes = 20 * 1024 * 1024,
  });

  final String url;
  final ImageDiskCache cache;
  final Duration timeout;

  /// 单张上限：比它大的图不进磁盘缓存（仍然照常下载显示）。
  final int maxBytes;

  @override
  Future<DiskCachedNetworkImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<DiskCachedNetworkImage>(this);

  @override
  ImageStreamCompleter loadImage(DiskCachedNetworkImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: _load(key, decode),
        scale: 1.0,
        debugLabel: key.url,
        informationCollector: () => [DiagnosticsProperty<String>('Image provider', 'DiskCachedNetworkImage($url)')],
      );

  Future<ui.Codec> _load(DiskCachedNetworkImage key, ImageDecoderCallback decode) async {
    final cached = await cache.read(key.url);
    if (cached != null) {
      return decode(await ui.ImmutableBuffer.fromUint8List(cached));
    }
    final bytes = await _download(key.url, timeout: timeout);
    if (bytes.isEmpty) {
      throw NetworkImageLoadException(statusCode: 200, uri: Uri.parse(key.url));
    }
    if (bytes.length <= maxBytes) unawaited(cache.write(key.url, bytes));
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
  }

  static Future<Uint8List> _download(String url, {required Duration timeout}) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(Uri.parse(url)).timeout(timeout);
      request.headers.set(HttpHeaders.acceptHeader, 'image/*');
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw NetworkImageLoadException(statusCode: response.statusCode, uri: Uri.parse(url));
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        builder.add(chunk);
      }
      return builder.takeBytes();
    } finally {
      client.close(force: true);
    }
  }

  @override
  bool operator ==(Object other) =>
      other is DiskCachedNetworkImage && other.url == url && identical(other.cache, cache);

  @override
  int get hashCode => Object.hash(url, identityHashCode(cache));

  @override
  String toString() => 'DiskCachedNetworkImage("$url")';
}
