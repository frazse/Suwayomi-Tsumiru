// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../../../../../utils/avif/avif_file_image_io.dart';
import '../../../../../utils/texture_limit.dart';
import '../../../../../widgets/cover_cache/server_page_cache_manager.dart';
import '../crop/cropped_image_provider.dart';

const MethodChannel _kLocalPageUpscalerChannel = MethodChannel(
  'tsumiru/local_page_upscaler',
);

/// Result of an on-device LiteRT 2x neural page upscale request.
@immutable
class AiUpscaleResult {
  const AiUpscaleResult({
    this.outputPath,
    required this.skipped,
    this.scaleFactor = 2.0,
    this.cached = false,
    this.width,
    this.height,
    this.outputWidth,
    this.outputHeight,
    this.accelerator,
  });

  final String? outputPath;
  final bool skipped;
  final double scaleFactor;
  final bool cached;
  final int? width;
  final int? height;
  final int? outputWidth;
  final int? outputHeight;
  final String? accelerator;

  bool get hasOutput => !skipped && outputPath != null && outputPath!.isNotEmpty;
}

/// Unwrapped disk-source descriptor for an [ImageProvider] passed to
/// `UpscaledPageImage`.
class AiUpscaleSourceDescriptor {
  const AiUpscaleSourceDescriptor({
    this.syncFilePath,
    this.resolveAsyncFilePath,
    this.cropBorders = false,
    this.cropThreshold = 20,
    this.baseScale = 1.0,
  });

  final String? syncFilePath;
  final Future<String?> Function()? resolveAsyncFilePath;
  final bool cropBorders;
  final int cropThreshold;
  final double baseScale;

  bool get canResolve => syncFilePath != null || resolveAsyncFilePath != null;
}

typedef _CacheKey = ({String path, bool cropBorders, int cropThreshold});

/// Bridge to the Android native LiteRT 2x manga super-resolution upscaler
/// (`LocalPageUpscalerManager`) with in-memory LRU caching and request
/// deduplication.
class LocalPageUpscaler {
  LocalPageUpscaler._();

  static const int _kMaxCacheEntries = 64;
  static const int defaultMaxInputLongEdge = 2200;

  static final LinkedHashMap<_CacheKey, AiUpscaleResult> _cache =
      LinkedHashMap<_CacheKey, AiUpscaleResult>();
  static final Map<_CacheKey, Future<AiUpscaleResult?>> _inFlight = {};

  /// Optional test override to enable/disable Android channel invocation in unit tests.
  @visibleForTesting
  static bool? debugIsSupportedOverride;

  static bool get isSupported =>
      debugIsSupportedOverride ?? (!kIsWeb && Platform.isAndroid);

  /// Synchronously returns a previously computed upscale result if still valid.
  static AiUpscaleResult? peekCached(
    String filePath, {
    bool cropBorders = false,
    int cropThreshold = 20,
  }) {
    if (filePath.isEmpty) return null;
    final key = (
      path: filePath,
      cropBorders: cropBorders,
      cropThreshold: cropThreshold,
    );
    final cached = _cache.remove(key);
    if (cached == null) return null;
    if (cached.hasOutput && !File(cached.outputPath!).existsSync()) {
      return null;
    }
    _cache[key] = cached;
    return cached;
  }

  /// Upscales [filePath] via the native LiteRT 2x model, returning a cached
  /// result immediately when available or deduplicating concurrent requests.
  static Future<AiUpscaleResult?> upscalePage(
    String filePath, {
    bool cropBorders = false,
    int cropThreshold = 20,
    bool highPriority = true,
    int maxInputLongEdge = defaultMaxInputLongEdge,
    bool force = false,
  }) async {
    if (!isSupported || filePath.isEmpty) return null;
    final key = (
      path: filePath,
      cropBorders: cropBorders,
      cropThreshold: cropThreshold,
    );
    final cached = peekCached(
      filePath,
      cropBorders: cropBorders,
      cropThreshold: cropThreshold,
    );
    if (cached != null) return cached;

    final pending = _inFlight[key];
    if (pending != null && !highPriority) {
      return pending;
    }

    // For a high-priority request when a low-priority prefetch is already in
    // flight, invoke native anyway so native promotes it ahead of other queued
    // prefetches and shares the worker execution.
    final future = _invokeUpscale(
      filePath: filePath,
      cropBorders: cropBorders,
      cropThreshold: cropThreshold,
      highPriority: highPriority,
      maxInputLongEdge: maxInputLongEdge,
      force: force,
    );
    if (pending == null) {
      _inFlight[key] = future;
    }
    try {
      final result = await future;
      if (result != null) {
        if (_cache.length >= _kMaxCacheEntries) {
          _cache.remove(_cache.keys.first);
        }
        _cache[key] = result;
      }
      return result;
    } finally {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    }
  }

  /// Low-priority background prefetch for upcoming pages (`page + 1`, etc.).
  static Future<AiUpscaleResult?> prefetchPage(
    String filePath, {
    bool cropBorders = false,
    int cropThreshold = 20,
  }) async {
    if (!isSupported || filePath.isEmpty) return null;
    final cached = peekCached(
      filePath,
      cropBorders: cropBorders,
      cropThreshold: cropThreshold,
    );
    if (cached != null) return cached;
    final key = (
      path: filePath,
      cropBorders: cropBorders,
      cropThreshold: cropThreshold,
    );
    if (_inFlight.containsKey(key)) return _inFlight[key];
    return upscalePage(
      filePath,
      cropBorders: cropBorders,
      cropThreshold: cropThreshold,
      highPriority: false,
    );
  }

  /// Builds a Flutter [ImageProvider] for an upscaled output file, preserving
  /// the original logical dimensions via [scale] so layout, double-page splits,
  /// and Guided Mode zoom bounds never shift.
  static ImageProvider buildOutputProvider(
    AiUpscaleResult result, {
    double baseScale = 1.0,
  }) {
    final scale = (baseScale * result.scaleFactor).clamp(0.5, 8.0);
    return TextureLimitedImageProvider(
      FileImage(File(result.outputPath!), scale: scale),
    );
  }

  /// Unwraps decorator [ImageProvider]s (`TextureLimitedImageProvider`,
  /// `ResizeImage`) to locate the cached disk file and border-crop settings.
  static AiUpscaleSourceDescriptor describeImageProvider(
    ImageProvider provider,
  ) {
    ImageProvider current = provider;
    for (var depth = 0; depth < 6; depth++) {
      if (current is TextureLimitedImageProvider) {
        current = current.imageProvider;
      } else if (current is ResizeImage) {
        current = current.imageProvider;
      } else {
        break;
      }
    }

    if (current is FileImage) {
      return AiUpscaleSourceDescriptor(
        syncFilePath: current.file.path,
        baseScale: current.scale,
      );
    }
    if (current is AvifAwareFileImage) {
      return AiUpscaleSourceDescriptor(
        syncFilePath: current.file.path,
        baseScale: current.scale,
      );
    }
    if (current is CroppedImageProvider) {
      final localPath = current.localPath;
      if (localPath != null && localPath.isNotEmpty) {
        return AiUpscaleSourceDescriptor(
          syncFilePath: localPath,
          cropBorders: true,
          cropThreshold: current.threshold,
          baseScale: current.scale,
        );
      }
      final manager = current.cacheManager ?? createServerPageCacheManager();
      final cacheKey = current.cacheKey;
      return AiUpscaleSourceDescriptor(
        resolveAsyncFilePath: () async {
          final info = await manager.getFileFromCache(cacheKey);
          final file = info?.file;
          if (file != null && file.existsSync()) return file.path;
          return null;
        },
        cropBorders: true,
        cropThreshold: current.threshold,
        baseScale: current.scale,
      );
    }
    if (current is CachedNetworkImageProvider) {
      final manager = current.cacheManager ?? DefaultCacheManager();
      final cacheKey = current.cacheKey ?? current.url;
      return AiUpscaleSourceDescriptor(
        resolveAsyncFilePath: () async {
          final info = await manager.getFileFromCache(cacheKey);
          final file = info?.file;
          if (file != null && file.existsSync()) return file.path;
          return null;
        },
        baseScale: current.scale,
      );
    }

    return const AiUpscaleSourceDescriptor();
  }

  static Future<AiUpscaleResult?> _invokeUpscale({
    required String filePath,
    required bool cropBorders,
    required int cropThreshold,
    required bool highPriority,
    required int maxInputLongEdge,
    required bool force,
  }) async {
    try {
      final raw = await _kLocalPageUpscalerChannel
          .invokeMapMethod<String, dynamic>('upscalePage', <String, dynamic>{
            'path': filePath,
            'cropBorders': cropBorders,
            'cropThreshold': cropThreshold,
            'maxInputLongEdge': maxInputLongEdge,
            'force': force,
            'priority': highPriority ? 'high' : 'low',
          });
      if (raw == null) return null;
      final skipped = raw['skipped'] == true;
      final outputPath = raw['outputPath'] as String?;
      final scale = (raw['scale'] as num?)?.toDouble() ?? 2.0;
      return AiUpscaleResult(
        outputPath: outputPath,
        skipped: skipped,
        scaleFactor: scale > 0 ? scale : 2.0,
        cached: raw['cached'] == true,
        width: (raw['width'] as num?)?.toInt(),
        height: (raw['height'] as num?)?.toInt(),
        outputWidth: (raw['outputWidth'] as num?)?.toInt(),
        outputHeight: (raw['outputHeight'] as num?)?.toInt(),
        accelerator: raw['accelerator'] as String?,
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static void resetForTesting() {
    _cache.clear();
    _inFlight.clear();
    debugIsSupportedOverride = null;
  }
}
