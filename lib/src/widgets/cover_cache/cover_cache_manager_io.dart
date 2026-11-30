// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io' as io;

import 'package:file/file.dart' hide FileSystem;
import 'package:file/local.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../utils/avif/avif_file_io.dart';

export '../../utils/avif/avif_header.dart' show isAvifHeader;

const _transcoderChannel = MethodChannel('tsumiru/image_transcoder');
final _inFlightFileTranscodes = <String, Future<bool>>{};
final _failedFileTranscodes = <String, io.FileStat>{};

Future<bool> _transcodeAvif(io.File file) async {
  final path = file.path;
  io.FileStat stat;
  try {
    if (!await file.exists()) return true;
    stat = await file.stat();
  } catch (_) {
    return true;
  }
  final failed = _failedFileTranscodes[path];
  if (failed != null && sameFileStat(failed, stat)) {
    return false;
  }
  try {
    if (!io.Platform.isAndroid) {
      if (await transcodeAvifFileToPng(file)) {
        _failedFileTranscodes.remove(path);
        return true;
      } else {
        _failedFileTranscodes[path] = stat;
        return false;
      }
    }
    if (!await isAvifFile(file)) {
      _failedFileTranscodes.remove(path);
      return true;
    }
    final converted = await _transcoderChannel.invokeMethod<bool>(
      'transcodeFileToJpeg',
      {'path': path},
    );
    if (converted == true) {
      _failedFileTranscodes.remove(path);
      return true;
    } else {
      _failedFileTranscodes[path] = stat;
      return false;
    }
  } catch (_) {
    _failedFileTranscodes[path] = stat;
    return false;
  }
}

/// Ensures [file] is transcoded out of AVIF on Android/Linux before Flutter
/// hands it to the image decoder. Returns `false` if the file is still an
/// untranscoded AVIF (so Android callers can avoid blocking the main thread on
/// platform `HeifDecoderImpl`).
Future<bool> transcodeAvifFileIfNeeded(io.File file) {
  if (!io.Platform.isAndroid && !io.Platform.isLinux) {
    return Future.value(true);
  }
  return transcodeAvifInFlight(file.path, () => _transcodeAvif(file));
}

@visibleForTesting
Future<bool> transcodeAvifInFlight(
  String path,
  Future<bool> Function() transcode,
) {
  return _inFlightFileTranscodes[path] ??= transcode().whenComplete(() {
    _inFlightFileTranscodes.remove(path);
  });
}

Future<FileInfo> _transcodeAvifInfo(
  FileInfo info, {
  bool rejectUntranscodedOnAndroid = false,
}) async {
  final ok = await transcodeAvifFileIfNeeded(io.File(info.file.path));
  if (!ok && rejectUntranscodedOnAndroid && io.Platform.isAndroid) {
    throw StateError('Failed to transcode AVIF image: ${info.file.path}');
  }
  return info;
}

CacheManager createServerPageCacheManager() {
  if (!io.Platform.isLinux && !io.Platform.isAndroid) {
    return DefaultCacheManager();
  }
  final manager = _serverPageCacheManager;
  if (manager != null) return manager;
  final config = Config(
    DefaultCacheManager.key,
    fileService: RetryingHttpFileService(),
  );
  return _serverPageCacheManager = _ServerPageCacheManager(config);
}

CacheManager? _serverPageCacheManager;

/// Retries transient 5xx responses and connection failures on reader page
/// fetches (e.g. concurrent `/page/0` hits on chapter open) before surfacing
/// an error. Client errors (4xx) are returned immediately without retrying.
@visibleForTesting
class RetryingHttpFileService extends FileService {
  RetryingHttpFileService({
    FileService? inner,
    this.retryDelays = const [
      Duration(milliseconds: 350),
      Duration(milliseconds: 850),
    ],
  }) : _inner = inner ?? HttpFileService();

  final FileService _inner;
  final List<Duration> retryDelays;

  @override
  int get concurrentFetches => _inner.concurrentFetches;

  @override
  set concurrentFetches(int value) => _inner.concurrentFetches = value;

  static bool _isRetryableStatus(int statusCode) =>
      statusCode >= 500 && statusCode <= 599;

  static bool _isRetryableError(Object error) =>
      error is io.SocketException ||
      error is io.HttpException ||
      error is TimeoutException ||
      error is http.ClientException ||
      error is io.HandshakeException;

  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async {
    for (var attempt = 0; ; attempt++) {
      try {
        final response = await _inner.get(url, headers: headers);
        if (!_isRetryableStatus(response.statusCode) ||
            attempt >= retryDelays.length) {
          return response;
        }
        try {
          await response.content
              .drain<void>()
              .timeout(const Duration(seconds: 2));
        } catch (_) {}
      } catch (error) {
        if (attempt >= retryDelays.length || !_isRetryableError(error)) {
          rethrow;
        }
      }
      await Future<void>.delayed(retryDelays[attempt]);
    }
  }
}

mixin _AvifTranscodingCacheManager on CacheManager {
  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    final info = await super.getFileFromCache(
      key,
      ignoreMemCache: ignoreMemCache,
    );
    return info == null ? null : await _transcodeAvifInfo(info);
  }

  @override
  Future<FileInfo> downloadFile(
    String url, {
    String? key,
    Map<String, String>? authHeaders,
    bool force = false,
  }) async {
    final info = await super.downloadFile(
      url,
      key: key,
      authHeaders: authHeaders,
      force: force,
    );
    return _transcodeAvifInfo(info);
  }

  @override
  Future<File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async {
    final file = await super.getSingleFile(url, key: key, headers: headers);
    await transcodeAvifFileIfNeeded(io.File(file.path));
    return file;
  }

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    await for (final response in super.getFileStream(
      url,
      key: key,
      headers: headers,
      withProgress: withProgress,
    )) {
      yield response is FileInfo
          ? await _transcodeAvifInfo(
              response,
              rejectUntranscodedOnAndroid: true,
            )
          : response;
    }
  }
}

CacheManager createCoverCacheManager({String? serverOrigin}) =>
    _CoverCacheManager(
      Config(
        'tsumiruCovers',
        stalePeriod: const Duration(days: 90),
        maxNrOfCacheObjects: 5000,
        fileSystem: _AppSupportFileSystem('tsumiruCovers'),
      ),
    );

class _CoverCacheManager extends CacheManager
    with _AvifTranscodingCacheManager {
  _CoverCacheManager(super.config);

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    final cached = await getFileFromCache(key ?? url);
    if (cached != null) {
      yield await _transcodeAvifInfo(
        cached,
        rejectUntranscodedOnAndroid: true,
      );
      return;
    }
    yield* super.getFileStream(
      url,
      key: key,
      headers: headers,
      withProgress: withProgress,
    );
  }
}

class _ServerPageCacheManager extends CacheManager
    with _AvifTranscodingCacheManager {
  _ServerPageCacheManager(super.config);
}

/// Package IOFileSystem layout rooted in durable application-support.
class _AppSupportFileSystem implements FileSystem {
  _AppSupportFileSystem(this._cacheKey)
    : _fileDir = _createDirectory(_cacheKey);

  final Future<Directory> _fileDir;
  final String _cacheKey;

  static Future<Directory> _createDirectory(String key) async {
    final baseDir = await getApplicationSupportDirectory();
    final directory = const LocalFileSystem().directory(
      p.join(baseDir.path, key),
    );
    await directory.create(recursive: true);
    return directory;
  }

  @override
  Future<File> createFile(String name) async {
    final directory = await _fileDir;
    if (!(await directory.exists())) {
      await _createDirectory(_cacheKey);
    }
    return directory.childFile(name);
  }
}
