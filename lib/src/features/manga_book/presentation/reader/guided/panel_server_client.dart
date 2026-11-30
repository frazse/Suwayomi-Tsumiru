// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'panel_detector.dart';

/// Normalizes a user-entered panel server URL (trimming whitespace and
/// trailing slashes, adding `http://` when omitted). Returns `''` if empty.
String normalizePanelServerUrl(String? raw) {
  final trimmed = (raw ?? '').trim();
  if (trimmed.isEmpty) return '';
  final withScheme =
      trimmed.startsWith('http://') || trimmed.startsWith('https://')
      ? trimmed
      : 'http://$trimmed';
  return withScheme.replaceFirst(RegExp(r'/+$'), '');
}

class PanelServerHealth {
  const PanelServerHealth({
    required this.ok,
    this.model,
    this.device,
    this.loaded = false,
    this.cachedPages = 0,
    this.elapsedMs = 0,
    this.error,
  });

  final bool ok;
  final String? model;
  final String? device;
  final bool loaded;
  final int cachedPages;
  final int elapsedMs;
  final String? error;
}

typedef _ServerCacheKey = ({
  String serverUrl,
  String pageUrl,
  bool rightToLeft,
  bool cropBorders,
});

/// Client for the optional self-hosted Magi v2 panel detection sidecar.
///
/// Caches responses in memory and on disk so revisited or offline chapters keep
/// server-detected panels, deduplicates in-flight requests, and backs off
/// briefly when the server is unreachable so reading falls back cleanly to the
/// local heuristic detector without stalling.
class PanelServerClient {
  PanelServerClient({
    http.Client? httpClient,
    Future<Directory?> Function()? cacheDirProvider,
    DateTime Function()? nowProvider,
  }) : _httpClient = httpClient ?? http.Client(),
       _cacheDirProvider = cacheDirProvider ?? _defaultCacheDir,
       _now = nowProvider ?? DateTime.now;

  static final PanelServerClient instance = PanelServerClient();

  static const int _kMaxMemoryEntries = 128;
  static const Duration _kFailureBackoff = Duration(seconds: 20);
  static const int _kTimeoutBackoffThreshold = 2;

  final http.Client _httpClient;
  final Future<Directory?> Function() _cacheDirProvider;
  final DateTime Function() _now;

  final LinkedHashMap<_ServerCacheKey, List<PanelRect>> _memoryCache =
      LinkedHashMap<_ServerCacheKey, List<PanelRect>>();
  final Map<_ServerCacheKey, Future<List<PanelRect>?>> _inFlight = {};
  final Set<_ServerCacheKey> _prefetchedKeys = {};

  String _lastServerUrl = '';
  DateTime? _lastFailureAt;
  int _consecutiveTimeouts = 0;

  static Future<Directory?> _defaultCacheDir() async {
    if (kIsWeb) return null;
    try {
      final tmp = await getTemporaryDirectory();
      final dir = Directory('${tmp.path}/tsumiru_panel_server_cache');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    } catch (_) {
      return null;
    }
  }

  bool _isBackedOff(String normalizedServerUrl) {
    if (_lastServerUrl != normalizedServerUrl) {
      _lastServerUrl = normalizedServerUrl;
      _lastFailureAt = null;
      _consecutiveTimeouts = 0;
      return false;
    }
    final failedAt = _lastFailureAt;
    if (failedAt == null) return false;
    return _now().difference(failedAt) < _kFailureBackoff;
  }

  void resetBackoff() {
    _lastFailureAt = null;
    _consecutiveTimeouts = 0;
  }

  void clearMemoryCache() {
    _memoryCache.clear();
    _prefetchedKeys.clear();
    _lastFailureAt = null;
    _consecutiveTimeouts = 0;
  }

  /// Synchronously returns panels from memory cache if available.
  List<PanelRect>? peekMemoryCache({
    required String serverUrl,
    required String pageUrl,
    bool rightToLeft = true,
    bool cropBorders = false,
  }) {
    final base = normalizePanelServerUrl(serverUrl);
    if (base.isEmpty || pageUrl.isEmpty) return null;
    final key = (
      serverUrl: base,
      pageUrl: pageUrl,
      rightToLeft: rightToLeft,
      cropBorders: cropBorders,
    );
    final cached = _memoryCache.remove(key);
    if (cached != null) {
      _memoryCache[key] = cached;
    }
    return cached;
  }

  /// Checks `GET /health` on the configured panel server.
  Future<PanelServerHealth> checkHealth(
    String serverUrl, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final base = normalizePanelServerUrl(serverUrl);
    if (base.isEmpty) {
      return const PanelServerHealth(ok: false, error: 'URL is empty');
    }
    final sw = Stopwatch()..start();
    try {
      final resp = await _httpClient
          .get(Uri.parse('$base/health'))
          .timeout(timeout);
      sw.stop();
      if (resp.statusCode != 200) {
        return PanelServerHealth(
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          error: 'HTTP ${resp.statusCode}',
        );
      }
      final body = jsonDecode(resp.body);
      if (body is! Map<String, dynamic>) {
        return PanelServerHealth(
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          error: 'Invalid JSON response',
        );
      }
      resetBackoff();
      return PanelServerHealth(
        ok: body['status'] == 'ok',
        model: body['model'] as String?,
        device: body['device'] as String?,
        loaded: body['loaded'] == true,
        cachedPages: (body['cached_pages'] as num?)?.toInt() ?? 0,
        elapsedMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      sw.stop();
      return PanelServerHealth(
        ok: false,
        elapsedMs: sw.elapsedMilliseconds,
        error: e.toString(),
      );
    }
  }

  /// Fetches panels for [pageUrl] from cache or the sidecar server.
  ///
  /// Returns `null` if the server is disabled, unreachable, timed out, or
  /// returns an invalid payload (allowing the caller to keep/use local panels).
  Future<List<PanelRect>?> fetchPanels({
    required String serverUrl,
    required String pageUrl,
    String? localFilePath,
    Future<String?> Function()? localFilePathProvider,
    bool rightToLeft = true,
    bool cropBorders = false,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final base = normalizePanelServerUrl(serverUrl);
    if (base.isEmpty || pageUrl.isEmpty) return null;

    final key = (
      serverUrl: base,
      pageUrl: pageUrl,
      rightToLeft: rightToLeft,
      cropBorders: cropBorders,
    );

    final mem = _memoryCache.remove(key);
    if (mem != null) {
      _memoryCache[key] = mem;
      return mem;
    }

    final disk = await _readDiskCache(key);
    if (disk != null) {
      _putMemoryCache(key, disk);
      return disk;
    }

    if (_isBackedOff(base)) {
      debugPrint('[PanelServer] Backed off, skipping ${key.pageUrl}');
      return null;
    }

    final existing = _inFlight[key];
    if (existing != null) return existing;

    final future = _fetchFromNetwork(
      key: key,
      localFilePath: localFilePath,
      localFilePathProvider: localFilePathProvider,
      timeout: timeout,
    );
    _inFlight[key] = future;
    try {
      final panels = await future;
      if (panels != null && panels.isNotEmpty) {
        _putMemoryCache(key, panels);
        unawaited(_writeDiskCache(key, panels));
      }
      return panels;
    } finally {
      _inFlight.remove(key);
    }
  }

  /// Queues upcoming [pageUrls] for background panel detection on the sidecar.
  Future<void> prefetchPages({
    required String serverUrl,
    required List<String> pageUrls,
    bool rightToLeft = true,
    bool cropBorders = false,
  }) async {
    final base = normalizePanelServerUrl(serverUrl);
    if (base.isEmpty || pageUrls.isEmpty || _isBackedOff(base)) return;

    final toQueue = <String>[];
    for (final url in pageUrls) {
      if (url.isEmpty || url.startsWith('file:')) continue;
      final key = (
        serverUrl: base,
        pageUrl: url,
        rightToLeft: rightToLeft,
        cropBorders: cropBorders,
      );
      if (_memoryCache.containsKey(key) || _prefetchedKeys.contains(key)) {
        continue;
      }
      _prefetchedKeys.add(key);
      toQueue.add(url);
    }
    if (toQueue.isEmpty) return;
    if (_prefetchedKeys.length > 512) {
      _prefetchedKeys.clear();
    }

    try {
      await _httpClient
          .post(
            Uri.parse('$base/api/v1/panels/prefetch'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'page_urls': toQueue,
              'rtl': rightToLeft,
              'crop_borders': cropBorders,
            }),
          )
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // Prefetch is strictly best-effort.
    }
  }

  Future<String?> _resolveLocalFilePath(
    String pageUrl,
    String? localFilePath,
    Future<String?> Function()? localFilePathProvider,
  ) async {
    if (localFilePath != null && localFilePath.isNotEmpty) {
      return localFilePath;
    }
    if (localFilePathProvider != null) {
      try {
        final resolved = await localFilePathProvider();
        if (resolved != null && resolved.isNotEmpty) return resolved;
      } catch (_) {}
    }
    if (pageUrl.startsWith('file:')) {
      try {
        final uriPath = Uri.parse(pageUrl).toFilePath();
        if (uriPath.isNotEmpty) return uriPath;
      } catch (_) {}
    }
    return null;
  }

  void _recordTimeout(String serverUrl, String pageUrl, Duration timeout) {
    if (_lastServerUrl != serverUrl) {
      _lastServerUrl = serverUrl;
      _consecutiveTimeouts = 0;
    }
    _consecutiveTimeouts++;
    debugPrint(
      '[PanelServer] Timeout #$_consecutiveTimeouts '
      '(${timeout.inSeconds}s) for $pageUrl',
    );
    if (_consecutiveTimeouts >= _kTimeoutBackoffThreshold) {
      _lastFailureAt = _now();
    }
  }

  void _recordConnectionError(String serverUrl, String pageUrl, Object error) {
    _lastServerUrl = serverUrl;
    _lastFailureAt = _now();
    debugPrint('[PanelServer] Error for $pageUrl: $error');
  }

  Future<List<PanelRect>?> _fetchFromNetwork({
    required _ServerCacheKey key,
    required String? localFilePath,
    required Future<String?> Function()? localFilePathProvider,
    required Duration timeout,
  }) async {
    // Downloaded offline pages (`file://`) cannot be fetched by the sidecar
    // from Suwayomi; upload the local bytes directly.
    if (!kIsWeb && key.pageUrl.startsWith('file:')) {
      final path = await _resolveLocalFilePath(
        key.pageUrl,
        localFilePath,
        localFilePathProvider,
      );
      if (path != null) {
        return _uploadLocalImage(
          key: key,
          localFilePath: path,
          timeout: timeout,
        );
      }
      return null;
    }

    try {
      final uri = Uri.parse('${key.serverUrl}/api/v1/panels').replace(
        queryParameters: {
          'page_url': key.pageUrl,
          'rtl': key.rightToLeft.toString(),
          'crop_borders': key.cropBorders.toString(),
        },
      );
      final resp = await _httpClient.get(uri).timeout(timeout);
      _consecutiveTimeouts = 0;
      if (resp.statusCode == 200) {
        _lastFailureAt = null;
        return _parsePanelsResponse(resp.body);
      }

      debugPrint(
        '[PanelServer] HTTP ${resp.statusCode} for ${key.pageUrl}',
      );

      // If sidecar couldn't reach Suwayomi directly (502/500/404), fall back
      // to uploading the already-downloaded local image file.
      if ((resp.statusCode == 502 ||
              resp.statusCode == 500 ||
              resp.statusCode == 404) &&
          !kIsWeb) {
        final path = await _resolveLocalFilePath(
          key.pageUrl,
          localFilePath,
          localFilePathProvider,
        );
        if (path != null) {
          return await _uploadLocalImage(
            key: key,
            localFilePath: path,
            timeout: timeout,
          );
        }
      }
      return null;
    } on TimeoutException {
      _recordTimeout(key.serverUrl, key.pageUrl, timeout);
      return null;
    } catch (e) {
      _recordConnectionError(key.serverUrl, key.pageUrl, e);
      return null;
    }
  }

  Future<List<PanelRect>?> _uploadLocalImage({
    required _ServerCacheKey key,
    required String localFilePath,
    required Duration timeout,
  }) async {
    try {
      final file = File(localFilePath);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      final uri = Uri.parse('${key.serverUrl}/api/v1/panels/image').replace(
        queryParameters: {
          'rtl': key.rightToLeft.toString(),
          'crop_borders': key.cropBorders.toString(),
          'cache_key': key.pageUrl,
        },
      );
      final resp = await _httpClient
          .post(
            uri,
            headers: const {'Content-Type': 'application/octet-stream'},
            body: bytes,
          )
          .timeout(timeout);
      _consecutiveTimeouts = 0;
      if (resp.statusCode == 200) {
        _lastFailureAt = null;
        return _parsePanelsResponse(resp.body);
      }
      debugPrint(
        '[PanelServer] Upload HTTP ${resp.statusCode} for ${key.pageUrl}',
      );
      return null;
    } on TimeoutException {
      _recordTimeout(key.serverUrl, key.pageUrl, timeout);
      return null;
    } catch (e) {
      _recordConnectionError(key.serverUrl, key.pageUrl, e);
      return null;
    }
  }

  List<PanelRect>? _parsePanelsResponse(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      final list = decoded['panels'];
      if (list is! List || list.isEmpty) return null;
      final panels = <PanelRect>[];
      for (final item in list) {
        if (item is! Map) continue;
        final l = (item['left'] as num?)?.toDouble();
        final t = (item['top'] as num?)?.toDouble();
        final r = (item['right'] as num?)?.toDouble();
        final b = (item['bottom'] as num?)?.toDouble();
        if (l == null || t == null || r == null || b == null) continue;
        final left = l.clamp(0.0, 1.0);
        final top = t.clamp(0.0, 1.0);
        final right = r.clamp(0.0, 1.0);
        final bottom = b.clamp(0.0, 1.0);
        if (right > left && bottom > top) {
          panels.add(
            PanelRect(left: left, top: top, right: right, bottom: bottom),
          );
        }
      }
      return panels.isEmpty ? null : panels;
    } catch (_) {
      return null;
    }
  }

  void _putMemoryCache(_ServerCacheKey key, List<PanelRect> panels) {
    _memoryCache.remove(key);
    if (_memoryCache.length >= _kMaxMemoryEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
    _memoryCache[key] = panels;
  }

  String _diskCacheFileName(_ServerCacheKey key) {
    // Stable FNV-1a 64-bit hash so filenames are short, safe, and deterministic.
    final raw =
        '${key.serverUrl}|${key.pageUrl}|${key.rightToLeft ? 1 : 0}|${key.cropBorders ? 1 : 0}';
    var hash = 0xcbf29ce484222325;
    for (final unit in utf8.encode(raw)) {
      hash ^= unit;
      hash = (hash * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return 'p_${hash.toRadixString(16)}.json';
  }

  Future<List<PanelRect>?> _readDiskCache(_ServerCacheKey key) async {
    try {
      final dir = await _cacheDirProvider();
      if (dir == null) return null;
      final file = File('${dir.path}/${_diskCacheFileName(key)}');
      if (!await file.exists()) return null;
      final text = await file.readAsString();
      return _parsePanelsResponse(text);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeDiskCache(
    _ServerCacheKey key,
    List<PanelRect> panels,
  ) async {
    try {
      final dir = await _cacheDirProvider();
      if (dir == null) return;
      final file = File('${dir.path}/${_diskCacheFileName(key)}');
      final payload = jsonEncode({
        'panels': [for (final p in panels) p.toMap()],
      });
      await file.writeAsString(payload, flush: false);
    } catch (_) {
      // Disk cache is best-effort.
    }
  }
}
