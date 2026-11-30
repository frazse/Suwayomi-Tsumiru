// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

/// Lazily loads and caches the compiled GLSL fragment program for manga page
/// upscaling. Falls back cleanly to `null` if shaders are unavailable (e.g.
/// headless widget tests or unsupported platforms).
class PageUpscalerShaderCache {
  PageUpscalerShaderCache._();

  static const String assetKey = 'shaders/page_upscaler.frag';

  static ui.FragmentProgram? _cached;
  static Future<ui.FragmentProgram?>? _loading;
  static bool _failed = false;

  /// Returns the already-loaded program synchronously, or `null` if not yet
  /// loaded or unavailable.
  static ui.FragmentProgram? get cached => _cached;

  static Future<ui.FragmentProgram?> load() {
    if (_cached != null) return SynchronousFuture(_cached);
    if (_failed) return SynchronousFuture(null);
    return _loading ??= _loadInternal();
  }

  static Future<ui.FragmentProgram?> _loadInternal() async {
    try {
      final program = await ui.FragmentProgram.fromAsset(assetKey);
      _cached = program;
      return program;
    } catch (e) {
      _failed = true;
      if (kDebugMode) {
        debugPrint('PageUpscalerShaderCache: failed to load $assetKey: $e');
      }
      return null;
    } finally {
      _loading = null;
    }
  }

  @visibleForTesting
  static void resetForTesting() {
    _cached = null;
    _loading = null;
    _failed = false;
  }
}
