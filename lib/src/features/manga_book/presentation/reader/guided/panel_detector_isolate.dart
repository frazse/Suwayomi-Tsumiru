// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import '../../../../../utils/avif/avif_codec.dart';
import '../crop/border_crop.dart';
import 'panel_detector.dart';

const MethodChannel _kLocalPanelDetectorChannel = MethodChannel(
  'tsumiru/local_panel_detector',
);

class PanelDetectionResult {
  const PanelDetectionResult({
    required this.panels,
    this.cropRect,
    this.fromServer = false,
    this.fromLocalAi = false,
  });

  final List<PanelRect> panels;
  final ContentRect? cropRect;
  final bool fromServer;
  final bool fromLocalAi;
}

class _PanelDetectRequest {
  const _PanelDetectRequest({
    required this.encodedBytes,
    required this.rightToLeft,
    required this.cropBorders,
  });

  final Uint8List encodedBytes;
  final bool rightToLeft;
  final bool cropBorders;
}

typedef _CacheKey = ({String path, bool rightToLeft, bool cropBorders});

final LinkedHashMap<_CacheKey, PanelDetectionResult> _cache =
    LinkedHashMap<_CacheKey, PanelDetectionResult>();
final Map<_CacheKey, Future<PanelDetectionResult>> _inFlight = {};
const int _kMaxCacheEntries = 64;

/// Detects panels for the image at [filePath] (using the on-device LiteRT
/// distilled model on Android with automatic fallback to the classical Dart
/// isolate detector) and caches the result in memory.
Future<PanelDetectionResult> detectPanelsFromFile(
  String filePath, {
  bool rightToLeft = true,
  bool cropBorders = false,
}) async {
  if (kIsWeb || filePath.isEmpty) {
    return const PanelDetectionResult(panels: [PanelRect.full]);
  }
  final key = (path: filePath, rightToLeft: rightToLeft, cropBorders: cropBorders);
  final cached = _cache.remove(key);
  if (cached != null) {
    _cache[key] = cached;
    return cached;
  }
  final pending = _inFlight[key];
  if (pending != null) return pending;

  final future = _loadAndDetect(
    filePath: filePath,
    rightToLeft: rightToLeft,
    cropBorders: cropBorders,
  );
  _inFlight[key] = future;
  try {
    final result = await future;
    if (_cache.length >= _kMaxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = result;
    return result;
  } finally {
    _inFlight.remove(key);
  }
}

Future<PanelDetectionResult?> _detectWithLocalAi({
  required String filePath,
  required bool rightToLeft,
  required bool cropBorders,
}) async {
  if (kIsWeb || !Platform.isAndroid) return null;
  try {
    final raw = await _kLocalPanelDetectorChannel
        .invokeMapMethod<String, dynamic>('detectPanels', <String, dynamic>{
          'path': filePath,
          'rightToLeft': rightToLeft,
          'cropBorders': cropBorders,
        });
    if (raw == null) return null;
    final rawPanels = raw['panels'];
    if (rawPanels is! List || rawPanels.isEmpty) return null;
    final panels = <PanelRect>[];
    for (final entry in rawPanels) {
      if (entry is! Map) continue;
      final l = (entry['left'] as num?)?.toDouble();
      final t = (entry['top'] as num?)?.toDouble();
      final r = (entry['right'] as num?)?.toDouble();
      final b = (entry['bottom'] as num?)?.toDouble();
      if (l == null || t == null || r == null || b == null) continue;
      panels.add(PanelRect(left: l, top: t, right: r, bottom: b));
    }
    if (panels.isEmpty) return null;

    ContentRect? cropRect;
    final rawCrop = raw['cropRect'];
    if (rawCrop is Map) {
      final cl = (rawCrop['left'] as num?)?.toInt();
      final ct = (rawCrop['top'] as num?)?.toInt();
      final cr = (rawCrop['right'] as num?)?.toInt();
      final cb = (rawCrop['bottom'] as num?)?.toInt();
      if (cl != null &&
          ct != null &&
          cr != null &&
          cb != null &&
          cr > cl &&
          cb > ct) {
        cropRect = ContentRect(
          left: cl,
          top: ct,
          right: cr,
          bottom: cb,
        );
      }
    }

    return PanelDetectionResult(
      panels: panels,
      cropRect: cropRect,
      fromLocalAi: true,
    );
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  } catch (_) {
    return null;
  }
}

Future<PanelDetectionResult> _loadAndDetect({
  required String filePath,
  required bool rightToLeft,
  required bool cropBorders,
}) async {
  try {
    final file = File(filePath);
    if (!await file.exists()) {
      return const PanelDetectionResult(panels: [PanelRect.full]);
    }
    final localAiResult = await _detectWithLocalAi(
      filePath: filePath,
      rightToLeft: rightToLeft,
      cropBorders: cropBorders,
    );
    if (localAiResult != null) {
      return localAiResult;
    }
    final bytes = await normalizeAvifBytes(await file.readAsBytes());
    return await detectPanelsFromBytes(
      bytes,
      rightToLeft: rightToLeft,
      cropBorders: cropBorders,
    );
  } catch (_) {
    return const PanelDetectionResult(panels: [PanelRect.full]);
  }
}

Future<PanelDetectionResult> detectPanelsFromBytes(
  Uint8List encodedBytes, {
  bool rightToLeft = true,
  bool cropBorders = false,
}) {
  return compute(
    _detectEntry,
    _PanelDetectRequest(
      encodedBytes: encodedBytes,
      rightToLeft: rightToLeft,
      cropBorders: cropBorders,
    ),
  );
}

PanelDetectionResult _detectEntry(_PanelDetectRequest req) {
  final decoded = img.decodeImage(req.encodedBytes);
  if (decoded == null) {
    return const PanelDetectionResult(panels: [PanelRect.full]);
  }
  final width = decoded.width;
  final height = decoded.height;
  final rgba = decoded.getBytes(order: img.ChannelOrder.rgba);
  final cropRect = req.cropBorders
      ? findContentRect(rgba, width, height, threshold: 20)
      : null;
  final panels = detectMangaPanels(
    rgba,
    width,
    height,
    rightToLeft: req.rightToLeft,
    cropBorders: req.cropBorders,
  );
  return PanelDetectionResult(panels: panels, cropRect: cropRect);
}

final LinkedHashMap<String, ContentRect?> _cropCache =
    LinkedHashMap<String, ContentRect?>();
final Map<String, Future<ContentRect?>> _cropInFlight = {};

/// Detects only the border-crop [ContentRect] for [filePath] in a background
/// isolate, used when panels come from the remote server with border crop on.
Future<ContentRect?> detectCropRectFromFile(String filePath) async {
  if (kIsWeb || filePath.isEmpty) return null;
  if (_cropCache.containsKey(filePath)) {
    final cached = _cropCache.remove(filePath);
    _cropCache[filePath] = cached;
    return cached;
  }
  final pending = _cropInFlight[filePath];
  if (pending != null) return pending;

  final future = _loadAndDetectCrop(filePath);
  _cropInFlight[filePath] = future;
  try {
    final result = await future;
    if (_cropCache.length >= _kMaxCacheEntries) {
      _cropCache.remove(_cropCache.keys.first);
    }
    _cropCache[filePath] = result;
    return result;
  } finally {
    _cropInFlight.remove(filePath);
  }
}

Future<ContentRect?> _loadAndDetectCrop(String filePath) async {
  try {
    final file = File(filePath);
    if (!await file.exists()) return null;
    final bytes = await normalizeAvifBytes(await file.readAsBytes());
    return await compute(_detectCropEntry, bytes);
  } catch (_) {
    return null;
  }
}

ContentRect? _detectCropEntry(Uint8List encodedBytes) {
  final decoded = img.decodeImage(encodedBytes);
  if (decoded == null) return null;
  final rgba = decoded.getBytes(order: img.ChannelOrder.rgba);
  return findContentRect(rgba, decoded.width, decoded.height, threshold: 20);
}
